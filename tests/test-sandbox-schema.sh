#!/usr/bin/env bash
# Unit tests for the sandbox.conf schema-version + key-aware migration machinery:
#   - the duplicate-key guard in check_config() (sandbox-common.sh)
#   - the migrations/ hooks (Task 2)
#   - reconcile_sandbox_conf() in sync-to-projects.sh (Task 3)
#   - bump-sandbox-version.sh (Task 4)
set -uo pipefail
REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
fails=0
pass() { printf 'PASS: %s\n' "$1"; }
fail() { printf 'FAIL: %s\n' "$1"; fails=$((fails+1)); }

# ── Duplicate-key guard (in check_config, not get_versions) ────────────────────
# check_config is always called as a plain statement (never via $(...)), so its
# exit actually terminates the script; get_versions is always called inside
# $(...) by every real caller, where exit would be silently swallowed by the
# subshell — so the guard belongs in check_config, not get_versions.
DUP_TMP="$(mktemp -d)" || { printf 'SCAFFOLD-FAILED: mktemp -d\n'; exit 1; }
cat > "$DUP_TMP/sandbox.conf" <<'EOF'
# schema-version: 3
copilot=ON
kubectl=OFF
copilot=OFF
EOF
dup_err="$DUP_TMP/err.txt"
(
  export SANDBOX_CONF="$DUP_TMP/sandbox.conf"
  # shellcheck source=/dev/null
  source "$REPO_DIR/sandbox-common.sh"
  check_config
) >/dev/null 2>"$dup_err"
dup_rc=$?
if [[ $dup_rc -ne 0 ]] && grep -q 'duplicate key' "$dup_err" \
   && grep -q 'copilot' "$dup_err" && grep -q "$DUP_TMP/sandbox.conf" "$dup_err"; then
  pass "duplicate key → check_config exits non-zero with a clear message"
else
  fail "duplicate key → check_config exits non-zero with a clear message (rc=$dup_rc)"
fi
rm -rf "$DUP_TMP"

# A clean file (no duplicates) passes check_config, and get_versions (unguarded)
# still resolves a single key normally.
CLEAN_TMP="$(mktemp -d)" || { printf 'SCAFFOLD-FAILED: mktemp -d\n'; exit 1; }
cat > "$CLEAN_TMP/sandbox.conf" <<'EOF'
# schema-version: 3
copilot=ON
kubectl=OFF
EOF
(
  export SANDBOX_CONF="$CLEAN_TMP/sandbox.conf"
  # shellcheck source=/dev/null
  source "$REPO_DIR/sandbox-common.sh"
  check_config && [[ "$(get_versions kubectl)" == "OFF" ]]
) && pass "clean file: check_config passes, get_versions still resolves" \
  || fail "clean file: check_config passes, get_versions still resolves"
rm -rf "$CLEAN_TMP"

# Regression test for zero-match edge case: a file with only comments/blanks.
# This test runs under set -euo pipefail (like real callers build.sh/sandbox.sh)
# to ensure the guard's pipeline doesn't die silently when grep finds zero matches.
EMPTY_TMP="$(mktemp -d)" || { printf 'SCAFFOLD-FAILED: mktemp -d\n'; exit 1; }
cat > "$EMPTY_TMP/sandbox.conf" <<'EOF'
# Just a comment
# No actual key=value lines

EOF
empty_err="$EMPTY_TMP/err.txt"
# This subshell must run under set -euo pipefail to match production behavior
(
  set -euo pipefail
  export SANDBOX_CONF="$EMPTY_TMP/sandbox.conf"
  # shellcheck source=/dev/null
  source "$REPO_DIR/sandbox-common.sh"
  check_config
) >/dev/null 2>"$empty_err"
empty_rc=$?
if [[ $empty_rc -eq 0 ]]; then
  pass "zero-match edge case (only comments): check_config exits 0, no silent death"
else
  fail "zero-match edge case (only comments): check_config exits 0, no silent death (rc=$empty_rc, stderr: $(cat "$empty_err"))"
