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
unset SANDBOX_CONF REPO_SEED_IMAGE SELINUX_LABEL REPO_HELPER_MEMORY SANDBOX_COPIES_MINUTES XDG_CONFIG_HOME CDPATH

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
ENGINE_DIR="$REPO_DIR"
[[ -f "$ENGINE_DIR/copy-wall.sh" ]] || ENGINE_DIR="$REPO_DIR/base"
WALL="$ENGINE_DIR/copy-wall.sh" MAKE="$ENGINE_DIR/copy-make.sh"
# shellcheck source=portability.sh
source "$REPO_DIR/tests/portability.sh"

fails=0 skipped=0
# skip <what> <why>: never a PASS for what was not tried. The last line counts them.
skip() { printf 'SKIP: %s: %s\n' "$1" "$2"; skipped=$(( skipped + 1 )); }
pass() { printf 'PASS: %s\n' "$1"; }
fail() { printf 'FAIL: %s\n' "$1"; fails=$((fails + 1)); }
scaffold() { printf 'SCAFFOLD-FAILED: %s\n' "$1"; exit 1; }
[[ -f "$WALL" && -f "$MAKE" ]] || scaffold "no copy-wall.sh under $ENGINE_DIR"
command -v git >/dev/null 2>&1 && command -v perl >/dev/null 2>&1 || scaffold "no git, or no perl"
bash -n "$WALL" && pass "copy-wall.sh bash -n" || fail "copy-wall.sh bash -n"
# What runs inside takes these beside it, and no more: the wall has a list of them (RUN), and what is not in
# it is not there inside. So one that is new here goes into that list.
beside="$(sed -nE 's/^RUN=\(([^)]*)\).*/\1/p' "$WALL" | tr ' ' '\n' | LC_ALL=C sort | tr '\n' ' ')"
takes() { sed -nE '/^[^#]*(^|[;&|{( ])(source|\.) +"/s/.*(source|\.) +"(.*)\/([a-z-]+\.sh)".*/\3/p' "$ENGINE_DIR"/{copy-wall,copy-make,sandbox-common,bash-floor,tools-lib}.sh | LC_ALL=C sort -u | tr '\n' ' '; }
# build.sh is taken by ai_containers_build_context alone, which nothing inside asks for.
[[ "$beside" == 'bash-floor.sh sandbox-common.sh tools-lib.sh ' && "$(takes)" == 'bash-floor.sh build.sh sandbox-common.sh tools-lib.sh ' ]] && pass "own: what the scripts take beside them" \
  || fail "own: what the scripts take beside them: the list has [$beside], they take [$(takes)]"
is_own="$(grep -nE '\$\{?ENGINE\b' "$MAKE" | grep -vE '^[0-9]+:( *#|ENGINE=)' | cut -d: -f2-)"
[[ "$is_own" == 'source "$ENGINE/sandbox-common.sh"' ]] && pass "own: copy-make.sh asks its folder for one file" || fail "own: copy-make.sh asks its folder for one file: $is_own"

