#!/usr/bin/env bash
# tests/test-git-config-isolation.sh — tests/lib-git-config.sh's git_config_isolate
# leaves a test's git reading only the configuration it makes (bugs review TST-69).
#
# Every scope git reads is made hostile here: a global file, a system file, the
# command scope through GIT_CONFIG_PARAMETERS and GIT_CONFIG_COUNT, the XDG
# ignore and attributes files, an exported GIT_DIR naming a repository whose
# own config sets more, and GIT_TEMPLATE_DIR, GIT_DEFAULT_HASH and
# GIT_DEFAULT_REF_FORMAT. Between them they turn on commit and tag signing,
# point gpg and the editor at a recorder that fails, and add hooks that record
# and fail; a recording gpg is first on PATH, so no real one is ever reached.
# Controls show the global and system configuration reaches a recorder, and the
# XDG ignore and attributes files are read, before the call. After
# git_config_isolate: a commit, an annotated tag and a lightweight tag work and
# record nothing, git init makes a plain SHA-1 repository, and safe.directory
# is exactly what the system, global and command scopes held, in their order, a
# repository's and a worktree's own left out (a git wrapper reports those),
# also when it is called again, nested. Then the ways it must refuse: a
# relative path, a file it cannot write, a write git refuses, a capture git
# fails at (a malformed global file), a git that ignores GIT_CONFIG_GLOBAL
# (older than 2.32) and one that reads a setting from its command line, the
# last two and the refused write played by wrappers. Last, CI's floor step,
# taken from the workflow and run against stub suites.
set -uo pipefail
TESTS_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
LIB="$TESTS_DIR/lib-git-config.sh"
fails=0
pass() { printf 'PASS: %s\n' "$1"; }
fail() { printf 'FAIL: %s\n' "$1"; fails=$((fails + 1)); }
check() {  # <what> <expected> <got>
  if [[ "$2" == "$3" ]]; then pass "$1"; else fail "$1 -- expected [$2], got [$3]"; fi
}

TMP="$(mktemp -d)" || { printf 'SCAFFOLD-FAILED: mktemp -d\n'; exit 1; }
TMP="$(cd "$TMP" && pwd -P)" || { printf 'SCAFFOLD-FAILED: cannot enter the temporary directory\n'; exit 1; }
TMP_OWNER="$BASHPID"
trap '[[ "$BASHPID" == "$TMP_OWNER" ]] && rm -rf "$TMP"' EXIT
[[ -f "$LIB" ]] || { printf 'SCAFFOLD-FAILED: %s not found\n' "$LIB"; exit 1; }
# This file's own git, before any runs: nothing points it at another
# repository or shapes what git init makes (a suite run from a hook exports
# GIT_DIR, and the scaffold below would write into that repository). Unset here,
# not through git_config_isolate, which is what is under test.
unset GIT_DIR GIT_WORK_TREE GIT_IMPLICIT_WORK_TREE GIT_INDEX_FILE GIT_OBJECT_DIRECTORY \
  GIT_ALTERNATE_OBJECT_DIRECTORIES GIT_COMMON_DIR GIT_GRAFT_FILE GIT_SHALLOW_FILE \
  GIT_NO_REPLACE_OBJECTS GIT_REPLACE_REF_BASE GIT_PREFIX GIT_CONFIG GIT_CONFIG_PARAMETERS \
  GIT_CONFIG_COUNT GIT_TEMPLATE_DIR GIT_DEFAULT_HASH GIT_DEFAULT_REF_FORMAT

# ── the hostile scopes ─────────────────────────────────────────────────────────
CALLS="$TMP/calls"; : > "$CALLS"
cat > "$TMP/record" <<RECORD_EOF
#!/bin/sh
printf '%s\n' "\$*" >> "$CALLS"
exit 1
RECORD_EOF
mkdir -p "$TMP/hooks" "$TMP/home/.config/git" "$TMP/template/hooks" "$TMP/fakebin"
printf '#!/bin/sh\nprintf "hook\\n" >> "%s"\nexit 1\n' "$CALLS" > "$TMP/hooks/pre-commit"
printf '#!/bin/sh\nprintf "template hook\\n" >> "%s"\nexit 1\n' "$CALLS" > "$TMP/template/hooks/pre-commit"
# A gpg first on PATH that records too: git must never reach yours, whatever a
# regression lets through (one did start gpg 2.4's keyboxd under $TMP/home).
cp "$TMP/record" "$TMP/fakebin/gpg"
chmod +x "$TMP/record" "$TMP/hooks/pre-commit" "$TMP/template/hooks/pre-commit" "$TMP/fakebin/gpg"
cat > "$TMP/global.cfg" <<GLOBAL_EOF
[commit]
	gpgsign = true
