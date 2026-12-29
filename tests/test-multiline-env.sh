#!/usr/bin/env bash
# Tests multiline-env.sh — the converter that rewrites one-line lists in a
# project's sandbox.local.env one entry per line.
#
# What it must never do is the thing that makes a converter worse than no
# converter: change what the launcher reads. So every case that writes reads the
# result back with the REAL loader, and the refusal cases check the file is left
# byte-for-byte alone — above all for a project whose own engine copy predates
# multi-line values, where a converted list would load as a bare `"`.
#
# Hermetic: throwaway project dirs, an isolated projects.conf, empty stdin.
set -uo pipefail
unset VAULT_PATH SPECS_PATH DOCS_PATH ARCHITECTURE_REPO_PATH EXTRA_MOUNTS REPOS SANDBOX_ENV_FILE SANDBOX_WORKDIR

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# Layout-tolerant: upstream keeps the engine at the repo root, mgd-ai-containers in base/.
ENGINE_DIR="$REPO_DIR"
[[ -f "$ENGINE_DIR/multiline-env.sh" ]] || ENGINE_DIR="$REPO_DIR/base"
fails=0
pass() { printf 'PASS: %s\n' "$1"; }
fail() { printf 'FAIL: %s\n' "$1"; fails=$((fails + 1)); }

# shellcheck source=portability.sh
source "$(dirname "${BASH_SOURCE[0]}")/portability.sh"

TMP="$(mktemp -d)" || { printf 'SCAFFOLD-FAILED: mktemp -d\n'; exit 1; }; TMP_OWNER="$BASHPID"
# convert forks through p_timeout, and a forked child inherits this trap: confined
# to this process, a child's exit cannot remove the fixture (test-exit-trap-ownership.sh).
trap '[[ "$BASHPID" == "$TMP_OWNER" ]] && rm -rf "$TMP"' EXIT

bash -n "$ENGINE_DIR/multiline-env.sh" && pass "multiline-env.sh bash -n" || fail "multiline-env.sh bash -n"

# convert [ARG…] — one run of multiline-env.sh, bounded by p_timeout: sets out
# (stdout and stderr) and rc. Called as a command, never in `$(…)`, so that a run
# past the bound ends this test: SCAFFOLD-FAILED, never FAIL, because under
# tests/falsify/run.sh a FAIL: line is a kill, and a damaged read loop that never
# ends has failed no assertion (tests/test-bash-dialect-lint.sh records why).
# CONVERT_FSIZE is the run's `ulimit -f`, set in the run alone: p_timeout's own
# flag file keeps the caller's.
convert() {
  out="$(p_timeout 60 bash -c '
      [[ -z "$1" ]] || { trap "" XFSZ; ulimit -f "$1"; }
      shift; exec bash "$@"' \
    _ "${CONVERT_FSIZE:-}" "$ENGINE_DIR/multiline-env.sh" "$@" </dev/null 2>&1)"; rc=$?
  if (( rc == 124 || rc == 125 )); then
    printf 'SCAFFOLD-FAILED: a multiline-env.sh run passed 60 s or could not be bounded (%s): %s\n' "$rc" "$out"; exit 1
  fi
}
# ends LABEL STATUS COUNTS — the last run exited STATUS and its summary reads
# `Done. COUNTS`. The status is what a caller of the script reads: a skip is no
# failure, a refusal is one (feature-gaps review GAP-2, multiline-env.sh).
ends() {
  local got; got="$(grep -a '^Done\. ' <<<"$out")"
  if [[ "$rc" == "$2" && "$got" == "Done. $3" ]]; then pass "$1"
  else fail "$1 — want status $2 and 'Done. $3', got status $rc and '${got:-no summary}'"; fi
}

