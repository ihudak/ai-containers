#!/usr/bin/env bash
# tests/test-copies-launch.sh — a launch and container copies: sandbox.sh, run as a user
# runs it from a project of its own, with a fake docker that keeps the `docker run` it
# was handed.
#
#   bash tests/test-copies-launch.sh                  every case
#   bash tests/test-copies-launch.sh args old_runme   these alone
#   bash tests/test-copies-launch.sh --fixtures DIR   makes tests/fixtures/copies-off/ again
#                                                     with the engine in DIR (off_is_today)
#
# A case is a function case_<name>, listed in $cases, and starts in a world of its own.
set -uo pipefail
# Hermetic: the developer's own pointers must not reach a launch — sandbox.sh
# mounts them writable and writes into the git repositories it protects there.
unset SANDBOX_COPIES VAULT_PATH SPECS_PATH DOCS_PATH ARCHITECTURE_REPO_PATH EXTRA_MOUNTS REPOS SANDBOX_ENV_FILE SANDBOX_WORKDIR

cases=(off_is_today args settings bad_value mark_when_off old_runme)

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
ENGINE_DIR="$REPO_DIR"
[[ -f "$ENGINE_DIR/sandbox.sh" ]] || ENGINE_DIR="$REPO_DIR/base"
FIXTURES="$REPO_DIR/tests/fixtures/copies-off"
# shellcheck source=portability.sh
source "$REPO_DIR/tests/portability.sh"

fails=0
pass() { printf 'PASS: %s\n' "$1"; }
fail() { printf 'FAIL: %s\n' "$1"; fails=$((fails + 1)); }
scaffold() { printf 'SCAFFOLD-FAILED: %s\n' "$1"; exit 1; }

make_fixtures=""
if [[ "${1:-}" == --fixtures ]]; then
  make_fixtures=1 cases=(off_is_today)
  ENGINE_DIR="$(cd "${2:?--fixtures takes the folder of an engine}" && pwd -P)" || exit 2
elif (( $# > 0 )); then
  cases=("$@")
fi

TMP="$(mktemp -d "${TMPDIR:-/tmp}/copies-launch-test.XXXXXX")" || scaffold "mktemp -d"
# Physical: sandbox.sh resolves every mount source, and /var is a link on macOS.
TMP="$(p_realdir "$TMP")"
[[ -n "$TMP" ]] || scaffold "the temporary folder has no path"
TMP_OWNER="$BASHPID"
trap '[[ "$BASHPID" == "$TMP_OWNER" ]] && { chmod -R u+rwX "${TMP:?}"; rm -rf "${TMP:?}"; } 2>/dev/null' EXIT
# All of it runs in here: git finds no repository above, and a path that came out empty
# leads to nothing of yours.
mkdir "$TMP/here" && cd "$TMP/here" || scaffold "cd"
export GIT_CEILING_DIRECTORIES="$TMP"
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.invalid GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.invalid
# shellcheck source=lib-git-config.sh
source "$REPO_DIR/tests/lib-git-config.sh"
git_config_isolate "$TMP/gitconfig" || scaffold "git configuration"
git config --file "$TMP/gitconfig" init.defaultBranch main
git config --file "$TMP/gitconfig" protocol.file.allow always

# ── The fake docker ──────────────────────────────────────────────────────────
# $FAKE/run         the arguments of the launch's `docker run`, one a line
# $FAKE/containers  what `docker ps` finds
# $FAKE/bad         calls that it refused
# $FAKE/volumes/    the volumes there are (lib-fake-docker-volume.sh)
mkdir "$TMP/bin"
cat > "$TMP/bin/docker" <<FAKE_DOCKER
#!/usr/bin/env bash
FAKE="$TMP/fake"
case "\$1 \${2:-}" in
  'volume '*) exec bash "$REPO_DIR/tests/lib-fake-docker-volume.sh" "\$FAKE/volumes" "\$@" ;;
  'run -it')  shift; printf '%s\n' "\$@" > "\$FAKE/run" ;;
  'ps '*)     cat "\$FAKE/containers" ;;
  'image inspect'|'info '*|'context '*) ;;
  *)          printf '%s\n' "\$*" >> "\$FAKE/bad"; echo "docker: a command nobody knows: \$*" >&2; exit 125 ;;
