#!/usr/bin/env bash
# tests/test-falsify-generate.sh — the oracle for tests/falsify/generate.sh.
#
# generate.sh enumerates mutants; this file is what stops it from enumerating the
# WRONG ones. The failure mode that matters is not a crash — it is an operator
# that quietly stops matching, because then every mutant is killed, the mutation
# score reads 100 %, and the tier reports that the hermetic suite is perfect. So
# the counts are pinned, per-operator coverage is asserted, and the bash -n gate
# is demonstrated as a no-op and shown to fail.
#
# Hermetic: no docker, no network. Every fixture is written into its own $TMP.
# The generator is never allowed to touch the repo — asserted, not assumed.
set -uo pipefail

TESTS_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ENGINE_DIR="$(cd "$TESTS_DIR/.." && pwd)"
if [[ ! -f "$ENGINE_DIR/build.sh" || ! -f "$ENGINE_DIR/sandbox.conf" ]]; then
  ENGINE_DIR="$(cd "$TESTS_DIR/../base" && pwd)"
fi
GEN="$TESTS_DIR/falsify/generate.sh"
ALL_OPS='cond-negate,logic-flip,return-flip,cmp-flip,stream-flip'
# The field separator, spelled out. A literal tab in a grep pattern in this file
# is one editor setting away from becoming spaces and matching nothing.
TAB=$'\t'

# shellcheck source=portability.sh
source "$TESTS_DIR/portability.sh"

TMP="$(mktemp -d)" || { printf 'SCAFFOLD-FAILED: mktemp -d\n'; exit 1; }
trap 'rm -rf "$TMP"' EXIT

fails=0
pass() { printf 'PASS: %s\n' "$1"; }
fail() { printf 'FAIL: %s\n' "$1"; fails=$((fails + 1)); }

sha_of_string() {   # $1 = text → sha1 of exactly that text, no trailing newline
  printf '%s' "$1" > "$TMP/.sha-in"
  p_sha1 "$TMP/.sha-in"
}

# Mutants only (stdout); diagnostics are dropped. Every assertion below reads
# this, never the generator's source text.
gen() { bash "$GEN" "$@" 2>/dev/null; }

if [[ ! -f "$GEN" ]]; then
  fail "tests/falsify/generate.sh exists"
  printf '\n%d failure(s)\n' "$fails"; exit "$fails"
fi
pass "tests/falsify/generate.sh exists"

# ── 1. the contract: four tab-separated fields, nothing else on stdout ─────────
cat > "$TMP/t.sh" <<'EOF'
#!/usr/bin/env bash
f() { [[ -n "$1" ]] && return 0 || return 1; }
warn() { printf 'nope\n' >&2; }
EOF

out="$(gen "$TMP/t.sh")"
grep -q '^cond-negate' <<<"$out" && pass "cond-negate emitted" || fail "cond-negate emitted"
grep -q '^logic-flip'  <<<"$out" && pass "logic-flip emitted"  || fail "logic-flip emitted"
grep -q '^return-flip' <<<"$out" && pass "return-flip emitted" || fail "return-flip emitted"

# Non-vacuous both ways: this fixture DOES contain a `>&2`, so "no stream-flip"
# is a real observation about the gate and not about the fixture. The paired
# assertion below proves the operator can fire on this very file.
if grep -q '^stream-flip' <<<"$out"; then
  fail "stream-flip is off by default"
else
  pass "stream-flip is off by default"
fi
if grep -q '^stream-flip' < <(FALSIFY_OPERATORS="$ALL_OPS" gen "$TMP/t.sh"); then
  pass "stream-flip fires on the same fixture when FALSIFY_OPERATORS names it"
else
  fail "stream-flip fires on the same fixture when FALSIFY_OPERATORS names it — the assertion above was vacuous"
fi

bad="$(printf '%s\n' "$out" | awk -F'\t' 'NF != 4 { n++ } END { print n+0 }')"
[[ "$bad" == "0" ]] \
  && pass "every stdout line carries exactly 4 tab-separated fields" \
  || fail "every stdout line carries exactly 4 tab-separated fields — $bad line(s) did not"

shape_bad="$(printf '%s\n' "$out" | awk -F'\t' '
  $1 !~ /^(cond-negate|logic-flip|return-flip|cmp-flip|stream-flip)$/ { n++; next }
  $2 !~ /^[0-9]+$/ { n++; next }
  # length()+[0-9a-f]+ rather than {40}: mawk 1.3.4-20200120, which ubuntu:22.04  # dialect-lint: allow awk-interval: this awk comment names the construct it avoids
  # ships and the bash-floor container therefore runs, has interval quantifiers
  # DISABLED by default, so /^[0-9a-f]{40}$/ matches no sha1 at all there and  # dialect-lint: allow awk-interval: this awk comment names the construct it avoids
  # every well-formed line counts as malformed. Found by the local layer floor
  # run: green on the 24.04 mawk here and on macOS, red at the floor.
  (length($3) != 40 || $3 !~ /^[0-9a-f]+$/) { n++ }
  END { print n+0 }')"
[[ "$shape_bad" == "0" ]] \
  && pass "field 1 is a known operator, field 2 a line number, field 3 a sha1" \
  || fail "field 1 is a known operator, field 2 a line number, field 3 a sha1 — $shape_bad bad line(s)"

# The tally is a diagnostic and must not pollute the machine-readable stream.
err="$(bash "$GEN" "$TMP/t.sh" 2>&1 >/dev/null)"
grep -q 'mutant(s)' <<<"$err" \
  && pass "the mutant/discard tally goes to stderr" \
  || fail "the mutant/discard tally goes to stderr"
