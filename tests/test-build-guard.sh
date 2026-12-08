#!/usr/bin/env bash
# tests/test-build-guard.sh — every test that reaches build.sh checks its sourced
# guard first (bugs review TST-56).
#
# THE HAZARD. Sourced, build.sh returns at `(return 0 2>/dev/null) && return 0`.
# With that guard broken (a falsify mutant, or an edit), a test that sources
# build.sh for its functions runs the build instead, and the build's provenance
# digest (sandbox-common.sh: `ai_containers_config_digest()`) sources build.sh
# again, without end, with the test's docker and HOME. Run so, three tests ran to
# a 30 s clock with about 180 processes outliving it, one level ran `docker build`
# on the host, and build.sh wrote a line into the real
# ~/.ai-containers/image-projects.conf. tests/lib-build-guard.sh's
# build_guard_check sources build.sh with a sandbox.conf that check_config
# refuses, so a broken guard stops at once and the calling test stops with it.
#
# WHAT THIS FILE CHECKS.
#   1. build_guard_check itself, against stub engines whose build.sh prints a
#      witness when its body runs: an intact guard passes; a guard that lets the
#      body run, and one that returns 1, fail; the refused sandbox.conf is what
#      the source sees; no temporary directory is left behind. Stubs, never the
#      real build.sh with its guard broken: that is the hazard itself.
#   2. A sweep of tests/test-*.sh: a file with a line that sources or runs
#      build.sh (source, `.`, bash, sh, exec, "$BASH", or build.sh as the
#      command), or calls ai_containers_config_digest,
#      ai_containers_provenance_labels or ai_containers_provenance_warn (which
#      compute the digest), must call build_guard_check, at the start of a line
#      and with a `||`, before the first such line. The sweep is run on fixtures
#      first, each shape it must catch or pass, so a sweep that matches nothing
#      is red.
#
# THE SWEEP'S LIMITS. It reads text. It does not see build.sh reached through a
# variable path (`bash "$eng/$f"`, `"$BASH" "${argv[@]}"`), through runme.sh or
# sandbox.sh (a launch reaches the digest only when its fake docker returns
# labels to `image inspect`), through a tests/lib-*.sh helper, at the end of a
# pipe (`x | ./build.sh`), or in a script a heredoc writes and the test then
# runs; a heredoc fed straight to bash, sh or `.` is read as code. A whole-line
# comment and any other heredoc's body are skipped, and so is a line marked
#   # build-guard: exempt: <reason>
# which tests/test-shared-files-parity.sh's `build.sh --help` carries: --help
# exits before the build. A reach the sweep misses is still a test the falsify
# tier runs with build.sh's guard broken; the helper is the protection, the
# sweep only keeps a new test from forgetting it.
set -uo pipefail
REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TESTS_DIR="$REPO_DIR/tests"
ENGINE_DIR="$REPO_DIR"
[[ -f "$ENGINE_DIR/build.sh" ]] || ENGINE_DIR="$REPO_DIR/base"
fails=0
pass() { printf 'PASS: %s\n' "$1"; }
fail() { printf 'FAIL: %s\n' "$1"; fails=$((fails + 1)); }

TMP="$(mktemp -d)" || { printf 'SCAFFOLD-FAILED: mktemp -d\n'; exit 1; }
TMP_OWNER="$BASHPID"   # a forked child (probe's subshells) must not remove it
trap '[[ "$BASHPID" == "$TMP_OWNER" ]] && rm -rf "$TMP"' EXIT

# shellcheck source=lib-build-guard.sh
source "$TESTS_DIR/lib-build-guard.sh"
# This file follows its own rule: its fixtures below hold lines that reach a
# build.sh, so the real one's guard is checked first.
build_guard_check "$ENGINE_DIR" || { printf '\n%d failure(s)\n' "$fails"; exit 1; }

# ── 1. build_guard_check against stub engines ────────────────────────────────────
stub() {   # <name> <build.sh body> → the stub engine's directory
  mkdir -p "$TMP/stubs/$1"
  printf '%s\n' "$2" > "$TMP/stubs/$1/build.sh"
  printf '%s' "$TMP/stubs/$1"
}
# Runs the helper with recording pass/fail, in a subshell, with TMPDIR a fresh
# directory so a temporary directory it leaves behind can be seen.
probe() {   # <engine dir> → its PASS/FAIL lines, then rc=<n>, then left=<entries in TMPDIR>
  local td; td="$(mktemp -d "$TMP/td.XXXXXX")"
  (
    export TMPDIR="$td"
    pass() { printf 'P:%s\n' "$1"; }
    fail() { printf 'F:%s\n' "$1"; }
    build_guard_check "$1"
    printf 'rc=%s\n' "$?"
  ) 2>&1
  printf 'left=%s\n' "$(find "$td" -mindepth 1 | wc -l | tr -d ' ')"
}

