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
# shellcheck source=tests/portability.sh
source "$REPO_DIR/tests/portability.sh"  # p_timeout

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
# Every run of a hook is bounded and its status checked. The sync runs each
# pending hook as `bash "$hook" "$project"` under set -e and then moves the
# marker past it (sync-to-projects.sh: `reconcile_sandbox_conf()`), so a hook
# that failed must exit non-zero, and one with nothing to do must exit 0; a
# read loop made endless would hang here, where p_timeout cuts it to a FAIL:
# line. The calls stay literal, `p_timeout 10 bash <hook>`, the form
# tests/falsify/derive-targets.sh credits; it would not see one through a
# helper function (feature-gaps review GAP-2).
#
# Commands that fail, put first on PATH: a mktemp, for the hooks' guard and
# bump's, and a chmod, the first command bump runs after writing its hook.
# Inside p_timeout (`p_timeout 10 env PATH=…`), since p_timeout runs mktemp
# itself; and shims, not a read-only file, which root writes anyway.
SHIM_TMP="$(mktemp -d)" || { printf 'SCAFFOLD-FAILED: mktemp -d\n'; exit 1; }
mkdir -p "$SHIM_TMP/mktemp-fails" "$SHIM_TMP/chmod-fails"
printf '#!/bin/sh\nexit 1\n' > "$SHIM_TMP/mktemp-fails/mktemp"
printf '#!/bin/sh\nexit 1\n' > "$SHIM_TMP/chmod-fails/chmod"
chmod +x "$SHIM_TMP/mktemp-fails/mktemp" "$SHIM_TMP/chmod-fails/chmod"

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
p_timeout 10 bash "$REPO_DIR/migrations/002-openjdk-single-key.sh" "$H2_TMP/sandbox.conf" 2>/dev/null; rc=$?
if [[ $rc -eq 0 ]] && grep -qx 'openjdk=21,17' "$H2_TMP/sandbox.conf" \
   && ! grep -qE '^openjdk-[0-9]+=' "$H2_TMP/sandbox.conf" \
   && grep -qx '# trailing comment must survive untouched' "$H2_TMP/sandbox.conf"; then
  pass "002 openjdk hook: collapse ON versions, drop legacy keys, keep comments"
else
  fail "002 openjdk hook: collapse ON versions, drop legacy keys, keep comments (rc=$rc)"
fi
# PRJ-8: openjdk-21=ON becomes openjdk=21, a major alone, which build.sh refuses
# (SDKMAN needs a full patch version). The migration keeps the value — refusing
# loudly beats dropping a JDK silently — and says what to complete, in the file
# and on the console.
H2N_TMP="$(mktemp -d)" || { printf 'SCAFFOLD-FAILED: mktemp -d\n'; exit 1; }
printf 'openjdk-21=ON\n' > "$H2N_TMP/sandbox.conf"
h2n_out="$(p_timeout 10 bash "$REPO_DIR/migrations/002-openjdk-single-key.sh" "$H2N_TMP/sandbox.conf" 2>&1)"; rc=$?
h2n_above="$(grep -B1 -x 'openjdk=21' "$H2N_TMP/sandbox.conf" | head -n 1)"
if [[ $rc -eq 0 && "$h2n_out" == *"openjdk=21"*"full"* && "$h2n_above" == '#'*full* ]]; then
  pass "002 openjdk hook: says the migrated major needs a full version"
else
  fail "002 openjdk hook: a major-only openjdk= is written with no notice (rc=$rc, out: $h2n_out)"
fi
rm -rf "$H2N_TMP"
# Idempotent: a second run (no legacy keys left) is a no-op, and exits 0.
before2="$(cat "$H2_TMP/sandbox.conf")"
p_timeout 10 bash "$REPO_DIR/migrations/002-openjdk-single-key.sh" "$H2_TMP/sandbox.conf"; rc=$?
[[ $rc -eq 0 && "$before2" == "$(cat "$H2_TMP/sandbox.conf")" ]] \
  && pass "002 openjdk hook: idempotent no-op on re-run, exit 0" \
  || fail "002 openjdk hook: idempotent no-op on re-run, exit 0 (rc=$rc)"
# Regression test: file mode should be preserved across hook invocation.
H2_MODE_TMP="$(mktemp -d)" || { printf 'SCAFFOLD-FAILED: mktemp -d\n'; exit 1; }
cat > "$H2_MODE_TMP/sandbox.conf" <<'EOF'
openjdk-21=ON
openjdk-25=OFF
EOF
chmod 644 "$H2_MODE_TMP/sandbox.conf"  # Ensure standard config permissions
mode_before="$(stat -c %a "$H2_MODE_TMP/sandbox.conf" 2>/dev/null || stat -f %Lp "$H2_MODE_TMP/sandbox.conf")"
p_timeout 10 bash "$REPO_DIR/migrations/002-openjdk-single-key.sh" "$H2_MODE_TMP/sandbox.conf" 2>/dev/null; rc=$?
mode_after="$(stat -c %a "$H2_MODE_TMP/sandbox.conf" 2>/dev/null || stat -f %Lp "$H2_MODE_TMP/sandbox.conf")"
[[ $rc -eq 0 && "$mode_before" == "$mode_after" ]] \
  && pass "002 openjdk hook: preserves file mode (644)" \
  || fail "002 openjdk hook: preserves file mode (644) — was $mode_before, now $mode_after (rc=$rc)"
