#!/usr/bin/env bash
# tests/test-mac-git-lock.sh — SANDBOX_GIT_LOCK: on a Mac, git's settings in the folders of yours that a launch
# mounts are locked on the disk (chflags uchg) while the container runs, unless it is off (sandbox.sh: `_git_lock()`).
# sandbox.sh is run as a user runs it from a project of its own, with a fake docker.
#
#   bash tests/test-mac-git-lock.sh                   every case
#   bash tests/test-mac-git-lock.sh two killed        these alone
#
# A case is a function case_<name>, listed in $cases, and starts in a home of its own. Only a Mac has such a
# lock: elsewhere the file checks what the setting says there, and skips the rest.
#
# Nothing here goes by luck: where two launches meet, one of them is held still, by a program that stands in
# the place of another one.
set -uo pipefail
# Hermetic: the developer's own pointers must not reach a launch, which locks files in them here.
unset SANDBOX_GIT_LOCK SANDBOX_COPIES VAULT_PATH SPECS_PATH DOCS_PATH ARCHITECTURE_REPO_PATH EXTRA_MOUNTS REPOS SANDBOX_ENV_FILE SANDBOX_WORKDIR

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
ENGINE_DIR="$REPO_DIR"
[[ -f "$ENGINE_DIR/sandbox.sh" ]] || ENGINE_DIR="$REPO_DIR/base"
# shellcheck source=portability.sh
source "$REPO_DIR/tests/portability.sh"

cases=(setting elsewhere default off on yours two ways_out killed killed_between still_runs detached silent another_docker links names one_at_a_time cannot group)
if (( $# > 0 )); then cases=("$@"); fi

fails=0
pass() { printf 'PASS: %s\n' "$1"; }
fail() { printf 'FAIL: %s\n' "$1"; fails=$((fails + 1)); }
scaffold() { printf 'SCAFFOLD-FAILED: %s\n' "$1"; exit 1; }

TMP="$(mktemp -d "${TMPDIR:-/tmp}/mac-git-lock-test.XXXXXX")" || scaffold "mktemp -d"
TMP="$(p_realdir "$TMP")"
[[ -n "$TMP" ]] || scaffold "the temporary folder has no path"
TMP_OWNER="$BASHPID"
# What a killed launch left locked nobody could remove.
unlocked() { [[ "$OSTYPE" != darwin* || ! -e "${1:?}" ]] || /usr/bin/chflags -R nouchg "$1" 2>/dev/null; }
trap '[[ "$BASHPID" == "$TMP_OWNER" ]] && { unlocked "${TMP:?}"; chmod -R u+rwX "${TMP:?}"; rm -rf "${TMP:?}"; } 2>/dev/null' EXIT
mkdir "$TMP/here" && cd "$TMP/here" || scaffold "cd"
export GIT_CEILING_DIRECTORIES="$TMP"
# shellcheck source=lib-git-config.sh
source "$REPO_DIR/tests/lib-git-config.sh"
git_config_isolate "$TMP/gitconfig" || scaffold "git configuration"
git config --file "$TMP/gitconfig" init.defaultBranch main

# ── The fake docker ──────────────────────────────────────────────────────────
# $FAKE/run            the arguments of the last `docker run`, one a line
# $FAKE/state/<name>   what `docker ps -a` says of the container of that name; `running` while it runs
# $FAKE/session        a script that runs while the container does, with its name; its status is the container's
# $FAKE/detached       `docker run` ends with its session, and the container goes on, as after Ctrl-P Ctrl-Q
# $FAKE/id             the id of this Docker; without it, it does not say one
# $FAKE/hangs          docker does not answer when it is asked for a container
# $FAKE/asked          a line for each time that it was
# $FAKE/bad            calls that it refused
mkdir "$TMP/bin"
cat > "$TMP/bin/docker" <<FAKE_DOCKER
#!/usr/bin/env bash
FAKE="$TMP/fake" REPO_DIR="$REPO_DIR"
FAKE_DOCKER
cat >> "$TMP/bin/docker" <<'FAKE_DOCKER'
source "$REPO_DIR/tests/lib-docker-mounts.sh"; mounts_as_v "$@"; set -- "${MOUNTS_AS_V[@]}"
bad() { printf '%s\n' "$*" >> "$FAKE/bad"; echo "docker: $*" >&2; exit 125; }
# On a Mac the container knows each mount by when it, or a thing in it, was last changed, as the launch wrote
# it down (sandbox.sh: `_launcher_entry()`). A lock changes that. So here it is compared at the very end, as
# the container would.
times() {
  local flag="" a from to when things thing now
  local -A at=()
  for a in "$@"; do
    case "$flag" in
      -v) from="${a%%:*}" to="${a#*:}"; at["${to%%:*}"]="$from" ;;
      --mount) from="${a#*source=}" to="${a#*destination=}"; at["${to%%\"*}"]="${from%%\"*}" ;;
    esac
    flag="$a"
  done
  [[ -e "${at[/run/ai-launcher]:-/none}/times" ]] || return 0
  {
    IFS= read -r -d '' _
    while IFS= read -r -d '' when && IFS= read -r -d '' things && IFS= read -r -d '' to; do
      from="${at[$to]:-/none}" now="$(/usr/bin/stat -f %.9Fc "${at[$to]:-/none}")"
      for thing in ${things//,/ }; do [[ "$now" != "$when" && "$(/usr/bin/stat -f %.9Fc "$from/${thing%=*}" 2>/dev/null)" == "${thing#*=}" ]] && now="$when"; done
      [[ "$now" == "$when" ]] || bad "the launch wrote down that $to was last changed at $when, and by now it is $now: $from"
      printf '%s\n' "$to" >> "$FAKE/timed"
    done
  } < "${at[/run/ai-launcher]}/times"
}
case "$1 ${2:-}" in
  'volume '*) exec bash "$REPO_DIR/tests/lib-fake-docker-volume.sh" "$FAKE/volumes" "$@" ;;
  'run -it')
    shift; name="" flag="" rc=0
    for a in "$@"; do [[ "$flag" != --name ]] || name="$a"; flag="$a"; done
    times "$@"
    printf '%s\n' "$@" > "$FAKE/run"
    echo running > "$FAKE/state/$name"
    [[ ! -e "$FAKE/session" ]] || bash "$FAKE/session" "$name" || rc=$?
    [[ -e "$FAKE/detached" ]] || rm -f "$FAKE/state/$name"         # --rm
    exit "$rc" ;;
  'ps -a')
    name="$*"; name="${name#*name=^/}"; name="${name%%\$*}"
    printf '%s\n' "$name" >> "$FAKE/asked"
    [[ ! -e "$FAKE/hangs" ]] || exec sleep 20
    cat "$FAKE/state/$name" 2>/dev/null; exit 0 ;;
  'info --format') [[ "$3" != '{{.ID}}' ]] || cat "$FAKE/id" 2>/dev/null; exit 0 ;;
  'ps '*|'info '*|'context '*|'image inspect') ;;
  *) bad "a command nobody knows: $*" ;;
