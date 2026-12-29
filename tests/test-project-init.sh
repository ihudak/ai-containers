#!/usr/bin/env bash
# Integration test for project-init.sh's generated runme.sh launcher.
# Drives project-init non-interactively (scripted stdin) inside an isolated copy
# of the repo so its projects.conf/shared-file writes never touch the real tree,
# then asserts the generated launcher carries the guarded GITHUB_TOKEN block.
set -uo pipefail
# Hermetic: the developer's own pointers must not reach a launch — sandbox.sh
# mounts them writable and writes into the git repositories it protects there.
unset VAULT_PATH SPECS_PATH DOCS_PATH ARCHITECTURE_REPO_PATH EXTRA_MOUNTS REPOS SANDBOX_ENV_FILE SANDBOX_WORKDIR
REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=portability.sh
source "$REPO_DIR/tests/portability.sh"
fails=0
pass() { printf 'PASS: %s\n' "$1"; }
fail() { printf 'FAIL: %s\n' "$1"; fails=$((fails+1)); }

TMP="$(mktemp -d)" || { printf 'SCAFFOLD-FAILED: mktemp -d\n'; exit 1; }; trap 'rm -rf "$TMP"' EXIT

# Isolated script_dir: a copy of the repo so projects.conf and shared-file copies
# land in TMP, not the working tree. Exclude heavy/irrelevant dirs.
SCRIPTS="$TMP/scripts"; mkdir -p "$SCRIPTS"
rsync -a --exclude='.git' --exclude='tests' --exclude='docs' "$REPO_DIR/"/ "$SCRIPTS/"

# Isolated HOME so group-init prompts fire deterministically (no ~/.ai-containers).
export HOME="$TMP/home"; mkdir -p "$HOME"
# git's global excludes file is $XDG_CONFIG_HOME/git/ignore where that is set:
# a developer's exported one would decide what these tests see.
unset XDG_CONFIG_HOME

# Target project (a git repo, as real projects are).
PROJ="$TMP/proj/myproj"; mkdir -p "$PROJ"; git -C "$PROJ" init -q

# Scripted answers, in prompt order:
#   path, name(def), image(def), cpus(def), memory(def), reservation(def),
#   memory+swap(def), group(def "default"), group-init menu(1 → from:host),
#   extra-mounts(empty). Launcher doesn't exist yet, so no overwrite prompt.
printf '%s\n\n\n\n\n\n\n\n\n\n' "$PROJ" | bash "$SCRIPTS/project-init.sh" >/dev/null 2>&1

LAUNCHER="$PROJ/.ai-containers/runme.sh"
if [[ -f "$LAUNCHER" ]]; then
  pass "launcher generated"
else
  fail "launcher generated (missing $LAUNCHER)"; echo "$fails FAILED"; exit 1
fi

grep -q 'command -v gh' "$LAUNCHER"                    && pass "gh guard present"        || fail "gh guard present"
grep -q ': "${GITHUB_TOKEN:=$(gh auth token' "$LAUNCHER" && pass "non-clobbering assign" || fail "non-clobbering assign"
grep -q 'export GITHUB_TOKEN' "$LAUNCHER"              && pass "token exported"          || fail "token exported"

# The token block must come BEFORE ./build.sh (else the build can't see it).
tok_line="$(grep -n 'export GITHUB_TOKEN' "$LAUNCHER" | head -1 | cut -d: -f1)"
build_line="$(grep -n '^\./build\.sh' "$LAUNCHER" | head -1 | cut -d: -f1)"
if [[ -n "$tok_line" && -n "$build_line" && "$tok_line" -lt "$build_line" ]]; then
  pass "token block precedes ./build.sh"
else
  fail "token block precedes ./build.sh (tok=$tok_line build=$build_line)"
fi

# The generated launcher must be valid bash.
bash -n "$LAUNCHER" && pass "launcher parses" || fail "launcher parses"

# ── §3: launcher config lives in sandbox.env / sandbox.local.env; runme.sh is thin ──
SBENV="$PROJ/.ai-containers/sandbox.env"
grep -q '^IMAGE_NAME='          "$SBENV" && pass "sandbox.env has IMAGE_NAME"      || fail "sandbox.env has IMAGE_NAME"
grep -q '^SANDBOX_MODE=open'    "$SBENV" && pass "sandbox.env has SANDBOX_MODE"    || fail "sandbox.env has SANDBOX_MODE"
grep -q '^SANDBOX_WORKDIR=\.\.' "$SBENV" && pass "sandbox.env has SANDBOX_WORKDIR" || fail "sandbox.env has SANDBOX_WORKDIR"
grep -q '^CONTAINER_CPUS='      "$SBENV" && pass "sandbox.env has CONTAINER_CPUS"  || fail "sandbox.env has CONTAINER_CPUS"
! grep -qE '^export (IMAGE_NAME|CONTAINER_)' "$LAUNCHER" && pass "runme.sh is thin (no baked config exports)" || fail "runme.sh is thin (no baked config exports)"
# The launcher FORWARDS its arguments now, so `./runme.sh --version` and
# `./runme.sh restricted @app` both reach sandbox.sh. A bare `./sandbox.sh`
# would swallow them silently, which is what this pinned the absence of before
# there was anything to forward.
grep -qxF './sandbox.sh "$@"' "$LAUNCHER" && pass "runme.sh forwards its arguments to ./sandbox.sh" || fail "runme.sh forwards its arguments to ./sandbox.sh"
grep -qE '^\s*-V\|--version\|version\)' "$LAUNCHER" && pass "runme.sh answers --version without building" || fail "runme.sh answers --version without building"
grep -qxF 'sandbox.local.env' "$PROJ/.ai-containers/.gitignore" && pass "sandbox.local.env is gitignored" || fail "sandbox.local.env is gitignored"
# PROJ is a NEW group (isolated HOME) → group_init=from:host, host-referential, so it lands
# in sandbox.local.env (not the portable file) even without EXTRA_MOUNTS.
SBLOCAL1="$PROJ/.ai-containers/sandbox.local.env"
{ [[ -f "$SBLOCAL1" ]] && grep -q '^AI_CONTAINER_GROUP_INIT=' "$SBLOCAL1"; } && pass "GROUP_INIT → sandbox.local.env (new group)" || fail "GROUP_INIT → sandbox.local.env (new group)"
! grep -q '^AI_CONTAINER_GROUP_INIT=' "$SBENV" && pass "GROUP_INIT not in portable sandbox.env" || fail "GROUP_INIT not in portable sandbox.env"
! grep -q '^EXTRA_MOUNTS=' "$SBLOCAL1" && pass "no EXTRA_MOUNTS in local without mounts" || fail "no EXTRA_MOUNTS in local without mounts"

