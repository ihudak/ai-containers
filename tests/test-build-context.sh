#!/usr/bin/env bash
# tests/test-build-context.sh — which files docker gets for an image, and out of which folder.
#
# docker reads the folder that it is given a moment later than build.sh looked at it, and
# hands a build the token where there is one. So build.sh takes what the Dockerfile copies
# out of the folder that it started from into one of its own first, with the modes, which
# count in docker's cache (build.sh: `_build_context()`).
#
# No docker: a fake one writes down what it was given while that is there.
set -uo pipefail

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
ENGINE_DIR="$REPO_DIR"; [[ -f "$REPO_DIR/base/entrypoint.sh" ]] && ENGINE_DIR="$REPO_DIR/base"

fails=0
pass() { printf 'PASS: %s\n' "$1"; }
fail() { printf 'FAIL: %s\n' "$1"; fails=$((fails + 1)); }
is() { if [[ "$2" == "$3" ]]; then pass "$1"; else fail "$1: expected [$2], got [$3]"; fi; }

TMP="$(mktemp -d)" && TMP="$(cd -P -- "$TMP" && pwd -P)" || { printf 'SCAFFOLD-FAILED: mktemp -d\n'; exit 1; }
trap 'chmod -R u+rwX "$TMP" 2>/dev/null; rm -rf "$TMP"' EXIT
export HOME="$TMP/home" TMPDIR="$TMP/tmp"; mkdir -p "$HOME" "$TMPDIR" "$TMP/bin" "$TMP/seen"
unset GITHUB_TOKEN GITHUB_PERSONAL_ACCESS_TOKEN IMAGE_NAME SANDBOX_CONF NO_CACHE AI_CONTAINER_GROUP
# shellcheck source=portability.sh
source "$REPO_DIR/tests/portability.sh"
# shellcheck source=lib-build-guard.sh
source "$REPO_DIR/tests/lib-build-guard.sh"
build_guard_check "$ENGINE_DIR" || { printf '\n%d failure(s)\n' "$fails"; exit 1; }

# listed <folder>: each name in it with its mode, a folder's without.
listed() { ( cd "$1" && find . -mindepth 1 | LC_ALL=C sort | while IFS= read -r f; do if [[ -d "$f" ]]; then printf '%s/\n' "$f"; else printf '%s %s\n' "$f" "$(p_stat_mode "$f")"; fi; done ); }
export SEEN="$TMP/seen"
cat > "$TMP/bin/docker" <<'FAKE'
#!/usr/bin/env bash
case "$1 ${2:-}" in
  # MEANWHILE: what happens on the host before the build, once.
  'image inspect') [[ -z "${MEANWHILE:-}" || -e "$SEEN/once" ]] || { : > "$SEEN/once"; bash -c "$MEANWHILE"; }; exit 1 ;;
  'build '*)
    printf '%s\n' "${!#}" > "$SEEN/from"; cp -Rp "${!#}" "$SEEN/context"
    [[ -z "${STOPPED:-}" ]] || kill -TERM "$PPID"
    exit "${BUILD_STATUS:-0}" ;;
esac
exit 0
FAKE
chmod +x "$TMP/bin/docker"; export PATH="$TMP/bin:$PATH"