esac
FAKE_DOCKER
# runme.sh asks gh for a token, and yours is none of this test's business.
printf '#!/bin/sh\nexit 1\n' > "$TMP/bin/gh"
chmod +x "$TMP/bin/docker" "$TMP/bin/gh"

# ── A world: a home with a project and the folders its launches name ─────────

# own <path>: ends the test at one that is empty or not its own. `git -C ""` works in the
# folder a test was started from, which can be the checkout it belongs to.
own() { [[ "$1" == "$TMP"/?* && "$1/" != */../* ]] || scaffold "a path that is not this test's own: [$1]"; }
g() {  # <repository> <git arguments>
  own "$1"
  git -C "$1" "${@:2}" >"$TMP/git.out" 2>&1 || scaffold "git ${*:2} in $1: $(cat "$TMP/git.out")"
}
# repository <folder>: a clone of a bare remote of its own, one commit on main.
REMOTES=0
repository() {
  local remote seed
  own "$1"
  REMOTES=$(( REMOTES + 1 ))
  remote="$TMP/remotes/$REMOTES.git" seed="$TMP/seeds/$REMOTES"
  { git init -q --bare "$remote" && git init -q "$seed"; } 2>/dev/null || scaffold "git init"
  printf '/.ai-containers/\n' > "$seed/.gitignore"
  g "$seed" add .gitignore
  g "$seed" commit -qm first
  g "$seed" push -q "$remote" main
  git clone -q "$remote" "$1" 2>/dev/null || scaffold "git clone to $1"
}
# project <name>: a repository in ~/dev with the engine in .ai-containers, as
# project-init.sh lays it out. All of sandbox.conf is off.
# shellcheck source=../shared-files.sh
source "$ENGINE_DIR/shared-files.sh"
project() {
  local dir="$DEV/$1/.ai-containers" f
  repository "$DEV/$1"
  mkdir "$dir"
  for f in "${AI_CONTAINERS_SHARED_FILES[@]}"; do cp -p "$ENGINE_DIR/$f" "$dir/$f" || scaffold "cp $f"; done
  for f in tools.d services.d; do [[ ! -d "$ENGINE_DIR/$f" ]] || cp -R "$ENGINE_DIR/$f" "$dir/" || scaffold "cp $f"; done
  printf 'nvm-version=\n' > "$dir/sandbox.conf"
  printf 'v0.0.0\n' > "$dir/engine-version"
}
# world: a home with the project bookstore, whose launcher is $LAUNCHER, and beside it in
# $DEV the repositories specs, docs, architecture, ui, lib and app and a folder vault.
HOME_DIR="$TMP/home" DEV="$TMP/home/dev" LAUNCHER="" FAKE="$TMP/fake"
world() {
  local r
  rm -rf "${HOME_DIR:?}" "${FAKE:?}"
  mkdir -p "$FAKE" "$DEV/vault/.obsidian" "$HOME_DIR/.ai-containers"
  LAUNCHER="$DEV/bookstore/.ai-containers"
  : > "$FAKE/containers"
  printf '%064d\n' 0 > "$HOME_DIR/.ai-containers/project-id.key"     # else a new one for each home
  project bookstore
  for r in specs docs architecture ui lib; do repository "$DEV/$r"; done
  # What REPOS can name: lib and tool in a volume each, app as a folder of the host.
  repository "$DEV/app"
  printf '%s\n' "lib|path|$DEV/lib|0|0|volume" 'tool|git|https://example.invalid/tool.git|0|0|volume' \
    "app|path|$DEV/app|0|0|bind" > "$HOME_DIR/.ai-containers/repos.conf"
  for r in lib tool; do
    "$TMP/bin/docker" volume create --label "ai-containers.repo=$r" "ai-containers-repo-$r" >/dev/null || scaffold "the volume of $r"
  done
}

# launch [NAME=value]… [argument]…: ./sandbox.sh in $LAUNCHER, with these settings and
# nothing of the environment this test runs in. RC is its status, $ERR what it said, $RUN
# the `docker run` it composed, empty where it did not get so far. LC_ALL: with no locale
# set, Homebrew's bash asks macOS for the user's languages, and a fork of it can crash there.
RC=0 ERR="$TMP/err" RUN="$TMP/run"
launch() {
  local -a settings=(HOME="$HOME_DIR" PATH="$TMP/bin:$PATH" TMPDIR="$TMP" TERM=dumb LC_ALL=C
    AI_CONTAINER_GROUP_INIT=clean AI_MACHINE_NAME=machine
    SANDBOX_USER=agent SANDBOX_GROUP=agent SANDBOX_UID=1000 SANDBOX_GID=1000)
  while [[ "${1:-}" =~ ^[A-Z_]+= ]]; do settings+=("$1"); shift; done
  rm -f "${FAKE:?}/run"
  ( cd "$LAUNCHER" && exec env -i "${settings[@]}" "${STARTER:-./sandbox.sh}" "$@" ) >"$TMP/out" 2>"$ERR" </dev/null
  RC=$?
  if [[ -e "$FAKE/run" ]]; then cp "$FAKE/run" "$RUN"; else : > "$RUN"; fi
}
said() { head -c 600 "$ERR" | tr '\n' ' '; }

# ── off_is_today ─────────────────────────────────────────────────────────────

# With copies off a launch composes the `docker run` it composed before there were any.
# Those of nine launches are kept in tests/fixtures/copies-off/, made with the commit
# before this feature:
#
#   git archive abce1500 | tar -xf - -C DIR && bash tests/test-copies-launch.sh --fixtures DIR
#
# When a launch is changed on purpose, for everybody, make them again with that change in
# DIR, and read `git diff tests/fixtures/copies-off`: it has to show that change alone.
#
# same_every_time: the `docker run` in $RUN, where these stand for what no two launches
# have alike; every other byte is as docker was handed it.
#   PID     the end of the container's name: the launch's process number
#   SLOT    the launch's folder under /var/tmp: its time and process number
#   TMP     this test's temporary folder; and in there, for the folder a launch makes to
#           have its mounts checked (/run/ai-launcher), VERIFY for its name, which holds the
#           process number and a random one, and DISK for its device and inode
same_every_time() {
  local text
  text="$(cat "$RUN")"
  printf '%s\n' "${text//"$TMP"/TMP}" | sed -E \
    -e 's#^((AI_CONTAINER_NAME=)?bookstore-)[0-9]+$#\1PID#' \
    -e 's#^(ai-containers\.tmpslot=|AI_AGENT_TMPDIR=/var/tmp/)[0-9]{6}-[0-9]{6}-[0-9]+$#\1SLOT#' \
    -e 's#^(TMP/home/\.ai-containers/)\.verify-[0-9]+-[0-9]+(:/run/ai-launcher:ro)$#\1VERIFY\2#' \
    -e 's#^(AI_LAUNCHER_ANCHOR=)[0-9]+:[0-9]+$#\1DISK#'
}
nine=(nothing workdir vault specs docs architecture repos extra_mounts all)
nine_launch() {  # <name> [NAME=value]… [argument]…: that launch, with these as well
  local which="$1"; shift
  case "$which" in
    nothing)      launch "$@" open ;;
    workdir)      launch "$@" restricted .. ;;
    vault)        launch VAULT_PATH="$DEV/vault" "$@" restricted .. ;;
    specs)        launch SPECS_PATH='~/dev/specs' "$@" restricted ;;
    docs)         launch DOCS_PATH="$DEV/docs" "$@" restricted .. ;;
    architecture) launch ARCHITECTURE_REPO_PATH="$DEV/architecture:rw" "$@" discovery .. ;;
    repos)        launch REPOS="lib tool:rw" "$@" restricted @app ;;
    extra_mounts) launch EXTRA_MOUNTS="~/dev/ui $DEV/lib:ro $DEV/docs:rw,cached" "$@" restricted .. ;;
    all)          launch VAULT_PATH="$DEV/vault" SPECS_PATH="$DEV/bookstore" DOCS_PATH="$DEV/bookstore" \
                    ARCHITECTURE_REPO_PATH="$DEV/architecture" REPOS="lib tool:rw" EXTRA_MOUNTS="$DEV/ui $DEV/specs:ro" \
                    "$@" open .. ;;
    *) scaffold "no launch $which" ;;
  esac
}
# as_before <name> <how>: the last launch composed what the fixture <name> holds.
as_before() {
  if (( RC != 0 )); then fail "$1, $2: the launch ended with $RC: $(said)"; return; fi
  same_every_time > "$TMP/now"
  if cmp -s "$FIXTURES/$1" "$TMP/now"; then pass "$1, $2: the docker run it was before"
  else fail "$1, $2: another docker run than before: $(diff "$FIXTURES/$1" "$TMP/now" 2>&1 | head -20)"; fi
  if grep -q -e COPIES -e runme "$ERR"; then fail "$1, $2: it speaks of copies: $(said)"; fi
}
case_off_is_today() {
  local which
  world
  for which in "${nine[@]}"; do
    nine_launch "$which"
    if [[ -z "$make_fixtures" ]]; then as_before "$which" "SANDBOX_COPIES unset"; continue; fi
    (( RC == 0 )) || scaffold "the launch $which ended with $RC: $(said)"
    mkdir -p "$FIXTURES" && same_every_time > "$FIXTURES/$which" || scaffold "$FIXTURES/$which"
    pass "$which is written"
  done
  [[ -z "$make_fixtures" ]] || return 0
  nine_launch workdir SANDBOX_COPIES=off; as_before workdir "SANDBOX_COPIES=off"
  nine_launch specs SANDBOX_COPIES=; as_before specs "SANDBOX_COPIES empty"
  nine_launch extra_mounts SANDBOX_COPIES=specs --no-copies; as_before extra_mounts "specs and --no-copies"
  nine_launch all SANDBOX_COPIES=on --no-copies; as_before all "on and --no-copies"
}

# ── What a launch is asked for ───────────────────────────────────────────────

# parsed [NAME=value]… [argument]…: what sandbox.sh takes these for, without a launch. OUT is
# <copies: off, specs or on>|<the set asked for>|<what is left, each in brackets>.
OUT=""
parsed() {
  local -a settings=(HOME="$HOME_DIR" PATH="$TMP/bin:$PATH" LC_ALL=C)
  while [[ "${1:-}" =~ ^[A-Z_]+= ]]; do settings+=("$1"); shift; done
  # shellcheck disable=SC2016  # for the other shell
  OUT="$(cd "$LAUNCHER" && env -i "${settings[@]}" bash -c '
    args=("$@"); set --
    source ./sandbox.sh >/dev/null
    _launch_args ${args[@]+"${args[@]}"}; _copies_setting
    printf "%s|%s|" "$_copies_mode" "$_copies_want"
    (( ${#_launch_rest[@]} == 0 )) || printf "[%s]" "${_launch_rest[@]}"' _ "$@" 2>&1)" || OUT="status $?: $OUT"
}
takes() {  # <what> <expected> [NAME=value]… [argument]…
  parsed "${@:3}"
  if [[ "$OUT" == "$2" ]]; then pass "$1"; else fail "$1: expected $2, got $OUT"; fi
}
# refused <what> <text it says>…: the last launch ended before docker was asked to run
# anything, and said each of these.
refused() {
  local text
  if (( RC == 0 )) || [[ -s "$RUN" ]]; then fail "$1: it was launched (status $RC): $(said)"; return; fi
  for text in "${@:2}"; do
    grep -qF -e "$text" "$ERR" || { fail "$1: it does not say \"$text\": $(said)"; return; }
  done
  pass "$1"
}
# asked <what> <SANDBOX_COPIES> [<set>]: the last launch was to work in copies as said here,
# and did not start in the originals as if they were copies.
# Task 6 of docs/superpowers/plans/2026-12-26-container-copies.md puts what that launch
# mounts in place of this check, as it puts the copies in place of _copies_not_yet.
asked() {
  refused "$1" "to work in copies (SANDBOX_COPIES=$2${3:+, --copy $3})"
}

case_args() {
  local number word
  world
  takes "--copy before the mode" "off|3|[restricted][..]" --copy 3 restricted ..
  takes "--copy between the two" "off|3|[restricted][..]" restricted --copy 3 ..
  takes "--copy=3 after them" "off|3|[restricted][..]" restricted .. --copy=3
  takes "--copy new" "off|new|" --copy new
  takes "--copy and a setting" "specs|12|[open]" SANDBOX_COPIES=specs open --copy 12
  takes "--no-copies, and a folder with a space" "off||[open][../a b]" SANDBOX_COPIES=on open --no-copies "../a b"
  takes "no argument" "off||"

  launch restricted .. --copy;               refused "--copy with nothing behind it" "--copy needs"
  launch --copy= restricted ..;              refused "--copy= with nothing behind it" "--copy needs"
  launch --copy restricted ..;               refused "--copy with the mode behind it" "it was given: restricted"
  for number in 0 03 3x -1 1234567 NEW; do
    launch restricted .. --copy "$number";   refused "--copy $number" "the number of a set, or new; it was given: $number"
  done
  launch restricted .. --copy $'\e]0;x\a'; refused "--copy with control characters" "it was given: ?]0;x?"
  launch restricted .. --copy 3 --no-copies; refused "--copy and --no-copies" "--copy and --no-copies"
  launch --no-copies restricted .. --copy=3; refused "--no-copies and --copy" "--copy and --no-copies"
  launch restricted .. --x;                  refused "an unknown option behind the working directory" "unknown option: --x"
  launch --copies restricted ..;             refused "an unknown option before the mode" "unknown option: --copies"
  launch $'--\e]0;x\a' restricted ..;        refused "an unknown option with control characters" "unknown option: --?]0;x?"

  takes "--copy twice, the same" "off|3|[open]" --copy 3 open --copy=3
  launch restricted --copy 3 .. --copy 4;    refused "--copy twice, and not the same" "3 and 4"

  # A web page or a text field makes one long dash of two; none of these is an option.
  for word in -copy -no-copies —copy –no-copies ‐copy −copy -h; do
    launch restricted .. "$word" 3;          refused "$word behind the working directory" "unknown option: $word"
  done
  launch SANDBOX_COPIES=on restricted .. -no-copies
  refused "one such word alone" "unknown option: -no-copies"
  launch restricted .. copy $'3\e]0;x\a'
  as_before workdir "with words behind the working directory"
  if grep -q '^WARNING: .*: copy 3?]0;x?$' "$ERR"; then pass "and a line names them"; else fail "a line names them: $(said)"; fi
  for word in SANDBOX_COPIES=on SANDBOX_COPIES=specs --copy=3 --no-copies; do
    launch "$word" restricted .. copy 3;     refused "$word and words behind the working directory" "ERROR: nothing is read behind the working directory" ": copy 3"
  done

  launch restricted --copy 3 ..;             asked "--copy 3 where copies are off" off 3
  for word in "restricted .." "--copy" "--copy 3 --no-copies"; do
    # shellcheck disable=SC2086  # several arguments
    launch $word --version
    if (( RC == 0 )) && [[ ! -s "$RUN" ]] && grep -q v0.0.0 "$TMP/out"; then pass "--version answers behind $word"
    else fail "--version answers behind $word (status $RC): $(said)"; fi
  done
  launch restricted .. --help
  if (( RC == 0 )) && [[ ! -s "$RUN" ]] && grep -q -e '--copy <n>' "$TMP/out" && grep -q -e '--no-copies' "$TMP/out" && grep -q SANDBOX_COPIES "$TMP/out"
  then pass "--help names them"; else fail "--help names them (status $RC)"; fi
}

case_settings() {
  world
  launch SANDBOX_COPIES=specs restricted ..;       asked "SANDBOX_COPIES=specs" specs
  launch SANDBOX_COPIES=on restricted .. --copy 3; asked "SANDBOX_COPIES=on --copy 3" on 3
  printf 'SANDBOX_COPIES=specs\n' > "$LAUNCHER/sandbox.local.env"
  takes "sandbox.local.env" "specs||"
  takes "the shell wins over it" "off||" SANDBOX_COPIES=off
  printf 'SANDBOX_MODE=open\n' >> "$LAUNCHER/sandbox.local.env"
  launch; asked "sandbox.local.env, mode and all" specs
  launch --no-copies
  if (( RC == 0 )) && grep -qx DEV_CONTAINER_MODE=open "$RUN"; then pass "--no-copies alone, with the mode of the file"
  else fail "--no-copies alone, with the mode of the file (status $RC): $(said)"; fi
}

case_bad_value() {
  world
  launch SANDBOX_COPIES=yes restricted ..
  refused "SANDBOX_COPIES=yes" "SANDBOX_COPIES is yes" "off  " "specs  " "on  "
  launch SANDBOX_COPIES=ON restricted ..;       refused "SANDBOX_COPIES=ON" "SANDBOX_COPIES is ON"
  launch SANDBOX_COPIES=yes restricted .. --no-copies
  refused "a wrong value, whatever --no-copies says" "SANDBOX_COPIES is yes"
  launch SANDBOX_COPIES=$'\e]0;x\a' restricted ..; refused "a value with control characters" "SANDBOX_COPIES is ?]0;x?"
  launch SANDBOX_COPIES=yes --version
  if (( RC == 0 )) && grep -q v0.0.0 "$TMP/out"; then pass "--version answers all the same"; else fail "--version answers all the same (status $RC): $(said)"; fi
}

# ── The mark :copy ───────────────────────────────────────────────────────────

case_mark_when_off() {
  local mark
  world
  launch EXTRA_MOUNTS="~/dev/ui:rw $DEV/lib:ro" restricted ..
  same_every_time > "$TMP/unmarked"
  launch EXTRA_MOUNTS="~/dev/ui:copy $DEV/lib:ro" restricted ..
  if (( RC == 0 )) && [[ "$(same_every_time)" == "$(cat "$TMP/unmarked")" ]] && grep -qxF "$DEV/ui:/workspace/ui:rw" "$RUN"
  then pass "a marked entry is mounted read-write, and nothing else is different"
  else fail "a marked entry is mounted read-write (status $RC): $(said) $(same_every_time | diff "$TMP/unmarked" - | head)"; fi
  if [[ "$(grep -c '^COPIES: .*:copy' "$ERR")" == 1 ]] && grep -qF 'COPIES: the mark in ~/dev/ui:copy has no effect' "$ERR"
  then pass "and one line says that the mark had no effect"; else fail "one line says that the mark had no effect: $(said)"; fi

  launch SANDBOX_COPIES=on EXTRA_MOUNTS="$DEV/ui:copy" restricted .. --no-copies
  if (( RC == 0 )) && grep -qF "COPIES: the mark in $DEV/ui:copy has no effect" "$ERR"; then pass "nor has it with --no-copies"
  else fail "nor has it with --no-copies (status $RC): $(said)"; fi

  for mark in copy,ro ro,copy copy,rw; do
    launch EXTRA_MOUNTS="$DEV/ui:$mark" restricted ..
    refused ":$mark" "$DEV/ui:$mark" "copy stands alone"
  done

  # Nothing is said to be mounted where the launch then ends.
  mkdir -p "$DEV/more/ui"
  launch EXTRA_MOUNTS="$DEV/gone:copy" restricted ..; refused "a marked folder that is not there" "does not exist: $DEV/gone"
  if grep -q COPIES "$ERR"; then fail "and it is not said to be mounted: $(said)"; else pass "and it is not said to be mounted"; fi
  launch EXTRA_MOUNTS="$DEV/ui $DEV/more/ui:copy" restricted ..; refused "a marked folder whose name is taken" "name 'ui' (EXTRA_MOUNTS) collides"
  if grep -q COPIES "$ERR"; then fail "nor is that one: $(said)"; else pass "nor is that one"; fi
  launch EXTRA_MOUNTS="$DEV/"$'gone\e]0;x\a' restricted ..; refused "a missing folder with control characters" "does not exist: $DEV/gone?]0;x?"

  # A folder whose own name ends in :copy, alone and beside one without it.
  mkdir "$DEV/odd:copy" "$DEV/"$'bad\e]0;x\a'
  launch EXTRA_MOUNTS="$DEV/odd:copy" restricted ..
  refused "a folder whose name ends so" "does not exist: $DEV/odd" "$DEV/odd:copy:rw"
  mkdir "$DEV/odd"
  launch EXTRA_MOUNTS="$DEV/odd:copy" restricted ..
  if (( RC == 0 )) && grep -qxF "$DEV/odd:/workspace/odd:rw" "$RUN" && grep -qF "$DEV/odd:copy:rw" "$ERR"; then pass "beside one without it, the way to mount it is said"
  else fail "beside one without it, the way to mount it is said (status $RC): $(said)"; fi
  launch EXTRA_MOUNTS="$DEV/odd:copy:rw" restricted ..
  if (( RC == 0 )) && grep -qF "$DEV/odd:copy" "$RUN" && ! grep -q -e COPIES -e odd:copy:rw "$ERR"; then pass "a folder whose name ends so is mounted with its mode behind it"
  else fail "a folder whose name ends so (status $RC): $(said)"; fi
  launch EXTRA_MOUNTS="$DEV/"$'bad\e]0;x\a:copy' restricted ..
  if grep -q 'COPIES: the mark in .*/bad?]0;x?:copy' "$ERR"; then pass "control characters of a marked name are not printed"
  else fail "control characters of a marked name: $(said | od -c | head -20)"; fi

  # Only an EXTRA_MOUNTS entry can carry it.
  launch DOCS_PATH="$DEV/docs:copy" restricted ..
  if ! grep -q COPIES "$ERR" && ! grep -q /workspace/docs "$RUN"; then pass "DOCS_PATH takes no mark"; else fail "DOCS_PATH takes no mark: $(said)"; fi
  launch REPOS="lib:copy" restricted ..; refused "nor does REPOS" "invalid mode 'copy'"
}

# ── A runme.sh that hands nothing on ─────────────────────────────────────────

# runme <template> <project>: its runme.sh as that launcher template has it, with a
# build.sh that builds nothing; launch starts it from now on.
STARTER=""
runme() {
  local text
  LAUNCHER="$DEV/$2/.ai-containers"
  text="$(cat "$ENGINE_DIR/launcher-templates/$1.tmpl")" || scaffold "no launcher template $1"
  rm -f "$LAUNCHER/build.sh"
  printf '%s\n' "${text//@@PROJECT_NAME@@/"$2"}" > "$LAUNCHER/runme.sh"
  printf '#!/bin/sh\n' > "$LAUNCHER/build.sh"
  chmod +x "$LAUNCHER/runme.sh" "$LAUNCHER/build.sh"
  STARTER=./runme.sh
}
# noted, not_noted <what>: whether the last launch said that this runme.sh hands nothing on.
noted() { if grep -q 'hands no arguments on' "$ERR"; then pass "$1"; else fail "$1: nothing is said: $(said)"; fi; }
not_noted() { if grep -q 'hands no arguments on' "$ERR"; then fail "$1: $(said)"; else pass "$1"; fi; }
case_old_runme() {
  local newest=1 name="Bücher & 'mehr'" line form
  world
  project "$name"
  mkdir "$DEV/a b"
  runme 1 "$name"
  launch SANDBOX_MODE=restricted SANDBOX_WORKDIR=..
  if (( RC == 0 )) && [[ -s "$RUN" ]]; then not_noted "template 1, copies off: it is launched, and nothing is said"
  else fail "template 1, copies off (status $RC): $(said)"; fi

  for form in generated synced; do
    # An earlier sync wrote ./sandbox.sh for ./runme.sh, in comments too, and put a line in.
    [[ "$form" == generated ]] || { awk '{ gsub(/\.\/runme\.sh/, "./sandbox.sh"); print } $0 == "set -euo pipefail" { print "unset CDPATH" }' "$LAUNCHER/runme.sh" > "$TMP/synced" \
      && cat "$TMP/synced" > "$LAUNCHER/runme.sh"; } || scaffold "template 1 as synced"
    launch SANDBOX_MODE=restricted SANDBOX_WORKDIR="$DEV/a b" SANDBOX_COPIES=on
    asked "template 1, $form: SANDBOX_COPIES=on ./runme.sh gets there" on
    noted "template 1, $form: and it is said"
    line="$(sed -n "s/^ *Give them to sandbox.sh instead, for example: //p" "$ERR")"
    if [[ "$line" == *" && ./sandbox.sh --copy 3 restricted $DEV/a\\ b" ]]; then pass "template 1, $form: with the line to use"
    else fail "template 1, $form: with the line to use: $(said)"; fi
    # As it is printed, from another folder and with no setting beside it.
    STARTER=bash launch -c "cd / && ${line:-false}"
    asked "template 1, $form: that line does what it says" off 3
    not_noted "template 1, $form: who gave --copy is not told"
  done
  STARTER=bash launch SANDBOX_COPIES=on -c 'cd .. && .ai-containers/sandbox.sh restricted .'
  asked "sandbox.sh by hand, from elsewhere" on
  not_noted "who does that does not use template 1, and is not told"

  # An edited one can hold settings that a line for sandbox.sh would lose, so it is to be mended.
  edited() { printf '#!/usr/bin/env bash\ncd "$(dirname "$0")"\nexport SANDBOX_COPIES=on\n%s\n' "$1" > "$LAUNCHER/runme.sh"; }
  # shellcheck disable=SC2016  # the text of a script, here and below
  edited '#./sandbox.sh "$@"
./sandbox.sh restricted ..'
  launch; noted "an edited runme.sh that hands nothing on"
  line="$(sed -n 's/^ *Put "$@" behind its call of sandbox.sh, as in: //p' "$ERR")"
  if [[ -n "$line" ]] && ! grep -q 'cd ' "$ERR"; then pass "and how to mend it is said"; else fail "how to mend it is said: $(said)"; fi
  edited "${line:-false}"
  launch --copy 3; asked "mended as it says, it hands --copy on" on 3
  launch; not_noted "and nothing more is said"
  while IFS= read -r line; do
    edited "$line"; launch; noted "nothing handed on: $line"
  done <<'DROPS'
./sandbox.sh restricted .. # "$@"
build() { ./build.sh "$@"; }; build; ./sandbox.sh restricted "$PWD/.."
./sandbox.sh restricted "$1"
DROPS
  while IFS= read -r line; do
    edited "${line//|/$'\n'}"; launch
    asked "it is launched: $line" on
    not_noted "handed on: $line"
  done <<'HANDS_ON'
if (( $# )); then ./sandbox.sh "$@"; else ./sandbox.sh restricted ..; fi
args=(restricted .. "$@")|exec ./sandbox.sh "${args[@]}"
./sandbox.sh restricted .. \|  "${@}"
HANDS_ON

  while [[ -f "$ENGINE_DIR/launcher-templates/$(( newest + 1 )).tmpl" ]]; do newest=$(( newest + 1 )); done
  for (( ; newest > 1; newest-- )); do
    runme "$newest" "$name"
    launch SANDBOX_MODE=restricted SANDBOX_WORKDIR=.. SANDBOX_COPIES=on --copy 3
    asked "template $newest hands --copy on" on 3
    launch SANDBOX_MODE=restricted SANDBOX_WORKDIR=.. SANDBOX_COPIES=on
    not_noted "template $newest is not taken for an old one"
  done
}

for c in "${cases[@]}"; do
  declare -F "case_$c" >/dev/null || scaffold "no case $c"
  STARTER=""
  "case_$c"
  [[ ! -e "$FAKE/bad" ]] || fail "$c: docker was asked for what the fake does not know: $(sort -u "$FAKE/bad")"
done
printf '\n%d failure(s)\n' "$fails"
exit "$(( fails > 0 ))"
