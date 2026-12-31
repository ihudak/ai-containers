#!/usr/bin/env bash
# Tests for the repo-volume registry + volume-name helpers in sandbox-common.sh,
# and the pure helpers of repo.sh.
#
# These ~20 functions had ZERO test coverage before this file, and the two most
# recent CHANGELOG "Fixed" entries are both regressions in exactly them:
#   1. repo_name_from_volume used to emit each name with `printf '%s'` (no
#      trailing newline), so cmd_list's per-volume loop ran names together —
#      with repos "cluster" and "docs" it produced a phantom "clusterdocs"
#      entry. It must now emit one name per line (`printf '%s\n'`).
#   2. repo_registry_upsert / repo_registry_names used to glue two records
#      together when repos.conf's last line had no trailing newline. Both now
#      copy the registry through awk, which ends every line it prints with a
#      newline, the last too, on every platform (a BSD grep, which upsert used
#      before REPO-29, kept the missing one).
#
# Hermetic: HOME is pointed at a temp dir BEFORE sourcing sandbox-common.sh, so
# the real ~/.ai-containers/repos.conf is never read or written. No docker
# daemon is required for the pure helpers; the few docker-calling helpers use a
# fake `docker` on PATH (same pattern as test-docs-path.sh).
set -uo pipefail

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

# Snapshot the REAL registry (if any) before doing anything else, so we can
# prove at the end that this test never touched it.
REAL_HOME_REGISTRY="${HOME}/.ai-containers/repos.conf"
REAL_REGISTRY_BEFORE=""
if [[ -f "$REAL_HOME_REGISTRY" ]]; then
  REAL_REGISTRY_BEFORE="$(cat "$REAL_HOME_REGISTRY")"
fi

fails=0
pass() { printf 'PASS: %s\n' "$1"; }
fail() { printf 'FAIL: %s\n' "$1"; fails=$((fails + 1)); }
check() { # check <desc> <expected> <actual>
  if [[ "$2" == "$3" ]]; then pass "$1"; else fail "$1 (expected '$2', got '$3')"; fi
}
check_rc() { # check_rc <desc> <expected-rc> <actual-rc>
  if [[ "$2" == "$3" ]]; then pass "$1"; else fail "$1 (expected rc=$2, got rc=$3)"; fi
}

TMP="$(mktemp -d)" || { printf 'SCAFFOLD-FAILED: mktemp -d\n'; exit 1; }
trap 'rm -rf "$TMP"' EXIT

# Point HOME at a temp dir BEFORE sourcing, so repo_registry_file (computed at
# source time from $HOME) resolves inside the sandbox, never the real home.
export HOME="$TMP/home"
mkdir -p "$HOME"
unset REPO_VOLUME_PREFIX REPO_BACKEND

# shellcheck disable=SC1091
source "$REPO_DIR/sandbox-common.sh"

REGISTRY_FILE="${HOME}/.ai-containers/repos.conf"

check "repo_registry_file resolves under the temp HOME" \
  "$REGISTRY_FILE" "$repo_registry_file"

# ── Fake docker (for the handful of helpers that call it) ───────────────────
# State:
#   $FAKE_VOLUMES_DIR  one empty file per "existing" volume, named after it,
#                      plus a matching "<name>.labels" file of "key=value" lines.
#   $FAKE_RUNNING_VOL  volume name a "running container" mounts (docker_volume_in_use)
FAKE_VOLUMES_DIR="$TMP/fake-volumes"
mkdir -p "$FAKE_VOLUMES_DIR"
export FAKE_VOLUMES_DIR
FAKE_RUNNING_VOL="$TMP/fake-running-vol"
: > "$FAKE_RUNNING_VOL"
export FAKE_RUNNING_VOL

