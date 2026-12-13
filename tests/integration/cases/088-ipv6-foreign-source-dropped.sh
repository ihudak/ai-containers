#!/usr/bin/env bash
# summary:  in restricted mode the agent cannot send IPv6 from an address that
#           is not one of the container's own (#464)
# tags:     security network-mode restricted fast
# requires: docker netadmin
#
# A process with no privilege can send IPv6 from any source address: it sets
# IPV6_FREEBIND and binds to it. IPv4 refuses the same (measured as uid 1000,
# no capabilities). From there the agent could forge a nameserver's answer:
# to the refresh's own lookup, whose addresses stay allowed for an hour in the
# _recent sets, or to the capture daemon, which trusts the nameservers in
# resolv.conf. So the restricted IPv6 chain drops, first of all, a packet whose
# source is not an address of the container (`-m addrtype ! --src-type LOCAL`).
#
# Loopback is enough to show it, and needs no IPv6 network: the loopback rule
# would accept the packet if the drop were not first. The control is the same
# datagram sent from ::1, which must arrive, so a pass never means only that
# the container has no IPv6.
. "$(dirname "${BASH_SOURCE[0]}")/../lib.sh"

adir="$(it_scratch)"
allowlist_write "$adir" "" "" ""
sandbox_up restricted "$adir" || it_finish

docker exec "$IT_CID" ip6tables -S OUTPUT >/dev/null 2>&1 \
  || skip "ip6tables is not available in this container, so IPv6 is not restricted here at all"

# Prints "refused <errno>" when the send is refused, "arrived from <address>"
# or "lost" otherwise. argv[1] is the source address to send from.
probe='
import socket, sys
r = socket.socket(socket.AF_INET6, socket.SOCK_DGRAM)
r.bind(("::1", 0))
r.settimeout(2)
s = socket.socket(socket.AF_INET6, socket.SOCK_DGRAM)
s.setsockopt(socket.IPPROTO_IPV6, 78, 1)  # IPV6_FREEBIND, which needs no capability
s.bind((sys.argv[1], 0))
try:
    s.sendto(b"x", ("::1", r.getsockname()[1]))
except OSError as e:
    print("refused", e.errno)
    sys.exit(0)
try:
    print("arrived from", r.recvfrom(16)[1][0])
except socket.timeout:
    print("lost")
'
as_agent() { docker exec -u 1000:1000 "$IT_CID" python3 -c "$probe" "$1" 2>&1; }

out="$(as_agent ::1)"
[[ "$out" == "arrived from ::1" ]] || skip "IPv6 loopback does not work in this container: $out"
pass "the agent's datagram from ::1 to ::1 arrives"

out="$(as_agent 2001:db8::53)"
if [[ "$out" == refused* ]]; then
  pass "the agent's datagram from 2001:db8::53, no address of the container, is refused ($out)"
else
  fail "the agent sent a datagram from 2001:db8::53, no address of the container: $out"
  docker exec "$IT_CID" ip6tables -S OUTPUT 2>&1 | sed 's/^/     /'
fi

it_finish