[tag]
	gpgSign = true
[gpg]
	program = $TMP/record
[core]
	editor = $TMP/record
	hooksPath = $TMP/hooks
[safe]
	directory = /g one
	directory = *
GLOBAL_EOF
printf '[commit]\n\tgpgsign = true\n[gpg]\n\tprogram = %s\n[core]\n\teditor = %s\n[safe]\n\tdirectory = /sys\n' \
  "$TMP/record" "$TMP/record" > "$TMP/system.cfg"
git config --file "$TMP/system.cfg" --add safe.directory $'/nl\nx' \
  || { printf 'SCAFFOLD-FAILED: git config --file\n'; exit 1; }
printf 'ignored-by-xdg\n' > "$TMP/home/.config/git/ignore"
printf '* hostile-attr\n' > "$TMP/home/.config/git/attributes"
git init -q "$TMP/outer" && git -C "$TMP/outer" config safe.directory /local \
  && git -C "$TMP/outer" config commit.gpgsign true \
  || { printf 'SCAFFOLD-FAILED: the outer repository\n'; exit 1; }

# Runs "$@" after git_config_isolate <file>, in a subshell with every hostile
# scope in place; prints ISOLATE-RC=<n> first.
hostile() {  # <file> <command...>
  local cfg="$1"; shift
  ( cd "$TMP" || exit 99
    export HOME="$TMP/home" XDG_CONFIG_HOME="$TMP/home/.config"
    export GIT_CONFIG_GLOBAL="$TMP/global.cfg" GIT_CONFIG_SYSTEM="$TMP/system.cfg"
    export GIT_CONFIG_PARAMETERS="'commit.gpgsign'='true' 'safe.directory'='/par' 'gpg.program'='$TMP/record' 'core.editor'='$TMP/record'"
    export GIT_CONFIG_COUNT=4 GIT_CONFIG_KEY_0=safe.directory GIT_CONFIG_VALUE_0=/cnt \
           GIT_CONFIG_KEY_1=tag.gpgSign GIT_CONFIG_VALUE_1=true \
           GIT_CONFIG_KEY_2=gpg.program GIT_CONFIG_VALUE_2="$TMP/record" \
           GIT_CONFIG_KEY_3=core.editor GIT_CONFIG_VALUE_3="$TMP/record"
    export GIT_DIR="$TMP/outer/.git"
    export GIT_TEMPLATE_DIR="$TMP/template" GIT_DEFAULT_HASH=sha256 GIT_DEFAULT_REF_FORMAT=reftable
    export PATH="$TMP/fakebin:$PATH" GNUPGHOME="$TMP/no-gnupg" VISUAL="$TMP/record" EDITOR="$TMP/record"
    unset GIT_CONFIG_NOSYSTEM GIT_ATTR_NOSYSTEM GIT_EDITOR
    # shellcheck source=lib-git-config.sh
    source "$LIB"
    git_config_isolate "$cfg"; printf 'ISOLATE-RC=%s\n' "$?"
    "$@" )
}

# The scopes are hostile before the call: a commit records a call and fails,
# and the XDG ignore and attributes files are read.
: > "$CALLS"
out="$( cd "$TMP" && HOME="$TMP/home" XDG_CONFIG_HOME="$TMP/home/.config" GIT_CONFIG_GLOBAL="$TMP/global.cfg" \
  GIT_CONFIG_SYSTEM="$TMP/system.cfg" PATH="$TMP/fakebin:$PATH" GNUPGHOME="$TMP/no-gnupg" \
  bash -c 'git init -q pre && git -C pre -c user.name=t -c user.email=t@t commit -q --allow-empty -m x' 2>&1 )"; rc=$?
[[ "$rc" -ne 0 && -s "$CALLS" ]] \
  && pass "control: before git_config_isolate a commit reaches the recording hook or gpg and fails" \
  || fail "control: before git_config_isolate a commit reaches the recording hook or gpg and fails -- rc=$rc calls=$(wc -l < "$CALLS") $out"
