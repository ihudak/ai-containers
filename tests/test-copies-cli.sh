#!/usr/bin/env bash
# tests/test-copies-cli.sh — copies.sh (list, rm, gc) with real repositories and a fake
# docker.
#
# copies.sh lies in a project's .ai-containers, as in real life, beside the library, and
# copy-judge.sh looks at real copies. The fake docker runs it on this machine, with each
# copy laid out at the path it has in the container, under $WS; whether the library asks
# docker rightly is for tests/test-copies-lib.sh. The records of the sets are written here
# by hand: their layout is a contract, which copies-lib.sh's header describes.
set -uo pipefail
unset SANDBOX_COPIES SANDBOX_COPIES_DIR SANDBOX_COPIES_IGNORED SANDBOX_COPIES_MINUTES SANDBOX_UID SANDBOX_GID SANDBOX_CONF \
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

[[ -f "$ENGINE_DIR/copies.sh" ]] || scaffold "no copies.sh under $ENGINE_DIR"
command -v git >/dev/null 2>&1 || scaffold "no git"
command -v script >/dev/null 2>&1 || scaffold "no script(1), so no question can be answered"
bash -n "$ENGINE_DIR/copies.sh" && pass "copies.sh bash -n" || fail "copies.sh bash -n"

TMP="$(mktemp -d "${TMPDIR:-/tmp}/copies-cli-test.XXXXXX")" || scaffold "mktemp -d"
TMP="$(p_realdir "$TMP")"
[[ -n "$TMP" ]] || scaffold "the temporary folder has no path"
TMP_OWNER="$BASHPID"
# stop <process>: ends one that this shell started and that still runs, and no other: a
# number that was kept can be anybody's by now.
stop() { [[ $'\n'"$(jobs -pr)"$'\n' != *$'\n'"$1"$'\n'* ]] || kill -KILL "$1"; }
clean_up() {
  local p
  for p in $(jobs -pr); do stop "$p"; done
  # A case locks files on a Mac, and one of those nobody can remove.
  [[ "$OSTYPE" != darwin* ]] || /usr/bin/chflags -R nouchg "${TMP:?}" 2>/dev/null
  command chmod -R u+rwX "${TMP:?}"; command rm -rf "${TMP:?}"
} 2>/dev/null
trap '[[ "$BASHPID" == "$TMP_OWNER" ]] && clean_up' EXIT

# Nothing outside this test's folder: git, and what writes or removes, is only to be had
# through own(), and all of it runs in a folder where an empty path leads to nothing.
own() {  # <path>…
  local p
  for p in "$@"; do
    [[ "$p" == "$TMP"/?* && "$p/" != */../* ]] || scaffold "a path that is not this test's own: [$p]"
  done
}
only_own() {  # <command> <argument>…: each argument with a slash is a path, and none is empty
  local a
  for a in "${@:2}"; do [[ -n "$a" && "$a" != */* ]] || own "$a"; done
  command "$@"
}
rm() { only_own rm "$@"; }
mv() { only_own mv "$@"; }
cp() { only_own cp "$@"; }
ln() { only_own ln "$@"; }
mkdir() { only_own mkdir "$@"; }
touch() { only_own touch "$@"; }
chmod() { only_own chmod "$@"; }

export TMP FAKE="$TMP/fake" WS="$TMP/ws" HOME="$TMP/home" TMPDIR="$TMP/tmp"
mkdir -p "$FAKE" "$WS" "$HOME" "$TMPDIR" "$TMP/bin" "$TMP/orig" "$TMP/remote" "$TMP/c" "$TMP/here"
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
cd "$TMP/here" || scaffold "cd"
export GIT_CEILING_DIRECTORIES="$TMP"
git config --file "$TMP/gitconfig" protocol.file.allow always
git config --file "$TMP/gitconfig" init.defaultBranch main
# After a commit git tidies up in the background, and a .git that changes then looks like somebody's work.
git config --file "$TMP/gitconfig" maintenance.auto false
git config --file "$TMP/gitconfig" gc.auto 0

# ── The fake docker ──────────────────────────────────────────────────────────
# $FAKE/log         each call, one line
# $FAKE/containers  what `docker ps` finds: <label>|<owner>|<name>
# and switches: silent, ps-hangs, dies (the container of a look), during (run while a set
# is looked at)
# Of `docker run` it takes the mounts, up to the --entrypoint, `timeout`, and then runs what
# comes from `bash` on.
cat > "$TMP/bin/docker" <<'FAKE_DOCKER'
#!/usr/bin/env bash
set -uo pipefail
{ printf '%q ' "$@"; echo; } >> "$FAKE/log"
if [[ -e "$FAKE/silent" ]]; then printf 'Cannot connect to the Docker daemon\n' >&2; exit 1; fi
case "$1" in
  info) if [[ "$*" == *'{{.ID}}'* ]]; then echo this-docker; else printf '[]\n'; fi ;;
  ps) [[ ! -e "$FAKE/ps-hangs" ]] || exec sleep 60
      # What is left of an interrupted look is asked for by another label: there is nothing.
      [[ "$*" == *label=ai-containers.judge* ]] || cat "$FAKE/containers" ;;
  image|rm|volume) ;;      # there is no volume with a copy
  run)
    shift
    placed=() judge="" lists=""
    while [[ "$1" != timeout && $# -gt 0 ]]; do
      from="" to=""
      case "$1" in
        -e) export "${2?}"; shift ;;
        -v) IFS=: read -r from to _ <<< "$2"; shift ;;
        --mount) [[ "$2" =~ ^type=bind,\"source=(.*)\",\"destination=(.*)\",readonly$ ]] || exit 125
                 from="${BASH_REMATCH[1]}" to="${BASH_REMATCH[2]}"; shift ;;
      esac
      shift
      case "$to" in
        /copy-judge.sh) [[ "$from" == */.sets/.asked.*.lists/judge/copy-judge.sh ]] || { echo "copy-judge.sh by a path that somebody could put another one at: $from" >&2; exit 125; }; judge="$from" ;;
        /walked) lists="$from" ;;
        /walked/*.own) cp -Rp "$from/." "$lists/${to#/walked/}/" || exit 1 ;;
        "$WS"/*) placed+=("$from"$'\t'"$to") ;;
      esac
    done
    [[ ! -e "$FAKE/dies" ]] || { echo 'OCI runtime create failed' >&2; exit 126; }
    until mkdir "$FAKE/vm" 2>/dev/null; do sleep 0.02; done
    owner="$BASHPID"
    trap '[[ "$BASHPID" == "$owner" ]] && { ! command -v chflags >/dev/null || chflags -R nouchg "${WS:?}"; chmod -R u+rwX "${WS:?}"; rm -rf "${WS:?}"/* "${FAKE:?}/vm"; }' EXIT
    for p in "${placed[@]}"; do mkdir -p "$(dirname "${p#*$'\t'}")"; [[ "${p#*$'\t'}" != "$WS"/*/* ]] || rm -rf "${p#*$'\t'}"; cp -Rp "${p%%$'\t'*}" "${p#*$'\t'}" || exit 1; done
    while [[ "$1" != bash ]]; do shift; done
    mkdir "$FAKE/vm/tmp"; TMPDIR="$FAKE/vm/tmp"; unset HOME
    cp "$judge" "$FAKE/vm/judge.sh"; judge="$FAKE/vm/judge.sh"   # a path without a space
    [[ ! -e "$FAKE/during" ]] || bash "$FAKE/during"
    # A mount shows the same files; here they are copied, and so all changed just now. What is
    # later than a moment is in the lists, so nobody asks the copies for that.
    args=("${@//\/copy-judge.sh/$judge}"); args=("${args[@]/#\/walked\//$lists/}")
    "${args[@]}" ;;
  *) echo "a command nobody knows: $*" >&2; exit 125 ;;
esac
FAKE_DOCKER
chmod +x "$TMP/bin/docker"
export PATH="$TMP/bin:$PATH"

# ── The originals, and one set to copy from ──────────────────────────────────

