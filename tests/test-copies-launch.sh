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
#
# Copies are made without copy-wall.sh, which has a test of its own. TEST_COPIES_WALL=on makes
# them inside: on a Mac, or with a real docker, which the fake one then asks for that alone.
set -uo pipefail
# Hermetic: the developer's own pointers must not reach a launch — sandbox.sh
# mounts them writable and writes into the git repositories it protects there.
unset SANDBOX_COPIES VAULT_PATH SPECS_PATH DOCS_PATH ARCHITECTURE_REPO_PATH EXTRA_MOUNTS REPOS SANDBOX_ENV_FILE SANDBOX_WORKDIR

REAL_DOCKER=""; [[ -z "${TEST_COPIES_WALL:-}" || "$OSTYPE" == darwin* ]] || REAL_DOCKER="$(command -v docker)"

cases=(off_is_today args settings minutes bad_value another_user mark_when_off old_runme
  on specs_only label_and_name record_until_the_end free_again moved_by_hand
  one_copy_for_two_names marked_mount marked_and_specs shared_with_a_line wanted_a_copy another_repository not_named many_with_work no_origin_again nothing_there launcher_apart pointer_not_to_volume
  copy_turns_on link_on_the_way turned_meanwhile parent_mounted copies_exposed copies_of_others planted_launcher own_launcher git_internals
  for_container mounted_over read_only_copy mounts_file own_settings locked links_left settings_first refused_makes_nothing windows_drive messages work_left work_mend seed_image in_a_copy says_it_is_at_work terminal_gone ctrl_c
  vol_workdir vol_marked vol_specs vol_same_source vol_pointers vol_bound vol_with_folders vol_by_number vol_not_made vol_settings vol_gone vol_programs)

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
# On a Mac a launch locks files of a copy, and one that was killed leaves them so.
unlocked() { [[ "$OSTYPE" != darwin* || ! -e "${1:?}" ]] || /usr/bin/chflags -R nouchg "$1" 2>/dev/null; }
trap '[[ "$BASHPID" == "$TMP_OWNER" ]] && { unlocked "${TMP:?}"; chmod -R u+rwX "${TMP:?}"; rm -rf "${TMP:?}"; } 2>/dev/null' EXIT
# All of it runs in here: git finds no repository above, and a path that came out empty
# leads to nothing of yours.
mkdir "$TMP/here" && cd "$TMP/here" || scaffold "cd"
export GIT_CEILING_DIRECTORIES="$TMP"
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.invalid GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.invalid
# shellcheck source=lib-git-config.sh
source "$REPO_DIR/tests/lib-git-config.sh"
# shellcheck source=lib-copies.sh
source "$REPO_DIR/tests/lib-copies.sh"
git_config_isolate "$TMP/gitconfig" || scaffold "git configuration"
git config --file "$TMP/gitconfig" init.defaultBranch main
# After a commit git tidies up in the background, and a .git that changes then looks like somebody's work.
git config --file "$TMP/gitconfig" maintenance.auto false
git config --file "$TMP/gitconfig" gc.auto 0
git config --file "$TMP/gitconfig" protocol.file.allow always

# ── The fake docker ──────────────────────────────────────────────────────────
# $FAKE/run         the arguments of the launch's `docker run`, one a line
# $FAKE/containers  what `docker ps` finds
# $FAKE/sets        the same, asked for sets of copies: <label>|<owner>|<name>
# $FAKE/asked       a script that runs once it has answered that
# $FAKE/state       what `docker ps -a` says of the container; `running` once it is asked to
#                   run one, but where $FAKE/slow is there. $FAKE/hangs: it does not answer.
#                   $FAKE/detached: `docker run` ends with its session, and the container goes on
# $FAKE/session     a script that runs while the container does, as its agent; its status is
#                   the container's
# $FAKE/looks       a line for each look at a set (copies_judge), written before
# $FAKE/look        a script that runs in such a look, before copy-judge.sh
# $FAKE/no-image, $FAKE/no-seed, $FAKE/build-fails   switches: there is no image, not the one
#                   to look at sets in, and that one cannot be built
# $FAKE/build-slow  building takes long, and a Ctrl-C ends it with the status in there
# $FAKE/dead        docker does not answer any more, whatever it is asked
# $FAKE/built       a line for each time that was built: before or after the docker run
# $FAKE/bad         calls that it refused
# $FAKE/volumes/    the volumes there are (lib-fake-docker-volume.sh)
mkdir "$TMP/bin"
cat > "$TMP/bin/docker" <<FAKE_DOCKER
#!/usr/bin/env bash
FAKE="$TMP/fake" REPO_DIR="$REPO_DIR" REAL_DOCKER="$REAL_DOCKER"
FAKE_DOCKER
cat >> "$TMP/bin/docker" <<'FAKE_DOCKER'
GIVEN=("$@")                     # for the real one, which takes no other form of them
FAKE_CLAIMS="${FAKE%/*}/claims"; source "$REPO_DIR/tests/lib-fake-claim.sh"; fake_claim "$@"      # what stands for a claim on a base volume
source "$REPO_DIR/tests/lib-docker-mounts.sh"; mounts_as_v "$@"; set -- "${MOUNTS_AS_V[@]}"
bad() { printf '%s\n' "$*" >> "$FAKE/bad"; echo "docker: a command nobody knows: $*" >&2; exit 125; }
# mounts <argument>…: what the real one does not take: two mounts at one place, a folder of
# the host that is not there.
mounts() {
  local flag="" a from to
  local -A at=()
  for a in "$@"; do
    case "$flag" in
      -v) from="${a%%:*}" to="${a#*:}"; to="${to%%:*}" ;;
      --mount) from="${a#*source=}" to="${a#*destination=}"; from="${from%%\"*}" to="${to%%\"*}" ;;
      *) flag="$a"; continue ;;
    esac
    flag="$a"
    [[ -z "${at[$to]:-}" ]] || bad "Duplicate mount point: $to"
    at[$to]="$from"
    [[ "$from" != /* || -e "$from" ]] || bad "bind source path does not exist: $from"
  done
  # On a Mac the container knows each mount by when it, or a thing in it, was last changed (sandbox.sh:
  # _launcher_entry). So what the launch does after it has written that down must not change one: here it is
  # compared at the very end, as the container would. Only a Mac has the list.
  local when things thing now
  [[ ! -e "${at[/run/ai-launcher]:-/none}/times" ]] || {
    IFS= read -r -d '' _
    while IFS= read -r -d '' when && IFS= read -r -d '' things && IFS= read -r -d '' to; do
      from="${at[$to]:-/none}" now="$(/usr/bin/stat -f %.9Fc "${at[$to]:-/none}")"
      for thing in ${things//,/ }; do [[ "$now" != "$when" && "$(/usr/bin/stat -f %.9Fc "$from/${thing%=*}" 2>/dev/null)" == "${thing#*=}" ]] && now="$when"; done
      [[ "$now" == "$when" ]] || bad "the launch wrote down that $to was last changed at $when, and by now it is $now: $from"
      echo "$to" >> "$FAKE/timed"
    done
  } < "${at[/run/ai-launcher]}/times"
}
# look <argument>…: what copies_judge hands to `docker run`, on this machine: each copy is
# laid out under a folder of its own, where the container has it, and copy-judge.sh looks
# at it there.
look() {
  local vm from to how a rc=0
  local -a args=()
  vm="$(mktemp -d "$FAKE/vm.XXXXXX")" && mkdir "$vm/tmp" || exit 125
  while [[ "$1" == -* ]]; do
    case "$1" in
      --rm|--pull=never|--read-only) shift ;;
      --name|--network|--tmpfs|--memory|--memory-swap|--pids-limit|--user|--entrypoint|--label|-e) shift 2 ;;
      --label) [[ "$2" == ai-containers.judge=* || "$2" == ai-containers.owner=* ]] || bad "a look with a label nobody knows: $2"; shift 2 ;;
      -v)
        IFS=: read -r from to how <<< "$2"; shift 2
        [[ "$how" == ro && -e "$from" ]] || bad "a look with a mount that is not read-only, or of nothing: $from:$to:$how"
        case "$to" in
          /copy-judge.sh) [[ "$from" == */.sets/.asked.*.lists/judge/copy-judge.sh ]] || bad "copy-judge.sh by a path that somebody could put another one at: $from"
            cp "$from" "$vm/copy-judge.sh"; chmod u+w "$vm/copy-judge.sh" ;;
          /walked) mkdir "$vm/walked"           # each with the place of its copy at its end
            for a in "$from"/*.own; do [[ ! -d "$a" ]] || mkdir "$vm/walked/${a##*/}"; done
            for a in "$from"/*.found "$from"/*.later; do
              [[ ! -e "$a" ]] || tr '\n\000' '\001\n' < "$a" | sed "s|^\\(END \\([0-9.]* \\)\\{0,1\\}\\)/workspace/|\\1$vm/workspace/|" | tr '\n\001' '\000\n' > "$vm/walked/${a##*/}"
            done
            for a in "$from"/*.made; do [[ ! -e "$a" ]] || cp "$a" "$vm/walked/"; done ;;
          /walked/*.own) cp -Rp "$from/." "$vm$to/" || exit 125 ;;
          # One in another is at a folder that is there, and hides it.
          /workspace/*/*) [[ -d "$vm$to" ]] || bad "a look with a mount at no folder: $to"; rm -rf "${vm:?}$to"; cp -Rp "$from" "$vm$to" || exit 125 ;;
          /workspace/*) mkdir -p "$vm${to%/*}" && cp -Rp "$from" "$vm$to" || exit 125 ;;
          *) bad "a look with a mount nobody knows: $from:$to" ;;
        esac ;;
      *) bad "a look with an option nobody knows: $1" ;;
    esac
  done
  [[ "$1 $2" == 'ai-containers-seed -k' ]] || bad "a look at a set: $*"
  shift 4                                                  # the image, -k 2 <seconds>
  for a in "$@"; do
    a="${a//\/copy-judge.sh/"$vm/copy-judge.sh"}"
    [[ "$a" != /workspace/* && "$a" != /walked/* ]] || a="$vm$a"
    args+=("$a")
  done
  [[ ! -e "$FAKE/look" ]] || bash "$FAKE/look" || exit
  TMPDIR="$vm/tmp" "${args[@]}" || rc=$?
  chmod -R u+rwX "${vm:?}"; rm -rf "${vm:?}"
  exit "$rc"
}
[[ ! -e "$FAKE/dead" ]] || exec sleep 300
if [[ -n "$REAL_DOCKER" ]]; then
  case "$*" in *[\ /]ai-containers-copying-*|'version --format '*|'context inspect '*|'info --format {{.DockerRootDir}}'*|'image inspect --format {{.Id}} '*|'ps --filter label=ai-containers.copying='*) exec "$REAL_DOCKER" "${GIVEN[@]}" ;; esac
fi
case "$1 ${2:-}" in
  'volume '*) exec bash "$REPO_DIR/tests/lib-fake-docker-volume.sh" "$FAKE/volumes" "$@" ;;
  'run -it')  shift; mounts "$@"; [[ -e "$FAKE/slow" ]] || echo running > "$FAKE/state"
              printf '%s\n' "$@" > "$FAKE/run.new"; mv "$FAKE/run.new" "$FAKE/run"
              rc=0; [[ ! -e "$FAKE/session" ]] || bash "$FAKE/session" || rc=$?
              [[ -e "$FAKE/detached" ]] || rm -f "$FAKE/state"                          # --rm
              exit "$rc" ;;
  'run --rm') [[ "$*" != *:/src:ro* ]] || exit 0             # a working copy (:rwcopy) that is filled
              shift; echo look >> "$FAKE/looks"; look "$@" ;;
  'rm -f') ;;
  'ps -a')    [[ "$*" == *'--filter name=^/'?*'$ --format {{.State}}' ]] || bad "$@"
              echo asked >> "$FAKE/state-asked"
              [[ ! -e "$FAKE/hangs" ]] || exec sleep 20
              cat "$FAKE/state" 2>/dev/null || true ;;     # none: no line, and no error, as the real one
  'ps --all') [[ "$*" == *label=ai-containers.judge* || "$*" == *label=ai-containers.copying* ]] || bad "$@" ;;   # looks and copyings that never ran: none
  'ps '*)     if [[ "$*" != *label=ai-containers.copyset* ]]; then cat "$FAKE/containers"
              else cat "$FAKE/sets"; [[ ! -e "$FAKE/asked" ]] || { bash "$FAKE/asked"; rm "$FAKE/asked"; }; fi ;;
  'image inspect')
    if [[ -e "$FAKE/no-image" || ( "$3" == ai-containers-seed && -e "$FAKE/no-seed" ) ]]; then echo "Error: No such image: $3" >&2; exit 1; fi ;;
  'build -t')
    [[ "$3" == ai-containers-seed ]] || bad "$@"
    if [[ -e "$FAKE/run" ]]; then echo after; else echo before; fi >> "$FAKE/built"
    # As the real client does: it catches a Ctrl-C, and ends with a status of its own.
    [[ ! -s "$FAKE/build-slow" ]] || { trap "exit $(cat "$FAKE/build-slow")" INT; : > "$FAKE/building"; sleep 20 & wait; }
    [[ ! -e "$FAKE/build-fails" ]] || { echo 'no network' >&2; exit 1; }
    rm -f "$FAKE/no-seed" ;;
  'info '*|'context '*) [[ "$*" != *'{{.ID}}'* ]] || cat "$FAKE/id" 2>/dev/null || echo this-docker ;;
  *) bad "$@" ;;
esac
FAKE_DOCKER
# runme.sh asks gh for a token, and yours is none of this test's business.
printf '#!/bin/sh\nexit 1\n' > "$TMP/bin/gh"
# A copy belongs to whoever launches, and the agent has to be that user. Root's never is, since the launcher
# refuses that, so as root the launches are told that user 1000 makes them. $FAKE/uid: another one for a case.
AGENT="$(id -u)" AGENTS="$(id -g)"
if [[ "$AGENT" == 0 || "$AGENTS" == 0 ]]; then AGENT=1000 AGENTS=1000; fi
printf '#!/bin/sh\ncase "$*" in -u) if [ -s "%s" ]; then cat "%s"; else echo %s; fi; exit ;; -g) echo %s; exit ;; esac\nexec %s "$@"\n' \
  "$TMP/fake/uid" "$TMP/fake/uid" "$AGENT" "$AGENTS" "$(command -v id)" > "$TMP/bin/id"
chmod +x "$TMP/bin/docker" "$TMP/bin/gh" "$TMP/bin/id"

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
  unlocked "$HOME_DIR"
  rm -rf "${HOME_DIR:?}" "${FAKE:?}"
  mkdir -p "$FAKE" "$DEV/vault/.obsidian" "$HOME_DIR/.ai-containers"
  LAUNCHER="$DEV/bookstore/.ai-containers"
  : > "$FAKE/containers"; : > "$FAKE/sets"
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
# is_setting <text>: NAME=value. The letters one by one: a regular expression's A to Z has no I in
# Turkish.
is_setting() { [[ "$1" == ?*=* && "${1%%=*}" != *[!ABCDEFGHIJKLMNOPQRSTUVWXYZ_]* ]]; }
launcher() {  # the process of a launch: this shell becomes it
  # In the language this test is run in: a user's machine has one.
  local -a settings=(HOME="$HOME_DIR" PATH="$TMP/bin:$PATH" TMPDIR="$TMP" TERM=dumb LC_ALL="${LC_ALL:-C}"
    AI_CONTAINER_GROUP_INIT=clean AI_MACHINE_NAME=machine SANDBOX_COPIES_WALL="${TEST_COPIES_WALL:-off}"
    SANDBOX_GIT_LOCK=off   # the lock in your own folders on a Mac is tests/test-mac-git-lock.sh's, but for case_locked
    SANDBOX_USER=agent SANDBOX_GROUP=agent SANDBOX_UID="$AGENT" SANDBOX_GID="$AGENTS")
  while is_setting "${1:-}"; do settings+=("$1"); shift; done
  cd "$LAUNCHER" && exec ${sigpre[@]+"${sigpre[@]}"} env -i "${settings[@]}" "${STARTER:-./sandbox.sh}" "$@"
}
launch() {
  rm -f "${FAKE:?}/run"
  ( launcher "$@" ) >"$TMP/out" 2>"$ERR" </dev/null
  RC=$?
  if [[ -e "$FAKE/run" ]]; then cp "$FAKE/run" "$RUN"; else : > "$RUN"; fi
}
said() { head -c "${1:-900}" "$ERR" | tr '\n' ' '; }

# start <file> [NAME=value]… [argument]…: a launch that goes on beside this test, in a
# process group of its own as at a terminal, once it or what it runs has made <file> in $FAKE,
# or with said:<text>, once it has said that.
# STARTED is its process. Its docker run is in $FAKE/run; ends waits for it.
STARTED="" sigpre=()
# A signal that this test was started to ignore no bash can trap; GNU's env can undo that.
if env --default-signal=INT true 2>/dev/null; then sigpre=(env '--default-signal=INT,TERM,HUP'); fi
start() {
  local i text="" file="$FAKE/$1"
  if [[ "$1" == said:* ]]; then text="${1#said:}" file="$FAKE/none"; elif [[ "$1" == /* ]]; then file="$1"; fi
  shift
  rm -f "${FAKE:?}/run" "${file:?}"
  set -m
  launcher "$@" >"$TMP/out" 2>"$ERR" </dev/null &
  STARTED=$!
  set +m
  for (( i = 0; i < 1200; i++ )); do
    [[ ! -e "$file" ]] || return 0
    [[ -z "$text" ]] || ! grep -qF -e "$text" "$ERR" || return 0
    running || break
    sleep 0.05
  done
  fail "SCAFFOLD: the launch did not get as far as ${text:-${file##*/}}: $(said)"
  signal KILL; wait "$STARTED" 2>/dev/null                    # its home goes with the next world
  return 1
}
running() { [[ $'\n'"$(jobs -pr)"$'\n' == *$'\n'"$STARTED"$'\n'* ]]; }
# signal <name>: to the whole group of the launch that start began, as a terminal does it, and
# only while that is still this shell's own: a number that was kept can be anybody's.
signal() { ! running || kill "-$1" -- "-$STARTED"; }
ends() {  # RC is its status; it is ended after a minute
  local i
  for (( i = 0; i < 1200; i++ )); do running || break; sleep 0.05; done
  (( i < 1200 )) || { signal KILL; fail "SCAFFOLD: the launch did not come to an end: $(said)"; }
  wait "$STARTED" 2>/dev/null; RC=$?
  if [[ -e "$FAKE/run" ]]; then cp "$FAKE/run" "$RUN"; else : > "$RUN"; fi
}

