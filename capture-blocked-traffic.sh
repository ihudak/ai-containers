#!/usr/bin/env bash
set -euo pipefail

# Background daemon: captures outbound traffic that is blocked in restricted mode.
# Must be started as a root process before exec capsh so it retains CAP_NET_RAW.
# Reads blocked packets via tshark on the NFLOG netlink group that entrypoint.sh
# configures (default group 100).
#
# Usage: capture-blocked-traffic.sh [capture_dir [resolv_conf]]
#
# resolv_conf (default /etc/resolv.conf) names the nameservers whose answers
# self-healing trusts; the entrypoint never passes it, the suite does.
#
# Writes to <capture_dir>:
#   blocked.log          timestamped log of every blocked destination
#   blocked-domains.txt  deduplicated domains  → copy-paste into allowlist-domains.txt
#   blocked-ips.txt      deduplicated IPs      → copy-paste into allowlist-cidrs.txt
#
# Internal state (dns-map, caches) is stored under a root-only directory
# (/run/agent-blocked-internal by default) so the sandbox user cannot
# tamper with the self-healing lookup tables.
#
# <capture_dir> is the agent's: a host bind it owns and can write, kept between
# launches. This daemon is root for the whole session, so it never writes there
# by name. Each output is opened ONCE, at start, after removing whatever at that
# name is not a regular file, and is used only if the open descriptor is the
# regular file with one link that is at that name now (open_output()). A link
# the agent plants later only renames what the daemon writes to; a link planted
# before the start is removed, never followed. Following one wrote the
# firewall's own allowlist as root (bugs review RT-13).
#
# The DNS map says only which name to try: anyone can put a DNS response on the
# wire (port 53 is open to every address), so an address is self-healed only
# when this container's resolver gives it for that name now (resolves_to();
# bugs review RT-14), or when a response that came from one of this container's
# own nameservers gave it for that name in the last hour (trusted_name_for()).
# Asking only now missed what a program was told a minute earlier: some names
# get another answer on each lookup, and a Gradle build kept connecting for 22
# minutes to an address no later lookup gave (issue #464). Such a response must
# have come in from the network, never over loopback or out of this container:
# an unprivileged process can send IPv6 from any address (IPV6_FREEBIND), so a
# source address alone proves nothing (start_dns_map_builder()). The cost, the
# user's choice (issue #464): the agent can make the query itself, so it knows
# the query's port and ID, and someone outside who can send packets forged to
# come from the nameserver to this host needs one such packet, where getent's
# own query makes them guess among 65,536 IDs.

capture_dir="${1:-/workspace/.agent-blocked}"
resolv_conf="${2:-/etc/resolv.conf}"
nflog_group="${NFLOG_GROUP:-100}"
domains_file="${ALLOWLIST_DOMAINS_FILE:-/tmp/allowlist-domains.txt}"
proxy_domains_file="${ALLOWLIST_PROXY_DOMAINS_FILE:-/tmp/allowlist-proxy-domains.txt}"
ipv4_set_name="${ALLOWLIST_IPV4_SET:-allowed_ipv4}"
ipv6_set_name="${ALLOWLIST_IPV6_SET:-allowed_ipv6}"
self_healing="${SELF_HEALING_ENABLED:-1}"

# Internal state directory — root-only, not on the bind-mounted workspace.
# BLOCKED_INTERNAL_DIR is an override for TESTS only (the entrypoint never sets it);
# it keeps the DNS map and allowlist caches out of the sandbox user's reach in
# production while letting the suite drive this script without root.
internal_dir="${BLOCKED_INTERNAL_DIR:-/run/agent-blocked-internal}"
mkdir -p "$internal_dir"
chmod 700 "$internal_dir"

dns_map="$internal_dir/dns-map.txt"
dns_map_lock="$internal_dir/dns-map.lock"
dns_map_max_lines=10000
# "<address> <name> <epoch>" for each answer a trusted nameserver gave, at most
# one line per address and name per trusted_rewrite_seconds, capped like the map.
dns_map_trusted="$internal_dir/dns-map-trusted.txt"
trusted_rewrite_seconds=300
# How long a self-healed address stays in "<set>_recent", and how old a trusted
# answer may be: the hour refresh-ipset-allowlist.sh gives that set's entries
# (its `recent_seconds=3600`).
recent_seconds=3600
ipv4_recent_set="${ipv4_set_name}_recent"
ipv6_recent_set="${ipv6_set_name}_recent"
blocked_log="$capture_dir/blocked.log"
blocked_domains="$capture_dir/blocked-domains.txt"
blocked_ips="$capture_dir/blocked-ips.txt"

