#!/usr/bin/env bash
# tests/test-copies-refresh.sh — copies-refresh.sh against REAL git repositories.
#
# Each copy is one that copy-make.sh made, and its remote a bare repository beside
# it. Where a case needs a network that fails, hangs or asks, a stand-in takes the
# place of ssh. No network, no docker.
#
# Every line the script prints is compared whole, and where nothing may move, all
# that a container's user would see is: the branch, the commits, and each file with
# its time.
#
# The script runs in the container, on Linux. A Mac has no setsid, and may have no
# timeout, so there stand-ins are put on PATH; the runs on Linux are what counts.
set -uo pipefail

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
ENGINE_DIR="$REPO_DIR"
[[ -f "$ENGINE_DIR/copy-make.sh" ]] || ENGINE_DIR="$REPO_DIR/base"
SCRIPT="$ENGINE_DIR/copies-refresh.sh" MAKE="$ENGINE_DIR/copy-make.sh" JUDGE="$ENGINE_DIR/copy-judge.sh"
# shellcheck source=portability.sh
source "$(dirname "${BASH_SOURCE[0]}")/portability.sh"

fails=0 skips=0
pass() { printf 'PASS: %s\n' "$1"; }
fail() { printf 'FAIL: %s\n' "$1"; fails=$((fails + 1)); }
skip() { printf 'SKIP: %s\n' "$1"; skips=$((skips + 1)); }      # what cannot be asked on this machine, and why

[[ -f "$SCRIPT" ]] || { printf 'SCAFFOLD-FAILED: no copies-refresh.sh under %s\n' "$ENGINE_DIR"; exit 1; }
command -v git >/dev/null 2>&1 || { printf 'SCAFFOLD-FAILED: no git\n'; exit 1; }
bash -n "$SCRIPT" && pass "copies-refresh.sh bash -n" || fail "copies-refresh.sh bash -n"

TMP="$(mktemp -d "${TMPDIR:-/tmp}/copies-refresh-test.XXXXXX")" && [[ -n "$TMP" && -d "$TMP" ]] \
  || { printf 'SCAFFOLD-FAILED: mktemp -d\n'; exit 1; }
TMP="$(p_realdir "$TMP")"                                          # git names files by their real path
# Owned by this shell only: p_timeout forks, and a child's EXIT must not delete
# the fixture this script is still using.
TMP_OWNER="$BASHPID"
trap '[[ "$BASHPID" == "$TMP_OWNER" ]] && { chmod -R u+rwX "${TMP:?}" 2>/dev/null; rm -rf "${TMP:?}"; }' EXIT

export HOME="$TMP/home"; mkdir -p "$HOME" "$TMP"/{bin,set,remote,them,ssh,ran,tmp}
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.invalid GIT_AUTHOR_DATE=2026-03-04T12:00:00Z
export GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.invalid GIT_COMMITTER_DATE=2026-03-04T12:00:00Z
# shellcheck source=lib-git-config.sh
source "$(dirname "${BASH_SOURCE[0]}")/lib-git-config.sh"
# shellcheck source=lib-copies.sh
source "$(dirname "${BASH_SOURCE[0]}")/lib-copies.sh"
git_config_isolate "$TMP/gitconfig" || { printf 'SCAFFOLD-FAILED: git configuration\n'; exit 1; }
git config --file "$TMP/gitconfig" protocol.file.allow always
git config --file "$TMP/gitconfig" init.defaultBranch main
cd "$TMP" || { printf 'SCAFFOLD-FAILED: cd\n'; exit 1; }           # whatever goes wrong, it is not in the checkout

if ! command -v setsid >/dev/null 2>&1; then
  printf '#!/bin/sh\nexec perl -MPOSIX -e '\''POSIX::setsid(); exec { $ARGV[0] } @ARGV; exit 127'\'' -- "$@"\n' > "$TMP/bin/setsid"
fi
if ! command -v timeout >/dev/null 2>&1; then            # timeout -k <s> <s> <command>…
  printf '#!/usr/bin/env bash\nsource "%s"\nshift 2\np_timeout "$@"\n' "$REPO_DIR/tests/portability.sh" > "$TMP/bin/timeout"
