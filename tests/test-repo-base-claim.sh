#!/usr/bin/env bash
# Nobody copies from a repository's base volume while somebody writes to it, nor the other way
# round (sandbox-common.sh: `repo_base_claim()`): repo.sh sync and reset replace its .git last of
# all, and a copy made meanwhile would be half of the old one and half of the new one.
#
# Two that begin at one moment cannot be brought about by waiting for it. So docker, which the
# function asks last, starts the other one here, at that very step.
#
# Hermetic: a fake `docker`.
set -uo pipefail
REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
ENGINE_DIR="$REPO_DIR"; [[ -f "$ENGINE_DIR/sandbox-common.sh" ]] || ENGINE_DIR="$REPO_DIR/base"
fails=0
pass() { printf 'PASS: %s\n' "$1"; }
fail() { printf 'FAIL: %s\n' "$1"; fails=$((fails + 1)); }
check() { if [[ "$2" == "$3" ]]; then pass "$1"; else fail "$1 (expected '$2', got '$3')"; fi; }
# shellcheck source=portability.sh
source "$REPO_DIR/tests/portability.sh"
TMP="$(mktemp -d)" || { printf 'SCAFFOLD-FAILED: mktemp -d\n'; exit 1; }
TMP="$(cd "$TMP" && pwd -P)"; TMP_OWNER="$BASHPID"
trap '[[ "$BASHPID" == "$TMP_OWNER" ]] && { kill $(cat "$TMP"/*.pid 2>/dev/null) 2>/dev/null; rm -rf "$TMP"; }' EXIT
export HOME="$TMP/home" ENGINE_DIR TMP; mkdir -p "$HOME" "$TMP/bin"
unset REPO_VOLUME_PREFIX DOCKER_HOST
cat > "$TMP/bin/docker" <<'FAKE'
#!/usr/bin/env bash
case "$1" in
  info) [[ ! -e "$TMP/no-info" ]] || exit 1; cat "$TMP/daemon" ;;
  ps)
    [[ ! -e "$TMP/no-ps" ]] || exit 1
    # The other one begins now, once.
    if [[ -s "$TMP/at-ps" ]]; then mv "$TMP/at-ps" "$TMP/at-ps.now"; bash "$TMP/at-ps.now"; fi
    for a in "$@"; do case "$a" in label=*) grep -F "${a#label=} " "$TMP/running" 2>/dev/null | cut -d' ' -f2 ;; esac; done ;;
esac
exit 0
FAKE
chmod +x "$TMP/bin/docker"; export PATH="$TMP/bin:$PATH"
echo DAEMON:ONE > "$TMP/daemon"; : > "$TMP/running"
# one <name> <volume> <what> [hold]: a process of its own that claims; with hold it stays until it is told to go.
cat > "$TMP/one.sh" <<'E1'
source "$ENGINE_DIR/sandbox-common.sh"
rc=0; repo_base_claim "$2" "$3" || rc=$?
printf '%s|%s' "$rc" "$BASE_HOLDER" > "$TMP/$1.said"
[[ "${4:-}" == hold ]] || { repo_base_release "$2"; exit 0; }
echo "$$" > "$TMP/$1.pid"; while [[ -e "$TMP/$1.pid" ]]; do sleep 0.05; done; repo_base_release "$2"; : > "$TMP/$1.gone"
E1
one() { rm -f "$TMP/$1.said" "$TMP/$1.gone"; bash "$TMP/one.sh" "$@" </dev/null; }
hold() { one "$@" hold & for _ in $(seq 1 200); do [[ -s "$TMP/$1.pid" ]] && return 0; sleep 0.05; done; fail "scaffold: $1 did not begin"; }
let_go() { rm -f "$TMP/$1.pid"; for _ in $(seq 1 200); do [[ -e "$TMP/$1.gone" ]] && return 0; sleep 0.05; done; }
said() { cat "$TMP/$1.said" 2>/dev/null; }
left() { find "$HOME/.ai-containers/.bases" -type f 2>/dev/null | wc -l | tr -d ' '; }
V=ai-containers-repo-app