# in_the_launcher <function text>: from here on this project's sandbox.sh has it in the place
# of its own.
in_the_launcher() {
  local engine
  engine="$(cat "$LAUNCHER/sandbox.sh")"
  printf '%s\n' "${engine/$'\ncommand="${1:-'/$'\n'"$1"$'\ncommand="${1:-'}" > "$LAUNCHER/sandbox.sh"
  grep -qF -e "$1" "$LAUNCHER/sandbox.sh" || scaffold "a launcher with another ${1%%(*}"
}

# ── What a launch mounted ────────────────────────────────────────────────────

SETS="$HOME_DIR/ai-containers-copies"
NEWER=@needs-a-newer-ai-containers                          # beside the copies of a set, for older launchers
copies_in() { local f; for f in "$1"/*; do [[ "$f" == */"$NEWER" ]] || printf '%s\n' "${f##*/}"; done; }   # <folder of a set>
has() {  # <what> <line>…: each is an argument of the docker run
  local line what="$1"; shift
  for line in "$@"; do
    grep -qxF -e "$line" "$RUN" \
      || { fail "$what: not in the docker run: $line (status $RC): $(grep -e /workspace -e copyset "$RUN" | head -30 | tr '\n' ' '); said: $(said)"; return; }
  done
  pass "$what"
}
has_not() {  # <what> <text>…: none is anywhere in the docker run, which there was
  local text what="$1"; shift
  [[ -s "$RUN" ]] || { fail "$what: it was not launched (status $RC): $(said)"; return; }
  for text in "$@"; do
    ! grep -qF -e "$text" "$RUN" || { fail "$what: in the docker run: $(grep -F -e "$text" "$RUN" | head -5 | tr '\n' ' ')"; return; }
  done
  pass "$what"
}
# names_no <what> <original>…: no argument names one, nor anything in it. Its launcher folder
# is where the launch itself runs, and where the agent's output directories are.
names_no() {
  local original line what="$1"; shift
  [[ -s "$RUN" ]] || { fail "$what: it was not launched (status $RC): $(said)"; return; }
  for original in "$@"; do
    while IFS= read -r line; do
      line="${line//"$original/.ai-containers"/}"
      [[ "$line" != *"$original"* ]] || { fail "$what: the docker run names $original: $line"; return; }
    done < "$RUN"
  done
  pass "$what"
}
# mark, unchanged <what> <original>…: nothing in there was written, made or removed since
# mark, by the change time, which nobody can set back.
mark() { : > "$TMP/marked"; sleep 0.05; }
unchanged() {
  local original found what="$1"; shift
  for original in "$@"; do
    found="$(find "$original" -path "$original/.ai-containers" -prune -o -cnewer "$TMP/marked" -print | head -5)"
    [[ -z "$found" ]] || { fail "$what: changed: $found"; return; }
  done
  pass "$what"
}
says() {  # <what> <line>…: each is a whole line of what the launch said
  local line what="$1"; shift
  for line in "$@"; do grep -qxF -e "$line" "$ERR" || { fail "$what: not said: [$line], but: $(said 2000)"; return; }; done
  pass "$what"
}
is() { if [[ "$2" == "$3" ]]; then pass "$1"; else fail "$1: expected [$2], got [$3] (status $RC): $(said)"; fi; }  # <what> <expected> <got>
# held <project's folder>: the sets that a launch which still runs has, on one line.
held() {
  local record pid
  for record in "$SETS/$1"/.sets/[1-9]*/launch; do
    [[ -e "$record" ]] || continue
    read -r pid _ < "$record"
    ! kill -0 "$pid" 2>/dev/null || { record="${record%/launch}"; printf '%s ' "${record##*/}"; }
  done
}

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
  # FETCH_HEAD has a mount of its own only on a disk that tells names apart by their case
  # (tests/test-git-internals-ro-links.sh, G356), and the container is told the inode of the manifest on a Mac alone
  # (tests/test-launcher-dir-ro.sh, T43b).
  printf '%s\n' "${text//"$TMP"/TMP}" | awk '/\/FETCH_HEAD:/ || /^AI_LAUNCHER_LIST=[0-9]+$/ { held = ""; next } held != "" { print held } { held = $0 } END { if (held != "") print held }' | sed -E \
    -e 's#^((AI_CONTAINER_NAME=)?bookstore-)[0-9]+$#\1PID#' \
    -e 's#^(ai-containers\.tmpslot=|AI_AGENT_TMPDIR=/var/tmp/)[0-9]{6}-[0-9]{6}-[0-9]+$#\1SLOT#' \
    -e 's#^(TMP/home/\.ai-containers/)\.verify-[0-9]+-[0-9]+(:/run/ai-launcher:ro)$#\1VERIFY\2#' \
    -e 's#^(AI_LAUNCHER_ANCHOR=)[0-9]+:[0-9]+$#\1DISK#' \
    -e "s#^SANDBOX_UID=$AGENT\$#SANDBOX_UID=1000#; s#^SANDBOX_GID=$AGENTS\$#SANDBOX_GID=1000#"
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
  mkdir -p "$SETS/bookstore/1/bookstore" "$SETS/bookstore/.sets/1"
  printf '%s\n' "$LAUNCHER" > "$SETS/bookstore/.sets/project"
  for which in "${nine[@]}"; do nine_launch "$which"; as_before "$which" "beside sets that are there"; done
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
  while is_setting "${1:-}"; do settings+=("$1"); shift; done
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
# and did not start in the originals as if they were copies. A set that is asked for by its
# number is not there, which is said; else the copies of these launches are mounted.
asked() {
  local at
  if [[ -n "${3:-}" ]]; then refused "$1" "there is no set $3"; return; fi
  if [[ "$2" == specs ]]; then at=/workspace/specs; else at="$(grep -A1 -x -e -w "$RUN" | tail -n 1)"; fi
  if [[ ( "$at" == /workspace/?*-1 || "$2" == specs ) && "$(grep -F -e ":$at:rw" "$RUN")" == "$SETS"/*/1/* ]]; then pass "$1"
  else fail "$1: it does not work in copies ($2; status $RC): $(said)"; fi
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

  launch SANDBOX_MODE=open "" .. -copy 3
  refused "a word behind the working directory, the mode from the settings" "unknown option: -copy"
  launch restricted .. "" ""
  as_before workdir "with empty words behind the working directory"
  if grep -q 'behind the working directory' "$ERR"; then fail "and nothing is said of them: $(said)"; else pass "and nothing is said of them"; fi
  launch SANDBOX_COPIES=on restricted .. "";  asked "nor do they stop a launch in copies" on
  launch SANDBOX_COPIES=on restricted .. "" copy
  refused "a word behind an empty one" "ERROR: nothing is read behind the working directory" ": copy"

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
  launch SANDBOX_COPIES=specs SPECS_PATH="$DEV/specs" restricted ..; asked "SANDBOX_COPIES=specs" specs
  launch SANDBOX_COPIES=on restricted .. --copy 3; asked "SANDBOX_COPIES=on --copy 3" on 3
  printf 'SANDBOX_COPIES=specs\n' > "$LAUNCHER/sandbox.local.env"
  takes "sandbox.local.env" "specs||"
  takes "the shell wins over it" "off||" SANDBOX_COPIES=off
  printf 'SANDBOX_MODE=open\n' >> "$LAUNCHER/sandbox.local.env"
  launch SPECS_PATH="$DEV/specs"; asked "sandbox.local.env, mode and all" specs
  launch --no-copies
  if (( RC == 0 )) && grep -qx DEV_CONTAINER_MODE=open "$RUN"; then pass "--no-copies alone, with the mode of the file"
  else fail "--no-copies alone, with the mode of the file (status $RC): $(said)"; fi
  rm "$LAUNCHER/sandbox.local.env"
  printf 'SANDBOX_COPIES=specs\n' > "$LAUNCHER/sandbox.env"
  launch SPECS_PATH="$DEV/specs" restricted ..; asked "sandbox.env" specs
}

# How long a copy may take: from the shell and sandbox.local.env, and never from sandbox.env.
case_minutes() {
  # Its stand-in writes where nothing can from inside the wall.
  [[ -z "${TEST_COPIES_WALL:-}" ]] || { printf 'SKIP: minutes: not with TEST_COPIES_WALL\n'; return 0; }
  local took="$TMP/minutes"
  world
  printf '#!/usr/bin/env bash\nprintf "%%s\\n" "${SANDBOX_COPIES_MINUTES-not set}" > "%s"; echo "ERROR: for some reason" >&2; exit 1\n' "$took" > "$LAUNCHER/copy-make.sh"
  launch SANDBOX_COPIES=on restricted ..; is "minutes: none is set" "not set" "$(cat "$took")"
  launch SANDBOX_COPIES=on SANDBOX_COPIES_MINUTES=90 restricted ..; is "minutes: the shell's" 90 "$(cat "$took")"
  printf 'SANDBOX_COPIES_MINUTES=120\n' > "$LAUNCHER/sandbox.local.env"
  launch SANDBOX_COPIES=on restricted ..; is "minutes: that of sandbox.local.env" 120 "$(cat "$took")"
  launch SANDBOX_COPIES=on SANDBOX_COPIES_MINUTES=90 restricted ..; is "minutes: the shell wins over it" 90 "$(cat "$took")"
  mv "$LAUNCHER/sandbox.local.env" "$LAUNCHER/sandbox.env"
  launch SANDBOX_COPIES=on restricted ..; is "minutes: that of sandbox.env does not count" "not set" "$(cat "$took")"
  if grep -q 'WARNING: ignoring SANDBOX_COPIES_MINUTES=... in ' "$ERR"; then pass "minutes: which is said"; else fail "minutes: which is said: $(said)"; fi
}

case_bad_value() {
  world
  launch SANDBOX_COPIES=yes restricted ..
  refused "SANDBOX_COPIES=yes" "SANDBOX_COPIES is yes" "off  " "specs  " "on  "
  launch SANDBOX_COPIES=ON restricted ..;       refused "SANDBOX_COPIES=ON" "SANDBOX_COPIES is ON"
  launch SANDBOX_COPIES=yes restricted .. --no-copies
  refused "a wrong value, whatever --no-copies says" "SANDBOX_COPIES is yes"
  launch SANDBOX_COPIES=$'\e]0;x\a' restricted ..; refused "a value with control characters" "SANDBOX_COPIES is ?]0;x?"
  launch SANDBOX_COPIES=on SANDBOX_COPIES_WALL=yes restricted ..; refused "SANDBOX_COPIES_WALL=yes" "SANDBOX_COPIES_WALL takes on, off or must; it is: yes"
  launch SANDBOX_COPIES=on SANDBOX_COPIES_MINUTES=2h restricted ..; refused "SANDBOX_COPIES_MINUTES=2h" "SANDBOX_COPIES_MINUTES takes a whole number of minutes from 1 to 1440; it is: 2h"
  launch SANDBOX_COPIES=yes --version
  if (( RC == 0 )) && grep -q v0.0.0 "$TMP/out"; then pass "--version answers all the same"; else fail "--version answers all the same (status $RC): $(said)"; fi
}

# A copy belongs to whoever launches: an agent that is another user could read it, and not write.
case_another_user() {
  world
  local other=$(( AGENT + 1 )) how
  if [[ "$OSTYPE" == darwin* ]]; then
    launch SPECS_PATH="$DEV/specs" SANDBOX_COPIES=on SANDBOX_UID="$other" restricted ..
    is "another_user: on a Mac the file sharing shows each its own, so nothing is refused" "0 bookstore specs" "$RC $(copies_in "$SETS/bookstore/1" | tr '\n' ' ' | sed 's/ $//')"
    return
  fi
  for how in SANDBOX_COPIES=on SANDBOX_COPIES=specs "--copy new"; do
    # shellcheck disable=SC2086,SC2046  # two words
    launch SPECS_PATH="$DEV/specs" SANDBOX_UID="$other" $( [[ "$how" != SANDBOX* ]] || echo "$how" ) restricted .. $( [[ "$how" != --* ]] || echo "$how" )
    refused "another_user: $how: both numbers are named, and what to do" \
      "ERROR: the agent of this launch is user $other (SANDBOX_UID), and you are user $AGENT." "Launch as user $other, or without SANDBOX_UID." "--no-copies"
    is "another_user: $how: before anything is made" "" "$(ls -A "$SETS" 2>/dev/null)"
  done
  launch SANDBOX_COPIES=on SANDBOX_UID="$other" restricted .. --no-copies
  is "another_user: without copies it is launched, as ever" "0 yes" "$RC $(grep -qx "SANDBOX_UID=$other" "$RUN" && echo yes)"
  launch SANDBOX_COPIES=on SANDBOX_UID="0$AGENT" restricted ..
  is "another_user: the same number, written in another way" 0 "$RC"
  # Asked by itself too: what is no number is compared with nothing, for bash would run what stands in it.
  for how in "0+a[\$(touch $TMP/marker; echo 0)]" 1x 12345678901 -1; do
    launch SANDBOX_COPIES=on SANDBOX_UID="$how" restricted ..
    refused "another_user: SANDBOX_UID=${how:0:4}: a launch ends" "SANDBOX_UID/SANDBOX_GID must be numeric ids"
    ( eval "$(sed -n '/^_launch_copies_sure() {$/,/^}$/p' "$ENGINE_DIR/sandbox.sh")"; _git_usable() { :; }; _copied_from=(); export SANDBOX_UID="$how" SANDBOX_GID=1; _launch_copies_sure ) > "$TMP/sure" 2>&1; RC=$?
    is "another_user: SANDBOX_UID=${how:0:4}: and the function does without that" "1 1" "$RC $(grep -c 'SANDBOX_UID/SANDBOX_GID must be numeric ids' "$TMP/sure")"
  done
  is "another_user: nothing of it was run" "" "$(ls "$TMP/marker" 2>/dev/null)"
  world; echo 0 > "$FAKE/uid"
  launch SANDBOX_COPIES=on SANDBOX_UID=1000 SANDBOX_GID=1000 restricted ..
  refused "another_user: root is not told to leave it out, for his agent cannot be root" "is user 1000 (SANDBOX_UID), and you are user 0." "Launch as user 1000. Or, for this launch,"
  # What a Mac's launcher does here, as far as this machine can be one.
  world; launch OSTYPE=darwin99 SANDBOX_COPIES=on SANDBOX_UID="$other" restricted ..
  silent_on "another_user: and none of it on a Mac" "(SANDBOX_UID)"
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

  mkdir -p "$DEV/one/"$'bad\e]0;x\a' "$DEV/two/"$'bad\e]0;x\a'
  launch EXTRA_MOUNTS="$DEV/one/"$'bad\e]0;x\a '"$DEV/two/"$'bad\e]0;x\a' restricted ..
  refused "two entries of one odd name" "name 'bad?]0;x?' (EXTRA_MOUNTS) collides with EXTRA_MOUNTS at /workspace/bad?]0;x?"
  launch EXTRA_MOUNTS="$DEV/one/"$'bad\e]0;x\a' restricted "$DEV/two/"$'bad\e]0;x\a'
  refused "and the working directory with an entry" "primary path basename 'bad?]0;x?' collides with EXTRA_MOUNTS at /workspace/bad?]0;x?"

  # Only an EXTRA_MOUNTS entry can carry it.
  launch DOCS_PATH="$DEV/docs:copy" restricted ..
  if ! grep -q COPIES "$ERR" && ! grep -q /workspace/docs "$RUN"; then pass "DOCS_PATH takes no mark"; else fail "DOCS_PATH takes no mark: $(said)"; fi
  launch REPOS="lib:rw" restricted ..; same_every_time > "$TMP/unmarked"
  launch REPOS="lib:copy" restricted ..
  is "a marked entry of REPOS is attached read-write as well, and nothing else is different" "" "$(same_every_time | diff "$TMP/unmarked" -)"
  says "which is said" "COPIES: the mark in lib:copy has no effect while copies are off (SANDBOX_COPIES, --no-copies); it is mounted read-write" \
    "REPO: /workspace/lib  (rw, shared base volume ai-containers-repo-lib)"
  launch REPOS="lib:copied" restricted ..; refused "another word in REPOS" "invalid mode 'copied' (expected :ro, :rw, :copy, or :rwcopy)"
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
noted() { if grep -q 'seems to hand no arguments on' "$ERR"; then pass "$1"; else fail "$1: nothing is said: $(said)"; fi; }
not_noted() { if grep -q 'seems to hand no arguments on' "$ERR"; then fail "$1: $(said)"; else pass "$1"; fi; }
case_old_runme() {
  local newest=1 name="Bücher & 'mehr'" line form
  world
  project "$name"
  repository "$DEV/a b"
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
  line="$(sed -n 's/^ *Mend it once: the call of sandbox.sh in it is to be //p' "$ERR")"
  says "and how to mend it is said" '      Mend it once: the call of sandbox.sh in it is to be ./sandbox.sh "$@"' \
    "      and what stands behind it now goes into sandbox.local.env: SANDBOX_MODE=restricted and SANDBOX_WORKDIR=.."
  form="$(sed -n 's/^ *Until then this works, without what runme.sh sets itself: //p' "$ERR")"
  edited "${line:-false}"
  printf 'SANDBOX_MODE=restricted\nSANDBOX_WORKDIR=..\n' > "$LAUNCHER/sandbox.local.env"
  launch --copy 3; asked "mended as it says, it hands --copy on" on 3
  launch --copy 3 open; asked "and a mode behind it" on 3
  launch; not_noted "and nothing more is said"
  rm "$LAUNCHER/sandbox.local.env"
  STARTER=bash launch -c "cd / && ${form:-false}"; asked "and the line that works until then does so" off 3
  # shellcheck disable=SC2016
  edited 'export SANDBOX_MODE=restricted SANDBOX_WORKDIR=..
./sandbox.sh'
  launch; noted "one that sets the mode itself"; silent_on "and nothing has to go anywhere else" "what stands behind it"
  while IFS= read -r line; do
    edited "${line//|/$'\n'}"; launch; noted "nothing handed on: $line"
  done <<'DROPS'
./sandbox.sh restricted .. # "$@"
build() { ./build.sh "$@"; }; build; ./sandbox.sh restricted "$PWD/.."
./sandbox.sh restricted "$1"
opts=(restricted ..)|./sandbox.sh "${opts[@]}"
S="$PWD/sandbox.sh"|"$S" restricted ..|echo "$@"
a="$*"; ./sandbox.sh restricted ..
DROPS
  while IFS= read -r line; do
    edited "${line//|/$'\n'}"; launch
    asked "it is launched: $line" on
    not_noted "handed on: $line"
  done <<'HANDS_ON'
if (( $# )); then ./sandbox.sh "$@"; else ./sandbox.sh restricted ..; fi
args=(restricted .. "$@")|exec ./sandbox.sh "${args[@]}"
./sandbox.sh restricted .. \|  "${@}"
S="$PWD/sandbox.sh"|"$S" restricted .. "$@"
S="$(cd "$(dirname "$0")" && pwd)/sandbox.sh"|exec "${S}" restricted .. "$@"
./sandbox.sh restricted .. ${1:-} ${2:-}
a="$*"|./sandbox.sh restricted .. $a
args=(restricted ..); args+=("$@"); ./sandbox.sh "${args[@]}"
args=(|  restricted ..|  "$@"|)|./sandbox.sh "${args[@]}"
args=(restricted ..)|for a in "$@"; do args+=("$a"); done|./sandbox.sh "${args[@]}"
args=(restricted ..)|while (( $# )); do args+=("$1"); shift; done|./sandbox.sh "${args[@]}"
HANDS_ON
  runme 1 "$name"
  printf '# \377\000 odd\n' >> "$LAUNCHER/runme.sh"
  launch SANDBOX_MODE=restricted SANDBOX_WORKDIR="$DEV/a b" SANDBOX_COPIES=on
  noted "template 1 with odd bytes in a comment"
  if grep -q 'Give them to sandbox.sh instead' "$ERR" && ! grep -qi -e 'grep' -e 'binary' "$ERR"; then pass "is known all the same, and no tool speaks up"
  else fail "is known all the same, and no tool speaks up: $(said)"; fi

  while [[ -f "$ENGINE_DIR/launcher-templates/$(( newest + 1 )).tmpl" ]]; do newest=$(( newest + 1 )); done
  for (( ; newest > 1; newest-- )); do
    runme "$newest" "$name"
    launch SANDBOX_MODE=restricted SANDBOX_WORKDIR=.. SANDBOX_COPIES=on --copy 3
    asked "template $newest hands --copy on" on 3
    launch SANDBOX_MODE=restricted SANDBOX_WORKDIR=.. SANDBOX_COPIES=on
    not_noted "template $newest is not taken for an old one"
  done
}

# ── A launch in copies ───────────────────────────────────────────────────────

case_on() {
  world; mark
  launch SANDBOX_COPIES=on SPECS_PATH='~/dev/specs' restricted ..
  is "on: it is launched" 0 "$RC"
  has "on: the working directory and the specs are the copies" \
    "$SETS/bookstore/1/bookstore:/workspace/bookstore-1:rw" "$SETS/bookstore/1/specs:/workspace/specs:rw"
  is "on: the container starts in the copy" "-w /workspace/bookstore-1" "$(grep -A1 -x -e -w "$RUN" | tr '\n' ' ' | sed 's/ $//')"
  has "on: the specs keep their place" SPECS_PATH=/workspace/specs
  names_no "on: no argument names an original" "$DEV/bookstore" "$DEV/specs"
  unchanged "on: nothing in the originals changed" "$DEV/bookstore" "$DEV/specs"
  is "on: the container is told where its copies are" "AI_CONTAINER_COPIES=/workspace/specs /workspace/bookstore-1" \
    "$(grep -A1 -e '^AI_CONTAINER_COPIES=' "$RUN" | tr '\n' ' ' | sed 's/ $//')"
  is "on: the copy is a repository of its own, on the default branch" "main $(git -C "$DEV/bookstore" rev-parse main)" \
    "$(git -C "$SETS/bookstore/1/bookstore" rev-parse --abbrev-ref HEAD main | tr '\n' ' ' | cut -d' ' -f1) $(git -C "$SETS/bookstore/1/bookstore" rev-parse main)"
  launch SANDBOX_COPIES=on SPECS_PATH="$DEV/specs" restricted ..
  has "on: the next launch has the same copies" "$SETS/bookstore/1/bookstore:/workspace/bookstore-1:rw" "$SETS/bookstore/1/specs:/workspace/specs:rw"
}

case_specs_only() {
  world
  launch SANDBOX_COPIES=specs SPECS_PATH="$DEV/specs" restricted ..
  has "specs_only: the specs are a copy, the working directory is not" \
    "$SETS/bookstore/1/specs:/workspace/specs:rw" "$DEV/bookstore:/workspace/bookstore:rw" /workspace/bookstore SPECS_PATH=/workspace/specs
  has "specs_only: only the copy is named as one" AI_CONTAINER_COPIES=/workspace/specs
  has_not "specs_only: there is no copy of the working directory" "$SETS/bookstore/1/bookstore" /workspace/bookstore-1
  names_no "specs_only: the original of the specs is not named" "$DEV/specs"
  launch SANDBOX_COPIES=specs restricted ..
  has "specs_only: without specs there is nothing to copy, and the launch is as ever" "$DEV/bookstore:/workspace/bookstore:rw"
  has_not "specs_only: with no set" copyset AI_CONTAINER_COPIES
}

case_label_and_name() {
  local pid name dev="$DEV"
  world
  launch SANDBOX_COPIES=on restricted ..
  has "label_and_name: the label names project and set" --label ai-containers.copyset=bookstore/1
  name="$(sed -n 's/^AI_CONTAINER_NAME=//p' "$RUN")" pid="${name##*-}"
  is "label_and_name: the name holds the set" "bookstore-1-$pid|$name" "$name|$(grep -A1 -x -e --name "$RUN" | tail -n 1)"
  is "label_and_name: and ends in a process number" "" "${pid//[0-9]/}"
  launch SANDBOX_COPIES=on CONTAINER_NAME=mine restricted ..
  has "label_and_name: a name of yours stays, and the label names the set" mine AI_CONTAINER_NAME=mine ai-containers.copyset=bookstore/1

  # Another project of that name, while a container of the first runs.
  printf 'bookstore/1||mine\n' > "$FAKE/sets"
  mkdir -p "$HOME_DIR/other"
  DEV="$HOME_DIR/other"; project bookstore; LAUNCHER="$DEV/bookstore/.ai-containers"
  launch SANDBOX_COPIES=on restricted ..
  is "label_and_name: another project of that name has a folder of its own, and set 1 there" yes \
    "$(grep -qE '^ai-containers\.copyset=bookstore_[0-9]+/1$' "$RUN" && grep -qE "^$SETS/bookstore_[0-9]+/1/bookstore:/workspace/bookstore-1:rw$" "$RUN" && echo yes)"
  DEV="$dev"
}

case_record_until_the_end() {
  world
  # While the container runs, and while what it left is looked at, the set is this launch's.
  printf 'cat "%s"/bookstore/.sets/1/launch > "%s/while-running"; exit 7\n' "$SETS" "$FAKE" > "$FAKE/session"
  printf 'cat "%s"/bookstore/.sets/1/launch > "%s/while-looking"\n' "$SETS" "$FAKE" > "$FAKE/look"
  launch SANDBOX_COPIES=on restricted ..
  is "record_until_the_end: the container's status is the launch's" 7 "$RC"
  is "record_until_the_end: the set is held while the container runs" "$(sed -n 's/^AI_CONTAINER_NAME=bookstore-1-//p' "$RUN")" "$(cut -d' ' -f1 "$FAKE/while-running")"
  is "record_until_the_end: and while it is looked at afterwards" "$(cat "$FAKE/while-running")" "$(cat "$FAKE/while-looking" 2>&1)"
  is "record_until_the_end: then it is given back" "gone" "$([[ -e "$SETS/bookstore/.sets/1/launch" ]] || echo gone)"
  is "record_until_the_end: and what was found is kept" "1" "$(grep -c . "$FAKE/looks")"
  # On a Mac there are locks, and docker is asked once whether the container goes on without docker run.
  is "record_until_the_end: with no word to docker on a container that has ended as it should, but for the locks of a Mac" \
    "$([[ "$OSTYPE" != darwin* ]] || echo asked)" "$(cat "$FAKE/state-asked" 2>/dev/null)"
  rm "$FAKE/session" "$FAKE/look"
}

case_free_again() {
  local git="$SETS/bookstore/1/bookstore/.git"
  world
  launch SANDBOX_COPIES=on SPECS_PATH="$DEV/specs" restricted ..
  is "free_again: the premise, a launch leaves things in the copy's git directory" "commondir config.worktree" \
    "$(cd "$git" && ls commondir config.worktree 2>/dev/null | tr '\n' ' ' | sed 's/ $//')"
  rm "$FAKE/looks"
  launch SANDBOX_COPIES=on SPECS_PATH="$DEV/specs" restricted ..
  has "free_again: a session that changed nothing leaves the set free" ai-containers.copyset=bookstore/1
  is "free_again: which is known without another look, but for the one at the end" 1 "$(grep -c . "$FAKE/looks")"
  rm "$SETS/bookstore/.sets/1/judged"
  launch SANDBOX_COPIES=on SPECS_PATH="$DEV/specs" restricted ..
  has "free_again: also where it is looked at anew" ai-containers.copyset=bookstore/1
  printf 'x\n' > "$SETS/bookstore/1/specs/note.txt"
  launch SANDBOX_COPIES=on SPECS_PATH="$DEV/specs" restricted ..
  has "free_again: one that left a new file does not" ai-containers.copyset=bookstore/2
}

# binds <source>: the places where the container has it, on one line.
binds() { local line; while IFS= read -r line; do [[ "$line" != "$1":* ]] || { line="${line#"$1":}"; printf '%s ' "${line%:*}"; }; done < "$RUN"; }
says_once() {  # <what> <text>
  local n; n="$(grep -cF -e "$2" "$ERR")"
  if [[ "$n" == 1 ]]; then pass "$1"; else fail "$1: said ${n:-0} times: [$2]: $(said 2500)"; fi
}
silent_on() { if grep -qF -e "$2" "$ERR"; then fail "$1: it says: $(grep -F -e "$2" "$ERR" | head -3)"; else pass "$1"; fi; }  # <what> <text>
nothing_made() {  # <what>: no set, and nobody has one
  if [[ -z "$(find "$SETS" -mindepth 2 -maxdepth 2 ! -name .sets 2>/dev/null)" && -z "$(held bookstore)" ]]; then pass "$1"
  else fail "$1: $(find "$SETS" -mindepth 1 -maxdepth 3 | tr '\n' ' ')"; fi
}

# A project whose folder was moved by hand gets new sets under its new name: the first launch
# says where the old ones are, and does nothing about it.
case_moved_by_hand() {
  local gone="is not there any more" tail="If this is the same project, end this container and take them along: ./copies.sh gc here, then ./project.sh mv"
  world
  printf 'echo x > "%s/bookstore/1/bookstore/note.txt"\n' "$SETS" > "$FAKE/session"
  launch SANDBOX_COPIES=on SPECS_PATH="$DEV/specs" restricted ..
  silent_on "moved_by_hand: the premise: a first set, and nobody else's" "$gone"
  rm "$FAKE/session"; launch SANDBOX_COPIES=on SPECS_PATH="$DEV/specs" restricted ..
  mv "$DEV/bookstore" "$DEV/books"; LAUNCHER="$DEV/books/.ai-containers"
  launch SANDBOX_COPIES=on SPECS_PATH="$DEV/specs" restricted ..
  says "moved_by_hand: the old sets are named, with the command that takes them along" \
    "COPIES: $DEV/bookstore had 2 sets of copies, and $gone. $tail $DEV/bookstore $DEV/books in your ai-containers folder"
  is "moved_by_hand: in one line, and the launch goes on with a set of its own" "0 1 yes" "$RC $(grep -c "$gone" "$ERR") $([[ -d "$SETS/books/1/books" ]] && echo yes)"
  is "moved_by_hand: the old ones are as they were" "x $DEV/bookstore/.ai-containers" "$(cat "$SETS/bookstore/1/bookstore/note.txt") $(cat "$SETS/bookstore/.sets/project")"
  launch SANDBOX_COPIES=on SPECS_PATH="$DEV/specs" restricted ..
  silent_on "moved_by_hand: once" "$gone"

  # Another project that is there no more had the same specs, and is not this one.
  project shop; LAUNCHER="$DEV/shop/.ai-containers"
  launch SANDBOX_COPIES=on SPECS_PATH="$DEV/specs" restricted ..
  silent_on "moved_by_hand: a project that only has the same specs is not named" "$gone"
  # Where the project's own folder was not copied, the specs are all there is to go by.
  rm -rf "${DEV:?}/shop" "${SETS:?}/shop" "${SETS:?}/bookstore/1/bookstore" "${SETS:?}/bookstore/2/bookstore"
  project shop; LAUNCHER="$DEV/shop/.ai-containers"
  launch SANDBOX_COPIES=specs SPECS_PATH="$DEV/specs" restricted ..
  is "moved_by_hand: but where nothing else can tell" 1 "$(grep -c "^COPIES: $DEV/bookstore had 2 sets of copies, and $gone. If " "$ERR")"

  # The setup alone was moved, and the folder that it left is copied from its new place.
  world
  launch SANDBOX_COPIES=on restricted ..
  mkdir "$DEV/setup"; mv "$DEV/bookstore/.ai-containers" "$DEV/setup/"; LAUNCHER="$DEV/setup/.ai-containers"
  printf 'EXTRA_MOUNTS=%s:copy\n' "$DEV/bookstore" > "$LAUNCHER/sandbox.local.env"
  launch SANDBOX_COPIES=on restricted ..
  says "moved_by_hand: the setup alone" \
    "COPIES: $DEV/bookstore had 1 set of copies, and has no .ai-containers any more. $tail $DEV/bookstore $DEV/setup in your ai-containers folder"

  # No address to go by: the name. And a name that would do something to the terminal.
  world
  launch SANDBOX_COPIES=on restricted ..
  rm -rf "${SETS:?}/bookstore/.sets/1/container"; mkdir "$DEV/new"; mv "$DEV/bookstore" "$DEV/new/"; LAUNCHER="$DEV/new/bookstore/.ai-containers"
  launch SANDBOX_COPIES=on restricted ..
  is "moved_by_hand: by its name, where no address is known" 1 "$(grep -c "^COPIES: $DEV/bookstore had 1 set of copies" "$ERR")"
  rm -rf "${SETS:?}"/bookstore_*; printf '%s\n' "$DEV"/$'od\e[31md/.ai-containers' > "$SETS/bookstore/.sets/project"
  launch SANDBOX_COPIES=on restricted ..
  is "moved_by_hand: an odd name is made safe, and right in the command" "1 0 1" \
    "$(grep -cF "COPIES: $DEV/od?[31md had 1 set" "$ERR") $(grep -c $'\e' "$ERR") $(grep -cF "mv \$'$DEV/od\\E[31md' $DEV/new/bookstore in" "$ERR")"

  # Not where the old place is there, or holds no set.
  world
  launch SANDBOX_COPIES=on restricted ..
  mkdir "$DEV/new"; cp -Rp "$DEV/bookstore" "$DEV/new/books"; LAUNCHER="$DEV/new/books/.ai-containers"
  launch SANDBOX_COPIES=on restricted ..
  silent_on "moved_by_hand: a second clone beside the first is no move" "$gone"
  rm -rf "${SETS:?}/books" "${SETS:?}/bookstore/1" "${SETS:?}/bookstore/.sets/1" "${DEV:?}/bookstore"
  launch SANDBOX_COPIES=on restricted ..
  silent_on "moved_by_hand: nor is a folder named that holds no set" "$gone"
}

case_one_copy_for_two_names() {
  local copy="$SETS/bookstore/1/bookstore" mode
  for mode in on specs; do
    world
    launch SANDBOX_COPIES="$mode" SPECS_PATH="$DEV/bookstore" DOCS_PATH='~/dev/bookstore' VAULT_PATH="$DEV/bookstore" \
      ARCHITECTURE_REPO_PATH="$DEV/bookstore" REPOS_PATH="$DEV/bookstore/libs" restricted ..
    is "one_copy_for_two_names: $mode: one copy, at one place" "/workspace/bookstore-1 " "$(binds "$copy")"
    has "one_copy_for_two_names: $mode: every pointer is there" SPECS_PATH=/workspace/bookstore-1 DOCS_PATH=/workspace/bookstore-1 \
      VAULT_PATH=/workspace/bookstore-1 ARCHITECTURE_REPO_PATH=/workspace/bookstore-1 REPOS_PATH=/workspace/bookstore-1/libs \
      AI_CONTAINER_COPIES=/workspace/bookstore-1
    names_no "one_copy_for_two_names: $mode: and none at the original" "$DEV/bookstore"
    has_not "one_copy_for_two_names: $mode: a vault that is the working directory keeps its .obsidian writable, as today" .obsidian
    is "one_copy_for_two_names: $mode: the set holds that alone" bookstore "$(copies_in "$SETS/bookstore/1")"
  done
  world; mark
  launch SANDBOX_COPIES=specs SPECS_PATH="$DEV/specs" DOCS_PATH="$DEV/specs" VAULT_PATH="$DEV/specs" restricted ..
  is "one_copy_for_two_names: the specs, named by others too" "/workspace/specs " "$(binds "$SETS/bookstore/1/specs")"
  has "one_copy_for_two_names: which point there" SPECS_PATH=/workspace/specs DOCS_PATH=/workspace/specs VAULT_PATH=/workspace/specs
  has "one_copy_for_two_names: a vault's .obsidian is read-only in its copy" "$SETS/bookstore/1/specs/.obsidian:/workspace/specs/.obsidian:ro"
  unchanged "one_copy_for_two_names: and is not made in the original" "$DEV/specs"
}

case_marked_mount() {
  local mode
  for mode in on specs; do
    world
    launch SANDBOX_COPIES="$mode" EXTRA_MOUNTS="~/dev/ui:copy $DEV/lib:ro" DOCS_PATH="$DEV/ui" restricted ..
    has "marked_mount: $mode: the marked entry is a copy, the other is not" "$SETS/bookstore/1/ui:/workspace/ui:rw" "$DEV/lib:/workspace/lib:ro"
    is "marked_mount: $mode: a pointer to it points at the copy, which is mounted once" "DOCS_PATH=/workspace/ui /workspace/ui " \
      "$(grep ^DOCS_PATH= "$RUN") $(binds "$SETS/bookstore/1/ui")"
    names_no "marked_mount: $mode: the original is not named" "$DEV/ui"
    silent_on "marked_mount: $mode: and nobody says that the mark has no effect" "no effect"
  done
}

case_marked_and_specs() {
  world
  launch SANDBOX_COPIES=specs EXTRA_MOUNTS="$DEV/specs:copy" SPECS_PATH="$DEV/specs" restricted ..
  is "marked_and_specs: one copy, once" "/workspace/specs " "$(binds "$SETS/bookstore/1/specs")"
  has "marked_and_specs: SPECS_PATH is there" SPECS_PATH=/workspace/specs AI_CONTAINER_COPIES=/workspace/specs
  names_no "marked_and_specs: the original is not named" "$DEV/specs"
  launch SANDBOX_COPIES=on EXTRA_MOUNTS="$DEV/ui:copy" SPECS_PATH="$DEV/ui" restricted ..
  is "marked_and_specs: under another name" "/workspace/ui " "$(binds "$SETS/bookstore/1/ui")"
  has "marked_and_specs: SPECS_PATH goes along" SPECS_PATH=/workspace/ui

  # Named by an entry without the mark: the same copy, and never the original beside it.
  launch SANDBOX_COPIES=specs EXTRA_MOUNTS="$DEV/ui:ro" SPECS_PATH="$DEV/ui" restricted ..
  is "marked_and_specs: an entry without the mark has the copy too" "/workspace/ui /workspace/specs " "$(binds "$SETS/bookstore/1/ui")"
  names_no "marked_and_specs: and not the original" "$DEV/ui"
  has "marked_and_specs: with its own mode" "$SETS/bookstore/1/ui:/workspace/ui:ro" "$SETS/bookstore/1/ui:/workspace/specs:rw"
  launch SANDBOX_COPIES=specs EXTRA_MOUNTS="$DEV/specs" SPECS_PATH="$DEV/specs" restricted ..
  is "marked_and_specs: also where it has the name of the specs" "0 /workspace/specs " "$RC $(binds "$SETS/bookstore/1/specs")"
}

case_shared_with_a_line() {
  world
  launch SANDBOX_COPIES=on restricted "$DEV/vault"
  has "shared_with_a_line: no repository: it is mounted as ever" "$DEV/vault:/workspace/vault:rw" /workspace/vault
  says_once "shared_with_a_line: which is said" "NOTE: $DEV/vault is shared, not copied: it is not a git repository. So every container works in the folder itself"
  has_not "shared_with_a_line: a launch without a copy has no set" copyset AI_CONTAINER_COPIES /workspace/bookstore-1
  is "shared_with_a_line: nor has its name one" "" "$(sed -n 's/^AI_CONTAINER_NAME=bookstore-[0-9]*//p' "$RUN")"
  nothing_made "shared_with_a_line: and leaves none behind"

  mkdir "$DEV/docs/sub"
  launch SANDBOX_COPIES=on SPECS_PATH="$DEV/docs/sub" restricted ..
  has "shared_with_a_line: a folder in a repository is shared, the working directory is copied" \
    "$DEV/docs/sub:/workspace/specs:rw" "$SETS/bookstore/1/bookstore:/workspace/bookstore-1:rw" AI_CONTAINER_COPIES=/workspace/bookstore-1
  says_once "shared_with_a_line: a folder in one" "NOTE: $DEV/docs/sub is shared, not copied: it is a folder in a git repository, not the whole of it"

  own "$DEV/alone"; git init -q "$DEV/alone" || scaffold "git init"
  printf 'x\n' > "$DEV/alone/a"; g "$DEV/alone" add a; g "$DEV/alone" commit -qm a
  launch SANDBOX_COPIES=on restricted "$DEV/alone"
  has "shared_with_a_line: no remote: shared" "$DEV/alone:/workspace/alone:rw"
  says_once "shared_with_a_line: no remote" "NOTE: $DEV/alone is shared, not copied: it has no remote named origin"

  launch SANDBOX_COPIES=specs restricted @app
  silent_on "shared_with_a_line: nothing on what nobody wants copied" "is shared"

  world
  launch SANDBOX_COPIES=on restricted "$DEV/vault" --copy new
  refused "shared_with_a_line: who asks for a new set does not get your own folder" "it is not a git repository" "--copy new: this launch mounts nothing that can be copied"
  nothing_made "shared_with_a_line: and the number is given back"
  launch SANDBOX_COPIES=on REPOS=lib:rwcopy restricted @lib --copy new; refused "shared_with_a_line: nor one that has a working copy by :rwcopy" "--copy new: this launch mounts nothing"
}

# Who has reason to count on a copy does not get the folder itself in its place.
case_wanted_a_copy() {
  local why
  world
  mkdir "$DEV/docs/sub"; own "$DEV/alone"; git init -q "$DEV/alone" || scaffold "git init"
  printf 'x\n' > "$DEV/alone/a"; g "$DEV/alone" add a; g "$DEV/alone" commit -qm a
  for why in "vault it is not a git repository" "docs/sub it is a folder in a git repository, not the whole of it" "alone it has no remote named origin"; do
    launch SANDBOX_COPIES=on EXTRA_MOUNTS="$DEV/${why%% *}:copy" restricted ..
    refused "wanted_a_copy: the mark: ${why%% *}" "ERROR: $DEV/${why%% *} has the mark :copy, and cannot be copied: ${why#* }" 'docs/container-copies.md (in your ai-containers folder) says what to do, under'
    silent_on "wanted_a_copy: the mark: ${why%% *}: no way round it is named" "mark away"
    is "wanted_a_copy: the mark: ${why%% *}: and nobody has the set" "" "$(held bookstore)"
  done
  # As a launch had told the user to: a link in the place of .git, which is removed then.
  mv "$DEV/ui/.git" "$TMP/ui.git"; ln -s "$DEV/specs/.git" "$DEV/ui/.git"
  launch SANDBOX_COPIES=on EXTRA_MOUNTS="$DEV/ui:copy" restricted ..
  refused "wanted_a_copy: the premise: a link in the place of .git" "is a link to"
  rm "$DEV/ui/.git"
  launch SANDBOX_COPIES=on EXTRA_MOUNTS="$DEV/ui:copy" restricted ..
  refused "wanted_a_copy: once it is removed" "ERROR: $DEV/ui has the mark :copy, and cannot be copied: it is not a git repository"

  # Without a mark a set says so that has a copy of it: the working directory, and the specs.
  world
  launch SANDBOX_COPIES=on SPECS_PATH="$DEV/specs" restricted ..
  mv "$DEV/bookstore/.git" "$TMP/store.git"
  launch SANDBOX_COPIES=on SPECS_PATH="$DEV/specs" restricted .. --copy new
  refused "wanted_a_copy: the working directory without its .git" "ERROR: $DEV/bookstore was a git repository when set 1 was made, and is none now" "nothing is" '"A damaged .git"' "read on in docs/container-copies.md (in your ai-containers folder): When a copy cannot be made"
  launch SANDBOX_COPIES=on SPECS_PATH="$DEV/specs" restricted ..
  has "wanted_a_copy: the set that has one is used as ever" "$SETS/bookstore/1/bookstore:/workspace/bookstore-1:rw"
  mv "$TMP/store.git" "$DEV/bookstore/.git"; g "$DEV/specs" remote remove origin
  launch SANDBOX_COPIES=on SPECS_PATH="$DEV/specs" restricted .. --copy new
  refused "wanted_a_copy: the specs without origin" "ERROR: $DEV/specs had a remote named origin when set 1 was made, and has none now"
  is "wanted_a_copy: and nobody has a set" "" "$(held bookstore)"
  mv "$DEV/specs/.git" "$TMP/specs.git"; git init -q "$DEV" || scaffold "git init"
  launch SANDBOX_COPIES=on SPECS_PATH="$DEV/specs" restricted .. --copy new
  refused "wanted_a_copy: the specs in another repository" "ERROR: $DEV/specs was a repository of its own when set 1 was made, and is a folder in another one now"
  # Once no set has one it is a folder like any other.
  for why in 1 2; do rm -rf "${SETS:?}/bookstore/$why/specs" "${SETS:?}/bookstore/.sets/$why/original.specs"; done
  launch SANDBOX_COPIES=on SPECS_PATH="$DEV/specs" restricted .. --copy new
  has "wanted_a_copy: one that no set has a copy of is shared" "$DEV/specs:/workspace/specs:rw"
}

# A copy goes by the path of its original, and there can be another repository by now.
case_another_repository() {
  local old new way name one other
  # Which addresses are one: a user's name stands before the host alone, and each way in has a port.
  awk 'index($0, "normalise_git_url() {") == 1 {p = 1} p {print} p && /^}/ {exit}' "$ENGINE_DIR/sandbox.sh" > "$TMP/url.sh"
  while read -r way one other; do
    is "another_repository: $way: $one $other" "$way" "$(bash -c '. "$1"; [[ "$(normalise_git_url "$2")" == "$(normalise_git_url "$3")" ]] && echo same || echo other' _ "$TMP/url.sh" "$one" "$other")"
  done <<'ADDRESSES'
same git@github.com:o/r.git https://github.com/o/r/
same https://GitHub.com/O/R ssh://git@github.com/o/r.git/
same ssh://git@github.com:22/o/r.git git@github.com:o/r.git
same https://me:tok@h.example:443/o/r http://h.example:80/o/r
same https://me@x:tok@h.example/o/r https://h.example/o/r
same git@h:7up/r ssh://h/7up/r
same file:///srv/git/r.git /srv/git/r/
other https://evil.example/x@github.com/o/r https://github.com/o/r
other https://evil.example/x@github.com/o/r git@github.com:o/r
other https://evil.example?@github.com/o/r https://github.com/o/r
other https://evil.example#@github.com/o/r https://github.com/o/r
other https://h.example/a@b/r https://h.example/c@b/r
other /srv/a@b/r /srv/c@b/r
other https://h.example:8443/o/r https://h.example/o/r
other ssh://git@h.example:443/o/r https://h.example/o/r
other git@h:/o/r git@h:o/r
other ext::sh%20-c%20x https://h.example/o/r
ADDRESSES
  world
  own "$DEV/bookstore"; old="$(git -C "$DEV/bookstore" config remote.origin.url)" new="$(git -C "$DEV/ui" config remote.origin.url)"
  gets() { git config --file "$SETS/bookstore/.sets/1/container/$1/config" remote.origin.url; }
  launch SANDBOX_COPIES=on restricted ..
  # A fresh clone of the same repository goes on with its copies, whatever way its address says so.
  mv "$DEV/bookstore" "$DEV/old"; git clone -q "$old" "$DEV/bookstore" 2>/dev/null || scaffold "git clone"; mkdir -p "$LAUNCHER"; cp -Rp "$DEV/old/.ai-containers/." "$LAUNCHER/"
  g "$DEV/bookstore" remote set-url origin "$old/"
  launch SANDBOX_COPIES=on restricted ..
  has "another_repository: a fresh clone of the same one has its copy" "$SETS/bookstore/1/bookstore:/workspace/bookstore-1:rw"
  silent_on "another_repository: and nothing is said of it" "origin"
  # Another address in the same folder is the user's own doing.
  g "$DEV/bookstore" remote set-url origin "$new"; stamped "$DEV/bookstore" > "$SETS/bookstore/.sets/1/folder.bookstore"
  launch SANDBOX_COPIES=on restricted ..
  has "another_repository: another address: the copy stays" "$SETS/bookstore/1/bookstore:/workspace/bookstore-1:rw"
  says_once "another_repository: another address: which is said" "COPIES: the copy of $DEV/bookstore in set 1 has the origin that it was made with, "
  says_once "another_repository: another address: and how to get one with that" " now. A new set gets that: cd $LAUNCHER && ./sandbox.sh --copy new restricted .."
  # In another folder it is another repository; also where the disk has given it the number of the old one.
  for way in inode time; do
    world; rm -rf "${DEV:?}/old"
    old="$(git -C "$DEV/bookstore" config remote.origin.url)" new="$(git -C "$DEV/ui" config remote.origin.url)"
    launch SANDBOX_COPIES=on restricted ..
    mv "$DEV/bookstore" "$DEV/old"; git clone -q "$new" "$DEV/bookstore" 2>/dev/null || scaffold "git clone"; mkdir -p "$LAUNCHER"; cp -Rp "$DEV/old/.ai-containers/." "$LAUNCHER/"
    [[ "$way" == inode ]] || printf '%s 1000000000\n' "$(stamped "$DEV/bookstore" | cut -d' ' -f1)" > "$SETS/bookstore/.sets/1/folder.bookstore"
    launch SANDBOX_COPIES=on restricted ..
    says_once "another_repository: $way: another one is told" "NOTE: $DEV/bookstore is another folder than when set 1 was made, and comes from another address: "
    name="$(tr ' ,' '\n\n' < "$RUN" | sed -n 's|^.*/bookstore/1/\(bookstore[^:]*\):/workspace/bookstore-1:rw$|\1|p' | head -1)"
    is "another_repository: $way: it has a copy of its own, with its own origin" "$new" "$(gets "$name")"
    is "another_repository: $way: the old one stays, and has the old one" "$old" "$(gets bookstore)"
    if [[ -n "$name" && "$name" != bookstore ]]; then pass "another_repository: $way: that is not the old copy"; else fail "another_repository: $way: that is the old copy: [$name]"; fi
    launch SANDBOX_COPIES=on restricted ..
    has "another_repository: $way: the next launch has it again" "$SETS/bookstore/1/$name:/workspace/bookstore-1:rw"
    silent_on "another_repository: $way: and nothing is said any more" "another address"
    printf 'x\n' > "$SETS/bookstore/1/bookstore/work.txt"; launch SANDBOX_COPIES=on restricted .. --copy 1
    says "another_repository: $way: what was there before, and has work" "COPIES: set 1 has a copy of $DEV/bookstore (what was there before) as well. To have that, put that back there, from the same address"
    mv "$DEV/bookstore" "$DEV/new"; mv "$DEV/old" "$DEV/bookstore"
    launch SANDBOX_COPIES=on restricted .. --copy 1
    has "another_repository: $way: once it is back it has its copy again" "$SETS/bookstore/1/bookstore:/workspace/bookstore-1:rw"
    says_once "another_repository: $way: which is said" "again, so it has the copy that it had before"
    # The same for an address alone: a clone by another way in, which then gets the first one.
    g "$DEV/bookstore" remote set-url origin "$new"
    launch SANDBOX_COPIES=on restricted .. --copy 1
    has "another_repository: $way: an address that has a copy gets that" "$SETS/bookstore/1/$name:/workspace/bookstore-1:rw"
    rm -rf "${DEV:?}/new"
  done
}
stamped() { stat -c '%i %W' "$1" 2>/dev/null || stat -f '%i %B' "$1"; }

# Work in a copy of what a launch does not name: its line on the set would not bring that back.
case_not_named() {
  local way="which this launch does not name."
  world
  launch SANDBOX_COPIES=on EXTRA_MOUNTS="$DEV/ui:copy" SPECS_PATH="$DEV/specs" restricted ..
  printf 'x\n' > "$SETS/bookstore/1/ui/work.txt"; printf 'x\n' > "$SETS/bookstore/1/specs/work.txt"
  # The mark was for one launch, and this shell has no SPECS_PATH.
  launch SANDBOX_COPIES=on restricted ..
  says "not_named: a set with work in it: what its command would not bring back, and what does" \
    "COPIES: set 1 has a copy of $DEV/ui as well, $way To have it too, add $DEV/ui:copy to EXTRA_MOUNTS" \
    "COPIES: set 1 has a copy of $DEV/specs as well, $way To have it too, set SPECS_PATH=$DEV/specs"
  launch SANDBOX_COPIES=on restricted .. --copy 1
  has "not_named: --copy takes the set" "$SETS/bookstore/1/bookstore:/workspace/bookstore-1:rw"
  has_not "not_named: without them" "$SETS/bookstore/1/ui" "$SETS/bookstore/1/specs"
  # Before the session, and once more after it, with what was found.
  is "not_named: and says so" "2 2" "$(grep -c "COPIES: set 1 has a copy of $DEV/ui as well" "$ERR") $(grep -c "COPIES: set 1 has a copy of $DEV/specs as well" "$ERR")"
  launch SANDBOX_COPIES=on EXTRA_MOUNTS="$DEV/ui:copy" SPECS_PATH="$DEV/specs" restricted .. --copy 1
  has "not_named: as it says they are there" "$SETS/bookstore/1/ui:/workspace/ui:rw" "$SETS/bookstore/1/specs:/workspace/specs:rw"
  silent_on "not_named: and nothing is said of them" "as well"
  launch SANDBOX_COPIES=specs EXTRA_MOUNTS="$DEV/ui" SPECS_PATH="$DEV/specs" restricted ..
  silent_on "not_named: nor of what --copy brings back without a mark, or though it is not copied by itself" "as well"
  # The specs were moved. That is seen by the folder itself, where the disk says when it was made.
  mv "$DEV/specs" "$DEV/specs2"
  if [[ "$(stamped "$DEV/specs2")" =~ ^[0-9]+\ [1-9][0-9]*$ ]]; then
    launch SANDBOX_COPIES=on EXTRA_MOUNTS="$DEV/ui:copy" SPECS_PATH="$DEV/specs2" restricted ..
    silent_on "not_named: moved: --copy would bring its copy" "as well"
    launch SANDBOX_COPIES=on EXTRA_MOUNTS="$DEV/ui:copy" SPECS_PATH="$DEV/specs2" restricted .. --copy 1
    has "not_named: moved: it has its copy again" "$SETS/bookstore/1/specs:/workspace/specs:rw"
    says "not_named: moved: which is said" "COPIES: $DEV/specs2 was at $DEV/specs when set 1 was made: it has its copy there again"
  else pass "not_named: moved: skipped, this disk does not say when a folder was made"; printf '%s\n' "$DEV/specs2" > "$SETS/bookstore/.sets/1/original.specs"; fi
  # Not so for another folder with the same in it: a fresh copy, and a line on the one with the work.
  cp -Rp "$DEV/specs2" "$DEV/specs3"; mv "$DEV/specs2" "$TMP/away"
  launch SANDBOX_COPIES=on EXTRA_MOUNTS="$DEV/ui:copy" SPECS_PATH="$DEV/specs3" restricted .. --copy 1
  has "not_named: gone: a copy of its own" "$SETS/bookstore/1/specs3:/workspace/specs:rw"
  says "not_named: gone: and the other one is told" "COPIES: set 1 has a copy of $DEV/specs2 as well, $way That folder is not there any more. To have the copy too, put the folder back there, and name it"
}

# Many sets with work in them: three in full, and how many more.
case_many_with_work() {
  local n
  world
  for n in 1 2 3 4 5; do launch SANDBOX_COPIES=on restricted .. --copy new; printf 'x\n' > "$SETS/bookstore/$n/bookstore/work.txt"; done
  launch SANDBOX_COPIES=on restricted ..
  is "many_with_work: three are said in full" "1 2 3 " "$(sed -n 's/^COPIES: set \([0-9]*\) holds unfinished work .*/\1/p' "$ERR" | tr '\n' ' ')"
  says_once "many_with_work: and how many more" "COPIES: and 2 more sets with unfinished work: ./copies.sh list"
  rm "$SETS/bookstore/5/bookstore/work.txt"; launch SANDBOX_COPIES=on restricted ..
  is "many_with_work: a single one more is said in full" "1 2 3 4 " "$(sed -n 's/^COPIES: set \([0-9]*\) holds unfinished work .*/\1/p' "$ERR" | tr '\n' ' ')"
  silent_on "many_with_work: and not counted" "more sets"
  printf 'x\n' > "$SETS/bookstore/5/bookstore/work.txt"; launch SANDBOX_COPIES=on restricted ..
  has "many_with_work: and it goes on to the next" "$SETS/bookstore/6/bookstore:/workspace/bookstore-6:rw"
}

# Each launch leaves two files in the original's .git, by which no container can lead git away
# from it. So the second one finds more there than the first. As v0.14.0 did, which knew no copies.
case_no_origin_again() {
  local how again
  for how in rename remove; do
    world; if [[ "$how" == remove ]]; then g "$DEV/bookstore" remote remove origin; else g "$DEV/bookstore" remote rename origin upstream; fi
    launch SPECS_PATH="$DEV/specs" restricted ..                  # without copies, as before there were any
    is "no_origin_again: $how: the premise: a launch leaves its two files" "2e2f0a 0" "$(od -An -tx1 "$DEV/bookstore/.git/commondir" | tr -d ' \n') $(wc -c < "$DEV/bookstore/.git/config.worktree" | tr -d ' ')"
    for again in 1 2; do
      launch SANDBOX_COPIES=on SPECS_PATH="$DEV/specs" restricted ..
      has "no_origin_again: $how: launch $again: it is shared, and the specs are copied" "$DEV/bookstore:/workspace/bookstore:rw" "$SETS/bookstore/1/specs:/workspace/specs:rw"
      says_once "no_origin_again: $how: launch $again: with its line" "NOTE: $DEV/bookstore is shared, not copied: it has no remote named origin"
    done
  done
  # And nothing else there passes for them.
  for how in 'printf "../x\n" > commondir' 'printf "./\nx" > commondir' 'printf "./\n\0" > commondir' 'rm commondir; ln -s ../../specs/.git/commondir commondir' 'echo "[core]" > config.worktree' 'rm config.worktree; ln -s /dev/null config.worktree'; do
    ( cd "$DEV/bookstore/.git" && printf './\n' > commondir && : > config.worktree && bash -c "$how" )
    launch SANDBOX_COPIES=on SPECS_PATH="$DEV/specs" restricted ..
    if [[ -s "$RUN" ]]; then fail "no_origin_again: $how: it was launched: $(said)"; else pass "no_origin_again: $how: refused"; fi
    rm -f "$DEV/bookstore/.git/commondir" "$DEV/bookstore/.git/config.worktree"
  done
}

# A layout that a user has: launchers in folders that are no repository, each for a repository
# elsewhere, with the siblings as copies in a value over many lines, and clones made by hand.
case_launcher_apart() {
  local shop="$DEV/shop" r n at first="$TMP/first"
  world
  mkdir -p "$shop"; for r in shop-admin shop-ai shop-backend; do repository "$shop/$r"; done
  # One of them has its launcher in git. What git ignores there is no copy's business.
  mkdir "$shop/shop-admin/.ai-containers"; cp -p "$LAUNCHER"/* "$shop/shop-admin/.ai-containers/" 2>/dev/null; for r in tools.d services.d; do cp -Rp "$LAUNCHER/$r" "$shop/shop-admin/.ai-containers/"; done
  : > "$shop/shop-admin/.gitignore"; printf 'sandbox.local.env\n' > "$shop/shop-admin/.ai-containers/.gitignore"
  g "$shop/shop-admin" add -A; g "$shop/shop-admin" commit -qm launcher; g "$shop/shop-admin" push -q origin main
  printf 'SANDBOX_MODE=open\n' > "$shop/shop-admin/.ai-containers/sandbox.local.env"
  for n in 0 1; do git clone -q "$(git -C "$shop/shop-backend" remote get-url origin)" "$shop/shop-backend$n" 2>/dev/null || scaffold "git clone"; done
  for r in shop-admin shop-backend; do
    at="$shop/workspace/$r/.ai-containers"; mkdir -p "${at%/*}"; cp -Rp "$LAUNCHER" "$at"
    { printf '# the work\nSANDBOX_MODE=open\nSANDBOX_WORKDIR=%s\nSANDBOX_COPIES=on\nEXTRA_MOUNTS="\n# the others\n' "$shop/$r"
      for n in shop-admin shop-ai shop-backend; do [[ "$n" == "$r" ]] || printf '  ~/dev/shop/%s:copy\n' "$n"; done
      printf '\n# clones of mine\n~/dev/shop/shop-backend0\n# ~/dev/shop/shop-backend9\n~/dev/shop/shop-backend1\n"\n'; } > "$at/sandbox.local.env"
  done
  LAUNCHER="$shop/workspace/shop-admin/.ai-containers"
  launch SANDBOX_COPIES=off SPECS_PATH="$DEV/specs"
  says_once "launcher_apart: copies off: one line for all marks" "COPIES: the marks in ~/dev/shop/shop-ai:copy ~/dev/shop/shop-backend:copy have no effect while copies are off"
  printf 'while [[ ! -e "%s/go-on" ]]; do sleep 0.1; done\n' "$FAKE" > "$FAKE/session"
  at="$SETS/shop-admin/1"
  if start run SPECS_PATH="$DEV/specs"; then
    cp "$FAKE/run" "$RUN"; cp "$ERR" "$first"
    has "launcher_apart: the marks count between comments and over many lines: each has its copy, where it is today" "$at/shop-admin:/workspace/shop-admin-1:rw" \
      "$at/shop-ai:/workspace/shop-ai:rw" "$at/shop-backend:/workspace/shop-backend:rw" "$at/specs:/workspace/specs:rw" "$shop/shop-backend0:/workspace/shop-backend0:rw" "$shop/shop-backend1:/workspace/shop-backend1:rw"
    has_not "launcher_apart: and what is behind a # is none" shop-backend9
    is "launcher_apart: nothing is warned of" "" "$(grep -e '^WARNING' -e '^NOTE' "$first" | grep -v 'qmd=OFF')"
    is "launcher_apart: a launcher in git is the container's own there, and is said to be" "WRITABLE:  /workspace/shop-admin-1/.ai-containers $OWN" "$(grep 'shop-admin-1/.ai-containers' "$first")"
    is "launcher_apart: without what git ignores in it" "" "$(ls "$at/shop-admin/.ai-containers/sandbox.local.env" 2>/dev/null)"
    # A second one, and one from the launcher of a sibling, while that runs.
    rm "$FAKE/session"; ERR="$TMP/err.2"
    launch SPECS_PATH="$DEV/specs"
    has "launcher_apart: a second one beside it has all of its own" "$SETS/shop-admin/2/shop-admin:/workspace/shop-admin-2:rw" "$SETS/shop-admin/2/shop-ai:/workspace/shop-ai:rw" "$SETS/shop-admin/2/specs:/workspace/specs:rw"
    LAUNCHER="$shop/workspace/shop-backend/.ai-containers"; launch SPECS_PATH="$DEV/specs"
    has "launcher_apart: the sibling's launcher is a project of its own" "$SETS/shop-backend/1/shop-backend:/workspace/shop-backend-1:rw" "$SETS/shop-backend/1/shop-admin:/workspace/shop-admin:rw"
    LAUNCHER="$shop/shop-admin/.ai-containers"; launch SANDBOX_COPIES=on SPECS_PATH="$DEV/specs" open ..
    is "launcher_apart: so is the repository's own launcher, of the same name" "0 shop-admin_ 1" "$RC $(sed -n 's/^ai-containers.copyset=\(shop-admin_\)[0-9]*\/\(1\)$/\1 \2/p' "$RUN")"
    ERR="$TMP/err"; : > "$FAKE/go-on"; ends
  fi
  LAUNCHER="$shop/workspace/shop-admin/.ai-containers"
  printf 'x\n' > "$at/shop-ai/new.txt"
  launch SPECS_PATH="$DEV/specs"
  says_once "launcher_apart: a sibling with work holds the set, and is named" "COPIES: set 1 holds unfinished work (shop-ai: 1 new file"
  has "launcher_apart: and the other set is taken" "$SETS/shop-admin/2/shop-admin:/workspace/shop-admin-2:rw"
}

# Copies are on, and there is nothing to copy.
case_nothing_there() {
  world
  launch SANDBOX_COPIES=on restricted
  says "nothing_there: on" "COPIES: nothing is copied: this launch has no working directory, and no specs folder (SPECS_PATH)"
  launch SANDBOX_COPIES=specs restricted ..
  says "nothing_there: specs" "COPIES: nothing is copied: this launch has no specs folder (SPECS_PATH)"
  launch SANDBOX_COPIES=on restricted @app; silent_on "nothing_there: what has a line of its own needs no second one" "nothing is copied"
  launch restricted ..; silent_on "nothing_there: nor a launch without copies" "nothing is copied"
  launch build --no-cache
  refused "nothing_there: sandbox.sh build: what to use, whatever stands behind it" 'ERROR: "sandbox.sh build" has been removed. Use ./build.sh instead.'
}

case_pointer_not_to_volume() {
  local url
  world
  url="$(git -C "$DEV/specs" remote get-url origin)"
  printf 'theirs|git|%s|0|0|volume\n' "$url" >> "$HOME_DIR/.ai-containers/repos.conf"
  "$TMP/bin/docker" volume create --label ai-containers.repo=theirs ai-containers-repo-theirs >/dev/null || scaffold "the volume of theirs"
  launch SPECS_PATH="$DEV/specs" REPOS=theirs:rw restricted ..
  has "pointer_not_to_volume: the premise: without copies the pointer goes to the volume of that remote" SPECS_PATH=/workspace/theirs
  launch SANDBOX_COPIES=specs SPECS_PATH="$DEV/specs" REPOS=theirs:rw restricted ..
  has "pointer_not_to_volume: the copy is where SPECS_PATH points" SPECS_PATH=/workspace/specs "$SETS/bookstore/1/specs:/workspace/specs:rw" ai-containers-repo-theirs:/workspace/theirs
}

case_copy_turns_on() {
  world
  launch SANDBOX_COPIES=on SPECS_PATH="$DEV/specs" EXTRA_MOUNTS="$DEV/ui:copy" restricted ..
  printf 'x\n' > "$SETS/bookstore/1/bookstore/work.txt"
  launch SPECS_PATH="$DEV/specs" EXTRA_MOUNTS="$DEV/ui $DEV/lib" restricted .. --copy 1
  has "copy_turns_on: with copies off, --copy 1 works in what set 1 has" "$SETS/bookstore/1/bookstore:/workspace/bookstore-1:rw" \
    "$SETS/bookstore/1/specs:/workspace/specs:rw" "$SETS/bookstore/1/ui:/workspace/ui:rw" "$DEV/lib:/workspace/lib:rw" /workspace/bookstore-1
  is "copy_turns_on: unfinished work and all" x "$(cat "$SETS/bookstore/1/bookstore/work.txt")"
  says "copy_turns_on: and says which set it is" "COPIES: set 1: specs, bookstore, ui"
  # The child that asks for the copies of a set can die before it has said anything.
  printf 'mine\n' > "$SETS/bookstore/1/specs/work.txt"
  children_die "$LAUNCHER/copies-lib.sh" copies_repos || scaffold "a library whose children die"
  launch SANDBOX_COPIES=specs SPECS_PATH="$DEV/specs" EXTRA_MOUNTS="$DEV/ui" restricted .. --copy 1
  has_not "copy_turns_on: where that got lost, no original is shared in the place of its copy" "$DEV/ui:/workspace/ui:rw" "$DEV/bookstore:/workspace/bookstore:rw"
  has "copy_turns_on: but the copies are there" "$SETS/bookstore/1/bookstore:/workspace/bookstore-1:rw" "$SETS/bookstore/1/ui:/workspace/ui:rw"
  is "copy_turns_on: and none is taken for a new one, and removed with the work in it" mine "$(cat "$SETS/bookstore/1/specs/work.txt" 2>&1)"
  cp -p "$ENGINE_DIR/copies-lib.sh" "$LAUNCHER/copies-lib.sh"
  launch SANDBOX_COPIES=specs SPECS_PATH="$DEV/specs" restricted .. --copy 1
  has "copy_turns_on: nor does SANDBOX_COPIES=specs leave a copy out that the set has" "$SETS/bookstore/1/bookstore:/workspace/bookstore-1:rw"

  launch SANDBOX_COPIES=specs SPECS_PATH="$DEV/docs" restricted .. --copy new
  launch SPECS_PATH="$DEV/docs" EXTRA_MOUNTS="$DEV/ui:copy" restricted .. --copy 2
  has "copy_turns_on: nothing is added to a set while copies are off" "$SETS/bookstore/2/docs:/workspace/specs:rw" "$DEV/bookstore:/workspace/bookstore:rw" "$DEV/ui:/workspace/ui:rw"
  says_once "copy_turns_on: a mark that has no effect then is named" "NOTE: $DEV/ui is shared, not copied: set 2 has no copy of it, and copies are off"
  launch restricted .. --copy 2
  refused "copy_turns_on: a set with nothing of this launch is no launch in your own folders" "--copy 2: that set has no copy of what this launch mounts"
  is "copy_turns_on: which gives the set back" "" "$(held bookstore)"

  launch SPECS_PATH="$DEV/specs" restricted .. --copy new
  has "copy_turns_on: --copy new works as SANDBOX_COPIES=on" "$SETS/bookstore/3/bookstore:/workspace/bookstore-3:rw" "$SETS/bookstore/3/specs:/workspace/specs:rw"
}

case_link_on_the_way() {
  local copies
  world
  ln -s ../specs "$DEV/bookstore/to-specs"; ln -s ../../vault "$DEV/ui/to-vault"
  mkdir "$DEV/bookstore/deep"; g "$DEV/ui" checkout -q -b mine
  for copies in off on; do
    launch SANDBOX_COPIES=$copies SPECS_PATH="$DEV/bookstore/to-specs" restricted ..
    refused "link_on_the_way: $copies: specs behind a link that an agent could turn" "is reached through the link $DEV/bookstore/to-specs"
    launch SANDBOX_COPIES=$copies EXTRA_MOUNTS="$DEV/ui" VAULT_PATH="$DEV/ui/to-vault" restricted ..
    refused "link_on_the_way: $copies: a vault, which is never copied, behind one" "is reached through the link $DEV/ui/to-vault"
    launch SANDBOX_COPIES=$copies DOCS_PATH="$DEV/bookstore/deep/../../docs" restricted ..
    refused "link_on_the_way: $copies: a step out of a folder that an agent could turn into a link" "steps out (..) of $DEV/bookstore/deep"
  done
  mkdir "$HOME_DIR/disk"; ln -s ../../disk "$DEV/ui/far"
  launch SANDBOX_COPIES=on SANDBOX_COPIES_DIR="$DEV/ui/far/copies" EXTRA_MOUNTS="$DEV/ui" restricted ..
  refused "link_on_the_way: the folder for the copies behind one" "the folder for the copies ($DEV/ui/far/copies) is reached through the link $DEV/ui/far"
  is "link_on_the_way: and nothing was made, not even the folder for the copies" "" "$(ls -d "$SETS" "$HOME_DIR/disk/copies" 2>/dev/null)"

  # One folder by two paths, as with a bind mount, which a test cannot make: the function by
  # itself, with a disk that says so.
  same() {  # <device and inode of the recorded one> <of the one that was judged>
    bash -c 'eval "$(awk "/^_launch_copies_same\\(\\) \\{/,/^}\$/" "$1")"
      _term() { printf "%s" "$1"; }; copies_undo() { :; }
      copies_repos() { COPIES_REPOS=(specs /one/specs); }
      _cd_phys() { printf -v "$1" "%s" "$2"; }
      _launcher_dev_ino() { [[ "$1" != /one/specs ]] || printf "%s\n" "$ONE"; }
      COPIES_PATH=/sets/1/specs COPIES_NEW="" _launch_set=1
      _copied_from=(/other/specs) _copied_real=(/other/specs) _copied_id=("$OTHER")
      _launch_copies_same 0 1; echo same' _ "$LAUNCHER/sandbox.sh" 2>&1
  }
  is "link_on_the_way: one folder by two paths is the same" same "$(ONE="7 11" OTHER="7 11" same)"
  if [[ "$(ONE="7 11" OTHER="7 12" same)" == *'led somewhere else'* ]]; then pass "link_on_the_way: and another folder is not"
  else fail "link_on_the_way: and another folder is not: $(ONE="7 11" OTHER="7 12" same)"; fi

  # A container that runs meanwhile, and turns a folder into a link after it was judged.
  printf 'mv "%s/specs" "%s/moved"; ln -s "%s/architecture" "%s/specs"\n' "$DEV" "$DEV" "$DEV" "$DEV" > "$FAKE/asked"
  launch SANDBOX_COPIES=specs SPECS_PATH="$DEV/specs" restricted ..
  is "link_on_the_way: the premise: it was a link when the copy was made" "$DEV/architecture" "$(readlink "$DEV/specs")"
  refused "link_on_the_way: something else is not copied" "$DEV/architecture is another folder than the one" "Something is changing it, so nothing is launched"
  silent_on "link_on_the_way: and to launch without copies is no way out of that" "--no-copies"
  is "link_on_the_way: nothing of it stays" "" "$(ls "$SETS/bookstore/1" "$SETS/bookstore/.sets/1" 2>/dev/null)"
  rm "$DEV/specs"; mv "$DEV/moved" "$DEV/specs"
  launch SANDBOX_COPIES=on restricted ..
  printf 'mv "%s/specs" "%s/moved"; ln -s "%s/architecture" "%s/specs"\n' "$DEV" "$DEV" "$DEV" "$DEV" > "$FAKE/asked"
  launch SANDBOX_COPIES=on SPECS_PATH="$DEV/specs" restricted ..
  refused "link_on_the_way: in a set that has other copies" "$DEV/architecture is another folder than the one"
  is "link_on_the_way: which has no more than those afterwards" bookstore "$(copies_in "$SETS/bookstore/1")"
  rm "$DEV/specs"; mv "$DEV/moved" "$DEV/specs"
  launch SANDBOX_COPIES=on EXTRA_MOUNTS="$DEV/architecture:copy" restricted ..
  printf 'mv "%s/specs" "%s/moved"; ln -s "%s/architecture" "%s/specs"\n' "$DEV" "$DEV" "$DEV" "$DEV" > "$FAKE/asked"
  launch SANDBOX_COPIES=on SPECS_PATH="$DEV/specs" restricted ..
  refused "link_on_the_way: nor is one mounted that is there already" "$DEV/specs led somewhere else when its copy was taken"
  is "link_on_the_way: that one stays" main "$(git -C "$SETS/bookstore/1/bookstore" rev-parse --abbrev-ref HEAD)"
}
case_turned_meanwhile() {
  # It is a link only while copy-make.sh opens it: right before it, when the launch and the
  # library look, and right after, all is as it should be.
  world
  mv "$LAUNCHER/copy-make.sh" "$LAUNCHER/copy-make-behind.sh"
  printf '#!/usr/bin/env bash\nmv %q %q; ln -s %q %q\nbash "${BASH_SOURCE[0]%%/*}/copy-make-behind.sh" "$@"; rc=$?\nrm %q; mv %q %q; : > %q\nexit "$rc"\n' \
    "$DEV/specs" "$DEV/moved" "$DEV/architecture" "$DEV/specs" "$DEV/specs" "$DEV/moved" "$DEV/specs" "$FAKE/turned" > "$LAUNCHER/copy-make.sh"
  launch SANDBOX_COPIES=specs SPECS_PATH="$DEV/specs" restricted ..
  is "turned_meanwhile: the premise: it was a link, and is a folder again" "yes" "$([[ -e "$FAKE/turned" && -d "$DEV/specs" && ! -L "$DEV/specs" ]] && echo yes)"
  refused "turned_meanwhile: another repository is not shown for the specs" "is another folder than the one" "Something is changing it, so nothing is launched"
  nothing_made "turned_meanwhile: nor does its copy stay for the next launch"
  mv "$LAUNCHER/copy-make-behind.sh" "$LAUNCHER/copy-make.sh"
  launch SANDBOX_COPIES=specs SPECS_PATH="$DEV/specs" restricted ..
  is "turned_meanwhile: which gets the specs" "$(git -C "$DEV/specs" remote get-url origin)" "$(git config --file "$SETS/bookstore/.sets/1/container/specs/config" remote.origin.url)"

  # The same at two moments: when the launch takes the folder's number, and when the copy is
  # made. Every look in between sees the folder.
  world
  mkdir "$DEV/x" "$HOME_DIR/private"; repository "$DEV/x/specs"; repository "$HOME_DIR/private/specs"
  in_the_launcher "turn() { mv '$DEV/x' '$DEV/x.r'; ln -s '$HOME_DIR/private' '$DEV/x'; }; back() { rm '$DEV/x'; mv '$DEV/x.r' '$DEV/x'; }
"'eval "real$(declare -f _launch_copies_add)"; _launch_copies_add() { turn; real_launch_copies_add "$@"; back; }
eval "real$(declare -f _launch_copies_make)"; _launch_copies_make() { eval "real_$(declare -f copies_ensure)"; copies_ensure() { local r=0; turn; real_copies_ensure "$@" || r=$?; back; return "$r"; }; real_launch_copies_make; }'
  launch SANDBOX_COPIES=specs SPECS_PATH="$DEV/x/specs" restricted ..
  refused "turned_meanwhile: a link at two moments" "ERROR: which folder $DEV/x/specs is cannot be told for sure: it led elsewhere"
  nothing_made "turned_meanwhile: and nothing is copied"

  # Or when the path is resolved, so that the launch takes the other folder for the one that was
  # named, and it is gone again when the way is judged.
  world
  mkdir "$DEV/x" "$HOME_DIR/private"; repository "$DEV/x/specs"; repository "$HOME_DIR/private/specs"
  in_the_launcher "turn() { mv '$DEV/x' '$DEV/x.r'; ln -s '$HOME_DIR/private' '$DEV/x'; }; back() { rm '$DEV/x'; mv '$DEV/x.r' '$DEV/x'; }
"'eval "real$(declare -f _launch_copies_choose)"; _launch_copies_choose() { turn; real_launch_copies_choose "$@"; back; }'
  launch SANDBOX_COPIES=specs SPECS_PATH="$DEV/x/specs" restricted ..
  refused "turned_meanwhile: a link when the path is resolved" "$HOME_DIR/private/specs) led somewhere else when the launch resolved it than it" "refusing the launch"
  nothing_made "turned_meanwhile: and nothing of that is copied"

  # Where no number tells one folder from another, from the start on.
  world
  in_the_launcher '_launcher_dev_ino() { return 1; }; _ac_dev_ino() { return 1; }; _ac_script_dir_id=""'
  launch SANDBOX_COPIES=specs SPECS_PATH="$DEV/specs" restricted ..
  refused "turned_meanwhile: a system that does not say which folder it is" "ERROR: which folder $DEV/specs is cannot be told for sure" "Nothing is copied; refusing the"
  nothing_made "turned_meanwhile: and nothing is copied then"

  # A copy that fails a check once it is there: it goes, and what the set had before stays.
  world
  launch SANDBOX_COPIES=on restricted ..
  in_the_launcher '_launch_copies_is_place() { return 1; }'
  own "$SETS/bookstore/.sets/1/container/bookstore"; rm -rf "${SETS:?}/bookstore/.sets/1/container/bookstore"
  launch SANDBOX_COPIES=on SPECS_PATH="$DEV/specs" restricted ..
  refused "turned_meanwhile: a new copy with a list that is none" "cannot be put into the copy $SETS/bookstore/1/specs:" "What was copied is removed."
  # (On a Mac each launch puts on record what is mounted over folders of a copy: case_mounted_over.)
  is "turned_meanwhile: it does not stay, and its neighbour does" "$NEWER bookstore|folder.bookstore launcher.bookstore made.bookstore original.bookstore $([[ "$OSTYPE" != darwin* ]] || echo 'over.bookstore ')path.bookstore" \
    "$(ls "$SETS/bookstore/1" | LC_ALL=C sort | tr '\n' ' ' | sed 's/ $//')|$(cd "$SETS/bookstore/.sets/1" && ls -d *.* | tr '\n' ' ' | sed 's/ $//')"
}

case_parent_mounted() {
  world
  launch SANDBOX_COPIES=on EXTRA_MOUNTS="$DEV" SPECS_PATH="$DEV/specs" restricted ..
  has "parent_mounted: it is launched" "$SETS/bookstore/1/bookstore:/workspace/bookstore-1:rw" "$DEV:/workspace/dev:rw"
  says "parent_mounted: each original that can still be written is named, with what shows it" \
    "WARNING: $DEV/bookstore is copied, and this container can write to the original all the same:" \
    "WARNING: $DEV/specs is copied, and this container can write to the original all the same:" \
    "         $DEV is mounted writable at /workspace/dev by EXTRA_MOUNTS."
  launch SANDBOX_COPIES=on EXTRA_MOUNTS="$DEV:ro" SPECS_PATH="$DEV/specs" restricted ..
  silent_on "parent_mounted: not where it is read-only" "can write to the original"
  mkdir -p "$DEV/bookstore/notes/.obsidian"
  launch SANDBOX_COPIES=on VAULT_PATH="$DEV/bookstore/notes" restricted ..
  says "parent_mounted: a vault in the original, which stays shared" \
    "WARNING: $DEV/bookstore is copied, and this container can write to a part of the original all the same:" \
    "         $DEV/bookstore/notes is mounted writable at /workspace/vault by VAULT_PATH."
  launch SANDBOX_COPIES=on restricted ..
  silent_on "parent_mounted: nothing on the agent's output folders" "can write to"
}

case_copies_exposed() {
  local before="$DEV/bookstore/.ai-containers" how folder
  world
  printf 'home|path|%s|0|0|bind\n' "$HOME_DIR" >> "$HOME_DIR/.ai-containers/repos.conf"
  launch SANDBOX_COPIES=on EXTRA_MOUNTS="$HOME_DIR" restricted ..
  refused "copies_exposed: a writable mount that shows the folder for the copies" "$HOME_DIR, mounted writable at /workspace/home by EXTRA_MOUNTS," "shows the folder for the copies, $SETS"
  launch SANDBOX_COPIES=on VAULT_PATH="$HOME_DIR" restricted ..
  refused "copies_exposed: the vault" "by VAULT_PATH," "shows the folder for the copies"
  launch SANDBOX_COPIES=on REPOS=home:rw restricted ..
  refused "copies_exposed: a repository of the host" "by REPOS (repo home)," "shows the folder for the copies"
  launch SANDBOX_COPIES=on SANDBOX_COPIES_DIR="$HOME_DIR/.ai-containers/default/.agents/copies" restricted ..
  refused "copies_exposed: a folder of the group, before there is one" "$HOME_DIR/.ai-containers/default/.agents/copies, and the folder of the container group"
  for how in before after; do
    [[ "$how" == before ]] || mkdir -p "$HOME_DIR/.ai-containers/default/.agents"
    for folder in default/.agents/copies default ''; do
      launch SANDBOX_COPIES=on SANDBOX_COPIES_DIR="$HOME_DIR/.ai-containers${folder:+/$folder}" restricted ..
      refused "copies_exposed: ~/.ai-containers/$folder, $how the group is there" "and the folder of the container group, $HOME_DIR/.ai-containers/default, lie" "every container of the group has"
    done
  done
  is "copies_exposed: and nothing was made" "" "$(ls -d "$SETS" "$HOME_DIR/.ai-containers/default/.agents/copies" 2>/dev/null)"
  launch SANDBOX_COPIES=on EXTRA_MOUNTS="$HOME_DIR" restricted @app
  refused "copies_exposed: also where there is nothing to copy: @app" "by EXTRA_MOUNTS," "shows the folder for the copies"
  launch SANDBOX_COPIES=specs EXTRA_MOUNTS="$HOME_DIR" restricted ..
  refused "copies_exposed: no specs" "by EXTRA_MOUNTS," "shows the folder for the copies"
  launch SANDBOX_COPIES=on EXTRA_MOUNTS="$HOME_DIR" restricted
  refused "copies_exposed: no working directory" "by EXTRA_MOUNTS," "shows the folder for the copies"
  launch SANDBOX_COPIES=on EXTRA_MOUNTS="$HOME_DIR:ro" restricted @app
  says_once "copies_exposed: nothing to copy, and read-only" "WARNING: $HOME_DIR, mounted read-only at /workspace/home by EXTRA_MOUNTS,"
  launch SANDBOX_COPIES=on EXTRA_MOUNTS="$HOME_DIR:ro" restricted ..
  is "copies_exposed: a read-only one is launched" 0 "$RC"
  says_once "copies_exposed: and named" "WARNING: $HOME_DIR, mounted read-only at /workspace/home by EXTRA_MOUNTS,"
  says "copies_exposed: with both paths" "         shows the folder for the copies, $SETS: this container can read every set."

  launch EXTRA_MOUNTS="$HOME_DIR" restricted ..
  is "copies_exposed: with copies off it is launched" 0 "$RC"
  has "copies_exposed: as ever" "$HOME_DIR:/workspace/home:rw"
  says "copies_exposed: and says so" "WARNING: $HOME_DIR, mounted writable at /workspace/home by EXTRA_MOUNTS," \
    "         shows the folder for the copies, $SETS: this container can write to every set."
  launch EXTRA_MOUNTS="$SETS/bookstore/1/bookstore" restricted "$DEV/ui"
  says "copies_exposed: a set mounted by hand" "WARNING: $SETS/bookstore/1/bookstore, mounted writable at /workspace/bookstore by EXTRA_MOUNTS," \
    "         lies in set 1 in the folder for the copies, $SETS: no launch with copies gets that until this one has ended."
  has "copies_exposed: and the container has its label" ai-containers.copyset=bookstore/1
  is "copies_exposed: afterwards nobody has it" "" "$(held bookstore)"
  mkdir -p "$SETS/bookstore/2" "$SETS/bookstore/.sets/2"
  launch EXTRA_MOUNTS="$SETS/bookstore" restricted "$DEV/ui"
  has "copies_exposed: with several sets, the label has them all" ai-containers.copyset=bookstore/1,bookstore/2
  rmdir "$SETS/bookstore/2" "$SETS/bookstore/.sets/2"
  launch SANDBOX_COPIES=on EXTRA_MOUNTS="$SETS/bookstore/1/bookstore" restricted "$DEV/ui"
  refused "copies_exposed: which is refused with copies on" "lies in the folder for the copies"
  # With copies off as well while somebody has it: a launch, by its record, or a container.
  mkdir -p "$SETS/bookstore/2" "$SETS/bookstore/.sets/1"
  bash -c 'source "$1/sandbox-common.sh"; _seed_proc "$2"' _ "$LAUNCHER" "$$" > "$SETS/bookstore/.sets/1/launch"
  for folder in 1/bookstore 1 '' .sets; do
    folder="$SETS/bookstore${folder:+/$folder}"
    launch EXTRA_MOUNTS="$folder" restricted "$DEV/ui"
    refused "copies_exposed: with copies off, while somebody has it: ${folder#"$SETS/"}" "ERROR: $folder, mounted writable at" \
      "lies in set 1 in the folder for the copies, $SETS, which is in use by a launch: two containers would write to it."
  done
  launch EXTRA_MOUNTS="$SETS/bookstore/2" restricted "$DEV/ui"
  is "copies_exposed: another set is not that one" 0 "$RC"
  # The child that asks which sets there are can die before it has said anything.
  children_die "$LAUNCHER/copies-lib.sh" copies_sets || scaffold "a library whose children die"
  launch EXTRA_MOUNTS="$SETS/bookstore" restricted "$DEV/ui"
  refused "copies_exposed: a list of the sets that got lost is not taken for none" "lies in set 1 in the folder for the copies, $SETS, which is in use by a launch"
  cp -p "$ENGINE_DIR/copies-lib.sh" "$LAUNCHER/copies-lib.sh"
  launch EXTRA_MOUNTS="$SETS/bookstore/1/bookstore:ro" restricted "$DEV/ui"
  is "copies_exposed: nor does a read-only mount write to it" 0 "$RC"
  rm "$SETS/bookstore/.sets/1/launch"; rmdir "$SETS/bookstore/2"
  # The other way round: first the launch without copies, and then one with them.
  printf ': > "%s/running"; until [[ -e "%s/enough" ]]; do sleep 0.1; done\n' "$FAKE" "$FAKE" > "$FAKE/session"
  if start running EXTRA_MOUNTS="$SETS/bookstore/1/bookstore" restricted "$DEV/ui"; then
    is "copies_exposed: a launch without copies has the set that it mounts" "1 " "$(held bookstore)"
    rm "$FAKE/session"; folder="$ERR" ERR="$TMP/err.other"
    launch SANDBOX_COPIES=on SPECS_PATH="$DEV/specs" restricted ..
    has "copies_exposed: so one with copies gets another" ai-containers.copyset=bookstore/2
    says "copies_exposed: and says why" "COPIES: set 1 is in use by a launch"
    ERR="$folder"; : > "$FAKE/enough"; ends
  fi
  rm -f "$FAKE/session" "$FAKE/enough"
  launch EXTRA_MOUNTS="$SETS/bookstore/1/bookstore" restricted "$DEV/ui"
  is "copies_exposed: and once it has ended, it is launched again" 0 "$RC"
  launch EXTRA_MOUNTS="$HOME_DIR:ro" restricted ..
  silent_on "copies_exposed: with copies off, nothing on a read-only one" "folder for the copies"
  rm -rf "${SETS:?}"
  launch EXTRA_MOUNTS="$HOME_DIR" restricted ..
  silent_on "copies_exposed: nor where there are no copies" "folder for the copies"
  launch SANDBOX_COPIES_DIR="$HOME_DIR" restricted ..
  silent_on "copies_exposed: nor for a folder that holds no set" "folder for the copies"
  is "copies_exposed: the premise: the launcher is still there" yes "$([[ -d "$before" ]] && echo yes)"
}

case_copies_of_others() {
  # The project two has its copies in a folder of its own, which bookstore's settings do not name.
  local dev="$DEV" data="$HOME_DIR/data" book="$DEV/bookstore/.ai-containers" two="$HOME_DIR/other/two/.ai-containers"
  local list="$HOME_DIR/.ai-containers/copies-dirs.conf" copies i took
  world
  mkdir -p "$HOME_DIR/other" "$data"; ln -s data "$HOME_DIR/linked"
  DEV="$HOME_DIR/other"; project two; DEV="$dev"
  LAUNCHER="$two"
  launch SANDBOX_COPIES=on SANDBOX_COPIES_DIR="$HOME_DIR/linked/copies" restricted ..
  has "copies_of_others: the premise: two has a set there" "$data/copies/two/1/two:/workspace/two-1:rw"
  launch SANDBOX_COPIES=on SANDBOX_COPIES_DIR="$data/copies" restricted ..
  is "copies_of_others: the folder is remembered once, without links" "$data/copies" "$(cat "$list" 2>&1)"
  has_not "copies_of_others: in a file that no container is given" "$list" "$HOME_DIR/.ai-containers:"

  LAUNCHER="$book"
  for copies in on specs; do
    launch SANDBOX_COPIES=$copies EXTRA_MOUNTS="$data" restricted ..
    refused "copies_of_others: $copies: a writable mount that shows them" "ERROR: $data, mounted writable at /workspace/data by EXTRA_MOUNTS," \
      "shows the folder for the copies of ${two%/*}, $data/copies: this container could write to every set." "Leave it out, or mount a narrower folder."
    silent_on "copies_of_others: $copies: another folder for one's own copies would not help" "have the copies elsewhere"
  done
  nothing_made "copies_of_others: and nothing is made"
  launch SANDBOX_COPIES=on EXTRA_MOUNTS="$data/copies/two/1/two" restricted ..
  refused "copies_of_others: one of their sets" "lies in the folder for the copies of ${two%/*}, $data/copies: this container could write to a set that another one may have."
  launch SANDBOX_COPIES=on EXTRA_MOUNTS="$data:ro" restricted ..
  is "copies_of_others: a read-only mount is launched" 0 "$RC"
  says "copies_of_others: and named" "WARNING: $data, mounted read-only at /workspace/data by EXTRA_MOUNTS," \
    "         shows the folder for the copies of ${two%/*}, $data/copies: this container can read every set."
  launch EXTRA_MOUNTS="$data" restricted ..
  is "copies_of_others: with copies off it is launched" 0 "$RC"
  says "copies_of_others: and named" "WARNING: $data, mounted writable at /workspace/data by EXTRA_MOUNTS," \
    "         shows the folder for the copies of ${two%/*}, $data/copies: this container can write to every set."
  silent_on "copies_of_others: nothing is said of the list, which this mount does not show" "$list"
  launch SANDBOX_COPIES=on EXTRA_MOUNTS="$DEV/ui" restricted ..
  silent_on "copies_of_others: another mount is none of theirs" "for the copies"
  LAUNCHER="$two"
  launch SANDBOX_COPIES=on SANDBOX_COPIES_DIR="$data/copies" EXTRA_MOUNTS="$SETS" restricted ..
  refused "copies_of_others: two may not have bookstore's either, in the usual folder" "shows the folder for the copies of $DEV/bookstore, $SETS" "every set"
  is "copies_of_others: both are on the list" "$data/copies $SETS" "$(tr '\n' ' ' < "$list" | sed 's/ $//')"

  mv "$list" "$TMP/list.kept"
  launch SANDBOX_COPIES=on SANDBOX_COPIES_DIR="$data/copies" EXTRA_MOUNTS="$SETS" restricted ..
  refused "copies_of_others: the usual folder is known without the list" "shows the folder for the copies of $DEV/bookstore, $SETS"
  mv "$TMP/list.kept" "$list"

  # More than one project there; and one that does not say whose it is.
  mkdir -p "$data/copies/x/.sets/1" "$data/copies/y/.sets"; printf '/some/where/.ai-containers\n' > "$data/copies/x/.sets/project"
  LAUNCHER="$book"
  launch SANDBOX_COPIES=on EXTRA_MOUNTS="$data" restricted ..
  refused "copies_of_others: of more than one" "shows the folder for the copies of ${two%/*} and 1 more, $data/copies:"
  : > "$data/copies/two/.sets/project"; : > "$data/copies/x/.sets/project"
  launch SANDBOX_COPIES=on EXTRA_MOUNTS="$data" restricted ..
  refused "copies_of_others: of who knows" "shows the folder for the copies of other projects, $data/copies:"

  # A launch that makes nothing notes its folder, too.
  mv "$list" "$TMP/list.kept"; printf '%s\n' "$two" > "$data/copies/two/.sets/project"; rm -rf "${data:?}/copies"/{x,y}
  LAUNCHER="$two"
  launch SANDBOX_COPIES=on SANDBOX_COPIES_DIR="$data/copies" restricted .. --copy 1
  is "copies_of_others: with --copy 1 alone" "$data/copies" "$(cat "$list" 2>&1)"
  LAUNCHER="$book"

  # A list that is too long, one that may not be read, a disk that is not there any more.
  { for (( i = 0; i < 1000; i++ )); do echo "/nowhere/$i"; done; echo "$data/copies"; } > "$list"
  launch SANDBOX_COPIES=on EXTRA_MOUNTS="$DEV/ui" restricted ..
  says "copies_of_others: a list that is cut says so" "COPIES: $list has more than 1000 lines, and what comes behind them is not looked at. Take out those whose folder is gone"
  if [[ "$(id -u)" != 0 ]]; then
    chmod 0 "$list"
    for copies in on off; do
      launch SANDBOX_COPIES=$copies restricted ..
      is "copies_of_others: $copies: a list that may not be read ends no launch" 0 "$RC"
      says_once "copies_of_others: $copies: and it is said" "COPIES: $list cannot be read, so this launch does not know where other projects have copies"
    done
    chmod 600 "$list"
  fi
  { printf '%s\n' "$HOME_DIR/dead/copies" "$data/copies"; for i in 1 2 3 4 5; do echo "$HOME_DIR/dead/$i"; done; } > "$list"; mkdir -p "$HOME_DIR/dead"/{copies,1,2,3,4,5}
  # shellcheck disable=SC2016  # the launcher's to expand
  in_the_launcher '_launch_copies_owners='"'"'[[ "$1" != */dead/* ]] || exec sleep 60
'"'"'"$_launch_copies_owners"'
  launch EXTRA_MOUNTS="$DEV/ui" restricted ..
  is "copies_of_others: folders that do not answer hold nobody up" 0 "$RC"
  says "copies_of_others: and it is said, with the line to take out" "COPIES: $HOME_DIR/dead/copies, where launches have kept copies, does not answer. Whether this launch shows it to a container goes by its name alone. If it is gone for good, take line 1 out of $list" \
    "COPIES: $HOME_DIR/dead/5, where launches have kept copies, does not answer. Whether this launch shows it to a container goes by its name alone. If it is gone for good, take line 7 out of $list"
  # Six of them, and one time limit for all.
  # shellcheck disable=SC2016  # the launcher's to expand
  in_the_launcher 'eval "timed$(declare -f _launch_copies_dirs)"; _launch_copies_dirs() { local t=${EPOCHREALTIME/[.,]/}; timed_launch_copies_dirs "$@"; echo "$(( (${EPOCHREALTIME/[.,]/} - t) / 1000 ))" > "$HOME/took"; }
'
  launch EXTRA_MOUNTS="$DEV/ui" restricted ..
  took="$(cat "$HOME_DIR/took")"
  if (( took < 4500 )); then pass "copies_of_others: all of them in the time of one"; else fail "copies_of_others: all of them in the time of one: $took ms"; fi
  launch SANDBOX_COPIES=on EXTRA_MOUNTS="$HOME_DIR/dead" restricted ..
  refused "copies_of_others: by its name it is still kept from a container" "ERROR: $HOME_DIR/dead, mounted writable at" "shows the folder for the copies of other projects, $HOME_DIR/dead/copies:"
  launch SANDBOX_COPIES=on EXTRA_MOUNTS="$data" restricted ..
  refused "copies_of_others: and those behind it are looked at" "shows the folder for the copies of ${two%/*}, $data/copies:"
  rm -rf "${HOME_DIR:?}/dead"; mv "$TMP/list.kept" "$list"

  # The list itself, where a container is given what it lies in.
  rm -rf "${SETS:?}"
  launch EXTRA_MOUNTS="$HOME_DIR/.ai-containers" restricted ..
  says "copies_of_others: a mount that shows the list is named" "         shows $list, by which launches know where other projects have copies: this container can change it."
  launch EXTRA_MOUNTS="$HOME_DIR/.ai-containers:ro" restricted ..
  silent_on "copies_of_others: but not a read-only one" "$list"

  rm -rf "${data:?}/copies"
  launch SANDBOX_COPIES=on EXTRA_MOUNTS="$data" restricted ..
  has "copies_of_others: once the folder is gone, nothing is left to show" "$data:/workspace/data:rw"
  silent_on "copies_of_others: nor to say" "for the copies"
}
OWN=" (for this set alone, and nothing on your computer runs it; launch from your own folder)"
case_planted_launcher() {
  local copy="$SETS/bookstore/1" twins="$SETS/bookstore/.sets/1/launcher" at
  world
  launch SANDBOX_COPIES=on SPECS_PATH="$DEV/specs" EXTRA_MOUNTS="$DEV/ui:copy" restricted ..
  has "planted_launcher: in the place of each copy's .ai-containers the container has a folder of its own, to write in" "$twins/bookstore/.ai-containers:/workspace/bookstore-1/.ai-containers:rw" \
    "$twins/specs/.ai-containers:/workspace/specs/.ai-containers:rw" "$twins/ui/.ai-containers:/workspace/ui/.ai-containers:rw"
  has_not "planted_launcher: and the copy's own nowhere" "$copy/bookstore/.ai-containers:" "$copy/specs/.ai-containers:" "$copy/ui/.ai-containers:"
  is "planted_launcher: both are empty" "|" "$(ls -A "$copy/bookstore/.ai-containers")|$(ls -A "$twins/bookstore/.ai-containers")"
  says "planted_launcher: which is said" "WRITABLE:  /workspace/bookstore-1/.ai-containers $OWN" "WRITABLE:  /workspace/ui/.ai-containers $OWN"
  silent_on "planted_launcher: and not that it is read-only" "READ-ONLY: /workspace/bookstore-1/.ai-containers"
  rmdir "$copy/specs/.ai-containers"
  launch SANDBOX_COPIES=on SPECS_PATH="$DEV/specs" restricted ..
  has "planted_launcher: where somebody removed the copy's own, too" ai-containers.copyset=bookstore/1 "$twins/specs/.ai-containers:/workspace/specs/.ai-containers:rw"
  is "planted_launcher: which is there again, to mount at" yes "$([[ -d "$copy/specs/.ai-containers" ]] && echo yes)"
  # In a set that has a folder of the container's own for it, and in one from before there were any.
  # On a disk that does not tell them apart: with the folder for the copies typed in other letters.
  for at in new old; do
    [[ "${SETS%/*}/AI-CONTAINERS-COPIES" -ef "$SETS" ]] || { echo "SKIP: planted_launcher: a folder for the copies in other letters: this disk tells them apart"; break; }
    rmdir "$copy/specs/.ai-containers"; [[ "$at" == new ]] || rm -rf "${twins:?}/specs" "${twins:?}.specs"
    launch SANDBOX_COPIES=on SANDBOX_COPIES_DIR="${SETS%/*}/AI-CONTAINERS-COPIES" SPECS_PATH="$DEV/specs" restricted ..
    is "planted_launcher: $at: also where SANDBOX_COPIES_DIR has other letters than the disk" "0 yes" "$RC $([[ -d "$copy/specs/.ai-containers" ]] && echo yes)"
  done
  # Another folder in the place of the copy, right when it is made: that one gets none.
  for at in new old; do
    rmdir "$copy/specs/.ai-containers"; mkdir "$TMP/theirs"
    [[ "$at" == new ]] || rm -rf "${twins:?}/specs" "${twins:?}.specs"
    printf '#!/usr/bin/env bash\nif [[ ( "${!#}" == ./.ai-containers || "${!#}" == %q ) && ! -L %q ]]; then command mv %q %q && ln -s %q %q; fi\nexec %q "$@"\n' \
      "$copy/specs/.ai-containers" "$copy/specs" "$copy/specs" "$copy/specs.away" "$TMP/theirs" "$copy/specs" "$(type -P mkdir)" > "$TMP/bin/mkdir"; chmod +x "$TMP/bin/mkdir"
    launch SANDBOX_COPIES=on SPECS_PATH="$DEV/specs" restricted ..; rm "$TMP/bin/mkdir"
    is "planted_launcher: $at: the premise: another folder is in the copy's place by then" yes "$([[ -L "$copy/specs" ]] && echo yes)"
    is "planted_launcher: $at: and nothing is made in it" "" "$(ls -A "$TMP/theirs")"
    rm "$copy/specs"; mv "$copy/specs.away" "$copy/specs"; rm -rf "${TMP:?}/theirs"
  done
}

# in_git: a world whose project keeps its launcher in git.
in_git() {
  world
  printf 'keep\n' > "$DEV/bookstore/.gitignore"
  g "$DEV/bookstore" add -f .gitignore .ai-containers; g "$DEV/bookstore" commit -qm launcher; g "$DEV/bookstore" push -q
}
case_own_launcher() {
  local copy="$SETS/bookstore/1/bookstore" twin="$SETS/bookstore/.sets/1/launcher/bookstore/.ai-containers" at=/workspace/bookstore-1/.ai-containers f
  in_git
  printf 'd="$(sed -n "s#^\\(.*/.verify-[^:]*\\):/run/ai-launcher:ro\\$#\\1#p" %q)"; tr "\\0" "\\n" < "$d/manifest" | paste -d" " - - - > %q\n' "$FAKE/run" "$FAKE/manifest" > "$FAKE/session"
  launch SANDBOX_COPIES=on restricted ..
  is "own_launcher: the premise: the project has it in git" yes "$([[ -f "$copy/.ai-containers/sandbox.sh" ]] && echo yes)"
  has "own_launcher: the container gets what the copy has of it, in a folder of its own" "$twin:$at:rw"
  is "own_launcher: all of it" "" "$(diff -r "$copy/.ai-containers" "$twin" 2>&1)"
  is "own_launcher: once, and nothing below it" 1 "$(grep -c -e ":$at" "$RUN")"
  has_not "own_launcher: the copy's own is not shown" "$copy/.ai-containers"
  says "own_launcher: it is said whose it is" "WRITABLE:  $at $OWN"
  silent_on "own_launcher: and not that it is read-only" "READ-ONLY: $at"
  is "own_launcher: it is checked again before the agent starts, by its number" "$(p_dev_ino "$twin") $at" "$(grep -F -e " $at" "$FAKE/manifest")"
  # What an agent does there is its set's work, and never comes to the copy's own.
  printf 'echo mine >> %q; echo x > %q\n' "$twin/sandbox.sh" "$twin/runme.sh" > "$FAKE/session"
  launch SANDBOX_COPIES=on restricted ..
  is "own_launcher: what an agent writes there does not come to the copy" "" "$(diff -r "$LAUNCHER" "$copy/.ai-containers" 2>&1 | grep -v ': \.agent-')"
  says_once "own_launcher: and holds the set, as other work does" "COPIES: set 1 holds unfinished work (bookstore: "
  rm "$FAKE/session"
  launch SANDBOX_COPIES=on restricted ..; has "own_launcher: so the next launch has another set" ai-containers.copyset=bookstore/2
  launch SANDBOX_COPIES=on restricted .. --copy 1; is "own_launcher: and the same folder again when it is asked for" mine "$(tail -n 1 "$twin/sandbox.sh")"
  # Nothing on this computer reads a file in it: at each of these a program would wait without end.
  find "$twin" -type f -print > "$TMP/files"; while IFS= read -r f; do own "$f"; rm "${f:?}"; mkfifo "$f"; done < "$TMP/files"
  if start run SANDBOX_COPIES=on restricted .. --copy 1; then ends; is "own_launcher: a launch reads none of its files, nor does the look behind it" "0 $(wc -l < "$TMP/files" | tr -d ' ')" "$RC $(find "$twin" -type p | wc -l | tr -d ' ')"; fi

  # A launcher elsewhere in the copy is one as ever: somebody can start it.
  in_git; launch SANDBOX_COPIES=on restricted ..
  mkdir -p "$copy/tools/x" "$twin/nested"; cp -Rp "$LAUNCHER" "$copy/tools/x/.ai-containers"; cp "$LAUNCHER"/{sandbox,sandbox-common}.sh "$twin/nested/"
  launch SANDBOX_COPIES=on restricted .. --copy 1
  has "own_launcher: a launcher elsewhere in the copy is read-only, as it was" "$copy/tools/x/.ai-containers:/workspace/bookstore-1/tools/x/.ai-containers:ro" "$twin:$at:rw"
  says "own_launcher: with its line" "READ-ONLY: /workspace/bookstore-1/tools/x/.ai-containers  (this is a copy; launch from your own folder)"
  is "own_launcher: one in the container's own folder is nobody's here" 1 "$(grep -c -e ":$at" "$RUN")"
  # A link that came to your own launcher by git, and leads into what the container writes.
  ln -s "$twin/sandbox.conf" "$LAUNCHER/theirs.conf"
  launch SANDBOX_COPIES=on restricted .. --copy 1
  says "own_launcher: a link of yours that leads there is named" "WARNING: launcher link $LAUNCHER/theirs.conf leads somewhere the agent can change:" "         it can change $twin/sandbox.conf (at $at/sandbox.conf), which the host reads through it."

  # A set of an older launcher: nobody touches it while a container has it, and then it gets the folder.
  in_git; launch SANDBOX_COPIES=on restricted ..; own "$twin"; rm -rf "${SETS:?}/bookstore/.sets/1/launcher" "${SETS:?}/bookstore/.sets/1/launcher.bookstore"
  printf 'bookstore/1||bookstore-1-9\n' > "$FAKE/sets"
  launch SANDBOX_COPIES=on restricted ..
  has "own_launcher: a set that the container of an older launcher has stays as it is" ai-containers.copyset=bookstore/2; is "own_launcher: with nothing new in it" "" "$(ls -d "$SETS/bookstore/.sets/1/launcher"* 2>/dev/null)"
  : > "$FAKE/sets"; launch SANDBOX_COPIES=on restricted ..; has "own_launcher: once it is free, it gets the folder" ai-containers.copyset=bookstore/1 "$twin:$at:rw"

  # Where there can be none, the copy's own is mounted read-only, as an older launcher did, and that is said.
  in_git; launch SANDBOX_COPIES=on restricted ..; rm -rf "${SETS:?}/bookstore/.sets/1/launcher" "${SETS:?}/bookstore/.sets/1/launcher.bookstore"
  printf 'gitdir: ../.git/modules/x\n' > "$copy/.ai-containers/.git"
  launch SANDBOX_COPIES=on restricted .. --copy 1
  has "own_launcher: with a .git in it the copy's own is read-only" "$copy/.ai-containers:$at:ro"; has_not "own_launcher: and nothing else is mounted there" "$twin"
  says "own_launcher: as is said, and why" "COPIES: .ai-containers of bookstore is read-only in this container, since it could get none of its own: it has a .git in it" "READ-ONLY: $at  (this is a copy; launch from your own folder)"
  silent_on "own_launcher: and not that agents can change it" WRITABLE
  # One that is gone, or is something else, ends the launch: the copy's own does not stand for it.
  in_git; launch SANDBOX_COPIES=on restricted ..; own "$twin"; rm -rf "${twin:?}"
  launch SANDBOX_COPIES=on restricted .. --copy 1; refused "own_launcher: somebody removed it" "ERROR: $twin is not there any more, and what was changed in it and not committed went with it"
  ln -s "$LAUNCHER" "$twin"; launch SANDBOX_COPIES=on restricted .. --copy 1; refused "own_launcher: a link stands in its place" "ERROR: $twin is a link, or no folder"
  is "own_launcher: nobody has the set after that" "" "$(held bookstore)"
}

case_git_internals() {
  local copy="$SETS/bookstore/1/bookstore/.git" theirs="$SETS/bookstore/.sets/1/container/bookstore"
  world
  launch SANDBOX_COPIES=on restricted ..
  has "git_internals: settings and hooks are read-only in a copy, and are those made for the container" \
    "$theirs/config:/workspace/bookstore-1/.git/config:ro" "$theirs/hooks:/workspace/bookstore-1/.git/hooks:ro"
  has "git_internals: the rest that the host's git reads is the copy's own" \
    "$copy/commondir:/workspace/bookstore-1/.git/commondir:ro" "$copy/config.worktree:/workspace/bookstore-1/.git/config.worktree:ro"
  has_not "git_internals: the copy's own settings and hooks are not shown" "$copy/config:" "$copy/hooks:"
  # A copy from before there was such a folder: its own files are the whole of them.
  own "$theirs"; rm -rf "${theirs:?}"
  launch SANDBOX_COPIES=on restricted ..
  has "git_internals: in an older set all of it is the copy's own" "$copy/config:/workspace/bookstore-1/.git/config:ro" \
    "$copy/hooks:/workspace/bookstore-1/.git/hooks:ro" "$copy/commondir:/workspace/bookstore-1/.git/commondir:ro" "$copy/config.worktree:/workspace/bookstore-1/.git/config.worktree:ro"
  has_not "git_internals: and nothing else is mounted for it" "$SETS/bookstore/.sets/1/container"
  says_once "git_internals: which is said, with how to have it otherwise" "COPIES: set 1 has no record of the settings and hooks of bookstore, so the container gets those that the copy itself has. A new set has them all: cd $LAUNCHER && ./sandbox.sh --copy new restricted .."
  says "git_internals: which is said as ever" "READ-ONLY: /workspace/bookstore-1/.git: config, config.worktree, commondir, hooks  (what your host's git runs; change them on the host, while no container has this folder)"
  is "git_internals: and a copy's place is checked again before the agent starts" yes \
    "$(printf 'd="$(sed -n "s#^\\(.*/.verify-[^:]*\\):/run/ai-launcher:ro\\$#\\1#p" %q)"; tr "\\0" "\\n" < "$d/manifest" > %q\n' "$FAKE/run" "$FAKE/manifest" > "$FAKE/session"
      launch SANDBOX_COPIES=on restricted ..; grep -qx /workspace/bookstore-1 "$FAKE/manifest" && echo yes)"
}

