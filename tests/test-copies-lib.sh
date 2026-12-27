#!/usr/bin/env bash
# tests/test-copies-lib.sh — copies-lib.sh with real repositories and a fake docker.
#
# The fake runs what the library hands to `docker run` on this machine: each copy is
# laid out at the path it has in the container, under $WS, and copy-judge.sh looks at
# it there. It refuses a run that is not read-only, has a network or another user. It
# answers `docker ps` from a file.
#
# Each case has a copies' folder of its own, filled from one pair of copies that
# copy-make.sh made once, with the records written here by hand: the layout is a
# contract, since later scripts read it.
#
# Copies are made without copy-wall.sh, which has a test of its own, but for the cases on
# how the library starts it. TEST_COPIES_WALL=on makes all of them inside: on a Mac, or with
# a real docker, which the fake one then asks for that alone.
set -uo pipefail
unset SANDBOX_COPIES SANDBOX_COPIES_DIR SANDBOX_COPIES_IGNORED SANDBOX_COPIES_WALL SANDBOX_UID SANDBOX_GID SANDBOX_CONF \
  REPO_SEED_IMAGE SELINUX_LABEL XDG_CONFIG_HOME CDPATH

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
ENGINE_DIR="$REPO_DIR"
[[ -f "$ENGINE_DIR/copy-judge.sh" ]] || ENGINE_DIR="$REPO_DIR/base"
# shellcheck source=portability.sh
source "$(dirname "${BASH_SOURCE[0]}")/portability.sh"

fails=0
pass() { printf 'PASS: %s\n' "$1"; }
fail() { printf 'FAIL: %s\n' "$1"; fails=$((fails + 1)); }
# In a command substitution the exit ends that alone, so the end of the run asks for the file.
scaffold() {
  printf 'SCAFFOLD-FAILED: %s\n' "$1"
  [[ ! -d "${TMP:-}" ]] || printf '%s\n' "$1" >> "$TMP/refused"
  exit 1
}

[[ -f "$ENGINE_DIR/copies-lib.sh" ]] || scaffold "no copies-lib.sh under $ENGINE_DIR"
command -v git >/dev/null 2>&1 || scaffold "no git"
bash -n "$ENGINE_DIR/copies-lib.sh" && pass "copies-lib.sh bash -n" || fail "copies-lib.sh bash -n"

TMP="$(mktemp -d "${TMPDIR:-/tmp}/copies-lib-test.XXXXXX")" || scaffold "mktemp -d"
TMP="$(p_realdir "$TMP")"
[[ -n "$TMP" ]] || scaffold "the temporary folder has no path"
# Owned by this shell only: the launches below are forked, and a child's EXIT must not
# delete the fixture this script is still using.
TMP_OWNER="$BASHPID"
# stop <process>: ends one that this shell started and that still runs, and no other. A
# number that was kept is not enough: once ours is gone, the system gives it to anybody's
# process, and with the thousands this test starts that happens within minutes.
stop() { [[ $'\n'"$(jobs -pr)"$'\n' != *$'\n'"$1"$'\n'* ]] || kill -KILL "$1"; }
clean_up() {
  local p
  for p in $(jobs -pr); do stop "$p"; done
  command chflags -R nouchg "${TMP:?}"; command chmod -R u+rwX "${TMP:?}"; command rm -rf "${TMP:?}"
} 2>/dev/null
trap '[[ "$BASHPID" == "$TMP_OWNER" ]] && clean_up' EXIT

# ── Nothing outside this test's folder ───────────────────────────────────────
# Some paths below are what the library said, and a library that is broken says nothing, or
# anything. `git -C ""` works in the folder the test was started from: a run against an
# empty library once switched the branch of the repository it is developed in. So
#   - all of it runs in a folder of its own, where an empty path leads to nothing, and git
#     looks for no repository above it;
#   - git, and what writes or removes, is only to be had through own(), which ends the run
#     at a path that is empty or lies elsewhere.
own() {  # <path>…
  local p
  for p in "$@"; do
    [[ "$p" == "$TMP"/?* && "$p/" != */../* ]] || scaffold "a path that is not this test's own: [$p]"
  done
}
# only_own <command> <argument>…: each argument with a slash is a path, and none is empty.
only_own() {
  local a
  for a in "${@:2}"; do [[ -n "$a" && "$a" != */* ]] || own "$a"; done
  command "$@"
}
rm() { only_own rm "$@"; }
rmdir() { only_own rmdir "$@"; }
mv() { only_own mv "$@"; }
cp() { only_own cp "$@"; }
ln() { only_own ln "$@"; }
mkdir() { only_own mkdir "$@"; }
touch() { only_own touch "$@"; }
chmod() { only_own chmod "$@"; }
chflags() { only_own chflags "$@"; }

export TMP ENG="$TMP/engine" FAKE="$TMP/fake" WS="$TMP/ws" HOME="$TMP/home" TMPDIR="$TMP/tmp"
mkdir -p "$ENG" "$FAKE" "$WS" "$HOME" "$TMPDIR" "$TMP/bin" "$TMP/orig" "$TMP/remote" "$TMP/c" "$TMP/here"
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.invalid GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.invalid
# shellcheck source=lib-git-config.sh
source "$(dirname "${BASH_SOURCE[0]}")/lib-git-config.sh"
git_config_isolate "$TMP/gitconfig" || scaffold "git configuration"
git() {
  case "$1 ${2:-}" in
    '-C '*) own "$2" ;;
    'config --file') own "$3" ;;
    'init '*|'clone '*) own "${!#}" ;;
    *) scaffold "git without a folder: $*" ;;
  esac
  command git "$@"
}
export SANDBOX_COPIES_WALL="${TEST_COPIES_WALL:-off}" REAL_DOCKER=""
[[ -z "${TEST_COPIES_WALL:-}" || "$OSTYPE" == darwin* ]] || REAL_DOCKER="$(command -v docker)" || scaffold "no docker for TEST_COPIES_WALL"
cd "$TMP/here" || scaffold "cd"
export GIT_CEILING_DIRECTORIES="$TMP"
git config --file "$TMP/gitconfig" protocol.file.allow always
git config --file "$TMP/gitconfig" init.defaultBranch main

# The engine is a copy, so that no sandbox.local.env of this checkout is read.
command cp "$ENGINE_DIR"/{bash-floor,sandbox-common,tools-lib,copies-lib,copy-judge,copy-make,copy-wall}.sh "$ENGINE_DIR/Dockerfile.seed" "$ENG/" \
  && command cp -R "$ENGINE_DIR/tools.d" "$ENG/" || scaffold "a copy of the engine"

# ── The fake docker ──────────────────────────────────────────────────────────
# $FAKE/log         each call, one line
# $FAKE/containers  what `docker ps` finds: <label>|<owner>|<name>
# $FAKE/judges      containers of judges: <state><tab><id>|<owner>|<label>
# $FAKE/copyings    the same of those that copy
# $FAKE/copying-for  how often one of those is still there when it is asked: a line each time
# $FAKE/bad         runs that it refused
# $FAKE/hanging     the process of a run that hangs
# and switches: silent, no-image, build-fails, dies, killed, hangs, no-done, during
# (run after the judge, before the container ends)
cat > "$TMP/bin/docker" <<'FAKE_DOCKER'
#!/usr/bin/env bash
set -uo pipefail
{ printf '%q ' "$@"; echo; } >> "$FAKE/log"
bad() { printf '%s\n' "$1" >> "$FAKE/bad"; printf 'docker: %s\n' "$1" >&2; exit 125; }
if [[ -e "$FAKE/silent" ]]; then printf 'Cannot connect to the Docker daemon\n' >&2; exit 1; fi
if [[ -n "$REAL_DOCKER" ]]; then
  case "$*" in *[\ /]ai-containers-copying-*|'version --format '*|'context inspect '*|'info --format {{.DockerRootDir}}'*|'image inspect --format {{.Id}} '*|'ps --filter label=ai-containers.copying='*) exec "$REAL_DOCKER" "$@" ;; esac