if grep -qvE "^[a-z-]+${TAB}[0-9]+${TAB}[0-9a-f]{40}${TAB}" <<<"$out"; then
  fail "stdout carries mutants and nothing else"
else
  pass "stdout carries mutants and nothing else"
fi

# ── 2. field 3 is the sha1 of the TRIMMED original line ───────────────────────
sha_bad=0
sha_checked=0
while IFS=$'\t' read -r _op lineno sha _text; do
  [[ -n "${lineno:-}" ]] || continue
  orig="$(sed -n "${lineno}p" "$TMP/t.sh")"
  trimmed="${orig#"${orig%%[![:space:]]*}"}"
  trimmed="${trimmed%"${trimmed##*[![:space:]]}"}"
  want="$(sha_of_string "$trimmed")"
  sha_checked=$((sha_checked + 1))
  [[ "$sha" == "$want" ]] || sha_bad=$((sha_bad + 1))
done <<<"$out"
(( sha_checked > 0 )) \
  && pass "checked $sha_checked mutant identity hash(es)" \
  || fail "checked 0 identity hashes — the loop matched nothing"
[[ "$sha_bad" == "0" ]] \
  && pass "field 3 is the sha1 of the trimmed original line" \
  || fail "field 3 is the sha1 of the trimmed original line — $sha_bad mismatch(es)"

# ── 3. one mutant per token OCCURRENCE, not per line ──────────────────────────
cat > "$TMP/two.sh" <<'EOF'
#!/usr/bin/env bash
a() { true && true && true; }
EOF
n_lf="$(gen "$TMP/two.sh" | grep -c '^logic-flip' || true)"
[[ "$n_lf" == "2" ]] \
  && pass "two && on one line yield two logic-flip mutants (per occurrence, not per line)" \
  || fail "two && on one line yield two logic-flip mutants — got $n_lf"
n_distinct="$(gen "$TMP/two.sh" | grep '^logic-flip' | cut -f4 | sort -u | wc -l | tr -d ' ')"
[[ "$n_distinct" == "2" ]] \
  && pass "the two logic-flip mutants differ (a different occurrence was flipped)" \
  || fail "the two logic-flip mutants differ — got $n_distinct distinct text(s)"

# ── 4. < and > flip only inside [[ ]] / (( )) spans ───────────────────────────
cat > "$TMP/cmp.sh" <<'EOF'
#!/usr/bin/env bash
t1() { [[ "$1" < "$2" ]]; }
t2() { (( $1 > $2 )); }
t3() { cat /etc/hosts > /dev/null; }
t4() { read -r l < /etc/hosts; }
t5() { printf '%s' "$(( 1 << 3 ))"; }
EOF
cmp_lines="$(FALSIFY_OPERATORS="$ALL_OPS" gen "$TMP/cmp.sh" | grep '^cmp-flip' | cut -f2 | sort -u | tr '\n' ' ')"
[[ "$cmp_lines" == "2 3 " ]] \
  && pass "< and > flip inside [[ ]] and (( )) only (lines: $cmp_lines)" \
  || fail "< and > flip inside [[ ]] and (( )) only — cmp-flip landed on lines: ${cmp_lines:-none}"

# ── 5. skips: shebang, full-line comment, trailing comment, heredoc body ──────
# Every skipped construct here contains a token the generator WOULD otherwise
# mutate, and the file ends with a sentinel line that must still be mutated —
# without it, "no mutants in the heredoc" would pass by emitting nothing at all.
cat > "$TMP/skip.sh" <<'SKIPEOF'
#!/usr/bin/env bash && return 0
# a full-line comment with && and return 0 and [[ -n x ]] in it
code() { true && true; }   # trailing && comment with return 0
cat > /dev/null <<'INNER'
body && line with return 0
[[ -n "$x" ]] || exit 1
INNER
grep -q x <<<"a && b" || true
sentinel() { true && true; }
SKIPEOF

skip_out="$(gen "$TMP/skip.sh")"
skip_lines="$(cut -f2 <<<"$skip_out" | sort -un | tr '\n' ' ')"
for forbidden in 1 2 5 6 7; do
  if grep -qE "^[a-z-]+${TAB}$forbidden${TAB}" <<<"$skip_out"; then
    fail "line $forbidden is skipped (shebang/comment/heredoc body/terminator) — a mutant was emitted there"
  else
    pass "line $forbidden is skipped (shebang/comment/heredoc body/terminator)"
  fi
done
n3="$(grep -cE "^logic-flip${TAB}3${TAB}" <<<"$skip_out" || true)"
[[ "$n3" == "1" ]] \
  && pass "a trailing comment's && is skipped while the code's && is mutated (line 3: 1 mutant)" \
  || fail "a trailing comment's && is skipped while the code's && is mutated — line 3 yielded $n3"
grep -qE "^logic-flip${TAB}3${TAB}.*# trailing && comment" <<<"$skip_out" \
  && pass "the trailing comment survives into the mutated line unchanged" \
  || fail "the trailing comment survives into the mutated line unchanged"
grep -qE "^logic-flip${TAB}9${TAB}" <<<"$skip_out" \
  && pass "the sentinel line after the heredoc terminator IS mutated (skips above are not vacuous)" \
  || fail "the sentinel line after the heredoc terminator IS mutated — the heredoc swallowed the rest of the file (skip lines: ${skip_lines:-none})"
grep -qE "^logic-flip${TAB}8${TAB}" <<<"$skip_out" \
  && pass "a <<< herestring is not read as a heredoc opener" \
  || fail "a <<< herestring is not read as a heredoc opener — line 8 yielded nothing"

# ── 5b. `${#` is a length, not a comment (bugs review TST-76) ─────────────────
# A '#' opens a comment only at the start of a word, and a `{` before it starts
# none: `{` is the reserved word only with a blank after it. Taken for a
# comment, the `#` of `${#` ended the line, and nothing after it was damaged.
cat > "$TMP/len.sh" <<'LENEOF'
# a comment from column 0 that ends in a brace, && return 0 in it {
f() {
  (( ${#a[@]} )) || return 0
  x=${#a} && y=${#} && true
  { true; } # a brace group's own comment, && return 0 in it
}
LENEOF
len_out="$(gen "$TMP/len.sh")"
grep -qE "^logic-flip${TAB}3${TAB}" <<<"$len_out" && grep -qE "^return-flip${TAB}3${TAB}" <<<"$len_out" \
  && pass "TST-76: the || and the return after \${#a[@]} are mutated" \
  || fail "TST-76: the || and the return after \${#a[@]} are mutated — line 3 yielded: $(grep -E "^[a-z-]+${TAB}3${TAB}" <<<"$len_out" | cut -f1 | tr '\n' ' ')"
n4="$(grep -cE "^logic-flip${TAB}4${TAB}" <<<"$len_out" || true)"
[[ "$n4" == 2 ]] \
  && pass "TST-76: both && after \${#a} and \${#} are mutated (line 4: 2 mutants)" \
  || fail "TST-76: both && after \${#a} and \${#} are mutated — line 4 yielded $n4"
for l in 1 5; do
  grep -qE "^[a-z-]+${TAB}$l${TAB}" <<<"$len_out" \
    && fail "a comment, from column 0 ending in { or after a brace group, is still a comment — line $l yielded a mutant" \
    || pass "a comment, from column 0 ending in { or after a brace group, is still a comment (line $l)"
done
# The generator skips a full-line comment before it scans, so line 1 above never
# reaches the scan's own column-0 rule: asked directly, the scan must still end
# a line that is a comment from its first character.
n0="$(bash -c 'source "$1" >/dev/null 2>&1; falsify_scan_line "# x && return 0 {"; printf "%s" "${#SCAN_OPS[@]}"' _ "$GEN")"
[[ "$n0" == 0 ]] \
  && pass "the scan ends at a # in column 0, whatever the line ends with" \
  || fail "the scan ends at a # in column 0, whatever the line ends with — it found $n0 mutation site(s)"
# Nor does `!` start a word before a `#` (`${!#}`), nor a `(` that follows a
# word character: a regex group in `[[ … =~ ]]` or an extglob, `*(#|$)`. A
# subshell's `(` follows a blank or an operator (bugs review TST-77).
cat > "$TMP/len2.sh" <<'LENEOF'
f() {
  [[ "$x" =~ ^[[:space:]]*(#|$) ]] && return 0
  y=${!#} && true
  ( true ) #c && return 0
  x=$(#c && return 0
    date)
  a=(#c || true
    1 2)
}
LENEOF
len2_out="$(gen "$TMP/len2.sh")"
grep -qE "^logic-flip${TAB}2${TAB}" <<<"$len2_out" && grep -qE "^logic-flip${TAB}3${TAB}" <<<"$len2_out" \
  && pass "TST-77: the && after a regex's (# and after \${!#} are mutated" \
  || fail "TST-77: the && after a regex's (# and after \${!#} are mutated — lines 2 and 3 yielded: $(grep -E "^[a-z-]+${TAB}[23]${TAB}" <<<"$len2_out" | cut -f1,2 | tr '\t\n' ': ')"
# … but a `(` that opens a command substitution, an array or a subshell is no
# pattern: the # after it opens a comment, as bash reads it.
for l in 4 5 7; do
  grep -qE "^logic-flip${TAB}$l${TAB}" <<<"$len2_out" \
    && fail "a comment after a subshell, a \$( or an =( is still a comment — line $l yielded a logic-flip" \
    || pass "a comment after a subshell, a \$( or an =( is still a comment (line $l)"
done

# ── 6. the bash -n gate, DEMONSTRATED ────────────────────────────────────────
# Driven through falsify_check_syntax — the same function falsify_generate's loop
# calls — by sourcing the generator rather than re-implementing the check.
cat > "$TMP/gate.sh" <<'EOF'
#!/usr/bin/env bash
f() {
  if [[ -n "$1" ]]; then
    printf 'x\n'
  fi
}
f "$@"
EOF

malformed=(
  '  if [[ -n "$1" ]]; then )'
  '  fi'
  '  x=$( '
)
wellformed=(
  '  if [[ ! -n "$1" ]]; then'
  '  if ! [[ -n "$1" ]]; then'
  '  if [[ -z "$1" ]]; then'
  '  if true; then'
  '  if [[ -n "$1" ]] && [[ -n "$2" ]]; then'
)

# Ground truth, established independently of the generator: each malformed
# candidate really does break the file, each well-formed one really does not.
gt_bad=0
for cand in "${malformed[@]}"; do
  { head -n 2 "$TMP/gate.sh"; printf '%s\n' "$cand"; tail -n +4 "$TMP/gate.sh"; } > "$TMP/gt.sh"
  bash -n "$TMP/gt.sh" 2>/dev/null && gt_bad=$((gt_bad + 1))
done
[[ "$gt_bad" == "0" ]] \
  && pass "all 3 malformed candidates are genuinely unparseable (ground truth)" \
  || fail "all 3 malformed candidates are genuinely unparseable — $gt_bad of them parse, so the gate demo below proves nothing"

FALSIFY_TMPDIR="$TMP/scratch"
export FALSIFY_TMPDIR
# shellcheck source=falsify/generate.sh
source "$GEN"

discarded=0
for cand in "${malformed[@]}"; do
  falsify_check_syntax "$TMP/gate.sh" 3 "$cand" || discarded=$((discarded + 1))
done
[[ "$discarded" == "3" ]] \
  && pass "the bash -n gate discards 3/3 malformed candidates" \
  || fail "the bash -n gate discards 3/3 malformed candidates — discarded $discarded"

accepted=0
for cand in "${wellformed[@]}"; do
  falsify_check_syntax "$TMP/gate.sh" 3 "$cand" && accepted=$((accepted + 1))
done
[[ "$accepted" == "5" ]] \
  && pass "the bash -n gate accepts 5/5 well-formed candidates" \
  || fail "the bash -n gate accepts 5/5 well-formed candidates — accepted $accepted"

# THE DEMONSTRATION. A gate that discarded nothing would still let the 5/5
# assertion pass, so the 3/3 assertion is the one that has to be shown to break.
# Mirror the real layout (falsify/generate.sh beside ../portability.sh) so the
# copy resolves its own source line, then turn the `bash -n` call into `true`.
mkdir -p "$TMP/mirror/falsify"
cp "$TESTS_DIR/portability.sh" "$TMP/mirror/portability.sh"
sed 's|bash -n "\$_FALSIFY_SYNTAX_TMP" 2>/dev/null|true|' "$GEN" \
  > "$TMP/mirror/falsify/generate.sh"
if grep -q 'bash -n "\$_FALSIFY_SYNTAX_TMP"' "$TMP/mirror/falsify/generate.sh"; then
  fail "the no-op-gate fixture was rewritten — the demonstration below is vacuous"
else
  pass "the no-op-gate fixture was rewritten (bash -n replaced by true)"
fi
nooped="$(
  FALSIFY_TMPDIR="$TMP/scratch2"
  # shellcheck source=/dev/null
  source "$TMP/mirror/falsify/generate.sh"
  n=0
  for cand in '  if [[ -n "$1" ]]; then )' '  fi' '  x=$( '; do
    falsify_check_syntax "$TMP/gate.sh" 3 "$cand" && n=$((n + 1))
  done
  printf '%s' "$n"
)"
[[ "$nooped" == "3" ]] \
  && pass "with the gate stubbed out, all 3 malformed candidates are accepted — the 3/3 assertion reads the gate's real verdict" \
  || fail "with the gate stubbed out, only $nooped/3 malformed candidates were accepted — the 3/3 assertion is not reading the gate"

# ── 7. the DISCARD path is reachable end to end ──────────────────────────────
# The gate above is a function; this proves falsify_generate's loop actually
# routes a rejected candidate to the tally instead of printing it. Break one
# operator's replacement text so it cannot parse, then watch the whole pipeline.
sed "s|_falsify_tok cond-negate \"\$i\" 2 '\[\[ !'|_falsify_tok cond-negate \"\$i\" 2 '[[ !)'|" \
  "$GEN" > "$TMP/mirror/falsify/broken.sh"
if grep -qF "'[[ !)'" "$TMP/mirror/falsify/broken.sh"; then
  pass "the broken-operator fixture was rewritten"
else
  fail "the broken-operator fixture was rewritten — the assertions below are vacuous"
fi
broken_err="$(bash "$TMP/mirror/falsify/broken.sh" "$TMP/t.sh" 2>&1 >"$TMP/broken.out")"
grep -q 'DISCARD' <<<"$broken_err" \
  && pass "a malformed candidate is reported as DISCARD on stderr" \
  || fail "a malformed candidate is reported as DISCARD on stderr"
grep -qE 'mutant\(s\), [1-9][0-9]* discarded' <<<"$broken_err" \
  && pass "the discard tally is non-zero when a candidate does not parse" \
  || fail "the discard tally is non-zero when a candidate does not parse — got: $broken_err"
if grep -q '^cond-negate' "$TMP/broken.out"; then
  fail "a discarded candidate never reaches stdout"
else
  pass "a discarded candidate never reaches stdout"
fi

# ── 7b. a gate that CANNOT RUN is not a discard ──────────────────────────────
# `bash -n` answers three different ways and the generator must not flatten them:
# rc 0 parses, rc 2 is a real syntax error, and anything else means bash never
# judged the candidate at all — an unreadable scratch file, or the shape a failed
# fork takes under memory/process pressure. Treating the third as a discard turns
# load into a QUIETLY SMALLER corpus reported with a successful exit code, which
# is the one failure a mutation tier must never have.
#
# Demonstrated by making the gate un-runnable (rc 127) rather than argued: the
# generator must exit non-zero and name the cause, and must NOT report a tally.
# IN $TMP, NOT IN THE REPO. The rewritten copy used to be dropped beside the
# original as tests/falsify/tmp-cantrun-$$.sh, because generate.sh sources
# `../portability.sh` relative to its own directory and a copy anywhere else
# could not find it. That put the ONLY write this suite makes outside mktemp
# into the developer's working tree -- and verify-on-host.sh's Phase 5 mounts
# that tree :ro into the bash-floor container, where the redirect simply fails
# and every assertion below it reports on a file that was never written
# ("No such file or directory", measured 2026-08-28). The layout is reproduced
# instead: a falsify/ directory with portability.sh as its sibling, which is all
# the copy needs to resolve its source line.
cantrun_root="$TMP/cantrun"
mkdir -p "$cantrun_root/falsify"
# $TESTS_DIR, not $ENGINE_DIR/tests: tests/ sits beside the engine in one repo
# and inside it in the other, and the mirror fixture 70 lines above already
# resolves this file the layout-independent way.
cp "$TESTS_DIR/portability.sh" "$cantrun_root/portability.sh"
cantrun="$cantrun_root/falsify/generate.sh"
sed 's|bash -n "\$_FALSIFY_SYNTAX_TMP" 2>/dev/null|bash -n /nonexistent/nope.sh 2>/dev/null|' \
  "$GEN" > "$cantrun"
if grep -q 'nonexistent/nope.sh' "$cantrun"; then
  pass "the un-runnable-gate fixture was rewritten"
else
  fail "the un-runnable-gate fixture was rewritten — the demonstration below is vacuous"
fi
cr_out="$(bash "$cantrun" "$ENGINE_DIR/tools-lib.sh" 2>"$TMP/cantrun.err")"; cr_rc=$?
rm -rf "$cantrun_root"
(( cr_rc != 0 )) \
  && pass "a gate that cannot run FAILS the generation (rc=$cr_rc)" \
  || fail "a gate that cannot run FAILS the generation — got rc=0, so a short corpus would be reported as a complete one"
[[ -z "$cr_out" ]] \
  && pass "…and emits no mutants to stdout" \
  || fail "…and emits no mutants to stdout (got $(grep -c . <<<"$cr_out"))"
grep -q 'could not run' "$TMP/cantrun.err" \
  && pass "…and says the gate could not run, rather than blaming the candidate" \
  || fail "…and says the gate could not run — stderr: $(head -2 "$TMP/cantrun.err" | tr '\n' '|')"
! grep -q 'discarded' "$TMP/cantrun.err" \
  && pass "…and reports no discard tally, which would read as a completed run" \
  || fail "…and reports no discard tally — got: $(grep -o '[0-9]* mutant(s), [0-9]* discarded' "$TMP/cantrun.err")"

# ── 8. the pinned counts, all five operators ─────────────────────────────────
# A regression fence, not a fact about these files. If a target's real content
# changes, the number moves legitimately and is updated here. What must NOT
# happen quietly is an operator that stops matching: that shows up as a smaller
# count here instead of as "the suite kills everything".
#
# tools-lib.sh moved 17 -> 18 when `stream-flip` gained its reverse direction
# (stdout -> `>&2`), which the tier needed to reach historical hole #6. The
# default four-operator corpus is unchanged at 249 — stream-flip is opt-in.
#
# bash-floor.sh moved 12 -> 13 when the span scanner learned to carry `[[`/`((`
# depth across a backslash continuation (backlog F9). Before that, the `<` in
# bash-floor.sh: `BASH_VERSINFO[1] < AI_CONTAINERS_BASH_FLOOR_MINOR` — inside the
# multi-line arithmetic condition that IS this
# repo's bash floor check — was unreachable by any mutant. The fix is strictly
# additive: measured before/after, exactly one mutant gained, none lost.
#
# It moved 13 -> 31 when the file gained `_whole_paths()` and `own_git()` with the
# container copies (pull request 513). Measured against f30d5ab5: all 13 are still
# there, and the 18 others lie in the 45 lines that were added at the end.
declare -A PINNED=(
  ["$ENGINE_DIR/tools-lib.sh"]=18
  ["$ENGINE_DIR/bash-floor.sh"]=31
  ["$ENGINE_DIR/shared-files.sh"]=5
)
for target in "$ENGINE_DIR/tools-lib.sh" "$ENGINE_DIR/bash-floor.sh" "$ENGINE_DIR/shared-files.sh"; do
  want="${PINNED[$target]}"
  got="$(FALSIFY_OPERATORS="$ALL_OPS" gen "$target" | grep -c . || true)"
  [[ "$got" == "$want" ]] \
    && pass "$(basename "$target"): $want mutant(s) under all five operators" \
    || fail "$(basename "$target"): expected $want mutant(s) under all five operators, got $got"
  d="$(FALSIFY_OPERATORS="$ALL_OPS" bash "$GEN" "$target" 2>&1 >/dev/null \
        | sed -n 's/.*mutant(s), \([0-9]*\) discarded.*/\1/p')"
  [[ "$d" == "0" ]] \
    && pass "$(basename "$target"): 0 candidates discarded by bash -n" \
    || fail "$(basename "$target"): expected 0 discards, got ${d:-unknown} — the generator emits malformed output"
done

# The pin has to be sensitive to an operator going missing, or it fences
# nothing. Drop one operator and the number must move.
reduced="$(FALSIFY_OPERATORS='logic-flip,return-flip,cmp-flip,stream-flip' \
             gen "$ENGINE_DIR/tools-lib.sh" | grep -c . || true)"
[[ "$reduced" != "17" ]] \
  && pass "dropping one operator changes tools-lib.sh's count ($reduced != 17) — the pin is sensitive" \
  || fail "dropping cond-negate left tools-lib.sh at 17 — the pinned count cannot detect a dead operator"

# ── 9. every operator is alive somewhere in the staged targets ────────────────
allout="$(for target in "$ENGINE_DIR/tools-lib.sh" "$ENGINE_DIR/bash-floor.sh" \
                        "$ENGINE_DIR/shared-files.sh"; do
            FALSIFY_OPERATORS="$ALL_OPS" gen "$target"
          done)"
for op in cond-negate logic-flip return-flip cmp-flip stream-flip; do
  grep -q "^$op${TAB}" <<<"$allout" \
    && pass "$op produced at least one mutant across the three pinned targets" \
    || fail "$op produced no mutant across the three pinned targets — the operator is dead"
done

# ── 10. every emitted mutant parses, verified INDEPENDENTLY ──────────────────
# Not via falsify_check_syntax: asserting a generator's output with the
# generator's own checker is assert f(x) == f(x). This rebuilds the file with
# head/tail and parses it.
mut_checked=0; mut_bad=0; changed_bad=0; mut_emitted=0
for src in "$ENGINE_DIR/tools-lib.sh" "$ENGINE_DIR/bash-floor.sh" "$ENGINE_DIR/shared-files.sh"; do
  while IFS=$'\t' read -r _op lineno _sha text; do
    mut_emitted=$((mut_emitted + 1))
    [[ -n "${lineno:-}" ]] || continue
    { head -n $((lineno - 1)) "$src"; printf '%s\n' "$text"; tail -n +$((lineno + 1)) "$src"; } \
      > "$TMP/applied.sh"
    bash -n "$TMP/applied.sh" 2>/dev/null || mut_bad=$((mut_bad + 1))
    [[ "$text" == "$(sed -n "${lineno}p" "$src")" ]] && changed_bad=$((changed_bad + 1))
    mut_checked=$((mut_checked + 1))
  done < <(FALSIFY_OPERATORS="$ALL_OPS" gen "$src")
done
# Derived from PINNED, not a second hardcoded total: 34 and 12 were two
# statements of the same fact, and raising the pinned count left this one
# stale — the exact drift this repo removes wherever it finds it.
mut_expected=0
for _t in "${!PINNED[@]}"; do mut_expected=$(( mut_expected + PINNED[$_t] )); done
# TWO facts, told apart, because one number cannot say which went wrong. A
# generator that emitted fewer rows and a walk that could not read the rows it
# was given are different defects with different owners, and the single
# walked-vs-pinned comparison this replaced reported both as the same sentence —
# which cost an hour on a macOS host where the emitted count was the one that
# moved.
[[ "$mut_emitted" == "$mut_expected" ]] \
  && pass "the generator emitted all $mut_expected mutants of the three pinned targets" \
  || fail "the generator emitted $mut_emitted of $mut_expected mutants across the three pinned targets — the GENERATOR came up short, not the walk"
[[ "$mut_checked" == "$mut_emitted" ]] \
  && pass "independently re-applied every one of the $mut_emitted rows emitted" \
  || fail "independently re-applied $mut_checked of the $mut_emitted rows emitted — $((mut_emitted - mut_checked)) row(s) carried no line number, so the generator's output is malformed"
[[ "$mut_bad" == "0" ]] \
  && pass "every emitted mutant parses when applied to the real file" \
  || fail "every emitted mutant parses when applied to the real file — $mut_bad did not"
[[ "$changed_bad" == "0" ]] \
  && pass "every emitted mutant actually changes its line" \
  || fail "every emitted mutant actually changes its line — $changed_bad were identical to the original"

# ── 11. the generator never writes to its target ─────────────────────────────
before="$(for f in "$ENGINE_DIR/tools-lib.sh" "$ENGINE_DIR/bash-floor.sh" \
                   "$ENGINE_DIR/shared-files.sh"; do p_sha1 "$f"; p_stat_meta "$f"; done)"
FALSIFY_OPERATORS="$ALL_OPS" gen "$ENGINE_DIR/tools-lib.sh" >/dev/null
FALSIFY_OPERATORS="$ALL_OPS" gen "$ENGINE_DIR/bash-floor.sh" >/dev/null
FALSIFY_OPERATORS="$ALL_OPS" gen "$ENGINE_DIR/shared-files.sh" >/dev/null
after="$(for f in "$ENGINE_DIR/tools-lib.sh" "$ENGINE_DIR/bash-floor.sh" \
                  "$ENGINE_DIR/shared-files.sh"; do p_sha1 "$f"; p_stat_meta "$f"; done)"
[[ -n "$before" && "$before" == "$after" ]] \
  && pass "generating mutants leaves the target files byte-identical" \
  || fail "generating mutants leaves the target files byte-identical — content or metadata changed"

# ── 12. failure modes are loud ───────────────────────────────────────────────
bash "$GEN" >"$TMP/o" 2>"$TMP/e"; rc=$?
[[ "$rc" != "0" ]] && pass "no argument exits non-zero (got $rc)" || fail "no argument exits non-zero"
[[ ! -s "$TMP/o" ]] && pass "no argument prints nothing to stdout" || fail "no argument prints nothing to stdout"
grep -qi usage "$TMP/e" && pass "no argument prints a usage line to stderr" || fail "no argument prints a usage line to stderr"

bash "$GEN" "$TMP/definitely-absent.sh" >"$TMP/o" 2>"$TMP/e"; rc=$?
[[ "$rc" != "0" ]] && pass "a missing file exits non-zero (got $rc)" || fail "a missing file exits non-zero"
[[ ! -s "$TMP/o" ]] && pass "a missing file prints nothing to stdout" || fail "a missing file prints nothing to stdout"

FALSIFY_OPERATORS='cond-negate,nope-flip' bash "$GEN" "$TMP/t.sh" >"$TMP/o" 2>"$TMP/e"; rc=$?
[[ "$rc" != "0" ]] && pass "an unknown operator name exits non-zero (got $rc)" || fail "an unknown operator name exits non-zero"
[[ ! -s "$TMP/o" ]] \
  && pass "an unknown operator name generates nothing rather than a silent subset" \
  || fail "an unknown operator name generates nothing rather than a silent subset"
grep -q 'nope-flip' "$TMP/e" \
  && pass "the error names the unknown operator" || fail "the error names the unknown operator"

FALSIFY_OPERATORS='' bash "$GEN" "$TMP/t.sh" >"$TMP/o" 2>"$TMP/e"; rc=$?
# An empty value means the caller asked for an empty set, which can only ever
# produce an empty corpus. Same rule the integration runner applies to a
# selection that matches no case: refuse, do not report success having done
# nothing. (Unset, by contrast, means "use the defaults" — asserted in §1.)
[[ "$rc" != "0" ]] \
  && pass "an empty FALSIFY_OPERATORS is refused rather than silently generating nothing (got $rc)" \
  || fail "an empty FALSIFY_OPERATORS is refused rather than silently generating nothing"

# ── 13. an explicit operator subset emits only that operator ─────────────────
sub="$(FALSIFY_OPERATORS='logic-flip' gen "$ENGINE_DIR/tools-lib.sh")"
sub_ops="$(cut -f1 <<<"$sub" | sort -u | tr '\n' ' ')"
[[ "$sub_ops" == "logic-flip " ]] \
  && pass "FALSIFY_OPERATORS=logic-flip emits logic-flip only" \
  || fail "FALSIFY_OPERATORS=logic-flip emits logic-flip only — got: ${sub_ops:-none}"
full_lf="$(FALSIFY_OPERATORS="$ALL_OPS" gen "$ENGINE_DIR/tools-lib.sh" | grep -c '^logic-flip' || true)"
sub_lf="$(grep -c '^logic-flip' <<<"$sub" || true)"
[[ "$sub_lf" == "$full_lf" && "$sub_lf" != "0" ]] \
  && pass "the subset run yields the same $sub_lf logic-flip mutant(s) as the full run" \
  || fail "the subset run yields the same logic-flip mutants as the full run — $sub_lf vs $full_lf"

# stream-flip must remain reachable per target, which is the whole reason it is
# gated rather than deleted.
sf="$(FALSIFY_OPERATORS='stream-flip' gen "$ENGINE_DIR/bash-floor.sh" | grep -c '^stream-flip' || true)"
[[ "$sf" == "2" ]] \
  && pass "stream-flip alone yields bash-floor.sh's 2 stderr redirections" \
  || fail "stream-flip alone yields bash-floor.sh's 2 stderr redirections — got $sf"

# ── stmt-delete: one whole simple statement replaced by `:` (GAP-4) ───────────
# The operator shaped like historical holes #3 and #4, a behaviour silently
# missing. Off by default and opt-in per target, like stream-flip. It fires only
# on a line that is one complete simple command: never a compound-command
# keyword, a case arm, a brace, a function header, a continuation (either half),
# a heredoc opener or its body.
cat > "$TMP/sd.sh" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
f() {
  local a="$1"
  mkdir -p "$a"   # make it
  if [[ -n "$a" ]]; then
    printf '%s\n' "$a"
  fi
  case "$a" in
    x) echo x ;;
    *) : ;;
  esac
  cmd --long \
    --opt
  echo one | sort
  cat <<EOT
body line
EOT
  return 0
}
f "$@"
EOF
sd="$(FALSIFY_OPERATORS='stmt-delete' gen "$TMP/sd.sh")"
sd_lines="$(cut -f2 <<<"$sd" | tr '\n' ' ')"
[[ "$sd_lines" == "2 4 5 7 15 19 21 " ]] \
  && pass "stmt-delete fires on exactly the seven simple statements" \
  || fail "stmt-delete fires on exactly the seven simple statements (2 4 5 7 15 19 21) — got: ${sd_lines:-none}"
sd5="$(awk -F'\t' '$2 == 5 { print $4 }' <<<"$sd")"
[[ "$sd5" == "  :" ]] \
  && pass "stmt-delete keeps the indentation and drops the statement and its comment" \
  || fail "stmt-delete keeps the indentation and drops the statement and its comment — line 5 became '$sd5'"
[[ "$(awk -F'\t' '$2 == 5 { print $3 }' <<<"$sd")" == "$(sha_of_string 'mkdir -p "$a"   # make it')" ]] \
  && pass "a stmt-delete identity is the sha1 of the original trimmed line" \
  || fail "a stmt-delete identity is the sha1 of the original trimmed line"
if grep -q '^stmt-delete' < <(gen "$TMP/sd.sh"); then
  fail "stmt-delete is off by default"
else
  pass "stmt-delete is off by default"
fi
# Never inside a literal that spans lines: a multi-line quoted string (an awk
# program) or an array literal's elements are data, and `:` there edits the
# data instead of deleting a statement. One-line guards and arithmetic ARE
# statements: `[[ … ]] && return 1` missing is the commonest silent hole.
cat > "$TMP/sd2.sh" <<'EOF'
#!/usr/bin/env bash
RULES=(
  'one|two'
  "three"
)
awk '
  { print $1 }
  END { exit 0 }
' "$f"
printf '%s
' "a multi-line double-quoted string"
[[ -z "$x" ]] && return 1
(( n++ ))
echo after
b=(
  $(seq 3)
  'elem'
)
echo $'it\'s'
echo one;# don't
echo two
v="$(
  echo "it's"
)"
echo three
EOF
sd2_lines="$(FALSIFY_OPERATORS='stmt-delete' gen "$TMP/sd2.sh" | cut -f2 | tr '\n' ' ')"
[[ "$sd2_lines" == "12 13 14 19 20 21 25 " ]] \
  && pass "stmt-delete skips array literals and multi-line strings, and takes one-line guards" \
  || fail "stmt-delete skips array literals and multi-line strings, and takes one-line guards (12 13 14 19 20 21 25) — got: ${sd2_lines:-none}"
sd_all="$(FALSIFY_OPERATORS="$ALL_OPS,stmt-delete" gen "$TMP/sd.sh" | grep -c '^stmt-delete' || true)"
[[ "$sd_all" == "7" ]] \
  && pass "stmt-delete composes with the other operators (7 mutants alongside them)" \
  || fail "stmt-delete composes with the other operators — got $sd_all"

# ── FALSIFY_FUNCTIONS: the per-function mutation unit (GAP-3) ────────────────
# An EXECUTED-PARTIAL target's tests run some functions only (extracted, or
# called), so only those functions' bodies are mutated: anything else would
# survive as noise. The body is the header line to the first line at the
# header's own indentation that is `}`.
cat > "$TMP/fn.sh" <<'EOF'
#!/usr/bin/env bash
top() { [[ -n "$1" ]] && return 0; }
inside() {
  [[ -n "$1" ]] && echo yes
  if [[ "$1" == x ]]; then
    return 1
  fi
}
  nested() {
    [[ -z "$1" ]] || exit 1
  }
outside_after() {
  [[ -z "$2" ]] && return 0
}
[[ -n "$TOP" ]] && echo top-level
EOF
fn_lines="$(FALSIFY_FUNCTIONS=inside gen "$TMP/fn.sh" | cut -f2 | sort -un | tr '\n' ' ')"
[[ "$fn_lines" == "4 5 6 " ]] \
  && pass "FALSIFY_FUNCTIONS=inside mutates only inside()'s body (4 5 6)" \
  || fail "FALSIFY_FUNCTIONS=inside mutates only inside()'s body (4 5 6) — got: ${fn_lines:-none}"
fn_lines="$(FALSIFY_FUNCTIONS=top,nested gen "$TMP/fn.sh" | cut -f2 | sort -un | tr '\n' ' ')"
[[ "$fn_lines" == "2 10 " ]] \
  && pass "a one-line function and an indented one are units too (2 10)" \
  || fail "a one-line function and an indented one are units too (2 10) — got: ${fn_lines:-none}"
all_lines="$(gen "$TMP/fn.sh" | cut -f2 | sort -un | tr '\n' ' ')"
[[ "$all_lines" == *"13 "* && "$all_lines" == *"15 "* ]] \
  && pass "without FALSIFY_FUNCTIONS the whole file is the unit" \
  || fail "without FALSIFY_FUNCTIONS the whole file is the unit — got: $all_lines"
# A header inside a heredoc body is text, and a brace in the header's trailing
# comment does not make it a one-line function: the unit is the real body.
cat > "$TMP/fn2.sh" <<'EOF'
#!/usr/bin/env bash
cat <<EOS
cleanup() {
}
EOS
cleanup() {  # removes ${TMP}
  rm -f x || true
}
EOF
fn2="$(FALSIFY_FUNCTIONS=cleanup bash "$GEN" "$TMP/fn2.sh" 2>"$TMP/fn2.err" | cut -f2 | sort -un | tr '\n' ' ')"
[[ "$fn2" == "7 " ]] \
  && pass "a header in a heredoc, and a brace in a trailing comment, do not move the unit (7)" \
  || fail "a header in a heredoc, and a brace in a trailing comment, do not move the unit (7) — got: ${fn2:-none}"
grep -q 'unit cleanup = lines 6-8' "$TMP/fn2.err" \
  && pass "each function's span is printed, so a short unit can be seen" \
  || fail "each function's span is printed — stderr: $(cat "$TMP/fn2.err")"
# A `}` at the function's indentation INSIDE a multi-line string (an awk
# program) does not end the unit.
cat > "$TMP/fn3.sh" <<'EOF'
#!/usr/bin/env bash
f() {
  awk '
}
'
  [[ -n "$1" ]] && echo x
}
EOF
fn3="$(FALSIFY_FUNCTIONS=f bash "$GEN" "$TMP/fn3.sh" 2>"$TMP/fn3.err" | cut -f2 | sort -un | tr '\n' ' ')"
[[ "$fn3" == "6 " ]] && grep -q 'unit f = lines 2-7' "$TMP/fn3.err" \
  && pass "a brace inside a multi-line string does not end the unit (2-7, mutant on 6)" \
  || fail "a brace inside a multi-line string does not end the unit — got: ${fn3:-none}; $(cat "$TMP/fn3.err")"
# A list is split on commas, never glob-expanded: `f*` is not a name.
mkdir -p "$TMP/globdir"; : > "$TMP/globdir/f"   # `f*` would expand to exactly `f` here
( cd "$TMP/globdir" && FALSIFY_FUNCTIONS='f*' bash "$GEN" "$TMP/fn3.sh" >/dev/null 2>"$TMP/fn3g.err" ); rc=$?
[[ "$rc" -eq 2 ]] && grep -q 'not a function name' "$TMP/fn3g.err" \
  && pass "a FALSIFY_FUNCTIONS entry is never glob-expanded into a name" \
  || fail "a FALSIFY_FUNCTIONS entry is never glob-expanded into a name — rc=$rc: $(cat "$TMP/fn3g.err")"
FALSIFY_FUNCTIONS='fx.c' bash "$GEN" "$TMP/fn.sh" >/dev/null 2>"$TMP/fn.err"; rc=$?
[[ "$rc" -eq 2 ]] && grep -q 'not a function name' "$TMP/fn.err" \
  && pass "a FALSIFY_FUNCTIONS entry that is not a name is refused (exit 2)" \
  || fail "a FALSIFY_FUNCTIONS entry that is not a name is refused — rc=$rc: $(cat "$TMP/fn.err")"
FALSIFY_FUNCTIONS=no_such_fn bash "$GEN" "$TMP/fn.sh" >/dev/null 2>"$TMP/fn.err"; rc=$?
[[ "$rc" -eq 2 ]] && grep -q 'no_such_fn' "$TMP/fn.err" \
  && pass "a function the file does not define is refused (exit 2), by name" \
  || fail "a function the file does not define is refused (exit 2), by name — rc=$rc: $(cat "$TMP/fn.err")"

printf '\n%d failure(s)\n' "$fails"
exit "$fails"