esac
FAKE_DOCKER
printf '#!/bin/sh\nexit 1\n' > "$TMP/bin/gh"
chmod +x "$TMP/bin/docker" "$TMP/bin/gh"

# ── A home with projects ─────────────────────────────────────────────────────

HOME_DIR="$TMP/home" DEV="$TMP/home/dev" FAKE="$TMP/fake" LAUNCHER=""
RECORDS="$HOME_DIR/.ai-containers/.git-locks"
repository() { git init -q "${1:?}" 2>/dev/null || scaffold "git init $1"; }
# shellcheck source=../shared-files.sh
source "$ENGINE_DIR/shared-files.sh"
project() {  # <name>: a repository in ~/dev with the engine in .ai-containers
  local dir="$DEV/$1/.ai-containers" f
  repository "$DEV/$1"; mkdir "$dir"
  for f in "${AI_CONTAINERS_SHARED_FILES[@]}"; do cp -p "$ENGINE_DIR/$f" "$dir/$f" || scaffold "cp $f"; done
  for f in tools.d services.d; do [[ ! -d "$ENGINE_DIR/$f" ]] || cp -R "$ENGINE_DIR/$f" "$dir/" || scaffold "cp $f"; done
  printf 'nvm-version=\n' > "$dir/sandbox.conf"
  printf 'v0.0.0\n' > "$dir/engine-version"
}
# world: a home with the projects bookstore, whose launcher is $LAUNCHER, and garden, and a repository lib.
world() {
  unlocked "$HOME_DIR"
  rm -rf "${HOME_DIR:?}" "${FAKE:?}"
  mkdir -p "$FAKE/state" "$DEV" "$HOME_DIR/.ai-containers"
  printf '%064d\n' 0 > "$HOME_DIR/.ai-containers/project-id.key"
  project bookstore; project garden; repository "$DEV/lib"
  LAUNCHER="$DEV/bookstore/.ai-containers"
}
is_setting() { [[ "$1" == ?*=* && "${1%%=*}" != *[!ABCDEFGHIJKLMNOPQRSTUVWXYZ_]* ]]; }
AGENT="$(id -u)" AGENTS="$(id -g)"
if [[ "$AGENT" == 0 || "$AGENTS" == 0 ]]; then AGENT=1000 AGENTS=1000; fi
sigpre=()
# A signal that this test was started to ignore no bash can trap; GNU's env can undo that.
if env --default-signal=INT true 2>/dev/null; then sigpre=(env '--default-signal=INT,TERM,HUP'); fi
launcher() {  # [NAME=value]… [argument]…: the process of a launch: this shell becomes it
  local -a settings=(HOME="$HOME_DIR" PATH="$TMP/bin:$PATH" TMPDIR="$TMP" TERM=dumb LANG=en_US.UTF-8
    AI_CONTAINER_GROUP_INIT=clean AI_MACHINE_NAME=machine
    SANDBOX_USER=agent SANDBOX_GROUP=agent SANDBOX_UID="$AGENT" SANDBOX_GID="$AGENTS")
  while is_setting "${1:-}"; do settings+=("$1"); shift; done
  cd "$LAUNCHER" && exec ${sigpre[@]+"${sigpre[@]}"} env -i "${settings[@]}" bash "./${SCRIPT:-sandbox.sh}" "$@"
}
RC=0 ERR="$TMP/err"
launch() {
  rm -f "${FAKE:?}/run"
  ( launcher "$@" ) >"$TMP/out" 2>"$ERR" </dev/null
  RC=$?
}
said() { head -c 2000 "$ERR" | tr '\n' ' '; }
# start [NAME=value]… [argument]…: a launch that goes on beside this test, in a process group of its own as at
# a terminal, once its container runs, which it does until `ends`, `signal` or 60 s are over. STARTED is its process.
STARTED=""
held_session() {
  cat > "$FAKE/session" <<SESSION
: > '$FAKE/up.'"\$1"
for (( i = 0; i < 1200; i++ )); do [[ ! -e '$FAKE/end.'"\$1" ]] || exit 0; sleep 0.05; done
SESSION
}
start() {
  local i
  [[ -e "$FAKE/session" ]] || held_session
  set -m
  launcher "$@" >"$TMP/out" 2>"$ERR" </dev/null &
  STARTED=$!
  set +m
  for (( i = 0; i < 1200; i++ )); do
    ! compgen -G "$FAKE/up.*-$STARTED" >/dev/null || return 0
    running "$STARTED" || break
    sleep 0.05
  done
  fail "SCAFFOLD: the container of the launch did not start: $(said)"
  signal KILL "$STARTED"; wait "$STARTED" 2>/dev/null
  return 1
}
running() { [[ $'\n'"$(jobs -pr)"$'\n' == *$'\n'"$1"$'\n'* ]]; }
# signal <name> <process>: to the whole group of that launch, as a terminal does it, and only while it is this
# shell's own: a number that was kept can be anybody's.
signal() { ! running "$2" || kill "-$1" -- "-$2"; }
over() {  # <process>: until that launch is over; RC is its status
  local i
  for (( i = 0; i < 1200; i++ )); do running "$1" || break; sleep 0.05; done
  (( i < 1200 )) || { signal KILL "$1"; fail "SCAFFOLD: the launch did not come to an end: $(said)"; }
  wait "$1" 2>/dev/null; RC=$?
}
ends() { local f; for f in "$FAKE"/up.*-"$1"; do : > "$FAKE/end.${f##*/up.}"; done; over "$1"; }
killed() { signal KILL "$1"; wait "$1" 2>/dev/null; }                # the launcher, and docker's command with it
gone() { rm -f "$FAKE/state"/*; }                                    # and its container is over as well
# in_the_launcher <function text>: from here on this project's sandbox.sh has it in the place of its own.
in_the_launcher() {
  local engine
  engine="$(cat "$LAUNCHER/sandbox.sh")"
  printf '%s\n' "${engine/$'\ncommand="${1:-'/$'\n'"$1"$'\ncommand="${1:-'}" > "$LAUNCHER/sandbox.sh"
  grep -qF -e "$1" "$LAUNCHER/sandbox.sh" || scaffold "a launcher with another ${1%%(*}"
}

is() { if [[ "$2" == "$3" ]]; then pass "$1"; else fail "$1: expected [$2], got [$3] (status $RC): $(said)"; fi; }  # <what> <expected> <got>
says_once() { is "$1" 1 "$(LC_ALL=C grep -cF -e "$2" "$ERR")"; }         # <what> <text>
silent_on() { is "$1" 0 "$(LC_ALL=C grep -cF -e "$2" "$ERR")"; }
refused() { if (( RC != 0 )) && [[ ! -e "$FAKE/run" ]] && grep -qF -e "$2" "$ERR"; then pass "$1"; else fail "$1 (status $RC): $(said)"; fi; }
# locks [<folder>]: what is locked in there, by its name below it, one behind the other.
locks() { ( cd "${1:-$DEV}" && /usr/bin/find . -flags +uchg -print | sed 's#^\./##' | LC_ALL=C sort | tr '\n' ' ' ); }
records() { local n=0 f; for f in "$RECORDS"/[1-9]*; do [[ ! -e "$f" ]] || n=$((n + 1)); done; echo "$n"; }
ALL="bookstore/.git/commondir bookstore/.git/config bookstore/.git/config.worktree "
LINE="NOTE: git's settings are locked"

# ── The cases ────────────────────────────────────────────────────────────────

case_setting() {
  world
  launch SANDBOX_GIT_LOCK=maybe restricted ..
  refused "setting: any other value than on or off refuses the launch" "ERROR: SANDBOX_GIT_LOCK takes on or off; it is: maybe"
  printf 'SANDBOX_GIT_LOCK=off\n' > "$LAUNCHER/sandbox.env"
  launch restricted ..
  is "setting: off in sandbox.env, which git can bring: it is launched" 0 "$RC"
  says_once "setting: that is ignored, with the usual message for what is this machine's to say" \
    "WARNING: ignoring SANDBOX_GIT_LOCK=... in $LAUNCHER/sandbox.env — a shared sandbox.env cannot set what exposes"
  is "setting: so a Mac locks the files all the same" "$([[ "$OSTYPE" == darwin* ]] && echo 1 || echo 0)" "$(grep -cF -e "$LINE" "$ERR")"
  rm "$LAUNCHER/sandbox.env"
  printf 'SANDBOX_GIT_LOCK=maybe\n' > "$LAUNCHER/sandbox.local.env"
  launch restricted ..
  refused "setting: sandbox.local.env, which is this machine's, can set it" "ERROR: SANDBOX_GIT_LOCK takes on or off; it is: maybe"
}
case_elsewhere() {
  # Where this is a Mac, sandbox.sh takes itself to be on Linux, and gets no folder: one on a disk that ignores
  # case it refuses there.
  local -a what=(restricted ..)
  world
  sed '2s/^/OSTYPE=linux-gnu; /' "$LAUNCHER/sandbox.sh" > "$LAUNCHER/on-linux.sh"
  [[ "$OSTYPE" != darwin* ]] || what=(open)
  SCRIPT=on-linux.sh launch SANDBOX_GIT_LOCK=on "${what[@]}"
  is "elsewhere: on Linux it is launched, and there are no records" "0 yes none" "$RC $([[ -e "$FAKE/run" ]] && echo yes) $([[ -e "$RECORDS" ]] || echo none)"
  says_once "elsewhere: with one line, that it does nothing there" "NOTE: SANDBOX_GIT_LOCK=on does nothing on this computer"
  is "elsewhere: and no other word of it" 1 "$(grep -c -e GIT_LOCK -e locked "$ERR")"
  SCRIPT=on-linux.sh launch SANDBOX_GIT_LOCK=off "${what[@]}"
  silent_on "elsewhere: off says nothing" SANDBOX_GIT_LOCK
  SCRIPT=on-linux.sh launch "${what[@]}"
  is "elsewhere: nor is anything said, locked or on record where nobody has set it" "0 0 none" "$RC $(grep -c -e GIT_LOCK -e locked "$ERR") $([[ -e "$RECORDS" ]] || echo none)"
}
case_default() {
  local how
  world
  printf 'cd %q && /usr/bin/find . -flags +uchg -print | sed "s#^\./##" | LC_ALL=C sort | tr "\n" " " > %q\n' "$DEV" "$FAKE/locked" > "$FAKE/session"
  for how in "" SANDBOX_GIT_LOCK=; do
    launch ${how:+"$how"} restricted ..
    is "default (${how:-not set}): the files are locked while the container runs, and not afterwards" "0 $ALL " "$RC $(cat "$FAKE/locked")$(locks) "
    says_once "default (${how:-not set}): which is said, with how to switch it off" "To switch this off: SANDBOX_GIT_LOCK=off."
  done
}
case_off() {
  world
  printf '/usr/bin/find %q -flags +uchg -print > %q\n' "$DEV" "$FAKE/locked" > "$FAKE/session"
  launch SANDBOX_GIT_LOCK=off restricted ..
  is "off: nothing is locked, nothing on record, and docker is not asked" "0  none none" \
    "$RC $(cat "$FAKE/locked") $([[ -e "$RECORDS" ]] || echo none) $([[ -e "$FAKE/asked" ]] || echo none)"
  is "off: and nothing is said" 0 "$(grep -c -e GIT_LOCK -e 'locked' "$ERR")"
}
case_on() {
  local miss f
  world
  cat > "$FAKE/session" <<SESSION
cd '$DEV' || exit 9
/usr/bin/find . -flags +uchg -print | sed 's#^\./##' | LC_ALL=C sort | tr '\n' ' ' > '$FAKE/locked'
cat '$RECORDS'/[1-9]*/file | tr '\0' '\n' | grep -c / > '$FAKE/on-record'
cd bookstore/.git || exit 9
for f in config CONFIG commondir config.worktree; do
  { echo x >> "\$f"; } 2>/dev/null && echo "wrote \$f"
  { echo y > new; mv -f new "\$f"; } 2>/dev/null && echo "replaced \$f"
  rm -f "\$f" 2>/dev/null && echo "removed \$f"
done > '$FAKE/done'
git config --file config user.name x 2> '$FAKE/git-said' && echo "git wrote it" >> '$FAKE/done'
exit 4
SESSION
  launch SANDBOX_GIT_LOCK=on EXTRA_MOUNTS="$DEV/lib" restricted ..
  is "on: while the container runs, git's settings are locked in each folder of yours" \
    "${ALL}lib/.git/commondir lib/.git/config lib/.git/config.worktree " "$(cat "$FAKE/locked")"
  is "on: and each is on record" 6 "$(cat "$FAKE/on-record")"
  is "on: nothing gets past it, by any name, and git on this machine does not either" "" "$(cat "$FAKE/done")"
  is "on: git says so" "error: could not write config file config: Operation not permitted" "$(cat "$FAKE/git-said")"
  is "on: afterwards nothing is locked or on record, and the launch ends as its container did" "4  0" "$RC $(locks) $(records)"
  says_once "on: one line for all folders" "$LINE"
  says_once "on: with how to switch it off" "SANDBOX_GIT_LOCK=off"
  says_once "on: and how to take a lock off by hand" "chflags nouchg .git/config"
  silent_on "on: nothing is said of settings that changed" "changed while the container ran"
  silent_on "on: nor of a file that could not be locked" "could not all be locked"
  # The lock changes a file, and the container knows it by when it was last changed.
  miss=""; for f in bookstore/.git/{commondir,config,config.worktree} lib/.git/{commondir,config,config.worktree}; do
    grep -qxF -e "/workspace/$f" "$FAKE/timed" 2>/dev/null || miss+=" $f"
  done
  is "on: the launch has written down when each file was last changed, after the lock" "" "$miss"
}
case_yours() {
  world; rm "$DEV/bookstore/.git/config.worktree" 2>/dev/null
  /usr/bin/chflags uchg "$DEV/bookstore/.git/config"
  printf 'cat %q/[1-9]*/file | tr "\\0" "\\n" | sed -n "s#^/.*/##p" | sort | tr "\\n" " " > %q\n' "$RECORDS" "$FAKE/on-record" > "$FAKE/session"
  launch SANDBOX_GIT_LOCK=on restricted ..
  is "yours: a file that you have locked is not on record while the container runs" "commondir config.worktree " "$(cat "$FAKE/on-record")"
  is "yours: and stays locked when it has ended" "0 bookstore/.git/config " "$RC $(locks)"
  silent_on "yours: with no word of it" "could not all be locked"
  # Taken off by hand while the container runs, and git then puts a new file there: that one is none of ours.
  /usr/bin/chflags nouchg "$DEV/bookstore/.git/config"
  printf '/usr/bin/chflags nouchg %q && git config --file %q user.name me && echo done > %q\n' "$DEV/bookstore/.git/config" "$DEV/bookstore/.git/config" "$FAKE/by-hand" > "$FAKE/session"
  launch SANDBOX_GIT_LOCK=on restricted ..
  is "yours: you took a lock off and changed the settings meanwhile: nothing stays locked or on record" "done 0  0" "$(cat "$FAKE/by-hand") $RC $(locks) $(records)"
  silent_on "yours: and no lock is said to be left" "cannot take the lock off"
}
case_two() {
  local one other
  world
  # The one that came first ends first, and then the other way round.
  for one in first last; do
    start SANDBOX_GIT_LOCK=on restricted .. || return; other="$STARTED"
    start SANDBOX_GIT_LOCK=on restricted .. || return
    is "two: the premise: both containers run, and the files are locked ($one)" "$ALL" "$(locks)"
    silent_on "two: the second launch finds nothing amiss ($one)" WARNING
    if [[ "$one" == last ]]; then one="$other"; other="$STARTED"; else one="$STARTED"; fi
    ends "$other"
    is "two: one has ended, and they stay locked for the other" "0 $ALL" "$RC $(locks)"
    ends "$one"
    is "two: the last one takes the lock off" "0  0" "$RC $(locks) $(records)"
  done
  # The time by which the second container knows a file is the one after the first launch's lock, also where
  # that came in between: the first is let go once the second has written its times down.
  cp "$LAUNCHER/sandbox.sh" "$TMP/whole.sh"
  in_the_launcher "$(printf '_copy_lock() {\n  : > %q; while [[ ! -e %q ]]; do sleep 0.05; done\n}' "$FAKE/here" "$FAKE/go")"
  held_session
  set -m; launcher SANDBOX_GIT_LOCK=on restricted .. >"$TMP/out2" 2>"$TMP/err2" </dev/null & other=$!; set +m
  for (( one = 0; one < 1200; one++ )); do [[ ! -e "$FAKE/here" ]] || break; sleep 0.05; done
  cp "$TMP/whole.sh" "$TMP/new.sh" && mv "$TMP/new.sh" "$LAUNCHER/sandbox.sh"     # bash still reads the old one
  if start SANDBOX_GIT_LOCK=on restricted ..; then
    : > "$FAKE/go"
    for (( one = 0; one < 1200; one++ )); do ! compgen -G "$FAKE/up.*-$other" >/dev/null && running "$other" || break; sleep 0.05; done
    is "two: a file that another launch has locked since this one looked is known by its new time" "up " \
      "$(compgen -G "$FAKE/up.*-$other" >/dev/null && echo up) $(grep -F 'last changed at' "$TMP/err2")"
    ends "$STARTED"
  fi
  : > "$FAKE/go"; ends "$other"
}
case_ways_out() {
  local signal
  world
  printf 'exit 125\n' > "$FAKE/session"
  launch SANDBOX_GIT_LOCK=on restricted ..
  is "ways_out: docker fails: nothing stays locked" "125  0" "$RC $(locks) $(records)"
  rm "$FAKE/session"
  for signal in INT HUP TERM; do
    start SANDBOX_GIT_LOCK=on restricted .. || return
    is "ways_out: the premise: they are locked ($signal)" "$ALL" "$(locks)"
    echo exited > "$FAKE/state/bookstore-$STARTED"; signal "$signal" "$STARTED"; over "$STARTED"
    is "ways_out: $signal, and the container is over: nothing stays locked" " 0" "$(locks) $(records)"
    gone
  done
  # At the end it goes off before the launcher puts files back, which it cannot do with a locked one.
  cp "$LAUNCHER/sandbox.sh" "$TMP/whole.sh"
  in_the_launcher "$(printf '_ro_files_restore() { %s > %q; }' "/usr/bin/find '$DEV' -flags +uchg -print | wc -l | tr -d ' '" "$FAKE/locked")"
  printf ':\n' > "$FAKE/session"
  launch SANDBOX_GIT_LOCK=on restricted ..
  is "ways_out: the lock is off before the launcher puts files back" "0 0" "$RC $(cat "$FAKE/locked")"
  cp "$TMP/whole.sh" "$LAUNCHER/sandbox.sh"
  # Refused after the lock, right before docker.
  in_the_launcher "$(printf '_binds_sure() { %s > %q; exit 1; }' "/usr/bin/find '$DEV' -flags +uchg -print | wc -l | tr -d ' '" "$FAKE/locked")"
  launch SANDBOX_GIT_LOCK=on restricted ..
  is "ways_out: a launch that is refused after the lock leaves none" "1 3  0" "$RC $(cat "$FAKE/locked") $(locks) $(records)"
}
case_killed() {
  world
  start SANDBOX_GIT_LOCK=on restricted .. || return
  killed "$STARTED"; gone
  is "killed: the premise: the launcher was killed, and they are still locked" "$ALL 3" "$(locks) $(records)"
  rm "$FAKE/session"
  LAUNCHER="$DEV/garden/.ai-containers" launch SANDBOX_GIT_LOCK=off restricted ..
  is "killed: the next launch takes them off, in another project and with the setting off" "0  0" "$RC $(locks) $(records)"
  is "killed: and says nothing" 0 "$(grep -c -e WARNING -e GIT_LOCK "$ERR")"
  # The folder was moved in between: said once, with the way out.
  start SANDBOX_GIT_LOCK=on restricted .. || return
  killed "$STARTED"; gone; rm "$FAKE/session"
  mv "$DEV/bookstore" "$DEV/shop"
  LAUNCHER="$DEV/garden/.ai-containers"; launch SANDBOX_GIT_LOCK=off restricted ..
  is "killed: the folder was moved meanwhile: it is launched, and the file is named" "0 1" "$RC $(grep -cxF -e "           $DEV/bookstore/.git/config" "$ERR")"
  says_once "killed: with the way out" "chflags nouchg"
  launch SANDBOX_GIT_LOCK=off restricted ..
  is "killed: that is said once" "0 0" "$RC $(records)"; silent_on "killed: and not again" "chflags nouchg"
}
case_killed_between() {
  # The launch is killed at the lock itself, right after it: a chflags stands in that kills it then. What is
  # locked by us is on record at every moment, so the next launch finds it.
  world
  # On macOS 27 a KILL that one of the launcher's own processes sends to its group does not reach all of
  # it: the launcher and lockf went on (measured). So it is sent by a job that has a group of its own.
  cat > "$TMP/bin/kill-launcher" <<STAND_IN
#!/usr/bin/env bash
set -m
kill -KILL -- "-\$(cat '$FAKE/group')" &
wait
sleep 5
STAND_IN
  cat > "$TMP/bin/lock-and-die" <<STAND_IN
#!/usr/bin/env bash
/usr/bin/chflags "\$@"
kill-launcher
STAND_IN
  chmod +x "$TMP/bin/kill-launcher" "$TMP/bin/lock-and-die"
  cp "$LAUNCHER/sandbox.sh" "$TMP/whole.sh"
  # shellcheck disable=SC2016  # the launcher's to expand
  in_the_launcher 'eval "$(declare -f _git_locks_on | sed "s#/usr/bin/chflags -h uchg#lock-and-die -h uchg#")"'
  in_the_launcher "$(printf 'echo "$$" > %q' "$FAKE/group")"
  set -m; launcher SANDBOX_GIT_LOCK=on restricted .. >"$TMP/out" 2>"$ERR" </dev/null & STARTED=$!; set +m
  over "$STARTED"
  is "killed_between: the premise: killed at its first lock" "137 1" "$RC $(locks | wc -w | tr -d ' ')"
  cp "$TMP/whole.sh" "$LAUNCHER/sandbox.sh"
  launch SANDBOX_GIT_LOCK=off restricted ..
  is "killed_between: that one was on record, and the next launch takes it off" "0  0" "$RC $(locks) $(records)"
  # And before it: on record, and not locked yet.
  # shellcheck disable=SC2016  # the launcher's to expand
  in_the_launcher 'eval "$(declare -f _git_locks_on | sed "s#/usr/bin/chflags -h uchg#kill-launcher#")"'
  in_the_launcher "$(printf 'echo "$$" > %q' "$FAKE/group")"
  set -m; launcher SANDBOX_GIT_LOCK=on restricted .. >"$TMP/out" 2>"$ERR" </dev/null & STARTED=$!; set +m
  over "$STARTED"
  is "killed_between: the premise: killed right before its first lock" "137  1" "$RC $(locks) $(records)"
  cp "$TMP/whole.sh" "$LAUNCHER/sandbox.sh"
  launch SANDBOX_GIT_LOCK=off restricted ..
  is "killed_between: and that record goes, with no word" "0  0 0" "$RC $(locks) $(records) $(grep -c WARNING "$ERR")"
}
case_still_runs() {
  local state
  world
  start SANDBOX_GIT_LOCK=on restricted .. || return
  signal HUP "$STARTED"; over "$STARTED"                             # docker says `running` still
  is "still_runs: the premise: the terminal was closed, the launcher is gone, and docker was asked" "1 no yes" \
    "$(( RC != 0 )) $(kill -0 "$STARTED" 2>/dev/null || echo no) $(grep -qxF "bookstore-$STARTED" "$FAKE/asked" && echo yes)"
  is "still_runs: the container goes on, and so does the lock" "$ALL" "$(locks)"
  rm "$FAKE/session"
  for state in running paused; do
    echo "$state" > "$FAKE/state/bookstore-$STARTED"
    LAUNCHER="$DEV/garden/.ai-containers" launch SANDBOX_GIT_LOCK=on restricted ..
    is "still_runs: other launches leave it as long as the container is $state" "0 $ALL" "$RC $(locks)"
  done
  launch SANDBOX_GIT_LOCK=on restricted ..
  is "still_runs: one of the same folder, too, when it begins and when it ends" "0 $ALL" "$RC $(locks)"
  gone
  launch SANDBOX_GIT_LOCK=off restricted ..
  is "still_runs: once the container is over, the next one takes it off" "0  0" "$RC $(locks) $(records)"
}
case_detached() {
  # `docker run` returns while the container goes on: somebody left it with Ctrl-P Ctrl-Q, or the client was ended.
  world; : > "$FAKE/detached"; printf ':\n' > "$FAKE/session"
  launch SANDBOX_GIT_LOCK=on restricted ..
  is "detached: docker run has returned, and the container goes on: so does the lock" "0 $ALL 3" "$RC $(locks) $(records)"
  is "detached: docker was asked once" 1 "$(grep -c . "$FAKE/asked")"
  silent_on "detached: nothing is said to be wrong" WARNING
  launch SANDBOX_GIT_LOCK=off restricted ..
  is "detached: the next launch leaves it as long as that container runs" "0 $ALL" "$RC $(locks)"
  gone; rm "$FAKE/detached"
  launch SANDBOX_GIT_LOCK=off restricted ..
  is "detached: and then takes it off" "0  0" "$RC $(locks) $(records)"
  : > "$FAKE/hangs"
  launch SANDBOX_GIT_LOCK=on restricted ..
  is "detached: docker does not say whether the container goes on: the lock stays" "0 $ALL 3" "$RC $(locks) $(records)"
  rm "$FAKE/hangs"
  launch SANDBOX_GIT_LOCK=off restricted ..
  is "detached: until it does" "0  0" "$RC $(locks) $(records)"
}
case_another_docker() {
  # A container that ran in one Docker, and by now another one answers, which knows nothing of it.
  local first how
  world; echo docker:A > "$FAKE/id"
  start SANDBOX_GIT_LOCK=on restricted .. || return
  killed "$STARTED"; gone; first="$STARTED"; rm "$FAKE/session"; echo docker:B > "$FAKE/id"
  for how in off on; do
    launch SANDBOX_GIT_LOCK="$how" restricted ..
    is "another_docker: another one answers than the one on record: the lock stays, and it is launched ($how)" "0 $ALL 3" "$RC $(locks) $(records)"
    is "another_docker: each launch says so: the folder, the container, its Docker, and the way out ($how)" "1 1" \
      "$(grep -cxF -e "NOTE: git's settings stay locked in $DEV/bookstore/.git: the container bookstore-$first is in the Docker docker:A, and another one answers here." "$ERR") $(grep -cxF -e "      If it has ended: chflags -R nouchg $DEV/bookstore/.git" "$ERR")"
  done
  : > "$FAKE/id"
  launch SANDBOX_GIT_LOCK=off restricted ..
  is "another_docker: the one that answers does not say which one it is: the lock stays" "0 $ALL 3" "$RC $(locks) $(records)"
  echo docker:A > "$FAKE/id"
  launch SANDBOX_GIT_LOCK=off restricted ..
  is "another_docker: the one on record answers again, and has no such container: it goes" "0  0" "$RC $(locks) $(records)"
  silent_on "another_docker: with no word" "stay locked"
  # Taken off by hand, as the message says.
  start SANDBOX_GIT_LOCK=on restricted .. || return
  killed "$STARTED"; gone; rm "$FAKE/session"; echo docker:B > "$FAKE/id"
  /usr/bin/chflags -R nouchg "$DEV/bookstore/.git"
  launch SANDBOX_GIT_LOCK=off restricted ..
  is "another_docker: you took it off by hand: that is no more on record" "0  0" "$RC $(locks) $(records)"
  silent_on "another_docker: nor spoken of" "stay locked"
  # No id when it was locked: the name alone counts.
  rm "$FAKE/id"
  start SANDBOX_GIT_LOCK=on restricted .. || return
  killed "$STARTED"; gone; rm "$FAKE/session"; echo docker:B > "$FAKE/id"
  launch SANDBOX_GIT_LOCK=off restricted ..
  is "another_docker: without an id on record it goes by the name alone" "0  0" "$RC $(locks) $(records)"
}
case_silent() {
  world
  start SANDBOX_GIT_LOCK=on restricted .. || return
  : > "$FAKE/hangs"; signal HUP "$STARTED"; over "$STARTED"; gone
  is "silent: the terminal was closed, and docker does not answer: the lock stays" "$ALL 3" "$(locks) $(records)"
  rm "$FAKE/session"
  launch SANDBOX_GIT_LOCK=off restricted ..
  is "silent: as it does at the next launch, which starts all the same" "0 $ALL 3" "$RC $(locks) $(records)"
  rm "$FAKE/hangs"
  launch SANDBOX_GIT_LOCK=off restricted ..
  is "silent: once docker says that there is no such container, it goes" "0  0" "$RC $(locks) $(records)"
}
case_links() {
  local whole="$TMP/whole.sh"
  world; mkdir "$DEV/mine"; repository "$DEV/mine/repo"
  cp "$LAUNCHER/sandbox.sh" "$whole"
  # Between the look at the folder and the lock, another repository of yours is put in its place.
  cat > "$TMP/turn" <<TURN
mv '$DEV/bookstore/.git' '$DEV/bookstore/.away'; ln -s '$DEV/mine/repo/.git' '$DEV/bookstore/.git'
TURN
  in_the_launcher "$(printf '_binds_sure() { %s > %q; exit 1; }' "/usr/bin/find '$DEV' -flags +uchg -print" "$FAKE/locked")"
  in_the_launcher "$(printf '_copy_lock() { bash %q; }' "$TMP/turn")"
  launch SANDBOX_GIT_LOCK=on restricted ..
  is "links: a link in the place of the folder: nothing that it leads to is locked" "" "$(cat "$FAKE/locked")"
  says_once "links: which is said" "could not all be locked"
  rm "$DEV/bookstore/.git"; mv "$DEV/bookstore/.away" "$DEV/bookstore/.git"; cp "$whole" "$LAUNCHER/sandbox.sh"
  # And in the place of the file, between the launch's own look at it and the one right before the lock.
  : > "$DEV/mine/file"
  printf '[[ -L %q ]] || { mv %q %q; ln -s %q %q; }\n' "$DEV/bookstore/.git/config" "$DEV/bookstore/.git/config" "$DEV/bookstore/.git/was" "$DEV/mine/file" "$DEV/bookstore/.git/config" > "$TMP/turn"
  in_the_launcher "$(printf '_binds_sure() { %s > %q; exit 1; }' "ls -lO '$DEV/bookstore/.git' '$DEV/mine/file' | awk '/uchg/ { print \$NF }' | tr '\n' ' '" "$FAKE/locked")"
  in_the_launcher "$(printf 'eval "$(declare -f _git_locks_alone | sed "s#^{#{ bash %q;#")"' "$TMP/turn")"
  launch SANDBOX_GIT_LOCK=on restricted ..
  is "links: a link in the place of the file: neither it nor what it leads to is locked, and the others are" "commondir config.worktree " "$(cat "$FAKE/locked")"
  says_once "links: which is said, too" "$DEV/bookstore/.git/config is no longer what was checked"
  is "links: and nothing else stays so" " 0" "$(locks) $(records)"
  rm "$DEV/bookstore/.git/config"; mv "$DEV/bookstore/.git/was" "$DEV/bookstore/.git/config"; cp "$whole" "$LAUNCHER/sandbox.sh"
  # While the container runs, as an agent does that can write the folder above. Yours is locked by you.
  /usr/bin/chflags uchg "$DEV/mine/repo/.git/config"
  cat > "$FAKE/session" <<TURN
mv '$DEV/bookstore/.git' '$DEV/bookstore/.away'; ln -s '$DEV/mine/repo/.git' '$DEV/bookstore/.git'
TURN
  launch SANDBOX_GIT_LOCK=on restricted ..
  is "links: put there while the container ran: the lock of yours that it leads to stays" "mine/repo/.git/config " "$(locks "$DEV" | tr ' ' '\n' | grep '^mine' | tr '\n' ' ')"
  is "links: the files that are not to be found any more are named" 1 "$(grep -cxF -e "           $DEV/bookstore/.git/config" "$ERR")"
  unlocked "$DEV"; rm "$DEV/bookstore/.git"; mv "$DEV/bookstore/.away" "$DEV/bookstore/.git"
  # Another folder, with a file that you have locked, and no link at all.
  cat > "$FAKE/session" <<TURN
mv '$DEV/bookstore/.git' '$DEV/bookstore/.away'; cp -R '$DEV/lib/.git' '$DEV/bookstore/.git'; /usr/bin/chflags uchg '$DEV/bookstore/.git/config'
TURN
  launch SANDBOX_GIT_LOCK=on restricted ..
  is "links: another file under the same name, locked by you, stays so" "bookstore/.git/config " "$(locks "$DEV" | tr ' ' '\n' | grep 'bookstore/.git/' | tr '\n' ' ')"
  rm "$FAKE/session"; unlocked "$DEV"
}
case_names() {
  local dir="$DEV/it's a \"shop\""$'\n'"two"
  world; mkdir "$dir"; repository "$dir"
  printf '/usr/bin/find %q -flags +uchg -print0 | tr "\\n\\0" "?\\n" | sed "s#.*/##" | LC_ALL=C sort | tr "\\n" " " > %q\n' "$dir" "$FAKE/locked" > "$FAKE/session"
  launch SANDBOX_GIT_LOCK=on restricted "$dir"
  is "names: a blank, quotes and a line end in the folder's name: its files are locked" "commondir config config.worktree " "$(cat "$FAKE/locked")"
  is "names: and are not afterwards" "0  0" "$RC $(locks "$dir") $(records)"
  silent_on "names: with nothing amiss" "could not all be locked"
}
case_one_at_a_time() {
  local held i seen=""
  world; mkdir "$RECORDS"
  # Another launch is at the records: here a program holds them, until it is let go.
  /usr/bin/lockf -k -s -t 5 "$RECORDS/.lock" bash -c ': > "$1/held"; while [[ ! -e "$1/let-go" ]]; do sleep 0.05; done' _ "$FAKE" & held=$!
  for (( i = 0; i < 200; i++ )); do [[ ! -e "$FAKE/held" ]] || break; sleep 0.05; done
  in_the_launcher "$(printf '_launcher_changed() { :; }\neval "$(declare -f _git_locks_alone | sed "s#^{#{ : > %q;#")"' "$FAKE/waits")"
  held_session
  set -m; launcher SANDBOX_GIT_LOCK=on SANDBOX_MOUNT_TIME_CHECK=off restricted .. >"$TMP/out" 2>"$ERR" </dev/null & STARTED=$!; set +m
  for (( i = 0; i < 1200; i++ )); do [[ ! -e "$FAKE/waits" ]] || break; sleep 0.05; done
  sleep 0.5
  [[ ! -e "$FAKE/run" ]] || seen="docker was started"
  is "one_at_a_time: while another launch is at the records, this one waits, and nothing is locked" " 0" "$seen$(locks) $(records)"
  : > "$FAKE/let-go"; wait "$held"
  for (( i = 0; i < 1200; i++ )); do ! compgen -G "$FAKE/up.*-$STARTED" >/dev/null || break; sleep 0.05; done
  is "one_at_a_time: then it goes on" "$ALL 3" "$(locks) $(records)"
  ends "$STARTED"
  is "one_at_a_time: and leaves nothing" "0  0" "$RC $(locks) $(records)"
}
case_cannot() {
  local whole="$TMP/whole.sh"
  world; cp "$LAUNCHER/sandbox.sh" "$whole"
  # A disk that knows no such lock.
  printf '#!/bin/sh\necho "$3: no such thing" >&2\nexit 1\n' > "$TMP/bin/no-lock"; chmod +x "$TMP/bin/no-lock"
  # shellcheck disable=SC2016  # the launcher's to expand
  in_the_launcher 'eval "$(declare -f _git_locks_on | sed "s#/usr/bin/chflags -h uchg#no-lock -h uchg#")"'
  launch SANDBOX_GIT_LOCK=on restricted ..
  is "cannot: a disk that knows no such lock: it starts all the same, and nothing is on record" "0  0" "$RC $(locks) $(records)"
  says_once "cannot: one line says so, and why" "NOTE: git's settings could not all be locked"
  says_once "cannot: and how to be rid of it" "SANDBOX_GIT_LOCK=off"
  silent_on "cannot: and none that they are" "$LINE"
  # Another launch is at the records for longer than one can wait.
  cp "$whole" "$LAUNCHER/sandbox.sh"
  # shellcheck disable=SC2016  # the launcher's to expand
  in_the_launcher 'eval "$(declare -f _git_locks_alone | sed "s#-t 20#-t 1#")"'
  /usr/bin/lockf -k -s -t 5 "$RECORDS/.lock" bash -c ': > "$1/held"; while [[ ! -e "$1/let-go" ]]; do sleep 0.05; done' _ "$FAKE" &
  while [[ ! -e "$FAKE/held" ]]; do sleep 0.05; done
  launch SANDBOX_GIT_LOCK=on restricted ..
  is "cannot: another launch is at the records and stays there: it starts all the same" "0  0" "$RC $(locks) $(records)"
  says_once "cannot: with that line" "NOTE: git's settings could not all be locked"
  : > "$FAKE/let-go"; wait "$!"
  # Nothing can be recorded: then nothing is locked either.
  cp "$whole" "$LAUNCHER/sandbox.sh"; rm -rf "${RECORDS:?}"; ln -s "$DEV/mine" "$RECORDS"; mkdir "$DEV/mine"
  launch SANDBOX_GIT_LOCK=on restricted ..
  is "cannot: a link in the place of the records: nothing is locked, and nothing written through it" "0 " "$RC $(locks)$(ls -A "$DEV/mine")"
  says_once "cannot: which is said as well" "NOTE: git's settings could not all be locked"
}
case_group() {
  # With a dot before it, no container group can have that name.
  world
  start SANDBOX_GIT_LOCK=on restricted .. || return
  ( cd "$LAUNCHER" && env -i HOME="$HOME_DIR" PATH="$TMP/bin:$PATH" TERM=dumb LANG=en_US.UTF-8 bash ./group.sh list ) >"$TMP/groups" 2>&1 </dev/null
  is "group: the premise: there are records, and group.sh lists the group of this launch" "3 1" "$(records) $(grep -c '^default ' "$TMP/groups")"
  is "group: the folder of the records is no group" 0 "$(grep -c 'git-locks' "$TMP/groups")"
  ends "$STARTED"
}

for name in "${cases[@]}"; do
  declare -F "case_$name" >/dev/null || scaffold "no case $name"
  if [[ "$OSTYPE" != darwin* && "$name" != setting && "$name" != elsewhere ]]; then echo "SKIP: $name: chflags, which only a Mac has"; continue; fi
  "case_$name"
  if [[ -s "$FAKE/bad" ]]; then fail "$name: docker was asked something wrong: $(head -5 "$FAKE/bad" | tr '\n' ' ')"; fi
done
unlocked "$TMP"
printf '\n'
if (( fails )); then printf '%s check(s) FAILED\n' "$fails"; exit 1; fi
printf 'All checks passed.\n'
