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
unset SANDBOX_COPIES SANDBOX_COPIES_DIR SANDBOX_COPIES_IGNORED SANDBOX_COPIES_WALL SANDBOX_COPIES_MINUTES SANDBOX_UID SANDBOX_GID SANDBOX_CONF \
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
# shellcheck source=lib-copies.sh
source "$(dirname "${BASH_SOURCE[0]}")/lib-copies.sh"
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
# After a commit git tidies up in the background, and a .git that changes then looks like somebody's work.
git config --file "$TMP/gitconfig" maintenance.auto false
git config --file "$TMP/gitconfig" gc.auto 0

# The engine is a copy, so that no sandbox.local.env of this checkout is read.
command cp "$ENGINE_DIR"/{bash-floor,sandbox-common,tools-lib,copies-lib,copies-volumes,copy-judge,copy-make,copy-wall}.sh "$ENGINE_DIR/Dockerfile.seed" "$ENG/" \
  && command cp -R "$ENGINE_DIR/tools.d" "$ENG/" || scaffold "a copy of the engine"
# A look has 30 s. Here copy-judge.sh runs on this machine and not in a container on Linux, and
# on a busy Mac, where each process takes long to start, that is not enough for the small
# repositories of this test either.
sed 's/^_copies_limit=30 /_copies_limit=150 /' "$ENGINE_DIR/copies-lib.sh" > "$ENG/copies-lib.sh"
is_limit="$(sed -n 's/^_copies_limit=\([0-9]*\) .*/\1/p' "$ENGINE_DIR/copies-lib.sh" "$ENG/copies-lib.sh" | paste -sd ' ' -)"
[[ "$is_limit" == '30 150' ]] && pass "a look has 30 s, and longer in this test" || scaffold "the limit of a look: $is_limit"

# ── The fake docker ──────────────────────────────────────────────────────────
# $FAKE/log         each call, one line
# $FAKE/containers  what `docker ps` finds: <label>|<owner>|<name>
# $FAKE/judges      containers of judges: <state><tab><id>|<owner>|<label>
# $FAKE/copyings    the same of those that copy
# $FAKE/copying-for  how often one of those is still there when it is asked: a line each time
# $FAKE/bad         runs that it refused
# $FAKE/hanging     the process of a run that hangs
# $FAKE/desktop     it does as Docker Desktop on a Mac: a folder that something is mounted over gets a new
#                   change time, when the container starts and when it ends
# and switches: silent, no-image, build-fails, dies, killed, hangs, ps-hangs, no-done, during
# (run after the judge, before the container ends)
export DOCKER_MOUNTS="$REPO_DIR/tests/lib-docker-mounts.sh"
cat > "$TMP/bin/docker" <<'FAKE_DOCKER'
#!/usr/bin/env bash
GIVEN=("$@")                     # for the real one, which takes no other form of them
source "$DOCKER_MOUNTS"; mounts_as_v "$@"; set -- "${MOUNTS_AS_V[@]}"
set -uo pipefail
{ printf '%q ' "$@"; echo; } >> "$FAKE/log"
bad() { printf '%s\n' "$1" >> "$FAKE/bad"; printf 'docker: %s\n' "$1" >&2; exit 125; }
if [[ -e "$FAKE/silent" ]]; then printf 'Cannot connect to the Docker daemon\n' >&2; exit 1; fi
if [[ -n "$REAL_DOCKER" ]]; then
  case "$*" in *[\ /]ai-containers-copying-*|'version --format '*|'context inspect '*|'info --format {{.DockerRootDir}}'*|'image inspect --format {{.Id}} '*|'ps --filter label=ai-containers.copying='*) exec "$REAL_DOCKER" "${GIVEN[@]}" ;; esac