mkdir -p "$capture_dir"
: > "$dns_map"
: > "$dns_map_trusted"

# _cbt_id: "<dev>:<ino>:<links>:<type>" of its operand, or of stdin with no
# operand, from GNU `stat -c` or BSD `stat -f`. Probed once, never a fallback on
# failure: GNU `stat -f` succeeds and reports the filesystem
# (version.sh: `_ver_stat_gnu`). The suite runs this script on macOS too.
if stat -c '%i' / >/dev/null 2>&1; then _cbt_stat_gnu=1; else _cbt_stat_gnu=0; fi
_cbt_id() {
  if (( _cbt_stat_gnu )); then stat -c '%d:%i:%h:%F' "${@:--}" 2>/dev/null
  else stat -f '%d:%i:%l:%HT' "$@" 2>/dev/null; fi
}

# open_output <var> <path> [fresh]: open <path> read-write (which neither blocks
# on a FIFO nor truncates) and put the descriptor in <var>, or return 1 with a
# WARNING. A link, or anything but a regular file, at that name is removed first
# (the link itself; a directory stays, and is refused), and so is the file when
# [fresh] asks for it to start empty. Then the descriptor must be a regular file
# with one link, and the very file at that name (stat without -L: a link's own):
# a link swapped in between the removal and the open is refused, not written
# through, and so is a second name of a file elsewhere on that filesystem.
open_output() {
  local _var="$1" path="$2" fresh="${3:-}" fd a b links type
  if [[ -L "$path" || ( -e "$path" && ! -f "$path" ) || -n "$fresh" ]]; then
    rm -f -- "$path" 2>/dev/null || true
  fi
  if ! { exec {fd}<>"$path"; } 2>/dev/null; then
    printf 'WARNING: cannot open %s; not writing it\n' "$path" >&2
    return 1
  fi
  a="$(_cbt_id <&"$fd")" || a=""
  b="$(_cbt_id "$path")" || b=""
  IFS=: read -r _ _ links type <<<"$a"
  if [[ -z "$a" || "$a" != "$b" || "$links" != 1 || "$type" != [Rr]egular* ]]; then
    exec {fd}>&-
    printf 'WARNING: %s is not a regular file of its own (a link, or a second name); not writing it\n' "$path" >&2
    return 1
  fi
  printf -v "$_var" '%s' "$fd"
}

# Build a flat list of allowlisted domains (comments and blanks stripped) for
# fast grep lookups in the self-healing path.
#
# ONE awk, not `grep -v … | grep -v … | sed`. This script runs `set -euo pipefail`,
# and the old pipeline's second grep exits 1 when the file has no non-comment,
# non-blank line — which pipefail propagated and `set -e` turned into a SILENT death
# of the whole daemon, ~150 lines before init_output_files. The effect was severe and
# invisible: the firewall still dropped traffic, but nothing was logged, no
# blocked-domains.txt was written, and self-healing never ran, so dynamic CDN IPs
# behind an allowlisted wildcard stopped being admitted. An empty allowlist is a
# perfectly legal configuration (the proxy-domains file is comments-only whenever no
# proxy-fragment component is enabled), so it must not be fatal. awk exits 0 whether
# or not it prints anything.
strip_allowlist() {   # $1 = source file, $2 = destination cache
  if [[ -f "$1" ]]; then
    awk '!/^[[:space:]]*#/ && !/^[[:space:]]*$/ {
           gsub(/^[[:space:]]+|[[:space:]]+$/, ""); print
         }' "$1" > "$2"
  else
    : > "$2"
  fi
}

allowed_domains_cache="$internal_dir/allowed-domains-cache"
strip_allowlist "$domains_file" "$allowed_domains_cache"

# Build a list of wildcard domain patterns from the proxy-domains file.
# Each line like "*.example.com" becomes a suffix match so that
# "anything.example.com" or "deep.sub.example.com" is auto-allowed.
# This is the one that actually fired: with every proxy-fragment component OFF the
# generated allowlist-proxy-domains.txt is nothing but its two header comments.
wildcard_patterns_cache="$internal_dir/wildcard-patterns-cache"
strip_allowlist "$proxy_domains_file" "$wildcard_patterns_cache"