fi
case "$1" in
  info) printf '[]\n' ;;
  ps) [[ "$*" == *--format* ]] || bad "ps: $*"
      case "$*" in
        *'--filter label=ai-containers.copyset '*) cat "$FAKE/containers" ;;
        # <id>|<owner>|<label> of each judge's container, after its state, as --filter status= asks
        *'--filter label=ai-containers.judge '*)
          while IFS=$'\t' read -r state line; do [[ "$*" != *"--filter status=$state "* ]] || printf '%s\n' "$line"; done < "$FAKE/judges" ;;
        # Containers that copy, which ran out or never ran, and those that run.
        *'--all --filter label=ai-containers.copying '*)
          while IFS=$'\t' read -r state line; do [[ "$*" != *"--filter status=$state "* ]] || printf '%s\n' "$line"; done < "$FAKE/copyings" ;;
        'ps --filter label=ai-containers.copying='*)
          [[ ! -s "$FAKE/copying-for" ]] || { cat "$FAKE/copying-for"; sed -i.old 1d "$FAKE/copying-for"; } ;;
        *) bad "ps: $*" ;;
      esac ;;
  image) [[ ! -e "$FAKE/no-image" ]] ;;
  build) [[ ! -e "$FAKE/build-fails" ]] || { echo 'no network' >&2; exit 1; }
         rm -f "${FAKE:?}/no-image" ;;
  rm) ;;
  run)
    shift
    gone="" net="" ro="" tmpfs="" user="" name="" entry="" placed=() judge="" ignore="" mem="" swap="" pids="" mark="" of=""
    while (( $# > 0 )); do
      from="" to="" how=""
      case "$1" in
        --rm) gone=1; shift ;;
        --pull=never) shift ;;
        --read-only) ro=1; shift ;;
        --network) net="$2"; shift 2 ;;
        --tmpfs) tmpfs="$2"; shift 2 ;;
        --user) user="$2"; shift 2 ;;
        --name) name="$2"; shift 2 ;;
        --entrypoint) entry="$2"; shift 2 ;;
        --label) case "$2" in ai-containers.judge=*) mark="${2#*=}" ;; ai-containers.owner=*) of="${2#*=}" ;; *) bad "a label: $2" ;; esac; shift 2 ;;
        --memory) mem="$2"; shift 2 ;;
        --memory-swap) swap="$2"; shift 2 ;;
        --pids-limit) pids="$2"; shift 2 ;;
        -e) export "${2?}"; shift 2 ;;
        -v) IFS=: read -r from to how <<< "$2"; shift 2 ;;
        --mount) [[ "$2" =~ ^type=bind,\"source=(.*)\",\"destination=(.*)\",readonly$ ]] || bad "--mount $2"
                 from="${BASH_REMATCH[1]}" to="${BASH_REMATCH[2]}" how=ro; shift 2 ;;
        -*) bad "an option nobody knows: $1" ;;
        *) break ;;
      esac
      [[ -n "$to" ]] || continue
      [[ "$how" == ro && -e "$from" ]] || bad "a mount that is not read-only, or of nothing: $from:$to:$how"
      case "$to" in
        /copy-judge.sh) judge="$from" ;;
        "$WS"/*) for p in "${placed[@]}"; do [[ "$p" != *$'\t'"$to" ]] || bad "Duplicate mount point: $to"; done
                 placed+=("$from"$'\t'"$to") ;;
        *) [[ -f "$from" && -z "$ignore" ]] || bad "a mount nobody knows: $from:$to"
           ignore="$from"$'\t'"$to" ;;
      esac
    done
    if [[ -n "$ignore" ]]; then
      [[ "${GIT_CONFIG_VALUE_0:-}" == "${ignore#*$'\t'}" ]] || bad "a mount that no setting names: $ignore"
      export GIT_CONFIG_VALUE_0="${ignore%%$'\t'*}"
    fi
    [[ -n "$gone" && "$net" == none && -n "$ro" && "$tmpfs" == /tmp && "$user" == "$(id -u):$(id -g)" && -n "$name" && -n "$judge" ]] \
      || bad "not shut in: $gone,$net,$ro,$tmpfs,$user,$name"
    [[ "$mem" == "${REPO_HELPER_MEMORY:-4g}" && "$swap" == "$mem" && "$pids" == 512 ]] || bad "not bounded: memory $mem, with swap $swap, processes $pids"
    [[ "$mark" =~ ^[A-Za-z0-9_.-]+/[0-9]+\ [^\ ]+$ && "$of" == sha256:* ]] || bad "nobody can tell whose judge this is: $mark, $of"
    [[ "$1" == ai-containers-seed && "$entry $2 $3" == 'timeout -k 2' && "$4" =~ ^[0-9]+$ ]] || bad "no time limit inside: $entry $*"
    shift 4
    [[ ! -e "$FAKE/dies" ]] || { echo 'OCI runtime create failed' >&2; exit 126; }
    [[ ! -e "$FAKE/killed" ]] || exit 137
    [[ ! -e "$FAKE/hangs" ]] || { echo $$ > "$FAKE/hanging"; trap '' TERM; exec sleep 60; }
    until mkdir "$FAKE/vm" 2>/dev/null; do sleep 0.02; done
    owner="$BASHPID"
    trap '[[ "$BASHPID" == "$owner" ]] && { chmod -R u+rwX "${WS:?}"; rm -rf "${WS:?}"/* "${FAKE:?}/vm"; }' EXIT
    for p in "${placed[@]}"; do mkdir -p "$(dirname "${p#*$'\t'}")"; cp -Rp "${p%%$'\t'*}" "${p#*$'\t'}" || exit 1; done
    args=("${@//\/copy-judge.sh/$judge}")
    [[ "$TMPDIR" == /tmp ]] || bad "the judge has no folder to write to: $TMPDIR"
    mkdir "$FAKE/vm/tmp"; TMPDIR="$FAKE/vm/tmp"; unset HOME
    if [[ -e "$FAKE/no-done" ]]; then "${args[@]}" | grep -v 'DONE$'; else "${args[@]}"; fi
    [[ ! -e "$FAKE/during" ]] || bash "$FAKE/during" ;;
  *) bad "a command nobody knows: $*" ;;
esac
FAKE_DOCKER
chmod +x "$TMP/bin/docker"
export PATH="$TMP/bin:$PATH"

# ── The originals, and one set to copy from ──────────────────────────────────

g() {  # <repository> <git arguments>: a step that fails ends the run
  git -C "$1" "${@:2}" >"$TMP/g.out" 2>&1 || scaffold "git ${*:2} in $1: $(tr '\n' ' ' < "$TMP/g.out")"
}
commit_in() {  # <repository> <file> [<content>]
  own "$1"
  mkdir -p "$(dirname "$1/$2")"; printf '%s\n' "${3:-$2}" > "$1/$2"
  g "$1" add -f -- "$2"; g "$1" commit -qm "add $2"
}
REMOTES=0
original() {  # <folder>: a clone of a bare remote of its own, one commit on main
  local remote seed
  REMOTES=$(( REMOTES + 1 ))
  remote="$TMP/remote/$REMOTES.git" seed="$TMP/seed.$REMOTES"
  git init -q --bare "$remote" && git init -q "$seed" || scaffold "git init"
  printf '/.claude/\n*.env\n' > "$seed/.gitignore"
  g "$seed" add .gitignore
  commit_in "$seed" a.txt
  g "$seed" push -q "$remote" main
  mkdir -p "$(dirname "$1")"
  git clone -q "$remote" "$1" 2>"$TMP/g.out" || scaffold "git clone: $(cat "$TMP/g.out")"
}
O="$TMP/orig" LAUNCHER="$TMP/orig/bookstore/.ai-containers"
original "$O/bookstore"; original "$O/specs"
mkdir "$LAUNCHER"
printf 'secret\n' > "$O/bookstore/local.env"
mkdir "$TMP/template"
for r in bookstore specs; do
  "$ENG/copy-make.sh" "$O/$r" "$TMP/template/$r" 2>"$TMP/g.out" || scaffold "copy-make.sh: $(cat "$TMP/g.out")"
done

# world [<n>…]: a copies' folder with these sets, each of specs and bookstore; nobody has
# one, and docker answers. P is the project's folder in it.
WORLDS=0 P="$TMP/no-world-yet"
world() {
  local n r
  WORLDS=$(( WORLDS + 1 ))
  export SANDBOX_COPIES_DIR="$TMP/c/$WORLDS"
  P="$SANDBOX_COPIES_DIR/bookstore"; own "$P"
  mkdir -p "$P/.sets"; printf '%s\n' "$LAUNCHER" > "$P/.sets/project"
  for n in "$@"; do
    mkdir "$P/$n" "$P/.sets/$n"
    for r in bookstore specs; do
      cp -Rp "$TMP/template/$r" "$P/$n/$r"
      printf '%s\n' "$O/$r" > "$P/.sets/$n/original.$r"
      : > "$P/.sets/$n/made.$r"
    done
    printf '%s\n' "$WS/bookstore-$n" > "$P/.sets/$n/path.bookstore"
    printf '%s\n' "$WS/specs" > "$P/.sets/$n/path.specs"
  done
  rm -f "${FAKE:?}"/{silent,no-image,build-fails,dies,killed,hangs,hanging,no-done,during}
  : > "$FAKE/log"; : > "$FAKE/containers"; : > "$FAKE/judges"; : > "$FAKE/copyings"; : > "$FAKE/copying-for"
}
calls() { local n; n="$(grep -c "^$1 " "$FAKE/log")"; printf '%s' "${n:-0}"; }   # <docker command>

# ── Launches ─────────────────────────────────────────────────────────────────

PRE='set -euo pipefail; source "$ENG/copies-lib.sh"; copies_project "$1" --make; shift; '
# lib <code> [<argument>…]: runs it in a launcher of its own, as a script that has the
# library and its project. OUT is what it said, RC its status, $TMP/err the other stream.
OUT="" RC=0
lib() { OUT="$(p_timeout 90 bash -c "$PRE$1" launcher "$LAUNCHER" "${@:2}" 2>"$TMP/err")"; RC=$?; }
said() { tr '\n' ' ' < "$TMP/err"; }
pick() { lib 'copies_pick "${1:-}"; printf "%s|%s\n" "$COPIES_SET" "$COPIES_NEW"; copies_release' "$@"; }
# hold <code> [<argument>…]: a launch that goes on until ends; HELD is its process.
HELD=""
hold() {
  local i
  rm -f "${TMP:?}/held"
  bash -c "$PRE$1"' ; echo yes > "$TMP/held"; while :; do sleep 0.1; done' launcher "$LAUNCHER" "${@:2}" 2>"$TMP/hold.err" &
  HELD=$!
  for (( i = 0; i < 400; i++ )); do [[ ! -s "$TMP/held" ]] || return 0; sleep 0.05; done
  fail "SCAFFOLD: a launch did not get as far as it should: $(tr '\n' ' ' < "$TMP/hold.err")"
}
ends() { stop "$HELD"; wait "$HELD"; } 2>/dev/null     # as if its terminal was closed
line_of() { bash -c 'source "$ENG/sandbox-common.sh"; _seed_proc "$1"' _ "$1"; }              # <process>
gone_line() { bash -c 'source "$ENG/sandbox-common.sh"; _seed_proc "$$"'; }                   # of one that is over

is() {  # <what> <expected> <got>
  if [[ "$2" == "$3" ]]; then pass "$1"; else fail "$1: expected [$2], got [$3] (rc=$RC, said: $(said))"; fi
}
says() {  # <what> <text>…: all of it on stderr
  local t what="$1"; shift
  for t in "$@"; do [[ "$(said)" == *"$t"* ]] || { fail "$what: not said: [$t]; but: $(said)"; return; }; done
  pass "$what"
}
silent_on() { if [[ "$(said)" != *"$2"* ]]; then pass "$1"; else fail "$1: said: $(said)"; fi; }   # <what> <text>
there() { if [[ -e "$2" || -L "$2" ]]; then pass "$1"; else fail "$1: $2 is not there"; fi; }
not_there() { if [[ ! -e "$2" && ! -L "$2" ]]; then pass "$1"; else fail "$1: $2 is there"; fi; }
edit() { own "$P/$1"; printf 'more\n' >> "$P/$1/${2:-bookstore}/a.txt"; }  # <n> [<repository>]

# ── Which set a launch gets ──────────────────────────────────────────────────

world
pick; is "first_set: it is 1, and new" "1|1" "$OUT"
not_there "first_set: a number that nothing was made for is given back" "$P/.sets/1"
rm -rf "${SANDBOX_COPIES_DIR:?}"
hold 'copies_pick ""'
is "first_set: the record is the launch's process" "$(line_of "$HELD")" "$(cat "$P/.sets/1/launch")"
is "first_set: the project's folder says whose it is" "$LAUNCHER" "$(cat "$P/.sets/project")"
for f in "$SANDBOX_COPIES_DIR" "$P" "$P/.sets" "$P/.sets/1"; do
  is "first_set: mode of ${f#"$TMP"/}" 700 "$(p_stat_mode "$f")"
done
ends

world 1 2 3
hold 'copies_hold 1'; edit 3
pick; is "lowest_free: 1 in use, 2 free, 3 unfinished: 2" "2|" "$OUT"
says "lowest_free: it says who has 1" "COPIES: set 1 is in use by a launch"
silent_on "lowest_free: nothing is said of the one it takes" "set 2"
ends

world 1 3
edit 1; edit 3 specs
pick; is "gap: 1 and 3 unfinished: a new one is 2" "2|1" "$OUT"
says "gap: it says what it passed over, and how to go on there" \
  "COPIES: set 1 holds unfinished work (bookstore: 1 file changed) and is left alone. To go on there: ./runme.sh --copy 1" \
  "COPIES: set 3 holds unfinished work (specs: 1 file changed) and is left alone. To go on there: ./runme.sh --copy 3"

world 1
edit 1
lib 'copies_pick ""; copies_ensure "$COPIES_SET" "$1" "$2"; printf "%s|%s\n" "$COPIES_SET" "$COPIES_PATH"' "$O/specs" "$WS/specs"
is "unfinished_unasked: a launch that wants the specs alone passes over an edit in the code" "2|$P/2/specs" "$OUT"

world 1 3
pick new; is "new: always one, the lowest number that is free for it" "2|1" "$OUT"

# The design's second launch: a set above the one it takes is named where it is known to
# hold work.
world 1 2 3
g "$P/3/bookstore" checkout -qb feat/PRD-12-3
commit_in "$P/3/bookstore" b.txt; commit_in "$P/3/bookstore" c.txt
edit 2
lib 'copies_remember 3'; before="$(calls run)"
pick; is "reminder: the lowest free set is taken" "1|" "$OUT"
says "reminder: and what is known of the others is said, in the design's words" \
  "COPIES: set 3 holds unfinished work (bookstore: feat/PRD-12-3, 2 commits not pushed) and is left alone. To go on there: ./runme.sh --copy 3"
silent_on "reminder: but nothing of one that would have to be looked at" "set 2"
is "reminder: docker was asked for set 1 alone" "$(( before + 1 ))" "$(calls run)"

# ── What cannot be checked is never free ─────────────────────────────────────

for how in dies no-done; do
  world 1; : > "$FAKE/$how"
  pick; is "judge_fails ($how): passed over" "2|1" "$OUT"
  says "judge_fails ($how): it says so" "COPIES: set 1 could not be checked (" "To go on there: ./runme.sh --copy 1"
done
world 1; : > "$FAKE/dies"; pick
says "judge_fails: with docker's reason" "OCI runtime create failed"
world 1; : > "$FAKE/killed"; pick
is "judge_killed: for want of memory, say: passed over" "2|1" "$OUT"
says "judge_killed: it says what can be done" "set 1 could not be checked" "REPO_HELPER_MEMORY"
world 1; REPO_HELPER_MEMORY=9g pick
is "judge_bounded: the memory can be raised, as for repo.sh" "1| 1" "$OUT $(grep -c -e '--memory 9g --memory-swap 9g ' "$FAKE/log")"
world 1; REPO_HELPER_MEMORY='4g --privileged' pick
is "judge_bounded: what is no size never gets to docker" "2|1 0" "$OUT $(calls run)"
says "judge_bounded: and is named" "REPO_HELPER_MEMORY"
# The client is ended also where there is no ps to ask whose child it is.
world 1; : > "$FAKE/hangs"; SECONDS=0
lib '_copies_limit=2; ps() { [[ "$*" != *ppid* ]] && command ps "$@"; }; copies_pick ""; echo "$COPIES_SET"'
is "judge_hangs: passed over" 2 "$OUT"
says "judge_hangs: it says so" "took more than 2 s"
if (( SECONDS < 30 )); then pass "judge_hangs: the launch goes on"; else fail "judge_hangs: it took $SECONDS s"; fi
hanging="$(cat "$FAKE/hanging")"
for (( i = 0; i < 100; i++ )); do [[ -n "$(line_of "$hanging")" ]] || break; sleep 0.05; done
if [[ -n "$hanging" && -z "$(line_of "$hanging")" ]]; then pass "judge_hangs: its client is ended"; else fail "judge_hangs: its client still runs: $(line_of "$hanging")"; fi
name="$(sed -n 's/^run .*--name \([^ ]*\) .*/\1/p' "$FAKE/log")"
if [[ -n "$name" ]] && grep -q "^rm -f $name " "$FAKE/log"; then pass "judge_hangs: its container is removed"
else fail "judge_hangs: the container [$name] is not removed: $(cat "$FAKE/log")"; fi