E="$TMP/project/.ai-containers"
engine() {
  chmod -R u+rwX "$TMP/project" 2>/dev/null; rm -rf "$TMP/project" "$TMP/other"; mkdir -p "$TMP/project"
  mkdir "$E"; ( cd "$ENGINE_DIR" && cp -Rp ./*.sh Dockerfile Dockerfile.seed .dockerignore ./*.d "$E/" ) || { printf 'SCAFFOLD-FAILED: cp\n'; exit 1; }
  sed -E 's/^([a-z0-9-]+)=(ON|[0-9].*)$/\1=OFF/' "$ENGINE_DIR/sandbox.conf" > "$E/sandbox.conf"
  printf 'IMAGE_NAME=context-test\n' > "$E/sandbox.env"; echo 'EXTRA_MOUNTS=/private' > "$E/sandbox.local.env"
}
# build [<variable>=<value>]…: build.sh of that engine. RC, OUT, and what docker saw in $SEEN.
build() { rm -rf "${SEEN:?}"/*; OUT="$(env "$@" "$BASH" "$E/build.sh" 2>&1 </dev/null)"; RC=$?; LEFT="$(ls -A "$TMPDIR")"; }

engine; build
is "it is built" 0 "$RC"
from="$(cat "$SEEN/from" 2>/dev/null)"
[[ "$from" == "$TMPDIR"/ai-containers-build.* ]] && pass "docker gets a folder of the run's own" || fail "docker gets a folder of the run's own: $from: $OUT"
is "which is gone in the end" "" "$LEFT"
# What the Dockerfile copies, by a reading of its own: each word but the first and the last.
wanted="$( { printf '%s\n' ./Dockerfile ./.dockerignore; awk '$1 == "COPY" || $1 == "ADD" { for (i = 2; i < NF; i++) print "./" $i }' "$E/Dockerfile"; } | while IFS= read -r f; do ( cd "$E" && find "$f" | while IFS= read -r g; do if [[ -d "$g" ]]; then printf '%s/\n' "$g"; else printf '%s %s\n' "$g" "$(p_stat_mode "$g")"; fi; done ); done | LC_ALL=C sort -u)"
[[ "$(wc -l <<< "$wanted")" -gt 25 ]] && pass "the premise: the Dockerfile copies files" || fail "the premise: the Dockerfile copies files: $wanted"
is "in it is what the Dockerfile copies, with the modes, and nothing else" "$wanted" "$(listed "$SEEN/context" 2>/dev/null | LC_ALL=C sort -u)"
( cd "$SEEN/context" && find . -type f -exec cmp -s {} "$E/{}" \; -o -type f -print ) > "$TMP/differ" 2>&1; is "and as it stands there" "" "$(cat "$TMP/differ")"
[[ -s "$SEEN/context/allowlist-domains.txt" ]] && pass "the lists that build.sh makes among it" || fail "the lists that build.sh makes among it"
# Modes count in docker's cache, so they do not go by the umask of whoever builds.
before="$(listed "$SEEN/context")"; ( umask 077; rm -rf "${SEEN:?}"/*; "$BASH" "$E/build.sh" >/dev/null 2>&1 </dev/null )
is "the same modes with another umask" "$(grep -v 'allowlist-.*txt' <<< "$before")" "$(listed "$SEEN/context" | grep -v 'allowlist-.*txt')"
build BUILD_STATUS=7; is "a build that fails: its status, and nothing is left" "7 " "$RC $LEFT"
build STOPPED=1; [[ "$RC" != 0 ]] && is "one that is stopped: nothing is left" "" "$LEFT"
build TMPDIR="$TMP/no-such"; [[ "$RC" != 0 && ! -e "$SEEN/from" && "$OUT" == *"no temporary folder can be made in $TMP/no-such"* ]] && pass "no temporary folder: no build, and that is said" || fail "no temporary folder: no build, and that is said: $RC $OUT"
# Another folder by then.
mkdir "$TMP/other"; cp -R "$E/." "$TMP/other/"; rm "$TMP/other"/allowlist-*.txt
build MEANWHILE="mv '$E' '$E.was'; mv '$TMP/other' '$E'"
[[ "$RC" != 0 && ! -e "$SEEN/from" && "$OUT" == *"$E is another folder than at the start"* ]] && pass "another folder there by then: no build, and that is said" || fail "another folder there by then: no build, and that is said: $RC $(cat "$SEEN/from" 2>/dev/null) $OUT"
is "and nothing is written into that one" "" "$(cd "$E" && ls allowlist-*.txt 2>/dev/null)"
# ended <what> <what is said>, after the engine was changed.
ended() { build; [[ "$RC" != 0 && ! -e "$SEEN/from" && "$OUT" == *"$2"* && -z "$LEFT" ]] && pass "$1: no build, and it is named" || fail "$1: no build, and it is named: $RC $(cat "$SEEN/from" 2>/dev/null) $LEFT $OUT"; }
engine; rm "$E/agent-tmp.sh"; ended "a file that is not there" "agent-tmp.sh, which the Dockerfile copies, is not there"
engine; mv "$E/agent-tmp.sh" "$E/real"; ln -s real "$E/agent-tmp.sh"; ended "a link in a file's place" "agent-tmp.sh is a link"
engine; ln -s /etc/hostname "$E/services.d/x"; ended "a link in a folder" "services.d/x is a link"
engine; mkfifo "$E/tools.d/x"; ended "a pipe in a folder" "tools.d/x is a link"
engine; echo 'COPY ../x /x' >> "$E/Dockerfile"; ended "a path that leads out" "../x, which the Dockerfile copies, is not in the folder"
# Forms that the Dockerfile can come to have: more than one, options, another stage, which is no file here.
engine; printf 'COPY --chmod=755 version.sh tools-lib.sh /x/\nCOPY --from=builder /not/here /x\nADD https://example.invalid/x /x\nCOPY *.md.sh nvm-vers* /x/\n' >> "$E/Dockerfile"; echo v1 > "$E/nvm-version"; echo x > "$E/a.md.sh"
build; is "options, several files, another stage, a pattern: built" 0 "$RC"
is "with each of them" "a.md.sh nvm-version tools-lib.sh version.sh " "$(cd "$SEEN/context" 2>/dev/null && ls a.md.sh nvm-version tools-lib.sh version.sh 2>/dev/null | tr '\n' ' ')"

printf '\n%d failure(s)\n' "$fails"
exit "$(( fails > 0 ))"