# The nameservers whose answers self-healing trusts: those resolv.conf names,
# read once at start (root's file, which the agent cannot write). Left out are
# a loopback, the unspecified, an IPv4-mapped or an IPv6 link-local address,
# and an address of this container itself (`hostname -I`, which leaves out its
# IPv6 link-local ones, hence the rule for all of those): from there the agent
# could answer itself, since Docker lets an unprivileged process bind ports
# below 1024. Even so, a response counts only if it came in from the network
# (start_dns_map_builder()). Where this container's own addresses cannot be
# read, none is trusted. An
# address is compared as written, so one resolv.conf spells otherwise than
# tshark prints it (uncompressed IPv6, leading zeros) is never matched: trusted
# for nothing. So is one with a zone (fe80::1%eth0), link-local anyway. The
# integration cases run on a user-defined network, whose resolv.conf names
# Docker's 127.0.0.11, so none is trusted there, but in case 086, which mounts a
# resolv.conf naming the harness resolver.
declare -A trusted_ns=()
load_trusted_nameservers() {
  local own kw addr _rest
  [[ -r "$resolv_conf" ]] || return 0
  own="$(hostname -I 2>/dev/null)" || return 0
  own=" $own "
  while read -r kw addr _rest || [[ -n "${kw:-}" ]]; do
    [[ "$kw" == nameserver ]] || continue
    addr="${addr,,}"
    if [[ "$addr" =~ ^([0-9]{1,3}\.){3}[0-9]{1,3}$ ]]; then
      case "$addr" in 127.*|0.*) continue ;; esac
    elif [[ "$addr" =~ ^[0-9a-f]*:[0-9a-f:]*$ ]]; then
      case "$addr" in ::|::1|::ffff:*|fe[89ab]?:*) continue ;; esac
    else
      continue
    fi
    [[ "$own" == *" $addr "* ]] && continue
    trusted_ns["$addr"]=1
  done < "$resolv_conf"
}
load_trusted_nameservers
# What blocked.log says when an address an allowlisted name maps to is not healed.
if (( ${#trusted_ns[@]} )); then
  not_healed_why="neither the nameserver in the last hour nor the resolver now gives this address for it"
else
  not_healed_why="the resolver does not give this address for it"
fi

# Every write goes to one of these descriptors, opened by open_output(), and
# /dev/null for an output that could not be opened. The two lists' lines from
# earlier sessions are read through their descriptors into listed[], which
# deduplicates them, and each descriptor is then moved to its file's end, where
# the next line is written (_cbt_to_end).
fd_log="" fd_domains="" fd_ips="" fd_dns_err="" fd_nflog_err=""
declare -A listed=()

# The lists and the log are kept from earlier sessions in the agent's directory,
# and `truncate -s 16T` costs it no disk: read whole, the start read zeros for
# days before either loop ran, nothing logged or self-healed meanwhile (bugs
# review RT-22). So no start reads past 1 MiB of a list, and none reads the log;
# none removes either, since a log a noisy endpoint has grown is the user's
# history (the review of that fix). The first MiB goes through awk, which drops
# comments, empty lines and repeats and passes at most 20,000 names, so bash
# reads each name once and few of them: bash reads a pipe a byte a call, and
# 1 MiB of newlines read so took 10 s, of unique names 2 s (the reviews of the
# second and third fix). A name past those is not known, and may be listed again.
#
# read_listed <descriptor>: the names in its file's first 1 MiB, into listed[];
# _cbt_partial is 1 when what it read ended in a line with no newline. A newline
# and a sentinel line are appended to what is read; awk's last line says
# whether the line before the sentinel was empty, that is whether the stream
# ended in a newline. Only the last line is taken for that answer.
_cbt_partial=""
read_listed() {
  local -a _rl=()
  local _rl_n _rl_i
  mapfile -t _rl < <({ head -c 1048576 <&"$1" | tr -d '\000'; printf '\n\001\n'; } \
    | awk '{ if (NR > 1) { if (q != "" && q !~ /^#/ && !s[q]++ && n++ < 20000) print q; r = q } q = $0 }
           END { print "\001" (r == "" ? 0 : 1) }')
  # awk's answer is its last line, which it prints whatever it read: nothing at
  # all means awk did not run, and nothing is listed.
  _cbt_partial=""
  _rl_n=${#_rl[@]}
  if (( _rl_n )); then
    _cbt_partial="${_rl[_rl_n - 1]#$'\001'}"; [[ "$_cbt_partial" == 1 ]] || _cbt_partial=""
    for (( _rl_i = 0; _rl_i < _rl_n - 1; _rl_i++ )); do listed["${_rl[_rl_i]}"]=1; done
  fi
}
# _cbt_out <descriptor variable> <printf format> [<argument>...]: written to that
# output. One that fails (a file the agent grew to the largest the filesystem
# holds, a full disk) turns that output to /dev/null with one WARNING and never
# ends the daemon: under set -e a failed printf ended the start, or the watcher
# at its first blocked packet, silently (the review of the second RT-22 fix).
_cbt_out() {
  local _ov="$1" _on _ow
  shift
  # shellcheck disable=SC2059  # the format is the caller's literal
  printf "$@" 1>&"${!_ov}" 2>/dev/null && return 0
  case "$_ov" in fd_log) _ow="$blocked_log" ;; fd_domains) _ow="$blocked_domains" ;; fd_ips) _ow="$blocked_ips" ;; *) _ow="an output" ;; esac
  printf 'WARNING: a write to %s failed (is it at its largest, or the disk full?); it is not written again this session\n' "$_ow" >&2
  exec {_on}<>/dev/null; printf -v "$_ov" '%s' "$_on"
  return 0
}
# _cbt_to_end <descriptor variable> [<partial>]: moved to its file's end without
# reading the file. tail reads its last byte, and GNU's and BSD's leave the
# descriptor at the end by that; the one of uutils, which Ubuntu has since 25.10,
# leaves it where it was, and this session's lines were written over the first
# ones of a kept log. So perl puts it there, which is in every image (perl-base).
# A last line with no newline (an edit by hand)
# would have the next line written onto its end: it is ended first. The byte is
# read through od, so a NUL is a byte too. GNU tail reads on from where the
# descriptor is, so after read_listed has read a list whole it gives no byte,
# and <partial>, read_listed's _cbt_partial, says instead. /dev/null, for an
# output not opened, gives none.
_cbt_to_end() {
  local last
  last="$(tail -c 1 <&"${!1}" 2>/dev/null | od -An -tx1 | tr -d ' \n')" || last=""
  : "$(perl -e 'sysseek(STDIN, 0, 2)' <&"${!1}" 2>&1)"
  if [[ -z "$last" ]]; then
    [[ -z "${2:-}" ]] || _cbt_out "$1" '\n'
  elif [[ "$last" != 0a ]]; then
    _cbt_out "$1" '\n'
  fi
}
# _cbt_warn_big <descriptor> <path>: a list larger than the start reads is said.
_cbt_warn_big() {
  local n
  if (( _cbt_stat_gnu )); then n="$(stat -c %s - <&"$1" 2>/dev/null)"; else n="$(stat -f %z <&"$1" 2>/dev/null)"; fi
  [[ "$n" =~ ^[0-9]+$ ]] && (( n > 1048576 )) || return 0
  printf 'WARNING: %s, kept from earlier sessions, is larger than this start reads (1 MiB): a name past its first 1 MiB may be listed again\n' "$2" >&2
}
init_output_files() {
  open_output fd_domains "$blocked_domains" || fd_domains=""
  open_output fd_ips "$blocked_ips" || fd_ips=""
  open_output fd_log "$blocked_log" || fd_log=""
  open_output fd_dns_err "$capture_dir/tshark-dns-errors.log" fresh || fd_dns_err=""
  open_output fd_nflog_err "$capture_dir/tshark-nflog-errors.log" fresh || fd_nflog_err=""
  local f nul
  for f in fd_domains fd_ips fd_log fd_dns_err fd_nflog_err; do
    [[ -z "${!f}" ]] || continue
    exec {nul}<>/dev/null; printf -v "$f" '%s' "$nul"
  done
  # Empty: new, so its header first. Otherwise read to its end.
  if [[ -n "$(_cbt_empty "$fd_domains")" ]]; then
    _cbt_out fd_domains '%s\n%s\n%s\n\n' '# Blocked domains — copy-paste these lines into allowlist-domains.txt' \
      '# Generated automatically while the container runs in restricted mode.' \
      '# Each domain below was attempted but rejected by the outbound firewall.'
  else read_listed "$fd_domains"; _cbt_to_end fd_domains "$_cbt_partial"; _cbt_warn_big "$fd_domains" "$blocked_domains"; fi
  if [[ -n "$(_cbt_empty "$fd_ips")" ]]; then
    _cbt_out fd_ips '%s\n%s\n%s\n\n' '# Blocked IPs with no known domain — copy-paste into allowlist-cidrs.txt' \
      '# If you can identify the owning service, prefer adding the domain to allowlist-domains.txt instead.' \
      '# Generated automatically while the container runs in restricted mode.'
  else read_listed "$fd_ips"; _cbt_to_end fd_ips "$_cbt_partial"; _cbt_warn_big "$fd_ips" "$blocked_ips"; fi
  if [[ -n "$(_cbt_empty "$fd_log")" ]]; then
    _cbt_out fd_log '%-25s  %-10s  %-42s  %s\n' "TIMESTAMP" "PROTO:PORT" "IP" "DOMAIN"
    _cbt_out fd_log '%s\n' "$(printf '─%.0s' {1..100})"
  else _cbt_to_end fd_log; fi
}

# _cbt_empty <fd>: prints something when the regular file open on <fd> is empty.
# /dev/null, for an output not opened, is no regular file and prints nothing.
_cbt_empty() {
  local s
  if (( _cbt_stat_gnu )); then s="$(stat -c '%s:%F' - <&"$1" 2>/dev/null)"
  else s="$(stat -f '%z:%HT' <&"$1" 2>/dev/null)"; fi
  [[ "$s" == 0:[Rr]egular* ]] && printf 'empty'
}

lookup_domain() {   # the first name the map holds for this address, matched as text
  awk -v ip="$1" '$1 == ip { print $2; exit }' "$dns_map" 2>/dev/null || true
}

is_allowlisted_domain() {
  local domain="$1"
  [[ -z "$domain" ]] && return 1
  grep -qxF -- "$domain" "$allowed_domains_cache" 2>/dev/null
}

# resolves_to <name> <address>: does this container's resolver give <address>
# for <name> now? What the map holds came off the wire from anyone; this is the
# answer the refresh loop itself would get (refresh-ipset-allowlist.sh uses
# getent too). A name starting with `-` is no host name and is never asked.
resolves_to() {
  [[ -n "$1" && "$1" != -* ]] || return 1
  getent ahosts "$1" 2>/dev/null | awk -v ip="$2" '$1 == ip { found = 1 } END { exit !found }'
}

# trusted_name_for <address>: a name the allowlist takes, exact or wildcard, that
# a trusted nameserver's answer gave <address> for in the last hour. Printed, or
# return 1. Every name such an answer gave it is tried, not only the map's first:
# one Google address answers for many names. One awk per dropped packet, however
# many names the agent has its own zone answer with that address: the matching
# is is_allowlisted_domain()'s and matches_wildcard_domain()'s, done in awk.
trusted_name_for() {
  awk -v ip="$1" -v since="$(( EPOCHSECONDS - recent_seconds ))" '
    FILENAME == ARGV[1] { exact[$0] = 1; next }
    FILENAME == ARGV[2] { sub(/^[*]/, ""); suffix[++ns] = $0; next }
    NF == 3 && $1 == ip && $3 ~ /^[0-9]+$/ && $3 + 0 >= since + 0 && !seen[$2]++ {
      hit = ($2 in exact)
      for (i = 1; !hit && i <= ns; i++)
        hit = length($2) >= length(suffix[i]) && substr($2, length($2) - length(suffix[i]) + 1) == suffix[i]
      if (hit) { printf "%s", $2; found = 1; exit }
    }
    END { exit !found }' "$allowed_domains_cache" "$wildcard_patterns_cache" "$dns_map_trusted" 2>/dev/null
}

# trusted_answers <qname> <names> <types> <answer count> <A list> <AAAA list>
# <CNAME list>: record_trusted each address of an A or AAAA record in the answer
# section whose owner is <qname>, or a name a CNAME there led to from it, as
# <qname>'s: what a resolver hands the program that asked. tshark lists every
# section's records in one comma-separated list per field, in the packet's
# order, so the answer section is the first <answer count> records; an address
# from another section (an MX's or a name server's in the additional one) is no
# answer for <qname>, and was one the agent could have healed as <qname>'s by
# asking for its MX.
trusted_answers() {
  local qname="$1" n="$4" i t owner chain ai=0 aai=0 ci=0
  local -a names types a4 a6 cn
  # Base 10 always: "08" in an arithmetic context is an error under `set -e`,
  # which would end the builder for the container's life.
  [[ "$n" =~ ^[0-9]{1,5}$ ]] || return 0
  n=$(( 10#$n ))
  IFS=, read -r -a names <<<"$2"
  IFS=, read -r -a types <<<"$3"
  IFS=, read -r -a a4 <<<"$5"
  IFS=, read -r -a a6 <<<"$6"
  IFS=, read -r -a cn <<<"$7"
  chain=" $qname "
  for (( i = 0; i < n && i < ${#types[@]} && i < ${#names[@]}; i++ )); do
    t="${types[i]}" owner="${names[i]}"
    case "$t" in
      1)  if [[ "$chain" == *" $owner "* && -n "${a4[ai]:-}" ]]; then record_trusted "${a4[ai]}" "$qname"; fi
          ai=$(( ai + 1 )) ;;
      28) if [[ "$chain" == *" $owner "* && -n "${a6[aai]:-}" ]]; then record_trusted "${a6[aai]}" "$qname"; fi
          aai=$(( aai + 1 )) ;;
      5)  if [[ "$chain" == *" $owner "* && -n "${cn[ci]:-}" ]]; then chain+="${cn[ci]} "; fi
          ci=$(( ci + 1 )) ;;
    esac
  done
}

# record_trusted <address> <name>: a trusted nameserver gave <address> for
# <name> just now. Under the map's lock; a line already there for the pair from
# the last trusted_rewrite_seconds is enough. A full file keeps its newest half.
# Only a plain host name and a plain address are recorded: the agent can have
# the nameserver relay an answer from a zone of its own for any name, and one
# holding a space ("github.com 99999999999.<its zone>") would read back as an
# allowlisted name with a time far ahead. Returns 0 whatever it records: it runs
# in the DNS-map builder's loop under `set -e`, which a failure ends, as a failed
# write of the map itself does.
record_trusted() {
  local fd lines now="$EPOCHSECONDS"
  [[ "$2" =~ ^[A-Za-z0-9_]([A-Za-z0-9_-]*[A-Za-z0-9_])?(\.[A-Za-z0-9_]([A-Za-z0-9_-]*[A-Za-z0-9_])?)*$ ]] || return 0
  [[ "$1" =~ ^([0-9]{1,3}\.){3}[0-9]{1,3}$ || "$1" =~ ^[0-9A-Fa-f:.]*:[0-9A-Fa-f:.]*$ ]] || return 0
  exec {fd}>>"$dns_map_lock"
  flock "$fd"
  if ! awk -v ip="$1" -v n="$2" -v since="$(( now - trusted_rewrite_seconds ))" \
         '$1 == ip && $2 == n && $3 + 0 > since + 0 { found = 1 } END { exit !found }' \
         "$dns_map_trusted" 2>/dev/null; then
    lines="$(wc -l < "$dns_map_trusted" 2>/dev/null)" || lines=0
    if (( ${lines:-0} >= dns_map_max_lines )); then
      tail -n $(( dns_map_max_lines / 2 )) "$dns_map_trusted" > "$dns_map_trusted.tmp" \
        && mv "$dns_map_trusted.tmp" "$dns_map_trusted"
    fi
    printf '%s %s %s\n' "$1" "$2" "$now" >> "$dns_map_trusted"
  fi
  exec {fd}>&-
}

matches_wildcard_domain() {
  local domain="$1"
  [[ -z "$domain" ]] && return 1
  while IFS= read -r pattern; do
    # pattern is e.g. "*.example.com" — strip the "*" prefix to get ".example.com"
    local suffix="${pattern#\*}"
    # match if domain ends with the suffix (e.g. "foo.bar.example.com" ends with ".example.com")
    [[ "$domain" == *"$suffix" ]] && return 0
  done < "$wildcard_patterns_cache"
  return 1
}

# The live set lets the retry through now; "<set>_recent" keeps it for the hour
# after this, which the next refresh's swap of the live set would not. Returns 1
# when the live set refused it, 2 when only the recent set did: log_blocked()
# says which, where a failure under `set -e` used to end the watcher unseen.
auto_allow_ip() {
  local ip="$1" live="$ipv4_set_name" recent="$ipv4_recent_set"
  if [[ "$ip" == *:* ]]; then
    live="$ipv6_set_name" recent="$ipv6_recent_set"
  fi
  ipset add "$live" "$ip" -exist 2>/dev/null || return 1
  ipset add "$recent" "$ip" -exist 2>/dev/null || return 2
}

log_blocked() {
  local timestamp="$1" proto="$2" dst_ip="$3" dst_port="$4"
  local domain
  domain="$(lookup_domain "$dst_ip")"

  # Self-healing: if the blocked IP belongs to an allowlisted domain (exact or
  # wildcard) by a trusted nameserver's answer from the last hour, or by what
  # the resolver gives for the map's name now, add it to the ipsets immediately
  # so subsequent packets go through without waiting for the next refresh.
  if [[ "$self_healing" == "1" ]]; then
    local heal_name="" listed_name=0
    { is_allowlisted_domain "$domain" || matches_wildcard_domain "$domain"; } && listed_name=1
    heal_name="$(trusted_name_for "$dst_ip")" || heal_name=""
    if [[ -z "$heal_name" ]] && (( listed_name )) && resolves_to "$domain" "$dst_ip"; then
      heal_name="$domain"
    fi
    if [[ -n "$heal_name" ]]; then
      local rc=0 note="auto-allowed"
      auto_allow_ip "$dst_ip" || rc=$?
      case "$rc" in
        0) ;;
        2) note="auto-allowed until the next refresh: adding it to the recent set failed" ;;
        *) note="not auto-allowed: adding it to the ipset failed" ;;
      esac
      _cbt_out fd_log '%-25s  %-10s  %-42s  %s (%s)\n' \
        "$timestamp" "$proto:$dst_port" "$dst_ip" "$heal_name" "$note"
      return
    fi
    if (( listed_name )); then
      _cbt_out fd_log '%-25s  %-10s  %-42s  %s (not auto-allowed: %s)\n' \
        "$timestamp" "$proto:$dst_port" "$dst_ip" "$domain" "$not_healed_why"
      return
    fi
  fi

  _cbt_out fd_log '%-25s  %-10s  %-42s  %s\n' \
    "$timestamp" "$proto:$dst_port" "$dst_ip" "${domain:-(no domain)}"
  local item="${domain:-$dst_ip}"
  if [[ -z "${listed["$item"]:-}" ]]; then
    listed["$item"]=1
    if [[ -n "$domain" ]]; then _cbt_out fd_domains '%s\n' "$domain"
    else _cbt_out fd_ips '%s\n' "$dst_ip"; fi
  fi
}