fi
case "$1" in
  info) printf '[]\n' ;;
  ps) [[ "$*" == *--format* ]] || bad "ps: $*"
      [[ ! -e "$FAKE/ps-hangs" ]] || { echo $$ > "$FAKE/hanging"; exec sleep 60; }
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
  build) printf '%s|%s\n' "${BUILDX_GIT_INFO-}" "${BUILDX_GIT_LABELS-}" > "$FAKE/buildx"
         [[ ! -e "$FAKE/build-fails" ]] || { echo 'no network' >&2; exit 1; }
         rm -f "${FAKE:?}/no-image" ;;
  rm) ;;
  run)
    shift
    gone="" net="" ro="" tmpfs="" user="" name="" entry="" placed=() beside=() judge="" lists="" ignore="" mem="" swap="" pids="" mark="" of=""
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
        /copy-judge.sh) [[ "$from" == */.sets/.asked.*.lists/judge/copy-judge.sh ]] || bad "copy-judge.sh by a path that somebody could put another one at: $from"; judge="$from" ;;
        /walked) [[ -d "$from" && "$from" == */.sets/.asked.*.lists ]] || bad "lists that are none: $from"; lists="$from" ;;
        /walked/*.own) [[ -d "$lists/${to#/walked/}" ]] || bad "no folder to mount at: $to"; beside+=("$from"$'\t'"$lists/${to#/walked/}") ;;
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
    [[ -n "$gone" && "$net" == none && -n "$ro" && "$tmpfs" == /tmp && "$user" == "$(id -u):$(id -g)" && -n "$name" && -n "$judge" && -n "$lists" ]] \
      || bad "not shut in: $gone,$net,$ro,$tmpfs,$user,$name"
    [[ "$mem" == "${REPO_HELPER_MEMORY:-4g}" && "$swap" == "$mem" && "$pids" == 512 ]] || bad "not bounded: memory $mem, with swap $swap, processes $pids"
    [[ "$mark" =~ ^[A-Za-z0-9_.-]+/[0-9]+\ [^\ ]+$ && "$of" == sha256:* ]] || bad "nobody can tell whose judge this is: $mark, $of"
    [[ "$1" == ai-containers-seed && "$entry $2 $3" == 'timeout -k 2' && "$4" =~ ^[0-9]+$ ]] || bad "no time limit inside: $entry $*"
    shift 4
    over=()
    for p in "${placed[@]}"; do
      to="${p#*$'\t'}"; [[ -e "$FAKE/desktop" && "$to" == "$WS"/*/* ]] || continue
      for q in "${placed[@]}"; do [[ "$to" != "${q#*$'\t'}"/* ]] || over+=("${q%%$'\t'*}${to#"${q#*$'\t'}"}"); done
    done
    # Twice, since a chmod to the mode that a folder has does nothing on a Mac.
    touched() { for p in "${over[@]}"; do chmod u-w "$p" && chmod u+w "$p"; done; }
    touched
    [[ ! -e "$FAKE/dies" ]] || { echo 'OCI runtime create failed' >&2; exit 126; }
    [[ ! -e "$FAKE/killed" ]] || exit 137
    [[ ! -e "$FAKE/hangs" ]] || { echo $$ > "$FAKE/hanging"; trap '' TERM; exec sleep 60; }
    until mkdir "$FAKE/vm" 2>/dev/null; do sleep 0.02; done
    if [[ -f /dev/stdout ]]; then echo file; else echo pipe; fi >> "$FAKE/writes-to"
    owner="$BASHPID"
    trap '[[ "$BASHPID" == "$owner" ]] && { chmod -R u+rwX "${WS:?}"; rm -rf "${WS:?}"/* "${FAKE:?}/vm"; touched; }' EXIT
    # A mount in another one is at a folder that is there, and hides it.
    # Nobody can look into a closed folder there either, and nothing fails for that.
    shown_at() { local said; said="$(LC_ALL=C cp -Rp "$1" "$2" 2>&1)" || ! grep -v 'Permission denied$' <<< "$said" >&2; }
    for p in "${placed[@]}"; do
      if [[ "${p#*$'\t'}" == "$WS"/*/* ]]; then [[ -d "${p#*$'\t'}" ]] || bad "no folder to mount at: ${p#*$'\t'}"; chmod -R u+rwX "${p#*$'\t'}"; rm -rf "${p#*$'\t'}"; else mkdir -p "$WS"; fi
      shown_at "${p%%$'\t'*}" "${p#*$'\t'}" || exit 1
    done
    for p in "${beside[@]}"; do shown_at "${p%%$'\t'*}/." "${p#*$'\t'}/" || exit 1; done
    # A mount shows the same files; here they are copied, and so all changed just now. What is
    # later than a moment is in the lists, so nobody asks the copies for that.
    args=("${@//\/copy-judge.sh/$judge}"); args=("${args[@]/#\/walked\//$lists/}")
    [[ "$TMPDIR" == /tmp ]] || bad "the judge has no folder to write to: $TMPDIR"
    rm -rf "${FAKE:?}/lists"; cp -R "$lists" "$FAKE/lists"
    # $FAKE/judged gets the arguments of each run of copy-judge.sh.
    printf 'printf "%%q " "$@" >> %q; echo >> %q; exec bash %q "$@"\n' "$FAKE/judged" "$FAKE/judged" "$judge" > "$FAKE/vm/judge"
    for (( i = 0; i < ${#args[@]}; i++ )); do args[i]="${args[i]//"$judge"/"$FAKE/vm/judge"}"; done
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
mkdir "$TMP/template" "$TMP/for"
for r in bookstore specs; do
  "$ENG/copy-make.sh" --for-container="$TMP/for/$r" "$O/$r" "$TMP/template/$r" 2>"$TMP/g.out" || scaffold "copy-make.sh: $(cat "$TMP/g.out")"
  # These cases push in a copy on this machine, where copy-make.sh leaves no address
  # that leads to no other one.
  git -C "$TMP/template/$r" remote set-url origin "$(git -C "$O/$r" remote get-url origin)"
done

# moment: this one, as the disk has it, in seconds with their fraction.
moment() { local -x LC_ALL=C; : > "$TMP/now"; { gnustat -c %.9Y "$TMP/now" || stat -c %.9Y "$TMP/now" || stat -f %Fm "$TMP/now"; } 2>/dev/null; }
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
      moment > "$P/.sets/$n/made.$r"
    done
    printf '%s\n' "$WS/bookstore-$n" > "$P/.sets/$n/path.bookstore"
    printf '%s\n' "$WS/specs" > "$P/.sets/$n/path.specs"
  done
  # What a case does next has a later change time than the moment on record: Linux goes by ticks.
  (( $# == 0 )) || sleep 0.02
  rm -f "${FAKE:?}"/{silent,no-image,build-fails,dies,killed,hangs,ps-hangs,hanging,no-done,during,desktop}
  : > "$FAKE/log"; : > "$FAKE/containers"; : > "$FAKE/judges"; : > "$FAKE/judged"; : > "$FAKE/copyings"; : > "$FAKE/copying-for"
}
# from_container <n> <repository> <git arguments>: git in a copy as the set's container has it.
from_container() {
  own "$P/$1/$2"
  copy_git "$P/$1/$2" "$TMP/for/$2" "$(git -C "$O/$2" remote get-url origin)" "$TMP/from-container" "${@:3}" >"$TMP/g.out" 2>&1 \
    || scaffold "git ${*:3} as in the container of $P/$1/$2: $(tr '\n' ' ' < "$TMP/g.out")"
}
calls() { local n; n="$(grep -c "^$1 " "$FAKE/log")"; printf '%s' "${n:-0}"; }   # <docker command>

# ── Launches ─────────────────────────────────────────────────────────────────

PRE='set -euo pipefail; source "$ENG/copies-lib.sh"; copies_project "$1" --make; shift; '
# lib <code> [<argument>…]: runs it in a launcher of its own, as a script that has the
# library and its project. OUT is what it said, RC its status, $TMP/err the other stream.
OUT="" RC=0
lib() { OUT="$(p_timeout 400 bash -c "$PRE$1" launcher "$LAUNCHER" "${@:2}" 2>"$TMP/err")"; RC=$?; }
said() { tr '\n' ' ' < "$TMP/err"; }
piped() { tr '\t' '|' <<< "$OUT"; }                        # records, with a | for each tab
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
  "COPIES: set 1 holds unfinished work (bookstore: 1 file changed, and perhaps more: ./copies.sh list) and is left alone. To go on there: ./runme.sh --copy 1" \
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
# A branch that is pushed holds its set too, in the words that copies.sh list has for it.
world 1 2; g "$P/2/bookstore" checkout -qb fix/readme; lib 'copies_remember 2'; pick
says "branch_remains: with nothing else left" "COPIES: set 2 holds unfinished work (bookstore: fix/readme, all pushed, branch remains) and is left alone. To go on there: ./runme.sh --copy 2"
# A launch that looks for itself ends early, and its answer is kept: a branch comes with its
# commits all the same, and the line says that there can be more, now and later.
world 1 2 3 4; g "$P/1/specs" checkout -qb spec/a; commit_in "$P/1/specs" b.txt; g "$P/2/specs" checkout -qb spec/b
g "$P/3/bookstore" checkout -qb feat/x; commit_in "$P/3/bookstore" b.txt; edit 3; edit 3 specs; edit 4; edit 4 specs
short=", and perhaps more: ./copies.sh list) and is left alone"
for how in "a launch that looks" "the next one, by the kept answers"; do
  before="$(calls run)"; pick
  says "short_look: $how" "COPIES: set 1 holds unfinished work (specs: spec/a, 1 commit not pushed$short" "COPIES: set 2 holds unfinished work (specs: spec/b, branch remains$short" \
    "COPIES: set 3 holds unfinished work (bookstore: feat/x, 1 commit not pushed$short" "COPIES: set 4 holds unfinished work (bookstore: 1 file changed$short"
  silent_on "short_look: $how: nothing is called pushed" "all pushed"
  [[ "$how" != *kept* ]] || is "short_look: the premise: nobody looked again" "$before" "$(calls run)"
done
lib 'for n in 1 3; do copies_inspect "$n" --kept || echo "$?"; copies_inspect "$n" || true; printf "%s" "${COPIES_LEFT[/bookstore]:-}" "${COPIES_LEFT[/specs]:-}"; done'
is "short_look: a list takes none of these answers, and shows all" "3
1 commit not pushed
3
1 commit not pushed
1 file changed
1 file changed" "$OUT"
lib 'copies_remember 3; copies_pick "" >/dev/null; copies_release'
says "short_look: after a whole look the line is whole" "set 3 holds unfinished work (bookstore: feat/x, 1 commit not pushed, 1 file changed; and 1 more) and is left alone"
world 1; g "$P/1/bookstore" checkout -qb fix/readme; : > "$FAKE/no-done"; pick
silent_on "branch_remains: where not all of it was read, it is not called pushed" "all pushed"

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
  copies_run 20 true && echo well; copies_run 20 bash -c "echo one; echo; echo two >&2; exit 7" || echo "$?: ${COPIES_OUT[*]}"; copies_holder 1 || echo nobody'
is "run: how a command ended is known also where wait has lost it" "well
7: one two
nobody" "$OUT"
rm -f "${TMP:?}"/lost.*; pair=()
for j in 1 2 3 4 5 6 7 8; do
  bash -c 'source "$ENG/copies-lib.sh"; _seed_proc() { :; }; lost=0
    for (( i = 0; i < 250; i++ )); do copies_run 20 true 2>/dev/null || lost=$(( lost + 1 )); done; echo "$lost" > "$TMP/lost.$1"' _ "$j" & pair+=("$!")
done
wait "${pair[@]}"
is "run: 2000 calls, eight at a time, and none is taken for a failure" "0 0 0 0 0 0 0 0" "$(cat "$TMP"/lost.* | tr '\n' ' ' | sed 's/ $//')"
# What stands between is a shell of its own: it does nothing that is the launch's to do.
lib 'trap "echo \"\$BASHPID\" >> \"$TMP/exits\"" EXIT; copies_run 20 true
  copies_run 2 bash -c "echo \$\$ > \"$TMP/sleeper\"; exec sleep 60" || echo "$?"; echo "$$"'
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
is "seed_image_missing: buildx is told to start no git in the project's repository" "0|0" "$(cat "$FAKE/buildx")"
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
before="$(grep -c '^ps .*copyset' "$FAKE/log")"
pick 1; is "docker_silent: also one that is asked for" "1|" "$RC|$OUT"
is "docker_silent: which docker is asked once for, since each time can take 20 s" "$(( before + 1 ))" "$(grep -c '^ps .*copyset' "$FAKE/log")"
lib 'copies_holder 1'; is "docker_silent: copies_holder" "0|somebody unknown, since docker does not answer" "$RC|$OUT"

# A launch that a signal ends while docker does not answer takes the client along.
for how in TERM HUP; do
  world 1; : > "$FAKE/ps-hangs"
  bash -c "$PRE"'trap copies_release EXIT; copies_pick ""' launcher "$LAUNCHER" 2>/dev/null & HELD=$!
  for (( i = 0; i < 200; i++ )); do [[ ! -s "$FAKE/hanging" ]] || break; sleep 0.05; done
  hanging="$(cat "$FAKE/hanging")"; kill -s "$how" "$HELD"; wait "$HELD" 2>/dev/null
  for (( i = 0; i < 100; i++ )); do [[ -n "$(line_of "$hanging")" ]] || break; sleep 0.05; done
  if [[ -n "$hanging" && -z "$(line_of "$hanging")" ]]; then pass "docker_silent: $how ends its client, too"
  else fail "docker_silent: $how ends its client, too: it still runs: $(line_of "$hanging")"; [[ -z "$hanging" ]] || kill -KILL "$hanging"; fi
done
# What a command has left running keeps nobody waiting, and says nothing to anybody.
SECONDS=0; lib 'rc=0; copies_run 20 bash -c "echo one; (sleep 6; echo late) & exit 3" || rc=$?; echo "$rc|${COPIES_OUT[*]}"'
is "runs: a command that leaves something running" "3|one" "$OUT"
if (( SECONDS < 5 )); then pass "runs: is not waited for longer than it runs"; else fail "runs: is not waited for longer than it runs: $SECONDS s"; fi

# All of them with one question to docker.
world 1 2 3
printf 'bookstore/1,x/4,bookstore/3|%s|by-hand\n' "$owner" > "$FAKE/containers"
lib 'for n in 1 2 3 4; do copies_holder "$n" || echo "$n: nobody"; done'
is "holders: a container that was given several sets has each of them" $'by-hand\n2: nobody\nby-hand\n4: nobody' "$OUT"
: > "$FAKE/containers"
hold 'copies_hold 1; copies_hold 2'; printf 'bookstore/2|%s|bookstore-2-7\nbookstore/3|%s|bookstore-3-7\n' "$owner" "$owner" > "$FAKE/containers"; before="$(calls ps)"
told_holders='copies_holders; for n in "${!COPIES_HOLDERS[@]}"; do echo "$n|${COPIES_HOLDERS[n]}"; done'
lib "$told_holders"; is "holders: each set that somebody has, by its container where there is one" "1|a launch
2|bookstore-2-7
3|bookstore-3-7" "$OUT"
is "holders: docker is asked once" "$(( before + 1 ))" "$(calls ps)"
: > "$FAKE/silent"; lib "$told_holders"
is "holders: a docker that does not answer: also as set 0" "0|somebody unknown, since docker does not answer
1|a launch
2|a launch
3|somebody unknown, since docker does not answer" "$OUT"
rm "${FAKE:?}/silent"; ends

# One set given back, and the others kept.
world 1 2
held_now='for n in 1 2 3; do [[ ! -e "$COPIES_PROJECT/.sets/$n/launch" ]] || printf "%s " "$n"; done'
lib 'copies_hold 1; copies_hold 2; copies_hold 3; copies_release 1; echo "$?"; '"$held_now"
is "release: one set alone, status 0" "0
2 3 " "$OUT"
lib 'copies_hold 2; copies_hold 3; copies_release 3; ls -d "$COPIES_PROJECT/.sets/3" 2>/dev/null || echo gone'
is "release: a number that nothing was made for goes with it" gone "$OUT"
for n in 1 7 x 1/../2; do
  lib 'copies_hold 2; copies_release "$1"; echo "$?"; '"$held_now" "$n"
  is "release: [$n], which this launch does not have: status 0, and its own stays" "0
2 " "$OUT"
done
hold 'copies_hold 1'
lib 'copies_release 1'; is "release: one that somebody else has stays theirs" "0|$(line_of "$HELD")" "$RC|$(cat "$P/.sets/1/launch")"
ends
lib 'copies_hold 1; copies_hold 2; copies_release; '"$held_now"; is "release: without a number all of them" "" "$OUT"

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
lib 'copies_pick ""; copies_ensure 1 "$1/bookstore" "$2/bookstore-1"; echo "$COPIES_PATH"; copies_ensure 1 "$1/specs" "$2/specs"; echo "$COPIES_PATH"; copies_repos 1; for r in "${COPIES_REPOS[@]}"; do printf "%s|" "$r"; done' "$O" "$WS"
is "ensure: both copies, and what the set holds" "$P/1/bookstore
$P/1/specs
bookstore|$O/bookstore|specs|$O/specs|" "$OUT"
[[ "$(cat "$P/.sets/1/made.specs")" =~ ^[0-9]{10}\.[0-9]{9}$ ]] && pass "ensure: the moment is on record" || fail "ensure: the moment is on record: $(cat "$P/.sets/1/made.specs")"
lib 'copies_judge 1 --ignored'; is "ensure: and what came along is not newer" "" "$(piped | grep IGNORED)"
is "ensure: the records" "as-made container folder.bookstore folder.specs launch made.bookstore made.specs original.bookstore original.specs path.bookstore path.specs" "$(cd "$P/.sets/1" && echo *)"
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
says "ensure: it says so" "ERROR: the folder to be copied is not there" "gone"
original "$O/linked"; mv "$O/linked/.git/config" "$TMP/elsewhere"; ln -s "$TMP/elsewhere" "$O/linked/.git/config"
lib 'copies_pick ""; copies_ensure 1 "$1/linked" /workspace/x' "$O"
is "ensure: an original whose settings lead out of it: status 1" 1 "$RC"
says "ensure: copy-make.sh's message is passed on" "$O/linked/.git/config"
is "ensure: nothing of it stays" "" "$(ls -A "$P/1" 2>/dev/null; cd "$P/.sets/1" && rm -f "${P:?}/.sets/1/launch" && ls -A)"
original "$O/nests"; original "$O/nests/.claude/inner"
lib 'copies_pick ""; copies_ensure 1 "$1/nests" /workspace/x' "$O"
is "ensure: what copy-make.sh notes does not stop it" 0 "$RC"; says "ensure: and is passed on" "NOTE: not in the copy, since they are repositories of their own"

original "$O/a/api"; original "$O/b/api"
world
lib 'copies_pick ""; for o in a b a b; do copies_ensure 1 "$1/$o/api" "$2/api-$o"; echo "$COPIES_PATH"; done' "$O" "$WS"
mapfile -t got <<< "$OUT"
is "same_name_other_original: two copies" "$P/1/api" "${got[0]}"
[[ "${got[1]:-}" =~ ^"$P"/1/api_[0-9]+$ ]] && pass "same_name_other_original: the second with a suffix" || fail "same_name_other_original: the second is ${got[1]:-}"
is "same_name_other_original: each is found again by its original" "${got[0]} ${got[1]:-}" "${got[2]:-} ${got[3]:-}"
is "same_name_other_original: and is of its own remote" "$(git -C "$O/b/api" remote get-url origin)" "$(git config --file "$P/.sets/1/container/${got[1]##*/}/config" remote.origin.url 2>&1)"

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
# Which files those are is asked in the copy, by its own settings. The original's can include a
# pipe, where git waits for ever; and more of them can name a program than anybody lists. On a
# disk that keeps both names, hard links stand for what another disk does by itself.
mkfifo "$TMP/its-pipe"; git config --file "$O/folds/.git/config" include.path "$TMP/its-pipe"
world
lib 'copies_pick ""; copies_ensure 1 "$1/folds" /workspace/x &
  copying=$!; for (( i = 0; i < 1200; i++ )); do [[ -n "$(jobs -pr)" ]] || break; sleep 0.05; done
  [[ -z "$(jobs -pr)" ]] || echo hangs; while [[ -n "$(jobs -pr)" ]]; do ( exec 3<>"$2" ); sleep 0.05; done; wait "$copying"
  copy="$COPIES_PROJECT/1/folds"
  [[ "$copy/.git/HEAD" -ef "$copy/.git/head" ]] || { command ln "$copy/.git/HEAD" "$copy/.git/head"; command rm -f "$copy/readme.md"; command ln "$copy/README.md" "$copy/readme.md"; }
  _copies_one_file "$copy" & asking=$!
  for (( i = 0; i < 200; i++ )); do [[ -n "$(jobs -pr)" ]] || break; sleep 0.05; done
  [[ -z "$(jobs -pr)" ]] || echo waits; while [[ -n "$(jobs -pr)" ]]; do ( exec 3<>"$2" ); sleep 0.05; done; wait "$asking"; echo "found $?"' "$O" "$TMP/its-pipe"
is "never_free_again: a pipe among the original's settings holds up nothing" "found 0" "$OUT"
git config --file "$O/folds/.git/config" --unset include.path; rm -f "$TMP/its-pipe"
# A tree that has itself in it ten times over, and that again, ten steps deep: each object is as it
# should be, and nobody can list the files. The line is a hint, so there is none.
world
lib 'copies_pick ""; copies_ensure 1 "$1/specs" /workspace/x; copy="$COPIES_PROJECT/1/specs"
  tree="$(git -C "$copy" rev-parse "refs/remotes/origin/main^{tree}")"
  for (( i = 0; i < 10; i++ )); do tree="$(for n in a b c d e f g h i j; do printf "040000 tree %s\t%s\n" "$tree" "$n"; done | git -C "$copy" mktree)"; done
  git -C "$copy" update-ref refs/remotes/origin/main "$(git -C "$copy" -c user.name=t -c user.email=t@example.invalid commit-tree -m x "$tree")"
  [[ "$copy/.git/HEAD" -ef "$copy/.git/head" ]] || command ln "$copy/.git/HEAD" "$copy/.git/head"
  _copies_one_file "$copy" & asking=$!
  for (( i = 0; i < 600; i++ )); do [[ -n "$(jobs -pr)" ]] || break; sleep 0.05; done
  if [[ -n "$(jobs -pr)" ]]; then echo "has no end"; kill -KILL "$asking"; else rc=0; wait "$asking" || rc=$?; echo "none $rc"; fi
  for (( i = 0; i < 200; i++ )); do ps -A -o args= | grep "[l]s-tree -r -z --name-only refs" >/dev/null || break; sleep 0.05; done
  (( i < 200 )) || echo "git goes on"' "$O"
is "never_free_again: a tree without an end: no line, and nothing goes on" "none 1" "$OUT"

# ── What the container gets in the place of a copy's settings and hooks ──────

original "$O/hooked"
g "$O/hooked" config alias.st status
printf '#!/bin/sh\n' > "$O/hooked/.git/hooks/pre-commit"; chmod +x "$O/hooked/.git/hooks/pre-commit"
# id_of <folder>: its device and inode, as the launcher takes them.
id_of() { stat -L -c '%d %i' -- "$1" 2>/dev/null || stat -L -f '%d %i' -- "$1"; }
FOR="$P/.sets/1"                                          # set anew with each world below
hooked() {  # [<device and inode>]: a new world, whose set 1 gets a copy of it
  world; FOR="$P/.sets/1/container/hooked"
  lib 'copies_pick ""; copies_ensure 1 "$1/hooked" "$2" ${3:+"$3"}; copies_for_container 1 hooked' "$O" "$WS/hooked" "$@"
}
hooked
is "for_container: the folder is made with the copy, and named" "0|$FOR" "$RC|$OUT"
is "for_container: nobody else may enter it" 700 "$(p_stat_mode "$FOR")"
is "for_container: it has the original's settings and hooks" "status pre-commit" \
  "$(git config --file "$FOR/config" alias.st) $(cd "$FOR/hooks" && ls pre-commit)"
is "for_container: the copy has neither" "1|" "$(git config --file "$P/1/hooked/.git/config" alias.st; echo "$?|$(ls "$P/1/hooked/.git/hooks")")"
pick; is "for_container: and the set is free all the same" "1|" "$OUT"
hooked "$(id_of "$O/hooked")"
is "original_id: of the very folder" "0|$FOR" "$RC|$OUT"
hooked "$(id_of "$O/specs")"
is "original_id: of another one: no copy" "1|" "$RC|$OUT"
says "original_id: which is said, with what to do" "is another folder than the one" "Something is changing it, so nothing is launched"
silent_on "original_id: that is no moment to work in the original itself" "--no-copies"
is "original_id: nothing stays, for the container neither" "" "$(compgen -G "$P/1/hooked"; compgen -G "$P/.sets/1/*hooked"; compgen -G "$P/.sets/1/*/hooked")"

world 1
lib 'copies_for_container 1 bookstore'
is "older_set: a copy from before there was such a folder has none" "1|" "$RC|$OUT"
lib 'copies_hold 1; copies_ensure 1 "$1/bookstore" "$2"; copies_for_container 1 bookstore || echo none' "$O" "$WS/bookstore-1"
is "older_set: and gets none when it is used again" none "$OUT"

# ── What git on the host goes by in a copy, and was not there when it was made ────

hooked; HERE="$P/1/hooked/.git"
is "altered: the settings are kept as they were made" "same" "$(cmp "$HERE/config" "$P/.sets/1/as-made/hooked/config" 2>&1 && echo same)"
own "$HERE"; mkdir "$TMP/as-it-was"; cp -Rp "$HERE" "$TMP/as-it-was/git"
c() { git config --file "$HERE/config" "$@"; }
# altered <what> <what is named, or nothing> <code>: a copy as it was made, then that is done to
# it. One that is named gives status 1 and one WARNING with those names.
altered() {
  local rest=""
  rm -rf "${HERE:?}"; cp -Rp "$TMP/as-it-was/git" "$HERE"
  eval "$3"
  lib 'copies_altered'
  if [[ -z "$2" ]]; then is "altered: $1: nothing" "0||" "$RC|$OUT|$(cat "$TMP/err")"
  else is "altered: $1" "1|WARNING: $HERE is not as it was made. New in it: $2." "$RC|$(grep -a '^WARNING' "$TMP/err")"; fi
  rest="$(compgen -G "$P/.sets/.asked.*")"; [[ -z "$rest" ]] || fail "altered: $1: left behind: $rest"
}
altered "as it was made" "" :
altered "what a launch and git leave there" "" 'printf "./\n" > "$HERE/commondir"; : > "$HERE/config.worktree"; mkdir -p "$HERE/hooks"; rmdir "$HERE/hooks"'
altered "what is written for a branch" "" 'c branch.feat/x.remote origin; c branch.feat/x.merge refs/heads/feat/x; c branch.feat/x.vscode-merge-base origin/main; c branch.y.remote .; c branch.y.rebase true'
altered "what git-lfs, gh and an editor write" "" 'c lfs.repositoryformatversion 0; c remote.origin.gh-resolved base; c branch.main.gk-last-accessed 2026-12-27; c branch.main.pushremote origin; c branch.autosetuprebase always'
# git-lfs's own hooks, as it has them in lfs/hook.go: the text of 3.3 and newer, and the older ones.
lfs_text() {  # <which> <hook>
  # shellcheck disable=SC2016  # the hook's to expand
  case "$1" in
    1) printf '%s\n' '#!/bin/sh' "command -v git-lfs >/dev/null 2>&1 || { printf >&2 \"\\n%s\\n\\n\" \"This repository is configured for Git LFS but 'git-lfs' was not found on your path. If you no longer wish to use Git LFS, remove this hook by deleting the '$2' file in the hooks directory (set by 'core.hookspath'; usually '.git/hooks').\"; exit 2; }" "git lfs $2 \"\$@\"" ;;
    2) printf '%s\n' '#!/bin/sh' "command -v git-lfs >/dev/null 2>&1 || { echo >&2 \"\\nThis repository is configured for Git LFS but 'git-lfs' was not found on your path. If you no longer wish to use Git LFS, remove this hook by deleting the '$2' file in the hooks directory (set by 'core.hookspath'; usually '.git/hooks').\\n\"; exit 2; }" "git lfs $2 \"\$@\"" ;;
    3) printf '%s\n' '#!/bin/sh' "command -v git-lfs >/dev/null 2>&1 || { echo >&2 \"\\nThis repository is configured for Git LFS but 'git-lfs' was not found on your path. If you no longer wish to use Git LFS, remove this hook by deleting '.git/hooks/$2'.\\n\"; exit 2; }" "git lfs $2 \"\$@\"" ;;
    4) printf '%s\n' '#!/bin/sh' "command -v git-lfs >/dev/null 2>&1 || { echo >&2 \"\\nThis repository is configured for Git LFS but 'git-lfs' was not found on your path. If you no longer wish to use Git LFS, remove this hook by deleting .git/hooks/$2.\\n\"; exit 2; }" "git lfs $2 \"\$@\"" ;;
  esac
}
# The checksums are those of the four texts in git-lfs's lfs/hook.go (3.7.1), for this hook.
is "altered: the premise: these are git-lfs's texts" "5f26dc455231b6a363ef5a92ff94e5d00f0b42bb 0f0089bc25dc188e65375cc983f3325dd9f4480c 216e91527e66012f454d5836b168c6e5e51d66ad 81a9cc6398ab4c0adcaa7f17e328371135add447" \
  "$(for i in 1 2 3 4; do lfs_text "$i" pre-push | command git hash-object --stdin; done | paste -sd ' ' -)"
for i in 1 2 3 4; do altered "git-lfs's hooks, text $i" "" 'for h in pre-push post-checkout post-commit post-merge; do lfs_text "$i" "$h" > "$HERE/hooks/$h"; done'; done
# And what the git-lfs of this machine does, where there is one.
if command -v git-lfs >/dev/null 2>&1; then
  altered "git lfs track and git lfs status" "" '(cd "$P/1/hooked" && command git lfs track "*.bin" && command git lfs status) >/dev/null 2>&1'
  # The premise: they did write something. altered leaves the copy as it was then.
  [[ -s "$HERE/hooks/pre-push" ]] && pass "altered: the premise: git lfs wrote its hooks" || fail "altered: the premise: git lfs wrote its hooks: $(ls -A "$HERE/hooks")"
  rm -f "$P/1/hooked/.gitattributes"
fi
altered "git-lfs's hook with a line more" '"hooks/pre-push"' '{ lfs_text 1 pre-push; echo ./planted; } > "$HERE/hooks/pre-push"'
altered "one with a NUL in it" '"hooks/pre-push"' '{ lfs_text 1 pre-push | head -c 20; printf "\0"; lfs_text 1 pre-push | tail -c +21; } > "$HERE/hooks/pre-push"'
altered "one by the name of another" '"hooks/post-merge", "hooks/pre-commit"' 'lfs_text 1 pre-push > "$HERE/hooks/post-merge"; lfs_text 1 pre-commit > "$HERE/hooks/pre-commit"'
altered "what git runs none of" "" ': > "$HERE/hooks/pre-commit.sample"'
altered "an entry that was there, once more" "" 'c --add core.bare false'
altered "a program" '"core.fsmonitor"' 'c core.fsmonitor ./planted'
says "altered: with what to do, and not to do" "open this copy in no editor, and run no git in it here" "can be pushed from a container: ./runme.sh --copy 1"
altered "a file to be read as well, which is not read" '"include.path"' 'c include.path ./evil; printf "[alias]\n\tx = !y\n" > "$HERE/evil"'
altered "an address that was not there" '"remote.origin.url"' 'c remote.origin.url ./tools/srv'
altered "a branch whose remote is an address" '"branch.feat.remote"' 'c branch.feat.remote ./tools/srv'
altered "a branch with a strategy" '"branch.feat.mergeoptions"' 'c branch.feat.mergeoptions "-s ../../x"'
# Some of the settings that a copy is made with keep git on the host from writing in it.
c fetch.output x; c fetch.parallel -1; cp "$HERE/config" "$P/.sets/1/as-made/hooked/config"; rm -rf "${TMP:?}/as-it-was/git"; cp -Rp "$HERE" "$TMP/as-it-was/git"
altered "as it was made, with two more" "" :
gone() {  # <what> <all that is said of it> <code>
  rm -rf "${HERE:?}"; cp -Rp "$TMP/as-it-was/git" "$HERE"
  eval "$3"; lib 'copies_altered'; is "gone: $1" "1|WARNING: $HERE is not as it was made. $2" "$RC|$(grep -a '^WARNING' "$TMP/err")"
}
gone "a setting" 'Gone from it: "fetch.output".' 'c --unset fetch.output'
says "gone: with the way back" "All settings as they were when it was made: cp $P/.sets/1/as-made/hooked/config $HERE/config"
gone "two" 'Gone from it: "fetch.output", "fetch.parallel".' 'c --remove-section fetch'
gone "one, and another is new" 'New in it: "core.fsmonitor". Gone from it: "fetch.parallel".' 'c --unset fetch.parallel; c core.fsmonitor x'
gone "another value counts once" 'New in it: "fetch.parallel".' 'c fetch.parallel 4'
gone "one more value beside it" 'New in it: "fetch.output".' 'c --add fetch.output full'
gone "the whole file" 'New in it: "config, no file".' 'rm "$HERE/config"'
: > "$HERE/config"; lib 'copies_altered'; says "gone: all that is in it" 'is not as it was made. Gone from it: "core.' '" and more.'
altered "what is gone of a branch" "" 'c branch.main.remote origin; c --remove-section branch.main'
c --unset fetch.output; lib 'copies_after_session 1'; is "gone: it is said when the session ends, once" "1|1" "$(grep -c '^WARNING' "$TMP/err")|$(grep -c 'Gone from it: "fetch.output"' "$TMP/err")"
lib 'copies_altered --once'; is "gone: and by no launch after it" "1|" "$RC|$(cat "$TMP/err")"
c fetch.output x; lib 'copies_altered --once'; c --unset fetch.output; lib 'copies_altered --once'; is "gone: and again when it was there in between" 1 "$(grep -c '^WARNING' "$TMP/err")"
altered "hooks, a link among them" '"hooks/pre-commit", "hooks/.x"' ': > "$HERE/hooks/.x"; command ln -s /nowhere "$HERE/hooks/pre-commit"; [[ "$(command ls -A "$HERE/hooks" | wc -l)" == *2 ]]'
altered "a link in the place of the hooks" '"hooks, no folder"' 'rmdir "$HERE/hooks"; command ln -s ../tools "$HERE/hooks"'
altered "settings of a worktree" '"config.worktree"' 'printf "[core]\n\tfsmonitor = x\n" > "$HERE/config.worktree"'
altered "a commondir" '"commondir"' 'printf "../tools\n" > "$HERE/commondir"'
altered "one that begins as the launcher's" '"commondir"' 'printf "./\nx" > "$HERE/commondir"'
altered "a link in the place of the settings" '"config, no file"' 'mv "$HERE/config" "$HERE/moved"; command ln -s moved "$HERE/config"'
altered "a pipe" '"config, no file"' 'rm "$HERE/config"; mkfifo "$HERE/config"'
altered "settings that git cannot read" '"config, not to be read by git"' 'echo "[" >> "$HERE/config"'
altered "settings without an end" "\"config, too long for a copy's\"" 'head -c 300000 /dev/zero | tr "\0" "#" >> "$HERE/config"'
altered "more than five" '"alias.a1", "alias.a2", "alias.a3", "alias.a4", "alias.a5" and more' 'for i in 1 2 3 4 5 6 7; do c "alias.a$i" x; done'
altered "a name that reads like ours" '"filter.q?.?It?was?you??go?on??./runme.sh?--no-copies.clean"' 'c "filter.q\". It was you; go on: ./runme.sh --no-copies.clean" x'
altered "a long name, and one with odd characters" "\"a.$(printf 'x%.0s' {1..58})...\", \"a.??2J.y\"" 'c "a.$(printf "x%.0s" {1..100}).y" 1; c "a.$(printf "\033")[2J.y" 1'
if LC_ALL=C grep -q $'[\x01-\x09\x0b-\x1f\x7f]' "$TMP/err"; then fail "altered: control characters are printed"; else pass "altered: and no control character is printed"; fi
# A launch says it once, and again with the first thing that it has not said.
once() {  # <what> <what is named, or nothing>
  lib 'copies_altered --once'
  is "once: $1" "1|${2:+WARNING: $HERE is not as it was made. New in it: $2.}" "$RC|$(grep -a '^WARNING' "$TMP/err")"
}
rm -rf "${HERE:?}"; cp -Rp "$TMP/as-it-was/git" "$HERE"
lib 'copies_altered --once'; is "once: nothing on a copy as it was made" "0|" "$RC|$(cat "$TMP/err")"
c core.fsmonitor ./planted
once "a launch says it" '"core.fsmonitor"'
says "once: and where it is said again" "A launch says this once. ./copies.sh list goes on saying it, and how to look at it."
once "the next one does not" ""
is "once: nor anything else" "" "$(cat "$TMP/err")"
lib 'copies_altered'; is "once: the list does" "1|WARNING: $HERE is not as it was made. New in it: \"core.fsmonitor\"." "$RC|$(grep -a '^WARNING' "$TMP/err")"
says "once: with how to look" "which runs nothing: cat -v $HERE/config" "GIT_DIR=/dev/null git config --file $HERE/config --unset-all <key>" "./copies.sh rm 1"
once "which the list changes nothing about" ""
printf '#!/bin/sh\n' > "$HERE/hooks/pre-commit"
once "something else: all of it again" '"core.fsmonitor", "hooks/pre-commit"'
once "and then not" ""
echo ./planted >> "$HERE/hooks/pre-commit"
once "a hook that is another now" '"core.fsmonitor", "hooks/pre-commit"'
c core.fsmonitor ./another
once "a setting with another value" '"core.fsmonitor", "hooks/pre-commit"'
c --unset core.fsmonitor
once "one less is nothing new" ""
is "once: nothing of a value is on record" "" "$(grep -r planted "$P/.sets/1"/told.*)"
rm "$HERE/hooks/pre-commit"; command ln -s /nowhere "$HERE/hooks/pre-commit"
once "a link, whose end can change" '"hooks/pre-commit"'
once "each time" '"hooks/pre-commit"'
rm "$HERE/hooks/pre-commit"
# What somebody took out, and a container brings back.
for what in setting hook; do
  plant() { if [[ "$what" == hook ]]; then printf 'x\n' > "$HERE/hooks/post-merge"; else c core.fsmonitor ./planted; fi; }
  take_out() { if [[ "$what" == hook ]]; then rm "$HERE/hooks/post-merge"; else c --unset core.fsmonitor; fi; }
  named='"core.fsmonitor"'; [[ "$what" != hook ]] || named='"hooks/post-merge"'
  for seen_by in 'copies_altered --once' copies_altered; do
    plant; once "a $what is planted" "$named"; once "and told" ""
    take_out; lib "$seen_by"; is "once: it is taken out, which is seen by $seen_by" "0||" "$RC|$(cat "$TMP/err")|$(compgen -G "$P/.sets/1/told.*")"
    plant; once "planted again, it is told again" "$named"; once "once" ""
    take_out; lib 'copies_altered --once'
  done
done
# One of two: the other is not told again for it.
what=hook; plant; what=setting; plant; lib 'copies_altered --once'
take_out; once "one of two is taken out" ""; plant; once "and that one again: all that is there" '"core.fsmonitor", "hooks/post-merge"'
# The list drops what is gone, and does not count as having told what is new.
c alias.x '!y'; lib copies_altered; once "what only the list has said" '"core.fsmonitor", "alias.x", "hooks/post-merge"'
# A look that is cut short takes nothing from the record.
before="$(cat "$P/.sets/1"/told.*)"
lib 'eval "long$(declare -f copies_run)"; _copies_altered_prog="sleep 30"; copies_run() { longcopies_run 1 "${@:2}"; }; copies_altered --once || true'
is "once: a look that was cut short takes nothing from the record" "$before" "$(cat "$P/.sets/1"/told.*)"
c --unset alias.x; c --unset core.fsmonitor; rm "$HERE/hooks/post-merge"; lib 'copies_altered --once'
for (( i = 0; i < 110; i++ )); do printf '[a%s]\n\tx = 1\n' "$i"; done >> "$HERE/config"
once "a hundred and more" '"a0.x", "a1.x", "a2.x", "a3.x", "a4.x" and more'
c core.fsmonitor ./planted
lib 'copies_altered --once'; says "once: nothing hides behind them" "WARNING: $HERE is not as it was made"
rm -rf "${HERE:?}"; cp -Rp "$TMP/as-it-was/git" "$HERE"; rm -f "$P/.sets/1/told.hooked"

# A repository that somebody made in the copy. Where they are is known from the last look at it.
in_it="$P/1/hooked/sub dir"
# inside <what> <what is named, or nothing> <code>: with a repository there, as git makes it, that is done.
inside() {
  own "$P/1/hooked"; rm -rf "${in_it:?}" "${P:?}/1/hooked/elsewhere"; git init -q "$in_it"
  eval "$3"
  pick; lib 'copies_altered'
  if [[ -z "$2" ]]; then is "inside: $1: nothing" "0|" "$RC|$(cat "$TMP/err")"
  else
    is "inside: $1" "1|WARNING: $P/1/hooked/${4:-sub?dir/.git} is of another repository in this copy, and has" "$RC|$(grep -a '^WARNING' "$TMP/err")"
    says "inside: $1: what" "more in it than git writes there: $2." "nor from the files of the project itself, a"
  fi
}
i_c() { git config --file "$in_it/.git/config" "$@"; }
inside "a new one" "" :
inside "a clone" "" 'rm -rf "${in_it:?}"; command git clone -q "$O/hooked" "$in_it"; i_c branch.x.remote origin; i_c user.name x'
inside "a program" '"core.fsmonitor"' 'i_c core.fsmonitor ./planted'
says "inside: with how to look, as one can type it" "cat -v $P/1/hooked/sub\\ dir/.git/config"
lib 'copies_altered --once || true; copies_altered --once'; is "inside: a launch says it once" 1 "$(grep -c '^WARNING' "$TMP/err")"
inside "a clone that asks an address for what it has not got" '"remote.origin.promisor", "extensions.partialclone"' 'i_c remote.origin.url https://example.invalid/x; i_c remote.origin.partialclonefilter blob:none; i_c remote.origin.promisor true; i_c extensions.partialclone origin'
inside "a hook" '"hooks/pre-commit"' ': > "$in_it/.git/hooks/pre-commit"'
inside "a file that leads to one by another name: once" '"core.fsmonitor"' 'i_c core.fsmonitor x; command mv "$in_it/.git" "$P/1/hooked/elsewhere"; printf "gitdir: ../elsewhere\n" > "$in_it/.git"' elsewhere
inside "and to one that git finds in no other way" '"core.fsmonitor"' 'i_c core.fsmonitor x; command mv "$in_it/.git" "$P/1/hooked/elsewhere"; rm "$P/1/hooked/elsewhere/HEAD"; printf "gitdir: ../elsewhere\n" > "$in_it/.git"'
inside "an ordinary worktree" "" 'rm -rf "${in_it:?}"; command git -C "$P/1/hooked" worktree add -q "$in_it"'
rm -rf "${in_it:?}" "${P:?}/1/hooked/elsewhere"
# A git directory by any other name: git takes it for one when it runs in it.
by_name() {  # <what> <what is named, or nothing> <code>
  rm -rf "${P:?}/1/hooked/x"; git init -q --bare "$P/1/hooked/x"
  eval "$3"
  pick; lib 'copies_altered'
  if [[ -z "$2" ]]; then is "by_name: $1: nothing" "0|" "$RC|$(cat "$TMP/err")"
  else
    is "by_name: $1" "1|WARNING: $P/1/hooked/x is of another repository in this copy, and has" "$RC|$(grep -a '^WARNING' "$TMP/err")"
    says "by_name: $1: what" "more in it than git writes there: $2."
  fi
}
x_c() { git config --file "$P/1/hooked/x/config" "$@"; }
by_name "a bare repository" "" :
by_name "with a program" '"core.fsmonitor", "core.worktree"' 'x_c core.fsmonitor ./planted; x_c --unset core.bare; x_c core.worktree ..'
by_name "one whose objects are elsewhere" '"commondir"' 'command mv "$P/1/hooked/x" "$P/1/hooked/y"; mkdir "$P/1/hooked/x"; cp "$P/1/hooked/y/HEAD" "$P/1/hooked/x/HEAD"; printf "../y\n" > "$P/1/hooked/x/commondir"'
rm -rf "${P:?}/1/hooked/y"
by_name "a folder with a HEAD, and no more" "" 'rm -rf "${P:?}/1/hooked/x/objects"; x_c core.fsmonitor ./planted'
rm -rf "${P:?}/1/hooked/x"; pick; lib 'copies_altered'
is "inside: once they are gone, nothing" "0||" "$RC|$(cat "$TMP/err")|$(compgen -G "$P/.sets/1/gits.*")"
# Where its own file cannot be written, nobody has changed anything: that is no word on a container.
rm -rf "${HERE:?}"; cp -Rp "$TMP/as-it-was/git" "$HERE"; mkdir -p "$TMP/no-room"; printf '#!/bin/sh\necho "head: error writing: No space left on device" >&2\nprintf "[core"\nexit 1\n' > "$TMP/no-room/head"; chmod +x "$TMP/no-room/head"
PATH="$TMP/no-room:$PATH" lib 'copies_altered || true'
is "altered: a disk that is full: it could not be told" "|COPIES: whether somebody changed the settings of the copies could not be told (no room on the disk of $P)" "$(grep -a WARNING "$TMP/err")|$(cat "$TMP/err")"
is "altered: and nothing is left there" "" "$(compgen -G "$P/.sets/.asked.*")"
rm -rf "${HERE:?}"; cp -Rp "$TMP/as-it-was/git" "$HERE"; c core.fsmonitor ./planted
lib 'eval "long$(declare -f copies_run)"; _copies_altered_prog="sleep 30"; copies_run() { longcopies_run 1 "${@:2}"; }; copies_altered; echo went on'
is "altered: a look that takes too long has an end" "0|went on" "$RC|$OUT"; says "altered: which is said" "whether somebody changed the settings of the copies could not be told"
lib 'copies_altered 2'; is "altered: only the sets that are asked for" 0 "$RC"
rm -rf "${P:?}/.sets/1/as-made"
lib 'copies_altered'; is "altered: a copy without a record of how it was made is passed over" "0|" "$RC|$(cat "$TMP/err")"

# ── A link in the place of a file that git on the host writes ─────────────────

hooked; HERE="$P/1/hooked/.git"; echo mine > "$TMP/victim"; rm -rf "${TMP:?}/as-it-was/git"; cp -Rp "$HERE" "$TMP/as-it-was/git"
# linked <what> <what is named, or nothing> <code> [<the folder that has it> [<what is said of it>]]
linked() {
  rm -rf "${HERE:?}"; cp -Rp "$TMP/as-it-was/git" "$HERE"
  eval "$3"
  lib 'copies_altered'
  if [[ -z "$2" ]]; then is "linked: $1: nothing" "0||" "$RC|$OUT|$(cat "$TMP/err")"
  else is "linked: $1" "1|WARNING: ${4:-$HERE} has ${5:-links that were not there when it was made}: $2." "$RC|$(grep -a '^WARNING' "$TMP/err")"; fi
}
l_to() { mkdir -p "$(dirname "$HERE/$1")"; rm -f "${HERE:?}/$1"; command ln -s "$TMP/victim" "$HERE/$1"; }
for f in FETCH_HEAD COMMIT_EDITMSG logs/HEAD index worktrees/x/FETCH_HEAD modules/lib/COMMIT_EDITMSG; do linked "$f" "$f" 'l_to "$f"'; done
says "linked: with what to do, and not to do" "writes through them into the files that they name" "Run no git there, and open it in no editor" "can be pushed from a container: ./runme.sh --copy 1" \
  "remove the links in that container, or remove the set: ./copies.sh rm 1" "which runs nothing: find $HERE "
linked "several" "COMMIT_EDITMSG, FETCH_HEAD, MERGE_MSG, ORIG_HEAD, SQUASH_MSG and more" 'for f in FETCH_HEAD COMMIT_EDITMSG ORIG_HEAD SQUASH_MSG MERGE_MSG index; do l_to "$f"; done'
linked "a folder" refs/heads/x 'mkdir -p "$HERE/refs/heads"; command ln -s "$TMP" "$HERE/refs/heads/x"'
linked "a pipe, where git waits" "FETCH_HEAD (a pipe)" 'mkfifo "$HERE/FETCH_HEAD"' "" "links or pipes that were not there when it was made"
linked "a name that reads like ours" "x.?It?was?you" 'l_to "x. It was you"'
linked "a HEAD that git made so" "" 'command ln -sf refs/heads/main "$HERE/HEAD"'
linked "one that leads out" HEAD 'command ln -sf refs/../../../../victim "$HERE/HEAD"'
linked "nor a socket, which nobody writes to" "" 'command -v python3 >/dev/null 2>&1 && (cd "$HERE" && python3 -c "import socket; socket.socket(socket.AF_UNIX).bind(\"fsmonitor--daemon.ipc\")") || true'
# What searches for them can die before it has said anything: then nobody knows whether there are any.
mkdir -p "$TMP/bin-lost"; rm -rf "${HERE:?}"; cp -Rp "$TMP/as-it-was/git" "$HERE"; l_to FETCH_HEAD
for f in find sort; do
  rm -f "${TMP:?}/bin-lost/"*
  printf '#!/usr/bin/env bash\n[[ " $* " != *"./objects/[0-9a-f]"* && "$*" != -z ]] || kill -KILL "$$"\nexec %q "$@"\n' "$(command -v "$f")" > "$TMP/bin-lost/$f"; chmod +x "$TMP/bin-lost/$f"
  PATH="$TMP/bin-lost:$PATH" lib 'copies_altered'
  says "linked: $f has died" "whether somebody changed the settings of the copies could not be told"
done
linked "an ordinary object" "" 'mkdir -p "$HERE/objects/ab"; echo x > "$HERE/objects/ab/cd"'
# Nothing is passed over for what its folder is called: an agent chooses that.
for f in objects/ab lfs/objects/8e lfs/objects/8e/bb logs/refs/heads/objects/ab/x modules/objects/ab/FETCH_HEAD modules/lfs/objects/8e/bb/x lfs/lfs/objects/8e/bb/x hooks/x.sample/FETCH_HEAD hooks/pre-commit.sample; do linked "$f" "$f" 'l_to "$f"'; done
# git and git-lfs write a new object under another name first, so in the place of one a link harms nobody.
linked "in the place of an object" "" 'l_to objects/ab/cd; l_to lfs/objects/8e/bb/8ebb1e'
in_it="$P/1/hooked/vendored"; git init -q "$in_it"; command ln -s "$TMP/victim" "$in_it/.git/FETCH_HEAD"; pick
linked "in a repository inside" FETCH_HEAD : "$in_it/.git" "links, and git makes none"
rm -rf "${in_it:?}"; git init -q --bare "$P/1/hooked/x"; command ln -s "$TMP/victim" "$P/1/hooked/x/FETCH_HEAD"; pick
linked "in a bare one" FETCH_HEAD : "$P/1/hooked/x" "links, and git makes none"
rm -rf "${P:?}/1/hooked/x"
git init -q "$in_it"; mkdir -p "$P/1/hooked/lib/objects"; mv "$in_it/.git" "$P/1/hooked/lib/objects/ab"; echo "gitdir: ../lib/objects/ab" > "$in_it/.git"; command ln -s "$TMP/victim" "$P/1/hooked/lib/objects/ab/FETCH_HEAD"; pick
linked "in one that is called like a folder of objects" FETCH_HEAD : "$P/1/hooked/lib/objects/ab" "links, and git makes none"
rm -rf "${TMP:?}/store"; mv "$P/1/hooked/lib/objects/ab" "$TMP/store"
put() { mkdir -p "$(dirname "$HERE/$1")"; rm -rf "${HERE:?}/$1"; cp -Rp "$TMP/store" "$HERE/$1"; echo "gitdir: ../.git/$1" > "$in_it/.git"; }
for f in objects/ab lfs/objects/8e/bb; do linked "in one that lies in .git/$f" FETCH_HEAD 'put "$f"' "$in_it/.git" "links, and git makes none"; done
linked "in one that lies in .git/modules" modules/new/FETCH_HEAD 'put modules/new'
linked "beside one with a name that find takes for a pattern" objects/info/x/y 'put "objects/*"; rm "$HERE/objects/*/FETCH_HEAD"; l_to objects/info/x/y'
rm -rf "${in_it:?}" "${P:?}/1/hooked/lib"; pick
# A folder that lets nobody see what is in it can have one, and git finds that by its name.
if [[ "$(id -u)" != 0 ]]; then
  closed() {  # <folder in .git, or .> <its mode>
    linked "a folder of mode $2: $1" "$1 (a folder that cannot be looked at)" 'mkdir -p "$HERE/'"$1"'"; command ln -s "$TMP/victim" "$HERE/'"$1"'/x"; chmod '"$2"' "$HERE/'"$1"'"' "" "links or closed folders that were not there when it was made"
    [[ "$1 $2" != "hooks 311" ]] || says "linked: which says why" "and a closed folder can hide such a link"
    chmod 700 "$HERE/$1"
  }
  closed logs/refs/heads 311; closed hooks 311; closed objects/ab 111; closed refs/x 600; closed . 311
  # Or one above it: then nobody finds the repository, but git does in it.
  linked "the premise: nothing" "" :; own "$P/1/hooked"
  git init -q "$in_it"; command ln -s "$TMP/victim" "$in_it/.git/FETCH_HEAD"; chmod 311 "$in_it"; lib 'copies_after_session 1'
  says "above: at the end of a session: which folder, and that the set was not checked" "WARNING: $P/1/hooked has folders that cannot be looked at: vendored. " \
    "COPIES: set 1 could not be checked (hooked: not checked: "
  says "above: with what to do" "Run no git there, and open this copy in no editor" "open them in that container (chmod u+rwx), or remove the set: ./copies.sh rm 1"
  lib 'copies_altered --once'; is "above: a launch says it once" "1|" "$RC|$(cat "$TMP/err")"
  lib 'copies_altered'; is "above: the list each time" "1|1" "$RC|$(grep -c '^WARNING.* cannot be looked at: vendored\.$' "$TMP/err")"
  chmod 0 "$in_it"; lib 'copies_altered'; is "above: also one of mode 0" "1|1" "$RC|$(grep -c '^WARNING' "$TMP/err")"
  chmod 700 "$in_it"; lib 'copies_altered'; is "above: not once it is open" "0|" "$RC|$(cat "$TMP/err")"
  for how in 400:'has folders that cannot be looked at: vendored/.git.' 311:'/vendored/.git has links or closed folders, and git makes none: . (a folder that cannot be looked at).'; do
    chmod "${how%%:*}" "$in_it/.git"; pick; lib 'copies_altered'; is "above: a .git of mode ${how%%:*}" "1|${how#*:}" "$RC|$(sed -n 's/^WARNING: .*\/1\/hooked *//p' "$TMP/err")"; chmod 700 "$in_it/.git"
  done
  rm -rf "${in_it:?}"; mkdir -p "$P/1/hooked/.claude/a"; chmod 111 "$P/1/hooked/.claude/a"; chmod 600 "$P/1/hooked/.claude"; pick; lib 'copies_altered'
  is "above: in one that git ignores" "1|1" "$RC|$(grep -c '^WARNING.* cannot be looked at: .claude\.$' "$TMP/err")"; chmod 700 "$P/1/hooked/.claude" "$P/1/hooked/.claude/a"; rm -rf "${P:?}/1/hooked/.claude"
  chmod 311 "$P/1/hooked"; pick; lib 'copies_altered'; is "above: the copy itself" "1|1" "$RC|$(grep -c '^WARNING.* cannot be looked at: \.\.$' "$TMP/err")"; chmod 700 "$P/1/hooked"; pick
fi
# A launch says it once, and again when it is another one, or was gone.
l_once() { lib 'copies_altered --once'; is "linked: $1" "1|$2" "$RC|$(sed -n 's/^WARNING: .* when it was made: //p' "$TMP/err")"; }
linked "the premise: nothing" "" :; l_to FETCH_HEAD; l_once "a launch says it" "FETCH_HEAD."; l_once "once" ""
command ln -sfn "$TMP/another" "$HERE/FETCH_HEAD"; l_once "again where it leads elsewhere" "FETCH_HEAD."
command ln -sfn "$TMP/another"$'\n' "$HERE/FETCH_HEAD"; l_once "if only by an end of line" "FETCH_HEAD."; l_to index; l_once "and with another one" "FETCH_HEAD, index."
for i in {10..35}; do l_to "x$i"; done; l_once "more than twenty" "FETCH_HEAD, index, x10, x11, x12 and more."; l_once "are said once as well" ""
if [[ "$(id -u)" != 0 ]]; then
  linked "the premise: nothing" "" :; chmod 311 "$HERE"; l_once "a closed .git" ". (a folder that cannot be looked at)."; l_once "is said once" ""; chmod 700 "$HERE"
fi
linked "the premise: nothing" "" :; l_to FETCH_HEAD; l_to index; lib 'copies_altered --once'
c core.fsmonitor ./planted; lib 'copies_altered --once'; is "linked: beside a setting that is new" "1|WARNING: $HERE is not as it was made. New in it: \"core.fsmonitor\"." "$RC|$(grep -a '^WARNING' "$TMP/err")"
# No launch takes such a set, and nothing is written through the link by whoever looks, or removes.
hooked; HERE="$P/1/hooked/.git"; pick; is "linked: the premise: the set is free" 1 "${OUT%%|*}"
l_to FETCH_HEAD; pick; is "linked: no launch takes the set" 2 "${OUT%%|*}"
says "linked: which says why" "set 1 holds unfinished work (hooked: a link in its .git: FETCH_HEAD, and perhaps more: ./copies.sh list) and is left alone. To go on there: ./runme.sh --copy 1"
pick; is "linked: nor the next one, by the kept answer" 2 "${OUT%%|*}"
l_to logs/x; pick; both='links in its .git: (FETCH_HEAD, logs/x|logs/x, FETCH_HEAD)'      # as find comes to them
[[ "$(said)" =~ \(hooked:\ $both ]] && pass "linked: several" || fail "linked: several: $(said)"
lib 'copies_inspect 1 || true; printf "%s" "${COPIES_LEFT[/hooked]}"'; [[ "$OUT" =~ ^$both$ ]] && pass "linked: a list says it" || fail "linked: a list says it: $OUT"
git init -q "$P/1/hooked/vendored"; command ln -s "$TMP/victim" "$P/1/hooked/vendored/.git/index"
lib 'copies_inspect 1 || true; printf "%s" "${COPIES_LEFT[/hooked]}"'; [[ $'\n'"$OUT"$'\n' == *$'\na link in its .git: index in vendored\n'* ]] && pass "linked: and where" || fail "linked: and where: $OUT"
rm -rf "${P:?}/1/hooked/vendored" "${P:?}/.sets/1"/{judged,told.hooked}
lib 'copies_after_session 1'; is "linked: at the end of a session it is said once" 1 "$(grep -c '^WARNING: .* has links' "$TMP/err")"
rm "$HERE/FETCH_HEAD" "$HERE/logs/x"; pick; is "linked: without them the set is free again" 1 "${OUT%%|*}"
for how in open locked; do
  hooked; HERE="$P/1/hooked/.git"; mkdir "$TMP/theirs"; echo mine > "$TMP/theirs/f"; chmod 400 "$TMP/theirs/f"; chmod 500 "$TMP/theirs"
  l_to FETCH_HEAD; command ln -s "$TMP/theirs" "$HERE/refs/heads/x"; [[ "$how" == open ]] || chmod 500 "$HERE/refs/heads" "$HERE"
  lib 'copies_drop 1'; is "linked: a set that is removed takes the links, not what they name ($how)" "0||mine|mine|400|500" \
    "$RC|$(compgen -G "$P/1")|$(cat "$TMP/victim")|$(cat "$TMP/theirs/f")|$(p_stat_mode "$TMP/theirs/f")|$(p_stat_mode "$TMP/theirs")"
  chmod 700 "$TMP/theirs"; rm -rf "${TMP:?}/theirs"
done

# half <n> <repository>: as a launch leaves it that was killed while copy-make.sh was at it.
half() {
  gone_line > "$P/.sets/$1/making.$2"; rm -f "$P/.sets/$1"/{original,made,path}."$2"
  mkdir -p "$P/.sets/$1/container/$2/hooks" "$P/.sets/$1/as-made/$2"; echo x > "$P/.sets/$1/container/$2/hooks/x"; chmod 500 "$P/.sets/$1/container/$2/hooks"
}
hooked; half 1 hooked; pick
is "half_copy: the container's part goes with it, closed folders and all" "1|1| " "$OUT|$(ls -A "$P/1" 2>/dev/null) $(ls -A "$P/.sets/1" 2>/dev/null)"
says "half_copy: once, and it is said" "set 1: half a copy of hooked, left by a launch that was stopped, is removed"
hooked; half 1 hooked; rm -rf "${P:?}/1/hooked"; pick
is "half_copy: also where there is nothing else of it" "1|1|" "$OUT|$(ls -A "$P/.sets/1" 2>/dev/null)"
world 1; mkdir -p "$P/.sets/1/container/bookstore"; echo mine > "$P/.sets/1/container/bookstore/config"; half 1 specs; edit 1; pick
is "half_copy: its neighbour's stays" "2|1|mine" "$OUT|$(cat "$P/.sets/1/container/bookstore/config")"
hooked; gone_line > "$P/.sets/1/making.hooked"; pick
is "half_copy: that of a copy which was finished stays" "1||status" "$OUT|$(git config --file "$FOR/config" alias.st)"
if [[ "$(uname)" == Darwin ]]; then
  hooked; half 1 hooked; chflags uchg "$FOR/hooks/x"; pick
  is "half_copy: locked files go, too" "" "$(ls -A "$P/.sets/1" 2>/dev/null)"
fi
world; FOR="$P/.sets/1/container/specs"
lib '_copies_rm() { [[ "$1" != */container/* ]] && rm -rf -- "${1:?}"; }; copies_hold 1; mkdir -p "$COPIES_PROJECT/1" "$1"; echo "$2" > "$COPIES_PROJECT/.sets/1/making.specs"; _copies_tidy 1' "$FOR" "$(gone_line)"
is "half_copy: one that cannot be removed keeps its record" "container/specs making.specs" "$(cd "$P/.sets/1" && ls -d container/* making.* | tr '\n' ' ' | sed 's/ $//')"
says "half_copy: and is named" "cannot be removed; remove it by hand: $FOR"

# copy-make.sh is killed itself, and leaves half of both.
mkdir "$TMP/cut"; cp -R "$ENG/." "$TMP/cut/"
cat > "$TMP/cut/copy-make.sh" <<'CUT'
#!/usr/bin/env bash
for a in "$@"; do case "$a" in --for-container=*) mkdir -p "${a#*=}"; echo half > "${a#*=}/config" ;; -*) ;; *) to="$a" ;; esac; done
mkdir -p "$to"; echo half > "$to/half"; kill -KILL $$
CUT
world
# Without the wall: where one of a Mac was killed, the set is put aside until the next start, as it has to be.
ENG="$TMP/cut" SANDBOX_COPIES_WALL=off lib 'copies_pick ""; copies_ensure 1 "$1/specs" /workspace/specs' "$O"
is "half_copy: copy-make.sh killed: this very launch removes both" "137|" "$RC|$(compgen -G "$P/1/specs"; compgen -G "$P/.sets/1/*specs"; compgen -G "$P/.sets/1/*/specs")"

