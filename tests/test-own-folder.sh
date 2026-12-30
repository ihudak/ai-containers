#!/usr/bin/env bash
# tests/test-own-folder.sh — a run stays with the folder that it started from.
#
# sandbox.sh and build.sh load more of their own scripts, and read what the project says,
# well after their start. By the path that could be another folder's by then, where a
# container can write above it, and its scripts would run on this computer. So the folder is
# entered, and has to be the one of the start (sandbox-common.sh: `_ac_in_dir()`).
#
# No docker: a fake one writes down what it was called with.
set -uo pipefail

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
ENGINE_DIR="$REPO_DIR"; [[ -f "$REPO_DIR/base/entrypoint.sh" ]] && ENGINE_DIR="$REPO_DIR/base"

fails=0
pass() { printf 'PASS: %s\n' "$1"; }
fail() { printf 'FAIL: %s\n' "$1"; fails=$((fails + 1)); }
is() { if [[ "$2" == "$3" ]]; then pass "$1"; else fail "$1: expected [$2], got [$3]"; fi; }

TMP="$(mktemp -d)" && TMP="$(cd -P -- "$TMP" && pwd -P)" || { printf 'SCAFFOLD-FAILED: mktemp -d\n'; exit 1; }
trap 'chmod -R u+rwX "$TMP" 2>/dev/null; rm -rf "$TMP"' EXIT
export HOME="$TMP/home" AI_CONTAINER_GROUP_INIT=clean; mkdir -p "$HOME" "$TMP/bin"
unset GITHUB_TOKEN GITHUB_PERSONAL_ACCESS_TOKEN IMAGE_NAME SANDBOX_CONF NO_CACHE AI_CONTAINER_GROUP SANDBOX_COPIES SANDBOX_MODE SANDBOX_WORKDIR \
  VAULT_PATH SPECS_PATH DOCS_PATH ARCHITECTURE_REPO_PATH REPOS EXTRA_MOUNTS TOOLS_D_DIR
# shellcheck source=lib-build-guard.sh
source "$REPO_DIR/tests/lib-build-guard.sh"
build_guard_check "$ENGINE_DIR" || { printf '\n%d failure(s)\n' "$fails"; exit 1; }

export CALLS="$TMP/calls" RAN="$TMP/ran"
cat > "$TMP/bin/docker" <<FAKE
#!/usr/bin/env bash
printf '%s\n' "\$1" >> "\$CALLS"
case "\$1" in
  volume) [[ "\$*" == *-vartmp-* || "\$*" == *-cache-* ]] && exec bash "$REPO_DIR/tests/lib-fake-docker-volume.sh" "$TMP/volumes" "\$@"; exit 0 ;;
  # An image with labels, of other files and settings: so each launch works out both digests.
  ps) [[ -z "\${SWAP:-}" || -e "$TMP/was" ]] || { mv "$TMP/p/.ai-containers" "$TMP/was" && mv "$TMP/other" "$TMP/p/.ai-containers"; }; exit 0 ;;
  image) [[ "\$*" != *payload-digest* ]] || printf '%064d %064d\n' 0 0; exit 0 ;;
esac
exit 0
FAKE
chmod +x "$TMP/bin/docker"