# with_submodule: gives bookstore the submodule lib, and both a setting that runs a program
# and a hook.
with_submodule() {
  local git="$DEV/bookstore/.git"
  g "$DEV/bookstore" submodule add -q "$(git -C "$DEV/lib" remote get-url origin)" lib
  g "$DEV/bookstore" commit -qm lib; g "$DEV/bookstore" push -q
  g "$DEV/bookstore" config alias.top '!echo top'
  git config --file "$git/modules/lib/config" alias.below '!echo below' || scaffold "a setting of the submodule"
  printf '#!/bin/sh\n' > "$git/hooks/pre-commit"; printf '#!/bin/sh\n' > "$git/modules/lib/hooks/pre-push"
  chmod +x "$git/hooks/pre-commit" "$git/modules/lib/hooks/pre-push"
}
hooks_in() { (cd "$1" && for f in *; do case "$f" in '*'|*.sample) ;; *) printf '%s ' "$f" ;; esac; done); }   # <folder>
# Docker Desktop on a Mac gives a folder that something is mounted over a new change time. So the launch puts
# those of each copy on record, for the library, which goes by such a time.
case_mounted_over() {
  local list="$SETS/bookstore/.sets/1/over" mine="$SETS/bookstore/1/bookstore/tools/x"
  over() { LC_ALL=C sort "$list.$1" 2>/dev/null | tr '\n' ' '; }
  world; with_submodule
  launch SANDBOX_COPIES=on SPECS_PATH="$DEV/specs" restricted ..
  # (On a Mac the launcher cannot be told that it is elsewhere: the programs are the Mac's.)
  [[ "$OSTYPE" == darwin* ]] || is "mounted_over: elsewhere nothing is on record" "0 none" "$RC $(over bookstore)$([[ -e "$list.bookstore" ]] || echo none)"
  # A launcher that lies deeper is mounted over itself, and so is each folder on the way there. (The times
  # by which a container on a Mac knows its mounts cannot be asked for here.)
  mkdir -p "$mine"; : > "$mine/sandbox.sh"; : > "$mine/sandbox-common.sh"
  launch OSTYPE=darwin99 SANDBOX_MOUNT_TIME_CHECK=off SANDBOX_COPIES=on SPECS_PATH="$DEV/specs" restricted .. --copy 1
  is "mounted_over: each folder of the copy, in .git, on the way to a launcher, and a submodule's too" \
    ".ai-containers .git .git/hooks .git/modules .git/modules/lib .git/modules/lib/hooks lib tools tools/x " "$(over bookstore)"
  is "mounted_over: those are the ones that docker is given" "$(over bookstore)" \
    "$(sed -n 's#^.*:/workspace/bookstore-1/\([^:]*\):r[ow]$#\1#p' "$RUN" | LC_ALL=C sort -u | while IFS= read -r f; do [[ ! -d "$SETS/bookstore/1/bookstore/$f" ]] || printf '%s ' "$f"; done)"
  is "mounted_over: and of the other copy its own" ".ai-containers .git .git/hooks " "$(over specs)"
}
case_for_container() {
  local copy="$SETS/bookstore/1/bookstore/.git" theirs="$SETS/bookstore/.sets/1/container/bookstore" at=/workspace/bookstore-1/.git
  local git="$DEV/bookstore/.git" id
  world; with_submodule
  g "$DEV/bookstore" config core.hooksPath .husky/_
  printf 'd="$(sed -n "s#^\\(.*/.verify-[^:]*\\):/run/ai-launcher:ro\\$#\\1#p" %q)"; tr "\\0" "\\n" < "$d/manifest" | paste -d" " - - - > %q\n' "$FAKE/run" "$FAKE/manifest" > "$FAKE/session"
  launch SANDBOX_COPIES=on restricted ..
  has "for_container: settings and hooks, the submodule's too, are mounted from the set's records" \
    "$theirs/config:$at/config:ro" "$theirs/hooks:$at/hooks:ro" "$theirs/modules/lib/config:$at/modules/lib/config:ro" "$theirs/modules/lib/hooks:$at/modules/lib/hooks:ro"
  has "for_container: beside the copy's own placeholders" "$copy/commondir:$at/commondir:ro" "$copy/config.worktree:$at/config.worktree:ro" \
    "$copy/modules/lib/commondir:$at/modules/lib/commondir:ro" "$copy/modules/lib/config.worktree:$at/modules/lib/config.worktree:ro"
  has "for_container: and the folders on the way are pinned as ever" "$copy:$at:rw" "$copy/modules:$at/modules:rw" "$copy/modules/lib:$at/modules/lib:rw"
  has_not "for_container: none of the copy's own is shown" "$copy/config:" "$copy/hooks:" "$copy/modules/lib/config:" "$copy/modules/lib/hooks:"
  is "for_container: the container has the original's settings and hooks" "!echo top|pre-commit |!echo below|pre-push " \
    "$(git config --file "$theirs/config" alias.top)|$(hooks_in "$theirs/hooks")|$(git config --file "$theirs/modules/lib/config" alias.below)|$(hooks_in "$theirs/modules/lib/hooks")"
  is "for_container: the copy on the host has none of them" "|||" \
    "$(git config --file "$copy/config" alias.top)|$(hooks_in "$copy/hooks")|$(git config --file "$copy/modules/lib/config" alias.below)|$(hooks_in "$copy/modules/lib/hooks")"
  for id in config hooks modules/lib/config modules/lib/hooks; do
    is "for_container: $id is checked again before the agent starts" "$(stat -c '%d %i' "$theirs/$id" 2>/dev/null || stat -f '%d %i' "$theirs/$id") $at/$id" "$(grep -E " $at/$id\$" "$FAKE/manifest")"
  done
  rm "$FAKE/session"
  says "for_container: whose they are is said" "READ-ONLY: $at: config, config.worktree, commondir, hooks  (settings and hooks as $DEV/bookstore had them when this copy was made)" \
    "READ-ONLY: $at/modules/lib: config, config.worktree, commondir, hooks  (settings and hooks as $DEV/bookstore had them when this copy was made)"
  # What of it runs programs is named where the user can change it.
  says_once "for_container: the original's programs are named" "NOTE: $git is about to be copied, and its config sets"
  says_once "for_container: and its submodule's" "NOTE: $git/modules/lib was copied for this container, and its config sets"
  says_once "for_container: with the hooks" "NOTE: $git/modules/lib was copied for this container, and its hooks/"
  says "for_container: and where to look" "        cat -v $git/modules/lib/config" "        ls -l $git/modules/lib/hooks"
  silent_on "for_container: nothing is said of the copy, where the host's git finds none" "$SETS/"
  silent_on "for_container: nor that its git takes hooks from a folder of the agent's" "runs its git hooks from"
  # The session is over: neither the short settings nor the empty hooks are its work.
  silent_on "for_container: afterwards nothing is taken for a change of the agent's" "changed while the container ran"
  silent_on "for_container: nor for something it made" "the session made"
  launch SANDBOX_COPIES=on restricted ..
  has "for_container: the set is free, and the next launch has the same" ai-containers.copyset=bookstore/1 "$theirs/config:$at/config:ro" "$theirs/modules/lib/hooks:$at/modules/lib/hooks:ro"
  silent_on "for_container: which names no program again" "NOTE: "
  launch SANDBOX_COPIES=on restricted .. --copy new
  has "for_container: nor does another set, which has its own" "$SETS/bookstore/.sets/2/container/bookstore/config:/workspace/bookstore-2/.git/config:ro"
  silent_on "for_container: about the same original" "NOTE: "
}
case_read_only_copy() {
  # As in windows_drive: a copy that is mounted read-only whole, where nothing is overlaid.
  world
  g "$DEV/specs" config alias.top '!echo top'
  # shellcheck disable=SC2016  # the launcher's to expand
  in_the_launcher '_win_fs() { [[ "$1" == "$HOME/ai-containers-copies"* ]]; }'
  printf 'd="$(sed -n "s#^\\(.*/.verify-[^:]*\\):/run/ai-launcher:ro\\$#\\1#p" %q)"; tr "\\0" "\\n" < "$d/manifest" > %q\n' "$FAKE/run" "$FAKE/manifest" > "$FAKE/session"
  launch SANDBOX_COPIES=specs SPECS_PATH="$DEV/specs" restricted ..
  has "read_only_copy: the container has the original's settings and hooks there, too" "$SETS/bookstore/1/specs:/workspace/specs:ro" \
    "$SETS/bookstore/.sets/1/container/specs/config:/workspace/specs/.git/config:ro" "$SETS/bookstore/.sets/1/container/specs/hooks:/workspace/specs/.git/hooks:ro"
  has_not "read_only_copy: no .ai-containers to write in, since nobody can write around it" /workspace/specs/.ai-containers
  is "read_only_copy: checked again as well" "2" "$(grep -cxE '/workspace/specs/.git/(config|hooks)' "$FAKE/manifest")"
  rm "$FAKE/session"
}
case_mounts_file() {
  local theirs="$SETS/bookstore/.sets/1/container/bookstore" copy="$SETS/bookstore/1/bookstore/.git" kept="$TMP/kept" line
  world; with_submodule
  launch SANDBOX_COPIES=on restricted ..
  own "$theirs"; own "$copy"; own "$kept"
  rm -rf "${kept:?}"; mkdir "$kept"; cp -Rp "$theirs" "$kept/for"; cp -Rp "$copy" "$kept/copy"
  back() { rm -rf "${theirs:?}" "${copy:?}"; cp -Rp "$kept/for" "$theirs"; cp -Rp "$kept/copy" "$copy"; }
  no() {  # <what> <text>…: a launch in this set is refused with that, and says how to go on
    launch SANDBOX_COPIES=on restricted .. --copy 1
    refused "mounts_file: $1" "ERROR: the settings and hooks for the container cannot be put into the copy $SETS/bookstore/1/bookstore:" "${@:2}" \
      "refusing the launch" "To work in another set: cd $LAUNCHER && ./sandbox.sh --copy new restricted .." "./copies.sh rm 1"
    is "mounts_file: $1: nobody has the set" "" "$(held bookstore)"
    back
  }
  for line in ../../../2/bookstore/.git/config modules/../config modules/lib/../../config ./config modules/./lib/config /etc/passwd "$copy/config" \
    modules//config info/exclude commondir hooks/pre-commit 'config ' 'config:rw' 'modules/a b/config' '' $'modules/\e[2J/config' modules/config; do
    printf '%s\n' "$line" >> "$theirs/mounts"
    no "the line [${line//[^a-zA-Z0-9 .:\/]/?}]" "container/bookstore/mounts has a line that none of its kind has: "
  done
  printf 'config' >> "$theirs/mounts"                    # twice, and without an end: that is the same line
  launch SANDBOX_COPIES=on restricted ..
  has "mounts_file: a line that is there twice is one mount" "$theirs/config:/workspace/bookstore-1/.git/config:ro"
  back
  printf 'modules/gone/config\nmodules/gone/hooks\n' >> "$theirs/mounts"
  no "a line for something that is not there" "container/bookstore/mounts names modules/gone/config, which is no file in $theirs, or behind a link"
  grep -vx hooks "$theirs/mounts" > "$TMP/fewer"; cat "$TMP/fewer" > "$theirs/mounts"; no "a line that is missing" "container/bookstore/mounts does not name hooks"
  grep -vx modules/lib/config "$theirs/mounts" > "$TMP/fewer"; cat "$TMP/fewer" > "$theirs/mounts"; no "one of a submodule" "container/bookstore/mounts does not name modules/lib/config"
  : > "$theirs/mounts"; no "an empty list" "container/bookstore/mounts does not name config"
  rm "$theirs/mounts"; no "no list" "$theirs has no list of them (mounts)"
  mv "$theirs/mounts" "$TMP/list"; ln -s "$TMP/list" "$theirs/mounts"; no "a link in its place" "$theirs has no list of them (mounts)"
  rm "$TMP/list"
  mkdir "$TMP/elsewhere"; rm -rf "${theirs:?}/hooks"; ln -s "$TMP/elsewhere" "$theirs/hooks"; no "a link in the place of the hooks" "names hooks, which is no folder in $theirs, or behind a link"
  mv "$theirs/modules" "$TMP/elsewhere/modules"; ln -s "$TMP/elsewhere/modules" "$theirs/modules"; no "a link on the way" "names modules/lib/config, which is no file in $theirs, or behind a link"
  rm -rf "${TMP:?}/elsewhere"
  rm "$theirs/config"; mkdir "$theirs/config"; no "a folder in the place of the settings" "names config, which is no file in $theirs, or behind a link"
  rm -rf "${theirs:?}"; ln -s "$kept/for" "$theirs"; no "a link in the place of all of it" "$theirs has no list of them (mounts)"
  rm -rf "${theirs:?}"; : > "$theirs"; no "a file in its place" "$theirs has no list of them (mounts)"
  # In the copy itself: docker would make what is not there, and follow what leads elsewhere.
  rm -rf "${copy:?}/modules/lib"; no "a submodule that somebody removed from the copy" "names modules/lib/config, which is no file in $copy, or behind a link"
  mv "$copy/hooks" "$copy/hooks.old"; ln -s hooks.old "$copy/hooks"; no "a link in the copy" "names hooks, which is no folder in $copy, or behind a link"
  # git makes no hooks folder for itself, and other programs drop an empty one.
  rmdir "$copy/hooks" "$copy/modules/lib/hooks"
  launch SANDBOX_COPIES=on restricted .. --copy 1
  has "mounts_file: an empty hooks folder that went is made again" "$theirs/hooks:/workspace/bookstore-1/.git/hooks:ro" "$theirs/modules/lib/hooks:/workspace/bookstore-1/.git/modules/lib/hooks:ro"
  is "mounts_file: in the copy" "hooks hooks" "$(cd "$copy" && ls -d hooks) $(cd "$copy/modules/lib" && ls -d hooks)"
  back
  # The overlay does not come by one of them: then it would not be protected.
  # shellcheck disable=SC2016  # the launcher's to expand
  in_the_launcher 'eval "all_$(declare -f git_dirs_in)"; git_dirs_in() { local -n _few=$1; local _d; local -a _keep=(); all_git_dirs_in "$@"; for _d in ${_few[@]+"${_few[@]}"}; do [[ "$_d" == */modules/* ]] || _keep+=("$_d"); done; _few=(${_keep[@]+"${_keep[@]}"}); }'
  launch SANDBOX_COPIES=on restricted .. --copy 1
  refused "mounts_file: one that is found by nobody else" "ERROR: $copy/modules/lib/config is not among what this launch holds read-only"
}
case_own_settings() {
  # A container on a Mac reaches the copy's own settings as .git/CONFIG, past the mount. When
  # it ends they are put back, but not where the launcher was killed.
  local git="$SETS/bookstore/1/bookstore/.git"
  world; with_submodule
  launch SANDBOX_COPIES=on restricted ..
  silent_on "own_settings: nothing is said of a copy as it was made" "WARNING: $SETS"
  # It leaves work as well, so the next launch passes over the set.
  # shellcheck disable=SC2016  # the session's to expand
  printf 'f=%q/CONFIG; [[ "$f" -ef %q/config ]] || f=%q/config\nprintf "[core]\\n\\tfsmonitor = ./planted\\n" >> "$f"; echo x > %q/../new; : > %q; exec sleep 20\n' "$git" "$git" "$git" "$git" "$FAKE/planted" > "$FAKE/session"
  if start planted SANDBOX_COPIES=on restricted ..; then signal KILL; wait "$STARTED" 2>/dev/null; fi
  rm "$FAKE/session"; rm -f "$FAKE/state"
  if [[ "$OSTYPE" == darwin* ]]; then
    is "own_settings: on a Mac it cannot, since the file is locked" "" "$(git config --file "$git/config" core.fsmonitor)"
    # As on a disk that knows no such lock.
    unlocked "$git"; git config --file "$git/config" core.fsmonitor ./planted
  fi
  is "own_settings: the premise: it is still there" ./planted "$(git config --file "$git/config" core.fsmonitor)"
  launch SANDBOX_COPIES=on restricted ..
  has "own_settings: the next launch has another set" ai-containers.copyset=bookstore/2
  says_once "own_settings: and names what is new in the one it passed over" "WARNING: $git is not as it was made. New in it: \"core.fsmonitor\"."
  silent_on "own_settings: nothing of its own" "WARNING: $SETS/bookstore/2"
  launch SANDBOX_COPIES=on restricted .. --copy 1
  has "own_settings: who goes on in that set" ai-containers.copyset=bookstore/1
  silent_on "own_settings: is not told again what a launch has said" "WARNING: $git is not as it was made"
  git config --file "$git/config" core.fsmonitor ./another
  launch SANDBOX_COPIES=on restricted .. --copy 1
  is "own_settings: something new is told, and once in a launch" 1 "$(grep -cF "WARNING: $git is not as it was made" "$ERR")"
  git config --file "$git/config" --unset core.fsmonitor
  git config --file "$git/modules/lib/config" alias.x '!y'
  launch SANDBOX_COPIES=on restricted .. --copy 2
  says_once "own_settings: a submodule's settings as well, whichever set a launch has" "WARNING: $git/modules/lib is not as it was made. New in it: \"alias.x\"."
  git config --file "$git/modules/lib/config" --remove-section alias
  # What the session itself left, and nobody put back.
  printf 'printf "#!/bin/sh\\n" > %q/hooks/pre-commit\n' "$git" > "$FAKE/session"
  launch SANDBOX_COPIES=on restricted .. --copy 1
  says_once "own_settings: right after the container" "WARNING: $git is not as it was made. New in it: \"hooks/pre-commit\"."
  rm "$FAKE/session" "$git/hooks/pre-commit"
  launch SANDBOX_COPIES=on restricted .. --copy 1
  silent_on "own_settings: and then nothing any more" "WARNING: $SETS"
  # The same once more, by another container.
  printf 'printf "#!/bin/sh\\n" > %q/hooks/pre-commit\n' "$git" > "$FAKE/session"
  launch SANDBOX_COPIES=on restricted .. --copy 1
  says_once "own_settings: planted again after somebody took it out, it is told again" "WARNING: $git is not as it was made. New in it: \"hooks/pre-commit\"."
  rm "$FAKE/session" "$git/hooks/pre-commit"

  # A repository of its own in the copy: said when that container has ended, or by the next
  # launch where its launcher was killed.
  # shellcheck disable=SC2016  # the session's to expand
  printf 'git init -q %q/../sub; git config --file %q/../sub/.git/config core.fsmonitor ./planted\n' "$git" "$git" > "$FAKE/session"
  launch SANDBOX_COPIES=on restricted .. --copy 1
  says_once "own_settings: a repository that the container made in the copy" "WARNING: ${git%/.git}/sub/.git is of another repository in this copy, and has"
  says "own_settings: with what is in it" '         more in it than git writes there: "core.fsmonitor".'
  rm -rf "${git:?}/../sub"; rm "$FAKE/session"
  # shellcheck disable=SC2016  # the session's to expand
  printf 'git init -q %q/../other; git config --file %q/../other/.git/config core.fsmonitor ./planted; : > %q; exec sleep 20\n' "$git" "$git" "$FAKE/planted-2" > "$FAKE/session"
  if start planted-2 SANDBOX_COPIES=on restricted .. --copy 1; then signal KILL; wait "$STARTED" 2>/dev/null; fi
  rm "$FAKE/session"; rm -f "$FAKE/state"
  launch SANDBOX_COPIES=on restricted ..
  says_once "own_settings: and by the next launch, where the launcher was killed" "WARNING: ${git%/.git}/other/.git is of another repository in this copy, and has"
}
# locks: which of the copy's files are locked, by their names below .git.
locks() { (cd "$1" && /usr/bin/find . -flags +uchg -print | sed 's#^\./##' | LC_ALL=C sort | tr '\n' ' '); }
case_locked() {
  # On a Mac a read-only mount of one file does not hold it: it has another name there
  # (.git/CONFIG), and git on the host puts a new file in its place. So those of a copy are locked
  # on the disk while the container runs.
  local copy="$SETS/bookstore/1/bookstore/.git" recs="$SETS/bookstore/.sets/1" all signal state was miss f
  if [[ "$OSTYPE" != darwin* ]]; then echo "SKIP: locked: chflags, which only a Mac has"; return; fi
  world; with_submodule
  all="commondir config config.worktree modules/lib/commondir modules/lib/config modules/lib/config.worktree "
  cat > "$FAKE/session" <<SESSION
cd '$copy' || exit 9
/usr/bin/find . -flags +uchg -print | sed 's#^\./##' | LC_ALL=C sort | tr '\n' ' ' > '$FAKE/locked'
for f in config CONFIG commondir modules/lib/config modules/LIB/Config; do
  { echo x >> "\$f"; } 2>/dev/null && echo "wrote \$f"
  { : > "\$f"; } 2>/dev/null && echo "emptied \$f"
  chmod 600 "\$f" 2>/dev/null && echo "chmod \$f"
  mv "\$f" gone 2>/dev/null && echo "moved \$f"
  { echo y > new; mv -f new "\$f"; } 2>/dev/null && echo "replaced \$f"
  ln -sf /etc/hosts "\$f" 2>/dev/null && echo "linked \$f"
  ln "\$f" hard 2>/dev/null && echo "a second name for \$f"
  rm -f "\$f" 2>/dev/null && echo "removed \$f"
done > '$FAKE/done'
git config --file config user.name x 2> '$FAKE/git-said' && echo "git wrote it" >> '$FAKE/done'
exit 4
SESSION
  rm -f "${FAKE:?}/timed"
  launch SANDBOX_COPIES=on restricted ..
  is "locked: while the container runs, what is read-only one by one is locked, in a submodule too" "$all" "$(cat "$FAKE/locked")"
  # The lock changes a file, and the container knows it by when it was last changed: the fake docker has
  # compared (mounts), and here is that it did so for what is mounted from the copy itself.
  miss=""; for f in .git/commondir .git/config .git/config.worktree .git/modules/lib/commondir .git/modules/lib/config.worktree lib/.git; do
    grep -qxF -e "/workspace/bookstore-1/$f" "$FAKE/timed" 2>/dev/null || miss+=" $f"
  done
  is "locked: and the launch has written down when each of these files was last changed, after the lock" "" "$miss"
  is "locked: nothing gets past it, by any name, and git on this machine does not either" "" "$(cat "$FAKE/done")"
  is "locked: git says so" "error: could not write config file config: Operation not permitted" "$(cat "$FAKE/git-said")"
  is "locked: afterwards nothing is, with no word of it, and the launch ends as its container did" "4 " "$RC $(locks "$copy")$(ls "$recs/locked" 2>/dev/null)"
  silent_on "locked: nothing is said of settings that changed" "changed while the container ran"
  # Yours stay, one that you locked too.
  printf ':\n' > "$FAKE/session"
  /usr/bin/chflags uchg "$copy/config.worktree"; g "$DEV/lib" config user.name me
  launch SANDBOX_COPIES=on EXTRA_MOUNTS="$DEV/lib" restricted .. --copy 1
  is "locked: a file that you have locked stays so" "0 config.worktree " "$RC $(locks "$copy")"
  /usr/bin/chflags nouchg "$copy/config.worktree"
  cat > "$FAKE/session" <<< "/usr/bin/find '$DEV' -flags +uchg -print > '$FAKE/locked'"
  launch SANDBOX_COPIES=on EXTRA_MOUNTS="$DEV/lib" restricted .. --copy 1
  is "locked: nothing in a folder of yours is, where your own git config would fail" "" "$(cat "$FAKE/locked")"
  # Unless you want it (tests/test-mac-git-lock.sh). Then the copy's own files are none of those.
  cat > "$FAKE/session" <<SESSION
/usr/bin/find '$DEV' -flags +uchg -print | sed 's#^.*/dev/##' | LC_ALL=C sort | tr '\n' ' ' > '$FAKE/locked'
cat '$HOME_DIR/.ai-containers/.git-locks'/[1-9]*/file | tr '\0' '\n' | sed -n 's#^/.*/home/##p' | LC_ALL=C sort | tr '\n' ' ' > '$FAKE/on-record'
SESSION
  was="lib/.git/commondir lib/.git/config lib/.git/config.worktree "
  launch SANDBOX_COPIES=on SANDBOX_GIT_LOCK=on EXTRA_MOUNTS="$DEV/lib" restricted .. --copy 1
  is "locked: with SANDBOX_GIT_LOCK=on they are there as well" "$was" "$(cat "$FAKE/locked")"
  is "locked: and those alone are on record for it, none of the copy" "dev/${was// lib/ dev/lib}" "$(cat "$FAKE/on-record")"
  is "locked: and nothing is afterwards" "0 " "$RC $(locks "$copy")$(/usr/bin/find "$DEV" -flags +uchg -print)"
  # Every way out of a launch.
  printf 'exit 125\n' > "$FAKE/session"
  launch SANDBOX_COPIES=on restricted .. --copy 1
  is "locked: docker fails: nothing is" "125 " "$RC $(locks "$copy")"
  # docker run has returned, and the container goes on: somebody left it with Ctrl-P Ctrl-Q, or the client was
  # ended. Or nobody can say whether it does.
  printf ':\n' > "$FAKE/session"; : > "$FAKE/detached"
  launch SANDBOX_COPIES=on restricted .. --copy 1
  is "locked: the container goes on when docker run has returned: they still are" "0 $all" "$RC $(locks "$copy")"
  rm "$FAKE/detached"; rm -f "$FAKE/state"
  launch SANDBOX_COPIES=on restricted .. --copy 1
  is "locked: and the next launch of the set takes them off" "0 " "$RC $(locks "$copy")$(ls "$recs/locked" 2>/dev/null)"
  : > "$FAKE/hangs"; launch SANDBOX_COPIES=on restricted .. --copy 1; rm "$FAKE/hangs"
  is "locked: docker does not say whether the container goes on: they still are" "0 $all" "$RC $(locks "$copy")"
  printf ': > "%s/running"; exec sleep 20\n' "$FAKE" > "$FAKE/session"
  for signal in HUP TERM; do for state in exited running; do
    if start running SANDBOX_COPIES=on restricted .. --copy 1; then
      is "locked: the premise: they are ($signal, $state)" "$all" "$(locks "$copy")"
      echo "$state" > "$FAKE/state"; signal "$signal"; ends
      # Where the container goes on, somebody can still write there.
      was=""; [[ "$state" != running ]] || was="$all"
      is "locked: $signal, and the container is $state: they are as that says" "$was" "$(locks "$copy")"
    fi
    rm -f "$FAKE/state"
  done; done
  if start running SANDBOX_COPIES=on restricted .. --copy 1; then signal KILL; wait "$STARTED" 2>/dev/null; fi
  rm "$FAKE/session"; rm -f "$FAKE/state"
  is "locked: the launcher was killed: they still are" "$all" "$(locks "$copy")"
  launch SANDBOX_COPIES=on restricted .. --copy 1
  is "locked: the next launch of the set ends it, and starts" "0 " "$RC $(locks "$copy")$(ls "$recs/locked" 2>/dev/null)"
  # Of its record it believes only what can be true.
  : > "$DEV/mine"; /usr/bin/chflags uchg "$DEV/mine"; ln -s "$DEV" "$copy/way"
  printf '%s\0' "$DEV/mine" "$copy/way/mine" "$copy/../../../../../dev/mine" > "$recs/locked"
  launch SANDBOX_COPIES=on restricted .. --copy 1
  is "locked: no lock of yours goes by what stands in the record" "0 mine " "$RC $(cd "$DEV" && /usr/bin/find mine -flags +uchg | tr '\n' ' ')"
  /usr/bin/chflags nouchg "$DEV/mine"; rm "$copy/way"
  # The folder for the copies in other letters than on the disk, where that is one to it.
  mkdir "$HOME_DIR/Copies"
  if [[ "$HOME_DIR/copies" -ef "$HOME_DIR/Copies" ]]; then
    printf '/usr/bin/find "%s" -flags +uchg -print > "%s/locked"\n' "$HOME_DIR/Copies" "$FAKE" > "$FAKE/session"
    launch SANDBOX_COPIES=on SANDBOX_COPIES_DIR="$HOME_DIR/copies" restricted ..
    # Below .git as above, and the file .git in the submodule's folder.
    is "locked: the folder for the copies in other letters: they are as well" "$(printf '.git/%s ' $all)lib/.git" \
      "$(sed 's#^.*/bookstore/1/bookstore/##' "$FAKE/locked" | LC_ALL=C sort | tr '\n' ' ' | sed 's/ $//')"
    is "locked: and are not afterwards" "0 " "$RC $(/usr/bin/find "$HOME_DIR/Copies" -flags +uchg -print)"
    rm "$FAKE/session"
  fi
  # A launcher that finds none of them: it says so.
  cp "$LAUNCHER/sandbox.sh" "$TMP/whole.sh"
  # shellcheck disable=SC2016  # the launcher's to expand
  in_the_launcher 'eval "$(declare -f _copy_of | sed "s/return 0/return 1/")"'
  launch SANDBOX_COPIES=on restricted .. --copy 1
  says_once "locked: not one was locked, which is said" "NOTE: the settings of the copies could not all be locked on this disk (none of their files was found)."
  cp "$TMP/whole.sh" "$LAUNCHER/sandbox.sh"
  # A disk that knows no such lock.
  printf '#!/bin/sh\necho "$2: no such thing" >&2\nexit 1\n' > "$TMP/bin/no-lock"; chmod +x "$TMP/bin/no-lock"
  # shellcheck disable=SC2016  # the launcher's to expand
  in_the_launcher 'eval "$(declare -f _copy_lock | sed "s#/usr/bin/chflags -h uchg#no-lock uchg#")"'
  launch SANDBOX_COPIES=on restricted .. --copy 1
  is "locked: a disk that cannot: it starts all the same" "0 " "$RC $(locks "$copy")"
  says_once "locked: with one line on it" "NOTE: the settings of the copies could not all be locked on this disk ($copy/config: no such thing)."
  # What is for your own folders does not do it for the copies: the next launch of the set would not know of it.
  printf '%s\n' "/usr/bin/find '$copy' -flags +uchg -print > '$FAKE/locked'" > "$FAKE/session"
  launch SANDBOX_COPIES=on SANDBOX_GIT_LOCK=on restricted .. --copy 1
  is "locked: and SANDBOX_GIT_LOCK=on takes no file of a copy for one of yours" "0 " "$RC $(cat "$FAKE/locked")"
  rm "$FAKE/session"
}
case_links_left() {
  # What the check after a session says of a link in a .git (tests/test-git-internals-ro-links.sh)
  # it says of a copy as well: people open those in an editor, and that fetches.
  local copy="$SETS/bookstore/1/bookstore/.git"
  world
  printf 'mine\n' > "$DEV/mine"
  printf 'ln -sf %q %q\n' "$DEV/mine" "$copy/COMMIT_EDITMSG" > "$FAKE/session"
  launch SANDBOX_COPIES=on restricted ..
  says "links_left: a link that the session left in a copy is named" "           $copy (COMMIT_EDITMSG -> $DEV/mine)"
  rm "$FAKE/session"
}
case_settings_first() {
  world
  g "$DEV/bookstore" config filter.up.smudge 'tr a-z A-Z'
  g "$DEV/bookstore" config filter.up.clean 'tr A-Z a-z'
  launch SANDBOX_COPIES=on restricted ..
  is "settings_first: a program that the settings name is named before the copy is made" "NOTE COPIES" \
    "$(grep -E "^(NOTE: $DEV/bookstore/.git is about to be copied, and its config sets|COPIES: set 1, new)" "$ERR" | cut -d: -f1 | tr '\n' ' ' | sed 's/ $//')"
  says_once "settings_first: which program" "filter.up.smudge"
  silent_on "settings_first: the copy, which has the same settings, is not reported again" "is protected for the first time"
  launch SANDBOX_COPIES=on restricted ..
  silent_on "settings_first: nor by the next launch" filter.up
  launch SANDBOX_COPIES=on restricted .. --copy new
  silent_on "settings_first: nor with another set" filter.up
}