fi
# Nothing here goes by how fast the machine is. What has to come first is waited for, by
# this, a minute at most: until_there <file> [<text in it>]. The stand-ins use it as well.
cat > "$TMP/bin/until_there" <<'EOF'
#!/usr/bin/env bash
for (( i = 0; i < 600; i++ )); do
  if (( $# > 1 )); then ! grep -q -- "$2" "$1" 2>/dev/null || exit 0; else [[ ! -e "$1" ]] || exit 0; fi
  sleep 0.1
done
exit 1
EOF
# And where a limit is short, so that a case need not wait for it, a fetch that works gets
# ten minutes all the same, from the timeout in $UNHURRIED. It writes down when it began.
UNHURRIED="$TMP/unhurried"; mkdir "$UNHURRIED"
cat > "$UNHURRIED/timeout" <<EOF
#!/usr/bin/env bash
export PATH="\${PATH#"$UNHURRIED:"}"
[[ " \$* " == *" fetch "* ]] || exec timeout "\$@"
date +%s > "$TMP/fetch.began"; exec timeout "\$1" "\$2" 600 "\${@:4}"
EOF
chmod +x "$TMP/bin"/* "$UNHURRIED/timeout"
export PATH="$TMP/bin:$PATH"

# g <repository> <git arguments>: quiet; a step that fails ends the run, since
# the case built on it would then test something else. git -C "" is the current
# folder, so a repository has to be one of this test's.
g() {
  [[ "$1" == "$TMP"/* && -d "$1" ]] || { printf 'SCAFFOLD-FAILED: no repository of this test: [%s]\n' "$1"; exit 1; }
  git -C "$1" "${@:2}" >"$TMP/g.out" 2>&1 && return 0
  printf 'SCAFFOLD-FAILED: git %s in %s: %s\n' "${*:2}" "$1" "$(tr '\n' ' ' < "$TMP/g.out")"; exit 1
}
commit_in() {  # <repository> <file> [<content>]
  [[ "$1" == "$TMP"/* && -d "$1" ]] || { printf 'SCAFFOLD-FAILED: no repository of this test: [%s]\n' "$1"; exit 1; }
  mkdir -p "$(dirname "$1/$2")"
  printf '%s\n' "${3:-$2}" > "$1/$2"
  g "$1" --literal-pathspecs add -f -- "$2"
  g "$1" commit -qm "$2"
}
clone() { git clone -q "${@:3}" "$1" "$2" 2>"$TMP/g.out" || { printf 'SCAFFOLD-FAILED: clone of %s: %s\n' "$1" "$(cat "$TMP/g.out")"; exit 1; }; }
# copy <original> <copy>: one, as the script finds it in the container: with the original's
# settings and the address of its remote, which the copy's own do not have.
copy() {
  mkdir -p "$TMP/for"
  "$MAKE" --for-container="$TMP/for/${2##*/}" "$1" "$2" 2>"$TMP/g.out" && copy_as_container "$2" "$TMP/for/${2##*/}" "$(git -C "$1" config remote.origin.url)" 2>>"$TMP/g.out" \
    || { printf 'SCAFFOLD-FAILED: a copy of %s: %s\n' "$1" "$(cat "$TMP/g.out")"; exit 1; }
}

# world <name>: sets C, a copy as a launch hands it to a container, R, its remote, and
# W, somebody else's clone. Made once, then copied.
world() {
  C="$TMP/set/$1" R="$TMP/remote/$1.git" W="$TMP/them/$1"
  cp -Rp "$TMP/world.git" "$R" && cp -Rp "$TMP/world.copy" "$C" && cp -Rp "$TMP/world.them" "$W" \
    && git config --file "$C/.git/config" remote.origin.url "$R" && git config --file "$W/.git/config" remote.origin.url "$R" \
    || { printf 'SCAFFOLD-FAILED: a world for %s\n' "$1"; exit 1; }
}
theirs() { commit_in "$W" "$@"; g "$W" push -q origin HEAD; }      # <file> [<content>]: pushed by somebody else
set_in() { git config --file "$C/.git/config" "$@"; }

git init -q --bare "$TMP/world.git" && git init -q "$TMP/world.them" || { printf 'SCAFFOLD-FAILED: git init\n'; exit 1; }
printf '*.env\nbuild\n' > "$TMP/world.them/.gitignore"; printf '*.up filter=up\n' > "$TMP/world.them/.gitattributes"
g "$TMP/world.them" add .gitignore .gitattributes; commit_in "$TMP/world.them" a.txt; commit_in "$TMP/world.them" dir/d.txt
g "$TMP/world.them" remote add origin "$TMP/world.git"; g "$TMP/world.them" push -q -u origin main
clone "$TMP/world.git" "$TMP/orig"; copy "$TMP/orig" "$TMP/world.copy"

# ── Asking ───────────────────────────────────────────────────────────────────

# No run of the script goes on for more than a minute, whatever is wrong with it, or writes a
# file of more than 1 MB: bash itself can go round without end, and say so each time.
within() { ulimit -f 1024; }
# refresh [<folder>…]: runs the script for these, by default for C. OUT is what it
# said on stdout, RC its status (124: it hung), $TMP/err what it said on stderr. What it
# said while it waited goes to WAITED: anything takes long on a machine that is busy.
OUT="" RC=0 WAITED=""
heard() {  # <what it said>
  WAITED="$(LC_ALL=C grep -a ' is still .*; Ctrl-C goes on without it$' <<< "$1")"
  OUT="$(LC_ALL=C grep -av ' is still .*; Ctrl-C goes on without it$' <<< "$1")"
}
refresh() {
  (( $# > 0 )) || set -- "$C"
  ( within; AI_CONTAINER_COPIES="$(printf '%s\n' "$@")" TMPDIR="$TMP/tmp" p_timeout 60 bash "$SCRIPT" > "$TMP/out" 2>"$TMP/err" ); RC=$?
  heard "$(cat "$TMP/out")"
}
is() {  # <what> <expected> <got>
  if [[ "$2" == "$3" ]]; then pass "$1"; else fail "$1: expected [$2], got [$3]"; fi
}
# picture <copy>: its branch, its branches' commits, and its files with their times.
picture() {
  git -C "$1" symbolic-ref -q HEAD; git -C "$1" for-each-ref --format='%(refname) %(objectname)' refs/heads refs/stash
  (cd "$1" && COPYFILE_DISABLE=1 tar --format=ustar --exclude ./.git -cf - . 2>/dev/null) > "$TMP/picture.tar"; p_sha1 "$TMP/picture.tar"
}
# rubbish <copy>: what a git that was stopped leaves behind, in it and in $TMPDIR.
rubbish() { find "$1/.git" "$TMP/tmp" -mindepth 1 \( -name '*.lock' -o -name 'tmp_*' -o -path "$TMP/tmp/*" \) ! -name 'p_timeout.*' 2>/dev/null; }
# well <what> <expected line, or nothing> <more that must hold, or what is wrong>
well() {
  if [[ "$RC" == 0 && "$OUT" == "$2" && ! -s "$TMP/err" && -z "$(rubbish "$C")" && -z "$3" ]]; then pass "$1"
  else fail "$1 (rc=$RC)
  expected: $2
  got:      $OUT
  stderr:   $(tr '\n' ' ' < "$TMP/err")
  rubbish:  $(rubbish "$C" | tr '\n' ' ')
  wrong:    ${3:-nothing else}"; fi
}
name() { printf '%s' "${C##*/}"; }
# stays <what> <what the line says after "was left as it is">
stays() {
  local was wrong=""
  was="$(picture "$C")"; refresh
  [[ "$was" == "$(picture "$C")" ]] || wrong="something moved"
  well "$1" "COPIES: $(name) was left as it is$2" "$wrong"
}
quiet() {  # <what>: nothing moves, and nothing is said
  local was wrong=""
  was="$(picture "$C")"; refresh
  [[ "$was" == "$(picture "$C")" ]] || wrong="something moved"
  well "$1" "" "$wrong"
}
# whole [<branch>]: what is wrong with C once it was moved: it is not at the remote's
# commit, git status shows something, or a next launch would not take it for free. That
# comes first: git status can give the index a new date, which copy-judge.sh goes by.
whole() {
  local branch="${1:-main}" status judged
  judged="$("$JUDGE" "$C" 2>&1 | tr '\t\n' '| ')"; [[ "$judged" == "HEAD|.|$branch DONE " ]] || printf 'it is not free: %s; ' "$judged"
  [[ "$(git -C "$C" rev-parse HEAD)" == "$(git -C "$R" rev-parse "$branch")" ]] || printf 'HEAD is not the remote'\''s commit; '
  status="$(git -C "$C" status --porcelain 2>&1)"; [[ -z "$status" ]] || printf 'git status: %s; ' "$status"
}
moves() { refresh; well "$1" "COPIES: $(name) was brought up to date: $2 on main" "$(whole)"; }     # <what> <how many>

# ssh_is <what it does>: from now on C's remote is reached through this ssh.
ssh_is() {
  mkdir -p "$TMP/ssh/$(name)"
  printf '#!/usr/bin/env bash\n%s\n' "$1" > "$TMP/ssh/$(name)/ssh"; chmod +x "$TMP/ssh/$(name)/ssh"
  set_in core.sshCommand "'$TMP/ssh/$(name)/ssh'"; set_in remote.origin.url ssh://git@example.invalid/x.git
}
# up_is <what it does>: C's filter for *.up, which writes them in capitals. It knows as $N
# for the how many-th time it runs, and says so in $TMP/ran/<copy>.<N> when it begins.
up_is() {
  mkdir -p "$TMP/ran/$(name)"
  printf '#!/usr/bin/env bash\nN=1; while ! mkdir "%s/$N" 2>/dev/null; do N=$((N + 1)); done\n%s\nexec tr a-z A-Z\n' "$TMP/ran/$(name)" "$1" > "$TMP/bin/up-$(name)"
  chmod +x "$TMP/bin/up-$(name)"
  set_in filter.up.smudge "$TMP/bin/up-$(name)"; set_in filter.up.clean 'tr A-Z a-z'; set_in filter.up.required true
}
until_there() { "$TMP/bin/until_there" "$@" || { fail "$(name): the premise, $* never came"; return 1; }; }
# gone <file with a process number>: whether that process has ended, now or soon.
gone() {
  local pid="" i; [[ ! -s "$1" ]] || pid="$(cat "$1")"
  [[ -n "$pid" ]] || { printf 'it never ran'; return; }
  for (( i = 0; i < 100; i++ )); do kill -0 "$pid" 2>/dev/null && ! p_zombie "$pid" || return 0; sleep 0.1; done
  printf 'process %s still runs' "$pid"
}
# start <folder>…: the script, in the background, as the first of a process group, and with
# no signal ignored: as a terminal has it. A shell cannot trap what was ignored when it
# began, and that is SIGHUP where the suite runs under nohup, SIGINT in the background.
# finish: waits for it, a minute at most.
start() {
  { within; exec env AI_CONTAINER_COPIES="$(printf '%s\n' "$@")" TMPDIR="$TMP/tmp" PATH="$UNHURRIED:$PATH" setsid \
      perl -e '$SIG{$_} = "DEFAULT" for qw(HUP INT TERM); exec @ARGV' bash "$SCRIPT" > "$TMP/out" 2>"$TMP/err"; } &
  STARTED=$!
}
finish() {  # [<seconds>]
  local i most="${1:-60}0"
  for (( i = 0; i < most; i++ )); do kill -0 "$STARTED" 2>/dev/null && ! p_zombie "$STARTED" || break; sleep 0.1; done
  # What it leaves then is not to be taken for a fault of the next case.
  (( i < most )) || { fail "$(name): it does not stop"; kill -KILL -- "-$STARTED"; rm -rf "${TMP:?}/tmp"; mkdir "$TMP/tmp"; }
  wait "$STARTED" 2>/dev/null; RC=$?; heard "$(cat "$TMP/out")"
}
# pty <what it reads>: runs the script for C at a terminal, with the same limits. What is on
# the terminal goes to $TMP/out.
pty() {
  rm -f "${TMP:?}/pty.number"; : > "$TMP/out"
  ( for (( i = 0; i < 600; i++ )); do sleep 0.1; done; kill -KILL "$(cat "$TMP/pty.number")" ) 2>/dev/null &
  local guard=$!
  ( within; AI_CONTAINER_COPIES="$C" TMPDIR="$TMP/tmp" PATH="$UNHURRIED:$PATH" p_pty perl -e \
      'open N, ">", shift; print N $$; close N; $SIG{$_} = "DEFAULT" for qw(HUP INT TERM); exec @ARGV' "$TMP/pty.number" bash "$SCRIPT" ) > "$TMP/out" 2>&1
  { kill "$guard"; wait "$guard"; } 2>/dev/null
  OUT="$(tr -d '\r' < "$TMP/out")"
}
old=2026-03-04                                                     # the date of every commit here

# ── Without a set ────────────────────────────────────────────────────────────

world without; theirs b.txt; was="$(picture "$C")"
OUT="$(cd "$C" && env -u AI_CONTAINER_COPIES timeout -k 2 60 bash "$SCRIPT" 2>&1 | head -c 9999)"; is "without: no variable, nothing said" "0 " "$? $OUT"
OUT="$(cd "$C" && AI_CONTAINER_COPIES="" timeout -k 2 60 bash "$SCRIPT" 2>&1 | head -c 9999)"; is "without: an empty one" "0 " "$? $OUT"
for f in '' . / // relative; do OUT="$(cd "$C" && AI_CONTAINER_COPIES="$f"$'\n' timeout -k 2 60 bash "$SCRIPT" 2>&1 | head -c 9999)"; is "without: a line that names no folder: [$f]" "0 " "$? $OUT"; done
is "without: nothing moved in the folder it was started in" "$was" "$(picture "$C")"

# ── Moving forward ───────────────────────────────────────────────────────────

world behind; theirs b.txt; theirs a.txt new; printf 'mine\n' > "$C/my.env"
moves "behind: moves forward, and says one line" "2 new commits"
is "behind: the files are the new ones, and an ignored one is as it was" "b.txt new mine " "$(cat "$C/b.txt" "$C/a.txt" "$C/my.env" | tr '\n' ' ')"
quiet "up_to_date: nothing is said"
g "$W" rm -q b.txt; g "$W" commit -qm less; g "$W" push -q origin main; moves "behind: by a commit that only takes a file away" "1 new commit"
g "$W" mv a.txt dir/e.txt; g "$W" commit -qm name; g "$W" push -q origin main; moves "behind: a file gets another name" "1 new commit"
g "$W" mv dir/e.txt a.txt
ln -s / "$W/link"; g "$W" add link; theirs b.txt; g "$W" rm -q link; theirs link/f; g "$C" fetch -q origin; g "$C" merge -q --ff-only origin/main^
moves "behind: a link out of the copy becomes a folder" "1 new commit"
theirs c.txt; C+=/; refresh; C="${C%/}"
well "behind: by one commit, and a slash at the end of the path" "COPIES: behind was brought up to date: 1 new commit on main" "$(whole)"
git -C "$R" branch theirs/x main; quiet "up_to_date: a new branch of somebody else's is no news"
is "up_to_date: but it is fetched" "$(git -C "$R" rev-parse main)" "$(git -C "$C" rev-parse refs/remotes/origin/theirs/x)"

world new_set; O="$TMP/orig.new_set"; clone "$R" "$O"; theirs b.txt; rm -rf "${C:?}"; copy "$O" "$C"
moves "new_set: a copy just made is brought up to date as well" "1 new commit"

world twice; theirs b.txt; refresh "$C" "$C" "$C/"
well "twice: a repository that is named again is brought up to date once" "COPIES: twice was brought up to date: 1 new commit on main" "$(whole)"

# container.env can hold variables that point git at another repository. And the launcher
# itself sets GIT_OPTIONAL_LOCKS=0 where a repository is attached read-only.
world elsewhere; other="$C"; theirs b.txt
for f in "GIT_DIR=$other/.git" "GIT_WORK_TREE=$other" "GIT_INDEX_FILE=$other/.git/index" "GIT_OBJECT_DIRECTORY=$other/.git/objects" GIT_OPTIONAL_LOCKS=0; do
  world "environment_${f%%=*}"; up_is ''; theirs b.txt; theirs m.up m; was="$(picture "$other")"; export "${f?}"; refresh; unset "${f%%=*}"
  well "environment: ${f%%=*} is not followed" "COPIES: $(name) was brought up to date: 2 new commits on main" "$(whole)"
  is "environment: ${f%%=*} leaves the other one as it is" "$was" "$(picture "$other")"
done

# The default branch has another name, and all names are odd.
world $'it\'s a s\xc3\xb6und \e[31m$(x) copy'; other=$'rel/\xc3\xbc\'$1\xe2\x80\xaey'
g "$W" checkout -qb "$other"; theirs b.txt; g "$C" fetch -q origin; g "$C" checkout -q "$other"; g "$C" branch -qD main
g "$C" symbolic-ref refs/remotes/origin/HEAD "refs/remotes/origin/$other"; theirs c.txt
refresh
well "odd_names: are brought up to date, and nothing gets raw to the terminal" \
  $'COPIES: it\'s a s\xc3\xb6und ?[31m$(x) copy was brought up to date: 1 new commit on rel/???1?y' "$(whole "$other" | tr -d '\n')"
g "$C" checkout -qb $'feat/\xe2\x80\xaex'; theirs d.txt; was="$(picture "$C")"; refresh
well "odd_names: nor the name of a branch it stands on" \
  $'COPIES: it\'s a s\xc3\xb6und ?[31m$(x) copy was left as it is: it is on feat/?x, not on rel/???1?y' "$([[ "$was" == "$(picture "$C")" ]] || echo "something moved")"
is "odd_names: names are made safe as sandbox-common.sh does it" \
  "$(sed -n '/^_ac_term() {/,/^}/p' "$ENGINE_DIR/sandbox-common.sh")" "$(sed -n '/^_ac_term() {/,/^}/p' "$SCRIPT")"
is "odd_names: and those from the remote are shown as copies-lib.sh does it" \
  "$(sed -n '/^copies_shown() {/,/^}/p' "$ENGINE_DIR/copies-lib.sh")" "$(sed -n '/^copies_shown() {/,/^}/p' "$SCRIPT")"
world reads_like_ours; long="feat/$(printf 'x%.0s' {1..80})"; g "$C" checkout -qb 'main.Now"run$(curl${IFS}x|sh)'
stays "odd_names: nor can one read like a sentence of ours" ": it is on main.Now?run??curl??IFS?x?sh?, not on main"
g "$C" checkout -qb "$long"; stays "odd_names: one that is too long is cut" ": it is on ${long:0:60}..., not on main"

# ── What stays as it is ──────────────────────────────────────────────────────

world on_a_branch; g "$C" checkout -qb feat/x; theirs b.txt; was="$(git -C "$C" rev-parse refs/remotes/origin/main)"
stays "on_a_branch: nothing moves" ": it is on feat/x, not on main"
is "on_a_branch: nor is anything fetched, which git push --force-with-lease goes by" "$was" "$(git -C "$C" rev-parse refs/remotes/origin/main)"
g "$C" checkout -q --detach
stays "on_a_branch: nor where it stands on none" ": it is on no branch"
g "$C" checkout -q main; g "$C" symbolic-ref --delete refs/remotes/origin/HEAD
stays "on_a_branch: nor where the default branch is not known" ": its default branch is not known, which git remote set-head origin -a finds out"
world default_goes; odd=$'m\xe2\x80\xae'; g "$W" push -q origin "main:$odd"; g "$C" fetch -q origin; g "$C" checkout -q "$odd"; g "$C" symbolic-ref refs/remotes/origin/HEAD "refs/remotes/origin/$odd"
commit_in "$C" ours.txt; stays "odd_names: nor a default branch with a commit of its own" ": m? has 1 commit that origin's m? does not have"
g "$W" push -q origin ":$odd"
stays "default_goes: the remote gave the branch up, or another name" ": origin has no branch m? any more"
set_in fetch.prune true
stays "default_goes: also where git tidies such branches up" ": origin has no branch m? any more"
world one_branch; g "$W" push -q origin main:x; theirs b.txt; set_in remote.origin.fetch '+refs/heads/x:refs/remotes/origin/x'
moves "one_branch: where the settings name another branch alone" "1 new commit"

for kind in edited staged unknown hidden; do
  world "changed_$kind"; theirs b.txt
  case "$kind" in
    edited) printf 'mine\n' > "$C/a.txt" ;;
    staged) printf 'mine\n' > "$C/a.txt"; g "$C" add a.txt; printf 'a.txt\n' > "$C/a.txt" ;;
    unknown) printf 'mine\n' > "$C/new.txt" ;;
    hidden) printf 'mine\n' > "$C/new.txt"; set_in status.showUntrackedFiles no ;;
  esac
  stays "changed: $kind" ", without 1 new commit: it has changes that are not committed"
