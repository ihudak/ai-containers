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
export HOME="$TMP/home" ENGINE_DIR TMP FAKE_CLAIMS="$TMP/claims" LIB="$REPO_DIR/tests/lib-fake-claim.sh"; mkdir -p "$HOME" "$TMP/bin" "$FAKE_CLAIMS"
# shellcheck source=lib-fake-claim.sh
source "$LIB"
unset REPO_VOLUME_PREFIX DOCKER_HOST
cat > "$TMP/bin/docker" <<'FAKE'
#!/usr/bin/env bash
source "$LIB"; fake_claim "$@"
case "$1" in
  image) [[ -e "$TMP/no-image" ]] && exit 1; [[ "$3" == ai-containers-seed ]] ;;
  info) [[ ! -e "$TMP/no-info" ]] || exit 1; cat "$TMP/daemon" ;;
  rm) printf '%s\n' "$*" >> "$TMP/removed"; [[ ! -e "$FAKE_CLAIMS/.stubborn" ]] || exec sleep 20 ;;       # a docker that does not answer any more
  ps)
    [[ ! -e "$TMP/no-ps" ]] || exit 1
    # The other one begins now, once.
    if [[ -s "$TMP/at-ps" ]]; then mv "$TMP/at-ps" "$TMP/at-ps.now"; bash "$TMP/at-ps.now"; fi
    cat "$TMP/running" ;;
esac
exit
FAKE
chmod +x "$TMP/bin/docker"; export PATH="$TMP/bin:$PATH"
echo DAEMON:ONE > "$TMP/daemon"; : > "$TMP/running"
# one <name> <volume> <what> [hold]: a process of its own that claims; with hold it stays until it is told to go.
cat > "$TMP/one.sh" <<'E1'
set -euo pipefail
source "$ENGINE_DIR/sandbox-common.sh"
without=""; [[ "${4:-}" != --without ]] || without=--without
rc=0; repo_base_claim "$2" "$3" $without || rc=$?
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
FAKE_CLAIMS="$TMP/claims-2" one b "$V" copying; check "a volume of that name in another Docker is another volume" "0|" "$(said b)"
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
echo "helper-7|$V||3 hours ago" > "$TMP/running"
one b "$V" copying; [[ "$(said b)" == '1|the container helper-7 is writing to it, which began 3 hours ago' ]] && pass "a container that still writes counts, and is named" || fail "a container that still writes counts — got $(said b)"
echo "helper-8||$V|" > "$TMP/running"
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
( source "$ENGINE_DIR/sandbox-common.sh"; repo_base_claim "$V" copying; repo_base_claim other writing; echo "$? $(left)"; both="$(fake_claims | wc -l | tr -d ' ')"; repo_base_release other; echo "$both $(fake_claims | wc -l | tr -d ' ')" | tr -d '\n' > "$TMP/pair"; repo_base_claim other writing; repo_base_release --all; echo "$? $(left)"; repo_base_release --all; echo "$?" ) > "$TMP/all" 2>&1
check "--all gives back every one, and is no error where there is none" "0 2 0 0 0" "$(tr '\n' ' ' < "$TMP/all" | sed 's/ $//')"
check "  … nor has bash a word to say of two at once, each with a container of its own" "2 1" "$(cat "$TMP/pair")"
check "nobody else can look into the records" 700 "$(p_stat_mode "$HOME/.ai-containers/.bases")"
( source "$ENGINE_DIR/sandbox-common.sh"; repo_base_release nobody; echo "$?"; repo_base_claim "$V" copying; repo_base_claim "$V" copying; echo "$?"; repo_base_release "$V"; repo_base_release "$V"; echo "$?" ) > "$TMP/twice" 2>&1
check "to claim twice is to claim once, and to release what is not claimed is no error" "0 0 0" "$(tr '\n' ' ' < "$TMP/twice" | sed 's/ $//')"

