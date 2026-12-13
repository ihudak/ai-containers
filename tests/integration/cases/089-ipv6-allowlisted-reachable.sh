#!/usr/bin/env bash
# summary:  in restricted mode an allowlisted IPv6 address is reachable, a peer
#           can reach the sandbox over IPv6, and an address not on the
#           allowlist, on the same network, is still blocked (#472)
# tags:     security network-mode restricted fast
# requires: docker netadmin
#
# The kernel finds an IPv6 neighbour's link-layer address by neighbour
# discovery: a solicitation to a multicast address, and an advertisement back.
# Conntrack leaves them untracked and no allowlist set holds a solicitation's
# address, so the restricted IPv6 chain dropped them at its policy and no IPv6
# address was reachable, allowlisted or not: the SYN passed allowed_ipv6 and
# went nowhere (issue #472). IPv4 has ARP, which never passes through OUTPUT.
# The sandbox's solicitation (135) is what its own connection to the
# allowlisted target needs, made before that target has solicited it (from a
# solicitation it would learn the target's link-layer address). Its
# advertisement (136) is what a peer connecting to it needs: the peer is the
# target NOT on the allowlist, because an advertisement to an allowlisted
# address is let out by allowed_ipv6 anyway.
#
# The harness network has no IPv6, so the case makes one, labelled with the
# run's label: the runner's sweep removes it after the run, once the containers
# on it are gone (it_cleanup removes the containers). Two targets listen on it,
# and only one is allowlisted, by its /128 in allowlist-cidrs. The sandbox joins
# the network once its firewall is up (`docker network connect`), so the
# chain's own rules decide everything that happens on it.
. "$(dirname "${BASH_SOURCE[0]}")/../lib.sh"

net="it-v6-$$-$RANDOM"
sub="$(printf 'fd47:%x:%x::/64' "$RANDOM" "$RANDOM")"
docker network create --ipv6 --subnet "$sub" --label "$IT_LABEL" "$net" >/dev/null 2>&1 \
  || skip "this docker daemon cannot make an IPv6 network ($sub)"

ok="it-v6-ok-$$-$RANDOM"; no="it-v6-no-$$-$RANDOM"
for t in "$ok" "$no"; do
  docker run -d --name "$t" --network "$net" --label "$IT_LABEL" --entrypoint node "$IT_IMAGE" \
    -e 'require("http").createServer(function(q,s){s.end("ok\n")}).listen(8080,"::")' \
    >/dev/null 2>&1 || { fail "target $t: docker run failed"; it_finish; }
  it_track "container:$t"
  it_wait "$IT_SETTLE" docker exec "$t" bash -c 'exec 3<>/dev/tcp/127.0.0.1/8080' \
    || { fail "target $t: nothing listening on 8080"; it_finish; }
done
v6_of() { docker inspect -f "{{ (index .NetworkSettings.Networks \"$net\").GlobalIPv6Address }}" "$1" 2>/dev/null; }
ok6="$(v6_of "$ok")"; no6="$(v6_of "$no")"
[[ -n "$ok6" && -n "$no6" ]] || { fail "the targets have no IPv6 address on $net ('$ok6', '$no6')"; it_finish; }
pass "targets up on $net: $ok6 (allowlisted) and $no6 (not)"

adir="$(it_scratch)"
allowlist_write "$adir" "" "$ok6/128" ""
sandbox_up restricted "$adir" || it_finish
# The drop at the end is recorded only once tshark is attached to the NFLOG
# group, which takes up to ~22 s after the hand-over on CI (case 040).
sandbox_wait_capture "$IT_CID" || it_finish
docker network connect "$net" "$IT_CID" >/dev/null 2>&1 \
  || { fail "docker network connect $net to the sandbox failed"; it_finish; }
sbx6="$(v6_of "$IT_CID")"
[[ -n "$sbx6" ]] || { fail "the sandbox has no IPv6 address on $net"; it_finish; }

if it_wait 15 reach "$IT_CID" "[$ok6]"; then
  pass "the allowlisted IPv6 address $ok6 is reachable"
else
  fail "the allowlisted IPv6 address $ok6 is reachable"
  docker exec "$IT_CID" ip6tables -L OUTPUT -v -n 2>&1 | sed 's/^/     /'
fi

# A peer connects to a server in the sandbox: the peer solicits, and the
# sandbox must advertise back to an address not on the allowlist. The reply to
# the connection itself is conntrack's.
docker exec -d -u 1000:1000 "$IT_CID" python3 -m http.server --bind :: 8081 >/dev/null 2>&1
it_wait "$IT_SETTLE" docker exec "$IT_CID" bash -c 'exec 3<>/dev/tcp/127.0.0.1/8081' \
  || { fail "the sandbox's own server never listened on 8081"; it_finish; }
if it_wait 15 docker exec "$no" curl -6 -fsS --max-time 5 -o /dev/null "http://[$sbx6]:8081/"; then
  pass "a peer on $net that is not on the allowlist reaches the sandbox at $sbx6"
else
  fail "a peer on $net that is not on the allowlist reaches the sandbox at $sbx6"
  docker exec "$IT_CID" ip6tables -L OUTPUT -v -n 2>&1 | sed 's/^/     /'
fi

# The neighbour discovery rules let out nothing else: a new connection to the
# target that is not on the allowlist is dropped by the chain, which a packet
# passes before any solicitation for it is sent, and recorded.
if reach "$IT_CID" "[$no6]"; then
  fail "$no6, which is not on the allowlist, was reachable"
else
  pass "$no6, which is not on the allowlist, is not reachable"
fi
recorded() {
  local ips
  ips="$(blocked_entries "$IT_CID")"
  [[ $'\n'"$ips"$'\n' == *$'\n'"$no6"$'\n'* ]]
}
if it_wait 10 recorded; then
  pass "  … and its drop is recorded in blocked-ips.txt"
else
  fail "  … its drop is recorded in blocked-ips.txt — got: $(blocked_entries "$IT_CID" | tr '\n' ' ')"
fi

it_finish
