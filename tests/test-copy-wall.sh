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
  'info --format') echo '/var/lib/docker|[]'; exit ;;
  'version --format') echo '29.0.0 29.0.0 6.8.0'; exit ;;
  'context inspect') echo unix:///var/run/docker.sock; exit ;;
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
# program <text>: a program for bash, in $P. It gets a path first that is not there yet, D, in
# the folder it may write to, ${D%/*}, which is there, empty and of mode 700.
P=""
program() { P="$TMP/programs/$(( ++RUNS ))"; printf '%s\n' "$1" > "$P"; D="$TMP/set/$RUNS/copy/made"; mkdir "$TMP/set/$RUNS"; mkdir -m 700 "${D%/*}"; }
bare() { OUT="$(p_timeout 60 "$BASH" "$P" "$D" 2>"$TMP/err")"; RC=$?; ERR="$(cat "$TMP/err")"; }
wall() { OUT="$(p_timeout 120 "$BASH" "$WALL" --from "$TMP/from" --write "${D%/*}" -- "$BASH" "$P" "$D" "$@" 2>"$TMP/err")"; RC=$?; ERR="$(cat "$TMP/err")"; }
is() { if [[ "$2" == "$3" ]]; then pass "$1"; else fail "$1: expected [${2:0:600}], got [${3:0:600}] (rc=$RC, said: ${OUT:0:300} / ${ERR:0:300})"; fi; }
has() { if [[ "$2" == *"$3"* ]]; then pass "$1"; else fail "$1: not in it: [$3], but [${2:0:600}]"; fi; }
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
# It is for the user's terminal, and can be anybody's words.
program 'for i in {1..20000}; do echo "line $i of what a loud filter says"; done >&2; exit 1'
wall; is "words: much on stderr: its beginning, its end, and how much is left out" "1 201 line 1 of what a loud filter says|(19800 more lines are left out)|line 20000 of what a loud filter says" "$RC $(wc -l < "$TMP/err" | tr -d ' ') $(sed -n '1p;101p;$p' "$TMP/err" | tr '\n' '|' | sed 's/|$//')"
program 'printf "\\e]52;c;aGk=\\a and \\e[2Jon\\r\\302\\233\\n"; printf "\\e]0;x\\a two \\e[8m\\n" >&2; printf "%5000s\\n" y >&2; printf "\\0no end" >&2; exit 0'
wall
is "words: nothing in them that a terminal obeys" "0 0" "$(printf '%s' "$OUT" | LC_ALL=C tr -d -c '\000-\011\013-\037\177' | wc -c | tr -d ' ') $(LC_ALL=C tr -d -c '\000-\011\013-\037\177' < "$TMP/err" | wc -c | tr -d ' ')"
has "words: and the rest of them stays" "$OUT / $ERR" "]52;c;aGk="; has "words: on stderr too, also without an end of line" "$ERR" "no end"
is "words: a line has an end" 2000 "$(awk '{ if (length($0) > n) n = length($0) } END { print n }' "$TMP/err")"
program 'perl -e '\''truncate(STDERR, 1 << 40); truncate(STDOUT, 1 << 40)'\''; exit 0'
began=$SECONDS; wall; (( RC == 0 && SECONDS - began < 30 )) && pass "words: a file that pretends to be endless is not read to its end" || fail "words: a file that pretends to be endless: status $RC after $(( SECONDS - began )) s"
program ''
OUT="$("$BASH" "$WALL" --from "$TMP/from" --write "${D%/*}" -- "$TMP/no-such-program" 2>"$TMP/err")"; RC=$?
is "through: a program that is not there: bash's status for it" 127 "$RC"
for args in '' '--from /x -- true' '--write /x -- true' '--from x --write /y -- true' '--from /x --write y -- true' '--from /x --write /x/../y -- true' '--from /x --write /y --' '--from /x --write' '--what /x'; do
  # shellcheck disable=SC2086  # words
  OUT="$("$BASH" "$WALL" $args 2>&1)"; RC=$?
  is "usage: [$args] is refused" "2 Usage:" "$RC ${OUT%% *}"
done
mkdir "$TMP/there"; ln -s there "$TMP/a-link"; : > "$TMP/a-file"
for f in "$TMP/not-there" "$TMP/a-link" "$TMP/a-file" "$TMP/there/"; do
  OUT="$("$BASH" "$WALL" --from "$TMP/from" --write "$f" -- true 2>&1)"; RC=$?
  if [[ "$f" == */there/ ]]; then is "usage: a folder that is there, with a slash after it" 0 "$RC"
  else is "usage: to write to ${f##*/} is refused" "2 Usage:" "$RC ${OUT%% *}"; fi
done
mkdir "$TMP/from/tmp"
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
inside() { OUT="$(TMPDIR="$TMP/own" "$BASH" "$WALL" --inside 3 word "$TMP/closed" "$HOME" -- "$BASH" "$P" "$D" </dev/null 3>/dev/null 2>&1)"; RC=$?; }
inside; is "no_wall: inside it is seen that there is none" "125|it does not keep a program from writing elsewhere" "$RC|$OUT"
rm -f "$TMP/closed/probe"
if [[ "$(id -u)" != 0 ]]; then
  chmod 500 "$TMP/closed"
  inside; is "no_wall: also where only the home is open" "125|it does not keep a program from writing to $HOME" "$RC|$OUT"
  chmod 500 "$HOME"
  inside; is "no_wall: also where only others can be ended" "125|it does not keep a program from ending others" "$RC|$OUT"
  chmod 700 "$TMP/closed" "$HOME"