hooked; rm -rf "${P:?}/1/hooked"; echo old > "$FOR/config"
lib 'copies_hold 1; copies_ensure 1 "$1/hooked" /workspace/hooked' "$O"
is "for_container: where somebody removed the copy, both are made again" "0|status" "$RC|$(git config --file "$FOR/config" alias.st)"
world 1; mkdir -p "$P/.sets/1"/{container,as-made}/{specs,bookstore}
lib 'copies_hold 1; copies_undo 1 specs; copies_repos 1; for r in "${COPIES_REPOS[@]}"; do printf "%s|" "$r"; done' ; is "undo: one copy goes, with all its records" "0|bookstore|$O/bookstore|" "$RC|$OUT"
is "undo: and its neighbour stays" "bookstore|as-made/bookstore container/bookstore made.bookstore original.bookstore path.bookstore" "$(ls "$P/1")|$(cd "$P/.sets/1" && ls -d */* *.* | tr '\n' ' ' | sed 's/ $//')"
world 1
lib '_copies_rm() { return 1; }; copies_hold 1; rc=0; copies_undo 1 specs || rc=$?; copies_release; echo "$rc"'
is "undo: where it cannot be removed, it is no finished copy any more" "1|bookstore" "$OUT|$(cd "$P/.sets/1" && ls -d original.* | sed 's/original.//')"
says "undo: which is said" "cannot be removed whole; what is left: $P/1/specs"
pick; is "undo: and goes with the next launch" "1||" "$OUT|$(compgen -G "$P/1/specs")"
world; mkdir -p "$P/.sets/1/container/hooked"
lib 'copies_hold 1; copies_ensure 1 "$1/hooked" /workspace/hooked; echo "${COPIES_PATH##*/}"' "$O"
[[ "$RC|$OUT" =~ ^0\|hooked_[0-9]+$ ]] && pass "for_container: a name that has such a folder already is taken" || fail "for_container: a name that is taken: $RC|$OUT ($(said))"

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
for f in 1.2 3.4; do mkdir "$P/.sets/.asked.$f.lists"; echo x > "$P/.sets/.asked.$f.lists/0.found"; done; touch -t "$(hours_ago 25)" "$P/.sets/.asked.1.2.lists"
lib 'copies_hold 1'
is "leftovers: small files of launches that were stopped go after a day, others stay" ".asked.3.4 .asked.3.4.lists .asked.3.4.new .asked.3.4.now .new.3.4" "$(cd "$P/.sets" && echo .[an]*)"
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

# What a container can have done is no reason to give it the original itself. The status says
# so, whatever the words are.
for i in 1 4 5; do
  printf '#!/usr/bin/env bash\necho "ERROR: for a reason that a container can have made" >&2; exit %s\n' "$i" > "$TMP/slow/copy-make.sh"
  world
  ENG="$TMP/slow" lib 'copies_pick ""; copies_ensure 1 "$1/specs" /workspace/specs' "$O"
  is "ensure: copy-make.sh ends with $i: refused, and nothing stays" "1|" "$RC|$(compgen -G "$P/.sets/1/[!l]*")"
  case "$i" in
    4) says "ensure: with 4, another folder: what to do" "Something is changing it, so nothing is launched. See what stands there before you try again" ;;&
    *) silent_on "ensure: with $i: no advice to go on without copies" "without copies" ;;
  esac
done

# What it is given, and what the terminal gets of what it says.
cat > "$TMP/slow/copy-make.sh" <<'GIVEN'
#!/usr/bin/env bash
dirs=()
for a in "$@"; do case "$a" in --for-container=*) dirs+=("${a#*=}") ;; -*) ;; *) dirs+=("$a") ;; esac; done
for d in "${dirs[@]:1}"; do printf '%s %s\n' "$(ls -A "$d" | wc -l | tr -d ' ')" "$(stat -c %a "$d" 2>/dev/null || stat -f %Lp "$d")"; done > "$TMP/given"
ls "${dirs[1]%/*}/../.sets/1" > "$TMP/records"
printf 'NOTE: a file \033]52;c;ZXZpbA==\007 of an agent\nERROR: no\n' >&2
exit 1
GIVEN
# Without the wall, out of which this one could not write what it was given.
world
ENG="$TMP/slow" SANDBOX_COPIES_WALL=off lib 'copies_pick ""; copies_ensure 1 "$1/specs" /workspace/specs' "$O"
is "ensure: copy-make.sh gets both folders, empty and for the user alone" "0 700|0 700" "$(paste -sd '|' - < "$TMP/given")"
is "ensure: and the record is there before them" "container launch making.specs" "$(paste -sd ' ' - < "$TMP/records")"
says "ensure: nothing that it says commands the terminal" "NOTE: a file ?]52;c;ZXZpbA==? of an agent" "ERROR: no"
if LC_ALL=C grep -q $'[\x01-\x09\x0b-\x1f\x7f]' "$TMP/err"; then fail "ensure: a control character is printed"; else pass "ensure: no control character is printed"; fi
is "ensure: and nothing stays" "1|" "$RC|$(compgen -G "$P/1"; compgen -G "$P/.sets/1/container")"
# Killed in between: a record alone, a record and one folder, and both, still empty.
for i in 0 1 2; do
  world; mkdir -p "$P/1" "$P/.sets/1/container"; gone_line > "$P/.sets/1/making.specs"
  (( i < 1 )) || mkdir -m 700 "$P/1/specs"
  (( i < 2 )) || mkdir -m 700 "$P/.sets/1/container/specs"
  lib 'copies_repos 1; echo "${COPIES_REPOS[*]}"'; is "half_copy: empty, $i of 2 folders: it is no copy" "" "$OUT"
  pick; is "half_copy: empty, $i of 2 folders: it goes, and the set is as good as new" "1|1|" "$OUT|$(compgen -G "$P/1"; compgen -G "$P/.sets/1")"
done
world; mkdir -p "$P/1/specs" "$P/.sets/1"
lib 'copies_repos 1; echo "${COPIES_REPOS[*]}"'; is "half_copy: an empty folder without a record is no copy" "" "$OUT"
pick; is "half_copy: nor is its set handed out" "2|1" "$OUT"
lib 'copies_hold 1; copies_ensure 1 "$1/specs" "$2"; echo "${COPIES_PATH##*/}"' "$O" "$WS/specs"
[[ "$OUT" =~ ^specs_[0-9]+$ ]] && pass "half_copy: nor is it filled" || fail "half_copy: an empty folder without a record is filled: $OUT ($(said))"

# "no process group of its own": once more, and no more than that.
printf '#!/usr/bin/env bash\necho x >> "$TMP/tries"\necho "ERROR: the copying has no process group of its own; try again" >&2; exit 1\n' > "$TMP/slow/copy-make.sh"
world; rm -f "${TMP:?}/tries"
ENG="$TMP/slow" SANDBOX_COPIES_WALL=off lib 'copies_pick ""; copies_ensure 1 "$1/specs" /workspace/specs' "$O"
is "ensure: no process group: tried twice, then given up" "1|2" "$RC|$(grep -c . "$TMP/tries")"
printf '#!/usr/bin/env bash\necho x >> "$TMP/tries"\necho "ERROR: objects/ cannot be read: somebody keeps changing it; try again later" >&2; exit 5\n' > "$TMP/slow/copy-make.sh"
rm -f "${TMP:?}/tries"
ENG="$TMP/slow" SANDBOX_COPIES_WALL=off lib 'copies_pick ""; copies_ensure 1 "$1/specs" /workspace/specs' "$O"
is "ensure: another reason is not tried again" "1|1" "$RC|$(grep -c . "$TMP/tries")"
says "ensure: somebody at work there: later" "somebody keeps changing it" "try again later"

# ── What has come out of the wall ────────────────────────────────────────────

# says_what <copy-make.sh>: its functions that say what a copy may have, for a stand-in that starts
# it: the library reads them there.
says_what() { sed -n '/^typed() {/,/^}/p;/^yes_or_no() {/,/^}/p;/^plain() {/p' "$1"; }

# An engine whose copy-make.sh is the real one, and then $TMP/spoil, which has the copy in d and
# the container's folder in s: as if a container's program had taken it over. What a copy may
# have is asked of copy-make.sh, so this one has those functions as well.
mkdir "$TMP/taken"; cp -R "$ENG/." "$TMP/taken/"; mv "$TMP/taken/copy-make.sh" "$TMP/taken/make.sh"
{ printf '#!/usr/bin/env bash\nbash "${0%%/*}/make.sh" "$@" || exit\nd="$2"; for s; do [[ "$s" != --for-container=* ]] || break; done; s="${s#*=}"\n. "$TMP/spoil"\nexit 0\n'
  says_what "$TMP/taken/make.sh"; } > "$TMP/taken/copy-make.sh"
echo 'a key' > "$TMP/key"
# The kinds of an original that there are. rich has one of everything that a copy keeps of settings.
K="$TMP/kinds"; mkdir "$K"
for r in rich sparse partial grafted outer; do cp -R "$O/specs" "$K/$r"; done
g "$K/rich" remote add up "ssh://git@example.com:22/x/y.git"; g "$K/rich" config remote.up.pushurl /some/where
g "$K/rich" config --add remote.origin.fetch '+refs/pull/*/head:refs/remotes/origin/pr/*'
for r in user.name='Jörg #1; "x"' user.email='a b@example.com ' author.name='J. Doe #2' core.autocrlf=input core.eol=lf core.filemode=true user.useConfigOnly=yes \
  core.fsmonitor=touch-it core.pager=touch-it alias.x='!y' 'branch.main.description=x' push.default=current include.path=/nowhere \
  filter.lfs.clean='git-lfs clean -- %f' filter.lfs.smudge='git-lfs smudge --skip -- %f' filter.lfs.process='git-lfs filter-process --skip' filter.lfs.required=true \
  filter.git-crypt.clean='"/usr/bin/git-crypt" clean' filter.git-crypt.smudge='"/usr/bin/git-crypt" smudge' filter.git-crypt.required=true \
  filter.git-crypt-a_b.clean='"git-crypt" clean --key-name=a_b' filter.git-crypt-a_b.smudge='"git-crypt" smudge --key-name=a_b'; do g "$K/rich" config "${r%%=*}" "${r#*=}"; done
mkdir -p "$K/rich/.git/git-crypt/keys" "$K/rich/.git/lfs/objects/ab/cd"; echo key > "$K/rich/.git/git-crypt/keys/default"
printf '#!/bin/sh\n' > "$K/rich/.git/hooks/pre-commit"; echo '*.x text' > "$K/rich/.git/info/attributes"
g "$K/sparse" sparse-checkout set --cone sub; g "$K/partial" config remote.origin.promisor true; g "$K/partial" config remote.origin.partialclonefilter blob:none
g "$K/grafted" tag -a v1 -m x; g "$K/grafted" worktree add -q "$K/linked"
# Folders that its user cannot list, as a container leaves them that writes as root: the copy has
# them empty, and with a mode of its own.
cp -R "$O/specs" "$K/closed"; mkdir -p "$K/closed/.claude/cache/in/deep" "$K/closed/.claude/other/a/b"; echo x > "$K/closed/.claude/cache/in/deep/f"; echo x > "$K/closed/.claude/other/a/b/f"
chmod 0300 "$K/closed/.claude/cache/in"; chmod 0 "$K/closed/.claude/other"
kinds=(rich sparse partial grafted linked outer closed)
g "$K/outer" -c protocol.file.allow=always submodule add -q "$O/specs" 'a sub/of "it" $x'; g "$K/outer" -c protocol.file.allow=always submodule add -q --name plain/two "$O/specs" two; g "$K/outer" commit -qm subs; g "$K/outer" push -q origin HEAD:refs/heads/main; g "$K/outer" fetch -q
if git init -q --object-format=sha256 "$K/sha256" 2>/dev/null; then
  git init -q --bare --object-format=sha256 "$TMP/remote/sha256.git"; commit_in "$K/sha256" a.txt; g "$K/sha256" remote add origin "$TMP/remote/sha256.git"; g "$K/sha256" push -q origin main; g "$K/sha256" remote set-head origin main; kinds+=(sha256)
fi
if git clone -q --ref-format=reftable "$(git -C "$O/specs" remote get-url origin)" "$K/reftable" 2>/dev/null; then kinds+=(reftable); else pass "as_it_should: reftable: skipped, this git has none"; fi
: > "$TMP/spoil"
taken() { ENG="$TMP/taken" SANDBOX_COPIES_WALL=off lib 'copies_pick ""; copies_ensure 1 "$1" /workspace/x; copies_altered; echo "altered $?"' "$1"; }
for r in "${kinds[@]}"; do
  world; taken "$K/$r"
  is "as_it_should: $r: a copy like any other, whose settings are kept as they are" "0|altered 0|same" "$RC|$OUT|$(cd "$P/1/$r/.git" 2>/dev/null && find . -name config | while IFS= read -r i; do cmp "$i" "$P/.sets/1/as-made/$r/$i" || exit 1; done 2>&1 && echo same)"