case_refused_makes_nothing() {
  local old
  world
  mkdir "$TMP/old-git"
  old="$TMP/old-git/git"
  printf '#!/bin/sh\nfor last; do :; done\n[ "$last" != version ] || { echo "git version 2.31.9"; exit 0; }\nexec %q "$@"\n' "$(command -v git)" > "$old"; chmod +x "$old"
  launch PATH="$TMP/old-git:$TMP/bin:$PATH" SANDBOX_COPIES=on restricted ..
  refused "refused_makes_nothing: a git older than 2.32" "git 2.32 or newer is needed, and this is 2.31.9" "read on in docs/container-copies.md (in your ai-containers folder): When a copy cannot be made"
  silent_on "refused_makes_nothing: a git older than 2.32: no way round copies is named" "SANDBOX_COPIES"
  nothing_made "refused_makes_nothing: which leaves nothing behind"
  launch PATH="$TMP/old-git:$TMP/bin:$PATH" restricted ..
  is "refused_makes_nothing: which is no matter with copies off" 0 "$RC"
  sed -i.bak 's/2\.31\.9/2.32.0/' "$old"
  launch PATH="$TMP/old-git:$TMP/bin:$PATH" SANDBOX_COPIES=on restricted ..
  is "refused_makes_nothing: 2.32 is enough" 0 "$RC"
  rm -rf "${SETS:?}"

  : > "$FAKE/no-image"
  launch SANDBOX_COPIES=on restricted ..
  refused "refused_makes_nothing: no image to run" "there is no image ai-sandbox to run, so nothing is copied: Error: No such image: ai-sandbox" "./build.sh"
  rm "$FAKE/no-image"
  launch SANDBOX_COPIES=on SPECS_PATH="$DEV/specs" EXTRA_MOUNTS="$DEV/vault/../specs $DEV/ui" REPOS=tool:rw restricted ..
  is "refused_makes_nothing: the premise: this one is launched" 0 "$RC"
  rm -rf "${SETS:?}"
  mkdir "$DEV/other" "$DEV/other/specs" "$DEV/other/bookstore-1"
  launch SANDBOX_COPIES=on SPECS_PATH="$DEV/specs" EXTRA_MOUNTS="$DEV/other/specs" restricted ..
  refused "refused_makes_nothing: another folder has the name of the specs" "name 'specs' is used by EXTRA_MOUNTS"
  launch SANDBOX_COPIES=on SPECS_PATH="$DEV/bookstore" EXTRA_MOUNTS="$DEV/other/specs" restricted ..
  is "refused_makes_nothing: which is no matter where the specs are the working directory" 0 "$RC"
  rm -rf "${SETS:?}"
  launch SANDBOX_COPIES=on EXTRA_MOUNTS="$DEV/other/bookstore-1" restricted ..
  refused "refused_makes_nothing: another folder has the name of the working directory in its set" "/workspace/bookstore-1 in the container, and that name is" "used by EXTRA_MOUNTS"
  nothing_made "refused_makes_nothing: none of them left anything"

  mkdir "$DEV/other/vault" "$DEV/other/docs" "$DEV/other/architecture"
  launch SANDBOX_COPIES=on VAULT_PATH="$DEV/vault" EXTRA_MOUNTS="$DEV/other/vault" restricted ..
  refused "refused_makes_nothing: another folder has the name of the vault" "name 'vault' is used by EXTRA_MOUNTS, but VAULT_PATH also mounts at /workspace/vault"
  launch SANDBOX_COPIES=on DOCS_PATH="$DEV/docs" EXTRA_MOUNTS="$DEV/other/docs" restricted ..
  refused "refused_makes_nothing: of the docs" "name 'docs' is used by EXTRA_MOUNTS, but DOCS_PATH also mounts at /workspace/docs"
  launch SANDBOX_COPIES=on ARCHITECTURE_REPO_PATH="$DEV/architecture" EXTRA_MOUNTS="$DEV/other/architecture" restricted ..
  refused "refused_makes_nothing: of the architecture repository" "name 'architecture' is used by EXTRA_MOUNTS, but ARCHITECTURE_REPO_PATH also mounts at /workspace/architecture"
  mv "$DEV/vault/.obsidian" "$DEV/other/obsidian"; ln -s ../other/obsidian "$DEV/vault/.obsidian"
  launch SANDBOX_COPIES=on VAULT_PATH="$DEV/vault" restricted ..
  refused "refused_makes_nothing: a vault whose .obsidian is a link" "the vault's .obsidian ($DEV/vault/.obsidian) is a link"
  launch SANDBOX_COPIES=on SANDBOX_GIT_MAX=x restricted ..
  refused "refused_makes_nothing: a bad SANDBOX_GIT_MAX" "SANDBOX_GIT_MAX must be a whole number from 1 to 999999"
  launch SANDBOX_COPIES=on SANDBOX_LAUNCHER_MAX=0 restricted ..
  refused "refused_makes_nothing: a bad SANDBOX_LAUNCHER_MAX" "SANDBOX_LAUNCHER_MAX must be a whole number from 1 to 999999"
  nothing_made "refused_makes_nothing: nor did these leave anything"
  launch SANDBOX_COPIES=on VAULT_PATH="$DEV/docs" DOCS_PATH="$DEV/bookstore" EXTRA_MOUNTS="$DEV/other/docs" restricted ..
  is "refused_makes_nothing: a pointer that needs no name of its own is no clash" 0 "$RC"
  rm -rf "${SETS:?}"

  # A Mac without the developer tools has a git that only opens their installer.
  mkdir "$TMP/no-git"
  printf '#!/bin/sh\necho asked >> "%s/no-git-asked"\nexit 1\n' "$TMP" > "$TMP/no-git/git"; chmod +x "$TMP/no-git/git"
  launch PATH="$TMP/no-git:$TMP/bin:$PATH" SANDBOX_COPIES=on restricted ..
  refused "refused_makes_nothing: a git that does not run" "copies are made with git, and it does not run on this machine" "Install it" "read on in docs/container-copies.md (in your ai-containers folder): When a copy cannot be made"
  silent_on "refused_makes_nothing: a git that does not run: no way round copies is named" "SANDBOX_COPIES"
  nothing_made "refused_makes_nothing: which leaves nothing"

  # Killed, by a system short of memory for one: nobody pressed Ctrl-C, so it has to be said.
  mv "$LAUNCHER/copy-make.sh" "$LAUNCHER/real-make.sh"
  printf '#!/usr/bin/env bash\nmkdir "$2"; kill -KILL $$\n' > "$LAUNCHER/copy-make.sh"
  launch SANDBOX_COPIES=on restricted ..
  refused "refused_makes_nothing: a copying that was killed" "ERROR: the copying of $DEV/bookstore was stopped by a signal (status 137), so nothing is launched."
  nothing_made "refused_makes_nothing: and half a copy does not stay"
  mv "$LAUNCHER/real-make.sh" "$LAUNCHER/copy-make.sh"

  mv "$DEV/bookstore/.git/config" "$DEV/vault/config"; ln -s "$DEV/vault/config" "$DEV/bookstore/.git/config"
  launch SANDBOX_COPIES=on restricted ..
  if (( RC != 0 )); then
    refused "refused_makes_nothing: settings that are a link out of the original" "$DEV/bookstore/.git/config is a link"
    silent_on "refused_makes_nothing: a container can have made that, so to share the original is no advice" "without copies"
    is "refused_makes_nothing: which is said once" 1 "$(grep -c '^ERROR' "$ERR")"
    nothing_made "refused_makes_nothing: and leaves nothing"
  else fail "refused_makes_nothing: settings that are a link out of the original: it was launched: $(said)"; fi
}