# A second project WITH an extra-mount answer → EXTRA_MOUNTS in sandbox.local.env only.
PROJ2="$TMP/proj/withmounts"; mkdir -p "$PROJ2"; git -C "$PROJ2" init -q
printf '%s\n\n\n\n\n\n\n\n\n%s\n' "$PROJ2" "$TMP" | bash "$SCRIPTS/project-init.sh" >/dev/null 2>&1
SBLOCAL="$PROJ2/.ai-containers/sandbox.local.env"
{ [[ -f "$SBLOCAL" ]] && grep -q '^EXTRA_MOUNTS=' "$SBLOCAL"; } && pass "extra mounts → sandbox.local.env" || fail "extra mounts → sandbox.local.env"
! grep -q 'EXTRA_MOUNTS' "$PROJ2/.ai-containers/runme.sh"      && pass "EXTRA_MOUNTS not baked into runme.sh"     || fail "EXTRA_MOUNTS not baked into runme.sh"
! grep -q '^EXTRA_MOUNTS=' "$PROJ2/.ai-containers/sandbox.env" && pass "EXTRA_MOUNTS not in portable sandbox.env" || fail "EXTRA_MOUNTS not in portable sandbox.env"

grep -qxF "EXTRA_MOUNTS=\"$TMP\"" "$SBLOCAL" && pass "a single extra mount stays on one line" || fail "a single extra mount stays on one line"

# Two or more mounts are written one per line, and the real loader must read them
# back as the one-line value the wizard was given.
PROJ2B="$TMP/proj/twomounts"; mkdir -p "$PROJ2B"; git -C "$PROJ2B" init -q
printf '%s\n\n\n\n\n\n\n\n\n%s\n' "$PROJ2B" "$TMP $TMP/proj:ro" | bash "$SCRIPTS/project-init.sh" >/dev/null 2>&1
SBLOCAL2B="$PROJ2B/.ai-containers/sandbox.local.env"
want_2b="$(printf 'EXTRA_MOUNTS="\n  %s\n  %s\n"' "$TMP" "$TMP/proj:ro")"
[[ "$(grep -A3 '^EXTRA_MOUNTS=' "$SBLOCAL2B" 2>/dev/null)" == "$want_2b" ]] \
  && pass "two or more extra mounts are written one per line" || fail "two or more extra mounts are written one per line"
got_2b="$(bash -c 'eval "$(sed -n "/^[A-Za-z_][A-Za-z0-9_]*() *{/,/^}/p" "$1")"; unset EXTRA_MOUNTS; load_env_defaults "$2" local 2>&1; printf %s "${EXTRA_MOUNTS-unset}"' _ "$SCRIPTS/sandbox-common.sh" "$SBLOCAL2B")"
[[ "$got_2b" == "$TMP $TMP/proj:ro" ]] \
  && pass "the loader reads the one-per-line mounts back as the one-line value" || fail "the loader reads the one-per-line mounts back (got: $got_2b)"

# A third project reusing the already-bootstrapped "default" group, with no extra
# mounts either → group_init AND extra_mounts are both empty. sandbox.local.env must
# still be written (previously it was skipped entirely in this case), and its header
# must document the SANDBOX_MODE override as a commented example.
mkdir -p "$HOME/.ai-containers/default"  # Simulate group being bootstrapped by PROJ
PROJ3="$TMP/proj/plain"; mkdir -p "$PROJ3"; git -C "$PROJ3" init -q
printf '%s\n\n\n\n\n\n\n\n\n\n\n' "$PROJ3" | bash "$SCRIPTS/project-init.sh" >/dev/null 2>&1
SBLOCAL3="$PROJ3/.ai-containers/sandbox.local.env"
[[ -f "$SBLOCAL3" ]] && pass "sandbox.local.env always written (no mounts, no group-init)" || fail "sandbox.local.env always written (no mounts, no group-init)"
grep -q '^#SANDBOX_MODE=open' "$SBLOCAL3" && pass "sandbox.local.env documents SANDBOX_MODE example" || fail "sandbox.local.env documents SANDBOX_MODE example"
grep -q 'restricted  firewall enabled' "$SBLOCAL3" && pass "sandbox.local.env documents restricted mode" || fail "sandbox.local.env documents restricted mode"
! grep -q '^SANDBOX_MODE=' "$SBLOCAL3" && pass "SANDBOX_MODE stays commented (no live duplicate)" || fail "SANDBOX_MODE stays commented (no live duplicate)"
! grep -q '^AI_CONTAINER_GROUP_INIT=' "$SBLOCAL3" && pass "no stray GROUP_INIT when not answered" || fail "no stray GROUP_INIT when not answered"
! grep -q '^EXTRA_MOUNTS=' "$SBLOCAL3" && pass "no stray EXTRA_MOUNTS when not answered" || fail "no stray EXTRA_MOUNTS when not answered"

# Regression test (final-review finding): re-running project-init.sh on an existing
# project must back up rather than silently destroy hand-edited sandbox.local.env
# content — nothing in it (REPOS, SANDBOX_WORKDIR, SANDBOX_MODE, ...) is ever re-prompted.
printf 'REPOS="handedited:ro"\n' >> "$SBLOCAL3"
printf '%s\n\n\n\n\n\n\n\n\n\n\n' "$PROJ3" | bash "$SCRIPTS/project-init.sh" >/dev/null 2>&1
BACKUP3="$PROJ3/.ai-containers/sandbox.local.env.pre-init"
[[ -f "$BACKUP3" ]] && pass "sandbox.local.env backed up before re-init overwrite" || fail "sandbox.local.env backed up before re-init overwrite"
grep -q '^REPOS="handedited:ro"' "$BACKUP3" && pass "backup preserves hand-edited content" || fail "backup preserves hand-edited content"
! grep -q '^REPOS="handedited:ro"' "$SBLOCAL3" && pass "fresh sandbox.local.env does not carry stale hand-edit forward" || fail "fresh sandbox.local.env does not carry stale hand-edit forward"
# Assert the EFFECT (git actually ignores the file), not the literal pattern
# string. The pattern is now a glob — `sandbox.local.env.pre-init*` — because
# repeated re-inits produce timestamped backups, and a `grep -qxF` for the exact
# old string failed against a strictly BROADER pattern that ignores strictly
# more. A test that breaks when the code gets more correct is testing the wrong
# thing.
(
  cd "$PROJ3" || exit 1
  : > .ai-containers/sandbox.local.env.pre-init
  : > ".ai-containers/sandbox.local.env.pre-init.20260101T000000Z"
  : > .ai-containers/runme.sh.pre-migrate
)
for f in sandbox.local.env.pre-init \
         sandbox.local.env.pre-init.20260101T000000Z \
         runme.sh.pre-migrate; do
  if (cd "$PROJ3" && git check-ignore -q ".ai-containers/$f"); then
    pass "git ignores $f"
  else
    fail "git ignores $f"
  fi
done