# One engine, and another folder whose scripts only say that they ran. host_checkout_preflight, which both
# scripts call right after their start, puts that one in the place of the first.
P="$TMP/p" E="$TMP/p/.ai-containers"
engine() {
  rm -rf "$P" "$TMP/other" "$TMP/was"; mkdir -p "$E" "$TMP/other"
  ( cd "$ENGINE_DIR" && cp -Rp ./*.sh Dockerfile Dockerfile.seed .dockerignore sandbox.conf ./*.d "$E/" ) || { printf 'SCAFFOLD-FAILED: cp\n'; exit 1; }
  printf 'IMAGE_NAME=own-folder-test\n' > "$E/sandbox.env"
  cp -R "$E/." "$TMP/other/"
  local f; for f in "$TMP/other"/*.sh; do printf 'printf "%%s\\n" "%s" >> "$RAN"\nreturn 0 2>/dev/null\nexit 0\n' "${f##*/}" > "$f"; done
  if [[ -n "${1:-}" ]]; then printf 'host_checkout_preflight() { mv "%s" "%s" && mv "%s" "%s"; }\n' "$E" "$TMP/was" "$TMP/other" "$E" >> "$E/host-preflight.sh"; fi
}
# called <script> [<variable>=<value>]…: RC, OUT; what docker was called with in $CALLS, what ran of the other in $RAN.
called() {
  local what=("./$1"); shift; : > "$CALLS"; : > "$RAN"
  [[ "${what[0]}" == ./build.sh ]] || what+=(open)
  OUT="$(cd "$E" && env "$@" PATH="$TMP/bin:$PATH" "$BASH" "${what[@]}" 2>&1 </dev/null)"; RC=$?
}

engine; called sandbox.sh
[[ "$RC" == 0 ]] && grep -qx run "$CALLS" && pass "the premise: a launch gets to docker run" || fail "the premise: a launch gets to docker run: $RC $OUT"
[[ "$OUT" == *"was NOT built from the files and the build-time settings"* ]] && pass "and compares both digests on the way" || fail "and compares both digests on the way: $OUT"
# The numbers of a folder come from stat. Without any, only what copies need is refused.
mkdir "$TMP/no-stat"; printf '#!/bin/sh\nexit 1\n' > "$TMP/no-stat/stat"; chmod +x "$TMP/no-stat/stat"
out="$(PATH="$TMP/no-stat:$PATH" "$BASH" -c 'source "$1/sandbox-common.sh"; printf "[%s] " "$_ac_script_dir_id"; ai_containers_config_digest "$1" >/dev/null; echo "$?"' _ "$E" 2>&1)"
is "where the system says of no folder which one it is: worked out all the same" "[] 0" "$out"
out="$("$BASH" -c 'source "$1/sandbox-common.sh"; _ac_script_dir_id=""; ai_containers_config_digest "$1"; echo "$?"' _ "$E" 2>&1)"
is "but not where only this one was away at the start" "ERROR: $E is another folder than at the start. See what stands there. 2" "$(tr '\n' ' ' <<< "$out" | sed 's/ $//')"

engine swap; called sandbox.sh
[[ "$RC" != 0 && "$OUT" == *"ERROR: $E is another folder than at the start"* ]] && pass "another folder there by then: the launch ends, and says it" || fail "another folder there by then: the launch ends, and says it: $RC $OUT"
is "  … with no script of that one run" "" "$(cat "$RAN")"
grep -qx run "$CALLS" && fail "  … and no container" || pass "  … and no container"
engine swap; called sandbox.sh SANDBOX_COPIES=on
[[ "$RC" != 0 && ! -s "$RAN" ]] && ! grep -qx run "$CALLS" && pass "the same with copies" || fail "the same with copies: $RC, ran: $(cat "$RAN"); $OUT"
# What goes into the container is read late, from container.env and container.local.env. A later look ends the
# launch as well, so what is asked is whether any of the other folder's two was read before.
engine; printf 'A=1\n' > "$E/container.env"; called sandbox.sh
[[ "$RC" == 0 && "$OUT" == *"Injecting project env-file: $E/container.env"* ]] && pass "the premise: container.env is read" || fail "the premise: container.env is read: $RC $OUT"
engine; for f in container.env container.local.env; do printf 'A=1\n' > "$TMP/other/$f"; done; called sandbox.sh SWAP=1
[[ -e "$TMP/was" && "$RC" != 0 && "$OUT" == *"ERROR: $E is another folder than at the start"* && "$OUT" != *Injecting* ]] && ! grep -qx run "$CALLS" \
  && pass "another folder there when these two are read: none of that one's is" || fail "another folder there when these two are read: $RC $OUT"