case_windows_drive() {
  # The launcher takes the folder for the copies for one on a drive that Windows looks names
  # up on: nothing in there can be protected, so the specs are read-only, as yours would be.
  world
  # shellcheck disable=SC2016  # the launcher's to expand
  in_the_launcher '_win_fs() { [[ "$1" == "$HOME/ai-containers-copies"* ]]; }'
  launch SANDBOX_COPIES=specs SPECS_PATH="$DEV/specs" restricted ..
  has "windows_drive: the copy of the specs is mounted read-only" "$SETS/bookstore/1/specs:/workspace/specs:ro" SPECS_PATH=/workspace/specs
  says_once "windows_drive: which is said" "WARNING: SPECS_PATH ($SETS/bookstore/1/specs) is mounted read-only at /workspace/specs:"
}

# in_time: the COPIES: lines of the last launch without those that it says of what takes
# long, which on a busy machine is anything.
in_time() { grep '^COPIES' "$ERR" | grep -v -e '^COPIES: still copying' -e '^COPIES: looking for unfinished work'; }
case_messages() {
  local lines
  world
  launch SANDBOX_COPIES=on SPECS_PATH="$DEV/specs" restricted ..
  is "messages: the first set" "COPIES: set 1, new: specs, bookstore (N s)" "$(in_time | sed 's/([0-9]* s)/(N s)/')"
  printf 'bookstore/1||bookstore-1-48211\n' > "$FAKE/sets"
  launch SANDBOX_COPIES=on SPECS_PATH="$DEV/specs" restricted ..
  lines="$(in_time | sed 's/([0-9]* s)/(N s)/')"
  is "messages: a set in use, and a new one" $'COPIES: set 1 is in use by bookstore-1-48211\nCOPIES: set 2, new: specs, bookstore (N s)' "$lines"

  launch SANDBOX_COPIES=on SPECS_PATH="$DEV/specs" restricted .. --copy new
  g "$SETS/bookstore/3/bookstore" checkout -q -b feat/PRD-12-3
  g "$SETS/bookstore/3/bookstore" commit -q --allow-empty -m one; g "$SETS/bookstore/3/bookstore" commit -q --allow-empty -m two
  launch SANDBOX_COPIES=on SPECS_PATH="$DEV/specs" restricted .. --copy 3                 # which leaves an answer behind
  : > "$FAKE/sets"
  launch SANDBOX_COPIES=on SPECS_PATH="$DEV/specs" restricted ..
  is "messages: one with unfinished work, and one that is taken again" \
    $'COPIES: set 3 holds unfinished work (bookstore: feat/PRD-12-3, 2 commits not pushed) and is left alone. To go on there: '"cd $LAUNCHER && ./sandbox.sh --copy 3 restricted .."$'\nCOPIES: set 1: specs, bookstore' \
    "$(in_time)"
  launch SANDBOX_COPIES=on EXTRA_MOUNTS="$DEV/ui:copy" restricted ..
  is "messages: something is added to a set" "COPIES: set 1: bookstore, ui; new in it: ui (N s)" "$(grep '^COPIES: set 1' "$ERR" | sed 's/([0-9]* s)/(N s)/')"

  launch SANDBOX_COPIES=on SPECS_PATH="$DEV/specs" restricted .. --copy new
  is "messages: from the fourth set on, how many there are and what they take" "COPIES: this project has 4 sets now, which take up to N MB. ./copies.sh list shows them, and ./copies.sh gc offers to remove the free ones" \
    "$(grep '^COPIES: this' "$ERR" | sed 's/up to [0-9.]* [MG]B/up to N MB/')"
  launch SANDBOX_COPIES=on SPECS_PATH="$DEV/specs" restricted ..
  silent_on "messages: only where a set is made" "COPIES: this project has"

  # A disk that takes long to count is not waited for.
  printf '#!/bin/sh\nsleep 8\n: > "%s/counted"\n' "$FAKE" > "$TMP/bin/du"; chmod +x "$TMP/bin/du"
  launch SANDBOX_COPIES=on restricted .. --copy new
  rm "$TMP/bin/du"
  says "messages: without the size, where that takes long" "COPIES: this project has 5 sets now. ./copies.sh list shows them, and ./copies.sh gc offers to remove the free ones"
  is "messages: and it was ended, not waited for" "" "$(ls "$FAKE/counted" 2>/dev/null)"

  # A copy that takes its time, and a look that does.
  world
  mv "$LAUNCHER/copy-make.sh" "$LAUNCHER/real-make.sh"
  printf '#!/usr/bin/env bash\nsleep 6\nexec bash "%s/real-make.sh" "$@"\n' "$LAUNCHER" > "$LAUNCHER/copy-make.sh"
  # The library reads there what a copy may have.
  sed -n '/^typed() {/,/^}/p;/^yes_or_no() {/,/^}/p;/^plain() {/p' "$LAUNCHER/real-make.sh" >> "$LAUNCHER/copy-make.sh"
  printf 'sleep 4\n' > "$FAKE/look"
  launch SANDBOX_COPIES=on restricted ..
  is "messages: a long copy, and a long look after the session" \
    "$(printf 'COPIES: still copying %s\nCOPIES: set 1, new: bookstore (N s)\nCOPIES: looking for unfinished work in set 1, for the next launch; Ctrl-C skips that' "$DEV/bookstore")" \
    "$(grep '^COPIES' "$ERR" | sed 's/([0-9]* s)/(N s)/')"
}