fi
rm -rf "$EMPTY_TMP"

# ── Migration hooks ─────────────────────────────────────────────────────────────
# 002: legacy openjdk-<N>=ON|OFF booleans collapse into one openjdk=<csv> key
# holding only the versions that were ON, and all legacy keys are removed.
H2_TMP="$(mktemp -d)" || { printf 'SCAFFOLD-FAILED: mktemp -d\n'; exit 1; }
cat > "$H2_TMP/sandbox.conf" <<'EOF'
# ── Java / JVM ──
openjdk-21=ON
openjdk-25=OFF
openjdk-17=ON
# trailing comment must survive untouched
node=
EOF
bash "$REPO_DIR/migrations/002-openjdk-single-key.sh" "$H2_TMP/sandbox.conf"
if grep -qx 'openjdk=21,17' "$H2_TMP/sandbox.conf" \
   && ! grep -qE '^openjdk-[0-9]+=' "$H2_TMP/sandbox.conf" \
   && grep -qx '# trailing comment must survive untouched' "$H2_TMP/sandbox.conf"; then
  pass "002 openjdk hook: collapse ON versions, drop legacy keys, keep comments"
else
  fail "002 openjdk hook: collapse ON versions, drop legacy keys, keep comments"
fi
# PRJ-8: openjdk-21=ON becomes openjdk=21, a major alone, which build.sh refuses
# (SDKMAN needs a full patch version). The migration keeps the value — refusing
# loudly beats dropping a JDK silently — and says what to complete, in the file
# and on the console.
H2N_TMP="$(mktemp -d)" || { printf 'SCAFFOLD-FAILED: mktemp -d\n'; exit 1; }
printf 'openjdk-21=ON\n' > "$H2N_TMP/sandbox.conf"
h2n_out="$(bash "$REPO_DIR/migrations/002-openjdk-single-key.sh" "$H2N_TMP/sandbox.conf" 2>&1)"
h2n_above="$(grep -B1 -x 'openjdk=21' "$H2N_TMP/sandbox.conf" | head -n 1)"
if [[ "$h2n_out" == *"openjdk=21"*"full"* && "$h2n_above" == '#'*full* ]]; then
  pass "002 openjdk hook: says the migrated major needs a full version"
else
  fail "002 openjdk hook: a major-only openjdk= is written with no notice (out: $h2n_out)"
fi
rm -rf "$H2N_TMP"
# Idempotent: a second run (no legacy keys left) is a no-op.
before2="$(cat "$H2_TMP/sandbox.conf")"
bash "$REPO_DIR/migrations/002-openjdk-single-key.sh" "$H2_TMP/sandbox.conf"
[[ "$before2" == "$(cat "$H2_TMP/sandbox.conf")" ]] \
  && pass "002 openjdk hook: idempotent no-op on re-run" \
  || fail "002 openjdk hook: idempotent no-op on re-run"
# Regression test: file mode should be preserved across hook invocation.
H2_MODE_TMP="$(mktemp -d)" || { printf 'SCAFFOLD-FAILED: mktemp -d\n'; exit 1; }
cat > "$H2_MODE_TMP/sandbox.conf" <<'EOF'
openjdk-21=ON
openjdk-25=OFF
EOF
chmod 644 "$H2_MODE_TMP/sandbox.conf"  # Ensure standard config permissions
mode_before="$(stat -c %a "$H2_MODE_TMP/sandbox.conf" 2>/dev/null || stat -f %Lp "$H2_MODE_TMP/sandbox.conf")"
bash "$REPO_DIR/migrations/002-openjdk-single-key.sh" "$H2_MODE_TMP/sandbox.conf"
mode_after="$(stat -c %a "$H2_MODE_TMP/sandbox.conf" 2>/dev/null || stat -f %Lp "$H2_MODE_TMP/sandbox.conf")"
[[ "$mode_before" == "$mode_after" ]] \
  && pass "002 openjdk hook: preserves file mode (644)" \
  || fail "002 openjdk hook: preserves file mode (644) — was $mode_before, now $mode_after"