# ── Another home on this docker ──────────────────────────────────────────────
# A second user, or another WSL distribution, does not see these records. What both see is docker, so a
# container stands for each claim.
standing() { fake_claims | wc -l | tr -d ' '; }
elsewhere() { HOME="$TMP/home-2" one "$@"; }      # one, of that other home
mkdir -p "$TMP/home-2"
hold a "$V" writing
check "a container stands for a claim" "1" "$(standing)"
args="$(cat "$FAKE_CLAIMS/.args")"; ok=1
for a in --rm -i --pull=never '--network none' --read-only '--cap-drop ALL' '--security-opt no-new-privileges' '--memory 32m' '--pids-limit 16' '--log-driver none' \
  "--label ai-containers.base-writing=$V" '--entrypoint timeout ai-containers-seed 86400 cat'; do [[ " $args " == *" $a "* ]] || { ok=""; fail "it is started without [$a]: $args"; }; done
[[ -z "$ok" ]] || pass "  … shut in, with a label that an ai-containers from before there were such containers goes by, and for a day at most"
[[ " $args " != *' -v '* && "$args" != *--mount* && "$args" != *--volume* && "$args" != *ai-containers.copy* && "$args" != *ai-containers.project* && "$args" != *tmpslot* ]] \
  && pass "  … and nothing that somebody else would count: no volume, and no label of a set, a project or a launch" || fail "  … it has more than it needs: $args"
elsewhere b "$V" copying
[[ "$(said b)" == "1|the container ai-containers-claim-"*" is writing to it, which began 2 seconds ago (if nobody is at that any more: docker rm -f ai-containers-claim-"*")" ]] \
  && pass "another home sees it, and is told who is at it and what to do if nobody is" || fail "another home sees it — got $(said b)"
elsewhere b "$V" writing; [[ "$(said b)" == '1|'* ]] && pass "  … also to write" || fail "  … also to write — got $(said b)"
elsewhere b other copying; check "  … but not for another base" "0|" "$(said b)"
let_go a; check "given back, it is gone at once" 0 "$(standing)"
# Whose it is: by the id of this home, where it has one. Asking makes none.
claimed_by() { rm -f "$FAKE_CLAIMS/.args"; HOME="$TMP/home-3" one a "$V" writing; grep -o 'ai-containers\.owner=[^ ]*' "$FAKE_CLAIMS/.args" || echo nobody; }
mkdir -p "$TMP/home-3"; was="$(claimed_by)"; id="$(HOME="$TMP/home-3" bash -c 'source "$ENGINE_DIR/sandbox-common.sh"; ai_containers_owner_id')"
check "it says which home it belongs to, where that has an id, and makes none" "nobody ai-containers.owner=$id" "$was $(claimed_by)"
[[ "$id" == sha256:* ]] || fail "  … the premise: that home has an id: $id"
elsewhere b "$V" copying; check "  … and the other home can begin" "0|" "$(said b)"
hold a "$V" copying; elsewhere b "$V" copying; check "two homes may copy at once" "0|" "$(said b)"
elsewhere b "$V" writing; [[ "$(said b)" == '1|'*' is copying from it'* ]] && pass "  … and nobody writes meanwhile" || fail "  … and nobody writes meanwhile — got $(said b)"
let_go a