FAKE_BIN="$TMP/bin"
mkdir -p "$FAKE_BIN"
export FAKE_CLAIMS="$TMP/claims" FAKE_CLAIM="$REPO_DIR/tests/lib-fake-claim.sh"      # what stands for a claim on a base volume
cat > "$FAKE_BIN/docker" <<'FAKE'
#!/usr/bin/env bash
source "$FAKE_CLAIM"; fake_claim "$@"
case "$1" in
  volume)
    case "$2" in
      inspect)
        # docker volume inspect --format '<fmt>' <name>   OR   docker volume inspect <name>
        fmt=""; name=""; prev=""
        for a in "${@:3}"; do
          if [[ "$prev" == "--format" ]]; then
            fmt="$a"
          elif [[ "$a" != "--format" ]]; then
            name="$a"
          fi
          prev="$a"
        done
        [[ -f "$FAKE_VOLUMES_DIR/$name" ]] || exit 1
        if [[ -n "$fmt" ]]; then
          case "$fmt" in
            *Labels*)
              key="$(printf '%s' "$fmt" | sed -n 's/.*index \.Labels "\([^"]*\)".*/\1/p')"
              val=""
              if [[ -f "$FAKE_VOLUMES_DIR/$name.labels" ]]; then
                val="$(grep "^${key}=" "$FAKE_VOLUMES_DIR/$name.labels" 2>/dev/null | head -1 | cut -d= -f2-)"
              fi
              printf '%s\n' "$val"
              ;;
            *) printf '%s\n' "$name" ;;
          esac
        else
          printf '%s\n' "$name"
        fi
        exit 0
        ;;
      ls)
        # docker volume ls --quiet --filter "name=<substr>"
        substr=""
        for a in "$@"; do
          case "$a" in name=*) substr="${a#name=}" ;; esac
        done
        for f in "$FAKE_VOLUMES_DIR"/*; do
          [[ -f "$f" ]] || continue
          case "$f" in *.labels) continue ;; esac
          bn="$(basename "$f")"
          case "$bn" in *"$substr"*) printf '%s\n' "$bn" ;; esac
        done
        exit 0
        ;;
      create)
        # docker volume create --label k=v --label k=v <name>
        name="${@: -1}"
        : > "$FAKE_VOLUMES_DIR/$name"
        : > "$FAKE_VOLUMES_DIR/$name.labels"
        prev=""
        for a in "$@"; do
          if [[ "$prev" == "--label" ]]; then printf '%s\n' "$a" >> "$FAKE_VOLUMES_DIR/$name.labels"; fi
          prev="$a"
        done
        exit 0
        ;;
      *) exit 0 ;;
    esac
    ;;
  ps)
    # docker ps --quiet --filter "volume=<name>"
    for a in "$@"; do
      case "$a" in
        volume=*)
          v="${a#volume=}"
          running="$(cat "$FAKE_RUNNING_VOL" 2>/dev/null || true)"
          [[ "$v" == "$running" ]] && printf 'fakecontainerid\n'
          ;;
      esac
    done
    exit 0
    ;;
  *) exit 0 ;;
esac
FAKE
chmod +x "$FAKE_BIN/docker"

# ─────────────────────────────────────────────────────────────────────────────
# validate_repo_name
# ─────────────────────────────────────────────────────────────────────────────

validate_repo_name "myrepo" >/dev/null 2>&1
check_rc "validate_repo_name accepts a plain lowercase name" 0 $?

validate_repo_name "my-repo-2" >/dev/null 2>&1
check_rc "validate_repo_name accepts dashes and digits" 0 $?

validate_repo_name "a" >/dev/null 2>&1
check_rc "validate_repo_name accepts a single char" 0 $?

validate_repo_name "$(printf 'a%.0s' $(seq 1 64))" >/dev/null 2>&1
check_rc "validate_repo_name accepts exactly 64 chars" 0 $?

validate_repo_name "$(printf 'a%.0s' $(seq 1 65))" >/dev/null 2>&1
check_rc "validate_repo_name rejects 65 chars (too long)" 1 $?

validate_repo_name "-abc" >/dev/null 2>&1
check_rc "validate_repo_name rejects a leading dash" 1 $?

validate_repo_name "ab c" >/dev/null 2>&1
check_rc "validate_repo_name rejects an embedded space" 1 $?

validate_repo_name "a/b" >/dev/null 2>&1
check_rc "validate_repo_name rejects a slash" 1 $?

validate_repo_name "" >/dev/null 2>&1
check_rc "validate_repo_name rejects the empty string" 1 $?

validate_repo_name "Abc" >/dev/null 2>&1
check_rc "validate_repo_name rejects uppercase" 1 $?

err="$(validate_repo_name "a/b" 2>&1 >/dev/null)"
if [[ "$err" == *"Invalid repo name"* ]]; then
  pass "validate_repo_name prints a diagnostic on rejection"
else
  fail "validate_repo_name prints a diagnostic on rejection (got '$err')"
fi

# ─────────────────────────────────────────────────────────────────────────────
# sanitize_volume_token
# ─────────────────────────────────────────────────────────────────────────────

check "sanitize_volume_token passes through an already-safe token" \
  "my-repo_1.2" "$(sanitize_volume_token 'my-repo_1.2')"

check "sanitize_volume_token collapses disallowed chars to underscore" \
  "a_b_c" "$(sanitize_volume_token 'a/b c')"

check "sanitize_volume_token strips a single leading underscore" \
  "abc" "$(sanitize_volume_token '_abc')"

check "sanitize_volume_token strips a leading separator that becomes underscore" \
  "abc" "$(sanitize_volume_token '/abc')"

check "sanitize_volume_token leaves an interior underscore run intact" \
  "a__b" "$(sanitize_volume_token 'a__b')"

# ─────────────────────────────────────────────────────────────────────────────
# repo_volume_name / repo_workcopy_volume_name (default prefix: ai-containers)
# ─────────────────────────────────────────────────────────────────────────────

check "repo_volume_name uses the default 'ai-containers' prefix" \
  "ai-containers-repo-myrepo" "$(repo_volume_name 'myrepo')"

check "repo_volume_name sanitizes its argument" \
  "ai-containers-repo-a_b" "$(repo_volume_name 'a/b')"

check "repo_workcopy_volume_name appends --wc-<tag>" \
  "ai-containers-repo-myrepo--wc-projectA" "$(repo_workcopy_volume_name 'myrepo' 'projectA')"

check "repo_workcopy_volume_name sanitizes both name and tag" \
  "ai-containers-repo-a_b--wc-c_d" "$(repo_workcopy_volume_name 'a/b' 'c d')"

# workcopy_tag is the one formula sandbox.sh and `project.sh mv` name a working
# copy with: sanitised basename, `_`, first 8 digits of the full path's cksum.
# The expected value is derived here by hand, not by calling the function.
_wt_dir="/home/u/my proj"
_wt_sum="$(printf '%s' "$_wt_dir" | cksum | awk '{print substr($1,1,8)}')"
check "workcopy_tag gives the tag sandbox.sh names working copies with" \
  "my_proj_${_wt_sum}" "$(workcopy_tag "$_wt_dir")"
# The edge: production takes the digits of cksum's WHOLE output (crc and size)
# and keeps 8, so a sum under 8 digits keeps them all. `cksum` of "/x5356" prints
# "156625 6"; the expected tag is spelled out, not derived.
check "  … and keeps every digit when cksum prints fewer than 8" \
  "x5356_1566256" "$(workcopy_tag /x5356)"
check "  … so the volume name carries it" \
  "ai-containers-repo-r--wc-my_proj_${_wt_sum}" "$(repo_workcopy_volume_name r "$(workcopy_tag "$_wt_dir")")"

# ── REPO_VOLUME_PREFIX override (re-source with the override set) ──────────
(
  export REPO_VOLUME_PREFIX="customscope"
  unset _SANDBOX_COMMON_SOURCED
  # shellcheck disable=SC1091
  source "$REPO_DIR/sandbox-common.sh"
  actual="$(repo_volume_name 'myrepo')"
  [[ "$actual" == "customscope-repo-myrepo" ]] \
    && printf 'PASS: REPO_VOLUME_PREFIX override is honored by repo_volume_name\n' \
    || printf 'FAIL: REPO_VOLUME_PREFIX override is honored by repo_volume_name (got %s)\n' "$actual"
) > "$TMP/prefix.out" 2>&1
cat "$TMP/prefix.out"
fails=$(( fails + $(grep -c '^FAIL' "$TMP/prefix.out") ))

# ─────────────────────────────────────────────────────────────────────────────
# repo_name_from_volume — REGRESSION: one name per line (trailing newline)
# ─────────────────────────────────────────────────────────────────────────────

# No label on the fake volume → falls back to stripping the prefix.
vol_a="ai-containers-repo-cluster"
: > "$FAKE_VOLUMES_DIR/$vol_a"
name_a="$(PATH="$FAKE_BIN:$PATH" repo_name_from_volume "$vol_a")"
check "repo_name_from_volume falls back to stripping the volume-name prefix" \
  "cluster" "$name_a"

# Labeled volume → the label wins over the derived name.
vol_b="ai-containers-repo-weird-name-xyz"
: > "$FAKE_VOLUMES_DIR/$vol_b"
printf 'ai-containers.repo=docs\n' > "$FAKE_VOLUMES_DIR/$vol_b.labels"
name_b="$(PATH="$FAKE_BIN:$PATH" repo_name_from_volume "$vol_b")"
check "repo_name_from_volume prefers the docker label over the derived name" \
  "docs" "$name_b"

# THE REGRESSION: each invocation must terminate its output with a newline so
# that concatenating two calls (as cmd_list's per-volume loop effectively does)
# never glues two names together into a phantom third name.
raw_a="$(PATH="$FAKE_BIN:$PATH" repo_name_from_volume "$vol_a"; printf 'END')"
if [[ "$raw_a" == "cluster
END" ]]; then
  pass "repo_name_from_volume output is newline-terminated (regression: used to be printf '%s' with no newline)"
else
  fail "repo_name_from_volume output is newline-terminated (got literal: $(printf '%q' "$raw_a"))"
fi

concatenated="$(
  { PATH="$FAKE_BIN:$PATH" repo_name_from_volume "$vol_a"; PATH="$FAKE_BIN:$PATH" repo_name_from_volume "$vol_b"; } \
    | tr '\n' '|'
)"
check "repo_name_from_volume: two concatenated calls stay two distinct names, not one glued 'clusterdocs' name" \
  "cluster|docs|" "$concatenated"

# ─────────────────────────────────────────────────────────────────────────────
# repo_registry_ensure
# ─────────────────────────────────────────────────────────────────────────────

if [[ -f "$REGISTRY_FILE" ]]; then
  fail "registry file must not exist before repo_registry_ensure is called"
else
  pass "registry file absent before first use (sourcing alone creates nothing)"
fi

repo_registry_ensure
if [[ -f "$REGISTRY_FILE" ]]; then
  pass "repo_registry_ensure creates the registry file"
else
  fail "repo_registry_ensure creates the registry file"
fi

header_lines="$(grep -c '^#' "$REGISTRY_FILE")"
check "repo_registry_ensure seeds header comment lines" "2" "$header_lines"

repo_registry_ensure
after_second_call="$(cat "$REGISTRY_FILE")"
repo_registry_ensure
check "repo_registry_ensure is idempotent (repeat calls do not alter an existing file)" \
  "$after_second_call" "$(cat "$REGISTRY_FILE")"

# ─────────────────────────────────────────────────────────────────────────────
# repo_registry_upsert / repo_registry_lookup / repo_is_registered
# ─────────────────────────────────────────────────────────────────────────────

# Start from a clean registry for the upsert/lookup block.
rm -f "$REGISTRY_FILE"

repo_registry_upsert "alpha" "git" "git@example.com:org/alpha.git" "100" "200" "volume"
record="$(repo_registry_lookup "alpha")"
check "repo_registry_upsert inserts a new record retrievable by repo_registry_lookup" \
  "alpha|git|git@example.com:org/alpha.git|100|200|volume" "$record"

repo_is_registered "alpha" >/dev/null 2>&1
check_rc "repo_is_registered reports 0 (true) for a registered repo" 0 $?

repo_is_registered "nosuchrepo" >/dev/null 2>&1
check_rc "repo_is_registered reports 1 (false) for an unregistered repo" 1 $?

repo_registry_lookup "nosuchrepo" >/dev/null 2>&1
check_rc "repo_registry_lookup returns non-zero for a missing repo" 1 $?

# Idempotent upsert: same name twice → UPDATE, not a duplicate/append.
repo_registry_upsert "alpha" "git" "git@example.com:org/alpha.git" "100" "999" "volume"
line_count="$(grep -cE '^alpha\|' "$REGISTRY_FILE")"
check "repo_registry_upsert on an existing name updates in place (exactly one 'alpha' record)" \
  "1" "$line_count"

updated_record="$(repo_registry_lookup "alpha")"
check "repo_registry_upsert's update is reflected by a subsequent lookup" \
  "alpha|git|git@example.com:org/alpha.git|100|999|volume" "$updated_record"

# A second, distinct repo must coexist.
repo_registry_upsert "beta" "path" "/home/dev/beta" "300" "300" "bind"
check "repo_registry_upsert adds a second, independent record" \
  "beta|path|/home/dev/beta|300|300|bind" "$(repo_registry_lookup "beta")"
check "repo_registry_upsert on 'beta' left 'alpha' untouched" \
  "alpha|git|git@example.com:org/alpha.git|100|999|volume" "$(repo_registry_lookup "alpha")"

total_records="$(grep -vcE '^[[:space:]]*(#|$)' "$REGISTRY_FILE")"
check "registry has exactly 2 data records after two distinct upserts" "2" "$total_records"

# A name that is a substring/prefix of another must not false-match the name
# comparison lookup/upsert/remove make (e.g. "alpha" vs "alphabeta").
repo_registry_upsert "alphabeta" "path" "/home/dev/alphabeta" "1" "1" "bind"
check "repo_registry_upsert distinguishes 'alpha' from a name that starts with it ('alphabeta')" \
  "alphabeta|path|/home/dev/alphabeta|1|1|bind" "$(repo_registry_lookup "alphabeta")"
check "'alpha' record is unaffected by inserting the similarly-named 'alphabeta'" \
  "alpha|git|git@example.com:org/alpha.git|100|999|volume" "$(repo_registry_lookup "alpha")"
repo_registry_remove "alphabeta"

# REPO-29: a name is compared as a string, never used as a pattern. The anchored
# grep took a hand-edited line named `.*` as a pattern that matched every
# record: lookup returned the first repo's, and upsert and remove of it dropped
# every other line. A line that holds no `|` is no record, as before.
printf '.*|path|/srv/dot|1|1|bind\nzeta\n' >> "$REGISTRY_FILE"
check "REPO-29: lookup of '.*' returns its own record, not the first repo's" \
  ".*|path|/srv/dot|1|1|bind" "$(repo_registry_lookup '.*')"
repo_registry_lookup 'alph.' >/dev/null 2>&1
check_rc "REPO-29: lookup of 'alph.' matches no record (it is no name in the registry)" 1 $?
repo_registry_lookup 'zeta' >/dev/null 2>&1
check_rc "REPO-29: a line with no '|' is no record to lookup" 1 $?
repo_registry_upsert '.*' "path" "/srv/dot" "1" "2" "bind"
check "REPO-29: upsert of '.*' keeps alpha" \
  "alpha|git|git@example.com:org/alpha.git|100|999|volume" "$(repo_registry_lookup "alpha")"
check "REPO-29: upsert of '.*' keeps beta" \
  "beta|path|/home/dev/beta|300|300|bind" "$(repo_registry_lookup "beta")"
check "REPO-29: upsert of '.*' updates its own record, once" \
  "1|.*|path|/srv/dot|1|2|bind" "$(grep -cF '.*|' "$REGISTRY_FILE")|$(repo_registry_lookup '.*')"
repo_registry_remove '.*'
check "REPO-29: remove of '.*' removes only its own record" \
  "alpha beta zeta" "$(grep -vE '^[[:space:]]*(#|$)' "$REGISTRY_FILE" | cut -d'|' -f1 | LC_ALL=C sort | tr '\n' ' ' | sed 's/ $//')"
grep -vxF 'zeta' "$REGISTRY_FILE" > "$REGISTRY_FILE.tmp" && mv "$REGISTRY_FILE.tmp" "$REGISTRY_FILE"

# REPO-29, review of the fix: awk compares two values that look like numbers as
# numbers, so `$1 == ENVIRON[…]` took `1` for `01`, `1e3` for `1000` and, in
# mawk, `0x1` for `01`. validate_repo_name accepts every one of these names.
printf '01|path|/srv/zero-one|1|1|bind\n1e3|git|git@x:e3.git|1|1|volume\n' >> "$REGISTRY_FILE"
r29_n=''
for r29_name in 1 001 1000 0x1 1e0; do
  repo_registry_lookup "$r29_name" >/dev/null 2>&1 && r29_n+=" $r29_name"
done
check "REPO-29: a name that reads as a number matches no other line (1, 001, 1000, 0x1, 1e0 none registered)" "" "$r29_n"
check "REPO-29: lookup of '01' and '1e3' each returns its own record" \
  "01|path|/srv/zero-one|1|1|bind 1e3|git|git@x:e3.git|1|1|volume" "$(repo_registry_lookup 01) $(repo_registry_lookup 1e3)"
repo_registry_remove 1; repo_registry_remove 1000
repo_registry_upsert 0x1 git git@x:hex.git 2 2 volume
check "REPO-29: remove of '1' and '1000' and upsert of '0x1' keep '01' and '1e3'" \
  "01 0x1 1e3 alpha beta" "$(grep -vE '^[[:space:]]*(#|$)' "$REGISTRY_FILE" | cut -d'|' -f1 | LC_ALL=C sort | tr '\n' ' ' | sed 's/ $//')"
for r29_name in 01 1e3 0x1; do repo_registry_remove "$r29_name"; done

# REPO-30: a registry that cannot be read is left as it is. upsert and remove
# wrote what they read over it, so an unreadable one was replaced by the new
# record alone, every other repo's line gone. Root reads it anyway, so the
# check needs another user (CI's suite-floor job runs as root).
if [[ "$(id -u)" != 0 ]]; then
  r30_before="$(cat "$REGISTRY_FILE")"
  chmod 000 "$REGISTRY_FILE"
  repo_registry_upsert "omega" "git" "git@example.com:org/omega.git" "5" "5" "volume" >/dev/null 2>"$TMP/r30.err"; r30_up=$?
  repo_registry_remove "alpha" >/dev/null 2>>"$TMP/r30.err"; r30_rm=$?
  chmod 644 "$REGISTRY_FILE"
  check "REPO-30: upsert and remove of an unreadable registry fail, saying so, and leave it as it was" \
    "1|1|yes|$r30_before" "$r30_up|$r30_rm|$(grep -q 'cannot read' "$TMP/r30.err" && echo yes || echo no)|$(cat "$REGISTRY_FILE")"
else
  printf 'SKIP: REPO-30 needs a user that cannot read a mode-000 file; root can\n'
fi

# ─────────────────────────────────────────────────────────────────────────────
# REGRESSION: repo_registry_upsert / repo_registry_names must be robust to a
# repos.conf whose LAST LINE has no trailing newline (records used to get glued
# together where the copy, a grep or cut then, kept the missing final newline).
# ─────────────────────────────────────────────────────────────────────────────

rm -f "$REGISTRY_FILE"
mkdir -p "$(dirname "$REGISTRY_FILE")"
# Deliberately no trailing newline on the last line (printf, not a here-doc).
printf '# comment\n\ngamma|path|/srv/gamma|1|1|bind' > "$REGISTRY_FILE"
if [[ -n "$(tail -c1 "$REGISTRY_FILE")" ]]; then
  pass "fixture setup: repos.conf ends with no trailing newline (precondition)"
else
  fail "fixture setup: repos.conf ends with no trailing newline (precondition)"
fi

repo_registry_upsert "delta" "git" "https://example.com/delta.git" "2" "2" "volume"

# The two original records must not have been glued into one line.
gamma_line_count="$(grep -cE '^gamma\|' "$REGISTRY_FILE")"
check "REGRESSION upsert: appending after a no-trailing-newline file keeps 'gamma' on its own record" \
  "1" "$gamma_line_count"
check "REGRESSION upsert: 'gamma' record content is intact (not glued to 'delta')" \
  "gamma|path|/srv/gamma|1|1|bind" "$(repo_registry_lookup "gamma")"
check "REGRESSION upsert: newly appended 'delta' record is correct and separate" \
  "delta|git|https://example.com/delta.git|2|2|volume" "$(repo_registry_lookup "delta")"

names_after_upsert="$(repo_registry_names | tr '\n' '|')"
check "REGRESSION upsert: repo_registry_names lists both records distinctly (no glued 'gammadelta')" \
  "gamma|delta|" "$names_after_upsert"

# The file must end newline-terminated, whatever it looked like before.
if [[ -z "$(tail -c1 "$REGISTRY_FILE")" ]]; then
  pass "REGRESSION upsert: registry is newline-terminated after appending"
else
  fail "REGRESSION upsert: registry is newline-terminated after appending"
fi

# Now exercise repo_registry_names directly against a no-trailing-newline file
# containing comment/blank lines interleaved, with NO upsert involved.
rm -f "$REGISTRY_FILE"
printf '# ai-containers repo registry\n\nepsilon|path|/srv/epsilon|1|1|bind\n# a comment in the middle\nzeta|git|https://example.com/zeta.git|2|2|volume' > "$REGISTRY_FILE"
if [[ -n "$(tail -c1 "$REGISTRY_FILE")" ]]; then
  pass "fixture setup 2: repos.conf ends with no trailing newline, comments interleaved (precondition)"
else
  fail "fixture setup 2: repos.conf ends with no trailing newline, comments interleaved (precondition)"
fi

names_raw="$(repo_registry_names)"
names_joined="$(printf '%s' "$names_raw" | tr '\n' '|')"
check "REGRESSION repo_registry_names: no-trailing-newline registry still yields distinct names" \
  "epsilon|zeta" "$names_joined"

last_char="$(repo_registry_names | tail -c1)"
if [[ "$last_char" == "" ]] || [[ "$last_char" == $'\n' ]]; then
  pass "REGRESSION repo_registry_names: output for the last record is newline-terminated (awk, not cut)"
else
  fail "REGRESSION repo_registry_names: output for the last record is newline-terminated (got trailing byte '$last_char')"
fi

# ─────────────────────────────────────────────────────────────────────────────
# repo_registry_names — comments / blank lines / absent file / empty file
# ─────────────────────────────────────────────────────────────────────────────

rm -f "$REGISTRY_FILE"
check "repo_registry_names on an absent registry file yields nothing" \
  "" "$(repo_registry_names)"
repo_registry_names >/dev/null 2>&1
check_rc "repo_registry_names on an absent registry file exits 0 (not an error)" 0 $?

: > "$REGISTRY_FILE"
check "repo_registry_names on an empty (0-byte) registry file yields nothing" \
  "" "$(repo_registry_names)"

printf '# just a header\n\n   \n# another comment\n' > "$REGISTRY_FILE"
check "repo_registry_names ignores comment and blank (incl. whitespace-only) lines" \
  "" "$(repo_registry_names)"

printf '# header\ntheta|path|/srv/theta|1|1|bind\n\n# trailer comment\niota|path|/srv/iota|2|2|bind\n' > "$REGISTRY_FILE"
check "repo_registry_names returns only real records, skipping interleaved comments/blanks" \
  "theta|iota" "$(repo_registry_names | tr '\n' '|' | sed 's/|$//')"

# ─────────────────────────────────────────────────────────────────────────────
# repo_registry_remove
# ─────────────────────────────────────────────────────────────────────────────

rm -f "$REGISTRY_FILE"
repo_registry_upsert "kappa" "path" "/srv/kappa" "1" "1" "bind"
repo_registry_upsert "lambda" "path" "/srv/lambda" "2" "2" "bind"

repo_registry_remove "kappa"
repo_registry_lookup "kappa" >/dev/null 2>&1
check_rc "repo_registry_remove deletes the targeted record" 1 $?
check "repo_registry_remove leaves the other record intact" \
  "lambda|path|/srv/lambda|2|2|bind" "$(repo_registry_lookup "lambda")"

# Removing a non-existent record is a harmless no-op.
before_remove="$(cat "$REGISTRY_FILE")"
repo_registry_remove "no-such-repo-at-all"
rc_noop=$?
check_rc "repo_registry_remove on a non-existent name exits 0" 0 "$rc_noop"
check "repo_registry_remove on a non-existent name leaves the registry unchanged" \
  "$before_remove" "$(cat "$REGISTRY_FILE")"

# Removing from an absent registry file is also a harmless no-op.
rm -f "$REGISTRY_FILE"
repo_registry_remove "anything"
check_rc "repo_registry_remove on an absent registry file exits 0" 0 $?
if [[ -f "$REGISTRY_FILE" ]]; then
  fail "repo_registry_remove must not create the registry file as a side effect"
else
  pass "repo_registry_remove must not create the registry file as a side effect"
fi

# ─────────────────────────────────────────────────────────────────────────────
# repo_record_field / repo_record_backend
# ─────────────────────────────────────────────────────────────────────────────

sample_record="myrepo|git|https://example.com/x.git|111|222|volume"
check "repo_record_field extracts field 1 (name)"    "myrepo"                       "$(repo_record_field "$sample_record" 1)"
check "repo_record_field extracts field 2 (type)"    "git"                          "$(repo_record_field "$sample_record" 2)"
check "repo_record_field extracts field 3 (source)"  "https://example.com/x.git"    "$(repo_record_field "$sample_record" 3)"
check "repo_record_field extracts field 4 (added)"   "111"                          "$(repo_record_field "$sample_record" 4)"
check "repo_record_field extracts field 5 (synced)"  "222"                          "$(repo_record_field "$sample_record" 5)"
check "repo_record_field extracts field 6 (backend)" "volume"                       "$(repo_record_field "$sample_record" 6)"

check "repo_record_backend reads the explicit backend field when present" \
  "volume" "$(repo_record_backend "$sample_record")"

# Older record missing field 6 entirely: falls back to repo_effective_backend
# computed from the type (field 2). Force REPO_BACKEND=volume to pin the
# fallback outcome regardless of the host OS running this test.
old_record_git="oldrepo|git|https://example.com/y.git|1|1"
check "repo_record_backend falls back to repo_effective_backend for a record with no field 6 (git → volume, forced)" \
  "volume" "$(REPO_BACKEND=volume repo_record_backend "$old_record_git")"

old_record_path="oldrepo2|path|/srv/oldrepo2|1|1"
check "repo_record_backend falls back to repo_effective_backend for a record with no field 6 (path, forced bind)" \
  "bind" "$(REPO_BACKEND=bind repo_record_backend "$old_record_path")"

garbage_backend_record="weird|path|/srv/weird|1|1|not-a-real-backend"
check "repo_record_backend falls back when field 6 holds neither 'volume' nor 'bind'" \
  "bind" "$(REPO_BACKEND=bind repo_record_backend "$garbage_backend_record")"

# ─────────────────────────────────────────────────────────────────────────────
# repo_effective_backend
# ─────────────────────────────────────────────────────────────────────────────

check "repo_effective_backend: REPO_BACKEND=volume always yields volume for type=path" \
  "volume" "$(REPO_BACKEND=volume repo_effective_backend "path")"
check "repo_effective_backend: REPO_BACKEND=volume always yields volume for type=git" \
  "volume" "$(REPO_BACKEND=volume repo_effective_backend "git")"
check "repo_effective_backend: REPO_BACKEND=bind yields bind for type=path" \
  "bind" "$(REPO_BACKEND=bind repo_effective_backend "path")"
check "repo_effective_backend: REPO_BACKEND=bind yields volume for type=git (no local path to bind)" \
  "volume" "$(REPO_BACKEND=bind repo_effective_backend "git")"

uname_s="$(uname -s)"
if [[ "$uname_s" == "Linux" ]]; then
  check "repo_effective_backend: auto (default) on Linux yields bind for type=path" \
    "bind" "$(REPO_BACKEND=auto repo_effective_backend "path")"
else
  check "repo_effective_backend: auto (default) on non-Linux yields volume for type=path" \
    "volume" "$(REPO_BACKEND=auto repo_effective_backend "path")"
fi
check "repo_effective_backend: auto (default) always yields volume for type=git" \
  "volume" "$(REPO_BACKEND=auto repo_effective_backend "git")"

# ─────────────────────────────────────────────────────────────────────────────
# repo.sh's is_git_url / fmt_epoch (pure helpers) — sourced in a subshell so
# repo.sh's own arg-parsing / dispatch never runs and no side effects occur.
# ─────────────────────────────────────────────────────────────────────────────

(
  set -uo pipefail
  cd "$TMP"   # never the real repo dir, and never triggers a live docker call
  export HOME="$TMP/home2"; mkdir -p "$HOME"
  export PATH="$FAKE_BIN:$PATH"
  # Extract is_git_url and fmt_epoch by sourcing repo.sh's function definitions
  # without running its dispatch: with no args, command="${1:-usage}" defaults to
  # "usage", which the case dispatches to the usage() function (prints to stdout,
  # no exit) — safe to source directly. NOTE: repo.sh itself sets `set -euo
  # pipefail`, which is inherited by this subshell once sourced, so every
  # is_git_url probe below is guarded with `|| true` to capture its return code
  # instead of letting a "false" result (rc=1) trip errexit and abort the block.
  # shellcheck disable=SC1090,SC1091
  source "$REPO_DIR/repo.sh" >/dev/null 2>&1 </dev/null
  rc_dispatch=$?

  # repo.sh itself sets `set -e`, which is inherited by this subshell once
  # sourced, so each is_git_url probe is wrapped in an `if` (not `foo || true`,
  # which would mask the real exit status we need to capture) to observe its
  # return code without tripping errexit on a "false" (rc=1) result.
  if is_git_url "git@github.com:org/repo.git"; then r1=0; else r1=1; fi
  if is_git_url "https://github.com/org/repo.git"; then r2=0; else r2=1; fi
  if is_git_url "ssh://git@github.com/org/repo.git"; then r3=0; else r3=1; fi
  if is_git_url "/home/dev/some/local/path"; then r4=0; else r4=1; fi
  if is_git_url "relative/local/path"; then r5=0; else r5=1; fi

  echo "RC_DISPATCH=$rc_dispatch"
  echo "R1=$r1"; echo "R2=$r2"; echo "R3=$r3"; echo "R4=$r4"; echo "R5=$r5"
  epoch0="$(fmt_epoch 0)"
  epoch_nonnum="$(fmt_epoch abc)"
  epoch_empty="$(fmt_epoch '')"
  printf 'EPOCH0=%q\n' "$epoch0"
  printf 'EPOCH_NONNUM=%q\n' "$epoch_nonnum"
  printf 'EPOCH_EMPTY=%q\n' "$epoch_empty"
) > "$TMP/repo_sh.out" 2>"$TMP/repo_sh.err"
# shellcheck disable=SC1090
source "$TMP/repo_sh.out"

check "is_git_url accepts an scp-like git URL (user@host:path)" "0" "$R1"
check "is_git_url accepts an https:// URL" "0" "$R2"
check "is_git_url accepts an ssh:// URL" "0" "$R3"
check "is_git_url rejects an absolute local filesystem path" "1" "$R4"
check "is_git_url rejects a relative local filesystem path" "1" "$R5"

check "fmt_epoch formats epoch 0 as a non-empty date string (not left as '0')" \
  "true" "$([[ -n "$EPOCH0" && "$EPOCH0" != "0" ]] && echo true || echo false)"
check "fmt_epoch passes a non-numeric value straight through unchanged" \
  "abc" "$EPOCH_NONNUM"
check "fmt_epoch passes an empty value straight through unchanged" \
  "" "$EPOCH_EMPTY"
# ─────────────────────────────────────────────────────────────────────────────
# docker-backed helpers: docker_volume_label, repo_volume_exists,
# docker_volume_in_use, repo_base_volumes, repo_workcopy_volumes
# (fake docker on PATH; no daemon)
# ─────────────────────────────────────────────────────────────────────────────

rm -rf "$FAKE_VOLUMES_DIR"; mkdir -p "$FAKE_VOLUMES_DIR"

base1="ai-containers-repo-cluster"
base2="ai-containers-repo-docs"
wc1="ai-containers-repo-cluster--wc-projA"
wc2="ai-containers-repo-docs--wc-projB"
: > "$FAKE_VOLUMES_DIR/$base1"
: > "$FAKE_VOLUMES_DIR/$base2"
: > "$FAKE_VOLUMES_DIR/$wc1"
: > "$FAKE_VOLUMES_DIR/$wc2"
printf 'ai-containers.repo=cluster\nai-containers.type=git\nai-containers.source=git@x:cluster.git\n' > "$FAKE_VOLUMES_DIR/$base1.labels"

label_val="$(PATH="$FAKE_BIN:$PATH" docker_volume_label "$base1" 'ai-containers.repo')"
check "docker_volume_label returns the requested label's value" "cluster" "$label_val"

label_missing="$(PATH="$FAKE_BIN:$PATH" docker_volume_label "$base1" 'ai-containers.nonexistent')"
check "docker_volume_label returns empty for a label that is not set" "" "$label_missing"

label_gone_vol="$(PATH="$FAKE_BIN:$PATH" docker_volume_label "no-such-volume" 'ai-containers.repo')"
check "docker_volume_label returns empty for a volume that does not exist" "" "$label_gone_vol"

PATH="$FAKE_BIN:$PATH" repo_volume_exists "cluster"
check_rc "repo_volume_exists is true for an existing base volume" 0 $?
PATH="$FAKE_BIN:$PATH" repo_volume_exists "nosuchrepo"
check_rc "repo_volume_exists is false for a repo with no backing volume" 1 $?

base_list="$(PATH="$FAKE_BIN:$PATH" repo_base_volumes | sort | tr '\n' '|')"
check "repo_base_volumes lists only base volumes, excluding --wc- working copies" \
  "ai-containers-repo-cluster|ai-containers-repo-docs|" "$base_list"

all_wc="$(PATH="$FAKE_BIN:$PATH" repo_workcopy_volumes | sort | tr '\n' '|')"
check "repo_workcopy_volumes (no arg) lists every working copy across all repos" \
  "ai-containers-repo-cluster--wc-projA|ai-containers-repo-docs--wc-projB|" "$all_wc"

one_wc="$(PATH="$FAKE_BIN:$PATH" repo_workcopy_volumes "cluster" | sort | tr '\n' '|')"
check "repo_workcopy_volumes <name> scopes to that repo's working copies only" \
  "ai-containers-repo-cluster--wc-projA|" "$one_wc"

# ─────────────────────────────────────────────────────────────────────────────
# Isolation from rvm volumes
# ─────────────────────────────────────────────────────────────────────────────
# A container group's Ruby home is a docker volume too, sharing this same prefix
# and differing ONLY in the infix: "<prefix>-rvm-<group>" vs "<prefix>-repo-<name>".
# That one substring is the entire reason `repo.sh sync/reset --all` cannot reach
# into a group's compiled rubies and wipe them. Assert it directly, so widening the
# discovery filter (or renaming an infix) fails here rather than in someone's
# workspace.
: > "$FAKE_VOLUMES_DIR/ai-containers-rvm-default"
: > "$FAKE_VOLUMES_DIR/ai-containers-rvm-docs"
: > "$FAKE_VOLUMES_DIR/ai-containers-rvm-docs--wc-decoy"   # even a --wc--looking one

iso_base="$(PATH="$FAKE_BIN:$PATH" repo_base_volumes | sort | tr '\n' '|')"
check "repo_base_volumes ignores rvm volumes entirely" \
  "ai-containers-repo-cluster|ai-containers-repo-docs|" "$iso_base"

iso_wc="$(PATH="$FAKE_BIN:$PATH" repo_workcopy_volumes | sort | tr '\n' '|')"
check "repo_workcopy_volumes ignores rvm volumes entirely" \
  "ai-containers-repo-cluster--wc-projA|ai-containers-repo-docs--wc-projB|" "$iso_wc"

# `sync --all` / `reset --all` iterate repo_registry_names, not a volume listing —
# so an rvm volume cannot become a --all target even by name collision.
iso_reg="$(repo_registry_names | grep -c 'rvm' || true)"
check "no rvm volume can appear as a sync/reset --all target" "0" "$iso_reg"

rm -f "$FAKE_VOLUMES_DIR"/ai-containers-rvm-*

: > "$FAKE_RUNNING_VOL"  # nothing running
PATH="$FAKE_BIN:$PATH" docker_volume_in_use "$base1"
check_rc "docker_volume_in_use is false when no container mounts the volume" 1 $?

printf '%s' "$base1" > "$FAKE_RUNNING_VOL"
PATH="$FAKE_BIN:$PATH" docker_volume_in_use "$base1"
check_rc "docker_volume_in_use is true when a running container mounts the volume" 0 $?
: > "$FAKE_RUNNING_VOL"

# ── The label table and the fallback it stands in for (GAP-2) ───────────────
# docker_volume_labels_load reads every repo volume's labels from one `docker
# volume ls`, each value as JSON. A value that is no JSON string, or one with
# anything escaped in it, drops the table, and the callers ask docker volume by
# volume, as before; repo.sh and project.sh call it under set -e, so dropping it
# is rc 0.
vl_load_with() {   # <each label field> → "rc=<rc> loaded=<_vl_loaded>"
  ( VLV="$1"
    docker() { printf '%s' "${repo_volume_prefix}-repo-x"; printf '\x1f%s' "$VLV" "$VLV" "$VLV" "$VLV" "$VLV" "$VLV"; printf '\n'; }
    docker_volume_labels_load; printf 'rc=%s loaded=%s' "$?" "${_vl_loaded:-}" )
}
check "a well-formed label table is loaded" "rc=0 loaded=${repo_volume_prefix}-repo-" "$(vl_load_with '"ok"')"
check "a label table with a value that is no JSON string is dropped, rc 0" "rc=0 loaded=" "$(vl_load_with 'abc')"
check "a label table with an escaped value is dropped, rc 0" "rc=0 loaded=" "$(vl_load_with '"a\"b"')"
# Without the table, docker's name filter is an unanchored regex: what it also
# returns, a name that only holds the prefix, is not this prefix's (PRJ-5).
_vl_loaded=""
: > "$FAKE_VOLUMES_DIR/my${repo_volume_prefix}-repo-other"; : > "$FAKE_VOLUMES_DIR/${repo_volume_prefix}-repo-mine"
vn="$(PATH="$FAKE_BIN:$PATH" volumes_named "${repo_volume_prefix}-repo-")"
grep -qxF "${repo_volume_prefix}-repo-mine" <<<"$vn" && ! grep -qF "my${repo_volume_prefix}-repo-other" <<<"$vn" \
  && pass "volumes_named, from docker's filter, keeps only names that start with the prefix" \
  || fail "volumes_named, from docker's filter (got: $(tr '\n' ' ' <<<"$vn"))"
rm -f "$FAKE_VOLUMES_DIR/my${repo_volume_prefix}-repo-other" "$FAKE_VOLUMES_DIR/${repo_volume_prefix}-repo-mine"
# An unlabelled working copy belongs to the registered repo whose base is its
# longest `<base>--wc-` prefix, not to the longest registered name (REPO-12).
# The registry as it was, file or no file, put back after.
reg_was=0; if [[ -f "$REGISTRY_FILE" ]]; then cp -p "$REGISTRY_FILE" "$TMP/reg.saved"; reg_was=1; fi
: > "$REGISTRY_FILE"
repo_registry_upsert ab path /p/ab 1 1 bind; repo_registry_upsert abcdefgh path /p/l 1 1 bind
check "an unlabelled working copy is its own repo's, not the longest name's" \
  "workcopy ab" "$(unlabelled_owner "${repo_volume_prefix}-repo-ab--wc-x_1")"
# The registry gains no blank line, appending or replacing: awk ends what it
# keeps with a newline, and one more would leave an empty record.
repo_registry_upsert ab path /p/ab2 1 2 bind
check "upserts leave the registry with no blank line" "0" "$(grep -c '^$' "$REGISTRY_FILE")"
# A registry record that cannot be written or removed, mktemp failing, is a
# failure, named, and the registry is left as it was.
as_it_was="$(cat "$REGISTRY_FILE")"
# (A Mac's goes past a TMPDIR that is not there: TST-78.)
mkdir "$TMP/no-mktemp"; printf '#!/bin/sh\ncase "$*" in ""|-d) exit 1 ;; esac\nexec "%s" "$@"\n' "$(command -v mktemp)" > "$TMP/no-mktemp/mktemp"; chmod +x "$TMP/no-mktemp/mktemp"
( export PATH="$TMP/no-mktemp:$PATH"; repo_registry_upsert zz path /p/zz 1 1 bind ) 2>"$TMP/err"; rc=$?
[[ "$rc" == 1 && "$(cat "$REGISTRY_FILE")" == "$as_it_was" ]] && grep -qF 'registry record for zz not written' "$TMP/err" \
  && pass "repo_registry_upsert with no temp file: rc 1, named, nothing written" || fail "repo_registry_upsert with no temp file (rc=$rc; err: $(cat "$TMP/err"))"
( export PATH="$TMP/no-mktemp:$PATH"; repo_registry_remove ab ) 2>"$TMP/err"; rc=$?
[[ "$rc" == 1 && "$(cat "$REGISTRY_FILE")" == "$as_it_was" ]] && grep -qF 'registry record for ab not removed' "$TMP/err" \
  && pass "repo_registry_remove with no temp file: rc 1, named, nothing removed" || fail "repo_registry_remove with no temp file (rc=$rc; err: $(cat "$TMP/err"))"
if (( reg_was )); then cp -p "$TMP/reg.saved" "$REGISTRY_FILE"; else rm -f "$REGISTRY_FILE"; fi

# ─────────────────────────────────────────────────────────────────────────────
# The programs repo.sh's seed containers run (GAP-2)
# ─────────────────────────────────────────────────────────────────────────────
# repo.sh hands each seed container a bash -c program, which every other test
# fakes: its fake docker records the program and runs nothing. Here each one is
# run on the host, repo.sh's own string with its container paths replaced by a
# fixture's directories, under a PATH of only what it runs: the host's cp, mkdir
# and chmod, and shims of chown, git, rsync and the helper that record what they
# are given.
# shellcheck source=tests/portability.sh
source "$REPO_DIR/tests/portability.sh"
sp_progs=()
mapfile -d '' -t sp_progs < <(
  cd "$TMP" || exit 1
  export PATH="$FAKE_BIN:$PATH"
  # shellcheck disable=SC1090,SC1091
  source "$REPO_DIR/repo.sh" >/dev/null 2>&1 </dev/null
  printf '%s\0' "${_seed_path_prog:-}" "${_sync_path_prog:-}" "${_seed_git_prog:-}" "${_git_helper_prog:-}" "${_seed_same_prog:-}"
)
SP="$TMP/sp"
if (( ${#sp_progs[@]} != 5 )) || [[ -z "${sp_progs[4]}" || -z "${sp_progs[0]}" || -z "${sp_progs[1]}" || -z "${sp_progs[2]}" || -z "${sp_progs[3]}" ]]; then
  fail "the seed programs: repo.sh defines no _seed_path_prog, _sync_path_prog, _seed_git_prog, _git_helper_prog and _seed_same_prog"
elif [[ "$SP" == *[!A-Za-z0-9/._-]* || "$SP" == */src* || "$SP" == */dst* || "$SP" == */root/.ssh* || "$SP" == */repo-git-reset.sh* ]]; then
  # The paths are pasted into the programs, some of them unquoted.
  printf 'SKIP: the seed programs, with a temporary directory their paths cannot be pasted from (%s)\n' "$SP"