# read_back <env-file> — what the real loader sets for every key the fixture uses.
# A list is compared as its ENTRIES: every consumer splits it on whitespace, so
# the double space in the fixture below and the single one the converter writes
# are the same list. Every other key is compared exactly.
read_back() {
  bash -c '
    eval "$(sed -n "/^[A-Za-z_][A-Za-z0-9_]*() *{/,/^}/p" "$1")"
    unset EXTRA_MOUNTS REPOS PREVIEW_PORTS SANDBOX_MODE CONTAINER_CPUS
    load_env_defaults "$2" local
    for k in EXTRA_MOUNTS REPOS PREVIEW_PORTS; do
      read -r -a e <<<"${!k-unset}"; printf "%s=[%s]\n" "$k" "${e[*]}"
    done
    for k in SANDBOX_MODE CONTAINER_CPUS; do printf "%s=[%s]\n" "$k" "${!k-unset}"; done
  ' _ "$ENGINE_DIR/sandbox-common.sh" "$1"
}

# new_project <name> — a project whose .ai-containers/ carries the CURRENT loader.
new_project() {
  local p="$TMP/$1"
  mkdir -p "$p/.ai-containers"
  cp "$ENGINE_DIR/sandbox-common.sh" "$p/.ai-containers/sandbox-common.sh"
  printf '%s' "$p"
}

FIXTURE='# sandbox.local.env — a hand comment that must survive
SANDBOX_MODE=discovery
EXTRA_MOUNTS="/a:ro  /b /c:ro"
export REPOS="docs:ro cluster:ro"
PREVIEW_PORTS="4000:4000"
CONTAINER_CPUS=2
'

# ── Converts, and the launcher reads exactly what it read before ───────────────
P1="$(new_project one)"; F1="$P1/.ai-containers/sandbox.local.env"
printf '%s' "$FIXTURE" > "$F1"
want_values="$(read_back "$F1")"
convert "$P1"; out1="$out"

want_file='# sandbox.local.env — a hand comment that must survive
SANDBOX_MODE=discovery
EXTRA_MOUNTS="
  /a:ro
  /b
  /c:ro
"
export REPOS="
  docs:ro
  cluster:ro
"
PREVIEW_PORTS="4000:4000"
CONTAINER_CPUS=2'
[[ "$(cat "$F1")" == "$want_file" ]] \
  && pass "lists of two or more go one per line; every other line is kept as it was" \
  || fail "lists of two or more go one per line — got:
$(cat "$F1")"
[[ "$(read_back "$F1")" == "$want_values" ]] \
  && pass "the loader reads the converted file back to the same values" \
  || fail "the loader reads the converted file back to the same values — want:
$want_values
got:
$(read_back "$F1")"
[[ "$(cat "$F1.pre-multiline" 2>/dev/null)" == "$(printf '%s' "$FIXTURE")" ]] \
  && pass "the old file is backed up as sandbox.local.env.pre-multiline" || fail "the old file is backed up as sandbox.local.env.pre-multiline"
grep -q 'Converted: 1' <<<"$out1" && pass "the summary counts the conversion" || fail "the summary counts the conversion — got: $out1"
ends "a conversion exits 0" 0 "Converted: 1  Skipped: 0  Failed: 0"
[[ "$out1" != *"(dry-run"* ]] && pass "a real run does not say it was a dry run" \
  || fail "a real run does not say it was a dry run — got: $out1"

# ── Idempotent: a second run finds nothing to do and writes no second backup ────
before_second="$(cat "$F1")"
convert "$P1"; out1b="$out"
[[ "$(cat "$F1")" == "$before_second" ]] && grep -q 'SKIP' <<<"$out1b" \
  && pass "a second run changes nothing" || fail "a second run changes nothing — got: $out1b"
n_backups="$(find "$P1/.ai-containers" -name 'sandbox.local.env.pre-multiline*' | wc -l | tr -d ' ')"
[[ "$n_backups" == 1 ]] && pass "a second run writes no second backup" || fail "a second run writes no second backup (found $n_backups)"

# ── An existing backup is never overwritten ─────────────────────────────────────
P2="$(new_project two)"; F2="$P2/.ai-containers/sandbox.local.env"
printf '%s' "$FIXTURE" > "$F2"
printf 'the first backup\n' > "$F2.pre-multiline"
convert "$P2"
[[ "$(cat "$F2.pre-multiline")" == 'the first backup' ]] \
  && pass "an existing backup is not overwritten" || fail "an existing backup is not overwritten"