out="$( cd "$TMP/pre" && HOME="$TMP/home" XDG_CONFIG_HOME="$TMP/home/.config" GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 \
  bash -c 'git check-ignore -q ignored-by-xdg; printf "IGN=%s\n" "$?"; git check-attr hostile-attr -- f' 2>&1 )"
check "control: before git_config_isolate the XDG ignore and attributes files are read" \
  "IGN=0"$'\n'"f: hostile-attr: set" "$out"

# ── after git_config_isolate ───────────────────────────────────────────────────
: > "$CALLS"
work() {
  git init -q "$TMP/r" || return 1
  printf 'x\n' > "$TMP/r/ignored-by-xdg"
  git -C "$TMP/r" -c user.name=t -c user.email=t@t commit -q --allow-empty -m one && echo COMMIT-OK
  git -C "$TMP/r" -c user.name=t -c user.email=t@t tag -a v1 -m v1 && echo ANNOTATED-OK
  git -C "$TMP/r" -c user.name=t -c user.email=t@t tag lw && printf 'LIGHT-%s\n' "$(git -C "$TMP/r" cat-file -t refs/tags/lw)"
  git -C "$TMP/r" check-ignore -q ignored-by-xdg; printf 'IGNORED-RC=%s\n' "$?"
  printf 'ATTR=%s\n' "$(git -C "$TMP/r" check-attr hostile-attr -- f)"
  printf 'HASH=%s\n' "$(git -C "$TMP/r" rev-parse --show-object-format)"
  printf 'SAFE=%s\n' "$(cd / && git config -z --get-all safe.directory | tr '\0' '|')"
  printf 'GPGSIGN=[%s]\n' "$(cd / && git config --get commit.gpgsign)"
  printf 'ENV=%s|%s|%s|%s|%s|%s|%s\n' "${GIT_DIR-unset}" "${GIT_CONFIG_PARAMETERS-unset}" "${GIT_CONFIG_COUNT-unset}" \
    "${GIT_CONFIG_GLOBAL-unset}" "${GIT_CONFIG_NOSYSTEM-unset}" "${GIT_ATTR_NOSYSTEM-unset}" "${GIT_CONFIG-unset}"
  printf 'INIT-ENV=%s|%s|%s\n' "${GIT_TEMPLATE_DIR-unset}" "${GIT_DEFAULT_HASH-unset}" "${GIT_DEFAULT_REF_FORMAT-unset}"
}
out="$(GIT_CONFIG="$TMP/global.cfg" hostile "$TMP/iso.cfg" work 2>&1)"
check "git_config_isolate returns 0" "ISOLATE-RC=0" "$(grep -m1 '^ISOLATE-RC=' <<<"$out")"
has() { grep -qxF -- "$1" <<<"$out"; }
has COMMIT-OK && pass "a commit works with every scope set to sign it" || fail "a commit works with every scope set to sign it -- $out"
has ANNOTATED-OK && pass "an annotated tag works" || fail "an annotated tag works -- $out"
check "a lightweight tag stays lightweight (tag.gpgSign would make it annotated, and open the editor)" \
  "LIGHT-commit" "$(grep -m1 '^LIGHT-' <<<"$out")"
# BSD wc pads its count with spaces (TST-79).
check "neither gpg, the editor nor a hook from your configuration or template ran" "0" "$(wc -l < "$CALLS" | tr -d ' ')"
check "the XDG ignore file is not read" "IGNORED-RC=1" "$(grep -m1 '^IGNORED-RC=' <<<"$out")"
check "the XDG attributes file is not read" "ATTR=f: hostile-attr: unspecified" "$(grep -m1 '^ATTR=' <<<"$out")"
check "git init makes a SHA-1 repository whatever GIT_DEFAULT_HASH said" "HASH=sha1" "$(grep -m1 '^HASH=' <<<"$out")"
check "GIT_TEMPLATE_DIR, GIT_DEFAULT_HASH and GIT_DEFAULT_REF_FORMAT are unset" \
  "INIT-ENV=unset|unset|unset" "$(grep -m1 '^INIT-ENV=' <<<"$out")"
check "safe.directory is the system, global and command scopes' own, in order, a newline kept and the repository's left out" \
  "SAFE=/sys|/nl"$'\n'"x|/g one|*|/cnt|/par|" "$(sed -n '/^SAFE=/,/|$/p' <<<"$out")"