rm -rf "$H2_TMP" "$H2_MODE_TMP"

# 003: bare graalvm=<val> splits into graalvm-ce=<val> + graalvm-oracle= (empty).
H3_TMP="$(mktemp -d)" || { printf 'SCAFFOLD-FAILED: mktemp -d\n'; exit 1; }
cat > "$H3_TMP/sandbox.conf" <<'EOF'
graalvm=22.3.0
kotlin=
EOF
bash "$REPO_DIR/migrations/003-graalvm-split.sh" "$H3_TMP/sandbox.conf"
if grep -qx 'graalvm-ce=22.3.0' "$H3_TMP/sandbox.conf" \
   && grep -qx 'graalvm-oracle=' "$H3_TMP/sandbox.conf" \
   && ! grep -qE '^graalvm=' "$H3_TMP/sandbox.conf"; then
  pass "003 graalvm hook: split into ce (value) + oracle (empty)"
else
  fail "003 graalvm hook: split into ce (value) + oracle (empty)"
fi
# Idempotent: a second run (no bare graalvm= left) is a no-op.
before3="$(cat "$H3_TMP/sandbox.conf")"
bash "$REPO_DIR/migrations/003-graalvm-split.sh" "$H3_TMP/sandbox.conf"
[[ "$before3" == "$(cat "$H3_TMP/sandbox.conf")" ]] \
  && pass "003 graalvm hook: idempotent no-op on re-run" \
  || fail "003 graalvm hook: idempotent no-op on re-run"
# Regression test: file mode should be preserved across hook invocation.
H3_MODE_TMP="$(mktemp -d)" || { printf 'SCAFFOLD-FAILED: mktemp -d\n'; exit 1; }
cat > "$H3_MODE_TMP/sandbox.conf" <<'EOF'
graalvm=22.3.0
kotlin=
EOF
chmod 644 "$H3_MODE_TMP/sandbox.conf"  # Ensure standard config permissions
mode_before="$(stat -c %a "$H3_MODE_TMP/sandbox.conf" 2>/dev/null || stat -f %Lp "$H3_MODE_TMP/sandbox.conf")"
bash "$REPO_DIR/migrations/003-graalvm-split.sh" "$H3_MODE_TMP/sandbox.conf"
mode_after="$(stat -c %a "$H3_MODE_TMP/sandbox.conf" 2>/dev/null || stat -f %Lp "$H3_MODE_TMP/sandbox.conf")"
[[ "$mode_before" == "$mode_after" ]] \
  && pass "003 graalvm hook: preserves file mode (644)" \
  || fail "003 graalvm hook: preserves file mode (644) — was $mode_before, now $mode_after"
rm -rf "$H3_TMP" "$H3_MODE_TMP"

# ── reconcile_sandbox_conf ──────────────────────────────────────────────────────
# Source the (now guarded) sync-to-projects.sh for its helpers, pointing at a
# fixture central + migrations dir so the real repo is never touched.
# shellcheck source=/dev/null
source "$REPO_DIR/sync-to-projects.sh"
set +e  # it turns errexit on, and a non-zero return would end this test with no FAIL: line (bugs review TST-66)

R_TMP="$(mktemp -d)" || { printf 'SCAFFOLD-FAILED: mktemp -d\n'; exit 1; }
mkdir -p "$R_TMP/migrations"
# Fixture central: current schema, with a brand-new additive key (bun) and the
# post-migration graalvm-ce / graalvm-oracle keys.
cat > "$R_TMP/central.conf" <<'EOF'
# schema-version: 3
copilot=ON
graalvm-ce=
graalvm-oracle=
bun=ON
EOF
# Fixture migration 003 that the reconcile must run against an old project file.
cat > "$R_TMP/migrations/003-graalvm-split.sh" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
file="$1"
grep -qE '^graalvm=' "$file" 2>/dev/null || exit 0
old="$(grep -E '^graalvm=' "$file" | head -1 | cut -d= -f2-)"
tmp="$(mktemp)"
while IFS= read -r line || [[ -n "$line" ]]; do
  if [[ "$line" =~ ^graalvm= ]]; then
    printf 'graalvm-ce=%s\n' "$old" >> "$tmp"
    printf 'graalvm-oracle=\n' >> "$tmp"
    continue
  fi
  printf '%s\n' "$line" >> "$tmp"