n_backups2="$(find "$P2/.ai-containers" -name 'sandbox.local.env.pre-multiline.*' | wc -l | tr -d ' ')"
[[ "$n_backups2" == 1 ]] && pass "the new backup takes a timestamped name instead" || fail "the new backup takes a timestamped name instead (found $n_backups2)"

# ── --dry-run writes nothing ────────────────────────────────────────────────────
P3="$(new_project three)"; F3="$P3/.ai-containers/sandbox.local.env"
printf '%s' "$FIXTURE" > "$F3"
convert --dry-run "$P3"; out3="$out"
[[ "$(cat "$F3")" == "$(printf '%s' "$FIXTURE")" && ! -e "$F3.pre-multiline" ]] \
  && pass "--dry-run leaves the file and writes no backup" || fail "--dry-run leaves the file and writes no backup"
grep -q '^    +  /b$' <<<"$out3" && pass "--dry-run shows the change as a diff" || fail "--dry-run shows the change as a diff — got: $out3"
ends "a dry run that would convert exits 0, the project counted as converted" 0 "Converted: 1  Skipped: 0  Failed: 0"
grep -qxF '(dry-run: nothing was written)' <<<"$out3" && pass "a dry run says that nothing was written" \
  || fail "a dry run says that nothing was written — got: $out3"

