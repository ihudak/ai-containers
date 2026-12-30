#!/usr/bin/env bash
# project-init.sh's wizard, answer by answer: where its input ends, the group
# menus, what a first init writes and a re-init keeps, and each way it exits
# with status 1 (feature-gaps review GAP-2, project-init.sh).
# tests/test-project-init.sh covers what the files it writes hold.
#
# Every run is `bash "$SCRIPTS/project-init.sh"` inside a `bash -c` body, bounded
# by p_timeout: p_timeout starts its command in the background, whose standard
# input is then /dev/null, so the body hands the wizard its answers. The body
# execs it and the output goes to a file: p_timeout kills one process, and a
# wizard the body forked instead outlived that kill, held the output pipe open,
# and a hung run never returned; with a file, neither it nor a child the wizard
# leaves can hold the run. A run past the bound is SCAFFOLD-FAILED, never FAIL:
# under tests/falsify/run.sh a FAIL: line is a kill and SCAFFOLD-FAILED: is
# UNPROVEN, and a damaged read loop that never ends has failed no assertion
# (tests/test-bash-dialect-lint.sh records why). Nothing else is: a step a later
# check needs that project-init.sh itself did not take (a custom.txt, a first
# init) is a FAIL:, because a mutant reaches it, and a scaffold line there turned
# that mutant's kill into UNPROVEN (bugs review TST-64).
set -uo pipefail
# Hermetic: the developer's own pointers must not reach a run.
unset VAULT_PATH SPECS_PATH DOCS_PATH ARCHITECTURE_REPO_PATH EXTRA_MOUNTS REPOS SANDBOX_ENV_FILE SANDBOX_WORKDIR WIZ_TMPDIR
REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
[[ -f "$REPO_DIR/sandbox.sh" ]] || REPO_DIR="$REPO_DIR/base"
TESTS_HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$TESTS_HERE/portability.sh"
fails=0
pass() { printf 'PASS: %s\n' "$1"; }
fail() { printf 'FAIL: %s\n' "$1"; fails=$((fails+1)); }

TMP="$(mktemp -d)" || { printf 'SCAFFOLD-FAILED: mktemp -d\n'; exit 1; }
TMP_OWNER="$BASHPID"
trap '[[ "$BASHPID" == "$TMP_OWNER" ]] && { chmod -R u+rwx "$TMP" 2>/dev/null; rm -rf "$TMP"; }' EXIT
# Spelled as `cd` spells it, as the wizard spells the project path it prints.
TMP="$(cd "$TMP" && pwd)" || { printf 'SCAFFOLD-FAILED: cd %s\n' "$TMP"; exit 1; }
unset XDG_CONFIG_HOME
export GIT_CONFIG_NOSYSTEM=1

# The engine, copied as tests/test-project-init.sh copies it, so projects.conf and
# the projects' files land here. Without a projects.conf: the first init makes it.
# Checked here: a copy that failed made every init fail, which the checks below
# would report as project-init.sh's doing (TST-64).
SCRIPTS="$TMP/scripts"
mkdir -p "$SCRIPTS" \
  && rsync -a --exclude='.git' --exclude='tests' --exclude='docs' --exclude='projects.conf' "$REPO_DIR/" "$SCRIPTS/" \
  && [[ -f "$SCRIPTS/project-init.sh" ]] \
  || { printf 'SCAFFOLD-FAILED: could not copy the engine into %s\n' "$SCRIPTS"; exit 1; }
[[ ! -e "$SCRIPTS/projects.conf" ]] || { printf 'SCAFFOLD-FAILED: the engine copy has a projects.conf\n'; exit 1; }
PCONF="$SCRIPTS/projects.conf"

# Homes: H0 has no group; H2 the groups docs and work; H3 default, docs and work.
H0="$TMP/h0" H2="$TMP/h2" H3="$TMP/h3"
mkdir -p "$TMP/wiz-tmp" "$H0" "$H2/.ai-containers/docs" "$H2/.ai-containers/work" \
  "$H3/.ai-containers/default" "$H3/.ai-containers/docs" "$H3/.ai-containers/work" \
  || { printf 'SCAFFOLD-FAILED: could not make the homes under %s\n' "$TMP"; exit 1; }