# bash can lose the status of a process substitution that ends at once: `wait` says 255 or
# 127 then, of a docker that did well. Once with a wait that always does so in the launch
# itself, and then as it happens, about once in a thousand calls while others run.
world
lib 'wait() { [[ "$BASHPID" != "$$" ]] || return 255; builtin wait "$@"; }
  _copies_run 20 true && echo well; _copies_run 20 bash -c "echo one; echo; echo two >&2; exit 7" || echo "$?: ${_copies_out[*]}"; copies_holder 1 || echo nobody'
is "run: how a command ended is known also where wait has lost it" "well
7: one two
nobody" "$OUT"
rm -f "${TMP:?}"/lost.*; pair=()
for j in 1 2 3 4 5 6 7 8; do
  bash -c 'source "$ENG/copies-lib.sh"; _seed_proc() { :; }; lost=0
    for (( i = 0; i < 250; i++ )); do _copies_run 20 true 2>/dev/null || lost=$(( lost + 1 )); done; echo "$lost" > "$TMP/lost.$1"' _ "$j" & pair+=("$!")
done
wait "${pair[@]}"
is "run: 2000 calls, eight at a time, and none is taken for a failure" "0 0 0 0 0 0 0 0" "$(cat "$TMP"/lost.* | tr '\n' ' ' | sed 's/ $//')"
# What stands between is a shell of its own: it does nothing that is the launch's to do.
lib 'trap "echo \"\$BASHPID\" >> \"$TMP/exits\"" EXIT; _copies_run 20 true
  _copies_run 2 bash -c "echo \$\$ > \"$TMP/sleeper\"; exec sleep 60" || echo "$?"; echo "$$"'
is "run: 124 where it was ended, and the launch's EXIT trap runs once, in the launch" "124
$(cat "$TMP/exits")" "$OUT"
sleeper="$(cat "$TMP/sleeper")"
for (( i = 0; i < 100; i++ )); do [[ -n "$(line_of "$sleeper")" ]] || break; sleep 0.05; done
is "run: and the command has ended" "" "$(line_of "$sleeper")"

world 1 2 3; edit 1; edit 2
pick; is "told: two sets are looked at before the third" "3|" "$OUT"
is "told: one line says that it can take a while" 1 "$(grep -c '^COPIES: looking for unfinished work' "$TMP/err")"
is "told: before anything else" "COPIES: looking for unfinished work" "$(head -n 1 "$TMP/err" | cut -c1-35)"
pick 3; silent_on "told: not where nothing is looked at" "looking for"
world 1; edit 1; pick; pick; silent_on "told: nor where the kept answer is enough" "looking for"

world 1 2
: > "$FAKE/no-image"
pick; is "seed_image_missing: the set is looked at once it is built" "1|" "$OUT"
is "seed_image_missing: it is built once" 1 "$(calls build)"
says "seed_image_missing: a line says so" "building it"
world 1 2 3
: > "$FAKE/no-image"; : > "$FAKE/build-fails"
pick; is "seed_image_missing: where that fails no set is free" "4|1" "$OUT"
is "seed_image_missing: it is tried once, not for each set" 1 "$(calls build)"
says "seed_image_missing: and the launch says why" "set 1 could not be checked" "set 3 could not be checked"

# ── Who has a set ────────────────────────────────────────────────────────────

owner="$(bash -c 'source "$ENG/sandbox-common.sh"; ai_containers_owner_id')"
world 1
hold 'copies_hold 1'
pick; is "held_by_launch, other_daemon: docker shows nothing, the process lives: in use" "2|1" "$OUT"
lib 'copies_holder 1'; is "held_by_launch: copies_holder says it" "0|a launch" "$RC|$OUT"
lib 'copies_hold 1'; is "held_by_launch: nobody else can hold it" 1 "$RC"
lib 'copies_release'
is "held_by_launch: another launch does not release it" "$(line_of "$HELD")" "$(cat "$P/.sets/1/launch")"
lib '_seed_proc() { :; }; copies_holder 1'
is "held_by_launch: also where the system does not say since when it runs (no ps on a busy machine)" "0|a launch" "$RC|$OUT"
lib '_seed_proc() { :; }; copies_hold 2'; is "held_by_launch: a launch that cannot be named has no set" 2 "$RC"
ends
pick; is "stale_record: its process is gone, and there is no container" "1|" "$OUT"
printf '%s long_ago\n' "$$" > "$P/.sets/1/launch"
pick; is "stale_record: its number belongs to another process by now" "1|" "$OUT"
printf 'bookstore/1|%s|bookstore-1-48211\n' "$owner" > "$FAKE/containers"
pick; is "held_by_container: no record, but the label" "2|1" "$OUT"
says "held_by_container: by name" "COPIES: set 1 is in use by bookstore-1-48211"
lib 'copies_holder 1'; is "held_by_container: copies_holder" "0|bookstore-1-48211" "$RC|$OUT"
gone_line > "$P/.sets/1/launch"
pick; is "held_by_container: with the record of a launcher that was killed" "2|1" "$OUT"
rm "${P:?}/.sets/1/launch"
printf 'bookstore/1||bookstore-1-7\n' > "$FAKE/containers"
pick; is "held_by_container: one that does not say whose it is counts" "2|1" "$OUT"
printf 'bookstore/1|sha256:another|bookstore-1-7\nbookstore/12|%s|x\nbookstore_7/1|%s|y\n' "$owner" "$owner" > "$FAKE/containers"
pick; is "held_by_container: another home's, another set's and another project's do not" "1|" "$OUT"
lib 'copies_holder 1'; is "held_by_container: copies_holder, nobody" "1|" "$RC|$OUT"

world 1 2
: > "$FAKE/silent"
pick; is "docker_silent: every set counts as in use" "3|1" "$OUT"
says "docker_silent: the launch says why" "Cannot connect to the Docker daemon" "every set counts as in use"
silent_on "docker_silent: once, not for each set" "set 1"
pick 1; is "docker_silent: also one that is asked for" "1|" "$RC|$OUT"
lib 'copies_holder 1'; is "docker_silent: copies_holder" "0|somebody unknown, since docker does not answer" "$RC|$OUT"

for how in empty link folder words; do
  world 1
  case "$how" in
    empty) : > "$P/.sets/1/launch" ;;
    link) gone_line > "$TMP/line"; ln -s "$TMP/line" "$P/.sets/1/launch" ;;
    folder) mkdir "$P/.sets/1/launch" ;;
    words) echo 'hello there, world' > "$P/.sets/1/launch" ;;
  esac
  pick; is "odd_record ($how): in doubt it is in use" "2|1" "$OUT"
  says "odd_record ($how): it says which file" "somebody unknown" "$P/.sets/1/launch"
done

world 1
printf '[[ ! -s %q ]] || : > %q\n' "$P/.sets/1/launch" "$TMP/held-then" > "$FAKE/during"
pick; there "a set is held while it is looked at, so that nobody works there in between" "$TMP/held-then"

# What keeps two launches from replacing one record: one at a time.
world
hold '_copies_self; _copies_lock'
rm -f "${TMP:?}/through"
bash -c "$PRE"'_copies_self; _copies_lock; echo yes > "$TMP/through"; _copies_unlock' launcher "$LAUNCHER" 2>/dev/null &
waits=$!
sleep 1; not_there "lock: a second one waits" "$TMP/through"
ends; wait "$waits"
there "lock: until the first is through, or gone" "$TMP/through"
is "lock: nothing of either is left" "" "$(ls -A "$P/.sets/.lock")"
world; mkdir "$P/.sets/1"; gone_line > "$P/.sets/1/launch"
lib '_copies_unlock() { :; }; _copies_lock() { _seed_proc "$PPID" > "$TMP/faster"; cat "$TMP/faster" > "$COPIES_PROJECT/.sets/1/launch"; }; copies_hold 1'
is "lock: the record is read again inside it: somebody was faster" "1|$(cat "$TMP/faster")" "$RC|$(cat "$P/.sets/1/launch")"