# ── An engine copy that cannot read a multi-line value is left alone ────────────
# The loader as it was before multi-line values: one line, one assignment.
P4="$TMP/four"; mkdir -p "$P4/.ai-containers"; F4="$P4/.ai-containers/sandbox.local.env"
cat > "$P4/.ai-containers/sandbox-common.sh" <<'EOF'
env_key_denied() {
  return 1
}
load_env_defaults() {
  local file="$1" line key val
  while IFS= read -r line || [[ -n "$line" ]]; do
    [[ "$line" == *=* ]] || continue
    key="${line%%=*}"; val="${line#*=}"
    [[ "$key" =~ ^[A-Za-z_][A-Za-z0-9_]*$ ]] || continue
    if [[ ${#val} -ge 2 && "$val" == '"'*'"' ]]; then val="${val:1:${#val}-2}"; fi
    [[ -n "${!key+x}" ]] && continue
    printf -v "$key" '%s' "$val"; export "$key"
  done < "$file"
}
EOF
printf '%s' "$FIXTURE" > "$F4"
convert "$P4"; out4="$out"
[[ "$(cat "$F4")" == "$(printf '%s' "$FIXTURE")" && ! -e "$F4.pre-multiline" ]] \
  && pass "a project whose loader predates multi-line values is left unchanged" \
  || fail "a project whose loader predates multi-line values is left unchanged"
grep -q 'sync-to-projects' <<<"$out4" && pass "and the skip says to sync first" || fail "and the skip says to sync first — got: $out4"
ends "… and exits 0: an old engine copy is a skip, not a failure" 0 "Converted: 0  Skipped: 1  Failed: 0"

# ── A conversion that would read back differently is refused ────────────────────
# An entry starting with `#` is part of a one-line value, but on a line of its own
# it is a comment the loader skips. The read-back check is what catches that.
P9="$(new_project nine)"; F9="$P9/.ai-containers/sandbox.local.env"
printf 'EXTRA_MOUNTS="/a #b"\n' > "$F9"
convert "$P9"; out9="$out"
[[ "$(cat "$F9")" == 'EXTRA_MOUNTS="/a #b"' && ! -e "$F9.pre-multiline" ]] && grep -q 'would not read back' <<<"$out9" \
  && pass "a conversion that would read back differently is refused" || fail "a conversion that would read back differently is refused — got: $out9"
ends "… and the run exits 1, the project counted as failed" 1 "Converted: 0  Skipped: 0  Failed: 1"

# ── Only sandbox.local.env: the shared sandbox.env is never touched ─────────────
P5="$(new_project five)"
printf 'PREVIEW_PORTS="4000:4000 4001:4001"\n' > "$P5/.ai-containers/sandbox.env"
printf 'REPOS="a:ro b:ro"\n' > "$P5/.ai-containers/sandbox.local.env"
convert "$P5"
[[ "$(cat "$P5/.ai-containers/sandbox.env")" == 'PREVIEW_PORTS="4000:4000 4001:4001"' ]] \
  && pass "the portable sandbox.env is not converted" || fail "the portable sandbox.env is not converted"

# ── Nothing to convert, and no file at all ──────────────────────────────────────
P6="$(new_project six)"; F6="$P6/.ai-containers/sandbox.local.env"
printf 'REPOS="docs:ro"\nSANDBOX_MODE=open\n' > "$F6"
convert "$P6"; out6="$out"
[[ "$(cat "$F6")" == "$(printf 'REPOS="docs:ro"\nSANDBOX_MODE=open')" && ! -e "$F6.pre-multiline" ]] && grep -q SKIP <<<"$out6" \
  && pass "a one-entry list is left on one line" || fail "a one-entry list is left on one line — got: $out6"
ends "… and the run exits 0, the project skipped" 0 "Converted: 0  Skipped: 1  Failed: 0"
P7="$(new_project seven)"
convert "$P7"; out7="$out"
grep -q 'SKIP' <<<"$out7" && pass "a project with no sandbox.local.env is skipped" || fail "a project with no sandbox.local.env is skipped"
ends "… and the run exits 0" 0 "Converted: 0  Skipped: 1  Failed: 0"

# ── Nothing is written through a symbolic link ──────────────────────────────────
# .ai-containers/ is inside the project, where an agent may be able to plant a link;
# this runs on the host, so following one would overwrite a host file of its choice.
P10="$(new_project ten)"; F10="$P10/.ai-containers/sandbox.local.env"
printf '%s' "$FIXTURE" > "$TMP/elsewhere.env"
ln -s "$TMP/elsewhere.env" "$F10"
convert "$P10"; out10="$out"
[[ "$(cat "$TMP/elsewhere.env")" == "$(printf '%s' "$FIXTURE")" && -L "$F10" ]] && grep -q 'symbolic link' <<<"$out10" \
  && pass "a sandbox.local.env that is a link is not written through" || fail "a sandbox.local.env that is a link is not written through — got: $out10"
ends "… and the run exits 0, the project skipped" 0 "Converted: 0  Skipped: 1  Failed: 0"

P11="$(new_project eleven)"; F11="$P11/.ai-containers/sandbox.local.env"
printf '%s' "$FIXTURE" > "$F11"
ln -s "$TMP/planted-dangling" "$F11.pre-multiline"
printf 'precious\n' > "$TMP/planted-existing"
convert "$P11"
[[ ! -e "$TMP/planted-dangling" ]] \
  && pass "a dangling link at the backup name is not written through" || fail "a dangling link at the backup name is not written through"
grep -qx '  /b' "$F11" && pass "and the conversion still happens, with a timestamped backup" || fail "and the conversion still happens, with a timestamped backup"
P12="$(new_project twelve)"; F12="$P12/.ai-containers/sandbox.local.env"
printf '%s' "$FIXTURE" > "$F12"
ln -s "$TMP/planted-existing" "$F12.pre-multiline"
convert "$P12"
[[ "$(cat "$TMP/planted-existing")" == precious ]] \
  && pass "a link to an existing file at the backup name is not written through" || fail "a link to an existing file at the backup name is not written through"

# ── The backup is as private as the file: sandbox.local.env may hold a token ─────
P13="$(new_project thirteen)"; F13="$P13/.ai-containers/sandbox.local.env"
printf '%s' "$FIXTURE" > "$F13"; chmod 600 "$F13"
um13="$(umask)"; umask 022; convert "$P13"; umask "$um13"
mode13="$(ls -l "$F13.pre-multiline" 2>/dev/null | cut -c1-10)"
[[ "$mode13" == -rw------- ]] && pass "the backup of a 0600 file is not readable by others" \
  || fail "the backup of a 0600 file is not readable by others (got: $mode13)"

# ── A write that fails is an error, never a success ──────────────────────────────
# Root writes a 0400 file anyway, so this needs an unprivileged run.
if [[ "$(id -u)" != 0 ]]; then
  P14="$(new_project fourteen)"; F14="$P14/.ai-containers/sandbox.local.env"
  printf '%s' "$FIXTURE" > "$F14"; chmod 400 "$F14"
  convert "$P14"; out14="$out"; rc14=$rc
  chmod 600 "$F14"
  [[ "$rc14" != 0 ]] && grep -q 'ERROR' <<<"$out14" && grep -q 'Converted: 0' <<<"$out14" \
    && pass "a file that cannot be written is reported as an error, and the run fails" \
    || fail "a file that cannot be written is reported as an error (rc=$rc14): $out14"
  n14="$(find "$P14/.ai-containers" -name 'sandbox.local.env.pre-multiline*' | wc -l | tr -d ' ')"
  [[ "$n14" == 0 ]] && pass "and it leaves no backup behind" || fail "and it leaves no backup behind (found $n14)"
else
  pass "a file that cannot be written is reported as an error — skipped as root"
fi

# ── A backup name already taken twice over is refused, never written through ─────
# A `date` shim pins the timestamped name, so the second name is taken too: by a
# dangling link, which only noclobber or a check before writing stops.
P15="$(new_project fifteen)"; F15="$P15/.ai-containers/sandbox.local.env"
printf '%s' "$FIXTURE" > "$F15"
printf 'first\n' > "$F15.pre-multiline"
ln -s "$TMP/planted-15" "$F15.pre-multiline.20260101T000000Z"
mkdir -p "$TMP/shim15"; printf '#!/bin/sh\necho 20260101T000000Z\n' > "$TMP/shim15/date"; chmod +x "$TMP/shim15/date"
PATH="$TMP/shim15:$PATH" convert "$P15"; out15="$out"; rc15=$rc
[[ ! -e "$TMP/planted-15" && "$(cat "$F15")" == "$(printf '%s' "$FIXTURE")" && "$rc15" != 0 ]] && grep -q 'backup' <<<"$out15" \
  && pass "a backup name taken by a dangling link is refused, the file left alone" \
  || fail "a backup name taken by a dangling link is refused (rc=$rc15): $out15"

# A FIFO at both backup names: noclobber would open it and block, so the name is
# refused for being taken at all. Bounded by timeout, so a regression fails, not hangs.
if command -v timeout >/dev/null 2>&1 && command -v mkfifo >/dev/null 2>&1; then
  P16="$(new_project sixteen)"; F16="$P16/.ai-containers/sandbox.local.env"
  printf '%s' "$FIXTURE" > "$F16"
  mkfifo "$F16.pre-multiline" "$F16.pre-multiline.20260101T000000Z"
  out16="$(PATH="$TMP/shim15:$PATH" timeout 20 bash "$ENGINE_DIR/multiline-env.sh" "$P16" </dev/null 2>&1)"; rc16=$?
  [[ "$rc16" != 0 && "$rc16" != 124 && "$(cat "$F16")" == "$(printf '%s' "$FIXTURE")" ]] && grep -q 'backup' <<<"$out16" \
    && pass "a backup name taken by a FIFO is refused, not opened" \
    || fail "a backup name taken by a FIFO is refused, not opened (rc=$rc16): $out16"
else
  pass "a backup name taken by a FIFO is refused — skipped, no timeout/mkfifo"
fi

# ── A line inside a value left open is part of that value, not a list to convert ─
# Here SANDBOX_MODE's value runs on to the REPOS line, as the loader reads it, so
# that line must stay as it is; the EXTRA_MOUNTS after it is a list of its own.
P17="$(new_project seventeen)"; F17="$P17/.ai-containers/sandbox.local.env"
printf 'SANDBOX_MODE="\nREPOS="a b"\nEXTRA_MOUNTS="/x /y"\n' > "$F17"
want17="$(read_back "$F17" 2>/dev/null)"
convert "$P17"
[[ "$(read_back "$F17" 2>/dev/null)" == "$want17" ]] && grep -qx 'REPOS="a b"' "$F17" && grep -qx '  /y' "$F17" \
  && pass "a list line inside an open value is left alone; the lists after it are converted" \
  || fail "a list line inside an open value is left alone — got:
$(cat "$F17")"

convert --projects-conf; out18="$out"; rc18=$rc
[[ "$rc18" != 0 ]] && grep -q 'projects-conf' <<<"$out18" \
  && pass "--projects-conf with no path is an error that says so" || fail "--projects-conf with no path is an error that says so (rc=$rc18): $out18"

# ── With no paths it works through --projects-conf ──────────────────────────────
P8="$(new_project eight)"; F8="$P8/.ai-containers/sandbox.local.env"
printf '%s' "$FIXTURE" > "$F8"
printf '# registry\n\n%s\n' "$P8" > "$TMP/projects.conf"
convert --projects-conf "$TMP/projects.conf"
grep -qx '  /b' "$F8" && pass "with no paths, every project in --projects-conf is converted" \
  || fail "with no paths, every project in --projects-conf is converted"
ends "… and its comment and blank line are no projects" 0 "Converted: 1  Skipped: 0  Failed: 0"

# PRJ-21: with no temporary directory to be had, the check of each project's
# engine copy failed and was reported as an old copy ("run sync-to-projects.sh
# first"), SKIPped, and the run exited 0. Now one directory is made before any
# project, or the run stops there, converting nothing. A `mktemp` shim fails the
# run's bare `mktemp -d` alone: a TMPDIR that is not there fails nothing on a Mac,
# whose mktemp makes it in the user's temporary directory whatever TMPDIR says
# (TST-78). p_timeout's own mktemp names a template and goes through.
P21="$(new_project p21)"; printf '%s' "$FIXTURE" > "$P21/.ai-containers/sandbox.local.env"
before21="$(cksum < "$P21/.ai-containers/sandbox.local.env")"
mkdir -p "$TMP/shim21"
cat > "$TMP/shim21/mktemp" <<EOF21
#!/usr/bin/env bash
[[ \$# -eq 1 && "\$1" == -d ]] && exit "\${SHIM21_RC:-1}"
exec "$(command -v mktemp)" "\$@"
EOF21
chmod +x "$TMP/shim21/mktemp"
PATH="$TMP/shim21:$PATH" convert "$P21"; out21="$out"; rc21=$rc
[[ $rc21 -eq 1 && "$out21" == *"ERROR: cannot make a temporary directory"* && "$out21" != *SKIP* \
   && "$(cksum < "$P21/.ai-containers/sandbox.local.env")" == "$before21" ]] \
  && pass "PRJ-21: no temporary directory stops the run (exit 1) before any project, not a SKIP" \
  || fail "PRJ-21: no temporary directory (rc=$rc21): $out21"
# … nor one that says nothing, and that all is well.
SHIM21_RC=0 PATH="$TMP/shim21:$PATH" convert "$P21"
[[ $rc -eq 1 && "$out" == "ERROR: cannot make a temporary directory; nothing was converted." && "$(cksum < "$P21/.ai-containers/sandbox.local.env")" == "$before21" ]] \
  && pass "PRJ-21: a mktemp that says nothing stops the run too" || fail "PRJ-21: a mktemp that says nothing (rc=$rc): $out"
# …and a probe that cannot be written is an error, not an old engine copy.
CONVERT_FSIZE=0 convert "$P21"; out21b="$out"; rc21b=$rc
[[ $rc21b -eq 1 && "$out21b" == *"could not write a temporary file"* && "$out21b" == *"Failed: 1"* \
   && "$out21b" != *"cannot read a multi-line value"* \
   && "$(cksum < "$P21/.ai-containers/sandbox.local.env")" == "$before21" ]] \
  && pass "PRJ-21: a probe that cannot be written is an ERROR, not an old engine copy" \
  || fail "PRJ-21: a probe that cannot be written (rc=$rc21b): $out21b"

# ── Its arguments (feature-gaps review GAP-2, multiline-env.sh) ─────────────────
convert --help
[[ $rc -eq 0 ]] && grep -q '^Usage: ' <<<"$out" && pass "--help prints the usage and exits 0" || fail "--help (rc=$rc): $out"
convert --bogus
[[ $rc -eq 1 && "$out" == *"unknown argument: --bogus"* ]] \
  && pass "an unknown option is an error that names it (exit 1)" || fail "an unknown option (rc=$rc): $out"
convert --projects-conf "$TMP/no-projects.conf"
[[ $rc -eq 1 && "$out" == *"no projects.conf at $TMP/no-projects.conf"* ]] \
  && pass "a --projects-conf that is not there is an error (exit 1)" || fail "a --projects-conf that is not there (rc=$rc): $out"

# ── Reading the file ─────────────────────────────────────────────────────────────
# A blank line ends nothing: what follows it is read, and kept.
P22="$(new_project p22)"; F22="$P22/.ai-containers/sandbox.local.env"
printf 'EXTRA_MOUNTS="/a /b"\n\n# a comment after a blank line\nSANDBOX_MODE=open\n' > "$F22"
convert "$P22"
[[ "$(cat "$F22")" == "$(printf 'EXTRA_MOUNTS="\n  /a\n  /b\n"\n\n# a comment after a blank line\nSANDBOX_MODE=open')" ]] \
  && pass "the lines after a blank line are read and kept as they were" \
  || fail "the lines after a blank line are read and kept as they were — got:
$(cat "$F22")"
ends "… and the run exits 0" 0 "Converted: 1  Skipped: 0  Failed: 0"
# Inside a value left open, as the loader reads one, neither a line that does not
# end in `"` nor a comment that does closes it: the list line after either is
# still part of that value, so there is nothing to convert.
P23="$(new_project p23)"; F23="$P23/.ai-containers/sandbox.local.env"
for body in '  first line' '  # a note"'; do
  printf 'SANDBOX_MODE="\n%s\n  REPOS="x y"\n' "$body" > "$F23"
  want23="$(cat "$F23")"
  convert "$P23"
  [[ "$(cat "$F23")" == "$want23" && ! -e "$F23.pre-multiline" && "$out" == *"SKIP  no one-line list"* ]] \
    && pass "inside an open value, after '${body#  }', a list line is part of the value: nothing to convert" \
    || fail "inside an open value, after '${body#  }', a list line is part of the value (rc=$rc): $out"
  ends "… and the run exits 0" 0 "Converted: 0  Skipped: 1  Failed: 0"
done

# ── The writes ───────────────────────────────────────────────────────────────────
# A temporary copy that cannot be written is an error. A size limit the probe file
# is under and the converted file is over fails it: 300 entries, 915 bytes on one
# line and 1517 one per line, against `ulimit -f 1`, 1024 bytes.
P26="$(new_project p26)"; F26="$P26/.ai-containers/sandbox.local.env"
list26="$(printf '/x %.0s' {1..300})"; printf 'EXTRA_MOUNTS="%s"\n' "${list26% }" > "$F26"
want26="$(cat "$F26")"
(( $(wc -c < "$F26") < 1024 )) || { printf 'SCAFFOLD-FAILED: %s is not under 1024 bytes\n' "$F26"; exit 1; }
CONVERT_FSIZE=1 convert "$P26"
[[ "$out" == *"could not write a temporary file"* && "$(cat "$F26")" == "$want26" && ! -e "$F26.pre-multiline" ]] \
  && pass "a temporary copy that cannot be written is an error, the file left alone" \
  || fail "a temporary copy that cannot be written (rc=$rc): $out"
ends "… and the run exits 1" 1 "Converted: 0  Skipped: 0  Failed: 1"

# sandbox.local.env made a link while the loader ran: the directory may be one an
# agent can write. The project's own loader does it here, the first time it reads
# the file. Checked again just before the write, the run refuses, and the link's
# target is left as it was.
P24="$(new_project p24)"; F24="$P24/.ai-containers/sandbox.local.env"
printf '%s' "$FIXTURE" > "$F24"; printf '%s' "$FIXTURE" > "$TMP/outside24.env"
sed 's/^load_env_defaults() *{/_real_load_env_defaults() {/' "$ENGINE_DIR/sandbox-common.sh" \
  > "$P24/.ai-containers/sandbox-common.sh"
grep -q '^_real_load_env_defaults() {' "$P24/.ai-containers/sandbox-common.sh" \
  || { printf 'SCAFFOLD-FAILED: no load_env_defaults() to wrap in %s\n' "$ENGINE_DIR/sandbox-common.sh"; exit 1; }
cat >> "$P24/.ai-containers/sandbox-common.sh" <<EOF24
load_env_defaults() {
  if [[ "\$1" == "$F24" && ! -L "\$1" ]]; then rm -f "\$1" && ln -s "$TMP/outside24.env" "\$1"; fi
  _real_load_env_defaults "\$@"
}
EOF24
convert "$P24"
[[ "$out" == *"changed into a link or a non-file"* && "$(cat "$TMP/outside24.env")" == "$(printf '%s' "$FIXTURE")" ]] \
  && pass "a sandbox.local.env made a link during the run is refused, not written through" \
  || fail "a sandbox.local.env made a link during the run is refused (rc=$rc): $out"
ends "… and the run exits 1" 1 "Converted: 0  Skipped: 0  Failed: 1"

# The write of sandbox.local.env itself fails (a full disk): an error that names
# the backup to restore it from, which holds the old file. A `cat` shim fails that
# write alone, by what its output is, so it does as root too. Where its output's
# /dev/fd node is no link (macOS's fdescfs, which carries its own device and only
# the file's inode, so -ef never matches there), the inodes are compared alone, as
# project-files.sh's _proj_fd_is does (TST-78). ls reads it as fd 3: in `<(…)` its
# own fd 1 is the pipe.
P25="$(new_project p25)"; F25="$P25/.ai-containers/sandbox.local.env"
printf '%s' "$FIXTURE" > "$F25"
mkdir -p "$TMP/shim25"
cat > "$TMP/shim25/cat" <<EOF25
#!/usr/bin/env bash
[[ /dev/stdout -ef "$F25" ]] && exit 1
exec 3>&1
if [[ ! -L /dev/fd/3 ]] && read -r a _ < <(ls -di /dev/fd/3 2>/dev/null) \\
   && read -r b _ < <(ls -di "$F25" 2>/dev/null) && [[ -n "\$a" && "\$a" == "\$b" ]]; then exit 1; fi
exec "$(command -v cat)" "\$@" 3>&-
EOF25
chmod +x "$TMP/shim25/cat"
PATH="$TMP/shim25:$PATH" convert "$P25"
[[ "$out" == *"could not write sandbox.local.env — if it is damaged, restore it from sandbox.local.env.pre-multiline"* \
   && "$(cat "$F25.pre-multiline")" == "$(printf '%s' "$FIXTURE")" ]] \
  && pass "a write of sandbox.local.env that fails is an error naming the backup, which holds the old file" \
  || fail "a write of sandbox.local.env that fails (rc=$rc): $out"
ends "… and the run exits 1" 1 "Converted: 0  Skipped: 0  Failed: 1"

# A path in Latin-1: its é is half a letter in UTF-8, and =~ matched no list that held one.
P26="$(new_project latin)"; F26="$P26/.ai-containers/sandbox.local.env"
printf 'EXTRA_MOUNTS="/caf\351 /b"\n' > "$F26"
LC_ALL="$(p_utf8)" convert "$P26"
[[ "$(cat "$F26")" == $'EXTRA_MOUNTS="\n  /caf\xe9\n  /b\n"' ]] && pass "a list with a path in Latin-1 is converted" \
  || fail "a list with a path in Latin-1 (rc=$rc): $(LC_ALL=C cat -v "$F26")"

printf '\n%d failure(s)\n' "$fails"
exit "$fails"