# However it ends, the claim ends with it: no other home could tell that the process is gone.
cat > "$TMP/family.sh" <<'E4'
source "$ENGINE_DIR/sandbox-common.sh"; repo_base_claim "$1" writing || exit 1
ps -o pgid= -p "$$" "$(cat "$FAKE_CLAIMS"/.pid.*)" | tr -d ' ' | sort -u | wc -l | tr -d ' ' > "$TMP/groups"
sleep 20 & echo "$!" > "$TMP/child.pid"; ( sleep 20; : ) & echo "$!" > "$TMP/shell.pid"; echo "$$" > "$TMP/family.pid"; wait
E4
bash "$TMP/family.sh" "$V" </dev/null >/dev/null 2>&1 & for _ in $(seq 1 200); do [[ -s "$TMP/family.pid" ]] && break; sleep 0.05; done
check "the container is in a process group of its own, so that Ctrl-C does not end it before what it stands for" 2 "$(cat "$TMP/groups")"
before="$(standing)"; kill -KILL "$(cat "$TMP/family.pid")"; for _ in $(seq 1 100); do [[ "$(standing)" != 0 ]] || break; sleep 0.05; done
[[ "$before $(standing)" == "1 0" ]] && kill -0 "$(cat "$TMP/child.pid")" && kill -0 "$(cat "$TMP/shell.pid")" \
  && pass "a process that is killed leaves no claim, also where a program and a shell of its own live on" || fail "a process that is killed ($before before, $(standing) after)"
elsewhere b "$V" writing; check "  … and the other home can begin" "0|" "$(said b)"

# At one moment, in two homes: the second begins when the first has its container, and has not looked; then
# where docker does not list the first one's yet.
for pair in "copying writing" "writing copying" "writing writing"; do
  cat > "$TMP/step.sh" <<E5