engine swap; called build.sh
[[ "$RC" != 0 && ! -s "$RAN" && "$OUT" == *"ERROR: $E is another folder than at the start"* ]] && ! grep -qx build "$CALLS" && pass "and a build" || fail "and a build: $RC, ran: $(cat "$RAN"); $OUT"
# In build_image() a later look ends the build as well, so the function that writes the allowlists is asked by itself.
engine
out="$("$BASH" -c 'source "$1/build.sh"; mv "$1" "$2" && mv "$3" "$1" || exit 9; rc=0; generate_allowlists || rc=$?; echo "$rc"' _ "$E" "$TMP/was" "$TMP/other" 2>&1)"
is "the allowlists are not written into another folder, and that is no success" \
  "ERROR: $E is another folder than at the start. See what stands there. 1 " "$(tr '\n' ' ' <<< "$out")$(cd "$E" && ls allowlist-*.txt 2>/dev/null)"

# The digests: from inside, as for this very folder, and by the path, as for any other one.
engine
cat > "$TMP/both" <<'BOTH'
source "$1/sandbox-common.sh"
for f in ai_containers_config_digest ai_containers_payload_digest; do
  a="$("$f" "$1")"; b="$("$f" "$1/.")"
  [[ "$a" =~ ^[0-9a-f]{64}$ && "$a" == "$b" ]] && printf 'same '|| printf '%s: %s, %s ' "$f" "$a" "$b"
done
BOTH
both() { "$BASH" "$TMP/both" "$E" 2>&1; }
is "both digests are the same from inside and by the path" "same same " "$(both)"
config() { "$BASH" -c 'source "$1/sandbox-common.sh"; ai_containers_config_digest "$1"' _ "$E"; }
one="$(config)"
sed -E 's/^(kubectl|dtctl)=.*/\1=ON/; s/^ruby=.*/ruby=3.4.5/' "$ENGINE_DIR/sandbox.conf" > "$E/sandbox.conf"; echo 'repo=x/y' >> "$E/tools.d/dtctl.conf"
is "also with other settings" "same same " "$(both)"
[[ "$(config)" != "$one" ]] && pass "which change it" || fail "which change it: $one"
is "from another folder than the project's, too" "$(config)" "$(cd / && config)"
# With another configuration, named by a path from where this is called: it is that one's, in a build's labels
# as in a launch's check.
cp "$ENGINE_DIR/sandbox.conf" "$P/mine.conf"; sed -i.bak 's/^php=.*/php=ON/' "$P/mine.conf"
two="$(cd "$P" && SANDBOX_CONF=mine.conf config)"
[[ "$two" =~ ^[0-9a-f]{64}$ && "$two" != "$(config)" ]] && pass "SANDBOX_CONF by a relative path is what the digest goes by" || fail "SANDBOX_CONF by a relative path is what the digest goes by: $two"
# In sandbox.local.env it has never said what is built; the digest went by it, and still does.
two="$(SANDBOX_CONF="$P/mine.conf" config)"; echo "SANDBOX_CONF=$P/mine.conf" > "$E/sandbox.local.env"
is "a SANDBOX_CONF of sandbox.local.env: the digest goes by it, and the build does not" "$two $E/sandbox.conf ./sandbox.conf" \
  "$("$BASH" -c 'source "$1/sandbox-common.sh"; ai_containers_config_digest "$1"; _ac_in_own; echo "$config_shown $config_file"' _ "$E" | tr '\n' ' ' | sed 's/ $//')"
rm "$E/sandbox.local.env"
is "  … also where the folder has been entered already" "$two" "$(cd "$P" && SANDBOX_CONF=mine.conf "$BASH" -c 'source "$1/sandbox-common.sh"; _ac_in_own; ai_containers_config_digest "$1"' _ "$E")"

printf '\n%d failure(s)\n' "$fails"
exit "$(( fails > 0 ))"