# wiz HOME ANSWERS [ARG…] — one wizard run: ANSWERS is its whole input, as is,
# ARG… its arguments. Sets out (stdout and stderr) and rc. The wizard's TMPDIR
# is $TMP/wiz-tmp, or WIZ_TMPDIR when the call sets it; p_timeout's is the
# caller's.
wiz() {
  local h="$1" in="$TMP/answers"
  printf '%s' "$2" > "$in"; shift 2
  HOME="$h" WIZ_TMPDIR="${WIZ_TMPDIR:-$TMP/wiz-tmp}" p_timeout 60 bash -c 'export TMPDIR="$WIZ_TMPDIR"; exec bash "$1" "${@:3}" < "$2"' \
    _ "$SCRIPTS/project-init.sh" "$in" "$@" > "$TMP/wiz.out" 2>&1; rc=$?
  out="$(< "$TMP/wiz.out")"
  if (( rc == 124 || rc == 125 )); then
    printf 'SCAFFOLD-FAILED: a wizard run passed 60 s or could not be bounded (%s): %s\n' "$rc" "$out"; exit 1
  fi
}
# fresh PATH [MOUNTS] — ANS = a first init's answers in H0: the path, six
# defaults, the group (default, which H0 lacks), its first contents (from:host),
# then the extra mounts.
fresh() { printf -v ANS '%s\n\n\n\n\n\n\n\n\n%s\n' "$1" "${2:-}"; }
# reinit PATH OVERWRITE — the same, then the answer to "Overwrite?".
reinit() { fresh "$1"; ANS+="$2"$'\n'; }
# has LINE — out holds LINE as a whole line.
has() { command grep -qxF -- "$1" <<<"$out"; }
EOF_AT='ERROR: project-init.sh is interactive, and its input ended at: '

# ── A first init, and a second project's ─────────────────────────────────────
PA="$TMP/pa" PB="$TMP/pb"; mkdir -p "$PA" "$PB"
DA="$PA/.ai-containers"
# shellcheck disable=SC2088  # intentional: the answer is the literal ~/data the wizard expands
fresh "$PA" '~/data'; wiz "$H0" "$ANS"
[[ $rc -eq 0 ]] && pass "a first init exits 0" || fail "a first init exits 0 (rc=$rc): $out"
has '  Copied sandbox.conf — edit it to choose components before building.' && cmp -s "$DA/sandbox.conf" "$SCRIPTS/sandbox.conf" \
  && pass "a first init copies the engine's sandbox.conf, and says so" \
  || fail "a first init copies the engine's sandbox.conf, and says so: $out"
has '  Created projects.conf from template.' \
   && [[ "$(head -n 1 "$PCONF")" == "$(head -n 1 "$SCRIPTS/projects.conf.example")" ]] \
   && [[ "$(command grep -cxF -- "$PA" "$PCONF")" == 1 ]] \
  && pass "the first init makes projects.conf from its template and registers the project once" \
  || fail "the first init makes projects.conf from its template and registers the project once: $(cat "$PCONF" 2>&1)"
command grep -qxF "EXTRA_MOUNTS=\"$H0/data\"" "$DA/sandbox.local.env" \
  && pass "an extra mount typed as ~/data is written under HOME" \
  || fail "an extra mount typed as ~/data is written under HOME: $(command grep -a EXTRA_MOUNTS "$DA/sandbox.local.env")"
[[ -f "$DA/allowlist-domains.d/custom.txt" && -f "$DA/allowlist-proxy-domains.d/custom.txt" ]] \
  || { fail "a first init makes custom.txt from each template"; printf '%d failure(s)\n' "$fails"; exit 1; }

fresh "$PB"; wiz "$H0" "$ANS"
[[ $rc -eq 0 && "$(head -n 1 "$PCONF")" == "$(head -n 1 "$SCRIPTS/projects.conf.example")" ]] \
   && has "  Registered $PB in projects.conf." \
   && [[ "$(command grep -cxF -- "$PA" "$PCONF")" == 1 && "$(command grep -cxF -- "$PB" "$PCONF")" == 1 ]] \
  && pass "a second project's init keeps projects.conf and the first project in it" \
  || fail "a second project's init keeps projects.conf and the first project in it (rc=$rc): $(cat "$PCONF" 2>&1)"

