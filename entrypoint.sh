#!/usr/bin/env bash
set -euo pipefail

# container.env is the project's APPLICATION environment, and whoever can commit to
# the project writes it — yet `docker run --env-file` hands it to this ROOT process,
# where XTABLES_LIBDIR would choose the plugins iptables loads and ALLOWLIST_CIDRS_FILE
# the firewall's own allowlist. sandbox.sh names every key it passed from the file in
# AI_CONTAINER_ENV_KEYS; they are set aside here, before anything below reads the
# environment, and handed back only to processes that run as the sandbox user
# (as_sandbox_user, and the final shell). What acts before this line can — the
# loader, env(1)'s PATH search for bash, bash's own start-up — sandbox.sh refuses
# outright (sandbox.sh: container_env_filter()).
# Every name here starts _aice_, which sandbox.sh refuses from container.env: a
# key named like a variable of this function (k, set, app_env…) would otherwise
# be unset in its place — aborting the entrypoint under set -u, leaving the key
# in root's environment, or emptying what was stashed. The list is split by
# parameter expansion, not `read` (which a TMOUT key would time out) nor an
# unquoted word list (which would glob, letting a file name a key). `unset -v`,
# because a bare unset of a name with no variable removes a FUNCTION of that
# name. A name bash will not unset (readonly, such as PPID) holds bash's value,
# not the file's, and is left alone.
_aice_app_env=()
stash_app_env() {
  local _aice_rest="${AI_CONTAINER_ENV_KEYS:-}" _aice_k _aice_v _aice_set
  while [[ -n "$_aice_rest" ]]; do
    _aice_k="${_aice_rest%% *}"
    if [[ "$_aice_rest" == *' '* ]]; then _aice_rest="${_aice_rest#* }"; else _aice_rest=""; fi
    [[ "$_aice_k" =~ ^[A-Za-z_][A-Za-z0-9_]*$ && "$_aice_k" != _aice_* ]] || continue
    _aice_set=0; _aice_v=""
    if [[ -n "${!_aice_k+x}" ]]; then _aice_set=1; _aice_v="${!_aice_k}"; fi
    unset -v "$_aice_k" 2>/dev/null || continue
    if (( _aice_set )); then _aice_app_env+=("$_aice_k=$_aice_v"); fi
  done
  unset AI_CONTAINER_ENV_KEYS
}
stash_app_env

# Every user-level step before the final capsh starts with NET_ADMIN and NET_RAW
# gone from its bounding set and no_new_privs set. What such a step starts — a
# setsid daemon escapes its timeout — lives on into the session, and with the
# full bounding set a setuid-root or file-capability binary could hand those
# capabilities back (bugs review RT-8). Root drops them; runuser then switches
# user as before. The agent shell itself starts with no_new_privs too — each
# mode's `exec capsh` passes --no-new-privs — so no setuid-root binary the image
# ships can make it euid 0, which could rewrite the root-owned allowlist the
# refresh loop reloads (RT-10).
_user_step=(setpriv '--bounding-set=-net_admin,-net_raw' --no-new-privs --)

# runuser … -- <command> as the sandbox user, with container.env given back.
# The values go through a pipe on descriptor 3, never as arguments: runuser stays
# until the command ends, minutes for a first Ruby, and on a Linux host every user
# reads its arguments with `ps` (bugs review RT-24). Nor in runuser's environment,
# since it is root and a key of container.env must reach no root process. A bash on
# the user's side reads them, closes the descriptor, so that nothing a step leaves
# running keeps it, and becomes env, which becomes the command. The leading `--`
# keeps the list from being empty, which printf would send as one empty name.
as_sandbox_user() {
  { printf '%s\0' -- ${_aice_app_env[@]+"${_aice_app_env[@]}"} \
      | "${_user_step[@]}" runuser -u "$sandbox_user" -- bash -c \
          'mapfile -d "" -t _aice_e <&3; exec 3<&-; exec env "${_aice_e[@]}" "$@"' bash "$@" 3<&0 <&4 4<&-
  } 4<&0
}

mode="${DEV_CONTAINER_MODE:-restricted}"
domains_file="${ALLOWLIST_DOMAINS_FILE:-/tmp/allowlist-domains.txt}"
cidrs_file="${ALLOWLIST_CIDRS_FILE:-/tmp/allowlist-cidrs.txt}"
ipv4_set_name="${ALLOWLIST_IPV4_SET:-allowed_ipv4}"
ipv6_set_name="${ALLOWLIST_IPV6_SET:-allowed_ipv6}"
capture_dir="${DISCOVERY_CAPTURE_DIR:-/workspace/.agent-discovery}"
capture_enabled="${DISCOVERY_CAPTURE_ENABLED:-1}"
blocked_capture_dir="${BLOCKED_CAPTURE_DIR:-/workspace/.agent-blocked}"
blocked_capture_enabled="${BLOCKED_CAPTURE_ENABLED:-1}"
sandbox_user="${SANDBOX_USER:-user}"

# Install/refresh agent skills for the enabled AI agents, as the sandbox user.
# Offline and non-fatal — never blocks container start.
run_agent_skill_install() {
  [[ -x /usr/local/bin/install-agent-skills.sh ]] || return 0
  as_sandbox_user \
    env AI_AGENTS_ENABLED="${AI_AGENTS_ENABLED:-}" \
    bash /usr/local/bin/install-agent-skills.sh || true
}