# Two launches at one moment. In every other pair both find the record of a launch that is
# gone, which only one of them may replace.
twice=0 high=0
for (( i = 1; i <= 20; i++ )); do
  world; rm -f "${TMP:?}"/{go,over} "${TMP:?}"/got.*
  (( i % 2 )) || { mkdir "$P/.sets/1"; gone_line > "$P/.sets/1/launch"; }
  pair=()
  for j in 1 2; do
    bash -c "$PRE"': > "$TMP/got.$1.up"; until [[ -e "$TMP/go" ]]; do :; done
      copies_pick ""; echo "$COPIES_SET" > "$TMP/got.$1"; until [[ -e "$TMP/over" ]]; do sleep 0.05; done' \
      launcher "$LAUNCHER" "$j" 2>"$TMP/pair.err" & pair+=("$!")
  done
  for (( j = 0; j < 1500; j++ )); do [[ ! -e "$TMP/got.1.up" || ! -e "$TMP/got.2.up" ]] || break; sleep 0.02; done
  : > "$TMP/go"
  for (( j = 0; j < 1200; j++ )); do [[ ! -s "$TMP/got.1" || ! -s "$TMP/got.2" ]] || break; sleep 0.05; done
  a="$(cat "$TMP/got.1" 2>/dev/null)" b="$(cat "$TMP/got.2" 2>/dev/null)"
  [[ -n "$a" && -n "$b" && "$a" != "$b" ]] || twice=$(( twice + 1 ))
  [[ "$a$b" == 12 || "$a$b" == 21 ]] || high=$(( high + 1 ))
  : > "$TMP/over"; wait "${pair[@]}"
done
is "two_at_once: 20 pairs, never one number twice" 0 "$twice"
is "two_at_once: and they get 1 and 2" 0 "$high"

# ── A number, or something else ──────────────────────────────────────────────

world 1 2 3
edit 3
pick 3; is "number_given: 3 with work is taken" "0|3|" "$RC|$OUT"
is "number_given: without a look at it" 0 "$(calls run)"
hold 'copies_hold 3'
pick 3; is "number_given: 3 held: refused" "1|" "$RC|$OUT"
says "number_given: by whom" "ERROR: set 3 is in use by a launch"
ends
# Its launch lives, and so does its container, which has a name.
hold 'copies_hold 3'
printf 'bookstore/3|%s|bookstore-3-48211\n' "$owner" > "$FAKE/containers"
pick 3; is "number_given: 3 held by a launch with a container: refused" "1|" "$RC|$OUT"
says "number_given: by the container's name" "ERROR: set 3 is in use by bookstore-3-48211. End that first"
lib 'copies_drop 3'; says "drop: by the container's name too" "set 3 is in use by bookstore-3-48211, and stays"
ends; : > "$FAKE/containers"
pick 9; is "number_given: 9 is not there" "1|" "$RC|$OUT"
says "number_given: it says so" "there is no set 9"
for n in x 0 03 -1 1.5 '3 ' 99999999999999999999; do
  pick "$n"; is "number_given: [$n] is no number" "1|" "$RC|$OUT"
  says "number_given: [$n], it says so" "ERROR: --copy takes the number of a set, or new"
done

# ── Copies in a set ──────────────────────────────────────────────────────────

world
lib 'copies_pick ""; copies_ensure 1 "$1/bookstore" "$2/bookstore-1"; echo "$COPIES_PATH"; copies_ensure 1 "$1/specs" "$2/specs"; echo "$COPIES_PATH"; copies_repos 1 | tr "\0" "|"' "$O" "$WS"
is "ensure: both copies, and what the set holds" "$P/1/bookstore
$P/1/specs
bookstore|$O/bookstore|specs|$O/specs|" "$OUT"
is "ensure: the records" "launch made.bookstore made.specs original.bookstore original.specs path.bookstore path.specs" "$(cd "$P/.sets/1" && echo *)"
is "ensure: where the container has it" "$WS/bookstore-1" "$(cat "$P/.sets/1/path.bookstore")"
is "ensure: ignored files come along" secret "$(cat "$P/1/bookstore/local.env")"
pick; is "ensure: a set just made is free" "1|" "$OUT"
: > "$P/1/bookstore/stays"
lib 'copies_hold 1; copies_ensure 1 "$1/bookstore" /workspace/other; echo "$COPIES_PATH"' "$O"
is "ensure: a copy that is there is used" "$P/1/bookstore" "$OUT"
there "ensure: as it is" "$P/1/bookstore/stays"
is "ensure: its new place is on record" /workspace/other "$(cat "$P/.sets/1/path.bookstore")"
rm -rf "${P:?}/1/bookstore"
SANDBOX_COPIES_IGNORED=off lib 'copies_hold 1; copies_ensure 1 "$1/bookstore" "$2"' "$O" "$WS/bookstore-1"
there "ensure: one whose folder somebody removed is made again" "$P/1/bookstore/a.txt"
not_there "ensure: SANDBOX_COPIES_IGNORED=off leaves the ignored files out" "$P/1/bookstore/local.env"
SANDBOX_COPIES_IGNORED=no lib 'copies_hold 1; copies_ensure 1 "$1/bookstore" "$2"' "$O" "$WS/bookstore-1"
is "ensure: another value is refused" 1 "$RC"; says "ensure: and named" "SANDBOX_COPIES_IGNORED" "on or off"
lib 'copies_ensure 1 "$1/bookstore" "$2"' "$O" "$WS/bookstore-1"
is "ensure: nothing is made in a set this launch does not have" 1 "$RC"

original "$O/none"; g "$O/none" remote remove origin; mkdir -p "$O/plain" "$O/specs/sub"
for how in none:no-origin plain:not-git specs/sub:not-top; do
  lib 'copies_hold 2; rc=0; copies_ensure 2 "$1" /workspace/x || rc=$?; echo "$rc|$COPIES_WHY|$COPIES_PATH"; copies_release' "$O/${how%:*}"
  is "ensure: ${how#*:}: status 3 and the word" "3|${how#*:}|" "$OUT"
  is "ensure: ${how#*:}: nothing stays" "" "$(ls -A "$P/2" "$P/.sets/2" 2>/dev/null)"
done
rmdir "$O/specs/sub"

world
lib 'copies_pick ""; copies_ensure 1 "$1/gone" /workspace/x' "$O"
is "ensure: an original that is not there: status 1" 1 "$RC"
lib 'cd "$1"; copies_pick ""; copies_ensure 1 "" /workspace/x' "$O/specs"
is "ensure: an empty original is not the folder this runs in" "1|" "$RC|$OUT"
not_there "ensure: and nothing is copied" "$P/1/specs"
lib 'copies_pick ""; copies_ensure 1 "$1/gone" /workspace/x' "$O"
says "ensure: it says so, and how to go on" "ERROR: " "gone" "./runme.sh --no-copies" "SANDBOX_COPIES=off"
original "$O/linked"; mv "$O/linked/.git/config" "$TMP/elsewhere"; ln -s "$TMP/elsewhere" "$O/linked/.git/config"
lib 'copies_pick ""; copies_ensure 1 "$1/linked" /workspace/x' "$O"
is "ensure: an original whose settings lead out of it: status 1" 1 "$RC"
says "ensure: copy-make.sh's message, and how to go on" "leads out of the original" "./runme.sh --no-copies"
is "ensure: nothing of it stays" "" "$(ls -A "$P/1" 2>/dev/null; cd "$P/.sets/1" && rm -f "${P:?}/.sets/1/launch" && ls -A)"
original "$O/lender"; git clone -q --shared "$O/lender" "$O/borrower" 2>/dev/null
g "$O/borrower" remote set-url origin "$(git -C "$O/lender" remote get-url origin)"
lib 'copies_pick ""; copies_ensure 1 "$1/borrower" /workspace/x' "$O"
is "ensure: what copy-make.sh notes does not stop it" 0 "$RC"; says "ensure: and is passed on" "NOTE: the original takes objects from another repository"

original "$O/a/api"; original "$O/b/api"
world
lib 'copies_pick ""; for o in a b a b; do copies_ensure 1 "$1/$o/api" "$2/api-$o"; echo "$COPIES_PATH"; done' "$O" "$WS"
mapfile -t got <<< "$OUT"
is "same_name_other_original: two copies" "$P/1/api" "${got[0]}"
[[ "${got[1]:-}" =~ ^"$P"/1/api_[0-9]+$ ]] && pass "same_name_other_original: the second with a suffix" || fail "same_name_other_original: the second is ${got[1]:-}"
is "same_name_other_original: each is found again by its original" "${got[0]} ${got[1]:-}" "${got[2]:-} ${got[3]:-}"
is "same_name_other_original: and is of its own remote" "$(git -C "$O/b/api" remote get-url origin)" "$(git -C "${got[1]:-}" remote get-url origin 2>&1)"

# On a disk that takes x and X for one, as macOS's do.
original "$O/folds"
blob="$(git -C "$O/folds" hash-object -w a.txt)"
other="$(printf 'other\n' | git -C "$O/folds" hash-object -w --stdin)"
g "$O/folds" -c core.ignorecase=false update-index --add --cacheinfo "100644,$blob,README.md" --cacheinfo "100644,$other,readme.md"
g "$O/folds" commit -qm "two names"; g "$O/folds" push -q origin main
world
lib 'copies_pick ""; copies_ensure 1 "$1/folds" /workspace/x; copies_ensure 1 "$1/folds" /workspace/x' "$O"
is "never_free_again: the copy is made, and the launch goes on" 0 "$RC"
if [[ "$O/folds/.git/HEAD" -ef "$O/folds/.git/head" ]]; then
  says "never_free_again: it says that and why" "COPIES: set 1 will not be handed out again" "folds" "README.md" "readme.md"
  is "never_free_again: once" 1 "$(grep -c 'handed out again' "$TMP/err")"
else silent_on "never_free_again: nothing is said where the disk keeps both" "handed out again"; fi

# ── A launch that was stopped while it made a copy ───────────────────────────

world 1
edit 1
rm "${P:?}/.sets/1"/{original,made}.specs; gone_line > "$P/.sets/1/making.specs"
rm "${P:?}/1/specs/a.txt"; chmod 500 "$P/1/specs/.git"
[[ "$(uname)" != Darwin ]] || chflags uchg "$P/1/specs/.gitignore"
pick; is "stopped_while_making: its neighbour has work, so the set is passed over" "2|1" "$OUT"
not_there "stopped_while_making: the half copy is removed, locked files and all" "$P/1/specs"
is "stopped_while_making: with its records" "$P/.sets/1/*specs" "$(echo "$P/.sets/1"/*specs)"
is "stopped_while_making: the neighbour stays as it is" more "$(tail -n 1 "$P/1/bookstore/a.txt")"
world 1
gone_line > "$P/.sets/1/making.specs"; edit 1 specs
pick; is "stopped_while_making: a copy that was finished is none that was stopped" "2|1" "$OUT"
is "stopped_while_making: and keeps its work" more "$(tail -n 1 "$P/1/specs/a.txt")"
world 1
hours_ago() { local now; printf -v now '%(%s)T' -1; printf '%(%Y%m%d%H%M)T' "$(( now - $1 * 3600 ))"; }
for f in .new.1.2 .asked.1.2 .asked.1.2.new; do
  : > "$P/.sets/$f"; touch -t "$(hours_ago 25)" "$P/.sets/$f"
  : > "$P/.sets/${f/1.2/3.4}"; touch -t "$(hours_ago 23)" "$P/.sets/${f/1.2/3.4}"