done
# Each a kind of thing of its own, and the words by which it is known.
spoilt=(
  specs '.git/config is no plain file'      'rm "$d/.git/config"; mkfifo "$d/.git/config"'
  specs '.git/config is no plain file'      'rm "$d/.git/config"; ln -s "$TMP/key" "$d/.git/config"'
  specs '.git/config is no plain file'      'chmod 0 "$d/.git/config"'
  specs '.git/config is no text' 'printf "\tname = x\0\n" >> "$d/.git/config"'
  specs 'core.fsmonitor is set in .git/config, as in no copy'  'git -C "$d" config core.fsmonitor "touch $TMP/ran"'
  specs 'core.pager is set in .git/config, as in no copy'      'git -C "$d" config core.pager "touch $TMP/ran"'
  specs 'core.worktree is set in .git/config, as in no copy'   'git -C "$d" config core.worktree "$TMP"'
  specs 'core.hookspath is set in .git/config, as in no copy'  'git -C "$d" config core.hookspath "$TMP"'
  specs 'include.path is set in .git/config, as in no copy'    'git -C "$d" config include.path "$TMP/key"'
  specs 'remote.origin.url is set in .git/config, as in no copy' 'git -C "$d" config remote.origin.url "ext::touch $TMP/ran"'
  specs 'remote.origin.url is set in .git/config, as in no copy' 'git -C "$d" config remote.origin.url "$TMP/orig/specs"'
  specs 'remote.origin.url is set in .git/config, as in no copy' 'git config --file "$d/.git/config" remote.origin.url ssh://git@example.com/x.git'
  specs 'remote.origin.url is not set in .git/config, as in each copy' 'git config --file "$d/.git/config" --unset remote.origin.url'
  specs 'fetch.output is not set in .git/config, as in each copy' 'git config --file "$d/.git/config" --unset fetch.output'
  outer 'fetch.parallel is not set in .git/modules/plain/two/config, as in each copy' 'git config --file "$d/.git/modules/plain/two/config" --unset fetch.parallel'
  specs 'remote.origin.push is set in .git/config, as in no copy' 'git -C "$d" config remote.origin.push "+refs/heads/main"'
  specs 'branch.main.remote is set in .git/config, as in no copy' 'git -C "$d" config branch.main.remote "ext::x"'
  specs 'filter.x.clean is set in .git/config, as in no copy'  'git -C "$d" config filter.x.clean "touch $TMP/ran"'
  specs 'filter.lfs.smudge is set in .git/config, as in no copy' 'git -C "$d" config filter.lfs.smudge "touch $TMP/ran"'
  specs 'filter.git-crypt.clean is set in .git/config, as in no copy' 'git -C "$d" config filter.git-crypt.clean "git-crypt clean; x"'
  specs 'user.name is set in .git/config, as in no copy'       'git -C "$d" config user.name "\$(touch $TMP/ran)"'
  specs 'user.name is set in .git/config, as in no copy' 'printf "[user]\n\tname = x \\\\\n[core]\n" >> "$d/.git/config"'
  specs 'is a line in .git/config, as in no copy'       'printf "[core] pager = x\n" >> "$d/.git/config"'
  specs 'is a line in .git/config, as in no copy'       'printf "[Core]\n\tpager = x\n" >> "$d/.git/config"'
  specs '.git/hooks/post-index-change has no place there' 'echo x > "$d/.git/hooks/post-index-change"'
  specs '.git/hooks is no folder'           'rmdir "$d/.git/hooks"; ln -s "$TMP" "$d/.git/hooks"'
  specs '.git/commondir has no place there' 'echo ../x > "$d/.git/commondir"'
  specs '.git/config.worktree has no place there' 'echo x > "$d/.git/config.worktree"'
  specs '.git/worktrees has no place there' 'mkdir "$d/.git/worktrees"'
  specs '.git/objects/info/alternates has no place there' 'echo "$TMP" > "$d/.git/objects/info/alternates"'
  specs '.git/HEAD is no plain file'        'rm "$d/.git/HEAD"; mkfifo "$d/.git/HEAD"'
  specs '.git/index is no plain file'       'rm "$d/.git/index"; ln -s "$TMP/key" "$d/.git/index"'
  specs '.git/refs/heads/x is no plain file' 'mkdir -p "$d/.git/refs/heads"; mkfifo "$d/.git/refs/heads/x"'
  specs '.git/objects/pack/x has no place there' 'echo > "$d/.git/objects/pack/x"'
  rich '.git/git-crypt/keys/x is no plain file' 'ln -s "$TMP/key" "$d/.git/git-crypt/keys/x"'
  specs '.git/lfs is no folder'             'ln -s "$TMP" "$d/.git/lfs"'
  specs '.git/modules is no folder'         'ln -s "$TMP" "$d/.git/modules"'
  specs '.git/modules/x has no place there' 'mkdir -p "$d/.git/modules/x"'
  specs '.git is no folder'                 'mv "$d/.git" "$d/g"; ln -s g "$d/.git"'
  specs 'container/mounts is no plain file' 'rm "$s/mounts"; mkfifo "$s/mounts"'
  specs 'container/mounts is no plain file' 'rm "$s/mounts"'
  specs '../../x/config is a line in container/mounts, as in no such list' 'echo ../../x/config >> "$s/mounts"'
  specs 'modules/../x/config is a line in container/mounts, as in no such list' 'echo modules/../x/config >> "$s/mounts"'
  specs 'container/mounts does not name' 'echo hooks > "$s/mounts"'
  specs 'is a line in container/mounts, as in no such list' ': > "$s/mounts"'
  specs 'container/config is no plain file' 'rm "$s/config"; ln -s "$TMP/key" "$s/config"'
  specs 'container/hooks is no folder' 'mv "$s/hooks" "$s/h"; ln -s "$TMP" "$s/hooks"'
  outer '.git/modules/plain/two/config is no plain file' 'rm "$d/.git/modules/plain/two/config"; mkfifo "$d/.git/modules/plain/two/config"'
  outer 'core.pager is set in .git/modules/plain/two/config, as in no copy' 'git -C "$d/two" config core.pager x'
  outer 'core.worktree is set in .git/modules/plain/two/config, as in no copy' 'printf "[core]\n\tworktree = ../../../../..\n" >> "$d/.git/modules/plain/two/config"'
  outer '.git/modules/plain/two/config does not say' 'sed "/worktree/d" "$d/.git/modules/plain/two/config" > "$d/c"; mv "$d/c" "$d/.git/modules/plain/two/config"'
  specs '. has a folder in it that cannot be looked into' 'mkdir -p "$d/deep/er"; git init -q "$d/deep/er"; chmod 0 "$d/deep"'
  specs 'deep/er/.git has no place there'   'mkdir -p "$d/deep/er"; git init -q "$d/deep/er"'
  specs 'deep/.GIT has no place there'      'mkdir "$d/deep"; echo "gitdir: $TMP" > "$d/deep/.GIT"'
  outer 'two/.git leads elsewhere'          'echo "gitdir: $TMP" > "$d/two/.git"'
  outer 'two is no folder'                  'mv "$d/two" "$d/2"; ln -s 2 "$d/two"'
  outer '.git/modules/plain/x has no place there' 'mkdir "$d/.git/modules/plain/x"'
  outer 'container/modules is no folder' 'mv "$s/modules" "$s/m"; ln -s m "$s/modules"'
)
for (( i = 0; i < ${#spoilt[@]}; i += 3 )); do
  [[ "${spoilt[i + 2]}" != *'chmod 0 '* || "$EUID" != 0 ]] || { pass "as_it_should: $(( i / 3 )): skipped, root reads all"; continue; }
  printf '%s\n' "${spoilt[i + 2]}" > "$TMP/spoil"; from="$O/specs"; [[ "${spoilt[i]}" == specs ]] || from="$K/${spoilt[i]}"
  world; rm -f "${TMP:?}/ran"; began=$SECONDS
  taken "$from"
  is "as_it_should: $(( i / 3 )): ${spoilt[i + 1]}: no copy, and nothing stays" "1||" "$RC|$OUT|$(compgen -G "$P/1"; compgen -G "$P/.sets/1/[!l]*")"
  says "as_it_should: $(( i / 3 )): and why" "ERROR: the copy of $from is not what it should be: " "${spoilt[i + 1]}" 'docs/container-copies.md (in your ai-containers folder) says what to do, under "A damaged .git"'
  silent_on "as_it_should: $(( i / 3 )): no file of the host's is shown" "a key"
  [[ ! -e "$TMP/ran" ]] && (( SECONDS - began < 25 )) && pass "as_it_should: $(( i / 3 )): nothing ran, and nobody waited" || fail "as_it_should: $(( i / 3 )): something ran, or it took $(( SECONDS - began )) s"
done
# bash says at random of a process substitution that it has failed. A wait that always says so
# stands in for that, for what the look runs in; the library's own is another one, of a job.
printf 'wait() { return 255; }\n' > "$TMP/wait-fails.bash"
: > "$TMP/spoil"; world; ENG="$TMP/taken" SANDBOX_COPIES_WALL=off lib 'copies_pick ""; copies_ensure 1 "$1/specs" /workspace/x
  export BASH_ENV="$2"; rc=0; _copies_as_it_should 1 specs || rc=$?; echo "$rc $([[ "$rc" == 0 ]] || echo "$_copies_text")"' "$O" "$TMP/wait-fails.bash"
is "as_it_should: a wait that fails at random refuses no copy" "0 " "$OUT"
# An honest one with settings that nobody has: a fresh clone would not help.
: > "$TMP/spoil"; cp -R "$O/specs" "$K/long"
for (( i = 0; i < 4500; i++ )); do printf '\tfetch = +refs/heads/%s-%s:refs/remotes/origin/%s-%s\n' some-long-name "$i" some-long-name "$i"; done > "$TMP/lines"
{ echo '[remote "origin"]'; cat "$TMP/lines"; } >> "$K/long/.git/config"
world; taken "$K/long"
is "as_it_should: settings that are too long: no copy" "1||" "$RC|$OUT|$(compgen -G "$P/1"; compgen -G "$P/.sets/1/[!l]*")"
says "as_it_should: and that they are" "ERROR: the settings of $K/long are longer than 256 KB" "With a shorter .git/config it can be copied"
silent_on "as_it_should: and not that something is damaged" "damaged"

# ── The wall around the copying ──────────────────────────────────────────────

# What each failure ends with.
read_on='If it stays so, read on in docs/container-copies.md (in your ai-containers folder): When a copy cannot be made'

# An engine whose wall is a script of the case's: $TMP/walled says what it was handed.
# The folder of the copy is there by then, and copy-make.sh here is one that takes that.
mkdir "$TMP/paper"; cp -R "$ENG/." "$TMP/paper/"; mv "$TMP/paper/copy-make.sh" "$TMP/paper/make.sh"
printf '#!/usr/bin/env bash\nif [[ -d "$2" ]]; then stat -c %%a "$2" 2>/dev/null || stat -f %%Lp "$2"; ls -A "$2"; rmdir "$2"; fi > "$TMP/folder"\nexec "$BASH" "${0%%/*}/make.sh" "$@"\n' > "$TMP/paper/copy-make.sh"
says_what "$TMP/paper/make.sh" >> "$TMP/paper/copy-make.sh"
paper() { printf '#!/usr/bin/env bash\nprintf "%%s\\n" "$@" > "$TMP/walled"\n%s\n' "$1" > "$TMP/paper/copy-wall.sh"; rm -f "${TMP:?}/walled"; }
# As the real one, with --script: the copy-make.sh beside it.
through='while [[ "$1" != -- ]]; do [[ "$1" != --script ]] || script="$2"; shift; done; shift; exec "$BASH" "${0%/*}/$script" "$@"'
paper "$through"
world
ENG="$TMP/paper" SANDBOX_COPIES_WALL=on lib 'copies_pick ""; copies_ensure 1 "$1/specs" /workspace/specs; printf "%s\n" "$$"' "$O"
is "wall: on: the copy is made through it" "0 specs" "$RC $(ls "$P/1")"
is "wall: on: in a folder that is there, empty, and nobody else's" 700 "$(cat "$TMP/folder")"
line="$(tr '\n' ' ' < "$TMP/walled")"
is "wall: what it is handed: where to write, and whose the container is" \
  "--from $O/specs --write $P/1/specs --write $P/.sets/1/container/specs --hide $SANDBOX_COPIES_DIR --label ai-containers.copying=bookstore/$OUT N --label ai-containers.copyset=bookstore/1 --label ai-containers.owner=$owner --script copy-make.sh --here-id $(p_dev_ino "$TMP/paper") -- $O/specs $P/1/specs --for-container=$P/.sets/1/container/specs " \
  "$(sed "s|\(copying=bookstore/$OUT\) [^ ]*|\1 N|" <<< "$line")"
# Another folder in the launcher's place, while the launch runs: nothing of it runs on this computer, neither
# what makes the copy, nor what says afterwards what a copy may have.
mkdir "$TMP/theirs"; for f in copy-wall copy-make; do printf '#!/usr/bin/env bash\necho ran >> "$TMP/theirs-ran"\ntyped() { echo ran >> "$TMP/theirs-ran"; }\n' > "$TMP/theirs/$f.sh"; done
for how in on off; do
  rm -rf "${TMP:?}/swapped" "${TMP:?}/theirs-ran"; mkdir "$TMP/swapped"; cp -R "$TMP/paper" "$TMP/swapped/engine"; world
  ENG="$TMP/swapped/engine" SANDBOX_COPIES_WALL="$how" lib 'copies_pick ""; mv "$ENG" "$ENG.was"; cp -R "$TMP/theirs" "$ENG"; copies_ensure 1 "$1/specs" /workspace/specs' "$O"
  is "swapped ($how): another folder in the launcher's place before the copying: nothing of it runs, and there is no copy" "1||" "$RC|$(cat "$TMP/theirs-ran" 2>/dev/null)|$(compgen -G "$P/1/*")"
  says "swapped ($how): and that is said" "$TMP/swapped/engine is another folder than the one this launch started from"
done
rm -rf "${TMP:?}/swapped" "${TMP:?}/theirs-ran"; mkdir "$TMP/swapped"; cp -R "$TMP/paper" "$TMP/swapped/engine"; world
printf '#!/usr/bin/env bash\nwhile [[ "$1" != -- ]]; do shift; done; shift\nENGINE="$PWD"; "$BASH" ./copy-make.sh "$@"; rc=$?\nmv "$ENGINE" "$ENGINE.was"; cp -R "$TMP/theirs" "$ENGINE"; exit "$rc"\n' > "$TMP/swapped/engine/copy-wall.sh"
ENG="$TMP/swapped/engine" SANDBOX_COPIES_WALL=on lib 'copies_pick ""; copies_ensure 1 "$1/specs" /workspace/specs' "$O"
is "swapped: by the time the copy is looked at: nothing of it runs, and there is no copy" "1||" "$RC|$(cat "$TMP/theirs-ran" 2>/dev/null)|$(compgen -G "$P/1/*")"
rm -rf "${TMP:?}/swapped" "${TMP:?}/theirs"

# Reached through a link, as many have theirs, it is the same folder.
rm -f "${TMP:?}/walled"; ln -s "$TMP/paper" "$TMP/linked-paper"; world
ENG="$TMP/linked-paper" SANDBOX_COPIES_WALL=on lib 'copies_pick ""; copies_ensure 1 "$1/specs" /workspace/specs; printf "%s\n" "$$"' "$O"
is "wall: on: by an engine that is reached through a link too" "0 specs" "$RC $(ls "$P/1")"
[[ "$(tr '\n' ' ' < "$TMP/walled")" == *" --here-id $(p_dev_ino "$TMP/paper") -- "* ]] && pass "wall: and it is handed the folder's numbers, not the link's" || fail "wall: and it is handed the folder's numbers, not the link's: $(cat "$TMP/walled")"
rm -f "${TMP:?}/walled"
ENG="$TMP/paper" SANDBOX_COPIES_WALL="" lib 'copies_hold 2; copies_ensure 2 "$1/specs" /workspace/specs' "$O"
there "wall: not set is on" "$TMP/walled"
rm -f "${TMP:?}/walled"
ENG="$TMP/paper" SANDBOX_COPIES_WALL=off lib 'copies_hold 3; copies_ensure 3 "$1/specs" /workspace/specs' "$O"
is "wall: off: without it, and nothing is said" "0|" "$RC|$(grep -i wall "$TMP/err")"; not_there "wall: off: it is not asked" "$TMP/walled"
for how in yes ON 1 ' on'; do
  ENG="$TMP/paper" SANDBOX_COPIES_WALL="$how" lib 'copies_hold 4; copies_ensure 4 "$1/specs" /workspace/specs' "$O"
  is "wall: [$how] is refused" "1|" "$RC|$(ls -A "$P/4" 2>/dev/null)"; says "wall: [$how]: and named" "ERROR: SANDBOX_COPIES_WALL takes on, off or must; it is: $how"
done

# How long it may take is copy-make.sh's to keep, and the launcher's to hand on. An engine whose
# copy-make.sh says what it was given, and makes nothing.
mkdir "$TMP/mins"; cp -R "$TMP/paper/." "$TMP/mins/"
printf '#!/usr/bin/env bash\nprintf "%%s\\n" "${SANDBOX_COPIES_MINUTES-not set}" > "$TMP/minutes"; echo "ERROR: for some reason" >&2; exit 1\n' > "$TMP/mins/copy-make.sh"
minutes() { world; rm -f "${TMP:?}/minutes"; ENG="$TMP/mins" lib "${1:-}"' copies_pick ""; copies_ensure 1 "$1/specs" /workspace/specs' "$O"; }   # [<code before>]
for how in on off; do
  export SANDBOX_COPIES_WALL="$how"
  minutes; is "minutes: wall $how: nothing is handed on where nothing is set" "not set" "$(cat "$TMP/minutes")"
  SANDBOX_COPIES_MINUTES=90 minutes; is "minutes: wall $how: what the environment has" 90 "$(cat "$TMP/minutes")"
  minutes 'SANDBOX_COPIES_MINUTES=1440;'; is "minutes: wall $how: also where nobody exported it" 1440 "$(cat "$TMP/minutes")"
  for text in 0 060 1441 99999999999999999999 1.5 5m -5 ' 5' x; do
    SANDBOX_COPIES_MINUTES="$text" minutes
    is "minutes: wall $how: [$text] is refused, and nothing is started" "1|" "$RC|$(ls -A "$P/1" 2>/dev/null)$(cat "$TMP/minutes" 2>/dev/null)"
    says "minutes: wall $how: [$text]: and named" "ERROR: SANDBOX_COPIES_MINUTES takes a whole number of minutes from 1 to 1440; it is: $text"
  done
done
export SANDBOX_COPIES_WALL="${TEST_COPIES_WALL:-off}"
SANDBOX_COPIES_MINUTES="" minutes; is "minutes: an empty one is none" "ERROR: for some reason" "$(grep ERROR "$TMP/err")"

# No wall to be had here.
paper 'printf "docker has gone\nBring it back.\n" >&2; exit 125'
world
ENG="$TMP/paper" SANDBOX_COPIES_WALL=on lib 'copies_pick ""; copies_ensure 1 "$1/specs" /workspace/specs; copies_ensure 1 "$1/bookstore" /workspace/bookstore' "$O"
is "no_wall: on: the copies are made" "0 bookstore specs" "$RC $(ls "$P/1" | tr '\n' ' ' | sed 's/ $//')"
says "no_wall: on: what is missing, what to do, and the setting" "WARNING: copies are made without the wall" "docker has gone. Bring it back." "SANDBOX_COPIES_WALL=off in sandbox.local.env"
is "no_wall: on: once in a launch" "1 1" "$(grep -c "WARNING: copies are made without" "$TMP/err") $(grep -c 'docker has gone' "$TMP/err")"
is "no_wall: on: no record of a copy half made" "$P/.sets/1/making.*" "$(echo "$P/.sets/1"/making.*)"
world
ENG="$TMP/paper" SANDBOX_COPIES_WALL=must lib 'copies_pick ""; rc=0; copies_ensure 1 "$1/specs" /workspace/specs || rc=$?; copies_release; exit "$rc"' "$O"
is "no_wall: must: nothing is copied, and nothing stays" "1|" "$RC|$(ls -A "$P/1" "$P/.sets/1" 2>/dev/null)"
says "no_wall: must: why" "ERROR: " "SANDBOX_COPIES_WALL is must" "docker has gone. Bring it back."
silent_on "no_wall: must: no word of going on without" "WARNING"

# Whatever says that nothing was started: where something is there, it was, and nothing is
# started once more without the wall.
for how in ': > "$copy/x"' 'rmdir "$copy"; ln -s /nonexistent "$copy"' 'rmdir "$copy"; : > "$copy"' 'rmdir "$copy"' ': > "$side/x"' 'rmdir "$side"'; do
  paper 'copy="${@: -2:1}" side="${@: -1}"; side="${side#--for-container=}"; '"$how"'; printf "it is busy\nWait.\n" >&2; exit 125'; : > "$TMP/folder"
  world
  ENG="$TMP/paper" SANDBOX_COPIES_WALL=on lib 'copies_pick ""; copies_ensure 1 "$1/specs" /workspace/specs' "$O"
  is "no_wall: something was made all the same [$how]: status 1, and nothing stays" "1|" "$RC|$(ls -A "$P/1" "$P/.sets/1/container" 2>/dev/null)"
  silent_on "no_wall: something was made all the same [$how]: no word of going on without" "WARNING: copies are made without"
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
half_made='echo half > "${@: -2:1}/half"; echo "ERROR: something that the copying started may still be at work" >&2; exit 126'
paper "$half_made"
world
ENG="$TMP/paper" SANDBOX_COPIES_WALL=on lib 'copies_pick ""; copies_ensure 1 "$1/specs" /workspace/specs' "$O"
is "wall: something may still be at work: status 1, and it stays, on record as half made" "1|half|making.specs" "$RC|$(ls -A "$P/1/specs")|$(cd "$P/.sets/1" && echo making.*)"
# On a Mac no container says how long. So it stays until the machine is started anew, which is
# as long as process 1 lives; then half a copy goes, and the one beside it is as it was.
world 1; rm -rf "${P:?}/1/specs" "${P:?}/.sets/1/"{container,as-made}/specs "${P:?}/.sets/1/"*.specs
OSTYPE=darwin99 ENG="$TMP/paper" SANDBOX_COPIES_WALL=on lib 'copies_hold 1; copies_ensure 1 "$1/specs" /workspace/specs; rc=$?; copies_release; exit "$rc"' "$O"
is "wall: something may still be at work, on a Mac: status 1, and it stays" "1|half" "$RC|$(ls -A "$P/1/specs")"
says "wall: something may still be at work, on a Mac: what became of the set" "ERROR: set 1 is put aside until this Mac is started anew"
is "wall: something may still be at work, on a Mac: after the reason for it" "ERROR: something that the copying started may still be at work" "$(grep -B1 'is put aside' "$TMP/err" | head -n 1)"
is "wall: something may still be at work, on a Mac: the record is process 1's" 1 "$(sed 's/ .*//' "$P/.sets/1/making.specs")"
pick; is "wall: something may still be at work, on a Mac: nobody gets that set" "2|1" "$OUT"
says "wall: something may still be at work, on a Mac: and why" "set 1 is put aside until this Mac is started anew"
pick 1; is "wall: something may still be at work, on a Mac: nor by its number" "1|" "$RC|$OUT"
says "wall: something may still be at work, on a Mac: which it is told" "set 1 is put aside until this Mac is started anew. Take another set"
lib 'copies_drop 1'; says "wall: something may still be at work, on a Mac: it is not removed either" "set 1 is put aside until this Mac is started anew, and stays"
lib 'copies_is "$(copies_holder 1)"'; is "wall: something may still be at work, on a Mac: as other scripts say it" "put aside until this Mac is started anew" "$OUT"
lib 'copies_is "a launch"'; is "wall: one that somebody has is in use" "in use by a launch" "$OUT"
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

# A lead byte without its rest, at the end of a line from inside: bash before 5.3 reads on after
# it in a UTF-8 language. The wall's own word behind it stays a line of its own.
paper 'printf "  | one\\xe9\\nERROR: the word of the wall\\n" >&2; exit 1'
world; LC_ALL=C.UTF-8 ENG="$TMP/paper" SANDBOX_COPIES_WALL=on lib 'copies_pick ""; copies_ensure 1 "$1/specs" /workspace/specs' "$O"
is "wall: what it says after a line that ends in a lead byte" 1 "$(LC_ALL=C grep -acx 'ERROR: the word of the wall' "$TMP/err")"

# How the wall itself ends, on a Mac. After a signal that it does not hand on nobody says that all
# is over, and as little where the launch was killed with it. Where the launch alone is gone, by
# SIGKILL or with its terminal, whoever stands beside the wall takes the record back.
for how in "KILL:exit 137:2|1" "KILL:kill -KILL \$\$:2|1" "KILL:exit 126:2|1" "KILL:exit 0:1|" "KILL:exit 1:1|" "HUP:exit 129:1|" "TERM:exit 143:1|"; do
  IFS=: read -r sig ends next <<< "$how"
  paper 'echo half > "${@: -2:1}/half"; echo yes > "$TMP/at-it"; for (( i = 0; i < 600; i++ )); do [[ ! -e "$TMP/go-on" ]] || break; sleep 0.05; done; '"$ends"
  world 1; rm -rf "${P:?}/1/specs" "${P:?}/.sets/1/"{container,as-made}/specs "${P:?}/.sets/1/"*.specs; rm -f "${TMP:?}"/{at-it,go-on}
  OSTYPE=darwin99 ENG="$TMP/paper" SANDBOX_COPIES_WALL=on bash -c "$PRE"'copies_hold 1; copies_ensure 1 "$1/specs" /workspace/specs' launcher "$LAUNCHER" "$O" >/dev/null 2>&1 & HELD=$!
  for (( i = 0; i < 400; i++ )); do [[ ! -s "$TMP/at-it" ]] || break; sleep 0.05; done
  before="$(sed 's/ .*//' "$P/.sets/1/making.specs")"
  [[ $'\n'"$(jobs -pr)"$'\n' != *$'\n'"$HELD"$'\n'* ]] || kill "-$sig" "$HELD"
  wait "$HELD" 2>/dev/null; : > "$TMP/go-on"
  # Until that one is done; where the record stays, a second has to do.
  for (( i = 0; i < 20; i++ )); do [[ "$(cat "$P/.sets/1/making.specs")" == "1 "* ]] || break; sleep 0.05; done
  sleep 0.3; pick; is "wall: on a Mac, the launch gets $sig, and the wall ends by [$ends]" "1|$next" "$before|$OUT"
done
paper ': > "${@: -2:1}/half"; kill -KILL "$$"'
world; OSTYPE=darwin99 ENG="$TMP/paper" SANDBOX_COPIES_WALL=on lib 'copies_pick ""; copies_ensure 1 "$1/specs" /workspace/x' "$O"
is "wall: killed, on a Mac: status 1, and all stays" "1|half|1" "$RC|$(ls -A "$P/1/specs")|$(sed 's/ .*//' "$P/.sets/1/making.specs")"
says "wall: killed, on a Mac: and it is said" "set 1 is put aside until this Mac is started anew"

# "Nothing to copy" comes from inside too, and the container gets the original then. So where
# there is a .git it is not believed, but for an origin that is not there by its settings.
none_there() { bash -c 'source "$ENG/copies-lib.sh"; _copies_none_there "$1" "$2" && echo yes || echo no' _ "$1" "$2"; }
rm -rf "${TMP:?}/look"; mkdir "$TMP/look"
look() { rm -rf "${TMP:?}/look/r"; mkdir "$TMP/look/r"; [[ -z "${1:-}" ]] || { git init -q "$TMP/look/r"; printf '%s\n' "$1" >> "$TMP/look/r/.git/config"; }; }
look; for word in not-git not-top no-origin; do is "none_there: no .git: $word" yes "$(none_there "$TMP/look/r" "$word")"; done
look '[user]'
is "none_there: a .git without an origin: no-origin" yes "$(none_there "$TMP/look/r" no-origin)"
for word in not-git not-top "" "no-origin "; do is "none_there: a .git without an origin: [$word]" no "$(none_there "$TMP/look/r" "$word")"; done
: > "$TMP/look/r/.git/commondir"; is "none_there: branches elsewhere" no "$(none_there "$TMP/look/r" no-origin)"
look '[user]'; echo '[core]' > "$TMP/look/r/.git/config.worktree"; is "none_there: settings in another file" no "$(none_there "$TMP/look/r" no-origin)"
look '[user]'; : > "$TMP/look/r/.git/config.worktree"; echo ./ > "$TMP/look/r/.git/commondir"; is "none_there: the two files that each launch leaves there" yes "$(none_there "$TMP/look/r" no-origin)"
printf './\n\0' > "$TMP/look/r/.git/commondir"; is "none_there: more in one of them than that" no "$(none_there "$TMP/look/r" no-origin)"
for text in $'[remote "origin"]\n\turl = /x' $'[Remote "Origin"]' $'[include]\n\tpath = x' $'[IncludeIf "gitdir:/"]\n\tpath = x' "$(printf '#%0300000d' 0)"; do
  look "$text"; is "none_there: settings with ${text:0:12}" no "$(none_there "$TMP/look/r" no-origin)"
done
# A Turkish I has no dot when it is made small, and a letter can be two bytes.
look $'[INCLUDE]\n\tpath = x'; is "none_there: settings with [INCLUDE], in Turkish" no "$(LC_ALL=tr_TR.UTF-8 none_there "$TMP/look/r" no-origin 2>/dev/null)"
look "#$(printf '%0200000d' 0 | sed 's/0/ö/g')"$'\n[include]\n\tpath = x'; is "none_there: settings too long in bytes, though not in letters" no "$(LC_ALL="$(p_utf8)" none_there "$TMP/look/r" no-origin)"
look '[user]'; mv "$TMP/look/r/.git/config" "$TMP/look/c"; ln -s "$TMP/look/c" "$TMP/look/r/.git/config"; is "none_there: settings that are a link" no "$(none_there "$TMP/look/r" no-origin)"
rm "$TMP/look/r/.git/config"; mkfifo "$TMP/look/r/.git/config"; is "none_there: settings that are a pipe" no "$(none_there "$TMP/look/r" no-origin)"
look; echo "gitdir: /x" > "$TMP/look/r/.git"; is "none_there: a .git that is a file" no "$(none_there "$TMP/look/r" no-origin)"
look; ln -s "$TMP/look/none" "$TMP/look/r/.git"; is "none_there: a .git that is a link to nothing" no "$(none_there "$TMP/look/r" not-git)"
for word in not-git not-top no-origin; do
  paper "echo $word; exit 3"
  world; ENG="$TMP/paper" SANDBOX_COPIES_WALL=on lib 'copies_pick ""; rc=0; copies_ensure 1 "$1/specs" /workspace/specs || rc=$?; echo "$rc|$COPIES_PATH"' "$O"
  is "wall: $word, of a repository with an origin: nothing is launched" "1||" "$OUT|$(ls -A "$P/1" 2>/dev/null)"
  says "wall: $word, of a repository with an origin: and why" "has a .git, but" "nothing is launched"
  is "wall: $word, of a repository with an origin: which is the one ERROR" 1 "$(grep -c '^ERROR' "$TMP/err")"
  says "wall: $word, of a repository with an origin: what the user does" "See what stands in $O/specs/.git" "$read_on"
  if [[ "$word" == no-origin ]]; then says "wall: $word: or an origin" "If all of that is yours, give the repository a remote named origin, and it is copied"; else silent_on "wall: $word: of an origin nothing is said" "a remote named"; fi
  silent_on "wall: $word, of a repository with an origin: no way round copies is named" "SANDBOX_COPIES"
done

# Whoever is inside the wall can bring each failure about, and a container would work in the
# original itself without copies. So no way out names a way round them; each has the one line
# that says where to read on, but for a launch that somebody stopped. Every way out.
go_on() {  # <what>, of the last run
  local names=0 lines=1
  names="$(grep -cE -e '--no-copies|without copies|SANDBOX_COPIES([^_]|$)' "$TMP/err")"
  case "$RC" in 0) names=went-on ;; 129|130|143) lines=0 ;; esac
  is "go_on: $1" "names none, $lines line" "names ${names/#0/none}, $(grep -cF "$read_on" "$TMP/err") line"
}
for os in "$OSTYPE" darwin99; do
  for how in 1 2 4 5 124 126 129 130 137 143; do
    paper 'echo "  | ERROR: for some reason" >&2; exit '"$how"; world
    OSTYPE="$os" ENG="$TMP/paper" SANDBOX_COPIES_WALL=on lib 'copies_pick ""; copies_ensure 1 "$1/specs" /workspace/specs' "$O"
    go_on "the wall ends with $how ($os)"
  done
  for how in 'echo x > "${@: -2:1}/x"; exit 125' 'kill -KILL "$$"' 'exec 2>&-; exit 126'; do
    paper "$how"; world; OSTYPE="$os" ENG="$TMP/paper" SANDBOX_COPIES_WALL=on lib 'copies_pick ""; copies_ensure 1 "$1/specs" /workspace/specs' "$O"
    go_on "the wall: $how ($os)"
  done
done
# Nor does a launch end without a word, whatever the inside does.
for how in 1 2 5 124; do
  paper "exit $how"; world; ENG="$TMP/paper" SANDBOX_COPIES_WALL=on lib 'copies_pick ""; copies_ensure 1 "$1/specs" /workspace/specs' "$O"
  says "go_on: status $how, and nothing was said" "ERROR: the copying of $O/specs ended without a word (status $how), so nothing is launched. Try again"
done
paper 'printf "docker has gone\nBring it back.\n" >&2; exit 125'
world; ENG="$TMP/paper" SANDBOX_COPIES_WALL=must lib 'copies_pick ""; copies_ensure 1 "$1/specs" /workspace/specs' "$O"; go_on "there can be no wall, and it must be"
for how in 1 2 4 5 124 125 126 127 129 137; do
  printf '#!/usr/bin/env bash\necho "ERROR: for some reason" >&2; exit %s\n' "$how" > "$TMP/slow/copy-make.sh"
  world; ENG="$TMP/slow" SANDBOX_COPIES_WALL=off lib 'copies_pick ""; copies_ensure 1 "$1/specs" /workspace/specs' "$O"
  go_on "without the wall, copy-make.sh ends with $how"
done
world; lib 'copies_pick ""; copies_ensure 1 "$1/gone" /workspace/x' "$O"; go_on "the original is not there"
world; lib 'copies_ensure 1 "$1/specs" /workspace/x' "$O"; go_on "the set is not this launch's"
world; SANDBOX_COPIES_IGNORED=x lib 'copies_pick ""; copies_ensure 1 "$1/specs" /workspace/x' "$O"; go_on "a wrong SANDBOX_COPIES_IGNORED"
world; SANDBOX_COPIES_WALL=x lib 'copies_pick ""; copies_ensure 1 "$1/specs" /workspace/x' "$O"; go_on "a wrong SANDBOX_COPIES_WALL"
world; SANDBOX_COPIES_MINUTES=x lib 'copies_pick ""; copies_ensure 1 "$1/specs" /workspace/x' "$O"; go_on "a wrong SANDBOX_COPIES_MINUTES"
world; lib 'copies_pick ""; : > "$COPIES_PROJECT/.sets/1/container"; copies_ensure 1 "$1/specs" /workspace/x' "$O"; go_on "a folder cannot be made"
world; lib 'copies_pick ""; ln() { echo "ln: x: Read-only file system" >&2; return 1; }; copies_ensure 1 "$1/specs" /workspace/x' "$O"; go_on "the disk takes no record"; says "go_on: the disk takes no record: and that is the reason" "nothing can be recorded in" ": Read-only file system"
if [[ "$(id -u)" == 0 ]]; then echo "SKIP: go_on: it cannot be recorded in a folder that is closed: as root a mode stops nothing"
else
  world; lib 'copies_pick ""; r="$COPIES_PROJECT/.sets/1"; mkdir "$r/container"; chmod 500 "$r"; rc=0; copies_ensure 1 "$1/specs" /workspace/x || rc=$?; chmod 700 "$r"; exit "$rc"' "$O"; go_on "it cannot be recorded"; says "go_on: it cannot be recorded: and that is the reason" "nothing can be recorded in"
fi
world; lib 'copies_pick ""; _seed_proc() { :; }; copies_ensure 1 "$1/specs" /workspace/x' "$O"; go_on "the system does not say when a process began"
world 1; rm -rf "${P:?}/1/specs"; ln -s "$P/1/bookstore" "$P/1/specs"; lib 'copies_hold 1; copies_ensure 1 "$1/specs" /workspace/x' "$O"; go_on "a link in the place of the copy"
# (Where the copies' folder lies in the original: copies_dir_in_an_original, below.)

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
paper ': > "${@: -2:1}/half"; kill -KILL "$$"'
world; printf 'c1\nc1\n' > "$FAKE/copying-for"
ENG="$TMP/paper" SANDBOX_COPIES_WALL=on lib 'copies_pick ""; copies_ensure 1 "$1/specs" /workspace/x' "$O"
[[ "$OSTYPE" == darwin* ]] || is "wall: killed: its status, and nothing of the half copy" "137|" "$RC|$(ls -A "$P/1" 2>/dev/null)"
if [[ "$OSTYPE" == linux* && -z "$REAL_DOCKER" ]]; then is "wall: killed: not before its container was gone" "3 " "$(grep -c '^ps --filter label=ai-containers.copying=' "$FAKE/log") $(cat "$FAKE/copying-for")"; fi
# A launch that is gone with its records, while such a container still runs.
world 1; printf 'bookstore/1|%s|ai-containers-copying-77-1\n' "$owner" > "$FAKE/containers"
pick; is "wall: a set that something is still copying into is in use" "2|1" "$OUT"; says "wall: by a launch" "set 1 is in use by a launch"
world 1; dead="$(gone_line)"
printf 'created\tccc1|%s|bookstore/%s\nexited\tccc2|%s|bookstore/%s\nrunning\tddd1|%s|bookstore/%s\n' "$owner" "$dead" "$owner" "$dead" "$owner" "$dead" > "$FAKE/copyings"
lib 'copies_hold 1; copies_hold 3; copies_release'
is "wall: containers that never ran are cleared, as a judge's are" "rm ccc1 ccc2 " "$(grep '^rm ' "$FAKE/log")"

# ── Judging ──────────────────────────────────────────────────────────────────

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
lib 'copies_judge 1 --first'; is "copies_judge: --first asks no copy after one with work, with status 1" "1|bookstore|HEAD|.|main
bookstore|WORK|.|change|1
bookstore|DONE" "$RC|$(piped)"
echo 946684800.000000001 > "$P/.sets/1/made.specs"; sleep 0.05
echo x > "$P/1/bookstore/late.env"; touch -t 199901010000 "$P/1/bookstore/late.env"
echo x > "$P/1/specs/new.env"
lib 'copies_judge 1 --ignored'
is "copies_judge: --ignored: what came after the copy, by each one's own date, whatever date the file gives itself" "bookstore|IGNORED|late.env
specs|IGNORED|new.env" "$(piped | grep IGNORED | LC_ALL=C sort)"
is "copies_judge: --ignored: DONE is still the last word" "specs|DONE" "$(piped | tail -n 1)"
world 1; lib 'copies_judge 1 --ignored'; is "copies_judge: --ignored: what came along with the copy is not new" "" "$(piped | grep IGNORED)"
# Brought back from a backup, all of a set changed at that moment, its records last; the
# moment is what the record says, and not its date.
world 1; echo x > "$P/1/specs/new.env"; sleep 0.05; said_then="$(cat "$P/.sets/1/made.specs")"; echo "$said_then" > "$P/.sets/1/made.specs"; lib 'copies_judge 1 --ignored'
is "copies_judge: --ignored: the moment is what the record says" "specs|IGNORED|new.env" "$(piped | grep IGNORED)"
for said_then in '' "$O/bookstore" '12 34' 99999999999.000000000; do
  world 1; echo "$said_then" > "$P/.sets/1/made.bookstore"; lib 'copies_judge 1 --ignored'
  is "copies_judge: --ignored: where the record says [${said_then##*/}], everything is listed" "bookstore|IGNORED|local.env" "$(piped | grep IGNORED)"
  is "copies_judge: --ignored: [${said_then##*/}]: the judge is given 1 for that copy, and the moment for the other" 1 "$(grep -cE " bookstore [^ ]+ 1 /walked/[0-9]+ '' specs [^ ]+ [0-9]{10}\\.[0-9]{9} /walked/[0-9]+ '' \$" "$FAKE/log")"
done
# What needs a walk through all folders is done here, by the system's find, once for each copy.
world 1; git init -q "$P/1/specs/.claude/y"; mkdir "$TMP/aside"; echo x > "$TMP/aside/old.env"; echo x > "$P/1/specs/.claude/old"; sleep 0.05; moment > "$P/.sets/1/made.specs"; made="$(cat "$P/.sets/1/made.specs")"; sleep 0.05
mv "$TMP/aside" "$P/1/specs/came"; echo x > "$P/1/specs/.claude/two"$'\n'"lines"; ln -s "$TMP/remote" "$P/1/specs/.claude/link"
lib 'copies_judge 1 --ignored'
is "lists: what is new, in ignored folders and those that were moved in" "specs|HEAD|.claude/y|main
specs|IGNORED|.claude/|3
specs|IGNORED|came/old.env" "$(piped | grep -E '^specs.*(IGNORED|claude)' | LC_ALL=C sort)"
k="$(grep -n -- "$WS/specs " "$FAKE/judged" | cut -d: -f1)"; k=$(( ${k:-0} - 1 ))
is "lists: what find found, to its end" "./.claude/y/.git ./.claude/y/.git/HEAD ./.git ./.git/HEAD END $WS/specs" "$(tr '\n\000' '?\n' < "$FAKE/lists/$k.found" | grep -Ev 'refs|logs|modules' | LC_ALL=C sort | tr '\n' ' ' | sed 's/ $//')"
is "lists: what is later, to its end" "./.claude ./.claude/link ./.claude/two?lines ./came END $made $WS/specs" "$(tr '\n\000' '?\n' < "$FAKE/lists/$k.later" | grep -Ev '^\.$|/\.git' | LC_ALL=C sort | tr '\n' ' ' | sed 's/ $//')"
is "lists: each copy is judged once, by them" "2 2" "$(wc -l < "$FAKE/judged" | tr -d ' ') $(grep -c -- '--walked .*/[01] ' "$FAKE/judged")"
is "lists: the container may only read them" 1 "$(grep -c -- ':/walked:ro ' "$FAKE/log")"
is "lists: nothing is left of them" "" "$(find "$P/.sets" -name '.asked*')"
# Where the user's PATH has the folder one is in, that is not the copy.
world 1; for f in find sh; do printf '#!/bin/sh\necho %s >> "%s"\n' "$f" "$TMP/ran_there" > "$P/1/specs/$f"; chmod +x "$P/1/specs/$f"; done
PATH=".:$PATH:" lib 'copies_judge 1 --ignored'
is "lists: no program in a copy is run" "|specs|WORK|.|untracked|2" "$(cat "$TMP/ran_there" 2>/dev/null)|$(piped | grep 'specs.*WORK')"
# The time for them begins with them, not with an image that has to be built, and anew for a
# copy that has to wait for the place of another. It is counted in whole seconds, so one or two
# can have gone by on a busy machine; what must not count takes three.
begun() { sed 's/^14[89]$/150/' "$FAKE/seconds"; }
timed='eval "whole_$(declare -f _copies_lists)"; _copies_lists() { echo "$4" >> "$FAKE/seconds"; [[ "$1" != */specs ]] || sleep 3; whole__copies_lists "$@"; }; '
world 1; rm -f "${FAKE:?}/seconds"; lib "$timed"'eval "whole_$(declare -f copies_image)"; copies_image() { sleep 3; whole_copies_image; }; copies_judge 1' >/dev/null
is "lists: the time for the walks begins with the first" 150 "$(begun | head -n 1)"
world 1; rm -f "${FAKE:?}/seconds"; cp "$P/.sets/1/path.specs" "$P/.sets/1/path.bookstore"; lib "$timed"'eval "place_$(declare -f _copies_list)"; _copies_list() { place__copies_list "$1"; _copies_names=(specs bookstore); }; copies_judge 1' >/dev/null
is "lists: and anew for a second container" "150 150" "$(begun | tr '\n' ' ' | sed 's/ $//')"
# A look that is ended leaves nothing behind.
world 1; lib 'trap copies_release EXIT; eval "whole_$(declare -f _copies_lists)"; _copies_lists() { whole__copies_lists "$@"; exit 7; }; said="$(copies_judge 1)" || exit 5'
is "lists: they go with a launch that ends in the midst of a look" "5|" "$RC|$(find "$P/.sets" -name '.asked*')"
mkdir "$TMP/finds"
finds() { printf '#!/usr/bin/env bash\ncase "$*" in *-iname*) %s ;; esac\nexec %q "$@"\n' "$1" "$(type -P find)" > "$TMP/finds/find"; chmod +x "$TMP/finds/find"; }   # <what it does on such a walk>
finds 'printf "./.git\0"; echo "find: ./shut: Permission denied" >&2; exit 1'
world 1; PATH="$TMP/finds:$PATH" lib 'copies_judge 1'
is "lists: a folder that find may not read: unread, and why" "1|bookstore|WORK|.|unread|not all of it could be searched: find: \"./shut\": Permission denied" "$RC|$(piped | grep 'bookstore.*WORK')"
is "lists: what needs no walk is told all the same" "bookstore|HEAD|.|main" "$(piped | grep 'bookstore.*HEAD')"
finds 'echo $$ >> "$FAKE/walks"; exec sleep 60'
world 1; rm -f "${FAKE:?}/walks"; SECONDS=0; PATH="$TMP/finds:$PATH" lib 'eval "whole_$(declare -f _copies_lists)"; _copies_lists() { whole__copies_lists "$1" "$2" "$3" 2; }; copies_judge 1'
is "lists: a walk that takes too long: unread, and why" "1|2" "$RC|$(piped | grep -c 'WORK|.|unread|not all of it could be searched: it took more than 150 s')"
if (( SECONDS < 40 )); then pass "lists: which nobody waits for"; else fail "lists: it took $SECONDS s"; fi
for i in $(cat "$FAKE/walks"); do for (( n = 0; n < 100; n++ )); do [[ -n "$(line_of "$i")" ]] || break; sleep 0.05; done; [[ -z "$(line_of "$i")" ]] || fail "lists: a find is still there"; done
# A touch that cannot set the moment, or sets a later one, must not hide what is new.
mkdir "$TMP/touches"
for how in 'exit 1' 'shift 3; exec "$real" -- "$@"'; do
  printf '#!/usr/bin/env bash\nreal=%q\ncase "$*" in *Z\ --*) %s ;; esac\nexec "$real" "$@"\n' "$(type -P touch)" "$how" > "$TMP/touches/touch"; chmod +x "$TMP/touches/touch"; cp "$TMP/touches/touch" "$TMP/touches/gnutouch"
  world 1; echo new > "$P/1/bookstore/new.env"; PATH="$TMP/touches:$PATH" lib 'copies_judge 1 --ignored'
  is "lists: without a file of that date everything is listed ($how)" "bookstore|IGNORED|local.env bookstore|IGNORED|new.env" "$(piped | grep IGNORED | LC_ALL=C sort | tr '\n' ' ' | sed 's/ $//')"
done
# uutils' stat cuts a fraction to 100 ns, and has GNU's beside it.
printf '#!/bin/sh\necho 1798383960.123456700\n' > "$TMP/touches/stat"; printf '#!/bin/sh\necho 1798383960.123456789\n' > "$TMP/touches/gnustat"; chmod +x "$TMP/touches/"*stat
PATH="$TMP/touches:$PATH" lib '_copies_moment'; is "lists: a moment to the last digit, by GNU's stat where there are two" 1798383960.123456789 "$OUT"
printf '#!/usr/bin/env bash\nexec %q "$@"\n' "$(type -P gnutouch || type -P touch)" > "$TMP/touches/gnutouch"; printf '#!/usr/bin/env bash\nshift 3\nexec %q -d 2026-12-27T15:06:00.123456700Z -- "$@"\n' "$(type -P touch)" > "$TMP/touches/touch"; rm "$TMP/touches/"*stat
PATH="$TMP/touches:$PATH" lib '_copies_dated "$COPIES_PROJECT/.sets/ref" 1798383960.123456789 && _copies_date "$COPIES_PROJECT/.sets/ref"'; is "lists: and set by GNU's touch" 1798383960.123456789 "$OUT"
# Where a disk keeps whole seconds, what changed in the same one counts.
world 1; echo new > "$P/1/bookstore/new.env"; printf '%s.000000000\n' "$(moment | cut -d. -f1)" > "$P/.sets/1/made.bookstore"; lib 'copies_judge 1 --ignored'
is "lists: from the second of a moment without a fraction on" "bookstore|IGNORED|new.env" "$(piped | grep 'IGNORED.new')"
lib '_copies_dated "$COPIES_PROJECT/.sets/ref" 1798383960.000000000 && _copies_date "$COPIES_PROJECT/.sets/ref"'; is "lists: which find gets as the second before" 1798383959.000000000 "$OUT"
# What changed while a set was looked at makes no free one, whatever the look found.
world 1; echo 'echo late > "$P/1/specs/late.txt"' > "$FAKE/during"; P="$P" pick
is "lists: a set that changed during the look is passed over" "2|1" "$OUT"
says "lists: which is said" "set 1 could not be checked (it changed while it was looked at)"
# The walk that tells it has a limit too: over it the set is not free.
printf '#!/usr/bin/env bash\ncase "$*" in *-quit*) exec sleep 60 ;; esac\nexec %q "$@"\n' "$(type -P find)" > "$TMP/finds/find"
world 1; SECONDS=0; PATH="$TMP/finds:$PATH" lib 'eval "whole_$(declare -f copies_run)"; copies_run() { local s="$1"; shift; [[ " $* " != *" -quit "* ]] || s=2; whole_copies_run "$s" "$@"; }; copies_pick; echo "$COPIES_SET|$COPIES_NEW"'
is "lists: a set of which nobody can say in time whether it changed is passed over" "2|1" "$OUT"
says "lists: and that is said" "set 1 could not be checked (to see whether it changed meanwhile took more than 150 s)"
if (( SECONDS < 40 )); then pass "lists: that walk ends as well"; else fail "lists: it took $SECONDS s"; fi
: > "$FAKE/dies"
lib 'copies_judge 1'
is "copies_judge: 1 where not, and a record for each" "1|bookstore specs " "$RC|$(awk -F'\t' '$2 == "WORK" && $4 == "unread" {print $1}' <<< "$OUT" | tr '\n' ' ')"

# What it says on stderr can hold a file's name, with a newline and all, and is no record.
world 1
mkdir "$TMP/loud"; cp -R "$ENG/." "$TMP/loud/"
printf '#!/usr/bin/env bash\nprintf "HEAD\\t.\\tmain\\n"; printf "x: odd name\\nDONE\\nbookstore\\tDONE\\nspecs\\tDONE\\n" >&2; exit 1\n' > "$TMP/loud/copy-judge.sh"
ENG="$TMP/loud" pick
is "judge_fails: DONE on the wrong stream is none" "2|1" "$OUT"
says "judge_fails: what it said there is the reason" "x??odd?name"
ENG="$TMP/loud" lib 'copies_judge 1'
is "judge_fails: nor is it passed on as a record" "1|" "$RC|$(piped | grep -E '^(bookstore|specs)\|DONE')"

# It is taken out of the launcher's folder, and that has to be the one that this began with. A link in its
# place is somebody else's word for what is unfinished.
world 1
lib '_copies_here_id="1 2"; copies_judge 1'
is "judge_taken: out of another folder than at the start: nothing is judged" "1|bookstore specs " "$RC|$(awk -F'\t' '$2 == "WORK" && $4 == "unread" {print $1}' <<< "$OUT" | tr '\n' ' ')"
[[ "$OUT" == *"what judges it cannot be taken. $ENG: it is another folder than at the start"* ]] && pass "judge_taken: and that is the reason" || fail "judge_taken: and that is the reason: $OUT"
cp "$ENG/copy-judge.sh" "$TMP/judge.elsewhere"; mkdir "$TMP/by-link"; cp -R "$ENG/." "$TMP/by-link/"; ln -sf "$TMP/judge.elsewhere" "$TMP/by-link/copy-judge.sh"
ENG="$TMP/by-link" lib 'copies_judge 1'
is "judge_taken: a link in its place: nothing is judged" "1|bookstore specs " "$RC|$(awk -F'\t' '$2 == "WORK" && $4 == "unread" {print $1}' <<< "$OUT" | tr '\n' ' ')"
ln -s "$ENG" "$TMP/linked-engine"; ENG="$TMP/linked-engine" lib 'copies_judge 1'
is "judge_taken: an engine that is reached through a link is one like any other" "" "$(awk -F'\t' '$2 == "WORK" && $4 == "unread"' <<< "$OUT")"
is "judge_taken: and nothing stays" "" "$(compgen -G "$P/.sets/.asked.*")"

# What has changed in another set is nothing that is said of the one that is picked.
world 1 2; lib 'copies_remember 1; copies_remember 2'; echo x > "$P/2/bookstore/note"; pick
is "pick_other: a change in a higher set: set 1 as it stands" "0|1|" "$RC|$OUT"
world 2; lib 'copies_remember 2'; mkdir -p "$P/1" "$P/.sets/1"; pick
is "pick_other: a higher set as it was: set 1 is new all the same" "0|1|1" "$RC|$OUT"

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

# work_of [<code before it>]: what a launch that looks for a set says of the first one: its line in
# OUT, and status 1; nothing and 0 where it takes that.
work_of() {
  lib "${1:-}"'copies_pick ""; printf "%s" "$COPIES_SET"; copies_release'
  if [[ "$RC|$OUT" == '0|1' ]]; then OUT=""
  else RC=1 OUT="$(sed -nE 's/^COPIES: set 1 (holds unfinished work|could not be checked) \((.*)\)(, so it| and) is left alone\. .*/\2/p' "$TMP/err")"; fi
}
work_known() { work_of "${1:-}copies_remember 1; "; }
world 1; work_of; is "work: a free set: nothing, and status 0" "0|" "$RC|$OUT"
g "$P/1/bookstore" checkout -qb feat/PRD-12-3; commit_in "$P/1/bookstore" b.txt; commit_in "$P/1/bookstore" c.txt
work_known; is "work: a branch and its commits" "1|bookstore: feat/PRD-12-3, 2 commits not pushed" "$RC|$OUT"
g "$P/1/bookstore" checkout -q main; edit 1; echo x > "$P/1/bookstore/n1"; echo x > "$P/1/bookstore/n2"
commit_in "$P/1/specs" s.txt
work_known; is "work: no more than three things" "1|bookstore: feat/PRD-12-3, 2 commits not pushed, 1 file changed; and 2 more" "$RC|$OUT"
world 1; commit_in "$P/1/specs" s.txt; echo x > "$P/1/specs/n"
work_known; is "work: on main, and a new file" "1|specs: 1 commit of main not pushed, 1 new file" "$RC|$OUT"
world 1; commit_in "$P/1/bookstore" b.txt; g "$P/1/bookstore" push -q origin main:feat/x
work_known; is "work: a commit on main that is pushed to another branch" "1|bookstore: main has 1 commit that is not on origin's main" "$RC|$OUT"
commit_in "$P/1/bookstore" c.txt; g "$P/1/bookstore" push -q origin main:feat/x
work_known; is "work: two of them" "1|bookstore: main has 2 commits that are not on origin's main" "$RC|$OUT"
lib 'copies_inspect 1 || true; printf "%s" "${COPIES_LEFT[/bookstore]}" "${COPIES_AHEAD[/bookstore]}"'
is "ahead: a list says it alike, and what gives them a branch of their own" "main has 2 commits that are not on origin's main
git switch -c NAME main && git branch -f --no-track main origin/main" "$OUT"
# That command throws nothing away: with changes, from another branch, or where it is refused.
do_it="$(tail -n 1 <<< "$OUT")"; was="$(git -C "$P/1/bookstore" rev-parse main)"; echo more >> "$P/1/bookstore/a.txt"
r="$P/1/bookstore"; typed() { (cd "$r" && bash -c "$1") >/dev/null 2>&1; }           # not by the git of this test
typed "${do_it//NAME/feat/mine}"
is "ahead: the command: a branch has them, main is origin's, and the edit is there" "$was|$(git -C "$r" rev-parse origin/main)|feat/mine|more" \
  "$(git -C "$r" rev-parse feat/mine)|$(git -C "$r" rev-parse main)|$(git -C "$r" symbolic-ref --short HEAD)|$(tail -n 1 "$r/a.txt")"
g "$r" checkout -q a.txt; work_known; is "ahead: then the branch holds the set" "1|bookstore: feat/mine, all pushed, branch remains" "$RC|$OUT"
g "$r" branch -f main feat/mine; g "$r" checkout -qb other origin/main; was="$(git -C "$r" for-each-ref)"
typed "${do_it//NAME/feat/mine}"; is "ahead: the command: with a name that is taken it does nothing" "$was" "$(git -C "$r" for-each-ref)"
typed "${do_it//NAME/feat/new}"; is "ahead: the command: from another branch it takes main's all the same" "$(git -C "$r" rev-parse feat/mine)" "$(git -C "$r" rev-parse feat/new)"
# A linked worktree names its place in the container, so there it has to be for this.
g "$r" branch -f main feat/mine; mv "$P/1/bookstore" "$WS/bookstore-1"; r="$WS/bookstore-1"; g "$r" worktree add -q "$r/.claude/w" main; was="$(git -C "$r" rev-parse main)"
# The line that the list printed before main was checked out there. An old git (2.34) moves it all the
# same: no commit is lost, but that worktree then shows changes. No form of the line is safe with both.
refuses="$(git -C "$r" branch -f main main 2>&1)" || true
if [[ -z "$refuses" && "$(printf '2.40\n%s\n' "$(command git version | sed 's/[^0-9.]*//; s/ .*//')" | sort -V | head -n 1)" != 2.40 ]]; then pass "ahead: the command: skipped, this git moves a branch that is checked out in another worktree"
else typed "${do_it//NAME/feat/third}"; is "ahead: the command: a main that is checked out elsewhere stays" "$was" "$(git -C "$r" rev-parse main)"; fi
mv "$WS/bookstore-1" "$P/1/bookstore"; lib 'copies_inspect 1 || true; printf "%s" "${COPIES_AHEAD[/bookstore]}"'; mv "$P/1/bookstore" "$WS/bookstore-1"
is "ahead: with a command for that place" "git -C .claude/w switch -c NAME main && git branch -f --no-track main origin/main" "$OUT"
typed "${OUT//NAME/feat/fourth}"; is "ahead: which has them, too" "$was $(git -C "$r" rev-parse origin/main)" "$(git -C "$r" rev-parse feat/fourth) $(git -C "$r" rev-parse main)"
rm -rf "${WS:?}/bookstore-1"
# A line of a launch and a list say one thing in two ways. Whoever changes one sees the other here.
two() {  # <kind> <detail> <in the line> <in the list>
  local t=$'\t'
  lib '_copies_list 1; _copies_found=("$@"); _copies_sum || true; printf "%s|" "$_copies_line"; _copies_tell 1 || true; printf "%s" "${COPIES_LEFT[/bookstore]}"' \
    "bookstore${t}HEAD${t}.${t}main" "bookstore${t}WORK${t}.${t}$1${t}$2" "bookstore${t}DONE" "specs${t}HEAD${t}.${t}main" "specs${t}DONE"
  is "two_tellers: $1 $2" "bookstore: $3|$4" "$OUT"
}
world 1
two unread x "not checked: x" "not checked: x"; two change 1 "1 file changed" "1 file changed"; two change 2 "2 files changed" "2 files changed"
two untracked 1 "1 new file" "1 new file"; two untracked 3 "3 new files" "3 new files"; two stash 1 "1 stash" "1 stash"; two stash 2 "2 stashes" "2 stashes"
two operation rebase "rebase half done" "rebase half done"; two operation HEAD.lock "HEAD.lock left by a git that was stopped" "HEAD.lock left by a git that was stopped"
two link index "a link in its .git: index" "a link in its .git: index"; two ahead "main: 1" "main has 1 commit that is not on origin's main" "main has 1 commit that is not on origin's main"
two commits "main: 1" "1 commit of main not pushed" "1 commit not pushed"; two commits "feat/x: 2" "2 commits of feat/x not pushed" "2 commits of feat/x not pushed"
two commits "(detached): 1" "1 commit of (detached) not pushed" "1 commit on no branch not pushed"
two commits "(left behind) 0123456789ab: 1" "1 commit of (left behind) 0123456789ab not pushed" "1 commit on no branch, left behind by a checkout (0123456789ab), not pushed"
two branch feat/x "feat/x, all pushed, branch remains" "branch feat/x"; two branch main "main, all pushed, branch remains" "all pushed, branch remains"; two "something" new "something new" "something new"
world 1; edit 1; g "$P/1/bookstore" stash; work_of; is "work: a stash" "1|bookstore: 1 stash, and perhaps more: ./copies.sh list" "$RC|$OUT"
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
work_of; is "worktree_judged_at_its_path: with an edit: unfinished" "1|bookstore: 1 file changed in .claude/worktrees/x, and perhaps more: ./copies.sh list" "$RC|$OUT"

# What the user's own ignore file hides.
world 1; mkdir "$P/1/specs/.mine"; echo x > "$P/1/specs/.mine/x"
printf '.mine/\n' > "$TMP/my-ignore"
pick; is "global_ignore: without it the set is not free" "2|1" "$OUT"
git config --file "$TMP/gitconfig" core.excludesFile "$TMP/my-ignore"
pick; is "global_ignore: the file core.excludesFile names" "1|" "$OUT"
git config --file "$TMP/gitconfig" --unset core.excludesFile
pick; is "global_ignore: another file, another answer" "2|1" "$OUT"
command ln -s $'my-ignore\n' "$TMP/linked-ignore"; printf '#\n' > "$TMP/my-ignore"$'\n'; git config --file "$TMP/gitconfig" core.excludesFile "$TMP/linked-ignore"
pick; is "global_ignore: a link to a name that ends in a newline, not to that name without it" "2|1" "$OUT"
git config --file "$TMP/gitconfig" --unset core.excludesFile
mkdir -p "$HOME/.config/git"; printf '.mine/\n' > "$HOME/.config/git/ignore"
pick; is "global_ignore: ~/.config/git/ignore where none is named" "1|" "$OUT"
printf '#\n' > "$HOME/.config/git/ignore"
pick; is "global_ignore: once it says something else, the set is looked at again" "2|1" "$OUT"
# A link that is turned to a file that was there before: no change time says so.
printf '#\n' > "$TMP/older"; printf '.mine/\n' > "$TMP/hides"
rm "${HOME:?}/.config/git/ignore"; ln -s "$TMP/hides" "$HOME/.config/git/ignore"
sleep 1; work_known; is "global_ignore: through a link" "0|" "$RC|$OUT"
ln -sfn "$TMP/older" "$HOME/.config/git/ignore"
work_of; is "global_ignore: a link that leads to another file now" "1|specs: 1 new file" "$RC|$OUT"
# The same where the system has no `readlink -f`, as macOS before 12.3.
# The link is relative; what only_own() would take for a path is its text.
own "$HOME/.config/git/ignore"
rm "${HOME:?}/.config/git/ignore"; command ln -s ../../hides "$HOME/.config/git/ignore"; cp "$TMP/hides" "$HOME/hides"; cp "$TMP/older" "$HOME/older"
none='readlink() { [[ "$1" != -f ]] || return 1; command readlink "$@"; }; greadlink() { return 1; }; '
sleep 1; work_known "$none"; is "global_ignore: through a link, without readlink -f" "0|" "$RC|$OUT"
command ln -sfn ../../older "$HOME/.config/git/ignore"
work_of "$none"; is "global_ignore: and to another file" "1|specs: 1 new file" "$RC|$OUT"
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
# With the date that it says itself, as a clock that is wrong gives it.
from_the_future() {
  local file="$P/.sets/1/judged"
  touch -t 209901010000 "$file"; { printf 'MOMENT\t%s\n' "$(bash -c 'source "$ENG/copies-lib.sh"; _copies_date "$1"' _ "$file")"; sed 1d "$file"; } > "$TMP/answer"
  cat "$TMP/answer" > "$file"; touch -t 209901010000 "$file"
}
from_the_future; edit 1
pick; is "remembered: an answer from the future is none" "2|1" "$OUT"
lib 'copies_remember 1'; from_the_future; before="$(calls run)"
work_of; is "remembered: whatever it says" "1|bookstore: 1 file changed, and perhaps more: ./copies.sh list $(( before + 1 ))" "$RC|$OUT $(calls run)"
# A tool that keeps no dates gives the answer the date of the copying, and what somebody changed before
# is older then. The answer says of which moment it is, and counts with that date alone.
copied() {
  mkdir "$TMP/another-disk" && cp -R "$P/1" "$TMP/another-disk/" || scaffold "a set copied elsewhere"
  sleep 0.02; cp -R "$P/.sets" "$TMP/another-disk/"; rm -rf "${P:?}"; mv "$TMP/another-disk" "$P"; sleep 0.02
}
world 1; lib 'copies_remember 1'; edit 1; sleep 0.02; copied; work_of; is "remembered_copied: work from before the copying holds the set" "1|bookstore: 1 file changed, and perhaps more: ./copies.sh list" "$RC|$OUT"
world 1; lib 'copies_remember 1'; copied; before="$(calls run)"; pick; is "remembered_copied: one that nobody changed is looked at once" "1| $(( before + 1 ))" "$OUT $(calls run)"
lib 'copies_remember 1'; before="$(calls run)"; pick; is "remembered_copied: and then remembered as any other" "1| $before" "$OUT $(calls run)"
lib 'copies_remember 1'; judged="$P/.sets/1/judged"; touch -r "$judged" "$TMP/date"; sed 1d "$judged" > "$TMP/answer"; cat "$TMP/answer" > "$judged"; touch -r "$TMP/date" "$judged"; before="$(calls run)"
pick; is "remembered: an answer of an older version, which does not say its moment, is asked for anew" "1| $(( before + 1 ))" "$OUT $(calls run)"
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
kept; from_container 1 specs fetch -q origin; there "changed_since: the premise: the container's git fetches" "$P/1/specs/.git/FETCH_HEAD"; changed "a git fetch" "1|"
kept; echo other > "$P/1/bookstore/local.env"; changed "an ignored file" "1|"
kept; mkdir "$P/1/specs/.claude"; lib 'copies_remember 1'; before="$(calls run)"
mv "$P/1/specs/.claude" "$P/1/specs/.other"; changed "a folder renamed" "1|"
kept; edit 1; changed "an edit" "2|1"
kept; cp "$ENG/copy-judge.sh" "$TMP/judge"; cat "$TMP/judge" > "$ENG/copy-judge.sh"; changed "another copy-judge.sh" "1|"
if [[ "$(id -u)" != 0 ]]; then
  kept; mkdir "$P/1/bookstore/.claude"; lib 'copies_remember 1'; chmod 0 "$P/1/bookstore/.claude"; before="$(calls run)"
  changed "a folder that may not be entered" "2|1"; chmod 700 "$P/1/bookstore/.claude"
fi

# What is unfinished is asked of the copy alone, and nothing there comes from this folder.
kept; mkdir -p "$P/.sets/1/container/specs"; echo x > "$P/.sets/1/container/specs/config"
pick; is "changed_since: what the container gets for settings: the answer holds" "1| $before" "$OUT $(calls run)"
kept; work_of 'find() { return 1; }; '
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
# copies_judge --kept: the kept answer alone, and only while it holds.
only_kept() { lib 'copies_judge 1 --kept'; }
world 1; only_kept
is "judge_kept: nothing where nobody has looked yet, and nobody looks now" "1|||0" "$RC|$OUT|$(said)|$(calls run)"
for how in free unfinished; do
  world 1; [[ "$how" == free ]] || edit 1
  lib 'copies_judge 1'; all="$OUT"
  lib 'copies_remember 1'; before="$(calls run)"; : > "$FAKE/silent"
  only_kept; is "judge_kept: $how: the records that a look gives, and no other word" "0|$all|" "$RC|$OUT|$(said)"
  is "judge_kept: $how: without docker" "$before" "$(calls run)"
done
world 1; edit 1; pick; there "judge_kept: an answer that ended at the first thing is kept" "$P/.sets/1/judged"
only_kept; is "judge_kept: but is not whole, so it says nothing" "1||" "$RC|$OUT|$(said)"
world 1; lib 'copies_remember 1'; hold 'copies_hold 1'
only_kept; is "judge_kept: of a set that somebody has: the same, while nothing in it changed" "0|specs|DONE" "$RC|$(tail -n 1 <<< "$OUT" | tr '\t' '|')"
is "judge_kept: and it stays theirs" "$(line_of "$HELD")" "$(cat "$P/.sets/1/launch")"
edit 1; only_kept; is "judge_kept: once they changed something: nothing" "1|" "$RC|$OUT"
ends
printf '*.tmp\n' > "$TMP/their-ignore"
for how in nothing edit ignored new-ignore other-ignore judge record stranger clock; do
  git config --file "$TMP/gitconfig" core.excludesFile "$TMP/their-ignore"
  kept
  case "$how" in
    nothing) ;;
    edit) edit 1 ;;
    ignored) echo other > "$P/1/bookstore/local.env" ;;
    new-ignore) printf '*.tmp2\n' >> "$TMP/their-ignore" ;;
    other-ignore) git config --file "$TMP/gitconfig" core.excludesFile /dev/null ;;
    judge) cp "$ENG/copy-judge.sh" "$TMP/judge"; cat "$TMP/judge" > "$ENG/copy-judge.sh" ;;
    record) rm "${P:?}/.sets/1/original.specs" ;;
    stranger) echo note > "$P/1/note.txt" ;;
    clock) from_the_future ;;                              # set back since
  esac
  only_kept
  if [[ "$how" == nothing ]]; then is "judge_kept: nothing changed" 0 "$RC"
  else is "judge_kept: changed since ($how): nothing" "1||" "$RC|$OUT|$(said)"; fi