one a "$V" copying; check "nobody is at it: one may copy" "0|" "$(said a)"
one a "$V" writing; check "  … or write" "0|" "$(said a)"
check "  … and nothing stays on record" 0 "$(left)"

hold a "$V" copying
one b "$V" copying; check "two may copy at once" "0|" "$(said b)"
one b "$V" writing; [[ "$(said b)" == '1|'*copying* ]] && pass "nobody writes while one copies, and it is said who is at it: $(said b)" || fail "nobody writes while one copies — got $(said b)"
one b ai-containers-repo-other writing; check "another base is another matter" "0|" "$(said b)"
hold b "$V" writing
check "  … and one that was refused has nothing on record, also while it goes on" 1 "$(left)"
let_go b
let_go a
hold a "$V" writing
one b "$V" copying; [[ "$(said b)" == '1|'*writing* ]] && pass "nobody copies while one writes" || fail "nobody copies while one writes — got $(said b)"
one b "$V" writing; [[ "$(said b)" == '1|'* ]] && pass "and whoever writes is alone" || fail "whoever writes is alone — got $(said b)"
echo DAEMON:TWO > "$TMP/daemon"
one b "$V" copying; check "a volume of that name in another Docker is another volume" "0|" "$(said b)"
echo DAEMON:ONE > "$TMP/daemon"
kill -KILL "$(cat "$TMP/a.pid")"; rm -f "$TMP/a.pid"; wait 2>/dev/null
one b "$V" copying; check "the record of a process that was killed counts for nothing" "0|" "$(said b)"
check "  … and goes" 0 "$(left)"

hold a "$V" writing
cat > "$TMP/unasked.sh" <<'E3'
source "$ENGINE_DIR/sandbox-common.sh"
eval "$(declare -f _seed_proc | sed '1s/_seed_proc/_seed_proc_real/')"
_seed_proc() { [[ "$1" != "$(cat "$TMP/a.pid")" ]] || return 0; _seed_proc_real "$1"; }     # as a ps that does not start
rc=0; repo_base_claim "$1" copying || rc=$?; printf '%s|%s' "$rc" "$BASE_HOLDER" > "$TMP/b.said"
E3
bash "$TMP/unasked.sh" "$V"
[[ "$(said b)" == '2|'*"$(cat "$TMP/a.pid")"* ]] && pass "a process that is there, and of which nobody can tell since when it runs: that cannot be told" || fail "a process that cannot be asked — got $(said b)"
one b "$V" copying; [[ "$(said b)" == '1|'* ]] && pass "  … and its record stays" || fail "  … its record is gone: $(said b)"
let_go a

# The number of a process that is gone can be another one's by now: this test's own, say.
mkdir -p "$HOME/.ai-containers/.bases/DAEMON:ONE/$V"; printf '%s 1\n' "$$" > "$HOME/.ai-containers/.bases/DAEMON:ONE/$V/writing.$$"
one b "$V" copying; check "the number of a process that is gone, which another one has now, counts for nothing, and the record goes" "0| 0" "$(said b) $(left)"

# Its container can live on.
echo "ai-containers.base-writing=$V helper-7" > "$TMP/running"
one b "$V" copying; [[ "$(said b)" == '1|'*helper-7* ]] && pass "a container that still writes counts, and is named" || fail "a container that still writes counts — got $(said b)"
echo "ai-containers.base-copying=$V helper-8" > "$TMP/running"
one b "$V" copying; check "one that still copies keeps nobody from copying" "0|" "$(said b)"
one b "$V" writing; [[ "$(said b)" == '1|'*helper-8* ]] && pass "  … but from writing" || fail "one that still copies keeps others from writing — got $(said b)"
: > "$TMP/running"