# ── The image name: what docker accepts ──────────────────────────────────────
# docker refuses an image name with an uppercase letter or a space, and the
# launcher takes a local name only (env_value_portable IMAGE_NAME), so the
# default is made from the folder's name in that form, and a typed name that
# docker would refuse is asked for again.
img_of() { command grep -a '^IMAGE_NAME=' "$1/.ai-containers/sandbox.env" 2>/dev/null; }
PU="$TMP/AI" PS="$TMP/My App!" PV="$TMP/foo_bar.v2"; mkdir -p "$PU" "$PS" "$PV"
fresh "$PU"; wiz "$H0" "$ANS"
[[ $rc -eq 0 && "$(img_of "$PU")" == 'IMAGE_NAME=ai-ai-container' ]] \
  && pass "a folder named AI gets the image name ai-ai-container" \
  || fail "a folder named AI gets the image name ai-ai-container (rc=$rc): $(img_of "$PU") — $out"
fresh "$PS"; wiz "$H0" "$ANS"
[[ $rc -eq 0 && "$(img_of "$PS")" == 'IMAGE_NAME=my-app-ai-container' ]] \
  && pass "a folder named 'My App!' gets the image name my-app-ai-container" \
  || fail "a folder named 'My App!' gets the image name my-app-ai-container (rc=$rc): $(img_of "$PS")"
fresh "$PV"; wiz "$H0" "$ANS"
[[ $rc -eq 0 && "$(img_of "$PV")" == 'IMAGE_NAME=foo_bar.v2-ai-container' ]] \
  && pass "a folder name docker already accepts is kept as it is (foo_bar.v2-ai-container)" \
  || fail "a folder name docker already accepts is kept as it is (rc=$rc): $(img_of "$PV")"
PT="$TMP/typed"; mkdir -p "$PT"
printf -v ANS '%s\n\n%s\n%s\n%s\n%s\n\n\n\n\n\n\n\n' "$PT" 'Bad Name' 'team/img' 'MyImage' 'good-name'
wiz "$H0" "$ANS"
[[ $rc -eq 0 && "$(img_of "$PT")" == 'IMAGE_NAME=good-name' ]] \
   && [[ "$(command grep -c 'not an image name docker accepts' <<<"$out")" == 3 ]] \
  && pass "a typed image name docker would refuse, or with a registry or namespace, is asked for again" \
  || fail "a typed image name docker would refuse is asked for again (rc=$rc): $(img_of "$PT") — $out"
# valid_image_name itself, for what the wizard's answers above never type: a
# :tag (kept apart from the name and checked on its own), an empty or bad tag,
# and the length limits (255 for the name, 128 for the tag). 1 = accepted.
a255="$(printf 'a%.0s' {1..255})" t128="$(printf 't%.0s' {1..128})"
img_cases=(foo 1  foo:1.0 1  foo_bar.v2:latest 1  "foo:$t128" 1  "$a255" 1
  foo: 0  'foo:bad tag' 0  foo:-x 0  :1.0 0  Foo 0  "foo:${t128}t" 0  "${a255}a" 0)