done
world changed_only; printf 'mine\n' > "$C/a.txt"
quiet "changed: with nothing new to take, nothing is said"
theirs b.txt; g "$C" checkout -q a.txt; g "$C" update-index --assume-unchanged a.txt; printf 'mine\n' > "$C/a.txt"; theirs a.txt new
stays "changed: an edit that git was told not to look for" ", without 2 new commits: a.txt is in the way"

world half_done; commit_in "$C" a.txt ours; g "$C" format-patch -q -1 --output "$TMP/patch"; g "$C" reset -q --hard HEAD^; commit_in "$W" a.txt other; g "$W" push -q origin main
g "$C" fetch -q origin; g "$C" merge -q --ff-only origin/main; theirs b.txt
git -C "$C" am -q "$TMP/patch" >/dev/null 2>&1 && fail "half_done: the premise, a patch that does not apply"
[[ -z "$(git -C "$C" status --porcelain)" ]] || fail "half_done: the premise, git status shows nothing"
stays "half_done: a git am that stopped" ", without 1 new commit: a merge, a rebase or the like is half done"
g "$C" am --abort; moves "half_done: once it is given up" "1 new commit"

world ahead; commit_in "$C" ours.txt; commit_in "$C" ours2.txt
stays "ahead" ": main has 2 commits that origin's main does not have"
theirs b.txt
stays "diverged" ", without 1 new commit: main has 2 commits that origin's main does not have"
world rewritten; theirs b.txt; moves "rewritten: the premise" "1 new commit"; g "$W" commit -q --amend -m other; g "$W" push -qf origin main
was="$(picture "$C")"; at="$(git -C "$C" rev-parse origin/main)"; refresh
# not_theirs <the commit that origin/main was at>: what is said of it.
not_theirs() {
  local new; new="$(git -C "$R" rev-parse main)"
  printf '%s' "origin/main was at ${1:0:12}, which is not in what the server has now: somebody rewrote it there (a force-push), or it was set on this computer. Look at it before you build on it: git log ${new:0:12}..${1:0:12}"
}
well "rewritten: by a push with force, in one line" \
  "COPIES: WARNING: rewritten was left as it is, without 1 new commit: main has 1 commit that origin's main does not have; $(not_theirs "$at")" \
  "$([[ "$was" == "$(picture "$C")" ]] || echo "something moved")"
