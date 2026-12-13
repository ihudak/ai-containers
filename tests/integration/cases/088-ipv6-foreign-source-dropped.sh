#!/usr/bin/env bash
# summary:  in restricted mode the agent cannot send IPv6, ICMPv6 echo included,
#           from an address that is not one of the container's own (#464, #472)
# tags:     security network-mode restricted fast
# requires: docker netadmin
#
# A process with no privilege can send IPv6 from any source address: it sets
# IPV6_FREEBIND and binds to it. IPv4 refuses the same (measured as uid 1000,
# no capabilities). From there the agent could forge a nameserver's answer:
# to the refresh's own lookup, whose addresses stay allowed for an hour in the
# _recent sets, or to the capture daemon, which trusts the nameservers in
# resolv.conf. Or, through an unprivileged ICMPv6 ping socket, an echo request
# to an allowlisted host from another address, whose reply carries the agent's
# payload to that address (issue #472). So the restricted IPv6 chain drops,
# before anything but neighbour discovery's rules, a packet whose source is not
# an address of the container (`-m addrtype ! --src-type LOCAL`), whatever its
# protocol.
#
# Loopback is enough to show it, and needs no IPv6 network: the loopback rule
# would accept the packet if the drop were not first. The control is the same
# datagram, or echo, sent from ::1, which must arrive, so a pass never means
# only that the container has no IPv6.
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

# The same through an ICMPv6 ping socket, which needs no capability (Docker's
# net.ipv4.ping_group_range admits every group). A ping socket does not hand
# the firewall's EPERM back to the sender, and from a forged address no reply
# comes back either way, so what is checked is the packet itself: tcpdump, as
# root, on lo, sees what the OUTPUT chain let through. The forged echo is sent
# first and the one from ::1 second, so once the capture holds the second it
# holds whatever of the first got through; the forged one must not be there.
echo_probe='
import socket, sys
s = socket.socket(socket.AF_INET6, socket.SOCK_DGRAM, socket.IPPROTO_ICMPV6)
s.setsockopt(socket.IPPROTO_IPV6, 78, 1)  # IPV6_FREEBIND
s.bind((sys.argv[1], 0))
s.sendto(b"\x80\x00\x00\x00\x00\x00\x00\x01it-088", ("::1", 0))
print("sent")
'
docker exec -d "$IT_CID" sh -c 'timeout 20 tcpdump -i lo -n -l "icmp6 and ip6[40] == 128" > /tmp/it-088-echo.cap 2> /tmp/it-088-echo.err'
it_wait 15 docker exec "$IT_CID" grep -q 'listening on' /tmp/it-088-echo.err \
  || { fail "tcpdump never started on lo: $(docker exec "$IT_CID" cat /tmp/it-088-echo.err 2>&1)"; it_finish; }
for src in 2001:db8::53 ::1; do
  docker exec -u 1000:1000 "$IT_CID" python3 -c "$echo_probe" "$src" >/dev/null 2>&1
done
seen() { docker exec "$IT_CID" grep -c "IP6 $1 > ::1: ICMP6, echo request" /tmp/it-088-echo.cap 2>/dev/null; }
control_seen() { [[ "$(seen ::1)" -ge 1 ]]; }
it_wait 5 control_seen
if [[ "$(seen ::1)" -ge 1 ]]; then
  pass "the agent's ICMPv6 echo from ::1 to ::1 goes out (seen on lo)"
else
  fail "the agent's ICMPv6 echo from ::1 to ::1 goes out — capture: $(docker exec "$IT_CID" cat /tmp/it-088-echo.cap 2>&1 | tr '\n' '|')"
fi
if [[ "$(seen 2001:db8::53)" == 0 ]]; then
  pass "the agent's ICMPv6 echo from 2001:db8::53, no address of the container, does not go out"
else
  fail "the agent sent an ICMPv6 echo from 2001:db8::53, no address of the container: $(docker exec "$IT_CID" grep 2001:db8::53 /tmp/it-088-echo.cap 2>&1 | head -2)"
  docker exec "$IT_CID" ip6tables -S OUTPUT 2>&1 | sed 's/^/     /'
fi

it_finish