# What a container leaves unfinished is said when it ends, in the words of the next launch.
case_work_left() {
  local newest=1 line words="COPIES: set 1 holds unfinished work (bookstore: 1 new file). To go on there: "
  world
  while [[ -f "$ENGINE_DIR/launcher-templates/$(( newest + 1 )).tmpl" ]]; do newest=$(( newest + 1 )); done
  runme "$newest" bookstore
  launch SANDBOX_MODE=restricted SANDBOX_WORKDIR=.. SANDBOX_COPIES=on
  is "work_left: the premise: it is launched, and leaves nothing" "0 " "$RC $(GIT_OPTIONAL_LOCKS=0 git -C "$SETS/bookstore/1/bookstore" status --porcelain)"
  silent_on "work_left: nothing is said of a free set" "holds unfinished work"

  printf 'echo x > "%s/bookstore/1/bookstore/note.txt"; exit 5\n' "$SETS" > "$FAKE/session"
  rm -f "${FAKE:?}/looks"
  launch SANDBOX_MODE=restricted SANDBOX_WORKDIR=.. SANDBOX_COPIES=on
  says "work_left: what is left is said, and how to go on there" "$words./runme.sh --copy 1"
  is "work_left: last of all" "$words./runme.sh --copy 1" "$(tail -n 1 "$ERR")"
  is "work_left: the launch ends as its container did" 5 "$RC"
  is "work_left: and has looked once" 1 "$(grep -c . "$FAKE/looks")"

  # Somebody saves a file of the set while it is looked at: no second look, and no word of
  # work that nobody saw.
  world
  runme "$newest" bookstore
  launch SANDBOX_MODE=restricted SANDBOX_WORKDIR=.. SANDBOX_COPIES=on
  printf 'touch "%s/bookstore/1/bookstore/.gitignore"\n' "$SETS" > "$FAKE/look"
  rm -f "${FAKE:?}/looks"
  launch SANDBOX_MODE=restricted SANDBOX_WORKDIR=.. SANDBOX_COPIES=on
  is "work_left: a file saved meanwhile: one look, and nothing is claimed" "0 1 " "$RC $(grep -c . "$FAKE/looks") $(grep 'holds unfinished' "$ERR")"
  rm "$FAKE/look"
  printf 'echo x > "%s/bookstore/1/bookstore/note.txt"; exit 5\n' "$SETS" > "$FAKE/session"
  launch SANDBOX_MODE=restricted SANDBOX_WORKDIR=.. SANDBOX_COPIES=on

  # A look that does not come to an answer: that is said, and this launch ends as ever.
  printf 'exit 1\n' > "$FAKE/look"
  launch SANDBOX_MODE=restricted SANDBOX_WORKDIR=.. SANDBOX_COPIES=on --copy 1
  is "work_left: without an answer nothing changes" "5 " "$RC $(grep -e 'holds unfinished' -e ERROR "$ERR")"
  says_once "work_left: but it is said" "COPIES: set 1 could not be checked (bookstore: not checked: the look at it ended without a word). To go on there: "
  rm "$FAKE/look"

  # A runme.sh that hands no arguments on, and none at all: the line for sandbox.sh.
  runme 1 bookstore
  STARTER="" launch --copy 1 restricted "$DEV/bookstore"
  line="$(sed -n "s/^COPIES: set 1 holds .* To go on there: //p" "$ERR")"
  is "work_left: template 1: the line for sandbox.sh" "cd $LAUNCHER && ./sandbox.sh --copy 1 restricted $DEV/bookstore" "$line"
  rm "$FAKE/session"
  STARTER=bash launch -c "cd / && ${line:-false}"
  has "work_left: which takes that set again" ai-containers.copyset=bookstore/1 /workspace/bookstore-1
  STARTER=bash launch -c 'cd .. && .ai-containers/sandbox.sh --copy 1 restricted .'
  line="$(sed -n "s/^COPIES: set 1 holds .* To go on there: //p" "$ERR")"
  STARTER=bash launch -c "cd / && ${line:-false}"
  has "work_left: also where it was launched from elsewhere" ai-containers.copyset=bookstore/1 /workspace/bookstore-1
  STARTER=""
}