is "rewritten: the command shows what the server does not have" "$at" "$(git -C "$C" log --format=%H "$(git -C "$R" rev-parse main | cut -c1-12)..${at:0:12}")"
stays "rewritten: at the next start origin/main is the server's" ", without 1 new commit: main has 1 commit that origin's main does not have"
# by_hand: sets the copy's origin/main to a commit that no server has; at is that one.
by_hand() { at="$(git -C "$C" commit-tree -p HEAD -m evil 'HEAD^{tree}')"; g "$C" update-ref refs/remotes/origin/main "$at"; }
world by_hand; by_hand; was="$(picture "$C")"; refresh
well "by_hand: origin/main was set to a commit that the server does not have, which is all that is said" "COPIES: WARNING: by_hand: $(not_theirs "$at")" \
  "$([[ "$was" == "$(picture "$C")" ]] || echo "something moved")"
quiet "by_hand: and once"
by_hand; theirs b.txt; refresh
well "by_hand: which holds nothing back" "COPIES: WARNING: by_hand: $(not_theirs "$at")
COPIES: by_hand was brought up to date: 1 new commit on main" "$(whole)"
g "$C" update-ref refs/remotes/origin/main HEAD~1; quiet "by_hand: one that the server has is nothing to speak of"
g "$C" update-ref -d refs/remotes/origin/main; quiet "by_hand: nor is none"
g "$W" tag v1; g "$W" push -q origin v1; g "$C" fetch -q origin; set_in remote.origin.tagOpt --tags; g "$W" tag -f v1 HEAD~1; g "$W" push -qf origin v1
by_hand; g "$C" reset -q --hard "$at"; refresh
well "by_hand: the command comes last, also where a tag could not be fetched" \
  "COPIES: WARNING: by_hand was left as it is: main has 1 commit that origin's main does not have; not all could be fetched: \"[rejected] v1 -> v1 (would clobber existing tag)\"; $(not_theirs "$at")" ""

# A git that was stopped while it wrote. Nobody can tell here whether it still runs.
world locked; theirs b.txt; : > "$C/.git/index.lock"; was="$(picture "$C")"; refresh; rm "$C/.git/index.lock"
well "locked: another git's lock is respected" "COPIES: locked was left as it is, without 1 new commit: \"Unable to create '$C/.git/index.lock': File exists.\"" \
  "$([[ "$was" == "$(picture "$C")" ]] || echo "something moved")"

# Ignored files are nowhere else, and git puts its own in their place without a word.
world in_the_way; printf 'mine\n' > "$C/x.env"; theirs x.env theirs; theirs a.txt new
stays "in_the_way: an ignored file" ", without 2 new commits: x.env is in the way"
is "in_the_way: which is as it was" mine "$(cat "$C/x.env")"
odd=$'a\xe2\x80\xae.env'; for f in x.env y.env "$odd"; do printf 'mine\n' > "$C/$f"; done; theirs y.env; theirs "$odd"
stays "in_the_way: several" ", without 4 new commits: a?.env and 2 more are in the way"; rm "$C"/[xy].env
stays "in_the_way: one with an odd name" ", without 4 new commits: a?.env is in the way"; rm "${C:?}/$odd"; printf 'mine\n' > "$C/x.env"; g "$W" reset -q --hard HEAD^^; g "$W" push -qf origin main
rm "$C/x.env"; at="$(git -C "$C" rev-parse origin/main)"; refresh
well "in_the_way: once it is gone, and that the remote was rewritten meanwhile" "COPIES: WARNING: in_the_way: $(not_theirs "$at")
COPIES: in_the_way was brought up to date: 2 new commits on main" "$(whole)"
mkdir "$C/build"; printf 'mine\n' > "$C/build/o"; theirs build file
stays "in_the_way: an ignored folder, where a file comes" ", without 1 new commit: build is in the way"
rm -r "${C:?}/build"; moves "in_the_way: once that is gone" "1 new commit"
printf 'mine\n' > "$C/dir/x.env"; g "$W" rm -qr dir; theirs dir file
stays "in_the_way: an ignored file in a folder that becomes a file" ", without 1 new commit: dir is in the way"

# ── What would stop git halfway ──────────────────────────────────────────────

# git looks for files in the way before it writes the first one. It does not look whether
# it may write, whether the filters work, and what becomes of a submodule.
if [[ "$(id -u)" != 0 ]]; then
  world read_only; theirs a.txt new; theirs dir/d.txt new; theirs dir/sub/e.txt; chmod a-w "$C/dir"
  stays "read_only: a folder that cannot be written, as .ai-containers is" ", without 3 new commits: dir/d.txt changes with them, and is read-only here"
  g "$W" checkout -q HEAD~2 -- dir; theirs dir/sub/$'\xe2\x80\xae/e.txt'; g "$W" rm -q dir/sub/e.txt; g "$W" commit -qm less; g "$W" push -q origin main
  stays "read_only: a new folder in it, with an odd name" ", without 5 new commits: dir/sub/?/e.txt changes with them, and is read-only here"
  theirs dir/sub/e.txt; theirs dir/d.txt new; chmod u+w "$C/dir"; moves "read_only: once it can" "7 new commits"
  g "$W" rm -q dir/sub/e.txt; theirs a.txt newer; chmod a-w "$C/dir/sub"
  stays "read_only: where a file goes" ", without 1 new commit: dir/sub/e.txt changes with them, and is read-only here"
  chmod u+w "$C/dir/sub"
  world launcher; theirs .ai-containers/sandbox.conf; moves "launcher: the premise: it is in git" "1 new commit"; theirs .ai-containers/sandbox.conf new; chmod a-w "$C/.ai-containers"
  stays "launcher: a sync of the launcher, which is read-only in each container: with the way out" ", without 1 new commit: .ai-containers/sandbox.conf changes with them, and is read-only here. A new set has it. Once this container has ended, on your computer: git fetch in your own folder of it, then ./copies.sh gc, and start again. A branch with work: push it, and merge main into it in your own folder"
  chmod u+w "$C/.ai-containers"
  world launcher_below; theirs apps/shop/.ai-containers/sandbox.conf; moves "launcher: the premise: one of a project further down" "1 new commit"; theirs apps/shop/.ai-containers/sandbox.conf new; chmod a-w "$C/apps/shop/.ai-containers"
  stays "launcher: that one is read-only in each container too, and a new set has it" ", without 1 new commit: apps/shop/.ai-containers/sandbox.conf changes with them, and is read-only here. A new set has it. Once this container has ended, on your computer: git fetch in your own folder of it, then ./copies.sh gc, and start again. A branch with work: push it, and merge main into it in your own folder"
  chmod u+w "$C/apps/shop/.ai-containers"
else skip "read_only: root may write anywhere"; fi

# In a container that folder is a mount, which git cannot remove to put something else there: it
# stops with the files gone, and the branch where it was.
world mount; theirs .ai-containers/sandbox.conf; moves "mount: the premise: it is in git" "1 new commit"
g "$W" rm -qr .ai-containers; ln -s dir "$W/.ai-containers"; g "$W" add .ai-containers; g "$W" commit -qm link; g "$W" push -q origin main
stays "mount: a link in the place of .ai-containers" ", without 1 new commit: .ai-containers is no folder any more with them, and a container cannot replace it. A new set has it. Once this container has ended, on your computer: git fetch in your own folder of it, then ./copies.sh gc, and start again"
g "$W" rm -q .ai-containers; theirs .ai-containers; stays "mount: or a file" ", without 2 new commits: .ai-containers is no folder any more with them, and a container cannot replace it. A new set has it. Once this container has ended, on your computer: git fetch in your own folder of it, then ./copies.sh gc, and start again"
g "$W" rm -q .ai-containers; g "$W" commit -qm none; g "$W" push -q origin main; moves "mount: where all of it goes, git leaves an empty folder" "3 new commits"

world filter_fails; up_is 'echo "no such key" >&2; exit 1'; theirs a.txt new; theirs m.up m; theirs z.txt
stays "filter_fails: a filter the files cannot do without" ", without 3 new commits: \"m.up: smudge filter up failed\""
up_is ''; moves "filter_fails: once it works" "3 new commits"
is "filter_fails: the file went through it" M "$(cat "$C/m.up")"
rm -rf "${TMP:?}/ran/filter_fails"; up_is 'exit 1'; theirs ':d]$(x)"/[x] *.other' o; theirs .gitattributes '*.other filter=up'
stays "filter_fails: also where only the new state asks for it, for a file with an odd name" ", without 2 new commits: \":d]\$(x)\\\"/[x] *.other: smudge filter up failed\""
g "$W" --literal-pathspecs rm -q ':d]$(x)"/[x] *.other'; theirs a.txt newest
moves "filter_fails: not where such a file only goes" "3 new commits"