done < "$file"
mv "$tmp" "$file"
EOF

# Project fixture: schema-version 2 (below 3, so 003 must run), a bare graalvm=
# key (to be migrated), a customized copilot value (must be PRESERVED), and no
# bun key (must be appended additively).
cat > "$R_TMP/project.conf" <<'EOF'
# schema-version: 2
copilot=OFF
graalvm=22.3.0
EOF

reconcile_sandbox_conf "$R_TMP/central.conf" "$R_TMP/project.conf" "$R_TMP/migrations" >/dev/null

# Hook ran: graalvm split; project's own copilot value preserved; new bun added;
# marker advanced to 3.
if grep -qx 'graalvm-ce=22.3.0' "$R_TMP/project.conf" \
   && grep -qx 'graalvm-oracle=' "$R_TMP/project.conf" \
   && ! grep -qE '^graalvm=' "$R_TMP/project.conf" \
   && grep -qx 'copilot=OFF' "$R_TMP/project.conf" \
   && grep -qx 'bun=ON' "$R_TMP/project.conf" \
   && [[ "$(conf_schema_version "$R_TMP/project.conf")" == "3" ]]; then
  pass "reconcile: hook runs, project keys preserved, new key added, marker → 3"
else
  fail "reconcile: hook runs, project keys preserved, new key added, marker → 3"
fi

# Idempotency: a second reconcile is a no-op — no duplicate keys, marker unchanged.
snapshot="$(cat "$R_TMP/project.conf")"
reconcile_sandbox_conf "$R_TMP/central.conf" "$R_TMP/project.conf" "$R_TMP/migrations" >/dev/null
dup_bun="$(grep -c '^bun=' "$R_TMP/project.conf")"
if [[ "$snapshot" == "$(cat "$R_TMP/project.conf")" ]] && [[ "$dup_bun" -eq 1 ]]; then
  pass "reconcile: second run is a no-op (no dup keys, marker unchanged)"
else
  fail "reconcile: second run is a no-op (no dup keys, marker unchanged)"
fi

# PRJ-2 / DOC-1: sandbox.conf says a component is turned off by commenting it out,
# so a commented key is the project's choice, not a missing key: appending the
# upstream default turned copilot back on. Only `#key=` and `# key=` count; an
# indented example in a comment (`#   graalvm-ce=25.0.2`) does not.
cat > "$R_TMP/commented.conf" <<'EOF'
# schema-version: 3
#copilot=ON
# bun=ON
#   graalvm-ce=25.0.2   (an example from a comment)
graalvm-oracle=
EOF
out="$(reconcile_sandbox_conf "$R_TMP/central.conf" "$R_TMP/commented.conf" "$R_TMP/migrations")"
if ! grep -qE '^(copilot|bun)=' "$R_TMP/commented.conf" && grep -qx 'graalvm-ce=' "$R_TMP/commented.conf"; then
  pass "reconcile: a commented-out key stays off; an indented example does not hide a key"
else
  fail "reconcile: a commented-out key was re-enabled, or an example hid a key ($out; $(tr '\n' ';' < "$R_TMP/commented.conf"))"
fi

# Marker backfill: a project file with NO marker is treated as version 0 and
# gets the marker on reconcile even when it needs no key additions.
cat > "$R_TMP/nomarker.conf" <<'EOF'
copilot=ON
graalvm-ce=
graalvm-oracle=
bun=ON
EOF
reconcile_sandbox_conf "$R_TMP/central.conf" "$R_TMP/nomarker.conf" "$R_TMP/migrations" >/dev/null
[[ "$(conf_schema_version "$R_TMP/nomarker.conf")" == "3" ]] \
  && pass "reconcile: pre-marker file (v0) is backfilled to the current marker" \
  || fail "reconcile: pre-marker file (v0) is backfilled to the current marker"