g() {  # <repository> <git arguments>: a step that fails ends the run
  git -C "$1" "${@:2}" >"$TMP/g.out" 2>&1 || scaffold "git ${*:2} in $1: $(tr '\n' ' ' < "$TMP/g.out")"
}
commit_in() {  # <repository> <file>
  own "$1"
  mkdir -p "$(dirname "$1/$2")"; printf '%s\n' "$2" > "$1/$2"
  g "$1" add -f -- "$2"; g "$1" commit -qm "add $2"
}
REMOTES=0
original() {  # <folder>: a clone of a bare remote of its own, one commit on main
  local remote seed
  REMOTES=$(( REMOTES + 1 ))
  remote="$TMP/remote/$REMOTES.git" seed="$TMP/seed.$REMOTES"
  git init -q --bare "$remote" && git init -q "$seed" || scaffold "git init"
  printf '/.claude/\n/.ai-containers/\n/cache/\n*.env\n' > "$seed/.gitignore"
  g "$seed" add .gitignore
  commit_in "$seed" a.txt
  g "$seed" push -q "$remote" main
  mkdir -p "$(dirname "$1")"
  git clone -q "$remote" "$1" 2>"$TMP/g.out" || scaffold "git clone: $(cat "$TMP/g.out")"
}
# engine_in <folder>: what a project's .ai-containers has of the engine for this.
engine_in() {
  own "$1"; mkdir -p "$1"
  command cp "$ENGINE_DIR"/{bash-floor,sandbox-common,tools-lib,copies-lib,copies-volumes,copy-judge,copy-make,copies}.sh "$ENGINE_DIR/Dockerfile.seed" "$1/" \
    && command cp -R "$ENGINE_DIR/tools.d" "$1/" || scaffold "a copy of the engine"
  # A look has 30 s, in a container on Linux. Here it runs on this machine, and a busy Mac needs
  # more, since each process takes long to start there; see tests/test-copies-lib.sh.
  sed 's/^_copies_limit=30 /_copies_limit=150 /' "$ENGINE_DIR/copies-lib.sh" > "$1/copies-lib.sh"
  grep -q '^_copies_limit=150 ' "$1/copies-lib.sh" || scaffold "the limit of a look"
}
O="$TMP/orig" LAUNCHER="$TMP/orig/bookstore/.ai-containers"
original "$O/bookstore"; original "$O/specs"
printf 'secret\n' > "$O/bookstore/local.env"
mkdir "$TMP/template" "$TMP/for"
for r in bookstore specs; do
  "$ENGINE_DIR/copy-make.sh" --for-container="$TMP/for/$r" "$O/$r" "$TMP/template/$r" 2>"$TMP/g.out" || scaffold "copy-make.sh: $(cat "$TMP/g.out")"
  # These cases push in a copy on this machine, where copy-make.sh leaves no address
  # that leads to no other one.
  git -C "$TMP/template/$r" remote set-url origin "$(git -C "$O/$r" remote get-url origin)"
done
engine_in "$LAUNCHER"
owner="$(bash -c 'source "$1/sandbox-common.sh"; ai_containers_owner_id' _ "$LAUNCHER")"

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
  rm -f "${FAKE:?}"/{silent,ps-hangs,dies,during}
  : > "$FAKE/log"; : > "$FAKE/containers"
}
# from_container <n> <repository> <git arguments>: git in a copy as the set's container has it.
from_container() {
  own "$P/$1/$2"
  copy_git "$P/$1/$2" "$TMP/for/$2" "$(git -C "$O/$2" remote get-url origin)" "$TMP/from-container" "${@:3}" >"$TMP/g.out" 2>&1 \
    || scaffold "git ${*:3} as in the container of $P/$1/$2: $(tr '\n' ' ' < "$TMP/g.out")"
}
looks() { local n; n="$(grep -c '^run ' "$FAKE/log")"; printf '%s' "${n:-0}"; }
container() { printf 'bookstore/%s|%s|%s\n' "$1" "$owner" "$2" >> "$FAKE/containers"; }   # <n> <name>
edit() { own "$P/$1"; printf 'more\n' >> "$P/$1/${2:-bookstore}/a.txt"; }                 # <n> [<repository>]
branch() {  # <n> <branch> <commits not pushed> [<repository>]
  local i r="$P/$1/${4:-bookstore}"
  g "$r" checkout -qb "$2"
  for (( i = 0; i < $3; i++ )); do commit_in "$r" "new$i.txt"; done
}
# remember <n>…: as a launch does when its container has ended.
remember() {
  # shellcheck disable=SC2016  # the shell that is started expands it
  bash -c 'set -euo pipefail; source "$1/copies-lib.sh"; copies_project "$1"
    for n in "${@:2}"; do
      # On a busy Mac a look can fail that does well a moment later.
      for try in 1 2 3; do
        ! copies_remember "$n" || continue 2
        _copies_sum || true; echo "set $n, look $try: ${_copies_line:-free, but there was no answer to keep}" >&2; sleep 2
      done
      exit 1
    done' _ "$LAUNCHER" "$@" 2>"$TMP/remember.err" || scaffold "copies_remember $*: $(tr '\n' ' ' < "$TMP/remember.err")"
}

# ── Running it ───────────────────────────────────────────────────────────────

# Started as a user does, in the folder it lies in.
# cli <argument>…: without a terminal. OUT is what it said, ERR the other stream, RC its status.
OUT="" ERR="" RC=0
cli() {
  (cd "$LAUNCHER" && p_timeout 700 bash ./copies.sh "$@") >"$TMP/out" 2>"$TMP/err" </dev/null; RC=$?
  OUT="$(cat "$TMP/out")" ERR="$(cat "$TMP/err")"
}
# tty <answer> <code> <argument>…: with a terminal. Once the question is there, <code> runs
# and then the answer is typed; both streams are in OUT. Without p_timeout, which starts it
# in the background, where macOS's script(1) leaves Ctrl-C ignored: answer() has an end.
answer() {  # <answer> <code>
  local i
  for (( i = 0; i < 6000; i++ )); do grep -q 'confirm:' "$TMP/tty" && break; [[ ! -e "$TMP/tty.over" ]] || return 0; sleep 0.05; done
  (( i < 6000 )) || return 0
  : > "$TMP/asked"
  eval "$2"
  printf '%b' "$1"
  # Held open until it is over: closed at once, the answer can get lost under load.
  for (( i = 0; i < 6000; i++ )); do [[ ! -e "$TMP/tty.over" ]] || return 0; sleep 0.05; done
}
tty() {
  local answer="$1" code="$2"; shift 2
  rm -f "${TMP:?}/tty.over" "${TMP:?}/asked"; : > "$TMP/tty"
  answer "$answer" "$code" | (
    cd "$LAUNCHER" && p_pty bash ./copies.sh "$@"; r=$?
    : > "$TMP/tty.over"; exit "$r"
  ) > "$TMP/tty" 2>&1
  RC=$?
  OUT="$(tr -d '\r' < "$TMP/tty")" ERR=""
}

is() {  # <what> <expected> <got>
  if [[ "$2" == "$3" ]]; then pass "$1"; else fail "$1: expected [$2], got [$3] (rc=$RC; stderr: $ERR)"; fi
}
says() {  # <what> <text>…: each of them, on either stream
  local t what="$1"; shift
  for t in "$@"; do [[ "$OUT"$'\n'"$ERR" == *"$t"* ]] || { fail "$what: not said: [$t]; but: $OUT / $ERR"; return; }; done
  pass "$what"
}
says_not() {  # <what> <text>…: none of them
  local t what="$1"; shift
  for t in "$@"; do [[ "$OUT"$'\n'"$ERR" != *"$t"* ]] || { fail "$what: said: [$t], in: $OUT / $ERR"; return; }; done
  pass "$what"
}
there() { if [[ -e "$2" || -L "$2" ]]; then pass "$1"; else fail "$1: $2 is not there; said: $OUT / $ERR"; fi; }
not_there() { if [[ ! -e "$2" && ! -L "$2" ]]; then pass "$1"; else fail "$1: $2 is there; said: $OUT / $ERR"; fi; }
asked() { if [[ -e "$TMP/asked" ]]; then pass "$1"; else fail "$1: there was no question: $OUT"; fi; }
nobody_has() {  # <what> <n>…: no record of a launch is left
  local n what="$1"; shift
  for n in "$@"; do [[ ! -e "$P/.sets/$n/launch" ]] || { fail "$what: set $n is still held"; return; }; done
  pass "$what"
}
no_controls() {  # <what>: neither control characters nor an override of the writing direction
  if printf '%s' "$OUT$ERR" | LC_ALL=C grep -qE $'[\x01-\x08\x0b-\x1f\x7f]|\xe2\x80\xae'; then fail "$1: $(printf '%s' "$OUT$ERR" | od -c | head -40)"
  else pass "$1"; fi
}

# ── list ─────────────────────────────────────────────────────────────────────

# The design's table, word for word, but for the folder of each set, which has a line of
# its own below it.
TABLE='SET  CONTAINER          REPOSITORY  BRANCH         STATE
1    bookstore-1-48211  specs       main           in use
                        bookstore   feat/PRD-12-4  in use
2    -                  specs       main           free
                        bookstore   main           free
3    -                  specs       main           free
                        bookstore   feat/PRD-12-3  2 commits not pushed'
world 1 2 3
container 1 bookstore-1-48211; branch 1 feat/PRD-12-4 1; branch 3 feat/PRD-12-3 2
remember 2 3; before="$(looks)" asked_before="$(grep -c '^ps ' "$FAKE/log")"
cli list
is "list: the design's table" "$TABLE" "$(grep -v "^     $P/" <<< "$OUT")"
is "list: status 0" 0 "$RC"
is "list: each set ends with its folder" "4:     $P/1
7:     $P/2
10:     $P/3" "$(grep -n "^     $P/" <<< "$OUT")"
if [[ -z "$(grep -v "^     $P/" <<< "$OUT" | awk 'length($0) > 80')" ]]; then pass "list: it fits 80 columns"; else fail "list: it does not fit 80 columns: $OUT"; fi
is "list: nobody looks into a set that is in use, nor into one whose kept answer holds" "$before" "$(looks)"
is "list: so there is nothing more to say" "" "$ERR"
nobody_has "list: it holds no set" 1 2 3
is "list: docker is asked once who has them" 1 "$(( $(grep -c '^ps ' "$FAKE/log") - asked_before ))"
is "list: and keeps no answer about the one in use" "2 3" "$(cd "$P/.sets" && for n in 1 2 3; do [[ ! -e "$n/judged" ]] || echo "$n"; done | paste -sd ' ' -)"