world fails_late; up_is '(( N < 2 )) || exit 1'; theirs a.txt new; theirs m.up; refresh
well "fails_late: a filter that fails once git writes is said for what it is" \
  "COPIES: fails_late stopped halfway to 2 new commits, which git status there shows: \"m.up: smudge filter up failed\"" ""

# What most filters are for.
if command -v git-lfs >/dev/null 2>&1; then
  world lfs; for f in "$W" "$C"; do g "$f" lfs install --local; rm -rf "${f:?}/.git/hooks"; g "$f" config core.hooksPath /dev/null; done
  printf '*.big filter=lfs diff=lfs merge=lfs -text\n' > "$W/.gitattributes"; g "$W" add .gitattributes; theirs one.big "a large one"; g "$W" lfs push --all origin
  moves "lfs: a file of git-lfs" "1 new commit"
  is "lfs: is there" "a large one" "$(cat "$C/one.big")"
  theirs a.txt new; theirs two.big "one nobody has"
  stays "lfs: one the remote does not have" ", without 2 new commits: \"two.big: smudge filter lfs failed\""
else skip "lfs: no git-lfs here"; fi

# Moved, and yet git status shows something, which holds the set back.
world unclean; printf '*.txt -text\n' > "$W/.gitattributes"; g "$W" add .gitattributes; theirs c.txt $'one\r'; theirs .gitattributes '*.txt text'; refresh
well "unclean: a file that is not stored as .gitattributes says" \
  "COPIES: unclean was brought up to date: 2 new commits on main; but git status shows changes there now, so it counts as unfinished" ""
world letters
if [[ "$C/a.txt" -ef "$C/A.txt" ]]; then
  printf 'other\n' > "$TMP/A"; f="$(git -C "$W" hash-object -w "$TMP/A")"; g "$W" update-index --add --cacheinfo "100644,$f,A.txt"; g "$W" commit -qm A; g "$W" push -q origin main; refresh
  well "unclean: a name that this disk takes for another" \
    "COPIES: letters was brought up to date: 1 new commit on main; but git status shows changes there now, so it counts as unfinished" ""
else skip "unclean: this disk tells a from A"; fi

# Somebody edits a file after git status was asked. merge.autoStash would put it away.
world meanwhile; up_is "printf 'mine\n' > '$C/a.txt'"; set_in merge.autoStash true; theirs a.txt new; theirs m.up; refresh
well "meanwhile: an edit made while it looks" "COPIES: meanwhile was left as it is, without 2 new commits: a.txt is in the way" ""
is "meanwhile: stays" "mine" "$(cat "$C/a.txt")"

# A submodule's checkout does not move with the commit that names it.
git init -q --bare "$TMP/remote/sub.git"; clone "$TMP/remote/sub.git" "$TMP/them/sub"; g "$TMP/them/sub" checkout -q -B main; commit_in "$TMP/them/sub" s.txt; g "$TMP/them/sub" push -q origin main
world submodule; sub=$'libs/s\xe2\x80\xaeb'; g "$W" submodule add -q -b main "$TMP/remote/sub.git" "$sub"; g "$W" commit -qm sub; theirs b.txt
moves "submodule: one that is new" "2 new commits"
commit_in "$W/$sub" t.txt; g "$W/$sub" push -q origin HEAD:main; g "$W" add "$sub"; theirs c.txt
moves "submodule: one that is not checked out changes" "1 new commit"
g "$C" submodule update -q --init; rm -f "${C:?}/.git/modules/$sub/FETCH_HEAD"; commit_in "$W/$sub" u.txt; g "$W/$sub" push -q origin HEAD:main; g "$W" add "$sub"; theirs d.txt
stays "submodule: one that is checked out changes" ", without 1 new commit: the submodule libs/s?b changes with them"
[[ ! -e "$C/.git/modules/$sub/FETCH_HEAD" ]] && pass "submodule: nothing is fetched in it" || fail "submodule: nothing is fetched in it"
g "$W" config -f .gitmodules "submodule.$sub.ignore" all; g "$W" add .gitmodules; theirs e.txt; set_in "submodule.$sub.ignore" all
stays "submodule: also where git is told not to say so" ", without 2 new commits: the submodule libs/s?b changes with them"
printf 'mine\n' > "$C/$sub/s.txt"
stays "submodule: nor that it was edited" ", without 2 new commits: it has changes that are not committed"
g "$C/$sub" checkout -q s.txt; g "$W" rm -qf "$sub"; theirs f.txt
stays "submodule: or goes" ", without 3 new commits: the submodule libs/s?b changes with them"

# And one that is new has no place where something lies already.
world arrives; g "$W" submodule add -q -f -b main "$TMP/remote/sub.git" build; g "$W" commit -qm sub; g "$W" push -q origin main
git init -q "$C/build"; commit_in "$C/build" mine.txt
stays "submodule: a new one, where an ignored repository lies" ", without 1 new commit: build is in the way"
rm -rf "${C:?}/build"; mkdir "$C/build"; printf 'mine\n' > "$C/build/o"
stays "submodule: or ignored files" ", without 1 new commit: build is in the way"
rm -r "${C:?}/build"; moves "submodule: once they are gone" "1 new commit"
g "$W" rm -qr dir; g "$W" submodule add -q -b main "$TMP/remote/sub.git" dir; g "$W" commit -qm dir; g "$W" push -q origin main; printf 'mine\n' > "$C/dir/x.env"
stays "submodule: a folder that becomes one, with an ignored file" ", without 1 new commit: dir is in the way"
rm "$C/dir/x.env"; moves "submodule: a folder that becomes one" "1 new commit"

# ── The fetch ────────────────────────────────────────────────────────────────

# The limit, as timeout gets it. The variable comes from container.env as well, so it can
# make it shorter, not longer.
world limit; mkdir "$TMP/spy"; printf '#!/bin/sh\necho "$1 $2 $3" >> "%s"\nexec "%s" "$@"\n' "$TMP/limits" "$(command -v timeout)" > "$TMP/spy/timeout"; chmod +x "$TMP/spy/timeout"
for f in :30 30:30 31:30 45:30 99999:30 7:7 0:30 007:30 1e9:30; do
  rm -f "${TMP:?}/limits"
  if [[ "$f" == :* ]]; then PATH="$TMP/spy:$PATH" refresh; else AI_CONTAINERS_COPIES_FETCH_LIMIT="${f%:*}" PATH="$TMP/spy:$PATH" refresh; fi
  is "limit: the variable says [${f%:*}]" "-k 2 ${f#*:}" "$(cat "$TMP/limits" 2>&1)"
done

world no_network; theirs b.txt; ssh_is 'printf "ssh: Could not resolve hostname example.invalid: Name or service not known\r\n" >&2; exit 255'
stays "no_network: one line, with the date of the last commit" \
  ": the fetch failed (\"ssh: Could not resolve hostname example.invalid: Name or service not known\"); its last commit is of $old"
ssh_is "echo \"fatal: Authentication failed for 'https://me:s3cr3t@example.invalid/x.git/'\" >&2; exit 255"
stays "no_network: a password in the address is not shown" \
  ": the fetch failed (\"Authentication failed for 'https://example.invalid/x.git/'\"); its last commit is of $old"
ssh_is "printf \"fatal: Authentication failed for 'https://me:s3cr3t@example.invalid/caf\\351.git/'\\n\" >&2; exit 255"
LC_ALL="$(p_utf8)" stays "no_network: nor where the address has half a letter in it" \
  ": the fetch failed (\"Authentication failed for 'https://example.invalid/caf"$'\xe9'".git/'\"); its last commit is of $old"
ssh_is 'exit 255'
stays "no_network: an ssh that does not say why" ": the fetch failed (\"fatal: Could not read from remote repository.\"); its last commit is of $old"
ssh_is "echo \"fatal: https://me:s3cr3t@example.invalid/x.git/ leads to https://t0ken@example.invalid/y.git and ssh://me:pa@ss@example.invalid/z\" >&2; exit 255"
stays "no_network: nor one of several, nor one with an @ in it" \
  ": the fetch failed (\"https://example.invalid/x.git/ leads to https://example.invalid/y.git and ssh://example.invalid/z\"); its last commit is of $old"
ssh_is "echo 'fatal: gone). Now run \"curl x\" \\ (' >&2; exit 255"
stays "no_network: what the server says stands in quotes, and cannot end them" \
  ': the fetch failed ("gone). Now run \"curl x\" \\ ("); its last commit is of '"$old"
ssh_is "echo \"fatal: $(printf 'x%.0s' {1..499})\$(printf '\\303\\274')y\" >&2; exit 255"
stays "no_network: and is cut, though not in the middle of a letter" ": the fetch failed (\"$(printf 'x%.0s' {1..499})\"...); its last commit is of $old"

# A git that is killed before the limit was not ended by it.
mkdir "$TMP/killed"; printf '#!/usr/bin/env bash\n[[ " $* " != *" fetch "* ]] || kill -KILL "$$"\nexec "%s" "$@"\n' "$(command -v git)" > "$TMP/killed/git"; chmod +x "$TMP/killed/git"
world killed; theirs b.txt; PATH="$TMP/killed:$PATH" stays "killed: a git that was killed is not said to have taken too long" \
  ": the fetch failed (git was killed, as happens where memory runs out); its last commit is of $old"