done
: > "$P/.sets/.asked.3.4.now"; touch -t 200001010000 "$P/.sets/.asked.3.4.now"   # one in use
lib 'copies_hold 1'
is "leftovers: small files of launches that were stopped go after a day, others stay" ".asked.3.4 .asked.3.4.new .asked.3.4.now .new.3.4" "$(cd "$P/.sets" && echo .[an]*)"
there "leftovers: and nothing else" "$P/.sets/project"
# Containers of looks that were interrupted: docker removes one by itself only once it has run.
world 1 2
hold 'copies_hold 2'; dead="$(gone_line)"; alive="$(line_of "$HELD")"
{
  printf 'created\taaa1|%s|bookstore/%s\nexited\taaa2|%s|bookstore/%s\n' "$owner" "$dead" "$owner" "$dead"
  printf 'running\tbbb1|%s|bookstore/%s\n' "$owner" "$dead"             # still at work
  printf 'created\tbbb2|%s|bookstore/%s\n' "$owner" "$alive"            # of a launch that is just starting it
  printf 'created\tbbb3|%s|bookstore_7/%s\n' "$owner" "$dead"           # of another project
  printf 'created\tbbb4|sha256:another|bookstore/%s\n' "$dead"          # of another home
  printf 'created\tbbb5||bookstore/%s\ncreated\tbbb6|%s|bookstore/\n' "$dead" "$owner"   # nobody can tell
} > "$FAKE/judges"
: > "$FAKE/log"
lib 'copies_hold 1; copies_hold 3; copies_release'
is "judges_left: only those of this project whose launch is gone, and never with force" "rm aaa1 aaa2 " "$(grep '^rm ' "$FAKE/log")"
is "judges_left: asked for once in a launch" 1 "$(grep -c '^ps .*ai-containers.judge' "$FAKE/log")"
ends
for how in making. making.. making...; do
  world 1; gone_line > "$P/.sets/1/$how"
  pick; there "stopped_while_making: a record called $how removes nothing" "$P/1/bookstore/a.txt"
done
world 1; printf '%s\n' "$O/plain" > "$P/.sets/1/original."; mkdir -p "$O/plain"
lib 'copies_hold 1; copies_ensure 1 "$1" /workspace/x || true; echo "$COPIES_PATH"' "$O/plain"
is "ensure: a record without a name never gives a container the whole set" "" "$OUT"
world 1
rm "${P:?}/.sets/1/original.specs"; : > "$P/.sets/1/making.specs"
pick; is "stopped_while_making: with a record that says nothing: in doubt" "2|1" "$OUT"
lib 'copies_hold 1'; there "stopped_while_making: and it stays, also once a launch has the set" "$P/1/specs/a.txt"
for odd_line in 'no line of a process' "$O/specs" 7; do
  world 1; rm "${P:?}/.sets/1/original.specs"; printf '%s\n' "$odd_line" > "$P/.sets/1/making.specs"
  pick; is "stopped_while_making: a record that names no process [${odd_line##*/}]: in doubt" "2|1" "$OUT"
  lib 'copies_hold 1'; there "stopped_while_making: [${odd_line##*/}]: and the copy stays" "$P/1/specs/a.txt"
done

# The launcher alone is killed, and copy-make.sh goes on by itself. (These stand-ins write
# beside the copy, which nothing inside the wall can.)
mkdir "$TMP/slow"; cp -R "$ENG/." "$TMP/slow/"
printf '#!/usr/bin/env bash\nmkdir -p "$2"; echo half > "$2/half"; echo $$ > "$TMP/maker"\nfor (( i = 0; i < 1200; i++ )); do [[ ! -e "$TMP/enough" ]] || kill -KILL $$; sleep 0.05; done\n' > "$TMP/slow/copy-make.sh"
world; rm -f "${TMP:?}/maker" "${TMP:?}/enough"
ENG="$TMP/slow" SANDBOX_COPIES_WALL=off bash -c "$PRE"'copies_pick ""; copies_ensure 1 "$1/specs" /workspace/specs' launcher "$LAUNCHER" "$O" 2>/dev/null &
HELD=$!
for (( i = 0; i < 400; i++ )); do [[ ! -s "$TMP/maker" ]] || break; sleep 0.05; done
maker="$(line_of "$(cat "$TMP/maker")")"
ends
pick; is "stopped_while_making: while copy-make.sh still works there, the set is in use" "2|1" "$OUT"
says "stopped_while_making: which is said" "set 1 is in use by a launch"
pick 1; is "stopped_while_making: also for whoever asks for it by its number" "1|" "$RC|$OUT"
there "stopped_while_making: and nothing is taken from under it" "$P/1/specs/half"
: > "$TMP/enough"                  # it is no child of this shell, so it ends itself
for (( i = 0; i < 100; i++ )); do [[ -n "$maker" && "$(line_of "${maker%% *}")" == "$maker" ]] || break; sleep 0.05; done
pick; is "stopped_while_making: then its number is as good as new" "1|1" "$OUT"
not_there "stopped_while_making: and the half copy is gone" "$P/1/specs/half"

# "no process group of its own": once more, and no more than that.
printf '#!/usr/bin/env bash\necho x >> "$TMP/tries"\necho "ERROR: the copying has no process group of its own; try again" >&2; exit 1\n' > "$TMP/slow/copy-make.sh"
world; rm -f "${TMP:?}/tries"
ENG="$TMP/slow" SANDBOX_COPIES_WALL=off lib 'copies_pick ""; copies_ensure 1 "$1/specs" /workspace/specs' "$O"
is "ensure: no process group: tried twice, then given up" "1|2" "$RC|$(grep -c . "$TMP/tries")"
printf '#!/usr/bin/env bash\necho x >> "$TMP/tries"\necho "ERROR: objects/ cannot be read: somebody keeps changing it" >&2; exit 1\n' > "$TMP/slow/copy-make.sh"
rm -f "${TMP:?}/tries"
ENG="$TMP/slow" SANDBOX_COPIES_WALL=off lib 'copies_pick ""; copies_ensure 1 "$1/specs" /workspace/specs' "$O"
is "ensure: another reason is not tried again" "1|1" "$RC|$(grep -c . "$TMP/tries")"
says "ensure: somebody at work there: later" "somebody keeps changing it" "try again later"

# ── The wall around the copying ──────────────────────────────────────────────

# An engine whose wall is a script of the case's: $TMP/walled says what it was handed.
# The folder of the copy is there by then, and copy-make.sh here is one that takes that.
mkdir "$TMP/paper"; cp -R "$ENG/." "$TMP/paper/"; mv "$TMP/paper/copy-make.sh" "$TMP/paper/make.sh"
printf '#!/usr/bin/env bash\nif [[ -d "$2" ]]; then stat -c %%a "$2" 2>/dev/null || stat -f %%Lp "$2"; ls -A "$2"; rmdir "$2"; fi > "$TMP/folder"\nexec "$BASH" "${0%%/*}/make.sh" "$@"\n' > "$TMP/paper/copy-make.sh"
paper() { printf '#!/usr/bin/env bash\nprintf "%%s\\n" "$@" > "$TMP/walled"\n%s\n' "$1" > "$TMP/paper/copy-wall.sh"; rm -f "${TMP:?}/walled"; }
through='while [[ "$1" != -- ]]; do shift; done; shift; exec "$@"'
paper "$through"
world
ENG="$TMP/paper" SANDBOX_COPIES_WALL=on lib 'copies_pick ""; copies_ensure 1 "$1/specs" /workspace/specs; printf "%s\n" "$$"' "$O"
is "wall: on: the copy is made through it" "0 specs" "$RC $(ls "$P/1")"
is "wall: on: in a folder that is there, empty, and nobody else's" 700 "$(cat "$TMP/folder")"
line="$(tr '\n' ' ' < "$TMP/walled")"
is "wall: what it is handed: where to write, and whose the container is" \
  "--from $O/specs --write $P/1/specs --hide $SANDBOX_COPIES_DIR --label ai-containers.copying=bookstore/$OUT N --label ai-containers.copyset=bookstore/1 --label ai-containers.owner=$owner -- $BASH $TMP/paper/copy-make.sh $O/specs $P/1/specs " \
  "$(sed "s|\(copying=bookstore/$OUT\) [^ ]*|\1 N|" <<< "$line")"
rm -f "${TMP:?}/walled"
ENG="$TMP/paper" SANDBOX_COPIES_WALL="" lib 'copies_hold 2; copies_ensure 2 "$1/specs" /workspace/specs' "$O"
there "wall: not set is on" "$TMP/walled"
rm -f "${TMP:?}/walled"
ENG="$TMP/paper" SANDBOX_COPIES_WALL=off lib 'copies_hold 3; copies_ensure 3 "$1/specs" /workspace/specs' "$O"
is "wall: off: without it, and nothing is said" "0|" "$RC|$(said)"; not_there "wall: off: it is not asked" "$TMP/walled"
for how in yes ON 1 ' on'; do
  ENG="$TMP/paper" SANDBOX_COPIES_WALL="$how" lib 'copies_hold 4; copies_ensure 4 "$1/specs" /workspace/specs' "$O"
  is "wall: [$how] is refused" "1|" "$RC|$(ls -A "$P/4" 2>/dev/null)"; says "wall: [$how]: and named" "ERROR: SANDBOX_COPIES_WALL takes on, off or must; it is: $how"
done

# No wall to be had here.
paper 'printf "docker has gone\nBring it back.\n" >&2; exit 125'
world
ENG="$TMP/paper" SANDBOX_COPIES_WALL=on lib 'copies_pick ""; copies_ensure 1 "$1/specs" /workspace/specs; copies_ensure 1 "$1/bookstore" /workspace/bookstore' "$O"
is "no_wall: on: the copies are made" "0 bookstore specs" "$RC $(ls "$P/1" | tr '\n' ' ' | sed 's/ $//')"
says "no_wall: on: what is missing, what to do, and the setting" "WARNING: copies are made without the wall" "docker has gone. Bring it back." "SANDBOX_COPIES_WALL=off in sandbox.local.env"
is "no_wall: on: once in a launch" "1 1" "$(grep -c WARNING "$TMP/err") $(grep -c 'docker has gone' "$TMP/err")"
is "no_wall: on: no record of a copy half made" "$P/.sets/1/making.*" "$(echo "$P/.sets/1"/making.*)"
world
ENG="$TMP/paper" SANDBOX_COPIES_WALL=must lib 'copies_pick ""; rc=0; copies_ensure 1 "$1/specs" /workspace/specs || rc=$?; copies_release; exit "$rc"' "$O"
is "no_wall: must: nothing is copied, and nothing stays" "1|" "$RC|$(ls -A "$P/1" "$P/.sets/1" 2>/dev/null)"
says "no_wall: must: why, and how to go on" "ERROR: " "SANDBOX_COPIES_WALL is must" "docker has gone. Bring it back." "./runme.sh --no-copies"
silent_on "no_wall: must: no word of going on without" "WARNING"

# Whatever says that nothing was started: where something is there, it was, and nothing is
# started once more without the wall.
for how in ': > "$copy/x"' 'rmdir "$copy"; ln -s /nonexistent "$copy"' 'rmdir "$copy"; : > "$copy"' 'rmdir "$copy"'; do
  paper 'copy="${@: -1}"; '"$how"'; printf "it is busy\nWait.\n" >&2; exit 125'; : > "$TMP/folder"
  world
  ENG="$TMP/paper" SANDBOX_COPIES_WALL=on lib 'copies_pick ""; copies_ensure 1 "$1/specs" /workspace/specs' "$O"
  is "no_wall: something was made all the same [$how]: status 1, and nothing stays" "1|" "$RC|$(ls -A "$P/1" 2>/dev/null)"
  silent_on "no_wall: something was made all the same [$how]: no word of going on without" "WARNING"