# A blank line, and a last line with no newline: every line comes back. Read
# with `&&` for `||`, the loop stopped at the blank line and the rewrite
# dropped the rest of the file.
H2B_TMP="$(mktemp -d)" || { printf 'SCAFFOLD-FAILED: mktemp -d\n'; exit 1; }
printf 'openjdk-21=ON\n\n# after the blank line\nkotlin=' > "$H2B_TMP/sandbox.conf"
p_timeout 10 bash "$REPO_DIR/migrations/002-openjdk-single-key.sh" "$H2B_TMP/sandbox.conf" 2>/dev/null; rc=$?
if [[ $rc -eq 0 ]] && grep -qx 'openjdk=21' "$H2B_TMP/sandbox.conf" \
   && [[ "$(grep -c '^$' "$H2B_TMP/sandbox.conf")" -eq 1 ]] \
   && grep -qx '# after the blank line' "$H2B_TMP/sandbox.conf" \
   && grep -qx 'kotlin=' "$H2B_TMP/sandbox.conf"; then
  pass "002 openjdk hook: keeps a blank line, what follows it, and a last line with no newline"
else
  fail "002 openjdk hook: lost a line after a blank one or at the end (rc=$rc): $(tr '\n' '|' < "$H2B_TMP/sandbox.conf")"
fi
# A mktemp that fails: exit 1, the file named, and left as it was; exit 0
# would let the sync move the marker past a migration that never ran.
H2F_TMP="$(mktemp -d)" || { printf 'SCAFFOLD-FAILED: mktemp -d\n'; exit 1; }
printf 'openjdk-21=ON\nnode=\n' > "$H2F_TMP/sandbox.conf"
cp "$H2F_TMP/sandbox.conf" "$H2F_TMP/before"
out="$(p_timeout 10 env PATH="$SHIM_TMP/mktemp-fails:$PATH" bash "$REPO_DIR/migrations/002-openjdk-single-key.sh" "$H2F_TMP/sandbox.conf" 2>&1)"; rc=$?
if [[ $rc -eq 1 && "$out" == *"refusing to rewrite $H2F_TMP/sandbox.conf"* ]] \
   && cmp -s "$H2F_TMP/before" "$H2F_TMP/sandbox.conf"; then
  pass "002 openjdk hook: a mktemp that fails exits 1, names the file and leaves it as it was"
else
  fail "002 openjdk hook: a mktemp that fails (rc=$rc, out: $out)"
fi
# PRJ-26: a value is trimmed as sandbox-common.sh's get_versions() trims it,
# so ON before a tab and a comment, or before a CRLF line's CR, is still ON.
H2W_TMP="$(mktemp -d)" || { printf 'SCAFFOLD-FAILED: mktemp -d\n'; exit 1; }
printf 'openjdk-21=ON\t# LTS\nopenjdk-25=ON\r\nopenjdk-17=ON\n' > "$H2W_TMP/sandbox.conf"
p_timeout 10 bash "$REPO_DIR/migrations/002-openjdk-single-key.sh" "$H2W_TMP/sandbox.conf" 2>/dev/null; rc=$?
[[ $rc -eq 0 ]] && grep -qx 'openjdk=21,25,17' "$H2W_TMP/sandbox.conf" \
  && pass "002 openjdk hook: ON before a tab or a CR is still ON (bugs review PRJ-26)" \
  || fail "002 openjdk hook: ON before a tab or a CR was dropped (rc=$rc): $(tr '\n\r' '|^' < "$H2W_TMP/sandbox.conf")"
rm -rf "$H2_TMP" "$H2_MODE_TMP" "$H2B_TMP" "$H2F_TMP" "$H2W_TMP"

# 003: bare graalvm=<val> splits into graalvm-ce=<val> + graalvm-oracle= (empty).
H3_TMP="$(mktemp -d)" || { printf 'SCAFFOLD-FAILED: mktemp -d\n'; exit 1; }
cat > "$H3_TMP/sandbox.conf" <<'EOF'
graalvm=22.3.0
kotlin=
EOF
p_timeout 10 bash "$REPO_DIR/migrations/003-graalvm-split.sh" "$H3_TMP/sandbox.conf"; rc=$?
if [[ $rc -eq 0 ]] && grep -qx 'graalvm-ce=22.3.0' "$H3_TMP/sandbox.conf" \
   && grep -qx 'graalvm-oracle=' "$H3_TMP/sandbox.conf" \
   && ! grep -qE '^graalvm=' "$H3_TMP/sandbox.conf"; then
  pass "003 graalvm hook: split into ce (value) + oracle (empty)"