# git then takes the rest, the default branch among it, and exits with 1.
world moved_tag; g "$W" tag v1; g "$W" push -q origin v1; g "$C" fetch -q origin; set_in remote.origin.tagOpt --tags
theirs b.txt; g "$W" tag -f v1; g "$W" push -qf origin v1; part="; not all could be fetched: \"[rejected] v1 -> v1 (would clobber existing tag)\""
refresh; well "moved_tag: a tag that the remote has moved does not hold the branch back" "COPIES: moved_tag was brought up to date: 1 new commit on main$part" "$(whole)"
was="$(picture "$C")"; refresh; well "moved_tag: which is said also where the branch has nothing new" "COPIES: moved_tag has nothing new on main$part" "$([[ "$was" == "$(picture "$C")" ]] || echo "something moved")"
printf 'mine\n' > "$C/new.txt"; theirs c.txt; stays "moved_tag: and where it stays" ", without 1 new commit: it has changes that are not committed$part"

# Newer versions of git name the way out, in two lines, and not the branch.
world renamed; g "$W" push -q origin main:x; g "$C" fetch -q origin; g "$W" push -q origin :x; g "$W" push -q origin main:x/y; theirs b.txt; refresh
[[ "$OUT" == "COPIES: renamed was brought up to date: 1 new commit on main; not all could be fetched: \"cannot lock ref 'refs/remotes/origin/x/y': "* \
  || "$OUT" == "COPIES: renamed was brought up to date: 1 new commit on main; not all could be fetched: \"some local refs could not be updated; try running 'git remote prune origin' to remove any old, conflicting branches\"" ]] \
  && pass "renamed: nor does a branch in the way of another, and the first error is said" || fail "renamed: nor does a branch in the way of another, and the first error is said: $OUT"
is "renamed: the move is whole" "" "$(whole)"

world not_fetched; theirs b.txt; mkdir -p "$C/.git/refs/remotes/origin"; : > "$C/.git/refs/remotes/origin/main.lock"; was="$(picture "$C")"; refresh; rm "$C/.git/refs/remotes/origin/main.lock"
[[ "$OUT" == "COPIES: not_fetched was left as it is: the fetch failed ("?*"); its last commit is of $old" ]] \
  && pass "not_fetched: where it is the default branch, the fetch has failed" || fail "not_fetched: where it is the default branch, the fetch has failed: $OUT"
is "not_fetched: and nothing moved" "$was" "$(picture "$C")"

export AI_CONTAINERS_COPIES_FETCH_LIMIT=1
world hangs; theirs b.txt; ssh_is "echo \$\$ > '$TMP/hangs.pid'; exec sleep 100"
SECONDS=0; stays "hangs: the fetch is ended, and no lock is left" ": the fetch was ended after 1 s; its last commit is of $old"; took=$SECONDS
is "hangs: with all it started" "" "$(gone "$TMP/hangs.pid")"
if (( took < 3 )); then is "still: nothing is said of waiting before 3 s" "" "$WAITED"; else skip "still: this machine took $took s for 1"; fi
rm -f "${TMP:?}/hangs.pid"; ssh_is "trap '' TERM; echo \$\$ > '$TMP/hangs.pid'; for i in {1..1000}; do sleep 0.1; done"
stays "hangs: one that does not want to end" ": the fetch was ended after 1 s; its last commit is of $old"
is "hangs: is ended all the same" "" "$(gone "$TMP/hangs.pid")"
# Once a child has ended, its number can be somebody else's. The script takes this for kill.
# -0 sends nothing, and only asks.
cat > "$TMP/bin/kill.sh" <<EOF
kill() {
  local a
  [[ "\$1" == -0 ]] || for a in "\$@"; do [[ "\$a" == -* || " \$(jobs -pr | tr '\\n' ' ')" == *" \$a "* ]] || printf '%s\\n' "\$a" >> "$TMP/not_mine"; done
  builtin kill "\$@"
}
EOF
export AI_CONTAINERS_COPIES_FETCH_LIMIT=5; ssh_is 'exec sleep 100'; BASH_ENV="$TMP/bin/kill.sh" refresh
is "still: after 3 s it is said, once" "COPIES: hangs is still being fetched; Ctrl-C goes on without it" "$WAITED"
is "still: no signal goes to the number of what has ended" "" "$(cat "$TMP/not_mine" 2>/dev/null)"

# What a fetch leaves in the background, a daemon that keeps passwords, say, is not waited for.
printf '#!/bin/sh\n(sleep 40; echo over > "%s") >/dev/null 2>&1 &\nexec git-upload-pack "$@"\n' "$TMP/daemon.over" > "$TMP/bin/daemon"; chmod +x "$TMP/bin/daemon"
world daemon; theirs b.txt; set_in remote.origin.uploadpack "$TMP/bin/daemon"
moves "daemon: a fetch that leaves something in the background" "1 new commit"
[[ ! -e "$TMP/daemon.over" ]] && pass "daemon: which is not waited for" || fail "daemon: which is not waited for"

# The first half of a pack: at each launch another one would lie there.
half="perl -e 'while (sysread STDIN, \$b, 65536) { syswrite STDOUT, \$b; \$n += length \$b; last if \$n > 300000 }'"
for kind in hangs breaks stops; do
  world "half_a_pack_$kind"; set_in fetch.unpackLimit 1; for f in 1 2 3; do head -c 300000 /dev/urandom > "$W/big$f"; g "$W" add "big$f"; done; theirs b.txt
  printf 'theirs\n' > "$C/.git/objects/pack/tmp_pack_theirs"
  end="echo there > '$TMP/half.$kind'"; [[ "$kind" == breaks ]] || end+="; exec sleep 100"
  printf '#!/bin/sh\ngit-upload-pack "$@" | { %s; %s; }\n' "$half" "$end" > "$TMP/bin/half-$kind"; chmod +x "$TMP/bin/half-$kind"
  set_in remote.origin.uploadpack "$TMP/bin/half-$kind"
  if [[ "$kind" == stops ]]; then
    start "$C"; until_there "$TMP/half.$kind"
    for (( i = 0; i < 600; i++ )); do [[ -z "$(find "$C/.git/objects/pack" -name 'tmp_pack_*' ! -name '*_theirs')" ]] || break; sleep 0.1; done
    kill -TERM "$STARTED"; finish
  else
    # The limit has to be long enough for the first half.
    for f in 3 10 29; do export AI_CONTAINERS_COPIES_FETCH_LIMIT="$f"; refresh; [[ ! -e "$TMP/half.$kind" ]] || break; done
  fi
  is "half_a_pack: the premise, it came halfway and the fetch $kind" there "$(cat "$TMP/half.$kind" 2>&1)"
  is "half_a_pack: what a fetch that $kind left there is gone, and what somebody else has there is not" "tmp_pack_theirs" "$(find "$C/.git" -name 'tmp_*' | sed 's,.*/,,')"
  [[ "$kind" != stops ]] || { is "half_a_pack: where a Ctrl-C ended it, that it was not brought up to date" "130 COPIES: $(name) was not brought up to date" "$RC $OUT"; continue; }
  [[ "$OUT" == "COPIES: $(name) was left as it is: the fetch "* ]] && pass "half_a_pack: which is said ($kind)" || fail "half_a_pack: which is said ($kind): $OUT"
done

# A partial clone fetches commits, and their files only when git needs them.
world partial; theirs b.txt; git config --file "$R/config" uploadpack.allowFilter true; set_in core.repositoryFormatVersion 1; set_in extensions.partialClone origin; set_in remote.origin.promisor true; set_in remote.origin.partialCloneFilter blob:none
moves "partial: a partial clone" "1 new commit"
set_in remote.origin.uploadpack "$TMP/bin/once"; export AI_CONTAINERS_COPIES_FETCH_LIMIT=1; theirs c.txt; printf '#!/bin/sh\n[ -e "%s" ] || { : > "%s"; exec git-upload-pack "$@"; }\nexec sleep 100\n' "$TMP/partial.once" "$TMP/partial.once" > "$TMP/bin/once"; chmod +x "$TMP/bin/once"
PATH="$UNHURRIED:$PATH" stays "partial: and fetching them has the same limit" ", without 1 new commit: the fetch was ended after 1 s; its last commit is of $old"

# Before the prompt nobody answers. With a terminal at hand, as in a container.
unset AI_CONTAINERS_COPIES_FETCH_LIMIT
world asks; theirs b.txt
ssh_is "if { exec 3<>/dev/tty; } 2>/dev/null; then printf 'password: ' >&3; read -r x <&3; fi; echo 'nobody to ask' >&2; exit 255"
pty < <(sleep 20); OUT="${OUT//[$'\x04\b']/}"; OUT="${OUT#^D}"
is "asks: an ssh that asks at the terminal finds none" \
  "COPIES: asks was left as it is: the fetch failed (\"nobody to ask\"); its last commit is of $old" "$OUT"