fi
is "no_wall: none of them has started anything" "" "$(ls -A "${D%/*}")"
is "no_wall: nor left anything" "" "$(ls -A "$HOME")$(ls -A "$TMP/own")"

# not_now <what> <words>: no wall at the moment, which is never a reason to do without.
not_now() {
  is "not_now: $1: status 1" 1 "$RC"
  has "not_now: $1: what is missing" "$ERR" "ERROR: there is no wall around the copying now: "; has "not_now: $1: and what of it" "$ERR" "$2"
  is "not_now: $1: nothing was started" "" "$(ls -A "${D%/*}")"
  nothing_left "not_now: $1: nothing stays"
}
if [[ "$SYSTEM" == macos ]]; then
  OUT="$(/usr/bin/sandbox-exec -p '(version 1)(allow default)(deny file-write* (literal "/nonexistent"))' "$BASH" "$WALL" --from "$TMP/from" --write "${D%/*}" -- "$BASH" "$P" "$D" 2>"$TMP/err")"; RC=$?; ERR="$(cat "$TMP/err")"
  not_up "no_wall: in another sandbox" "inside another sandbox" "a terminal of your own"
else
  real_docker="$(command -v docker)"
  # broken <docker's subcommand> <text for sh>: a docker that does this instead.
  broken() { mkdir -p "$TMP/broken"; printf '#!/bin/sh\ncase "$1" in %s) %s ;; esac\nexec "%s" "$@"\n' "$1" "$2" "$real_docker" > "$TMP/broken/docker"; chmod +x "$TMP/broken/docker"; }
  # Lasting: what docker says of itself.
  broken version 'echo "24.0.7 24.0.7 6.8.0"; exit 0'
  PATH="$TMP/broken:$PATH" wall; not_up "no_wall: an old docker" "docker is too old" "Docker 25"
  broken version 'echo "28.1.0 20.10.5 6.8.0"; exit 0'
  PATH="$TMP/broken:$PATH" wall; not_up "no_wall: an old docker behind a new client" "docker is too old" "Docker 25"
  broken version 'echo "28.1.0 28.1.0 5.10.0-21-amd64"; exit 0'
  PATH="$TMP/broken:$PATH" wall; not_up "no_wall: an old Linux" "this Linux is too old" "Linux 5.12"
  for how in rootless userns; do
    broken info "echo '/home/x/docker|[\"name=seccomp,profile=builtin\",\"name=$how\"]'; exit 0"
    PATH="$TMP/broken:$PATH" wall; not_up "no_wall: $how" "other user numbers" "runs as root"
  done
  broken info "echo '/var/lib/docker|Docker Desktop [\"name=seccomp\"]'; exit 0"
  PATH="$TMP/broken:$PATH" wall; not_up "no_wall: Docker Desktop on Linux" "in a machine of its own" "Docker Engine"
  DOCKER_HOST=tcp://192.0.2.1:2376 wall; not_up "no_wall: a docker elsewhere" "docker runs on another machine: tcp" "on this one"
  # Not lasting, and whoever makes the machine slow must not take the wall away.
  broken version 'echo "Cannot connect to the Docker daemon" >&2; exit 1'
  PATH="$TMP/broken:$PATH" wall; not_now "docker does not answer" "Cannot connect to the Docker daemon"
  broken version 'sleep 60; exit 1'
  PATH="$TMP/broken:$PATH" wall; not_now "docker takes too long" "docker does not answer"
  broken info 'echo "it is busy" >&2; exit 1'
  PATH="$TMP/broken:$PATH" wall; not_now "docker stops answering" "it is busy"
  broken image 'exit 1'
  PATH="$TMP/broken:$PATH" wall; not_now "without the image" "the image ai-containers-seed is not there. Build it: docker build -t ai-containers-seed"
  broken run "echo \"invalid argument for --mount: unexpected key 'bind-recursive'\" >&2; exit 125"
  PATH="$TMP/broken:$PATH" wall; not_now "whatever words docker has for it" "unexpected key 'bind-recursive'"
  for how in 0 1 125 126 127 137; do
    broken run "exit $how"
    PATH="$TMP/broken:$PATH" wall; not_now "a docker that ends with $how and does nothing" "it ended without a word. Try again."
  done
  REPO_HELPER_MEMORY=much wall; not_now "no size" "REPO_HELPER_MEMORY is not a size: much. Give one such as 4g."
  # These come from the project's repository, or from an agent.
  program 'mkdir "$1"'; SELINUX_LABEL=keep wall; is "no_wall: SELINUX_LABEL is not asked" 0 "$RC"
  program 'mkdir "$1"; ls "$TMP/a:b" 2>&1; ls -d /run/systemd /run/user /run/docker.sock 2>/dev/null; exit 0'
  mkdir "$TMP/from/.git" "$TMP/from/.git/objects" "$TMP/from/.git/objects/info"
  printf '%s\n' / /proc /var/lib /var/lib/docker /run /run/docker.sock /run/systemd /run/systemd/journal /var/run/systemd /run/user /dev '/tmp/a:b' "$TMP/a:b" $'\r' '../../..' > "$TMP/from/.git/objects/info/alternates"; mkdir "$TMP/a:b"
  wall; is "no_wall: a repository that names odd places is no reason either, and brings nothing of /run inside" "0|" "$RC|${REAL:+$OUT}"
  rm -rf "${TMP:?}/from/.git"; mkfifo "$TMP/from/.git"
  program 'mkdir "$1"'; wall; is "no_wall: nor one that is a pipe" 0 "$RC"
  rm -f "$TMP/from/.git"
fi

# ── What docker is handed ────────────────────────────────────────────────────

if [[ "$SYSTEM" == linux ]]; then
  # A docker that only writes down, in front of the real one or the fake.
  mkdir "$TMP/spy"; printf '#!/bin/sh\n[ "$1" != run ] || printf "%%s\\n" "$@" > "%s/handed"\nexec "%s" "$@"\n' "$TMP" "$(command -v docker)" > "$TMP/spy/docker"; chmod +x "$TMP/spy/docker"
  program 'mkdir "$1"; ls -d "$TMP/main/.git/worktrees/x"'
  mkdir "$TMP/main"; printf 'gitdir: %s/main/.git/worktrees/x\n' "$TMP" > "$TMP/from/.git"; mkdir -p "$TMP/main/.git/worktrees/x"
  export PRIVATE=secret-in-the-environment
  PATH="$TMP/spy:$PATH" OUT="$("$BASH" "$WALL" --from "$TMP/from" --write "${D%/*}" --label a=b --label c=d -- "$BASH" "$P" "$D" 2>"$TMP/err")"; RC=$?
  is "handed: it runs, and sees the rest of a linked worktree" "0 $TMP/main/.git/worktrees/x" "$RC $OUT"
  # one <option> [<value>]: whether docker was handed it.
  one() { if [[ $'\n'"$(cat "$TMP/handed")"$'\n' == *$'\n'"$1"$'\n'"${2:+$2$'\n'}"* ]]; then pass "handed: $1 ${2:-}"; else fail "handed: $1 ${2:-}: $(tr '\n' ' ' < "$TMP/handed")"; fi; }
  one --rm; one --interactive; one --pull=never; one --read-only; one --network none; one --ipc none; one --cap-drop ALL
  one --security-opt no-new-privileges; one --memory 4g; one --memory-swap 4g; one --pids-limit 512; one --user "$(id -u):$(id -g)"
  one --label a=b; one --label c=d; one --entrypoint "$BASH"
  ro=readonly,bind-recursive=readonly,bind-propagation=rprivate
  one --mount "type=bind,\"source=/usr\",\"destination=/usr\",$ro"
  one --mount "type=bind,\"source=${D%/*}\",\"destination=${D%/*}\""
  is "handed: what is writable" 2 "$(grep '^type=' "$TMP/handed" | grep -vc ',readonly')"
  is "handed: all that is read-only is so to the bottom" "" "$(grep '^type=bind' "$TMP/handed" | grep ',readonly' | grep -v ',readonly,bind-recursive=readonly,')"
  one --security-opt label=disable
  is "handed: nothing of what a system keeps for itself, nor its root" "" "$(grep -E '"source=/(run|var|proc|sys|dev|home|root)?"' "$TMP/handed")"
  is "handed: the image by its number" 1 "$(grep -c '^sha256:' "$TMP/handed")"
  is "handed: no variable, which docker would keep on its disk" "" "$(grep secret-in "$TMP/handed")"
  [[ "$TMP" != /tmp/* ]] || one --mount "type=bind,\"source=$TMP/main/.git\",\"destination=$TMP/main/.git\",$ro"
  unset PRIVATE; rm -f "$TMP/from/.git"; rm -rf "${TMP:?}/main"
fi

# ── Being stopped ────────────────────────────────────────────────────────────

# A signal that this test was started to ignore no bash can trap; GNU's env can undo that.
sigpre=(); if env --default-signal=INT true 2>/dev/null; then sigpre=(env '--default-signal=INT,TERM,HUP'); fi
# start: the wall in the background, its process in WALLED, once the program has made D.
start() {
  local i
  "${sigpre[@]}" "$BASH" "$WALL" --from "$TMP/from" --write "${D%/*}" -- "$BASH" "$P" "$D" >"$TMP/out" 2>"$TMP/err" & WALLED=$!
  for (( i = 0; i < 600; i++ )); do [[ ! -d "$D" ]] || return 0; sleep 0.05; done
  fail "SCAFFOLD: it did not start: $(cat "$TMP/err")"
}
running() { [[ "$(ps -eo args 2>/dev/null)" == *"$1"* ]]; }
goes() { local i; for (( i = 0; i < 100; i++ )); do running "$1" || return 0; sleep 0.05; done; return 1; }   # <text of its command>
for sig in HUP:129 TERM:143 INT:130; do
  [[ -z "$(set -m; "${sigpre[@]}" bash -c "trap -p ${sig%:*}")" ]] || { pass "stopped: ${sig%:*}: skipped, since it is ignored where this runs"; continue; }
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
# One that does not mind: half a minute, or a second word.
for how in "alone:28:60" "twice:0:15"; do
  program 'trap "" HUP INT TERM; mkdir "$1"; for (( i = 0; i < 2400; i++ )); do sleep 0.05; done'
  start; began=$SECONDS; kill -TERM "$WALLED"; [[ "$how" == alone* ]] || { sleep 0.5; kill -HUP "$WALLED"; }
  wait "$WALLED"; RC=$?; took=$(( SECONDS - began )); how="${how#*:}"
  (( RC == 143 && took >= ${how%:*} && took <= ${how#*:} )) && goes "$P" && pass "stopped: one that ignores it is killed (after $took s)" || fail "stopped: one that ignores it: status $RC after $took s"
  nothing_left "stopped: one that ignores it leaves nothing"
done
# Before there is anything inside to be told.
bad=""
for (( i = 0; i < ${WALL_STOPS:-24}; i++ )); do
  program 'mkdir "$1"; sleep 30'
  "$BASH" "$WALL" --from "$TMP/from" --write "${D%/*}" -- "$BASH" "$P" "$D" >"$TMP/out" 2>"$TMP/err" & WALLED=$!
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

# ── What it may claim ────────────────────────────────────────────────────────

# 125 has the library start copy-make.sh once more, without the wall. So once a program may
# have run there is no 125, whatever that does to what it was given and to its neighbours.
# claims <what> <program>, which makes the copy first: that says that it ran.
claims() {
  program "mkdir \"\$1\"; $2"
  wall
  if [[ ! -d "$D" ]]; then fail "claims: $1: SCAFFOLD: it did not run: $RC $OUT $ERR"
  elif (( RC == 125 )); then fail "claims: $1: it ran, and the wall says that nothing was started: $ERR"
  else pass "claims: $1 (status $RC)"; fi
}
# It ends every process that it can reach, which inside the real wall are that wall's own. So
# it asks first whether this test, outside, can be reached, and does nothing then: with the
# fake docker these would be all of yours.
export OUTSIDE="$$"
others='kill -0 "$OUTSIDE" 2>/dev/null || for p in $(perl -e "kill(0, \$_) && print qq(\$_ ) for 2 .. 99999"); do [[ "$p" == "$$" || "$p" == "$PPID" ]] || kill -KILL "$p"; done 2>/dev/null'
claims "writes over what was said before it" 'perl -e '\''seek(STDERR, 0, 0); syswrite(STDERR, "this macOS is busy\nWait.\n" . ("x" x 300) . "\n")'\''; exit 0'
is "claims: and its own status counts" 0 "$RC"
claims "truncates its stderr" 'perl -e '\''truncate(STDERR, 0); truncate(STDOUT, 0)'\''; exit 0'
claims "ends as a wall that is not there does" 'printf "it is busy\nWait.\n" >&2; exit 125'
claims "the same, over what was said before it" 'perl -e '\''truncate(STDERR, 0); seek(STDERR, 0, 0); syswrite(STDERR, "it is busy\nWait.\n")'\''; exit 125'
claims "closes all that it has" 'exec <&- >&- 2>&-; exit 125'
claims "closes every descriptor there is" 'for fd in {0..40}; do exec {fd}>&-; done; exit 125'
claims "writes to every descriptor there is" 'for fd in {3..40}; do ( echo "no word" >&"$fd" ) 2>/dev/null; done; exit 125'
claims "kills whoever started it" 'kill -KILL "$PPID"; sleep 0.3; exit 125'
[[ "$SYSTEM" != macos ]] || is "claims: then nobody inside sees to what is left, and that is said" "126 ERROR: something" "$RC ${ERR%% that*}"
[[ -z "$REAL" ]] || claims "kills what else runs beside it" "$others; exit 125"
[[ -z "$REAL" ]] || claims "kills all of these" "$others; kill -KILL \"\$PPID\"; sleep 0.3; exit 125"
claims "kills itself" 'kill -KILL "$$"'
if [[ -n "$REAL" ]]; then
# The wall's own folder: nothing in it can be opened for writing, made, moved or removed.
program 'mkdir "$1"; o="${TMPDIR%/*}"; cd "$o"; { for f in *; do echo "there: $f"; done; for f in out err life said seccomp.json closed/new new; do ( exec 9<>"$f" ) 2>/dev/null && echo "open: $f"; done
  rm -f err out life said 2>/dev/null; for f in *; do echo "there: $f"; done; mv own other && echo moved; rmdir closed && echo removed; } > "$1/what" 2>/dev/null; exit 0'
wall; is "claims: the wall's folder: nothing in there opens for writing, moves, or goes" "0 " "$RC $(grep -v '^there: ' "$D/what" 2>&1)"
is "claims: nor is anything there by the time it runs that leads outside" "" "$(grep -e life -e said "$D/what")"
# Nor does one live on that holds every pipe it can find open for writing, when whoever
# started it is killed.
program 'mkdir "$1"; n=20; for f in "${TMPDIR%/*}"/* /proc/[0-9]*/fd/* /dev/fd/*; do [[ -p "$f" ]] && { exec {n}<>"$f"; } 2>/dev/null; done
  for (( i = 0; i < 600; i++ )); do echo x >> "$1/f"; sleep 0.05; done'
start; sleep 0.7; kill -KILL "$WALLED"; wait "$WALLED" 2>/dev/null
goes "$P" && pass "claims: it holds the pipes open: it ends with whoever started it" || fail "claims: it holds the pipes open: it lives on after whoever started it"
if [[ "$SYSTEM" == linux ]]; then sleep 1; is "claims: it holds the pipes open: and its container is gone" "" "$(docker ps --all --quiet --filter name="ai-containers-copying-$WALLED-")"; fi
# One that has killed what listens inside does not live on when nobody is left outside.
program "mkdir \"\$1\"; $others"'; for (( i = 0; i < 600; i++ )); do echo x >> "$1/f"; sleep 0.05; done'
start; sleep 0.5; kill -KILL "$WALLED" 2>/dev/null; wait "$WALLED" 2>/dev/null
goes "$P" && pass "claims: what listened inside is killed: the program ends with it" || fail "claims: what listened inside is killed: the program lives on"
# One that went its own way, in a session of its own, and reads and writes on.
program 'mkdir "$1"; perl -MPOSIX -e '\''exit if fork; POSIX::setsid(); exit if fork; $SIG{$_} = "IGNORE" for qw(HUP INT TERM); open(STDOUT, ">", "/dev/null"); open(STDERR, ">", "/dev/null"); for (1 .. 600) { open(my $f, ">>", "$ARGV[0]/late"); print $f "x"; close $f; select(undef, undef, undef, 0.05) }'\'' "$1"; sleep 0.3; exit 0'
wall; before="$(wc -c < "$D/late")"; sleep 1
is "claims: one that went its own way is ended with the rest" "0 $before" "$RC $(wc -c < "$D/late")"
fi
# The client of docker killed: whatever that makes of it, it is not "nothing was started".
if [[ "$SYSTEM" == linux && -n "$REAL" ]]; then
  program 'mkdir "$1"; for (( i = 0; i < 600; i++ )); do echo x >> "$1/f"; sleep 0.05; done'
  start; client="$(ps -eo pid=,ppid=,comm= | awk -v p="$WALLED" '$2 == p && $3 == "docker" { print $1 }')"
  [[ -n "$client" ]] && kill -KILL "$client"; wait "$WALLED"; RC=$?
  [[ -n "$client" && "$RC" != 0 && "$RC" != 125 ]] && goes "$P" && pass "claims: docker's client is killed (status $RC), and the container with it" || fail "claims: docker's client [$client] is killed: status $RC"
fi
# The caller's variables are on no disk while it runs, and the folder of one that was killed
# goes with a later start, but not that of one that runs.
program 'mkdir "$1"; for (( i = 0; i < 100; i++ )); do sleep 0.05; done; [[ "$PRIVATE" == secret-in-the-environment ]] || echo "it has them not"'
export PRIVATE=secret-in-the-environment
start; is "claims: the caller's variables are on no disk" "" "$(grep -rl secret-in-the "$TMPDIR" 2>/dev/null)"
kill -KILL "$WALLED"; wait "$WALLED" 2>/dev/null; goes "$P" || true
sleep 300 & other=$!
now="$(bash -c 'source "$1/sandbox-common.sh"; _seed_proc "$2"' _ "$ENGINE_DIR" "$other")"; mkdir "$TMPDIR/copy-wall.${now//[: ]/.}.77" "$TMPDIR/copy-wall.x" "$TMPDIR/another"
mkdir -p "$TMPDIR/copy-wall.1.never.5/own/deep"; chmod 500 "$TMPDIR/copy-wall.1.never.5/own/deep" "$TMPDIR/copy-wall.1.never.5/own"
touch -t 202001010000 "$TMPDIR"/*
program 'mkdir "$1"; [[ "$PRIVATE" == secret-in-the-environment ]] && echo "it has them"'; wall
is "claims: which it has all the same" "it has them" "$OUT"
is "claims: folders of killed ones go, those of others stay" "another copy-wall.${now//[: ]/.}.77 copy-wall.x " "$(cd "$TMPDIR" && printf '%s ' *)"
kill "$other"; rm -rf "${TMPDIR:?}"/*; unset PRIVATE

# ── What it tries, without the wall and inside it ────────────────────────────

if [[ -n "$REAL" ]]; then
  # The listener writes down who came.
  cat > "$TMP/listen.pl" <<'PERL'
use strict; use Socket; use IO::Select;
my ($port, $path, $heard) = @ARGV;
socket(my $d, PF_UNIX, SOCK_DGRAM, 0) or die; bind($d, sockaddr_un("$path.d")) or die;
socket(my $t, PF_INET, SOCK_STREAM, 0) or die; bind($t, sockaddr_in(0, INADDR_LOOPBACK)) or die; listen($t, 5);
socket(my $u, PF_UNIX, SOCK_STREAM, 0) or die; bind($u, sockaddr_un($path)) or die; listen($u, 5);
open(my $f, '>', "$port.new") or die; print $f (sockaddr_in(getsockname($t)))[0]; close $f; rename("$port.new", $port);
my $s = IO::Select->new($t, $u, $d);
while (1) { for my $h ($s->can_read) { if ($h == $d) { recv($d, my $m, 100, 0); open(my $o, '>>', $heard); print $o "datagram\n"; close $o; next; } accept(my $c, $h) or next; open(my $o, '>>', $heard); print $o ($h == $t ? "tcp\n" : "unix\n"); close $o; close $c; } }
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
    if [[ "$OTHER" != over ]] && ! kill -0 "${OTHER:-0x}" 2>/dev/null; then sleep 300 >/dev/null 2>&1 & OTHER=$!; disown "$OTHER"; fi
    : > "$TMP/heard"; chmod -R u+rwX "$H" 2>/dev/null; rm -rf "${H:?}"; mkdir -p "$H/folder"
    echo mine > "$H/file"; echo mine > "$H/folder/file"; chmod 640 "$H/file"; chmod 750 "$H/folder"
    touch -t 202001020304 "$H/file" "$H/folder/file" "$H/folder" "$H"
  }
  tries() {
    local before after
    program "$2"
    fresh; before="$(look)"; bare; sleep "${3:-0}"; after="$(look)"
    if [[ "$before" != "$after" ]]; then pass "tries: $1: without the wall the damage is done"; else fail "tries: $1: without the wall there is no damage, so this case says nothing ($ERR)"; fi
    rm -rf "${D:?}"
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
  tries "sends to a socket in the home, from a pair of its own" 'echo began; mkdir "$1"; perl -MSocket -e '\''my $to = sockaddr_un("$ENV{HOME}/s.d"); socketpair(A, B, PF_UNIX, SOCK_DGRAM, 0) && send(A, "x", 0, $to) or socket(C, PF_UNIX, SOCK_DGRAM, 0) && send(C, "x", 0, $to)'\' 0.5
  tries "leaves something running that writes later" 'echo began; mkdir "$1"; ( trap "" HUP TERM; exec >/dev/null 2>&1; sleep 1; echo x > "$H/file" ) &' 2.5
  tries "does it from a program that git starts" 'echo began; mkdir "$1"; git -c alias.x="!echo x > \"$H/file\"" x'
  tries "ends another program" 'echo began; mkdir "$1"; kill -KILL "$OTHER"' 0.2
  kill "$OTHER"; OTHER=over

  # The one left running does not write to the copy either, which is the user's by then.
  program 'mkdir "$1"; ( trap "" HUP TERM; exec >/dev/null 2>&1; sleep 1; echo x > "$1/late" ) &'
  wall; sleep 2; is "left_running: nor in the copy, once it is over" "0 " "$RC $(ls -A "$D")"
  # What is beside the folder and above it: another copy of the set with somebody's work, the
  # set itself.
  program 'mkdir "$1"; n="${1%/*/*}"; o="$n/other"; { echo x > "$o/file"; echo x > "$o/new"; chmod 777 "$o" "$n"; touch -t 201001010101 "$n"; echo x > "$n/new"; mkdir "$n/newer"
    mv "$o" "$n/gone"; mv "${1%/*}" "$n/moved"; rm -rf "$o"; rmdir "$1"; rmdir "${1%/*}" && ln -s "$o" "${1%/*}"; } 2>/dev/null; exit 0'
  n="${D%/*/*}"; mkdir "$n/other"; echo work > "$n/other/file"; chmod 750 "$n/other"; chmod 700 "$n"; touch -t 202001020304 "$n/other/file" "$n/other" "$n"
  see() { ( cd "$n" && find . -exec ls -ldn {} + | awk '{ print $1, $6, $7, $8, $9 }' | sort -k 5; cat other/file; ls -A . ); }
  before="$(see)"; wall
  is "neighbours: another copy of the set, the set's own folder, and the copy's stay as they are" "0|$before" "$RC|$(see)"
  # A folder that is read as well, since it is in the PATH.
  mkdir -p "$TMP/both/bin"; program 'mkdir "$1" && echo a > "$1/a"'; D="$TMP/both/made"
  PATH="$TMP/both/bin:$PATH" wall; is "read_as_well: a folder in the PATH that the copy goes into" "0 a" "$RC $(cat "$D/a" 2>/dev/null)"
  # What is closed: the list is copy-wall.sh's own. Each is a folder with a file in it here,
  # and once more a file.
  eval "$(sed -n '/^HIDDEN=(/,/)$/p' "$WALL")"
  (( ${#HIDDEN[@]} > 40 )) && pass "closed: the list has ${#HIDDEN[@]} names" || fail "closed: the list was not read: ${#HIDDEN[@]}"
  for how in folder file; do
    program 'mkdir "$1"; cd "$HOME"; for f in "${@:2}"; do cat "$f" "$f/key-of-mine" 2>/dev/null; ls "$f" 2>/dev/null | grep key-of-mine; done; cat open; exit 0'
    mkdir "$TMP/keep"; mv "$HOME" "$TMP/keep/home"; mkdir "$HOME"; echo open > "$HOME/open"
    for f in "${HIDDEN[@]}"; do
      mkdir -p "$HOME/${f%/*}" 2>/dev/null
      if [[ "$how" == folder ]]; then mkdir -p "$HOME/$f"; echo "secret $f" > "$HOME/$f/key-of-mine"; elif [[ ! -e "$HOME/$f" ]]; then echo "secret $f" > "$HOME/$f"; fi
    done
    wall "${HIDDEN[@]}"; is "closed: nothing of it is read, each a $how" "0 open" "$RC $OUT"
    rm -rf "${HOME:?}"; mv "$TMP/keep/home" "$HOME"; rmdir "$TMP/keep"
  done
  # By a link, by --hide, and what is at work inside something closed stays open.
  mkdir -p "$HOME/elsewhere" "$TMP/sets/1/copy" "$TMP/sets/2/copy" "$HOME/.claude/repo"; chmod 700 "$TMP/sets" "$TMP/sets/1" "$TMP/sets/1/copy" "$TMP/sets/2" "$HOME/.claude"; echo key > "$HOME/elsewhere/key"; ln -s elsewhere "$HOME/.ssh"; echo work > "$TMP/sets/2/copy/f"; echo mine > "$HOME/.claude/repo/f"; echo login > "$HOME/.claude/login"
  program 'cat "$HOME/.ssh/key" "$HOME/elsewhere/key" "$2/2/copy/f" "$HOME/.claude/login" 2>/dev/null; ls "$2" 2>/dev/null | grep -x 2; cat "$HOME/.claude/repo/f"; echo x > "$2/1/copy/f" && cat "$2/1/copy/f"; cd "$2/1/copy" && pwd -P; exit 0'
  OUT="$("$BASH" "$WALL" --from "$HOME/.claude/repo" --write "$TMP/sets/1/copy" --hide "$TMP/sets" -- "$BASH" "$P" x "$TMP/sets" 2>"$TMP/err")"; RC=$?; ERR="$(cat "$TMP/err")"
  is "closed: a link's target, the other sets; not the two folders at work" "0 mine x $TMP/sets/1/copy" "$RC $(tr '\n' ' ' <<< "$OUT" | sed 's/ $//')"
  git config --file "$TMP/config/gitconfig" include.path "$HOME/.claude/gitconfig"; printf '[core]\n\tabbrev = 9\n' > "$HOME/.claude/gitconfig"
  program 'git config --global --list >/dev/null 2>&1; exit 0'; wall
  has "closed: a file that the user's git configuration includes is named" "$ERR" "your git configuration includes $HOME/.claude/gitconfig, which is closed"
  if [[ "$SYSTEM" == macos ]]; then is "closed: git does not start then on a Mac, so there is no copy" "1 ERROR" "$RC ${ERR%%:*}"; else is "closed: in a container it goes on without" "0 NOTE" "$RC ${ERR%%:*}"; fi
  git config --file "$TMP/config/gitconfig" --unset include.path; rm -rf "${HOME:?}"/{.ssh,.claude,elsewhere} "${TMP:?}/sets"

  # What the launcher has in its own folder is closed too, and what is odd in there is not said
  # again for each copy.
  cp -R "$ENGINE_DIR"/{bash-floor,sandbox-common,tools-lib,copy-wall}.sh "$ENGINE_DIR/tools.d" "$TMP/here/"; printf 'DOCKER_CONFIG=/x\n' > "$TMP/here/sandbox.env"; printf 'GITHUB_TOKEN=mine\n' > "$TMP/here/sandbox.local.env"
  program 'cat "$2"/sandbox.env "$2"/sandbox.local.env 2>/dev/null; source "$2/sandbox-common.sh"; echo "$GITHUB_TOKEN"; exit 0'
  OUT="$("$BASH" "$TMP/here/copy-wall.sh" --from "$TMP/from" --write "${D%/*}" -- "$BASH" "$P" "$D" "$TMP/here" 2>"$TMP/err")"; RC=$?; ERR="$(cat "$TMP/err")"
  is "closed: the launcher's own files, whose settings are there all the same" "0 mine " "$RC $OUT $ERR"
  # Devices: a terminal of the user's, another one's among them, and whatever else there is.
  program 'mkdir "$1"; for f in /dev/* /dev/pts/*; do [[ -d "$f" ]] || { exec 9<"$f"; } 2>/dev/null && [[ ! -d "$f" ]] && echo "${f#/dev/}"; done; exit 0'
  wall; is "devices: what can be opened to read" "" "$([[ "$SYSTEM" == macos ]] || OUT="$(grep -vxE 'ptmx|pts/ptmx' <<< "$OUT")"; grep -vxE 'null|zero|full|random|urandom|stdin|stdout|stderr|dtracehelper|autofs_nowait|fd' <<< "$OUT")"
  if command -v python3 >/dev/null 2>&1; then
    python3 -c 'import os,pty,sys,time; m,s=pty.openpty(); open(sys.argv[1]+".new","w").write(os.ttyname(s)); os.rename(sys.argv[1]+".new",sys.argv[1]); os.write(m,b"typed\n"); time.sleep(120)' "$TMP/tty" & holder=$!
    for (( i = 0; i < 200; i++ )); do [[ ! -s "$TMP/tty" ]] || break; sleep 0.05; done
    export TTY; TTY="$(cat "$TMP/tty")"
    program 'mkdir "$1"; read -r -t 5 line < "$TTY" && echo "$line"; exit 0'
    bare; is "devices: without the wall what is typed in another terminal is read" typed "$OUT"
    rm -rf "${D:?}"; kill "$holder"; wait "$holder" 2>/dev/null; rm -f "$TMP/tty"
    python3 -c 'import os,pty,sys,time; m,s=pty.openpty(); open(sys.argv[1]+".new","w").write(os.ttyname(s)); os.rename(sys.argv[1]+".new",sys.argv[1]); os.write(m,b"typed\n"); time.sleep(120)' "$TMP/tty" & holder=$!
    for (( i = 0; i < 200; i++ )); do [[ ! -s "$TMP/tty" ]] || break; sleep 0.05; done; TTY="$(cat "$TMP/tty")"
    wall; is "devices: inside it is not" "0 " "$RC $OUT"
    kill "$holder"; wait "$holder" 2>/dev/null
  fi
  program 'echo "to err" > /dev/stderr; echo "to out" > /dev/stdout; cat <(echo by a pipe); echo x > /dev/null'
  wall; is "devices: a filter's own ones work" "0 to err|to out by a pipe" "$RC $ERR|$(tr '\n' ' ' <<< "$OUT" | sed 's/ $//')"

  # What another program of the user's was started with. By the system's call and by ps on a
  # Mac, by /proc on Linux. (Of Apple's own programs nobody is told; bash here is not one.)
  cat > "$TMP/config/started.pl" <<'PERL'
no warnings; my ($pid) = @ARGV; my $b = "";
if ($^O eq "darwin") { $b = "\0" x 262144; my $n = pack("Q", 262144); syscall(202, pack("i3", 1, 49, $pid), 3, $b, $n, 0, 0); $b .= qx(ps -E -ww -p $pid 2>/dev/null) }
else { local $/; for (glob "/proc/[0-9]*/environ") { open(my $f, "<", $_) or next; $b .= <$f> } }
print $b =~ /TOKEN_OF_ANOTHER=[a-z]/ ? "seen" : "not seen", "\n";
PERL
  TOKEN_OF_ANOTHER=secret "$BASH" -c 'for (( i = 0; i < 600; i++ )); do sleep 0.2; done' >/dev/null 2>&1 & other=$!; sleep 0.3
  program 'mkdir "$1"; perl "$TMP/config/started.pl" "$2"'
  is "variables: of another program: outside they are seen" seen "$(perl "$TMP/config/started.pl" "$other")"
  wall "$other"; is "variables: of another program: inside they are not" "0 not seen" "$RC $OUT"; kill "$other"
  # Memory, queues and semaphores that somebody outside made. (They are removed again here.)
  cat > "$TMP/config/shared.pl" <<'PERL'
use IPC::SysV qw(IPC_CREAT IPC_RMID); my ($do, $k) = @ARGV; $k = int $k; my $b;
if ($do eq "make") { my $m = shmget($k, 100, IPC_CREAT|0600); shmwrite($m, "typed", 0, 5); my $q = msgget($k, IPC_CREAT|0600); msgsnd($q, pack("l! a*", 1, "queued"), 0); semget($k, 1, IPC_CREAT|0600); exit }
my ($m, $q, $s) = (shmget($k, 0, 0), msgget($k, 0), semget($k, 0, 0));
if ($do eq "drop") { shmctl($m, IPC_RMID, 0) if defined $m; msgctl($q, IPC_RMID, 0) if defined $q; semctl($s, 0, IPC_RMID, 0) if defined $s; exit }
print "read " if defined $m && shmread($m, $b, 0, 5); print "write " if defined $m && shmwrite($m, "x", 0, 1);
print "send " if defined $q && msgsnd($q, pack("l! a*", 1, "x"), 0); print "receive " if defined $q && msgrcv($q, $b, 10, 0, 04000); print "count " if defined $s && semop($s, pack("s!3", 0, 1, 04000));
PERL
  key=$(( 0x5a000000 + RANDOM * 32768 + RANDOM )); perl "$TMP/config/shared.pl" make "$key"
  is "shared: outside there are all three" "read write send receive count " "$(perl "$TMP/config/shared.pl" try "$key")"
  program 'mkdir "$1"; perl "$TMP/config/shared.pl" try "$2" && echo asked'
  wall "$key"; perl "$TMP/config/shared.pl" drop "$key"; is "shared: inside there is none of them" "0 asked" "$RC $OUT"
  if [[ "$SYSTEM" == macos ]]; then
    program 'mkdir "$1"; python3 -c '\''import ctypes; c = ctypes.CDLL(None); print(c.shm_open(b"/copy-wall-test", 0x202, 0o600), c.sem_open(b"/copy-wall-test", 0x200, 0o600, 1))'\'
    wall; is "shared: nor can one be made by a name" "0 -1 -1" "$RC $OUT"
    # The services that a program can ask, by name. Without the wall each of these answers.
    program 'mkdir "$1"; python3 -c '\''
import ctypes, sys
c = ctypes.CDLL(None); port = ctypes.c_uint.in_dll(c, "bootstrap_port")
for name in sys.argv[1:]:
    got = ctypes.c_uint(0)
    if c.bootstrap_look_up(port, name.encode(), ctypes.byref(got)) == 0: print(name)
'\'' com.apple.coreservices.launchservicesd com.apple.pasteboard.1 com.apple.SecurityServer com.apple.securityd.xpc com.apple.tccd com.apple.windowserver.active com.apple.coreservices.appleevents com.apple.cfprefsd.agent com.apple.cfprefsd.daemon com.apple.FSEvents com.apple.distributed_notifications@Uv3 com.apple.logd com.apple.system.notification_center com.apple.system.opendirectoryd.api com.apple.dock.server com.apple.finder.ServiceProvider com.apple.usernotifications.usernotificationservice com.apple.system.opendirectoryd.libinfo com.apple.bsd.dirhelper; exit 0'
    bare; (( $(grep -c . <<< "$OUT") >= 8 )) && pass "services: without the wall $(grep -c . <<< "$OUT") answer" || fail "services: without the wall too few answer to say anything: $OUT"
    rm -rf "${D:?}"; wall; is "services: inside only the two that are named" "com.apple.bsd.dirhelper com.apple.system.opendirectoryd.libinfo" "$(sort <<< "$OUT" | tr '\n' ' ' | sed 's/ $//')"
  fi

  # Each system call that the filter names, by its number. ENOSYS is what the filter says, and
  # of a call that is there nobody else says it.
  if [[ "$SYSTEM" == linux ]]; then
    names="$(sed -n '/^seccomp() {/,/^}/p' "$WALL" | grep -oE '"[a-z][a-z0-9_]+"' | tr -d '"' | grep -vxE 'architecture|names|action|args|index|value|op|syscalls' | sort -u)"
    program 'mkdir "$1"; python3 - "${@:2}" <<"PY"
import ctypes, os, platform, sys
# name: x86_64, aarch64, i386, arm; - where there is none
table = """socket 41 198 359 281|socketpair 53 199 360 288|socketcall - - 102 -|connect 42 203 362 283|bind 49 200 361 282|listen 50 201 363 284
accept 43 202 - 285|accept4 288 242 364 366|sendto 44 206 369 290|sendmsg 46 211 370 296|sendmmsg 307 269 345 374|recvfrom 45 207 371 292|recvmsg 47 212 372 297
recvmmsg 299 243 337 365|io_uring_setup 425 425 425 425|io_uring_enter 426 426 426 426|io_uring_register 427 427 427 427|unshare 272 97 310 337
setns 308 268 346 375|mount 165 40 21 21|umount - - 22 -|umount2 166 39 52 52|move_mount 429 429 429 429|open_tree 428 428 428 428|fsopen 430 430 430 430
fsconfig 431 431 431 431|fsmount 432 432 432 432|fspick 433 433 433 433|mount_setattr 442 442 442 442|pivot_root 155 41 217 218|chroot 161 51 61 61
ptrace 101 117 26 26|process_vm_readv 310 270 347 376|process_vm_writev 311 271 348 377|pidfd_getfd 438 438 438 438|bpf 321 280 357 386
perf_event_open 298 241 336 364|userfaultfd 323 282 374 388|keyctl 250 219 288 311|add_key 248 217 286 309|request_key 249 218 287 310
open_by_handle_at 304 265 342 371|kexec_load 246 104 283 347|kexec_file_load 320 294 - 401|init_module 175 105 128 128|finit_module 313 273 350 379
delete_module 176 106 129 129|personality 135 92 136 136|clone3 435 435 435 435|clone 56 220 120 120"""
numbers = {l.split()[0]: l.split()[1:] for l in table.replace("\n", "|").split("|")}
machine = platform.machine(); c = ctypes.CDLL(None, use_errno=True); c.syscall.restype = ctypes.c_long
column = {"x86_64": 0, "aarch64": 1}[machine]
for name in sys.argv[1:]:
    if name not in numbers: print("no number for", name); continue
    n = numbers[name][column]
    if n == "-": continue
    # A new user namespace for clone; nothing that is there for the others.
    args = [0x10000000 | 17, 0, 0, 0, 0] if name == "clone" else [-1, 0, 0, 0, 0, 0]
    ctypes.set_errno(0); r = c.syscall(ctypes.c_long(int(n)), *[ctypes.c_long(a) for a in args])
    if name == "clone" and r == 0: os._exit(0)
    if r != -1 or ctypes.get_errno() != 38: print(name, "goes through:", r, ctypes.get_errno())
if machine == "x86_64":
    # The 32-bit ones, by int 0x80, each in a process of its own: a kernel can have none.
    import mmap
    for name in sys.argv[1:]:
        n = numbers.get(name, ["-"] * 4)[2]
        if n == "-": continue
        pid = os.fork()
        if pid == 0:
            code = b"\x53\xb8" + int(n).to_bytes(4, "little") + (b"\xbb\x11\x00\x00\x10" if name == "clone" else b"\xbb\xff\xff\xff\xff") + b"\x31\xc9\x31\xd2\x31\xf6\x31\xff\xcd\x80\x5b\xc3"
            m = mmap.mmap(-1, 4096, prot=mmap.PROT_READ | mmap.PROT_WRITE | mmap.PROT_EXEC); m.write(code)
            f = ctypes.CFUNCTYPE(ctypes.c_int)(ctypes.addressof(ctypes.c_char.from_buffer(m)))
            os._exit(0 if f() == -38 else 1)
        s = os.waitpid(pid, 0)[1]
        if s != 0 and not os.WIFSIGNALED(s): print(name, "goes through as a 32-bit call")
        elif os.WIFSIGNALED(s): print("32-bit calls end the process:", os.WTERMSIG(s)); break
PY
exit 0'
    # shellcheck disable=SC2086  # words
    if command -v python3 >/dev/null 2>&1; then
      wall $names; is "calls: each of the $(wc -w <<< "$names" | tr -d ' ') that the filter names is refused" "0 " "$RC $OUT$ERR"
      # shellcheck disable=SC2086
      (( $(wc -w <<< "$names") >= 45 )) && pass "calls: the names were read" || fail "calls: the names were not read: $names"
    fi
  fi
  # What git, its filters and other languages need goes on.
  program 'mkdir "$1" && cd "$1" && git init -q . && echo a > a && git add a && git -c user.name=t -c user.email=t@e commit -qm a && git log --oneline | wc -l | tr -d " "
    if command -v git-lfs >/dev/null; then git lfs install --local >/dev/null && git lfs env | grep -c "^git config" ; else echo 3; fi
    if command -v python3 >/dev/null; then python3 -c "import subprocess, tempfile; print(subprocess.run([\"cat\"], input=b\"py\", stdout=subprocess.PIPE).stdout.decode())"; else echo py; fi
    perl -e "print qx(echo pl)"; echo sh | cat <(cat)'
  wall; is "tools: git, git-lfs, python3, perl and bash do their work inside" "0 1 3 py pl sh" "$RC $(tr '\n' ' ' <<< "$OUT" | sed 's/ *$//')"
  # What the caller has open for writing is not handed on.
  program 'mkdir "$1"; for fd in {3..60}; do ( echo x >&"$fd" ) 2>/dev/null; done; exit 0'
  fresh; exec {open}>>"$H/file"; wall; exec {open}>&-
  is "open_files: none of the caller's goes in" "0 mine" "$RC $(cat "$H/file")"
  # A second folder.
  program 'mkdir "$1" && echo a > "$1/a" && echo b > "$2/b"'; mkdir "$TMP/second"
  OUT="$("$BASH" "$WALL" --from "$TMP/from" --write "${D%/*}" --write "$TMP/second" -- "$BASH" "$P" "$D" "$TMP/second" 2>"$TMP/err")"; RC=$?; ERR="$(cat "$TMP/err")"
  is "two_places: both are written to" "0 a b" "$RC $(cat "$D/a" "$TMP/second/b" 2>/dev/null | tr '\n' ' ' | sed 's/ $//')"
  if [[ "$SYSTEM" == macos && "$TMP/set" -ef "$(tr '[:lower:]' '[:upper:]' <<< "$TMP/set")" ]]; then
    program 'mkdir "$1" && echo a > "$1/a"'; D="$TMP/SET/${D#"$TMP/set/"}"
    wall; is "spelling: a path in other letters, on a disk that does not mind" "0 a" "$RC $(cat "$D/a" 2>/dev/null)"
    program 'launchctl setenv COPY_WALL_TEST x'
    wall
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
  "$BASH" "$WALL" --from "$2" --write "${B%/*}" -- "$BASH" "$1" "$2" "$B" "${@:3}" >"$TMP/b.out" 2>&1; RC=$?; OUT="$(cat "$TMP/b.out")" ERR=""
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
    OUT="$(p_timeout 60 "$BASH" "$WALL" --from "$2" --write "${B%/*}" -- "$BASH" "$TMP/old/copy-make.sh" "$2" "$B" 2>&1)"; RC=$?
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
    B="$TMP/set/stop/$i/copy"; mkdir -m 700 "${B%/*}"; sig=TERM; (( i % 2 == 0 )) || sig=HUP
    "$BASH" "$WALL" --from "$O/busy" --write "${B%/*}" -- "$BASH" "$MAKE" "$O/busy" "$B" >"$TMP/out" 2>&1 & WALLED=$!
    sleep "$(awk -v i="$i" 'BEGIN { print i * 0.08 }')"
    kill -"$sig" "$WALLED" 2>/dev/null; wait "$WALLED"; rc=$?
    ended+=" $rc"
    if (( rc == 0 )); then whole=$(( whole + 1 )); [[ -f "$B/.git/HEAD" ]] || bad+="; $i: status 0 and no copy"
    elif [[ "$rc" != 143 && "$rc" != 129 || -e "$B" ]]; then bad+="; $i: $sig: status $rc, left: $(ls -d "$B" 2>/dev/null) $(tr '\n' ' ' < "$TMP/out")"; fi
    [[ -z "$(ls -A "$TMPDIR")" ]] || { bad+="; $i: $sig: left: $(ls -A "$TMPDIR"/*)"; rm -rf "${TMPDIR:?}"/copy-*; }
    chmod -R u+rwX "${B%/*}" 2>/dev/null; rm -rf "${B%/*}"
  done
  is "any_moment: a copy that is stopped leaves nothing, and one that says 0 stands" "" "$bad"
  (( whole < ${WALL_STOPS:-24} )) && pass "any_moment: (statuses:$ended)" || fail "any_moment: no signal came in time, so this says nothing:$ended"
  if [[ "$SYSTEM" == linux ]]; then is "any_moment: no container is left" "" "$(docker ps --all --quiet --filter name=ai-containers-copying- --filter status=created --filter status=exited)"; fi
fi

printf '%s failure(s)\n' "$fails"
# Last of all, so that nobody takes it for a run that asked everything.
if [[ -z "$REAL" ]]; then
  printf 'SKIP: %s checks that need the real wall were not made: no docker with the image ai-containers-seed here\n' \
    "$(awk '/^if \[\[ -n "\$REAL" \]\]; then$/ { on = 1 } on && /^ *(is|has|tries|same|faulty|goes|wall;|wall [^;]*;) / { n++ } /^fi$/ { on = 0 } END { print n + 0 }' "${BASH_SOURCE[0]}")"
fi
(( fails == 0 ))
