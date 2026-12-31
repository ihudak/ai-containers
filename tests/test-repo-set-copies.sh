#!/usr/bin/env bash
# What repo.sh does about copies of a registered repository that sets of copies have (copies-lib.sh):
# it writes to a base volume only while nobody copies from it, its containers say so by a label, and
# rm, reset and gc name the copies and leave them.
#
# Hermetic: a fake `docker` that logs every call, and a stand-in for copies-lib.sh with the one function
# that repo.sh asks (docs/superpowers/specs/2026-12-30-copies-of-repo-volumes-design.md).
set -uo pipefail
REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
ENGINE_DIR="$REPO_DIR"; [[ -f "$ENGINE_DIR/repo.sh" ]] || ENGINE_DIR="$REPO_DIR/base"
fails=0
pass() { printf 'PASS: %s\n' "$1"; }
fail() { printf 'FAIL: %s\n' "$1"; fails=$((fails + 1)); }
check() { if [[ "$2" == "$3" ]]; then pass "$1"; else fail "$1 (expected '$2', got '$3')"; fi; }
TMP="$(mktemp -d)" || { printf 'SCAFFOLD-FAILED: mktemp -d\n'; exit 1; }
TMP="$(cd "$TMP" && pwd -P)"
trap 'rm -rf "$TMP"' EXIT
export HOME="$TMP/home"; mkdir -p "$HOME/.ai-containers" "$TMP/bin" "$TMP/src" "$TMP/engine"
printf 'x\n' > "$TMP/src/file"
unset SANDBOX_UID SANDBOX_GID REPO_SEED_IMAGE REPO_VOLUME_PREFIX SELINUX_LABEL DOCKER_HOST
export REPO_BACKEND=volume TMP DOCKER_LOG="$TMP/docker.log"
# shellcheck source=shared-files.sh
source "$ENGINE_DIR/shared-files.sh"
for f in "${AI_CONTAINERS_SHARED_FILES[@]}"; do [[ "$f" == copies* || ! -f "$ENGINE_DIR/$f" ]] || cp "$ENGINE_DIR/$f" "$TMP/engine/"; done
cat > "$TMP/engine/copies-lib.sh" <<'E1'
copies_volumes_of() {
  cat > /dev/null      # as docker can read what stands there
  COPIES_VOLUMES=()
  echo "asked:$1" >> "$DOCKER_LOG"
  if [[ -z "$1" ]]; then mapfile -t COPIES_VOLUMES < <(cat "$TMP"/volumes.[a-z]* 2>/dev/null)
  elif [[ -s "$TMP/volumes.$1" ]]; then mapfile -t COPIES_VOLUMES < "$TMP/volumes.$1"; fi
  [[ ! -e "$TMP/volumes.short" ]] || return 2
}
E1
export FAKE_CLAIMS="$TMP/claims" FAKE_CLAIM="$REPO_DIR/tests/lib-fake-claim.sh"      # what stands for a claim on a base volume
cat > "$TMP/bin/docker" <<'FAKE'
#!/usr/bin/env bash
source "$FAKE_CLAIM"; fake_claim "$@"
# Docker is started anew at that call: what stands for a claim is gone.
if [[ -e "$TMP/anew-at" && "$*" == $(cat "$TMP/anew-at")* ]]; then fake_claims_end; fi
printf '%s\n' "${*//$'\n'/ }" >> "$DOCKER_LOG"
case "$1 ${2:-}" in
  "image inspect") exit 0 ;;
  "volume inspect") [[ -e "$TMP/no-base" || "$*" != *-repo-app* ]] && { echo "no such volume" >&2; exit 1; }; case "$*" in *ai-containers.repo*) echo app ;; *ai-containers.source*) echo https://example.com/app.git ;; esac; exit 0 ;;
  "volume ls") exit 0 ;;
  "volume create"|"volume rm") exit 0 ;;
  "info "*) [[ "$*" != *.ID* ]] || echo DAEMON:ONE; [[ "$*" == *.ID* ]] || echo '[]'; exit 0 ;;
  "ps "*) [[ ! -e "$TMP/no-ps" ]] || exit 1; case "$*" in *base-copying*) cat "$TMP/copying" 2>/dev/null ;; esac; exit 0 ;;
  "run "*) [[ "$*" != *' inspect /dst'* ]] || printf 'PRIMARY|main\nEND|\n'
           ls "$HOME/.ai-containers/.bases/DAEMON:ONE"/*/ 2>/dev/null | grep -c '^writing\.' > "$TMP/claimed"; exit "$(cat "$TMP/run-rc" 2>/dev/null || echo 0)" ;;
esac
exit 0
FAKE
chmod +x "$TMP/bin/docker"; export PATH="$TMP/bin:$PATH"
printf 'app|path|%s|1|1|volume\n' "$TMP/src" > "$HOME/.ai-containers/repos.conf"
repo() { : > "$DOCKER_LOG"; rm -f "$TMP/claimed"; bash "$TMP/engine/repo.sh" "$@" > "$TMP/out" 2>&1 </dev/null; RC=$?; }
ran() { grep -c '^run ' "$DOCKER_LOG"; }
out() { tr '\n' ' ' < "$TMP/out" | cut -c1-700; }
on_record() { find "$HOME/.ai-containers/.bases" -type f 2>/dev/null | wc -l | tr -d ' '; }

for how in sync reset; do
  args=("$how" app); [[ "$how" == sync ]] || args+=(--yes)
  repo "${args[@]}"
  check "$how writes to the base under its claim, and gives it back" "0|1|0" "$RC|$(cat "$TMP/claimed" 2>/dev/null)|$(on_record)"
  grep -q '^run .*--label ai-containers\.base-writing=ai-containers-repo-app ' "$DOCKER_LOG" && grep -q '^run .*--name ai-containers-' "$DOCKER_LOG" \
    && pass "  … in a container that says so, and has a name" || fail "  … the container: $(grep '^run ' "$DOCKER_LOG" | cut -c1-300)"
  echo "set-maker-3||ai-containers-repo-app|" > "$TMP/copying"; repo "${args[@]}"
  [[ "$RC" != 0 && "$(ran)" == 0 ]] && grep -q 'set-maker-3 is copying from it' "$TMP/out" \
    && pass "$how while a copy is made from it: refused, nothing is run, and it is said who copies" || fail "$how while a copy is made (rc $RC, runs $(ran)): $(out)"
  check "  … and nothing stays on record" 0 "$(on_record)"
  rm -f "$TMP/copying"
  : > "$TMP/no-base"; repo "${args[@]}"
  check "$how where the base is gone seeds it anew, under a claim as well" "0|1" "$RC|$(cat "$TMP/claimed" 2>/dev/null)"
  rm -f "$TMP/no-base"
  echo 7 > "$TMP/run-rc"; repo "${args[@]}"; rm -f "$TMP/run-rc"
  check "$how that fails gives its claim back as well" "1|0" "$RC|$(on_record)"
done

# Docker is started anew, and with that what kept others from the volume is gone.
synced() { cut -d'|' -f5 "$HOME/.ai-containers/repos.conf"; }
for how in sync reset; do
  args=("$how" app); [[ "$how" == sync ]] || args+=(--yes)
  # Before anything was written: under the claim docker is asked who has the volume mounted.
  printf 'app|path|%s|1|1|volume\n' "$TMP/src" > "$HOME/.ai-containers/repos.conf"
  echo "ps --quiet" > "$TMP/anew-at"; repo "${args[@]}"; rm -f "$TMP/anew-at"
  [[ "$RC" != 0 && "$(ran)" == 0 && "$(synced)" == 1 && "$(on_record)" == 0 ]] && grep -q 'what kept others from volume ai-containers-repo-app meanwhile has ended' "$TMP/out" \
    && pass "$how where docker is started anew before it has begun: nothing is written, and it is no sync that is over" || fail "$how where docker is started anew before it has begun (rc $RC, runs $(ran), synced $(synced), left $(on_record)): $(out)"
  # While its container writes, which everybody sees by its own label: that goes on to its end.
  echo "run --rm --name ai-containers-repo-sh" > "$TMP/anew-at"; repo "${args[@]}"
  [[ "$RC" == 0 && "$(ran)" == 1 && "$(on_record)" == 0 ]] && ! grep -q 'has ended' "$TMP/out" && pass "  … while it writes: that goes on to its end" || fail "  … while it writes (rc $RC, runs $(ran), left $(on_record)): $(out)"
  # And where that is ended with it, nobody says that it is synced.
  printf 'app|path|%s|1|1|volume\n' "$TMP/src" > "$HOME/.ai-containers/repos.conf"
  echo 137 > "$TMP/run-rc"; repo "${args[@]}"; rm -f "$TMP/run-rc" "$TMP/anew-at"
  [[ "$RC" != 0 && "$(synced)" == 1 && "$(on_record)" == 0 ]] && pass "  … and where its container is ended as well: a failure" || fail "  … where its container is ended as well (rc $RC, synced $(synced), left $(on_record)): $(out)"
done
printf 'app|path|%s|1|1|volume\n' "$TMP/src" > "$HOME/.ai-containers/repos.conf"
# The same for a git repository, whose container is started in another place, and for a first clone.
for how in sync reset clone; do
  args=(sync app); [[ "$how" != reset ]] || args=(reset app --yes)
  printf 'app|git|https://example.com/app.git|1|1|volume\n' > "$HOME/.ai-containers/repos.conf"
  echo "volume inspect" > "$TMP/anew-at"; [[ "$how" != clone ]] || { : > "$TMP/no-base"; echo "volume create" > "$TMP/anew-at"; }
  repo "${args[@]}"; rm -f "$TMP/anew-at"; wrote="$(grep '^run ' "$DOCKER_LOG" | grep -c 'base-writing')"
  [[ "$RC" != 0 && "$wrote" == 0 && "$(synced)" == 1 && "$(on_record)" == 0 ]] && grep -q 'what kept others from volume ai-containers-repo-app meanwhile has ended' "$TMP/out" \
    && pass "git, $how where docker is started anew before it has begun: nothing is written" || fail "git, $how where docker is started anew before it has begun (rc $RC, wrote $wrote, synced $(synced), left $(on_record)): $(out)"
  repo "${args[@]}"; [[ "$RC" == 0 && "$(cat "$TMP/claimed")" == 1 ]] && pass "  … and without that it goes through, under its claim" || fail "  … and without that (rc $RC, claimed $(cat "$TMP/claimed" 2>&1)): $(out)"
  rm -f "$TMP/no-base"
done
# add makes the volume, and another home can have the repository registered as well.
: > "$HOME/.ai-containers/repos.conf"; : > "$TMP/no-base"
repo add app "$TMP/src"; check "add fills the new volume under a claim, and gives it back" "0|1|0" "$RC|$(cat "$TMP/claimed" 2>/dev/null)|$(on_record)"
: > "$HOME/.ai-containers/repos.conf"; echo "set-maker-3||ai-containers-repo-app|" > "$TMP/copying"; repo add app "$TMP/src"; rm -f "$TMP/copying" "$TMP/no-base"
[[ "$RC" != 0 && "$(ran)" == 0 && ! -s "$HOME/.ai-containers/repos.conf" ]] && ! grep -q '^volume create' "$DOCKER_LOG" && grep -q 'set-maker-3 is copying from it' "$TMP/out" \
  && pass "  … and makes none while somebody is at one of that name" || fail "  … add while somebody is at it (rc $RC): $(out)"
printf 'app|path|%s|1|1|volume\n' "$TMP/src" > "$HOME/.ai-containers/repos.conf"
# A docker that cannot start a container, as with a full disk, still removes a volume.
echo 'docker: no space left on device' > "$FAKE_CLAIMS/.refused"
repo sync app; [[ "$RC" != 0 && "$(ran)" == 0 ]] && grep -q 'docker does not start the container that stands for that (docker: no space left on device)' "$TMP/out" && pass "where docker starts nothing, sync is refused, with what docker says" || fail "sync where docker starts nothing (rc $RC): $(out)"
repo rm app --yes; [[ "$RC" == 0 ]] && grep -q '^volume rm ai-containers-repo-app' "$DOCKER_LOG" && pass "  … and rm goes on" || fail "  … and rm (rc $RC): $(out)"
rm -f "$FAKE_CLAIMS/.refused" "$FAKE_CLAIMS/.args"; printf 'app|path|%s|1|1|volume\n' "$TMP/src" > "$HOME/.ai-containers/repos.conf"
check "nothing is left of any claim" "" "$(ls "$FAKE_CLAIMS")"

echo "set-maker-3||ai-containers-repo-app|" > "$TMP/copying"; repo rm app --yes; rm -f "$TMP/copying"
[[ "$RC" != 0 ]] && ! grep -q '^volume rm' "$DOCKER_LOG" && grep -q 'set-maker-3 is copying from it' "$TMP/out" && grep -q '^app|' "$HOME/.ai-containers/repos.conf" \
  && pass "rm while a copy is made from it: refused, the volume and the entry stay" || fail "rm while a copy is made (rc $RC): $(out)"
: > "$TMP/no-ps"
for how in sync reset rm; do
  args=("$how" app); [[ "$how" == sync ]] || args+=(--yes)
  repo "${args[@]}"
  [[ "$RC" != 0 && "$(ran)" == 0 ]] && ! grep -q '^volume rm' "$DOCKER_LOG" && grep -q 'nobody can say whether a copy is being made from it: docker does not say what runs' "$TMP/out" \
    && pass "$how where docker does not say what runs: refused, and it is said why" || fail "$how where docker does not say what runs (rc $RC): $(out)"
done
rm -f "$TMP/no-ps"
# A git repository: what only looks at the base keeps nobody from copying, what writes to it does.
printf 'app|git|https://example.com/app.git|1|1|volume\n' > "$HOME/.ai-containers/repos.conf"
repo sync app
grep -q '^run .*--label ai-containers\.base-writing=ai-containers-repo-app .* pull /dst' "$DOCKER_LOG" && pass "git: the container that pulls says so" || fail "git: the container that pulls: $(grep '^run ' "$DOCKER_LOG" | cut -c1-400)"
echo "set-maker-3||ai-containers-repo-app|" > "$TMP/copying"; repo reset app --yes; rm -f "$TMP/copying"
looks="$(grep '^run .* inspect /dst' "$DOCKER_LOG")"
[[ -n "$looks" && "$looks" != *base-writing* ]] && ! grep -q '^run .* reset /dst' "$DOCKER_LOG" && pass "  … the one that looks before a reset does not" || fail "  … the look before a reset: $(grep '^run ' "$DOCKER_LOG" | cut -c1-400)"
printf 'app|path|%s|1|1|volume\n' "$TMP/src" > "$HOME/.ai-containers/repos.conf"

sets=(ai-containers-copy-app-0a1b2c3d4e5f 2 /work/bookstore/.ai-containers DAEMON:ONE known
      ai-containers-copy-app-ffff00001111 5 /work/library/.ai-containers DAEMON:TWO known
      ai-containers-copy-app-222233334444 "" "" DAEMON:ONE lost
      ai-containers-copy-app-333344445555 "" /not/plugged/in DAEMON:ONE away)
printf '%s\n' "${sets[@]}" > "$TMP/volumes.app"
for how in reset rm gc; do
  case "$how" in reset) args=(reset app --yes) ;; rm) args=(rm app --yes) ;; gc) args=(gc --yes) ;; esac
  printf 'app|path|%s|1|1|volume\n' "$TMP/src" > "$HOME/.ai-containers/repos.conf"
  repo "${args[@]}"
  check "$how with copies in sets: it goes on" 0 "$RC"
  if grep -q 'set 2 of /work/bookstore' "$TMP/out" && grep -q 'ai-containers-copy-app-0a1b2c3d4e5f' "$TMP/out" && grep -q 'set 5 of /work/library.*another Docker' "$TMP/out" \
     && grep -q 'ai-containers-copy-app-222233334444.*no set' "$TMP/out" && grep -q 'ai-containers-copy-app-333344445555.*whose folder is not there, or cannot be read: /not/plugged/in' "$TMP/out"
  then pass "  … names each, one in another Docker, one that belongs to no set, and one whose set nobody can look for"; else fail "  … $how does not name them: $(out)"; fi
  ! grep -q '^volume rm .*-copy-' "$DOCKER_LOG" && pass "  … and removes none of them" || fail "  … $how removed one: $(grep '^volume rm' "$DOCKER_LOG")"
  grep -q '\./copies\.sh rm <n>' "$TMP/out" && pass "  … and says what does remove them" || fail "  … $how does not say what removes them: $(out)"
done
printf 'app|path|%s|1|1|volume\nlib|path|%s|1|1|volume\n' "$TMP/src" "$TMP/src" > "$HOME/.ai-containers/repos.conf"
printf '%s\n' ai-containers-copy-lib-010203040506 4 /work/bookstore/.ai-containers DAEMON:ONE known > "$TMP/volumes.lib"; repo gc --yes
grep -q copy-app-0a1b2c3d4e5f "$TMP/out" && grep -q copy-lib-010203040506 "$TMP/out" && pass "gc names those of every repository" || fail "gc names those of every repository: $(out)"
check "  … and asks for them once, not once for each" "asked:" "$(grep '^asked:' "$DOCKER_LOG")"
printf 'app|path|%s|1|1|volume\n' "$TMP/src" > "$HOME/.ai-containers/repos.conf"; repo gc --yes
grep -q copy-lib-010203040506 "$TMP/out" && pass "  … those of a repository that is not registered any more as well" || fail "  … those of one that is not registered any more: $(out)"
printf 'app|path|%s|1|1|volume\nlib|path|%s|1|1|volume\n' "$TMP/src" "$TMP/src" > "$HOME/.ai-containers/repos.conf"
repo gc --repo lib --yes; ! grep -q copy-app- "$TMP/out" && grep -q copy-lib- "$TMP/out" && pass "  … or of the one that it is told" || fail "  … gc --repo lib: $(out)"
grep -q 'add the repository again' <<< "$(bash "$TMP/engine/repo.sh" rm app --yes 2>&1 </dev/null; printf 'app|path|%s|1|1|volume\n' "$TMP/src" > "$HOME/.ai-containers/repos.conf"; bash "$TMP/engine/repo.sh" rm app --yes 2>&1 </dev/null)" \
  && pass "rm says what it takes to go on in one of them" || fail "rm does not say what it takes to go on in one of them"
: > "$TMP/volumes.short"; printf 'app|path|%s|1|1|volume\n' "$TMP/src" > "$HOME/.ai-containers/repos.conf"; repo reset app --yes; rm -f "$TMP/volumes.short"
cp "$TMP/out" "$TMP/out.short"; grep -q 'there can be more' "$TMP/out" && pass "a list that may lack some is said to be one" || fail "a list that may lack some — $(out)"
grep -q 'copy-app-0a1b2c3d4e5f.*another Docker' "$TMP/out.short" && fail "one in this Docker is not said to be in another" || pass "one in this Docker is not said to be in another"
rm -f "$TMP/volumes.app" "$TMP/volumes.lib"
: > "$TMP/volumes.short"
for how in reset rm gc; do
  case "$how" in reset) args=(reset --all --yes) ;; rm) args=(rm app --yes) ;; gc) args=(gc --yes) ;; esac
  printf 'app|path|%s|1|1|volume\nlib|path|%s|1|1|volume\n' "$TMP/src" "$TMP/src" > "$HOME/.ai-containers/repos.conf"; repo "${args[@]}"
  check "$how: a list that is empty, and may lack some: said once, and no copy is announced" "1 0" \
    "$(grep -c 'could not be told' "$TMP/out") $(grep -c 'belong to sets of copies\|To go on in one of these\|there can be more' "$TMP/out")"
done
rm -f "$TMP/volumes.short"
printf 'app|path|%s|1|1|volume\n' "$TMP/src" > "$HOME/.ai-containers/repos.conf"; repo rm app --yes
! grep -q 'To go on in one of these\|could not be told' "$TMP/out" && pass "rm without such copies says nothing of them" || fail "rm without such copies: $(out)"
printf 'app|path|%s|1|1|volume\n' "$TMP/src" > "$HOME/.ai-containers/repos.conf"
repo reset app --yes
! grep -q 'belong to sets of copies\|copies\.sh rm <n>' "$TMP/out" && pass "without such copies nothing is said of them" || fail "without such copies: $(out)"
mv "$TMP/engine/copies-lib.sh" "$TMP/away"; repo sync app; check "without copies-lib.sh, as in an engine of before, repo.sh works" 0 "$RC"; repo rm app --yes; ! grep -q 'To go on in one' "$TMP/out" && pass "  … and rm names no copies" || fail "  … rm names copies: $(out)"; mv "$TMP/away" "$TMP/engine/copies-lib.sh"

printf '\n%d failure(s)\n' "$fails"
exit "$fails"