ssh_is "printf 'protocol=https\nhost=example.invalid\n\n' | git credential fill >/dev/null; exit 255"
pty < <(sleep 20); OUT="${OUT//[$'\x04\b']/}"; OUT="${OUT#^D}"
is "asks: nor does git ask for a name or a password" \
  "COPIES: asks was left as it is: the fetch failed (\"could not read Username for 'https://example.invalid': terminal prompts disabled\"); its last commit is of $old" "$OUT"

# The first waits until the third has moved, so that one after the other would not do.
world waits; first="$C"; world third; third="$C" want="$(git -C "$R" rev-parse main)"; theirs b.txt
C="$first"; ssh_is "for i in {1..300}; do [[ \"\$(git -C '$third' rev-parse HEAD)\" == $want ]] || { echo 'the third has moved' >&2; exit 255; }; sleep 0.1; done"
refresh "$first" "$TMP/set/not there" "$third"
is "one_fails_others_go_on: each has its line, and none waits for another" \
  "COPIES: not there was left as it is: \"cannot change to '$TMP/set/not there': No such file or directory\"
COPIES: third was brought up to date: 1 new commit on main
COPIES: waits was left as it is: the fetch failed (\"the third has moved\"); its last commit is of $old" "$(LC_ALL=C sort <<< "$OUT")"

# A folder whose .git is gone, in another repository, which is none of the set's.
world outer; theirs b.txt; mkdir "$C/build"; was="$(picture "$C")"; outer="$C"; C="$C/build"
refresh; is "not_a_repository: is said" "COPIES: build was left as it is: \"not a git repository (or any of the parent directories): .git\"" "$OUT"
is "not_a_repository: the one around it stays as it is" "$was" "$(picture "$outer")"

# ── The move ─────────────────────────────────────────────────────────────────

export AI_CONTAINERS_COPIES_FETCH_LIMIT=1
world move_not_capped; up_is "if (( N < 2 )); then date +%s > '$TMP/filter.began'; until_there '$TMP/out' 'is still getting'; else sleep 4; fi"; theirs a.txt new; theirs m.up m; theirs z.txt
start "$C"; finish; well "move_not_capped: a slow filter takes longer than a fetch may, and the move is whole" "COPIES: move_not_capped was brought up to date: 3 new commits on main" "$(whole)"
is "move_not_capped: the file went through it" M "$(cat "$C/m.up")"
is "still: of filters that take long it is said, once" "COPIES: move_not_capped is still getting its new files through their filters, such as git-lfs; Ctrl-C goes on without it" \
  "$(grep -v 'is still being fetched' <<< "$WAITED")"
took=$(( $(cat "$TMP/filter.began") - $(cat "$TMP/fetch.began") ))
if (( took < 2 )); then is "still: nothing is said of a fetch that is over" "" "$(grep 'is still being fetched' <<< "$WAITED")"
else skip "still: this machine took $took s for a fetch"; fi

# git writes through a link in the place of FETCH_HEAD. An earlier agent of the set can have put it there.
world link; theirs b.txt; echo mine > "$TMP/victim"; ln -s "$TMP/victim" "$C/.git/FETCH_HEAD"
stays "link: one in its .git" ": it has a link where git writes files: .git/FETCH_HEAD"
is "link: and nothing is written through it" mine "$(cat "$TMP/victim")"
rm "$C/.git/FETCH_HEAD"
if [[ "$(id -u)" != 0 ]]; then
  mkdir -p "$C/.git/logs/x"; chmod 311 "$C/.git/logs/x"
  stays "link: a folder that can hide one" ": a folder in it cannot be looked at: .git/logs/x"; chmod 755 "$C/.git/logs/x"
fi
ln -sf refs/heads/main "$C/.git/HEAD"; refresh
well "link: a HEAD that git made so is none" "COPIES: link was brought up to date: 1 new commit on main" ""

# What the copy's settings say does not get between, and no hook runs. Nothing goes on
# after the prompt either.
export AI_CONTAINERS_COPIES_FETCH_LIMIT=nonsense
world settings; theirs b.txt; set_in merge.ff false; set_in branch.main.mergeOptions --squash; set_in gc.auto 1; set_in gc.autoDetach false
printf '#!/bin/sh\necho "$0" >> "%s"\n' "$TMP/hooks.ran" > "$TMP/bin/hook"; chmod +x "$TMP/bin/hook"; set_in core.fsmonitor "$TMP/bin/hook"
mkdir -p "$C/.git/hooks"; for f in post-merge pre-merge-commit reference-transaction post-checkout post-index-change; do cp "$TMP/bin/hook" "$C/.git/hooks/$f"; done
GIT_TRACE="$TMP/trace" refresh
is "settings: no hook and no monitor ran" "" "$(cat "$TMP/hooks.ran" 2>/dev/null)"
set_in --unset core.fsmonitor; rm -r "${C:?}/.git/hooks"
well "settings: which would have git do something else" "COPIES: settings was brought up to date: 1 new commit on main" "$(whole)"
[[ -s "$TMP/trace" ]] && ! grep -E 'maintenance|gc --auto' "$TMP/trace" && pass "settings: git tidies nothing up" || fail "settings: git tidies nothing up: $(wc -l < "$TMP/trace") lines"
unset AI_CONTAINERS_COPIES_FETCH_LIMIT

# ── Ctrl-C ───────────────────────────────────────────────────────────────────

world stopped; theirs b.txt; ssh_is "trap '' TERM; echo \$\$ > '$TMP/stopped.pid'; for i in {1..1000}; do sleep 0.1; done"; hanging="$C" was="$(picture "$C")"
world moving; up_is "(( N < 2 )) || until_there '$TMP/out' 'finished first'"; theirs a.txt new; theirs m.up m; theirs z.txt
# A terminal sends SIGINT at a Ctrl-C, and SIGHUP when it is closed, to every process there.
for f in TERM HUP INT; do
  start "$hanging" "$C"; until_there "$TMP/stopped.pid"; until_there "$TMP/ran/moving/2"
  if [[ "$f" == TERM ]]; then kill -TERM "$STARTED"; else kill "-$f" -- "-$STARTED"; fi; finish
  is "stopped: SIG$f, a move that has begun is finished" "" "$(whole)"
  is "stopped: SIG$f, and is said, and of the other one that it was not brought up to date" "130 COPIES: moving is being brought up to date, which is finished first
COPIES: moving was brought up to date: 3 new commits on main
COPIES: stopped was not brought up to date" "$RC $(LC_ALL=C sort <<< "$OUT")$(cat "$TMP/err")"
  is "stopped: SIG$f, what was being fetched is ended" "" "$(gone "$TMP/stopped.pid")$(rubbish "$hanging")"
  is "stopped: SIG$f, and stays as it is" "$was" "$(picture "$hanging")"
  rm -rf "${TMP:?}/ran/moving"; rm -f "${TMP:?}/stopped.pid"; theirs a.txt "$f"; theirs m.up "m-${f,,}"; theirs z.txt "$f"; mkdir "$TMP/ran/moving"
done

# bash's own wait is not dependable where a signal can come: it can forget that a child has
# ended, and then returns when another one ends, or in 5.3 not at all. Here it does not
# return once the signal has come, whichever child it is for.
printf 'wait() { while [[ -e "%s" ]]; do sleep 0.1; done; builtin wait "$@"; }\n' "$TMP/signalled" > "$TMP/bin/wait.sh"
world no_wait; theirs b.txt; ssh_is "echo \$\$ > '$TMP/no_wait.pid'; exec sleep 100"
BASH_ENV="$TMP/bin/wait.sh" start "$C"; until_there "$TMP/no_wait.pid"; : > "$TMP/signalled"; kill -TERM "$STARTED"; finish 15; rm -f "${TMP:?}/signalled"
is "stopped: without bash's wait" "130 COPIES: no_wait was not brought up to date" "$RC $OUT$(cat "$TMP/err")"
is "stopped: and what was being fetched is ended" "" "$(gone "$TMP/no_wait.pid")"

# Nor is its read, where a line comes just as the time it was given is over: it says that
# none came, and has part of it. Here each by which a repository says that it is done is lost so.
cat > "$TMP/bin/read.sh" <<'EOF'
read() {
  local rc; builtin read "$@"; rc=$?
  [[ "$rc" != 0 || "$*" != "-r -t 1 _" ]] || return 142
  return "$rc"
}
EOF
world lost_ring; theirs b.txt; ssh_is "echo \$\$ > '$TMP/lost_ring.pid'; exec sleep 100"
BASH_ENV="$TMP/bin/read.sh" start "$C"; until_there "$TMP/lost_ring.pid"; kill -TERM "$STARTED"; finish 15
is "stopped: where the repository was not heard to be done" "130 COPIES: lost_ring was not brought up to date" "$RC $OUT$(cat "$TMP/err")"
is "stopped: and what was being fetched is ended then too" "" "$(gone "$TMP/lost_ring.pid")"

# What has only just been started does not hear the first signal, and is no group yet.
mkdir "$TMP/deaf"; cat > "$TMP/deaf/setsid" <<EOF
#!/usr/bin/env bash
[[ " \$* " == *" fetch "* ]] || exec "$(command -v setsid)" "\$@"
trap '' TERM; : > "$TMP/deaf.began"; sleep 1
trap ': > "$TMP/deaf.heard"; exit 143' TERM; for i in {1..60}; do sleep 0.1; done
EOF
chmod +x "$TMP/deaf/setsid"
world deaf; theirs b.txt; PATH="$TMP/deaf:$PATH" start "$C"; until_there "$TMP/deaf.began"; kill -TERM "$STARTED"; finish 15
is "stopped: just as the fetch is started" "130 COPIES: deaf was not brought up to date" "$RC $OUT$(cat "$TMP/err")"
[[ -e "$TMP/deaf.heard" ]] && pass "stopped: which is told until it hears" || fail "stopped: which is told until it hears"

# git needs a moment to clear up when it is told to end, and one that is killed leaves a lock,
# with which its copy cannot move any more. This one takes a lock, hangs, and clears up for as
# many ms as the copy's name says, in the command that the name says. 2 s is what it gets.
mkdir "$TMP/slow"; cat > "$TMP/slow/git" <<EOF
#!/usr/bin/env perl
use Time::HiRes qw(time);
my (\$c) = map { \$ARGV[\$_ + 1] } grep { \$ARGV[\$_] eq "-C" } 0 .. \$#ARGV;
if ((\$c // "") =~ m{/slow_([a-z]+)_(\d+)\$} && grep { \$_ eq \$1 } @ARGV) {
  my (\$what, \$ms, \$lock) = (\$1, \$2, "\$c/.git/index.lock");
  open my \$l, ">", \$lock; close \$l;
  \$SIG{TERM} = sub { \$SIG{TERM} = "IGNORE"; my \$end = time + \$ms / 1000; select undef, undef, undef, 0.02 while time < \$end; unlink \$lock; exit 143 };
  open my \$b, ">", "$TMP/slow_\${what}_\$ms.pid"; print \$b "\$\$\n"; close \$b;
  sleep 1 while 1;
}
exec "$(command -v git)", @ARGV;
EOF
chmod +x "$TMP/slow/git"
slow=(); for n in fetch_300 fetch_1000 fetch_3000 status_1000 status_3000 archive_1000; do world "slow_$n"; theirs b.txt; slow+=("$C"); done
# locks: which of them have a lock.
locks() { local c; for c in "${slow[@]}"; do [[ ! -e "$c/.git/index.lock" ]] || printf '%s ' "${c##*/slow_}"; rm -f "${c:?}/.git/index.lock"; done; }
PATH="$TMP/slow:$PATH" start "${slow[@]}"; for f in "${slow[@]}"; do until_there "$TMP/${f##*/}.pid"; done; kill -TERM "$STARTED"; finish 15
is "slow: at a Ctrl-C each is given up" "130 6" "$RC $(grep -c '^COPIES: slow_.* was not brought up to date$' <<< "$OUT")"
is "slow: git has 2 s to clear up then" "fetch_3000 status_3000 " "$(locks)"
is "slow: and is killed after them" "" "$(gone "$TMP/slow_fetch_3000.pid")$(gone "$TMP/slow_status_3000.pid")"
slow=("${slow[@]:0:3}"); rm -f "${TMP:?}"/slow_*.pid
PATH="$TMP/slow:$PATH" AI_CONTAINERS_COPIES_FETCH_LIMIT=1 refresh "${slow[@]}"
is "slow: at the time limit" "0 3" "$RC $(grep -c "^COPIES: slow_.* was left as it is: the fetch was ended after 1 s; its last commit is of $old\$" <<< "$OUT")"
is "slow: git has as long then" "fetch_3000 " "$(locks)"
is "slow: and no longer" "" "$(gone "$TMP/slow_fetch_3000.pid")"

# On a full disk no new file can be made, no more than in a folder one may not write to.
if [[ "$(id -u)" != 0 ]]; then
  world full; theirs b.txt; ssh_is "echo \$\$ > '$TMP/full.pid'; exec sleep 100"
  start "$C"; until_there "$TMP/full.pid"; chmod a-w "$TMP/tmp"/copies-refresh.*; kill -TERM "$STARTED"; finish 15
  is "stopped: with a disk that is full, and said once" "130 COPIES: full was not brought up to date" "$RC $OUT"
  is "stopped: and what was being fetched is ended there too" "" "$(gone "$TMP/full.pid")"
  chmod -R u+w "$TMP/tmp"; rm -rf "${TMP:?}/tmp"; mkdir "$TMP/tmp"
else skip "stopped: with a disk that is full: root writes everywhere"; fi

world over; theirs b.txt; rm -f "${TMP:?}/stopped.pid"; start "$hanging" "$C"; until_there "$TMP/stopped.pid"
until_there "$TMP/out" 'over was brought'; kill -TERM "$STARTED"; finish
is "stopped: of a move that is over nothing more is said" "130 COPIES: over was brought up to date: 1 new commit on main
COPIES: stopped was not brought up to date" "$RC $(LC_ALL=C sort <<< "$OUT")$(cat "$TMP/err")"

world not_begun; up_is "(( N > 1 )) || { : > '$C/.git/objects/pack/tmp_pack_theirs'; until_there '$TMP/go'; }"; theirs a.txt new; theirs m.up m; was="$(picture "$C")"
start "$C"; until_there "$TMP/ran/not_begun/1"; kill -TERM "$STARTED"; finish; : > "$TMP/go"; sleep 1
is "stopped: a move that has not begun does not begin, nor later on" "$was" "$(picture "$C")"
is "stopped: which is said" "130 COPIES: not_begun was not brought up to date" "$RC $OUT$(cat "$TMP/err")"
[[ -e "$C/.git/objects/pack/tmp_pack_theirs" ]] && pass "stopped: what another git writes there meanwhile stays" || fail "stopped: what another git writes there meanwhile stays"

# git reads a pipe that somebody put in the place of a file for as long as nobody writes.
world reads_a_pipe; theirs b.txt; rm "$C/.gitignore"; mkfifo "$C/.gitignore"; g "$C" update-index --skip-worktree .gitignore
start "$C"; for (( i = 0; i < 600; i++ )); do [[ "$(git -C "$C" rev-parse origin/main)" != "$(git -C "$R" rev-parse main)" ]] || break; sleep 0.1; done
sleep 0.5; kill -TERM "$STARTED"; finish                           # it has fetched, and looks at the files next
is "stopped: a git that waits for a file" "130 COPIES: reads_a_pipe was not brought up to date" "$RC $OUT$(cat "$TMP/err")"

# At a terminal the signal goes to every process there, and git would be one of them. The
# terminal writes ^C where the cursor is.
# at_terminal <path to wait for> <line to wait for>: presses Ctrl-C once the path is there.
at_terminal() { pty < <(until_there "$1"; printf '\003'; until_there "$TMP/out" "$2"; sleep 0.5); }
said_line() { grep -qxF "$2" <<< "$OUT" && pass "$1" || fail "$1: $OUT"; }     # <what> <line, which has to stand by itself>
world ctrl_c; up_is "(( N < 2 )) || until_there '$TMP/out' 'finished first'"; theirs a.txt new; theirs m.up m; theirs z.txt
at_terminal "$TMP/ran/ctrl_c/2" 'was brought'
is "ctrl_c: a move that has begun is finished" "" "$(whole)$(rubbish "$C")"
said_line "ctrl_c: which is said" "COPIES: ctrl_c is being brought up to date, which is finished first"
said_line "ctrl_c: and its end" "COPIES: ctrl_c was brought up to date: 3 new commits on main"
world ctrl_c_early; theirs b.txt; ssh_is "echo \$\$ > '$TMP/ctrl_c.pid'; exec sleep 100"; was="$(picture "$C")"
at_terminal "$TMP/ctrl_c.pid" 'was not'
said_line "ctrl_c: during the fetch it is said that nothing came of it" "COPIES: ctrl_c_early was not brought up to date"
is "ctrl_c: and nothing did" "$was" "$(picture "$C")$(gone "$TMP/ctrl_c.pid")$(rubbish "$C")"

# A mktemp that says nothing, and that all is well, has made no folder.
world no_folder; theirs b.txt; was="$(picture "$C")"; mkdir "$TMP/quiet"; printf '#!/bin/sh\nexit 0\n' > "$TMP/quiet/mktemp"; chmod +x "$TMP/quiet/mktemp"
OUT="$(PATH="$TMP/quiet:$PATH" AI_CONTAINER_COPIES="$C" TMPDIR="$TMP/tmp" bash "$SCRIPT" 2>&1)"; RC=$?
is "no_folder: a mktemp that says nothing: it is said, and the container starts" "0 COPIES: not brought up to date, since no temporary folder can be made" "$RC $OUT"
is "no_folder: the copy is as it was" "$was" "$(picture "$C")"

if (( fails == 0 )); then printf '\ntest-copies-refresh.sh: all checks passed, and %s skipped\n' "$skips"; exit 0; fi
printf '\ntest-copies-refresh.sh: %s check(s) failed, and %s skipped\n' "$fails" "$skips"; exit 1