done
# There is none only now: no copy, whatever the setting, and no advice about it.
paper 'echo "ERROR: there is no wall around the copying now: docker does not answer. Try again." >&2; exit 1'
for how in on must; do
  world
  ENG="$TMP/paper" SANDBOX_COPIES_WALL="$how" lib 'copies_pick ""; copies_ensure 1 "$1/specs" /workspace/specs' "$O"
  is "no_wall_now: $how: no copy, and nothing stays" "1|" "$RC|$(ls -A "$P/1" 2>/dev/null)"
  says "no_wall_now: $how: why" "docker does not answer. Try again."; silent_on "no_wall_now: $how: not that it could be done without" "SANDBOX_COPIES_WALL"
done
# Something may still be at work there: nobody touches it, and the set is not handed out.
half_made='echo half > "${@: -1}/half"; echo "ERROR: something that the copying started may still be at work" >&2; exit 126'
paper "$half_made"
world
ENG="$TMP/paper" SANDBOX_COPIES_WALL=on lib 'copies_pick ""; copies_ensure 1 "$1/specs" /workspace/specs' "$O"
is "wall: something may still be at work: status 1, and it stays, on record as half made" "1|half|making.specs" "$RC|$(ls -A "$P/1/specs")|$(cd "$P/.sets/1" && echo making.*)"
# On a Mac no container says how long. So it stays until the machine is started anew, which is
# as long as process 1 lives; then half a copy goes, and the one beside it is as it was.
world 1; rm -rf "${P:?}/1/specs" "${P:?}/.sets/1/"*.specs
OSTYPE=darwin99 ENG="$TMP/paper" SANDBOX_COPIES_WALL=on lib 'copies_hold 1; copies_ensure 1 "$1/specs" /workspace/specs; rc=$?; copies_release; exit "$rc"' "$O"
is "wall: something may still be at work, on a Mac: status 1, and it stays" "1|half" "$RC|$(ls -A "$P/1/specs")"
says "wall: something may still be at work, on a Mac: what became of the set" "ERROR: set 1 is put aside until this Mac is started anew"
is "wall: something may still be at work, on a Mac: after the reason for it" "ERROR: something that the copying started may still be at work" "$(grep -B1 'is put aside' "$TMP/err" | head -n 1)"
is "wall: something may still be at work, on a Mac: the record is process 1's" 1 "$(sed 's/ .*//' "$P/.sets/1/making.specs")"
pick; is "wall: something may still be at work, on a Mac: nobody gets that set" "2|1" "$OUT"
pick 1; is "wall: something may still be at work, on a Mac: nor by its number" "1|" "$RC|$OUT"
is "wall: something may still be at work, on a Mac: and nothing in it is touched" "half" "$(ls -A "$P/1/specs")"
echo "1 before_the_last_start" > "$P/.sets/1/making.specs"
pick; is "wall: something may still be at work, on a Mac: after a new start it is free again" "1|" "$OUT"
is "wall: something may still be at work, on a Mac: without the half, and with the other copy" "gone yes" "$([[ -e "$P/1/specs" ]] && echo there || echo gone) $([[ -d "$P/1/bookstore/.git" ]] && echo yes || echo no)"
# What is said comes from inside, so no word of it brings about a second try, which would tidy up.
paper 'echo tried >> "$TRIES"; echo "ERROR: no process group of its own" >&2; '"$half_made"
world; export TRIES="$TMP/tries"; rm -f "$TRIES"
OSTYPE=darwin99 ENG="$TMP/paper" SANDBOX_COPIES_WALL=on lib 'copies_pick ""; copies_ensure 1 "$1/specs" /workspace/specs; rc=$?; copies_release; exit "$rc"' "$O"
is "wall: something may still be at work: there is no second try, whatever was said" "1|half|tried" "$RC|$(ls -A "$P/1/specs")|$(tr '\n' ' ' < "$TRIES" | sed 's/ $//')"
# Where the system does not say when it began, it lives all the same: it is always there.
is "wall: process 1 lives where ps says nothing" "alive gone" \
  "$(bash -c 'cd "$1"; source ./copies-lib.sh; _seed_proc() { :; }; _copies_alive "1 x" && echo alive || echo dead; _copies_alive "99999999 x" && echo alive || echo gone' _ "$ENGINE_DIR" 2>&1 | tr '\n' ' ' | sed 's/ $//')"

# What copy-make.sh says and how it ends comes through, 125 being nobody else's.
paper "$through"
world
ENG="$TMP/paper" SANDBOX_COPIES_WALL=must lib 'copies_pick ""; rc=0; copies_ensure 1 "$1/plain" /workspace/x || rc=$?; echo "$rc|$COPIES_WHY"' "$O"
is "wall: nothing to copy: status 3 and the word" "3|not-git" "$OUT"
paper 'echo "ERROR: the files cannot be written: a.txt: smudge filter vault failed" >&2; exit 1'
ENG="$TMP/paper" SANDBOX_COPIES_WALL=on lib 'copies_pick ""; copies_ensure 1 "$1/specs" /workspace/x' "$O"
is "wall: a filter that must work and does not: no copy" "1|" "$RC|$(ls -A "$P/1" 2>/dev/null)"
says "wall: a filter that must work and does not: its name" "smudge filter vault failed"
silent_on "wall: a filter that must work and does not: anybody can print that, so no advice to do without the wall" "SANDBOX_COPIES_WALL"

# The one that started it is killed. On Linux its container ends a moment later, and only
# then is what it left removed.
paper ': > "${@: -1}/half"; kill -KILL "$$"'
world; printf 'c1\nc1\n' > "$FAKE/copying-for"
ENG="$TMP/paper" SANDBOX_COPIES_WALL=on lib 'copies_pick ""; copies_ensure 1 "$1/specs" /workspace/x' "$O"
is "wall: killed: its status, and nothing of the half copy" "137|" "$RC|$(ls -A "$P/1" 2>/dev/null)"
if [[ "$OSTYPE" == linux* && -z "$REAL_DOCKER" ]]; then is "wall: killed: not before its container was gone" "3 " "$(grep -c '^ps --filter label=ai-containers.copying=' "$FAKE/log") $(cat "$FAKE/copying-for")"; fi
# A launch that is gone with its records, while such a container still runs.
world 1; printf 'bookstore/1|%s|ai-containers-copying-77-1\n' "$owner" > "$FAKE/containers"
pick; is "wall: a set that something is still copying into is in use" "2|1" "$OUT"; says "wall: by a launch" "set 1 is in use by a launch"
world 1; dead="$(gone_line)"
printf 'created\tccc1|%s|bookstore/%s\nexited\tccc2|%s|bookstore/%s\nrunning\tddd1|%s|bookstore/%s\n' "$owner" "$dead" "$owner" "$dead" "$owner" "$dead" > "$FAKE/copyings"
lib 'copies_hold 1; copies_hold 3; copies_release'
is "wall: containers that never ran are cleared, as a judge's are" "rm ccc1 ccc2 " "$(grep '^rm ' "$FAKE/log")"

# ── Judging ──────────────────────────────────────────────────────────────────

piped() { tr '\t' '|' <<< "$OUT"; }
world 1
edit 1
lib 'copies_judge 1'
is "copies_judge: each record with its repository" "bookstore|HEAD|.|main
bookstore|WORK|.|change|1
bookstore|DONE
specs|HEAD|.|main
specs|DONE" "$(piped)"
is "copies_judge: one container for the whole set" 1 "$(calls run)"
is "copies_judge: 0 where all of it was read" 0 "$RC"
lib 'copies_judge 1 --first'; is "copies_judge: --first ends at the first thing, with status 1" "1|bookstore|HEAD|.|main
bookstore|WORK|.|change|1" "$RC|$(piped)"
touch -t 200001010000 "$P/.sets/1/made.specs"; touch -t 209901010000 "$P/.sets/1/made.bookstore"
echo x > "$P/1/specs/new.env"
lib 'copies_judge 1 --ignored'
is "copies_judge: --ignored: what is newer than the copy, by each one's own date" "specs|IGNORED|new.env" "$(piped | grep IGNORED)"
: > "$FAKE/dies"
lib 'copies_judge 1'
is "copies_judge: 1 where not, and a record for each" "1|bookstore specs " "$RC|$(awk -F'\t' '$2 == "WORK" && $4 == "unread" {print $1}' <<< "$OUT" | tr '\n' ' ')"

# What it says on stderr can hold a file's name, with a newline and all, and is no record.
world 1
mkdir "$TMP/loud"; cp -R "$ENG/." "$TMP/loud/"
printf '#!/usr/bin/env bash\nprintf "HEAD\\t.\\tmain\\n"; printf "x: odd name\\nDONE\\nbookstore\\tDONE\\nspecs\\tDONE\\n" >&2; exit 1\n' > "$TMP/loud/copy-judge.sh"
ENG="$TMP/loud" pick
is "judge_fails: DONE on the wrong stream is none" "2|1" "$OUT"
says "judge_fails: what it said there is the reason" "x: odd name"
ENG="$TMP/loud" lib 'copies_judge 1'
is "judge_fails: nor is it passed on as a record" "1|" "$RC|$(piped | grep -E '^(bookstore|specs)\|DONE')"

# Two originals that had the same place in the container, as after a new SPECS_PATH.
world 1
printf '%s\n' "$WS/specs" > "$P/.sets/1/path.bookstore"
pick; is "one_place_twice: both are looked at" "1|" "$OUT"
edit 1 specs
pick; is "one_place_twice: and count" "2|1" "$OUT"

world 1
echo note > "$P/1/note.txt"; : > "$P/1/.DS_Store"
pick; is "stranger: what no launch made is in the set's folder" "2|1" "$OUT"
says "stranger: it is named" "note.txt"
lib 'copies_judge 1'; is "stranger: copies_judge tells of it" "note.txt|WORK|.|unread" "$(piped | grep '^note' | cut -d'|' -f1-4)"
rm "${P:?}/1/note.txt"; pick; is "stranger: Finder's .DS_Store is none" "1|" "$OUT"
rm "${P:?}/.sets/1/original.specs"; pick; is "stranger: a copy whose record is lost" "2|1" "$OUT"
world 1; rm "${P:?}/.sets/1/path.specs"; pick; is "stranger: a copy whose place is not on record" "2|1" "$OUT"
world 1; mv "$P/1/specs" "$TMP/moved"; ln -s "$TMP/moved" "$P/1/specs"; pick; is "stranger: a link in a copy's place" "2|1" "$OUT"
world; mkdir "$P/1"; echo x > "$P/1/x"; pick; is "stranger: a folder without any record is no new set" "2|1" "$OUT"
there "stranger: and stays" "$P/1/x"
if [[ "$(id -u)" != 0 ]]; then
  chmod 0 "$P/1"; pick; is "stranger: one that may not be read is in doubt" "2|1" "$OUT"
  pick new; is "stranger: nor is it a new one" "2|1" "$OUT"; chmod 700 "$P/1"
fi