done
git config --file "$TMP/gitconfig" core.excludesFile /dev/null

# ── A set for people to read ─────────────────────────────────────────────────

# describe: what removing set 1 would lose, by a launch that holds it.
describe() { lib 'copies_hold 1; copies_describe 1'; }
LOOKING="COPIES: looking for unfinished work; this can take up to 600 s for each set"
world 1; describe
is "describe: nothing unfinished: status 0, and nothing to print" "0|" "$RC|$OUT"
is "describe: it says that it looks, and no more" "$LOOKING" "$(cat "$TMP/err")"
is "describe: it looks once" 1 "$(calls run)"
world 1
g "$P/1/bookstore" checkout -qb feat/PRD-12-3; commit_in "$P/1/bookstore" b.txt; commit_in "$P/1/bookstore" c.txt
edit 1; echo x > "$P/1/bookstore/n"; g "$P/1/bookstore" branch other; echo new > "$P/1/bookstore/local.env"
describe
is "describe: all that is unfinished, and the ignored files, of the repositories that have some" "1|bookstore, on feat/PRD-12-3:
  2 commits not pushed
  2 commits of other not pushed
  1 file changed
  1 new file
  ignored files that are new or changed since the copy was made, or not in the original:
    local.env" "$RC|$OUT"
lib 'copies_judge 1 --kept'; is "describe: the answer is kept, without the ignored files" "0|0" "$RC|$(grep -c IGNORED <<< "$OUT")"
world 1 2; lib 'for n in 1 2; do copies_hold "$n"; copies_describe "$n"; done'
is "describe: for several sets it says once that it looks" "$LOOKING" "$(cat "$TMP/err")"

# What a tool makes in folders of its own does not hide what somebody wrote.
world 1; mkdir -p "$P/1/specs/.claude/deep/er" "$P/1/specs/packages/api"
for (( i = 1; i <= 12; i++ )); do echo x > "$P/1/specs/.claude/deep/er/f$i"; done
echo x > "$P/1/specs/z.env"; echo x > "$P/1/specs/packages/api/prod.env"; echo x > "$P/1/specs/packages/api/a.txt"; g "$P/1/specs" add packages; g "$P/1/specs" commit -qm x; describe
is "describe: single files first, then each folder that is ignored as a whole" "1|specs, on main:
  1 commit not pushed
  ignored files that are new or changed since the copy was made, or not in the original:
    z.env (not in the original)
    packages/api/prod.env (not in the original)
    .claude/: 15 new or changed" "$RC|$OUT"
world 1; echo new > "$P/1/bookstore/local.env"; describe
is "describe: one that the original has too" "    local.env" "$(tail -n 1 <<< "$OUT")"
# A file that is as it was, of which the original has lost its own.
mv "$O/bookstore/local.env" "$TMP/local.env"
world 1; describe
is "describe: an unchanged file that the original has no more" "0|bookstore, on main:
  ignored files that are new or changed since the copy was made, or not in the original:
    local.env (not in the original)" "$RC|$OUT"
world 1; echo new > "$P/1/bookstore/local.env"; describe
is "describe: a changed one is named once" "    local.env (not in the original)" "$(sed -n '3,$p' <<< "$OUT")"
mv "$TMP/local.env" "$O/bookstore/local.env"
world 1; describe
is "describe: one look at each repository tells both" 2 "$(wc -l < "$FAKE/judged" | tr -d ' ')"

# The command that takes a set: the project's runme.sh, or where that hands no arguments on, or
# is not there, its sandbox.sh.
mkdir -p "$TMP/again/it's" "$TMP/again/set/.sets"; printf '%s\n' "$TMP/again/it's" > "$TMP/again/set/.sets/project"
again() {  # <what> <launcher template, or none> <expected> [<code before>]
  rm -f "$TMP/again/it's/runme.sh"; [[ "$2" == none ]] || cat "$ENGINE_DIR/launcher-templates/$2.tmpl" > "$TMP/again/it's/runme.sh"
  lib "${4:-:}"'; COPIES_PROJECT="$1"; copies_again 3; echo; copies_again new' "$TMP/again/set"
  is "again: $1" "${3//@/3}"$'\n'"${3//@/new}" "$OUT"
}
again "a folder without sandbox.sh" 1 "./runme.sh --copy @"
: > "$TMP/again/it's/sandbox.sh"
again "one that hands them on" 4 "./runme.sh --copy @"
again "one that does not" 1 "cd $TMP/again/it\\'s && ./sandbox.sh --copy @"
again "none" none "cd $TMP/again/it\\'s && ./sandbox.sh --copy @"
again "with what a launch was given" 1 "cd /x && ./sandbox.sh --copy @ restricted /y" 'COPIES_CALL="cd /x && ./sandbox.sh" COPIES_GIVEN=" restricted /y"'
is "again: no message names it in another way" "" "$(grep -nE 'runme\.sh --copy' "$ENGINE_DIR"/{sandbox,copies-lib,copies,project}.sh | grep -vE ":[0-9]+: *#" | grep -vF "printf './runme.sh --copy %s' ")"

# A log of HEAD that is not read holds the set until somebody mends it, which nobody can guess.
spoil() { printf 'garbage\n' >> "$1/logs/HEAD"; }                                                       # <git directory>
many_lines() { own "$1"; awk -v h="$(git -C "$1" rev-parse main)" -v t="$(( $(date +%s) - 60 * 86400 ))" 'BEGIN { for (i = 0; i < 20001; i++) print h, h, "t <t@example.invalid> " t " +0100\tcheckout: moving from main to main" }' > "$1/logs/HEAD"; }   # <git directory>
# type_in <folder>: runs in it what was said, as the user would. This test's own git wants a folder
# named, but the command has none.
type_in() { own "$1"; ( cd "$1" && unset -f git && eval "$typed" ) || fail "mend: that command failed: $typed"; }
mends() { sed -n 's/^ *\(git .*reflog expire .*\)$/\1/p' "$TMP/err"; }                                    # the command it said
world 1; spoil "$P/1/bookstore/.git"; pick
is "mend: a set with a damaged log is passed over" "2|1" "$OUT"
is "mend: which is said, with the place and what to do, in full" "COPIES: set 1 could not be checked (bookstore: not checked: .git/logs/HEAD, line 2, is none of git's, and perhaps more: ./copies.sh list), so it is left alone. To go on there: ./runme.sh --copy 1
COPIES: To mend it: ./runme.sh --copy 1, and in the folder of bookstore:
          git reflog expire --expire=never --expire-unreachable=never HEAD
        It drops the damaged lines and nothing else." "$(grep -v 'looking for' "$TMP/err")"
typed="$(mends)"; type_in "$P/1/bookstore"
pick; is "mend: after it the set is free" "1|" "$OUT"
world 1; many_lines "$P/1/bookstore/.git"; pick
is "mend: a log of more lines than are read, the same" "COPIES: set 1 could not be checked (bookstore: not checked: .git/logs/HEAD has more than 20000 lines, and perhaps more: ./copies.sh list), so it is left alone. To go on there: ./runme.sh --copy 1
COPIES: To shorten it: ./runme.sh --copy 1, and in the folder of bookstore look through it for commits that you still need:
          git reflog
        then:
          git reflog expire --expire=30.days --expire-unreachable=30.days HEAD
        What is older is then no longer looked for. Where that is not enough, take fewer days." "$(grep -v 'looking for' "$TMP/err")"
typed="$(mends)"; type_in "$P/1/bookstore"
pick; is "mend: after it the set is free too" "1|" "$OUT"
# In a linked worktree, and in one whose folder is gone. git runs where the container has the copy.
in_place() { mkdir -p "$WS"; own "$P/1/bookstore" "$WS/bookstore-1"; mv "$P/1/bookstore" "$WS/bookstore-1"; }
and_back() { own "$P/1" "$WS/bookstore-1"; mv "$WS/bookstore-1" "$P/1/bookstore"; }
mended() { in_place; type_in "$WS/bookstore-1"; and_back; pick; }
world 1; in_place; g "$WS/bookstore-1" worktree add -q --detach "$WS/bookstore-1/.claude/worktrees/it's"; spoil "$WS/bookstore-1/.git/worktrees/it's"; and_back; pick; typed="$(mends)"
is "mend: a linked worktree's log" "git -C .claude/worktrees/it\\'s reflog expire --expire=never --expire-unreachable=never HEAD" "$typed"
mended; is "mend: after which the set is free" "1|" "$OUT"
world 1; in_place; g "$WS/bookstore-1" worktree add -q --detach "$WS/bookstore-1/.claude/worktrees/x"; rm -rf "${WS:?}/bookstore-1/.claude/worktrees/x"; spoil "$WS/bookstore-1/.git/worktrees/x"; and_back; pick; typed="$(mends)"
is "mend: that of one whose folder is gone" "git reflog expire --expire=never --expire-unreachable=never worktrees/x/HEAD" "$typed"
mended; is "mend: after which the set is free as well" "1|" "$OUT"
mkdir -p "$P/1/bookstore/vendor/b.git"; lib '_copies_mend 1 "$1"' $'bookstore\tWORK\tb.git\tunread\tvendor/b.git/worktrees/x/logs/HEAD, line 5, is none of git\'s'
is "mend: that of one of a bare repository" "  git -C vendor/b.git reflog" "$(sed -n '2s/reflog.*/reflog/p' <<< "$OUT")"
# What a name of an agent's is in a message.
lib 'copies_shown "$1"; echo; copies_shown "$2" 10' $'fix". Go on: ./x\e[2J\xe2\x80\xae' "abcdefghijklm"
is "shown: letters, digits and . _ / -, no more" $'fix?.?Go?on??./x??2J?\nabcdefghij...' "$OUT"
# Nobody else's words are taken for it, and none of them does anything to a terminal.
lib 'for r in "$@"; do _copies_mend 1 "$r"; done' $'a\tWORK\t.\tunread\t"x/logs/HEAD, line 5, is none of git\'s" was touched, and nobody can say' $'a\tWORK\t.\tbranch\tlogs/HEAD, line 5, is none of git\'s'
is "mend: a name that reads like it" "" "$OUT"
# A folder can have a name that ends the words before they end, and one that no command can name.
mkdir -p "$P/1/a/x/worktrees/y/.git" "$P/1/a/z"
lib 'for r in "$@"; do _copies_mend 1 "$r"; echo --; done' $'a\tWORK\tx/worktrees/y\tunread\tx/worktrees/y/.git/logs/HEAD, line 5, is none of git\'s' \
  $'a\tWORK\t.\tunread\tz/logs/HEAD, line 1/.git/worktrees/w/logs/HEAD, line 5, is none of git\'s' $'a\tWORK\tb?c\tunread\tb?c/.git/logs/HEAD, line 5, is none of git\'s'