# PRJ-3: re-init rewrote sandbox.env with SANDBOX_MODE=open and SANDBOX_WORKDIR=..
# — neither is prompted — and dropped every key a user added, with no backup: a
# restricted project silently came back open. The mode and every other key the
# file held are kept; a non-portable workdir moves to sandbox.local.env (the
# loader ignores it in sandbox.env); the old file is backed up and git-ignored.
SBENV3="$PROJ3/.ai-containers/sandbox.env"
sed -i.bak 's/^SANDBOX_MODE=.*/SANDBOX_MODE=restricted/; s/^SANDBOX_WORKDIR=.*/SANDBOX_WORKDIR=@app/' "$SBENV3" && rm -f "$SBENV3.bak"
printf 'SELINUX_LABEL=keep\nPREVIEW_PORTS="3000 8080"\n' >> "$SBENV3"
# Lines the loader accepts with `export` or indentation are kept too (review of batch 4).
printf 'export CONTAINER_NOFILE=4096:4096\n  SHM_NOTE_KEY=1\n' >> "$SBENV3"
# A CRLF line too: it is carried forward AS WRITTEN, CR and all (the loader
# strips one CR when it reads it), not normalised (REPO-12).
printf 'CRLF_NOTE_KEY=2\r\n' >> "$SBENV3"
# A multi-line value, then a key after it: only its `KEY="` line was carried, so
# the value never closed and swallowed the rest (review of REPO-12).
printf 'MULTI_NOTE_KEY="\n  first\n  second\n"\nAFTER_MULTI_KEY=3\n' >> "$SBENV3"
# One in Latin-1: its é is half a letter in UTF-8. The key was dropped, and with bash 5.1 and
# 5.2 the one behind a line that ends so.
printf 'LATIN_NOTE_KEY="caf\351"\nLATIN_END_KEY=caf\351\nAFTER_LATIN_KEY=4\n' >> "$SBENV3"
# Lines that set nothing are not carried, and a last line that has no end is.
printf '\n3_NOTE_KEY=1\nDASH-NOTE_KEY=1\nBARE_NOTE_KEY\nLAST_NOTE_KEY=5' >> "$SBENV3"
reinit_out="$(printf '%s\n\n\n\n\n\n\n\n\n\n\n' "$PROJ3" | LC_ALL="$(p_utf8)" bash "$SCRIPTS/project-init.sh" 2>&1)"
[[ "$reinit_out" == *"SANDBOX_WORKDIR=@app"*"sandbox.local.env"* ]] \
  && pass "  … and the dropped SANDBOX_WORKDIR is named, with where it belongs" || fail "dropped SANDBOX_WORKDIR not reported"
grep -qx 'SANDBOX_MODE=restricted' "$SBENV3" && ! grep -qx 'SANDBOX_MODE=open' "$SBENV3" \
  && pass "re-init keeps sandbox.env's SANDBOX_MODE" || fail "re-init reset SANDBOX_MODE ($(grep '^SANDBOX_MODE' "$SBENV3"))"
grep -qx 'SELINUX_LABEL=keep' "$SBENV3" && grep -qx 'PREVIEW_PORTS="3000 8080"' "$SBENV3" \
  && grep -q 'CONTAINER_NOFILE=4096:4096' "$SBENV3" && grep -q 'SHM_NOTE_KEY=1' "$SBENV3" \
  && pass "re-init keeps keys a user added to sandbox.env" || fail "re-init dropped added keys ($(tr '\n' ';' < "$SBENV3"))"
ml="$(awk '/^MULTI_NOTE_KEY="$/ { p = 1 } p { print } p && /^"$/ { exit }' "$SBENV3")"
[[ "$ml" == $'MULTI_NOTE_KEY="\n  first\n  second\n"' ]] && grep -qx 'AFTER_MULTI_KEY=3' "$SBENV3" \
  && pass "  … a multi-line value whole, and the key after it" \
  || fail "re-init and a multi-line value (got: $(tr '\n' ';' < "$SBENV3"))"
[[ "$(LC_ALL=C grep -a 'LATIN' "$SBENV3")" == $'LATIN_NOTE_KEY="caf\xe9"\nLATIN_END_KEY=caf\xe9\nAFTER_LATIN_KEY=4' ]] && pass "  … a value in Latin-1, and the key after it" \
  || fail "re-init and a value in Latin-1 (got: $(LC_ALL=C grep -a LATIN "$SBENV3" | cat -v | tr '\n' ';'))"
[[ "$(grep -E '^(3_|DASH-|BARE_|LAST_)' "$SBENV3")" == LAST_NOTE_KEY=5 ]] && pass "  … a last line without its end, and none that sets nothing" \
  || fail "re-init and lines that set nothing, or have no end (got: $(grep -E '^(3_|DASH-|BARE_|LAST_)' "$SBENV3" | tr '\n' ';'))"
grep -qx $'CRLF_NOTE_KEY=2\r' "$SBENV3" && pass "  … a CRLF line as written, CR and all" \
  || fail "re-init did not carry the CRLF line verbatim ($(grep CRLF_NOTE_KEY "$SBENV3" | od -c | head -2 | tr '\n' ' '))"
# A non-portable SANDBOX_WORKDIR is NOT moved to sandbox.local.env: sandbox.env is
# committed, and copying its value into the machine-local file would launder what
# a committer wrote into what the loader trusts (security review of 49ca941).
grep -qx 'SANDBOX_WORKDIR=\.\.' "$SBENV3" && ! grep -q '^SANDBOX_WORKDIR=@app' "$SBLOCAL3" \
  && pass "a non-portable SANDBOX_WORKDIR is not carried into sandbox.local.env" || fail "SANDBOX_WORKDIR=@app laundered into sandbox.local.env"
# The earlier re-init above made sandbox.env.pre-init already, so this one is timestamped.
grep -qlx 'SANDBOX_MODE=restricted' "$PROJ3/.ai-containers"/sandbox.env.pre-init* 2>/dev/null \
  && pass "re-init backs up sandbox.env" || fail "no sandbox.env backup on re-init"
# By the inner .gitignore itself: the project's root one ignores all of .ai-containers/
# here, which says nothing for a project that tracks it.
gi_repo="$TMP/gi-check"; rm -rf "$gi_repo"; git init -q "$gi_repo"; cp "$PROJ3/.ai-containers/.gitignore" "$gi_repo/.gitignore"
# PRJ-9: migrate-runme.sh's second-generation backups are *.pre-migrate.<ts>.
for f in sandbox.env.pre-init sandbox.env.pre-init.20260101T000000Z runme.sh.pre-migrate sandbox.local.env.pre-migrate.20260101T000000Z; do
  (cd "$gi_repo" && git check-ignore -q "$f") && pass "the inner .gitignore ignores $f" || fail "the inner .gitignore does not ignore $f"
done

# PRJ-4: a project that TRACKS .ai-containers/ (the documented "version the portable
# config" layout) must not get the ignore rule back on a re-init: it hides every
# file not yet tracked from `git add`. sync-to-projects.sh already checked; init did not.
PROJ4="$TMP/proj/tracked"; mkdir -p "$PROJ4/.ai-containers"; git -C "$PROJ4" init -q
printf 'IMAGE_NAME=tracked-ai-container\n' > "$PROJ4/.ai-containers/sandbox.env"
git -C "$PROJ4" add .ai-containers/sandbox.env
printf '%s\n\n\n\n\n\n\n\n\n\n\n' "$PROJ4" | bash "$SCRIPTS/project-init.sh" >/dev/null 2>&1
! grep -qx '/.ai-containers/' "$PROJ4/.gitignore" 2>/dev/null \
  && pass "init adds no ignore rule to a project that tracks .ai-containers/" \
  || fail "init ignored a tracked .ai-containers/ ($(cat "$PROJ4/.gitignore"))"