# A log of HEAD that cannot be read keeps the set until somebody mends it. No answer is kept of
# such a look, and all the same it is said right after the session, with what to do.
case_work_mend() {
  local newest=1 log="$SETS/bookstore/1/bookstore/.git/logs/HEAD" line
  local unread="bookstore: not checked: .git/logs/HEAD, line 2, is none of git's"
  world
  while [[ -f "$ENGINE_DIR/launcher-templates/$(( newest + 1 )).tmpl" ]]; do newest=$(( newest + 1 )); done
  runme "$newest" bookstore
  printf 'printf "garbage\\n" >> "%s"; exit 5\n' "$log" > "$FAKE/session"
  launch SANDBOX_MODE=restricted SANDBOX_WORKDIR=.. SANDBOX_COPIES=on
  is "work_mend: the premise: the log is damaged, and the launch ends as its container did" "5 garbage" "$RC $(tail -n 1 "$log")"
  says "work_mend: a log that cannot be read is said after the session" "COPIES: set 1 could not be checked ($unread). To go on there: ./runme.sh --copy 1"
  says "work_mend: with what to do" "COPIES: To mend it: ./runme.sh --copy 1, and in the folder of bookstore:" "          git reflog expire --expire=never --expire-unreachable=never HEAD"
  is "work_mend: which are the last words" "        It drops the damaged lines and nothing else." "$(tail -n 1 "$ERR")"
  is "work_mend: each once" "1 1" "$(grep -c 'could not be checked' "$ERR") $(grep -c 'To mend it' "$ERR")"

  # Work beside it: both are said.
  printf 'echo x > "%s/bookstore/1/bookstore/note.txt"; exit 5\n' "$SETS" > "$FAKE/session"
  launch SANDBOX_MODE=restricted SANDBOX_WORKDIR=.. SANDBOX_COPIES=on --copy 1
  says "work_mend: beside work that is left" "COPIES: set 1 holds unfinished work ($unread, 1 new file). To go on there: ./runme.sh --copy 1" \
    "COPIES: To mend it: ./runme.sh --copy 1, and in the folder of bookstore:"

  # A runme.sh that hands no arguments on: both lines name the command that does.
  runme 1 bookstore
  STARTER="" launch --copy 1 restricted "$DEV/bookstore"
  line="cd $LAUNCHER && ./sandbox.sh --copy 1 restricted $DEV/bookstore"
  says "work_mend: template 1: the line for sandbox.sh" "COPIES: set 1 holds unfinished work ($unread, 1 new file). To go on there: $line" "COPIES: To mend it: $line, and in the folder of bookstore:"
  silent_on "work_mend: and no other" "runme.sh --copy"
  # Before a launch too, of a set that it passes over.
  line="cd $LAUNCHER && ./sandbox.sh --copy 1 restricted $DEV/bookstore"
  STARTER="" launch SANDBOX_COPIES=on restricted "$DEV/bookstore"
  says "work_mend: template 1: of a set that is passed over" "COPIES: set 1 holds unfinished work ($unread, 1 new file) and is left alone. To go on there: $line" "COPIES: To mend it: $line, and in the folder of bookstore:"
  silent_on "work_mend: and no other there" "runme.sh --copy"
  rm "$FAKE/session"
}

# The image that a set is looked at in is there before the container starts. After `exit`
# nothing is built any more: a Ctrl-C there would look like lost work.
case_seed_image() {
  local cannot="COPIES: set 1 cannot be looked at when this container has ended, so the next launch counts it as unfinished unless it can look then"
  world
  : > "$FAKE/no-seed"
  launch SANDBOX_COPIES=on restricted ..
  is "seed_image: it is built, once, before the container starts" "0 before" "$RC $(cat "$FAKE/built" 2>&1)"
  is "seed_image: and the set is looked at afterwards" "1 yes" "$(grep -c . "$FAKE/looks") $([[ -s "$SETS/bookstore/.sets/1/judged" ]] && echo yes)"
  silent_on "seed_image: with no word of what could not be done" "cannot be looked at"
  launch SANDBOX_COPIES=on restricted ..
  is "seed_image: one that is there is not built again" before "$(cat "$FAKE/built")"

  # It is removed while the container runs.
  printf ': > "%s/no-seed"; exit 5\n' "$FAKE" > "$FAKE/session"
  launch SANDBOX_COPIES=on restricted ..
  is "seed_image: gone by the end: nothing is built, and the launch ends as its container did" "5 before" "$RC $(cat "$FAKE/built")"
  # But that it looks, which it says after 3 s, on a busy machine.
  is "seed_image: gone by the end: and nothing is said" "" "$(sed -n '/^READ-ONLY/,$p' "$ERR" | grep -v -e '^READ-ONLY' -e '^COPIES: looking for unfinished work in set 1')"

  world
  : > "$FAKE/no-seed"; : > "$FAKE/build-fails"
  printf 'exit 5\n' > "$FAKE/session"
  launch SANDBOX_COPIES=on restricted ..
  has "seed_image: it cannot be built: the launch goes on" ai-containers.copyset=bookstore/1 "$SETS/bookstore/1/bookstore:/workspace/bookstore-1:rw"
  says_once "seed_image: it cannot be built: which is said" "$cannot"
  is "seed_image: it cannot be built: it was tried once, and not after the container" "5 before" "$RC $(cat "$FAKE/built")"
  rm "$FAKE/build-fails" "$FAKE/built" "$FAKE/session"
  launch SANDBOX_COPIES=on restricted ..
  has "seed_image: once it can be, the next launch looks for itself, and has the set" ai-containers.copyset=bookstore/1

  # Tried once also where a set is there already, which is looked at before.
  world
  launch SANDBOX_COPIES=on restricted ..
  rm "$SETS/bookstore/.sets/1/judged"
  : > "$FAKE/no-seed"; : > "$FAKE/build-fails"
  launch SANDBOX_COPIES=on restricted ..
  has "seed_image: a set that cannot be looked at is passed over" ai-containers.copyset=bookstore/2
  is "seed_image: it cannot be built: tried once for both looks, with one ERROR" "before 1" "$(cat "$FAKE/built") $(grep -c '^ERROR' "$ERR")"

  world
  : > "$FAKE/no-seed"
  # (With the wall it takes git inside to know that there is nothing to copy.)
  launch restricted ..; launch SANDBOX_COPIES=on SANDBOX_COPIES_WALL=off restricted "$DEV/vault"
  is "seed_image: a launch without a copy does not need it" "" "$(cat "$FAKE/built" 2>/dev/null)"
}

# A project that has its launcher in git has it in its copies too, and somebody starts it there.
case_in_a_copy() {
  local copy="$SETS/bookstore/1/bookstore" other="$HOME_DIR/other-copies" mode
  world
  printf 'keep\n' > "$DEV/bookstore/.gitignore"
  g "$DEV/bookstore" add -f .gitignore .ai-containers; g "$DEV/bookstore" commit -qm launcher; g "$DEV/bookstore" push -q
  launch SANDBOX_COPIES=on restricted ..
  is "in_a_copy: the premise: the copy has a launcher" "0 yes" "$RC $([[ -f "$copy/.ai-containers/sandbox.sh" ]] && echo yes)"
  LAUNCHER="$copy/.ai-containers"
  launch SANDBOX_COPIES=on restricted ..
  refused "in_a_copy: a launch from a copy" "$copy is a copy itself, and is not copied" "Launch from the repository it was made from" "by the record $SETS/bookstore/.sets/project"
  launch SANDBOX_COPIES=on SANDBOX_COPIES_DIR="$other" restricted ..
  refused "in_a_copy: also where the copies have another folder now" "$copy is a copy itself, and is not copied" "by the record $SETS/bookstore/.sets/project"
  launch SANDBOX_COPIES=on restricted @app
  refused "in_a_copy: also with nothing to copy" "$copy is a copy itself"
  silent_on "in_a_copy: it is not told to do that without copies, with a launcher that an agent can have written" "--no-copies"

  # Who does so all the same gets no set that somebody works in.
  printf 'bookstore/1||bookstore-1-9\n' > "$FAKE/sets"
  launch restricted .. --no-copies
  refused "in_a_copy: without copies, while a container has the set" "ERROR: $copy" \
    "lies in set 1 in the folder for the copies, $SETS, which is in use by bookstore-1-9: two containers would write to it." \
    "End that one first, or launch from the repository that the copy was made from."
  : > "$FAKE/sets"
  launch restricted .. --no-copies
  is "in_a_copy: and with nobody there it is launched" 0 "$RC"
  says "in_a_copy: with a word on it" "WARNING: $copy, mounted writable at /workspace/bookstore as the working directory," \
    "         lies in set 1 in the folder for the copies, $SETS: no launch with copies gets that until this one has ended."
  LAUNCHER="$DEV/bookstore/.ai-containers"
  launch SANDBOX_COPIES=on SANDBOX_COPIES_DIR="$other" restricted "$copy"
  refused "in_a_copy: a copy as the working directory of the project" "$copy is a copy itself"
  launch SANDBOX_COPIES=specs SANDBOX_COPIES_DIR="$other" SPECS_PATH="$copy" restricted ..
  refused "in_a_copy: or as its specs" "$copy is a copy itself"
  is "in_a_copy: no copy of a copy was made" "" "$(ls -d "$other" 2>/dev/null)"

  # Such a record that an agent put into a folder it could write makes no copy of the project.
  world
  mkdir -p "$DEV/bookstore/.sets/1" "$DEV/.sets"; printf 'x\n' > "$DEV/bookstore/.sets/project"; : > "$DEV/.sets/project"
  for mode in on specs; do
    launch SANDBOX_COPIES=$mode SPECS_PATH="$DEV/specs" restricted ..
    has "in_a_copy: planted records, in the project and above it: $mode is launched" "$SETS/bookstore/1/specs:/workspace/specs:rw"
  done
}

# A setting that names a pipe that nobody writes to holds up nothing that the launch reads by
# itself; and while copy-make.sh waits, for whatever it is, the launch is not silent.
case_says_it_is_at_work() {
  local i sayer other state
  world
  g "$DEV/bookstore" config include.path ../inc
  mkfifo "$DEV/bookstore/inc" || scaffold "mkfifo"
  printf '#!/usr/bin/env bash\nexec sleep 60\n' > "$LAUNCHER/copy-make.sh"
  if start said:"COPIES: still copying $DEV/bookstore, for 30 seconds now; it may take up to 7 minutes (SANDBOX_COPIES_MINUTES). Ctrl-C ends it: nothing is launched, and the next launch removes the half copy" SANDBOX_COPIES=on SANDBOX_COPIES_MINUTES=7 restricted ..; then
    pass "says_it_is_at_work: a launch that waits says for what, how long already and how long at most"
    is "says_it_is_at_work: after some seconds the first time" "COPIES: still copying $DEV/bookstore" "$(grep -m1 'still copying' "$ERR")"
    # As in case_ctrl_c.
    if [[ -n "$("${sigpre[@]}" bash -c 'trap -p INT')" ]]; then signal TERM; ends; pass "says_it_is_at_work: Ctrl-C: skipped, since SIGINT is ignored where this runs"
    else
      signal INT; ends
      is "says_it_is_at_work: and ends with a Ctrl-C" "" "$(held bookstore)"
      says "says_it_is_at_work: which says what that means" "COPIES: stopped. Nothing was launched, and the next launch removes the half copy"
      is "says_it_is_at_work: what is left is empty, and known as half a copy" "making.bookstore" "$(find "$SETS/bookstore/1/bookstore" "$SETS/bookstore/.sets/1/container/bookstore" -mindepth 1 2>/dev/null; cd "$SETS/bookstore/.sets/1" && ls -d making.* original.* 2>/dev/null)"
    fi
  fi
  # A quarter of an hour in a moment: each look takes 5 s here, which nobody waits for.
  awk 'index($0, "_say_after() {") == 1 {p = 1} p {print} p && /^}/ {exit}' "$LAUNCHER/sandbox.sh" > "$TMP/say.sh"
  is "says_it_is_at_work: again after half a minute, one, two, four and so on" \
    "$(printf 'x\nx, for %s now; more\n' '30 seconds'; printf 'x, for %s now; more\n' '1 minute' '2 minutes' '4 minutes' '8 minutes')" \
    "$(bash -euo pipefail -c '. "$1"; n=0; read() { SECONDS=$(( SECONDS + 5 )); (( ++n > 180 )) || return 142; return 1; }; _say_after 5 x more; wait "$!"' _ "$TMP/say.sh" 2>&1)"
  is "says_it_is_at_work: once only, where nothing more is to be said" x \
    "$(bash -euo pipefail -c '. "$1"; n=0; read() { SECONDS=$(( SECONDS + 5 )); (( ++n > 180 )) || return 142; return 1; }; _say_after 5 x; wait "$!"' _ "$TMP/say.sh" 2>&1)"
  # The launch is killed, and what it had started goes on, with the pipe.
  { bash -c '. "$1"; _say_after 1 x more; echo "$!" > "$2"; sleep 20 & echo "$!" >> "$2"; sleep 2; kill -KILL "$$"' _ "$TMP/say.sh" "$TMP/say.pids"; } 2>/dev/null
  { read -r sayer; read -r other; } < "$TMP/say.pids"
  for (( i = 0; i < 160; i++ )); do state="$(ps -o stat= -p "$sayer" 2>/dev/null)"; [[ -n "$state" && "$state" != Z* ]] || break; sleep 0.05; done
  if (( i < 160 )) && kill -0 "$other" 2>/dev/null; then pass "says_it_is_at_work: nobody speaks for a launch that is gone"
  else fail "says_it_is_at_work: nobody speaks for a launch that is gone (${state:-the premise: what it had started goes on})"; fi
  kill "$other" 2>/dev/null
}

# The terminal is closed in the second in which docker starts the container: neither the
# launch nor `docker ps` would show the set as taken, were it given back at once.
case_terminal_gone() {
  local began how
  world
  launch SANDBOX_COPIES=on restricted ..
  : > "$FAKE/slow"; rm -f "${FAKE:?}/state"
  printf 'trap "" HUP INT TERM; : > "%s/running"; sleep 2; echo "bookstore/1||bookstore-1-first" > "%s/sets"; echo running > "%s/state"; sleep 4; : > "%s/over"\n' \
    "$FAKE" "$FAKE" "$FAKE" "$FAKE" > "$FAKE/session"
  if start running SANDBOX_COPIES=on restricted ..; then
    signal HUP; sleep 1
    is "terminal_gone: the set stays taken until docker shows the container" "1 " "$(held bookstore)"
    signal HUP; signal INT; signal TERM; sleep 0.3
    is "terminal_gone: also where more signals come" "1 " "$(held bookstore)"
    ends
    is "terminal_gone: then it is given back, and the container has it" "bookstore/1||bookstore-1-first gone" "$(cat "$FAKE/sets") $([[ -e "$SETS/bookstore/.sets/1/launch" ]] || echo gone)"
    for (( began = 0; began < 400; began++ )); do [[ ! -e "$FAKE/over" ]] || break; sleep 0.05; done
  fi
  # Nor is docker asked for a container that is over, while the launcher puts files back.
  world
  in_the_launcher "_ro_files_restore() { : > '$FAKE/restoring'; sleep 20; }"
  if start restoring SANDBOX_COPIES=on restricted ..; then
    rm -f "${FAKE:?}/state-asked"                          # on a Mac it was, once, for the locks
    signal INT; ends
    is "terminal_gone: a Ctrl-C once the container is over waits for none" "" "$(cat "$FAKE/state-asked" 2>/dev/null)$(held bookstore)"
  fi

  # One that never comes, and a docker that does not answer: 5 s, and no more.
  world
  launch SANDBOX_COPIES=on restricted ..
  : > "$FAKE/slow"
  printf ': > "%s/running"; sleep 20\n' "$FAKE" > "$FAKE/session"
  for how in never hangs; do
    : > "$FAKE/sets"; rm -f "${FAKE:?}/state"; [[ "$how" == never ]] || : > "$FAKE/hangs"
    if start running SANDBOX_COPIES=on restricted ..; then
      began=$SECONDS; signal HUP; ends; began=$(( SECONDS - began ))
      if (( began < 18 )); then pass "terminal_gone: $how: the launch does not wait for ever"; else fail "terminal_gone: $how: it took $began s"; fi
      is "terminal_gone: $how: and nobody has the set" "" "$(held bookstore)"
    fi
  done
  rm "$FAKE/session" "$FAKE/slow" "$FAKE/hangs"
}