else
  fail "003 graalvm hook: split into ce (value) + oracle (empty) (rc=$rc)"
fi
# Idempotent: a second run (no bare graalvm= left) is a no-op, and exits 0.
before3="$(cat "$H3_TMP/sandbox.conf")"
p_timeout 10 bash "$REPO_DIR/migrations/003-graalvm-split.sh" "$H3_TMP/sandbox.conf"; rc=$?
[[ $rc -eq 0 && "$before3" == "$(cat "$H3_TMP/sandbox.conf")" ]] \
  && pass "003 graalvm hook: idempotent no-op on re-run, exit 0" \
  || fail "003 graalvm hook: idempotent no-op on re-run, exit 0 (rc=$rc)"
# Regression test: file mode should be preserved across hook invocation.
H3_MODE_TMP="$(mktemp -d)" || { printf 'SCAFFOLD-FAILED: mktemp -d\n'; exit 1; }
cat > "$H3_MODE_TMP/sandbox.conf" <<'EOF'
graalvm=22.3.0
kotlin=
EOF
chmod 644 "$H3_MODE_TMP/sandbox.conf"  # Ensure standard config permissions
mode_before="$(stat -c %a "$H3_MODE_TMP/sandbox.conf" 2>/dev/null || stat -f %Lp "$H3_MODE_TMP/sandbox.conf")"
p_timeout 10 bash "$REPO_DIR/migrations/003-graalvm-split.sh" "$H3_MODE_TMP/sandbox.conf"; rc=$?
mode_after="$(stat -c %a "$H3_MODE_TMP/sandbox.conf" 2>/dev/null || stat -f %Lp "$H3_MODE_TMP/sandbox.conf")"
[[ $rc -eq 0 && "$mode_before" == "$mode_after" ]] \
  && pass "003 graalvm hook: preserves file mode (644)" \
  || fail "003 graalvm hook: preserves file mode (644) — was $mode_before, now $mode_after (rc=$rc)"
# A blank line, and a last line with no newline: every line comes back.
H3B_TMP="$(mktemp -d)" || { printf 'SCAFFOLD-FAILED: mktemp -d\n'; exit 1; }
printf 'graalvm=22.3.0\n\n# after the blank line\nkotlin=' > "$H3B_TMP/sandbox.conf"
p_timeout 10 bash "$REPO_DIR/migrations/003-graalvm-split.sh" "$H3B_TMP/sandbox.conf"; rc=$?
if [[ $rc -eq 0 ]] && grep -qx 'graalvm-ce=22.3.0' "$H3B_TMP/sandbox.conf" \
   && [[ "$(grep -c '^$' "$H3B_TMP/sandbox.conf")" -eq 1 ]] \
   && grep -qx '# after the blank line' "$H3B_TMP/sandbox.conf" \
   && grep -qx 'kotlin=' "$H3B_TMP/sandbox.conf"; then
  pass "003 graalvm hook: keeps a blank line, what follows it, and a last line with no newline"
else
  fail "003 graalvm hook: lost a line after a blank one or at the end (rc=$rc): $(tr '\n' '|' < "$H3B_TMP/sandbox.conf")"
fi
# A mktemp that fails: exit 1, the file named, and left as it was.
H3F_TMP="$(mktemp -d)" || { printf 'SCAFFOLD-FAILED: mktemp -d\n'; exit 1; }
printf 'graalvm=22.3.0\nkotlin=\n' > "$H3F_TMP/sandbox.conf"
cp "$H3F_TMP/sandbox.conf" "$H3F_TMP/before"
out="$(p_timeout 10 env PATH="$SHIM_TMP/mktemp-fails:$PATH" bash "$REPO_DIR/migrations/003-graalvm-split.sh" "$H3F_TMP/sandbox.conf" 2>&1)"; rc=$?
if [[ $rc -eq 1 && "$out" == *"refusing to rewrite $H3F_TMP/sandbox.conf"* ]] \
   && cmp -s "$H3F_TMP/before" "$H3F_TMP/sandbox.conf"; then
  pass "003 graalvm hook: a mktemp that fails exits 1, names the file and leaves it as it was"
else
  fail "003 graalvm hook: a mktemp that fails (rc=$rc, out: $out)"
fi
rm -rf "$H3_TMP" "$H3_MODE_TMP" "$H3B_TMP" "$H3F_TMP"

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