work_of() { lib 'copies_work 1'; }
work_known() { lib 'copies_remember 1; copies_work 1'; }
world 1; work_of; is "work: a free set: nothing, and status 0" "0|" "$RC|$OUT"
g "$P/1/bookstore" checkout -qb feat/PRD-12-3; commit_in "$P/1/bookstore" b.txt; commit_in "$P/1/bookstore" c.txt
work_known; is "work: a branch and its commits" "1|bookstore: feat/PRD-12-3, 2 commits not pushed" "$RC|$OUT"
g "$P/1/bookstore" checkout -q main; edit 1; echo x > "$P/1/bookstore/n1"; echo x > "$P/1/bookstore/n2"
commit_in "$P/1/specs" s.txt
work_known; is "work: no more than three things" "1|bookstore: feat/PRD-12-3, 2 commits not pushed, 1 file changed; and 2 more" "$RC|$OUT"
world 1; commit_in "$P/1/specs" s.txt; echo x > "$P/1/specs/n"
work_known; is "work: on main, and a new file" "1|specs: 1 commit of main not pushed, 1 new file" "$RC|$OUT"
world 1; edit 1; g "$P/1/bookstore" stash; work_of; is "work: a stash" "1|bookstore: 1 stash" "$RC|$OUT"
world 1; git -C "$P/1/bookstore" rev-parse HEAD > "$P/1/bookstore/.git/MERGE_HEAD"; : > "$P/1/bookstore/.git/index.lock"
work_known; is "work: half done, and a git that was stopped" "1|bookstore: merge half done, index.lock left by a git that was stopped" "$RC|$OUT"
world 1; g "$P/1/bookstore" checkout -q --detach; work_of
is "work: a main checkout on no branch is not free" "1|bookstore: stands on no branch" "$RC|$OUT"
world 1; mkdir -p "$P/1/bookstore/.claude"; : > "$P/1/bookstore/.git/objects/info/alternates"; echo /x > "$P/1/bookstore/.git/objects/info/alternates"; work_of
[[ "$RC|$OUT" == "1|bookstore: not checked: "* ]] && pass "work: what could not be read" || fail "work: what could not be read: $RC|$OUT"

# A linked worktree names its place by an absolute path: it has to be judged there.
world 1
mv "$P/1/bookstore" "$WS/bookstore-1"
g "$WS/bookstore-1" worktree add -q --detach .claude/worktrees/x
mv "$WS/bookstore-1" "$P/1/bookstore"
pick; is "worktree_judged_at_its_path: one with nothing in it is known, and holds nobody back" "1|" "$OUT"
echo more >> "$P/1/bookstore/.claude/worktrees/x/a.txt"
work_of; is "worktree_judged_at_its_path: with an edit: unfinished" "1|bookstore: 1 file changed in .claude/worktrees/x" "$RC|$OUT"

# What the user's own ignore file hides.
world 1; mkdir "$P/1/specs/.mine"; echo x > "$P/1/specs/.mine/x"
printf '.mine/\n' > "$TMP/my-ignore"
pick; is "global_ignore: without it the set is not free" "2|1" "$OUT"
git config --file "$TMP/gitconfig" core.excludesFile "$TMP/my-ignore"
pick; is "global_ignore: the file core.excludesFile names" "1|" "$OUT"
git config --file "$TMP/gitconfig" --unset core.excludesFile
pick; is "global_ignore: another file, another answer" "2|1" "$OUT"
mkdir -p "$HOME/.config/git"; printf '.mine/\n' > "$HOME/.config/git/ignore"
pick; is "global_ignore: ~/.config/git/ignore where none is named" "1|" "$OUT"
printf '#\n' > "$HOME/.config/git/ignore"
pick; is "global_ignore: once it says something else, the set is looked at again" "2|1" "$OUT"
# A link that is turned to a file that was there before: no change time says so.
printf '#\n' > "$TMP/older"; printf '.mine/\n' > "$TMP/hides"
rm "${HOME:?}/.config/git/ignore"; ln -s "$TMP/hides" "$HOME/.config/git/ignore"
sleep 1; lib 'copies_remember 1; copies_work 1'; is "global_ignore: through a link" "0|" "$RC|$OUT"
ln -sfn "$TMP/older" "$HOME/.config/git/ignore"
work_of; is "global_ignore: a link that leads to another file now" "1|specs: 1 new file" "$RC|$OUT"
# The same where the system has no `readlink -f`, as macOS before 12.3.
# The link is relative; what only_own() would take for a path is its text.
own "$HOME/.config/git/ignore"
rm "${HOME:?}/.config/git/ignore"; command ln -s ../../hides "$HOME/.config/git/ignore"; cp "$TMP/hides" "$HOME/hides"; cp "$TMP/older" "$HOME/older"
none='readlink() { [[ "$1" != -f ]] || return 1; command readlink "$@"; }; greadlink() { return 1; }; '
sleep 1; lib "$none"'copies_remember 1; copies_work 1'; is "global_ignore: through a link, without readlink -f" "0|" "$RC|$OUT"
command ln -sfn ../../older "$HOME/.config/git/ignore"
lib "$none"'copies_work 1'; is "global_ignore: and to another file" "1|specs: 1 new file" "$RC|$OUT"
rm "${HOME:?}/.config/git/ignore"
git config --file "$TMP/gitconfig" core.excludesFile /dev/null

# ── What is remembered ───────────────────────────────────────────────────────

world 1
lib 'copies_remember 1'; is "remembered: judged once" "0|1" "$RC|$(calls run)"
pick; is "remembered: the next launch gets it" "1|" "$OUT"
is "remembered: docker was not asked again" 1 "$(calls run)"
not_there "remembered: the answer goes with the set: a launch that is killed keeps none" "$P/.sets/1/judged"
lib 'copies_remember 1'; pick; is "remembered: and so on, once for each launch" "1| 2" "$OUT $(calls run)"
lib 'copies_remember 1'; pick 1; not_there "remembered: also where the set was asked for" "$P/.sets/1/judged"
# The clock was ahead when it was asked, and is right now: what is changed since is older.
world 1; lib 'copies_remember 1'
touch -t 209901010000 "$P/.sets/1/judged"; edit 1
pick; is "remembered: an answer from the future is none" "2|1" "$OUT"
lib 'copies_remember 1'; touch -t 209901010000 "$P/.sets/1/judged"; before="$(calls run)"
work_of; is "remembered: whatever it says" "1|bookstore: 1 file changed $(( before + 1 ))" "$RC|$OUT $(calls run)"
world 1; edit 1
pick; first="$(grep 'set 1' "$TMP/err")"; pick
is "remembered_unfinished: also where a launch looked" 1 "$(calls run)"
is "remembered_unfinished: with the same line, and no other" "$first" "$(cat "$TMP/err")"

before=0
kept() { world 1; lib 'copies_remember 1'; before="$(calls run)"; }
changed() {  # <what> <expected>: judged anew, once
  pick; is "changed_since: $1" "$2 $(( before + 1 ))" "$OUT $(calls run)"
}
# RED UNTIL feat/copies-fixes IS HERE: the library asks copy-judge.sh again, as it should,
# and that one, which goes by size and date, has to compare the contents then.
kept; touch -r "$P/1/bookstore/a.txt" "$TMP/date"; printf 'A.txt\n' > "$P/1/bookstore/a.txt"; touch -r "$TMP/date" "$P/1/bookstore/a.txt"
changed "an edit that keeps size and date (needs the copy-judge.sh of feat/copies-fixes)" "2|1"
kept; echo x > "$P/1/specs/x"; rm "${P:?}/1/specs/x"; changed "a file made and removed again" "1|"
kept; g "$P/1/specs" fetch -q origin; changed "a git fetch" "1|"
kept; echo other > "$P/1/bookstore/local.env"; changed "an ignored file" "1|"
kept; mkdir "$P/1/specs/.claude"; lib 'copies_remember 1'; before="$(calls run)"
mv "$P/1/specs/.claude" "$P/1/specs/.other"; changed "a folder renamed" "1|"
kept; edit 1; changed "an edit" "2|1"
kept; cp "$ENG/copy-judge.sh" "$TMP/judge"; cat "$TMP/judge" > "$ENG/copy-judge.sh"; changed "another copy-judge.sh" "1|"
if [[ "$(id -u)" != 0 ]]; then
  kept; mkdir "$P/1/bookstore/.claude"; lib 'copies_remember 1'; chmod 0 "$P/1/bookstore/.claude"; before="$(calls run)"
  changed "a folder that may not be entered" "2|1"; chmod 700 "$P/1/bookstore/.claude"
fi

kept; lib 'find() { return 1; }; copies_work 1'
is "changed_since: a look for changes that failed counts as one" "$(( before + 1 ))" "$(calls run)"

world 1
printf 'echo more >> %q\n' "$P/1/bookstore/a.txt" > "$FAKE/during"
lib 'copies_remember 1'; rm "${FAKE:?}/during"
pick; is "changed_while_judged: the next launch sees it" "2|1" "$OUT"

for how in none empty link one-missing; do
  kept
  judged="$P/.sets/1/judged"; touch -r "$judged" "$TMP/date"
  case "$how" in
    none) grep -v DONE "$judged" > "$TMP/answer"; cat "$TMP/answer" > "$judged" ;;
    empty) : > "$judged" ;;
    link) mv "$judged" "$TMP/answer"; ln -s "$TMP/answer" "$judged" ;;
    one-missing) grep -v '^specs' "$judged" > "$TMP/answer"; cat "$TMP/answer" > "$judged" ;;
  esac
  touch -r "$TMP/date" "$judged"
  pick; is "not_remembered ($how): judged anew" "1| $(( before + 1 ))" "$OUT $(calls run)"
done
world 1; : > "$FAKE/dies"; lib 'copies_remember 1'; is "not_remembered: an answer that failed" 1 "$RC"
not_there "not_remembered: is not kept" "$P/.sets/1/judged"
REAL_STAT="$(command -v stat)"; export REAL_STAT
cat > "$TMP/bin/stat" <<'FAKE_STAT'
#!/usr/bin/env bash
if [[ "$1 $2 $3" == '-f -c %T' ]]; then echo "$DISK"; exit 0; fi
exec "$REAL_STAT" "$@"
FAKE_STAT
chmod +x "$TMP/bin/stat"
for DISK in v9fs fuseblk '' ext2/ext3; do
  export DISK
  world 1; lib 'OSTYPE=linux-gnu; copies_remember 1 || true; copies_pick ""; echo "$COPIES_SET"'
  if [[ "$DISK" == ext2/ext3 ]]; then is "remembered: on a disk of Linux's own" 1 "$(calls run)"
  else is "not_remembered: on a Windows drive [$DISK]" 2 "$(calls run)"; fi
done
rm "${TMP:?}/bin/stat"; hash -r

# ── Whose folder it is ───────────────────────────────────────────────────────