good="$(stub good 'set -euo pipefail
(return 0 2>/dev/null) && return 0
echo BODY-RAN')"
out="$(probe "$good")"
if [[ "$out" == *'P:sourcing build.sh runs none of its build'* && "$out" == *rc=0* \
      && "$out" != *F:* && "$out" == *left=0* ]]; then
  pass "an intact guard passes, and the check leaves no temporary directory"
else
  fail "an intact guard: $out"
fi

runs_on="$(stub runs-on 'set -euo pipefail
(return 1 2>/dev/null) && return 0
echo BODY-RAN
exit 3')"
out="$(probe "$runs_on")"
if [[ "$out" == *'F:sourcing build.sh ran its build or failed (rc=3)'*BODY-RAN* && "$out" == *rc=1* \
      && "$out" == *'Stopping: '* && "$out" != *P:* && "$out" == *left=0* ]]; then
  pass "a guard that lets the body run fails, naming what the body printed, and the check says it stops"
else
  fail "a guard that lets the body run: $out"
fi

returns_1="$(stub returns-1 'set -euo pipefail
(return 0 2>/dev/null) && return 1
echo BODY-RAN')"
out="$(probe "$returns_1")"
if [[ "$out" == *'F:sourcing build.sh ran its build or failed (rc=1)'* && "$out" == *rc=1* \
      && "$out" != *BODY-RAN* && "$out" != *P:* ]]; then
  pass "a guard that returns 1 fails"
else
  fail "a guard that returns 1: $out"
fi

# The refused sandbox.conf is the one the source sees: the stub fails unless it
# holds ruby=off, which check_config refuses, before its intact guard.
sees_conf="$(stub sees-conf 'grep -qx "ruby=off" "$SANDBOX_CONF" || { echo "NO REFUSED CONF"; exit 9; }
case "$SANDBOX_CONF" in "$TMPDIR"/*) ;; *) echo "CONF NOT UNDER TMPDIR"; exit 8 ;; esac
(return 0 2>/dev/null) && return 0
echo BODY-RAN')"
out="$(probe "$sees_conf")"
if [[ "$out" == *P:* && "$out" == *rc=0* && "$out" != *'NO REFUSED CONF'* && "$out" != *'NOT UNDER TMPDIR'* ]]; then
  pass "the source sees a sandbox.conf holding ruby=off, which check_config refuses, made under TMPDIR (so left=0 above means something)"
else
  fail "the source's sandbox.conf: $out"
fi

out="$(probe "$TMP/stubs/none")"
if [[ "$out" == *F:* && "$out" == *rc=1* && "$out" != *P:* ]]; then
  pass "an engine with no build.sh fails"
else
  fail "an engine with no build.sh: $out"
fi

# ── 2. The sweep ─────────────────────────────────────────────────────────────────
# A line that reaches build.sh:
#   - source, `.`, bash, sh, exec or "$BASH" with a path ending in build.sh,
#     options between allowed (`bash -x`, `source --`);
#   - build.sh run as the command itself, at the start of a line or after
#     &&, ||, ;, ( (so `$(`), `{ `, !, then, do, else, if, elif, while or
#     until, assignments and a timeout, gtimeout, p_timeout, env, nice, time
#     or command wrapper before it allowed (with its own options and
#     assignments: `env PATH="$T/bin:$PATH" ./build.sh`), the path quoted whole or only its
#     variable (`( cd "$E" && ./build.sh )`, `$(SANDBOX_CONF=x "$E/build.sh" img)`,
#     `timeout 10 "$E"/build.sh`);
#   - a call of a function that computes its digest.
# A message is matched only where a word that starts a command stands before
# the path ("Rebuild: ./build.sh" is not; "fails if ./build.sh fails" is), and
# such a line takes the exempt marker below. Read from a quoted heredoc, so it
# is written as grep -E reads it.
IFS= read -r reach_re <<'REGEX'
(^|[^[:alnum:]_.-])(source|\.|bash|sh|exec|\$\{?BASH\}?"?)[[:space:]]+(-[-a-z]+[[:space:]]+)*['"]?[^[:space:];|&)]*build\.sh|(^|&&|\|\||;|\(|\{[[:space:]]|!|(^|[[:space:]])(then|do|else|if|elif|while|until))[[:space:]]*([A-Za-z_][A-Za-z_0-9]*=[^[:space:]]*[[:space:]]+)*((timeout|gtimeout|p_timeout|env|nice|time|command)[[:space:]]+([A-Za-z_][A-Za-z_0-9]*=[^[:space:]]*[[:space:]]+|[^[:space:]/]+[[:space:]]+)*)?['"]?(\$\{?[A-Za-z_][A-Za-z_0-9]*\}?"?)?[^[:space:];|&)'"]*/build\.sh|ai_containers_(config_digest|provenance_labels|provenance_warn)([[:space:]]|$|\))
REGEX