# The launch's /var/tmp folder, and the pruning of old ones (var-tmp volume
# design, steps 1 to 3). /var/tmp is a per-group Docker volume the launcher
# mounts, so the host cannot make a folder in it (not on a Mac); this step does,
# and prunes, in the container's own start-up.
#  1. As root, only when the launcher passed AI_AGENT_TMP_RUNNING (so /var/tmp
#     is the volume): make the mount's top folder root:root 1777. Only that
#     folder, a mount point nothing in the container can swap, never anything in
#     it. A fresh volume first mounted here is so already, by Docker's copy of the
#     image's own /var/tmp (measured). The reset is for the rest: Docker copies
#     nothing into a volume something else wrote into first, whose top folder
#     stays root's 0755, and the copy of an old .var-tmp an earlier launcher
#     printed (`cp -a /src/. /dst/`) gave the top folder that folder's mode and
#     owner, whatever they were. Either can close it to the agent (case 525
#     closes it so). Without the variable (an older launcher, /var/tmp a host
#     bind) nothing runs: chowning a host folder to root would lock the user out
#     of it.
#  2. As the sandbox user, with `env -i` and a fixed PATH, not container.env
#     (hence runuser here and not as_sandbox_user, which gives it back):
#     agent-tmp.sh prunes old folders and makes this launch's own.
#  3. If that failed, unset AI_AGENT_TMPDIR so the shell keeps /tmp rather than
#     use a folder this start-up did not make. The start is never refused over
#     this.
# AI_AGENT_TMP_RUNNING is the launcher's list of running containers' folders,
# unset afterwards too. Both are unset in this process's tree only, which the
# agent's shell is part of. A `docker exec` session gets the container's
# configured environment, both included even after a failure, and its login
# shell takes the folder if it exists and that session's user can write and
# enter it (the profile script's rule, in the Dockerfile).
setup_agent_tmp() {
  [[ -n "${AI_AGENT_TMP_RUNNING+x}" ]] || return 0
  local slot=""
  [[ "${AI_AGENT_TMPDIR:-}" == /var/tmp/* ]] && slot="${AI_AGENT_TMPDIR#/var/tmp/}"
  chown root:root /var/tmp 2>/dev/null || true
  chmod 1777 /var/tmp 2>/dev/null || true
  "${_user_step[@]}" runuser -u "$sandbox_user" -- \
    env -i PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin \
    bash /usr/local/bin/agent-tmp.sh /var/tmp "$slot" "$AI_AGENT_TMP_RUNNING" || unset AI_AGENT_TMPDIR
  unset AI_AGENT_TMP_RUNNING
  return 0
}

# ~/.rvm is a docker NAMED VOLUME for named groups, and Docker creates a fresh one
# root-owned: it only copies ownership from the image for a path the image already
# contains, and /home/<user> is created at runtime. Without a chown of its top
# folder the sandbox user cannot even open the reconcile lock. setup_sandbox_user's
# `find "$home_dir" -xdev -exec chown` gives it one already: -xdev stops find
# descending into a mount, not visiting the mount point (measured; case
# 630-rvm-volume-writable). This is kept as a second provider of that effect, and
# the case asserts the effect, its mutation removing both. Non-recursive on purpose —
# rvm creates everything beneath as that user, and a seeded volume already carries
# the right ownership below the root.
chown_rvm_root() {
  [[ -n "${RUBY_VERSIONS:-}" ]] || return 0
  local d="/home/$sandbox_user/.rvm"
  [[ -d "$d" ]] || return 0
  chown "${SANDBOX_UID:-1000}:${SANDBOX_GID:-1000}" "$d" 2>/dev/null || true
}

# Bootstrap/reconcile the per-user rvm (~/.rvm, group-mounted) as the sandbox
# user. Offline-tolerant, non-fatal — never blocks container start.
run_ruby_reconcile() {
  [[ -n "${RUBY_VERSIONS:-}" ]] || return 0
  [[ -x /usr/local/bin/rvm-reconcile.sh ]] || return 0
  as_sandbox_user \
    env HOME="/home/$sandbox_user" RUBY_VERSIONS="${RUBY_VERSIONS}" \
    bash /usr/local/bin/rvm-reconcile.sh || true
}

# Expose the default Ruby on the global PATH (/usr/local/bin) so non-interactive,
# non-login shells resolve ruby/gem/bundle without sourcing rvm. Runs as ROOT (this
# writes /usr/local/bin) AFTER run_ruby_reconcile has set the default; its probes of
# what it links run as the sandbox user, because ~/.rvm is the agent's (RT-1). Non-fatal.
link_default_ruby() {
  [[ -n "${RUBY_VERSIONS:-}" ]] || return 0
  [[ -x /usr/local/bin/link-default-ruby.sh ]] || return 0
  env RUBY_VERSIONS="${RUBY_VERSIONS}" \
    bash /usr/local/bin/link-default-ruby.sh "/home/$sandbox_user" /usr/local/bin "$sandbox_user" || true
}

# android-sdk=ON (sandbox.sh sets ANDROID_HOME only then, and only on x86-64):
# the group's Android SDK volume at ~/Android/Sdk. Docker makes a fresh volume's
# mount point, and the ~/Android above it, root's; hand both to the agent, as
# chown_rvm_root does ~/.rvm. Non-recursive: the reconcile writes everything below
# as the agent.
# Root, in a home the agent writes: called BEFORE any step that runs agent code
# (the rvm reconcile sources ~/.rvm/scripts/rvm), never touching a link (-h,
# and nothing at all when ~/Android or ~/Android/Sdk is one). Run later, or
# following links, it would chown wherever the agent had pointed ~/Android —
# /usr/local/bin, whose scripts root runs (final review, 2026-12-11).
chown_android_sdk_root() {
  [[ -n "${ANDROID_HOME:-}" ]] || return 0
  local d="/home/$sandbox_user/Android/Sdk"
  [[ ! -L "${d%/*}" && ! -L "$d" && -d "$d" ]] || return 0
  chown -h "${SANDBOX_UID:-1000}:${SANDBOX_GID:-1000}" "$d" "${d%/*}" 2>/dev/null || true
}

# Install the command-line tools, licences, platform-tools and the configured
# packages into the volume, as the sandbox user (android-sdk-reconcile.sh).
# Offline-tolerant, non-fatal — never blocks container start.
run_android_sdk_reconcile() {
  [[ -n "${ANDROID_HOME:-}" ]] || return 0
  [[ -x /usr/local/bin/android-sdk-reconcile.sh ]] || return 0
  as_sandbox_user \
    env HOME="/home/$sandbox_user" ANDROID_HOME="${ANDROID_HOME}" AI_ANDROID_SDK_PACKAGES="${AI_ANDROID_SDK_PACKAGES:-}" \
    bash /usr/local/bin/android-sdk-reconcile.sh || true
}

# _link_android_sdk_bins <sdk> <bin-dir>: put sdkmanager, avdmanager, android
# (the "Android CLI" of command-line tools 24.0, `android sdk` replacing
# sdkmanager) and adb on <bin-dir>, each only when installed, so non-login
# shells find them (spec D3). Launchers, not symlinks: 24.0's sdkmanager finds
# the SDK from the path it was run by, and run through a symlink it fails with
# "Could not determine SDK root" (measured 2026-12-11), so each launcher runs
# its tool by the tool's own path. A real directory in the way is left alone.
_link_android_sdk_bins() {
  local sdk="$1" dest="$2" pair b target tmp
  [[ "$sdk" != *"'"* ]] || return 0
  for pair in cmdline-tools/latest/bin/sdkmanager cmdline-tools/latest/bin/avdmanager cmdline-tools/latest/bin/android platform-tools/adb; do
    b="${pair##*/}"; target="$sdk/$pair"; tmp="$dest/.$b.android-sdk.tmp"
    [[ -x "$target" && ! -d "$target" ]] || continue
    [[ -d "$dest/$b" && ! -L "$dest/$b" ]] && continue
    if printf '#!/bin/sh\nexec '"'"'%s'"'"' "$@"\n' "$target" > "$tmp" 2>/dev/null \
       && chmod 755 "$tmp" && mv -f "$tmp" "$dest/$b"; then :; else rm -f "$tmp"; fi
  done
  return 0
}

# As root, after the reconcile: the SDK's tools on /usr/local/bin. Non-fatal.
link_android_sdk() {
  [[ -n "${ANDROID_HOME:-}" ]] || return 0
  _link_android_sdk_bins "$ANDROID_HOME" /usr/local/bin
}

# Bootstrap/reconcile the enabled agent-tier tools into the group-mounted ~/.ai-tools
# as the sandbox user. Offline-tolerant, non-fatal — never blocks container start.
run_agent_tools_reconcile() {
  [[ -n "${AI_RUNTIME_TOOLS:-}" ]] || return 0
  [[ -x /usr/local/bin/agent-tools-reconcile.sh ]] || return 0
  as_sandbox_user \
    env HOME="/home/$sandbox_user" AI_RUNTIME_TOOLS="${AI_RUNTIME_TOOLS}" \
    bash /usr/local/bin/agent-tools-reconcile.sh || true
}

# Expose the enabled agent tools on the global PATH (/usr/local/bin) for non-interactive,
# non-login shells. Runs as ROOT AFTER run_agent_tools_reconcile. Non-fatal.
link_agent_tools() {
  [[ -n "${AI_RUNTIME_TOOLS:-}" ]] || return 0
  [[ -x /usr/local/bin/link-agent-tools.sh ]] || return 0
  env AI_RUNTIME_TOOLS="${AI_RUNTIME_TOOLS}" \
    bash /usr/local/bin/link-agent-tools.sh "/home/$sandbox_user" || true
}

# Start the in-container database servers sandbox.conf enabled (AI_SERVICES).
# `prepare` runs as ROOT and creates directories and hands them to the sandbox
# user; `start` runs as the sandbox user, so no server process is ever root. Both
# are non-fatal: a server that fails to start must not cost the user their shell.
# The runner's path is fixed on purpose: no project data file may choose what
# root executes. For the same reason root's prepare starts from an EMPTY
# environment (env -i) holding only a fixed PATH, AI_SERVICES and
# SANDBOX_UID/GID: an adapter reads its own knobs in prepare too (the postgres
# one runs "<lib root>/<major>/bin/postgres --version" and chowns its socket
# directory), so stripping a named few would leave every knob added later
# reaching root — container.env is set aside from root already (stash_app_env),
# and prepare does not depend on that alone. `start` runs as the sandbox user
# with container.env given back, since it needs its POSTGRES_* — minus the
# runner's test-only path overrides, which `env -u` drops after they are given,
# so prepare and start agree on the directories.
run_services() {
  [[ -n "${AI_SERVICES:-}" ]] || return 0
  [[ -x /usr/local/bin/start-services.sh ]] || return 0
  env -i PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin \
    AI_SERVICES="$AI_SERVICES" SANDBOX_UID="${SANDBOX_UID:-1000}" SANDBOX_GID="${SANDBOX_GID:-1000}" \
    /usr/local/bin/start-services.sh prepare || true
  as_sandbox_user env -u AI_SERVICES_DIR -u AI_SERVICES_STATE_ROOT -u AI_SERVICES_LOG_ROOT \
    /usr/local/bin/start-services.sh start || true
}

# Bring the container's own copies of the user's repositories up to date, as the
# sandbox user, with its logins and within the mode's network rules. The launcher
# passes AI_CONTAINER_COPIES, one path per line, when the container works in copies;
# without it nothing runs. Non-fatal, and the fetch has a time limit.
run_copies_refresh() {
  [[ -n "${AI_CONTAINER_COPIES:-}" ]] || return 0
  [[ -x /usr/local/bin/copies-refresh.sh ]] || return 0
  as_sandbox_user \
    env HOME="/home/$sandbox_user" AI_CONTAINER_COPIES="${AI_CONTAINER_COPIES}" \
    bash /usr/local/bin/copies-refresh.sh || true
}

# Create the sandbox user at startup with the host user's name, UID, and GID so
# that files in bind-mounted volumes (/workspace and its sub-mounts) are accessible
# without any chown. useradd -m creates the home directory with correct ownership.
# useradd warns for EVERY macOS host user:
#
#   useradd warning: ivan's uid 502 outside of the UID_MIN 1000 and UID_MAX 60000 range.
#
# macOS starts human UIDs at 501; shadow-utils expects 1000+. Matching the host
# UID is the ENTIRE POINT of this design — it is what makes bind-mounted files
# writable without a chown — so that line describes the feature working, and it
# is one of the first things a new user sees on every single start.
#
# Dropped BY PATTERN, not by silencing the command: every other line of stderr
# is passed through and the exit status is preserved, because a useradd that
# genuinely fails must still say so and still stop the start.
useradd_matching_host_uid() {
  local err rc=0
  # useradd writes nothing to stdout, so capturing stderr alone loses nothing.
  err="$(useradd "$@" 2>&1 >/dev/null)" || rc=$?
  if [[ -n "$err" ]]; then
    grep -v 'outside of the UID_MIN' <<<"$err" >&2 || true
  fi
  return "$rc"
}

setup_sandbox_user() {
  local uid="${SANDBOX_UID:-1000}"
  local gid="${SANDBOX_GID:-1000}"
  local username="${SANDBOX_USER:-user}"
  local groupname="${SANDBOX_GROUP:-user}"

  # Create group only if the GID is not yet known; fall back to a synthetic name
  # if the requested group name is already taken by a different GID.
  if ! getent group "$gid" &>/dev/null; then
    if getent group "$groupname" &>/dev/null; then
      groupname="sandbox_${gid}"
    fi
    groupadd -g "$gid" "$groupname"
  fi

  # Create or adopt the user for this UID.
  if getent passwd "$uid" &>/dev/null; then
    # UID already exists (e.g. ubuntu:24.04 ships 'ubuntu' at UID 1000).
    # Rename it to the desired username so $HOME paths align with bind-mount targets.
    local current_name
    current_name="$(getent passwd "$uid" | cut -d: -f1)"
    if [[ "$current_name" != "$username" ]]; then
      if getent passwd "$username" &>/dev/null; then
        username="sandbox_${uid}"
      fi
      # Rename without -m: the home dir may already exist as a Docker bind-mount
      # target; usermod -m refuses to move into an existing directory.
      usermod -l "$username" -d "/home/$username" -g "$gid" "$current_name"
    fi
  else
    # UID is new — create the user without a home dir; we set it up below.
    if getent passwd "$username" &>/dev/null; then
      username="sandbox_${uid}"
    fi
    useradd_matching_host_uid -M -s /bin/bash -u "$uid" -g "$gid" -d "/home/$username" "$username"
  fi

    # Ensure the home directory exists with skel defaults and correct ownership.
  # cp -rn (no-clobber) won't overwrite bind-mounted subdirectories like .ssh.
  # chown uses -xdev to recurse fully without crossing into bind-mounted volumes.
  local home_dir="/home/$username"
  mkdir -p "$home_dir"
  cp -rn /etc/skel/. "$home_dir/" 2>/dev/null || true
  # Recursively chown only the container's own filesystem, skipping bind-mounted
  # volumes (.ssh, .copilot, .config/gh, .local/share/kiro-cli, etc.) by using
  # -xdev to stay on the same filesystem as $home_dir.
  chown "$uid:$gid" "$home_dir"
  find "$home_dir" -xdev -exec chown "$uid:$gid" {} + 2>/dev/null || true

  sandbox_user="$(getent passwd "$uid" | cut -d: -f1)"
  refuse_root_identity "$sandbox_user"
  trust_repositories_for_sandbox_user
}

# git refuses a repository another user owns ("detected dubious ownership"), and
# on Colima a host bind's mount root shows as owned by root in here, so git
# refused every command in a host-path primary. Trust every repository for the
# SANDBOX USER ONLY, in its own global config. Never in the image's system
# config: root reads that too, and root's git would then run what an agent wrote
# into a repository's .git/config (core.fsmonitor, a hook) the first time a
# `docker exec` as root, docker's default here, ran git in it. That is root with
# the container's NET_ADMIN, which can lift the firewall.
#
# ~/.config/git/config, not ~/.gitconfig: that one is the host's, mounted
# read-only. Written AS the user, so root never writes into a directory the
# agent owns. A failure costs git on Colima, not the start. Case 315 asserts both.
trust_repositories_for_sandbox_user() {
  # shellcheck disable=SC2016  # expanded by the user's shell, with its HOME
  as_sandbox_user sh -c 'mkdir -p "$HOME/.config/git" &&
    git config --file "$HOME/.config/git/config" --replace-all safe.directory "*"' \
    || printf 'WARNING: could not set safe.directory for %s; git may refuse a mounted repository\n' "$sandbox_user" >&2
}

# /workspace is an in-image umbrella directory (root-owned by default) onto which
# repos, extra mounts, the vault, and the output dirs are mounted as subdirs. Make
# the umbrella root itself writable by the sandbox user so it can cd/create there;
# sub-mounts under it carry their own ownership and are untouched (no -R).
chown_workspace_root() {
  mkdir -p /workspace
  chown "${SANDBOX_UID:-1000}:${SANDBOX_GID:-1000}" /workspace 2>/dev/null || true
}

apply_restricted_firewall() {
  /usr/local/bin/refresh-ipset-allowlist.sh \
    "$domains_file" \
    "$cidrs_file" \
    "$ipv4_set_name" \
    "$ipv6_set_name"

  iptables -F OUTPUT
  iptables -P OUTPUT DROP
  iptables -A OUTPUT -m conntrack --ctstate ESTABLISHED,RELATED -j ACCEPT
  iptables -A OUTPUT -o lo -j ACCEPT
  iptables -A OUTPUT -p udp --dport 53 -j ACCEPT
  iptables -A OUTPUT -p tcp --dport 53 -j ACCEPT
  iptables -A OUTPUT -m set --match-set "$ipv4_set_name" dst -j ACCEPT
  # What the refresh's lookups returned, or self-healing admitted, in the last
  # hour; the refresh above made this set and keeps it for that hour (#464):
  # refresh-ipset-allowlist.sh: `recent_seconds=3600`
  iptables -A OUTPUT -m set --match-set "${ipv4_set_name}_recent" dst -j ACCEPT
  # Send blocked packets to userspace via NFLOG so capture-blocked-traffic.sh
  # can read them with tshark.  The classic LOG target writes to the kernel ring
  # buffer (dmesg), but many environments — notably WSL2 with the nf_tables
  # backend — silently drop those messages.  NFLOG works everywhere.
  iptables -A OUTPUT -j NFLOG --nflog-prefix "BLOCKED" --nflog-group 100

  # IPv6 firewall — some WSL2 / container kernels lack ip6table_filter; skip gracefully.
  if ip6tables -F OUTPUT 2>/dev/null; then
    ip6tables -P OUTPUT DROP
    # Neighbour discovery: the solicitation (135) the kernel sends to find a
    # neighbour's link-layer address, and the advertisement (136) it answers
    # one with (RFC 4890). Conntrack leaves them untracked, and a solicitation
    # goes to a multicast address in no allowlist set, so without these no IPv6
    # address was reachable, allowlisted or not (issue #472). Only the kernel
    # sends them: the agent has no CAP_NET_RAW, and an unprivileged ICMPv6
    # socket refuses any type but an echo request. Before the drop below,
    # because duplicate address detection solicits from the unspecified
    # address. Not router solicitation (133): Docker assigns IPv6 addresses
    # itself, and a router's periodic advertisements arrive without one.
    ip6tables -A OUTPUT -p ipv6-icmp --icmpv6-type 135 -j ACCEPT
    ip6tables -A OUTPUT -p ipv6-icmp --icmpv6-type 136 -j ACCEPT
    # A process with no privilege can send IPv6 from an address that is not
    # this container's (IPV6_FREEBIND; IPv4 refuses it, measured as uid 1000):
    # it could forge a nameserver's answer to the lookups whose addresses go
    # into the _recent set for an hour (issue #464), or an echo request to an
    # allowlisted host, whose reply, the agent's payload, goes to the address
    # it forged (issue #472). Before the loopback rule and any conntrack entry
    # the agent made, either of which would let one through.
    ip6tables -A OUTPUT -m addrtype ! --src-type LOCAL -j DROP
    ip6tables -A OUTPUT -m conntrack --ctstate ESTABLISHED,RELATED -j ACCEPT
    ip6tables -A OUTPUT -o lo -j ACCEPT
    ip6tables -A OUTPUT -p udp --dport 53 -j ACCEPT
    ip6tables -A OUTPUT -p tcp --dport 53 -j ACCEPT
    ip6tables -A OUTPUT -m set --match-set "$ipv6_set_name" dst -j ACCEPT
    ip6tables -A OUTPUT -m set --match-set "${ipv6_set_name}_recent" dst -j ACCEPT
    ip6tables -A OUTPUT -j NFLOG --nflog-prefix "BLOCKED" --nflog-group 100
  # ALLOW_IPV6_BYPASS=1 hides the whole warning, as it says and AGENTS.md says:
  # it hid only the hint under the box (bugs review RT-23).
  elif [[ "${ALLOW_IPV6_BYPASS:-0}" != "1" ]]; then
    printf '╔══════════════════════════════════════════════════════════════════╗\n' >&2
    printf '║  WARNING: ip6tables not available — IPv6 egress is UNRESTRICTED  ║\n' >&2
    printf '║  The firewall only covers IPv4. Any IPv6-capable destination     ║\n' >&2
    printf '║  can be reached without restriction.                             ║\n' >&2
    printf '║  To suppress: set ALLOW_IPV6_BYPASS=1                            ║\n' >&2
    printf '╚══════════════════════════════════════════════════════════════════╝\n' >&2
    printf 'Hint: set ALLOW_IPV6_BYPASS=1 to acknowledge this and hide the warning.\n' >&2
  fi

  # Background ipset refresh: runs as root, retains NET_ADMIN after exec capsh below.
  (
    while sleep 60; do
      /usr/local/bin/refresh-ipset-allowlist.sh \
        "$domains_file" \
        "$cidrs_file" \
        "$ipv4_set_name" \
        "$ipv6_set_name" || \
        printf 'WARNING: ipset refresh failed at %s — using stale allowlist\n' "$(date -u '+%Y-%m-%dT%H:%M:%S')" >&2
    done
  ) &
}

apply_discovery_firewall() {
  iptables -F OUTPUT
  iptables -P OUTPUT ACCEPT

  ip6tables -F OUTPUT 2>/dev/null || true
  ip6tables -P OUTPUT ACCEPT 2>/dev/null || true

  if [[ "$capture_enabled" == "1" ]]; then
    /usr/local/bin/capture-agent-destinations.sh start "$capture_dir"
    local host_workspace="${HOST_WORKSPACE_DIR:-\$(pwd)}"
    printf 'Discovery capture started in %s\n' "$capture_dir"
    printf 'When done, exit the container (Ctrl+D). The pcap file persists on the host.\n'
    printf 'Then, ON THE HOST, in %s:\n' "$host_workspace"
    printf '  ./extract-discovery.sh             # hostname lists + what this image would block\n'
    printf '  ./extract-discovery.sh --clean     # ... and delete the pcap once extracted\n'
    printf '  ./extract-discovery.sh --discard   # drop the capture without extracting it\n'
    printf 'That script ships beside sandbox.sh. If you launched from somewhere it is not:\n'
    printf '  docker run --rm --entrypoint capture-agent-destinations.sh \\\n'
    printf '    -v "%s:/workspace" %s extract %s\n' "$host_workspace" "${IMAGE_NAME:-ai-sandbox}" "$capture_dir"
  fi
}

# Refuse to start if a launcher mount is not the directory sandbox.sh resolved.
# sandbox.sh records each launcher overlay/pin source's device:inode and its
# destination in /run/ai-launcher/manifest, mounted read-only from a directory
# only that launch could reach. A concurrent container sharing a writable tree
# could swap a mount's SOURCE for a symlink between sandbox.sh's scan and the
# moment Docker resolved it, so this new container would have mounted an
# arbitrary host path — writable, for a pin. Re-checking here, as root and
# before the agent shell exists, closes that window: a swapped mount lands on a
# different inode (verified), so its device:inode no longer matches.
#
# The verify directory is itself the anchor: AI_LAUNCHER_ANCHOR is its own
# device:inode as sandbox.sh saw it. If that does not survive the mount, this
# filesystem does not preserve device:inode across a bind (the file sharing of a
# Mac does not). Then each mount is checked by when it was last changed (ctime),
# if that survives to the nanosecond, as the manifest's own shows:
# /run/ai-launcher/times. One is what the launch looked at when its own time is
# the one written down, or that of one of the things in it: in an honest folder
# somebody can make a file before docker mounts it. Nobody can set such a time, and
# to move or link a file changes it. So a container cannot bring it about that a
# folder which it can only read shows a time written down for another one. With two
# folders in which it can write it can: moving a file from one to the other can give
# both the same time. Docker Desktop on a Mac passes the inode on as it is, though not the
# device (measured on 4.103.0). So where that of the verify directory arrives, each mount
# from the same disk has to have its own inode besides; a single file only where that of the
# manifest arrives as well (AI_LAUNCHER_LIST), since another file sharing could differ in
# that. For a mount from another disk nobody has seen whether it does.
# Not by when it was made: on a Mac an older date takes that back, from inside a
# container, too (measured on Colima), so a container could give one of its own the
# time of a folder that it can only read, and have that one mounted in its place.
# A change is seen here up to a second late, so there is a second look before a
# refusal. If no such time survives, no mount here can be checked — say so and
# skip, rather than refuse every launch. Nothing an agent writes can reach this: the
# manifest and the anchor come from sandbox.sh's own -v/-e, not container.env.
# launcher_only_mounts <folder>: whether nothing is in it but what the launcher has mounted there, by the list of
# times: for one that has nothing else to be known by.
launcher_only_mounts() (
  declare -A mounts=()
  { LC_ALL=C IFS= read -r -d '' _ && while LC_ALL=C IFS= read -r -d '' _ && LC_ALL=C IFS= read -r -d '' _ && LC_ALL=C IFS= read -r -d '' at; do mounts["=$at"]=1; done; } < /run/ai-launcher/times
  [[ -d "$1" && -r "$1" && -x "$1" ]] || exit 1
  shopt -s dotglob nullglob
  for at in "$1"/*; do [[ -n "${mounts["=$at"]:-}" ]] || exit 1; done
)
verify_launcher_mounts() {
  [[ -n "${AI_LAUNCHER_ANCHOR:-}" ]] || return 0
  # sandbox.sh passes the anchor only together with the manifest mount, so a
  # manifest this cannot read is a check that cannot run, never one with nothing
  # to do: said, like the non-preserving case below, not skipped in silence.
  # Seen under SELinux with SELINUX_LABEL=keep, where a confined container
  # cannot read the verify directory unless ~/.ai-containers is labelled for
  # containers. -r, not -f: a manifest that exists but cannot be read passed -f,
  # and the loop's redirect below then failed, which under set -e ended the
  # entrypoint with a bare "Permission denied".
  if [[ ! -r /run/ai-launcher/manifest ]]; then
    printf 'NOTE: launcher mounts are not verified against a concurrent-container swap: /run/ai-launcher/manifest cannot be read (on an SELinux host with SELINUX_LABEL=keep, label ~/.ai-containers for containers; see docs/troubleshooting.md).\n' >&2
    return 0
  fi
  local got dev ino dst shown bad=0 by="" want untold=0 when things thing again waited="" files="" number
  local -A numbers=()
  got="$(stat -c '%d:%i' /run/ai-launcher 2>/dev/null || true)"
  if [[ "$got" == "$AI_LAUNCHER_ANCHOR" ]]; then by="numbers"
  elif [[ -r /run/ai-launcher/times ]]; then
    LC_ALL=C IFS= read -r -d '' want < /run/ai-launcher/times || want=""
    got="$(LC_ALL=C stat -c '%.9Z' /run/ai-launcher/manifest 2>/dev/null || true)"
    if [[ "$want" =~ ^[1-9][0-9]*\.[0-9]{9}$ && "$got" == "$want" ]]; then by="times"; fi
    got="$(stat -c '%d:%i' /run/ai-launcher 2>/dev/null || true)"
    if [[ -n "$by" && -n "$got" && "${got#*:}" == "${AI_LAUNCHER_ANCHOR#*:}" ]]; then
      while LC_ALL=C IFS= read -r -d '' dev && LC_ALL=C IFS= read -r -d '' ino && LC_ALL=C IFS= read -r -d '' dst; do
        [[ "$dev" != "${AI_LAUNCHER_ANCHOR%%:*}" ]] || numbers["=$dst"]="$ino"
      done < /run/ai-launcher/manifest
      got="$(stat -c '%d:%i' /run/ai-launcher/manifest 2>/dev/null || true)"
      [[ -z "${AI_LAUNCHER_LIST:-}" || "${got#*:}" != "$AI_LAUNCHER_LIST" ]] || files=1
    fi
  fi
  if [[ -z "$by" ]]; then
    # Nothing to act on there: one line, not an alarm people learn to skip.
    printf 'NOTE: this filesystem does not preserve device/inode across a bind mount; launcher mounts are not verified against a concurrent-container swap.\n' >&2
    return 0
  fi
  {
  [[ "$by" == numbers ]] || LC_ALL=C IFS= read -r -d '' want   # the manifest's own, which held
  while :; do
    if [[ "$by" == numbers ]]; then
      LC_ALL=C IFS= read -r -d '' dev && LC_ALL=C IFS= read -r -d '' ino && LC_ALL=C IFS= read -r -d '' dst || break
      want="$dev:$ino"; got="$(stat -c '%d:%i' "$dst" 2>/dev/null || true)"
    else
      LC_ALL=C IFS= read -r -d '' when && LC_ALL=C IFS= read -r -d '' things && LC_ALL=C IFS= read -r -d '' dst || break
      number="${numbers["=$dst"]:-}"; [[ -n "$files" || -d "$dst" ]] || number=""
      if [[ "$when$things" == -- && -z "$number" ]]; then untold=$((untold + 1)); continue; fi
      want="last changed at $when"
      for again in 1 ""; do
        # No time is known, but the number is: then that decides.
        if [[ "$when$things" == -- ]]; then got="$want"; break; fi
        got="$(LC_ALL=C stat -c 'last changed at %.9Z' "$dst" 2>/dev/null || true)"
        [[ "$got" != "$want" ]] || break
        # Nothing was in it but mounts (sandbox.sh: `_launcher_entry()`). Where that is so here as well, it is that
        # one, or one that is as empty.
        if [[ "$things" == mounts ]] && launcher_only_mounts "$dst"; then got="$want"; break; fi
        for thing in ${things//,/ }; do   # their names have no space and no wildcard in them
          [[ "$thing" == ?*=?* && "$(LC_ALL=C stat -c '%.9Z' "$dst/${thing%=*}" 2>/dev/null || true)" == "${thing#*=}" ]] || continue
          got="$want"; break 2
        done
        [[ -z "$again" || -n "$waited" ]] || { sleep 2; waited=1; }   # once for all of them
      done
      if [[ "$got" == "$want" && -n "$number" ]]; then
        want="the number $number"; got="$(stat -c '%d:%i' "$dst" 2>/dev/null || true)"; got="the number ${got#*:}"
      fi
    fi
    if [[ "$got" != "$want" ]]; then
      # A destination holds directory names the agent chose, and this goes to
      # the terminal of the launch: rendered as sandbox.sh: `_term()` renders
      # them on the host, C0 and DEL, UTF-8's C1 controls and the bidi controls
      # each a ? (bugs review LNCH-33). In a subshell, for the C locale.
      shown="$(LC_ALL=C; s="$dst"; s="${s//[[:cntrl:]]/?}"; s="${s//$'\xc2'[$'\x80'-$'\x9f']/?}"
               s="${s//$'\xe2\x80'[$'\xaa'-$'\xae']/?}"; s="${s//$'\xe2\x81'[$'\xa6'-$'\xa9']/?}"; printf '%s' "$s")"
      printf 'ERROR: %s is not the directory it was checked as (expected %s, got %s).\n' "$shown" "$want" "${got:-none}" >&2
      bad=1
    fi
  done
  } < "/run/ai-launcher/$([[ "$by" == numbers ]] && echo manifest || echo times)"
  if (( untold )); then
    printf 'NOTE: %s of the launcher mounts are not verified against a concurrent-container swap: their disk does not say exactly when a folder was last changed.\n' "$untold" >&2
  fi
  if (( bad )); then
    printf 'ERROR: a launcher mount changed between the host scan and the mount — refusing to\n' >&2
    printf '       start. A container already running on an overlapping tree may have swapped\n' >&2
    printf '       it. Stop other containers on this workspace and relaunch.\n' >&2
    if [[ "$by" == times ]]; then
      printf '       If no other container runs: docs/troubleshooting.md, "is not the directory it was checked as".\n' >&2
    fi
    # Docker Desktop in WSL keeps where a path led when it first saw it, until it is restarted.
    if [[ "$(uname -r 2>/dev/null || true)" == *icrosoft* ]]; then
      printf '       With Docker Desktop, if it is refused again and no other container runs: restart Docker Desktop. It may\n' >&2
      printf '       still show what a link led to that was at this place before (docs/security.md, "Empty\n' >&2
      printf '       folders in .git with Docker Desktop and WSL").\n' >&2
    fi
    exit 1
  fi
}

# ~/.claude/sessions has to be the tmpfs of this container where the launcher gave it one
# (sandbox.sh: `AI_CLAUDE_SESSIONS=`). Docker sets a mount up where a link at its place leads.
# The launcher looks for one, but a container of the group that has no such mount itself can put
# a link there just after: to /tmp, say, which would be the agent's then, and with it the
# allowlist there that the refresh loop reads. So the kernel is asked, and once, where the mount
# landed: what stands at the path itself the same container can change between two looks at it.
verify_claude_sessions() {
  local LC_ALL=C at="${AI_CLAUDE_SESSIONS:-}" line where dev root here
  [[ -n "$at" ]] || return 0
  here="$(stat -c '%Hd:%Ld' "$at" 2>/dev/null || true)"   # of a link, its own
  # <id> <parent> <device> <root> <mount point> <options>... - <type> <source> <options>, with a
  # blank, a tab, a line feed and a backslash in a name as \040, \011, \012 and \134.
  while IFS= read -r line; do
    [[ "${line#* - }" == "tmpfs "* ]] || continue
    read -r _ _ dev root where _ <<<"$line"
    # The container's own is mounted from its top. Where the group lies on a tmpfs of the host,
    # what is mounted from it is of this type as well, but from a folder in it.
    [[ "$root" == / ]] || continue
    where="${where//\\040/ }"; where="${where//\\011/$'\t'}"; where="${where//\\012/$'\n'}"
    where="${where//\\134/$'\\'}"   # last: what it makes is no escape
    if [[ "$where" == "$at" ]]; then return 0; fi
    # In a folder that ignores case the kernel names it as it is on the disk, Sessions say
    # (measured). It is that one where it lies in the same folder, and what is at the path has
    # its device number. The number alone says little: all that is mounted from a group on a
    # tmpfs has the same one, and so has a link that another container put at the path.
    if [[ "${where%/*}" == "${at%/*}" && "$dev" == "$here" ]]; then return 0; fi
  done < /proc/self/mountinfo
  printf 'ERROR: %s is not the folder of its own that the launcher gave this container; refusing\n' "$at" >&2
  printf '       to start. Another container of the group may have put a link in its place. Stop the\n' >&2
  printf '       containers of the group, remove .claude/sessions in the folder of the group on the\n' >&2
  printf '       host if it is a link, and launch again.\n' >&2
  exit 1
}

# The agent shell must not be root. capsh --user= drops every capability only on
# a switch FROM root to another user; 0 to 0 keeps DAC_OVERRIDE, KILL and the
# rest, and root owns the allowlist the refresh loop reloads every 60 s — two
# CIDRs written there would open all egress (bugs review ENV-4). sandbox.sh
# refuses such an identity; this catches a container started another way.
# Strictly numeric first, as sandbox.sh checks it, then compared as a number:
# useradd and getent parse ids their own way, so `+0` or ` 0` must not get past a
# check on the spelling. With a user name, the check is on what that user
# resolves to, after setup_sandbox_user made it.
refuse_root_identity() {
  local uid="${SANDBOX_UID:-1000}" gid="${SANDBOX_GID:-1000}"
  if [[ -n "${1:-}" ]]; then
    uid="$(id -u "$1" 2>/dev/null)" || uid=0
    gid="$(id -g "$1" 2>/dev/null)" || gid=0
  fi
  if [[ ! "$uid" =~ ^[0-9]{1,10}$ || ! "$gid" =~ ^[0-9]{1,10}$ ]] \
     || (( 10#$uid == 0 || 10#$gid == 0 || 10#$uid > 4294967294 || 10#$gid > 4294967294 )); then
    printf 'ERROR: the agent must not run as root: SANDBOX_UID/SANDBOX_GID must be numeric ids from 1 to\n' >&2
    printf '       4294967294 (got %q / %q); refusing to start.\n' "$uid" "$gid" >&2
    exit 1
  fi
}

verify_launcher_mounts
verify_claude_sessions
refuse_root_identity

case "$mode" in
  restricted)
    apply_restricted_firewall
    setup_sandbox_user
    chown_workspace_root

    printf '╔══════════════════════════════════════════════════════════════════╗\n'
    printf '║  NOTE: DNS (port 53) is unrestricted — all resolvers reachable. ║\n'
    printf '║  DNS tunneling is theoretically possible. For higher security,  ║\n'
    printf '║  add --dns 8.8.8.8 to the docker run command and restrict the   ║\n'
    printf '║  iptables DNS rules in entrypoint.sh to a specific resolver.    ║\n'
    printf '╚══════════════════════════════════════════════════════════════════╝\n'

    # Start the blocked-traffic capture daemon before dropping capabilities.
    # This process is forked here as root and retains CAP_NET_RAW after the exec below.
    if [[ "$blocked_capture_enabled" == "1" ]]; then
      mkdir -p "$blocked_capture_dir"
      /usr/local/bin/capture-blocked-traffic.sh \
        "$blocked_capture_dir" &
    fi

    # Hand control to the sandbox user with dangerous capabilities dropped.
    # Background processes forked above are unaffected by this exec and keep their capabilities.
    # In every mode the shell capsh starts as that user gives container.env back
    # (stash_app_env) and execs the login shell — after the switch, so no root
    # process ever holds it.
    setup_agent_tmp
    chown_rvm_root
    chown_android_sdk_root
    run_ruby_reconcile
    link_default_ruby
    run_android_sdk_reconcile
    link_android_sdk
    run_agent_tools_reconcile
    link_agent_tools
    run_agent_skill_install
    run_copies_refresh
    run_services

    exec capsh \
      --drop=cap_net_admin,cap_net_raw \
      --no-new-privs \
      --user="$sandbox_user" \
      -- -c 'exec env "$@" /bin/bash -l' bash ${_aice_app_env[@]+"${_aice_app_env[@]}"}
    ;;
  discovery)
    apply_discovery_firewall
    setup_sandbox_user
    chown_workspace_root

    # This is the only mode combining unrestricted egress with a pcap that
    # persists on the host after the container exits — say so plainly, the
    # same way restricted/open state their own risk, so a user cannot land
    # here without knowing traffic is both unfiltered and being recorded.
    printf '╔══════════════════════════════════════════════════════════════════╗\n'
    printf '║  DISCOVERY MODE: outbound network is UNRESTRICTED (no firewall,  ║\n'
    printf '║  no allowlist). ALL traffic is being captured to a pcap that     ║\n'
    printf '║  persists on the host after this container exits — a pcap can    ║\n'
    printf '║  contain sensitive material from this session.                   ║\n'
    printf '╚══════════════════════════════════════════════════════════════════╝\n'

    # Run the interactive shell as the sandbox user so that files created
    # during discovery (e.g. agent sessions in ~/.copilot, ~/.kiro, ~/.config/gh)
    # are owned by the sandbox UID/GID — not root. This prevents permission
    # errors when the container is later run in restricted mode.
    # The --drop below names only cap_net_admin, but the agent shell ends up with
    # NO capabilities at all: capsh --user= setuids from root, and the kernel
    # clears the permitted and effective sets on that transition unless
    # PR_SET_KEEPCAPS is set (capsh --keep=1, which is not used here). So
    # --drop=cap_net_admin and --drop=cap_net_admin,cap_net_raw are equivalent.
    #
    # This comment used to claim "NET_RAW is kept so the sandbox user can run
    # tcpdump if needed". That never worked, and keeping it would be the wrong
    # fix: the pcap daemon is started as ROOT (`capture-agent-destinations.sh start`), before the exec below,
    # so it retains its own capabilities and needs nothing from the agent shell.
    # Granting the agent raw-socket access to satisfy a comment would widen its
    # capability surface for a convenience nobody has asked for, in a mode that
    # already captures everything automatically. Case 230-discovery-drops-
    # capabilities asserts the drop.
    setup_agent_tmp
    chown_rvm_root
    chown_android_sdk_root
    run_ruby_reconcile
    link_default_ruby
    run_android_sdk_reconcile
    link_android_sdk
    run_agent_tools_reconcile
    link_agent_tools
    run_agent_skill_install
    run_copies_refresh
    run_services

    exec capsh \
      --drop=cap_net_admin \
      --no-new-privs \
      --user="$sandbox_user" \
      -- -c 'exec env "$@" /bin/bash -l' bash ${_aice_app_env[@]+"${_aice_app_env[@]}"}
    ;;
  open)
    setup_sandbox_user
    chown_workspace_root

    printf '╔══════════════════════════════════════════════════════════════════╗\n'
    printf '║  OPEN MODE: outbound network is UNRESTRICTED and NOT captured.   ║\n'
    printf '║  No firewall, no allowlist, no traffic logging. Use only for     ║\n'
    printf '║  projects that do not require network isolation.                 ║\n'
    printf '╚══════════════════════════════════════════════════════════════════╝\n'

    setup_agent_tmp
    chown_rvm_root
    chown_android_sdk_root
    run_ruby_reconcile
    link_default_ruby
    run_android_sdk_reconcile
    link_android_sdk
    run_agent_tools_reconcile
    link_agent_tools
    run_agent_skill_install
    run_copies_refresh
    run_services

    exec capsh \
      --drop=cap_net_admin,cap_net_raw \
      --no-new-privs \
      --user="$sandbox_user" \
      -- -c 'exec env "$@" /bin/bash -l' bash ${_aice_app_env[@]+"${_aice_app_env[@]}"}
    ;;
  *)
    printf 'Unsupported DEV_CONTAINER_MODE: %s\n' "$mode" >&2
    exit 1
    ;;
esac

