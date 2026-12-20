#!/usr/bin/env bash
# summary:  an address the container's own nameserver gave for an allowlisted
#           name is healed when dropped, after the refresh and the resolver have
#           both stopped giving it (#464's trusted answers, with a real tshark)
# tags:     security network-mode restricted needs-dns
# requires: docker netadmin sidecar dns
#
# Issue #464: some names get another answer on each lookup, and a program keeps
# connecting to the address it was given after no later lookup gives it. So the
# capture daemon's DNS-map builder records, beside its map, each address a
# response from one of the container's own nameservers gave for a name
# (capture-blocked-traffic.sh: `trusted_answers()`), and a dropped connection to
# such an address, for an allowlisted name, is healed for an hour, whatever the
# resolver says by then (`trusted_name_for()`). A response counts only if
# tshark says it came IN from the network: `sll.pkttype` 0 on an interface whose
# `sll.hatype` is no loopback's (`start_dns_map_builder()`).
#
# The hermetic test feeds that parser a fake tshark (tests/test-blocked-capture.sh),
# so what a real one prints for those fields was never seen until this case
# (feature-gaps review GAP-37); case 040's tab separator is the precedent for
# how a field format the parser does not expect silently disables a feature.
#
# Every other case runs on the harness's user-defined network, where Docker
# writes its embedded resolver, 127.0.0.11, into resolv.conf, whatever --dns
# says; the daemon trusts no loopback address, so the path never runs there. A
# container on the default bridge gets --dns written as is, as a launch by
# sandbox.sh does, but would not reach the harness resolver on the harness
# network. So this case mounts a resolv.conf that names the harness resolver
# itself: queries then go to it straight over eth0, and its responses come back
# as they do from a real nameserver.
#
# The resolver is then removed, and the refresh run until it has dropped the
# address. The hour-long recent set (case 087) would still let the connection
# through, so the address is deleted from it too: what is left is the state of a
# program whose lookup was answered with an address the refresh never saw.
. "$(dirname "${BASH_SOURCE[0]}")/../lib.sh"

fqdn="probe.trusted.test"

sidecar_up || it_finish
dns_up "$fqdn" "$IT_SIDECAR_IP" || it_finish
pass "resolver up at $IT_DNS_IP answering $fqdn -> $IT_SIDECAR_IP"

# One second and one try, so a lookup the removed resolver cannot answer fails
# in seconds; the daemon reads only the nameserver line.
rdir="$(it_scratch)"
printf 'nameserver %s\noptions timeout:1 attempts:1\n' "$IT_DNS_IP" > "$rdir/resolv.conf"
chmod 755 "$rdir"; chmod 644 "$rdir/resolv.conf"

adir="$(it_scratch)"
allowlist_write "$adir" "$fqdn" "" ""
sandbox_up restricted "$adir" -v "$rdir/resolv.conf:/etc/resolv.conf:ro" || it_finish

# The daemon starts in the background, so its start lines are waited for.
trusts() { docker logs "$1" 2>&1 | grep -qxF "  answers trusted from nameserver(s): $2"; }
if it_wait 30 trusts "$IT_CID" "$IT_DNS_IP"; then
  pass "the capture daemon trusts answers from $IT_DNS_IP, the nameserver resolv.conf names"
else
  fail "the capture daemon trusts answers from $IT_DNS_IP — its start said: $(docker logs "$IT_CID" 2>&1 | grep -F 'answers trusted' | tr '\n' ' ')"
  it_finish
fi

# Both tsharks must be attached before the lookup: the DNS-map builder's
# `-i any` one, whose readiness sandbox_wait_capture does not wait for, sees the
# response, and the NFLOG one sees the drop.
sandbox_wait_capture "$IT_CID" || it_finish
dns_ready() { docker exec "$1" grep -q 'Capturing on' /workspace/.agent-blocked/tshark-dns-errors.log 2>/dev/null; }
if ! it_wait "$IT_SETTLE" dns_ready "$IT_CID"; then
  fail "the DNS-map builder's tshark never attached after ${IT_SETTLE}s"
  docker exec "$IT_CID" cat /workspace/.agent-blocked/tshark-dns-errors.log 2>&1 | tail -20 | sed 's/^/     /'
  it_finish
fi

# A program resolves the name, again on each poll: a lookup made before tshark
# saw packets would leave nothing recorded. The trusted map is root's, kept where
# the agent cannot write (/run/agent-blocked-internal).
trusted_map=/run/agent-blocked-internal/dns-map-trusted.txt
recorded() {
  docker exec "$1" getent ahostsv4 "$fqdn" >/dev/null 2>&1 || true
  docker exec "$1" awk -v ip="$2" -v n="$fqdn" '$1 == ip && $2 == n { f = 1 } END { exit !f }' "$trusted_map" 2>/dev/null
}
if it_wait 30 recorded "$IT_CID" "$IT_SIDECAR_IP"; then
  pass "a real tshark's fields put $IT_DNS_IP's answer, $fqdn -> $IT_SIDECAR_IP, in the trusted map"