# PRJ-29: a project marker of 08 is version 8, not a bad octal number: in a
# sync's set -e, reconcile runs hook 009 and not 008 and returns 0, the marker
# then 9. Read as octal, the reconcile ran no hook, returned 0 and moved the
# marker to 9.
R8_TMP="$(mktemp -d)" || { printf 'SCAFFOLD-FAILED: mktemp -d\n'; exit 1; }
mkdir -p "$R8_TMP/migrations"
printf '# schema-version: 9\ncopilot=ON\n' > "$R8_TMP/central.conf"
printf '#!/usr/bin/env bash\nprintf "ran-008=1\\n" >> "$1"\n' > "$R8_TMP/migrations/008-old.sh"
printf '#!/usr/bin/env bash\nprintf "ran-009=1\\n" >> "$1"\n' > "$R8_TMP/migrations/009-new.sh"
printf '# schema-version: 08\ncopilot=OFF\n' > "$R8_TMP/project.conf"
( set -e; reconcile_sandbox_conf "$R8_TMP/central.conf" "$R8_TMP/project.conf" "$R8_TMP/migrations" ) >/dev/null 2>&1; rc=$?
if [[ $rc -eq 0 ]] && grep -qx 'ran-009=1' "$R8_TMP/project.conf" \
   && ! grep -q 'ran-008' "$R8_TMP/project.conf" \
   && [[ "$(conf_schema_version "$R8_TMP/project.conf")" == 9 ]]; then
  pass "reconcile: a project marker of 08 runs hook 009 only, marker → 9 (bugs review PRJ-29)"
else
  fail "reconcile: a project marker of 08 (rc=$rc): $(tr '\n' '|' < "$R8_TMP/project.conf")"
fi
rm -rf "$R8_TMP"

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
# PRJ-28: the scaffold's commented mktemp guard, uncommented as an author would,
# exits 1 and prints its error and a newline; and its header names the number.
guard="$(grep -F 'tmp="$(mktemp)" ||' "$B_TMP/migrations/004-graalvm-retire.sh" | head -n 1)"
guard="${guard#\#}"; guard="${guard#"${guard%%[![:space:]]*}"}"
printf 'ERROR: mktemp failed — refusing to rewrite x\n' > "$SHIM_TMP/guard.want"
env PATH="$SHIM_TMP/mktemp-fails:$PATH" bash -c "file=x; $guard" >/dev/null 2>"$SHIM_TMP/guard.got"; rc=$?
if [[ -n "$guard" && $rc -eq 1 ]] && cmp -s "$SHIM_TMP/guard.want" "$SHIM_TMP/guard.got"; then
  pass "bump: the scaffold's mktemp guard exits 1 and prints its error with a newline (bugs review PRJ-28)"
else
  fail "bump: the scaffold's mktemp guard (rc=$rc, guard: $guard, printed: $(od -c "$SHIM_TMP/guard.got" | head -n 2 | tr '\n' ' '))"
fi
[[ "$(sed -n 2p "$B_TMP/migrations/004-graalvm-retire.sh")" == '# Migration 004:'* ]] \
  && pass "bump: the scaffolded hook's header names its number (bugs review PRJ-28)" \
  || fail "bump: the scaffolded hook's header: $(sed -n 2p "$B_TMP/migrations/004-graalvm-retire.sh")"
# A slug becomes a file's name, so it has nothing but a-z, 0-9 and -, and no - at its start.
for slug in a_b -ab Ab a/b ../ab 'a b'; do
  rc=0; out="$(cd "$B_TMP" && bash ./bump-sandbox-version.sh "$slug" 2>&1)" || rc=$?
  if [[ "$rc" == 2 && "$out" == "ERROR: slug must be "* && "$(ls "$B_TMP/migrations" | wc -l | tr -d ' ')" == 1 ]]; then
    pass "bump: refuses the slug [$slug], and makes nothing"
  else
    fail "bump: refuses the slug [$slug], and makes nothing (rc=$rc, out: $out, there: $(ls "$B_TMP/migrations" | tr '\n' ' '))"
  fi
done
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
# Create an existing hook with slug "foo-bar", of the marker's own number: one
# numbered 004 would itself be the number a bump to 4 writes (PRJ-27).
cat > "$B_SUFFIX_TMP/migrations/003-foo-bar.sh" <<'DUMMY'
#!/bin/bash
echo "placeholder"
DUMMY
chmod +x "$B_SUFFIX_TMP/migrations/003-foo-bar.sh"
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

# A bump with no sandbox.conf beside it refuses, and makes nothing.
B_NOCONF_TMP="$(mktemp -d)" || { printf 'SCAFFOLD-FAILED: mktemp -d\n'; exit 1; }
cp "$REPO_DIR/bump-sandbox-version.sh" "$REPO_DIR/bash-floor.sh" "$B_NOCONF_TMP/"
out="$(cd "$B_NOCONF_TMP" && bash ./bump-sandbox-version.sh no-conf 2>&1)"; rc=$?
if [[ $rc -ne 0 && "$out" == *'sandbox.conf not found'* \
      && ! -e "$B_NOCONF_TMP/migrations" && ! -e "$B_NOCONF_TMP/sandbox.conf" ]]; then
  pass "bump: no sandbox.conf beside it: refused, nothing made"
else
  fail "bump: no sandbox.conf beside it (rc=$rc, out: $out)"
fi
rm -rf "$B_NOCONF_TMP"