# At one moment: the second begins when the first has looked at the records and asks docker.
for pair in "copying writing" "writing copying" "writing writing"; do
  printf 'bash "$TMP/one.sh" second %s %s </dev/null\n' "$V" "${pair#* }" > "$TMP/at-ps"
  one first "$V" "${pair% *}"
  [[ "$(said second)" == 1* ]] && pass "at one moment (${pair/ / and }): the one that comes second sees the first" \
    || fail "at one moment (${pair/ / and }): both began — first $(said first), second $(said second)"
done
# And when the first has its record, and has not looked yet: it sees the second, or the second it.
for pair in "copying writing" "writing copying"; do
  cat > "$TMP/step.sh" <<E2
source "\$ENGINE_DIR/sandbox-common.sh"
eval "\$(declare -f _base_others | sed '1s/_base_others/_base_others_real/')"
_base_others() { bash "\$TMP/one.sh" second $V ${pair#* } hold </dev/null >/dev/null 2>&1 & for _ in \$(seq 1 200); do [[ -s "\$TMP/second.said" ]] && break; sleep 0.05; done; _base_others_real "\$@"; }
rc=0; repo_base_claim $V ${pair% *} || rc=\$?; printf '%s' "\$rc" > "\$TMP/first.said"; repo_base_release $V; rm -f "\$TMP/second.pid"
E2
  rm -f "$TMP"/second.* "$TMP/first.said"; bash "$TMP/step.sh" </dev/null; wait
  [[ "$(said first)$(said second)" == *1* ]] && pass "the second begins between the record and the look (${pair/ / and }): one of them sees the other ($(said first), $(said second | cut -c1))" \
    || fail "the second begins between the record and the look (${pair/ / and }): both began"
done
check "nothing stays on record after all that" 0 "$(left)"

: > "$TMP/no-info"; one a "$V" copying; [[ "$(said a)" == '2|'* ]] && pass "docker does not say which one it is: that cannot be told" || fail "docker does not say which one it is — got $(said a)"; rm -f "$TMP/no-info"
: > "$TMP/no-ps"; one a "$V" copying; [[ "$(said a)" == '2|'* ]] && pass "docker does not say what runs: that cannot be told" || fail "docker does not say what runs — got $(said a)"; rm -f "$TMP/no-ps"
check "  … and the claim is withdrawn" 0 "$(left)"
rm -rf "$HOME/.ai-containers"; : > "$HOME/.ai-containers"
one a "$V" copying; [[ "$(said a)" == '2|'* ]] && pass "nothing can be recorded: nor can it then" || fail "nothing can be recorded — got $(said a)"
rm -f "$HOME/.ai-containers"
( source "$ENGINE_DIR/sandbox-common.sh"; repo_base_claim "$V" copying; echo "$?"; repo_base_claim "$V" writing; echo "$? $(left)"; repo_base_release "$V"; echo "$? $(left)" ) > "$TMP/both" 2>&1
check "one process does not copy and write at once: the second is refused, the first stays on record until it is released" "0 2 1 0 0" "$(tr '\n' ' ' < "$TMP/both" | sed 's/ $//')"
( source "$ENGINE_DIR/sandbox-common.sh"; repo_base_claim "$V" copying; repo_base_claim other writing; echo "$? $(left)"; repo_base_release --all; echo "$? $(left)"; repo_base_release --all; echo "$?" ) > "$TMP/all" 2>&1
check "--all gives back every one, and is no error where there is none" "0 2 0 0 0" "$(tr '\n' ' ' < "$TMP/all" | sed 's/ $//')"
check "nobody else can look into the records" 700 "$(p_stat_mode "$HOME/.ai-containers/.bases")"
( source "$ENGINE_DIR/sandbox-common.sh"; repo_base_release nobody; echo "$?"; repo_base_claim "$V" copying; repo_base_claim "$V" copying; echo "$?"; repo_base_release "$V"; repo_base_release "$V"; echo "$?" ) > "$TMP/twice" 2>&1
check "to claim twice is to claim once, and to release what is not claimed is no error" "0 0 0" "$(tr '\n' ' ' < "$TMP/twice" | sed 's/ $//')"

printf '\n%d failure(s)\n' "$fails"
exit "$fails"