check "commit.gpgsign is set in no scope git reads" "GPGSIGN=[]" "$(grep -m1 '^GPGSIGN=' <<<"$out")"
check "GIT_DIR, GIT_CONFIG and the command scope are unset; the test's file is the global config, and no system config or attributes are read" \
  "ENV=unset|unset|unset|$TMP/iso.cfg|1|1|unset" "$(grep -m1 '^ENV=' <<<"$out")"

# Nested: a test that isolates runs another that isolates again (the falsify
# tier runs the suite inside a test). The second keeps what the first carried.
out2="$(hostile "$TMP/iso1.cfg" bash -c 'source "$1"; git_config_isolate "$2"; printf "RC2=%s\n" "$?"; cd / && git config -z --get-all safe.directory | tr "\0" "|"' _ "$LIB" "$TMP/iso2.cfg" 2>&1)"
check "a second git_config_isolate, nested, carries the same safe.directory" \
  "RC2=0"$'\n'"/sys|/nl"$'\n'"x|/g one|*|/cnt|/par|" "$(sed -n '/^RC2=/,$p' <<<"$out2")"

# Only the scopes git honours safe.directory in are carried: a git that also
# reports a repository's own and a worktree's (git_config_isolate reads from /
# with GIT_DIR unset, so a real one never does) has them left out.
mkdir -p "$TMP/scopegit"
printf '#!/bin/sh\ncase "$*" in *"--show-scope --get-all safe.directory"*) printf "local\\000/local-rec\\000worktree\\000/wt-rec\\000" ;; esac\nexec "%s" "$@"\n' \
  "$(command -v git)" > "$TMP/scopegit/git"
chmod +x "$TMP/scopegit/git"
out="$(PATH="$TMP/scopegit:$PATH" hostile "$TMP/iso6.cfg" bash -c 'cd / && git config -z --get-all safe.directory | tr "\0" "|"' 2>&1)"
check "a repository's and a worktree's safe.directory are not carried" \
  "ISOLATE-RC=0"$'\n'"/sys|/nl"$'\n'"x|/g one|*|/cnt|/par|" "$(sed -n '/^ISOLATE-RC=/,$p' <<<"$out")"

# ── what it refuses ────────────────────────────────────────────────────────────
out="$(hostile relative.cfg true 2>&1)"
check "a relative path is refused" "ISOLATE-RC=1" "$(grep -m1 '^ISOLATE-RC=' <<<"$out")"
grep -q 'not an absolute path' <<<"$out" && pass "... saying why" || fail "... saying why -- $out"

mkdir -p "$TMP/ro"; chmod 555 "$TMP/ro"
if [[ -w "$TMP/ro" ]]; then
  printf 'SKIP: a directory made read-only stays writable here (root), so the unwritable-file case cannot run\n'
else
  out="$(hostile "$TMP/ro/iso.cfg" true 2>&1)"
  check "a file that cannot be written is refused" "ISOLATE-RC=1" "$(grep -m1 '^ISOLATE-RC=' <<<"$out")"
fi
chmod 755 "$TMP/ro"

# A file of the test's that it cannot write (it is read-only, its directory not).
if [[ "$(id -u)" != 0 ]]; then
  : > "$TMP/readonly.cfg"; chmod 444 "$TMP/readonly.cfg"
  out="$(hostile "$TMP/readonly.cfg" true 2>&1)"
  check "a read-only file is refused" "ISOLATE-RC=1" "$(grep -m1 '^ISOLATE-RC=' <<<"$out")"
  grep -q 'cannot write' <<<"$out" && pass "... saying why" || fail "... saying why -- $out"
else
  printf 'SKIP: root writes a read-only file, so the read-only case cannot run\n'
fi

# A write into the file that git refuses: each one stops it. A git that fails
# only the write named in GIT_FAIL_ON stands in for a full disk.
mkdir -p "$TMP/failgit"
printf '#!/bin/sh\ncase "$*" in *"$GIT_FAIL_ON"*) exit 1 ;; esac\nexec "%s" "$@"\n' "$(command -v git)" > "$TMP/failgit/git"
chmod +x "$TMP/failgit/git"
for w in '--add safe.directory' 'core.excludesFile' 'core.attributesFile'; do
  out="$(PATH="$TMP/failgit:$PATH" GIT_FAIL_ON="$w" hostile "$TMP/failw.cfg" true 2>&1)"
  check "a refused write of $w is refused" "ISOLATE-RC=1" "$(grep -m1 '^ISOLATE-RC=' <<<"$out")"