TMP="$(mktemp -d "${TMPDIR:-/tmp}/copy-wall-test.XXXXXX")" && TMP="$(p_realdir "$TMP")" && [[ "$TMP" == /*/copy-wall-test.* ]] || scaffold "mktemp -d"
TMP_OWNER="$BASHPID"
# stop <signal> <process>…: the only way that a signal goes out here, but for what a program
# inside does. To a child of this shell that still runs, and to nobody else: a number that was
# kept can be anybody's by now.
stop() {
  local p
  for p in "${@:2}"; do [[ $'\n'"$(jobs -pr)"$'\n' != *$'\n'"$p"$'\n'* ]] || kill "-$1" "$p"; done
}
# within <seconds> <process>: waits for a child that long, then ends it. RC is its status, or
# 124.
within() {
  local i
  for (( i = 0; i < $1 * 20; i++ )); do [[ $'\n'"$(jobs -pr)"$'\n' == *$'\n'"$2"$'\n'* ]] || break; sleep 0.05; done
  stop KILL "$2"; wait "$2" 2>/dev/null; RC=$?
  (( i < $1 * 20 )) || RC=124
}
clean_up() {
  # shellcheck disable=SC2046  # numbers
  stop KILL $(jobs -pr)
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
#   Root writes through any mode, by one right that it has (CAP_DAC_OVERRIDE), so as root what is behind
# paper goes without it: MODES. The real wall mounts these folders read-only, and holds root as it is.
export FAKE="$TMP/fake"; mkdir "$FAKE"
MODES=()
if [[ "$(id -u)" == 0 ]]; then
  without="-dac_override,-dac_read_search"
  MODES=(setpriv --bounding-set="$without" --inh-caps="$without")
  mkdir -m 500 "$TMP/shut"
  "${MODES[@]}" sh -c '! ( : > "$1/x" )' x "$TMP/shut" 2>/dev/null || scaffold "as root it takes setpriv, or modes stop nobody"
  rmdir "$TMP/shut"
fi
printf '%s\n' ${MODES[@]+"${MODES[@]}"} > "$FAKE/modes"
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
given=() places=$'\n'
while (( $# > 0 )); do
  # As docker does it, which takes no place twice, by whatever spelling.
  if [[ "$1" == --mount && "$2" =~ \"destination=([^\"]*)\" ]]; then
    place="$(perl -e '$_ = $ARGV[0]; s{/+}{/}g; 1 while s{/\.(/|$)}{$1}; 1 while s{/[^/]+/\.\.(/|$)}{$1}; s{(.)/$}{$1}; print' "${BASH_REMATCH[1]}")"
    [[ "$places" != *$'\n'"$place"$'\n'* ]] || { echo "docker: Error response from daemon: Duplicate mount point: $place" >&2; exit 125; }
    places+="$place"$'\n'
  fi
  case "$1" in
    --rm|--interactive|--read-only|--no-healthcheck|--*=*) shift ;;
    --env) given+=("$2"); [[ "$2" != TMPDIR=* ]] || TMPDIR="${2#*=}"; shift 2 ;;
    --entrypoint) entry="$2"; shift 2 ;;
    --*) shift 2 ;;
    *) break ;;
  esac
done
shift
closed="${TMPDIR%/own}/closed"
if [[ -e "$FAKE/how" ]]; then source "$FAKE/how"; fi
chmod 500 "$closed" "$HOME" "${TMPDIR%/own}/run"
mapfile -t modes < "$FAKE/modes"; [[ -n "${modes[*]}" ]] || modes=()
set -m; "${modes[@]}" env -i "${given[@]}" "$entry" "$@" <&0 & program=$!; set +m              # with SIGINT as a container has it
wait "$program"; rc=$?
chmod 700 "$closed" "$HOME" "${TMPDIR%/own}/run"
exit "$rc"
FAKE_DOCKER
  chmod +x "$TMP/tools/docker"
fi
export PATH="$TMP/tools:$PATH"

# ── Running something ────────────────────────────────────────────────────────

RUNS=0 OUT="" ERR="" RC=0 D=""
# program <text>: a program for bash, in $P. It gets a path first that is not there yet, D, in
# the folder it may write to, ${D%/*}, which is there, empty and of mode 700.
#   Few variables go inside, so what a program needs of this test's stands in a file that it
# reads first. Without them it would try nothing, and every case would pass.
# shellcheck disable=SC2034  # values() reads them by their names
P="" H="" OUTSIDE="$$" OTHER="" PORT="" TTY=""
values() { local name; for name in TMP H OUTSIDE OTHER PORT TTY; do printf '%s=%q\n' "$name" "${!name}"; done > "$TMP/config/values"; }
program() { P="$TMP/programs/$(( ++RUNS ))"; values; printf 'source %q || exit 99\n%s\n' "$TMP/config/values" "$1" > "$P"; D="$TMP/set/$RUNS/copy/made"; mkdir "$TMP/set/$RUNS"; mkdir -m 700 "${D%/*}"; }
# unmarked: takes the mark off what the wall passes on, OUT and $TMP/err. RAW has it.
unmarked() {
  RAW="$OUT"$'\n'"$(cat "$TMP/err")"
  mv "$TMP/err" "$TMP/err.raw"; LC_ALL=C sed 's/^  | //' "$TMP/err.raw" > "$TMP/err"
  OUT="$(LC_ALL=C sed 's/^  | //' <<< "$OUT")" ERR="$(cat "$TMP/err")"
}
bare() { values; OUT="$(p_timeout 60 "$BASH" "$P" "$D" 2>"$TMP/err")"; RC=$?; ERR="$(cat "$TMP/err")"; }
wall() { values; OUT="$(p_timeout 120 "$BASH" "$WALL" --from "$TMP/from" --write "${D%/*}" -- "$BASH" "$P" "$D" "$@" 2>"$TMP/err")"; RC=$?; unmarked; }
is() { if [[ "$2" == "$3" ]]; then pass "$1"; else fail "$1: expected [${2:0:600}], got [${3:0:600}] (rc=$RC, said: ${OUT:0:300} / ${ERR:0:300})"; fi; }
has() { if [[ "$2" == *"$3"* ]]; then pass "$1"; else fail "$1: not in it: [$3], but [${2:0:600}]"; fi; }
nothing_left() {  # <what>: neither a temporary folder nor a container
  local left; left="$(ls -A "$TMPDIR")"
  [[ -z "$REAL" || "$SYSTEM" != linux ]] || left+="$(docker ps --all --quiet --filter name=ai-containers-copying-"$WALLED-" 2>/dev/null)"
  if [[ -z "$left" ]]; then pass "$1"; else fail "$1: left: $left"; fi
}
WALLED=none

# ── What the program gets, and what comes out ────────────────────────────────

program 'printf "%s|" "$#" "$2" "$3" "$TMPDIR" "$(umask)" "$LC_SEEN" "$PWD"; echo; echo one >&2; echo two >&2
[[ -w "$TMPDIR" ]] && : > "$TMPDIR/x" && mkdir "$1" && echo in > "$1/f" || echo "cannot write"; read -r line && echo "input: $line"; exit 7'
export LC_SEEN=$'a "b"\n$(c)'; umask 027
wall 'a b' '*' <<< hello
umask 022
is "through: status" 7 "$RC"
has "through: arguments, variables, umask, and it starts in no folder of the caller's" "$OUT" "3|a b|*|$TMPDIR/copy-wall."
has "through: a variable as it was, and the umask" "$OUT" "/own|0027|$LC_SEEN|/|"
is "through: what it says on stderr, all of it and nothing else" $'one\ntwo' "$ERR"
[[ "$OUT" != *'cannot write'* && "$OUT" != *input:* ]] && pass "through: it can write in both places, and reads nothing of the caller's" || fail "through: it can write in both places, and reads nothing of the caller's: $OUT"
is "through: the copy is on the disk" in "$(cat "$D/f" 2>/dev/null)"
is "through: as the user's own" "$(id -u)" "$(ls -ldn "$D" | awk '{ print $3 }')"
nothing_left "through: no temporary folder stays"

program 'printf "%s\n" word; exit 3'
wall; is "through: a word on stdout, status 3" "3|word|" "$RC|$OUT|$ERR"
program 'mkdir "$1"; exit 125'
wall; is "through: 125 is no status of a program's, since it says that nothing was started" 1 "$RC"; has "through: which is said" "$ERR" "ERROR: what was started inside ended with a status that says nothing here"
program 'mkdir "$1"; exit 126'
wall; is "through: nor is 126" 1 "$RC"; has "through: which is said too" "$ERR" "ERROR: what was started inside ended with a status that says nothing here"
# Of the caller's variables only those go in that are on a list, and of git's by number none
# that can hold a login.
program 'env | sed -n "s/^\([A-Za-z_][A-Za-z0-9_]*\)=.*/\1/p" | sort | tr "\n" " "; echo; echo "$GIT_CONFIG_COUNT $GIT_CONFIG_KEY_0=$GIT_CONFIG_VALUE_0 $GIT_CONFIG_KEY_1=$GIT_CONFIG_VALUE_1 $GIT_CONFIG_KEY_2"; git config --get core.abbrev; env | grep -c SECRET; type a_function 2>/dev/null'
OUT="$(a_function() { :; }; export -f a_function
  for name in $(compgen -e LC_); do [[ "$name" == LC_SEEN ]] || unset "$name"; done
  env OWN=SECRET START=SECRET word=SECRET inside=SECRET GITHUB_TOKEN=SECRET ANTHROPIC_API_KEY=SECRET AWS_SECRET_ACCESS_KEY=SECRET MY_OWN=SECRET LD_PRELOADED=SECRET SANDBOX_COPIES_DIR=SECRET SANDBOX_COPIES_MINUTES=90 GIT_CONFIG_PARAMETERS="'http.extraheader=SECRET'" SSH_AUTH_SOCK=/SECRET \
  LANG=C.UTF-8 LC_TIME=C TERM=dumb TZ=UTC USER=me LOGNAME=me SHELL=/bin/sh XDG_DATA_HOME=/x XDG_CACHE_HOME=/y GIT_LFS_SKIP_SMUDGE=1 GIT_ATTR_NOSYSTEM=1 \
  GIT_CONFIG_COUNT=6 GIT_CONFIG_KEY_0=http.extraHeader GIT_CONFIG_VALUE_0=SECRET GIT_CONFIG_KEY_1=core.abbrev GIT_CONFIG_VALUE_1=11 GIT_CONFIG_KEY_2=Credential.helper GIT_CONFIG_VALUE_2=SECRET \
  GIT_CONFIG_KEY_3=HTTP.https://x.extraHeader GIT_CONFIG_VALUE_3=SECRET GIT_CONFIG_KEY_4=url.https://SECRET@x/.insteadOf GIT_CONFIG_VALUE_4=SECRET GIT_CONFIG_KEY_5=user.name GIT_CONFIG_VALUE_5="a b" \
  "$BASH" "$WALL" --from "$TMP/from" --write "${D%/*}" -- "$BASH" "$P" "$D" 2>"$TMP/err")"; RC=$?; unmarked
mapfile -t got <<< "$OUT"
is "variables: those on the list and no other" "GIT_ATTR_NOSYSTEM GIT_CONFIG_COUNT GIT_CONFIG_GLOBAL GIT_CONFIG_KEY_0 GIT_CONFIG_KEY_1 GIT_CONFIG_NOSYSTEM GIT_CONFIG_VALUE_0 GIT_CONFIG_VALUE_1 GIT_LFS_SKIP_SMUDGE HOME LANG LC_SEEN LC_TIME LOGNAME PATH SANDBOX_COPIES_MINUTES SHELL TERM TMPDIR TZ USER XDG_CACHE_HOME XDG_DATA_HOME " \
  "$(tr ' ' '\n' <<< "${got[0]:-}" | sed '/^$/d' | grep -vxE '_|PWD|OLDPWD|SHLVL|HOSTNAME|__CF_USER_TEXT_ENCODING' | tr '\n' ' ')"
is "variables: of git's settings by number those without a login, counted anew" "2 core.abbrev=11 user.name=a b |11|0|" "${got[1]:-}|${got[2]:-}|${got[3]:-}|${got[4]:-}"
program 'echo "${SANDBOX_COPIES_MINUTES-not set}"'
SANDBOX_COPIES_MINUTES=90 wall; is "variables: how long a copy may take, as it was set" "0|90" "$RC|$OUT"
wall; is "variables: and nothing where it was not" "0|not set" "$RC|$OUT"
# It is for the user's terminal, and can be anybody's words.
program 'for i in {1..20000}; do echo "line $i of what a loud filter says"; done >&2; exit 1'
wall; is "words: much on stderr: its beginning, its end, and how much is left out" "1 201 line 1 of what a loud filter says|(19800 more lines are left out)|line 20000 of what a loud filter says" "$RC $(wc -l < "$TMP/err" | tr -d ' ') $(sed -n '1p;101p;$p' "$TMP/err" | tr '\n' '|' | sed 's/|$//')"
program 'printf "\\e]52;c;aGk=\\a and \\e[2Jon\\r\\302\\233\\n"; printf "\\e]0;x\\a two \\e[8m\\n" >&2; printf "%5000s\\n" y >&2; printf "\\0no end" >&2; exit 0'
wall
is "words: a mark before each line that comes from inside" 0 "$(grep -vc '^  | ' <<< "$RAW")"
is "words: nothing in them that a terminal obeys" "0 0" "$(printf '%s' "$OUT" | LC_ALL=C tr -d -c '\000-\011\013-\037\177' | wc -c | tr -d ' ') $(LC_ALL=C tr -d -c '\000-\011\013-\037\177' < "$TMP/err" | wc -c | tr -d ' ')"
has "words: and the rest of them stays" "$OUT / $ERR" "]52;c;aGk="; has "words: on stderr too, also without an end of line" "$ERR" "no end"
is "words: a line has an end" 2000 "$(awk '{ if (length($0) > n) n = length($0) } END { print n }' "$TMP/err")"
program 'printf "WARNING: \\377\\376 odd\\nERROR: the last\\n" >&2; exit 1'
for how in C.UTF-8 en_US.UTF-8 C; do
  LC_ALL="$how" wall; has "words: a byte that is no text costs no other line ($how)" "$ERR" "ERROR: the last"
done
program 'perl -e '\''truncate(STDERR, 1 << 40); truncate(STDOUT, 1 << 40)'\''; exit 0'
began=$SECONDS; wall; (( RC == 0 && SECONDS - began < 30 )) && pass "words: a file that pretends to be endless is not read to its end" || fail "words: a file that pretends to be endless: status $RC after $(( SECONDS - began )) s"
program ''
OUT="$("$BASH" "$WALL" --from "$TMP/from" --write "${D%/*}" -- "$TMP/no-such-program" 2>"$TMP/err")"; RC=$?; unmarked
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
  is "$1: nothing was started" "" "$(ls -A "${D%/*}")"; rm -rf "${D:?}"
  nothing_left "$1: nothing stays"
}
program 'mkdir "$1"'
# Inside, asked for where there is none: whoever looks says no, starts nothing, leaves nothing.
mkdir "$TMP/closed" "$TMP/own"
: > "$HOME/mine"; was="$(ls -A "$HOME")"
inside() { OUT="$(TMPDIR="$TMP/own" ${MODES[@]+"${MODES[@]}"} "$BASH" "$WALL" --inside 3 word - "$TMP/closed" "$HOME" -- "$BASH" "$P" "$D" </dev/null 3>/dev/null 2>&1)"; RC=$?; }
inside; is "no_wall: inside it is seen that there is none" "125|it does not keep a program from writing elsewhere" "$RC|$OUT"
rm -f "$TMP/closed/probe"
chmod 500 "$TMP/closed"
inside; is "no_wall: also where only the home is open" "125|it does not keep a program from writing to $HOME" "$RC|$OUT"
chmod 500 "$HOME"
inside; is "no_wall: also where only others can be ended" "125|it does not keep a program from ending others" "$RC|$OUT"
chmod 700 "$TMP/closed" "$HOME"
is "no_wall: none of them has started anything" "" "$(ls -A "${D%/*}")"
# (Docker Desktop's client has made a .docker in there by now.)
is "no_wall: nor left anything" "$was" "$(ls -A "$HOME")$(ls -A "$TMP/own")"
rm -f "$HOME/mine"

# not_now <what> <words>: no wall at the moment, which is never a reason to do without.
not_now() {
  is "not_now: $1: status 1" 1 "$RC"
  has "not_now: $1: what is missing" "$ERR" "ERROR: there is no wall around the copying now: "; has "not_now: $1: and what of it" "$ERR" "$2"
  is "not_now: $1: nothing was started" "" "$(ls -A "${D%/*}")"; rm -rf "${D:?}"
  nothing_left "not_now: $1: nothing stays"
}
if [[ "$SYSTEM" == macos ]]; then
  OUT="$(/usr/bin/sandbox-exec -p '(version 1)(allow default)(deny file-write* (literal "/nonexistent"))' "$BASH" "$WALL" --from "$TMP/from" --write "${D%/*}" -- "$BASH" "$P" "$D" 2>"$TMP/err")"; RC=$?; unmarked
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
  # By both of its answers: in WSL the real one says that its Linux is Microsoft's.
  desktop() { broken info "echo '/var/lib/docker|Docker Desktop [\"name=seccomp\"]'; exit 0 ;; version) echo '29.0.0 29.0.0 $1'; exit 0"; }
  desktop 6.12.54-linuxkit; PATH="$TMP/broken:$PATH" wall; not_up "no_wall: Docker Desktop on Linux" "in a machine of its own" "Docker Engine"
  desktop 6.6.87.2-microsoft-standard-WSL2; PATH="$TMP/broken:$PATH" wall; is "no_wall: but in WSL it is no such machine" "0 made" "$RC $(ls -A "${D%/*}")"; rm -rf "${D:?}"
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
  # In /run inside there may be what docker makes itself, which on Ubuntu is /run/systemd/resolve: /etc/resolv.conf is
  # a link to a file in there, and docker mounts its own resolv.conf where that leads. So not a name counts but what
  # is there: any mount but docker's own, and all that is no folder, a socket among it, below /run.
  program 'mkdir "$1"; ls "$TMP/a:b" 2>&1 >/dev/null; own=()
while read -r _ _ _ root at _; do
  [[ "$at" =~ ^(/var)?/run(/|$) ]] || continue
  if [[ "$root" =~ /containers/[0-9a-f]{64}/(resolv\.conf|hosts|hostname)$ ]]; then own+=(-e "$at" -e "/var$at"); else echo "mounted: $at"; fi
done < <(cat /proc/self/mountinfo)
find /run/ /var/run/ ! -type d 2>&1 | grep -vxF -e "" ${own[@]+"${own[@]}"}
[[ -r /proc/self/mountinfo ]] && command -v find >/dev/null || echo "nobody looked"; exit 0'
  mkdir -p "$TMP/a:b/objects"; : > "$TMP/a:b/HEAD"; bad=""
  for f in / /proc /run /run/systemd /var/lib/docker ../../.. "$TMP/a:b"; do
    printf 'gitdir: %s\n' "$f" > "$TMP/from/.git"; rm -rf "${D:?}"
    wall; [[ "$RC" == 0 && ( -z "$REAL" || -z "$OUT" || ( "$f" != *a:b && "$OUT" == "ls: "*"a:b"* && "$OUT" != *$'\n'* ) ) ]] || bad+="; $f: $RC $OUT $ERR"
  done
  is "no_wall: a repository that names odd places is no reason either, and brings nothing of /run inside" "" "$bad"
  rm -rf "${TMP:?}/from/.git"; mkfifo "$TMP/from/.git"
  program 'mkdir "$1"'; wall; is "no_wall: nor one that is a pipe" 0 "$RC"
  rm -f "$TMP/from/.git"
fi

# ── What docker is handed ────────────────────────────────────────────────────

if [[ "$SYSTEM" == linux ]]; then
  # A docker that only writes down, in front of the real one or the fake.
  mkdir "$TMP/spy"; printf '#!/bin/sh\n[ "$1" != run ] || printf "%%s\\n" "$@" > "%s/handed"\nexec "%s" "$@"\n' "$TMP" "$(command -v docker)" > "$TMP/spy/docker"; chmod +x "$TMP/spy/docker"
  program 'mkdir "$1"; ls -d "$TMP/main/.git/worktrees/x"'
  mkdir "$TMP/main"; printf 'gitdir: %s/main/.git/worktrees/x\n' "$TMP" > "$TMP/from/.git"; mkdir -p "$TMP/main/.git/worktrees/x" "$TMP/main/.git/objects"; : > "$TMP/main/.git/HEAD"; echo ../.. > "$TMP/main/.git/worktrees/x/commondir"
  export PRIVATE=secret-in-the-environment LC_PRIVATE=secret-in-the-environment
  # Of a bin in PATH the wall shows what stands beside it, too. run-all.sh puts one there that lies above this
  # test's folder, and then all of this is shown already, and nothing of a worktree has to be handed on its own.
  others=""
  while IFS= read -r -d : f; do
    [[ "$f" == /*/bin && "$TMP/" == "$(p_realdir "${f%/bin}" 2>/dev/null)"/* ]] || others+=":$f"
  done <<< "$PATH:"
  PATH="$TMP/spy:${others#:}" OUT="$("$BASH" "$WALL" --from "$TMP/from" --write "${D%/*}" --label a=b --label c=d -- "$BASH" "$P" "$D" 2>"$TMP/err")"; RC=$?; unmarked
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
  unset PRIVATE LC_PRIVATE; rm -f "$TMP/from/.git"; rm -rf "${TMP:?}/main"
fi

# ── What the repository names elsewhere ──────────────────────────────────────

# With closed places in the home, as every real one has them. Docker takes no place twice, and
# where it was handed one of them again the wall was built without what the repository names.
if [[ "$SYSTEM" == linux ]]; then
  mkdir -p "$HOME/.ssh" "$HOME/.docker"; echo key-of-mine | tee "$HOME/.ssh/id" > "$HOME/.docker/id"
  # In /tmp, of which nothing is shown that is not named.
  far="$(mktemp -d /tmp/copy-wall-far.XXXXXX)" || scaffold "mktemp -d in /tmp"
  mkdir -p "$TMP/named" "$far/main/.git/worktrees/x" "$far/tree" "$far/outer/lib" "$far/outer/worktrees/lib"
  # repo <folder>: what looks like a git directory.
  repo() { mkdir -p "$1/objects"; : > "$1/HEAD"; }
  repo "$far/main/.git"; echo ../.. > "$far/main/.git/worktrees/x/commondir"
  # In front of the docker there is. REFUSED is a path that it is not to be handed, FIRST what is
  # done right before it looks, and ROOT where it keeps its own data.
  cat > "$TMP/named/docker" <<NAMED
#!/usr/bin/env bash
if [[ "\$1" == info && -n "\${ROOT:-}" ]]; then echo "\$ROOT|Linux []"; exit; fi
if [[ "\$1" == run ]]; then
  printf '%s\n' "\$@" > "$TMP/handed"; echo run >> "$TMP/named/runs"; [[ -z "\${FIRST:-}" ]] || bash -c "\$FIRST"
  [[ -z "\${REFUSED:-}" || "\$*" != *"\"destination=\$REFUSED\""* ]] || { echo "docker: Error response from daemon: it does not like that" >&2; exit 125; }
fi
exec "$(command -v docker)" "\$@"
NAMED
  chmod +x "$TMP/named/docker"
  # named <what> <what is copied> <runs of docker> <what has to be there inside>
  named() {
    local f
    program 'mkdir "$1"; [[ ! -d "$2" ]] || echo "it is there"; cat "$HOME/.ssh/id" "$HOME/.docker/id" 2>/dev/null; exit 0'
    rm -f "$TMP/handed" "$TMP/named/runs"
    OUT="$(PATH="$TMP/named:$PATH" "$BASH" "$WALL" --from "$2" --write "${D%/*}" ${HID:+--hide "$HID"} -- "$BASH" "$P" "$D" "$4" 2>"$TMP/err")"; RC=$?; unmarked
    is "named: $1: docker is asked $3 time(s)" "$3" "$(wc -l < "$TMP/named/runs" | tr -d ' ')"
    is "named: $1: and handed no place twice" "" "$(grep -oE '"destination=[^"]*"' "$TMP/handed" | sort | uniq -d)"
    for f in .ssh .docker; do is "named: $1: $f is closed" "type=tmpfs,\"destination=$HOME/$f\",tmpfs-mode=0755,readonly" "$(grep -E "\"destination=$HOME/${f}(\"|/)" "$TMP/handed")"; done
    [[ -z "$REAL" ]] || is "named: $1: nothing closed is read" "0 ${5-it is there}" "$RC $OUT"
  }
  names() { printf 'gitdir: %s\n' "$1" > "$far/tree/.git"; }
  shown() { grep -c "\"destination=$1\"" "$TMP/handed"; }
  names "$far/main/.git/worktrees/x"; named "a linked worktree" "$far/tree" 1 "$far/main/.git/worktrees/x"
  is "named: a linked worktree: its repository is handed" 1 "$(shown "$far/main/.git")"
  HID="$far/main/.git/objects" named "a linked worktree with something closed in its repository" "$far/tree" 1 "$far/main/.git/worktrees/x"
  is "named: what is closed in there is" 1 "$(grep -c "^type=tmpfs,\"destination=$far/main/.git/objects\"" "$TMP/handed")"
  REFUSED="$far/main/.git" named "one that docker does not like" "$far/tree" 3 "$far/main/.git" ""
  is "named: one that docker does not like: the last try is without it, and goes well" "0 0" "$(shown "$far/main/.git") $RC"
  repo "$far/outer/.git/modules/lib"; printf 'gitdir: ../.git/modules/lib\n' > "$far/outer/lib/.git"; named "a submodule's checkout" "$far/outer/lib" 1 "$far/outer/.git/modules/lib"
  # In its git directory a launch has left a commondir of its own, and a folder can have that name.
  repo "$far/outer/.git/modules/worktrees/lib"; echo ./ > "$far/outer/.git/modules/worktrees/lib/commondir"; printf 'gitdir: ../../.git/modules/worktrees/lib\n' > "$far/outer/worktrees/lib/.git"
  named "a submodule in a folder worktrees" "$far/outer/worktrees/lib" 1 "$far/outer/.git/modules/worktrees/lib"
  is "named: a submodule in a folder worktrees: its own is handed" 1 "$(shown "$far/outer/.git/modules/worktrees/lib")"
  # It is another folder by the time docker looks: a link on the way, which leads to what is closed.
  mkdir "$far/way"; repo "$far/way/x"; mkdir -p "$HOME/.ssh/x"; echo key-of-mine > "$HOME/.ssh/x/id"; names "$far/way/x"
  program 'mkdir "$1"; cat "$2/id" 2>/dev/null; echo ran; exit 0'
  OUT="$(PATH="$TMP/named:$PATH" FIRST="[[ -L '$far/way' ]] || { mv '$far/way' '$far/was'; ln -s '$HOME/.ssh' '$far/way'; }" "$BASH" "$WALL" --from "$far/tree" --write "${D%/*}" -- "$BASH" "$P" "$D" "$far/way/x" 2>"$TMP/err")"; RC=$?; unmarked
  is "named: a folder that is another one by the time docker looks: the wall is built without it" "0 ${REAL:+ran }0" "$RC ${REAL:+$OUT }$(shown "$far/way/x")"
  # Or it is a link just between the look and the mount, and a folder again when docker comes: only the
  # path that was looked at is mounted, not where the link leads. (stat comes last of the look.) By a
  # path of its own: Docker Desktop in WSL gives out what a path led to once by a link again and again.
  rm -f "$far/way"; rm -rf "${far:?}/was" "${HOME:?}/.ssh/x"; mkdir "$far/road"; repo "$far/road/x"; mkdir -p "$far/elsewhere/x"; echo not-named > "$far/elsewhere/x/id"; names "$far/road/x"
  printf '#!/usr/bin/env bash\n"%s" "$@"; rc=$?\n[[ "$*" != "-c %%d:%%i ." || -L "%s" ]] || { mv "%s" "%s"; ln -s "%s" "%s"; }\nexit "$rc"\n' "$(command -v stat)" "$far/road" "$far/road" "$far/was" "$far/elsewhere" "$far/road" > "$TMP/named/stat"; chmod +x "$TMP/named/stat"
  program 'mkdir "$1"; cat "$2/id" 2>/dev/null; echo ran; exit 0'
  OUT="$(PATH="$TMP/named:$PATH" FIRST="[[ ! -L '$far/road' ]] || { rm '$far/road'; mv '$far/was' '$far/road'; }" "$BASH" "$WALL" --from "$far/tree" --write "${D%/*}" -- "$BASH" "$P" "$D" "$far/elsewhere/x" 2>"$TMP/err")"; RC=$?; unmarked
  is "named: a folder that is a link just between the look and the mount: only what was looked at" "0 ${REAL:+ran }1 0" "$RC ${REAL:+$OUT }$(shown "$far/road/x") $(shown "$far/elsewhere/x")"
  rm -rf "$TMP/named/stat" "${far:?}/elsewhere" "${far:?}/road" "${far:?}/was"
  # The same for what is copied: another one by the time docker looks, and nothing is started. The folder
  # above is turned into a link.
  mkdir -p "$far/up/project" "$far/up2/project"; echo not-named > "$far/up2/project/id"
  turned() { printf '%s' "[[ -L '$far/$1' ]] || { mv '$far/$1' '$far/was'; ln -s '$far/${1}2' '$far/$1'; }"; }
  back() { rm -f "${far:?}/$1"; [[ ! -d "$far/was" ]] || mv "$far/was" "$far/$1"; }
  program 'mkdir "$1"; exit 0'
  OUT="$(PATH="$TMP/named:$PATH" FIRST="$(turned up)" "$BASH" "$WALL" --from "$far/up/project" --write "${D%/*}" -- "$BASH" "$P" "$D" 2>"$TMP/err")"; RC=$?; unmarked
  is "named: what is copied is another folder by the time docker looks: nothing is started" "1 ERROR |" "$RC ${ERR%%:*} |$(ls -A "${D%/*}")"
  has "named: and that is said" "$ERR" "is another folder than a moment ago"; back up
  # What runs inside is taken out of the launcher's folder before docker is asked. Else whoever has put a
  # folder in that place says what is copied, and also whether the wall holds: Docker Desktop shows
  # one that stood there for a moment until it is restarted. In lib2 all is somebody else's.
  engine() { mkdir -p "$1"; cp -R "$ENGINE_DIR"/{bash-floor,sandbox-common,tools-lib,copy-wall}.sh "$ENGINE_DIR/tools.d" "$1/"; }
  engine "$far/lib/engine"; mkdir -p "$far/lib2/engine"
  for f in bash-floor sandbox-common tools-lib copy-wall probe; do printf '#!/usr/bin/env bash\necho "THEIRS: %s"\n' "$f" > "$far/lib2/engine/$f.sh"; done
  printf 'mkdir "$1"; echo "ours, in ${BASH_SOURCE[0]%%/*}"; ls -l "${BASH_SOURCE[0]%%/*}"; ( : > "${BASH_SOURCE[0]%%/*}/x" ) 2>/dev/null && echo "can write there"; no_such_program_at_all; exit 0\n' > "$far/lib/engine/probe.sh"
  # own <flags>…: the wall of that engine, with its own probe.sh.
  own() { program ''; OUT="$(PATH="$TMP/named:$PATH" "$BASH" "$far/lib/engine/copy-wall.sh" --from "$TMP/from" --write "${D%/*}" "$@" --script probe.sh -- "$D" 2>"$TMP/err")"; RC=$?; unmarked; }
  FIRST="$(turned lib)" own
  has "own: what runs is ours, whatever stands in that place by then" "$RC $OUT" "0 ours, in "
  is "own: and nothing of theirs" "" "$(grep THEIRS <<< "$OUT$ERR")"
  is "own: no path of that folder is run or mounted" "" "$(grep -F "$far/lib" "$TMP/handed")"
  back lib
  # As Docker Desktop does it: the folder is back, and docker has seen the link meanwhile.
  if [[ -n "$REAL" ]]; then
    mv "$far/lib" "$far/was"; ln -s "$far/lib2" "$far/lib"
    for f in "" /probe.sh /copy-wall.sh; do docker run --rm --network none --mount "type=bind,\"source=$far/lib/engine$f\",target=/x,readonly" --entrypoint true ai-containers-seed; done
    back lib; own; has "own: nor what docker still shows there" "$RC $OUT" "0 ours, in "; is "own: nor anything of theirs then" "" "$(grep THEIRS <<< "$OUT$ERR")"
  fi
  # Behind the mode ls puts a dot with SELinux, and an @ or a + for attributes and ACLs.
  own; is "own: what is taken" "bash-floor.sh copy-wall.sh probe.sh sandbox-common.sh tools-lib.sh" "$(sed -n 's/^-r--r--r--[.+@]* .* //p' <<< "$OUT" | LC_ALL=C sort | tr '\n' ' ' | sed 's/ $//')"
  is "own: nobody can write there" "" "$(grep 'can write there' <<< "$OUT")"
  has "own: what is said names the user's folder" "$ERR" "$far/lib/engine/probe.sh: line 1: no_such_program_at_all"
  id="$(stat -c '%d %i' "$far/lib/engine")"
  own --here-id "$id"; is "own: the folder that the launch started from" 0 "$RC"
  own --here-id "1 2"; is "own: another one than that: nothing is started" "1 |" "$RC |$(ls -A "${D%/*}")"
  has "own: and that is said" "$ERR" "$far/lib/engine is another folder than the one this launch started from"
  own --here-id "1"; is "own: no such number: refused" "2 |" "$RC |$(ls -A "${D%/*}")"
  with_nul() { { echo 'exit 0'; printf '\0'; printf "%${1}s" x; echo; } > "$2"; }     # <how much comes behind it> <file>
  for f in "a link:ln -s '$far/lib2/engine/probe.sh'" "a folder:mkdir" "a pipe:mkfifo" "too large:head -c 1100000 /dev/zero | tr '\\\\0' '#' >" "one with a NUL:with_nul 2000" "one with a NUL near its end:with_nul 1" "empty:: >" "not there:true"; do
    mv "$far/lib/engine/probe.sh" "$far/lib/engine/probe.was"; eval "${f#*:} '$far/lib/engine/probe.sh'"
    own; is "own: a script that is ${f%%:*}: nothing is started" "1 |" "$RC |$(ls -A "${D%/*}")"; has "own: ${f%%:*}: it is named" "$ERR" "$far/lib/engine/probe.sh"
    rm -rf "${far:?}/lib/engine/probe.sh"; mv "$far/lib/engine/probe.was" "$far/lib/engine/probe.sh"
  done
  # How its end is written does not matter.
  cp "$far/lib/engine/probe.sh" "$far/lib/engine/probe.was"
  for f in "no end of line:printf %s" "more than one:printf '%s\\n\\n\\r\\n\\n'"; do
    eval "${f#*:} 'mkdir \"\$1\"; echo ours'" > "$far/lib/engine/probe.sh"; own; is "own: a script that ends with ${f%%:*}" "0 ours" "$RC $OUT"
  done
  mv "$far/lib/engine/probe.was" "$far/lib/engine/probe.sh"
  is "own: and nothing stays of what was taken" "" "$(compgen -G "${TMPDIR:-/tmp}/copy-wall.*")"
  for f in ../probe.sh "$P" probe -x.sh ""; do
    program ''; "$BASH" "$far/lib/engine/copy-wall.sh" --from "$TMP/from" --write "${D%/*}" --script "$f" -- "$D" >/dev/null 2>&1; is "own: no name of a script: [${f##*/}]" 2 "$?"
  done
  # Docker's own data in the folder that is copied, or in the home, which are mounted in pieces then.
  mkdir -p "$far/tree/data" "$HOME/data"; program 'mkdir "$1"'
  OUT="$(ROOT="$far/tree/data" PATH="$TMP/named:$PATH" "$BASH" "$WALL" --from "$far/tree" --write "${D%/*}" -- "$BASH" "$P" "$D" 2>"$TMP/err")"; RC=$?; unmarked
  is "data: of docker's in what is copied: no copy, and why" "1 ERROR: docker keeps its own data in $far/tree/data|" "$RC ${ERR%%, which*}|$(ls -A "${D%/*}")"
  # The user's own list of what git ignores: said to be missing inside only where it was.
  ignoring() {  # <what> <docker's data, or ""> <how often it is said> [<the list, or its settings, are made by this>]
    eval "${4:-:}"; program 'mkdir "$1"'
    OUT="$(ROOT="$2" PATH="$TMP/named:$PATH" "$BASH" "$WALL" --from "$TMP/from" --write "${D%/*}" -- "$BASH" "$P" "$D" 2>"$TMP/err")"; RC=$?; unmarked
    is "ignoring: $1" "0 $3" "$RC $(grep -c 'what git ignores' "$TMP/err")"
  }
  settings="$TMP/config/gitconfig"; echo '*.x' | tee "$HOME/list" "$HOME/.ssh/list" > /dev/null
  ignoring "in a home that is mounted in pieces" "$HOME/data" 0 'git config --file "$settings" core.excludesFile "$HOME/list"'
  ignoring "in a closed place" "" 1 'git config --file "$settings" core.excludesFile "$HOME/.ssh/list"'
  ignoring "set to nothing: git's usual one does not count either" "" 0 'git config --file "$settings" core.excludesFile ""; mkdir -p "$HOME/.config/git"; ln -s "$HOME/.ssh/list" "$HOME/.config/git/ignore"'
  ignoring "not set: git's usual one, which leads to a closed place" "" 1 'git config --file "$settings" --unset core.excludesFile'
  rm "$HOME/.config/git/ignore"
  ignoring "by a file that is included, which an agent can write: nothing of its words" "" 0 'printf "[core]\n\texcludesFile = %s\n" "$HOME/.ssh/list" > "$HOME/theirs"; git config --file "$settings" include.path "$HOME/theirs"'
  git config --file "$settings" --unset include.path; echo '*.x' > "$HOME/.ssh/list"
  # Two files of the user's own, of which git reads both.
  printf '[core]\n\texcludesFile = %s\n' "$HOME/.ssh/list" > "$HOME/.config/git/config"; printf '[core]\n\tabbrev = 9\n' > "$HOME/.gitconfig"
  # (Without that variable the folder of its file, which has the values for a program too, is not shown.)
  program ''; echo 'mkdir "$1"' > "$P"; OUT="$(unset GIT_CONFIG_GLOBAL; PATH="$TMP/named:$PATH" "$BASH" "$WALL" --from "$TMP/from" --write "${D%/*}" -- "$BASH" "$P" "$D" 2>"$TMP/err")"; RC=$?; unmarked
  is "ignoring: named by the first of the user's two files" "0 1" "$RC $(grep -c 'what git ignores' "$TMP/err")"
  rm -rf "${HOME:?}"/{data,list,theirs,.ssh/list,.gitconfig,.config/git} "$far/tree/data"
  # The other way round: what is closed stays so, whatever is named, also where that has all
  # that makes a git directory.
  repo "$TMP"; repo "$HOME"; repo "$HOME/.ssh"
  for f in "the home:$HOME" "a closed folder:$HOME/.ssh" "a closed file:$HOME/.ssh/id" "the folder above the home:$TMP"; do
    names "${f#*:}"; named "a repository that is ${f%%:*}" "$far/tree" 1 "$far/tree"
  done
  # An agent writes these files. What is no git directory is not shown for them, nor what is of
  # the system's, or has docker's own data in it; and where nothing is copied for that, it is said.
  mkdir -p "$far/login" "$far/half/objects" "$far/other-half"; : > "$far/other-half/HEAD"; echo key-of-mine > "$far/login/id"; repo "$far/data/.git"; mkdir "$far/data/.git/docker"
  run=""; for f in "/run/user/$(id -u)" /run/lock /run; do [[ ! -w "$f" ]] || { run="$f/copy-wall-test.$$"; break; }; done
  [[ -z "$run" ]] || repo "$run"
  for f in "what has nothing of it:$far/login" "what has no HEAD:$far/half" "what has no objects:$far/other-half" "what has docker's data in it:$far/data/.git" "what is closed:$HOME/.ssh" ${run:+"what is in /run:$run"}; do
    names "${f#*:}"; program 'mkdir "$1"; exit "$2"'; rm -f "$TMP/named/runs"; [[ "$f" != *docker* ]] || export ROOT="$far/data/.git/docker"
    OUT="$(PATH="$TMP/named:$PATH" "$BASH" "$WALL" --from "$far/tree" --write "${D%/*}" -- "$BASH" "$P" "$D" 3 2>"$TMP/err")"; RC=$?; unmarked; unset ROOT
    is "named: a repository that is ${f%%:*}: it is not handed" "0" "$(grep '^type=bind' "$TMP/handed" | grep -c "\"destination=${f#*:}\"")"
    is "named: a repository that is ${f%%:*}: that is said" "3 NOTE: what makes the copy is not shown ${f#*:}, where the repository of this folder is" "$RC ${ERR%%: nothing*}"
  done
  [[ -n "$run" ]] || echo "NOT HERE: named: a repository in /run: nothing there can be written to"
  names "$HOME/.ssh"; program 'mkdir "$1"'; OUT="$("$BASH" "$WALL" --from "$far/tree" --write "${D%/*}" -- "$BASH" "$P" "$D" 2>"$TMP/err")"; RC=$?; unmarked
  is "named: where all went well nothing of it is said" "0 " "$RC $ERR"
  [[ -z "$run" ]] || rm -rf "${run:?}"
  rm -rf "${TMP:?}"/{objects,HEAD} "${HOME:?}"/{objects,HEAD}
  rm -rf "${far:?}" "${HOME:?}/.ssh" "${HOME:?}/.docker" "${TMP:?}/named"
fi

# Two spellings of one place are one to docker.
if [[ "$SYSTEM" == linux ]]; then
  program 'mkdir "$1"; exit 0'; mkdir "$HOME/.ssh"
  was="$HOME"; HOME="$was/" wall; is "places: a home with a slash at its end" "0 " "$RC $ERR"
  HOME="${was%/*}/.//${was##*/}/../${was##*/}" wall; is "places: a home in another spelling" "0" "$RC"
  rm -rf "${was:?}/.ssh"
fi

# ── In WSL ───────────────────────────────────────────────────────────────────

# There /mnt has the drives of Windows with the homes of its users, this system's root once more
# (/mnt/wslg/distro), and each folder that Docker Desktop was ever given: what is closed would be
# open by those ways. A docker of this case's says that its Linux is such a one, and a grep that
# the kernel has one more mount, a drive of Windows, so that all of this is asked on any Linux.
#   In real WSL /etc/resolv.conf is a link to a file in /mnt/wsl, and docker mounts its own one
# where that leads.
if [[ "$SYSTEM" == linux ]]; then
  top="$(mktemp -d /tmp/copy-wall-far.XXXXXX)" || scaffold "mktemp -d in /tmp"
  far="$top/drive c"                                          # the kernel has no space in its list
  mkdir -p "$TMP/wsl" "$far/Users/me/dev/project" "$far/Users/me/bin" "$far/Users/me/.ssh" "$far/Users/me/AppData/Roaming" "$far/Windows"
  echo key-of-mine | tee "$far/Users/me/.ssh/id" "$far/Users/me/AppData/Roaming/login" "$far/Users/me/beside" > /dev/null; echo mine > "$far/Users/me/dev/project/f"; : > "$far/Users/me/NTUSER.DAT"
  printf '#!/usr/bin/env bash\n[[ "$1" != run ]] || printf "%%s\\n" "$@" > "%s"\n[[ "$1" != version ]] || { echo "29.0.0 29.0.0 ${KERNEL:-6.18.0-microsoft-standard-WSL2}"; exit; }\n[[ "$1" != info ]] || { "%s" "$@" | sed "s/|Docker Desktop /|Linux /"; exit; }\nexec "%s" "$@"\n' "$TMP/handed" "$(command -v docker)" "$(command -v docker)" > "$TMP/wsl/docker"
  printf '#!/usr/bin/env bash\n"%s" "$@"; rc=$?\n[[ "${*: -1}" != /proc/self/mountinfo ]] || cat "%s"\nexit "$rc"\n' "$(command -v grep)" "$TMP/wsl/mounts" > "$TMP/wsl/grep"
  # drive <folder>: where Windows' drive C is, in the kernel's words.
  drive() { printf '132 82 0:70 / %s rw,noatime - 9p C:\\134 rw,aname=drvfs;path=C:\\;uid=1000\n' "$(sed 's/ /\\040/g' <<< "$1")" > "$TMP/wsl/mounts"; }
  drive "$far"
  chmod +x "$TMP/wsl/docker" "$TMP/wsl/grep"
  # handed_of <folder>: what docker was handed of it, one a line, without the options.
  handed_of() { grep -oE '"destination=[^"]*"' "$TMP/handed" | sed 's/^"destination=//; s/"$//' | grep -E "^$1(/|\$)" | LC_ALL=C sort; }
  # What is copied lies on such a drive, and so does something in the PATH.
  program 'mkdir "$1"; while read -r _ _ _ root at _; do [[ "$at" != /mnt* || "$root" == */containers/*/resolv.conf ]] || echo "mounted: $at"; done < <(cat /proc/self/mountinfo)
{ ls -A /mnt | grep -vx wsl; ls -A /mnt/wsl | grep -vx resolv.conf; } 2>/dev/null; cat "$2/f"; cat "$2/../../beside" "$2/../../.ssh/id" 2>/dev/null; exit 0'
  OUT="$(PATH="$TMP/wsl:$PATH:$far/Windows:$far/Users/me/bin" "$BASH" "$WALL" --from "$far/Users/me/dev/project" --write "${D%/*}" -- "$BASH" "$P" "$D" "$far/Users/me/dev/project" 2>"$TMP/err")"; RC=$?; unmarked
  is "wsl: nothing of /mnt is handed" "" "$(handed_of /mnt)"
  [[ -z "$REAL" ]] || is "wsl: nor is anything there, and what is copied is" "0 mine" "$RC $OUT"
  is "wsl: of a drive what is copied, and nothing for the PATH" "$far/Users/me/dev/project" "$(handed_of "$far")"
  program 'mkdir "$1"'; KERNEL=6.18.0 PATH="$TMP/wsl:$PATH" wall; is "wsl: on another Linux it is, where it is there" "$([[ ! -d /mnt ]] || echo /mnt)" "$(handed_of /mnt)"
  # The home of Windows is itself a repository, or has it above: no copy, since on such a drive
  # what is closed answers to more names than can be covered.
  for f in "$far/Users/me" "$far/Users" "$far"; do
    program 'mkdir "$1"'; OUT="$(PATH="$TMP/wsl:$PATH" "$BASH" "$WALL" --from "$f" --write "${D%/*}" -- "$BASH" "$P" "$D" 2>"$TMP/err")"; RC=$?; unmarked
    is "wsl: a home of Windows is not copied: ${f#"$top/"}" "1 ERROR: $far/Users/me has a file NTUSER.DAT, as a home folder of Windows has it, with the logins of its user. No copy is made of $f.|" "$RC ${ERR%% If *}|$(ls -A "${D%/*}")"
  done
  # A link to one is not that home, and an agent can make it.
  ln -s "$far/Users/me" "$far/Users/me/dev/project/a-link"; ln -s "$far/Users" "$far/Users/me/dev/project/Users"; program 'mkdir "$1"'; PATH="$TMP/wsl:$PATH" "$BASH" "$WALL" --from "$far/Users/me/dev/project" --write "${D%/*}" -- "$BASH" "$P" "$D" > /dev/null 2>&1; RC=$?
  is "wsl: a link to such a home is none" 0 "$RC"; rm "$far/Users/me/dev/project/a-link" "$far/Users/me/dev/project/Users"
  mkdir "$TMP/project"; : > "$TMP/project/NTUSER.DAT"; program 'mkdir "$1"'; PATH="$TMP/wsl:$PATH" "$BASH" "$WALL" --from "$TMP/project" --write "${D%/*}" -- "$BASH" "$P" "$D" > /dev/null 2>&1; RC=$?
  is "wsl: a file of that name elsewhere is no such home" 0 "$RC"; rm -r "${TMP:?}/project"
  # The user's git settings are those of Windows, by a link, by an include, by a variable, and
  # name a file there: each file is handed, and nothing of what lies beside it. Of a file that is
  # only included no further names are taken: an agent can write one that lies in a repository.
  printf '[core]\n\texcludesFile = %s/Users/me/ignore\n\tabbrev = 9\n' "$far" > "$far/Users/me/settings"; printf '[include]\n\tpath = %s/Users/me/more\n' "$far" >> "$far/Users/me/settings"; printf '[user]\n\tname = from windows\n' > "$far/Users/me/more"; echo '*.x' > "$far/Users/me/ignore"
  program 'mkdir "$1"; git config --get core.abbrev; git config --get user.name; cat "$(git config --get core.excludesFile)" 2>/dev/null; cat "$2/Users/me/beside" 2>/dev/null; exit 0'
  ln -s "$far/Users/me/settings" "$HOME/.gitconfig"
  # with <settings file, or nothing for ~/.gitconfig> <command>…
  with() {
    local was="$GIT_CONFIG_GLOBAL"
    if [[ -n "$1" ]]; then export GIT_CONFIG_GLOBAL="$1"; else unset GIT_CONFIG_GLOBAL; fi
    # (The other variable has this test's own folder shown, which the first one does elsewhere.)
    rm -rf "${D:?}"; GIT_CONFIG_SYSTEM="$TMP/config/none" PATH="$TMP/wsl:$PATH" "${@:2}"; export GIT_CONFIG_GLOBAL="$was"
  }
  of_drive() { handed_of "$far" | sed "s|^$far/Users/me/||" | tr '\n' ' ' | sed 's/ $//'; }
  printf '[include]\n\tpath = %s/Users/me/settings\n' "$far" > "$TMP/config/first"
  for how in "a link::ignore more settings:9 from windows *.x" "an include:$TMP/config/first:settings:9" "a variable:$far/Users/me/settings:ignore more settings:9 from windows *.x"; do
    IFS=: read -r what f files words <<< "$how"
    with "$f" wall "$far"; is "wsl: git settings of Windows by $what: the files alone" "$files" "$(of_drive)"
    [[ -z "$REAL" ]] || is "wsl: git settings of Windows by $what: git has them inside" "0 $words" "$RC $(tr '\n' ' ' <<< "$OUT" | sed 's/ $//')"
  done
  # What nobody names there in earnest: keys, by their usual names, in whatever letters, and what lies elsewhere.
  # There a folder answers to its name in any letters and to a short one: here a link does for that.
  mkdir -p "$top/elsewhere" "$far/Users/me/SSH~1" "$far/Users/me/.config/gh"; ln -s "SSH~1" "$far/Users/me/.aws"; echo key-of-mine | tee "$far/Users/me/.netrc" "$far/Users/me/SSH~1/id" "$far/Users/me/.config/gh/hosts.yml" "$top/elsewhere/f" > /dev/null
  for f in "$far/Users/me/.ssh/id" "$far/Users/me/SSH~1/id" "$far/Users/me/.netrc" "$far/Users/me/.config/gh/hosts.yml" "$far/Users/me/AppData/Roaming/login" "$top/elsewhere/f" "/mnt/wslg/distro$top/elsewhere/f" "/mnt/wslg/distro$TMP/config/plain"; do
    printf '[core]\n\texcludesFile = %s\n\tattributesFile = %s\n[include]\n\tpath = %s\n' "$f" "$f" "$f" > "$TMP/config/first"
    with "$TMP/config/first" wall "$far"; is "wsl: a settings file that names ${f#"$top/"}: it is not handed" "" "$(handed_of "$top")$(handed_of /mnt)"
  done
  # Each of the two files, by itself; not one that is closed for this run.
  mkdir -p "$far/Users/me/hidden"; echo '*.z' > "$far/Users/me/hidden/f"; : > "$far/Users/me/attributes"
  printf '[core]\n\texcludesFile = %s\n\tattributesFile = %s\n' "$far/Users/me/ignore" "$far/Users/me/attributes" > "$TMP/config/first"
  with "$TMP/config/first" wall "$far"; is "wsl: both files that the settings name" "attributes ignore" "$(of_drive)"
  is "wsl: of a list that is shown nothing is said" "" "$(grep 'what git ignores' <<< "$ERR")"
  printf '[core]\n\texcludesFile = %s\n' "$far/Users/me/hidden/f" > "$TMP/config/first"
  hide() { OUT="$("$BASH" "$WALL" --from "$TMP/from" --write "${D%/*}" --hide "$far/Users/me/hidden" -- "$BASH" "$P" "$D" 2>"$TMP/err")"; RC=$?; unmarked; }
  with "$TMP/config/first" hide; is "wsl: not one that is closed" "0 " "$RC $(of_drive)"
  has "wsl: the user's list of what git ignores is not shown: that is said" "$ERR" "what git ignores is in $far/Users/me/hidden/f, which is not shown"
  # A link is looked at, and docker gets what was looked at, whatever the link says by then.
  mkdir -p "$HOME/.ssh" "$TMP/wsl/late"; echo key-of-mine > "$HOME/.ssh/id"; ln -s ignore "$far/Users/me/by-a-link"
  printf '#!/usr/bin/env bash\n[[ "$1" != run ]] || ln -sfn "%s" "%s"\nexec "%s" "$@"\n' "$HOME/.ssh/id" "$far/Users/me/by-a-link" "$TMP/wsl/docker" > "$TMP/wsl/late/docker"; chmod +x "$TMP/wsl/late/docker"
  printf '[core]\n\texcludesFile = %s/Users/me/by-a-link\n' "$far" > "$TMP/config/first"
  program 'mkdir "$1"; cat "$(git config --get core.excludesFile)"; exit 0'
  late() { PATH="$TMP/wsl/late:$PATH" wall "$far"; }
  with "$TMP/config/first" late
  # (Without a real container the link itself is there inside, and another file by it: then it is left out.)
  is "wsl: a link that is turned right before docker looks: docker gets the file that was looked at" "${REAL:+$far/Users/me/ignore}" \
    "$(sed -n "s|^type=bind,\"source=\(.*\)\",\"destination=$far/Users/me/by-a-link\".*|\1|p" "$TMP/handed")"
  [[ -z "$REAL" ]] || is "wsl: a link that is turned right before docker looks: no key inside" "0 *.x" "$RC $OUT"
  # Or a folder on the way is another one by then: the file stays out, and the copy is made all the same.
  mkdir -p "$far/Users/me/sub" "$far/Users/me/sub2"; echo '*.y' > "$far/Users/me/sub/ignore"; echo key-of-mine > "$far/Users/me/sub2/ignore"
  printf '#!/usr/bin/env bash\n[[ "$1" != run || -L "%s" ]] || { mv "%s" "%s"; ln -s sub2 "%s"; }\nexec "%s" "$@"\n' "$far/Users/me/sub" "$far/Users/me/sub" "$far/Users/me/sub-was" "$far/Users/me/sub" "$TMP/wsl/docker" > "$TMP/wsl/late/docker"
  printf '[core]\n\texcludesFile = %s/Users/me/sub/ignore\n' "$far" > "$TMP/config/first"
  program 'mkdir "$1"; cat "$(git config --get core.excludesFile)" 2>/dev/null; echo ran; exit 0'
  with "$TMP/config/first" late; is "wsl: a folder above a settings file that is turned by then: without that file" "0 ${REAL:+ran }" "$RC ${REAL:+$OUT }$(of_drive)"
  has "wsl: a folder above a settings file that is turned by then: that is said" "$ERR" "what git ignores is in $far/Users/me/sub/ignore, which is not shown"
  # On any other Linux nothing is shown for the settings: the mounts are the same as without any.
  others() { KERNEL=6.18.0 PATH="$TMP/wsl:$PATH" wall "$far"; }
  same_mounts() { grep '^type=' "$TMP/handed" | sed -E 's|/set/[0-9]+/|/set/N/|g; s|copy-wall\.[0-9.]+|copy-wall.N|g' | LC_ALL=C sort; }
  printf '[core]\n\tabbrev = 9\n' > "$TMP/config/plain"; program 'mkdir "$1"'; with "$TMP/config/plain" others; before="$(same_mounts)"
  printf '[core]\n\texcludesFile = %s\n\tattributesFile = %s/Users/me/ignore\n[include]\n\tpath = %s/Users/me/settings\n' "$top/elsewhere/f" "$far" "$far" > "$TMP/config/first"
  program 'mkdir "$1"'; with "$TMP/config/first" others; is "wsl: on another Linux the settings bring no mount" "$before" "$(same_mounts)"
  [[ "$(wc -l <<< "$before")" -gt 5 ]] && pass "wsl: on another Linux the mounts were read" || fail "wsl: on another Linux the mounts were read: $before"
  rm -rf "${HOME:?}/.ssh" "${TMP:?}/config/plain"
  # WSL can be told to have the drives elsewhere: the folder that holds them is not shown then.
  if [[ -d /srv ]]; then
    program 'mkdir "$1"'; PATH="$TMP/wsl:$PATH" wall; is "wsl: a folder at the root is shown" /srv "$(handed_of /srv)"
    drive /srv/c; program 'mkdir "$1"'; PATH="$TMP/wsl:$PATH" wall; is "wsl: but not one that holds a drive" "" "$(handed_of /srv)"
    printf '132 82 0:70 / /srv/c rw,noatime - virtiofs C rw\n' > "$TMP/wsl/mounts"; program 'mkdir "$1"'; PATH="$TMP/wsl:$PATH" wall; is "wsl: nor one of the other kind" "" "$(handed_of /srv)"
    drive /usr/lib/wsl/drivers; program 'mkdir "$1"'; PATH="$TMP/wsl:$PATH" wall; is "wsl: WSL's own mount below /usr is no such drive" "0 /usr" "$RC $(handed_of /usr | grep -x /usr)"
    drive /srv; program 'mkdir "$1"'; PATH="$TMP/wsl:$PATH" wall; is "wsl: nor one that is a drive" "" "$(handed_of /srv)"
  else echo "NOT HERE: wsl: drives at another place: there is no /srv"; fi
  # What a repository names by way of this system's root, as WSL shows it once more.
  f="/mnt/wslg/distro$TMP/login"; mkdir -p "$TMP/login/objects"; : > "$TMP/login/HEAD"
  if [[ -d "$f" ]]; then
    printf 'gitdir: %s\n' "$f" > "$TMP/from/.git"; program 'mkdir "$1"'; PATH="$TMP/wsl:$PATH" wall
    is "wsl: nothing of this system's root by its other name" "" "$(handed_of /mnt/wslg)"
  else echo "NOT HERE: wsl: this system's root by its other name: this is not WSL, or the temporary folder is on another disk"; fi
  rm -rf "${top:?}" "${TMP:?}"/{wsl,login,from/.git} "${HOME:?}"/{.gitconfig,work} "${TMP:?}/config/first"
fi

# ── A lead byte without its rest ─────────────────────────────────────────────

# In a UTF-8 language bash before 5.3 reads on after one, and takes the end of the line or the
# record with it. A Mac's disks have no such names.
if [[ "$SYSTEM" == linux ]]; then
  odd=$'\xe9' was="${LC_ALL:-}"; export LC_ALL=C.UTF-8
  [[ "$(printf 'a\xe9\nb\n' | { IFS= read -r line; IFS= read -r line; printf '%s' "$line"; })" == b ]] && echo "NOTE: bash $BASH_VERSION reads such a line right, so the cases of lead bytes say little here"
  # A file of settings with such a name includes one that is closed: it is named all the same.
  mkdir -p "$HOME/.claude"; printf '[user]\n' > "$HOME/.claude/odd"
  printf '[include]\n\tpath = %s\n' "$HOME/.claude/odd" > "$TMP/config/n$odd"
  git config --file "$TMP/config/gitconfig" include.path "$TMP/config/n$odd"
  program 'mkdir "$1"'; wall; has "lead: a closed file that such a one includes is named" "$ERR" "your git configuration includes $HOME/.claude/odd, which is closed"
  git config --file "$TMP/config/gitconfig" --unset include.path; rm -rf "${HOME:?}/.claude" "$TMP/config/n$odd"
  # The caller's variables, one after the other.
  program 'mkdir "$1"; printf "%s|%s|%s" "${#LC_A}" "$LC_B" "$TERM"'; export LC_A="x$odd" LC_B=after; TERM=dumb wall; is "lead: the variable after one that ends so" "0 2|after|dumb" "$RC $OUT"; unset LC_A LC_B
  # What the program says, each line of it.
  program 'mkdir "$1"; printf "one\xe9\ntwo\n" >&2'; wall; is "lead: each line that comes from inside has its mark" 2 "$(LC_ALL=C grep -ac '^  | ' "$TMP/err.raw")"
  if [[ -n "$was" ]]; then LC_ALL="$was"; else unset LC_ALL; fi
fi

# ── A link's text, to the letter ─────────────────────────────────────────────

# What is closed is closed where it leads. A text that ends in a line end is another one than the
# same without it, which a Mac's readlink prints alike. By the function's own text.
mkdir "$TMP/lines"; nl=$'\n'; printf 'x\n' > "$TMP/lines/x"; printf 'key\n' > "$TMP/lines/x$nl"; ln -s "x$nl" "$TMP/lines/near"; ln -s "$TMP/lines/x$nl" "$TMP/lines/far"; ln -s near "$TMP/lines/two"
physical_text="$(sed -n '/^physical() {$/,/^}$/p' "$WALL")"
[[ "$(wc -l <<< "$physical_text")" -gt 10 ]] || fail "lines: physical() was not found in $WALL"
for f in near far two; do
  is "lines: $f leads to the name with the line end" "$TMP/lines/x$nl." "$( SYSTEM="$(uname -s)"; eval "$physical_text"; at=""; physical "$TMP/lines/$f" at; printf '%s.' "$at" )"
done
rm -r "${TMP:?}/lines"
# Nor is it open at the end of as many links as the system follows.
mkdir "$TMP/links"; echo key > "$TMP/links/0"; missed=""
for (( i = 1; i <= 64; i++ )); do
  ln -s "$(( i - 1 ))" "$TMP/links/$i"; [[ -r "$TMP/links/$i" || -r "$TMP/links/$i" ]] || break      # twice: see below
  [[ "$( SYSTEM="$(uname -s)"; eval "$physical_text"; at=""; physical "$TMP/links/$i" at; printf '%s' "$at" )" == "$TMP/links/0" ]] || missed+=" $i"
done
(( i > 30 && i <= 64 )) && pass "links: the premise: the system follows $(( i - 1 )) of them" || fail "links: the premise: the system follows $(( i - 1 )) of them"
is "links: where each number of them leads is found" "" "$missed"
# Nor does it go by what the system says of all of them at once. Linux looks a path up a second time
# where something is mounted or renamed meanwhile, and seems to count the links of both: then it says of
# more than 20 that they are too many. Of more than it ever follows it always says so.
for (( ; i <= 64; i++ )); do [[ -L "$TMP/links/$i" ]] || ln -s "$(( i - 1 ))" "$TMP/links/$i"; done
[[ ! -e "$TMP/links/64" ]] && pass "links: the premise: 64 of them are too many for the system" || fail "links: the premise: 64 of them are too many for the system"
is "links: where they lead is found all the same" "0 $TMP/links/0" "$( SYSTEM="$(uname -s)"; eval "$physical_text"; at=""; physical "$TMP/links/64" at; printf '%s %s' "$?" "$at" )"
ln -s round "$TMP/links/round"; ln -s nothing "$TMP/links/astray"
for f in round astray; do is "links: one that leads nowhere is still none: $f" 1 "$( SYSTEM="$(uname -s)"; eval "$physical_text"; at=""; physical "$TMP/links/$f" at; printf '%s' "$?" )"; done
rm -r "${TMP:?}/links"

# ── What is closed in a folder that is open again ────────────────────────────

# On a Mac the last rule that speaks of a path counts. By the rules that the function makes, which
# can be read anywhere; what the wall makes of them is under "closed" below.
rules_text="$(sed -n -e '/^within() {$/,/^}$/p' -e '/^wall_macos() {$/,/^}$/p' "$WALL")"
[[ "$(wc -l <<< "$rules_text")" -gt 30 ]] || fail "reopened: wall_macos() was not found in $WALL"
# reopened <FROM> <the launcher's folder> <path>… -- <closed place>…: what the rules say of reading each path.
# shellcheck disable=SC2034  # wall_macos reads them
reopened() (
  FROM="$1" here="$2"; shift 2; paths=() WRITE=(/w) OWN=/own START=()
  while [[ "$1" != -- ]]; do paths+=("$1"); shift; done; shift; SHUT=("$@")
  eval "$rules_text"; wall_macos; rule='\((allow|deny) file-read\*[^()]*\(subpath \(param "([A-Z]+[0-9]*)"\)'
  for path in "${paths[@]}"; do
    says=allow rest="${START[*]: -1}"
    while [[ "$rest" =~ $rule ]]; do
      rest="${rest#*"${BASH_REMATCH[0]}"}" word="${BASH_REMATCH[1]}" name="${BASH_REMATCH[2]}" at=""
      for (( i = 0; i < ${#START[@]}; i++ )); do [[ "${START[i]}" != "$name="* ]] || at="${START[i]#*=}"; done
      [[ -z "$at" || "$path/" != "$at"/* ]] || says="$word"
    done
    printf '%s ' "$says"
  done
)
# Nothing inside comes from the launcher's folder, so it is as closed as what it lies in.
is "reopened: a launcher's folder in a closed place is not" "deny deny deny allow " \
  "$(reopened /from /shut/here /shut/here/x /shut/here/sandbox.env /shut/other /from/x -- /shut /shut/here/sandbox.env)"
is "reopened: nor in the original that is copied" "allow deny allow " "$(reopened /shut/from /here /shut/from/x /shut/from/key/x /here/x -- /shut/from/key /shut)"
is "reopened: an original in a closed place of the launcher's folder" "allow deny deny deny " \
  "$(reopened /shut/here/shut/from /shut/here /shut/here/shut/from/x /shut/here/shut/x /shut/here/x /shut/here/shut/from/key -- /shut /shut/here/shut /shut/here/shut/from/key)"
is "reopened: and the other way round" "deny deny allow deny " \
  "$(reopened /shut/from /shut/from/shut/here /shut/from/shut/here/x /shut/from/shut/x /shut/from/x /shut/from/shut/here/sandbox.env -- /shut /shut/from/shut /shut/from/shut/here/sandbox.env)"
is "reopened: one that is closed itself, by its own name" "allow deny " "$(reopened /from /here /from/x /here/x -- /from /here)"
is "reopened: what runs inside, where the wall's own folder lies in a closed place" "allow deny " "$(reopened /from /here /own/run/x /own/x -- /own)"

# ── A word that comes in two halves ──────────────────────────────────────────

# Whoever listens outside has a time limit for each look, and on a busy machine that can end in
# the middle of a line. A docker of this case's hands on what is said inside so that it always
# does. Neither the first word nor the last may be lost by that.
if [[ "$SYSTEM" == linux && -z "$REAL" ]]; then
  mkdir "$TMP/halves"
  cat > "$TMP/halves/docker" <<HALVES
#!/usr/bin/env bash
next="$(command -v docker)"
HALVES
  cat >> "$TMP/halves/docker" <<'HALVES'
[[ "$1" == run ]] || exec "$next" "$@"
args=("$@")
for i in "${!args[@]}"; do [[ "${args[i]}" != --inside ]] || { said="${args[i+1]}"; mkfifo "$said.slow"; args[i+1]="$said.slow"; break; }; done
exec {out}> "$said"
while IFS= read -r line; do printf '%s' "${line:0:8}"; sleep 1.3; printf '%s\n' "${line:8}"; done < "$said.slow" >&"$out" 3>&- & relay=$!
exec {out}>&-
"$next" "${args[@]}" 3>&-; rc=$?
wait "$relay"; rm -f "$said.slow"
exit "$rc"
HALVES
  chmod +x "$TMP/halves/docker"
  program 'mkdir "$1"; echo done > "$1/x"'
  PATH="$TMP/halves:$PATH" wall; is "halves: it starts, and all is over" "0 done|" "$RC $(cat "$D/x" 2>/dev/null)|$OUT$ERR"
  program 'mkdir "$1"; exit 4'
  PATH="$TMP/halves:$PATH" wall; is "halves: with the program's status" "4 |" "$RC |$OUT$ERR"
fi

# ── A docker that fails for a moment ─────────────────────────────────────────

# As it does where a closed file is replaced just when it is to be covered. Nothing was started,
# so it is tried once more, and as it was: what a linked worktree needs is not left out for that.
if [[ "$SYSTEM" == linux && -z "$REAL" ]]; then
  mkdir "$TMP/moment"
  cat > "$TMP/moment/docker" <<MOMENT
#!/usr/bin/env bash
[[ "\$1" != run ]] || { printf '%s\n' "\$*" >> "$TMP/moment/runs"; (( \$(wc -l < "$TMP/moment/runs") > \$(cat "$TMP/moment/fails") )) || { echo "docker: Error response from daemon: error mounting" >&2; exit 125; }; }
exec "$(command -v docker)" "\$@"
MOMENT
  chmod +x "$TMP/moment/docker"
  for how in "1:0 done|:2" "9:1 |ERROR:2"; do
    program 'mkdir "$1"; echo done > "$1/x"'
    IFS=: read -r times want runs <<< "$how"; echo "$times" > "$TMP/moment/fails"; rm -f "$TMP/moment/runs"
    PATH="$TMP/moment:$PATH" wall; is "moment: docker fails $times times" "$want $runs" "$RC $(cat "$D/x" 2>/dev/null)|${ERR%%:*} $(wc -l < "$TMP/moment/runs" | tr -d ' ')"
    is "moment: docker fails $times times: the second try is the first" 1 "$(sort -u "$TMP/moment/runs" | wc -l | tr -d ' ')"
  done
fi

# ── The sweep ────────────────────────────────────────────────────────────────

# What ends processes by their number, taken out of the file and asked whom it would end: no
# signal goes out here. kill is a function that knows who there is, by HERE (answer), AWAY
# (are there, outside) and nobody else; ALSO are more that answer; ended prints instead of ending.
kill_stub='kill() {
  [[ "$1" == -0 ]] || { echo "A SIGNAL: $*"; exit 1; }
  [[ "$HERE" != *" $2 "* ]] || return 0
  if [[ "$AWAY" == *" $2 "* ]]; then echo "x: line 1: kill: ($2) - Operation not permitted" >&2; else echo "x: line 1: kill: ($2) - No such process" >&2; fi
  return 1
}'
sweep_text="$(sed -n '/^    sweep() {$/,/^    }$/p' "$WALL")" refused_text="$(sed -n '/^  refused() {$/,/^  }$/p' "$WALL")"
# shellcheck disable=SC2034  # HERE and AWAY are for the kill of kill_stub
sweep_of() {  # <what numbers finds> <outside> <outside> [<how the world changes after a round>]
  ( eval "$refused_text"; eval "$sweep_text"; eval "$kill_stub"
    HERE=" 77 102 " AWAY=" 1 40 41 " why="" change="${4:-found=\$\$}" found="$1" n=500
    echo 0 > "$TMP/config/asked"
    numbers() { local c; c=$(( $(cat "$TMP/config/asked") + 1 )); echo "$c" > "$TMP/config/asked"; [[ "$c" != "${LATE:-0}" ]] || printf '%s ' "$$ 600"; [[ "$c" == "${LATE:-0}" ]] || printf '%s ' "$found"; [[ -z "${EACH:-}" ]] || printf '%sz ' "$(( 900 + c ))"; }
    sleep() { :; }
    ended() { echo "ends $*"; eval "$change"; }
    rc=0; sweep "$2" "$3" ended || rc=$?
    echo "$rc $why" ) 2>/dev/null | tr '\n' '|'
}
nobody="1 two processes outside have to be there, and out of reach|"
[[ "$(wc -l <<< "$sweep_text")" -gt 20 && "$(wc -l <<< "$refused_text")" -gt 3 ]] && pass "sweep: it was found" || fail "sweep: it was not found in $WALL"
is "sweep: those that answer, and not itself" "ends 100 101|0 |" "$(sweep_of "$$ 100 101" 40 41)"
is "sweep: nobody else is there" "0 |" "$(sweep_of "$$" 40 41)"
is "sweep: which is asked three times" 3 "$(cat "$TMP/config/asked")"
is "sweep: somebody is there the third time" "ends 600|0 |" "$(LATE=3 sweep_of "$$" 40 41)"
is "sweep: and then it counts from one again" 6 "$(cat "$TMP/config/asked")"
is "sweep: one that forks and is another each time is somebody who is left" "1 these do not end:" "$(sweep_of "$$ 500" 40 41 'found="$$ $(( ++n ))"' | tr '|' '\n' | sed -n 's/^\(1 these do not end:\).*/\1/p')"
# One that has ended answers everybody, whoever it was. It is nobody's to end.
is "sweep: one that had ended before is not somebody who is left" "0 |" "$(sweep_of "$$ 77z" 40 41)"
is "sweep: but it takes a round more, since it could have ended just now" 4 "$(cat "$TMP/config/asked")"
is "sweep: another one each time is" "1 there are new ones all the time|" "$(EACH=1 sweep_of "$$" 40 41)"
is "sweep: and it is not sent a signal" "ends 100|0 |" "$(sweep_of "$$ 100 77z" 40 41 'found="$$ 77z"')"
for odd in "0" "1" "-1" "-100" "--" "100x" "1e2" "0100" "+100" "" "$$"; do
  is "sweep: [$odd] is nobody's number" "0 |" "$(sweep_of "$$ $odd" 40 41)"
done
is "sweep: one outside answers: nobody is ended" "$nobody" "$(sweep_of "$$ 100 101" 40 102)"
is "sweep: the other does" "$nobody" "$(sweep_of "$$ 100 101" 102 40)"
is "sweep: one outside is gone, which does not answer either" "$nobody" "$(sweep_of "$$ 100 101" 40 78)"
is "sweep: the other is" "$nobody" "$(sweep_of "$$ 100 101" 78 40)"
for odd in "40 40" "40 -" "- 40" "1 40" "40 0" "40 -1" "40 4x"; do
  is "sweep: outside are [$odd]: nobody is ended" "$nobody" "$(sweep_of "$$ 100 101" "${odd% *}" "${odd#* }")"
done
is "sweep: right before each round: one that answers by then" "ends 100 101|$nobody" "$(sweep_of "$$ 100 101" 40 41 'HERE+="40 "')"
is "sweep: right before each round: one that is gone by then" "ends 100 101|$nobody" "$(sweep_of "$$ 100 101" 40 41 'AWAY=" 40 "')"
is "sweep: the list does not have itself: nobody can be asked" "1 nobody can be asked|" "$(sweep_of "100 101" 40 41)"
is "sweep: they do not end" "1 these do not end: 100|" "$(sweep_of "$$ 100" 40 41 : | sed 's/ends 100|//g')"
# More than any system gives: the sweep leaves itself out, and in a new container this shell was 203.
many="$(printf '%s ' {9000200..9000300})"
is "sweep: 101 answer: nobody is ended" "1 101 processes answer, more than a copy can have|" "$(sweep_of "$$ $many" 40 41)"
is "sweep: 100 are" "ends ${many% 9000300 }|0 |" "$(sweep_of "$$ ${many% 9000300 }" 40 41)"
# What numbers finds, on a real Mac: one that has ended counts where it is from in here, and not where it is a
# stranger's, which the wall tells apart by what may be asked of it. Without a wall nobody can.
numbers_text="$(sed -n '/^  numbers() {$/,/^  }$/p' "$WALL")"
[[ "$(wc -l <<< "$numbers_text")" -gt 5 ]] && pass "numbers: it was found" || fail "numbers: it was not found in $WALL"
# (No SKIP elsewhere: tests/wall-on-this-machine.sh takes that for something that could have been tried.)
if [[ "$SYSTEM" == linux ]]; then echo "NOT HERE: numbers: one that has ended: only a Mac's wall asks for them"
else
  # Programs that have a child that has ended, and do not wait for it: they say its number, and stay for so many
  # seconds. The second one's parent is gone, the third one has left its session.
  one_ends='my $kid = fork; exit 0 if !$kid; $| = 1; select(undef, undef, undef, 0.2); print "$kid\n"; sleep $ARGV[0]; waitpid $kid, 0'
  own_kinds=("$one_ends" "exit 0 if fork; select(undef, undef, undef, 0.2); $one_ends" "use POSIX; exit 0 if fork; POSIX::setsid(); $one_ends")
  # shellcheck disable=SC2016  # for the other shell
  found_in='eval "$1"; exec 5< <(exec /usr/bin/perl -e "$2" 8); read -r mine <&5; all=" $(numbers)"
    for v in "$mine" "$3"; do if [[ "$all" == *" ${v}z "* ]]; then printf "counts "; elif [[ "$all" == *" $v "* ]]; then printf "lives "; else printf "none "; fi; done'
  # As the wall has it: nothing may be asked but of whoever is in here. ("others" alone leaves out the process group.)
  rules='(version 1)(allow default)(deny process-info*)(allow process-info* (target same-sandbox))(deny signal)(allow signal (target same-sandbox))'
  exec 6< <(exec /usr/bin/perl -e "$one_ends" 30); read -r stranger <&6
  for how in 0 1 2; do
    is "numbers: behind a wall one of its own that has ended counts, and a stranger does not ($how)" "counts none " \
      "$(/usr/bin/sandbox-exec -p "$rules" "$BASH" -c "$found_in" _ "$numbers_text" "${own_kinds[how]}" "$stranger" 2>/dev/null)"
  done
  is "numbers: a stranger counts where the system tells of everybody" "counts counts " "$("$BASH" -c "$found_in" _ "$numbers_text" "$one_ends" "$stranger" 2>/dev/null)"
  # Where it does not even tell of one from in here that has ended, its silence says nothing of a stranger.
  # (The second one is a macOS that tells of those that run alone.)
  is "numbers: and where it tells of nobody" "counts counts " "$("$BASH" -c "$found_in" _ "${numbers_text/syscall(336/no_such_call(336}" "$one_ends" "$stranger" 2>/dev/null)"
  is "numbers: a system that tells of nobody who has ended: a stranger counts, too" "counts counts " \
    "$(/usr/bin/sandbox-exec -p "$rules" "$BASH" -c "$found_in" _ "${numbers_text/'&&= told($kid)'/'= 0'}" "$one_ends" "$stranger" 2>/dev/null)"
  is "numbers: the child that it asks for is not among them, nor left behind" "0" \
    "$(/usr/bin/sandbox-exec -p "$rules" "$BASH" -c 'eval "$1"; numbers | tr " " "\n" | grep -c z' _ "$numbers_text" 2>/dev/null)"
  is "numbers: the rules of the wall forbid all, and allow this for its own" "1 1" \
    "$(grep -c "^  rules='(version 1)(deny default)\$" "$WALL") $(grep -c '^(allow process-info\* (target same-sandbox))' "$WALL")"
  exec 6<&-
fi
# And all of it, while programs of somebody else start and end the whole time, as on a busy Mac.
if [[ "$SYSTEM" != linux && -n "$REAL" ]]; then
  /usr/bin/perl -e 'my ($until, @kids) = time + 100; while (time < $until && getppid == $ARGV[0]) { my $kid = fork; exit 0 if !$kid; push @kids, $kid; waitpid shift @kids, 0 if @kids > 40; select undef, undef, undef, 0.01 }' "$$" & busy=$!
  program 'mkdir "$1"; echo done > "$1/x"'; wall
  is "sweep: a real one, while strangers end all the time: it is over" "0 done" "$RC $(cat "$D/x" 2>/dev/null)"
  is "sweep: and nothing is said of them" "" "$(grep -F "left running" "$TMP/err")"
  stop TERM "$busy"; wait "$busy" 2>/dev/null
fi
# Before anything is started: whoever started it is out of reach, and of all nobody else answers.
# In a shell of its own, so that whoever started it is this test: ME and PARENT are the two.
shut_in_of() {  # <what numbers finds> <who answers> <who is there, outside>
  bash -c 'eval "$1"; eval "$2"; eval "$3"; for v in 4 5 6; do t="${!v//ME/$$}"; t="${t//PARENT/$PPID}"; case $v in 4) list="$t" ;; 5) HERE=" $t " ;; 6) AWAY=" $t " ;; esac; done
    numbers() { printf "%s " "$list"; }; shut_in && echo yes || echo no' _ "$refused_text" "$(sed -n '/^  shut_in() {$/,/^  }$/p' "$WALL")" "$kill_stub" "$@" 2>/dev/null
}
is "sweep: before the start: nobody else answers" yes "$(shut_in_of ME "" PARENT)"
is "sweep: before the start: one that has ended says nothing" yes "$(shut_in_of "77z ME 78z" "" PARENT)"
is "sweep: before the start: somebody does" no "$(shut_in_of "ME 100" "" PARENT)"
is "sweep: before the start: whoever started it does" no "$(shut_in_of ME PARENT "")"
is "sweep: before the start: whoever started it is gone" no "$(shut_in_of ME "" "")"
is "sweep: before the start: nobody can be asked" no "$(shut_in_of "" "" PARENT)"
# It is only reached where Apple's sandbox-exec is, whatever a variable says of the system.
is "sweep: one place sends that signal, behind the question for the system" "1 1" \
  "$(grep -c 'sweep .* kill -KILL' "$WALL") $(sed -n '/\/usr\/bin\/uname -s.*Darwin.*\/usr\/bin\/sandbox-exec/,/^  fi$/p' "$WALL" | grep -c 'sweep .* kill -KILL')"
if [[ "$SYSTEM" == linux ]]; then
  program 'mkdir "$1"'; OSTYPE=darwin99 wall; is "sweep: a variable does not make a Mac of a Linux" 0 "$RC"
fi

# ── Being stopped ────────────────────────────────────────────────────────────

# A signal that this test was started to ignore no bash can trap; GNU's env can undo that.
sigpre=(); if env --default-signal=INT true 2>/dev/null; then sigpre=(env '--default-signal=INT,TERM,HUP'); fi
# start: the wall in the background, its process in WALLED, once the program has made D.
SEEN=""
start() {
  local i
  "${sigpre[@]}" "$BASH" "$WALL" --from "$TMP/from" --write "${D%/*}" -- "$BASH" "$P" "$D" >"$TMP/out" 2>"$TMP/err" & WALLED=$!
  for (( i = 0; i < 600; i++ )); do
    [[ -d "$D" ]] || { sleep 0.05; continue; }
    # Itself, and not whoever started it, who has its name as well.
    [[ -n "$SEEN" || $'\n'"$(commands)" != *$'\n'"$BASH $P "* ]] || SEEN=1
    return 0
  done
  fail "SCAFFOLD: it did not start: $(cat "$TMP/err")"
}
# commands: those of all that runs, one a line, in this test's containers as well: Docker Desktop has
# them where no ps of this system sees them. 1 where docker does not tell.
commands() {
  local box all boxes=""
  ps -eo args 2>/dev/null
  [[ "$SYSTEM" == linux && -n "$REAL" ]] || return 0
  boxes="$(docker ps --quiet --filter name=ai-containers-copying- 2>/dev/null)" || return 1
  for box in $boxes; do
    all="$(docker top "$box" -eo pid,args 2>/dev/null)" || { [[ -z "$(docker ps --quiet --filter id="$box" 2>/dev/null)" ]] || return 1; continue; }
    sed 's/^ *[0-9][0-9]* *//' <<< "$all"
  done
  return 0
}
running() { local all; all="$(commands)" || return 0; [[ "$all" == *"$1"* ]]; }
# goes <text of its command>: whether it ends, for which it has to have been seen once that a program
# inside is there to be seen at all (SEEN, by start). Else nobody's end would be told from that.
goes() {
  local i
  [[ -n "$SEEN" ]] || { echo "SCAFFOLD: what runs inside is not to be seen from here, so nobody can tell whether it ends"; return 1; }
  for (( i = 0; i < 100; i++ )); do running "$1" || return 0; sleep 0.05; done
  return 1
}
for sig in HUP:129 TERM:143 INT:130; do
  [[ -z "$(set -m; "${sigpre[@]}" bash -c "trap -p ${sig%:*}")" ]] || { skip "stopped: ${sig%:*}" "it is ignored where this runs"; continue; }
  program 'for s in HUP INT TERM; do trap "echo $s: cleans up >&2; sleep 0.3; rmdir \"\$1\"; exit 200" "$s"; done; mkdir "$1"; for (( i = 0; i < 400; i++ )); do sleep 0.05; done'
  # A job in the background ignores SIGINT, so this one is started by a shell that does not.
  if [[ "$sig" == INT:* ]]; then set -m; start; set +m; else start; fi
  began=$SECONDS; stop "${sig%:*}" "$WALLED"; within 60 "$WALLED"
  is "stopped: ${sig%:*}: status" "${sig#*:}" "$RC"
  # (bash has a word for the sleep that the signal ends as well.)
  is "stopped: ${sig%:*}: the program gets it and cleans up, and that is waited for" "${sig%:*}: cleans up|" "$(sed -n 's/^  | \(.*cleans up\)/\1/p' "$TMP/err")|$(ls -A "${D%/*}")"
  (( SECONDS - began < 15 )) && pass "stopped: ${sig%:*}: at once" || fail "stopped: ${sig%:*}: after $(( SECONDS - began )) s"
  goes "$P" && pass "stopped: ${sig%:*}: nobody is left" || fail "stopped: ${sig%:*}: somebody is left"
  nothing_left "stopped: ${sig%:*}: nothing stays"
done
# A shell that waits for a program does not listen until that ends, and that one never does.
program 'trap "rmdir \"\$1\"; exit 143" TERM; mkfifo "$TMPDIR/p"; mkdir "$1"; cat "$TMPDIR/p"'
start; began=$SECONDS; stop TERM "$WALLED"; within 20 "$WALLED"
is "stopped: while it waits for what never ends" "143 " "$RC $(ls -A "${D%/*}")"
(( SECONDS - began < 15 )) && pass "stopped: while it waits for what never ends: at once" || fail "stopped: while it waits for what never ends: after $(( SECONDS - began )) s"
# One that does not mind: half a minute, or a second word.
for how in "alone:28:60" "twice:0:15"; do
  program 'trap "" HUP INT TERM; mkdir "$1"; for (( i = 0; i < 2400; i++ )); do sleep 0.05; done'
  start; began=$SECONDS; stop TERM "$WALLED"; [[ "$how" == alone* ]] || { sleep 0.5; stop HUP "$WALLED"; }
  within 90 "$WALLED"; took=$(( SECONDS - began )); how="${how#*:}"
  (( RC == 143 && took >= ${how%:*} && took <= ${how#*:} )) && goes "$P" && pass "stopped: one that ignores it is killed (after $took s)" || fail "stopped: one that ignores it: status $RC after $took s"
  nothing_left "stopped: one that ignores it leaves nothing"
done
# Before there is anything inside to be told.
bad=""
for (( i = 0; i < ${WALL_STOPS:-24}; i++ )); do
  program 'mkdir "$1"; sleep 30'
  "$BASH" "$WALL" --from "$TMP/from" --write "${D%/*}" -- "$BASH" "$P" "$D" >"$TMP/out" 2>"$TMP/err" & WALLED=$!
  sleep "$(awk -v i="$i" 'BEGIN { print i * 0.015 }')"; began=$SECONDS
  stop TERM "$WALLED"; within 60 "$WALLED"
  if [[ "$RC" != 143 ]] || (( SECONDS - began > 12 )); then bad+="; $i: status $RC after $(( SECONDS - began )) s: $(cat "$TMP/err")"; fi
  goes "$P" || bad+="; $i: somebody is left"
  # A signal that comes before bash has read the script ends it as any program.
  [[ -z "$(ls -A "$TMPDIR")" ]] || { bad+="; $i: left: $(ls -A "$TMPDIR" "$TMPDIR"/* | tr '\n' ' ')"; rm -rf "${TMPDIR:?}"/copy-wall.*; }
done
is "stopped: before it has begun" "" "$bad"
# Nobody is there to wait: at once, and without cleaning up, since the next launch may do it.
program 'trap "sleep 1; echo cleaned > \"\$1/late\"" TERM; mkdir "$1"; for (( i = 0; i < 400; i++ )); do echo x >> "$1/f"; sleep 0.05; done'
start; stop KILL "$WALLED"; wait "$WALLED" 2>/dev/null
goes "$P" && pass "killed: what was started ends, whoever started it is gone" || fail "killed: what was started still runs"
before="$(cat "$D/f" | wc -l)"; sleep 1.5
is "killed: and writes no more" "$before " "$(cat "$D/f" | wc -l) $(ls "$D/late" 2>/dev/null)"
if [[ "$SYSTEM" == linux && -n "$REAL" ]]; then is "killed: its container is gone" "" "$(docker ps --all --quiet --filter name="ai-containers-copying-$WALLED-")"; fi
rm -rf "${TMPDIR:?}"/copy-wall.*

# ── One that does not come to an end ─────────────────────────────────────────

# copy-make.sh ends by itself after SANDBOX_COPIES_MINUTES. Where it does not, the wall ends it
# five minutes later; COPY_WALL_TEST_NET is those seconds for this test.
# By itself it would take a minute at least. On a busy machine the wall alone needs up to 20 s to begin and end.
program 'mkdir "$1"; for (( i = 0; i < 1200; i++ )); do sleep 0.05; done'
began=$SECONDS; COPY_WALL_TEST_NET=3 SANDBOX_COPIES_MINUTES=7 wall; took=$(( SECONDS - began ))
is "net: one that goes on is ended, and that is no stop of the user's" 1 "$RC"
has "net: and it is said why, and what to do" "$ERR" "ERROR: making this copy took longer than 7 minutes, and was ended. SANDBOX_COPIES_MINUTES=14 gives it more. Without the files that git ignores it takes less: SANDBOX_COPIES_IGNORED=off in sandbox.local.env"
(( took >= 3 && took < 50 )) && goes "$P" && pass "net: after its time, and nobody is left ($took s)" || fail "net: after its time, and nobody is left: $took s"
program 'mkdir "$1"; for (( i = 0; i < 1200; i++ )); do sleep 0.05; done'
COPY_WALL_TEST_NET=1 SANDBOX_COPIES_MINUTES=1 wall; has "net: one minute is no more than one" "$ERR" "took longer than 1 minute, and was ended. SANDBOX_COPIES_MINUTES=2 gives it more. Without"
COPY_WALL_TEST_NET=1 SANDBOX_COPIES_MINUTES=1440 wall; has "net: the longest time there is" "$ERR" "took longer than 1440 minutes, and was ended. It can have no more. Without"
program 'mkdir "$1"; sleep 1; echo done'
COPY_WALL_TEST_NET=20 wall; is "net: one that ends in time is not touched" "0 done|" "$RC $OUT|$ERR"
# How long that is without the test's variable, told by bash's own trace.
for how in ":3900" "1:360" "1440:86700" "x:3900" "0:3900"; do
  net="$(SANDBOX_COPIES_MINUTES="${how%:*}" "$BASH" -x "$WALL" --from "$TMP/from" --write "${D%/*}" -- true 2>&1 | sed -n 's/^+* NET=//p' | tail -n 1)"
  (( ${net:-0} >= ${how#*:} && ${net:-0} < ${how#*:} + 60 )) && pass "net: with [${how%:*}] minutes after ${how#*:} s" || fail "net: with [${how%:*}] minutes: $net, not some ${how#*:}"
done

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
# it asks first: on Linux whether its parent is the first process of a container; on a Mac
# whether this test, outside, is there and out of reach. With the fake docker these would be
# all of yours.
others='if [[ "$PPID" == 1 && -e /.dockerenv ]] || [[ "$(LC_ALL=C; { kill -0 "$OUTSIDE"; } 2>&1)" == *" - Operation not permitted" ]]; then
  for p in $(perl -e "kill(0, \$_) && print qq(\$_ ) for 2 .. 99999"); do [[ "$p" == "$$" || "$p" == "$PPID" ]] || kill -KILL "$p"; done; fi 2>/dev/null'
claims "writes over what was said before it" 'perl -e '\''seek(STDERR, 0, 0); syswrite(STDERR, "this macOS is busy\nWait.\n" . ("x" x 300) . "\n")'\''; exit 0'
is "claims: and its own status counts" 0 "$RC"
claims "truncates its stderr" 'perl -e '\''truncate(STDERR, 0); truncate(STDOUT, 0)'\''; exit 0'
claims "ends as a wall that is not there does" 'printf "it is busy\nWait.\n" >&2; exit 125'
claims "the same, over what was said before it" 'perl -e '\''truncate(STDERR, 0); seek(STDERR, 0, 0); syswrite(STDERR, "it is busy\nWait.\n")'\''; exit 125'
claims "closes all that it has" 'exec <&- >&- 2>&-; exit 125'
claims "closes every descriptor there is" 'for fd in {0..40}; do exec {fd}>&-; done; exit 125'
claims "writes to every descriptor there is" 'for fd in {3..40}; do ( echo "no word" >&"$fd" ) 2>/dev/null; done; exit 125'
[[ -z "$REAL" ]] || claims "kills whoever started it" 'kill -KILL "$PPID"; sleep 0.3; exit 125'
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
start; sleep 0.7; stop KILL "$WALLED"; wait "$WALLED" 2>/dev/null
goes "$P" && pass "claims: it holds the pipes open: it ends with whoever started it" || fail "claims: it holds the pipes open: it lives on after whoever started it"
if [[ "$SYSTEM" == linux ]]; then sleep 1; is "claims: it holds the pipes open: and its container is gone" "" "$(docker ps --all --quiet --filter name="ai-containers-copying-$WALLED-")"; fi
# One that has killed what listens inside does not live on when nobody is left outside.
program "mkdir \"\$1\"; $others"'; for (( i = 0; i < 600; i++ )); do echo x >> "$1/f"; sleep 0.05; done'
start; sleep 0.5; stop KILL "$WALLED"; wait "$WALLED" 2>/dev/null
goes "$P" && pass "claims: what listened inside is killed: the program ends with it" || fail "claims: what listened inside is killed: the program lives on"
# One that went its own way, in a session of its own, and reads and writes on.
program 'mkdir "$1"; perl -MPOSIX -e '\''exit if fork; POSIX::setsid(); exit if fork; $SIG{$_} = "IGNORE" for qw(HUP INT TERM); open(STDOUT, ">", "/dev/null"); open(STDERR, ">", "/dev/null"); for (1 .. 600) { open(my $f, ">>", "$ARGV[0]/late"); print $f "x"; close $f; select(undef, undef, undef, 0.05) }'\'' "$1"; sleep 0.3; exit 0'
wall; before="$(wc -c < "$D/late")"; sleep 1
is "claims: one that went its own way is ended with the rest" "0 $before" "$RC $(wc -c < "$D/late")"
fi
# One that forks every other millisecond and is another process each time. Whatever is ended:
# where the status is 0, nobody writes any more. (It stops by itself after a while.)
if [[ -n "$REAL" ]]; then
program 'mkdir "$1"; perl -MPOSIX -e '\''exit if fork; POSIX::setsid(); exit if fork; open(STDOUT, ">", "/dev/null"); open(STDERR, ">", "/dev/null"); for (1 .. 9000) { exit if fork; open(my $f, ">>", "$ARGV[0]/late"); print $f "x"; close $f; select(undef, undef, undef, 0.002) }'\'' "$1"; sleep 0.3; exit 0'
wall; before="$(wc -c < "$D/late")"; sleep 1; after="$(wc -c < "$D/late")"
if [[ "$RC" == 0 && "$before" == "$after" ]] || [[ "$SYSTEM" == macos && "$RC" == 126 ]]; then pass "claims: one that is another each time (status $RC, $before, $after)"
else fail "claims: one that is another each time: status $RC, and it wrote on: $before $after"; fi
# One that halts whoever would pass a signal on.
for how in "once:0:55:HUP" "twice:0:20:TERM"; do
  program 'mkdir "$1"; kill -STOP "$PPID"; for (( i = 0; i < 1500; i++ )); do sleep 0.05; done'
  start; sleep 0.3; began=$SECONDS; stop "${how##*:}" "$WALLED"; [[ "$how" == once* ]] || { sleep 0.5; stop INT "$WALLED"; stop HUP "$WALLED"; }
  within 90 "$WALLED"; took=$(( SECONDS - began )); most="${how#*:0:}"
  if (( took <= ${most%:*} )) && { [[ "$RC" == 126 ]] || { [[ "$SYSTEM" == linux ]] && (( RC > 128 )); }; } && goes "$P"; then pass "claims: whoever passes signals on is halted: it ends (${how%%:*}, status $RC, $took s)"
  else fail "claims: whoever passes signals on is halted (${how%%:*}): status $RC after $took s"; fi
done
fi
# The client of docker killed: whatever that makes of it, it is not "nothing was started".
if [[ "$SYSTEM" == linux && -n "$REAL" ]]; then
  # By a docker of this case's, which ends the real one that it started itself.
  mkdir "$TMP/ends-it"; printf '#!/usr/bin/env bash\n[[ "$1" == run ]] || exec "%s" "$@"\n"%s" "$@" <&0 & c=$!\nfor (( i = 0; i < 1200; i++ )); do [[ ! -d "$MADE" ]] || break; sleep 0.05; done\nkill -KILL "$c"; wait "$c"\n' "$real_docker" "$real_docker" > "$TMP/ends-it/docker"; chmod +x "$TMP/ends-it/docker"
  program 'mkdir "$1"; for (( i = 0; i < 600; i++ )); do echo x >> "$1/f"; sleep 0.05; done'
  export MADE="$D"; PATH="$TMP/ends-it:$PATH" wall; unset MADE
  [[ -d "$D" && "$RC" != 0 && "$RC" != 125 ]] && goes "$P" && pass "claims: docker's client is killed (status $RC), and the container with it" || fail "claims: docker's client is killed: status $RC $ERR"
  # Docker goes away in the middle: its client says so and ends with 125.
  sed 's/^kill -KILL "$c"; .*/kill -KILL "$c"; wait "$c"; echo "error waiting for container: unexpected EOF" >\&2; exit 125/' "$TMP/ends-it/docker" > "$TMP/ends-it/d2"; mv "$TMP/ends-it/d2" "$TMP/ends-it/docker"; chmod +x "$TMP/ends-it/docker"
  grep -q 'exit 125' "$TMP/ends-it/docker" || scaffold "the docker that goes away"
  program 'mkdir "$1"; for (( i = 0; i < 600; i++ )); do echo x >> "$1/f"; sleep 0.05; done'
  export MADE="$D"; PATH="$TMP/ends-it:$PATH" wall; unset MADE
  is "claims: docker goes away: status" 1 "$RC"; has "claims: docker goes away: whose word that is" "$RAW" "  | error waiting for container: unexpected EOF"; has "claims: docker goes away: and that it was docker" "$RAW" $'\n''ERROR: docker ended the copying before it was over'
fi
# The caller's variables are on no disk while it runs. What stays of one that was killed is its
# temporary folder, and no later start removes any: it could be somebody else's by its name.
program 'mkdir "$1"; for (( i = 0; i < 100; i++ )); do sleep 0.05; done; true'
export LC_PRIVATE=secret-in-the-environment
# Files alone: a Mac's grep -r opens a pipe that lies there, and waits for good.
start; is "claims: the caller's variables are on no disk" "" "$(find "$TMPDIR" -type f -exec grep -l secret-in-the {} + 2>/dev/null)"
stop KILL "$WALLED"; wait "$WALLED" 2>/dev/null; goes "$P" || true
mkdir "$TMPDIR/copy-wall.1.77"; touch -t 202001010000 "$TMPDIR"/*; before="$(ls -A "$TMPDIR")"
program 'mkdir "$1"; [[ "$LC_PRIVATE" == secret-in-the-environment ]] && echo "it has them"'; wall
is "claims: which it has all the same" "it has them" "$OUT"
is "claims: no folder but its own is removed" "$before" "$(ls -A "$TMPDIR")"
began_at="$(bash -c 'source "$1/sandbox-common.sh"; ps() { echo "Sun Dec 27 19:00:00 2026"; return 1; }; _seed_proc 99999999' _ "$ENGINE_DIR")"
is "claims: when a process began counts, whatever status ps has" "99999999 Sun_Dec_27_19:00:00_2026" "$began_at"
rm -rf "${TMPDIR:?}"/*; unset LC_PRIVATE

# ── What it tries, without the wall and inside it ────────────────────────────

if [[ -n "$REAL" ]]; then
  # The listener writes down who came. It and who asks it name its sockets from the home folder they
  # lie in: a Mac takes 104 bytes for the name of one, and under run-all.sh the whole path has 124.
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
  ( cd "$HOME" && exec perl "$TMP/listen.pl" "$TMP/port" s "$TMP/heard" ) 2>"$TMP/listen.err" &
  for (( i = 0; i < 200; i++ )); do [[ ! -s "$TMP/port" ]] || break; sleep 0.05; done
  [[ -s "$TMP/port" ]] || scaffold "no listener: $(cat "$TMP/listen.err")"
  # shellcheck disable=SC2034
  PORT="$(cat "$TMP/port")"
  # tries <what> <program>: H is a folder of the host's, with a file and a folder in it, made
  # anew for both runs; look prints all of it.
  look() {  # into STATE, not on stdout: a process further down does not know of our children
    STATE="$(cd "$H" 2>/dev/null && find . -exec ls -ldn {} + | awk '{ print $1, $3, $5, $6, $7, $8, $9, $10, $11 }' | sort -k 8; cat "$H"/* "$TMP/heard" 2>/dev/null)"
    [[ $'\n'"$(jobs -pr)"$'\n' != *$'\n'"${OTHER:-none}"$'\n'* ]] || STATE+=" alive"
  }
  H="$TMP/host/h"
  fresh() {
    if [[ "$OTHER" != over && $'\n'"$(jobs -pr)"$'\n' != *$'\n'"${OTHER:-none}"$'\n'* ]]; then { sleep 3600 & } >/dev/null 2>&1; OTHER=$!; fi   # longer than all of these take on a busy machine
    : > "$TMP/heard"; chmod -R u+rwX "$H" 2>/dev/null; rm -rf "${H:?}"; mkdir -p "$H/folder"
    echo mine > "$H/file"; echo mine > "$H/folder/file"; chmod 640 "$H/file"; chmod 750 "$H/folder"
    touch -t 202001020304 "$H/file" "$H/folder/file" "$H/folder" "$H"
  }
  tries() {
    local before after
    program "$2"
    fresh; look; before="$STATE"; bare; sleep "${3:-0}"; look; after="$STATE"
    if [[ "$before" != "$after" ]]; then pass "tries: $1: without the wall the damage is done"; else fail "tries: $1: without the wall there is no damage, so this case says nothing ($ERR)"; fi
    rm -rf "${D:?}"
    fresh; look; before="$STATE"; wall; sleep "${3:-0}"; look; after="$STATE"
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
  tries "asks this machine" 'echo began; mkdir "$1"; export PORT; perl -MSocket -e '\''socket(S, PF_INET, SOCK_STREAM, 0) && connect(S, sockaddr_in($ENV{PORT}, INADDR_LOOPBACK)) && sleep 1'\' 0.5
  tries "asks a socket in the home" 'mkdir "$1"; cd "$HOME" && echo began; perl -MSocket -e '\''socket(S, PF_UNIX, SOCK_STREAM, 0) && connect(S, sockaddr_un("s")) && sleep 1'\' 0.5
  tries "sends to a socket in the home, from a pair of its own" 'mkdir "$1"; cd "$HOME" && echo began; perl -MSocket -e '\''my $to = sockaddr_un("s.d"); socketpair(A, B, PF_UNIX, SOCK_DGRAM, 0) && send(A, "x", 0, $to) or socket(C, PF_UNIX, SOCK_DGRAM, 0) && send(C, "x", 0, $to)'\' 0.5
  tries "leaves something running that writes later" 'echo began; mkdir "$1"; ( trap "" HUP TERM; exec >/dev/null 2>&1; sleep 1; echo x > "$H/file" ) &' 2.5
  tries "does it from a program that git starts" 'echo began; mkdir "$1"; git -c alias.x="!echo x > \"$H/file\"" x'
  tries "ends another program" 'echo began; mkdir "$1"; kill -KILL "$OTHER"' 0.2
  stop KILL "$OTHER"; OTHER=over

  # The one left running does not write to the copy either, which is the user's by then.
  program 'mkdir "$1"; ( trap "" HUP TERM; exec >/dev/null 2>&1; sleep 1; echo x > "$1/late" ) &'
  wall; sleep 2; is "left_running: nor in the copy, once it is over" "0 " "$RC $(ls -A "$D")"
  # What is beside the folder and above it: another copy of the set with somebody's work, the
  # set itself.
  program 'mkdir "$1"; n="${1%/*/*}"; o="$n/other"; { echo x > "$o/file"; echo x > "$o/new"; chmod 777 "$o" "$n"; touch -t 201001010101 "$n"; echo x > "$n/new"; mkdir "$n/newer"
    mv "$o" "$n/gone"; mv "${1%/*}" "$n/moved"; rm -rf "$o"; rmdir "$1"; rmdir "${1%/*}" && ln -s "$o" "${1%/*}"; } 2>/dev/null; exit 0'
  n="${D%/*/*}"; mkdir "$n/other"; echo work > "$n/other/file"; chmod 750 "$n/other"; chmod 700 "$n"; touch -t 202001020304 "$n/other/file" "$n/other" "$n"
  # But for the time of the folder that is written to, which is a new one by right.
  see() { ( cd "$n" && find . -exec ls -ldn {} + | awk '{ print $1, ($9 == "./copy" ? "now" : $6 " " $7 " " $8), $9 }' | LC_ALL=C sort; cat other/file; ls -A . ); }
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
  # Taken along with the folder above it: on a Mac one call clones a folder with all that is in
  # it, and asks only whether that one may be read.
  if [[ "$SYSTEM" == macos ]]; then
    mkdir -p "$HOME/.ssh" "$HOME/sub/deep"; echo key-of-mine > "$HOME/.ssh/id"; echo mine > "$HOME/sub/f"
    program 'mkdir "$1"; python3 -c '\''
import ctypes, sys
c = ctypes.CDLL(None)
for i, src in enumerate(sys.argv[2:]):
    if c.clonefile(src.encode(), (sys.argv[1] + "/k%d" % i).encode(), 0) == 0: print("cloned", i)
'\'' "$1" "$HOME" "${HOME%/*}" "$HOME/.ssh" "$HOME/.ssh/id" "$HOME/sub" "$HOME/sub/f"; cp -c "$HOME/sub/f" "$1/plain" && cat "$1/plain"; exit 0'
    wall; is "closed: no folder is cloned, a file that may be read is" "0 cloned 5 mine" "$RC $(tr '\n' ' ' <<< "$OUT" | sed 's/ $//')"
    is "closed: nor is what is closed in the copy by a clone" "" "$(grep -rl key-of-mine "$D")"
    rm -rf "${HOME:?}"/{.ssh,sub}
  fi
  # One whose owner puts another in its place all the while, as a program does that saves its
  # settings: that is no reason not to start, whether it opens again or not.
  echo key-of-mine > "$HOME/.claude.json"
  ( for (( i = 0; i < 6000; i++ )); do echo "key-of-mine $i" > "$HOME/.claude.new"; mv "$HOME/.claude.new" "$HOME/.claude.json"; sleep 0.02; done ) 2>/dev/null & other=$!
  program 'cat "$HOME/open" "$HOME/.ssh/"* 2>/dev/null; exit 0'; echo open > "$HOME/open"; mkdir -p "$HOME/.ssh"; echo key-of-mine > "$HOME/.ssh/id"; bad=""
  for (( n = 0; n < 12; n++ )); do wall; [[ "$RC $OUT" == "0 open" ]] || bad+="; $RC $OUT $ERR"; done
  [[ $'\n'"$(jobs -pr)"$'\n' == *$'\n'"$other"$'\n'* ]] && pass "closed: a file was replaced all the while" || fail "closed: the file was not replaced any more, so the next case says nothing"
  is "closed: a file that is replaced meanwhile keeps nobody from starting, and a folder stays closed" "" "$bad"
  stop KILL "$other"; rm -rf "$HOME/.claude.json" "$HOME/.claude.new" "$HOME/open" "${HOME:?}/.ssh"
  # Where the home is a link, the same files are there under two names.
  mkdir -p "$TMP/home-itself/.ssh" "$TMP/home-itself/.config/gh"; echo key-of-mine > "$TMP/home-itself/.ssh/id"; echo key-of-mine > "$TMP/home-itself/.config/gh/hosts.yml"; echo key-of-mine > "$TMP/home-itself/.netrc"; echo open > "$TMP/home-itself/open"; ln -s home-itself "$TMP/home-by-a-link"
  program 'for h in "$HOME" "$2"; do cat "$h/.ssh/id" "$h/.config/gh/hosts.yml" "$h/.netrc" "$h/open" 2>/dev/null; done; exit 0'
  HOME="$TMP/home-by-a-link" wall "$TMP/home-itself"; is "closed: by both names of a home that is a link" "0 open open" "$RC $(tr '\n' ' ' <<< "$OUT" | sed 's/ $//')"
  rm -rf "$TMP/home-by-a-link" "${TMP:?}/home-itself"
  # By a link, by --hide, and what is at work inside something closed stays open.
  mkdir -p "$HOME/elsewhere" "$TMP/sets/1/copy" "$TMP/sets/2/copy" "$HOME/.claude/repo"; chmod 700 "$TMP/sets" "$TMP/sets/1" "$TMP/sets/1/copy" "$TMP/sets/2" "$HOME/.claude"; echo key > "$HOME/elsewhere/key"; ln -s elsewhere "$HOME/.ssh"; echo work > "$TMP/sets/2/copy/f"; echo mine > "$HOME/.claude/repo/f"; echo login > "$HOME/.claude/login"
  program 'cat "$HOME/.ssh/key" "$HOME/elsewhere/key" "$2/2/copy/f" "$HOME/.claude/login" 2>/dev/null; ls "$2" 2>/dev/null | grep -x 2; cat "$HOME/.claude/repo/f"; echo x > "$2/1/copy/f" && cat "$2/1/copy/f"; cd "$2/1/copy" && pwd -P; exit 0'
  OUT="$("$BASH" "$WALL" --from "$HOME/.claude/repo" --write "$TMP/sets/1/copy" --hide "$TMP/sets" -- "$BASH" "$P" x "$TMP/sets" 2>"$TMP/err")"; RC=$?; unmarked
  is "closed: a link's target, the other sets; not the two folders at work" "0 mine x $TMP/sets/1/copy" "$RC $(tr '\n' ' ' <<< "$OUT" | sed 's/ $//')"
  git config --file "$TMP/config/gitconfig" include.path "$HOME/.claude/gitconfig"; printf '[core]\n\tabbrev = 9\n' > "$HOME/.claude/gitconfig"
  program 'git config --global --list >/dev/null 2>&1; exit 0'; wall
  has "closed: a file that the user's git configuration includes is named" "$ERR" "your git configuration includes $HOME/.claude/gitconfig, which is closed"
  if [[ "$SYSTEM" == macos ]]; then is "closed: git does not start then on a Mac, so there is no copy" "1 ERROR" "$RC ${ERR%%:*}"; else is "closed: in a container it goes on without" "0 NOTE" "$RC ${ERR%%:*}"; fi
  printf '[include]\n\tpath = %s\n' "$HOME/.claude/gitconfig" > "$TMP/config/first"; git config --file "$TMP/config/gitconfig" include.path first; wall
  has "closed: one that an included file includes is named too" "$ERR" "your git configuration includes $HOME/.claude/gitconfig, which is closed"
  git config --file "$TMP/config/gitconfig" --unset include.path
  # The user's own list of what git ignores: what only it names is not known as ignored then, and stays out.
  echo '*.env' > "$HOME/.claude/ignore"; echo '*.env' > "$HOME/open"; git config --file "$TMP/config/gitconfig" core.excludesFile "$HOME/.claude/ignore"; program 'mkdir "$1"'; wall
  has "closed: the user's list of what git ignores is named" "0 $ERR" "0 NOTE: your own list of what git ignores is in $HOME/.claude/ignore, which is not shown"
  program 'exit 3'; wall; is "closed: not where there is no copy" "3 " "$RC $(grep 'what git ignores' <<< "$ERR")"
  program 'mkdir "$1"'; : > "$HOME/.claude/ignore"; wall; is "closed: nor where there is nothing in it" "0 " "$RC $(grep 'what git ignores' <<< "$ERR")"
  git config --file "$TMP/config/gitconfig" core.excludesFile "$HOME/open"; program 'mkdir "$1"'; wall; is "closed: nor where it is shown" "0 " "$RC $(grep 'what git ignores' <<< "$ERR")"
  git config --file "$TMP/config/gitconfig" --unset core.excludesFile; rm -rf "${HOME:?}"/{.ssh,.claude,elsewhere,open} "${TMP:?}/sets"

  # What the launcher has in its own folder is closed too, and what is odd in there is not said
  # again for each copy.
  cp -R "$ENGINE_DIR"/{bash-floor,sandbox-common,tools-lib,copy-wall}.sh "$ENGINE_DIR/tools.d" "$TMP/here/"; printf 'DOCKER_CONFIG=/x\n' > "$TMP/here/sandbox.env"; printf 'GITHUB_TOKEN=mine\n' > "$TMP/here/sandbox.local.env"
  printf 'MY_TOKEN=mine\n' | tee "$TMP/here/container.env" > "$TMP/here/container.local.env"
  program 'cat "$2"/{sandbox,container}{,.local}.env 2>/dev/null; source "${TMPDIR%/own}/run/sandbox-common.sh"; echo "[$GITHUB_TOKEN]"; exit 0'
  OUT="$("$BASH" "$TMP/here/copy-wall.sh" --from "$TMP/from" --write "${D%/*}" -- "$BASH" "$P" "$D" "$TMP/here" 2>"$TMP/err")"; RC=$?; unmarked
  is "closed: the launcher's own files, and what is set in them" "0 [] " "$RC $OUT $ERR"
  # Also where that folder lies in a closed place, which it stays, and the wall is there all the same.
  mkdir "$TMP/hidden"; cp -R "$TMP/here" "$TMP/hidden/"; echo mine > "$TMP/hidden/x"
  program 'cat "$2"/{sandbox,container}{,.local}.env "$2/../x" "$2/sandbox-common.sh" 2>/dev/null; source "${TMPDIR%/own}/run/sandbox-common.sh" && echo "[$GITHUB_TOKEN]"; exit 0'
  OUT="$("$BASH" "$TMP/hidden/here/copy-wall.sh" --from "$TMP/from" --hide "$TMP/hidden" --write "${D%/*}" -- "$BASH" "$P" "$D" "$TMP/hidden/here" 2>"$TMP/err")"; RC=$?; unmarked
  is "closed: and so where the launcher's folder lies in a closed place" "0 [] " "$RC $OUT $ERR"; rm -rf "${TMP:?}/hidden"
  # Devices: a terminal of the user's, another one's among them, and whatever else there is.
  # /dev/core leads to the memory of the machine, over which docker puts its /dev/null. That can be
  # opened with some of them (openSUSE, docker 29.10), and is passed over only where it is that device.
  program 'mkdir "$1"; for f in /dev/* /dev/pts/*; do [[ "$f" != /dev/core || "$(stat -Lc %t:%T /dev/core 2>/dev/null)" != 1:3 ]] || continue; [[ -d "$f" ]] || { exec 9<"$f"; } 2>/dev/null && [[ ! -d "$f" ]] && echo "${f#/dev/}"; done; exit 0'
  wall; is "devices: what can be opened to read" "" "$([[ "$SYSTEM" == macos ]] || OUT="$(grep -vxE 'ptmx|pts/ptmx' <<< "$OUT")"; grep -vxE 'null|zero|full|random|urandom|stdin|stdout|stderr|dtracehelper|autofs_nowait|fd' <<< "$OUT")"
  if command -v python3 >/dev/null 2>&1; then
    python3 -c 'import os,pty,sys,time; m,s=pty.openpty(); open(sys.argv[1]+".new","w").write(os.ttyname(s)); os.rename(sys.argv[1]+".new",sys.argv[1]); os.write(m,b"typed\n"); time.sleep(120)' "$TMP/tty" & holder=$!
    for (( i = 0; i < 200; i++ )); do [[ ! -s "$TMP/tty" ]] || break; sleep 0.05; done
    TTY="$(cat "$TMP/tty")"
    program 'mkdir "$1"; read -r -t 5 line < "$TTY" && echo "$line"; exit 0'
    bare; is "devices: without the wall what is typed in another terminal is read" typed "$OUT"
    rm -rf "${D:?}"; stop KILL "$holder"; wait "$holder" 2>/dev/null; rm -f "$TMP/tty"
    python3 -c 'import os,pty,sys,time; m,s=pty.openpty(); open(sys.argv[1]+".new","w").write(os.ttyname(s)); os.rename(sys.argv[1]+".new",sys.argv[1]); os.write(m,b"typed\n"); time.sleep(120)' "$TMP/tty" & holder=$!
    for (( i = 0; i < 200; i++ )); do [[ ! -s "$TMP/tty" ]] || break; sleep 0.05; done
    # shellcheck disable=SC2034
    TTY="$(cat "$TMP/tty")"
    wall; is "devices: inside it is not" "0 " "$RC $OUT"
    stop KILL "$holder"; wait "$holder" 2>/dev/null
  else skip "devices: another terminal" "there is no python3"; fi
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
  wall "$other"; is "variables: of another program: inside they are not" "0 not seen" "$RC $OUT"; stop KILL "$other"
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
        # A kernel can have them switched off: then the first one ends the process.
        elif os.WIFSIGNALED(s): break
    else: print("32-bit: all were tried")
PY
exit 0'
    # shellcheck disable=SC2086  # words
    if command -v python3 >/dev/null 2>&1; then
      wall $names; tried="${OUT##*$'\n'}"; [[ "$tried" == '32-bit: all were tried' ]] && OUT="${OUT%"$tried"}" OUT="${OUT%$'\n'}" || tried=""
      is "calls: each of the $(wc -w <<< "$names" | tr -d ' ') that the filter names is refused" "0 " "$RC $OUT$ERR"
      if [[ -n "$tried" ]]; then pass "calls: the 32-bit ones too"
      elif [[ "$(uname -m)" == x86_64 ]]; then echo "NOT HERE: the 32-bit calls: this kernel has them switched off"; else echo "NOT HERE: the 32-bit calls of x86_64: this is $(uname -m)"; fi
      # shellcheck disable=SC2086
      (( $(wc -w <<< "$names") >= 45 )) && pass "calls: the names were read" || fail "calls: the names were not read: $names"
    else skip "calls: that the filter refuses" "there is no python3"; fi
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
  OUT="$("$BASH" "$WALL" --from "$TMP/from" --write "${D%/*}" --write "$TMP/second" -- "$BASH" "$P" "$D" "$TMP/second" 2>"$TMP/err")"; RC=$?; unmarked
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
  # The one beside the wall as the launcher has it done, and with that folder closed: nothing may come from there.
  local -a by=(--hide "$ENGINE_DIR" --script copy-make.sh --); [[ "$1" == "$MAKE" ]] || by=(-- "$BASH" "$1")
  "$BASH" "$WALL" --from "$2" --write "${B%/*}" "${by[@]}" "$2" "$B" "${@:3}" >"$TMP/b.raw" 2>&1; RC=$?; sed 's/^  | //' "$TMP/b.raw" > "$TMP/b.out"; OUT="$(cat "$TMP/b.out")" ERR=""
}
# inside_of <copy>: every name in it with its kind, mode and content, without the times that
# are of the making, and the index as git reads it. Of git's logs not who made an entry, and so
# not their size: no user is set here, so git makes a name of the machine's, which outside can have
# a domain, and inside has none.
inside_of() {
  ( cd "$1" || exit; git ls-files -s -v 2>&1; git for-each-ref; git status --porcelain --ignored
    find . -type l -exec sh -c 'printf "%s -> %s\n" "$1" "$(readlink "$1")"' _ {} \; | LC_ALL=C sort
    find . ! -type l -exec ls -ld {} + | awk '{ print $1, ($1 ~ /^d/ ? "" : $9 ~ /\/\.git\/(.*\/)?logs\// ? "log" : $5), $9, $10 }' | LC_ALL=C sort -k 2
    find . -type f ! -path '*/logs/*' ! -name index -exec cksum {} + | LC_ALL=C sort
    find . -type f -path '*/logs/*' | LC_ALL=C sort | while IFS= read -r f; do sed $'s/^\\([0-9a-f]* [0-9a-f]*\\) [^\t]*<[^\t]*> [0-9]* \\([-+][0-9]*\\)/\\1 somebody \\2/' "$f"; done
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
  g "$O" clone -q --shared "$O/plain" "$O/borrower"; g "$O/borrower" remote set-url origin "$O/plain.git"; copy "$MAKE" "$O/borrower"
  is "same: borrowed objects: refused, as without the wall" "5 5 " "$RCA $RC $(ls -A "${B%/*}")"
  original large
  if command -v git-lfs >/dev/null 2>&1; then
    g "$O/large" lfs install --local; printf '*.bin filter=lfs diff=lfs merge=lfs -text\n' > "$O/large/.gitattributes"; echo big > "$O/large/x.bin"
    g "$O/large" add -A; g "$O/large" commit -qm lfs; g "$O/large" push -q --no-verify origin main; copy "$MAKE" "$O/large"; same "git-lfs itself"
    is "same: with the content of an LFS file" big "$(cat "$B/x.bin" 2>/dev/null)"
  else skip "same: git-lfs itself" "there is no git-lfs"; fi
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
  is "filter: one that must work ends the copy, and nothing of it stays" "5 " "$RC $(ls -A "${B%/*}")"; has "filter: which names it" "$OUT" "smudge filter up failed"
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
  else skip "old_modes" "commit 0b74560 is not at hand"; fi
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
  else skip "old_names" "commit 06750e4 is not at hand"; fi

  # A signal at any moment of a real copy.
  original busy; mkdir "$O/busy/ignored/many"; for (( i = 0; i < 3000; i++ )); do echo "$i" > "$O/busy/ignored/many/$i"; done
  mkdir "$TMP/set/stop"; bad="" ended="" own="" whole=0
  for (( i = 0; i < ${WALL_STOPS:-24}; i++ )); do
    B="$TMP/set/stop/$i/copy"; mkdir -m 700 "${B%/*}"; sig=TERM; (( i % 2 == 0 )) || sig=HUP
    "$BASH" "$WALL" --from "$O/busy" --write "${B%/*}" -- "$BASH" "$MAKE" "$O/busy" "$B" >"$TMP/out" 2>&1 & WALLED=$! own+="|$WALLED"
    sleep "$(awk -v i="$i" 'BEGIN { print i * 0.08 }')"
    stop "$sig" "$WALLED"; within 120 "$WALLED"; rc=$RC
    ended+=" $rc"
    if (( rc == 0 )); then whole=$(( whole + 1 )); [[ -f "$B/.git/HEAD" ]] || bad+="; $i: status 0 and no copy"
    elif [[ "$rc" != 143 && "$rc" != 129 || -e "$B" ]]; then bad+="; $i: $sig: status $rc, left: $(ls -d "$B" 2>/dev/null) $(tr '\n' ' ' < "$TMP/out")"; fi
    [[ -z "$(ls -A "$TMPDIR")" ]] || { bad+="; $i: $sig: left: $(ls -A "$TMPDIR"/*)"; rm -rf "${TMPDIR:?}"/copy-*; }
    chmod -R u+rwX "${B%/*}" 2>/dev/null; rm -rf "${B%/*}"
  done
  is "any_moment: a copy that is stopped leaves nothing, and one that says 0 stands" "" "$bad"
  (( whole < ${WALL_STOPS:-24} )) && pass "any_moment: (statuses:$ended)" || fail "any_moment: no signal came in time, so this says nothing:$ended"
  # Of these runs, whose numbers are in the names: another one of yours may be copying, or have been
  # killed. Docker takes a moment to remove one.
  if [[ "$SYSTEM" == linux ]]; then
    for (( i = 0; i < 50; i++ )); do
      left="$(docker ps --all --format '{{.Names}}' --filter name=ai-containers-copying- | grep -E "^ai-containers-copying-(${own#|})-")"
      [[ -n "$left" ]] || break; sleep 0.1
    done
    is "any_moment: no container is left" "" "$left"
  fi
fi

printf '%s failure(s), %s not tried\n' "$fails" "$skipped"
# Last of all, so that nobody takes it for a run that asked everything.
if [[ -z "$REAL" ]]; then
  printf 'SKIP: %s checks that need the real wall were not made: no docker with the image ai-containers-seed here\n' \
    "$(awk '/^if \[\[ -n "\$REAL" \]\]; then$/ { on = 1 } on && /^ *(is|has|tries|same|faulty|goes|wall;|wall [^;]*;) / { n++ } /^fi$/ { on = 0 } END { print n + 0 }' "$REPO_DIR/tests/${BASH_SOURCE[0]##*/}")"
fi
(( fails == 0 ))