# An appended key carries central's comment block with it, so a project learns
# what the option does: the section header the block starts under is kept, a
# bare '#' separator left by the previous key is not, and a key with no comment
# in central is appended bare.
C_TMP="$(mktemp -d)" || { printf 'SCAFFOLD-FAILED: mktemp -d\n'; exit 1; }
cat > "$C_TMP/central.conf" <<'EOF'
# schema-version: 3
copilot=ON

# ── Servers ──────────────────
# redis: ON starts a server.
#   two-line comment.
redis=OFF
#
# mysql: ON starts another.
mysql=OFF
bare=OFF
EOF
cat > "$C_TMP/project.conf" <<'EOF'
# schema-version: 3
copilot=ON
EOF
reconcile_sandbox_conf "$C_TMP/central.conf" "$C_TMP/project.conf" "$R_TMP/migrations" >/dev/null
expected_tail="$(cat <<'EOF'
# ── Servers ──────────────────
# redis: ON starts a server.
#   two-line comment.
redis=OFF

# mysql: ON starts another.
mysql=OFF
bare=OFF
EOF
)"
actual_tail="$(sed -n '/^# New options synced from upstream/,$p' "$C_TMP/project.conf" | sed '1d;/^# schema-version:/d')"
[[ "$actual_tail" == "$expected_tail" ]] \
  && pass "reconcile: appended keys carry central's comment block" \
  || fail "reconcile: appended keys carry central's comment block — got:
$actual_tail"
rm -rf "$C_TMP"

# Regression test: conf_set_version's update-in-place branch (mktemp + mv) must
# not silently drop the file's mode from 644 to mktemp's default 600.
MODE_TMP="$(mktemp -d)" || { printf 'SCAFFOLD-FAILED: mktemp -d\n'; exit 1; }
cat > "$MODE_TMP/project.conf" <<'EOF'
# schema-version: 2
copilot=ON
EOF
chmod 644 "$MODE_TMP/project.conf"  # Ensure standard config permissions
mode_before_csv="$(stat -c %a "$MODE_TMP/project.conf" 2>/dev/null || stat -f %Lp "$MODE_TMP/project.conf")"
conf_set_version "$MODE_TMP/project.conf" 3
mode_after_csv="$(stat -c %a "$MODE_TMP/project.conf" 2>/dev/null || stat -f %Lp "$MODE_TMP/project.conf")"
[[ "$mode_before_csv" == "$mode_after_csv" ]] \
  && pass "conf_set_version: preserves file mode (644) on update-in-place" \
  || fail "conf_set_version: preserves file mode (644) on update-in-place — was $mode_before_csv, now $mode_after_csv"
rm -rf "$MODE_TMP"

# Same regression, exercised through the full reconcile path (update-in-place
# branch, since project.conf already has a marker from the earlier assertions).
chmod 644 "$R_TMP/project.conf"  # Ensure standard config permissions regardless of umask
mode_before_reconcile="$(stat -c %a "$R_TMP/project.conf" 2>/dev/null || stat -f %Lp "$R_TMP/project.conf")"
reconcile_sandbox_conf "$R_TMP/central.conf" "$R_TMP/project.conf" "$R_TMP/migrations" >/dev/null
mode_after_reconcile="$(stat -c %a "$R_TMP/project.conf" 2>/dev/null || stat -f %Lp "$R_TMP/project.conf")"
[[ "$mode_before_reconcile" == "$mode_after_reconcile" ]] \
  && pass "reconcile_sandbox_conf: preserves file mode across marker update-in-place" \
  || fail "reconcile_sandbox_conf: preserves file mode across marker update-in-place — was $mode_before_reconcile, now $mode_after_reconcile"