mkdir -p "$TMP/two/bookstore/.ai-containers" "$TMP/three/bookstore/.ai-containers"
world; rm -rf "${SANDBOX_COPIES_DIR:?}"
find_it() {  # <launcher directory> [--make [<original>…]]: the status, and the folder's name
  p_timeout 60 bash -c 'set -euo pipefail; source "$ENG/copies-lib.sh"; rc=0; copies_project "$@" || rc=$?; echo "$rc|${COPIES_PROJECT#"$SANDBOX_COPIES_DIR"/}"' _ "$@" 2>"$TMP/err"
}
is "two_projects_one_name: without --make nothing is made" "1|" "$(find_it "$LAUNCHER")"
not_there "two_projects_one_name: not even the copies' folder" "$SANDBOX_COPIES_DIR"
is "two_projects_one_name: the first gets the name" "0|bookstore" "$(find_it "$LAUNCHER" --make)"
second="$(find_it "$TMP/two/bookstore/.ai-containers" --make)"
[[ "$second" =~ ^0\|bookstore_[0-9]+$ ]] && pass "two_projects_one_name: the second a suffix" || fail "two_projects_one_name: the second got $second"
is "two_projects_one_name: each finds its own again" "0|bookstore $second" "$(find_it "$LAUNCHER") $(find_it "$TMP/two/bookstore/.ai-containers")"
is "two_projects_one_name: a third has none" "1|" "$(find_it "$TMP/three/bookstore/.ai-containers")"
rm -rf "${P:?}"
is "two_projects_one_name: the second keeps its own where the name is free again" "$second" "$(find_it "$TMP/two/bookstore/.ai-containers" --make)"
# Two first launches at one moment: the other one makes the folder after this one has found
# none of its own, and before it asks whether the name can be had.
world; rm -rf "${SANDBOX_COPIES_DIR:?}"
first_two="$(p_timeout 60 bash -c 'set -euo pipefail; source "$ENG/copies-lib.sh"
  eval "as_it_is$(declare -f _copies_claimable)"
  _copies_claimable() {
    [[ -e "$1/.sets/project" ]] || bash -c "source \"\$ENG/copies-lib.sh\"; copies_project \"\$1\" --make" _ "$launcher"
    as_it_is_copies_claimable "$1"
  }
  launcher="$1"; copies_project "$1" --make; echo "${COPIES_PROJECT##*/}"' _ "$LAUNCHER" 2>"$TMP/err")"
is "two_first_launches: both get the one folder" "bookstore" "$first_two"
is "two_first_launches: and there is no other" "bookstore" "$(ls "$SANDBOX_COPIES_DIR")"
world; rm -rf "${SANDBOX_COPIES_DIR:?}"
mkdir -p "$P"; echo mine > "$P/file"
[[ "$(find_it "$LAUNCHER" --make)" =~ ^0\|bookstore_[0-9]+$ ]] && pass "two_projects_one_name: a folder of the user's own is not taken" || fail "a folder of the user's own is taken"
is "two_projects_one_name: nor written to" file "$(ls -A "$P")"
world 1; : > "$P/.sets/project"
[[ "$(find_it "$LAUNCHER" --make)" =~ ^0\|bookstore_[0-9]+$ ]] && pass "two_projects_one_name: nor one that does not say whose it is" || fail "a folder with an empty record is taken"
says "two_projects_one_name: which is said" "$P does not say whose sets it holds"

unset SANDBOX_COPIES_DIR
folder() { bash -c 'set -euo pipefail; source "$ENG/copies-lib.sh"; copies_dir' 2>"$TMP/err"; }
is "copies_dir: the default" "$HOME/ai-containers-copies" "$(folder)"
is "copies_dir: as sandbox.local.env has it" "$HOME/x" "$(SANDBOX_COPIES_DIR=\~/x/ folder)"
is "copies_dir: a relative one is refused" "1|" "$(rc=0; out="$(SANDBOX_COPIES_DIR=x folder)" || rc=$?; echo "$rc|$out")"
says "copies_dir: and why" "ERROR: SANDBOX_COPIES_DIR" "absolute path"
mkdir "$TMP/real"; ln -s "$TMP/real" "$TMP/link"
SANDBOX_COPIES_DIR="$TMP/link" lib 'echo made'; is "copies_dir_is_a_link: refused" "2|" "$RC|$OUT"
says "copies_dir_is_a_link: and why" "is a link" "$TMP/real"
is "copies_dir_is_a_link: nothing is made there" "" "$(ls -A "$TMP/real")"
: > "$TMP/file"
SANDBOX_COPIES_DIR="$TMP/file/x" lib 'echo made'; is "copies_dir_not_writable: refused" "2|" "$RC|$OUT"
says "copies_dir_not_writable: and why" "ERROR: " "$TMP/file/x" "SANDBOX_COPIES_DIR"
if [[ "$(id -u)" != 0 ]]; then
  mkdir -m 500 "$TMP/closed"
  SANDBOX_COPIES_DIR="$TMP/closed" lib 'echo made'; is "copies_dir_not_writable: a folder that is there" "2|" "$RC|$OUT"
  says "copies_dir_not_writable: with the system's reason" "Permission denied" "$TMP/closed"
fi
SANDBOX_COPIES_DIR="$O/bookstore/copies" lib 'echo made'; is "copies_dir_in_an_original: in the project" "2|" "$RC|$OUT"
says "copies_dir_in_an_original: and why" "$O/bookstore/copies" "lies in"
not_there "copies_dir_in_an_original: nothing was made" "$O/bookstore/copies"
is "copies_dir_in_an_original: one that the launch names" "2|" "$(SANDBOX_COPIES_DIR="$O/specs/copies" find_it "$LAUNCHER" --make "$O/bookstore" "$O/specs")"
not_there "copies_dir_in_an_original: nothing was made there either" "$O/specs/copies"
SANDBOX_COPIES_DIR="$O/specs/copies" lib 'copies_pick ""; copies_ensure 1 "$1/specs" /workspace/specs' "$O"
is "copies_dir_in_an_original: at the latest when it is to be copied" 1 "$RC"; says "copies_dir_in_an_original: with the reason" "lies in"
rm -rf "${O:?}/specs/copies"
world 1
lib 'copies_pick new; copies_ensure 2 "$1" /workspace/x' "$P/1/bookstore"
is "copies_dir_in_an_original: a copy is no original" 1 "$RC"; says "copies_dir_in_an_original: it says so" "is a copy itself"

# ── Removing ─────────────────────────────────────────────────────────────────

world 1 2
hold 'copies_hold 1'
lib 'copies_drop 1'; is "drop: a held one is refused" 1 "$RC"; says "drop: by whom" "set 1 is in use by a launch"
there "drop: and stays" "$P/1/bookstore/a.txt"
ends
printf 'bookstore/1|%s|bookstore-1-9\n' "$owner" > "$FAKE/containers"
lib 'copies_drop 1'; is "drop: one that a container has, too" 1 "$RC"
: > "$FAKE/containers"
chmod 500 "$P/1/bookstore/.git"; edit 1
lib 'copies_drop 1; copies_sets'; is "drop: the set is gone" "0|2" "$RC|$OUT"
is "drop: with its folder and its records" "2|2" "$(ls "$P")|$(cd "$P/.sets" && echo [0-9]*)"
lib 'copies_hold 2; copies_drop 2'; is "drop: one that this launch has itself" 0 "$RC"
lib 'copies_drop 7'; is "drop: one that is not there" 2 "$RC"; says "drop: it says so" "there is no set 7"

# Killed at one step after the other: what then still counts as a copy is whole, and the
# next launch gets no half one.
names_in() { (cd "$1" && find . | LC_ALL=C sort | cksum); }
whole() {  # each copy in set 1, or each that the library calls finished
  local r
  for r in "$@"; do [[ "$(names_in "$P/1/$r" 2>&1)" == "$(names_in "$TMP/template/$r")" ]] || return 1; done
}
halves=0 lost=0 stops=0
for (( at = 1; at < 1000; at += 13 )); do
  world 1
  lib '_at="$1" _step=0; copies_hold 1; set -T; trap '\''(( ++_step != _at )) || kill -KILL $$'\'' DEBUG; copies_drop 1; trap - DEBUG' "$at"
  (( RC != 0 )) || break
  stops=$(( stops + 1 ))
  lib 'copies_repos 1 | while IFS= read -r -d "" r && IFS= read -r -d "" _; do echo "$r"; done'
  mapfile -t got <<< "$OUT"; [[ -z "$OUT" ]] || whole "${got[@]}" || halves=$(( halves + 1 ))
  pick
  [[ "$OUT" == "1|" || "$OUT" == "1|1" ]] || lost=$(( lost + 1 ))
  mapfile -t got < <(ls "$P/1" 2>/dev/null); (( ${#got[@]} == 0 )) || whole "${got[@]}" || halves=$(( halves + 1 ))
done
is "drop: interrupted at any step, no half copy looks finished" 0 "$halves"
is "drop: and the next launch clears it away" 0 "$lost"
if (( stops > 3 )); then pass "drop: it was interrupted $stops times"; else fail "drop: it was interrupted only $stops times"; fi

world 1
lib '_copies_rm() { rm "${1:?}/bookstore/a.txt"; kill -KILL $$; }; copies_drop 1'
lib 'copies_repos 1'; is "drop: stopped in the middle of a copy, that one is finished no more" "" "$OUT"
pick; is "drop: and what is left of the set goes with the next launch" "1|1" "$OUT"

# ── Names ────────────────────────────────────────────────────────────────────

odd="$TMP/orig/Bücher & 'mehr': 1"
original "$odd"; mkdir "$odd/.ai-containers"
bidi=$'feat/x\xe2\x80\xaey'
original "$O/@"
world
lib 'copies_pick ""; copies_ensure 1 "$1" "$2"; echo "$COPIES_PATH"' "$O/@" "$WS/at"
[[ "$OUT" =~ ^"$P"/1/_[0-9]+$ ]] && pass "odd_names: @, which would name every entry of a list, is replaced" || fail "odd_names: @: $OUT ($(said))"
was="$LAUNCHER" LAUNCHER="$odd/.ai-containers"
world; rm -rf "${SANDBOX_COPIES_DIR:?}"
lib 'copies_pick ""; copies_ensure 1 "$1" "$2"; echo "$COPIES_PATH"' "$odd" "$WS/$(basename "$odd")-1"
is "odd_names: the copy has the original's name" "${odd##*/}" "${OUT##*/}"
[[ "$OUT" =~ /B_+cher_+mehr_+1/1/ ]] && pass "odd_names: and the project a plain one" || fail "odd_names: the project's folder: $OUT"
copy="$OUT"; own "$copy"
pick; is "odd_names: it is judged, and free" "1|" "$OUT"
g "$copy" checkout -qb "$bidi"
pick; is "odd_names: and not free" "2|1" "$OUT"
says "odd_names: with the branch" "feat/x?y"
if LC_ALL=C grep -qE $'[\x01-\x09\x0b-\x1f\x7f]|\xe2\x80\xae' "$TMP/err"; then fail "odd_names: control characters are printed: $(od -c "$TMP/err" | head)"
else pass "odd_names: no control character is printed"; fi
LC_ALL=C lib 'copies_sets'; is "odd_names: the project is found in another locale" 1 "$OUT"
two="$TMP/orig/two"$'\n'"lines"
original "$two"
lib 'copies_pick new; copies_ensure "$COPIES_SET" "$1" "$2"; echo "${COPIES_PATH##*/}"; copies_repos "$COPIES_SET" | tr "\0" "|"' "$two" "$WS/lines"
[[ "$OUT" =~ ^(two_lines_[0-9]+)$'\n'(two_lines_[0-9]+)\|(.*)\|$ && "${BASH_REMATCH[1]}" == "${BASH_REMATCH[2]}" && "${BASH_REMATCH[3]}" == "$two" ]] \
  && pass "odd_names: a name with a newline is replaced, the original's path is not" || fail "odd_names: a newline: $OUT ($(said))"
LAUNCHER="$was"

if [[ -e "$FAKE/bad" ]]; then fail "docker was only asked for what the fake allows: $(sort -u "$FAKE/bad")"
else pass "every docker run was read-only, without network, as the user, with a time limit"; fi

[[ ! -e "$TMP/refused" ]] || { printf 'SCAFFOLD-FAILED: %s\n' "$(cat "$TMP/refused")"; exit 1; }
printf '\n%d failure(s)\n' "$fails"
exit "$(( fails > 0 ))"