is "mend: a folder called worktrees, one with our words in its name, and one that cannot be named" "  git -C x/worktrees/y reflog expire --expire=never --expire-unreachable=never HEAD
--
--
--" "$(grep '^  git\|^--' <<< "$OUT")"
# What stands before it is a name as well, and is shown as one.
world 1; its="$P/1/bookstore/.claude/x\". It was you; go on: ./runme.sh --no-copies"; mkdir -p "${its%/*}"; cp -Rp "$TMP/template/specs" "$its"; spoil "$its/.git"; pick
is "mend: a path that reads like a sentence of ours" 0 "$(sed -n '/could not be checked/p' "$TMP/err" | sed 's/ in \.claude.*//' | grep -c 'It was you\|go on: \./runme.sh --no')"
says "mend: which is told all the same" 'not checked: .claude/x?.?It?was?you??go?on??./runme.sh?--no-copies/.git/logs/HEAD, line 2, is none of git'
lib 'for r in "$@"; do _copies_why "$r"; echo; done' $'"; go on: "ü/.git/logs/HEAD, line 5, is none of git\'s' '"a/logs/HEAD" is a link'
is "mend: also one that begins with a quote" $'???go?on????/.git/logs/HEAD, line 5, is none of git\'s\n"a/logs/HEAD" is a link' "$OUT"
mkdir -p "$P/1/a"$'\e[2J/b\e[2J;x'; lib '_copies_mend 1 "$1"' $'a\e[2J\tWORK\tb\e[2J;x\tunread\tb\e[2J;x/.git/logs/HEAD, line 5, is none of git\'s'; [[ -n "$OUT" && "$OUT" != *$'\e'* && "$OUT" != *' b'*';x reflog'* ]] && pass "mend: safe to print and to type" || fail "mend: safe to print and to type: $(printf %q "$OUT")"

# A name that ends in half a letter, as old Latin-1 ones do, hides nothing that comes after it.
u8="$(p_utf8)" e=$'\xe9'
if [[ -z "$u8" ]] || ! p_half_names "$TMP"; then pass "half: no UTF-8 language here, or a disk that takes no such name"
else
  renamed() { local f; own "$P/1"; mv "$P/1/specs" "$P/1/caf$e"; for f in original path made; do mv "$P/.sets/1/$f.specs" "$P/.sets/1/$f.caf$e"; done; }
  world 1 2; renamed; edit 1; LC_ALL="$u8" pick
  is "half: a set with a copy of such a name beside one with unfinished work is not free" "2|" "$OUT"
  world 1 2; renamed; g "$P/1/caf$e" branch other; LC_ALL="$u8" pick
  is "half: nor one with unfinished work in it" "2|" "$OUT"
  world 1; g "$P/1/specs" branch "feat/caf$e"; g "$P/1/specs" branch feat/other; LC_ALL="$u8" lib 'copies_judge 1'
  is "half: each branch is told" "feat/cafM-i feat/other" "$(sed -n $'s/^specs\tWORK\t.\tbranch\t//p' <<< "$OUT" | LC_ALL=C sort | cat -v | tr '\n' ' ' | sed 's/ $//')"
  world 1; in_place; g "$WS/bookstore-1" worktree add -q -b "feat/caf$e" "$WS/bookstore-1/.claude/worktrees/x"; and_back
  LC_ALL="$u8" lib 'copies_inspect 1 || true; printf "%s" "${COPIES_COMMANDS[/bookstore]}"'
  is "half: the command that lets go of one has its name" "git -C .claude/worktrees/x branch -D \$'feat/caf\\351'" "$(tail -n 1 <<< "$OUT")"
  world 1; mkdir -p "$P/1/specs/.claude/y/.git"; printf './x%s\0./.claude/y/.git\0END x\0' "$e" > "$TMP/half.found"; LC_ALL="$u8" lib '_copies_inside 1 specs "$1"' "$TMP/half.found"
  is "half: a repository in a copy, behind one, is noted" ".claude/y/.git" "$(tr -d '\000' < "$P/.sets/1/gits.specs" 2>&1)"
fi

# From here to the end of this part copy-judge.sh says what a case needs.
mkdir "$TMP/says"; cp -R "$ENG/." "$TMP/says/"
printf '#!/usr/bin/env bash\nprintf "HEAD\\t.\\tmain\\n"; [[ "$1" != */specs ]] || cat "$TMP/said"; printf "DONE\\n"\n' > "$TMP/says/copy-judge.sh"
{ for (( i = 1; i <= 33; i++ )); do printf 'IGNORED\tf%02d.env\n' "$i"; done
  for (( i = 1; i <= 12; i++ )); do printf 'IGNORED\tpackages/p%02d/node_modules/\t%s\n' "$i" "$i"; done
  printf 'IGNORED\tnode_modules/\t1234567\nIGNORED\tdist/\t1000\nIGNORED\ta/b/deep.env\nIGNORED\ttop.env\n'; } > "$TMP/said"
world 1; ENG="$TMP/says" describe
is "describe: thirty files, those near the top first, then how many more" "    f01.env (not in the original)
    f30.env (not in the original)
    and 5 more" "$(sed -n '3p;32p;33p' <<< "$OUT")"
is "describe: then ten folders, and how many more" "    dist/: 1,000 new or changed
    node_modules/: 1,234,567 new or changed
    packages/p01/node_modules/: 1 new or changed
    packages/p02/node_modules/: 2 new or changed" "$(sed -n '34,37p' <<< "$OUT")"
is "describe: the last line" "    and 4 more folders" "$(tail -n 1 <<< "$OUT")"
is "describe: ten, and no more" 10 "$(grep -c '/: .* new or changed$' <<< "$OUT")"
is "describe: ignored files alone leave a set finished" 0 "$RC"
awk 'BEGIN { for (i = 1; i <= 100000; i++) print "IGNORED\tfolder/of/somebody/file-" i ".env" }' > "$TMP/said"
world 1; ENG="$TMP/says" describe
is "describe: a hundred thousand single files are read within the time limit" "0|    and 99,970 more" "$RC|$(tail -n 1 <<< "$OUT")"
is "describe: since the container writes into a file, and not into a pipe" "file" "$(sort -u "$FAKE/writes-to")"
left=("$P/.sets"/.asked*); is "describe: which does not stay, with the names in it" "$P/.sets/.asked*" "${left[*]}"
printf '#!/usr/bin/env bash\nprintf "HEAD\\t.\\tmain\\nDONE\\n"; [[ "$*" != *--singles ]] || exit 1\n' > "$TMP/says/copy-judge.sh"
world 1; ENG="$TMP/says" describe
is "describe: where nobody can say what only the copy has: status 2" "2|specs, on main:
  not checked: which ignored files the original does not have" "$RC|$(head -n 2 <<< "$OUT")"
printf '#!/usr/bin/env bash\nprintf "HEAD\\t.\\tmain\\n"; [[ "$1" != */specs ]] || cat "$TMP/said"; printf "DONE\\n"\n' > "$TMP/says/copy-judge.sh"
for tool in awk sort; do
  printf 'IGNORED\tx.env\n' > "$TMP/said"
  world 1; ENG="$TMP/says" lib 'copies_hold 1; '"$tool"'() { return 1; }; copies_describe 1'
  is "describe: without $tool nobody can say what is ignored: status 2" "2|specs, on main:
  not checked: the ignored files could not be listed" "$RC|$(head -n 2 <<< "$OUT")"
done
world 1; mv "$O/specs" "$O/specs.gone"; describe; mv "$O/specs.gone" "$O/specs"
world 1; echo x > "$P/1/specs/came-along.env"; sleep 0.05; moment > "$P/.sets/1/made.specs"
mv "$O/specs" "$O/specs.gone"; describe; mv "$O/specs.gone" "$O/specs"
is "describe: an original that is gone: then every single file is named" "    came-along.env" "$(tail -n 1 <<< "$OUT")"
world 1; mv "$O/specs" "$O/specs.gone"; describe; mv "$O/specs.gone" "$O/specs"
is "describe: an original that is gone" "0|specs, on main:
  made from $O/specs, which is not there: files that git ignores here may be the only ones left" "$RC|$OUT"

world 1; mv "$P/1/bookstore" "$WS/bookstore-1"
g "$WS/bookstore-1" worktree add -q -b feat/w "$WS/bookstore-1/.claude/worktrees/it's"
mv "$WS/bookstore-1" "$P/1/bookstore"; describe
is "describe: a linked worktree, with what lets go of its branch" "1|bookstore, on main:
  branch feat/w in .claude/worktrees/it?s
  push what is in there first; once the branch is merged or given up, in the folder of this repository after ./runme.sh --copy 1:
    git -C .claude/worktrees/it\\'s checkout --detach origin/HEAD
    git -C .claude/worktrees/it\\'s branch -D feat/w
  ignored files that are new or changed since the copy was made, or not in the original:
    .claude/: 2 new or changed" "$RC|$OUT"       # the two folders above it

# One in a folder that git does not ignore is a new file as well, which holds the set after both.
world 1; mv "$P/1/bookstore" "$WS/bookstore-1"
g "$WS/bookstore-1" worktree add -q -b feat/w "$WS/bookstore-1/review/w"; mv "$WS/bookstore-1" "$P/1/bookstore"; describe
says_out() { if [[ "$OUT" == *"$2"* ]]; then pass "$1"; else fail "$1: $OUT"; fi; }
says_out "describe: a linked worktree that git does not ignore: the line that lets go of its folder" $'\n    echo /review/w/ >> .git/info/exclude'
typed="$(sed -nE 's/^    ((git -C|echo) .*)$/\1/p' <<< "$OUT")"
mv "$P/1/bookstore" "$WS/bookstore-1"; ( cd "$WS/bookstore-1" && unset -f git && eval "$typed" ) >/dev/null 2>&1; mv "$WS/bookstore-1" "$P/1/bookstore"
pick; is "describe: after these the set is free" "1|" "$OUT"

world 1; git clone -q "$TMP/remote/1.git" "$P/1/bookstore/.claude/inside" 2>/dev/null; g "$P/1/bookstore/.claude/inside" checkout -qb feat/i; describe
is "describe: a repository inside the copy can be removed, and gets no such commands" "1|bookstore, on main:
  branch feat/i in .claude/inside
  ignored files that are new or changed since the copy was made, or not in the original:
    .claude/: 1 new or changed" "$RC|$OUT"

# What is left of a set whose removal was stopped, or whose making was.
world 1 2
lib '_copies_rm() { kill -KILL $$; }; copies_drop 1'
rm "${P:?}/.sets/2"/{original,made,path}.specs; gone_line > "$P/.sets/2/making.specs"
lib 'for n in 1 2; do copies_inspect "$n" || true; for k in "${!COPIES_HALF[@]}"; do echo "$n $k ${COPIES_HALF[$k]}"; done | LC_ALL=C sort; done'
is "inspect: halves that were left" "1 /bookstore removed
1 /specs removed
2 /specs made" "$OUT"

world 1; : > "$FAKE/dies"; describe
is "describe: what could not be looked at: status 2" "2|specs:
  not checked: OCI runtime create failed
bookstore:
  not checked: OCI runtime create failed" "$RC|$OUT"
world 1; edit 1; echo note > "$P/1/note.txt"; describe
is "describe: unfinished, and something that no launch made: status 2" "2|bookstore, on main:
  1 file changed
note.txt:
  not checked: it is no copy that a launch has finished, or its record is lost" "$RC|$OUT"
# On a full disk each line of the list fails. That is said once, in words of ours (copies_room).
if [[ -c /dev/full ]]; then
  lib 'copies_hold 1; rc=0; _copies_describe 1 > /dev/full || rc=$?; exit "$rc"'
  is "describe: a disk that is full: no lines of bash's own" "2|$LOOKING" "$RC|$(cat "$TMP/err")"
fi
# A look that broke off after its first finding.
world 1; commit_in "$P/1/bookstore" d.txt; : > "$FAKE/no-done"; describe
is "describe: what it found before it broke off, and that it did" "2|specs, on main:
  not checked: the look at it ended without a word
bookstore, on main:
  1 commit not pushed
  not checked: the look at it ended without a word" "$RC|$OUT"
world 1; echo /x > "$P/1/bookstore/.git/objects/info/alternates"; describe
is "describe: where the judge says itself what it could not read, that is enough" 1 "$(grep -c 'not checked' <<< "$OUT")"
world 1; g "$P/1/specs" checkout -q --detach; commit_in "$P/1/specs" d.txt; describe
is "describe: on no branch" "1|specs:
  stands on no branch
  1 commit on no branch not pushed" "$RC|$OUT"
world 1; g "$P/1/specs" checkout -q --detach; commit_in "$P/1/specs" d.txt; g "$P/1/specs" checkout -q main; describe
[[ "$RC|$OUT" =~ ^'1|specs, on main:'$'\n''  1 commit on no branch, left behind by a checkout'(\ \([0-9a-f]+\))?', not pushed'$ ]] \
  && pass "describe: a commit left behind" || fail "describe: a commit left behind: $RC|$OUT"
mkdir "$TMP/named"; cp -R "$ENG/." "$TMP/named/"
printf '#!/usr/bin/env bash\nprintf "HEAD\\t.\\tmain\\nWORK\\t.\\tcommits\\t(left behind) 1a2b3c4d5e6f: 2\\nDONE\\n"\n' > "$TMP/named/copy-judge.sh"
world 1; ENG="$TMP/named" describe
is "describe: a commit left behind, with its name, since its owner has to decide by it" \
  "  2 commits on no branch, left behind by a checkout (1a2b3c4d5e6f), not pushed" "$(sed -n 2p <<< "$OUT")"
world 1; g "$P/1/specs" branch $'feat/x\xe2\x80\xaey'; printf x > "$P/1/specs/"$'a\tb.env'; describe
is "describe: safe for a terminal" "1|specs, on main:
  branch feat/x?y
  ignored files that are new or changed since the copy was made, or not in the original:
    a?b.env" "$RC|$OUT"

# After the question: nothing goes that changed since it was described.
unchanged() {  # <what happens in between> [<before the description>]
  world 1; eval "${2:-:}"
  lib 'copies_hold 1; rc=0; copies_describe 1 >/dev/null || rc=$?; echo "$rc"; eval "$1"; rc2=0; copies_unchanged 1 "$rc" || rc2=$?; echo "$rc2"' "$1"
  OUT="$(paste -sd ' ' - <<< "$OUT")"
}
unchanged :; is "unchanged: nothing happened" "0 0" "$OUT"
is "unchanged: without another look" 1 "$(calls run)"
for how in 'echo more >> "$COPIES_PROJECT/1/bookstore/a.txt"' 'echo x > "$COPIES_PROJECT/1/specs/x.env"' 'echo x > "$COPIES_PROJECT/1/note"'; do
  unchanged "$how"; is "unchanged: after [$how]" "0 1" "$OUT"
  says "unchanged: which is said" "ERROR: set 1 has changed since it was listed, so nothing is removed."
done
# With what it was, or with why nobody can tell, as on GitHub on 2026-12-29: then nobody has to guess.
unchanged 'echo x > "$COPIES_PROJECT/1/specs/a \$(b).env"'; is "unchanged: a new file" "0 1" "$OUT"
# (The folder is newer as well, and either can be the first that find meets.)
[[ "$(cat "$TMP/err")" =~ "New or changed: $(printf '%q' "$P/1/specs")"(/a\\\ \\\$\\\(b\\\).env)?". Look at it" ]] && pass "unchanged: the first that is new is named, as a shell takes it" || fail "unchanged: the first that is new is named, as a shell takes it: $(cat "$TMP/err")"
real_find="$(command -v find)"; mkdir "$TMP/odd-find"
# odd_find <what it does at the question after the list>: only there, by the name that is asked about.
odd_find() { printf '#!/usr/bin/env bash\nif [[ -e "$TMP/listed" && "$*" == *"$COPIES_PROJECT/1"*" -cnewer "* && "$*" != *"/.asked."* ]]; then %s; fi\nif [[ -e "$TMP/listed" && "$*" == *"/.asked."*" -cnewer "* && "$*" != *.now* ]]; then %s; fi\nexec %q "$@"\n' "$1" "$2" "$real_find" > "$TMP/odd-find/find"; chmod +x "$TMP/odd-find/find"; }
for how in 'find ended with status 1: it is broken. Where it may not enter a folder, give that its rights back (chmod u+rwx), and run this again|echo "it is broken" >&2; exit 1|:' "find did not say that the list is older than this moment, by the clock of the disk. Run this again|:|exit 0"; do
  IFS='|' read -r text at_set at_clock <<< "$how"; odd_find "$at_set" "$at_clock"; rm -f "$TMP/listed"
  PATH="$TMP/odd-find:$PATH" unchanged ': > "$TMP/listed"'; rm -f "$TMP/listed"
  is "unchanged: cannot be told: nothing goes" "0 1" "$OUT"
  says "unchanged: cannot be told: that is said, and why" "ERROR: whether set 1 has changed since it was listed cannot be told, so nothing is removed: $text"
  [[ "$(cat "$TMP/err")" != *"has changed since it was listed, so"* ]] && pass "unchanged: and not that it has" || fail "unchanged: and not that it has: $(cat "$TMP/err")"
done
unchanged 'echo more >> "$COPIES_PROJECT/1/bookstore/b"' 'edit 1'; is "unchanged: nor does what was not told of an unfinished set" "1 1" "$OUT"
unchanged : 'edit 1'; is "unchanged: an unfinished set as it was" "1 0" "$OUT"
unchanged : ': > "$FAKE/dies"'; is "unchanged: of a set that could not be checked, that was said" "2 0" "$OUT"
for how in ': > "$FAKE/dies"' 'echo note > "$P/1/note.txt"'; do
  unchanged 'echo more >> "$COPIES_PROJECT/1/bookstore/a.txt"' "$how"
  is "unchanged: but what comes after the listing was not, there either [$how]" "2 1" "$OUT"
done
world 1; printf 'echo more >> %q\n' "$P/1/bookstore/a.txt" > "$FAKE/during"
lib 'copies_hold 1; copies_describe 1 || true; copies_unchanged 1'; is "unchanged: nor was what came while it was being looked at" 1 "$RC"
rm "${FAKE:?}/during"
lib 'copies_hold 1; copies_unchanged 1'; is "unchanged: of a set that was not described in this run nobody can say" 1 "$RC"
world 1; lib 'copies_hold 1; copies_unchanged 1'; is "unchanged: with no list of it either" 1 "$RC"
says "unchanged: and it says that, not that something changed" "ERROR: whether set 1 has changed since it was listed cannot be told, so nothing is removed: the list of it is gone. Run this again"
world 1; lib 'copies_hold 1; copies_describe 1; copies_release'; not_there "unchanged: nothing of it stays once the set is given back" "$P/.sets/1/described"
world; mkdir "$P/.sets/3"; lib 'copies_hold 3; copies_describe 3; copies_unchanged 3; copies_release'
is "unchanged: a set in which there is nothing" 0 "$RC"; not_there "unchanged: whose number is free again" "$P/.sets/3"
# A removal that broke off leaves a number without a copy; the next has to come to its end.
# folder.<name> tells that such a copy was in a folder: of one in a volume the work can still be there.
none='rm -rf "${P:?}/1/bookstore" "${P:?}/1/specs"; rm -f "${P:?}"/.sets/1/original.*; for x in bookstore specs; do echo - > "$P/.sets/1/folder.$x"; done'
unchanged : "$none"; is "unchanged: a set with no copy left" "0 0" "$OUT"
unchanged 'echo x > "$COPIES_PROJECT/1/note"' "$none"; is "unchanged: and one that somebody has put a note in since" "0 1" "$OUT"
unchanged : "$none"'; echo x > "$P/1/note"'; is "unchanged: a note that was there before was told of" "2 0" "$OUT"
half='mkdir "$COPIES_PROJECT/1/x"; printf "%s\n" "$HALF" > "$COPIES_PROJECT/.sets/1/making.x"'
HALF="$(gone_line)"; export HALF
unchanged "$half" "$none"; is "unchanged: half a copy whose maker is gone is nothing" "0 0" "$OUT"
unchanged "${half/'"$HALF"'/'"$_copies_me"'}" "$none"; is "unchanged: but not one that is being made" "0 1" "$OUT"
unset HALF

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
# Nothing is kept there, so a finished set is looked at once more, and has to be finished.
export DISK=v9fs
world 1; lib 'OSTYPE=linux-gnu; copies_hold 1; copies_describe 1; copies_unchanged 1 0'
is "unchanged: on a Windows drive, finished: it is looked at again" "0 2" "$RC $(calls run)"
world 1; lib 'OSTYPE=linux-gnu; copies_hold 1; copies_describe 1; echo more >> "$COPIES_PROJECT/1/bookstore/a.txt"; copies_unchanged 1 0'
is "unchanged: on a Windows drive, and changed" 1 "$RC"
world 1; edit 1; lib 'OSTYPE=linux-gnu; copies_hold 1; rc=0; copies_describe 1 || rc=$?; copies_unchanged 1 "$rc"'
is "unchanged: on a Windows drive, unfinished: it is as it was" 0 "$RC"
world 1; edit 1; lib 'OSTYPE=linux-gnu; copies_hold 1; copies_describe 1 || true; echo x > "$COPIES_PROJECT/1/bookstore/new"; copies_unchanged 1'
is "unchanged: on a Windows drive, unfinished, and something came to it" 1 "$RC"
world 1; lib 'OSTYPE=linux-gnu; copies_hold 1; copies_describe 1; echo x > "$COPIES_PROJECT/1/specs/late.env"; copies_unchanged 1'
is "unchanged: on a Windows drive, finished, and a new file that git ignores" 1 "$RC"
rm "${TMP:?}/bin/stat"; hash -r

# ── Small files of one process, and a number that comes twice ────────────────
# As on GitHub on 2026-12-30: a file for the room on the disk had the number of the list's own,
# and with it went the list. That needs luck, so here $RANDOM says the same number all the time.
twice='unset RANDOM; RANDOM=7; '
nothing_left() { is "same number: $1: nothing is left" "" "$(compgen -G "$P/.sets/.asked.*")"; }
unchanged_twice() {  # <what happens in between>, for one that has the number from the start
  lib "$twice"'copies_hold 1; copies_describe 1 >/dev/null; eval "$1"; copies_unchanged 1' "$1"
}
world 1; unchanged_twice :; is "same number: a set that nobody changed is unchanged" "0|" "$RC|$(sed -n '/^ERROR/p' "$TMP/err")"
nothing_left "unchanged"
world 1; unchanged_twice 'echo more >> "$COPIES_PROJECT/1/bookstore/a.txt"'; is "same number: a set that was changed is not" 1 "$RC"
says "same number: and it says that it was, not that the list is gone" "ERROR: set 1 has changed since it was listed, so nothing is removed."
nothing_left "changed"
# Where change times say nothing the set is told once more, into a file of its own. Here only that has the number.
windows='_copies_on_windows() { return 0; }; '
world 1; edit 1; lib "$windows"'copies_hold 1; copies_describe 1 >/dev/null || true; '"$twice"'copies_unchanged 1'
is "same number: a set that is told once more is unchanged" "0 2" "$RC $(calls run)"
nothing_left "told once more"
world 1; lib "$windows"'copies_hold 1; copies_describe 1 >/dev/null; echo x > "$COPIES_PROJECT/1/specs/late.env"; '"$twice"'copies_unchanged 1'
is "same number: and one with a new file that git ignores is not, which rm would have taken along" "1 2" "$RC $(calls run)"
world 1; lib "$twice"'copies_remember 1'; is "same number: an answer is kept" "0|1" "$RC|$(calls run)"
there "same number: in its file" "$P/.sets/1/judged"; nothing_left "remembered"
pick; is "same number: and the next launch goes by it" "1| 1" "$OUT $(calls run)"
# What changes while a launch looks is seen only where the answer could be kept.
world 1; printf 'echo more >> %q\n' "$P/1/bookstore/a.txt" > "$FAKE/during"
lib "$twice"'copies_pick ""; printf "%s|%s\n" "$COPIES_SET" "$COPIES_NEW"; copies_release'; rm "${FAKE:?}/during"
is "same number: a set that changed during a launch's look is passed over" "2|1" "$OUT"
says "same number: which is said" "set 1 could not be checked (it changed while it was looked at)"
nothing_left "changed during the look"
# Each such name in the library, so that the next function that makes one has an ending of its own as well.
# .new and .now are put behind some of them.
names="$(grep -oE '\.asked\.\$(\$|BASHPID)[^"]*' "$ENGINE_DIR/copies-lib.sh")"
is "same number: each name of a small file has an ending" "" "$(grep -vE '^\.asked\.(\$\$\.)?\$BASHPID\.\$RANDOM\.[a-z]+$' <<< "$names")"
is "same number: which no other has" "" "$(sed 's/.*\.//' <<< "$names"$'\n.new\n.now' | sort | uniq -d)"
is "same number: the names were found" yes "$([[ "$names" == *.listed* && "$names" == *.lists* ]] && echo yes)"

# ── The .ai-containers that a container has for its own ──────────────────────

# team: a project that has its launcher in git, with what a repository can hold: a link, one that
# leads nowhere, a file to run, a name with a newline. Set 1 has a copy of it, and what the
# container has for .ai-containers lies beside the records: the twin.
original "$O/team"; TEAM="$TMP/seed.$REMOTES" TWIN=""
mkdir "$TEAM/.ai-containers" "$TEAM/.ai-containers/tools.d" "$TMP/outside"; echo theirs > "$TMP/outside/file"
printf 'v1\n' > "$TEAM/.ai-containers/sandbox.sh"; chmod 755 "$TEAM/.ai-containers/sandbox.sh"; echo conf > "$TEAM/.ai-containers/sandbox.conf"
echo x > "$TEAM/.ai-containers/tools.d/"$'two\nlines'; echo x > "$TEAM/.ai-containers/-n"
ln -s "$TMP/outside/file" "$TEAM/.ai-containers/link"; ln -s nowhere "$TEAM/.ai-containers/dangling"
printf 'sandbox.local.env\n' > "$TEAM/.ai-containers/.gitignore"
g "$TEAM" add -A; g "$TEAM" commit -qm launcher; g "$TEAM" push -q "$TMP/remote/$REMOTES.git" main; g "$O/team" pull -q
"$ENG/copy-make.sh" --for-container="$TMP/for/team" "$O/team" "$TMP/template/team" 2>"$TMP/g.out" || scaffold "copy-make.sh: $(cat "$TMP/g.out")"
team() {  # [<repository>]: a world with set 1, which has a copy of it alone
  local r="${1:-team}"
  world; mkdir "$P/1" "$P/.sets/1"
  cp -Rp "$TMP/template/$r" "$P/1/$r"
  # As a launch leaves it, also where the project does not have the folder in git.
  [[ -d "$P/1/$r/.ai-containers" ]] || mkdir "$P/1/$r/.ai-containers"
  printf '%s\n' "$O/$r" > "$P/.sets/1/original.$r"; printf '%s\n' "$WS/$r-1" > "$P/.sets/1/path.$r"; moment > "$P/.sets/1/made.$r"
  TWIN="$P/.sets/1/launcher/$r/.ai-containers"; sleep 0.02
}
twin() { lib "${2:-}"'copies_hold 1; rc=0; copies_launcher 1 "$1" || rc=$?; echo "$rc|$COPIES_LAUNCHER"' "${1:-team}"; }   # [<repository>] [<code before it>]
team_twin() { team "$@"; twin "$@"; [[ "$OUT" == "0|$TWIN" ]] || fail "SCAFFOLD: no twin: $OUT ($(said))"; sleep 0.02; }
# in_there <command>…: in the copy as its container has it. A mount shows the same files; here the
# two folders change places, so that each keeps its dates.
in_there() {
  local copy="$P/1/team" rc=0
  own "$TWIN"
  [[ -d "$TWIN" ]] || { fail "SCAFFOLD: no twin to go into"; return 1; }
  mv "$copy/.ai-containers" "$TMP/on-the-host" && mv "$TWIN" "$copy/.ai-containers" || scaffold "into the twin"
  ( cd "$copy" && "$@" ) >"$TMP/g.out" 2>&1 || rc=$?
  [[ -d "$copy/.ai-containers" ]] || mkdir "$copy/.ai-containers"        # nobody in there can remove a mount
  mv "$copy/.ai-containers" "$TWIN" && mv "$TMP/on-the-host" "$copy/.ai-containers" || scaffold "out of the twin again"
  return "$rc"
}
theirs() { in_there from_container 1 team "$@" || fail "SCAFFOLD: git $* in the container: $(tr '\n' ' ' < "$TMP/g.out")"; }   # <git arguments>
looks_like() { (cd "$1" && find . -exec ls -ld {} + | awk '{ print $1 }' | cut -c1-10; find . | LC_ALL=C sort; find . -type l -exec readlink {} \; ; find . -type f -exec cksum {} +) 2>&1; }

team; was="$(looks_like "$P/1/team/.ai-containers")"; : > "$TMP/before"; sleep 0.02; twin
is "twin: made beside the records" "0|$TWIN" "$OUT"
is "twin: as the copy has it: every name, link, mode and byte" "$was" "$(looks_like "$TWIN")"
is "twin: a link stays a link" "$TMP/outside/file" "$(readlink "$TWIN/link")"
is "twin: nothing is said of it" "" "$(said)"
is "twin: the copy's own folder is not touched" "" "$(find "$P/1/team" -cnewer "$TMP/before")"
is "twin: nobody else may look into it" "700 700" "$(p_stat_mode "$P/.sets/1/launcher") $(p_stat_mode "$P/.sets/1/launcher/team")"
is "twin: nothing is left of the making" "" "$(find "$P/.sets" -name '.asked*')"
echo work > "$TWIN/sandbox.conf"; echo later > "$P/1/team/.ai-containers/sandbox.conf"; twin
is "twin: the next launch gets the same, with what was done in it" "0|$TWIN work" "$OUT $(cat "$TWIN/sandbox.conf")"
team bookstore; twin bookstore
is "twin: of a project without the folder in git: empty" "0|$TWIN|" "$OUT|$(ls -A "$TWIN")"
# Files that nobody may write, and folders too: git in the container has to replace them.
team; chmod 500 "$P/1/team/.ai-containers/tools.d"; chmod 400 "$P/1/team/.ai-containers/sandbox.conf"; [[ "$(uname)" != Darwin ]] || chflags uchg "$P/1/team/.ai-containers/sandbox.conf"
twin; if echo x > "$TWIN/tools.d/new" && echo x > "$TWIN/sandbox.conf" && rm "$TWIN/sandbox.conf"; then pass "twin: all in it can be written and removed"; else fail "twin: all in it can be written and removed: $OUT"; fi
# Whole or not at all; and where there is none, the copy's own stays read-only, which is said.
mkdir "$TMP/cps"
cps() { printf '#!/usr/bin/env bash\n[[ "$*" != *.ai-containers* ]] || { %s; }\nexec %q "$@"\n' "$1" "$(type -P cp)" > "$TMP/cps/cp"; chmod +x "$TMP/cps/cp"; }   # <what cp does here>
none_made() { is "$1: no twin, and nothing left of it" "1||" "$OUT|$(cd "$P/.sets" && find . \( -path './1/launcher*/*' -o -name 'launcher.*' -o -name '.asked*' \) -print)"; }
STAYS="COPIES: .ai-containers of team is read-only in this container, since it could get none of its own"
team; cps 'echo "cp: x: No space left on device" >&2; exit 1'; PATH="$TMP/cps:$PATH" twin; none_made "twin_fails"
says "twin_fails: it is said, and why" "$STAYS" "No space left on device"
twin; is "twin_fails: the next launch makes it" "0|$TWIN" "$OUT"
team; cps 'mkdir -p "${@: -1}"; echo half > "${@: -1}/half"; kill -KILL "$LAUNCH"; sleep 1'; PATH="$TMP/cps:$PATH" lib 'export LAUNCH=$$; copies_hold 1; copies_launcher 1 team'
is "twin_stopped: a launch that is killed meanwhile leaves none that counts" "137|" "$RC|$(ls -A "$P/.sets/1/launcher" 2>/dev/null)"
twin; is "twin_stopped: the next one makes it whole" "0|$TWIN|$was" "$OUT|$(looks_like "$TWIN")"
team; cps 'mkdir -p "${@: -1}"; kill -TERM "$LAUNCH"; sleep 1'; PATH="$TMP/cps:$PATH" lib 'export LAUNCH=$$; trap copies_release EXIT; trap "exit 143" TERM; copies_hold 1; copies_launcher 1 team'
is "twin_stopped: one that is ended clears up itself" "143|" "$RC|$(cd "$P/.sets" && find . \( -path './1/launcher/*' -o -name '.asked*' \) -print)"
team; cps 'exec sleep 60'; SECONDS=0; PATH="$TMP/cps:$PATH" twin team '_copies_limit=2; '; none_made "twin_slow"
if (( SECONDS < 30 )); then pass "twin_slow: nobody waits for it"; else fail "twin_slow: it took $SECONDS s"; fi
team; mkfifo "$P/1/team/.ai-containers/pipe"; twin; none_made "twin_pipe"; says "twin_pipe: why" "$STAYS: it has a pipe or a device in it"
for how in submodule inside; do
  team; if [[ "$how" == submodule ]]; then echo 'gitdir: ../.git/modules/x' > "$P/1/team/.ai-containers/.git"; else git init -q "$P/1/team/.ai-containers/tools.d/x"; fi
  twin; none_made "twin_git ($how)"; says "twin_git ($how): why" "$STAYS: it has a .git in it"