else
  # sp_bin <dir> <rsync: 0|1>: a PATH holding only what the programs run.
  sp_bin() {
    local c
    mkdir -p "$1"
    for c in cp mkdir chmod; do ln -s "$(type -P "$c")" "$1/$c"; done
    # The image has GNU's cp. Where there is another one here, as on a Mac, its -a does as much for these checks,
    # but for the hard links, which that one makes files of their own.
    if ! cp --preserve=links --version >/dev/null 2>&1; then
      rm "$1/cp"; printf '#!/bin/sh\nwhile case "$1" in -*) true ;; *) false ;; esac; do shift; done\nexec "%s" -a "$@"\n' "$(type -P cp)" > "$1/cp"; chmod +x "$1/cp"
    fi
    ln -s "$BASH" "$1/bash"
    printf '%s\n' '#!/bin/sh' 'echo "chown $*" >> "$SP_LOG"' > "$1/chown"
    printf '%s\n' '#!/bin/sh' 'echo "git $* GIT_SSH_COMMAND=$GIT_SSH_COMMAND" >> "$SP_LOG"' \
      '[ -z "$SP_GIT_FAIL" ] || exit 128' > "$1/git"
    chmod +x "$1/chown" "$1/git"
    if [[ "$2" == 1 ]]; then
      printf '%s\n' '#!/bin/sh' 'echo "rsync $*" >> "$SP_LOG"' > "$1/rsync"; chmod +x "$1/rsync"
    fi
  }
  sp_bin "$SP/bin" 1; sp_bin "$SP/bin-norsync" 0
  # sp_run <program> <fixture> <bin> <args…>: the program, its /src, /dst,
  # /root/.ssh-host, /root/.ssh and /repo-git-reset.sh the fixture's src, dst,
  # sshhost, ssh and helper.sh; SPRC its status, <fixture>/log what the shims
  # were given, <fixture>/err its stderr.
  sp_run() {
    local p="$1" b="$2" bin="$3"; shift 3
    p="${p//\/root\/.ssh-host/$b/sshhost}"; p="${p//\/root\/.ssh/$b/ssh}"
    p="${p//\/repo-git-reset.sh/$b/helper.sh}"; p="${p//\/src/$b/src}"; p="${p//\/dst/$b/dst}"
    : > "$b/log"
    SP_LOG="$b/log" PATH="$bin" "$BASH" -c "$p" _ "$@" >/dev/null 2>"$b/err"; SPRC=$?
  }
  sp_log() { tr '\n' '|' < "$1/log"; }
  sp_ssh_cmd='GIT_SSH_COMMAND=ssh -o StrictHostKeyChecking=accept-new'

  # seed_from_path: everything copied, dotfiles too, then given to the user.
  B="$SP/p1"; mkdir -p "$B/src/sub" "$B/dst"; : > "$B/src/a"; : > "$B/src/.b"; : > "$B/src/sub/c"
  sp_run "${sp_progs[0]}" "$B" "$SP/bin" 1000:1000
  [[ "$SPRC" == 0 && -f "$B/dst/a" && -f "$B/dst/.b" && -f "$B/dst/sub/c" && "$(sp_log "$B")" == "chown -R 1000:1000 $B/dst|" ]] \
    && pass "seed_from_path's program copies everything, a dotfile too, then gives it to the user" \
    || fail "seed_from_path's program (rc=$SPRC; dst: $(ls -A "$B/dst" | tr '\n' ' '); log: $(sp_log "$B"))"
  # All that a file has, but for its SELinux label: a container that is not let off reads no file with the
  # label of a home folder, and the one that makes a :rwcopy working copy is such a one.
  gnu_cp=""; ! cp --preserve=links --version >/dev/null 2>&1 || gnu_cp=1
  for prog in "seed_from_path|0|bin" "sync_from_path, with no rsync|1|bin-norsync"; do
    IFS='|' read -r what i bin <<< "$prog"
    B="$SP/p1$i-label"; mkdir -p "$B/src" "$B/dst"; echo x > "$B/src/f"; chmod 750 "$B/src/f"; touch -t 202001010000 "$B/src/f"; ln "$B/src/f" "$B/src/twin"; ln -s f "$B/src/link"
    labelled=""; if chcon -t cache_home_t "$B/src/f" 2>/dev/null && [[ "$(ls -Z "$B/src/f" 2>/dev/null)" == *:cache_home_t:* ]]; then labelled=1; fi
    sp_run "${sp_progs[i]}" "$B" "$SP/$bin" 1000:1000
    [[ "$SPRC" == 0 && "$(p_stat_mode "$B/dst/f")" == 750 && ! "$B/dst/f" -nt "$B/src/f" && ! "$B/dst/f" -ot "$B/src/f" && ( "$B/dst/f" -ef "$B/dst/twin" || -z "$gnu_cp" ) && "$(readlink "$B/dst/link")" == f ]] \
      && pass "$what: rights, times, hard links and links are kept" || fail "$what: not all is kept (rc=$SPRC; $(ls -la "$B/dst" | tr '\n' ' '); $(cat "$B/err"))"
    if [[ -z "$labelled" ]]; then printf 'SKIP: %s: the label of a file (no SELinux here)\n' "$what"
    elif [[ "$(ls -Z "$B/dst/f")" != *:cache_home_t:* ]]; then pass "$what: but the SELinux label of a file is not"
    else fail "$what: the SELinux label of a file is taken into the volume: $(ls -Z "$B/dst/f")"; fi
  done
  # What goes before it: whether /src is the folder that was looked at outside. The run's own folder tells
  # whether the numbers are the same inside at all.
  ln -s "$(type -P stat)" "$SP/bin/stat"; mkdir "$SP/own"; same_own="$(stat -c '%d %i' "$SP/own" 2>/dev/null || stat -f '%d %i' "$SP/own")"
  printf '#!/bin/sh\n# As in the seed image: stat -c alone.\ncase "$2 $3" in "%%.9W "*/src) [ -z "$SRC_BORN" ] || { echo "$SRC_BORN"; exit; } ;; esac\nexec "%s" "$@"\n' "$(type -P gstat || type -P stat)" > "$SP/stat"; chmod +x "$SP/stat"; rm "$SP/bin/stat"; mv "$SP/stat" "$SP/bin/stat"
  if ! PATH="$SP/bin" stat -c '%d %i' / >/dev/null 2>&1; then printf 'SKIP: the look at /src, with no stat like that of the seed image here\n'
  else
    # When a folder was made tells it too, where the numbers are others inside, as on a Mac with Colima; and its
    # inode alone, where nothing else is the same, as with Docker Desktop there ("inode": with another device).
    born() { PATH="$SP/bin" stat -c %.9W "$1" 2>/dev/null; }
    hows=("the one that was looked at|same|same|0|copied|||" "another one|same|1 2|94||another folder||" "another one, with the same inode on another disk|same|inode|94||another folder||" "one that nobody can tell|1 2|1 2|0|copied|||"
      "one that nobody can tell, with other times inside|1 2|1 2|0|copied||1.000000001|1.000000001" "  … with none for the source|1 2|1 2|0|copied||same|"
      "the one that was looked at, by its inode alone|inode|inode|0|copied|||" "another one, by its inode alone|inode|1 2|94||another folder||"
      "the one that was looked at, by its inode where such times are others inside|inode|inode|0|copied||1.000000001|1.000000001")
    if [[ "$(born "$SP/own")" =~ ^[1-9][0-9]*\.[0-9]{9}$ ]]; then
      hows+=("the one that was looked at, by when it was made|1 2|1 2|0|copied||same|same" "another one, by when it was made|1 2|1 2|94||another folder|same|1.000000001"
        "another one, by when it was made, though its inode is the same|inode|inode|94||another folder|same|1.000000001"
        "one that was made at a whole second, as far as anybody can say|1 2|1 2|0|copied||same|978307260.000000000")
    else printf 'SKIP: the look at /src by when a folder was made (no such time here: %s)\n' "$(born "$SP/own")"; fi
    for how in "${hows[@]}"; do
      IFS='|' read -r what own src want copied says oborn sborn <<< "$how"
      B="$SP/p6"; rm -rf "$B"; mkdir -p "$B/src" "$B/dst"; : > "$B/src/a"
      [[ "$own" != same ]] || own="$same_own"; [[ "$src" != same ]] || src="$(PATH="$SP/bin" stat -c '%d %i' "$B/src")"
      [[ "$own" != inode ]] || own="0 ${same_own#* }"; [[ "$src" != inode ]] || src="$(PATH="$SP/bin" stat -c '0 %i' "$B/src")"
      [[ "$oborn" != same ]] || oborn="$(born "$SP/own")"; [[ "$sborn" != same ]] || sborn="$(born "$B/src")"
      whole=""; [[ "$sborn" != *.000000000 ]] || whole="$sborn"
      SRC_BORN="$whole" AI_OWN_ID="$own" AI_SRC_ID="$src" AI_OWN_BORN="$oborn" AI_SRC_BORN="$sborn" sp_run "${sp_progs[4]//\/own/$SP/own}${sp_progs[0]}" "$B" "$SP/bin" 1000:1000
      # What it leaves for whoever started it: that it began, and that it was the right one.
      own_holds="$(cd "$SP/own" && echo *)"; rm -f "$SP/own"/*
      case "$own$want" in "$same_own"0) told="began same" ;; *94) told="*" ;; *) told="began" ;; esac
      [[ "$what" != "the one that was looked at"* ]] || told="began same"
      [[ "$own_holds" == "$told" && "$SPRC" == "$want" && "$([[ ! -e "$B/dst/a" ]] || echo copied)" == "$copied" && "$(cat "$B/err")" == *"$says"* && ( -n "$says" || ! -s "$B/err" ) ]] \
        && pass "the look at /src: $what" || fail "the look at /src: $what (rc=$SPRC, what stands there: $own_holds, $(ls "$B/dst"), $(cat "$B/err"))"
    done
  fi
  # And what it is given from outside: when the run's own folder and the source were made, as far as that is
  # exact. A whole second is none, since two folders can have the same.
  # shellcheck disable=SC2034  # what _src_copy reads
  given() {  # <when the own folder was made> <when the source was>: what the container gets of it
    ( eval "$(sed -n '/^_base_run() {/,/^}/p; /^_src_copy() {/,/^}/p' "$REPO_DIR/repo.sh")"; own="$SP/own" one="$1" two="$2" seed_image=img seed_selinux_opt="" _seed_same_prog=""
      _ac_held_id() { echo '7 7'; }; _ac_dev_ino() { [[ "$1" == . ]] && echo '7 7' || echo '8 8'; }; docker_bind() { :; }
      _ac_born() { local born_when="$two"; [[ "$1" != "$own" ]] || born_when="$one"; [[ -n "$born_when" ]] && printf '%s' "$born_when"; }
      docker() { printf '%s\n' "$@" | sed -nE 's/^AI_(OWN|SRC)_BORN=/\1 /p' | tr '\n' ' '; }
      _src_copy seed n v "$SP" prog )
  }
  got="$(given 5.000000001 6.000000001)/$(given 5.000000000 6.000000001)/$(given "" 6.000000001)/$(given 5.000000001 "")"
  [[ "$got" == "SRC 6.000000001 OWN 5.000000001 /SRC 6.000000001 OWN  /SRC 6.000000001 OWN  /SRC  OWN 5.000000001 " ]] \
    && pass "the look at /src: it is given when both were made, and not a whole second of its own folder" || fail "the look at /src: what it is given: $got"
  # … and gives nothing away, and fails, when the copy fails.
  B="$SP/p2"; mkdir -p "$B/dst"
  sp_run "${sp_progs[0]}" "$B" "$SP/bin" 1000:1000
  [[ "$SPRC" != 0 && ! -s "$B/log" ]] \
    && pass "seed_from_path's program fails, and chowns nothing, when the copy fails" \
    || fail "seed_from_path's program with no source (rc=$SPRC; log: $(sp_log "$B"))"

  # sync_from_path: a mirror by rsync where the image has it.
  B="$SP/p3"; mkdir -p "$B/src" "$B/dst"; : > "$B/src/a"
  sp_run "${sp_progs[1]}" "$B" "$SP/bin" 1000:1000
  [[ "$SPRC" == 0 && ! -s "$B/err" && "$(sp_log "$B")" == "rsync -a --delete $B/src/ $B/dst/|chown -R 1000:1000 $B/dst|" ]] \
    && pass "sync_from_path's program mirrors with rsync, deletions included, where the image has it" \
    || fail "sync_from_path's program with rsync (rc=$SPRC; log: $(sp_log "$B"); err: $(tr '\n' ' ' < "$B/err"))"
  # … and reset's, every file rewritten (--ignore-times), with a real rsync: an
  # edit of the same length whose modification time was set back to the
  # source's survived rsync's quick check, and the "clean" volume kept it (bugs
  # review REPO-35).
  B="$SP/p3b"; mkdir -p "$B/src" "$B/dst"; : > "$B/src/a"
  sp_run "${sp_progs[1]}" "$B" "$SP/bin" 1000:1000 --ignore-times
  [[ "$SPRC" == 0 && "$(sp_log "$B")" == "rsync -a --delete --ignore-times $B/src/ $B/dst/|chown -R 1000:1000 $B/dst|" ]] \
    && pass "reset's mirror passes --ignore-times" || fail "reset's mirror (log: $(sp_log "$B"))"
  if rs_real="$(type -P rsync)"; then
    sp_bin "$SP/bin-realrsync" 0; ln -s "$rs_real" "$SP/bin-realrsync/rsync"
    B="$SP/p5"; mkdir -p "$B/src" "$B/dst"
    printf 'Build with: make all\n' > "$B/src/README"; touch -d '2026-01-02 03:04:05' "$B/src/README"
    printf 'Build with: make pwn\n' > "$B/dst/README"; touch -r "$B/src/README" "$B/dst/README"
    sp_run "${sp_progs[1]}" "$B" "$SP/bin-realrsync" 1000:1000 --ignore-times
    [[ "$SPRC" == 0 ]] && cmp -s "$B/src/README" "$B/dst/README" \
      && pass "sync_from_path's program mirrors a same-length edit whose time was set back (REPO-35)" \
      || fail "sync_from_path's program kept the edit (rc=$SPRC; dst: $(cat "$B/dst/README"); err: $(tr '\n' ' ' < "$B/err"))"
  else
    printf 'SKIP: the mirror by content, with a real rsync: none on this host\n'
  fi
  # … and cp, said, where it has not: what the volume holds beyond the source stays.
  B="$SP/p4"; mkdir -p "$B/src" "$B/dst"; : > "$B/src/a"; : > "$B/dst/old"
  sp_run "${sp_progs[1]}" "$B" "$SP/bin-norsync" 1000:1000
  [[ "$SPRC" == 0 && -f "$B/dst/a" && -f "$B/dst/old" && "$(sp_log "$B")" == "chown -R 1000:1000 $B/dst|" ]] \
    && grep -qF 'NOTE: rsync not in image; using cp (updates/adds only, no deletions).' "$B/err" \
    && pass "sync_from_path's program copies with cp, and says so, where the image has no rsync" \
    || fail "sync_from_path's program without rsync (rc=$SPRC; dst: $(ls -A "$B/dst" | tr '\n' ' '); log: $(sp_log "$B"); err: $(tr '\n' ' ' < "$B/err"))"

  # seed_from_git: the host's keys copied where ssh may write, private, then the
  # clone, accepting a new host key, then the chown.
  B="$SP/g1"; mkdir -p "$B/sshhost" "$B/dst"; : > "$B/sshhost/id_test"; : > "$B/sshhost/known_hosts"
  chmod 755 "$B/sshhost"; chmod 644 "$B/sshhost/id_test"
  sp_run "${sp_progs[2]}" "$B" "$SP/bin" git@x:r.git 1000:1000
  [[ "$SPRC" == 0 && -f "$B/ssh/id_test" && -f "$B/ssh/known_hosts" ]] \
    && [[ "$(p_stat_mode "$B/ssh")" == 700 && "$(p_stat_mode "$B/ssh/id_test")" == 600 ]] \
    && [[ "$(sp_log "$B")" == "git clone git@x:r.git $B/dst $sp_ssh_cmd|chown -R 1000:1000 $B/dst|" ]] \
    && pass "seed_from_git's program copies the keys, private, then clones and gives the clone to the user" \
    || fail "seed_from_git's program (rc=$SPRC; ssh: $(ls -A "$B/ssh" 2>&1 | tr '\n' ' '); log: $(sp_log "$B"))"
  # … with no ~/.ssh mounted, the clone still runs.
  B="$SP/g2"; mkdir -p "$B/dst"
  sp_run "${sp_progs[2]}" "$B" "$SP/bin" git@x:r.git 1000:1000
  [[ "$SPRC" == 0 && -d "$B/ssh" && -z "$(ls -A "$B/ssh")" ]] \
    && [[ "$(sp_log "$B")" == "git clone git@x:r.git $B/dst $sp_ssh_cmd|chown -R 1000:1000 $B/dst|" ]] \
    && pass "seed_from_git's program clones with no ~/.ssh to copy" \
    || fail "seed_from_git's program with no ~/.ssh (rc=$SPRC; log: $(sp_log "$B"))"
  # … and a clone that fails fails it, before the chown.
  B="$SP/g3"; mkdir -p "$B/dst"
  SP_GIT_FAIL=1 sp_run "${sp_progs[2]}" "$B" "$SP/bin" git@x:r.git 1000:1000
  [[ "$SPRC" == 128 && "$(sp_log "$B")" == "git clone git@x:r.git $B/dst $sp_ssh_cmd|" ]] \
    && pass "seed_from_git's program fails with the clone, and chowns nothing" \
    || fail "seed_from_git's program, the clone failing (rc=$SPRC; log: $(sp_log "$B"))"

  # git_helper_run: the keys copied the same way, then the helper, given every
  # argument as it was, its status the program's.
  B="$SP/h1"; mkdir -p "$B/sshhost"; : > "$B/sshhost/id_test"; chmod 755 "$B/sshhost"; chmod 644 "$B/sshhost/id_test"
  printf '%s\n' '{ printf helper; printf " [%s]" "$@"; printf " GIT_SSH_COMMAND=%s\n" "$GIT_SSH_COMMAND"; } >> "$SP_LOG"' \
    'exit 7' > "$B/helper.sh"
  sp_run "${sp_progs[3]}" "$B" "$SP/bin" inspect --x 'a b' ''
  [[ "$SPRC" == 7 && -f "$B/ssh/id_test" && "$(p_stat_mode "$B/ssh")" == 700 && "$(p_stat_mode "$B/ssh/id_test")" == 600 ]] \
    && [[ "$(sp_log "$B")" == "helper [inspect] [--x] [a b] [] $sp_ssh_cmd|" ]] \
    && pass "git_helper_run's program copies the keys, private, then runs the helper with its arguments and status" \
    || fail "git_helper_run's program (rc=$SPRC; ssh: $(ls -A "$B/ssh" 2>&1 | tr '\n' ' '); log: $(sp_log "$B"))"
fi

# ─────────────────────────────────────────────────────────────────────────────
# Hermetic guarantee: the real registry must be byte-identical to how it was
# found at the very start of this test (whether that was absent or present).
# ─────────────────────────────────────────────────────────────────────────────

if [[ -f "$REAL_HOME_REGISTRY" ]]; then
  if [[ -n "$REAL_REGISTRY_BEFORE" ]] && [[ "$(cat "$REAL_HOME_REGISTRY")" == "$REAL_REGISTRY_BEFORE" ]]; then
    pass "the real ~/.ai-containers/repos.conf is unchanged after this test run"
  else
    fail "the real ~/.ai-containers/repos.conf is unchanged after this test run"
  fi
elif [[ -z "$REAL_REGISTRY_BEFORE" ]]; then
  pass "the real ~/.ai-containers/repos.conf still does not exist (this test never created it)"
else
  fail "the real ~/.ai-containers/repos.conf is unchanged after this test run"
fi

# ─────────────────────────────────────────────────────────────────────────────

printf '\n%s failure(s)\n' "$fails"
(( fails == 0 )) || exit 1
exit 0