# PRJ-27: a bump that fails after writing its hook removes it and leaves the
# marker as it was, so the same slug works once the cause is gone: a chmod
# that fails (the first command after the hook is written) and a mktemp.
for shim in chmod mktemp; do
  B_FAIL_TMP="$(mktemp -d)" || { printf 'SCAFFOLD-FAILED: mktemp -d\n'; exit 1; }
  cp "$REPO_DIR/bump-sandbox-version.sh" "$REPO_DIR/bash-floor.sh" "$B_FAIL_TMP/"
  printf '# schema-version: 3\ncopilot=ON\n' > "$B_FAIL_TMP/sandbox.conf"
  cp "$B_FAIL_TMP/sandbox.conf" "$B_FAIL_TMP/before"
  out="$(cd "$B_FAIL_TMP" && PATH="$SHIM_TMP/$shim-fails:$PATH" bash ./bump-sandbox-version.sh retry-me 2>&1)"; rc=$?
  if [[ $rc -ne 0 && ! -e "$B_FAIL_TMP/migrations/004-retry-me.sh" ]] \
     && cmp -s "$B_FAIL_TMP/before" "$B_FAIL_TMP/sandbox.conf"; then
    pass "bump: a $shim that fails leaves no hook and the marker as it was (bugs review PRJ-27)"
  else
    fail "bump: a $shim that fails (rc=$rc; left: $(ls "$B_FAIL_TMP/migrations" 2>&1 | tr '\n' ' '); out: $out)"
  fi
  out="$(cd "$B_FAIL_TMP" && bash ./bump-sandbox-version.sh retry-me 2>&1)"; rc=$?
  if [[ $rc -eq 0 && -f "$B_FAIL_TMP/migrations/004-retry-me.sh" ]] \
     && grep -qx '# schema-version: 4' "$B_FAIL_TMP/sandbox.conf"; then
    pass "  … and the same slug then succeeds"
  else
    fail "  … and the same slug then (rc=$rc, out: $out)"
  fi
  rm -rf "$B_FAIL_TMP"
done

# PRJ-27: a sed that fails as it makes the new sandbox.conf, after mktemp has
# made the file it writes: the hook and that file are both removed, and
# sandbox.conf is as it was. Only the rewrite fails, the one sed whose
# arguments hold the new marker line; the sed that reads the old marker works.
# The shim leaves a file when it fails, which shows the hook was written (it is
# written before the rewrite) and then removed.
mkdir -p "$SHIM_TMP/sed-fails"
printf '#!/bin/sh\ncase "$*" in *"/# schema-version: "*) : > "%s"; exit 1 ;; esac\nexec %s "$@"\n' "$SHIM_TMP/sed-fails/hit" "$(command -v sed)" > "$SHIM_TMP/sed-fails/sed"
chmod +x "$SHIM_TMP/sed-fails/sed"
B_SED_TMP="$(mktemp -d)" || { printf 'SCAFFOLD-FAILED: mktemp -d\n'; exit 1; }
cp "$REPO_DIR/bump-sandbox-version.sh" "$REPO_DIR/bash-floor.sh" "$B_SED_TMP/"
printf '# schema-version: 3\ncopilot=ON\n' > "$B_SED_TMP/sandbox.conf"
cp "$B_SED_TMP/sandbox.conf" "$B_SED_TMP/before"
mkdir "$B_SED_TMP/t"
out="$(cd "$B_SED_TMP" && TMPDIR="$B_SED_TMP/t" PATH="$SHIM_TMP/sed-fails:$PATH" bash ./bump-sandbox-version.sh sed-fails 2>&1)"; rc=$?
left="$(ls -A "$B_SED_TMP/t")" hooks="$(ls -A "$B_SED_TMP/migrations" 2>&1)"
if [[ $rc -ne 0 && -f "$SHIM_TMP/sed-fails/hit" && -z "$hooks" && -z "$left" ]] \
   && cmp -s "$B_SED_TMP/before" "$B_SED_TMP/sandbox.conf"; then
  pass "bump: a sed that fails after mktemp leaves no hook, no temporary file and sandbox.conf as it was (bugs review PRJ-27)"
else
  fail "bump: a sed that fails after mktemp (rc=$rc; hooks: $hooks; left in TMPDIR: $left; out: $out)"
fi
rm -rf "$B_SED_TMP"