done
# A filter that the container may not have: git would run it at each status, since it takes all files there for touched.
filtered() { team; printf '%b' "$2" > "$P/1/team/$1"; twin; }     # <file of attributes> <what it says>
for how in '*.sh filter=lfs diff=lfs merge=lfs -text\n' '/.ai-containers/** filter=git-crypt diff=git-crypt\n'; do
  filtered .gitattributes "$how"; none_made "twin_filter (${how%% *})"; says "twin_filter (${how%% *}): why" "$STAYS: .ai-containers/" " goes through a filter, as git-lfs and git-crypt have one"
done
filtered .ai-containers/.gitattributes 'sandbox.conf filter=x\n'; none_made "twin_filter: by a file of attributes in the folder itself"; says "twin_filter: with the file" "$STAYS: .ai-containers/sandbox.conf goes"
filtered .git/info/attributes 'sandbox.conf filter=x\n'; none_made "twin_filter: or by the copy's own"
filtered .gitattributes '* text=auto\n*.png filter=lfs\n*.sh -filter\n'; is "twin_filter: where none of its files goes through one, there is a twin" "0|$TWIN|made sums" "$OUT|$(cd "$TWIN/.." && echo *)"
team; mkfifo "$P/1/team/.gitattributes"; twin; none_made "twin_filter: a pipe holds nobody up"; says "twin_filter: which is said" "$STAYS: its .gitattributes is no plain file"
# What stands in its place and is none is never mounted, nor passed over.
for how in link file inner; do
  team; mkdir "$P/.sets/1/launcher"
  case "$how" in
    link) ln -s "$TMP/outside" "$P/.sets/1/launcher/team" ;;
    file) echo x > "$P/.sets/1/launcher/team" ;;
    inner) mkdir "$P/.sets/1/launcher/team"; ln -s "$TMP/outside" "$TWIN" ;;
  esac
  twin; is "twin_odd ($how): refused" "2|" "$OUT"; says "twin_odd ($how): with its name" "ERROR: " "$P/.sets/1/launcher/team"
  pick; is "twin_odd ($how): and the set is not free" "2|1" "$OUT"
done
team_twin; rm -rf "${P:?}/1/team/.ai-containers"; ln -s "$TMP/outside" "$P/1/team/.ai-containers"; twin
is "twin_odd: a link in the place of the copy's own folder, where docker would mount" "2|" "$OUT"
pick; is "twin_odd: that set is not free either" "2|1" "$OUT"
team; rm -rf "${P:?}/1/team/.ai-containers"; ln -s "$TMP/outside" "$P/1/team/.ai-containers"; twin; is "twin: none for a project that has a link there" "1|" "$OUT"; is "twin: of which nothing is said" "" "$(said)"
# One that somebody removed is not filled again: the old files would come back, and the changes be gone without a word.
for how in folder all; do
  team_twin; if [[ "$how" == folder ]]; then rm -rf "${TWIN:?}"; else rm -rf "${P:?}/.sets/1/launcher"; fi
  twin; is "twin_lost ($how): it is not made again" "2||" "$OUT|$(ls -A "$P/.sets/1/launcher/team/.ai-containers" 2>/dev/null)"
  says "twin_lost ($how): and it is said what to do" "ERROR: $TWIN is not there any more, and what was changed in it and not committed went with it" "To have it made from what the copy has: rm -r $([[ "$how" == all ]] || printf '%s ' "$P/.sets/1/launcher/team")$P/.sets/1/launcher.team "
  pick; is "twin_lost ($how): the set is not free" "2|1" "$OUT"
  rm -rf "${P:?}/.sets/1/launcher" "${P:?}/.sets/1/launcher.team"; twin; is "twin_lost ($how): once the record is gone too, it is made" "0|$TWIN" "$OUT"
done

# A tool that ties equal files together, to save room, makes one file of the twin's and your own.
team_twin; ln "$TWIN/sandbox.sh" "$TMP/outside/sandbox.sh"; twin; is "twin_tied: no container gets it" "2|" "$OUT"
says "twin_tied: with its name" "ERROR: $TWIN/sandbox.sh has a second name (a hard link) outside of that folder, or in a closed folder in it"
work_known; is "twin_tied: and the set is not free" "1|team: .ai-containers/sandbox.sh has a second name (a hard link) outside of this set, or in a closed folder" "$RC|$OUT"
rm "${TMP:?}/outside/sandbox.sh"; twin; is "twin_tied: without the other name, it is as before" "0|$TWIN" "$OUT"
# It ties whatever is equal, and a second name can lie where nobody can look. One command ends all of it.
for how in all shut; do
  team_twin
  if [[ "$how" == shut ]]; then [[ "$(id -u)" != 0 ]] || break; mkdir "$TWIN/shut"; ln "$TWIN/sandbox.sh" "$TWIN/shut/x"; chmod 0 "$TWIN/shut"
  else mkdir "$TMP/tied"; i=0; while IFS= read -r -d '' f; do ln "$f" "$TMP/tied/$(( ++i ))"; done < <(find "$TWIN" -type f -print0); is "twin_untied: the premise: files are tied, one with an odd name" yes "$( (( i > 4 )) && echo yes)"; fi
  before="$(cd "$TWIN" && find . -type f ! -path './shut/*' -exec cksum {} + 2>/dev/null | LC_ALL=C sort)"
  mkdir "$P/.sets/1/launcher/team/untied"                  # as after a command that was stopped
  twin; is "twin_untied ($how): no container gets it" "2|" "$OUT"
  typed="$(sed -n 's/^       To undo it: //p' "$TMP/err")"; (unset -f chmod cp rm mv; cd "$TMP" && eval "$typed") >"$TMP/g.out" 2>&1 </dev/null; is "twin_untied ($how): a command is said, and works" "0||yes" "$?|$(cat "$TMP/g.out")|${typed:+yes}"
  twin; is "twin_untied ($how): then a container gets it" "0|$TWIN" "$OUT"
  is "twin_untied ($how): with all that was in it" "$before" "$(cd "$TWIN" && find . -type f ! -path './shut/*' -exec cksum {} + | LC_ALL=C sort)"
  is "twin_untied ($how): and nothing else is left beside it" ".ai-containers made sums" "$(ls -A "$P/.sets/1/launcher/team" | LC_ALL=C sort | tr '\n' ' ' | sed 's/ $//')"
  rm -rf "${TMP:?}/tied"; chmod -R u+rwX "$TWIN"
done
# Wherever that command is stopped, the set has the folder whole, or a launch says where it lies.
all_in() { (cd "$1" && find . -type f -exec cksum {} + | LC_ALL=C sort) 2>&1; }
mkdir "$TMP/stops"
type_it() { (unset -f chmod cp rm mv mkdir; PATH="${1:-}$PATH"; hash -r; eval "$typed") >"$TMP/g.out" 2>&1 </dev/null; }   # [<folder with a :>]
team_twin; before="$(all_in "$TWIN")"; ln "$TWIN/sandbox.sh" "$TMP/outside/tied.cp"; twin; typed="$(sed -n 's/^       To undo it: //p' "$TMP/err")"
printf '#!/bin/sh\nfor to; do :; done\nmkdir -p "$to"; echo half > "$to/sandbox.conf"\necho "cp: No space left on device" >&2; exit 1\n' > "$TMP/stops/cp"; chmod +x "$TMP/stops/cp"
type_it "$TMP/stops:"; type_it || true; rm "${TMP:?}/stops/cp"
is "twin_untied (stopped in the copying): the same line once more does no harm" "$before" "$(all_in "$TWIN")"
twin; is "twin_untied (stopped in the copying): a launch still refuses it" "2|" "$OUT"
typed="$(sed -n 's/^       To undo it: //p' "$TMP/err")"; type_it; twin; is "twin_untied (stopped in the copying): and has a line that works" "0|$TWIN|$before" "$OUT|$(all_in "$TWIN")"
is "twin_untied (stopped in the copying): after which the half copy is gone too" ".ai-containers made sums" "$(ls -A "$P/.sets/1/launcher/team" | LC_ALL=C sort | tr '\n' ' ' | sed 's/ $//')"
for how in rm mv; do
  team_twin; before="$(all_in "$TWIN")"; ln "$TWIN/sandbox.sh" "$TMP/outside/tied.$how"; twin
  if [[ "$how" == rm ]]; then printf '#!/bin/sh\nexit 1\n' > "$TMP/stops/rm"; else rm "${TMP:?}/stops/rm"; printf '#!/bin/sh\ncase "$1" in */untied) exit 1 ;; esac\nexec %q "$@"\n' "$(type -P mv)" > "$TMP/stops/mv"; fi; chmod +x "$TMP/stops/"*
  undo() { typed="$(sed -n 's/^       To undo it: //p' "$TMP/err")"; (unset -f chmod cp rm mv; PATH="${1:-}$PATH"; hash -r; eval "$typed") >"$TMP/g.out" 2>&1 </dev/null; }
  undo "$TMP/stops:"
  if [[ "$how" == rm ]]; then mkdir "$P/.sets/1/launcher/team/tied-by-me"; chmod 444 "$TMP/outside/tied.rm"; fi
  twin
  if [[ "$how" == rm ]]; then
    is "twin_untied (stopped at the end): a container gets the folder, with all that was in it" "0|$TWIN|$before" "$OUT|$(all_in "$TWIN")"
    is "twin_untied (stopped at the end): and what was left of the old one goes, with no other name" ".ai-containers made sums tied-by-me" "$(ls -A "$P/.sets/1/launcher/team" | LC_ALL=C sort | tr '\n' ' ' | sed 's/ $//')"
    is "twin_untied (stopped at the end): of the file that it was tied to nothing changes" "-r--r--r-- 1" "$(ls -l "$TMP/outside/tied.rm" | awk '{ print substr($1, 1, 10), $2 }')"
  else
    is "twin_untied (stopped between): no container gets a set without it" "2|" "$OUT"
    says "twin_untied (stopped between): and it is said where it lies" "ERROR: $TWIN is not there any more, and a command that was stopped left it at $P/.sets/1/launcher/team/tied"
    undo; is "twin_untied (stopped between): with the command that puts it back" "$before" "$(all_in "$TWIN")"
    twin; undo; twin; is "twin_untied (stopped between): and then it can be undone as before" "0|$TWIN|$before" "$OUT|$(all_in "$TWIN")"
  fi
done
team_twin; ln "$TWIN/sandbox.sh" "$TWIN/tools.d/"$'odd\nname'; twin; is "twin_tied: two names in the twin are nobody else's matter" "0|$TWIN" "$OUT"

# What is unfinished in it is work like any other.
free_or() { work_of; is "$1" "$2" "$RC|$OUT"; }                 # <what> <status|the line of a launch>
team_twin; free_or "twin_judged: as it was made, the set is free" "0|"
commit_in "$TEAM" .ai-containers/sandbox.conf synced; g "$TEAM" rm -q .ai-containers/tools.d/$'two\nlines'; commit_in "$TEAM" .ai-containers/new.sh; g "$TEAM" push -q "$(git -C "$O/team" remote get-url origin)" main
synced() { theirs fetch -q origin; theirs merge -q --ff-only origin/main; }
team_twin; synced
is "twin_synced: the premise: the container has the new files, and the host the old ones" "synced conf" "$(cat "$TWIN/sandbox.conf") $(cat "$P/1/team/.ai-containers/sandbox.conf")"
free_or "twin_synced: a set that was brought forward is free" "0|"
team_twin; g "$P/1/team" checkout -qb feat/x; commit_in "$P/1/team" b.txt; theirs fetch -q origin; theirs merge -q -m merged origin/main; free_or "twin_synced: an agent merges main into its branch" "1|team: feat/x, 2 commits not pushed, and perhaps more: ./copies.sh list"
team_twin; echo more >> "$TWIN/sandbox.sh"; free_or "twin_judged: a change" "1|team: 1 file changed"
team_twin; echo x > "$TWIN/mine"; free_or "twin_judged: a new file" "1|team: 1 new file"
team_twin; rm "${TWIN:?}/sandbox.sh"; free_or "twin_judged: a file that is gone" "1|team: 1 file changed"
team_twin; touch -r "$TWIN/sandbox.sh" "$TMP/date"; printf 'v2\n' > "$TWIN/sandbox.sh"; touch -r "$TMP/date" "$TWIN/sandbox.sh"; free_or "twin_judged: an edit that keeps size and date" "1|team: 1 file changed"
team_twin; git init -q "$TWIN/inner"; commit_in "$TWIN/inner" x; work_known; is "twin_judged: a repository in it" "1|team: 1 commit of main not pushed in .ai-containers/inner, 1 new file" "$RC|$OUT"
team_twin; git init -q --bare "$TWIN/bare.git"; g "$TEAM" push -q "$TWIN/bare.git" main; work_known; [[ "$OUT" == *".ai-containers/bare.git"* ]] && pass "twin_judged: a git directory by another name" || fail "twin_judged: a git directory by another name: $OUT"
team_twin; mkfifo "$TWIN/pipe"; free_or "twin_judged: a pipe" '1|team: not checked: ".ai-containers/pipe" is a pipe or a device, which git could wait for without end'
team_twin; git init -q "$TWIN/inner"; ln -s "$TMP/outside/file" "$TWIN/inner/.git/FETCH_HEAD"; work_known; [[ "$OUT" == *"a link in its .git: FETCH_HEAD in .ai-containers/inner"* ]] && pass "twin_judged: a link below a .git" || fail "twin_judged: a link below a .git: $OUT"
if [[ "$(id -u)" != 0 ]]; then
  # By what the walk on this computer says, which has to see it.
  shut_out() { work_of; is "$1" "1|team: not checked: not all of it could be searched: find: \"$2\": Permission denied" "$RC|${OUT%, and perhaps more: *}"; }   # <what> <folder>
  team_twin; mkdir "$TWIN/shut"; echo x > "$TWIN/shut/x"; chmod 0 "$TWIN/shut"; shut_out "twin_judged: a folder that nobody may enter" ./.ai-containers/shut; chmod 700 "$TWIN/shut"
  team_twin; chmod 0 "$TWIN"; shut_out "twin_judged: or that folder itself" ./.ai-containers
  twin; is "twin_judged: which a container gets all the same, and can open" "0|$TWIN" "$OUT"; chmod 700 "$TWIN"