done

# A global config git cannot parse: the capture exits 128, which is not "none".
printf '[unclosed\n' > "$TMP/malformed.cfg"
# shellcheck source=lib-git-config.sh
out="$( ( cd "$TMP" && export GIT_CONFIG_GLOBAL="$TMP/malformed.cfg"; source "$LIB"
          git_config_isolate "$TMP/iso3.cfg"; printf 'ISOLATE-RC=%s\n' "$?" ) 2>&1 )"
check "a capture git fails at is refused, not read as no safe.directory" "ISOLATE-RC=1" "$(grep -m1 '^ISOLATE-RC=' <<<"$out")"
grep -q 'reading safe.directory failed' <<<"$out" && pass "... saying why" || fail "... saying why -- $out"

# A git that ignores GIT_CONFIG_GLOBAL, as one before 2.32 does: it reads
# ~/.gitconfig instead, and git_config_isolate must notice.
mkdir -p "$TMP/oldgit" "$TMP/oldhome"
real_git="$(command -v git)"
printf '#!/bin/sh\nexec env -u GIT_CONFIG_GLOBAL "%s" "$@"\n' "$real_git" > "$TMP/oldgit/git"
chmod +x "$TMP/oldgit/git"
printf '[user]\n\tname = old\n' > "$TMP/oldhome/.gitconfig"
# shellcheck source=lib-git-config.sh
out="$( ( cd "$TMP" && export HOME="$TMP/oldhome" PATH="$TMP/oldgit:$PATH"; unset GIT_CONFIG_GLOBAL; source "$LIB"
          git_config_isolate "$TMP/iso4.cfg"; printf 'ISOLATE-RC=%s\n' "$?" ) 2>&1 )"
check "a git that ignores GIT_CONFIG_GLOBAL and reads ~/.gitconfig is refused" "ISOLATE-RC=1" "$(grep -m1 '^ISOLATE-RC=' <<<"$out")"
grep -q 'still reads file:' <<<"$out" && pass "... naming what it still reads" || fail "... naming what it still reads -- $out"
grep -q 'a git before 2.32 ignores GIT_CONFIG_GLOBAL' <<<"$out" \
  && pass "... and that a git before 2.32 ignores GIT_CONFIG_GLOBAL" || fail "... and that a git before 2.32 ignores GIT_CONFIG_GLOBAL -- $out"
: > "$TMP/oldhome/.gitconfig"
# shellcheck source=lib-git-config.sh
out="$( ( cd "$TMP" && export HOME="$TMP/oldhome" PATH="$TMP/oldgit:$PATH"; unset GIT_CONFIG_GLOBAL; source "$LIB"
          git_config_isolate "$TMP/iso5.cfg"; printf 'ISOLATE-RC=%s\n' "$?" ) 2>&1 )"
check "... and so is one with no ~/.gitconfig, which reads nothing of the test's file" "ISOLATE-RC=1" "$(grep -m1 '^ISOLATE-RC=' <<<"$out")"

# What git reads that is not a file (a -c on its command line) is refused too,
# without blaming the git version.
mkdir -p "$TMP/cmdgit"
printf '#!/bin/sh\nexec "%s" -c hostile.key=1 "$@"\n' "$(command -v git)" > "$TMP/cmdgit/git"
chmod +x "$TMP/cmdgit/git"
# shellcheck source=lib-git-config.sh
out="$( ( cd "$TMP" && export PATH="$TMP/cmdgit:$PATH"; source "$LIB"
          git_config_isolate "$TMP/iso7.cfg"; printf 'ISOLATE-RC=%s\n' "$?" ) 2>&1 )"
check "a git that reads a setting from its command line is refused" "ISOLATE-RC=1" "$(grep -m1 '^ISOLATE-RC=' <<<"$out")"
grep -q 'still reads command line:' <<<"$out" && ! grep -q '2\.32' <<<"$out" \
  && pass "... naming it, and not the git version" || fail "... naming it, and not the git version -- $out"