# One function, one definition (project-files.sh), which both scripts load:
# it was two copies a test compared (PRJ-4), and both wrote by path (PRJ-10).
defs="$(cd "$SCRIPTS" && grep -l '^ensure_ai_containers_ignored()' project-files.sh project-init.sh sync-to-projects.sh)"
loaded=1
for s in project-init.sh sync-to-projects.sh; do
  # shellcheck disable=SC2016  # matched as text
  grep -qF 'source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/project-files.sh"' "$SCRIPTS/$s" || loaded=0
done
[[ "$defs" == project-files.sh && $loaded -eq 1 ]] \
  && pass "ensure_ai_containers_ignored is defined once, in project-files.sh, which init and sync source" \
  || fail "ensure_ai_containers_ignored is defined once, in project-files.sh, which init and sync source (defined in: $defs)"

# DOC-3: AGENTS.md documents `./project-init.sh /path/to/myproject [optional-name]`,
# but the arguments were ignored, and with no terminal the first prompt's failed
# read ended the script with exit 1 and no output at all. The arguments are now the
# defaults of the path and name prompts, and running out of input says why.
PROJ5="$TMP/proj/byarg"; mkdir -p "$PROJ5"; git -C "$PROJ5" init -q
printf '\n\n\n\n\n\n\n\n\n\n\n' | bash "$SCRIPTS/project-init.sh" "$PROJ5" argname >/dev/null 2>&1
grep -qx 'IMAGE_NAME=argname-ai-container' "$PROJ5/.ai-containers/sandbox.env" 2>/dev/null \
  && pass "project-init.sh takes the path and name from its arguments as defaults" \
  || fail "project-init.sh ignored its arguments ($(cat "$PROJ5/.ai-containers/sandbox.env" 2>/dev/null | head -3 | tr '\n' ';'))"
eof_err="$(bash "$SCRIPTS/project-init.sh" "$TMP/proj/none" x </dev/null 2>&1 >/dev/null)"; eof_rc=$?
[[ "$eof_rc" != 0 && "$eof_err" == *"interactive"* ]] \
  && pass "running out of input fails with a message, not silently" \
  || fail "no-input run (rc=$eof_rc) said: '$eof_err'"

# ── Group picker (step 6) ─────────────────────────────────────────────────────
# The group prompt lists existing groups by number; anything else is a name, and
# a name with no directory is confirmed before it becomes a new group. Each run
# gets its own HOME so the groups on offer are exactly the ones planted here.
#
# run_init <home> <project> <answer...> — path, six defaults (name, image, cpus,
# memory, reservation, swap), then the given answers from the group prompt on,
# then blank lines for whatever follows (group-init menu row 1, extra mounts).
run_init() {
  local home="$1" proj="$2"; shift 2
  mkdir -p "$proj"; git -C "$proj" init -q
  { printf '%s\n\n\n\n\n\n\n' "$proj"; printf '%s\n' "$@"; printf '\n\n\n'; } \
    | HOME="$home" bash "$SCRIPTS/project-init.sh" >"$proj.out" 2>"$proj.err"
}
# The group the launcher will use: sandbox.local.env wins, as load_env_defaults
# reads it first.
group_of() {
  local g; g="$(sed -n 's/^AI_CONTAINER_GROUP=//p' "$1/.ai-containers/sandbox.local.env")"
  [[ -n "$g" ]] || g="$(sed -n 's/^AI_CONTAINER_GROUP=//p' "$1/.ai-containers/sandbox.env")"
  printf '%s' "$g"
}
init_of()  { sed -n 's/^AI_CONTAINER_GROUP_INIT=//p' "$1/.ai-containers/sandbox.local.env"; }
check() {  # $1=label $2=actual $3=expected
  [[ "$2" == "$3" ]] && pass "$1" || fail "$1 (got '$2', want '$3')"
}

G="$TMP/pick"
HG="$TMP/home-groups"
mkdir -p "$HG/.ai-containers/"{default,docs,work,Not_A_Group}
HE="$TMP/home-empty"; mkdir -p "$HE"

run_init "$HE" "$G/fresh" ""
grep -qxF '  1) default (new)' "$G/fresh.out" && pass "picker: missing default is labelled (new)" || fail "picker: missing default is labelled (new)"
check "picker: Enter on a fresh machine → default" "$(group_of "$G/fresh")" "default"
check "picker: new default still bootstraps (from:host)" "$(init_of "$G/fresh")" "from:host"

run_init "$HG" "$G/bynum" "2"
grep -qxF '  1) default' "$G/bynum.out" && grep -qxF '  2) docs' "$G/bynum.out" && grep -qxF '  3) work' "$G/bynum.out" \
  && pass "picker: lists default first, then groups sorted" || fail "picker: lists default first, then groups sorted"
! grep -q 'Not_A_Group' "$G/bynum.out" && pass "picker: invalid dir names are not listed" || fail "picker: invalid dir names are not listed"
! grep -q '(new)' "$G/bynum.out" && pass "picker: existing default is not labelled (new)" || fail "picker: existing default is not labelled (new)"
check "picker: row number selects that group" "$(group_of "$G/bynum")" "docs"
check "picker: existing group needs no bootstrap" "$(init_of "$G/bynum")" ""

# The line after the name is an extra-mount path: had a confirmation prompt been
# shown it would have eaten that line instead, and EXTRA_MOUNTS would be missing.
run_init "$HG" "$G/byname" "work" "$TMP"
check "picker: typed existing name selects it" "$(group_of "$G/byname")" "work"
grep -q '^EXTRA_MOUNTS=' "$G/byname/.ai-containers/sandbox.local.env" \
  && pass "picker: existing name asks no confirmation" || fail "picker: existing name asks no confirmation"

run_init "$HG" "$G/typo" "dcos" "" "2"
check "picker: Enter declines creating a mistyped group" "$(group_of "$G/typo")" "docs"
[[ ! -d "$HG/.ai-containers/dcos" ]] && pass "picker: declined name leaves no directory" || fail "picker: declined name leaves no directory"
[[ "$(grep -cxF '  1) default' "$G/typo.out")" == 2 ]] && pass "picker: list shown again after declining" || fail "picker: list shown again after declining"

run_init "$HG" "$G/newgrp" "newgrp" "y" "1"
check "picker: confirmed new name is used" "$(group_of "$G/newgrp")" "newgrp"
check "picker: new group goes on to bootstrap menu" "$(init_of "$G/newgrp")" "from:default"
grep -q "Group 'newgrp' does not exist yet" "$G/newgrp.out" && pass "picker: bootstrap menu shown for new group" || fail "picker: bootstrap menu shown for new group"
! grep -q 'Not_A_Group' "$G/newgrp.out" && pass "bootstrap menu: invalid dir names are not listed" || fail "bootstrap menu: invalid dir names are not listed"

run_init "$HG" "$G/bad" "Bad Name" "3"
check "picker: invalid name re-prompts" "$(group_of "$G/bad")" "work"
grep -q 'Invalid group' "$G/bad.err" && pass "picker: invalid name reports why" || fail "picker: invalid name reports why"

run_init "$HG" "$G/outofrange" "9" "y"
check "picker: out-of-range number is a (confirmed) name" "$(group_of "$G/outofrange")" "9"