# What it says before it looks, in the words of a launch.
edit 2
LOOKING="$(bash -c 'source "$1/copies-lib.sh"; copies_project "$1"; copies_pick ""; copies_release' _ "$LAUNCHER" 2>&1 >/dev/null | grep '^COPIES: looking')"
[[ "$LOOKING" == *' up to 600 s for each set' ]] || scaffold "a launch does not say that it looks: $LOOKING"
# Settings that were not there when the copy was made, of any set.
world 1 2; git="$P/2/specs/.git"; rm -rf "${git:?}/hooks"; mkdir "$git/hooks"; remember 1 2
mkdir -p "$P/.sets/2"/{container,as-made}/specs; printf 'config\nhooks\n' > "$P/.sets/2/container/specs/mounts"; cp "$git/config" "$P/.sets/2/as-made/specs/config"
cli list; is "list_altered: nothing is said of a copy as it was made" "" "$ERR"
git config --file "$git/config" core.fsmonitor ./planted
cli list; says "list_altered: what is new in the settings that the host's git goes by" "WARNING: $git is not as it was made. New in it: \"core.fsmonitor\"." "./runme.sh --copy 2"
is "list_altered: and the list is there all the same" 0 "$RC"
cli list; says "list_altered: each time" "WARNING: $git is not as it was made."
# What it gives to look runs nothing: neither what the settings name nor what they include, on a
# terminal, in the copy. git starts a pager there, and a copy's settings can name one.
for key in core.pager pager.config; do git config --file "$git/config" "$key" "touch $TMP/ran-$key; cat"; done
command -v timeout >/dev/null 2>&1 || timeout() { shift; "$@"; }
git config --file "$git/config" alias.config "!touch $TMP/ran-alias"; git config --file "$git/config" include.path "$TMP/included"; printf '[a]\n\tincluded = 1\n' > "$TMP/included"
cli list; look="$(sed -n 's/.* runs nothing: //p' <<< "$ERR")"
on_a_terminal() {  # <command>: in the copy's folder
  if [[ "$_P_PTY_GNU" == 1 ]]; then (cd "$git/.." && script -qefc "bash -c $(printf '%q' "$1")" /dev/null); else (cd "$git/.." && script -q /dev/null bash -c "$1"); fi < /dev/null 2>&1
}
said="$(on_a_terminal "$look")"
[[ "$said" == *'fsmonitor = ./planted'* && "$said" != *'included = 1'* ]] && pass "list_altered: the command shows the settings, and reads no others" || fail "list_altered: the command shows the settings, and reads no others: [$look] $said"
is "list_altered: and runs nothing" "" "$(cd "$TMP" && ls -d ran-* 2>/dev/null)"
on_a_terminal "git config --file $(printf '%q' "$git/config") --list" >/dev/null || true
is "list_altered: the premise: git would" "ran-pager.config" "$(cd "$TMP" && ls -d ran-* 2>/dev/null)"
# Nor does either wait where the settings include a pipe, which git reads in the copy's folder.
mkfifo "$TMP/pipe"; git config --file "$git/config" --replace-all include.path "$TMP/pipe"
cli list; look="$(sed -n 's/.* runs nothing: //p' <<< "$ERR")"
end="$(sed -n 's/.*take out what nobody needs: //p' <<< "$ERR")"
timed() { (cd "$git/.." && timeout 20 bash -c "$1" < /dev/null) > /dev/null 2>&1; }
timed "$look"; is "list_altered: a pipe among them: to look does not wait" 0 "$?"
for key in core.fsmonitor core.pager pager.config alias.config include.path; do
  timed "${end/<key>/"$key"}"; is "list_altered: nor does taking out $key" 0 "$?"
done
cli list; is "list_altered: and with the other one it ends" "" "$(grep -v '^COPIES: looking' <<< "$ERR")"

world 1 2 3; remember 1; before="$(looks)"; cli list
is "list_looks: at those without a kept answer, once each" "$(( before + 2 ))" "$(looks)"
is "list_looks: it says so once, as a launch does" "$LOOKING" "$ERR"
nobody_has "list_looks: and holds none of them" 1 2 3

# The branch of a copy in use is read as text, and a container can have put anything there.
in_use() { printf '%s' "$(sed -n 3p <<< "$OUT" | tr -s ' ')"; }
world 1; container 1 b; h="$P/1/bookstore/.git/HEAD"
git -C "$P/1/bookstore" rev-parse HEAD > "$TMP/commit"
for how in detached invalid words link folder-link fifo gone; do
  own "$h"; rm -f "${h:?}"
  case "$how" in
    detached) cat "$TMP/commit" > "$h" ;;
    invalid) echo 'ref: refs/heads/.invalid' > "$h" ;;
    words) echo 'hello there' > "$h" ;;
    link) echo 'ref: refs/heads/from-elsewhere' > "$TMP/linked"; ln -s "$TMP/linked" "$h" ;;
    folder-link) echo 'ref: refs/heads/main' > "$h"; mv "$P/1/bookstore/.git" "$TMP/git.away"; ln -s "$TMP/git.away" "$P/1/bookstore/.git" ;;
    fifo) own "$h"; mkfifo "$h" ;;
    gone) ;;
  esac
  cli list
  case "$how" in detached) want=" bookstore - in use" ;; *) want=" bookstore ? in use" ;; esac
  is "list_in_use: HEAD is $how" "$want" "$(in_use)"
  [[ "$how" != folder-link ]] || { rm "${P:?}/1/bookstore/.git"; mv "$TMP/git.away" "$P/1/bookstore/.git"; }
done
echo 'ref: refs/heads/feat/zurück' > "$h"; cli list; is "list_in_use: any other name" " bookstore feat/zurück in use" "$(in_use)"
is "list_in_use: nobody looks" 0 "$(looks)"

world 1; branch 1 feat/x 0; g "$P/1/bookstore" push -q origin HEAD:feat/x; from_container 1 bookstore fetch -q
edit 1 specs; cli list
is "list_states: pushed, and an edit on main" "1    -          specs       main    1 file changed
                bookstore   feat/x  all pushed, branch remains" "$(sed -n '2,3p' <<< "$OUT")"
world 1; g "$P/1/bookstore" checkout -q --detach; commit_in "$P/1/bookstore" d.txt
g "$P/1/specs" checkout -q --detach; commit_in "$P/1/specs" d.txt; g "$P/1/specs" checkout -q main; cli list
is "list_states: commits on no branch" "1    -          specs       main    1 commit on no branch, left behind by a
                                    checkout (its name), not pushed
                bookstore   -       stands on no branch
                                    1 commit on no branch not pushed" "$(sed -n '2,5p' <<< "$OUT" | sed -E 's/\([0-9a-f]{12}\)/(its name)/')"
world 1; branch 1 feat/x 1; g "$P/1/bookstore" checkout -q main; g "$P/1/bookstore" checkout -q --detach
echo x > "$P/1/bookstore/n1"; echo x > "$P/1/bookstore/n2"; cli list
is "list_states: several things, each on a line of its own; and no branch" "                bookstore   -       stands on no branch
                                    1 commit of feat/x not pushed
                                    2 new files" "$(sed -n '3,5p' <<< "$OUT")"
world 1; for i in 1 2 3 4 5 6 7; do g "$P/1/specs" branch "b$i"; done; cli list
says "list_states: where there are many, how many more" "and 2 more (shown by ./copies.sh rm 1)"
says_not "list_states: which are not shown" "branch b6" "branch b7"
world 1; edit 1; g "$P/1/bookstore" stash; : > "$P/1/bookstore/.git/index.lock"
git -C "$P/1/bookstore" rev-parse HEAD > "$P/1/bookstore/.git/MERGE_HEAD"; cli list
says "list_states: a stash, a merge, a git that was stopped" "1 stash" "merge half done" "index.lock left by a git that was stopped"
world 1; : > "$FAKE/dies"; cli list
says "list_states: what could not be looked at, and why" "not checked:" "OCI runtime"
says_not "list_states: is not free" "free"
world 1; echo note > "$P/1/note.txt"; cli list
says "list_states: what no launch made" "note.txt" "not checked: it is no copy"

# Long names stand out of their column, and are not cut.
long="feat/a-branch-with-a-name-that-goes-on-for-longer-than-anybody-likes"
world 1 2; branch 1 "$long" 1; cli list
is "list_wide: a long name is whole, the others keep their columns" "1    -          specs       main    free
                bookstore   $long
                                    1 commit not pushed
     $P/1