# What the sweep reads of a file: each line as it is, but a whole-line comment
# and the body of a heredoc blanked, so the line numbers stay and the fixture
# text a test writes (a generated runme.sh's `./build.sh`) is not taken for a
# reach. A here-string (`<<<x`) opens nothing. Where an opener is never closed
# (a `<<EOF` inside a quoted string, an arithmetic `x << n`), the file is read
# again with only its comments blanked, rather than the rest of it taken for a
# heredoc; an opener in a string that a later line happens to close still blanks
# what lies between, a limit. awk, with no interval expressions (the floor's
# mawk reads them as text).
IFS= read -r -d '' code_only <<'AWK'
{
  if (term != "") { t = $0; if (strip) sub(/^\t+/, "", t); if (t == term) term = ""; print ""; next }
  if ($0 ~ /^[[:space:]]*#/) { print ""; next }
  print
  if (heredocs && $0 !~ /(^|[^[:alnum:]_.-])(bash|sh|\.)([[:space:]]+-[-a-z]+)*[[:space:]]*<</ && match($0, /(^|[^<])<<-?[[:space:]]*\\?['"]?[A-Za-z_][A-Za-z_0-9]*['"]?/)) {
    op = substr($0, RSTART, RLENGTH); sub(/^[^<]/, "", op); strip = (op ~ /^<<-/)
    sub(/^<<-?[[:space:]]*\\?/, "", op); gsub(/['"]/, "", op); term = op
  }
}
END { if (term != "") print "UNCLOSED-HEREDOC " term }
AWK

# The call that counts: at the start of a line, so at the file's top level and
# not in a function defined earlier, and with a `||` that stops the test.
sweep() {   # <dir> → one line per tests/test-*.sh there that reaches build.sh unchecked
  local f code reach chk
  for f in "$1"/test-*.sh; do
    [[ -f "$f" ]] || continue
    code="$(awk -v heredocs=1 "$code_only" "$f")"
    [[ "$code" == *$'\n'"UNCLOSED-HEREDOC "* || "$code" == "UNCLOSED-HEREDOC "* ]] \
      && code="$(awk -v heredocs=0 "$code_only" "$f")"
    reach="$(grep -nE -- "$reach_re" <<<"$code" \
               | grep -vE '# build-guard: exempt: [^[:space:]]' | head -1 | cut -d: -f1)"
    [[ -n "$reach" ]] || continue
    chk="$(grep -nE '^build_guard_check[[:space:]].*[|][|]' <<<"$code" | head -1 | cut -d: -f1)"
    if [[ -z "$chk" ]]; then
      printf '%s: reaches build.sh at line %s and never calls build_guard_check, at the start of a line, with ||\n' "${f##*/}" "$reach"
    elif (( chk > reach )); then
      printf '%s: reaches build.sh at line %s, before build_guard_check at line %s\n' "${f##*/}" "$reach" "$chk"
    fi
  done
}

# Fixtures, one shape each: which the sweep must name, and which it must pass.
fx="$TMP/sweep"; mkdir -p "$fx"
B=build   # so the fixture lines are written here without spelling a reach
printf 'source "$E/%s.sh"\n' "$B"                                            > "$fx/test-no-check.sh"
printf 'source "$E/%s.sh"\nbuild_guard_check "$E" || exit 1\n' "$B"          > "$fx/test-check-after.sh"
printf 'build_guard_check "$E" || exit 1\nsource "$E/%s.sh"\n' "$B"          > "$fx/test-check-before.sh"
printf '  # source "$E/%s.sh" in a comment\n' "$B"                           > "$fx/test-comment.sh"
printf 'bash "$E/%s.sh" --help   # build-guard: exempt: --help exits first\n' "$B" > "$fx/test-exempt.sh"
printf 'bash "$E/%s.sh" --help   # build-guard: exempt:\n' "$B"               > "$fx/test-exempt-no-reason.sh"
printf 'has "WARNING: Rebuild: ./%s.sh"\n' "$B"                               > "$fx/test-message.sh"
printf 'l="$(ai_containers_provenance_labels "$X" t)"\n'                     > "$fx/test-digest.sh"
printf '( cd "$E" && bash ./%s.sh other:tag )\n' "$B"                         > "$fx/test-run.sh"
printf "out=\"\$(bash -c \"source '\$E/%s.sh'; check_config\")\"\n" "$B"      > "$fx/test-bash-c.sh"
printf '( cd "$E" && ./%s.sh )\n' "$B"                                       > "$fx/test-run-direct.sh"
printf 'out=$(SANDBOX_CONF=x "$E/%s.sh" img)\n' "$B"                          > "$fx/test-run-assign.sh"
printf '. "$E/%s.sh"\n' "$B"                                                  > "$fx/test-dot.sh"
printf '"$BASH" "$E/%s.sh"\n' "$B"                                            > "$fx/test-bash-var.sh"
printf 'source -- "$E/%s.sh"\n' "$B"                                          > "$fx/test-source-dashdash.sh"
printf 'build_guard_check "$E"\nsource "$E/%s.sh"\n' "$B"                     > "$fx/test-check-no-stop.sh"
printf 'f() {\n  build_guard_check "$1" || return 1\n}\nsource "$E/%s.sh"\n' "$B" > "$fx/test-check-in-function.sh"
printf '[[ -f "$E/%s.sh" ]] && cp "$E/%s.sh" "$T/"\n' "$B" "$B"              > "$fx/test-not-run.sh"
printf 'fail "the build failed (see ./%s.sh)"\n' "$B"                        > "$fx/test-message-paren.sh"
printf 'cat > "$T/runme.sh" <<'"'"'EOF'"'"'\n./%s.sh\nEOF\n' "$B"           > "$fx/test-heredoc.sh"
printf 'cat <<-EOF\n\t./%s.sh\n\tEOF\n( cd "$E" && ./%s.sh )\n' "$B" "$B"          > "$fx/test-after-heredoc.sh"
printf 'for f in sandbox.sh %s.sh repo.sh; do cp "$f" "$T"; done\n' "$B"       > "$fx/test-names.sh"
printf 'x="$(sha <<<x)"\nsource "$E/%s.sh"\n' "$B"                          > "$fx/test-here-string.sh"
printf 'printf "cat <<EOF"\nsource "$E/%s.sh"\n' "$B"                       > "$fx/test-unclosed.sh"
printf 'if ./%s.sh; then :; fi\n' "$B"                                       > "$fx/test-if.sh"
printf 'while ! "$E/%s.sh"; do :; done\n' "$B"                                > "$fx/test-while-not.sh"
printf '{ ./%s.sh; }\n' "$B"                                                  > "$fx/test-brace.sh"
printf 'timeout 10 "$E"/%s.sh img\n' "$B"                                     > "$fx/test-timeout-var.sh"
printf 'env X=1 "$E/%s.sh"\n' "$B"                                            > "$fx/test-env.sh"
printf 'p_timeout 5 "$E/%s.sh"\n' "$B"                                        > "$fx/test-p-timeout.sh"
printf 'env PATH="$T/bin:$PATH" ./%s.sh\n' "$B"                             > "$fx/test-env-path.sh"
printf 'bash <<EOF\nsource "$E/%s.sh"\nEOF\n' "$B"                           > "$fx/test-heredoc-to-bash.sh"
printf 'cp "${E}/%s.sh" "$T/"\n[[ ! -f "$E/%s.sh" ]] || :\n' "$B" "$B"         > "$fx/test-not-run-2.sh"
got="$(sweep "$fx" | cut -d: -f1 | LC_ALL=C sort | tr '\n' ' ')"
want="test-after-heredoc.sh test-bash-c.sh test-bash-var.sh test-brace.sh test-check-after.sh test-check-in-function.sh test-check-no-stop.sh test-digest.sh test-dot.sh test-env-path.sh test-env.sh test-exempt-no-reason.sh test-here-string.sh test-heredoc-to-bash.sh test-if.sh test-no-check.sh test-p-timeout.sh test-run-assign.sh test-run-direct.sh test-run.sh test-source-dashdash.sh test-timeout-var.sh test-unclosed.sh test-while-not.sh "
if [[ "$got" == "$want" ]]; then
  pass "the sweep names each shape that reaches build.sh unchecked, and only those"
else
  fail "the sweep on its fixtures named: [$got] — expected [$want]"
fi

offenders="$(sweep "$TESTS_DIR")"
if [[ -z "$offenders" ]]; then
  pass "every tests/test-*.sh that reaches build.sh calls build_guard_check first"
else
  fail "tests that reach build.sh before checking its guard (tests/lib-build-guard.sh):
$offenders"
fi

printf '\n%d failure(s)\n' "$fails"
[[ "$fails" -eq 0 ]]
