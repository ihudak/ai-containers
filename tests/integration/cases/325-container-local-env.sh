#!/usr/bin/env bash
# summary:  container.local.env: this machine's values reach the agent's shell and win over container.env, and the agent can change neither file
# tags:     security delivery
# requires: docker launcher netadmin
#
# container.env can be in git and hold what a team shares; container.local.env lies beside it,
# holds what is one person's (a token), and is never in git. docs/configuration.md, "Variables
# for your application", and docs/security.md, 6 and 7, say what holds, and it is asked here of
# a launch as a project has it, from its own .ai-containers:
#
#   - a launch reads both, and container.local.env wins; a name with no value in container.env
#     gets the one from there; what nobody has a value for is said, and the launch goes on;
#   - a name alone brings a value of this machine only where SANDBOX_ENV_PASSTHROUGH lists it:
#     docker would look up any, so a container.env from git could ask for your tokens;
#   - what container.env may not set, container.local.env may not either, and no value is
#     printed, nor is what stands alone on a line, which can be a pasted token;
#   - neither of the two reaches the container's root setup (as case 320 has it for one file);
#   - a link in the file's place is named and not read;
#   - the agent can change neither file, nor put one there: the next launch reads them.
#
# tests/test-container-local-env.sh has the rules one by one, against a docker that only writes
# down what it is given. What the agent's shell holds is read from /proc/1/environ, as in 320.
#
# Mutations 325, 326 and 327 demonstrate this case failing, and 450 the part on the files.
. "$(dirname "${BASH_SOURCE[0]}")/../lib.sh"

# All values are made up. madeup marks what must be printed nowhere.
dir="$(it_scratch)"; proj="$dir/shop"; mkdir -p "$proj"
printf 'marker-project\n' > "$proj/MARKER"
launcher_prepare || it_finish
launcher_engine_in "$proj" || it_finish
own="$proj/.ai-containers"
cat > "$own/container.env" <<'EOF'
SHARED_ONLY=from container.env
IN_BOTH=madeup, the team's
MY_API_TOKEN
NOBODY_HAS_THIS
IT_HOST_UNLISTED
IT_HOST_LISTED
EOF
# Two values of this machine, in the shell that launches; one of them is listed.
export IT_HOST_UNLISTED=madeup-host-unlisted IT_HOST_LISTED=madeup-host-listed SANDBOX_ENV_PASSTHROUGH=IT_HOST_LISTED
cat > "$own/container.local.env" <<'EOF'
# mine
IN_BOTH=madeup, mine = "this one"
MY_API_TOKEN=madeup-token-0123
XTABLES_LIBDIR=/nonexistent/xtables
LD_PRELOAD=/nonexistent/madeup.so
SANDBOX_USER=root
madeupPastedAlone0123
EOF
chmod 600 "$own/container.local.env"; before="$(cksum < "$own/container.env") $(cksum < "$own/container.local.env")"

launcher_up restricted "$proj" || it_finish

# ── 1. What the launch says ──────────────────────────────────────────────────
err="$(cat "$IT_LAUNCH_ERR")"
said() { grep -qF "$own/$1 line $2 not passed to the container: $3" <<<"$err"; }
if said container.local.env 5 'LD_PRELOAD acts on' && said container.local.env 6 'the launcher sets SANDBOX_USER itself' \
   && said container.local.env 7 'it is a name with no value' && said container.env 4 'it is a name with no value' \
   && said container.env 5 'it is a name with no value' && [[ "$(grep -c 'not passed to the container' <<<"$err")" == 5 ]]
then pass "the launch says which lines it does not take, of each file, and goes on"
else fail "the launch says which lines it does not take, 3 of container.local.env and 2 of container.env — it named: $(grep -oE 'container[.a-z]*env line [0-9]+ not' <<<"$err" | tr '\n' ' ')"; fi
# The container's own start is on the same screen as the launcher's.
started="$(docker logs "$IT_CID" 2>&1)"
if [[ -z "$started" ]]; then fail "read what the container printed at its start"
elif grep -q madeup "$IT_LAUNCH_ERR" "$IT_LAUNCH_OUT" || grep -q madeup <<<"$started"; then fail "no value is printed at the launch"
else pass "no value is printed at the launch"; fi

# ── 2. What the agent's shell holds ──────────────────────────────────────────
aenv="$(agent_exec "$IT_CID" "tr '\\0' '\\n' < /proc/1/environ" 2>&1)"
holds() {  # <name> <value> <what is asked>: the name once, with exactly that value
  local got; got="$(grep "^$1=" <<<"$aenv")"
  if [[ "$got" == "$1=$2" ]]; then pass "$3"; else fail "$3 — the shell has: $(sed 's/=.*/=(another value)/' <<<"${got:-nothing}" | tr '\n' ' ')"; fi
}
if ! grep -q '^SANDBOX_UID=' <<<"$aenv"; then
  fail "read the agent shell's environment"
else
  holds SHARED_ONLY 'from container.env' "a name that only container.env has arrives"
  holds IN_BOTH 'madeup, mine = "this one"' "container.local.env wins where both have a name, and its value arrives as it stands"
  holds MY_API_TOKEN 'madeup-token-0123' "a name with no value in container.env gets the one of container.local.env"
  holds XTABLES_LIBDIR '/nonexistent/xtables' "a name of container.local.env alone arrives"
  holds IT_HOST_LISTED 'madeup-host-listed' "a name alone that this machine lists brings its value"