source "\$ENGINE_DIR/sandbox-common.sh"
eval "\$(declare -f _base_running | sed '1s/_base_running/_base_running_real/')"
_base_running() { ( export HOME="\$TMP/home-2"; bash "\$TMP/one.sh" second $V ${pair#* } hold </dev/null >/dev/null 2>&1 & ); for _ in \$(seq 1 200); do [[ -s "\$TMP/second.said" ]] && break; sleep 0.05; done; _base_running_real "\$@"; }
rc=0; repo_base_claim $V ${pair% *} || rc=\$?; printf '%s' "\$rc" > "\$TMP/first.said"; repo_base_release $V
E5
  for late in 0 2; do
    rm -f "$TMP"/second.* "$TMP/first.said"; echo "$late" > "$FAKE_CLAIMS/.late"; bash "$TMP/step.sh" </dev/null; let_go second
    [[ "$(said first)$(said second)" == *1* ]] && pass "two homes at one moment (${pair/ / and }, listed after $late looks): one of them sees the other ($(said first), $(said second | cut -c1))" \
      || fail "two homes at one moment (${pair/ / and }, listed after $late looks): both began"
  done
done
echo 3 > "$FAKE_CLAIMS/.late"; one a "$V" writing; check "a list without the own container does not count, and docker is asked again" "0| 0" "$(said a) $(cat "$FAKE_CLAIMS/.late")"
full='docker: Error response from daemon: no space left on device'
printf '\n%s\nSee docker run --help\n' "$full" > "$FAKE_CLAIMS/.refused"
one a "$V" writing; check "docker starts none: that cannot be told, and it is said what docker says" "2|docker does not start the container that stands for that ($full)" "$(said a)"
one a "$V" writing --without; check "  … which keeps nobody from removing the volume, as from a disk that is full" "0|" "$(said a)"
echo "helper-7||$V|" > "$TMP/running"; one a "$V" writing --without; [[ "$(said a)" == '1|the container helper-7 is copying from it' ]] && pass "  … but what runs does" || fail "  … but what runs does — got $(said a)"; : > "$TMP/running"
rm -f "$FAKE_CLAIMS/.refused"; check "  … and nothing stays" "0 0" "$(left) $(standing)"
( source "$ENGINE_DIR/sandbox-common.sh"; _base_limit=2; echo 100000 > "$FAKE_CLAIMS/.late"; from=$SECONDS; repo_base_claim "$V" writing; echo "$? $(( SECONDS - from < 15 ))" ) > "$TMP/never" 2>&1
rm -f "$FAKE_CLAIMS/.late"; check "one that docker never lists is not waited for without end, and nothing stays of it" "2 1 0 0" "$(cat "$TMP/never") $(left) $(standing)"

# Neither does a volume get removed only where docker can start one (./repo.sh rm), nor is an image built for
# that. A launch has the project's at least.
: > "$TMP/no-image"; rm -f "$FAKE_CLAIMS/.args"
one a "$V" writing; check "without the helper image nobody writes" "2|docker does not have the image ai-containers-seed, or does not say" "$(said a)"
one a "$V" writing --without; check "  … but rm goes by the records and what runs" "0| none" "$(said a) $(cat "$FAKE_CLAIMS/.args" 2>/dev/null || echo none)"
echo "helper-7|$V||" > "$TMP/running"; one a "$V" writing --without; [[ "$(said a)" == '1|the container helper-7 is writing to it' ]] && pass "  … which it still does" || fail "  … which it still does — got $(said a)"; : > "$TMP/running"
( source "$ENGINE_DIR/sandbox-common.sh"; repo_base_claim "$V" copying my-image; echo "$?"; repo_base_release "$V" ) > "$TMP/other-image"
[[ "$(cat "$TMP/other-image")" == 0 && "$(cat "$FAKE_CLAIMS/.args")" == *' timeout my-image 86400 cat' ]] && pass "  … or with another image that the caller has" || fail "  … or with another image: $(cat "$TMP/other-image" "$FAKE_CLAIMS/.args" 2>&1)"
rm -f "$TMP/no-image"

# A claim that is given back ends its container by the end of the pipe, and docker has nothing to remove.
rm -f "$TMP/removed"; one a "$V" writing; sleep 0.3
check "a claim that is given back in the usual way: docker is not told to remove anything" "0| none" "$(said a) $(cat "$TMP/removed" 2>/dev/null || echo none)"
# Docker is started anew: the container is gone, and another home could begin.
# shellcheck disable=SC2154  # _base_pipes and _base_pids: sandbox-common.sh sets them, sourced by a path the linter cannot follow
( source "$ENGINE_DIR/sandbox-common.sh"; s() { repo_base_still "$V" && echo still || echo gone; }; s; repo_base_claim "$V" writing; s; pipe="${_base_pipes[$V]}"; fake_claims_end; for _ in $(seq 1 100); do repo_base_still "$V" || break; sleep 0.05; done; s
  other="$pipe"; eval "exec $other>\"\$TMP/other-file\""; repo_base_release "$V"; echo kept >&"$other"; s; [[ "$-" == *m* ]] && echo monitor; cat "$TMP/other-file" ) > "$TMP/anew" 2>&1
check "a claim whose container has ended does not stand any more, and to give it back closes no file of somebody else" "still still gone still kept" "$(tr '\n' ' ' < "$TMP/anew" | sed 's/ $//')"
grep -q '^rm -f ai-containers-claim-' "$TMP/removed" && pass "  … and docker is told to remove one that has outlived its client" || fail "  … docker is not told to remove it"
# The number of the client can be another process's by now; where the system does not say since when that runs, it counts.
( source "$ENGINE_DIR/sandbox-common.sh"; eval "$(declare -f _seed_proc | sed '1s/_seed_proc/_seed_proc_real/')"; s() { repo_base_still "$V" && echo still || echo gone; }
  repo_base_claim "$V" writing; s; _seed_proc() { echo "$1 another-time"; }; s; _seed_proc() { :; }; s; _seed_proc() { _seed_proc_real "$@"; }; s; repo_base_release "$V" ) > "$TMP/number" 2>&1
check "a client whose number another process has now does not stand for the claim; one that cannot be asked does" "still gone still still" "$(tr '\n' ' ' < "$TMP/number" | sed 's/ $//')"
# A client can have ended before bash has noted anything of it, and takes its number and its pipes along then.
printf '%s\n' "$full" > "$FAKE_CLAIMS/.refused"
for at in 'r=' '_base_born'; do
  ( source "$ENGINE_DIR/sandbox-common.sh"; set -T; trap '[[ "$BASH_COMMAND" != "$at"* ]] || sleep 0.5' DEBUG; rc=0; repo_base_claim "$V" writing || rc=$?; trap - DEBUG; printf '%s|%s' "$rc" "$BASE_HOLDER" ) > "$TMP/early" 2>"$TMP/early.err"
  [[ "$(cat "$TMP/early")" == "2|docker does not start the container that stands for that"* && ! -s "$TMP/early.err" ]] && pass "a client that has ended before all of it was noted ($at): that cannot be told, and bash has no word to say" \
    || fail "a client that has ended before all of it was noted ($at): $(cat "$TMP/early") / $(cat "$TMP/early.err")"
done
rm -f "$FAKE_CLAIMS/.refused"
# A docker that does not answer any more: whoever gives a claim back does so in the EXIT trap, with every signal ignored.
: > "$FAKE_CLAIMS/.stubborn"
# shellcheck disable=SC2154  # _base_pipes and _base_pids: sandbox-common.sh sets them, sourced by a path the linter cannot follow
( source "$ENGINE_DIR/sandbox-common.sh"; repo_base_claim "$V" writing; client="${_base_pids[$V]}"; from=$SECONDS; repo_base_release "$V"; echo "$(( SECONDS - from < 20 ))"; kill -0 "$client" 2>/dev/null || echo ended ) > "$TMP/stubborn" 2>&1
check "a client that does not end is not waited for without end" "1 ended" "$(tr '\n' ' ' < "$TMP/stubborn" | sed 's/ $//')"
# It is killed then, and that can take a moment as well; but no longer than two seconds are waited for.
for how in late never; do
  rm -f "$FAKE_CLAIMS"/ai-containers-claim-*               # a client that was killed takes none away
  HOW=$how p_timeout 60 bash -c 'source "$ENGINE_DIR/sandbox-common.sh"; sleep() { command sleep 0.01; }
    kill() { if [[ "$1" != -KILL ]]; then command kill "$@"; elif [[ "$HOW" == late ]]; then ( command sleep 0.3; command kill -KILL "$2" ) & fi; }
    repo_base_claim "$1" writing; echo "$?"; client="${_base_pids[$1]}"; repo_base_release "$1"; command kill -0 "$client" 2>/dev/null && echo there || echo ended; command kill -KILL "$client" 2>/dev/null' _ "$V" > "$TMP/kill-$how" 2>&1
done < /dev/null
check "one that is killed is waited for, but not without end" "0 ended 0 there" "$(cat "$TMP/kill-late" "$TMP/kill-never" | tr '\n' ' ' | sed 's/ $//')"
rm -f "$FAKE_CLAIMS/.stubborn"; fake_claims_end; rm -f "$FAKE_CLAIMS"/ai-containers-claim-*
# What has a time limit of its own, and is ended for that, takes along no claim, nor any other job of who
# called (copies-lib.sh: copies_run()).
( source "$ENGINE_DIR/sandbox-common.sh"; eval "$(sed -n '/^_copies_end_run() {/,/^}/p; /^copies_run() {/,/^}/p' "$ENGINE_DIR/copies-lib.sh")"; _copies_running=""
  repo_base_claim "$V" copying; sleep 20 & job=$!; copies_run 1 sleep 5; echo "$?"; sleep 0.3; repo_base_still "$V" && echo still; kill -0 "$job" 2>/dev/null && echo job; kill "$job"; repo_base_release "$V" ) > "$TMP/limit" 2>/dev/null
check "a command that runs out of its time does not take the claim along, nor a job of who called" "124 still job" "$(tr '\n' ' ' < "$TMP/limit" | sed 's/ $//')"
check "nothing is left of all that" "0 0" "$(left) $(standing)"

printf '\n%d failure(s)\n' "$fails"
exit "$fails"