img_got="$( (
  # shellcheck disable=SC1091
  source "$SCRIPTS/project-init.sh"; set +eu
  for (( i = 0; i < ${#img_cases[@]}; i += 2 )); do
    if valid_image_name "${img_cases[i]}"; then printf '1'; else printf '0'; fi
  done
) </dev/null 2>/dev/null )"
img_want=""; for (( i = 1; i < ${#img_cases[@]}; i += 2 )); do img_want+="${img_cases[i]}"; done
[[ "$img_got" == "$img_want" ]] \
  && pass "valid_image_name takes name:tag, and refuses an empty or bad tag and an over-long name or tag" \
  || fail "valid_image_name verdicts (foo foo:1.0 foo_bar.v2:latest tag128 name255 foo: 'foo:bad tag' foo:-x :1.0 Foo tag129 name256): got $img_got, want $img_want"

# ── A re-init keeps what is there ─────────────────────────────────────────────
printf '# edited by the test\n' >> "$DA/sandbox.conf"; cp "$DA/sandbox.conf" "$TMP/conf.keep"
printf 'kept.example\n' >> "$DA/allowlist-domains.d/custom.txt"; cp "$DA/allowlist-domains.d/custom.txt" "$TMP/custom.keep"
rm -f "$DA/allowlist-proxy-domains.d/custom.txt"; ln -s "$TMP/nowhere" "$DA/allowlist-proxy-domains.d/custom.txt"
printf '\nMY_KEY=1\n' >> "$DA/sandbox.env"
printf '# edited by the test\n' >> "$DA/runme.sh"; cp "$DA/runme.sh" "$TMP/runme.keep"
reinit "$PA" ""; wiz "$H0" "$ANS"
[[ $rc -eq 0 ]] && pass "a re-init answered Enter at Overwrite? exits 0" || fail "a re-init answered Enter at Overwrite? exits 0 (rc=$rc): $out"
has '  sandbox.conf already exists — skipping (not overwritten).' && cmp -s "$DA/sandbox.conf" "$TMP/conf.keep" \
  && pass "a re-init keeps an edited sandbox.conf, and says so" \
  || fail "a re-init keeps an edited sandbox.conf, and says so: $out"
cmp -s "$DA/allowlist-domains.d/custom.txt" "$TMP/custom.keep" \
  && pass "a re-init keeps an edited custom.txt" || fail "a re-init keeps an edited custom.txt"
[[ -L "$DA/allowlist-proxy-domains.d/custom.txt" && "$(readlink "$DA/allowlist-proxy-domains.d/custom.txt")" == "$TMP/nowhere" && ! -e "$TMP/nowhere" ]] \
  && pass "a custom.txt that is a dangling link stays that link" \
  || fail "a custom.txt that is a dangling link stays that link: $(ls -l "$DA/allowlist-proxy-domains.d/" 2>&1)"
command grep -qx 'MY_KEY=1' "$DA/sandbox.env" \
  && pass "a key after a blank line in sandbox.env is kept" \
  || fail "a key after a blank line in sandbox.env is kept: $(cat "$DA/sandbox.env")"
has '  Kept existing runme.sh.' && cmp -s "$DA/runme.sh" "$TMP/runme.keep" \
  && pass "Enter at Overwrite? keeps runme.sh as it was" \
  || fail "Enter at Overwrite? keeps runme.sh as it was: $out"
has "  $PA already registered in projects.conf." && [[ "$(command grep -cxF -- "$PA" "$PCONF")" == 1 ]] \
  && pass "a re-init registers the project no second time" \
  || fail "a re-init registers the project no second time: $(cat "$PCONF")"

printf 'OUTSIDE\n' > "$TMP/outside.conf"; rm -f "$DA/sandbox.conf"; ln -s "$TMP/outside.conf" "$DA/sandbox.conf"
reinit "$PA" ""; wiz "$H0" "$ANS"
[[ $rc -eq 0 && -L "$DA/sandbox.conf" && "$(readlink "$DA/sandbox.conf")" == "$TMP/outside.conf" && "$(cat "$TMP/outside.conf")" == OUTSIDE ]] \
   && has "  NOTE: sandbox.conf is a link, not a regular file, or too large to read, so it is kept as it is: $DA/sandbox.conf" \
  && pass "a sandbox.conf that is a link is named and left, link and target" \
  || fail "a sandbox.conf that is a link is named and left, link and target (rc=$rc): $out"
rm -f "$DA/sandbox.conf"; cp "$TMP/conf.keep" "$DA/sandbox.conf"

# ── Where the input ends ──────────────────────────────────────────────────────
# The project path's default (the argument) is a directory that exists. One
# that does not, as `tests/test-project-init.sh` gives, is asked for again, so
# a project-init.sh that took the end of input for the default asked for ever
# and only the clock stopped it; here it takes the default and dies later.
PC="$TMP/pc"; mkdir -p "$PC"
wiz "$H0" "" "$PC"
[[ $rc -eq 1 ]] && has "${EOF_AT}Project path" \
  && pass "no input at all ends at the project path, though it has a default" \
  || fail "no input at all ends at the project path, though it has a default (rc=$rc): $out"
PD="$TMP/pd"; mkdir -p "$PD" "$TMP/mnt"
fresh "$PD" "$TMP/mnt"; ANS="${ANS%$'\n'}"
wiz "$H0" "$ANS"
[[ $rc -eq 0 ]] && command grep -qxF "EXTRA_MOUNTS=\"$TMP/mnt\"" "$PD/.ai-containers/sandbox.local.env" \
  && pass "a last answer with no newline after it is kept" \
  || fail "a last answer with no newline after it is kept (rc=$rc): $out"
printf -v ANS '%s\n\n\n\n\n\n\n' "$PC"; wiz "$H0" "$ANS"
[[ $rc -eq 1 ]] && has "${EOF_AT}the group" \
  && pass "input that ends at the group picker says so" || fail "input that ends at the group picker says so (rc=$rc): $out"
printf -v ANS '%s\n\n\n\n\n\n\nnewg\n' "$PC"; wiz "$H0" "$ANS"
[[ $rc -eq 1 ]] && has "${EOF_AT}creating group newg" \
  && pass "input that ends at the new group's confirmation says so" \
  || fail "input that ends at the new group's confirmation says so (rc=$rc): $out"
printf -v ANS '%s\n\n\n\n\n\n\n\n' "$PC"; wiz "$H0" "$ANS"
[[ $rc -eq 1 ]] && has "${EOF_AT}the group's first contents" \
  && pass "input that ends at the group's first contents says so" \
  || fail "input that ends at the group's first contents says so (rc=$rc): $out"
cp "$DA/runme.sh" "$TMP/runme.keep"
fresh "$PA"; wiz "$H0" "$ANS"
[[ $rc -eq 1 ]] && has "${EOF_AT}overwriting runme.sh" && cmp -s "$DA/runme.sh" "$TMP/runme.keep" \
  && pass "a re-init whose input ends at Overwrite? says so and keeps runme.sh" \
  || fail "a re-init whose input ends at Overwrite? says so and keeps runme.sh (rc=$rc): $out"

# ── The group's first contents ────────────────────────────────────────────────
# rows — the menu's rows, as printed after its heading.
rows() { awk '/does not exist yet\. Initialize from:$/ { f = 1; next } f && /^  [0-9]+\) / { print; next } f { exit }' <<<"$out"; }
PE="$TMP/pe"; mkdir -p "$PE"
printf -v ANS '%s\n\n\n\n\n\n\nnewg\ny\n1\n\n' "$PE"; wiz "$H2" "$ANS"
want="$(printf '  1) %s\n  2) docs\n  3) work\n  4) <empty>' "host — a copy of \$HOME's")"
[[ $rc -eq 0 && "$(rows)" == "$want" ]] \
  && pass "with no default group, the menu offers host, each group and empty" \
  || fail "with no default group, the menu offers host, each group and empty (rc=$rc): $(rows)"
PF="$TMP/pf"; mkdir -p "$PF"
printf -v ANS '%s\n\n\n\n\n\n\nnewgrp\ny\n0\n9\nx\n3\n\n' "$PF"; wiz "$H3" "$ANS"
want="$(printf '  1) default (recommended)\n  2) %s\n  3) docs\n  4) work\n  5) <empty>' "host — a copy of \$HOME's")"
[[ "$(rows)" == "$want" ]] \
  && pass "with a default group, the menu offers it first, then host, each other group and empty" \
  || fail "with a default group, the menu offers it first, then host, each other group and empty: $(rows)"
[[ $rc -eq 0 && "$(command grep -cxF '  Invalid choice. Enter a number 1-5.' <<<"$out")" == 3 ]] \
   && command grep -qx 'AI_CONTAINER_GROUP_INIT=from:docs' "$PF/.ai-containers/sandbox.local.env" \
  && pass "0, 9 and x are refused, and 3 is the third row" \
  || fail "0, 9 and x are refused, and 3 is the third row (rc=$rc): $out"

# ── Each exit with status 1 ───────────────────────────────────────────────────
printf 'example.com\r\n' > "$SCRIPTS/allowlist-domains.d/zz-crlf.txt"
wiz "$H0" ""
rm -f "$SCRIPTS/allowlist-domains.d/zz-crlf.txt"
[[ $rc -eq 1 && "$out" == *"ERROR: these files have Windows (CRLF) line endings"*"zz-crlf.txt"* \
   && "$out" != *"input ended at"* ]] \
  && pass "an engine copy with a CRLF fragment is refused before any prompt" \
  || fail "an engine copy with a CRLF fragment is refused before any prompt (rc=$rc): $out"

if [[ "$(id -u)" != 0 ]]; then
  PG="$TMP/pg"; mkdir -p "$PG/.ai-containers"; chmod 311 "$PG/.ai-containers"
  fresh "$PG"; wiz "$H0" "$ANS"
  chmod 755 "$PG/.ai-containers"
  [[ $rc -eq 1 ]] && has "ERROR: cannot hold $PG/.ai-containers open" \
    && pass "a .ai-containers that cannot be held open stops the run" \
    || fail "a .ai-containers that cannot be held open stops the run (rc=$rc): $out"
else
  printf 'SKIP: a .ai-containers that cannot be held open (root reads a mode-311 directory)\n'
fi

PH="$TMP/ph"; mkdir -p "$PH/.ai-containers/sandbox.sh/x"
fresh "$PH"; wiz "$H0" "$ANS"
[[ $rc -eq 1 ]] && has "ERROR: could not write $PH/.ai-containers/sandbox.sh" \
  && pass "a shared file that cannot be written stops the run" \
  || fail "a shared file that cannot be written stops the run (rc=$rc): $out"

mv "$SCRIPTS/sandbox.conf" "$TMP/sandbox.conf.aside"
PI="$TMP/pi"; mkdir -p "$PI"
fresh "$PI"; wiz "$H0" "$ANS"
mv "$TMP/sandbox.conf.aside" "$SCRIPTS/sandbox.conf"
[[ $rc -eq 1 ]] && has "ERROR: could not write $PI/.ai-containers/sandbox.conf" \
  && pass "a sandbox.conf that cannot be copied stops the run" \
  || fail "a sandbox.conf that cannot be copied stops the run (rc=$rc): $out"

PJ="$TMP/pj"; mkdir -p "$PJ"
# By a mktemp that fails where it is asked for no place: a Mac's goes past a TMPDIR that is not there (TST-78).
mkdir "$TMP/no-mktemp"; printf '#!/bin/sh\n[ "$*" = -d ] && exit 1\nexec "%s" "$@"\n' "$(command -v mktemp)" > "$TMP/no-mktemp/mktemp"; chmod +x "$TMP/no-mktemp/mktemp"
fresh "$PJ"; PATH="$TMP/no-mktemp:$PATH" wiz "$H0" "$ANS"
[[ $rc -eq 1 ]] && has 'ERROR: mktemp -d failed' \
  && pass "no temporary directory stops the run" || fail "no temporary directory stops the run (rc=$rc): $out"

# A `cat` that fails on one source only: the copy of sandbox.env, or of
# sandbox.local.env, that a re-init backs up (from its temporary directory). A Mac's `mktemp -d`
# goes past TMPDIR, so one that is asked for no place gets this one.
CS="$TMP/cat-shim" WT="$TMP/wt"; mkdir -p "$CS" "$WT"
printf '#!/bin/sh\ncase "$1" in $CAT_FAIL) exit 1 ;; esac\nexec "%s" "$@"\n' "$(command -v cat)" > "$CS/cat"; chmod +x "$CS/cat"
printf '#!/bin/sh\n[ "$*" != -d ] || exec "%s" -d "%s/tmp.XXXXXX"\nexec "%s" "$@"\n' "$(command -v mktemp)" "$WT" "$(command -v mktemp)" > "$CS/mktemp"; chmod +x "$CS/mktemp"
fresh "$PJ"; wiz "$H0" "$ANS"
[[ $rc -eq 0 ]] || { fail "the first init of $PJ exits 0 (rc=$rc): $out"; printf '%d failure(s)\n' "$fails"; exit 1; }
reinit "$PJ" ""; PATH="$CS:$PATH" CAT_FAIL="$WT/*/sandbox.env" WIZ_TMPDIR="$WT" wiz "$H0" "$ANS"
[[ $rc -eq 1 && "$out" == *"ERROR: could not back up sandbox.env to $PJ/.ai-containers/sandbox.env.pre-init"* ]] \
  && pass "a sandbox.env that cannot be backed up stops the run" \
  || fail "a sandbox.env that cannot be backed up stops the run (rc=$rc): $out"
reinit "$PJ" ""; PATH="$CS:$PATH" CAT_FAIL="$WT/*/sandbox.local.env" WIZ_TMPDIR="$WT" wiz "$H0" "$ANS"
[[ $rc -eq 1 && "$out" == *"ERROR: could not back up sandbox.local.env to $PJ/.ai-containers/sandbox.local.env.pre-init"* ]] \
  && pass "a sandbox.local.env that cannot be backed up stops the run" \
  || fail "a sandbox.local.env that cannot be backed up stops the run (rc=$rc): $out"

PK="$TMP/pk"; mkdir -p "$PK/.ai-containers/sandbox.env/x"
fresh "$PK"; wiz "$H0" "$ANS"
[[ $rc -eq 1 ]] && has "ERROR: could not write $PK/.ai-containers/sandbox.env" \
   && has "  NOTE: sandbox.env is a link, not a regular file, or too large to read, so it is not backed up or read, and is replaced: $PK/.ai-containers/sandbox.env" \
  && pass "a sandbox.env that is a directory is named, and stops the run" \
  || fail "a sandbox.env that is a directory is named, and stops the run (rc=$rc): $out"
PL="$TMP/pl"; mkdir -p "$PL/.ai-containers/sandbox.local.env/x"
fresh "$PL"; wiz "$H0" "$ANS"
[[ $rc -eq 1 ]] && has "ERROR: could not write $PL/.ai-containers/sandbox.local.env" \
  && pass "a sandbox.local.env that is a directory stops the run" \
  || fail "a sandbox.local.env that is a directory stops the run (rc=$rc): $out"
PM="$TMP/pm"; mkdir -p "$PM/.ai-containers/runme.sh/x"
reinit "$PM" y; wiz "$H0" "$ANS"
[[ $rc -eq 1 ]] && has "ERROR: could not write $PM/.ai-containers/runme.sh" \
  && pass "a runme.sh that cannot be written stops the run" \
  || fail "a runme.sh that cannot be written stops the run (rc=$rc): $out"

# proj_emit_launcher, called as migrate-runme.sh calls it, after sourcing.
mkdir -p "$TMP/l114"
r114="$( (
  # shellcheck disable=SC1091
  source "$SCRIPTS/project-init.sh"; set +eu
  mktemp() { return 1; }; proj_emit_launcher "$TMP/l114/runme.sh" l114; printf 'rc=%s' "$?"
) </dev/null 2>/dev/null )"
[[ "$r114" == rc=1 && ! -e "$TMP/l114/runme.sh" ]] \
  && pass "proj_emit_launcher with no temporary directory fails and writes nothing" \
  || fail "proj_emit_launcher with no temporary directory fails and writes nothing: $r114"
r114="$( (
  # shellcheck disable=SC1091
  source "$SCRIPTS/project-init.sh"; set +eu; mktemp() { :; }; emit_launcher() { printf 'to %s, ' "$1"; return 1; }
  proj_emit_launcher "$TMP/l114/runme.sh" l114; printf 'rc=%s' "$?"
) </dev/null 2>/dev/null )"
[[ "$r114" == rc=1 && ! -e "$TMP/l114/runme.sh" ]] \
  && pass "  … nor does it write into / with a mktemp that says nothing, and that all is well" \
  || fail "  … nor does it write into / with a mktemp that says nothing: $r114"

(( fails == 0 )) || { printf '%d failure(s)\n' "$fails"; exit 1; }
printf 'All project-init wizard checks passed.\n'