2    -          specs       main    free" "$(sed -n '2,6p' <<< "$OUT")"
# A letter and its mark, as macOS writes names, take one column.
HEADS="SET  CONTAINER  REPOSITORY  BRANCH  STATE"
for name in $'zu\xcc\x88rich' zürich; do
  world 1; branch 1 "$name" 1
  name="$(git -C "$P/1/bookstore" symbolic-ref --short HEAD)"    # macOS's git puts the two into one
  for where in C C.UTF-8; do
    LC_ALL="$where" cli list
    is "list_wide: six letters take six columns, in the locale $where [$name]" "$HEADS
                bookstore   $name  1 commit not pushed" "$(sed -n '1p;3p' <<< "$OUT")"
  done
done
world 1; rm "$P/.sets/1/path.specs"; cli list
is "list_wide: a long reason is folded at 80 columns, and is whole" "not checked: its place in the container is not on record" \
  "$(sed -n '2,$p' <<< "$OUT" | cut -c 37- | sed '/^$/d' | head -n 2 | paste -sd ' ' -)"
# A copy whose name ends in half a letter, beside one with unfinished work: in the user's language
# bash 5.1 and 5.2 can take the one for the other.
if [[ -n "$(p_utf8)" ]] && p_half_names "$TMP"; then
  renamed() { local f; own "$P/1"; mv "$P/1/specs" "$P/1/caf"$'\xe9'; for f in original path made; do mv "$P/.sets/1/$f.specs" "$P/.sets/1/$f.caf"$'\xe9'; done; }
  world 1; renamed; edit 1; LC_ALL="$(p_utf8)" cli gc --yes
  is "half: gc keeps the set" "1 a.txt" "$(cd "$P" && echo [0-9]*) $(cd "$P/1/bookstore" && echo a.txt)"
  says "half: gc says what is in it" "1 file changed" "caf"$'\xe9'
  LC_ALL="$(p_utf8)" cli list; says "half: list too" "1 file changed" "caf"$'\xe9'
  LC_ALL="$(p_utf8)" cli rm 1; says "half: and rm, before it asks" "1 file changed" "caf"$'\xe9'; there "half: which removes nothing without an answer" "$P/1/bookstore/a.txt"
fi
# What nobody can guess is said in full.
world 1; own "$P/1"; printf 'garbage\n' >> "$P/1/bookstore/.git/logs/HEAD"; cli list
[[ "$(tr -s ' \n' ' ' <<< "$OUT")" == *"not checked: .git/logs/HEAD, line 2, is none of git's"* ]] && pass "list_mend: a damaged log, and where" || fail "list_mend: a damaged log, and where: $OUT"
is "list_mend: and what to do about it" "A set with a log of HEAD that cannot be read is never free until somebody mends that.
  To mend it: ./runme.sh --copy 1, and in the folder of bookstore:
    git reflog expire --expire=never --expire-unreachable=never HEAD
  It drops the damaged lines and nothing else." "$(sed -n '/^A set with a log/,$p' <<< "$OUT")"

world; rm -rf "${SANDBOX_COPIES_DIR:?}"
cli list
is "list_none: status 0" 0 "$RC"
says "list_none: it says so, where it looked, and how to get one" "no copies of $O/bookstore" "in $SANDBOX_COPIES_DIR" "SANDBOX_COPIES=on"
not_there "list_none: and makes nothing" "$SANDBOX_COPIES_DIR"
world; cli list; is "list_none: a project whose sets are all removed" 0 "$RC"; says "list_none: the same" "no copies"

world 1 2; remember 1 2
cli list --sizes
size="$(du -sh "$P/1" | cut -f1 | tr -d ' ')"
is "list_sizes: beside each folder" "     $P/1  ($size)" "$(grep "^     $P/1" <<< "$OUT")"
says "list_sizes: it says what is counted" "shares with" "free less"
cli list; says_not "list_sizes: only where it is asked for" "($size)" "free less"

# What the set's containers have for .ai-containers is the set's too.
twin() {  # <n>: as copies_launcher makes it
  local at="$P/.sets/$1/launcher/bookstore"
  own "$at"; mkdir -p "$P/$1/bookstore/.ai-containers" "$at/.ai-containers"; : > "$at/made"; : > "$at/sums"; echo made > "$P/.sets/$1/launcher.bookstore"; echo "of a launcher with twins" > "$P/$1/@needs-a-newer-ai-containers"; sleep 0.02
}
world 1; twin 1; head -c 3000000 /dev/zero > "$P/.sets/1/launcher/bookstore/.ai-containers/large"; cli list --sizes
is "list_sizes: with what its containers have for .ai-containers" "     $P/1  ($(du -shc "$P/1" "$P/.sets/1/launcher" | tail -n 1 | cut -f1 | tr -d ' '))" "$(grep "^     $P/1" <<< "$OUT")"
if [[ "$(du -sh "$P/1" | cut -f1)" != "$(du -shc "$P/1" "$P/.sets/1/launcher" | tail -n 1 | cut -f1)" ]]; then pass "list_sizes: the premise: that is another number"; else fail "list_sizes: the premise: that is another number"; fi

if [[ "$(id -u)" != 0 ]]; then
  world 1; mkdir "$P/1/specs/.closed"; chmod 0 "$P/1/specs/.closed"; cli list --sizes; chmod 700 "$P/1/specs/.closed"
  says "list_sizes: where a folder may not be read" "     $P/1  (at least "
fi

world 1; mv "$O/specs" "$O/specs.gone"; cli list; mv "$O/specs.gone" "$O/specs"
is "original_gone: the set is shown, and with it the repository that is not there" "     $P/1
     specs was made from $O/specs, which is not there" "$(sed -n '4,5p' <<< "$OUT")"
says_not "original_gone: nothing is said of the other" "bookstore was made from"

# On a Mac without LANG the children of Homebrew's bash can crash: each script begins with one then.
# This is what stands before its first command, run by itself; bash takes OSTYPE from outside.
language() {  # <script> <NAME=value>…
  { sed -n '/^unset CDPATH/q;p' "$ENGINE_DIR/$1"; echo 'printenv LANG || echo none'; } > "$TMP/begins"
  env -i PATH="$PATH" "${@:2}" "$BASH" "$TMP/begins"
}
for f in copies.sh project.sh sandbox.sh; do
  is "language: $f: on a Mac that names none" en_US.UTF-8 "$(language "$f" OSTYPE=darwin99)"
  is "language: $f: nor by an empty one" en_US.UTF-8 "$(language "$f" OSTYPE=darwin99 LANG= LC_ALL=)"
  is "language: $f: the user's own stays" de_DE.UTF-8 "$(language "$f" OSTYPE=darwin99 LANG=de_DE.UTF-8)"
  is "language: $f: and LC_ALL is enough" none "$(language "$f" OSTYPE=darwin99 LC_ALL=C)"
  is "language: $f: elsewhere nothing changes" none "$(language "$f" OSTYPE=linux-gnu)"
done

# The child that asks who has the sets can die before it has said anything.
cp "$LAUNCHER/copies-lib.sh" "$TMP/copies-lib.sh"; children_die "$LAUNCHER/copies-lib.sh" copies_holders copies_sets || scaffold "a library whose children die"
world 1 2; container 1 bookstore-1-7; cli list
is "list_lost: a set in use is not shown as free where that got lost" "1    bookstore-1-7  specs       main    in use" "$(sed -n 2p <<< "$OUT")"
says "list_lost: and the other one is there too" "2    -              specs       main    free"
cat "$TMP/copies-lib.sh" > "$LAUNCHER/copies-lib.sh"

# A set in which nothing was made yet, held by a launch that still runs.
world; mkdir "$P/.sets/4"
bash -c 'source "$1/copies-lib.sh"; copies_project "$1"; copies_hold 4; : > "$2"; for (( i = 0; i < 1200; i++ )); do sleep 0.1; done' _ "$LAUNCHER" "$TMP/held" 2>/dev/null &
HELD=$!
for (( i = 0; i < 400; i++ )); do [[ ! -e "$TMP/held" ]] || break; sleep 0.05; done
cli list
is "list_making: a launch that makes its first copy" "4    a launch   -           -       in use" "$(sed -n 2p <<< "$OUT")"
cp "$P/.sets/4/launch" "$P/.sets/4/making.specs"; cli list
is "list_making: which nobody has stopped" "4    a launch   -           -       in use
     $P/4" "$(sed -n '2,$p' <<< "$OUT")"
rm "${P:?}/.sets/4/making.specs"
cli rm 4; is "rm_held: by a launch" 1 "$RC"; says "rm_held: it says by whom" "set 4 is in use by a launch, and stays"
{ stop "$HELD"; wait "$HELD"; } 2>/dev/null

# A removal that was stopped, and a copying.
world 1 2
{ bash -c 'source "$1/copies-lib.sh"; copies_project "$1"; _copies_rm() { kill -KILL $$; }; copies_drop 1' _ "$LAUNCHER"; } 2>/dev/null
bash -c 'source "$1/sandbox-common.sh"; _seed_proc "$$"' _ "$LAUNCHER" > "$P/.sets/2/making.specs"; rm "${P:?}/.sets/2"/{original,made,path}.specs
cli list
is "list_half: what is left of a set, and that its removal was stopped" "1    -          -           -       half removed
     $P/1
     removing bookstore was stopped; the next launch clears it away, or ./copies.sh rm 1
     removing specs was stopped; the next launch clears it away, or ./copies.sh rm 1" "$(sed -n '2,5p' <<< "$OUT")"