# A Ctrl-C, or a terminal that is closed, in each phase of a launch: it ends, and the set is
# nobody's afterwards.
case_ctrl_c() {
  local signal began status when
  if [[ -n "$("${sigpre[@]}" bash -c 'trap -p INT')" ]]; then pass "ctrl_c: skipped, since SIGINT is ignored where this runs"; return; fi
  ended() {  # <what>, after the signal
    ends
    if (( RC != 0 )); then pass "ctrl_c: $1: the launch is over"; else fail "ctrl_c: $1: the launch is over (status 0): $(said)"; fi
    is "ctrl_c: $1: nobody has the set" "" "$(held bookstore)$(ls "$SETS"/bookstore/.sets/*/launch 2>/dev/null)"
  }
  for signal in INT HUP; do
    world
    # While a copy is made.
    mv "$LAUNCHER/copy-make.sh" "$LAUNCHER/real-make.sh"
    # It is waited for by what it makes there, since inside the wall it writes nowhere else.
    printf '#!/usr/bin/env bash\nmkdir "$2"; : > "$2/half"; sleep 20\n' > "$LAUNCHER/copy-make.sh"
    if start "$SETS/bookstore/1/bookstore/half" SANDBOX_COPIES=on restricted ..; then
      is "ctrl_c: the premise: the set is held while a copy is made" "1 " "$(held bookstore)"
      signal "$signal"; ended "$signal while a copy is made"
      is "ctrl_c: $signal while a copy is made: there is no container" "" "$(cat "$RUN")"
    fi
    mv "$LAUNCHER/real-make.sh" "$LAUNCHER/copy-make.sh"
    launch SANDBOX_COPIES=on restricted ..
    has "ctrl_c: $signal while a copy is made: the next launch has set 1, whole" "$SETS/bookstore/1/bookstore:/workspace/bookstore-1:rw" ai-containers.copyset=bookstore/1
    is "ctrl_c: $signal while a copy is made: with nothing of the half one" "" "$(ls -d "$SETS/bookstore/1/bookstore/half" 2>/dev/null)"

    # While a set is looked at, before and after the session.
    rm -f "${SETS:?}/bookstore/.sets/1/judged"
    printf ': > "%s/looking"; sleep 20; exit 1\n' "$FAKE" > "$FAKE/look"
    if start looking SANDBOX_COPIES=on restricted ..; then
      began=$SECONDS; signal "$signal"; ended "$signal while it looks for a free set"
      if (( SECONDS - began < 18 )); then pass "ctrl_c: $signal while it looks for a free set: at once"; else fail "ctrl_c: $signal while it looks for a free set: after $(( SECONDS - began )) s"; fi
    fi
    rm "$FAKE/look"

    # While the container runs.
    printf ': > "%s/running"; sleep 20\n' "$FAKE" > "$FAKE/session"
    if start running SANDBOX_COPIES=on restricted ..; then
      is "ctrl_c: the premise: the set is held while the container runs" "1 " "$(held bookstore)"
      rm -f "${FAKE:?}/state-asked"
      signal "$signal"; ended "$signal while the container runs"
      is "ctrl_c: $signal while the container runs: docker shows it at once, and is asked no more" 1 "$(grep -c . "$FAKE/state-asked" 2>/dev/null)"
    fi
    rm "$FAKE/session"
  done

  # While the image to look at sets in is built, before the look for a free set or after the
  # copying: docker catches the Ctrl-C and ends as if something went wrong.
  for when in first later; do
    for status in 1 130; do
      world
      if [[ "$when" == later ]]; then
        launch SANDBOX_COPIES=on restricted ..
        rm "$SETS/bookstore/.sets/1/judged"
      fi
      : > "$FAKE/no-seed"; echo "$status" > "$FAKE/build-slow"
      if start building SANDBOX_COPIES=on restricted ..; then
        signal INT; ended "INT while the image is built ($when, $status)"
        is "ctrl_c: INT while the image is built ($when, $status): there is no container" "" "$(cat "$RUN")"
        is "ctrl_c: INT while the image is built ($when, $status): no other set is begun" "" "$(ls -d "$SETS/bookstore/2" 2>/dev/null)"
      fi
    done
  done

  # A docker that stops answering when the container ends.
  world
  printf 'date +%%s > "%s/dead"; exit 5\n' "$FAKE" > "$FAKE/session"
  if start said:"COPIES: looking for unfinished work in set 1, for the next launch" SANDBOX_COPIES=on restricted ..; then
    pass "ctrl_c: a docker that does not answer any more: what the launch waits for is said"
    began=$SECONDS; signal INT; ends
    is "ctrl_c: a docker that does not answer any more: the launch ends as its container did" 5 "$RC"
    if (( SECONDS - began < 28 )); then pass "ctrl_c: a docker that does not answer any more: at once"; else fail "ctrl_c: a docker that does not answer any more: after $(( SECONDS - began )) s"; fi
  fi
  # And with nobody there to press it. The library's limit is 30 s, and here 2.
  rm "$FAKE/dead"
  sed 's/^_copies_limit=30 /_copies_limit=2 /' "$ENGINE_DIR/copies-lib.sh" > "$LAUNCHER/copies-lib.sh"
  grep -q '^_copies_limit=2 ' "$LAUNCHER/copies-lib.sh" || scaffold "a library with another limit"
  launch SANDBOX_COPIES=on restricted .. --copy new
  began=$(( $(date +%s) - $(cat "$FAKE/dead") ))
  is "ctrl_c: a docker that does not answer any more, and nobody there: the launch ends all the same" 5 "$RC"
  if (( began < 40 )); then pass "ctrl_c: a docker that does not answer any more, and nobody there: in a time"; else fail "ctrl_c: a docker that does not answer any more, and nobody there: after $began s"; fi
  rm "$FAKE/dead" "$FAKE/session"

  # After the session: no answer is kept, and that is no error.
  world
  launch SANDBOX_COPIES=on restricted ..
  is "ctrl_c: the premise: an answer is kept" yes "$([[ -s "$SETS/bookstore/.sets/1/judged" ]] && echo yes)"
  # This docker does not mind the Ctrl-C, and the launch does not wait for it.
  printf 'trap "" INT; : > "%s/looking"; sleep 15; : > "%s/looked"\n' "$FAKE" "$FAKE" > "$FAKE/look"
  printf 'exit 7\n' > "$FAKE/session"
  if start looking SANDBOX_COPIES=on restricted ..; then
    is "ctrl_c: the set is still held then" "1 " "$(held bookstore)"
    began=$SECONDS
    signal INT; ends
    is "ctrl_c: during the look after the session: the launch ends as its container did" 7 "$RC"
    if [[ ! -e "$FAKE/looked" ]]; then pass "ctrl_c: during that look: at once"; else fail "ctrl_c: during that look: only after $(( SECONDS - began )) s, with the look"; fi
    is "ctrl_c: during that look: no answer is kept, and nobody has the set" "" "$(ls "$SETS"/bookstore/.sets/1/{judged,launch} 2>/dev/null)"
    is "ctrl_c: during that look: and no word of an error" "" "$(grep -iE 'error|line [0-9]+:' "$ERR")"
  fi
  for (( began = 0; began < 400; began++ )); do [[ ! -e "$FAKE/looked" ]] || break; sleep 0.05; done     # it is no child of this shell
  rm "$FAKE/look" "$FAKE/session"
  launch SANDBOX_COPIES=on restricted ..
  has "ctrl_c: and the next launch looks for itself, and has the set" ai-containers.copyset=bookstore/1

  # Where docker fails, and where the launch is refused once it has its set.
  printf 'exit 125\n' > "$FAKE/session"
  launch SANDBOX_COPIES=on restricted ..
  is "ctrl_c: docker fails: the launch fails with it, and nobody has the set" "125 " "$RC $(held bookstore)"
  rm "$FAKE/session"
}

# ── Copies in Docker volumes ─────────────────────────────────────────────────

# with_volumes: from here on this project's copies-lib.sh has the stand-in for copies-volumes.sh.
with_volumes() { { printf '\nFAKE=%q\n' "$FAKE"; cat "$REPO_DIR/tests/lib-copies-volumes-standin.sh"; } >> "$LAUNCHER/copies-lib.sh"; }
# in_vol <name> [<set>]: the volume that the set has for it.
in_vol() { cat "$FAKE/invols/bookstore/${2:-1}/$1" 2>/dev/null; }
four() {  # <name> <place>: the mounts that hold its settings and hooks
  local own="$SETS/bookstore/.sets/1/container/$1" f
  for f in config hooks commondir config.worktree; do printf '%s\n' "$own/$f:$2/.git/$f:ro"; done
}
case_vol_workdir() {
  local vol
  world; with_volumes; mark
  launch SANDBOX_COPIES=on restricted @lib
  vol="$(in_vol lib)"
  has "vol_workdir: @lib: a volume of its own, with the set's number in its place" "$vol:/workspace/lib-1" /workspace/lib-1 ai-containers.copyset=bookstore/1 AI_CONTAINER_COPIES=/workspace/lib-1
  mapfile -t lines < <(four lib /workspace/lib-1); has "vol_workdir: its settings and hooks are read-only, from the host" "${lines[@]}"
  says_once "vol_workdir: which is said in one line" "READ-ONLY: /workspace/lib-1/.git: config, hooks, commondir, config.worktree  (settings and hooks as they were when this copy was made)"
  is "vol_workdir: and in no other" 1 "$(grep -c 'READ-ONLY: /workspace/lib-1' "$ERR")"
  has_not "vol_workdir: nothing of the original" ai-containers-repo-lib "$DEV/lib"
  is "vol_workdir: the library is asked with the base and the place" "1 lib ai-containers-repo-lib /workspace/lib-1" "$(cat "$FAKE/ensured")"
  says_once "vol_workdir: it is said" "COPIES: set 1, new: lib in a Docker volume ("
  says "vol_workdir: and where it is" "REPO: /workspace/lib-1  (copy of volume ai-containers-repo-lib, in set 1: volume $vol)"
  silent_on "vol_workdir: and not that the original is attached" "shared base volume"
  unchanged "vol_workdir: the folder that it was added from is as it was" "$DEV/lib"
  is "vol_workdir: nobody has the set after that" "" "$(held bookstore)"
  launch SANDBOX_COPIES=on REPOS=lib:rw restricted @lib
  has "vol_workdir: :rw does not say that it is to be shared; the set is taken again" "$vol:/workspace/lib-1"
  says "vol_workdir: and is no new one" "COPIES: set 1: lib in a Docker volume"
  launch SANDBOX_COPIES=on REPOS=lib:ro restricted @lib; refused "vol_workdir: :ro is refused as ever" "is attached :ro, but the working directory must be writable"
  launch SANDBOX_COPIES=specs restricted @lib
  has "vol_workdir: with specs alone it is shared" ai-containers-repo-lib:/workspace/lib /workspace/lib
  says "vol_workdir: and said to be attached" "REPO: /workspace/lib  (rw, shared base volume ai-containers-repo-lib)"
  launch SANDBOX_COPIES=on REPOS=lib:rwcopy restricted @lib
  has_not "vol_workdir: :rwcopy is as ever" "$vol" copyset
  says_once "vol_workdir: which is said" "NOTE: @lib gets no copy of its own: REPOS has it as :rwcopy, and all containers of this launch directory share that one"
  mkdir "$DEV/lib-1"
  launch SANDBOX_COPIES=on EXTRA_MOUNTS="$DEV/lib-1" restricted @lib
  refused "vol_workdir: its place is taken" "the working directory of set 1 is /workspace/lib-1 in the container, and that name is" "used by EXTRA_MOUNTS"
}
case_vol_marked() {
  world; with_volumes
  launch SANDBOX_COPIES=specs REPOS="tool:copy lib:rw" restricted ..
  has "vol_marked: the marked one is copied, the other shared" "$(in_vol tool):/workspace/tool" ai-containers-repo-lib:/workspace/lib AI_CONTAINER_COPIES=/workspace/tool /workspace/bookstore
  has_not "vol_marked: and has nothing of the original" ai-containers-repo-tool
  says "vol_marked: only the shared one is said to be shared" "REPO: /workspace/lib  (rw, shared base volume ai-containers-repo-lib)"
  silent_on "vol_marked: the mark has an effect" "no effect"; silent_on "vol_marked: no word of the other base" "shared base volume ai-containers-repo-tool"
  launch SANDBOX_COPIES=on REPOS="tool:copy" DOCS_PATH=@tool restricted ..
  has "vol_marked: DOCS_PATH leads to the copy" DOCS_PATH=/workspace/tool "$(in_vol tool):/workspace/tool"
  launch SANDBOX_COPIES=on REPOS="tool:copy" SPECS_PATH=@tool restricted ..
  silent_on "vol_marked: a copy is there to be written to, so nothing is ignored" "is ignored"
  launch SANDBOX_COPIES=on REPOS="tool:copy lib:rwcopy" restricted .. --no-copies
  has "vol_marked: --no-copies: shared" ai-containers-repo-tool:/workspace/tool
  has_not "vol_marked: no copy then" ai-containers-copy- copyset
}
case_vol_specs() {
  world; with_volumes
  launch SANDBOX_COPIES=specs SPECS_PATH=@lib restricted ..
  has "vol_specs: @lib as the specs" "$(in_vol lib):/workspace/lib" SPECS_PATH=/workspace/lib AI_CONTAINER_COPIES=/workspace/lib
  has_not "vol_specs: not the original" ai-containers-repo-lib
  launch SANDBOX_COPIES=specs SPECS_PATH="$DEV/lib" REPOS=lib:rw restricted ..
  has "vol_specs: by the folder that it was added from it is the same repository" "$(in_vol lib):/workspace/lib" SPECS_PATH=/workspace/lib
  has_not "vol_specs: and has no second copy" "$SETS/bookstore/1/lib:" ai-containers-repo-lib "$DEV/lib:"
  launch SANDBOX_COPIES=specs SPECS_PATH=@lib REPOS=lib:ro restricted ..
  has "vol_specs: read-only by REPOS: as it says" ai-containers-repo-lib:/workspace/lib:ro
  says_once "vol_specs: which is said" "NOTE: @lib is shared, not copied: REPOS has it read-only. So every container works in the repository itself"
  launch SPECS_PATH=@lib restricted ..; has "vol_specs: with copies off: as ever" ai-containers-repo-lib:/workspace/lib
}
case_vol_same_source() {
  world; with_volumes
  # lib is a volume that was added from ~/dev/lib: another place, and no copy of the folder.
  launch SANDBOX_COPIES=on REPOS=lib:ro restricted "$DEV/specs"
  mv "$DEV/lib" "$DEV/shelf"; sed -i.old "s#$DEV/lib|#$DEV/shelf|#" "$HOME_DIR/.ai-containers/repos.conf"
  launch SANDBOX_COPIES=on REPOS=lib:ro restricted "$DEV/shelf"
  has "vol_same_source: the working directory is copied, also where REPOS has a volume that was added from it" "$SETS/bookstore/1/shelf:/workspace/shelf-1:rw" ai-containers-repo-lib:/workspace/lib:ro
  names_no "vol_same_source: and the folder itself is nowhere" "$DEV/shelf"
  launch SANDBOX_COPIES=specs EXTRA_MOUNTS="$DEV/shelf:copy" REPOS=lib:rw restricted ..
  has "vol_same_source: and so is a marked folder" "$SETS/bookstore/1/shelf:/workspace/shelf:rw" ai-containers-repo-lib:/workspace/lib
  mv "$DEV/app" "$DEV/rack"; sed -i.old "s#$DEV/app|#$DEV/rack|#" "$HOME_DIR/.ai-containers/repos.conf"
  launch SANDBOX_COPIES=on REPOS=app:rw restricted "$DEV/rack"
  has "vol_same_source: one folder under two names has one copy, at both places" "$SETS/bookstore/1/rack:/workspace/rack-1:rw" "$SETS/bookstore/1/rack:/workspace/app:rw"
  names_no "vol_same_source: and the folder itself is nowhere" "$DEV/rack"
}
case_vol_pointers() {
  local url=https://example.invalid/tool.git
  world; with_volumes
  # DOCS_PATH comes first, and would have it read-only.
  launch SANDBOX_COPIES=specs SPECS_PATH=@lib DOCS_PATH=@lib restricted ..
  has "vol_pointers: the specs are copied, to be written to, also where DOCS_PATH names them too" "$(in_vol lib):/workspace/lib" SPECS_PATH=/workspace/lib DOCS_PATH=/workspace/lib
  silent_on "vol_pointers: and nothing says that REPOS has it read-only" "REPOS has it read-only"
  # Writable is the copy alone: where there is none, the repository itself stays read-only.
  launch SANDBOX_COPIES=on REPOS=tool:copy restricted .. --copy new
  launch SPECS_PATH=@lib DOCS_PATH=@lib REPOS=tool:copy restricted .. --copy 2
  has "vol_pointers: --copy of a set that has no copy of it: read-only, as ever" ai-containers-repo-lib:/workspace/lib:ro "$(in_vol tool 2):/workspace/tool"
  says_once "vol_pointers: which is said as ever" "NOTE: repo 'lib' is already mounted (ro); the pointer's :rw is ignored."
  launch SANDBOX_COPIES=specs SPECS_PATH=@lib DOCS_PATH=@lib:ro restricted ..
  has "vol_pointers: who writes :ro behind DOCS_PATH means it" ai-containers-repo-lib:/workspace/lib:ro
  rm -rf "$DEV/app/.git"
  launch SANDBOX_COPIES=specs SPECS_PATH=@app DOCS_PATH=@app restricted ..
  has "vol_pointers: a bound one that cannot be copied stays read-only too" "$DEV/app:/workspace/app:ro"
  repository "$DEV/again"; rm -rf "$DEV/app"; mv "$DEV/again" "$DEV/app"
  launch SANDBOX_COPIES=specs SPECS_PATH=@app DOCS_PATH=@app restricted ..
  has "vol_pointers: and as a copy it is there to be written to" "$SETS/bookstore/1/app:/workspace/app:rw"
  launch SPECS_PATH=@lib DOCS_PATH=@lib restricted ..; has "vol_pointers: with copies off that is as ever" ai-containers-repo-lib:/workspace/lib:ro
  launch SANDBOX_COPIES=on ARCHITECTURE_REPO_PATH=@tool restricted @tool
  has "vol_pointers: ARCHITECTURE_REPO_PATH=@name of the working directory" "$(in_vol tool):/workspace/tool-1" ARCHITECTURE_REPO_PATH=/workspace/tool-1
  repository "$DEV/checkout"; git -C "$DEV/checkout" remote set-url origin "$url"
  launch SANDBOX_COPIES=on DOCS_PATH="$DEV/checkout" restricted @tool
  has "vol_pointers: a checkout of the same address leads to the copy" DOCS_PATH=/workspace/tool-1
  launch SANDBOX_COPIES=on SPECS_PATH=@lib DOCS_PATH=@lib ARCHITECTURE_REPO_PATH="$DEV/lib" restricted @lib
  has "vol_pointers: every pointer to the working directory leads to the copy" SPECS_PATH=/workspace/lib-1 DOCS_PATH=/workspace/lib-1 ARCHITECTURE_REPO_PATH=/workspace/lib-1 AI_CONTAINER_COPIES=/workspace/lib-1
  is "vol_pointers: which is there once" 1 "$(grep -c "^$(in_vol lib):" "$RUN")"
}
case_vol_bound() {
  world; with_volumes
  # As on Linux: a registered repository that is a folder of the host.
  launch SANDBOX_COPIES=on SPECS_PATH=@app restricted @app
  has "vol_bound: @app: a copy of the folder" "$SETS/bookstore/1/app:/workspace/app-1:rw" /workspace/app-1 SPECS_PATH=/workspace/app-1 AI_CONTAINER_COPIES=/workspace/app-1
  names_no "vol_bound: the original is nowhere" "$DEV/app"
  silent_on "vol_bound: nor said to be attached" "REPO: /workspace/app "
  launch SANDBOX_COPIES=specs REPOS="app:copy tool:rw" restricted ..
  has "vol_bound: with the mark" "$SETS/bookstore/1/app:/workspace/app:rw" ai-containers-repo-tool:/workspace/tool
  names_no "vol_bound: the original is nowhere" "$DEV/app"
  launch SANDBOX_COPIES=specs SPECS_PATH="$DEV/app" REPOS=app:rw restricted ..
  has "vol_bound: as the specs, by its folder" "$SETS/bookstore/1/app:/workspace/app:rw" SPECS_PATH=/workspace/app
  launch SANDBOX_COPIES=on VAULT_PATH="$DEV/app" restricted @app
  has "vol_bound: as the vault: it is the working directory" VAULT_PATH=/workspace/app-1
  has_not "vol_bound: and not mounted again" /workspace/vault
  rm -rf "$DEV/app/.git"
  launch SANDBOX_COPIES=on REPOS=app:copy restricted .. --copy new
  refused "vol_bound: one with the mark that is no repository any more" "was a git repository when set 1 was made, and is none now"
}
case_vol_with_folders() {
  world; with_volumes
  launch SANDBOX_COPIES=on SPECS_PATH="$DEV/specs" REPOS=tool:copy restricted ..
  has "vol_with_folders: one set of both kinds" "$SETS/bookstore/1/bookstore:/workspace/bookstore-1:rw" "$SETS/bookstore/1/specs:/workspace/specs:rw" "$(in_vol tool):/workspace/tool" /workspace/bookstore-1
  is "vol_with_folders: the container is told of all" "AI_CONTAINER_COPIES=/workspace/specs /workspace/bookstore-1 /workspace/tool" "$(grep -A2 '^AI_CONTAINER_COPIES=' "$RUN" | tr '\n' ' ' | sed 's/ $//')"
  says_once "vol_with_folders: and so are you" "COPIES: set 1, new: specs, bookstore, tool in a Docker volume ("
}
case_vol_by_number() {
  world; with_volumes
  launch SANDBOX_COPIES=on REPOS=tool:copy restricted @lib
  launch REPOS=tool:rw restricted @lib --copy 1
  has "vol_by_number: --copy 1 with copies off: what the set has a copy of is that" "$(in_vol lib):/workspace/lib-1" "$(in_vol tool):/workspace/tool" ai-containers.copyset=bookstore/1
  mkdir "$LAUNCHER/@lib"
  launch restricted .. --copy 1
  refused "vol_by_number: one that has none of what the launch mounts" "--copy 1: that set has no copy of what this launch mounts"
  # The launch runs in the launcher's folder, where @lib leads to this one.
  repository "$TMP/planted"; rmdir "$LAUNCHER/@lib"; mv "$TMP/planted" "$LAUNCHER/@lib"
  launch EXTRA_MOUNTS="$LAUNCHER/@lib" restricted .. --copy 1
  refused "vol_by_number: a folder that is called @lib is not the repository" "--copy 1: that set has no copy of what this launch mounts"
  launch SANDBOX_COPIES=on REPOS=lib:rwcopy restricted @tool --copy 1
  silent_on "vol_by_number: with :rwcopy: no advice that does not help" "To have it too"
  says_once "vol_by_number: but why" "set 1 has a copy of @lib as well, and this launch does not mount it, since REPOS has @lib as :rwcopy"
  launch REPOS="lib:copy tool:ro" restricted .. --copy 1
  has "vol_by_number: read-only stays so, in the copy" "$(in_vol tool):/workspace/tool:ro" "$(in_vol lib):/workspace/lib"
  launch REPOS=lib:copy restricted @tool --copy new; has "vol_by_number: new: a set of its own" "$(in_vol tool 2):/workspace/tool-2" "$(in_vol lib 2):/workspace/lib"
}
case_vol_not_made() {
  local n
  world; with_volumes
  for n in 1 2; do
    printf 'printf "ERROR: it could not be made\\n" >&2; return %s\n' "$n" > "$FAKE/ensure"
    launch SANDBOX_COPIES=on restricted @lib
    refused "vol_not_made: status $n ends the launch, and nobody gets the original" "ERROR: it could not be made"
    is "vol_not_made: and nobody has the set" "1 " "$RC $(held bookstore)"
    silent_on "vol_not_made: and it goes no further" "HINT:"
  done
  echo 'return 143' > "$FAKE/ensure"; launch SANDBOX_COPIES=on restricted @lib
  refused "vol_not_made: a signal" "the copying of @lib was stopped by a signal (status 143)"; is "vol_not_made: the launch ends with it" 143 "$RC"
  for n in 'COPIES_NAME=lib' 'COPIES_VOLUME=ai-containers-copy-lib-1' 'COPIES_NAME=lib COPIES_VOLUME=/etc' 'COPIES_NAME=lib COPIES_VOLUME=a:/b'; do
    printf '%s; return 0\n' "$n" > "$FAKE/ensure"; launch SANDBOX_COPIES=on restricted @lib
    refused "vol_not_made: no volume that could be mounted ($n)" "no volume is known for the copy of @lib"
  done
  echo 'repo_base_claim "$3" copying; return 1' > "$FAKE/ensure"; echo DAEMON > "$FAKE/id"
  launch SANDBOX_COPIES=on restricted @lib
  is "vol_not_made: a claim on the base that was left goes with the launch" "" "$(find "$HOME_DIR/.ai-containers/.bases" -type f 2>/dev/null)"
  is "vol_not_made: the premise: there was one" 1 "$(find "$HOME_DIR/.ai-containers/.bases" -type d -name ai-containers-repo-lib | grep -c .)"
  rm "$FAKE/ensure" "$FAKE/id"
  launch SANDBOX_COPIES=on restricted @lib; has "vol_not_made: and the next launch has its copy" "$(in_vol lib):/workspace/lib-1"
}
case_vol_settings() {
  local own="$SETS/bookstore/.sets/1/container/lib" n
  world; with_volumes
  launch SANDBOX_COPIES=on restricted @lib
  for n in "/etc/passwd config" "$own/../lib/config config" "$own/config ../config" "$own/config info/exclude" "$own/config modules/../config" "$own/gone/config modules/gone/config" "$HOME_DIR/.ai-containers/repos.conf config"; do
    printf 'COPIES_SETTINGS+=(%q %q)\n' "${n% *}" "${n##* }" > "$FAKE/settings"
    launch SANDBOX_COPIES=on restricted @lib
    refused "vol_settings: an entry that leads elsewhere: $n" "have an entry that none of its kind has" "refusing the launch" "./copies.sh rm 1"
  done
  sub() { mkdir -p "$own/modules/sub/hooks"; printf '[core]\n' > "$own/modules/sub/config"; printf './\n' > "$own/modules/sub/commondir"; : > "$own/modules/sub/config.worktree"; }
  sub
  for n in config hooks commondir config.worktree modules/sub/{config,hooks,commondir,config.worktree}; do
    printf 'for i in "${!COPIES_SETTINGS[@]}"; do [[ "${COPIES_SETTINGS[i]}" != %s ]] || unset "COPIES_SETTINGS[i]" "COPIES_SETTINGS[i-1]"; done; COPIES_SETTINGS=("${COPIES_SETTINGS[@]}")\n' "$n" > "$FAKE/settings"
    launch SANDBOX_COPIES=on restricted @lib
    refused "vol_settings: without $n" "the settings and hooks for the copy of @lib lack $n"
  done
  echo 'return 1' > "$FAKE/settings"; launch SANDBOX_COPIES=on restricted @lib; refused "vol_settings: the library says they are not as they were made"
  rm "$FAKE/settings"
  # The container compares what is mounted with this list.
  cat > "$FAKE/session" <<SESSION
sed -n 's#:/run/ai-launcher:ro\$##p' "$FAKE/run" | while read -r d; do tr '\0' '\n' < "\$d/manifest"; done > "$TMP/manifest"
SESSION
  launch SANDBOX_COPIES=on restricted @lib; rm "$FAKE/session"
  has "vol_settings: a submodule's too" "$own/modules/sub/config:/workspace/lib-1/.git/modules/sub/config:ro" "$own/modules/sub/hooks:/workspace/lib-1/.git/modules/sub/hooks:ro"
  is "vol_settings: each is on the list that the container checks its mounts by" "commondir config config.worktree hooks modules/sub/commondir modules/sub/config modules/sub/config.worktree modules/sub/hooks" \
    "$(sed -n 's#^/workspace/lib-1/.git/##p' "$TMP/manifest" | LC_ALL=C sort | tr '\n' ' ' | sed 's/ $//')"
}
case_vol_gone() {
  world; with_volumes
  launch SANDBOX_COPIES=on restricted @lib
  # Between the look and docker run, which would make it anew.
  in_the_launcher '_ro_files_snapshot() { docker volume rm $(cat '"$FAKE"'/invols/bookstore/1/lib) >/dev/null; }'
  launch SANDBOX_COPIES=on restricted @lib
  refused "vol_gone: a volume that somebody removed at the last moment" "the volume with the copy of @lib, $(in_vol lib), was there a moment ago"
  is "vol_gone: nobody has the set" "" "$(held bookstore)"
}
case_vol_programs() {
  local own="$SETS/bookstore/.sets/1/container/lib"
  world; with_volumes
  echo 'mkdir -p "$own"; printf "[core]\n\tfsmonitor = ./x\n[filter \"f\"]\n\tclean = y\n" > "$own/config"' > "$FAKE/ensure"
  launch SANDBOX_COPIES=on restricted @lib
  says_once "vol_programs: what makes git run programs in the new copy is named" "NOTE: @lib was copied for this container, and its config sets"
  if [[ "$(grep -A1 'was copied for this container' "$ERR")" == *core.fsmonitor* ]]; then pass "vol_programs: by its key"; else fail "vol_programs: by its key: $(said 2000)"; fi
  launch SANDBOX_COPIES=on restricted @lib; silent_on "vol_programs: once" "was copied for this container"
}

for c in "${cases[@]}"; do
  declare -F "case_$c" >/dev/null || scaffold "no case $c"
  STARTER=""
  "case_$c"
  [[ ! -e "$FAKE/bad" ]] || fail "$c: docker was asked for what the fake does not know: $(sort -u "$FAKE/bad")"
done
printf '\n%d failure(s)\n' "$fails"
exit "$(( fails > 0 ))"