# A group that sorts BEFORE `default`. Every fixture above sorts after it
# (docs, work), so building the list WITHOUT pinning `default` to row 1
# produces byte-identical output and no assertion here notices — while on a
# machine that has an `alpha` group, row 1 becomes `alpha` and Enter, the one
# gesture this picker exists to leave unchanged, silently selects the wrong
# group. Verified: that mutation survived every other case in this file.
HA="$TMP/home-alpha"; mkdir -p "$HA/.ai-containers/"{alpha,default,zulu}
run_init "$HA" "$G/alpha" ""
grep -qxF '  1) default' "$G/alpha.out" \
  && pass "picker: default is row 1 even with a group sorting before it" || fail "picker: default is row 1 even with a group sorting before it"
grep -qxF '  2) alpha' "$G/alpha.out" \
  && pass "picker: the other groups follow default, still sorted" || fail "picker: the other groups follow default, still sorted"
check "picker: Enter still means default, not whatever sorts first" "$(group_of "$G/alpha")" "default"

# The host group, which mounted the real $HOME dot-directories, is gone: typing
# it is refused, saying how to start a group from them, and the picker asks
# again (here Enter: default).
run_init "$HG" "$G/host" "host" "" "$TMP"
check "picker: typed host is refused, and the next answer is taken" "$(group_of "$G/host")" "default"
grep -qF 'from:host' "$G/host.err" \
  && pass "picker: the refusal says to start a group from \$HOME instead" || fail "picker: host refusal ($(head -3 "$G/host.err" | tr '\n' ' '))"
! grep -qs '^AI_CONTAINER_GROUP=host' "$G/host/.ai-containers/sandbox.env" "$G/host/.ai-containers/sandbox.local.env" \
  && pass "picker: host is written nowhere" || fail "picker: host was written ($(grep AI_CONTAINER_GROUP "$G/host/.ai-containers/"sandbox*.env | tr '\n' ' '))"
grep -q '^EXTRA_MOUNTS=' "$G/host/.ai-containers/sandbox.local.env" \
  && pass "picker: the run goes on after the refusal" || fail "picker: the run stopped after the refusal"
! grep -qE '^  [0-9]+\) host' "$G/host.out" && pass "picker: host is not a listed row" || fail "picker: host is not a listed row"
# …not even when a directory of that name is left in ~/.ai-containers: picked, it
# would write a group every launch refuses (review of batch 11).
HH="$TMP/home-hostdir"; mkdir -p "$HH/.ai-containers/"{default,host}
run_init "$HH" "$G/hostdir" ""
! grep -qE '^  [0-9]+\) host' "$G/hostdir.out" && pass "picker: a leftover host directory is not listed" \
  || fail "picker: a leftover host directory is listed ($(grep -E '^  [0-9]+\)' "$G/hostdir.out" | tr '\n' ' '))"


# PRJ-19: `~user` was expanded through getent alone, which macOS does not ship,
# so there `~user/x` stayed as typed. Run here with every command of PATH but
# getent, as a Mac has it. The expected home is bash's own `~root`, never the
# test's HOME: `~name` is the passwd entry's directory.
NG="$TMP/no-getent-bin"; mkdir -p "$NG"
IFS=: read -r -a ng_dirs <<<"$PATH"
for d in "${ng_dirs[@]}"; do
  [[ -d "$d" ]] || continue
  for f in "$d"/*; do
    n="${f##*/}"
    [[ "$n" == getent || -e "$NG/$n" || ! -x "$f" || -d "$f" ]] && continue
    ln -s "$f" "$NG/$n"
  done
done
if PATH="$NG" command -v getent >/dev/null 2>&1; then
  printf 'SCAFFOLD-FAILED: getent is still on the stripped PATH\n'; exit 1
fi
root_home=~root
# shellcheck disable=SC2088  # the tildes are the answers typed, not expanded here
PATH="$NG" run_init "$HG" "$G/tilde" "" '~root/data ~no-such-user-g2/x'
tl="$G/tilde/.ai-containers/sandbox.local.env"
grep -qxF "  $root_home/data" "$tl" \
  && pass "~user: ~root/data is root's home with no getent on PATH (as on macOS)" \
  || fail "~user: ~root/data was not expanded with no getent on PATH ($(grep -A3 '^EXTRA_MOUNTS=' "$tl" | tr '\n' ' '))"
grep -qxF '  ~no-such-user-g2/x' "$tl" \
  && pass "~user: a user that does not exist is left as typed" \
  || fail "~user: ~no-such-user-g2/x was changed ($(grep -A3 '^EXTRA_MOUNTS=' "$tl" | tr '\n' ' '))"
# A name bash cannot tilde-expand (winbind's DOM\user, one that starts with a
# digit) is still looked up where getent is, as it was before PRJ-19; what bash
# reads as a directory (~1, ~+, ~-) is never a user, so ~1 is not uid 1's home.
FG="$TMP/fake-getent"; mkdir -p "$FG"
cat > "$FG/getent" <<'FGEOF'
#!/bin/sh
[ "$1" = passwd ] || exit 2
case "$2" in
  'DOM\user') echo 'DOM\user:x:5000:5000::/home/dom-user:/bin/sh' ;;
  1abc) echo '1abc:x:5001:5001::/home/1abc:/bin/sh' ;;
  1|' 1'|' +1') echo 'daemon:x:1:1::/usr/sbin:/bin/sh' ;;   # glibc reads " 1" as uid 1 too
  -*) echo 'root:x:0:0::/root:/bin/sh' ;;   # an option: getent -s lists every user
  *) exit 2 ;;
esac
FGEOF
chmod +x "$FG/getent"
# shellcheck disable=SC2088  # the tildes are the answers typed, not expanded here
PATH="$FG:$PATH" run_init "$HG" "$G/tilde2" "" '~DOM\user/x ~1abc/y ~1/z ~-sfiles/w ~+x/v'
tl="$G/tilde2/.ai-containers/sandbox.local.env"
grep -qxF '  /home/dom-user/x' "$tl" && grep -qxF '  /home/1abc/y' "$tl" \
  && pass "~user: names bash cannot expand are looked up through getent" \
  || fail "~user: DOM\\user and 1abc through getent ($(grep -A4 '^EXTRA_MOUNTS=' "$tl" | tr '\n' ' '))"
grep -qxF '  ~1/z' "$tl" \
  && pass "~user: ~1 is left as typed, not taken for uid 1" \
  || fail "~user: ~1/z was changed ($(grep -A4 '^EXTRA_MOUNTS=' "$tl" | tr '\n' ' '))"
# A name of blanks and digits is a uid to getent, as glibc's strtoul skips the
# blanks: through expand_path itself, since the mount answers split on blanks.
ep="$(sed -n '/^expand_path() {$/,/^}$/p' "$SCRIPTS/project-init.sh")"
# shellcheck disable=SC2016,SC2088  # the body runs in the child; the tildes are input
ep_got="$(PATH="$FG:$PATH" bash -c "$ep"'; expand_path "$1"; printf "|"; expand_path "$2"' _ '~ 1/x' '~ +1/y')"
[[ "$ep_got" == '~ 1/x|~ +1/y' ]] \
  && pass "~user: blanks before a uid's digits do not make it a user name" \
  || fail "~user: ~ 1/x and ~ +1/y gave '$ep_got'"