is "list_half: a copy that was never finished, beside one that is" "2    -          bookstore   main    free
     $P/2
     making specs was stopped; the next launch clears it away, or ./copies.sh rm 2" "$(sed -n '6,8p' <<< "$OUT")"

for how in 'rm 1' 'gc --yes'; do
  world 1; remember 1
  { bash -c 'source "$1/copies-lib.sh"; copies_project "$1"; _copies_rm() { kill -KILL $$; }; copies_drop 1' _ "$LAUNCHER"; } 2>/dev/null
  # shellcheck disable=SC2086  # the words of one command line
  tty 'yes\n' '' $how
  is "removal_again: $how finishes what was stopped" 0 "$RC"
  not_there "removal_again: $how: the folder is gone" "$P/1"; not_there "removal_again: $how: and the records" "$P/.sets/1"
done

# ── A linked worktree holds its set ──────────────────────────────────────────

# worktree <n> <folder in the container> <branch>: an agent's, made at the paths of the container.
worktree() {
  mv "$P/$1/bookstore" "$WS/bookstore-$1"
  g "$WS/bookstore-$1" worktree add -q -b "$3" "$2"
  mv "$WS/bookstore-$1" "$P/$1/bookstore"
}
world 1 2; worktree 1 "$WS/bookstore-1/.claude/worktrees/it's" feat/w; cli list
says "worktree: the state names it and its branch" "branch feat/w in" ".claude/worktrees/it?s"
says "worktree: it says what comes before them" "Push what is in there first"
is "worktree: the two commands that free the set" "  ./runme.sh --copy 1, then in the folder of bookstore:
    git -C .claude/worktrees/it\\'s checkout --detach origin/HEAD
    git -C .claude/worktrees/it\\'s branch -D feat/w" "$(tail -n 3 <<< "$OUT")"
# They do what is said, typed in the copy as in its container.
mv "$P/1/bookstore" "$WS/bookstore-1"
typed="$(tail -n 2 <<< "$OUT")"
if [[ "$typed" == "    git -C .claude/worktrees/it\\'s checkout --detach origin/HEAD"$'\n'"    git -C .claude/worktrees/it\\'s branch -D feat/w" ]]; then
  (cd "$WS/bookstore-1" && eval "${typed//    git/command git}") >/dev/null 2>&1; is "worktree: the commands run" 0 "$?"
else fail "worktree: the commands run: other commands, which are not typed: $typed"; fi
mv "$WS/bookstore-1" "$P/1/bookstore"
cli list; says_not "worktree: then the set is free" "feat/w" "git -C"
is "worktree: with nothing more to say" "1    -          specs       main    free
                bookstore   main    free" "$(sed -n '2,3p' <<< "$OUT")"
# With a runme.sh that hands no arguments on, each line names what does.
cat "$ENGINE_DIR/launcher-templates/1.tmpl" > "$LAUNCHER/runme.sh"; : > "$LAUNCHER/sandbox.sh"
world 1; worktree 1 "$WS/bookstore-1/.claude/worktrees/x" feat/w; own "$P/1"; printf 'garbage\n' >> "$P/1/bookstore/.git/logs/HEAD"
mkdir -p "$P/.sets/1"/{container,as-made}/specs; printf 'config\nhooks\n' > "$P/.sets/1/container/specs/mounts"; cp "$P/1/specs/.git/config" "$P/.sets/1/as-made/specs/config"
git config --file "$P/1/specs/.git/config" core.fsmonitor ./planted
cli list; line="cd $LAUNCHER && ./sandbox.sh --copy 1"
is "list_again: a branch in a worktree, a log to be mended, new settings" "1 1 1 0" \
  "$(grep -cF "  $line, then in the folder of bookstore:" "$TMP/out") $(grep -cF "To mend it: $line, and" "$TMP/out") $(grep -cF "from a container: $line" "$TMP/err") $(cat "$TMP/out" "$TMP/err" | grep -c 'runme.sh --copy')"
cli help; says "list_again: help" "whatever is in it: cd $LAUNCHER && ./sandbox.sh --copy <n>"; is "list_again: help names no other" 0 "$(grep -c 'runme.sh --copy' "$TMP/out")"
rm "$LAUNCHER/runme.sh" "$LAUNCHER/sandbox.sh"
cli help; says "list_again: help, where it does" "./runme.sh --copy <n>"
world 1; worktree 1 "$WS/bookstore-1/.claude/worktrees/x" feat/w
echo more >> "$P/1/bookstore/.claude/worktrees/x/a.txt"; container 1 bookstore-1-7; cli list
says_not "worktree: nothing of it while somebody is at work in the set" "git -C"
: > "$FAKE/containers"; cli rm 1
says "worktree: rm names it, its branch and the edit in it" "branch feat/w in .claude/worktrees/x" "1 file changed in .claude/worktrees/x"
world 1; worktree 1 "$WS/outside" feat/w; cli list
says "worktree: outside the copy" "not checked: a linked worktree outside" "./copies.sh rm 1"
says_not "worktree: no commands that would not help" "git -C"
g "$P/1/bookstore" checkout -qb feat/x; cli list
says "list_states: a branch, where not everything could be checked" "branch remains"
says_not "list_states: is not called pushed" "all pushed"

# ── rm ───────────────────────────────────────────────────────────────────────

# lossy <n>: a set with unfinished work, and an ignored file that is new.
lossy() {
  branch "$1" feat/PRD-12-3 2; edit "$1"
  echo x > "$P/$1/bookstore/other.env"
}
world 1; twin 1; echo x > "$P/.sets/1/launcher/bookstore/.ai-containers/notes"; echo x > "$P/1/bookstore/.ai-containers/by-hand"
tty 'yes\n' '' rm 1
is "rm_launcher: what is in the .ai-containers of its containers is listed, and what somebody changed in the copy's own" "Set 1, $P/1 (specs, bookstore): unfinished work
  bookstore, on main:
    .ai-containers/by-hand changed on this computer, where no container sees it
    ignored files that are new or changed since the copy was made, or not in the original:
      .ai-containers/: 2 new or changed
Remove set 1 with all that is in it? Type 'yes' to confirm: yes
Removed set 1." "$(tail -n +2 <<< "$OUT")"
not_there "rm_launcher: and goes with the set" "$P/.sets/1"
world 1 3; lossy 3
tty 'no\n' '' rm 3
asked "rm: it asks"
is "rm: what would be lost, before the question" "$LOOKING
Set 3, $P/3 (specs, bookstore): unfinished work
  bookstore, on feat/PRD-12-3:
    2 commits not pushed
    1 file changed
    ignored files that are new or changed since the copy was made, or not in the original:
      other.env (not in the original)
Remove set 3 with all that is in it? Type 'yes' to confirm: no
Aborted. Nothing was removed." "$OUT"
is "rm_no: status 1" 1 "$RC"
there "rm_no: the set stays" "$P/3/bookstore/other.env"
nobody_has "rm_no: and nobody has it" 3
is "rm: it is looked at once" 1 "$(looks)"
for word in y '' YES; do
  tty "$word\n" '' rm 3; is "rm_no: [$word] is no yes" 1 "$RC"; there "rm_no: [$word]: the set stays" "$P/3/bookstore/other.env"
done
tty '\004' '' rm 3; is "rm_no: nor is the end of the input" 1 "$RC"; there "rm_no: the end of the input: the set stays" "$P/3/bookstore/other.env"
# Started in the background by a script, this test ignores Ctrl-C, and so does all it starts.
if [[ -z "$(bash -c 'trap -p INT')" ]]; then
  tty '\003' '' rm 3; there "rm_no: Ctrl-C: the set stays" "$P/3/bookstore/other.env"
  nobody_has "rm_no: Ctrl-C: nobody has it" 3
else pass "rm_no: Ctrl-C: skipped, which is ignored where this runs"; fi
is "rm_no: nothing of its own stays behind" "" "$(ls -A "$TMPDIR")"
# A terminal that is closed: script(1) is ended, and its terminal goes with it.
closed_early=0
for i in 1 2 3 4 5; do
  : > "$TMP/tty"
  if [[ "$_P_PTY_GNU" == 1 ]]; then (cd "$LAUNCHER" && exec script -qefc "bash ./copies.sh rm 3" /dev/null) < <(exec sleep 400) > "$TMP/tty" 2>&1 &
  else (cd "$LAUNCHER" && exec script -q /dev/null bash ./copies.sh rm 3) < <(exec sleep 400) > "$TMP/tty" 2>&1 & fi
  HELD=$!
  for (( j = 0; j < 6000; j++ )); do ! grep -q 'confirm:' "$TMP/tty" || break; sleep 0.05; done
  { stop "$HELD"; wait "$HELD"; } 2>/dev/null
  for (( j = 0; j < 100; j++ )); do [[ -e "$P/.sets/3/launch" || -n "$(ls -A "$TMPDIR")" ]] || break; sleep 0.1; done
  (( j < 100 )) || closed_early=$(( closed_early + 1 ))
  command rm -rf "${TMPDIR:?}"/ai-containers-copies.*