rm -rf "$R_TMP"

# ── bump-sandbox-version.sh ─────────────────────────────────────────────────────
# Run the real script inside a temp dir (script_dir resolves to wherever the
# script lives), so the repo's own sandbox.conf/migrations are never touched.
B_TMP="$(mktemp -d)" || { printf 'SCAFFOLD-FAILED: mktemp -d\n'; exit 1; }
cp "$REPO_DIR/bump-sandbox-version.sh" "$REPO_DIR/bash-floor.sh" "$B_TMP/"
cat > "$B_TMP/sandbox.conf" <<'EOF'
# schema-version: 3
copilot=ON
EOF
( cd "$B_TMP" && bash ./bump-sandbox-version.sh graalvm-retire ) >/dev/null 2>&1
if [[ -f "$B_TMP/migrations/004-graalvm-retire.sh" ]] \
   && grep -qx '# schema-version: 4' "$B_TMP/sandbox.conf" \
   && grep -q 'exit 0' "$B_TMP/migrations/004-graalvm-retire.sh"; then
  pass "bump: scaffolds migrations/004-<slug>.sh and bumps marker to 4"
else
  fail "bump: scaffolds migrations/004-<slug>.sh and bumps marker to 4"
fi
# The scaffolded hook is valid bash.
bash -n "$B_TMP/migrations/004-graalvm-retire.sh" \
  && pass "bump: scaffolded hook passes bash -n" \
  || fail "bump: scaffolded hook passes bash -n"
# Re-running with the same slug refuses to clobber the existing hook.
# Wrapped in if to avoid errexit trap (set -e was activated by sourced sync-to-projects.sh)
if ( cd "$B_TMP" && bash ./bump-sandbox-version.sh graalvm-retire ) >/dev/null 2>&1; then
  fail "bump: refuses to overwrite an existing hook"
else
  pass "bump: refuses to overwrite an existing hook"
fi
# Regression test: file mode should be preserved across script invocation.
B_MODE_TMP="$(mktemp -d)" || { printf 'SCAFFOLD-FAILED: mktemp -d\n'; exit 1; }
cp "$REPO_DIR/bump-sandbox-version.sh" "$REPO_DIR/bash-floor.sh" "$B_MODE_TMP/"
cat > "$B_MODE_TMP/sandbox.conf" <<'EOF'
# schema-version: 3
copilot=ON
EOF
chmod 644 "$B_MODE_TMP/sandbox.conf"  # Ensure standard config permissions
mode_before="$(stat -c %a "$B_MODE_TMP/sandbox.conf" 2>/dev/null || stat -f %Lp "$B_MODE_TMP/sandbox.conf")"
( cd "$B_MODE_TMP" && bash ./bump-sandbox-version.sh mode-test ) >/dev/null 2>&1
mode_after="$(stat -c %a "$B_MODE_TMP/sandbox.conf" 2>/dev/null || stat -f %Lp "$B_MODE_TMP/sandbox.conf")"
[[ "$mode_before" == "$mode_after" ]] \
  && pass "bump: preserves sandbox.conf file mode (644)" \
  || fail "bump: preserves sandbox.conf file mode (644) — was $mode_before, now $mode_after"
rm -rf "$B_TMP" "$B_MODE_TMP"

# Regression test: Bug 1 — missing-marker path should not crash (grep with no match under set -euo pipefail)
B_NOMARKER_TMP="$(mktemp -d)" || { printf 'SCAFFOLD-FAILED: mktemp -d\n'; exit 1; }
cp "$REPO_DIR/bump-sandbox-version.sh" "$REPO_DIR/bash-floor.sh" "$B_NOMARKER_TMP/"
cat > "$B_NOMARKER_TMP/sandbox.conf" <<'EOF'
copilot=ON
EOF
# Run the script (should succeed and create migrations/001-<slug>.sh, since missing marker = version 0, next = 1)
# Wrapped in if to avoid errexit trap (set -e was activated by sourced sync-to-projects.sh)
if ( cd "$B_NOMARKER_TMP" && bash ./bump-sandbox-version.sh no-marker-test ) >/dev/null 2>&1; then
  bug1_rc=0