grep -qxF '  ~-sfiles/w' "$tl" && grep -qxF '  ~+x/v' "$tl" \
  && pass "~user: a name starting with - or + is left as typed, never handed to getent" \
  || fail "~user: ~-sfiles/w or ~+x/v was changed ($(grep -A6 '^EXTRA_MOUNTS=' "$tl" | tr '\n' ' '))"
# The eval runs nothing: a name holding shell syntax is never evaluated, with
# getent on PATH or not. Each answer would make a file in the directory the
# wizard runs in, if anything ran it.
EV="$TMP/eval-cwd"; mkdir -p "$EV"
# shellcheck disable=SC2016  # the $( ) and backquotes are the answers typed
ev_ans='~a$(>m1)/x ~a`>m2`/x ~a;>m3/x ~a>m4/x ~a|>m5/x'
for pth in "$NG" "$FG:$PATH"; do
  rm -rf "$G/tilde3" "$G/tilde3.out" "$G/tilde3.err"
  ( cd "$EV" && PATH="$pth" run_init "$HG" "$G/tilde3" "" "$ev_ans" )
  tl="$G/tilde3/.ai-containers/sandbox.local.env"
  ev_ok=1
  for t in $ev_ans; do grep -qxF "  $t" "$tl" || ev_ok=0; done
  [[ -z "$(ls -A "$EV")" && $ev_ok -eq 1 ]] \
    && pass "~user: shell syntax after ~ runs nothing and stays as typed (PATH=${pth%%:*})" \
    || fail "~user: shell syntax after ~ (PATH=${pth%%:*}; made: $(ls -A "$EV" | tr '\n' ' '); $(grep -A6 '^EXTRA_MOUNTS=' "$tl" | tr '\n' ' '))"
  rm -f "$EV"/*
done


# PRJ-20: two re-inits in one second wrote one timestamped backup name, the
# second replacing the first. The second is pinned with a `date` that answers it.
DS="$TMP/date-shim"; mkdir -p "$DS"; real_date="$(command -v date)"
printf '#!/bin/sh\nfor a; do [ "$a" = "+%%Y%%m%%dT%%H%%M%%SZ" ] && { echo 20991231T235959Z; exit 0; }; done\nexec "%s" "$@"\n' \
  "$real_date" > "$DS/date"; chmod +x "$DS/date"
ts=20991231T235959Z
B20="$TMP/proj/bk20"; mkdir -p "$B20"; git -C "$B20" init -q
reinit20() { printf '%s\n\n\n\n\n\n\n\n\n\n\n' "$B20" | PATH="$DS:$PATH" bash "$SCRIPTS/project-init.sh" >"$TMP/bk20.out" 2>&1; }
reinit20
for m in A B C; do
  printf 'MARK=%s\n' "$m" >> "$B20/.ai-containers/sandbox.local.env"
  printf 'MARK_%s=1\n' "$m" >> "$B20/.ai-containers/sandbox.env"
  reinit20 || fail "PRJ-20: re-init $m failed ($(tail -3 "$TMP/bk20.out" | tr '\n' ' '))"
done
d20="$B20/.ai-containers"
# As project-init.sh prints it: `cd … && pwd`, so a TMPDIR spelled with /./ is not.
d20p="$(cd "$d20" && pwd)"
[[ "$(grep -h '^MARK=' "$d20/sandbox.local.env.pre-init")" == MARK=A \
   && "$(grep -h '^MARK=' "$d20/sandbox.local.env.pre-init.$ts")" == MARK=B \
   && "$(grep -h '^MARK=' "$d20/sandbox.local.env.pre-init.$ts.2")" == MARK=C ]] \
  && pass "PRJ-20: three re-inits in one second keep three sandbox.local.env backups" \
  || fail "PRJ-20: sandbox.local.env backups in one second ($(cd "$d20" && grep -H '^MARK=' sandbox.local.env.pre-init* | tr '\n' ' '))"
! grep -q MARK_B "$d20/sandbox.env.pre-init" && grep -q MARK_B "$d20/sandbox.env.pre-init.$ts" \
   && ! grep -q MARK_C "$d20/sandbox.env.pre-init.$ts" && grep -q MARK_C "$d20/sandbox.env.pre-init.$ts.2" \
  && pass "PRJ-20: … and three sandbox.env backups" \
  || fail "PRJ-20: sandbox.env backups in one second ($(cd "$d20" && printf '%s ' *pre-init*))"
# Every name taken: refused before anything is written, not half way through.
for f in sandbox.env sandbox.local.env; do
  for (( n = 3; n <= 99; n++ )); do : > "$d20/$f.pre-init.$ts.$n"; done
  printf '# PRJ-20 marker\n' >> "$d20/sandbox.sh"
  before="$(cd "$d20" && cksum sandbox.env sandbox.local.env sandbox.conf sandbox.sh runme.sh)"
  printf '%s\n\n\n\n\n\n\n\n\n\n\n' "$B20" | PATH="$DS:$PATH" bash "$SCRIPTS/project-init.sh" >"$TMP/bk20.out" 2>&1; rc=$?
  after="$(cd "$d20" && cksum sandbox.env sandbox.local.env sandbox.conf sandbox.sh runme.sh)"
  [[ $rc -ne 0 ]] && grep -qF "no free backup name for $d20p/$f" "$TMP/bk20.out" && [[ "$before" == "$after" ]] \
    && pass "PRJ-20: with every $f backup name taken, re-init refuses and writes nothing" \
    || fail "PRJ-20: every $f backup name taken (rc=$rc, changed=$([[ "$before" == "$after" ]] && echo no || echo yes)): $(tail -3 "$TMP/bk20.out" | tr '\n' ' ')"
  rm -f "$d20/$f.pre-init.$ts".?? "$d20/$f.pre-init.$ts".?
  sed -i.bak '/^# PRJ-20 marker$/d' "$d20/sandbox.sh" && rm -f "$d20/sandbox.sh.bak"
done

# PRJ-24: a re-init stopped after it had rewritten the shared files and
# sandbox.conf, and even sandbox.env: with no temporary directory, with an env
# file it cannot read, with its input ending at the launcher's Overwrite?. Each
# now stops before the first change to the project. "Cannot read" is a file over
# the 16 MiB read, which root cannot read either.
snap24() { (cd "$d20" && cksum sandbox.env sandbox.local.env sandbox.conf sandbox.sh runme.sh 2>&1; ls -A | LC_ALL=C sort); }
ans24() { printf '%s' "$B20"; for (( i = 0; i < $1; i++ )); do printf '\n'; done; }
# try24 WHAT ANSWERS-NEWLINES EXPECTED [ENV…] — one re-init, which must stop
# with EXPECTED and change nothing.
try24() {
  local what="$1" nl="$2" want="$3" before after; shift 3
  printf '# PRJ-24 marker\n' >> "$d20/sandbox.sh"
  before="$(snap24)"
  ans24 "$nl" | env "$@" PATH="$DS:$PATH" bash "$SCRIPTS/project-init.sh" >"$TMP/p24.out" 2>&1; rc=$?
  after="$(snap24)"
  [[ $rc -ne 0 ]] && grep -qxF -- "$want" "$TMP/p24.out" && [[ "$before" == "$after" ]] \
    && pass "PRJ-24: $what stops the re-init before it changes anything" \
    || fail "PRJ-24: $what (rc=$rc, changed=$([[ "$before" == "$after" ]] && echo no || echo yes)): $(tail -4 "$TMP/p24.out" | tr '\n' ' ')"
  sed -i.bak '/^# PRJ-24 marker$/d' "$d20/sandbox.sh" && rm -f "$d20/sandbox.sh.bak"
}
# As bash hands a function on: a mktemp that fails, which a TMPDIR that is not there does not bring
# about on a Mac (TST-78), and one that says nothing, and that all is well.
try24 "no temporary directory" 10 'ERROR: mktemp -d failed' 'BASH_FUNC_mktemp%%=() { return 1; }'
try24 "a mktemp that says nothing" 10 'ERROR: mktemp -d failed' 'BASH_FUNC_mktemp%%=() { :; }'
try24 "input that ends at Overwrite?" 9 \
  'ERROR: project-init.sh is interactive, and its input ended at: overwriting runme.sh'
for f in sandbox.env sandbox.local.env; do
  cp "$d20/$f" "$TMP/p24.keep"
  head -c 16777217 /dev/zero | tr '\0' '#' > "$d20/$f"
  try24 "a $f it cannot read" 10 "ERROR: cannot read $d20p/$f to back it up; fix its permissions and re-run."
  cp "$TMP/p24.keep" "$d20/$f"
done
# sandbox.local.env may hold a token: its backup and its replacement keep its
# mode, and sandbox.env's keep sandbox.env's.
chmod 600 "$d20/sandbox.local.env"; chmod 640 "$d20/sandbox.env"
ans24 10 | PATH="$DS:$PATH" bash "$SCRIPTS/project-init.sh" >"$TMP/p24m.out" 2>&1; rc=$?
perm24() { ls -lnd "$1" | cut -c2-10; }
[[ $rc -eq 0 && "$(perm24 "$d20/sandbox.local.env")" == rw------- && "$(perm24 "$d20/sandbox.local.env.pre-init.$ts.2")" == rw------- \
   && "$(perm24 "$d20/sandbox.env")" == rw-r----- && "$(perm24 "$d20/sandbox.env.pre-init.$ts.2")" == rw-r----- ]] \
  && pass "a re-init's backups and new env files keep the old files' modes" \
  || fail "a re-init's backups and new env files keep the old files' modes (rc=$rc): $(cd "$d20" && ls -ln sandbox*.env* | tr '\n' ' ')"
# A sandbox.local.env that appears while the re-init runs (here: made by the
# `mktemp -u` of its first write) ended it at `${local_backup:?}`, half done.
# The env files are looked at once, before the first write.
RS="$TMP/race-shim"; mkdir -p "$RS"
printf '#!/bin/sh\nif [ "$1" = -u ] && [ ! -e "$RACE_MARK" ]; then : > "$RACE_MARK"; printf "X=late\\n" > "$RACE_FILE"; fi\nexec "%s" "$@"\n' \
  "$(command -v mktemp)" > "$RS/mktemp"; chmod +x "$RS/mktemp"
P24="$TMP/proj/race24"; mkdir -p "$P24"; git -C "$P24" init -q
printf '%s\n\n\n\n\n\n\n\n\n\n' "$P24" \
  | RACE_FILE="$P24/.ai-containers/sandbox.local.env" RACE_MARK="$TMP/race24.done" PATH="$RS:$PATH" \
    bash "$SCRIPTS/project-init.sh" >"$TMP/race24.out" 2>&1; rc=$?
[[ $rc -eq 0 && -e "$TMP/race24.done" ]] && grep -qF 'Registered' "$TMP/race24.out" \
  && pass "PRJ-24: a sandbox.local.env that appears during an init does not end it half done" \
  || fail "PRJ-24: a sandbox.local.env that appears during an init (rc=$rc, raced=$([[ -e "$TMP/race24.done" ]] && echo yes || echo no)): $(tail -4 "$TMP/race24.out" | tr '\n' ' ')"

# PRJ-33: $HOME as the project path made its .ai-containers the groups root, and
# init wrote the engine, the env files and the fragment directories into it,
# where group.sh listed them as groups. Refused, as project.sh rm and mv refuse
# it, before anything is written; so is a path inside ~/.ai-containers.
mkdir -p "$HOME/.ai-containers/default"
for p33 in "$HOME" "$HOME/.ai-containers/default"; do
  out33="$(printf '%s\n\n\n\n\n\n\n\n\n\n' "$p33" | bash "$SCRIPTS/project-init.sh" 2>&1)"; rc33=$?
  [[ "$rc33" -ne 0 && "$out33" == *"lies in $HOME/.ai-containers"* \
     && ! -e "$HOME/.ai-containers/sandbox.sh" && ! -e "$HOME/.ai-containers/default/.ai-containers" ]] \
    && pass "PRJ-33: init refuses $p33, whose setup would be, hold or lie in ~/.ai-containers, before writing" \
    || fail "PRJ-33: init of $p33 (rc=$rc33; $(printf '%s' "$out33" | grep -E 'ERROR|Registered' | head -2 | tr '\n' ' '))"
done

# … and the other shapes of it (the review of the fix): a HOME with no
# ~/.ai-containers yet, a HOME inside the project's .ai-containers, and an
# engine that is itself the project's .ai-containers.
H33="$TMP/h33"; mkdir -p "$H33"
out33="$(printf '%s\n\n\n\n\n\n\n\n\n\n' "$H33" | HOME="$H33" bash "$SCRIPTS/project-init.sh" 2>&1)"; rc33=$?
[[ "$rc33" -ne 0 && "$out33" == *"lies in $H33/.ai-containers"* && ! -e "$H33/.ai-containers/sandbox.sh" ]] \
  && pass "PRJ-33: … a HOME with no ~/.ai-containers yet" \
  || fail "PRJ-33: a HOME with no ~/.ai-containers (rc=$rc33; $(printf '%s' "$out33" | grep -E 'ERROR|Registered' | head -2 | tr '\n' ' '))"
P33="$TMP/p33"; mkdir -p "$P33/.ai-containers/home"
out33="$(printf '%s\n\n\n\n\n\n\n\n\n\n' "$P33" | HOME="$P33/.ai-containers/home" bash "$SCRIPTS/project-init.sh" 2>&1)"; rc33=$?
[[ "$rc33" -ne 0 && "$out33" == *"is, holds or lies in"* && ! -e "$P33/.ai-containers/sandbox.sh" ]] \
  && pass "PRJ-33: … a HOME inside the project's .ai-containers" \
  || fail "PRJ-33: a HOME inside the project's .ai-containers (rc=$rc33; $(printf '%s' "$out33" | grep -E 'ERROR|Registered' | head -2 | tr '\n' ' '))"
E33n="$TMP/e33n"; mkdir -p "$E33n/.ai-containers"; cp -a "$SCRIPTS" "$E33n/.ai-containers/engine"
out33="$(printf '%s\n\n\n\n\n\n\n\n\n\n' "$E33n" | bash "$E33n/.ai-containers/engine/project-init.sh" 2>&1)"; rc33=$?
[[ "$rc33" -ne 0 && "$out33" == *"holds this engine"* && ! -e "$E33n/.ai-containers/runme.sh" ]] \
  && pass "PRJ-33: … an engine inside the project's .ai-containers" \
  || fail "PRJ-33: an engine inside the project's .ai-containers (rc=$rc33; $(printf '%s' "$out33" | grep -E 'ERROR|Registered' | head -2 | tr '\n' ' '))"
E33="$TMP/e33"; mkdir -p "$E33"; cp -a "$SCRIPTS" "$E33/.ai-containers"
out33="$(printf '%s\n\n\n\n\n\n\n\n\n\n' "$E33" | bash "$E33/.ai-containers/project-init.sh" 2>&1)"; rc33=$?
[[ "$rc33" -ne 0 && "$out33" == *"holds this engine"* && ! -e "$E33/.ai-containers/runme.sh" ]] \
  && pass "PRJ-33: … an engine that is the project's own .ai-containers" \
  || fail "PRJ-33: the engine as the project's .ai-containers (rc=$rc33; $(printf '%s' "$out33" | grep -E 'ERROR|Registered' | head -2 | tr '\n' ' '))"

# PRJ-34: a projects.conf saved without a final newline had the new project's
# path glued onto its last line, and both stopped being registered.
P34="$TMP/proj34"; mkdir -p "$P34"; git -C "$P34" init -q 2>/dev/null
cp "$SCRIPTS/projects.conf" "$TMP/projects.conf.34" 2>/dev/null || : > "$TMP/projects.conf.34"
printf '%s' "$TMP/old34" > "$SCRIPTS/projects.conf"
printf '%s\n\n\n\n\n\n\n\n\n\n' "$P34" | bash "$SCRIPTS/project-init.sh" >/dev/null 2>&1; rc34=$?
# As init registers it: the path cd reaches, which drops a /./ in TMPDIR.
[[ "$rc34" -eq 0 && "$(cat "$SCRIPTS/projects.conf")" == "$TMP/old34"$'\n'"$(cd "$P34" && pwd)" ]] \
  && pass "PRJ-34: init registers on a line of its own after a last line with no newline" \
  || fail "PRJ-34: projects.conf after init (rc=$rc34): $(cat -e "$SCRIPTS/projects.conf" | tr '\n' '|')"
# … and after one that has its newline, with no blank line between (TST-75).
P34b="$TMP/proj34b"; mkdir -p "$P34b"; git -C "$P34b" init -q 2>/dev/null
printf '%s\n' "$TMP/old34" > "$SCRIPTS/projects.conf"
printf '%s\n\n\n\n\n\n\n\n\n\n' "$P34b" | bash "$SCRIPTS/project-init.sh" >/dev/null 2>&1; rc34=$?
[[ "$rc34" -eq 0 && "$(cat "$SCRIPTS/projects.conf")" == "$TMP/old34"$'\n'"$(cd "$P34b" && pwd)" ]] \
  && pass "PRJ-34: … and on the next line after a last line with its newline, no blank line between (TST-75)" \
  || fail "PRJ-34: projects.conf after init, its last line ending in a newline (rc=$rc34): $(cat -e "$SCRIPTS/projects.conf" | tr '\n' '|')"
cp "$TMP/projects.conf.34" "$SCRIPTS/projects.conf"

# PRJ-35: the wizard took the seed image's name, which every load of sandbox.env
# then ignored with a WARNING, leaving the project on the default image. It
# takes exactly the names env_value_portable IMAGE_NAME takes.
v35="$(bash -c 'source "$1/project-init.sh" >/dev/null 2>&1
  for n in ai-containers-seed ai-containers-seed:latest myseed myseed:1 proj-ai-container app:2 reg.example; do
    if valid_image_name "$n"; then printf "%s=y " "$n"; else printf "%s=n " "$n"; fi
  done' _ "$SCRIPTS" < /dev/null)"
# With REPO_SEED_IMAGE too, however it is spelled: a tag, a digest, docker.io's
# own prefixes, a registry with a port (TST-75: a tagged one was untested).
bad35=""; v35t=""
for seed35 in myseed myseed:v2 docker.io/library/myseed:v2 reg.example:5000/myseed MySeed@sha256:0123; do
  c35="$(REPO_SEED_IMAGE="$seed35" bash -c 'source "$1/sandbox-common.sh" >/dev/null 2>&1
    for n in ai-containers-seed ai-containers-seed:latest myseed myseed:1 proj-ai-container app:2 reg.example; do
      if env_value_portable IMAGE_NAME "$n"; then printf "%s=y " "$n"; else printf "%s=n " "$n"; fi
    done' _ "$SCRIPTS" < /dev/null)"
  v35b="$(REPO_SEED_IMAGE="$seed35" bash -c 'source "$1/project-init.sh" >/dev/null 2>&1
    for n in ai-containers-seed ai-containers-seed:latest myseed myseed:1 proj-ai-container app:2 reg.example; do
      if valid_image_name "$n"; then printf "%s=y " "$n"; else printf "%s=n " "$n"; fi
    done' _ "$SCRIPTS" < /dev/null)"
  [[ "$v35b" == "$c35" ]] || bad35+="REPO_SEED_IMAGE=$seed35: wizard $v35b, loader $c35; "
  [[ "$seed35" != myseed:v2 ]] || v35t="$v35b"
done
[[ "$v35" == *"ai-containers-seed=n ai-containers-seed:latest=n "* && "$v35" == *"proj-ai-container=y app:2=y "* \
   && -z "$bad35" && "$v35t" == *"myseed=n myseed:1=n "* ]] \
  && pass "PRJ-35: the wizard refuses the seed image's name, as the loader does (with REPO_SEED_IMAGE too, however spelled)" \
  || fail "PRJ-35: valid_image_name and env_value_portable disagree (wizard: $v35; ${bad35}wizard, REPO_SEED_IMAGE=myseed:v2: $v35t)"

# init_dest_refused refuses only saying why: a path it cannot enter (the wizard
# has entered it a moment before) is no refusal of its own, and it prints
# nothing (TST-75).
# In an if: project-init.sh sets -e, which a bare call failing would end on.
o33="$(bash -c 'source "$1/project-init.sh" >/dev/null 2>&1
  if init_dest_refused "$2" 2>&1; then echo rc=0; else echo "rc=$?"; fi' \
  _ "$SCRIPTS" "$TMP/no-such-dir33" < /dev/null)"
[[ "$o33" == "rc=1" ]] \
  && pass "PRJ-33: init_dest_refused never refuses in silence: a path it cannot enter is not its refusal (TST-75)" \
  || fail "PRJ-33: init_dest_refused on a path it cannot enter (got: $o33)"

[[ "$fails" -eq 0 ]] && { echo "ALL PASS"; exit 0; } || { echo "$fails FAILED"; exit 1; }