done
is "rm_no: a terminal that is closed, five times: nothing stays behind, and nobody has it" 0 "$closed_early"
there "rm_no: a terminal that is closed: the set stays" "$P/3/bookstore/other.env"

tty 'yes\n' '' rm 3
is "rm_yes: status 0" 0 "$RC"; says "rm_yes: it says so" "Removed set 3."
not_there "rm_yes: the set is gone" "$P/3"; not_there "rm_yes: and its records" "$P/.sets/3"
there "rm_yes: the other one stays" "$P/1/bookstore/a.txt"

world 1; lossy 1
for (( i = 1; i <= 12; i++ )); do mkdir -p "$P/1/bookstore/cache/a/b"; echo x > "$P/1/bookstore/cache/a/b/f$i"; done
cli rm 1
is "rm_many_ignored: the file first, then the folder that is ignored as a whole" "      other.env (not in the original)
      cache/: 15 new or changed" "$(grep '^      ' <<< "$OUT")"
is "rm_no_terminal: status 1" 1 "$RC"
says "rm_no_terminal: it says why" "ERROR: " "not a TTY" "rm always asks" "Nothing was removed."
there "rm_no_terminal: the set stays" "$P/1/bookstore/other.env"
nobody_has "rm_no_terminal: and nobody has it" 1

world 1 2; tty 'yes\n' 'container 1 bookstore-1-99' rm 1 2
is "rm_two, taken_meanwhile: status 1" 1 "$RC"
says "rm_two: one question for both" "Remove sets 1, 2 with all that is in them?"
there "taken_meanwhile: a launch that has set 1 by now wins" "$P/1/bookstore/a.txt"
says "taken_meanwhile: which is said" "set 1 is in use by bookstore-1-99, and stays"
not_there "rm_two: the other one is removed" "$P/2"
says "rm_two: and only that is said to be" "Removed set 2."; says_not "taken_meanwhile: not of set 1" "Removed set 1."

# While the question is there no launch gets the set.
world 1; tty 'no\n' 'bash -c '\''source "$1/copies-lib.sh"; copies_project "$1"; copies_pick 1'\'' _ "$LAUNCHER" > "$TMP/pick" 2>&1' rm 1
is "rm: while it asks, a launch does not get the set" "ERROR: set 1 is in use by a launch. End that first, or wait a moment, or take another set: ./runme.sh --copy new" "$(cat "$TMP/pick")"

# Nor while it is looked at, or somebody could work there after the look.
for how in 'rm 1' gc; do
  world 1; rm -f "${TMP:?}/held-then"
  printf 'cat %q > %q\n' "$P/.sets/1/launch" "$TMP/held-then" > "$FAKE/during"
  # shellcheck disable=SC2086  # the words of one command line
  cli $how
  if [[ -s "$TMP/held-then" ]]; then pass "$how: it has the set before it looks at it"; else fail "$how: nobody has the set while it looks at it"; fi
done

# One that was in use when its content could have been shown is not removed unseen, though
# nobody has it any more once the answer is there.
world 1 2; container 1 bookstore-1-7
tty 'yes\n' ': > "$FAKE/containers"' rm 1 2
there "rm_held: one that is let go while it asks stays: nobody was told what is in it" "$P/1/bookstore/a.txt"
not_there "rm_held: and the one that was shown is gone" "$P/2"

world 1 2; container 1 bookstore-1-7
tty 'yes\n' '' rm 1 2
is "rm_held: status 1, though the other one is removed" 1 "$RC"
says "rm_held: it says by whom" "set 1 is in use by bookstore-1-7, and stays" "Remove set 2 with"
there "rm_held: the set stays" "$P/1/bookstore/a.txt"; not_there "rm_held: the other one is gone" "$P/2"
container 1 bookstore-1-7; cli rm 1; is "rm_held: alone: status 1" 1 "$RC"; says "rm_held: alone" "Nothing was removed."
says_not "rm_held: alone: there is nothing to ask" "Remove set"

world 1; : > "$FAKE/dies"; tty 'no\n' '' rm 1
asked "rm_not_checked: it asks"
says "rm_not_checked: and says that nobody knows what is in it" "not checked:" "OCI runtime" "(specs, bookstore): it could not be checked whole, and can hold work that is not listed here"
world 1; tty 'no\n' '' rm 1; says "rm_not_checked: only then" "(specs, bookstore): nothing unfinished"

world 1 2
for args in '' 'x' '0' '1 9' '1 --yes' '-y 1' '1 -x' '03' '99999999999999999999'; do
  # shellcheck disable=SC2086  # the words of one command line
  tty 'yes\n' '' rm $args
  is "rm_arguments: [$args]: status 1" 1 "$RC"; says "rm_arguments: [$args]: it says what is wrong" "ERROR: "
  if [[ -e "$TMP/asked" ]]; then fail "rm_arguments: [$args]: it asks"; else pass "rm_arguments: [$args]: nothing is asked"; fi
  there "rm_arguments: [$args]: nothing is removed" "$P/1/bookstore/a.txt"
done
tty 'yes\n' '' rm 1 9; says "rm_arguments: which one is not there, and which are" "there is no set 9" "There are: 1 2"
tty 'yes\n' '' rm 1 --yes; says "rm_arguments: --yes is for gc" "rm always asks"
tty 'yes\n' '' rm 1 1; is "rm_arguments: one named twice" 0 "$RC"; says "rm_arguments: is one" "Remove set 1 with"
world 1; rm -rf "${P:?}/1"; cli rm 1; says "rm: a set whose folder somebody removed" "Set 1, $P/1 (empty): nothing unfinished"

# What somebody writes into a copy on the host while the question stands was not listed.
world 1 2; tty 'yes\n' 'echo x > "$P/2/bookstore/late.env"' rm 1 2
is "changed_meanwhile: rm: status 1" 1 "$RC"
says "changed_meanwhile: rm: it says so" "ERROR: set 2 has changed since it was listed" "Nothing was removed."
there "changed_meanwhile: rm: the set stays" "$P/2/bookstore/late.env"
there "changed_meanwhile: rm: and so does the one that is as it was" "$P/1/bookstore/a.txt"
nobody_has "changed_meanwhile: rm: nobody has them" 1 2
world 1; lossy 1; tty 'yes\n' 'edit 1 specs' rm 1
is "changed_meanwhile: rm: also in a set with unfinished work: status 1" 1 "$RC"; there "changed_meanwhile: rm: which stays" "$P/1/bookstore/other.env"
world 1 2; tty 'yes\n' 'edit 1' gc
is "changed_meanwhile: gc: status 1" 1 "$RC"; there "changed_meanwhile: gc: the set stays" "$P/1/bookstore/a.txt"; there "changed_meanwhile: gc: with the other" "$P/2/bookstore/a.txt"
# A link in a copy's .git, through which git on the host writes: the list names it and warns, gc
# leaves the set, and rm takes the link and not the file that it names.
echo mine > "$TMP/victim"; world 1 2; ln -s "$TMP/victim" "$P/1/specs/.git/FETCH_HEAD"; mkdir -p "$P/.sets/1/container/specs" "$P/.sets/1/as-made/specs"
echo config > "$P/.sets/1/container/specs/mounts"; cp "$P/1/specs/.git/config" "$P/.sets/1/as-made/specs/config"
cli list; says "linked: the list names it" "a link in its .git: FETCH_HEAD" "WARNING: $P/1/specs/.git has links that were not there when it was made: FETCH_HEAD." "writes through them into the files that they name"
cli gc --yes; is "linked: gc keeps the set" "0|1" "$RC|$(cd "$P" && echo [0-9]*)"; says "linked: and says why" "set 1: specs, on main: a link in its .git: FETCH_HEAD"
tty 'yes\n' '' rm 1; is "linked: rm removes it, and not what it names" "0||mine" "$RC|$(ls "$P")|$(cat "$TMP/victim")"; says "linked: rm said it before" "a link in its .git: FETCH_HEAD"
# Commits on main that origin's main does not have, pushed as they are.
world 1; commit_in "$P/1/bookstore" b.txt; g "$P/1/bookstore" push -q origin main:feat/x
cli list; says "ahead: the list says it, and what to do" "main has 1 commit that is not on origin's" "A set whose default branch has commits that origin's does not have is not free" \
  "  ./runme.sh --copy 1, then in the folder of bookstore:
    git switch -c NAME main && git branch -f --no-track main origin/main"