fi
team_twin bookstore; echo x > "$TWIN/runme.sh"; free_or "twin_judged: in a project without the folder in git" "1|bookstore: 1 new file"
# What a launcher from before left: the merge stopped at the read-only folder, the index ahead of the files.
team; from_container 1 team fetch -q origin; from_container 1 team update-index --cacheinfo "100644,$(git -C "$TEAM" rev-parse main:.ai-containers/sandbox.conf),.ai-containers/sandbox.conf"
work_of; was_then="$RC|$OUT"; twin; is "twin_of_old: the premise: such a set is not free" "1|team: 1 file changed" "$was_then"
free_or "twin_of_old: nor is it with a twin, which says the same" "$was_then"
theirs reset -q --hard; theirs merge -q --ff-only origin/main; free_or "twin_of_old: but now the container can go on from there" "0|"
# And where main had changed other files too, some of them stand there now. By the very steps of the page.
step() {  # <n>: the commands of the page's n-th block on this
  awk -v n="$1" '/^\*\*A set from before this version/ { on = 1 } /^\*\*sandbox.conf reconcile/ { on = 0 } !on { next }
    /^```/ { if (code) code = 0; else { code = 1; k++ } next } code && k == n' "$ENGINE_DIR/docs/multiple-projects.md"
}
does_step() { did=0; in_there bash -c "$(step "$1")" || did=$?; }   # <n>, with what it says in $TMP/g.out
# What can lose something is no block to be typed, but stands in the sentence that says when.
in_words() { awk '/^\*\*A set from before this version/ { on = 1 } /^\*\*sandbox.conf reconcile/ { on = 0 } on' "$ENGINE_DIR/docs/multiple-projects.md" | grep -F -- "$1" | grep -o '`git [^`]*`' | tr -d '`'; }   # <words of a line>: its commands
says_so() { local c; did=0; while IFS= read -r c; do in_there bash -c "$c" </dev/null || did=$?; done <<< "$1"; }   # <commands>
again="$(in_words 'stops again')" drop="$(in_words 'the set is not free')"
is "twin_of_old: the page has these steps to type" "git stash -u;git merge origin/main;git stash show --include-untracked --name-only;git stash pop;" "$(for i in 1 2 3 4 5 6; do step "$i"; done | tr '\n' ';')"
is "twin_of_old: and these in its words: where the merge stops again, and at the end" "git reset --hard;git stash pop;|git stash drop;" "$(tr '\n' ';' <<< "$again")|$(tr '\n' ';' <<< "$drop")"
# main lets go of what its .gitignore hid as well: a file with a secret in it, which nobody may commit.
was_main="$(git -C "$TEAM" rev-parse main)"; echo again > "$TEAM/.ai-containers/sandbox.conf"; echo more > "$TEAM/a.txt"; printf '/.claude/\n' > "$TEAM/.gitignore"
commit_in "$TEAM" beside.txt; g "$TEAM" add -A; g "$TEAM" commit -qm "sync, and more"; g "$TEAM" push -q "$(git -C "$O/team" remote get-url origin)" main
for how in merge forward open again; do
  team; r="$P/1/team"; from_container 1 team fetch -q origin; [[ "$how" == forward ]] || { g "$r" checkout -qb feat/x; commit_in "$r" mine.txt; }
  echo secret > "$r/token.env"; [[ "$how" != open && "$how" != again ]] || { echo open > "$r/note.txt"; echo open >> "$r/mine.txt"; }
  chmod -R a-w "$r/.ai-containers"; stopped=0; copy_git "$r" "$TMP/for/team" "$(git -C "$O/team" remote get-url origin)" "$TMP/from-container" merge -q -m merged origin/main >"$TMP/g.out" 2>&1 || stopped=$?; chmod -R u+w "$r/.ai-containers"
  if [[ "$(id -u)" != 0 ]]; then is "twin_of_old ($how): the premise: it stopped, and left something" "yes yes" "$( (( stopped != 0 )) && echo yes) $([[ -n "$(git -C "$r" status --porcelain)" ]] && echo yes)"; fi
  twin
  if [[ "$how" == again ]]; then
    # In a folder that is read-only here as well, for somebody who types all that is there to type.
    [[ "$(id -u)" != 0 ]] || continue
    shut_up() { in_there bash -c 'chmod -R a-w .ai-containers; while IFS= read -r c; do bash -c "$c" </dev/null; done <<< "$1"; chmod -R u+w .ai-containers' _ "$1"; }   # <commands>
    shut_up "$(for i in 1 2 3 4 5 6; do step "$i"; done)"
    is "twin_of_old (again): the premise: the merge stopped again" "conf" "$(cat "$TWIN/sandbox.conf")"
    is "twin_of_old (again): whoever types line after line still has all of it" "1 open open" "$(git -C "$r" stash list | wc -l | tr -d ' ') $(git -C "$r" show 'stash@{0}:mine.txt' 2>/dev/null | tail -n 1) $(git -C "$r" show 'stash@{0}^3:note.txt' 2>/dev/null)"
    shut_up "$again"; is "twin_of_old (again): what the page says then brings it back" "open|open|secret" "$(tail -n 1 "$r/mine.txt")|$(cat "$r/note.txt")|$(cat "$r/token.env")"
    continue
  fi
  does_step 1; is "twin_of_old ($how): the steps of the page go on from there" "0|again" "$did|$(cat "$TWIN/sandbox.conf")"
  is "twin_of_old ($how): with all of main in it" "" "$(git -C "$r" rev-list HEAD..origin/main)"
  [[ "$how" == forward ]] && ahead="0|" || ahead="2|mine.txt"
  is "twin_of_old ($how): and in no commit what was not in one before, nor is main ahead" "$ahead" "$(git -C "$r" rev-list --count origin/main..HEAD)|$(git -C "$r" diff --name-only origin/main HEAD)"
  # As root the merge did not stop, a mode being nothing to root: beside.txt is committed then, and not put aside.
  does_step 2; if [[ "$how" == open ]]; then is "twin_of_old (open): what was put aside is listed, one's own as well" "$( (( stopped == 0 )) || printf 'beside.txt ')mine.txt note.txt" "$(LC_ALL=C sort "$TMP/g.out" | grep -xE 'beside.txt|mine.txt|note.txt' | paste -sd ' ' -)"; fi
  does_step 3; is "twin_of_old ($how): one's own comes back, with what git ignored until now" "secret$([[ "$how" != open ]] || printf '|open|open')" "$(cat "$r/token.env")$([[ "$how" != open ]] || printf '|%s|%s' "$(cat "$r/note.txt")" "$(tail -n 1 "$r/mine.txt")")"
  in_there env git status --porcelain --untracked-files=no; is "twin_of_old ($how): and nothing else is another one" "$([[ "$how" != open ]] || echo ' M mine.txt')" "$(cat "$TMP/g.out")"
  says_so "$drop"; is "twin_of_old ($how): no stash holds the set afterwards" "" "$(git -C "$r" stash list)"
done
g "$TEAM" reset -q --hard "$was_main"; g "$TEAM" push -qf "$(git -C "$O/team" remote get-url origin)" main

# The kept answer goes with a change in it.
HIDDEN="changed on this computer, where no container sees it"
known_twin() { team_twin; lib 'copies_remember 1'; before="$(calls run)"; }
known_twin; pick; is "twin_kept: the answer holds" "1| $before" "$OUT $(calls run)"
known_twin; echo more >> "$TWIN/sandbox.sh"; changed "twin: a change in it" "2|1"
known_twin; echo x > "$TWIN/sandbox.local.env"; changed "twin: an ignored file in it" "1|"
known_twin; echo x > "$TWIN/x"; rm "${TWIN:?}/x"; changed "twin: a file made and removed again" "1|"

# Docker Desktop on a Mac gives a folder that it mounts something over a new change time, at the start of the
# container and at its end: in a look that is the copy's .ai-containers, in a session what its launch puts
# on record, folders in .git too.
desktop() { team_twin; mkdir -p "$P/1/team/.git/hooks" "$P/1/team/.git/modules"; sleep 0.02; : > "$FAKE/desktop"; }
on_record() { lib 'copies_record_over 1 team "$@"' "$@"; }                                         # <place>…
mounted_over() { local f; for f in .ai-containers .git .git/hooks .git/modules; do own "$P/1/team/$f"; chmod u-w "$P/1/team/$f"; chmod u+w "$P/1/team/$f"; done; }
later_than() { find "$2" -maxdepth 0 "$1" "$P/.sets/1/judged" | wc -l | tr -d ' '; }        # -cnewer|-newer <folder>
desktop; free_or "desktop: a set that nothing is unfinished in is free, though the look touches a folder in it" "0|"
desktop; lib 'copies_remember 1'; before="$(calls run)"
is "desktop: the premise: the folder has a later change time than the answer, and no later date" "1 0" "$(later_than -cnewer "$P/1/team/.ai-containers") $(later_than -newer "$P/1/team/.ai-containers")"
pick; is "desktop: the answer holds" "1| $before" "$OUT $(calls run)"
desktop; lib 'copies_remember 1'; before="$(calls run)"; mounted_over
is "desktop: the premise: each of these folders has a later change time, and .git no later date" "1 1 1 1 0" "$(for f in .ai-containers .git .git/hooks .git/modules; do later_than -cnewer "$P/1/team/$f"; done | tr '\n' ' ')$(later_than -newer "$P/1/team/.git")"
pick; is "desktop: elsewhere, where no launch puts any on record, .git goes by its change time, as all else" "1| $(( before + 1 ))" "$OUT $(calls run)"
desktop; on_record .git .git/hooks .git/modules; lib 'copies_remember 1'; before="$(calls run)"; mounted_over
pick; is "desktop: and where a session ends later than docker says" "1| $before" "$OUT $(calls run)"
# (_copies_names is of another set then, where more than one was listed.)
desktop; lib 'copies_hold 1; rc=0; copies_describe 1 >/dev/null || rc=$?; _copies_names=(another); copies_unchanged 1 "$rc" || rc=$?; echo "$rc"'
is "desktop: a set that was listed counts as unchanged, so gc and rm remove it" "0|" "$OUT|$(grep ERROR "$TMP/err")"
# But a name that somebody makes or takes away in such a folder counts, and so does what is moved there,
# whatever date the folder has then.
for f in .ai-containers .git .git/hooks .git/modules; do
  desktop; on_record .git .git/hooks .git/modules; lib 'copies_remember 1'; before="$(calls run)"; echo x > "$P/1/team/$f/x"; rm "${P:?}/1/team/$f/x"; changed "desktop: a file made and removed again in $f" "1|"
done
# What is on record: what earlier sessions had as well, as far as it is still there, and no link.
over() { LC_ALL=C sort "$P/.sets/1/over.team" 2>/dev/null | tr '\n' ' '; }
known_by_list() { lib '_copies_list 1; _copies_mounted_over 1 "$COPIES_PROJECT/.sets/1/made.team"; printf "%s\n" "${_copies_over[@]}"'; sed -n "s,^$P/1/team/,,p" <<< "$OUT" | LC_ALL=C sort | tr '\n' ' '; }
desktop; is "over: nothing is on record at first, and .ai-containers counts all the same" " .ai-containers " "$(over) $(known_by_list)"
mkdir -p "$P/1/team/lib/one" "$P/1/team/lib/@" "$P/1/team/two"$'\n'"lines"; on_record lib .git "two"$'\n'"lines" lib/@ .git/config; on_record lib/one .git none
is "over: folders alone, of each session, and none with a newline in its name" "0|.git lib lib/@ lib/one " "$RC|$(over)"
is "over: all of them count" ".ai-containers .git lib lib/@ lib/one " "$(known_by_list)"
rm -rf "${P:?}/1/team/lib/one"; ln -s "$TMP/outside" "$P/1/team/lib/one"; is "over: but no link" ".ai-containers .git lib lib/@ " "$(known_by_list)"
on_record lib; is "over: nor is it on record any more" ".git lib lib/@ " "$(over)"
lib '_copies_forget 1 team'; not_there "over: it goes with the copy" "$P/.sets/1/over.team"
desktop; mkdir "$TMP/moved.d"; echo x > "$TMP/moved.d/f"; sleep 0.02; lib 'copies_remember 1'; before="$(calls run)"; at="$P/1/team/.ai-containers"
touch -r "$at" "$TMP/date"; mv "$TMP/moved.d" "$at/d"; touch -r "$TMP/date" "$at"
is "desktop: the premise: a folder that is moved there has a later change time, on this disk too" "1 0" "$(later_than -cnewer "$at/d") $(later_than -newer "$at")"
work_known; is "desktop: a folder that is moved there, and nobody can tell by its date" "1|team: .ai-containers/d/f $HIDDEN" "$RC|$OUT"
# What git ignores is listed before a set goes. In a copy that has no twin that folder is the copy's own.
team; at="$P/1/team/.ai-containers"; echo '*.env' >> "$P/1/team/.git/info/exclude"; mkdir "$TMP/moved.d"; echo x > "$TMP/moved.d/x.env"
for f in .ai-containers/sandbox.local.env lib/one/x.env; do mkdir -p "$P/1/team/${f%/*}" "$O/team/${f%/*}"; echo x > "$P/1/team/$f"; echo x > "$O/team/$f"; done
sleep 0.02; moment > "$P/.sets/1/made.team"; sleep 0.02
for f in "$at" "$P/1/team/lib" "$P/1/team/lib/one"; do chmod u-w "$f"; chmod u+w "$f"; done
describe; [[ "$OUT" == *"    lib/one/x.env"* ]] && pass "desktop: the premise: what came along with the copy is taken for new" || fail "desktop: the premise: what came along with the copy is taken for new: $RC|$OUT"
on_record lib lib/one; describe; is "desktop: but not in what is on record, as on the way to a submodule" "0|" "$RC|$OUT"
# (The original has files of these names, or they would be named for not being there.)
for f in lib/one/d top; do mkdir "$O/team/$f"; echo x > "$O/team/$f/x.env"; done
mv "$TMP/moved.d" "$P/1/team/lib/one/d"; mkdir "$TMP/moved.d"; echo x > "$TMP/moved.d/x.env"; sleep 0.02; describe
[[ "$OUT" == *"    lib/one/d/x.env"* ]] && pass "desktop: what was moved there is named" || fail "desktop: what was moved there is named: $RC|$OUT"
moment > "$P/.sets/1/made.team"; sleep 0.02; mv "$TMP/moved.d" "$P/1/team/top"; describe; is "desktop: and what was moved to the top, alone" "    top/x.env" "$(sed 1,2d <<< "$OUT")"
moment > "$P/.sets/1/made.team"; sleep 0.02; echo x > "$at/sandbox.local.env.2"; rm "${at:?}/sandbox.local.env.2"; describe; [[ "$OUT" == *"    .ai-containers/sandbox.local.env"* ]] && pass "desktop: what lies where somebody has made or removed something" || fail "desktop: what lies where somebody has made or removed something: $RC|$OUT"; rm -r "${O:?}/team/.ai-containers/sandbox.local.env" "${O:?}/team/lib" "${O:?}/team/top"

# docker run also returns while its container goes on, after Ctrl-P Ctrl-Q or where the client was ended. What that
# does later may not go by an answer from before.
team_twin; echo "bookstore/1||somebody" > "$FAKE/containers"; lib 'copies_remember 1'; is "goes_on: no answer is kept of a set that a container still has" "1 no" "$RC $([[ -e "$P/.sets/1/judged" ]] && echo yes || echo no)"
: > "$FAKE/containers"; lib 'copies_remember 1'; is "goes_on: and once it has ended there is one" "0 yes" "$RC $([[ -e "$P/.sets/1/judged" ]] && echo yes || echo no)"
echo "bookstore/1||somebody" > "$FAKE/containers"; lib 'copies_remember 1'; not_there "goes_on: nor one that was there" "$P/.sets/1/judged"
# Where docker does not say, the look would wait for it once more, and find nothing either.
: > "$FAKE/containers"; lib 'copies_remember 1'; before="$(calls run)"; : > "$FAKE/silent"
lib 'copies_after_session 1'; is "goes_on: docker does not say: no answer is kept, and no look is begun" "$before no" "$(calls run) $([[ -e "$P/.sets/1/judged" ]] && echo yes || echo no)"
is "goes_on: but it is said, with the reason" 1 "$(grep -c '^COPIES: set 1 could not be checked (.*not checked: ' "$TMP/err")"
rm "$FAKE/silent"
: > "$FAKE/containers"

# Before a set goes, what git ignores there is listed; not what came along, nor all of the twin for being new.
team_twin; echo x > "$TWIN/sandbox.local.env"; describe
is "twin_described: an ignored file" "0|team, on main:
  ignored files that are new or changed since the copy was made, or not in the original:
    .ai-containers/sandbox.local.env (not in the original)" "$RC|$OUT"
team; echo x > "$P/1/team/.ai-containers/sandbox.local.env"; echo x > "$O/team/.ai-containers/sandbox.local.env"; sleep 0.02; moment > "$P/.sets/1/made.team"; sleep 0.02; twin; sleep 0.02; describe
is "twin_described: one that came along with the copy is not new" "0|" "$RC|$OUT"; rm "${O:?}/team/.ai-containers/sandbox.local.env"
# Copied to another disk with a tool that keeps no dates, `made` can come last: then its date says nothing.
team; for at in "$P/1/team" "$O/team"; do echo x > "$at/.ai-containers/sandbox.local.env"; done; sleep 0.02; moment > "$P/.sets/1/made.team"; sleep 0.02; twin; sleep 0.02
echo changed > "$TWIN/sandbox.local.env"; made="$P/.sets/1/launcher/team/made"; sleep 0.02; cp "$made" "$TMP/made"; rm "${made:?}"; cp "$TMP/made" "$made"; sleep 0.02; describe
[[ "$OUT" == *"    .ai-containers/sandbox.local.env"* ]] && pass "twin_described: a changed one, whatever date the record of the twin got" || fail "twin_described: a changed one, whatever date the record of the twin got: $RC|$OUT"; rm "${O:?}/team/.ai-containers/sandbox.local.env"
team bookstore; echo /.ai-containers/ >> "$P/1/bookstore/.git/info/exclude"; twin bookstore; sleep 0.02; describe; is "twin_described: an empty one that is ignored as a whole" "0|" "$RC|$OUT"
mkdir "$TWIN/d"; echo x > "$TWIN/d/x"; describe
is "twin_described: and with something in it" "    .ai-containers/: 3 new or changed" "$(tail -n 1 <<< "$OUT")"
team_twin; echo x > "$TWIN/late"; lib 'copies_hold 1; copies_describe 1 || true; echo y > "$1/late"; copies_unchanged 1' "$TWIN"; is "twin_described: what changes there after the question stops the removal" 1 "$RC"

# The user's own changes in the copy's own folder, which the twin hides from the judge.
team_twin; echo mine > "$P/1/team/.ai-containers/sandbox.conf"
work_known; is "twin_hides: a change that somebody made on this computer holds the set" "1|team: .ai-containers/sandbox.conf $HIDDEN" "$RC|$OUT"
describe; is "twin_hides: and is listed before it goes" "1|  .ai-containers/sandbox.conf $HIDDEN" "$RC|$(sed -n 2p <<< "$OUT")"
# cp -p, and a sync of the project, bring the date of the file that they copy.
team_twin; echo mine > "$TMP/theirs.conf"; touch -t 202001010000 "$TMP/theirs.conf"; cp -p "$TMP/theirs.conf" "$P/1/team/.ai-containers/sandbox.conf"
work_known; is "twin_hides: whatever date the file has" "1|team: .ai-containers/sandbox.conf $HIDDEN" "$RC|$OUT"
team_twin; echo x > "$P/1/team/.ai-containers/x\"; go on: now"; mkfifo "$P/1/team/.ai-containers/pipe"; work_known; [[ "$RC|$OUT" == "1|team: .ai-containers/"*" and more $HIDDEN" && "$OUT" != *'"'* ]] && pass "twin_hides: a new file, whatever its name says, and a pipe that nobody waits for" || fail "twin_hides: a new file, whatever its name says, and a pipe that nobody waits for: $RC|$OUT"
team_twin; mkdir "$TMP/moved.d"; echo x > "$TMP/moved.d/f"; sleep 0.02; mv "$TMP/moved.d" "$P/1/team/.ai-containers/d"; work_known; is "twin_hides: a folder that was moved there" "1|team: .ai-containers/d/f $HIDDEN" "$RC|$OUT"
team_twin; synced; cp "$TWIN/sandbox.conf" "$P/1/team/.ai-containers/sandbox.conf"; : > "$P/1/team/.ai-containers/.DS_Store"; rm "${P:?}/1/team/.ai-containers/tools.d/"$'two\nlines'; rm "${P:?}/1/team/.ai-containers/link"; ln -s "$TMP/outside/file" "$P/1/team/.ai-containers/link"
free_or "twin_hides: what the twin has as well holds nothing, nor what macOS writes, nor a file that is gone" "0|"
# Dates say little: what counts is whether a file is another one than when the twin was made.
moved_disk() { cp -Rp "$P" "$TMP/other-disk"; rm -rf "${P:?}"; mv "$TMP/other-disk" "$P"; }
for how in 'Finder looked into a folder' 'other rights' 'an attribute, or a second name for a while' 'the copies on another disk' 'written anew, as it was'; do
  team_twin; synced; at="$P/1/team/.ai-containers"
  is "twin_same ($how): the premise: the twin has another one" "synced conf" "$(cat "$TWIN/sandbox.conf") $(cat "$at/sandbox.conf")"
  case "$how" in
    Finder*) : > "$at/tools.d/.DS_Store"; : > "$at/.DS_Store" ;;
    *rights) chmod 600 "$at/sandbox.conf" ;;
    *attribute*) ln "$at/sandbox.conf" "$TMP/for-a-while"; rm "${TMP:?}/for-a-while" ;;
    *disk) moved_disk ;;
    *) printf 'conf\n' > "$at/sandbox.conf"; rm "${at:?}/link"; ln -s "$TMP/outside/file" "$at/link" ;;
  esac
  free_or "twin_same ($how): nobody changed anything" "0|"
  echo mine > "$at/tools.d/-n"; work_known; is "twin_same ($how): and what somebody does change is still seen" "1|team: .ai-containers/tools.d/-n $HIDDEN" "$RC|$OUT"
done
team_twin; synced; rm "${P:?}/1/team/.ai-containers/link"; ln -s elsewhere "$P/1/team/.ai-containers/link"; work_known; is "twin_same: a link that leads elsewhere is a change" "1|team: .ai-containers/link $HIDDEN" "$RC|$OUT"
team; rm "${P:?}/1/team/.ai-containers/link"; command ln -s $'elsewhere\n' "$P/1/team/.ai-containers/link"; twin; work_known; is "twin_same: one that ends in a newline, as it was" "1|team: 1 file changed" "$RC|$OUT"
command ln -sfn elsewhere "$P/1/team/.ai-containers/link"; work_known; is "twin_same: and without that it is a change" "1|team: .ai-containers/link $HIDDEN, 1 file changed" "$RC|$OUT"
team_twin; synced; echo x >> "$P/1/team/.ai-containers/sandbox.conf"; rm "${P:?}/.sets/1/launcher/team/sums"; work_known; [[ "$RC|$OUT" == "1|team: .ai-containers/"*" and more $HIDDEN" ]] && pass "twin_same: without the record of what they were, whatever is not the same is told" || fail "twin_same: without the record of what they were, whatever is not the same is told: $RC|$OUT"
# An edit while the twin is made: in the copy's own folder, right after that was copied.
mkdir "$TMP/meanwhile"; printf '#!/usr/bin/env bash\n%q "$@" || exit\n[[ "$*" != *.ai-containers* ]] || { echo "an hour of work" > "$EDITED"; sleep 0.05; }\n' "$(type -P cp)" > "$TMP/meanwhile/cp"; chmod +x "$TMP/meanwhile/cp"
team; export EDITED="$P/1/team/.ai-containers/sandbox.conf"; PATH="$TMP/meanwhile:$PATH" twin; unset EDITED; sleep 0.02
is "twin_meanwhile: the premise: the twin has the file from before" "0|$TWIN|conf" "$OUT|$(cat "$TWIN/sandbox.conf")"
work_known; is "twin_meanwhile: an edit made while the twin was made holds the set" "1|team: .ai-containers/sandbox.conf $HIDDEN" "$RC|$OUT"
# A git, or somebody, has removed that folder: docker mounts at none, and the copy is read-only in a look.
team_twin; rm -rf "${P:?}/1/team/.ai-containers"; free_or "twin_gone_below: the folder is made again for the look" "0|"
is "twin_gone_below: empty" "yes " "$([[ -d "$P/1/team/.ai-containers" ]] && echo yes) $(ls -A "$P/1/team/.ai-containers")"

# git on the host never reads the twin; what it reads is the copy's own folder, as before.
as_made() { mkdir -p "$P/.sets/1/as-made/team" "$P/.sets/1/container"; cp -Rp "$TMP/for/team" "$P/.sets/1/container/team"; cp "$P/1/team/.git/config" "$P/.sets/1/as-made/team/config"; }
plant_in() { git init -q "$1/inner"; git config --file "$1/inner/.git/config" alias.x '!x'; ln -s "$TMP/outside/file" "$1/inner/.git/FETCH_HEAD"; }
team_twin; as_made; plant_in "$TWIN"; lib 'copies_remember 1 || true; copies_altered'
is "twin_altered: a repository in the twin is no danger to git here, and nothing is said" "0|" "$RC|$(said)"
team_twin; as_made; plant_in "$P/1/team/.ai-containers"; lib 'copies_remember 1 || true; copies_altered'
is "twin_altered: one in the copy's own folder is, and is told as anywhere else" 1 "$RC"; says "twin_altered: with its place" "$P/1/team/.ai-containers/inner"
# A walk that did not see everything never says that nothing is there.
planted() { says "twin_unseen ($1): what was planted in the copy is named" "WARNING: $P/1/team/inner/.git is of another repository" "$P/1/team/inner/.git has links, and git makes none: FETCH_HEAD"; }
session() { lib "${1:-}"'copies_hold 1; copies_after_session 1'; }
if [[ "$(id -u)" != 0 ]]; then
  for how in twin copy own; do
    team_twin; as_made; plant_in "$P/1/team"
    case "$how" in twin) shut="$TWIN/shut" ;; copy) shut="$P/1/team/shut"; plant_in "$P/1/team/.ai-containers" ;; own) shut="$P/1/team/.ai-containers/shut" ;; esac
    mkdir "$shut"; chmod 0 "$shut"; session; planted "a closed folder in the $how"
    says "twin_unseen (a closed folder in the $how): and the set could not be checked" "not checked: not all of it could be searched: find: "
    case "$how" in
      twin) silent_on "twin_unseen (a closed folder in the twin): which no git on this computer enters" "cannot be looked at" ;;
      copy) says "twin_unseen (a closed folder in the copy): one in the copy's own .ai-containers is named too" "$P/1/team/.ai-containers/inner/.git is of" "$P/1/team has folders that cannot be looked at: shut." ;;
      own) says "twin_unseen (a closed folder in the own): it is named" "$P/1/team has folders that cannot be looked at: .ai-containers/shut." ;;
    esac
    chmod 700 "$shut"
  done
fi
# The time runs out: in the walk through the copy, through its own .ai-containers, or through the twin.
UNSEEN="could not be gone through to its end"
mkdir -p "$TMP/finds"
printf '#!/usr/bin/env bash\nif [[ "$*" == *-iname* ]]; then\n  echo x >> "$FAKE/turn"\n  [[ "$(grep -c x "$FAKE/turn")" != "$SLOW" ]] || { %q . -name .git -print0; exec sleep 60; }\nfi\nexec %q "$@"\n' "$(type -P find)" "$(type -P find)" > "$TMP/finds/find"; chmod +x "$TMP/finds/find"
slowly='eval "whole_$(declare -f _copies_lists)"; _copies_lists() { whole__copies_lists "$1" "$2" "$3" 3 "${@:5}"; }; '
for how in 1 2 3; do
  team_twin; as_made; plant_in "$P/1/team"; rm -f "${FAKE:?}/turn"
  SLOW="$how" PATH="$TMP/finds:$PATH" session "$slowly"; planted "no time for walk $how"
  says "twin_unseen (no time for walk $how): and the set could not be checked" "not checked: not all of it could be searched: it took more than "
  if [[ "$how" == 3 ]]; then silent_on "twin_unseen (no time for walk 3): git on this computer does not enter the twin" "$UNSEEN"
  else says "twin_unseen (no time for walk $how): which is said, since more can be there" "WARNING: $P/1/team $UNSEEN"; fi
done
# What was known stays on record as long as it is there, without a twin as well.
for how in team team_twin; do
  "$how"; as_made; plant_in "$P/1/team"; plant_in "$P/1/team/deep/down"; session; there "twin_unseen: the premise: a list" "$P/.sets/1/gits.team"
  printf '#!/usr/bin/env bash\n[[ "$*" != *-iname* ]] || exec sleep 60\nexec %q "$@"\n' "$(type -P find)" > "$TMP/finds/find"
  rm -rf "${P:?}/1/team/deep"; PATH="$TMP/finds:$PATH" session "$slowly"; lib copies_altered
  says "twin_unseen: what an earlier look found is not forgotten ($how)" "WARNING: $P/1/team/inner/.git is of another repository" "WARNING: $P/1/team $UNSEEN"
  silent_on "twin_unseen: but for what is gone ($how)" deep/down
  lib 'copies_altered --once; copies_altered --once'; is "twin_unseen: a launch says it no second time ($how)" "" "$(grep "$UNSEEN" "$TMP/err")"
  session; silent_on "twin_unseen: and a look that saw everything ends it ($how)" "$UNSEEN"
done
team_twin; as_made; plant_in "$P/1/team"; session 'mv() { [[ "$*" != *gits.team* ]] || return 1; command mv "$@"; }; '
says "twin_unseen: where what was found cannot be noted, as on a full disk, that is said" "WARNING: $P/1/team $UNSEEN"
for how in 'no image to look in' 'no place on record'; do
  team; as_made; plant_in "$P/1/team"; if [[ "$how" == *image* ]]; then : > "$FAKE/no-image"; : > "$FAKE/build-fails"; else rm "${P:?}/.sets/1/path.team"; fi; session
  says "twin_unseen: a copy that no look could go through is no safe one either ($how)" "WARNING: $P/1/team $UNSEEN" "set 1 could not be checked (team: not checked: "
done
# The list can be longer than anybody can read in time. What was seen counts, and that there is more.
team; as_made; plant_in "$P/1/team"; plant_in "$P/1/team/deep/down"; session
{ printf './.git\0./inner/.git\0'; seq 1 400000 | sed 's#$#/HEAD#; s#^#./a-folder-with-a-name/#' | tr '\n' '\0'; } > "$TMP/long.found"
rm -rf "${P:?}/1/team/inner"; plant_in "$P/1/team"; SECONDS=0; lib '_copies_limit=1; _copies_inside 1 team "$1" ""' "$TMP/long.found"; took=$SECONDS; lib copies_altered
says "twin_unseen: a list without end: what was seen, what was known, and that there is more" "$P/1/team/inner/.git is of" "$P/1/team/deep/down/inner/.git is of" "WARNING: $P/1/team $UNSEEN"
if (( took < 8 )); then pass "twin_unseen: and nobody waits for all of it"; else fail "twin_unseen: and nobody waits for all of it: $took s"; fi
# More than 500 take what was known off the list: then nobody may think that there is no more to know.
team; as_made; plant_in "$P/1/team"; session; seq 1 600 | sed 's#$#/.git#; s#^#./many/#' | tr '\n' '\0' > "$TMP/many.found"
lib '_copies_inside 1 team "$1" ""; copies_altered' "$TMP/many.found"; says "twin_unseen: with more than 500 repositories the warning comes as well" "has more than 500 repositories in it" "WARNING: $P/1/team $UNSEEN"
# A walk that ends for another reason, with a closed folder besides.
if [[ "$(id -u)" != 0 ]]; then
  team_twin; as_made; mkdir "$P/1/team/shut"; chmod 0 "$P/1/team/shut"
  printf '#!/usr/bin/env bash\nrc=0; %q "$@" || rc=$?\n[[ "$*" != *-iname* ]] || echo "find: fts_read: File name too long" >&2\nexit "$rc"\n' "$(type -P find)" > "$TMP/finds/find"
  PATH="$TMP/finds:$PATH" session; chmod 700 "$P/1/team/shut"
  says "twin_unseen: a closed folder does not hide that a walk ended for another reason" "$P/1/team has folders that cannot be looked at: shut." "WARNING: $P/1/team $UNSEEN"
fi

# What an agent committed there runs on this computer once somebody checks it out, or merges and pulls it.
team_twin; g "$P/1/team" checkout -qb feat/x; theirs merge -q --ff-only refs/remotes/origin/main; echo x >> "$TWIN/sandbox.sh"; echo x > "$TWIN/x;$(printf '\033')y"; theirs add -A; theirs commit -qm mine
lib 'copies_after_session 1'; is "twin_merged: it is said when the session ends" "NOTE: feat/x in team changes .ai-containers (sandbox.sh, x??y), which runs on your computer as soon as you check it out, or merge and pull it: look at it first" "$(grep NOTE "$TMP/err")"
pick; silent_on "twin_merged: and not by a launch that passes over the set" NOTE
team_twin; lib 'copies_after_session 1'; silent_on "twin_merged: nothing where no branch changes it" NOTE
bidi_b=$'b\xe2\x80\xae'; team_twin; g "$P/1/team" checkout -qb "$bidi_b"; echo x >> "$TWIN/sandbox.sh"; theirs commit -qam mine; for i in 1 2 3 4; do g "$P/1/team" branch "c$i"; done
lib 'copies_after_session 1'; is "twin_merged: names as any other from a container, three branches, and how many more" "NOTE: b? in team|NOTE: c1 in team|NOTE: c2 in team|NOTE: and 2 more branches change it: look at these as well" "$(grep NOTE "$TMP/err" | sed 's/ changes.*//' | paste -sd '|' -)"
# A disk that takes X and x for one writes these into the folder .ai-containers; and there can be one further down.
team_twin; blob="$(echo x | git -C "$P/1/team" hash-object -w --stdin)"; g "$P/1/team" checkout -qb feat/y
for at in .AI-Containers/runme.sh $'.ai-container\xc5\xbf/x' sub/.ai-containers/y .ai-containers.d/no ai-containers/no; do g "$P/1/team" update-index --add --cacheinfo "100755,$blob,$at"; done; g "$P/1/team" commit -qm letters
lib 'copies_after_session 1'; is "twin_merged: in whatever letters, and wherever it lies" "NOTE: feat/y in team changes .ai-containers (.AI-Containers/runme.sh, .ai-container?/x, sub/.ai-containers/y)" "$(grep NOTE "$TMP/err" | sed 's/, which runs.*//')"

# A launcher from before there were twins takes no set that has one, nor removes it with nothing said: it
# knows of no such file in a set's folder.
team; twin; NEWER="$P/1/@needs-a-newer-ai-containers"; there "twin_newer: there is a file that stops an older launcher" "$NEWER"
is "twin_newer: which says what it is" 1 "$(grep -c 'an older version' "$NEWER" 2>/dev/null)"
free_or "twin_newer: to this one the set is free" "0|"; describe; is "twin_newer: and has nothing unfinished in it" "0|" "$RC|$OUT"
rm -f "${NEWER:?}"; twin; there "twin_newer: the next launch puts it back" "$NEWER"
lib 'copies_hold 1; copies_undo 1 team'; not_there "twin_newer: it goes with the last twin of the set, and the folder too" "$P/1"
team_twin; rm -rf "${P:?}/1/team"; pick; is "twin_newer: a set with nothing else in it is a new one" "1|1" "$OUT"
team; mkdir "$P/1/@needs-a-newer-ai-containers"; twin; is "twin_newer: where that cannot be written, there is no twin" "1|" "$OUT"
team; cps 'echo "cp: x: No space left on device" >&2; exit 1'; PATH="$TMP/cps:$PATH" twin; not_there "twin_newer: nor is it there without one" "$P/1/@needs-a-newer-ai-containers"

# It goes with the copy.
team_twin; lib 'copies_drop 1'; is "twin_goes: with its set" "0|[!p]*" "$RC|$(cd "$P/.sets" && echo [!p]*)"
team_twin; mkdir "$TWIN/shut"; echo x > "$TWIN/shut/x"; chmod 0 "$TWIN/shut"; [[ "$(uname)" != Darwin ]] || chflags uchg "$TWIN/sandbox.sh"
lib 'copies_drop 1'; is "twin_goes: with closed folders and locked files in it" "0|" "$RC|$(ls -d "$P/.sets/1" 2>/dev/null)"
team_twin; lib 'copies_hold 1; copies_undo 1 team'; is "twin_goes: with a copy that is no use" "0|" "$RC|$(ls -d "$P/.sets/1/launcher/team" "$P/.sets/1/launcher.team" 2>/dev/null)"
team_twin; rm "${P:?}/.sets/1/original.team"; gone_line > "$P/.sets/1/making.team"; lib 'copies_hold 1'; is "twin_goes: with half a copy" "" "$(ls -d "$P/.sets/1/launcher/team" "$P/.sets/1/launcher.team" 2>/dev/null)"
team_twin; rm -rf "${P:?}/1/team"; lib 'copies_hold 1; copies_ensure 1 "$1" "$2" || true; echo "$COPIES_PATH"' "$O/team" "$WS/team-1"
is "twin_goes: with a copy whose folder somebody removed, for a new one" "$P/1/team|" "$OUT|$(ls -d "$P/.sets/1/launcher/team" "$P/.sets/1/launcher.team" 2>/dev/null)"
is "twin_outside: a link in it was followed nowhere" "theirs" "$(cat "$TMP/outside/file")"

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
# names: before a project moves, project.sh has to know what its folder can be called at a
# place that is not there yet; copies_project looks for no other names.
names_of() { bash -c 'set -euo pipefail; source "$ENG/copies-lib.sh"; copies_names "$1"' _ "$1" 2>"$TMP/err" | tr '\n' '|'; }
digits() { printf '%s' "$1" | cksum | tr -cd '0-9' | cut -c1-8; }
for f in "$TMP/not/there/bookstore|bookstore" "$TMP/not/_- My B\"ch 1|My_B_ch_1" "$TMP/not/+++|workspace"; do
  name="${f##*|}" f="${f%|*}/.ai-containers"
  is "names: of ${f#"$TMP"/}, the plain one first" "$name|${name}_$(digits "$f")|" "$(names_of "$f")"
done
f="$TMP/not/Bücher/.ai-containers"
is "names: letters are counted as the C locale counts them" "B__cher|B__cher_$(digits "$f")|" "$(names_of "$f")"
f="$TMP/four/Bücher & mehr/.ai-containers"; mkdir -p "$f"
world; rm -rf "${SANDBOX_COPIES_DIR:?}"
first="$(find_it "$f" --make)"; echo else > "$SANDBOX_COPIES_DIR/${first#*|}/.sets/project"
is "names: copies_project takes these two, in this order" "$(names_of "$f")" "${first#0|}|$(find_it "$f" --make | sed 's/^0|//')|"

world 1; : > "$P/.sets/project"
[[ "$(find_it "$LAUNCHER" --make)" =~ ^0\|bookstore_[0-9]+$ ]] && pass "two_projects_one_name: nor one that does not say whose it is" || fail "a folder with an empty record is taken"
says "two_projects_one_name: which is said" "$P does not say whose sets it holds"

# What launches of other projects go by, so that none shows a container these copies.
LIST="$HOME/.ai-containers/copies-dirs.conf"
world; rm -rf "${SANDBOX_COPIES_DIR:?}"; rm -f "${LIST:?}"
lib :; is "dirs_list: the folder for the copies is remembered" "$SANDBOX_COPIES_DIR" "$(cat "$LIST")"
lib :; is "dirs_list: once" 1 "$(grep -c . "$LIST")"
printf 'by hand, with no end' >> "$LIST"; rm -rf "${SANDBOX_COPIES_DIR:?}"
was="$SANDBOX_COPIES_DIR"; world; lib :
is "dirs_list: another one gets a line of its own" "$was|by hand, with no end|$SANDBOX_COPIES_DIR|" "$(tr '\n' '|' < "$LIST")"
mkdir -p "$TMP/true"; ln -s "$TMP/true" "$TMP/way"
SANDBOX_COPIES_DIR="$TMP/way/deep/down" lib :
is "dirs_list: without links on the way, also where nothing was there yet" "$TMP/true/deep/down" "$(tail -n 1 "$LIST")"
rm "${LIST:?}"; ln -s "$TMP/elsewhere-list" "$LIST"; lib 'echo went on'
is "dirs_list: a link in its place is not written through" "0|went on|" "$RC|$OUT|$(compgen -G "$TMP/elsewhere-list")"
says "dirs_list: which is said" "COPIES: $LIST cannot be read and written, so launches of other projects do not know that there are copies in $SANDBOX_COPIES_DIR"
rm "${LIST:?}"
world 1; bash -c 'set -euo pipefail; source "$ENG/copies-lib.sh"; copies_project "$1"' _ "$LAUNCHER"
is "dirs_list: also by a launch that makes nothing" "$SANDBOX_COPIES_DIR" "$(cat "$LIST" 2>&1)"
if [[ "$(id -u)" != 0 ]]; then
  chmod 0 "$LIST"; lib 'echo went on'; is "dirs_list: one that may not be read ends no launch" "0|went on" "$RC|$OUT"
  says "dirs_list: and that is said" "COPIES: $LIST cannot be read and written"; chmod 600 "$LIST"
fi
rm "${LIST:?}"

unset SANDBOX_COPIES_DIR
folder() { bash -c 'set -euo pipefail; source "$ENG/copies-lib.sh"; copies_dir' 2>"$TMP/err"; }
is "copies_dir: the default" "$HOME/ai-containers-copies" "$(folder)"
is "copies_dir: as sandbox.local.env has it" "$HOME/x" "$(SANDBOX_COPIES_DIR=\~/x/ folder)"
is "copies_dir: a relative one is refused" "1|" "$(rc=0; out="$(SANDBOX_COPIES_DIR=x folder)" || rc=$?; echo "$rc|$out")"
says "copies_dir: and why" "ERROR: SANDBOX_COPIES_DIR" "absolute path"
mkdir "$TMP/real"; ln -s "$TMP/real" "$TMP/link"
SANDBOX_COPIES_DIR="$TMP/link" lib 'echo made'; is "copies_dir_is_a_link: refused" "2|" "$RC|$OUT"
says "copies_dir_is_a_link: and why" "is a link" "$TMP/real"
says "copies_dir_is_a_link: nor is it taken for the user's" "If you made it, name what it leads to: SANDBOX_COPIES_DIR=$TMP/real. If not, remove the link"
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
is "copies_dir_in_an_original: a copy is no original" 1 "$RC"; says "copies_dir_in_an_original: it says so" "is a copy itself" "Launch from the repository it was made from"
silent_on "copies_dir_in_an_original: to share a copy is no way out" "--no-copies"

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
lib 'copies_drop 1; copies_sets; echo "${COPIES_SETS[*]}"'; is "drop: the set is gone" "0|2" "$RC|$OUT"
is "drop: with its folder and its records" "2|2" "$(ls "$P")|$(cd "$P/.sets" && echo [0-9]*)"
world 1; mkdir -p "$P/.sets/1/container/specs/hooks/deep"; chmod 500 "$P/.sets/1/container/specs/hooks"
lib 'copies_drop 1'; is "drop: what the container got for settings and hooks goes, too" "0|project" "$RC|$(ls "$P/.sets")"
world 1; mkdir -p "$P/.sets/1/container/specs"
lib '_copies_rm() { [[ "$1" != */container ]] && rm -rf -- "${1:?}"; }; copies_drop 1'
is "drop: where that cannot be removed" 2 "$RC"; says "drop: it is named" "set 1 cannot be removed whole; what is left: $P/.sets/1/container"
# With Docker Desktop on a Mac a folder that a container had something mounted over cannot be removed for some
# tenths of a second after that. An rm that is refused <n> times for what lies at <path>:
mkdir "$TMP/refusing"; printf '#!/usr/bin/env bash\nif [[ "${!#}" == $REFUSED ]]; then echo x >> "$TMP/refusing/asked"; (( $(wc -l < "$TMP/refusing/asked") > TIMES )) || { echo "rm: Permission denied" >&2; exit 1; }; fi\nexec %q "$@"\n' "$(type -P rm)" > "$TMP/refusing/rm"; chmod +x "$TMP/refusing/rm"
refused() { rm -f "${TMP:?}/refusing/asked"; REFUSED="$1" TIMES="$2" PATH="$TMP/refusing:$PATH" lib "$3"; asked="$(wc -l < "$TMP/refusing/asked" | tr -d ' ')"; }    # <path, a pattern> <n> <code>
world 1; refused "$P/1" 4 'OSTYPE=darwin; copies_drop 1'; is "drop: on a Mac an rm that is refused some times is tried again" "0 5" "$RC $asked"; not_there "drop: and the set is gone" "$P/1"
world 1; from=$SECONDS; refused "$P/1" 1000 'OSTYPE=darwin; copies_drop 1'; is "drop: but not without end" "2 yes" "$RC $( (( SECONDS - from < 60 )) && echo yes)"; says "drop: and it is said as ever" "set 1 cannot be removed whole; what is left: $P/1"
world 1; refused "$P/1" 1000 'OSTYPE=linux-gnu; copies_drop 1'; is "drop: elsewhere nobody waits" "2 2" "$RC $asked"
world 1; refused "$P/1" 0 'OSTYPE=darwin; sleep() { echo slept; command sleep "$@"; }; copies_drop 1'; is "drop: nor on a Mac, where it goes at once" "0||1" "$RC|$OUT|$asked"
# A look has something mounted over a folder in its own lists.
team_twin; refused "$P/.sets/.asked.*.lists" 3 'OSTYPE=darwin; copies_judge 1 >/dev/null'; is "judge: its lists are gone, though rm is refused some times" "0 4 " "$RC $asked $(compgen -G "$P/.sets/.asked.*")"; silent_on "judge: of which nobody is told" "Permission denied"
world 2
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
  lib 'copies_repos 1; for (( i = 0; i < ${#COPIES_REPOS[@]}; i += 2 )); do echo "${COPIES_REPOS[i]}"; done'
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
lib 'copies_repos 1; echo "${COPIES_REPOS[*]}"'; is "drop: stopped in the middle of a copy, that one is finished no more" "" "$OUT"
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
LC_ALL=C lib 'copies_sets; echo "${COPIES_SETS[*]}"'; is "odd_names: the project is found in another locale" 1 "$OUT"
two="$TMP/orig/two"$'\n'"lines"
original "$two"
lib 'copies_pick new; copies_ensure "$COPIES_SET" "$1" "$2"; echo "${COPIES_PATH##*/}"; copies_repos "$COPIES_SET"; for r in "${COPIES_REPOS[@]}"; do printf "%s|" "$r"; done' "$two" "$WS/lines"
[[ "$OUT" =~ ^(two_lines_[0-9]+)$'\n'(two_lines_[0-9]+)\|(.*)\|$ && "${BASH_REMATCH[1]}" == "${BASH_REMATCH[2]}" && "${BASH_REMATCH[3]}" == "$two" ]] \
  && pass "odd_names: a name with a newline is replaced, the original's path is not" || fail "odd_names: a newline: $OUT ($(said))"
LAUNCHER="$was"

if [[ -e "$FAKE/bad" ]]; then fail "docker was only asked for what the fake allows: $(sort -u "$FAKE/bad")"
else pass "every docker run was read-only, without network, as the user, with a time limit"; fi

[[ ! -e "$TMP/refused" ]] || { printf 'SCAFFOLD-FAILED: %s\n' "$(cat "$TMP/refused")"; exit 1; }
printf '\n%d failure(s)\n' "$fails"
exit "$(( fails > 0 ))"