start_dns_map_builder() {
  # Captures DNS responses and builds a live IP → FQDN map.
  #
  # Field separator is "|", NOT tshark's default tab — see start_blocked_watcher
  # below for the full explanation of why tab is unusable with `read` (the
  # same `-E separator=`/IFS pairing is used there). It bites here too: an
  # A-only response leaves dns.aaaa empty,
  # an AAAA-only response leaves dns.a empty, and either shape is exactly the
  # "one field missing" case that a tab/IFS-whitespace read collapses into
  # the wrong variable, silently corrupting the self-healing DNS map.
  #
  # The fields after dns.aaaa decide whether a response goes into the trusted
  # map too (trusted_answers()). Its source must be a trusted nameserver
  # (load_trusted_nameservers()), and it must have come IN from the network:
  # sll.pkttype 0 (to this host) on an interface that is no loopback (sll.hatype
  # 772). The agent cannot spoof an IPv4 source, but it can an IPv6 one with no
  # privilege (IPV6_FREEBIND, measured in a container as uid 1000), and such a
  # packet is seen leaving (pkttype 4) or on lo, never arriving on eth0. The
  # question must be the first answer's name, as a resolver takes it: a query
  # for a name of the agent's zone answered with "github.com A <address>" is
  # used by no program, and recorded it would let that address through. More
  # than one source or question (a tunnelled packet) matches none.
  # tshark escapes no separator inside a field, and a DNS label may hold any
  # byte: a name holding "|" would add fields, and the agent could write every
  # value read after it, the source and the question among them, into a
  # datagram it sends to 127.0.0.1:53. tshark prints every field, so a line
  # with other than the 10 separators asked for is used for neither map. They
  # are counted on the whole line: `read` drops one separator that ends its
  # last variable, so one extra "|" before an empty dns.cname left no trace in
  # the fields and shifted every one after the name by one.
  (
    tshark -i any -n -l \
      -f "port 53" \
      -Y "dns.flags.response == 1 and (dns.a or dns.aaaa)" \
      -T fields -E "separator=|" -e dns.resp.name -e dns.a -e dns.aaaa \
      -e ip.src -e ipv6.src -e dns.qry.name -e sll.pkttype -e sll.hatype \
      -e dns.count.answers -e dns.resp.type -e dns.cname \
      2>&"$fd_dns_err" | \
    while IFS= read -r line; do
      seps="${line//[^|]/}"
      (( ${#seps} == 10 )) || continue
      IFS='|' read -r raw_name a_list aaaa_list src4 src6 qname pkttype hatype n_answers rtypes cnames <<<"$line"
      # dns.resp.name can return comma-separated duplicates; take the first.
      local name="${raw_name%%,*}" src="${src4:-$src6}"
      [[ -z "$name" ]] && continue
      if [[ -n "$src" && -n "${trusted_ns["$src"]:-}" && "$pkttype" == 0 && "$hatype" != 772 && "$qname" == "$name" ]]; then
        trusted_answers "$qname" "$raw_name" "$rtypes" "$n_answers" "$a_list" "$aaaa_list" "$cnames"
      fi
      for ip in ${a_list//,/ }; do
        [[ -z "$ip" ]] && continue
        flock "$dns_map_lock" bash -c '
          grep -qxF "$1 $2" "$3" 2>/dev/null || {
            if [ "$(wc -l < "$3" 2>/dev/null || echo 0)" -ge "$4" ]; then
              tail -n $(( $4 / 2 )) "$3" > "$3.tmp" && mv "$3.tmp" "$3"
            fi
            printf "%s %s\n" "$1" "$2" >> "$3"
          }
        ' -- "$ip" "$name" "$dns_map" "$dns_map_max_lines"
      done
      for ip in ${aaaa_list//,/ }; do
        [[ -z "$ip" ]] && continue
        flock "$dns_map_lock" bash -c '
          grep -qxF "$1 $2" "$3" 2>/dev/null || {
            if [ "$(wc -l < "$3" 2>/dev/null || echo 0)" -ge "$4" ]; then
              tail -n $(( $4 / 2 )) "$3" > "$3.tmp" && mv "$3.tmp" "$3"
            fi
            printf "%s %s\n" "$1" "$2" >> "$3"
          }
        ' -- "$ip" "$name" "$dns_map" "$dns_map_max_lines"
      done
    done
  ) &
}

start_blocked_watcher() {
  # Reads blocked packets from the NFLOG netlink group via tshark.
  # entrypoint.sh adds an NFLOG rule at the END of the OUTPUT chain (after all
  # ACCEPT rules) with --nflog-group 100.  Every packet that reaches it is
  # about to be dropped by the default DROP policy.
  #
  # NFLOG delivers packets to userspace via netlink, which works reliably in
  # all environments including WSL2 with the nf_tables backend.  The older LOG
  # target (dmesg) silently fails in many container/WSL2 setups.
  #
  # Both ip.dst (IPv4) and ipv6.dst (IPv6) are captured so blocked IPv6
  # destinations are logged and self-healed just like IPv4 ones.
  #
  # Field separator is "|", NOT tshark's default tab. Tab is IFS WHITESPACE
  # (with space and newline), and bash's `read` COLLAPSES RUNS of IFS
  # whitespace into a single delimiter and strips it from the line's edges.
  # ipv6.dst is ALWAYS empty for an IPv4 packet (and ip.dst always empty for
  # an IPv6 one), so tshark's real tab-separated output for a blocked IPv4
  # TCP packet is shaped like "172.18.0.2\t\t8080\t" — read with
  # IFS=$'\t' collapses the doubled tab into ONE delimiter and drops the
  # trailing one, yielding dst4=172.18.0.2 dst6=8080 (the PORT, misplaced)
  # tcp_port="" udp_port="". The next line's `[[ -z "$dst" || -z "$port" ]]
  # && continue` then silently discarded EVERY blocked packet, always — this
  # shipped and was only found by tests/integration/cases/040-*.sh asserting
  # a real row, not by any check of whether the daemon merely started. "|"
  # cannot occur in an IP literal, a port number, or a DNS label, so it is
  # not IFS whitespace and empty fields are preserved as empty positions
  # instead of being collapsed away. Do NOT revert this to a tab separator —
  # it looks like a harmless cosmetic choice and is actually load-bearing.
  (
    tshark -i "nflog:$nflog_group" -l -n \
      -T fields -E "separator=|" -e ip.dst -e ipv6.dst -e tcp.dstport -e udp.dstport \
      2>&"$fd_nflog_err" | \
    while IFS='|' read -r dst4 dst6 tcp_port udp_port; do
      local dst="${dst4:-$dst6}"
      local port="${tcp_port:-$udp_port}"
      [[ -z "$dst" || -z "$port" ]] && continue
      local proto="TCP"
      [[ -n "$udp_port" && -z "$tcp_port" ]] && proto="UDP"
      ts="$(date -u '+%Y-%m-%dT%H:%M:%S')"
      log_blocked "$ts" "$proto" "$dst" "$port"
    done
  ) &
}

init_output_files
start_dns_map_builder
start_blocked_watcher

printf 'Blocked traffic capture started → %s\n' "$capture_dir"
if [[ "$self_healing" == "1" ]]; then
  printf '  self-healing: ON (exact + wildcard domain matching)\n'
  if (( ${#trusted_ns[@]} )); then
    printf '  answers trusted from nameserver(s): %s\n' "$(printf '%s\n' "${!trusted_ns[@]}" | LC_ALL=C sort | tr '\n' ' ' | sed 's/ $//')"
  else
    printf '  answers trusted from nameserver(s): none (only what the resolver answers when a packet is dropped counts)\n'
  fi
else
  printf '  self-healing: OFF (logging only)\n'
fi
printf '  blocked.log         — full timestamped log\n'
printf '  blocked-domains.txt — copy-paste to allowlist-domains.txt\n'
printf '  blocked-ips.txt     — copy-paste to allowlist-cidrs.txt\n'
