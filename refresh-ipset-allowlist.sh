#!/usr/bin/env bash
set -euo pipefail

domains_file="${1:-/tmp/allowlist-domains.txt}"
cidrs_file="${2:-/tmp/allowlist-cidrs.txt}"
ipv4_set_name="${3:-allowed_ipv4}"
ipv6_set_name="${4:-allowed_ipv6}"

# Every address a lookup here returns is also kept in "<set>_recent" for an hour
# after the last lookup that returned it, where the kernel times it out; the
# OUTPUT chain accepts both sets (entrypoint.sh: `apply_restricted_firewall()`).
# The live sets hold only this minute's answers, and some names get another
# answer on every lookup (dl.google.com: about one in twenty is a single other
# address) or a new one when a TTL runs out, while a program that resolved the
# name earlier keeps connecting to the address it was given: a Gradle build kept
# one for 22 minutes after the refresh had dropped it (issue #464).
# capture-blocked-traffic.sh adds what it self-heals to the same sets, with the
# same hour (its `recent_seconds`).
recent_seconds=3600
ipv4_recent_set="${ipv4_set_name}_recent"
ipv6_recent_set="${ipv6_set_name}_recent"

if [[ ! -f "$domains_file" ]]; then
  printf 'Domains file not found: %s\n' "$domains_file" >&2
  exit 1
fi

if [[ ! -f "$cidrs_file" ]]; then
  printf 'CIDR file not found: %s\n' "$cidrs_file" >&2
  exit 1
fi

trim() {
  local value="$1"
  value="${value#"${value%%[![:space:]]*}"}"
  value="${value%"${value##*[![:space:]]}"}"
  printf '%s' "$value"
}

is_ipv4() {
  [[ "$1" =~ ^([0-9]{1,3}\.){3}[0-9]{1,3}$ ]]
}

is_ipv4_cidr() {
  [[ "$1" =~ ^([0-9]{1,3}\.){3}[0-9]{1,3}/([0-9]|[12][0-9]|3[0-2])$ ]]
}

is_ipv6_or_cidr() {
  [[ "$1" == *:* ]]
}

require_command() {
  local command_name="$1"
  if ! command -v "$command_name" >/dev/null 2>&1; then
    printf 'Required command not found: %s\n' "$command_name" >&2
    exit 1
  fi
}

require_command ipset
require_command getent

# Ensure the live sets exist (first run creates them; subsequent runs reuse them).
ipset create "$ipv4_set_name" hash:net family inet -exist
ipset create "$ipv6_set_name" hash:net family inet6 -exist
# An entry added with no timeout of its own takes the set's, and adding it
# again with -exist starts that hour again.
ipset create "$ipv4_recent_set" hash:net family inet timeout "$recent_seconds" -exist
ipset create "$ipv6_recent_set" hash:net family inet6 timeout "$recent_seconds" -exist
resolved_all_v4=()
resolved_all_v6=()

# Build new sets in temporary names, then atomically swap them in.
# This eliminates the traffic-drop window that flush+repopulate would cause.
tmp_v4="${ipv4_set_name}_tmp"
tmp_v6="${ipv6_set_name}_tmp"
ipset create "$tmp_v4" hash:net family inet -exist
ipset create "$tmp_v6" hash:net family inet6 -exist
ipset flush "$tmp_v4"
ipset flush "$tmp_v6"

while IFS= read -r raw_line || [[ -n "$raw_line" ]]; do
  line="$(trim "$raw_line")"
  if [[ -z "$line" || "${line:0:1}" == "#" ]]; then
    continue
  fi

  if is_ipv4 "$line" || is_ipv4_cidr "$line"; then
    ipset add "$tmp_v4" "$line" -exist
    continue
  fi

  if is_ipv6_or_cidr "$line"; then
    ipset add "$tmp_v6" "$line" -exist
    continue
  fi

  mapfile -t resolved_ipv4 < <(getent ahostsv4 "$line" | awk '{print $1}' | sort -u)
  mapfile -t resolved_ipv6 < <(getent ahostsv6 "$line" | awk '{print $1}' | sort -u)

  if [[ ${#resolved_ipv4[@]} -eq 0 && ${#resolved_ipv6[@]} -eq 0 ]]; then
    printf 'Warning: no IPv4 or IPv6 addresses resolved for %s; continuing\n' "$line" >&2
    continue
  fi

  for ip in "${resolved_ipv4[@]}"; do
    ipset add "$tmp_v4" "$ip" -exist
  done

  for ip in "${resolved_ipv6[@]}"; do
    ipset add "$tmp_v6" "$ip" -exist
  done
  resolved_all_v4+=("${resolved_ipv4[@]}")
  resolved_all_v6+=("${resolved_ipv6[@]}")
done < "$domains_file"

while IFS= read -r raw_line || [[ -n "$raw_line" ]]; do
  line="$(trim "$raw_line")"
  if [[ -z "$line" || "${line:0:1}" == "#" ]]; then
    continue
  fi

  if is_ipv4 "$line" || is_ipv4_cidr "$line"; then
    ipset add "$tmp_v4" "$line" -exist
    continue
  fi

  if is_ipv6_or_cidr "$line"; then
    ipset add "$tmp_v6" "$line" -exist
    continue
  fi

  printf 'Invalid IP address or CIDR in %s: %s\n' "$cidrs_file" "$line" >&2
  exit 1
done < "$cidrs_file"

# Atomically swap the fully-populated temp sets into the live names.
ipset swap "$tmp_v4" "$ipv4_set_name"
ipset swap "$tmp_v6" "$ipv6_set_name"
# Destroy the old sets (now under the temp names after the swap).
ipset destroy "$tmp_v4"
ipset destroy "$tmp_v6"

# Only once the live sets are in: a run refused above adds nothing to them.
# Literals and CIDRs are in the live sets on every run and need no hour. An add
# the kernel refuses (a full or missing set) is named and the rest still made:
# the live sets are in, and exiting 1 would have the loop report this run's
# allowlist as stale.
recent_refused=()
for ip in "${resolved_all_v4[@]}"; do
  ipset add "$ipv4_recent_set" "$ip" -exist || recent_refused+=("$ip")
done
for ip in "${resolved_all_v6[@]}"; do
  ipset add "$ipv6_recent_set" "$ip" -exist || recent_refused+=("$ip")
done
if (( ${#recent_refused[@]} )); then
  printf 'WARNING: not kept for the hour after this lookup (ipset refused): %s\n' "${recent_refused[*]}" >&2
fi