cli gc --yes; is "ahead: gc leaves it" "0|1" "$RC|$(cd "$P" && echo [0-9]*)"
# A full disk, by a head that cannot write: gc says why it finds nothing; rm needs no look.
mkdir -p "$TMP/no-room"; printf '#!/bin/sh\ncase "$*" in *zero*) echo "No space left on device" >&2; exit 1 ;; esac\nexec %s "$@"\n' "$(type -P head)" > "$TMP/no-room/head"; chmod +x "$TMP/no-room/head"
world 1; edit 1; PATH="$TMP/no-room:$PATH" cli gc --yes; says "no_room: gc" "Nothing to remove." "The disk of $P is full, so the sets could not be looked at." "Free a few MB on that disk first, and run this again."
cli gc --yes; says_not "no_room: nor where there is room" "is full"
# project.sh says of a set as a whole what this script does, in words of its own.
heads() {  # <status of copies_describe>
  bash -c 'fn() { awk -v f="$2() {" "index(\$0, f) == 1 { p = 1 } p { print } p && /^}/ { exit }" "$1"; }
    eval "$(fn "$1/copies.sh" describe; fn "$1/project.sh" _prj_set_look; fn "$1/copies-volumes.sh" copies_where; fn "$1/copies-volumes.sh" copies_elsewhere)"
    copies_describe() { return "$gives"; }; _ac_term() { printf "%s" "$1"; }
    gives="$2" COPIES_PROJECT=/x COPIES_NAMES=(a) states=() scratch="$3" _prj_sets_tmp="$3/heads" elsewhere=(); declare -A _prj_set_was=() _prj_set_elsewhere=() COPIES_IN_VOLUME=()
    one="$(describe 1)"; _prj_set_look 1 || true
    printf "%s|%s" "${one#*): }" "${_prj_set_text#*) }"' _ "$ENGINE_DIR" "$1" "$TMP"
}
is "heads: nothing unfinished" "nothing unfinished|— nothing unfinished" "$(heads 0)"
is "heads: unfinished" "unfinished work|— UNFINISHED WORK" "$(heads 1)"
is "heads: not checked" "it could not be checked whole, and can hold work that is not listed here|— NOT CHECKED, so it can hold work that is not listed" "$(heads 2)"
# Nor what is written into one set while the one before it is being removed.
REAL_RM="$(type -P rm)"; export REAL_RM
for how in 'rm 1 2 3' gc; do
  world 1 2 3; export LATE="$P/2/bookstore/late.env" FIRST="$P/1"
  cat > "$TMP/bin/rm" <<'FAKE_RM'
#!/usr/bin/env bash
[[ "${!#}" != "$FIRST" ]] || echo x > "$LATE"
exec "$REAL_RM" "$@"
FAKE_RM
  chmod +x "$TMP/bin/rm"
  # shellcheck disable=SC2086  # the words of one command line
  tty 'yes\n' '' $how; rm "${TMP:?}/bin/rm"
  is "changed_meanwhile: $how: while another set goes: status 1" 1 "$RC"
  there "changed_meanwhile: $how: while another set goes: it stays" "$LATE"
  there "changed_meanwhile: $how: and the ones after it" "$P/3/bookstore/a.txt"; not_there "changed_meanwhile: $how: the one before is gone" "$P/1"
  says "changed_meanwhile: $how: what is gone and what is not is said" "Removed set 1." "ERROR: set 2 has changed since it was listed" "Not removed: 2, 3."
done
hash -r
world 1; : > "$FAKE/dies"; tty 'yes\n' '' rm 1
is "rm_not_checked: a yes counts: they were told" 0 "$RC"; not_there "rm_not_checked: the set is gone" "$P/1"

if [[ "$(id -u)" != 0 ]]; then
  world 1 2; chmod 500 "$P"; tty 'yes\n' '' rm 1; chmod 700 "$P"
  is "rm_stuck: what cannot be removed: status 1" 1 "$RC"; says "rm_stuck: it is said" "ERROR: "; says_not "rm_stuck: and not called removed" "Removed set 1."
fi
# On a Mac a launch locks what an agent could write there past a read-only mount, and one that was
# killed leaves the lock, with which rm -rf stops. It goes with the copy, and stays elsewhere.
if [[ "$OSTYPE" == darwin* ]]; then
  locked() {
    world 1; g="$P/1/bookstore"; : > "$g/.git/config.worktree"; echo ./ > "$g/.git/commondir"
    chflags uchg "$g/.git/config" "$g/.git/config.worktree" "$g/.git/commondir" "$P/1/specs/.git/config"
  }
  locked; if command rm -rf "${P:?}/1" 2>/dev/null; then fail "locked: the premise: rm -rf stops there"; fi
  locked; cli gc --yes; is "locked: gc removes such a set" "0|" "$RC|$(ls "$P")"
  locked; git init -q "$g/.claude/inner"; mkdir -p "$g/.claude/tree"; echo 'gitdir: ../inner/.git' > "$g/.claude/tree/.git"; chflags uchg "$g/.claude/inner/.git/config" "$g/.claude/tree/.git"
  echo mine > "$TMP/locked"; ln -s "$TMP/locked" "$g/.git/FETCH_HEAD"; ln -s "$TMP/locked" "$g/link.env"; chflags uchg "$TMP/locked"
  tty 'yes\n' '' rm 1; is "locked: rm as well, with what is locked further in" "0|" "$RC|$(ls "$P")"
  is "locked: a file that a link names keeps its lock" "uchg mine" "$(stat -f %Sf "$TMP/locked") $(cat "$TMP/locked")"; chflags nouchg "$TMP/locked"
  locked; chflags uchg "$P"; tty 'yes\n' '' rm 1; chflags nouchg "$P"
  is "locked: one that cannot be removed: status 1" 1 "$RC"; says "locked: and what is left is named" "cannot be removed whole; what is left: $P/1"
fi

# ── gc ───────────────────────────────────────────────────────────────────────

world 1 2 3 4; container 1 bookstore-1-7; branch 3 feat/PRD-12-3 2; edit 3; edit 3 specs
echo x > "$P/2/bookstore/new.env"
remember 2 3 4; before="$(looks)"
tty 'no\n' 'ls "$P/.sets"/*/launch > "$TMP/holds"' gc
is "gc: the free ones, and of the others why not" "$LOOKING
Kept:
  set 1: in use by bookstore-1-7
  set 3: specs, on main: 1 file changed; bookstore, on feat/PRD-12-3: 2 commits not pushed, 1 file changed
About to remove:
Set 2, $P/2 (specs, bookstore): nothing unfinished
  bookstore, on main:
    ignored files that are new or changed since the copy was made, or not in the original:
      new.env (not in the original)
Set 4, $P/4 (specs, bookstore): nothing unfinished
Remove sets 2, 4 with all that is in them? Type 'yes' to confirm: no
Aborted. Nothing was removed." "$OUT"
is "gc_no: status 1" 1 "$RC"; there "gc_no: a free one stays" "$P/2/bookstore/a.txt"
is "gc: it looks only at those it offers, once each" "$(( before + 2 ))" "$(looks)"
is "gc: while it asks, it holds those alone" "$P/.sets/2/launch
$P/.sets/4/launch" "$(cat "$TMP/holds")"
nobody_has "gc_no: and nobody has one afterwards" 2 3 4
cli gc; is "gc: without a terminal: status 1" 1 "$RC"; says "gc: without a terminal: how" "--yes"; there "gc: without a terminal: nothing is removed" "$P/2"
# Once, on tumbleweed, set 4 had changed meanwhile, and nobody knew what in it. Where nothing is
# listed here, the look at what is newer was wrong.
: > "$TMP/before-gc"; cli gc --yes
(( RC == 0 )) || { echo "changed since that gc began:"; find -H "$P/2" "$P/4" "$LAUNCHER/copy-judge.sh" -cnewer "$TMP/before-gc" -exec stat {} + 2>&1; echo "no more"; }
is "gc_yes: status 0" 0 "$RC"
says "gc_yes: the ignored files are shown there too" "new.env" "Removed set 2." "Removed set 4."
says_not "gc_yes: nothing is asked" "confirm:"
is "gc_yes: the free ones are gone, no other" "1 3" "$(cd "$P" && echo [0-9]*)"
cli gc --yes; is "gc: nothing free: status 0" 0 "$RC"; says "gc: nothing free: it says so" "Nothing to remove."
is "gc: nothing free: the others stay" "1 3" "$(cd "$P" && echo [0-9]*)"

world 1 2; g "$P/1/bookstore" checkout -q --detach; : > "$FAKE/dies"
cli gc --yes; is "gc_not_checked: nothing is removed that could not be looked at" "1 2" "$(cd "$P" && echo [0-9]*)"
says "gc_not_checked: and why" "set 1: " "set 2: " "not checked:" "Nothing to remove."
rm "${FAKE:?}/dies"; cli gc --yes; is "gc: one that stands on no branch is not free" 1 "$(cd "$P" && echo [0-9]*)"
says "gc: one that stands on no branch" "set 1: bookstore: stands on no branch"
world 1 2; tty 'yes\n' 'container 2 bookstore-2-5' gc
is "taken_meanwhile: gc: status 1" 1 "$RC"; there "taken_meanwhile: gc: the launch wins" "$P/2/bookstore/a.txt"; not_there "taken_meanwhile: gc: the other one is gone" "$P/1"
# Files that are as they were when the copy was made are not listed, since the original has
# them. Where that is gone, nobody else may.
world 1; cli gc; says_not "original_gone: gc: an original that is there is not mentioned" "made from"
mv "$O/specs" "$O/specs.gone"; cli gc; is "original_gone: gc says that its ignored files may be the last ones" "  specs, on main:
    made from $O/specs, which is not there: files that git ignores here may be the only ones left" "$(sed -n '/^  specs/,/left$/p' <<< "$OUT")"