fi
# In the container's own settings too, which docker inspect shows: docker drops a name that has
# no value, but the launcher's list of names, AI_CONTAINER_ENV_KEYS, would hold it all the same.
made="$(docker inspect --format '{{range .Config.Env}}{{println .}}{{end}}' "$IT_CID")"
refused='LD_PRELOAD|NOBODY_HAS_THIS|IT_HOST_UNLISTED|madeupPastedAlone0123'
if ! grep -q '^SHARED_ONLY=' <<<"$made" || ! grep -q '^SANDBOX_UID=' <<<"$aenv"; then
  fail "read the container's environment and the shell's — nothing to judge what was refused by"
elif found="$(sed '/^AI_CONTAINER_ENV_KEYS=/s/[= ]/\
/g' <<<"$made"$'\n'"$aenv" | grep -oE "^($refused)(=|$)")"; then
  fail "what was refused is in neither — there is: $(sed "s/^madeup.*/what stood alone on a line/; s/=$//" <<<"$found" | tr "\n" " ")"
else pass "what was refused is neither in the container's environment nor in the shell"; fi

# ── 3. Root holds neither: the firewall is up, and its daemon has none of them ─
rules="$(docker exec "$IT_CID" env -u XTABLES_LIBDIR iptables -S OUTPUT 2>&1)"
if grep -q -- '-P OUTPUT DROP' <<<"$rules" && grep -q -- '--match-set' <<<"$rules" && grep -q -- '-j NFLOG' <<<"$rules"
then pass "XTABLES_LIBDIR of container.local.env never reached root: the firewall came up whole"
else fail "the restricted firewall is up — iptables -S OUTPUT: $(tr '\n' ' ' <<<"$rules")"; fi
pid="$(docker exec "$IT_CID" sh -c 'for p in /proc/[0-9]*; do
  c="$(tr "\0" " " < "$p/cmdline" 2>/dev/null)"
  case "$c" in *capture-blocked-traffi[c]*) echo "${p#/proc/}"; break ;; esac
done')"
renv="$(docker exec "$IT_CID" sh -c "tr '\\0' '\\n' < /proc/$pid/environ" 2>/dev/null)"
if [[ -z "$pid" ]] || ! grep -q '^SANDBOX_UID=' <<<"$renv"; then
  fail "read a root daemon's environment (pid '$pid') — nothing to judge, the check below would pass with nothing looked at"
elif grep -qE '^(SHARED_ONLY|IN_BOTH|MY_API_TOKEN|XTABLES_LIBDIR)=' <<<"$renv"; then
  fail "a root process holds: $(grep -oE '^(SHARED_ONLY|IN_BOTH|MY_API_TOKEN|XTABLES_LIBDIR)=' <<<"$renv" | tr '\n' ' ')"
else pass "a root daemon's environment holds none of the two files"; fi

# ── 4. The agent can change neither ──────────────────────────────────────────
# The project around them can be written, so what is refused is refused for these files.
in_there=/workspace/shop/.ai-containers
assert_agent_reads "$IT_CID" /workspace/shop/MARKER marker-project
assert_writable "$IT_CID" /workspace/shop
assert_not_writable "$IT_CID" "$in_there"
for f in container.local.env container.env; do
  # In this order each could succeed where the ones before it had.
  for how in "echo PLANTED=1 >> $in_there/$f" "chmod 666 $in_there/$f" "mv $in_there/$f $in_there/$f.away" "rm $in_there/$f.away || rm $in_there/$f" \
             "echo PLANTED=1 > /workspace/shop/n && mv -f /workspace/shop/n $in_there/$f"; do
    if agent_exec "$IT_CID" "$how" >/dev/null 2>&1; then fail "the agent cannot: ${how//$in_there\//}"; else pass "the agent cannot: ${how//$in_there\//}"; fi
  done
done
if agent_exec "$IT_CID" "mv /workspace/shop/.ai-containers /workspace/shop/away" >/dev/null 2>&1
then fail "the agent cannot put another folder in the place of the one that holds them"
else pass "the agent cannot put another folder in the place of the one that holds them"; fi
# In a container that has ended, none of these would have worked either.
assert_writable "$IT_CID" /workspace/shop
if [[ "$(cksum < "$own/container.env") $(cksum < "$own/container.local.env")" == "$before" && ! -e "$own/container.env.away" && ! -e "$own/container.local.env.away" ]]
then pass "on the host both are as they were"; else fail "on the host both are as they were"; fi
docker rm -f "$IT_CID" >/dev/null 2>&1

# ── 5. A link in its place ───────────────────────────────────────────────────
# It could lead to any file of this machine, so the container gets nothing of it, and the rest.
printf 'FROM_ELSEWHERE=madeup-elsewhere\n' > "$dir/elsewhere.env"
rm -f "$own/container.local.env"; ln -s "$dir/elsewhere.env" "$own/container.local.env"
launcher_up open "$proj" || it_finish
aenv="$(agent_exec "$IT_CID" "tr '\\0' '\\n' < /proc/1/environ" 2>&1)"
if grep -qF "WARNING: $own/container.local.env is a link, or no file, and is not read." "$IT_LAUNCH_ERR" \
   && grep -qx 'SHARED_ONLY=from container.env' <<<"$aenv" && ! grep -q madeup-elsewhere <<<"$aenv"
then pass "a link in the place of container.local.env is named and not read, and container.env still arrives"
else fail "a link in the place of container.local.env — said: $(grep -c 'is a link, or no file' "$IT_LAUNCH_ERR"), container.env: $(grep -c '^SHARED_ONLY=' <<<"$aenv"), of the other file: $(grep -c madeup-elsewhere <<<"$aenv")"; fi

it_finish