# ── CI's floor job: the canary, run as written ─────────────────────────────────
# hermetic-checks.yml's suite-floor job signs every commit and tag through a gpg
# and an editor that record their calls and fail, and fails on a recorded call:
# a test that commits with the job's global configuration is red there, its
# commit failing or not. The step is taken from the workflow, as
# tests/test-nvm-update-workflow.sh takes its own, and run against stub suites.
WF="$TESTS_DIR/../.github/workflows/hermetic-checks.yml"
STEP="Run tests at the declared floor"
awk -v step="$STEP" '
  $0 == "      - name: " step { instep = 1; next }
  instep && /^      - / { exit }
  instep && /^        run: \|[[:space:]]*$/ { inrun = 1; next }
  inrun && /^[[:space:]]*$/ { print ""; next }
  inrun && /^          / { sub(/^          /, ""); print; next }
  inrun { exit }
' "$WF" > "$TMP/floor-step.sh"
if [[ -s "$TMP/floor-step.sh" ]]; then
  pass "the suite-floor job has a '$STEP' step with a run: block"
else
  fail "the suite-floor job has a '$STEP' step with a run: block -- nothing below can be checked"
  printf '\n%d failure(s)\n' "$fails"; exit "$fails"
fi
ci_step() {  # <name> <the stub tests/run-all.sh's body>: the step's output, then RC=<n>
  local w="$TMP/ci-$1"
  mkdir -p "$w/tests" "$w/home"
  printf '#!/usr/bin/env bash\n%s\n' "$2" > "$w/tests/run-all.sh"; chmod +x "$w/tests/run-all.sh"
  # As on a CI runner: no git configuration but the step's, and no GIT_EDITOR
  # or VISUAL, which would win over core.editor (a terminal session may set
  # one). EDITOR, which core.editor wins over, is false: a step that lost its
  # core.editor would otherwise have git open vi, which waits (measured).
  ( cd "$w" && exec env -u GIT_CONFIG_GLOBAL -u GIT_CONFIG_NOSYSTEM -u GIT_CONFIG -u GIT_CONFIG_COUNT \
      -u GIT_CONFIG_PARAMETERS -u GIT_EDITOR -u VISUAL EDITOR=false \
      HOME="$w/home" XDG_CONFIG_HOME="$w/home/.config" bash -e "$TMP/floor-step.sh" ) < /dev/null 2>&1
  printf 'RC=%s\n' "$?"
}
COMMIT='git init -q r && git -C r -c user.name=t -c user.email=t@t commit -q --allow-empty -m x'
out="$(ci_step quiet 'exit 0')"
check "a quiet suite passes the floor step" "RC=0" "$(grep -m1 '^RC=' <<<"$out")"
keys="$(for k in commit.gpgsign tag.gpgsign gpg.program core.editor; do
  printf '%s=%s ' "$k" "$(git config --file "$TMP/ci-quiet/home/.gitconfig" --get "$k" 2>/dev/null)"; done)"
check "the floor step signs every commit and tag through the canary" \
  "commit.gpgsign=true tag.gpgsign=true gpg.program=$TMP/ci-quiet/home/.git-canary/fail core.editor=$TMP/ci-quiet/home/.git-canary/fail " "$keys"
out="$(ci_step commits "$COMMIT"'
exit 0')"
check "a suite that commits with the global configuration, and passes, fails the floor step" "RC=1" "$(grep -m1 '^RC=' <<<"$out")"
grep -q 'not one of its own (TST-69)' <<<"$out" && grep -q -- '-bsau' <<<"$out" \
  && pass "... naming the call" || fail "... naming the call -- $out"
# With an identity, as a test's own repository has one: tag.gpgSign makes the
# lightweight tag an annotated one, whose message git asks the editor for
# (without a tagger it would stop before that).
out="$(ci_step tags "$COMMIT"' --no-gpg-sign && git -C r -c user.name=t -c user.email=t@t tag lw
exit 0')"
check "a suite that makes a lightweight tag with the global configuration fails the floor step (the editor)" "RC=1" "$(grep -m1 '^RC=' <<<"$out")"
out="$(ci_step red 'exit 3')"
check "a red suite's status is the floor step's" "RC=3" "$(grep -m1 '^RC=' <<<"$out")"
out="$(ci_step isolates "source \"$LIB\" && git_config_isolate \"\$PWD/iso.cfg\" || exit 9
$COMMIT && git -C r tag lw && echo ISOLATED-OK")"
check "a suite whose tests isolate their git passes the floor step" "RC=0" "$(grep -m1 '^RC=' <<<"$out")"
grep -qx 'ISOLATED-OK' <<<"$out" && pass "... its commit and tag made" || fail "... its commit and tag made -- $out"

printf '\n%d failure(s)\n' "$fails"
exit "$fails"