cli rm 1; says "original_gone: and so does rm" "    made from $O/specs, which is not there"
mv "$O/specs.gone" "$O/specs"

world 1; for args in -x 2 '--sizes'; do cli gc "$args"; is "gc_arguments: [$args]" 1 "$RC"; done; there "gc_arguments: nothing is removed" "$P/1"
world; cli gc; is "gc: no sets at all" 0 "$RC"; says "gc: no sets at all: it says so" "no copies"

# ── A docker that does not answer ────────────────────────────────────────────

silent_table="SET  CONTAINER  REPOSITORY  BRANCH  STATE
1    ?          specs       main    nothing unfinished
                bookstore   main    nothing unfinished
     PLACE/1
2    ?          specs       main    not checked
                bookstore   main    not checked
     PLACE/2
3    ?          specs       main    nothing unfinished
                bookstore   feat/x  1 commit not pushed
     PLACE/3"
world 1 2 3; branch 3 feat/x 1; remember 1 2 3; edit 2; : > "$FAKE/silent"; before="$(looks)"
cli list
is "docker_silent: list: what is known, and no set is called free" "${silent_table//PLACE/$P}" "$OUT"
is "docker_silent: list: status 0" 0 "$RC"
says "docker_silent: list: it says so, once" "ocker does not answer"
is "docker_silent: list: once" 1 "$(grep -c 'does not answer' <<< "$OUT$ERR")"
is "docker_silent: list: nobody is sent to look" "$before" "$(looks)"
for how in 'rm 1' 'gc --yes'; do
  # shellcheck disable=SC2086  # the words of one command line
  tty 'yes\n' '' $how
  is "docker_silent: $how: status 1" 1 "$RC"
  says "docker_silent: $how: why" "ERROR: docker does not answer" "Nothing was removed."
  is "docker_silent: $how: all are there" "1 2 3" "$(cd "$P" && echo [0-9]*)"
done
world 1; mv "$TMP/bin/docker" "$TMP/bin/docker.away"
if command -v docker >/dev/null 2>&1; then printf 'SKIP: there is a docker beside the fake one\n'
else
  cli list; is "docker_missing: list shows the set all the same" "1    ?          specs       main    not checked" "$(sed -n 2p <<< "$OUT")"
  cli gc --yes; is "docker_missing: gc removes nothing" "1 1" "$RC $(cd "$P" && echo [0-9]*)"
fi
mv "$TMP/bin/docker.away" "$TMP/bin/docker"; hash -r
world 1 2 3 4; : > "$FAKE/ps-hangs"; SECONDS=0; cli list
if (( RC == 0 && SECONDS < 60 )); then pass "docker_hangs: list ends, and waits once for all sets"; else fail "docker_hangs: status $RC after $SECONDS s: $OUT"; fi
says "docker_hangs: with what is known" "4    ?" "$P/4"

world 1; echo 'no process' > "$P/.sets/1/launch"; remember_not="$P/.sets/1/launch"; cli list
says "odd_record: list names the record that says nothing" "1    ?" "not checked" "in use by somebody unknown" "$remember_not"
says_not "odd_record: and does not call the set free" "free"
is "odd_record: nobody looks into it" 0 "$(looks)"
cli rm 1; is "odd_record: rm refuses" 1 "$RC"; there "odd_record: the set stays" "$P/1/bookstore/a.txt"

# One that a copying may still write to, as copies_ensure leaves it on a Mac.
world 1; bash -c 'source "$1/sandbox-common.sh"; _seed_proc 1' _ "$ENGINE_DIR" > "$P/.sets/1/making.x"; cli list
says "resting: list says so" "put aside until this Mac is started anew"; says_not "resting: and of nobody that it is in use by" "in use by"
cli rm 1; is "resting: rm refuses" 1 "$RC"; says "resting: rm says why" "set 1 is put aside until this Mac is started anew, and stays"; there "resting: the set stays" "$P/1/bookstore/a.txt"

# ── Names ────────────────────────────────────────────────────────────────────

was="$LAUNCHER" odd="$TMP/orig/Bücher & 'mehr' 1"
original "$odd"; LAUNCHER="$odd/.ai-containers"; engine_in "$LAUNCHER"
world; rm -rf "${SANDBOX_COPIES_DIR:?}"
# Without copy-wall.sh, which has a test of its own.
SANDBOX_COPIES_WALL=off bash -c 'set -euo pipefail; source "$1/copies-lib.sh"; copies_project "$1" --make; copies_pick ""; copies_ensure 1 "$2" "$3"; copies_release; printf "%s" "$COPIES_PROJECT"' \
  _ "$LAUNCHER" "$odd" "$WS/$(basename "$odd")-1" > "$TMP/project" 2>"$TMP/err" || scaffold "a set of $odd: $(cat "$TMP/err")"
P="$(cat "$TMP/project")"; own "$P"
copy="$P/1/$(basename "$odd")"
g "$copy" checkout -qb $'feat/x\xe2\x80\xaey'
g "$copy" branch $'feat/z\xe2\x80\xaew'
printf x > "$copy/"$'a\tb\nc.env'; printf x > "$copy/"$'\xe2\x80\xaed.env'; printf x > "$copy/\\ e  f.env"
cli list
says "odd_names: list" "Bücher & 'mehr' 1" "feat/x?y" "all pushed, branch remains" "$P/1"
no_controls "odd_names: list prints no control character"
tty 'yes\n' '' rm 1
is "odd_names: rm" 0 "$RC"; says "odd_names: rm shows the files" "a?b?c.env" "?d.env" "??e??f.env" "branch feat/z?w"
no_controls "odd_names: rm prints no control character"
not_there "odd_names: the set is gone" "$P/1"; there "odd_names: the original is not" "$odd/a.txt"
LAUNCHER="$was"

# ── Where it is run, and how ─────────────────────────────────────────────────

world 1; engine_in "$TMP/engine"
was="$LAUNCHER" LAUNCHER="$TMP/engine"
for how in list 'rm 1' gc; do
  # shellcheck disable=SC2086  # the words of one command line
  cli $how; is "outside_a_project: $how: status 1" 1 "$RC"
  says "outside_a_project: $how: it says where to run it" "ERROR: $TMP/engine" ".ai-containers/copies.sh"
done
LAUNCHER="$was"; there "outside_a_project: nothing is removed" "$P/1"
# A project that has its .ai-containers in git has a copies.sh in each copy too.
world 1; engine_in "$P/1/bookstore/.ai-containers"; was="$LAUNCHER" LAUNCHER="$P/1/bookstore/.ai-containers"
for how in list 'rm 1' gc; do
  # shellcheck disable=SC2086  # the words of one command line
  cli $how; is "in_a_copy: $how: status 1" 1 "$RC"
  says "in_a_copy: $how: it says so, and which one to run" "ERROR: " "lies in a copy" "$was/copies.sh"
done
LAUNCHER="$was"
# Not by a folder that a container can have made.
mkdir "$O/bookstore/.sets"; echo /planted > "$O/bookstore/.sets/project"; world; rm -rf "${SANDBOX_COPIES_DIR:?}"; cli list
says_not "in_a_copy: a planted .sets counts for nothing" "planted" "lies in a copy"; rm -rf "${O:?}/bookstore/.sets"
SANDBOX_COPIES_DIR=x cli list; is "copies_dir_unusable: status 1" 1 "$RC"; says "copies_dir_unusable: why" "SANDBOX_COPIES_DIR has to be an absolute path"
for how in --help -h help ''; do
  # shellcheck disable=SC2086  # the words of one command line
  cli $how; is "help: [$how]: status 0" 0 "$RC"; says "help: [$how]" "./copies.sh list" "./copies.sh rm" "./copies.sh gc"
done
# A mktemp that says nothing, and that all is well, has made no folder.
world 1; mkdir "$TMP/quiet"; printf '#!/bin/sh\nexit 0\n' > "$TMP/quiet/mktemp"; chmod +x "$TMP/quiet/mktemp"
for how in list 'rm 1' gc; do
  # shellcheck disable=SC2086  # the words of one command line
  OUT="$(cd "$LAUNCHER" && PATH="$TMP/quiet:$PATH" bash ./copies.sh $how 2>&1 </dev/null)"; RC=$?
  is "no_folder: $how: nothing is looked at, which is said" "1 ERROR: cannot make a temporary directory; nothing was looked at." "$RC $OUT"
done
there "no_folder: and the set stays" "$P/1"
cli lsit; is "help: an unknown command: status 1" 1 "$RC"; says "help: an unknown command" "unknown command: lsit" "./copies.sh list"
cli list --size; is "help: an unknown flag" 1 "$RC"; says "help: an unknown flag is named" "--size"

[[ ! -e "$TMP/refused" ]] || { printf 'SCAFFOLD-FAILED: %s\n' "$(cat "$TMP/refused")"; exit 1; }
printf '\n%d failure(s)\n' "$fails"
exit "$(( fails > 0 ))"