else
  fail "a real tshark's fields put $IT_DNS_IP's answer, $fqdn -> $IT_SIDECAR_IP, in the trusted map"
  printf '     trusted map:\n'; docker exec "$IT_CID" cat "$trusted_map" 2>&1 | sed 's/^/       /'
  printf '     what tshark prints for a response (name|src4|src6|pkttype|hatype):\n'
  # tshark takes many seconds to attach, so the lookup is repeated until it
  # has printed a response or its time is up.
  docker exec "$IT_CID" timeout 60 tshark -i any -n -l -c 2 -f "port 53" -Y "dns.flags.response == 1" \
    -T fields -E "separator=|" -e dns.resp.name -e ip.src -e ipv6.src -e sll.pkttype -e sll.hatype 2>/dev/null \
    | sed 's/^/       /' &
  tpid=$!
  while kill -0 "$tpid" 2>/dev/null; do
    docker exec "$IT_CID" getent ahostsv4 "$fqdn" >/dev/null 2>&1; sleep 1
  done
  wait "$tpid"
  it_finish
fi

# The resolver goes: from here on no lookup gives the address.
dns_cid=""
for c in $(docker ps -q --filter "label=$IT_LABEL" --filter "ancestor=$IT_DNS_IMAGE"); do
  [[ "$(docker inspect -f "{{ (index .NetworkSettings.Networks \"$IT_NET\").IPAddress }}" "$c" 2>/dev/null)" == "$IT_DNS_IP" ]] && dns_cid="$c"
done
if [[ -n "$dns_cid" ]] && docker rm -f "$dns_cid" >/dev/null 2>&1 \
   && ! docker exec "$IT_CID" getent ahostsv4 "$fqdn" >/dev/null 2>&1; then
  pass "with the resolver removed, the container's lookup of $fqdn gives nothing"
else
  fail "with the resolver removed, the container's lookup of $fqdn gives nothing (resolver container '${dns_cid:-not found}')"
  it_finish
fi

in_set() {  # $1=cid $2=set $3=address
  docker exec "$1" ipset list "$2" 2>/dev/null | grep -qE "^${3//./\\.}( timeout [0-9]+)?\$"
}
# The refresh, run as its loop runs it, until the live set has dropped the address.
dropped() {
  docker exec "$1" /usr/local/bin/refresh-ipset-allowlist.sh \
    /it-allowlists/allowlist-domains.txt /it-allowlists/allowlist-cidrs.txt \
    allowed_ipv4 allowed_ipv6 >/dev/null 2>&1
  ! in_set "$1" allowed_ipv4 "$2"
}
if it_wait 20 dropped "$IT_CID" "$IT_SIDECAR_IP" \
   && docker exec "$IT_CID" ipset del allowed_ipv4_recent "$IT_SIDECAR_IP" -exist >/dev/null 2>&1 \
   && ! in_set "$IT_CID" allowed_ipv4_recent "$IT_SIDECAR_IP"; then
  pass "neither allowed_ipv4 nor allowed_ipv4_recent holds $IT_SIDECAR_IP"
else
  fail "neither allowed_ipv4 nor allowed_ipv4_recent holds $IT_SIDECAR_IP"
  docker exec "$IT_CID" ipset list 2>&1 | sed 's/^/     /'
  it_finish
fi

# A new connection each time (curl), so conntrack cannot carry an earlier one:
# the first is dropped, and the drop is what heals.
healed() {
  reach "$1" "$2" >/dev/null 2>&1 || true
  docker exec "$1" grep -qE "${2//./\\.}[[:space:]]+${fqdn//./\\.} \\(auto-allowed\\)" /workspace/.agent-blocked/blocked.log
}
if it_wait 60 healed "$IT_CID" "$IT_SIDECAR_IP"; then
  pass "blocked.log records $IT_SIDECAR_IP as $fqdn (auto-allowed), from the trusted answer alone"
else
  fail "blocked.log records $IT_SIDECAR_IP as $fqdn (auto-allowed), from the trusted answer alone"
  docker exec "$IT_CID" cat /workspace/.agent-blocked/blocked.log 2>&1 | tail -5 | sed 's/^/     /'
fi

if it_wait 30 reach "$IT_CID" "$IT_SIDECAR_IP"; then
  pass "the retry reaches $IT_SIDECAR_IP"
else
  fail "the retry reaches $IT_SIDECAR_IP"
fi
# The heal adds the address to allowed_ipv4 too, but the background refresh,
# every 60 s, swaps in a live set rebuilt from lookups the removed resolver no
# longer answers, so whether it still holds the address depends on when the
# check runs. No refresh takes an address out of the recent set.
if in_set "$IT_CID" allowed_ipv4_recent "$IT_SIDECAR_IP"; then
  pass "the heal put $IT_SIDECAR_IP back in allowed_ipv4_recent, for the hour after"
else
  fail "the heal put $IT_SIDECAR_IP back in allowed_ipv4_recent, for the hour after"
fi

it_finish
