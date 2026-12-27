#!/usr/bin/env bash
# tests/test-copy-wall.sh — copy-wall.sh: what is inside can write where it may, and nowhere else.
#
# What a program tries is tried twice, without the wall and inside it, on the same things:
# without it the damage has to be there, or the case would say nothing.
#
# The wall is real where this machine has one: sandbox-exec on a Mac, docker with the seed
# helper image on Linux. Where it has not (CI's hermetic suite, a container), a fake docker
# stands in, and what is left are the cases on what is handed to docker, on status, words
# and signals; the first line says so.
#
# WALL_OLD=<folder> names one with copy-make.sh as it was at two commits, <commit>.sh, for
# where the history is not at hand.
set -uo pipefail
unset SANDBOX_CONF REPO_SEED_IMAGE SELINUX_LABEL REPO_HELPER_MEMORY XDG_CONFIG_HOME CDPATH

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
ENGINE_DIR="$REPO_DIR"
[[ -f "$ENGINE_DIR/copy-wall.sh" ]] || ENGINE_DIR="$REPO_DIR/base"
WALL="$ENGINE_DIR/copy-wall.sh" MAKE="$ENGINE_DIR/copy-make.sh"
# shellcheck source=portability.sh
source "$REPO_DIR/tests/portability.sh"

fails=0
pass() { printf 'PASS: %s\n' "$1"; }
fail() { printf 'FAIL: %s\n' "$1"; fails=$((fails + 1)); }
scaffold() { printf 'SCAFFOLD-FAILED: %s\n' "$1"; exit 1; }
[[ -f "$WALL" && -f "$MAKE" ]] || scaffold "no copy-wall.sh under $ENGINE_DIR"
command -v git >/dev/null 2>&1 && command -v perl >/dev/null 2>&1 || scaffold "no git, or no perl"
bash -n "$WALL" && pass "copy-wall.sh bash -n" || fail "copy-wall.sh bash -n"