# PRJ-27: a write of sandbox.conf that fails part way, as on a full disk,
# leaves it neither the old file nor the new one. The new text is then the
# only whole copy, so it is kept, the hook with it, and the error names both,
# how to finish the bump and how to undo it from that copy. A cat that writes
# the first line of its file and fails with status 3 stands in for the disk;
# the hook's heredoc reaches cat on stdin and is passed through. The bump exits
# with the write's own status: the trap that keeps the files must not replace
# it, which under set -e a non-zero return of its own does.
mkdir -p "$SHIM_TMP/cat-partial"
printf '#!/bin/sh\nif [ $# -gt 0 ]; then head -n 1 -- "$1"; exit 3; fi\nexec %s\n' "$(command -v cat)" > "$SHIM_TMP/cat-partial/cat"
chmod +x "$SHIM_TMP/cat-partial/cat"
B_PART_TMP="$(mktemp -d)" || { printf 'SCAFFOLD-FAILED: mktemp -d\n'; exit 1; }
cp "$REPO_DIR/bump-sandbox-version.sh" "$REPO_DIR/bash-floor.sh" "$B_PART_TMP/"
printf '# schema-version: 3\ncopilot=ON\nkiro=OFF\n' > "$B_PART_TMP/sandbox.conf"
printf '# schema-version: 4\ncopilot=ON\nkiro=OFF\n' > "$B_PART_TMP/want"
mkdir "$B_PART_TMP/t"
out="$(cd "$B_PART_TMP" && TMPDIR="$B_PART_TMP/t" PATH="$SHIM_TMP/cat-partial:$PATH" bash ./bump-sandbox-version.sh part 2>&1)"; rc=$?
kept=("$B_PART_TMP"/t/*)
if [[ $rc -eq 3 && -f "$B_PART_TMP/migrations/004-part.sh" && ${#kept[@]} -eq 1 && -f "${kept[0]}" ]] \
   && cmp -s "$B_PART_TMP/want" "${kept[0]}" \
   && [[ "$out" == *"failed part way"* && "$out" == *"${kept[0]}"* && "$out" == *"004-part.sh"* && "$out" == *"back to 3"* ]]; then
  pass "bump: a write of sandbox.conf that fails part way keeps the hook and the new text, and names both (bugs review PRJ-27)"
else
  fail "bump: a write of sandbox.conf that fails part way (rc=$rc; hooks: $(ls "$B_PART_TMP/migrations" 2>&1 | tr '\n' ' '); in TMPDIR: $(ls -A "$B_PART_TMP/t" | tr '\n' ' '); out: $out)"
fi
rm -rf "$B_PART_TMP"

# PRJ-27: a sandbox.conf that cannot be written at all is no part-way write:
# nothing of it changed, so the hook and the temporary file go as for any other
# failure. Root writes a read-only file anyway, so this runs as another user.
if [[ "$(id -u)" == 0 ]]; then
  printf 'SKIP: bump with a read-only sandbox.conf (running as root)\n'
else
  B_RO_TMP="$(mktemp -d)" || { printf 'SCAFFOLD-FAILED: mktemp -d\n'; exit 1; }
  cp "$REPO_DIR/bump-sandbox-version.sh" "$REPO_DIR/bash-floor.sh" "$B_RO_TMP/"
  printf '# schema-version: 3\ncopilot=ON\n' > "$B_RO_TMP/sandbox.conf"
  cp "$B_RO_TMP/sandbox.conf" "$B_RO_TMP/before"
  chmod 444 "$B_RO_TMP/sandbox.conf"
  mkdir "$B_RO_TMP/t"
  out="$(cd "$B_RO_TMP" && TMPDIR="$B_RO_TMP/t" bash ./bump-sandbox-version.sh read-only 2>&1)"; rc=$?
  left="$(ls -A "$B_RO_TMP/t")"
  if [[ $rc -ne 0 && ! -e "$B_RO_TMP/migrations/004-read-only.sh" && -z "$left" && "$out" != *"failed part way"* ]] \
     && cmp -s "$B_RO_TMP/before" "$B_RO_TMP/sandbox.conf"; then
    pass "bump: a read-only sandbox.conf leaves no hook, no temporary file and the file as it was (bugs review PRJ-27)"
  else
    fail "bump: a read-only sandbox.conf (rc=$rc; hooks: $(ls "$B_RO_TMP/migrations" 2>&1 | tr '\n' ' '); left in TMPDIR: $left; out: $out)"
  fi
  rm -rf "$B_RO_TMP"
fi

# PRJ-27: a hook of the number the bump would write is already there (one
# whose bump did not finish, or one written by hand): refused, naming it, and
# nothing written. Writing a second hook of that number, both of which a sync
# runs, is what following the old "pick a different slug" advice did.
B_NUM_TMP="$(mktemp -d)" || { printf 'SCAFFOLD-FAILED: mktemp -d\n'; exit 1; }
cp "$REPO_DIR/bump-sandbox-version.sh" "$REPO_DIR/bash-floor.sh" "$B_NUM_TMP/"
printf '# schema-version: 3\ncopilot=ON\n' > "$B_NUM_TMP/sandbox.conf"
cp "$B_NUM_TMP/sandbox.conf" "$B_NUM_TMP/before"
mkdir -p "$B_NUM_TMP/migrations"
printf '#!/usr/bin/env bash\nexit 0\n' > "$B_NUM_TMP/migrations/004-other.sh"
out="$(cd "$B_NUM_TMP" && bash ./bump-sandbox-version.sh another 2>&1)"; rc=$?
if [[ $rc -ne 0 && "$out" == *004-other.sh* && ! -e "$B_NUM_TMP/migrations/004-another.sh" ]] \
   && cmp -s "$B_NUM_TMP/before" "$B_NUM_TMP/sandbox.conf"; then
  pass "bump: a hook of its number already there: refused, named, nothing written (bugs review PRJ-27)"
else
  fail "bump: a hook of its number already there (rc=$rc; $(ls "$B_NUM_TMP/migrations" | tr '\n' ' '); out: $out)"
fi
rm -rf "$B_NUM_TMP"

# PRJ-27: a hook stranded by a bump that failed before this fix, run again with
# the same slug, is named as the hook past the marker it is, not met with
# "pick a different slug", whose advice made a second hook of that number. Any
# number past the marker counts: a sync runs such a hook at every run.
B_STRAND_TMP="$(mktemp -d)" || { printf 'SCAFFOLD-FAILED: mktemp -d\n'; exit 1; }
cp "$REPO_DIR/bump-sandbox-version.sh" "$REPO_DIR/bash-floor.sh" "$B_STRAND_TMP/"
printf '# schema-version: 3\ncopilot=ON\n' > "$B_STRAND_TMP/sandbox.conf"
cp "$B_STRAND_TMP/sandbox.conf" "$B_STRAND_TMP/before"
mkdir -p "$B_STRAND_TMP/migrations"
printf '#!/usr/bin/env bash\nexit 0\n' > "$B_STRAND_TMP/migrations/005-again.sh"
out="$(cd "$B_STRAND_TMP" && bash ./bump-sandbox-version.sh again 2>&1)"; rc=$?
if [[ $rc -ne 0 && "$out" == *005-again.sh* && "$out" != *'pick a different slug'* ]] \
   && [[ "$(ls "$B_STRAND_TMP/migrations")" == 005-again.sh ]] \
   && cmp -s "$B_STRAND_TMP/before" "$B_STRAND_TMP/sandbox.conf"; then
  pass "bump: a hook past the marker, even of its own slug, is refused by its number (bugs review PRJ-27)"
else
  fail "bump: a hook past the marker (rc=$rc; $(ls "$B_STRAND_TMP/migrations" | tr '\n' ' '); out: $out)"
fi
rm -rf "$B_STRAND_TMP"
# Two hooks past the marker: both named, one at the marker not, and the marker
# the refusal offers is the higher one's, which leaves neither past it.
B_TWO_TMP="$(mktemp -d)" || { printf 'SCAFFOLD-FAILED: mktemp -d\n'; exit 1; }
cp "$REPO_DIR/bump-sandbox-version.sh" "$REPO_DIR/bash-floor.sh" "$B_TWO_TMP/"
printf '# schema-version: 3\ncopilot=ON\n' > "$B_TWO_TMP/sandbox.conf"
mkdir -p "$B_TWO_TMP/migrations"
for h in 003-at.sh 004-past.sh 005-further.sh; do printf '#!/usr/bin/env bash\nexit 0\n' > "$B_TWO_TMP/migrations/$h"; done
out="$(cd "$B_TWO_TMP" && bash ./bump-sandbox-version.sh two 2>&1)"; rc=$?
if [[ $rc -ne 0 && "$out" == *004-past.sh* && "$out" == *005-further.sh* && "$out" != *003-at.sh* \
      && "$out" == *'"# schema-version: 5"'* && ! -e "$B_TWO_TMP/migrations/004-two.sh" ]]; then
  pass "bump: two hooks past the marker are named, and the marker offered is the higher one's (bugs review PRJ-27)"
else
  fail "bump: two hooks past the marker (rc=$rc, out: $out)"
fi
rm -rf "$B_TWO_TMP"

# A bump whose closing messages cannot be printed (stdout closed) has already
# written its marker: its hook stays, so the marker never names a missing hook.
B_CLOSED_TMP="$(mktemp -d)" || { printf 'SCAFFOLD-FAILED: mktemp -d\n'; exit 1; }
cp "$REPO_DIR/bump-sandbox-version.sh" "$REPO_DIR/bash-floor.sh" "$B_CLOSED_TMP/"
printf '# schema-version: 3\ncopilot=ON\n' > "$B_CLOSED_TMP/sandbox.conf"
( cd "$B_CLOSED_TMP" && bash ./bump-sandbox-version.sh closed-out >&- 2>/dev/null ); rc=$?
if [[ -f "$B_CLOSED_TMP/migrations/004-closed-out.sh" ]] \
   && grep -qx '# schema-version: 4' "$B_CLOSED_TMP/sandbox.conf"; then
  pass "bump: with stdout closed, the hook and the marker are both written (bugs review PRJ-27)"
else
  fail "bump: with stdout closed (rc=$rc; $(ls "$B_CLOSED_TMP/migrations" 2>&1 | tr '\n' ' '); $(head -n 1 "$B_CLOSED_TMP/sandbox.conf"))"
fi
rm -rf "$B_CLOSED_TMP"

# PRJ-29: a marker written with a leading zero is a decimal number, not octal.
for padded in '010 011 11' '08 009 9'; do
  read -r p_marker p_nnn p_next <<<"$padded"
  B_PAD_TMP="$(mktemp -d)" || { printf 'SCAFFOLD-FAILED: mktemp -d\n'; exit 1; }
  cp "$REPO_DIR/bump-sandbox-version.sh" "$REPO_DIR/bash-floor.sh" "$B_PAD_TMP/"
  printf '# schema-version: %s\ncopilot=ON\n' "$p_marker" > "$B_PAD_TMP/sandbox.conf"
  out="$(cd "$B_PAD_TMP" && bash ./bump-sandbox-version.sh padded 2>&1)"; rc=$?
  if [[ $rc -eq 0 && -f "$B_PAD_TMP/migrations/$p_nnn-padded.sh" ]] \
     && grep -qx "# schema-version: $p_next" "$B_PAD_TMP/sandbox.conf"; then
    pass "bump: a marker of $p_marker is decimal: hook $p_nnn, marker $p_next (bugs review PRJ-29)"
  else
    fail "bump: a marker of $p_marker (rc=$rc; $(ls "$B_PAD_TMP/migrations" 2>&1 | tr '\n' ' '); $(head -n 1 "$B_PAD_TMP/sandbox.conf"); out: $out)"
  fi
  rm -rf "$B_PAD_TMP"
done

# 004: drop the removed rails= key; idempotent; comments untouched.
H4_TMP="$(mktemp -d)" || { printf 'SCAFFOLD-FAILED: mktemp -d\n'; exit 1; }
cat > "$H4_TMP/sandbox.conf" <<'EOF'
ruby=3.4.5
rails=7.1.0
# keep this comment
node=
EOF
p_timeout 10 bash "$REPO_DIR/migrations/004-drop-rails.sh" "$H4_TMP/sandbox.conf"; rc=$?
if [[ $rc -eq 0 ]] && ! grep -qE '^rails=' "$H4_TMP/sandbox.conf" \
   && grep -qx 'ruby=3.4.5' "$H4_TMP/sandbox.conf" \
   && grep -qx '# keep this comment' "$H4_TMP/sandbox.conf"; then
  pass "004 drop-rails: removes rails=, keeps ruby= and comments"
else
  fail "004 drop-rails: removes rails=, keeps ruby= and comments (rc=$rc)"
fi
before4="$(cat "$H4_TMP/sandbox.conf")"
p_timeout 10 bash "$REPO_DIR/migrations/004-drop-rails.sh" "$H4_TMP/sandbox.conf"; rc=$?
[[ $rc -eq 0 && "$before4" == "$(cat "$H4_TMP/sandbox.conf")" ]] \
  && pass "004 drop-rails: idempotent no-op on re-run, exit 0" \
  || fail "004 drop-rails: idempotent no-op on re-run, exit 0 (rc=$rc)"
# A blank line, and a last line with no newline: every line comes back.
H4B_TMP="$(mktemp -d)" || { printf 'SCAFFOLD-FAILED: mktemp -d\n'; exit 1; }
printf 'rails=7.1.0\n\n# after the blank line\nruby=3.4.5' > "$H4B_TMP/sandbox.conf"
p_timeout 10 bash "$REPO_DIR/migrations/004-drop-rails.sh" "$H4B_TMP/sandbox.conf"; rc=$?
if [[ $rc -eq 0 ]] && ! grep -qE '^rails=' "$H4B_TMP/sandbox.conf" \
   && [[ "$(grep -c '^$' "$H4B_TMP/sandbox.conf")" -eq 1 ]] \
   && grep -qx '# after the blank line' "$H4B_TMP/sandbox.conf" \
   && grep -qx 'ruby=3.4.5' "$H4B_TMP/sandbox.conf"; then
  pass "004 drop-rails: keeps a blank line, what follows it, and a last line with no newline"
else
  fail "004 drop-rails: lost a line after a blank one or at the end (rc=$rc): $(tr '\n' '|' < "$H4B_TMP/sandbox.conf")"
fi
# A mktemp that fails: exit 1, the file named, and left as it was.
H4F_TMP="$(mktemp -d)" || { printf 'SCAFFOLD-FAILED: mktemp -d\n'; exit 1; }
printf 'rails=7.1.0\nruby=3.4.5\n' > "$H4F_TMP/sandbox.conf"
cp "$H4F_TMP/sandbox.conf" "$H4F_TMP/before"
out="$(p_timeout 10 env PATH="$SHIM_TMP/mktemp-fails:$PATH" bash "$REPO_DIR/migrations/004-drop-rails.sh" "$H4F_TMP/sandbox.conf" 2>&1)"; rc=$?
if [[ $rc -eq 1 && "$out" == *"refusing to rewrite $H4F_TMP/sandbox.conf"* ]] \
   && cmp -s "$H4F_TMP/before" "$H4F_TMP/sandbox.conf"; then
  pass "004 drop-rails: a mktemp that fails exits 1, names the file and leaves it as it was"
else
  fail "004 drop-rails: a mktemp that fails (rc=$rc, out: $out)"
fi
rm -rf "$H4_TMP" "$H4B_TMP" "$H4F_TMP" "$SHIM_TMP"

printf '\n%d failure(s)\n' "$fails"
exit "$fails"