else
  bug1_rc=$?
fi
# Check: script succeeded (not crashed), hook created, marker appended
if [[ $bug1_rc -eq 0 ]] \
   && [[ -f "$B_NOMARKER_TMP/migrations/001-no-marker-test.sh" ]] \
   && grep -qx '# schema-version: 1' "$B_NOMARKER_TMP/sandbox.conf"; then
  pass "bump: missing-marker doesn't crash, creates 001-*, appends marker"
else
  fail "bump: missing-marker doesn't crash, creates 001-*, appends marker (rc=$bug1_rc)"
fi
rm -rf "$B_NOMARKER_TMP"

# Regression test: Bug 2 — suffix-collision false positive (foo-bar shouldn't block bar request)
B_SUFFIX_TMP="$(mktemp -d)" || { printf 'SCAFFOLD-FAILED: mktemp -d\n'; exit 1; }
cp "$REPO_DIR/bump-sandbox-version.sh" "$REPO_DIR/bash-floor.sh" "$B_SUFFIX_TMP/"
cat > "$B_SUFFIX_TMP/sandbox.conf" <<'EOF'
# schema-version: 3
copilot=ON
EOF
mkdir -p "$B_SUFFIX_TMP/migrations"
# Create an existing hook with slug "foo-bar"
cat > "$B_SUFFIX_TMP/migrations/004-foo-bar.sh" <<'DUMMY'
#!/bin/bash
echo "placeholder"
DUMMY
chmod +x "$B_SUFFIX_TMP/migrations/004-foo-bar.sh"
# Try to create a different, non-conflicting slug "bar" (should succeed, not be blocked by foo-bar)
# Wrapped in if to avoid errexit trap (set -e was activated by sourced sync-to-projects.sh)
if ( cd "$B_SUFFIX_TMP" && bash ./bump-sandbox-version.sh bar ) >/dev/null 2>&1; then
  bug2_rc=0
else
  bug2_rc=$?
fi
if [[ $bug2_rc -eq 0 ]] \
   && [[ -f "$B_SUFFIX_TMP/migrations/004-bar.sh" ]]; then
  pass "bump: suffix-collision fixed (foo-bar doesn't block bar)"
else
  fail "bump: suffix-collision fixed (foo-bar doesn't block bar) (rc=$bug2_rc)"
fi
rm -rf "$B_SUFFIX_TMP"

# 004: drop the removed rails= key; idempotent; comments untouched.
H4_TMP="$(mktemp -d)" || { printf 'SCAFFOLD-FAILED: mktemp -d\n'; exit 1; }
cat > "$H4_TMP/sandbox.conf" <<'EOF'
ruby=3.4.5
rails=7.1.0
# keep this comment
node=
EOF
bash "$REPO_DIR/migrations/004-drop-rails.sh" "$H4_TMP/sandbox.conf"
if ! grep -qE '^rails=' "$H4_TMP/sandbox.conf" \
   && grep -qx 'ruby=3.4.5' "$H4_TMP/sandbox.conf" \
   && grep -qx '# keep this comment' "$H4_TMP/sandbox.conf"; then
  pass "004 drop-rails: removes rails=, keeps ruby= and comments"
else
  fail "004 drop-rails: removes rails=, keeps ruby= and comments"
fi
before4="$(cat "$H4_TMP/sandbox.conf")"
bash "$REPO_DIR/migrations/004-drop-rails.sh" "$H4_TMP/sandbox.conf"
[[ "$before4" == "$(cat "$H4_TMP/sandbox.conf")" ]] \
  && pass "004 drop-rails: idempotent no-op on re-run" \
  || fail "004 drop-rails: idempotent no-op on re-run"
rm -rf "$H4_TMP"

printf '\n%d failure(s)\n' "$fails"
exit "$fails"
