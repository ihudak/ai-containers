#!/usr/bin/env bash
# summary:  an address a lookup returned stays reachable after the next refresh
#           no longer returns it, through the allowed_ipv4_recent set (#464)
# tags:     security network-mode restricted needs-dns
# requires: docker netadmin sidecar dns
#
# Issue #464: the refresh loop rebuilds allowed_ipv4 from this minute's lookups
# every 60 s, but a program that resolved a name earlier keeps connecting to the
# address it was given — some names get another answer on each lookup, and a
# Gradle build kept connecting to one for 22 minutes after the refresh had
# dropped it. Every address a lookup returns therefore also goes into
# allowed_ipv4_recent, which the kernel times out an hour after the last lookup
# that returned it, and the OUTPUT chain accepts that set too.
#
# How the case makes the next lookup stop returning the address: the allowlist
# directory is a bind mount, so emptying the host's domains file leaves the
# refresh nothing to look up, and the background loop cannot put the address
# back either. In a real container the file never changes; what matters here is
# only that the live set loses the address while the recent set keeps it.
#
# Self-healing is off: the capture daemon read the allowlist at start, while it
# still named the probe, and would heal the sidecar's address on the first drop
# once any lookup had put it in the DNS map (the background refresh does, after
# 60 s). Then only the allowed_ipv4_recent rule can let the connection through.
. "$(dirname "${BASH_SOURCE[0]}")/../lib.sh"

fqdn="probe.recent.test"

sidecar_up || it_finish
dns_up "$fqdn" "$IT_SIDECAR_IP" || it_finish
pass "resolver up at $IT_DNS_IP answering $fqdn -> $IT_SIDECAR_IP"

adir="$(it_scratch)"
allowlist_write "$adir" "$fqdn" "" ""
sandbox_up restricted "$adir" --dns "$IT_DNS_IP" -e SELF_HEALING_ENABLED=0 || it_finish

# ipset prints a timeout set's members as "<address> timeout <seconds left>".
in_set() {  # $1=cid $2=set $3=address
  docker exec "$1" ipset list "$2" 2>/dev/null | grep -qE "^${3//./\\.}( timeout [0-9]+)?\$"
}

if in_set "$IT_CID" allowed_ipv4 "$IT_SIDECAR_IP" && in_set "$IT_CID" allowed_ipv4_recent "$IT_SIDECAR_IP"; then
  pass "the start's lookup put $IT_SIDECAR_IP in allowed_ipv4 and allowed_ipv4_recent"
else
  fail "the start's lookup put $IT_SIDECAR_IP in allowed_ipv4 and allowed_ipv4_recent"
  docker exec "$IT_CID" ipset list 2>&1 | sed 's/^/     /'
fi
if docker exec "$IT_CID" ipset list allowed_ipv4_recent 2>/dev/null | grep -qE '^Header:.* timeout 3600( |$)'; then
  pass "allowed_ipv4_recent keeps an entry for an hour (timeout 3600)"
else
  fail "allowed_ipv4_recent keeps an entry for an hour (timeout 3600)"
fi

# The refresh now looks nothing up. Run it as the loop does, until the live set
# has dropped the address (a host change can take a moment to reach the mount).
: > "$adir/allowlist-domains.txt"
dropped() {
  docker exec "$1" /usr/local/bin/refresh-ipset-allowlist.sh \
    /it-allowlists/allowlist-domains.txt /it-allowlists/allowlist-cidrs.txt \
    allowed_ipv4 allowed_ipv6 >/dev/null 2>&1 \
    && ! in_set "$1" allowed_ipv4 "$2"
}
if it_wait 15 dropped "$IT_CID" "$IT_SIDECAR_IP"; then
  pass "a refresh that no longer returns $IT_SIDECAR_IP drops it from allowed_ipv4"
else
  fail "a refresh that no longer returns $IT_SIDECAR_IP drops it from allowed_ipv4"
  it_finish
fi

if in_set "$IT_CID" allowed_ipv4_recent "$IT_SIDECAR_IP"; then
  pass "allowed_ipv4_recent still holds $IT_SIDECAR_IP after that refresh"
else
  fail "allowed_ipv4_recent still holds $IT_SIDECAR_IP after that refresh"
fi

# A new connection each time (curl), so conntrack's ESTABLISHED rule cannot
# carry it, and self-healing is off: only the rule for allowed_ipv4_recent can
# let it through.
if it_wait 10 reach "$IT_CID" "$IT_SIDECAR_IP"; then
  pass "a new connection to $IT_SIDECAR_IP is still let through"
else
  fail "a new connection to $IT_SIDECAR_IP is still let through"
  docker exec "$IT_CID" iptables -S OUTPUT 2>&1 | sed 's/^/     /'
fi

it_finish