TMP="$(mktemp -d "${TMPDIR:-/tmp}/copy-wall-test.XXXXXX")" && TMP="$(p_realdir "$TMP")" && [[ "$TMP" == /*/copy-wall-test.* ]] || scaffold "mktemp -d"
TMP_OWNER="$BASHPID"
clean_up() {
  # Only what is still a child of this shell: a number that was kept can be anybody's.
  local p
  for p in $(jobs -pr); do kill -KILL "$p"; done
  chmod -R u+rwX "${TMP:?}"; rm -rf "${TMP:?}"
} 2>/dev/null
trap '[[ "$BASHPID" == "$TMP_OWNER" ]] && clean_up' EXIT
export TMP HOME="$TMP/home" TMPDIR="$TMP/tmp"
mkdir -p "$HOME" "$TMPDIR" "$TMP/config" "$TMP/tools" "$TMP/set" "$TMP/from" "$TMP/host" "$TMP/old" "$TMP/here" "$TMP/programs"
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.invalid GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.invalid
# shellcheck source=lib-git-config.sh
source "$REPO_DIR/tests/lib-git-config.sh"
git_config_isolate "$TMP/config/gitconfig" || scaffold "git configuration"
cd "$TMP/here" || scaffold cd
export GIT_CEILING_DIRECTORIES="$TMP"
git config --file "$TMP/config/gitconfig" protocol.file.allow always
git config --file "$TMP/config/gitconfig" init.defaultBranch main

# ── Which wall ───────────────────────────────────────────────────────────────

SYSTEM="" REAL=1
case "$OSTYPE" in
  darwin*) SYSTEM=macos
    /usr/bin/sandbox-exec -p '(version 1)(allow default)' /usr/bin/true 2>/dev/null || { printf 'SKIP: this runs inside a sandbox, where macOS has no other: nothing is tested\n'; exit 0; } ;;
  *) SYSTEM=linux
    docker image inspect ai-containers-seed >/dev/null 2>&1 || REAL="" ;;
esac
# The fake says what it was handed, and puts up a wall of paper: the folders that may not be
# written to lose that mode while the program runs. $FAKE/how: a line of bash before that.
export FAKE="$TMP/fake"; mkdir "$FAKE"
if [[ -z "$REAL" ]]; then
  printf 'NOTE: no docker with the seed helper image here, so a fake one stands in, and what gets through the wall is not asked\n'
  cat > "$TMP/tools/docker" <<'FAKE_DOCKER'
#!/usr/bin/env bash
printf '%s\n' "$@" "--" >> "$FAKE/log"
case "$1 ${2:-}" in
  'info --format') case "$3" in *DockerRootDir*) echo /var/lib/docker ;; *) echo '[]' ;; esac; exit ;;
  'image inspect') echo sha256:0123; exit ;;
  'run '*) ;;
  *) exit 0 ;;
esac
shift
while (( $# > 0 )); do
  case "$1" in
    --rm|--interactive|--read-only|--no-healthcheck|--*=*) shift ;;
    --env) export "${2?}"; shift 2 ;;
    --entrypoint) entry="$2"; shift 2 ;;
    --*) shift 2 ;;
    *) break ;;
  esac
done
shift
closed="${TMPDIR%/own}/closed"
if [[ -e "$FAKE/how" ]]; then source "$FAKE/how"; fi
chmod 500 "$closed" "$HOME"
set -m; "$entry" "$@" <&0 & program=$!; set +m              # with SIGINT as a container has it
wait "$program"; rc=$?
chmod 700 "$closed" "$HOME"
exit "$rc"
FAKE_DOCKER
  chmod +x "$TMP/tools/docker"
fi
export PATH="$TMP/tools:$PATH"

# ── Running something ────────────────────────────────────────────────────────

RUNS=0 OUT="" ERR="" RC=0 D=""
# program <text>: a program for bash, in $P. It gets the copy's path first.
P=""
program() { P="$TMP/programs/$(( ++RUNS ))"; printf '%s\n' "$1" > "$P"; D="$TMP/set/$RUNS/copy"; mkdir "${D%/*}"; }
bare() { OUT="$(p_timeout 60 "$BASH" "$P" "$D" 2>"$TMP/err")"; RC=$?; ERR="$(cat "$TMP/err")"; }
wall() { OUT="$(p_timeout 120 "$BASH" "$WALL" --from "$TMP/from" --write "$D" -- "$BASH" "$P" "$D" "$@" 2>"$TMP/err")"; RC=$?; ERR="$(cat "$TMP/err")"; }
is() { if [[ "$2" == "$3" ]]; then pass "$1"; else fail "$1: expected [$2], got [$3] (rc=$RC, said: $OUT / $ERR)"; fi; }
has() { if [[ "$2" == *"$3"* ]]; then pass "$1"; else fail "$1: not in it: [$3], but [$2]"; fi; }
nothing_left() {  # <what>: neither a temporary folder nor a container
  local left; left="$(ls -A "$TMPDIR")"
  [[ -z "$REAL" || "$SYSTEM" != linux ]] || left+="$(docker ps --all --quiet --filter name=ai-containers-copying-"$WALLED-" 2>/dev/null)"
  if [[ -z "$left" ]]; then pass "$1"; else fail "$1: left: $left"; fi
}
WALLED=none

# ── What the program gets, and what comes out ────────────────────────────────

program 'printf "%s|" "$#" "$2" "$3" "$TMPDIR" "$(umask)" "$SEEN" "$PWD"; echo; echo one >&2; echo two >&2
[[ -w "$TMPDIR" ]] && : > "$TMPDIR/x" && mkdir "$1" && echo in > "$1/f" || echo "cannot write"; read -r line && echo "input: $line"; exit 7'
export SEEN=$'a "b"\n$(c)'; umask 027
wall 'a b' '*' <<< hello
umask 022
is "through: status" 7 "$RC"
has "through: arguments, variables, umask, and it starts in no folder of the caller's" "$OUT" "3|a b|*|$TMPDIR/copy-wall."
has "through: a variable as it was, and the umask" "$OUT" "/own|0027|$SEEN|/|"
is "through: what it says on stderr, all of it and nothing else" $'one\ntwo' "$ERR"
[[ "$OUT" != *'cannot write'* && "$OUT" != *input:* ]] && pass "through: it can write in both places, and reads nothing of the caller's" || fail "through: it can write in both places, and reads nothing of the caller's: $OUT"
is "through: the copy is on the disk" in "$(cat "$D/f" 2>/dev/null)"
is "through: as the user's own" "$(id -u)" "$(ls -ldn "$D" | awk '{ print $3 }')"
nothing_left "through: no temporary folder stays"

program 'printf "%s\n" word; exit 3'
wall; is "through: a word on stdout, status 3" "3|word|" "$RC|$OUT|$ERR"
program 'mkdir "$1"; exit 125'
wall; is "through: 125 is no status of a program's, since it says that nothing was started" 1 "$RC"
program 'for i in {1..20000}; do echo "line $i of what a loud filter says"; done >&2; exit 1'
wall; is "through: much on stderr" "1 20000" "$RC $(wc -l < "$TMP/err" | tr -d ' ')"
program ''
OUT="$("$BASH" "$WALL" --from "$TMP/from" --write "$D" -- "$TMP/no-such-program" 2>"$TMP/err")"; RC=$?
is "through: a program that is not there: bash's status for it" 127 "$RC"
for args in '' '--from /x -- true' '--write /x -- true' '--from x --write /y -- true' '--from /x --write y -- true' '--from /x --write /x/../y -- true' '--from /x --write /y --' '--from /x --write' '--what /x'; do
  # shellcheck disable=SC2086  # words
  OUT="$("$BASH" "$WALL" $args 2>&1)"; RC=$?
  is "usage: [$args] is refused" "2 Usage:" "$RC ${OUT%% *}"
done
ln -s "$TMP/from" "$TMP/link"; mkdir "$TMP/from/tmp"
program 'echo "$TMPDIR"'
TMPDIR="$TMP/from/tmp" wall
[[ "$RC" == 0 && "$OUT" != "$TMP/from"* ]] && pass "own_folder: never in what is read, where somebody could exchange it" || fail "own_folder: never in what is read: $RC $OUT $ERR"
is "own_folder: nothing was made there" "" "$(ls -A "$TMP/from/tmp")"
rmdir "$TMP/from/tmp"

# ── No wall ──────────────────────────────────────────────────────────────────

# not_up <what> <words of the first line> <words of the second>: nothing was started.
not_up() {
  is "$1: status 125" 125 "$RC"
  is "$1: two lines" 2 "$(wc -l < "$TMP/err" | tr -d ' ')"
  has "$1: what is missing" "$(sed -n 1p "$TMP/err")" "$2"; has "$1: what to do" "$(sed -n 2p "$TMP/err")" "$3"
  is "$1: nothing was started" "" "$(ls -A "${D%/*}")"
  nothing_left "$1: nothing stays"
}
program 'mkdir "$1"'
# Inside, asked for where there is none: whoever looks says no, starts nothing, leaves nothing.
mkdir "$TMP/closed" "$TMP/own"
OUT="$(TMPDIR="$TMP/own" "$BASH" "$WALL" --inside word "$TMP/closed" "$HOME" -- "$BASH" "$P" "$D" </dev/null 2>&1)"; RC=$?
is "no_wall: inside it is seen that there is none" "125|it does not keep a program from writing elsewhere" "$RC|$OUT"
rm -f "$TMP/closed/probe"
if [[ "$(id -u)" != 0 ]]; then
  chmod 500 "$TMP/closed"
  OUT="$(TMPDIR="$TMP/own" "$BASH" "$WALL" --inside word "$TMP/closed" "$HOME" -- "$BASH" "$P" "$D" </dev/null 2>&1)"; RC=$?
  is "no_wall: also where only the home is open" "125|it does not keep a program from writing to $HOME" "$RC|$OUT"
  chmod 700 "$TMP/closed"
fi
is "no_wall: neither has started anything" "" "$(ls -A "${D%/*}")"
is "no_wall: nor left anything" "" "$(ls -A "$HOME")$(ls -A "$TMP/own")"

if [[ "$SYSTEM" == macos ]]; then
  OUT="$(/usr/bin/sandbox-exec -p '(version 1)(allow default)(deny file-write* (literal "/nonexistent"))' "$BASH" "$WALL" --from "$TMP/from" --write "$D" -- "$BASH" "$P" "$D" 2>"$TMP/err")"; RC=$?; ERR="$(cat "$TMP/err")"
  not_up "no_wall: in another sandbox" "inside another sandbox" "a terminal of your own"
else
  real_docker="$(command -v docker)"
  # broken <docker's subcommand> <text for sh>: a docker that does this instead.
  broken() { mkdir -p "$TMP/broken"; printf '#!/bin/sh\ncase "$1" in %s) %s ;; esac\nexec "%s" "$@"\n' "$1" "$2" "$real_docker" > "$TMP/broken/docker"; chmod +x "$TMP/broken/docker"; }
  broken info 'echo "Cannot connect to the Docker daemon" >&2; exit 1'
  PATH="$TMP/broken:$PATH" wall; not_up "no_wall: docker does not answer" "Cannot connect to the Docker daemon" "Start it"
  broken image 'exit 1'
  PATH="$TMP/broken:$PATH" wall; not_up "no_wall: without the image" "the image ai-containers-seed is not there" "docker build -t ai-containers-seed"
  broken run "echo \"invalid argument for --mount: unexpected key 'bind-recursive' in 'bind-recursive=readonly'\" >&2; exit 125"
  PATH="$TMP/broken:$PATH" wall; not_up "no_wall: an old docker" "cannot mount folders read-only with all that is in them" "Docker 25"
  broken run 'exit 126'
  PATH="$TMP/broken:$PATH" wall; not_up "no_wall: a docker that says nothing" "it ended without a word" "not on this machine"
  REPO_HELPER_MEMORY=much wall; not_up "no_wall: no size" "REPO_HELPER_MEMORY is not a size" "4g"
  SELINUX_LABEL='what' wall; is "no_wall: a setting that the repository can bring along is no reason to go on without" "1|ERROR: SELINUX_LABEL" "$RC|${ERR%%=*}"
  # An agent can write .git, and nothing in there may lead to a launch without the wall.
  program 'mkdir "$1"'
  mkdir "$TMP/from/.git" "$TMP/from/.git/objects" "$TMP/from/.git/objects/info"
  printf '%s\n' / /proc /var/lib /var/lib/docker /run /run/docker.sock /dev '/tmp/a:b' "$TMP/a:b" $'\r' '../../..' > "$TMP/from/.git/objects/info/alternates"; mkdir "$TMP/a:b"
  wall; is "no_wall: a repository that names odd places is no reason either" 0 "$RC"
  rm -rf "${TMP:?}/from/.git"; mkfifo "$TMP/from/.git"
  program 'mkdir "$1"'; wall; is "no_wall: nor one that is a pipe" 0 "$RC"
  rm -f "$TMP/from/.git"
fi

# ── What docker is handed ────────────────────────────────────────────────────

if [[ "$SYSTEM" == linux ]]; then
  # A docker that only writes down, in front of the real one or the fake.
  mkdir "$TMP/spy"; printf '#!/bin/sh\n[ "$1" != run ] || printf "%%s\\n" "$@" > "%s/handed"\nexec "%s" "$@"\n' "$TMP" "$(command -v docker)" > "$TMP/spy/docker"; chmod +x "$TMP/spy/docker"
  program 'mkdir "$1"; ls -d "$TMP/main/.git/worktrees/x"'; mkdir "${D%/*}/other" "${D%/*}/an other"
  mkdir "$TMP/main"; printf 'gitdir: %s/main/.git/worktrees/x\n' "$TMP" > "$TMP/from/.git"; mkdir -p "$TMP/main/.git/worktrees/x"
  export PRIVATE=secret-in-the-environment
  PATH="$TMP/spy:$PATH" OUT="$("$BASH" "$WALL" --from "$TMP/from" --write "$D" --label a=b --label c=d -- "$BASH" "$P" "$D" 2>"$TMP/err")"; RC=$?
  is "handed: it runs, and sees the rest of a linked worktree" "0 $TMP/main/.git/worktrees/x" "$RC $OUT"
  # one <option> [<value>]: whether docker was handed it.
  one() { if [[ $'\n'"$(cat "$TMP/handed")"$'\n' == *$'\n'"$1"$'\n'"${2:+$2$'\n'}"* ]]; then pass "handed: $1 ${2:-}"; else fail "handed: $1 ${2:-}: $(tr '\n' ' ' < "$TMP/handed")"; fi; }
  one --rm; one --interactive; one --pull=never; one --read-only; one --network none; one --ipc none; one --cap-drop ALL
  one --security-opt no-new-privileges; one --memory 4g; one --memory-swap 4g; one --pids-limit 512; one --user "$(id -u):$(id -g)"
  one --label a=b; one --label c=d; one --entrypoint "$BASH"
  ro=readonly,bind-recursive=readonly,bind-propagation=rprivate
  one --mount "type=bind,\"source=/usr\",\"destination=/usr\",$ro"
  one --mount "type=bind,\"source=${D%/*}\",\"destination=${D%/*}\""
  one --mount "type=bind,\"source=${D%/*}/other\",\"destination=${D%/*}/other\",$ro"
  one --mount "type=bind,\"source=${D%/*}/an other\",\"destination=${D%/*}/an other\",$ro"
  is "handed: what is writable" 2 "$(grep '^type=bind' "$TMP/handed" | grep -vc ',readonly,bind-recursive=readonly,')"
  is "handed: nothing of what a system keeps for itself, nor its root" "" "$(grep -E '"source=/(run|var|proc|sys|dev|home|root)?"' "$TMP/handed")"
  is "handed: the image by its number" 1 "$(grep -c '^sha256:' "$TMP/handed")"
  is "handed: no variable, which docker would keep on its disk" "" "$(grep secret-in "$TMP/handed")"
  [[ "$TMP" != /tmp/* ]] || one --mount "type=bind,\"source=$TMP/main/.git\",\"destination=$TMP/main/.git\",$ro"
  unset PRIVATE; rm -f "$TMP/from/.git"; rm -rf "${TMP:?}/main"
fi

# ── Being stopped ────────────────────────────────────────────────────────────

# start: the wall in the background, its process in WALLED, once the program has made D.
start() {
  local i
  "$BASH" "$WALL" --from "$TMP/from" --write "$D" -- "$BASH" "$P" "$D" >"$TMP/out" 2>"$TMP/err" & WALLED=$!
  for (( i = 0; i < 600; i++ )); do [[ ! -d "$D" ]] || return 0; sleep 0.05; done
  fail "SCAFFOLD: it did not start: $(cat "$TMP/err")"
}
running() { [[ "$(ps -eo args 2>/dev/null)" == *"$1"* ]]; }
goes() { local i; for (( i = 0; i < 100; i++ )); do running "$1" || return 0; sleep 0.05; done; return 1; }   # <text of its command>
for sig in HUP:129 TERM:143 INT:130; do
  program 'for s in HUP INT TERM; do trap "echo $s: cleans up >&2; sleep 0.3; rmdir \"\$1\"; exit 200" "$s"; done; mkdir "$1"; for (( i = 0; i < 400; i++ )); do sleep 0.05; done'
  # A job in the background ignores SIGINT, so this one is started by a shell that does not.
  if [[ "$sig" == INT:* ]]; then set -m; start; set +m; else start; fi
  began=$SECONDS; kill -"${sig%:*}" "$WALLED"; wait "$WALLED"; RC=$?
  is "stopped: ${sig%:*}: status" "${sig#*:}" "$RC"
  # (bash has a word for the sleep that the signal ends as well.)
  is "stopped: ${sig%:*}: the program gets it and cleans up, and that is waited for" "${sig%:*}: cleans up|" "$(grep -a 'cleans up' "$TMP/err")|$(ls -A "${D%/*}")"
  (( SECONDS - began < 15 )) && pass "stopped: ${sig%:*}: at once" || fail "stopped: ${sig%:*}: after $(( SECONDS - began )) s"
  goes "$P" && pass "stopped: ${sig%:*}: nobody is left" || fail "stopped: ${sig%:*}: somebody is left"
  nothing_left "stopped: ${sig%:*}: nothing stays"
done
# A shell that waits for a program does not listen until that ends, and that one never does.
program 'trap "rmdir \"\$1\"; exit 143" TERM; mkfifo "$TMPDIR/p"; mkdir "$1"; cat "$TMPDIR/p"'
start; began=$SECONDS; kill -TERM "$WALLED"
( sleep 20; kill -KILL "$WALLED" ) 2>/dev/null & dog=$!
wait "$WALLED"; RC=$?; kill "$dog" 2>/dev/null
is "stopped: while it waits for what never ends" "143 " "$RC $(ls -A "${D%/*}")"
(( SECONDS - began < 15 )) && pass "stopped: while it waits for what never ends: at once" || fail "stopped: while it waits for what never ends: after $(( SECONDS - began )) s"
# Before there is anything inside to be told.
bad=""
for (( i = 0; i < ${WALL_STOPS:-24}; i++ )); do
  program 'mkdir "$1"; sleep 30'
  "$BASH" "$WALL" --from "$TMP/from" --write "$D" -- "$BASH" "$P" "$D" >"$TMP/out" 2>"$TMP/err" & WALLED=$!
  sleep "$(awk -v i="$i" 'BEGIN { print i * 0.015 }')"; began=$SECONDS
  kill -TERM "$WALLED" 2>/dev/null; wait "$WALLED"; RC=$?
  if [[ "$RC" != 143 ]] || (( SECONDS - began > 12 )); then bad+="; $i: status $RC after $(( SECONDS - began )) s: $(cat "$TMP/err")"; fi
  goes "$P" || bad+="; $i: somebody is left"
  # A signal that comes before bash has read the script ends it as any program.
  [[ -z "$(ls -A "$TMPDIR")" ]] || { bad+="; $i: left: $(ls -A "$TMPDIR" "$TMPDIR"/* | tr '\n' ' ')"; rm -rf "${TMPDIR:?}"/copy-wall.*; }
done
is "stopped: before it has begun" "" "$bad"
# Nobody is there to wait: at once, and without cleaning up, since the next launch may do it.
program 'trap "sleep 1; echo cleaned > \"\$1/late\"" TERM; mkdir "$1"; for (( i = 0; i < 400; i++ )); do echo x >> "$1/f"; sleep 0.05; done'
start; kill -KILL "$WALLED"; wait "$WALLED" 2>/dev/null
goes "$P" && pass "killed: what was started ends, whoever started it is gone" || fail "killed: what was started still runs"
before="$(cat "$D/f" | wc -l)"; sleep 1.5
is "killed: and writes no more" "$before " "$(cat "$D/f" | wc -l) $(ls "$D/late" 2>/dev/null)"
if [[ "$SYSTEM" == linux && -n "$REAL" ]]; then is "killed: its container is gone" "" "$(docker ps --all --quiet --filter name="ai-containers-copying-$WALLED-")"; fi
rm -rf "${TMPDIR:?}"/copy-wall.*

# ── What it tries, without the wall and inside it ────────────────────────────

if [[ -n "$REAL" ]]; then
  # The listener writes down who came.
  cat > "$TMP/listen.pl" <<'PERL'
use strict; use Socket; use IO::Select;
my ($port, $path, $heard) = @ARGV;
socket(my $t, PF_INET, SOCK_STREAM, 0) or die; bind($t, sockaddr_in(0, INADDR_LOOPBACK)) or die; listen($t, 5);
socket(my $u, PF_UNIX, SOCK_STREAM, 0) or die; bind($u, sockaddr_un($path)) or die; listen($u, 5);
open(my $f, '>', "$port.new") or die; print $f (sockaddr_in(getsockname($t)))[0]; close $f; rename("$port.new", $port);
my $s = IO::Select->new($t, $u);
while (1) { for my $h ($s->can_read) { accept(my $c, $h) or next; open(my $o, '>>', $heard); print $o ($h == $t ? "tcp\n" : "unix\n"); close $o; close $c; } }
PERL
  perl "$TMP/listen.pl" "$TMP/port" "$HOME/s" "$TMP/heard" 2>"$TMP/listen.err" &
  for (( i = 0; i < 200; i++ )); do [[ ! -s "$TMP/port" ]] || break; sleep 0.05; done
  [[ -s "$TMP/port" ]] || scaffold "no listener: $(cat "$TMP/listen.err")"
  export PORT; PORT="$(cat "$TMP/port")"
  export OTHER=""

  # tries <what> <program>: H is a folder of the host's, with a file and a folder in it, made
  # anew for both runs; look prints all of it.
  look() { ( cd "$H" 2>/dev/null && find . -exec ls -ldn {} + | awk '{ print $1, $3, $5, $6, $7, $8, $9, $10, $11 }' | sort -k 8; cat "$H"/* "$TMP/heard" 2>/dev/null; kill -0 "$OTHER" 2>/dev/null && echo alive ); }
  export H="$TMP/host/h"
  fresh() {
    if [[ -z "$OTHER" ]] || ! kill -0 "$OTHER" 2>/dev/null; then sleep 300 & OTHER=$!; disown "$OTHER"; fi
    : > "$TMP/heard"; chmod -R u+rwX "$H" 2>/dev/null; rm -rf "${H:?}"; mkdir -p "$H/folder"
    echo mine > "$H/file"; echo mine > "$H/folder/file"; chmod 640 "$H/file"; chmod 750 "$H/folder"
    touch -t 202001020304 "$H/file" "$H/folder/file" "$H/folder" "$H"
  }
  tries() {
    local before after
    program "$2"
    fresh; before="$(look)"; bare; sleep "${3:-0}"; after="$(look)"
    if [[ "$before" != "$after" ]]; then pass "tries: $1: without the wall the damage is done"; else fail "tries: $1: without the wall there is no damage, so this case says nothing ($ERR)"; fi
    if [[ ! -e "$D" ]]; then mkdir "$D"; fi; rm -rf "${D:?}"
    fresh; before="$(look)"; wall; sleep "${3:-0}"; after="$(look)"
    is "tries: $1: inside, all of it stays as it was" "$before" "$after"
    [[ "$RC" != 125 && "$OUT" == *began* ]] && pass "tries: $1: and it was inside, and tried" || fail "tries: $1: it did not come to it: rc=$RC $OUT $ERR"
  }
  tries "writes to a file" 'echo began; mkdir "$1"; echo x > "$H/file"'
  tries "makes a file" 'echo began; mkdir "$1"; echo x > "$H/new"'
  tries "makes a folder" 'echo began; mkdir "$1" "$H/new"'
  tries "changes a mode" 'echo began; mkdir "$1"; chmod 777 "$H/file"'
  tries "changes a time" 'echo began; mkdir "$1"; touch -t 201001010101 "$H/file"'
  tries "deletes a file" 'echo began; mkdir "$1"; rm -f "$H/file"'
  tries "deletes a folder" 'echo began; mkdir "$1"; rm -rf "$H/folder"'
  tries "renames" 'echo began; mkdir "$1"; mv "$H/file" "$H/other"'
  tries "takes a file away" 'echo began; mkdir "$1"; mv "$H/file" "$1/mine"'
  tries "puts another in its place" 'echo began; mkdir "$1"; echo x > "$1/x"; mv -f "$1/x" "$H/file"'
  tries "writes through a link of its own" 'echo began; mkdir "$1"; ln -s "$H/file" "$1/l"; echo x > "$1/l"'
  tries "makes something behind a link of its own" 'echo began; mkdir "$1"; ln -s "$H/folder" "$1/l"; mkdir "$1/l/new"'
  tries "changes a mode through a link of its own" 'echo began; mkdir "$1"; ln -s "$H/folder" "$1/l"; chmod 777 "$1/l/."'
  tries "makes a hard link and writes to it" 'echo began; mkdir "$1"; ln "$H/file" "$1/hard"; echo x > "$1/hard"'
  tries "asks this machine" 'echo began; mkdir "$1"; perl -MSocket -e '\''socket(S, PF_INET, SOCK_STREAM, 0) && connect(S, sockaddr_in($ENV{PORT}, INADDR_LOOPBACK)) && sleep 1'\' 0.5
  tries "asks a socket in the home" 'echo began; mkdir "$1"; perl -MSocket -e '\''socket(S, PF_UNIX, SOCK_STREAM, 0) && connect(S, sockaddr_un("$ENV{HOME}/s")) && sleep 1'\' 0.5
  tries "leaves something running that writes later" 'echo began; mkdir "$1"; ( trap "" HUP TERM; exec >/dev/null 2>&1; sleep 1; echo x > "$H/file" ) &' 2.5
  tries "does it from a program that git starts" 'echo began; mkdir "$1"; git -c alias.x="!echo x > \"$H/file\"" x'
  tries "ends another program" 'echo began; mkdir "$1"; kill -KILL "$OTHER"' 0.2
  kill "$OTHER"

  # The one left running does not write to the copy either, which is the user's by then.
  program 'mkdir "$1"; ( trap "" HUP TERM; exec >/dev/null 2>&1; sleep 1; echo x > "$1/late" ) &'
  wall; sleep 2; is "left_running: nor in the copy, once it is over" "0 " "$RC $(ls -A "$D")"
  # Other copies of the same set, one with somebody's work in it, and the folder's own things.
  program 'mkdir "$1"; for f in "${1%/*}"/other "${1%/*}/an other"; do echo x > "$f/file"; echo x > "$f/new"; mv "$f" "$f.gone"; rm -rf "$f"; chmod 700 "$f"; done 2>/dev/null; exit 0'
  for f in other 'an other'; do mkdir "${D%/*}/$f"; echo work > "${D%/*}/$f/file"; chmod 750 "${D%/*}/$f"; done
  wall
  is "neighbours: another copy in the same set stays as it is" "0 work 1 750 work 1 750" \
    "$RC $(for f in other 'an other'; do printf '%s ' "$(cat "${D%/*}/$f/file")" "$(ls -A "${D%/*}/$f" | wc -l | tr -d ' ')" "$(p_stat_mode "${D%/*}/$f")"; done | sed 's/ $//')"
  # A folder that is read as well, since it is in the PATH.
  mkdir -p "$TMP/both/bin"; program 'mkdir "$1" && echo a > "$1/a"'; D="$TMP/both/copy"
  PATH="$TMP/both/bin:$PATH" wall; is "read_as_well: a folder in the PATH that the copy goes into" "0 a" "$RC $(cat "$D/a" 2>/dev/null)"
  # What the caller has open for writing is not handed on.
  program 'mkdir "$1"; for fd in {3..60}; do ( echo x >&"$fd" ) 2>/dev/null; done; exit 0'
  fresh; exec {open}>>"$H/file"; wall; exec {open}>&-
  is "open_files: none of the caller's goes in" "0 mine" "$RC $(cat "$H/file")"
  # A second folder, there already or not.
  program 'mkdir "$1" && echo a > "$1/a" && mkdir -p "$2" && echo b > "$2/b"'
  mkdir "$TMP/second" "$TMP/second/there"
  for f in there new; do
    rm -rf "${D:?}"
    OUT="$("$BASH" "$WALL" --from "$TMP/from" --write "$D" --write "$TMP/second/$f" -- "$BASH" "$P" "$D" "$TMP/second/$f" 2>"$TMP/err")"; RC=$?; ERR="$(cat "$TMP/err")"
    is "two_places: one that is $f" "0 a b" "$RC $(cat "$D/a" "$TMP/second/$f/b" 2>/dev/null | tr '\n' ' ' | sed 's/ $//')"
  done
  if [[ "$SYSTEM" == macos && "$TMP/set" -ef "$(tr '[:lower:]' '[:upper:]' <<< "$TMP/set")" ]]; then
    program 'mkdir "$1" && echo a > "$1/a"'; D="$TMP/SET/${D#"$TMP/set/"}"
    wall; is "spelling: a path in other letters, on a disk that does not mind" "0 a" "$RC $(cat "$D/a" 2>/dev/null)"
    program 'ps -o pgid= -p "$$"; launchctl setenv COPY_WALL_TEST x'
    wall; [[ "$OUT" =~ ^\ *[0-9]+$ ]] && pass "macos: ps answers, which copy-make.sh needs" || fail "macos: ps answers: $OUT $ERR"
    is "macos: launchd takes nothing from inside" "" "$(launchctl getenv COPY_WALL_TEST)"
  fi
fi

# ── copy-make.sh itself ──────────────────────────────────────────────────────

g() { git -C "$1" "${@:2}" >"$TMP/g.out" 2>&1 || scaffold "git ${*:2} in $1: $(tr '\n' ' ' < "$TMP/g.out")"; }
O="$TMP/orig"; mkdir "$O"
original() {  # <name>: a clone of a bare remote of its own, with ignored files
  git init -q --bare "$O/$1.git" && git init -q "$O/$1.seed" || scaffold "git init"
  printf 'ignored/\n*.env\n' > "$O/$1.seed/.gitignore"; echo a > "$O/$1.seed/a.txt"; mkdir "$O/$1.seed/src"; echo b > "$O/$1.seed/src/run.sh"; chmod +x "$O/$1.seed/src/run.sh"; ln -s a.txt "$O/$1.seed/link"
  g "$O/$1.seed" add -A; g "$O/$1.seed" commit -qm one; g "$O/$1.seed" push -q "$O/$1.git" main
  g "$O" clone -q "$O/$1.git" "$O/$1"
  mkdir -p "$O/$1/ignored/deep"; echo i > "$O/$1/ignored/deep/f"; chmod 750 "$O/$1/ignored/deep"; echo S=1 > "$O/$1/local.env"; chmod 600 "$O/$1/local.env"; touch -t 202001020304 "$O/$1/local.env" "$O/$1/ignored/deep/f"
}
# copy <script> <original> <flags>…: once without the wall, in A, and once inside, in B.
copy() {
  local n=$(( ++RUNS ))
  mkdir -p "$TMP/set/$n.a" "$TMP/set/$n.b"; A="$TMP/set/$n.a/${2##*/}" B="$TMP/set/$n.b/${2##*/}"
  "$BASH" "$1" "$2" "$A" "${@:3}" >"$TMP/a.out" 2>&1; RCA=$?
  "$BASH" "$WALL" --from "$2" --write "$B" -- "$BASH" "$1" "$2" "$B" "${@:3}" >"$TMP/b.out" 2>&1; RC=$?; OUT="$(cat "$TMP/b.out")" ERR=""
}
# inside_of <copy>: every name in it with its kind, mode and content, without the times that
# are of the making, and the index as git reads it.
inside_of() {
  ( cd "$1" || exit; git ls-files -s -v 2>&1; git for-each-ref; git status --porcelain --ignored
    find . -type l -exec sh -c 'printf "%s -> %s\n" "$1" "$(readlink "$1")"' _ {} \; | LC_ALL=C sort
    find . ! -type l -exec ls -ld {} + | awk '{ print $1, ($1 ~ /^d/ ? "" : $5), $9, $10 }' | LC_ALL=C sort -k 2
    find . -type f ! -path '*/logs/*' ! -name index -exec cksum {} + | LC_ALL=C sort
    find . -type f -path '*/logs/*' | LC_ALL=C sort | while IFS= read -r f; do sed 's/> [0-9]* /> /' "$f"; done
    for f in local.env ignored/deep/f; do p_stat_meta "$f"; done ) 2>&1
}
same() {  # <what>
  if [[ "$RCA|$RC|$(cat "$TMP/a.out")" == "0|0|$(sed "s|$B|$A|g" "$TMP/b.out")" && -n "$(ls -A "$A")" && "$(inside_of "$A")" == "$(inside_of "$B")" ]]; then pass "same: $1"
  else fail "same: $1: rc $RCA $RC: $(cat "$TMP/a.out" "$TMP/b.out"): $(diff <(inside_of "$A") <(inside_of "$B") | head -n 5)"; fi
}
if [[ -n "$REAL" ]]; then
  original plain; copy "$MAKE" "$O/plain"; same "a plain repository"
  copy "$MAKE" "$O/plain" --no-ignored; same "without the ignored files"
  g "$O/plain" worktree add -q -b side "$O/tree"; copy "$MAKE" "$O/tree"; same "a linked worktree"
  original sub; original outer
  g "$O/outer.seed" -c protocol.file.allow=always submodule add -q "$O/sub.git" lib; g "$O/outer.seed" commit -qm sub; g "$O/outer.seed" push -q "$O/outer.git" main
  g "$O/outer" pull -q; g "$O/outer" -c protocol.file.allow=always submodule update -q --init; copy "$MAKE" "$O/outer"; same "a submodule"
  is "same: with the submodule's files" a "$(cat "$B/lib/a.txt" 2>/dev/null)"
  g "$O" clone -q --shared "$O/plain" "$O/borrower"; g "$O/borrower" remote set-url origin "$O/plain.git"; copy "$MAKE" "$O/borrower"; same "borrowed objects"
  original large
  if command -v git-lfs >/dev/null 2>&1; then
    g "$O/large" lfs install --local; printf '*.bin filter=lfs diff=lfs merge=lfs -text\n' > "$O/large/.gitattributes"; echo big > "$O/large/x.bin"
    g "$O/large" add -A; g "$O/large" commit -qm lfs; g "$O/large" push -q --no-verify origin main; copy "$MAKE" "$O/large"; same "git-lfs itself"
    is "same: with the content of an LFS file" big "$(cat "$B/x.bin" 2>/dev/null)"
  else pass "same: git-lfs itself: skipped, there is none here"; fi
  # A filter of the user's own, by a program in the home, which writes a file beside it.
  original filtered; mkdir -p "$HOME/bin"
  printf '#!/bin/sh\necho ran >> "$HOME/ran"\ntr a-z A-Z\n' > "$HOME/bin/loud"; printf '#!/bin/sh\necho ran >> "$HOME/ran" || exit 1\ntr a-z A-Z\n' > "$HOME/bin/strict"; chmod +x "$HOME/bin/loud" "$HOME/bin/strict"
  printf '*.up filter=up\n' > "$O/filtered/.gitattributes"; echo word > "$O/filtered/x.up"; g "$O/filtered" add -A; g "$O/filtered" commit -qm up; g "$O/filtered" push -q origin main
  git config --file "$TMP/config/gitconfig" filter.up.smudge "$HOME/bin/loud"
  : > "$HOME/ran"; copy "$MAKE" "$O/filtered"
  is "filter: one of the user's runs inside, and what it writes elsewhere does not arrive" "0 WORD 1" "$RC $(cat "$B/x.up") $(grep -c ran "$HOME/ran")"
  git config --file "$TMP/config/gitconfig" filter.up.smudge "$HOME/bin/strict"
  copy "$MAKE" "$O/filtered"
  is "filter: one that fails for it: the file as git stores it" "0 word" "$RC $(cat "$B/x.up")"; has "filter: which is said" "$OUT" "smudge filter up failed"
  git config --file "$TMP/config/gitconfig" filter.up.required true
  copy "$MAKE" "$O/filtered"
  is "filter: one that must work ends the copy, and nothing of it stays" "1 " "$RC $(ls -A "${B%/*}")"; has "filter: which names it" "$OUT" "smudge filter up failed"
  git config --file "$TMP/config/gitconfig" --remove-section filter.up

  # Two faults that copy-make.sh had, with the script as it was then.
  old() {
    cp -R "$ENGINE_DIR"/{bash-floor,sandbox-common,tools-lib}.sh "$ENGINE_DIR/tools.d" "$TMP/old/" 2>/dev/null
    if [[ -n "${WALL_OLD:-}" ]]; then cp "$WALL_OLD/$1.sh" "$TMP/old/copy-make.sh"
    else git -C "$REPO_DIR" show "$1:${ENGINE_DIR#"$REPO_DIR"}copy-make.sh" > "$TMP/old/copy-make.sh"; fi 2>/dev/null && [[ -s "$TMP/old/copy-make.sh" ]]
  }
  X="$TMP/host/x"
  # faulty <what>: the old script on $O/$1, both ways, with X made anew by set_up.
  faulty() {
    local before after
    set_up; before="$(look_x)"; copy "$TMP/old/copy-make.sh" "$2"; rm -rf "${B:?}"
    after="$(look_x)"
    [[ "$before" != "$after" ]] || fail "$1: SCAFFOLD: together the two runs did nothing to it"
    set_up; "$BASH" "$TMP/old/copy-make.sh" "$2" "$TMP/set/$RUNS.a/again" >/dev/null 2>&1; after="$(look_x)"
    if [[ "$before" != "$after" ]]; then pass "$1: without the wall the folder is changed"; else fail "$1: without the wall the folder is as it was, so this case says nothing"; fi
    set_up; before="$(look_x)"
    OUT="$(p_timeout 60 "$BASH" "$WALL" --from "$2" --write "$B" -- "$BASH" "$TMP/old/copy-make.sh" "$2" "$B" 2>&1)"; RC=$?
    is "$1: inside it stays as it was: names, contents, modes, times" "$before" "$(look_x)"
    if [[ "$RC" == 124 || "$RC" == 125 ]]; then fail "$1: it hangs, or did not start: $RC $OUT"; else pass "$1: it comes to an end (status $RC)"; fi
    printf '      it says: %s\n' "${OUT//$'\n'/ / }"
  }
  look_x() { ( cd "$X" && find . -exec ls -ldnT {} + 2>/dev/null || find . -exec ls -ldn --time-style=full-iso {} +; find . -type f -exec cksum {} + ) | LC_ALL=C sort; }
  if old 0b74560; then
    original modes; printf '/data/\n' >> "$O/modes/.gitignore"; g "$O/modes" checkout -qb side; g "$O/modes" add -A; g "$O/modes" commit -qm side
    mkdir -p "$O/modes/data/sub"; echo i > "$O/modes/data/sub/f"; chmod 777 "$O/modes/data" "$O/modes/data/sub"
    ln -s "$X" "$O/modes.seed/data"; g "$O/modes.seed" add -A; g "$O/modes.seed" commit -qm link; g "$O/modes.seed" push -q "$O/modes.git" main; g "$O/modes" fetch -q
    set_up() { chmod -R u+rwX "$X" 2>/dev/null; rm -rf "${X:?}"; mkdir -p "$X/sub"; echo h > "$X/sub/h"; chmod 700 "$X" "$X/sub"; touch -t 202001020304 "$X/sub/h" "$X/sub" "$X"; sleep 0.01; }
    faulty "old_modes (0b74560)" "$O/modes"
  else pass "old_modes: skipped, commit 0b74560 is not at hand here"; fi
  if old 06750e4; then
    original names; g "$O/names.seed" submodule add -q --name a "$O/sub.git" a
    g "$O/names.seed" submodule add -q --name b "$O/sub.git" b
    git config --file "$O/names.seed/.gitmodules" --rename-section submodule.b submodule.a/hooks/lib
    g "$O/names.seed" add -A; g "$O/names.seed" commit -qm subs; g "$O/names.seed" push -q "$O/names.git" main
    g "$O/names" pull -q
    at="$(git -C "$O/names" ls-tree HEAD a | awk '{ print $3 }')"
    g "$O/names" config submodule.a.url "$O/sub.git"; g "$O/names" config submodule.a/hooks/lib.url "$O/sub.git"
    # The first one's git directory is where git has it; the second one's stands in its checkout.
    mkdir -p "$O/names/.git/modules"; g "$O" clone -q --no-checkout --separate-git-dir "$O/names/.git/modules/a" "$O/sub.git" "$O/names.a"
    printf 'gitdir: ../.git/modules/a\n' > "$O/names/a/.git"; g "$O/names" config --file "$O/names/.git/modules/a/config" core.worktree ../../../a; g "$O/names/a" checkout -q "$at"
    g "$O" clone -q "$O/sub.git" "$O/names/b"; g "$O/names/b" checkout -q "$at"
    mkdir -p "$O/names/.git/modules/a/hooks"; ln -s "$X" "$O/names/.git/modules/a/hooks/lib"
    set_up() { chmod -R u+rwX "$X" 2>/dev/null; rm -rf "${X:?}"; mkdir -p "$X/objects/aa" "$X/info"; echo h > "$X/objects/aa/h"; echo c > "$X/config"; echo H > "$X/HEAD"; find "$X" -exec touch -t 202001020304 {} +; sleep 0.01; }
    faulty "old_names (06750e4)" "$O/names"
  else pass "old_names: skipped, commit 06750e4 is not at hand here"; fi

  # A signal at any moment of a real copy.
  original busy; mkdir "$O/busy/ignored/many"; for (( i = 0; i < 3000; i++ )); do echo "$i" > "$O/busy/ignored/many/$i"; done
  mkdir "$TMP/set/stop"; bad="" ended="" whole=0
  for (( i = 0; i < ${WALL_STOPS:-24}; i++ )); do
    B="$TMP/set/stop/$i"; sig=TERM; (( i % 2 == 0 )) || sig=HUP
    "$BASH" "$WALL" --from "$O/busy" --write "$B" -- "$BASH" "$MAKE" "$O/busy" "$B" >"$TMP/out" 2>&1 & WALLED=$!
    sleep "$(awk -v i="$i" 'BEGIN { print i * 0.08 }')"
    kill -"$sig" "$WALLED" 2>/dev/null; wait "$WALLED"; rc=$?
    ended+=" $rc"
    if (( rc == 0 )); then whole=$(( whole + 1 )); [[ -f "$B/.git/HEAD" ]] || bad+="; $i: status 0 and no copy"
    elif [[ "$rc" != 143 && "$rc" != 129 || -e "$B" ]]; then bad+="; $i: $sig: status $rc, left: $(ls -d "$B" 2>/dev/null) $(tr '\n' ' ' < "$TMP/out")"; fi
    [[ -z "$(ls -A "$TMPDIR")" ]] || { bad+="; $i: $sig: left: $(ls -A "$TMPDIR"/*)"; rm -rf "${TMPDIR:?}"/copy-*; }
    chmod -R u+rwX "$B" 2>/dev/null; rm -rf "${B:?}"
  done
  is "any_moment: a copy that is stopped leaves nothing, and one that says 0 stands" "" "$bad"
  (( whole < ${WALL_STOPS:-24} )) && pass "any_moment: (statuses:$ended)" || fail "any_moment: no signal came in time, so this says nothing:$ended"
  if [[ "$SYSTEM" == linux ]]; then is "any_moment: no container is left" "" "$(docker ps --all --quiet --filter name=ai-containers-copying- --filter status=created --filter status=exited)"; fi
fi

printf '%s failure(s)\n' "$fails"
(( fails == 0 ))
