#!/usr/bin/env bash
# Unit tests for tools-lib.sh descriptor parsing.
set -uo pipefail
# Hermetic: the developer's own pointers must not reach a launch — sandbox.sh
# mounts them writable and writes into the git repositories it protects there.
unset SANDBOX_COPIES VAULT_PATH SPECS_PATH DOCS_PATH ARCHITECTURE_REPO_PATH EXTRA_MOUNTS REPOS SANDBOX_ENV_FILE SANDBOX_WORKDIR
REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
fails=0
enospc_seen=0
SCAFFOLD_PROBE_ERR=""
pass() { printf 'PASS: %s\n' "$1"; }
fail() {
  printf 'FAIL: %s\n' "$1"; fails=$((fails+1))
  # Sample the environment AT THE MOMENT OF THE FAILURE — see the note above the
  # verdict at the bottom of this file for why, and why not at the end.
  if [[ -n "${TMP:-}" ]] && ! scaffold_can_write "$TMP"; then
    if (( enospc_seen == 0 )); then
      scaffold_capture "the workspace filesystem stopped accepting writes; first seen at: $1"
    fi
    enospc_seen=1
  fi
  return 0
}

# THE VERDICT, as a function, because this file has two ways out: the normal end
# and the premise gate further down that stops the run when
# tools_read_descriptor cannot terminate. Both must apply the same
# disk-full-versus-real-failure rule -- the long note above the call at the
# bottom of this file is what that rule is measuring -- and a second copy of it
# beside the gate is a copy that drifts.
verdict() {
  if (( fails > 0 )) && (( enospc_seen == 1 )); then
    printf 'SCAFFOLD-FAILED: the workspace filesystem could not take a write while this ran — the %s failure(s) above measured a full disk, not the code: %s\n' \
      "$fails" "$TMP"
    exit 1
  fi
  [[ "$fails" -eq 0 ]] && { echo "ALL PASS"; exit 0; } || { echo "$fails FAILED"; exit 1; }
}

# shellcheck source=portability.sh
source "$REPO_DIR/tests/portability.sh"
TMP="$(mktemp -d)" || { printf 'SCAFFOLD-FAILED: mktemp -d\n'; exit 1; }
# Confined to the owning process — the fixture must survive a forked child
# running this trap (F30/F32/F64; tests/test-exit-trap-ownership.sh).
# $BASHPID, not $$: $$ is unchanged in a subshell and would guard nothing.
TMP_OWNER="$BASHPID"
trap '[[ "$BASHPID" == "$TMP_OWNER" ]] && rm -rf "$TMP"' EXIT

# build.sh's sourced guard, checked before anything here reaches build.sh;
# tests/lib-build-guard.sh says why (bugs review TST-56).
# shellcheck source=lib-build-guard.sh
source "$(dirname "${BASH_SOURCE[0]}")/lib-build-guard.sh"
build_guard_check "$REPO_DIR" || verdict

# EVERY SCAFFOLDING STEP IS CHECKED, AND CHECKED FOR CONTENT.
#
# This test builds a workspace before it can assert anything, and when that
# build fails it does not stop — it measures the wreckage, and the whole file
# prints true-but-irrelevant FAIL: lines about empty descriptors. The falsify
# tier scores each mutant from that ONE run; it never diffs against a pristine
# one. So a collapsed oracle is indistinguishable from "the mutation was
# noticed" and is recorded as a KILL — whatever was mutated, or even if nothing
# was. That is how a real coverage gap disappears (backlog F30/F31).
#
# The `mktemp -d` guard alone was not enough: measured on macOS at 18-way
# concurrency, the collapse still happens with $TMP created successfully, so
# whatever fails is one of the steps AFTER it. Hence a check per step, including
# late ones — if the workspace vanishes mid-run rather than failing to build,
# only a later check can see it.
#
# EXISTENCE IS NOT ENOUGH EITHER, and that is derived from the reported failure
# rather than assumed. One collapsed worker was seen fetching
# `https://api.github.com/repos//releases/latest`. install_one reaches that
# branch ONLY when tools_read_descriptor returned 0 — so the descriptor file was
# there — with TOOL_repo empty and TOOL_install still at its "release" default:
# a file that exists, is readable, and holds nothing. `-e`/`-r` accept exactly
# that; `-s` does not. Every `cat > …` below is a fork, and a fork that dies
# after the shell has already created and truncated the target leaves precisely
# that shape.
#
# The fake `curl` is checked for the EXECUTABLE BIT for the same reason. A PATH
# entry that is absent OR merely non-executable is SKIPPED, not an error —
# measured, both shapes resolve `curl` to /usr/bin/curl — so `PATH="$FAKEBIN:$PATH"`
# quietly starts driving the code under test against the real network. Combined
# with an empty descriptor that is install-tools.sh's api_get path, whose retry
# loop sleeps 5s twice per call: one truncated descriptor alone took this file
# from 7.9 s to 16.3 s, measured. Several of them is the 44–57 s that was
# reported — and none of the output names the missing fake.
#
# SCAFFOLD-FAILED: is a channel, not just a message. tests/run-all.sh reports it
# as "could not set itself up" instead of an assertion failure, and
# falsify_verdict maps it to UNPROVEN — never KILLED — so a collapsed oracle
# subtracts from what was measured instead of inventing a kill.
scaffold_die() {   # <step> <path> <why> — the marker line, then the evidence
  printf 'SCAFFOLD-FAILED: %s — %s: %s\n' "$1" "$3" "$2"
  # "never created" and "vanished mid-run" need different fixes, and only the
  # state of the parent directory tells them apart.
  ls -la "${2%/*}" 2>&1 | sed 's/^/  /' | head -40
  # Whether the filesystem is STILL writable is what separates "the disk was
  # full" from "something else broke this artefact", and it can only be asked
  # here, while it is still true.
  if scaffold_can_write "${TMP:-${2%/*}}"; then
    scaffold_capture "a guard tripped and the workspace filesystem IS still writable"
  else
    scaffold_capture "a guard tripped and the workspace filesystem is NOT writable"
  fi
  exit 1
}
scaffold_dir() {   # <step> <dir…> — a readable, searchable directory
  local step="$1" p; shift
  for p in "$@"; do
    [[ -d "$p" ]] || scaffold_die "$step" "$p" "not a directory"
    [[ -r "$p" && -x "$p" ]] || scaffold_die "$step" "$p" "unreadable directory"
  done
}
scaffold_file() {   # <step> <file…> — a readable, NON-EMPTY regular file
  local step="$1" p; shift
  for p in "$@"; do
    [[ -f "$p" ]] || scaffold_die "$step" "$p" "not a regular file"
    [[ -r "$p" ]] || scaffold_die "$step" "$p" "unreadable"
    [[ -s "$p" ]] || scaffold_die "$step" "$p" "empty"
  done
}
scaffold_exec() {   # <step> <file…> — scaffold_file, plus the executable bit
  local step="$1" p; shift
  scaffold_file "$step" "$@"
  for p in "$@"; do
    [[ -x "$p" ]] || scaffold_die "$step" "$p" "not executable"
  done
}
# A WRITE, not `df`: measured, APFS still reported ~1.8 MB free while `cat >`
# was already leaving files empty. Read back for CONTENT, because
# empty-after-write is the shape ENOSPC takes on APFS (17 of 30 files, measured)
# rather than the failed open() that HFS+ gives. The two shapes are recorded
# separately in SCAFFOLD_PROBE_ERR — they mean different things, and the second
# is the one `df` cannot see.
scaffold_can_write() {   # <dir> — can this filesystem still take a real write?
  local p="$1/.write-probe.$$" err
  SCAFFOLD_PROBE_ERR=""
  if ! err="$( { printf '%04096d' 0 > "$p"; } 2>&1 )"; then
    SCAFFOLD_PROBE_ERR="write FAILED at open/write: ${err:-(no message)}"
    rm -f "$p" 2>/dev/null; return 1
  fi
  if [[ ! -s "$p" ]]; then
    SCAFFOLD_PROBE_ERR="write reported SUCCESS but the file came back EMPTY — delayed allocation, the failure surfaced at writeback after the shell had already returned${err:+ (stderr: $err)}"
    rm -f "$p" 2>/dev/null; return 1
  fi
  rm -f "$p" 2>/dev/null
  return 0
}

# THE CAPTURE — the machine's state at the moment the workspace stopped being
# usable, printed next to the marker so the NEXT natural failure explains itself
# instead of having to be reproduced. That is why this exists: every observed
# failure on this host landed between 03:19 and 04:09 local and none at midday,
# and a window nobody is awake for has to record itself.
#
# A NAMED HYPOTHESIS, so the dump confirms or refutes something instead of being
# a pile of numbers: APFS LOCAL TIME MACHINE SNAPSHOTS PIN SPACE THAT `df` STILL
# REPORTS AS FREE. That is a documented macOS "full disk with free space" mode
# and it fits what was measured here exactly — df healthy while writes come back
# empty. Local snapshots are taken hourly and thinned overnight, which is the
# same 03:00-04:30 clustering. `tmutil listlocalsnapshots /` is the direct test:
# snapshots present and dense at the failure time supports it, none refutes it.
#
# All macOS-only, so each command is guarded: the hermetic suite also runs inside
# ubuntu:22.04 at the declared bash floor, where none of these exist.
#
# SCAFFOLD_CAPTURE_LOG IS WHAT MAKES THIS SURVIVE THE THING IT IS FOR. Under the
# falsify tier the oracle's output goes to $FR_OUT/w<slot>.log, which is
# OVERWRITTEN by the next mutant in that slot, and the whole scratch tree is
# removed when the run ends. So a capture printed only to stdout is gone by the
# time anyone reads the run — in exactly the unattended overnight run this
# exists to serve. Set the variable to a path and the block is appended there
# too; unset (the default, including every CI and developer run) it costs a
# redirect to /dev/null.
scaffold_capture() {   # <why> — dump what explains a trip
  {
    printf 'SCAFFOLD-CAPTURE: %s\n' "$1"
    printf '  when: %s   pid: %s\n' "$(date '+%Y-%m-%d %H:%M:%S %Z')" "$$"
    [[ -n "$SCAFFOLD_PROBE_ERR" ]] && printf '  probe: %s\n' "$SCAFFOLD_PROBE_ERR"
    printf '  --- df -k ---\n'
    df -k /var/folders / "${TMP:-/}" 2>&1 | sed 's/^/  /'
    if command -v tmutil >/dev/null 2>&1; then
      printf '  --- tmutil listlocalsnapshots / ---\n'
      tmutil listlocalsnapshots / 2>&1 | sed 's/^/  /' | head -40
    fi
    if command -v diskutil >/dev/null 2>&1; then
      printf '  --- diskutil apfs list (snapshot context) ---\n'
      diskutil apfs list 2>&1 | grep -iA2 snapshot | sed 's/^/  /' | head -40
    fi
  } | tee -a "${SCAFFOLD_CAPTURE_LOG:-/dev/null}" 2>/dev/null
  return 0
}
scaffold_dir "mktemp -d (TMP)" "$TMP"

export TOOLS_D_DIR="$TMP/tools.d"; mkdir -p "$TOOLS_D_DIR"
scaffold_dir "mkdir TOOLS_D_DIR" "$TOOLS_D_DIR"
cat > "$TOOLS_D_DIR/foo.conf" <<'EOF'
repo=acme/foo
binary=foo
private=yes
config_dir=.config/foo
allowlist_fragment=acme
skills=yes
skills_crossclient=--for cross-client   # inline comment ignored
EOF
scaffold_file "write foo.conf" "$TOOLS_D_DIR/foo.conf"
cat > "$TOOLS_D_DIR/bar.conf" <<'EOF'
repo=acme/bar
EOF
scaffold_file "write bar.conf" "$TOOLS_D_DIR/bar.conf"

# shellcheck source=/dev/null
source "$REPO_DIR/tools-lib.sh"

names="$(tools_list_names | sort | tr '\n' ' ')"
[[ "$names" == "bar foo " ]] && pass "list names" || fail "list names ($names)"

# tools_list_names' "no descriptor directory" path: `[[ -d "$TOOLS_D_DIR" ]] ||
# return 0`. Callers treat a non-zero status as an error, so the 0 is
# contractual — an absent tools.d means "no tools", not "listing failed" — and
# until this assertion existed nothing exercised a missing TOOLS_D_DIR at all,
# leaving the `return 0 -> return 1` mutant alive against the whole suite
# (falsify backlog F11). The output is empty either way, so the STATUS is the
# only thing that separates them and the only thing worth asserting.
_saved_td_missing="$TOOLS_D_DIR"
export TOOLS_D_DIR="$TMP/tools.d-absent"
[[ ! -d "$TOOLS_D_DIR" ]] \
  && pass "the missing-descriptor-directory fixture really is absent" \
  || fail "the missing-descriptor-directory fixture really is absent — $TOOLS_D_DIR exists, so the assertion below would measure the normal path"
missing_out="$(tools_list_names)"; missing_rc=$?
[[ "$missing_rc" -eq 0 ]] \
  && pass "tools_list_names returns 0 when TOOLS_D_DIR does not exist" \
  || fail "tools_list_names returns 0 when TOOLS_D_DIR does not exist — got $missing_rc, which every caller reads as a listing failure rather than as an empty list"
[[ -z "$missing_out" ]] \
  && pass "tools_list_names prints nothing when TOOLS_D_DIR does not exist" \
  || fail "tools_list_names prints nothing when TOOLS_D_DIR does not exist — got '$missing_out'"
export TOOLS_D_DIR="$_saved_td_missing"

# tools_read_descriptor's reader loop (tools-lib.sh: `while IFS= read -r line ||`) is
# `while IFS= read -r line || [[ -n "$line" ]]`, and BOTH of its cond-negate
# damages make it NON-TERMINATING -- at EOF a negated read stays true forever.
# Every call to it below is in-process, so a damaged run hangs on the very next
# line and run.sh's per-mutant clock expires having observed nothing: the two
# mutants were UNPROVEN against the whole suite, not survivors of a weak
# assertion but survivors of an assertion that was never reached (backlog F22).
#
# Parse the same descriptor in a BOUNDED subprocess, and do it here rather than
# anywhere else in the file: placement is the assertion. Below this point the
# first in-process call has already hung the run.
#
# It requires the parsed VALUES and not merely completion -- a reader that
# terminated early having parsed nothing would satisfy a bound that only asked
# whether the process came back.
read_bounded="$(p_timeout 10 bash -c '
  set -uo pipefail
  export TOOLS_D_DIR="$1"
  # shellcheck source=/dev/null
  source "$2"
  tools_read_descriptor foo || exit 3
  printf "%s|%s\n" "$TOOL_repo" "$TOOL_private"
' _ "$TOOLS_D_DIR" "$REPO_DIR/tools-lib.sh")"
read_bounded_rc=$?
if [[ "$read_bounded_rc" -eq 124 ]]; then
  fail "tools_read_descriptor terminates and parses foo.conf -- it did not finish within 10s, so its reader loop never reached EOF"
  # …and STOP, on this file's own terms. Every assertion below calls
  # tools_read_descriptor in-process, so if the reader cannot terminate none of
  # them can run: the file would hang here holding a FAIL it never got to
  # report, and the tier would record a timeout with nothing observed -- which
  # is precisely the verdict this block exists to replace. A premise this total
  # is worth ending the run on, named and counted.
  verdict
elif [[ "$read_bounded_rc" -ne 0 ]]; then
  fail "tools_read_descriptor terminates and parses foo.conf -- the bounded parse exited $read_bounded_rc"
elif [[ "$read_bounded" == "acme/foo|yes" ]]; then
  pass "tools_read_descriptor terminates and parses foo.conf (got '$read_bounded')"
else
  fail "tools_read_descriptor terminates and parses foo.conf -- want 'acme/foo|yes', got '$read_bounded'"
fi

tools_read_descriptor foo
[[ "$TOOL_repo" == "acme/foo" ]] && pass "repo" || fail "repo ($TOOL_repo)"
# shellcheck disable=SC2154  # TOOL_private: set by tools_read_descriptor() in tools-lib.sh (sourced with source=/dev/null above, so shellcheck can't see it)
[[ "$TOOL_private" == "yes" ]] && pass "private" || fail "private"
[[ "$TOOL_config_dir" == ".config/foo" ]] && pass "config_dir" || fail "config_dir"
# shellcheck disable=SC2154  # TOOL_skills_crossclient: set by tools_read_descriptor() in tools-lib.sh (sourced with source=/dev/null above, so shellcheck can't see it)
[[ "$TOOL_skills_crossclient" == "--for cross-client" ]] && pass "crossclient trims comment" || fail "crossclient ($TOOL_skills_crossclient)"

# Defaults + reset: bar omits everything; binary defaults to name, private to no,
# and foo's values must not leak.
tools_read_descriptor bar
# shellcheck disable=SC2154  # TOOL_binary: set by tools_read_descriptor() in tools-lib.sh (sourced with source=/dev/null above, so shellcheck can't see it)
[[ "$TOOL_binary" == "bar" ]] && pass "binary default" || fail "binary default ($TOOL_binary)"
[[ "$TOOL_private" == "no" ]] && pass "private default" || fail "private default"
[[ -z "$TOOL_config_dir" ]] && pass "no leak" || fail "no leak ($TOOL_config_dir)"

# A '#' inside a VALUE is data, not a comment: a URL may carry a fragment or a
# '#' in a query string, and a blind ${line%%#*} silently truncated it (losing
# the rest of the URL, placeholders included) with no warning.
cat > "$TOOLS_D_DIR/hashy.conf" <<'EOF'
url=https://vendor.example/dl?token=abc#frag&arch=${ARCH}
binary=hashy   # this trailing comment IS stripped
EOF
scaffold_file "write hashy.conf" "$TOOLS_D_DIR/hashy.conf"
tools_read_descriptor hashy
# shellcheck disable=SC2154  # TOOL_url: set by tools_read_descriptor() in tools-lib.sh (sourced with source=/dev/null above, so shellcheck can't see it)
[[ "$TOOL_url" == 'https://vendor.example/dl?token=abc#frag&arch=${ARCH}' ]] \
  && pass "a '#' inside a value survives (URL fragment / query)" \
  || fail "'#' inside a value ($TOOL_url)"
[[ "$TOOL_binary" == "hashy" ]] \
  && pass "a whitespace-preceded '#' is still a comment" || fail "trailing comment ($TOOL_binary)"
rm -f "$TOOLS_D_DIR/hashy.conf"

# A BLANK LINE mid-descriptor, and a LAST LINE with no trailing newline. Both are
# read by `while IFS= read -r line || [[ -n "$line" ]]`, whose `||` exists purely
# to deliver that final newline-less line. Nothing exercised either shape, and
# the falsify mutation tier found it (backlog F11): flipping that `||` to `&&`
# makes the loop stop at the FIRST BLANK LINE, so every key after one is lost —
# and the whole hermetic suite stayed green. A descriptor is an ordinary config
# file a human edits, so a blank line between keys is not exotic.
#
# EVERY ASSERTED VALUE HERE MUST DIFFER FROM ITS DEFAULT, and that is not
# pedantry — the first version of this fixture used `binary=<the descriptor's own
# name>` and `private=no`, which are exactly what tools_read_descriptor falls
# back to (line 58's initialiser and line 89's `TOOL_binary="$name"`). Both
# assertions therefore passed on the defaults with the loop broken: vacuous, and
# the mutant still survived. Measured, pristine vs mutated:
#   binary  zzz -> probe   private  yes -> no   skills  yes -> no
printf 'repo=a/b\n\nbinary=zzz\nprivate=yes\nskills=yes' > "$TOOLS_D_DIR/blankie.conf"
scaffold_file "write blankie.conf" "$TOOLS_D_DIR/blankie.conf"
tools_read_descriptor blankie
# shellcheck disable=SC2154  # TOOL_repo: set by tools_read_descriptor() in tools-lib.sh
[[ "$TOOL_repo" == "a/b" ]] \
  && pass "a key BEFORE the blank line is read" \
  || fail "a key before the blank line is read (repo=$TOOL_repo)"
[[ "$TOOL_binary" == "zzz" ]] \
  && pass "a key AFTER a blank line is read (not the name fallback)" \
  || fail "a key after a blank line is read — got the '$TOOL_binary' fallback, so the parse stopped at the blank line"
[[ "$TOOL_private" == "yes" ]] \
  && pass "a non-default value after a blank line survives" \
  || fail "a non-default value after a blank line survives (private=$TOOL_private)"
# The LAST line carries no trailing newline: only the `||` half of the read
# condition delivers it at EOF.
# shellcheck disable=SC2154  # TOOL_skills: set by tools_read_descriptor() in tools-lib.sh
[[ "$TOOL_skills" == "yes" ]] \
  && pass "a final line with NO trailing newline is read" \
  || fail "a final line with no trailing newline is read (skills=$TOOL_skills)"
rm -f "$TOOLS_D_DIR/blankie.conf"

tools_read_descriptor missing && fail "missing returns 0" || pass "missing returns 1"

# --- install=repo-file + multi-path config_dir ----------------------------------
# A descriptor for a tool whose prebuilt binary is COMMITTED IN a repo instead of
# published as a release asset, and whose state spans two directories.
cat > "$TOOLS_D_DIR/ext.conf" <<'EOF'
repo=acme/vendored
binary=ext-cli
install=repo-file
repo_path=utils/ext/ext-cli-linux-${ARCH}
ref=main
config_dir=.ext .config/ext-cli
EOF
scaffold_file "write ext.conf (repo-file + multi-path config_dir)" "$TOOLS_D_DIR/ext.conf"
tools_read_descriptor ext
# shellcheck disable=SC2154  # TOOL_install: set by tools_read_descriptor() in tools-lib.sh (sourced with source=/dev/null above, so shellcheck can't see it)
[[ "$TOOL_install" == "repo-file" ]] && pass "install parsed" || fail "install parsed ($TOOL_install)"
[[ "$TOOL_repo_path" == 'utils/ext/ext-cli-linux-${ARCH}' ]] \
  && pass "repo_path parsed verbatim (\${ARCH} not expanded at parse time)" \
  || fail "repo_path parsed ($TOOL_repo_path)"
[[ "$TOOL_ref" == "main" ]] && pass "ref parsed" || fail "ref parsed ($TOOL_ref)"
[[ "$TOOL_config_dir" == ".ext .config/ext-cli" ]] \
  && pass "config_dir keeps a space-separated list" || fail "config_dir list ($TOOL_config_dir)"
got="$(set -- $TOOL_config_dir; printf '%s|' "$@")"
[[ "$got" == ".ext|.config/ext-cli|" ]] \
  && pass "config_dir splits into 2 paths" || fail "config_dir splits ($got)"
tools_read_descriptor foo
[[ "$TOOL_install" == "release" ]] && pass "install defaults to release" || fail "install default ($TOOL_install)"
[[ -z "$TOOL_repo_path" && -z "$TOOL_ref" ]] && pass "repo_path/ref do not leak" || fail "repo_path/ref leak"
printf 'install=url\nlatest_url=https://vendor.example/latest\n' > "$TOOLS_D_DIR/ext.conf"
scaffold_file "write ext.conf (latest_url)" "$TOOLS_D_DIR/ext.conf"
tools_read_descriptor ext
# shellcheck disable=SC2154  # TOOL_latest_url: set by tools_read_descriptor() in tools-lib.sh (sourced with source=/dev/null above)
[[ "$TOOL_latest_url" == "https://vendor.example/latest" ]] && pass "latest_url parsed" || fail "latest_url parsed ($TOOL_latest_url)"
tools_read_descriptor foo
[[ -z "$TOOL_latest_url" ]] && pass "latest_url does not leak into the next descriptor" || fail "latest_url leaks ($TOOL_latest_url)"
rm -f "$TOOLS_D_DIR/ext.conf"

# Real descriptors: pin the dtctl/dtmgd cross-client invocations, which differ
# by a subtle space (--cross-client vs --for cross-client). Field-level, not
# list-level, so this holds in repos that ship additional descriptors.
_saved_td="$TOOLS_D_DIR"; export TOOLS_D_DIR="$REPO_DIR/tools.d"
tools_read_descriptor dtctl
[[ "$TOOL_repo" == "dynatrace-oss/dtctl" && "$TOOL_skills_crossclient" == "--cross-client" ]] \
  && pass "dtctl descriptor" || fail "dtctl descriptor ($TOOL_repo / $TOOL_skills_crossclient)"
tools_read_descriptor dtmgd
[[ "$TOOL_repo" == "dynatrace-oss/dtmgd" && "$TOOL_skills_crossclient" == "--for cross-client" ]] \
  && pass "dtmgd descriptor" || fail "dtmgd descriptor ($TOOL_repo / $TOOL_skills_crossclient)"
tools_read_descriptor acli
# shellcheck disable=SC2154  # TOOL_allowlist_fragment: set by tools_read_descriptor() in tools-lib.sh (sourced with source=/dev/null above, so shellcheck can't see it)
[[ "$TOOL_install" == "url" && "$TOOL_binary" == "acli" && -z "$TOOL_repo" \
   && "$TOOL_url" == 'https://acli.atlassian.com/${OS}/latest/acli_${OS}_${ARCH}.tar.gz' \
   && "$TOOL_config_dir" == ".config/acli" && "$TOOL_allowlist_fragment" == "atlassian" ]] \
  && pass "acli descriptor (install=url, vendor host, group-scoped config)" \
  || fail "acli descriptor ($TOOL_install / $TOOL_binary / $TOOL_url / $TOOL_config_dir / $TOOL_allowlist_fragment)"
# The fragment it names must exist in both families, and the key must exist, or
# acli installs but cannot reach Atlassian / cannot be switched on at all.
# Derived from the descriptor, so renaming allowlist_fragment= without adding the
# matching fragment files is caught here rather than at container runtime.
_frag="$TOOL_allowlist_fragment"
[[ -n "$_frag" && -f "$REPO_DIR/allowlist-domains.d/${_frag}.txt" \
   && -f "$REPO_DIR/allowlist-proxy-domains.d/${_frag}.txt" ]] \
  && pass "acli's allowlist_fragment resolves to real fragment files" \
  || fail "acli's allowlist_fragment ($_frag) resolves to real fragment files"
grep -qx 'api.atlassian.com'  "$REPO_DIR/allowlist-domains.d/atlassian.txt" \
  && grep -qx 'auth.atlassian.com' "$REPO_DIR/allowlist-domains.d/atlassian.txt" \
  && grep -qx 'acli.atlassian.com' "$REPO_DIR/allowlist-domains.d/atlassian.txt" \
  && grep -qx '\*.atlassian.net'   "$REPO_DIR/allowlist-proxy-domains.d/atlassian.txt" \
  && pass "atlassian fragments carry the gateway, download and site hosts" \
  || fail "atlassian fragments carry the gateway, download and site hosts"
grep -qx 'acli=OFF' "$REPO_DIR/sandbox.conf" \
  && pass "acli key present in sandbox.conf, default OFF" \
  || fail "acli key present in sandbox.conf, default OFF"
# gitlab-cli: GitLab's glab. Its release files carry the version in their names,
# so ON has to find the newest first (latest_url), and a pin needs no lookup.
tools_read_descriptor gitlab-cli
[[ "$TOOL_install" == "url" && "$TOOL_binary" == "glab" && -z "$TOOL_repo" && "$TOOL_private" == no && "$TOOL_skills" == no \
   && "$TOOL_url" == 'https://gitlab.com/gitlab-org/cli/-/releases/v${VERSION}/downloads/glab_${VERSION}_${OS}_${ARCH}.tar.gz' \
   && "$TOOL_latest_url" == 'https://gitlab.com/gitlab-org/cli/-/releases/permalink/latest' \
   && "$TOOL_config_dir" == ".config/glab-cli" && "$TOOL_allowlist_fragment" == "gitlab" ]] \
  && pass "gitlab-cli descriptor (glab, versioned URL, latest lookup, group-scoped config, gitlab.txt)" \
  || fail "gitlab-cli descriptor ($TOOL_install / $TOOL_binary / $TOOL_url / $TOOL_latest_url / $TOOL_config_dir / $TOOL_allowlist_fragment / skills=$TOOL_skills)"
grep -qx 'gitlab.com' "$REPO_DIR/allowlist-domains.d/gitlab.txt" \
  && pass "gitlab-cli's fragment allows gitlab.com" || fail "gitlab-cli's fragment allows gitlab.com"
grep -qx 'gitlab-cli=OFF' "$REPO_DIR/sandbox.conf" \
  && pass "gitlab-cli key present in sandbox.conf, default OFF" \
  || fail "gitlab-cli key present in sandbox.conf, default OFF"
export TOOLS_D_DIR="$_saved_td"

# --- install-tools.sh pure helpers ---------------------------------------------
export TOOLS_LIB="$REPO_DIR/tools-lib.sh"
# shellcheck disable=SC2034  # OS/ARCH: pin install-tools.sh's `${OS:-...}`/`${ARCH:-...}` defaults deterministically; consumed via that expansion once sourced below (source=/dev/null hides it from shellcheck)
OS=linux ARCH=amd64
# shellcheck source=/dev/null
source "$REPO_DIR/install-tools.sh"   # sourced, not executed (guarded main)

[[ "$(asset_name dtctl v0.25.0)" == "dtctl_0.25.0_linux_amd64.tar.gz" ]] \
  && pass "asset_name" || fail "asset_name ($(asset_name dtctl v0.25.0))"



# --- ARCH resolution --------------------------------------------------------------
# Both fetch modes key off ARCH: asset_name embeds it, and repo_path may template
# ${ARCH}. A wrong value installs a binary for the wrong machine and only fails at
# runtime with "cannot execute binary file", so pin the uname mapping. ARCH comes
# from `uname -m` INSIDE the build container, i.e. the image's own platform.
for _pair in "x86_64:amd64" "aarch64:arm64"; do
  _u="${_pair%%:*}"; _want="${_pair##*:}"
  mkdir -p "$TMP/un-$_u"
  printf '#!/usr/bin/env bash\nif [[ "$1" == "-s" ]]; then echo Linux; else echo %s; fi\n' "$_u" \
    > "$TMP/un-$_u/uname"
  chmod +x "$TMP/un-$_u/uname"
  scaffold_exec "fake uname ($_u)" "$TMP/un-$_u/uname"
  _got="$(PATH="$TMP/un-$_u:$PATH" TOOLS_LIB="$REPO_DIR/tools-lib.sh" \
    bash -c 'unset ARCH OS; source "$TOOLS_LIB"; source '"$REPO_DIR"'/install-tools.sh; printf "%s/%s" "$OS" "$ARCH"')"
  [[ "$_got" == "linux/$_want" ]] \
    && pass "ARCH: uname -m $_u -> $_want" || fail "ARCH: uname -m $_u -> $_got (want linux/$_want)"
done

got="$(parse_versions 'dtctl=0.25.0;toolx=latest;empty=' | tr '\t' ':' | tr '\n' ' ')"
[[ "$got" == "dtctl:0.25.0 toolx:latest empty: " ]] \
  && pass "parse_versions" || fail "parse_versions ($got)"

# --- install=repo-file fetch (fake curl; nothing leaves the machine) -----------
cat > "$TOOLS_D_DIR/ext.conf" <<'EOF'
repo=acme/vendored
binary=ext-cli
install=repo-file
repo_path=utils/ext/ext-cli-linux-${ARCH}
EOF
scaffold_file "write ext.conf (repo-file fetch)" "$TOOLS_D_DIR/ext.conf"
FAKEBIN="$TMP/fakebin"; mkdir -p "$FAKEBIN"
scaffold_dir "mkdir FAKEBIN" "$FAKEBIN"
CURL_LOG="$TMP/curl.log"
cat > "$FAKEBIN/curl" <<CURL
#!/usr/bin/env bash
printf '%s\n' "\$@" >> "$CURL_LOG"
out=""; prev=""
for a in "\$@"; do [[ "\$prev" == "-o" ]] && out="\$a"; prev="\$a"; done
[[ -n "\$out" ]] && printf 'ELF-ish payload\n' > "\$out"
exit 0
CURL
chmod +x "$FAKEBIN/curl"
scaffold_exec "fake curl (repo-file, serves a payload)" "$FAKEBIN/curl"

# BIN_DIR is resolved from TOOLS_BIN_DIR when install-tools.sh is SOURCED (which
# already happened above), so set the in-scope variable directly. Belt and braces:
# also export TOOLS_BIN_DIR for anything that re-reads it.
export TOOLS_BIN_DIR="$TMP/bin"; mkdir -p "$TOOLS_BIN_DIR"
BIN_DIR="$TOOLS_BIN_DIR"
scaffold_dir "mkdir TOOLS_BIN_DIR" "$TOOLS_BIN_DIR"
: > "$CURL_LOG"
out="$(PATH="$FAKEBIN:$PATH" ARCH=arm64 install_one ext latest 2>&1)"
if grep -q 'https://api.github.com/repos/acme/vendored/contents/utils/ext/ext-cli-linux-arm64$' "$CURL_LOG"; then
  pass "repo-file: contents API URL built, \${ARCH} expanded, no ref for latest"
else
  fail "repo-file URL ($(grep '^https' "$CURL_LOG" | head -1))"; fi
if grep -qx 'Accept: application/vnd.github.raw' "$CURL_LOG"; then
  pass "repo-file: raw media type requested"; else fail "repo-file: raw media type requested"; fi
if [[ -x "$TOOLS_BIN_DIR/ext-cli" ]]; then
  pass "repo-file: binary installed executable"; else fail "repo-file: binary installed executable"; fi
# BLD-3: the file comes from mktemp (0600) and `chmod +x` made it 0711: the sandbox
# user could exec an ELF but not read a script binary, `file` or `sha256sum` it.
ext_mode="$(p_stat_mode "$TOOLS_BIN_DIR/ext-cli")"
[[ "$ext_mode" == 755 ]] && pass "repo-file: binary installed 0755, readable by everyone" \
  || fail "repo-file: binary installed $ext_mode, not 0755"

# An explicit ref (from the sandbox.conf value) must reach the URL.
: > "$CURL_LOG"; rm -f "$TOOLS_BIN_DIR/ext-cli"
PATH="$FAKEBIN:$PATH" ARCH=amd64 install_one ext 9f3c1ab >/dev/null 2>&1
if grep -q 'contents/utils/ext/ext-cli-linux-amd64?ref=9f3c1ab$' "$CURL_LOG"; then
  pass "repo-file: sandbox.conf value used as git ref"; else fail "repo-file ref ($(grep '^https' "$CURL_LOG" | head -1))"; fi

# The descriptor's own ref= is the default when the key is just ON (latest).
printf 'repo=acme/vendored\nbinary=ext-cli\ninstall=repo-file\nrepo_path=utils/ext/ext-cli\nref=release-1\n' \
  > "$TOOLS_D_DIR/ext.conf"
scaffold_file "write ext.conf (descriptor ref=)" "$TOOLS_D_DIR/ext.conf"
: > "$CURL_LOG"; rm -f "$TOOLS_BIN_DIR/ext-cli"
PATH="$FAKEBIN:$PATH" install_one ext latest >/dev/null 2>&1
if grep -q 'contents/utils/ext/ext-cli?ref=release-1$' "$CURL_LOG"; then
  pass "repo-file: descriptor ref= is the default for ON"; else fail "repo-file descriptor ref ($(grep '^https' "$CURL_LOG" | head -1))"; fi

# A private repo-file tool with no token must skip BEFORE any curl.
printf 'repo=acme/vendored\nbinary=ext-cli\ninstall=repo-file\nprivate=yes\nrepo_path=utils/ext/ext-cli\n' \
  > "$TOOLS_D_DIR/ext.conf"
scaffold_file "write ext.conf (private, no token)" "$TOOLS_D_DIR/ext.conf"
: > "$CURL_LOG"; rm -f "$TOOLS_BIN_DIR/ext-cli"
out="$( unset GITHUB_TOKEN; PATH="$FAKEBIN:$PATH" install_one ext latest 2>&1 )"
if [[ "$out" == *"requires GITHUB_TOKEN"* ]] && [[ ! -s "$CURL_LOG" ]] && [[ ! -e "$TOOLS_BIN_DIR/ext-cli" ]]; then
  pass "repo-file: private with no token skips before any fetch"
else
  fail "repo-file private/no-token guard"; fi

# A RELEASE-path tool whose descriptor has no repo= must skip BEFORE any curl.
# install_repo_file has refused an empty repo= since it was written; the release
# path had no such check, so the empty value reached api_get as
# `https://api.github.com/repos//releases/latest` and was retried three times
# with two 5-second sleeps. The cost was not only the ten seconds: it made this
# whole file take longer than the falsify tier's 60s per-mutant clock under any
# damage that empties a descriptor, so three tools-lib.sh mutants were scored
# `timeout+failline` — kills that depended on the FAIL: line landing before the
# clock rather than on the run finishing.
#
# The curl log is the assertion, not the elapsed time: remove the guard and the
# fetch happens, which the log records without depending on how fast the machine
# is.
printf 'binary=norepo-cli\n' > "$TOOLS_D_DIR/norepo.conf"
scaffold_file "write norepo.conf (no repo=)" "$TOOLS_D_DIR/norepo.conf"
: > "$CURL_LOG"; rm -f "$TOOLS_BIN_DIR/norepo-cli"
out="$( PATH="$FAKEBIN:$PATH" install_one norepo latest 2>&1 )"
if [[ "$out" == *"has no repo="* ]] && [[ ! -s "$CURL_LOG" ]] && [[ ! -e "$TOOLS_BIN_DIR/norepo-cli" ]]; then
  pass "a release-path descriptor with no repo= skips before any fetch"
else
  fail "a release-path descriptor with no repo= skips before any fetch — out='$out', curl log $( [[ -s "$CURL_LOG" ]] && echo NON-EMPTY || echo empty )"
fi
rm -f "$TOOLS_D_DIR/norepo.conf"

# A failed download must warn and install NOTHING. Until this case existed every
# fake curl in this file exited 0, so a "report success on failure" bug was
# invisible by construction.
printf 'repo=acme/vendored\nbinary=ext-cli\ninstall=repo-file\nrepo_path=utils/ext/ext-cli\n' > "$TOOLS_D_DIR/ext.conf"
scaffold_file "write ext.conf (failed download)" "$TOOLS_D_DIR/ext.conf"
cat > "$FAKEBIN/curl" <<'CURLFAIL'
#!/usr/bin/env bash
exit 22   # what curl -f returns for an HTTP 4xx
CURLFAIL
chmod +x "$FAKEBIN/curl"
scaffold_exec "fake curl (exit 22)" "$FAKEBIN/curl"
rm -f "$BIN_DIR/ext-cli"
# A PRIVATE TMPDIR for this one call, because the leak assertion below globs the
# directory install-tools.sh writes into, for a name every copy of this test
# uses. Pointed at the shared /tmp it answered "did ANY process leave an
# ext-cli.* here", not "did THIS install leave one" — so a second copy of the
# suite running concurrently failed it, with nothing wrong in either tree.
# That is not hypothetical: tests/falsify/run.sh runs up to `nproc` oracles at
# once and test-tools-d.sh is tools-lib.sh's declared oracle, so the tier could
# score a mutant KILLED on another worker's temp file — a survivor recorded as
# covered, which is the one outcome that tier exists to prevent. Demonstrated at
# its narrowest: `touch /tmp/ext-cli.ZZZZZZ` alone turns this suite red.
# install-tools.sh honours ${TMPDIR:-/tmp} at both of its mktemp calls, so this
# steers the code under test through the knob it already has rather than
# weakening what is asserted.
DL_TMP="$TMP/failed-download-tmp"; mkdir -p "$DL_TMP"
scaffold_dir "mkdir DL_TMP" "$DL_TMP"
out="$(TMPDIR="$DL_TMP" PATH="$FAKEBIN:$PATH" install_one ext latest 2>&1)"
if [[ "$out" == *"download failed"* ]] && [[ "$out" != *"Installed ext"* ]] && [[ ! -e "$BIN_DIR/ext-cli" ]]; then
  pass "repo-file: failed download warns and installs nothing"
else
  fail "repo-file: failed download ($out)"; fi
# ... and leaves no temp file behind. Demonstrated able to fail by deleting the
# `rm -f "$tmp"` on install-tools.sh's download-failure path: the temp file then
# stays in $DL_TMP and this fires.
if ! ls "$DL_TMP"/ext-cli.* >/dev/null 2>&1; then
  pass "repo-file: failed download leaves no temp file"; else fail "repo-file: failed download leaves no temp file"; fi
out="$(mktemp() { :; }; PATH="$FAKEBIN:$PATH" install_one ext latest 2>&1)"
[[ "$out" == "WARNING: could not create a temp file for ext — skipping." ]] \
  && pass "repo-file: a mktemp that says nothing: it is skipped, and nothing is asked for" || fail "repo-file: a mktemp that says nothing ($out)"

# A JSON payload (what the contents API returns for a DIRECTORY path) must NOT be
# installed as the binary — curl -f cannot tell it from a file.
printf 'repo=acme/vendored\nbinary=ext-cli\ninstall=repo-file\nrepo_path=utils/ext\n' > "$TOOLS_D_DIR/ext.conf"
scaffold_file "write ext.conf (directory repo_path)" "$TOOLS_D_DIR/ext.conf"
cat > "$FAKEBIN/curl" <<'CURLJSON'
#!/usr/bin/env bash
out=""; prev=""
for a in "$@"; do [[ "$prev" == "-o" ]] && out="$a"; prev="$a"; done
[[ -n "$out" ]] && printf '[{"name":"ext-cli-linux-arm64","type":"file"}]\n' > "$out"
exit 0
CURLJSON
chmod +x "$FAKEBIN/curl"
scaffold_exec "fake curl (JSON payload)" "$FAKEBIN/curl"
rm -f "$BIN_DIR/ext-cli"
out="$(PATH="$FAKEBIN:$PATH" install_one ext latest 2>&1)"
if [[ "$out" == *"returned JSON"* ]] && [[ ! -e "$BIN_DIR/ext-cli" ]]; then
  pass "repo-file: JSON payload (directory path) rejected"; else fail "repo-file: JSON payload rejected ($out)"; fi

# An unwritable install dir must warn, not claim success.
printf 'repo=acme/vendored\nbinary=ext-cli\ninstall=repo-file\nrepo_path=utils/ext/ext-cli\n' > "$TOOLS_D_DIR/ext.conf"
scaffold_file "write ext.conf (unwritable install dir)" "$TOOLS_D_DIR/ext.conf"
cat > "$FAKEBIN/curl" <<'CURLOK'
#!/usr/bin/env bash
out=""; prev=""
for a in "$@"; do [[ "$prev" == "-o" ]] && out="$a"; prev="$a"; done
[[ -n "$out" ]] && printf 'payload\n' > "$out"
exit 0
CURLOK
chmod +x "$FAKEBIN/curl"
scaffold_exec "fake curl (payload, install succeeds)" "$FAKEBIN/curl"
_saved_bin="$BIN_DIR"; BIN_DIR="$TMP/nonexistent-dir/bin"
out="$(PATH="$FAKEBIN:$PATH" install_one ext latest 2>&1)"
if [[ "$out" == *"could not install"* ]] && [[ "$out" != *"Installed ext"* ]]; then
  pass "repo-file: unwritable install dir warns instead of claiming success"
else
  fail "repo-file: unwritable install dir ($out)"; fi
BIN_DIR="$_saved_bin"

# A repo-file descriptor missing repo_path warns instead of building a bad URL.
printf 'repo=acme/vendored\nbinary=ext-cli\ninstall=repo-file\n' > "$TOOLS_D_DIR/ext.conf"
scaffold_file "write ext.conf (no repo_path)" "$TOOLS_D_DIR/ext.conf"
: > "$CURL_LOG"
out="$(PATH="$FAKEBIN:$PATH" install_one ext latest 2>&1)"
if [[ "$out" == *"repo_path"* ]] && [[ ! -s "$CURL_LOG" ]]; then
  pass "repo-file: missing repo_path warns, no fetch"; else fail "repo-file missing repo_path ($out)"; fi
# Nothing may have leaked into the image's real install dir.
[[ ! -e /usr/local/bin/ext-cli ]] \
  && pass "repo-file: test never wrote to the real /usr/local/bin" \
  || fail "repo-file: test never wrote to the real /usr/local/bin"
unset TOOLS_BIN_DIR; BIN_DIR=/usr/local/bin
rm -f "$TOOLS_D_DIR/ext.conf"

# --- install=url (vendor-hosted download) --------------------------------------
# Driven with a fake curl that serves a locally built archive, so no network is
# touched. The archive deliberately NESTS the binary in a version-named
# directory, which is how Atlassian actually packages acli
# (acli_1.3.22-stable_linux_arm64/acli) — a plain `tar -C` would not find it.
cat > "$TOOLS_D_DIR/vend.conf" <<'EOF'
binary=vend-cli
install=url
url=https://vendor.example/${OS}/latest/vend_${OS}_${ARCH}.tar.gz
EOF
scaffold_file "write vend.conf (nested archive)" "$TOOLS_D_DIR/vend.conf"
export TOOLS_BIN_DIR="$TMP/bin"; mkdir -p "$TOOLS_BIN_DIR"; BIN_DIR="$TOOLS_BIN_DIR"
scaffold_dir "mkdir TOOLS_BIN_DIR (install=url)" "$TOOLS_BIN_DIR"
# Point the installer's mktemp at our own dir: asserting on a shared /tmp glob
# would make the cleanup check depend on unrelated leftovers.
export TMPDIR="$TMP/work"; mkdir -p "$TMPDIR"
scaffold_dir "mkdir installer TMPDIR" "$TMPDIR"
NEST="$TMP/nest/vend_1.2.3-stable_linux_arm64"; mkdir -p "$NEST"
scaffold_dir "mkdir the nested fixture dir" "$NEST"
# NOT executable in the archive: the installer's own chmod +x must be what makes
# it runnable, otherwise tar preserving the bit would mask a missing chmod.
printf '#!/bin/sh\necho vend 1.2.3\n' > "$NEST/vend-cli"; chmod 644 "$NEST/vend-cli"
scaffold_file "write the nested fixture binary" "$NEST/vend-cli"
( cd "$TMP/nest" && tar czf "$TMP/vend.tar.gz" . )
scaffold_file "tar the nested fixture" "$TMP/vend.tar.gz"
# The two archive fixtures are checked for their MEMBERS, not just for being
# non-empty, because the assertions that consume them are assertions about HOW
# MANY members are named `vend-cli` — one here, two below. An archive whose
# writer died part way leaves a non-empty file that `-s` accepts and that
# unpacks to fewer members, and the only symptom is that one assertion failing
# with everything else green. That is the shape of the single-assertion collapse
# reported from the host ("failed ONLY at install=url: ambiguous archive"), so
# the fixture has to be able to rule itself out.
_n="$(tar tzf "$TMP/vend.tar.gz" 2>/dev/null | grep -c '/vend-cli$')"
[[ "$_n" == 1 ]] || scaffold_die "tar the nested fixture" "$TMP/vend.tar.gz" \
  "holds $_n member(s) named vend-cli, want 1"
cat > "$FAKEBIN/curl" <<CURLURL
#!/usr/bin/env bash
printf '%s\n' "\$@" >> "$CURL_LOG"
out=""; prev=""
for a in "\$@"; do [[ "\$prev" == "-o" ]] && out="\$a"; prev="\$a"; done
[[ -n "\$out" ]] && cp "$TMP/vend.tar.gz" "\$out"
exit 0
CURLURL
chmod +x "$FAKEBIN/curl"
scaffold_exec "fake curl (serves the nested archive)" "$FAKEBIN/curl"

: > "$CURL_LOG"; rm -f "$BIN_DIR/vend-cli"
# Under umask 077 (BLD-8): with the usual 022, `chmod +x` on the 0644 member also
# gives 0755, so the 0755 assertion below could not tell it from `chmod 0755`.
out="$(umask 077; PATH="$FAKEBIN:$PATH" OS=linux ARCH=arm64 install_one vend latest 2>&1)"
if grep -qx 'https://vendor.example/linux/latest/vend_linux_arm64.tar.gz' "$CURL_LOG"; then
  pass "install=url: \${OS}/\${ARCH} expanded in the URL"
else
  fail "install=url URL ($(grep '^https' "$CURL_LOG" | head -1))"; fi
if [[ -x "$BIN_DIR/vend-cli" ]] && grep -q 'vend 1.2.3' < <("$BIN_DIR/vend-cli"); then
  pass "install=url: binary found inside a version-named directory and installed"
else
  fail "install=url: nested binary install ($out)"; fi
if [[ -z "$(ls -A "$TMPDIR" 2>/dev/null)" ]]; then
  pass "install=url: work directory cleaned up"; else fail "install=url: work directory cleaned up ($(ls -A "$TMPDIR" | tr '\n' ' '))"; fi
# The installed file must be executable because install_url chmod'ed it (the
# archive member is mode 644).
if [[ -x "$BIN_DIR/vend-cli" ]]; then
  pass "install=url: installed binary made executable"; else fail "install=url: installed binary made executable"; fi
[[ "$(p_stat_mode "$BIN_DIR/vend-cli")" == 755 ]] && pass "install=url: binary installed 0755 (BLD-3)" \
  || fail "install=url: binary installed $(p_stat_mode "$BIN_DIR/vend-cli"), not 0755"
# curl must be invoked with -f, or an HTTP error page would be installed as the
# binary, and with a retry so a flaky CDN does not fail the build.
if grep -qx -- '-fsSL' "$CURL_LOG" && grep -qx -- '--retry' "$CURL_LOG"; then
  pass "install=url: curl uses -f and retries"; else fail "install=url: curl flags ($(tr '\n' ' ' < "$CURL_LOG"))"; fi
# A mktemp that says nothing, and that all is well: the archive went to /download.
: > "$CURL_LOG"; rm -f "$BIN_DIR/vend-cli"
out="$(mktemp() { :; }; PATH="$FAKEBIN:$PATH" OS=linux ARCH=arm64 install_one vend latest 2>&1)"
if [[ "$out" == "WARNING: could not create a temp dir for vend — skipping." && ! -s "$CURL_LOG" && ! -e "$BIN_DIR/vend-cli" ]]; then
  pass "install=url: a mktemp that says nothing: nothing is downloaded, and it is skipped"
else fail "install=url: a mktemp that says nothing ($out; curl: $(tr '\n' ' ' < "$CURL_LOG"))"; fi

# --- install=release (the default): the installed binary is 0755 too --------
# BLD-8: its `chmod 0755` had no assertion at all. A pinned version needs no API
# call; the fake curl prints the archive for the release-download URL, whose
# member is 0644, and the install runs under umask 077 so `chmod +x` would show.
cat > "$TOOLS_D_DIR/rel.conf" <<'EOF'
repo=example/rel
binary=rel-cli
EOF
scaffold_file "write rel.conf (release install)" "$TOOLS_D_DIR/rel.conf"
REL="$TMP/rel-src"; mkdir -p "$REL" "$TMP/relbin"
printf '#!/bin/sh\necho rel 1.0.0\n' > "$REL/rel-cli"; chmod 644 "$REL/rel-cli"
( cd "$REL" && tar czf "$TMP/rel.tar.gz" rel-cli )
scaffold_file "tar the release fixture" "$TMP/rel.tar.gz"
printf '#!/usr/bin/env bash\nfor a in "$@"; do case "$a" in */releases/download/*) cat "%s"; exit 0 ;; esac; done\nexit 22\n' "$TMP/rel.tar.gz" > "$TMP/relbin/curl"
chmod +x "$TMP/relbin/curl"
rm -f "$BIN_DIR/rel-cli"
out="$(umask 077; PATH="$TMP/relbin:$FAKEBIN:$PATH" OS=linux ARCH=amd64 install_one rel 1.0.0 2>&1)"
if [[ -x "$BIN_DIR/rel-cli" ]] && [[ "$(p_stat_mode "$BIN_DIR/rel-cli")" == 755 ]]; then
  pass "install=release: binary installed 0755 under umask 077 (BLD-8)"
else
  fail "install=release: binary installed $(p_stat_mode "$BIN_DIR/rel-cli" 2>/dev/null || echo none), not 0755 ($out)"
fi
rm -f "$TOOLS_D_DIR/rel.conf" "$BIN_DIR/rel-cli"

# A bare (non-archive) URL is the binary itself.
printf 'binary=vend-cli\ninstall=url\nurl=https://vendor.example/bin/vend-cli\n' > "$TOOLS_D_DIR/vend.conf"
scaffold_file "write vend.conf (bare binary URL)" "$TOOLS_D_DIR/vend.conf"
cat > "$FAKEBIN/curl" <<CURLBARE
#!/usr/bin/env bash
printf '%s\n' "\$@" >> "$CURL_LOG"
out=""; prev=""
for a in "\$@"; do [[ "\$prev" == "-o" ]] && out="\$a"; prev="\$a"; done
printf '#!/bin/sh\necho bare-binary\n' > "\$out"
exit 0
CURLBARE
chmod +x "$FAKEBIN/curl"
scaffold_exec "fake curl (bare binary)" "$FAKEBIN/curl"
rm -f "$BIN_DIR/vend-cli"
PATH="$FAKEBIN:$PATH" install_one vend latest >/dev/null 2>&1
if [[ -x "$BIN_DIR/vend-cli" ]] && grep -q 'bare-binary' < <("$BIN_DIR/vend-cli"); then
  pass "install=url: a non-archive URL is installed as the binary"; else fail "install=url: bare binary"; fi

# ${VERSION} comes from the sandbox.conf value.
printf 'binary=vend-cli\ninstall=url\nurl=https://vendor.example/v${VERSION}/vend\n' > "$TOOLS_D_DIR/vend.conf"
scaffold_file "write vend.conf (\${VERSION} template)" "$TOOLS_D_DIR/vend.conf"
: > "$CURL_LOG"; rm -f "$BIN_DIR/vend-cli"
PATH="$FAKEBIN:$PATH" install_one vend 2.5.0 >/dev/null 2>&1
grep -qx 'https://vendor.example/v2.5.0/vend' "$CURL_LOG" \
  && pass "install=url: \${VERSION} expanded from the sandbox.conf value" \
  || fail "install=url: \${VERSION} ($(grep '^https' "$CURL_LOG" | head -1))"

# latest_url=: a vendor whose file names carry the version, and whose "latest"
# address redirects to a page that ends in it (GitLab). ON asks that address;
# a pin never does. The fake curl prints CURL_LATEST for the lookup (its -w) and
# exits CURL_LATEST_RC, and serves a bare binary for the download.
printf 'binary=vend-cli\ninstall=url\nurl=https://vendor.example/v${VERSION}/vend_${VERSION}\nlatest_url=https://vendor.example/permalink/latest\n' > "$TOOLS_D_DIR/vend.conf"
scaffold_file "write vend.conf (latest_url)" "$TOOLS_D_DIR/vend.conf"
cat > "$FAKEBIN/curl" <<CURLLATEST
#!/usr/bin/env bash
printf '%s\n' "\$@" >> "$CURL_LOG"
out=""; prev=""; w=0
for a in "\$@"; do [[ "\$prev" == "-o" ]] && out="\$a"; [[ "\$a" == -w ]] && w=1; prev="\$a"; done
if (( w )); then printf '%s' "\${CURL_LATEST:-}"; exit "\${CURL_LATEST_RC:-0}"; fi
printf '#!/bin/sh\necho latest-binary\n' > "\$out"
CURLLATEST
chmod +x "$FAKEBIN/curl"
scaffold_exec "fake curl (latest_url)" "$FAKEBIN/curl"
vend_urls() { grep '^https' "$CURL_LOG" | tr '\n' ' '; }

: > "$CURL_LOG"; rm -f "$BIN_DIR/vend-cli"
out="$(PATH="$FAKEBIN:$PATH" CURL_LATEST='https://vendor.example/releases/v3.10.2' install_one vend latest 2>&1)"
[[ "$(vend_urls)" == 'https://vendor.example/permalink/latest https://vendor.example/v3.10.2/vend_3.10.2 ' && -x "$BIN_DIR/vend-cli" ]] \
  && pass "latest_url: ON installs the version its address redirects to, without the tag's v" \
  || fail "latest_url: ON (asked: $(vend_urls); $out)"
[[ "$(grep -cx -- '-fsSL' "$CURL_LOG")" == 2 && "$(grep -cx -- '--retry' "$CURL_LOG")" == 2 ]] \
  && pass "latest_url: the lookup follows redirects, uses -f and retries, as the download does" || fail "latest_url: curl flags ($(tr '\n' ' ' < "$CURL_LOG"))"

for _pin in 2.5.0 v2.5.0; do
  : > "$CURL_LOG"; rm -f "$BIN_DIR/vend-cli"
  PATH="$FAKEBIN:$PATH" CURL_LATEST='https://vendor.example/releases/v3.10.2' install_one vend "$_pin" >/dev/null 2>&1
  [[ "$(vend_urls)" == 'https://vendor.example/v2.5.0/vend_2.5.0 ' && -x "$BIN_DIR/vend-cli" ]] \
    && pass "latest_url: a pin ($_pin) is downloaded as written, with no lookup" \
    || fail "latest_url: pin $_pin (asked: $(vend_urls))"
done

# An answer that ends in no version, or none, installs nothing and says what to do.
for _ans in 'https://vendor.example/users/sign_in' 'https://vendor.example/releases/latest' 'https://vendor.example/releases/v3.1/../x' ''; do
  : > "$CURL_LOG"; rm -f "$BIN_DIR/vend-cli"
  out="$(PATH="$FAKEBIN:$PATH" CURL_LATEST="$_ans" install_one vend latest 2>&1)"
  [[ "$(vend_urls)" == 'https://vendor.example/permalink/latest ' && ! -e "$BIN_DIR/vend-cli" && "$out" == *"could not find the latest vend version"*"vend=1.2.3"* ]] \
    && pass "latest_url: '$_ans' names no version: a warning, nothing downloaded" \
    || fail "latest_url: '$_ans' (asked: $(vend_urls); $out)"
done
: > "$CURL_LOG"; rm -f "$BIN_DIR/vend-cli"
out="$(PATH="$FAKEBIN:$PATH" CURL_LATEST='https://vendor.example/releases/v3.10.2' CURL_LATEST_RC=22 install_one vend latest 2>&1)"
[[ "$(vend_urls)" == 'https://vendor.example/permalink/latest ' && ! -e "$BIN_DIR/vend-cli" && "$out" == *"could not find the latest vend version"* ]] \
  && pass "latest_url: a lookup that fails is not believed, whatever it printed" \
  || fail "latest_url: a failed lookup (asked: $(vend_urls); $out)"

# An archive with no matching binary must warn, not install junk.
printf 'binary=absent-cli\ninstall=url\nurl=https://vendor.example/x.tar.gz\n' > "$TOOLS_D_DIR/vend.conf"
scaffold_file "write vend.conf (binary absent from archive)" "$TOOLS_D_DIR/vend.conf"
cat > "$FAKEBIN/curl" <<CURLURL2
#!/usr/bin/env bash
out=""; prev=""
for a in "\$@"; do [[ "\$prev" == "-o" ]] && out="\$a"; prev="\$a"; done
cp "$TMP/vend.tar.gz" "\$out"
exit 0
CURLURL2
chmod +x "$FAKEBIN/curl"
scaffold_exec "fake curl (archive without the named binary)" "$FAKEBIN/curl"
out="$(PATH="$FAKEBIN:$PATH" install_one vend latest 2>&1)"
if [[ "$out" == *"no 'absent-cli' file inside the archive"* ]] && [[ ! -e "$BIN_DIR/absent-cli" ]]; then
  pass "install=url: archive without the named binary warns"; else fail "install=url: missing binary in archive ($out)"; fi

# REGRESSION: an archive URL with a query string or fragment must still be
# unpacked. Matching on the whole URL let a signed/CDN link fall through to the
# "this is the binary" branch, which installed the tarball itself and reported
# success.
printf 'binary=vend-cli\ninstall=url\nurl=https://vendor.example/vend_${OS}_${ARCH}.tar.gz?token=abc\n' \
  > "$TOOLS_D_DIR/vend.conf"
scaffold_file "write vend.conf (.tar.gz?query)" "$TOOLS_D_DIR/vend.conf"
cat > "$FAKEBIN/curl" <<CURLQ
#!/usr/bin/env bash
out=""; prev=""
for a in "\$@"; do [[ "\$prev" == "-o" ]] && out="\$a"; prev="\$a"; done
cp "$TMP/vend.tar.gz" "\$out"
exit 0
CURLQ
chmod +x "$FAKEBIN/curl"
scaffold_exec "fake curl (query-string archive)" "$FAKEBIN/curl"
rm -f "$BIN_DIR/vend-cli"
PATH="$FAKEBIN:$PATH" OS=linux ARCH=arm64 install_one vend latest >/dev/null 2>&1
if [[ -x "$BIN_DIR/vend-cli" ]] && grep -q 'vend 1.2.3' < <("$BIN_DIR/vend-cli" 2>/dev/null); then
  pass "install=url: .tar.gz?query is still unpacked, not installed raw"
else
  fail "install=url: .tar.gz?query unpacked (got $(head -c4 "$BIN_DIR/vend-cli" 2>/dev/null | od -An -c | tr -s ' '))"; fi

# An archive holding two files with the target name must refuse to guess.
AMB="$TMP/amb"; mkdir -p "$AMB/a" "$AMB/b"
scaffold_dir "mkdir the ambiguous fixture dirs" "$AMB/a" "$AMB/b"
printf '#!/bin/sh\necho A\n' > "$AMB/a/vend-cli"; printf '#!/bin/sh\necho B\n' > "$AMB/b/vend-cli"
scaffold_file "write the ambiguous fixture members" "$AMB/a/vend-cli" "$AMB/b/vend-cli"
( cd "$AMB" && tar czf "$TMP/amb.tar.gz" . )
scaffold_file "tar the ambiguous fixture" "$TMP/amb.tar.gz"
_n="$(tar tzf "$TMP/amb.tar.gz" 2>/dev/null | grep -c '/vend-cli$')"
[[ "$_n" == 2 ]] || scaffold_die "tar the ambiguous fixture" "$TMP/amb.tar.gz" \
  "holds $_n member(s) named vend-cli, want 2"
printf 'binary=vend-cli\ninstall=url\nurl=https://vendor.example/amb.tar.gz\n' > "$TOOLS_D_DIR/vend.conf"
scaffold_file "write vend.conf (ambiguous archive)" "$TOOLS_D_DIR/vend.conf"
cat > "$FAKEBIN/curl" <<CURLAMB
#!/usr/bin/env bash
out=""; prev=""
for a in "\$@"; do [[ "\$prev" == "-o" ]] && out="\$a"; prev="\$a"; done
cp "$TMP/amb.tar.gz" "\$out"
exit 0
CURLAMB
chmod +x "$FAKEBIN/curl"
scaffold_exec "fake curl (ambiguous archive)" "$FAKEBIN/curl"
rm -f "$BIN_DIR/vend-cli"
out="$(PATH="$FAKEBIN:$PATH" install_one vend latest 2>&1)"
if [[ "$out" == *"refusing to guess"* ]] && [[ ! -e "$BIN_DIR/vend-cli" ]]; then
  pass "install=url: ambiguous archive refuses to guess"; else fail "install=url: ambiguous archive ($out)"; fi

# A pinned version that the url= template cannot express must say so.
printf 'binary=vend-cli\ninstall=url\nurl=https://vendor.example/latest/vend.tar.gz\n' > "$TOOLS_D_DIR/vend.conf"
scaffold_file "write vend.conf (unpinnable url=)" "$TOOLS_D_DIR/vend.conf"
out="$(PATH="$FAKEBIN:$PATH" install_one vend 9.9.9 2>&1)"
[[ "$out" == *"cannot be pinned"* ]] \
  && pass "install=url: pinned version with no \${VERSION} in url= warns" \
  || fail "install=url: pin warning ($out)"

# A failed download installs nothing.
printf 'binary=vend-cli\ninstall=url\nurl=https://vendor.example/x.tar.gz\n' > "$TOOLS_D_DIR/vend.conf"
scaffold_file "write vend.conf (failed download)" "$TOOLS_D_DIR/vend.conf"
printf '#!/usr/bin/env bash\nexit 22\n' > "$FAKEBIN/curl"; chmod +x "$FAKEBIN/curl"
scaffold_exec "fake curl (exit 22, install=url)" "$FAKEBIN/curl"
rm -f "$BIN_DIR/vend-cli"
out="$(PATH="$FAKEBIN:$PATH" install_one vend latest 2>&1)"
if [[ "$out" == *"download failed"* ]] && [[ ! -e "$BIN_DIR/vend-cli" ]]; then
  pass "install=url: failed download installs nothing"; else fail "install=url: failed download ($out)"; fi

# An empty url= warns instead of curling nothing.
printf 'binary=vend-cli\ninstall=url\n' > "$TOOLS_D_DIR/vend.conf"
scaffold_file "write vend.conf (empty url=)" "$TOOLS_D_DIR/vend.conf"
out="$(PATH="$FAKEBIN:$PATH" install_one vend latest 2>&1)"
[[ "$out" == *"url= is empty"* ]] && pass "install=url: empty url= warns" || fail "install=url: empty url= ($out)"
unset TOOLS_BIN_DIR TMPDIR; BIN_DIR=/usr/local/bin
rm -f "$TOOLS_D_DIR/vend.conf"

# --- enabled_agents_csv --------------------------------------------------------
CONF="$TMP/sandbox.conf"
cat > "$CONF" <<'EOF'
claude-code=ON
copilot=ON
codex=OFF
gemini=OFF
kiro=OFF
EOF
scaffold_file "write the agents fixture sandbox.conf" "$CONF"
export SANDBOX_CONF="$CONF"
# shellcheck source=/dev/null
source "$REPO_DIR/sandbox-common.sh"
[[ "$(enabled_agents_csv)" == "claude-code,copilot" ]] \
  && pass "enabled_agents_csv" || fail "enabled_agents_csv ($(enabled_agents_csv))"

# Every agent key must be reachable: with only OFF fixtures, dropping a key from
# the function's own list would go unnoticed. Flip each one ON in turn.
for _agent in claude-code copilot codex gemini kiro; do
  printf 'claude-code=OFF\ncopilot=OFF\ncodex=OFF\ngemini=OFF\nkiro=OFF\n' > "$CONF"
  conf_set() { sed -i.bak "s/^${1}=OFF/${1}=ON/" "$CONF" && rm -f "$CONF.bak"; }
  conf_set "$_agent"
  scaffold_file "flip $_agent ON in the agents fixture" "$CONF"
  [[ "$(enabled_agents_csv)" == "$_agent" ]] \
    && pass "enabled_agents_csv: $_agent alone" \
    || fail "enabled_agents_csv: $_agent alone ($(enabled_agents_csv))"
done
# All five together, to pin the order the container relies on.
printf 'claude-code=ON\ncopilot=ON\ncodex=ON\ngemini=ON\nkiro=ON\n' > "$CONF"
scaffold_file "write the all-five agents fixture" "$CONF"
[[ "$(enabled_agents_csv)" == "claude-code,copilot,codex,gemini,kiro" ]] \
  && pass "enabled_agents_csv: all five, stable order" \
  || fail "enabled_agents_csv: all five ($(enabled_agents_csv))"
# Restore the fixture the later build.sh assertions append to.
printf 'claude-code=ON\ncopilot=ON\ncodex=OFF\ngemini=OFF\nkiro=OFF\n' > "$CONF"
scaffold_file "restore the agents fixture" "$CONF"

# --- build.sh pure helpers -----------------------------------------------------
# Reuse the earlier foo(private)/bar descriptors; enable foo (pinned) + bar (ON).
cat >> "$CONF" <<'EOF'
foo=1.2.3
bar=ON
EOF
scaffold_file "append the tool keys to the fixture" "$CONF"
# Two tools that are not on: baz=OFF and qux= (empty) name no version to install
# (feature-gaps review GAP-2). Added here, after the "list names" check above.
printf 'repo=acme/baz\n' > "$TOOLS_D_DIR/baz.conf"
printf 'repo=acme/qux\n' > "$TOOLS_D_DIR/qux.conf"
printf 'baz=OFF\nqux=\n' >> "$CONF"
scaffold_file "write the baz/qux descriptors" "$TOOLS_D_DIR/baz.conf" "$TOOLS_D_DIR/qux.conf"
scaffold_file "the foo/bar descriptors are still there" \
  "$TOOLS_D_DIR/foo.conf" "$TOOLS_D_DIR/bar.conf"
# shellcheck source=/dev/null
source "$REPO_DIR/build.sh"   # guarded: sourcing must not build
set +e   # build.sh's `set -euo pipefail` leaks into this file via source; restore
         # this suite's intended mode so later non-idiom lines can't abort it.

tv="$(tool_versions_arg)"
[[ "$tv" == *"foo=1.2.3"* && "$tv" == *"bar=latest"* ]] \
  && pass "tool_versions_arg" || fail "tool_versions_arg ($tv)"
[[ "$tv" != *"baz="* && "$tv" != *"qux="* ]] \
  && pass "tool_versions_arg leaves out a tool set to OFF or left empty" \
  || fail "tool_versions_arg named a tool that is not on ($tv)"

frags="$(active_tool_fragments | tr '\n' ' ')"
[[ "$frags" == *"acme"* ]] && pass "active_tool_fragments" || fail "active_tool_fragments ($frags)"

# Dedup: two DISTINCT active tools naming the same fragment must yield it once
# (the case sort -u exists for — dtctl and dtmgd both use `dynatrace`). Isolated
# in a subshell with its own TOOLS_D_DIR/SANDBOX_CONF so the main fixture is untouched.
_ddir="$TMP/dedup.d"; mkdir -p "$_ddir"
scaffold_dir "mkdir the dedup fixture dir" "$_ddir"
printf 'allowlist_fragment=shared\n' > "$_ddir/aa.conf"
printf 'allowlist_fragment=shared\n' > "$_ddir/bb.conf"
printf 'aa=ON\nbb=ON\n' > "$TMP/dedup.conf"
scaffold_file "write the dedup fixtures" "$_ddir/aa.conf" "$_ddir/bb.conf" "$TMP/dedup.conf"
dedup_out="$(TOOLS_D_DIR="$_ddir" SANDBOX_CONF="$TMP/dedup.conf" bash -c '
  source "'"$REPO_DIR"'/sandbox-common.sh"; source "'"$REPO_DIR"'/build.sh"
  active_tool_fragments' | tr '\n' ' ')"
[[ "$dedup_out" == "shared " ]] && pass "active_tool_fragments dedup" || fail "active_tool_fragments dedup ($dedup_out)"


# foo is private + no token → preflight must warn on stderr, non-fatally.
( unset GITHUB_TOKEN GITHUB_PERSONAL_ACCESS_TOKEN; preflight_private_tools ) 2>"$TMP/pf.err"
grep -q "PRIVATE tool is enabled" "$TMP/pf.err" && pass "preflight warns" || fail "preflight warns"
# …about the private tool by name, not about bar, which is public, and ends
# with what to do (GAP-2).
grep -qF -- '- foo (acme/foo) will be SKIPPED' "$TMP/pf.err" && ! grep -qF -- '- bar (' "$TMP/pf.err" \
  && grep -qF 'Set GITHUB_TOKEN on the host and rebuild' "$TMP/pf.err" \
  && pass "preflight names the private tool, not the public one, and says to set GITHUB_TOKEN" \
  || fail "preflight's warning ($(tr '\n' ' ' < "$TMP/pf.err"))"
# With a token there is nothing to warn about, and it returns 0: build_image
# runs it under set -e, so a 1 would end the build before docker build.
( unset GITHUB_PERSONAL_ACCESS_TOKEN; GITHUB_TOKEN=fake-token; preflight_private_tools ) 2>"$TMP/pf-tok.err"
pf_rc=$?
[[ "$pf_rc" == 0 && ! -s "$TMP/pf-tok.err" ]] && pass "preflight with a token says nothing and returns 0" \
  || fail "preflight with a token (rc=$pf_rc: $(tr '\n' ' ' < "$TMP/pf-tok.err"))"
# No private tool on (foo turned OFF, its line replaced: the first line of a
# key is the one read), no token: nothing to say at all.
sed -i.bak 's/^foo=1\.2\.3$/foo=OFF/' "$CONF" && rm -f "$CONF.bak"
( unset GITHUB_TOKEN GITHUB_PERSONAL_ACCESS_TOKEN; preflight_private_tools ) 2>"$TMP/pf-pub.err"
pf_rc=$?
[[ "$pf_rc" == 0 && ! -s "$TMP/pf-pub.err" ]] && pass "preflight with only public tools on says nothing" \
  || fail "preflight with only public tools on (rc=$pf_rc: $(tr '\n' ' ' < "$TMP/pf-pub.err"))"
sed -i.bak 's/^foo=OFF$/foo=1.2.3/' "$CONF" && rm -f "$CONF.bak"

# --- sandbox.sh group-scoped tool config + AI_AGENTS_ENABLED ---------------------
RTMP="$(mktemp -d)" || { printf 'SCAFFOLD-FAILED: mktemp -d (RTMP)\n'; exit 1; }
scaffold_dir "mktemp -d (RTMP)" "$RTMP"
export HOME="$RTMP/home"; mkdir -p "$HOME/.config/dtctl"; echo hostcfg > "$HOME/.config/dtctl/config"
scaffold_dir "mkdir the fake HOME" "$HOME/.config/dtctl"
scaffold_file "seed the fake HOME" "$HOME/.config/dtctl/config"
export AI_CONTAINER_GROUP_INIT=clean
unset VAULT_PATH SPECS_PATH DOCS_PATH ARCHITECTURE_REPO_PATH
unset TOOLS_D_DIR   # earlier sections in this file point it at a synthetic foo/bar
                    # dir; sandbox.sh must resolve the real repo tools.d (dtctl/dtmgd).
RCONF="$RTMP/sandbox.conf"
cat > "$RCONF" <<'EOF'
claude-code=ON
copilot=OFF
codex=OFF
gemini=OFF
kiro=OFF
dtctl=0.25.0
dtmgd=OFF
EOF
scaffold_file "write the launcher fixture sandbox.conf" "$RCONF"
export SANDBOX_CONF="$RCONF"
mkdir -p "$RTMP/bin" "$RTMP/app"; CAP="$RTMP/args.txt"
scaffold_dir "mkdir the launcher dirs" "$RTMP/bin" "$RTMP/app"
cat > "$RTMP/bin/docker" <<DOCKER
#!/usr/bin/env bash
source "$REPO_DIR/tests/lib-docker-mounts.sh"; mounts_as_v "\$@"; set -- "\${MOUNTS_AS_V[@]}"
[[ "\$1" == volume ]] && exec bash "$REPO_DIR/tests/lib-fake-docker-volume.sh" "$RTMP/volumes" "\$@"
if [[ "\$1" == "run" ]]; then shift; printf '%s\n' "\$@" > "$CAP"; exit 0; fi
exit 1
DOCKER
chmod +x "$RTMP/bin/docker"
scaffold_exec "fake docker" "$RTMP/bin/docker"
PATH="$RTMP/bin:$PATH" bash -c 'cd "$1" && shift && exec bash "$@"' _ "$RTMP" "$REPO_DIR/sandbox.sh" restricted "$RTMP/app" \
  >/dev/null 2>&1 </dev/null || true

grep -q "\.ai-containers/.*/\.config/dtctl:" "$CAP" && pass "dtctl config mounted from group" || fail "dtctl config mount"
grep -qx "AI_AGENTS_ENABLED=claude-code" "$CAP" && pass "AI_AGENTS_ENABLED passed" || fail "AI_AGENTS_ENABLED"
# Seed: group copy created from host, containing the host's file.
GROOT="$HOME/.ai-containers"
# Captured, not piped into `grep -q .`: that pipeline matches on find's FIRST
# line and exits, leaving find walking the tree into a closed pipe — and under
# `set -o pipefail` find's 141 becomes the pipeline's status, failing an
# assertion whose subject is right there. See wf_has_step in
# tests/lib-layer-checks.sh for the measured version of this hazard.
_seeded="$(find "$GROOT" -path '*/.config/dtctl/config')"
[[ -n "$_seeded" ]] && pass "group dtctl seeded from host" || fail "seed from host"

# Second run: group dir already exists → must NOT be re-seeded (group state wins).
# Prove it by changing the host file and confirming the group copy is untouched.
echo hostcfg-changed > "$HOME/.config/dtctl/config"
scaffold_file "change the host config for the re-seed check" "$HOME/.config/dtctl/config"
PATH="$RTMP/bin:$PATH" bash -c 'cd "$1" && shift && exec bash "$@"' _ "$RTMP" "$REPO_DIR/sandbox.sh" restricted "$RTMP/app" \
  >/dev/null 2>&1 </dev/null || true
GROUP_CFG="$(find "$GROOT" -path '*/.config/dtctl/config' | head -n1)"
[[ -n "$GROUP_CFG" ]] && [[ "$(cat "$GROUP_CFG")" == "hostcfg" ]] \
  && pass "group dtctl not re-seeded on second run" || fail "group dtctl not re-seeded on second run"
rm -rf "$RTMP"

# A FAILURE MEASURED ON A FILESYSTEM THAT CANNOT TAKE A WRITE IS NOT AN
# ASSERTION FAILURE.
#
# Every guard above covers something THIS FILE writes. None of them can cover
# what the CODE UNDER TEST writes: out of disk, sandbox.sh never reaches its
# `docker run`, so $CAP is empty and the launcher assertions fail with every
# scaffolding artefact above intact and correct. Guarding $CAP itself is not the
# answer — it is the artefact under assertion, and a guard there would swallow a
# real launcher regression.
#
# MEASURED on a 60 MB APFS volume that fills up part way through the run and
# stays full, with the onset swept across the run so it lands in every section
# in turn. Same 40 onsets, three trees, no mutation anywhere in any of them:
#
#   9fb3801 (the -e/-r guards)          6 of 18 onsets scored KILLED
#   + the per-step content guards       3 of 40 scored KILLED — all of them
#                                       `FAIL: dtctl config mount`
#   + this probe                        0 of 40; those same three onsets are
#                                       UNPROVEN instead
#
# So fail() asks the one question that separates the two cases, AT THE MOMENT OF
# EACH FAILURE. Not here at the end, which was tried first and does not work:
# `rm -rf "$RTMP"` two lines above frees the very space that was exhausted, so
# by the time control reaches this line the probe passes and the run is scored
# KILLED anyway — measured, 6 of 16 before the probe was moved into fail().
# --- api_get: the retry loop, exercised (backlog F4) ---------------------------
# THE CREDENTIAL STATE IS PINNED FOR THIS WHOLE SECTION. These cases count curl
# invocations to exercise the RETRY LOOP, and api_get makes one extra anonymous
# pass when a credential was configured and every attempt failed. Inheriting
# AUTH_ARGS from the environment would therefore make each count mean something
# different depending on whether the developer happens to export GITHUB_TOKEN —
# green on one machine, red on another, for a reason unrelated to the code. The
# cases that are ABOUT the credential set it themselves, below.
AUTH_ARGS=()
# The release path's GitHub API call, and the one function in this file nothing
# executed. Its siblings install_repo_file, install_url and expand_placeholders
# all run transitively via install_one; this ran only when a real network call
# was made, which no hermetic test makes.
#
# PLACED LAST ON PURPOSE: ag_fake_curl overwrites $FAKEBIN/curl, and every
# earlier case in this file installs its own fake there. Inserted mid-file it
# silently displaced the repo-file fixture and took five unrelated assertions
# down with it — caught immediately, and the reason it is written down is that
# the next person to add a case here will reach for the same $FAKEBIN.
#
# TIME IS CONTROLLED, NOT WAITED OUT. api_get sleeps 5s between attempts, so a
# faithful test of "it retries three times" would cost 10 seconds per case and
# this file already carries a comment about that cost. `sleep` is overridden
# with a shell FUNCTION — which takes precedence over the builtin for a function
# sourced into this same shell — so the wait is RECORDED instead of endured.
# That is strictly more than waiting would prove: it asserts the delay happened
# AND how long it was asked for.
# This file has pass()/fail() but no check(); the first draft of this block
# called one anyway and bash reported `check: command not found` on stderr while
# the file still printed ALL PASS — every assertion here silently absent. Named
# ag_check rather than check so it cannot be mistaken for a shared helper.
ag_check() {   # <label> <expected> <actual>
  if [[ "$2" == "$3" ]]; then pass "$1"; else fail "$1"$'\n'"       expected: $2"$'\n'"       got:      $3"; fi
}
AG_CURL_LOG="$TMP/apiget-curl.log"
AG_SLEEP_LOG="$TMP/apiget-sleep.log"
sleep() { printf '%s\n' "${1:-}" >> "$AG_SLEEP_LOG"; }   # never actually waits

ag_fake_curl() {   # <exit code> <body…> — a curl that records its argv
  cat > "$FAKEBIN/curl" <<CURL
#!/usr/bin/env bash
printf '%s\n' "\$*" >> "$AG_CURL_LOG"
printf '%s' '$2'
exit $1
CURL
  chmod +x "$FAKEBIN/curl"
  scaffold_exec "fake curl (api_get)" "$FAKEBIN/curl"
}
ag_run() {   # <exit> <body> → sets AG_OUT/AG_CALLS/AG_SLEEPS
  : > "$AG_CURL_LOG"; : > "$AG_SLEEP_LOG"
  ag_fake_curl "$1" "$2"
  AG_OUT="$(PATH="$FAKEBIN:$PATH" api_get 'https://api.github.com/repos/acme/thing/releases/latest')"
  AG_CALLS="$(grep -c . "$AG_CURL_LOG")"
  AG_SLEEPS="$(grep -c . "$AG_SLEEP_LOG")"
}

# 1. A body on the first attempt is returned, and nothing is retried.
ag_run 0 '{"tag_name":"v1.2.3"}'
ag_check "api_get returns the body on success" '{"tag_name":"v1.2.3"}' "$AG_OUT"
ag_check "  … calling curl exactly once" "1" "$AG_CALLS"
ag_check "  … and never sleeping" "0" "$AG_SLEEPS"

# 2. curl failing outright is retried three times, then gives up EMPTY.
#    Empty is the contract: install_one reads the result and skips the tool.
#
#    THE BODY HERE IS THE POINT, and writing this case is what found the defect.
#    curl is made to write output AND exit non-zero — the shape a connection
#    reset part-way through a successful response takes, which `-f` does not
#    suppress the way it suppresses an HTTP error page. api_get kept `body` from
#    the failed attempt and returned the fragment as the API's answer, which
#    install_one would then parse for a tag.
# THE CALL COUNT DEPENDS ON WHETHER A CREDENTIAL WAS CONFIGURED, so both states
# are pinned here rather than left to the developer's environment. api_get takes
# three attempts; when a token was configured it then makes ONE anonymous pass,
# because a STALE credential otherwise skips a public tool that installs fine
# with no token at all. Before that fallback existed this assertion happened to
# hold either way, and a run with GITHUB_TOKEN exported would now silently mean
# something different from a run without it.
AUTH_ARGS=()
ag_run 22 'partial-body-then-connection-reset'
ag_check "api_get gives up empty after three failed attempts, discarding any partial body" "" "$AG_OUT"
ag_check "  … having called curl three times, with no credential to fall back from" "3" "$AG_CALLS"

AUTH_ARGS=(-H "Authorization: Bearer tok-stale")
ag_run 22 'partial-body-then-connection-reset'
ag_check "  … and a FOURTH, anonymous, when a credential was configured and failed" "4" "$AG_CALLS"
grep -q 'Authorization' <<< "$(tail -1 "$AG_CURL_LOG")" \
  && fail "  … with the credential dropped on that last attempt" \
  || pass "  … with the credential dropped on that last attempt"
AUTH_ARGS=()   # back to the section default for the cases that follow
ag_check "  … and waited twice, between the attempts and not after the last" "2" "$AG_SLEEPS"
ag_check "  … five seconds each time" "5"$'\n'"5" "$(cat "$AG_SLEEP_LOG")"

# 3. THE ONE A NAIVE READING MISSES. curl exiting 0 with an EMPTY body is a
#    FAILURE — `&& [ -n "$body" ]` — because the GitHub API answers a rate-limit
#    or a missing tag that way. Without that half, api_get would return empty on
#    the first attempt and never retry, and install_one would report the tool
#    unavailable on a blip that a retry would have cleared.
ag_run 0 ''
ag_check "api_get treats an empty body from a SUCCESSFUL curl as failure" "" "$AG_OUT"
ag_check "  … and retries it, three attempts in all" "3" "$AG_CALLS"

# 4. The request itself: the API media type, and the URL it was given.
ag_run 0 '{"ok":true}'
grep -q 'Accept: application/vnd.github+json' "$AG_CURL_LOG" \
  && pass "api_get asks for the GitHub API media type" \
  || fail "api_get asks for the GitHub API media type ($(cat "$AG_CURL_LOG"))"
grep -q 'https://api.github.com/repos/acme/thing/releases/latest' "$AG_CURL_LOG" \
  && pass "  … at the URL it was handed" \
  || fail "  … at the URL it was handed ($(cat "$AG_CURL_LOG"))"
grep -q -- '-fsSL' "$AG_CURL_LOG" \
  && pass "  … with -f, so an HTTP error is a non-zero exit rather than a body" \
  || fail "  … with -f, so an HTTP error is a non-zero exit rather than a body ($(cat "$AG_CURL_LOG"))"

# 5. AUTH_ARGS is OPTIONAL — the token path and the tokenless one.
#
#    A NOTE ON WHAT THIS DOES *NOT* PROVE, because the first version of this
#    comment claimed it did. `${AUTH_ARGS[@]+"${AUTH_ARGS[@]}"}` reads as a
#    guard against `set -u` aborting on an unset array — and at the declared
#    floor it is not one: bash has expanded an unset array to nothing without
#    error since 4.4, measured here on 5.2 with `set -u` in force. The guard is
#    vestigial, harmless, and the assertions below cannot demonstrate it failing
#    because removing it changes nothing on any bash this project supports.
#    What they DO pin is the behaviour that matters either way: the header is
#    sent when a token is configured, and the call still works when none is.
# shellcheck disable=SC2034  # read by api_get, sourced from install-tools.sh above
AUTH_ARGS=(-H "Authorization: Bearer tok-abc")
ag_run 0 '{"ok":true}'
grep -q 'Authorization: Bearer tok-abc' "$AG_CURL_LOG" \
  && pass "api_get passes AUTH_ARGS when a token is configured" \
  || fail "api_get passes AUTH_ARGS when a token is configured ($(cat "$AG_CURL_LOG"))"
unset AUTH_ARGS
ag_run 0 '{"ok":true}'
ag_check "  … and works with no AUTH_ARGS configured at all" '{"ok":true}' "$AG_OUT"
grep -q 'Authorization' "$AG_CURL_LOG" \
  && fail "  … sending no Authorization header when there is no token" \
  || pass "  … sending no Authorization header when there is no token"

# --- a STALE token must not silently drop a PUBLIC tool ------------------------
# A token that EXISTS and is STALE — rotated in `gh`, still exported from a shell
# profile — is a case AGENTS.md documents as live. Measured 2026-09-03 against
# dynatrace-oss/dtctl's releases/latest: no token 200, valid token 200, STALE
# 401. `-f` turns that 401 into a failed transfer, api_get returns empty, and the
# tool is SKIPPED. So a PUBLIC tool that installs fine with NO token stops
# installing because a variable was set, and because every failure here is
# non-fatal by design the build still succeeds — the image just ships without a
# tool sandbox.conf asked for.
#
# Same defect #234 fixed for the Dockerfile's installer fetches; this was the one
# place outside that change. The fake curl below reproduces the server's
# behaviour rather than the symptom: it FAILS whenever it is given an
# Authorization header and succeeds without one, so the assertion is about the
# fallback actually happening, not about a string in the source.
STALE_LOG="$TMP/stale-curl.log"
# ITS OWN BIN DIR AND ITS OWN AUTH STATE. Earlier sections in this file
# deliberately `unset TOOLS_BIN_DIR` (line ~805) and `unset AUTH_ARGS`
# (line ~1074), so a block at the end of the file that inherits either is
# reading whatever the last test left behind — which for BIN_DIR is
# /usr/local/bin, i.e. outside the scratch tree.
# SELF-CONTAINED, because earlier sections deliberately unset the state this
# needs: TOOLS_BIN_DIR (line ~805) and TOOLS_D_DIR, which is restored to the REAL
# tools.d at line ~407 and then left behind. A block at the end of the file that
# inherits either is reading whatever the last test happened to leave, and
# install_one exits without a descriptor — silently, which is how this first
# presented.
export TOOLS_BIN_DIR="$TMP/bin-stale"; mkdir -p "$TOOLS_BIN_DIR"
BIN_DIR="$TOOLS_BIN_DIR"
scaffold_dir "mkdir TOOLS_BIN_DIR for the stale-token case" "$TOOLS_BIN_DIR"
export TOOLS_D_DIR="$TMP/tools.d-stale"; mkdir -p "$TOOLS_D_DIR"
cat > "$TOOLS_D_DIR/ext.conf" <<'EOF'
repo=acme/vendored
binary=ext-cli
install=repo-file
repo_path=utils/ext/ext-cli-linux-${ARCH}
EOF
scaffold_file "write ext.conf for the stale-token case" "$TOOLS_D_DIR/ext.conf"
cat > "$FAKEBIN/curl" <<CURL
#!/usr/bin/env bash
printf '%s\n' "\$*" >> "$STALE_LOG"
for a in "\$@"; do [[ "\$a" == Authorization:* ]] && exit 22; done
out=""; prev=""
for a in "\$@"; do [[ "\$prev" == "-o" ]] && out="\$a"; prev="\$a"; done
[[ -n "\$out" ]] && printf 'ELF-ish payload\n' > "\$out"
exit 0
CURL
chmod +x "$FAKEBIN/curl"
scaffold_exec "fake curl (rejects a credential, serves anonymously)" "$FAKEBIN/curl"

: > "$STALE_LOG"
rm -f "$TOOLS_BIN_DIR/ext-cli"
# SET EXPLICITLY, NOT AS A COMMAND PREFIX: `AUTH_ARGS=(…) cmd` is an ARRAY in a
# prefix assignment, which bash does not apply to a function call the way it does
# a scalar — the call died silently here before this was unwound.
# shellcheck disable=SC2034  # both are read by install_one in the file sourced at the top, which shellcheck does not follow
GITHUB_TOKEN=ghp_staleValue
# shellcheck disable=SC2034  # ditto
AUTH_ARGS=(-H "Authorization: Bearer ghp_staleValue")
PATH="$FAKEBIN:$PATH" ARCH=arm64 install_one ext 9f3c1ab >/dev/null 2>&1 || true
# COUNTS WITHOUT `|| printf 0`: grep -c and grep -vc ALWAYS print a count and
# exit 1 when it is ZERO, so the fallback appends a SECOND zero and the (( ))
# below dies with "syntax error in expression". Harmless while both counts are
# expected non-zero — and wrong precisely on the failure path, where the
# assertion is supposed to explain itself.
_auth_tries="$(grep -c 'Authorization:' "$STALE_LOG" 2>/dev/null)"; _auth_tries="${_auth_tries:-0}"
_anon_tries="$(grep -vc 'Authorization:' "$STALE_LOG" 2>/dev/null)"; _anon_tries="${_anon_tries:-0}"

if [[ -s "$TOOLS_BIN_DIR/ext-cli" ]]; then
  pass "a stale token does not drop a public tool — the fetch is retried anonymously"
else
  fail "a stale token does not drop a public tool — the fetch is retried anonymously: nothing was installed, so a credential the server rejects still costs the tool (build stays green, image ships without it)"
fi
if (( _auth_tries >= 1 && _anon_tries >= 1 )); then
  pass "  … and it TRIED the credential first, so the token is still headroom"
else
  fail "  … and it TRIED the credential first, so the token is still headroom — saw $_auth_tries authenticated and $_anon_tries anonymous request(s); dropping the credential entirely would pass the assertion above while throwing away the rate-limit budget the token exists for"
fi

# NOT VACUOUS: with NO token there must be exactly one request and no fallback,
# because a helper that always made two would double every anonymous build's
# GitHub traffic while still satisfying both assertions above.
: > "$STALE_LOG"
rm -f "$TOOLS_BIN_DIR/ext-cli"
unset GITHUB_TOKEN
# shellcheck disable=SC2034  # read by install_one in the file sourced at the top
AUTH_ARGS=()
PATH="$FAKEBIN:$PATH" ARCH=arm64 install_one ext 9f3c1ab >/dev/null 2>&1 || true
_n="$(grep -c . "$STALE_LOG" 2>/dev/null)"; _n="${_n:-0}"
if (( _n == 1 )); then
  pass "  … while a build with NO token makes exactly one request, not two"
else
  fail "  … while a build with NO token makes exactly one request, not two — saw $_n, so the fallback fires when there is no credential to fall back from"
fi

# ── …AND NOT FOR A PRIVATE TOOL, WHERE THE TOKEN IS A REQUIREMENT ────────────
# install-tools.sh states the rule at the top: the fallback exists ONLY where the
# token is headroom. For a PRIVATE repo it is not — an anonymous retry cannot
# succeed, so it spends a guaranteed-404 request and then prints "is GITHUB_TOKEN
# stale?" over a case whose real cause is usually a missing or un-SSO-authorized
# token. That is a misleading diagnostic on top of a wasted request.
#
# The release-asset path honoured the rule from the start. install_repo_file did
# not: its fallback was unconditional, so a private repo-file tool with a token
# the server rejects retried anonymously anyway.
#
# THIS REPO SHIPS NO PRIVATE repo-file TOOL, so the branch is latent here — which
# is exactly why it needs a test rather than an observation. The mgd port has one
# (`acli-pii`), and tools.d/ is designed so a descriptor is all it takes.
#
# install_one's own guard covers an ABSENT token by skipping before any fetch
# (asserted earlier in this file). This is the other half: a token that is
# PRESENT and rejected.
export TOOLS_D_DIR="$TMP/tools.d-private-stale"; mkdir -p "$TOOLS_D_DIR"
cat > "$TOOLS_D_DIR/ext.conf" <<'EOF'
repo=acme/vendored
binary=ext-cli
install=repo-file
private=yes
repo_path=utils/ext/ext-cli
EOF
scaffold_file "write ext.conf (private, stale token)" "$TOOLS_D_DIR/ext.conf"
: > "$STALE_LOG"
rm -f "$TOOLS_BIN_DIR/ext-cli"
# shellcheck disable=SC2034  # read by install_one in the file sourced at the top
GITHUB_TOKEN=ghp_staleValue
# shellcheck disable=SC2034  # ditto
AUTH_ARGS=(-H "Authorization: Bearer ghp_staleValue")
PATH="$FAKEBIN:$PATH" install_one ext latest >"$TMP/priv.out" 2>&1 || true
_p_auth="$(grep -c 'Authorization:' "$STALE_LOG" 2>/dev/null)"; _p_auth="${_p_auth:-0}"
_p_anon="$(grep -vc 'Authorization:' "$STALE_LOG" 2>/dev/null)"; _p_anon="${_p_anon:-0}"
if (( _p_auth >= 1 && _p_anon == 0 )); then
  pass "a PRIVATE repo-file tool does not retry anonymously — the token is a requirement there, not headroom"
else
  fail "a PRIVATE repo-file tool does not retry anonymously — saw $_p_auth authenticated and $_p_anon anonymous request(s); an anonymous fetch of a private repo is a guaranteed 404, so it wastes a request and blames a stale token for what is usually a missing or un-SSO-authorized one"
fi
if grep -q 'retrying anonymously' "$TMP/priv.out"; then
  fail "  … and it does not print the stale-token diagnostic for a private tool, which sends the reader at the wrong cause"
else
  pass "  … and it does not print the stale-token diagnostic for a private tool"
fi
# BLD-4: the same rule for a PRIVATE RELEASE tool. Its release lookup goes through
# api_get, whose anonymous pass fired for every caller: three authenticated
# attempts, then a guaranteed-404 anonymous one and the stale-token diagnostic.
cat > "$TOOLS_D_DIR/ext.conf" <<'EOF'
repo=acme/secret
binary=ext-cli
private=yes
EOF
scaffold_file "write ext.conf (private release, stale token)" "$TOOLS_D_DIR/ext.conf"
: > "$STALE_LOG"
PATH="$FAKEBIN:$PATH" install_one ext latest >"$TMP/privrel.out" 2>&1 || true
_r_auth="$(grep -c 'Authorization:' "$STALE_LOG" 2>/dev/null)"; _r_auth="${_r_auth:-0}"
_r_anon="$(grep -vc 'Authorization:' "$STALE_LOG" 2>/dev/null)"; _r_anon="${_r_anon:-0}"
if (( _r_auth >= 1 && _r_anon == 0 )) && ! grep -q 'retrying anonymously' "$TMP/privrel.out"; then
  pass "a PRIVATE release tool does not retry anonymously either"
else
  fail "a PRIVATE release tool retried anonymously — saw $_r_auth authenticated and $_r_anon anonymous request(s); $(tr '\n' ' ' < "$TMP/privrel.out")"
fi

# ── EVERY WAY install_one ENDS, AND THE RELEASE PATHS (feature-gaps review GAP-2) ─
# main returns the last install_one's status, which is the Dockerfile RUN's: a
# tool that cannot be installed warns and returns 0, or the whole build fails
# over one optional tool. Self-contained like the blocks above. The fake curl
# logs its last argument and answers by it: the URL at the release API and
# release-download calls, which end with it. The install=url and repo-file
# calls end with `-o <file>` instead, so each gets `exit 22`, a failed
# download. `sleep` is still the stub above, which waits for nothing, so
# api_get's retries cost no time.
export TOOLS_BIN_DIR="$TMP/bin-paths"; mkdir -p "$TOOLS_BIN_DIR"; BIN_DIR="$TOOLS_BIN_DIR"
export TOOLS_D_DIR="$TMP/tools.d-paths"; mkdir -p "$TOOLS_D_DIR"
scaffold_dir "mkdir the install_one paths' directories" "$TOOLS_BIN_DIR" "$TOOLS_D_DIR"
PATHS_LOG="$TMP/paths-curl.log"
for _t in priv-cli pub-cli; do
  mkdir -p "$TMP/arc-$_t"; printf '#!/bin/sh\necho %s\n' "$_t" > "$TMP/arc-$_t/$_t"
  ( cd "$TMP/arc-$_t" && tar czf "$TMP/$_t.tar.gz" "$_t" )
  scaffold_file "tar the $_t release fixture" "$TMP/$_t.tar.gz"
done
cat > "$FAKEBIN/curl" <<CURLPATHS
#!/usr/bin/env bash
printf '%s\n' "\${*: -1}" >> "$PATHS_LOG"
case "\${*: -1}" in
  https://api.github.com/repos/acme/priv/releases/latest)
    printf '%s' '{"tag_name":"v2.0.0","assets":[{"name":"priv-cli_2.0.0_linux_amd64.tar.gz","id":77}]}' ;;
  https://api.github.com/repos/acme/priv/releases/tags/v1.2.0)
    printf '%s' '{"tag_name":"v1.2.0","assets":[{"name":"priv-cli_1.2.0_linux_amd64.tar.gz","id":66}]}' ;;
  https://api.github.com/repos/acme/noasset/releases/latest)
    printf '%s' '{"tag_name":"v3.0.0","assets":[{"name":"other_3.0.0_linux_amd64.tar.gz","id":5}]}' ;;
  https://api.github.com/repos/acme/baddl/releases/latest)
    printf '%s' '{"tag_name":"v4.0.0","assets":[{"name":"priv-cli_4.0.0_linux_amd64.tar.gz","id":99}]}' ;;
  https://api.github.com/repos/acme/priv/releases/assets/77|https://api.github.com/repos/acme/priv/releases/assets/66)
    cat "$TMP/priv-cli.tar.gz" ;;
  https://api.github.com/repos/acme/pub/releases/latest) printf '%s' '{"tag_name":"v1.5.0"}' ;;
  https://github.com/acme/pub/releases/download/v1.5.0/pub-cli_1.5.0_linux_amd64.tar.gz) cat "$TMP/pub-cli.tar.gz" ;;
  *) exit 22 ;;
esac
CURLPATHS
chmod +x "$FAKEBIN/curl"
scaffold_exec "fake curl (answers the release API by URL)" "$FAKEBIN/curl"
printf 'repo=acme/priv\nbinary=priv-cli\nprivate=yes\n' > "$TOOLS_D_DIR/priv.conf"
printf 'repo=acme/noasset\nbinary=priv-cli\nprivate=yes\n' > "$TOOLS_D_DIR/noasset.conf"
printf 'repo=acme/baddl\nbinary=priv-cli\nprivate=yes\n' > "$TOOLS_D_DIR/baddl.conf"
printf 'repo=acme/gone\nbinary=gone-cli\nprivate=yes\n' > "$TOOLS_D_DIR/privgone.conf"
printf 'repo=acme/pub\nbinary=pub-cli\n' > "$TOOLS_D_DIR/pub.conf"
printf 'repo=acme/gone\nbinary=gone-cli\n' > "$TOOLS_D_DIR/gone.conf"
printf 'binary=norepo-cli\n' > "$TOOLS_D_DIR/norepo.conf"
printf 'repo=acme/vendored\nbinary=ext-cli\ninstall=repo-file\n' > "$TOOLS_D_DIR/rf.conf"
printf 'binary=vend-cli\ninstall=url\n' > "$TOOLS_D_DIR/nourl.conf"
printf 'binary=vend-cli\ninstall=url\nurl=https://vendor.example/latest/vend.tar.gz\n' > "$TOOLS_D_DIR/latesturl.conf"
scaffold_file "write the install_one paths' descriptors" "$TOOLS_D_DIR"/*.conf
# run_one NAME VERSION — one install_one, as the build runs it (OS linux, ARCH
# amd64), its curl the fake and its TMPDIR its own: sets out (stdout and stderr)
# and rc; the log and the install directory start empty.
mkdir -p "$TMP/paths-tmp"; scaffold_dir "mkdir the install_one paths' TMPDIR" "$TMP/paths-tmp"
run_one() {
  : > "$PATHS_LOG"; rm -f "$TOOLS_BIN_DIR"/*
  out="$(TMPDIR="$TMP/paths-tmp" PATH="$FAKEBIN:$PATH" OS=linux ARCH=amd64 install_one "$1" "$2" 2>&1)"; rc=$?
}
# skipped LABEL TEXT — the last run returned 0, said TEXT, and installed nothing.
skipped() {
  if [[ "$rc" == 0 && "$out" == *"$2"* && -z "$(ls -A "$TOOLS_BIN_DIR")" ]]; then pass "$1"
  else fail "$1 — want status 0, '$2' and nothing installed; got status $rc: $out"; fi
}

# A token for the private tools, as the build passes one.
# shellcheck disable=SC2034  # both are read by install_one in the file sourced at the top
GITHUB_TOKEN=ghp_fakeValue
# shellcheck disable=SC2034  # ditto
AUTH_ARGS=(-H "Authorization: Bearer ghp_fakeValue")
run_one nosuch latest;   skipped "a tool with no descriptor returns 0" "no descriptor for 'nosuch'"
run_one pub '';          skipped "a tool with an empty version returns 0" ""
[[ ! -s "$PATHS_LOG" ]] && pass "… having fetched nothing" || fail "… having fetched nothing: $(tr '\n' ' ' < "$PATHS_LOG")"
run_one norepo latest;   skipped "a release tool with no repo= returns 0" "has no repo="
run_one rf latest;       skipped "a repo-file tool returns 0 whatever install_repo_file did" "repo_path"
run_one nourl latest;    skipped "a url tool returns 0 whatever install_url did" "url= is empty"
run_one latesturl latest
skipped "a url tool whose download fails returns 0" "download failed"
[[ "$out" != *"cannot be pinned"* ]] && pass "… and \`latest\` of a url= with no \${VERSION} is no pin it could not honour" \
  || fail "… and \`latest\` of a url= with no \${VERSION} is no pin it could not honour: $out"
run_one privgone latest; skipped "a private release that cannot be resolved returns 0" "could not resolve privgone release"
run_one pub 9.9.9;       skipped "a public pinned release whose download fails returns 0" "download/extract failed for pub v9.9.9"
[[ "$out" == *"Check that version '9.9.9' exists at https://github.com/acme/pub/releases"* ]] \
  && pass "… and says where to check the version" || fail "… and says where to check the version: $out"
run_one gone latest;     skipped "a public latest that cannot be resolved returns 0" "could not resolve latest gone"
[[ "$out" == *"GITHUB_TOKEN is set; an anonymous retry also failed"* && "$out" != *"or set GITHUB_TOKEN"* ]] \
  && pass "… and, with a token set, says that it is and may be stale" || fail "… with a token set: $out"
# With no token, in this shell: a pass or fail in a subshell would not reach $fails.
unset GITHUB_TOKEN; AUTH_ARGS=()
run_one priv latest; skipped "a private tool with no token returns 0" "requires GITHUB_TOKEN"
run_one gone latest
[[ "$out" == *"Pin a version in sandbox.conf (e.g. gone=0.25.0) or set GITHUB_TOKEN"* && "$out" != *"GITHUB_TOKEN is set"* ]] \
  && pass "… while a public latest that cannot be resolved with no token says to pin a version or set one" \
  || fail "… with no token: $out"
# shellcheck disable=SC2034  # both are read by install_one in the file sourced at the top
GITHUB_TOKEN=ghp_fakeValue
# shellcheck disable=SC2034  # ditto
AUTH_ARGS=(-H "Authorization: Bearer ghp_fakeValue")
# What jq reads: the tag and the asset of a release that resolves.
if ! command -v jq >/dev/null 2>&1; then
  printf 'SKIP: GAP-2 install_one release paths that resolve: no jq here\n'
else
  run_one priv latest
  if [[ "$rc" == 0 && -x "$TOOLS_BIN_DIR/priv-cli" && "$out" != *WARNING* ]] \
     && grep -qx 'https://api.github.com/repos/acme/priv/releases/latest' "$PATHS_LOG" \
     && grep -qx 'https://api.github.com/repos/acme/priv/releases/assets/77' "$PATHS_LOG"; then
    pass "a private \`latest\` asks for the latest release and installs its asset, with no WARNING"
  else
    fail "a private \`latest\` asks for the latest release and installs its asset (rc=$rc): $out — asked $(tr '\n' ' ' < "$PATHS_LOG")"
  fi
  run_one priv 1.2.0
  if [[ "$rc" == 0 && -x "$TOOLS_BIN_DIR/priv-cli" && "$out" != *WARNING* ]] \
     && grep -qx 'https://api.github.com/repos/acme/priv/releases/tags/v1.2.0' "$PATHS_LOG" \
     && grep -qx 'https://api.github.com/repos/acme/priv/releases/assets/66' "$PATHS_LOG"; then
    pass "a private pinned version asks for that tag's release and installs its asset"
  else
    fail "a private pinned version asks for that tag's release (rc=$rc): $out — asked $(tr '\n' ' ' < "$PATHS_LOG")"
  fi
  run_one noasset latest; skipped "a private release without this platform's asset returns 0" "asset priv-cli_3.0.0_linux_amd64.tar.gz not found"
  run_one baddl latest;   skipped "a private release whose asset download fails returns 0" "download/extract failed for baddl v4.0.0"
  run_one pub latest
  if [[ "$rc" == 0 && -x "$TOOLS_BIN_DIR/pub-cli" && "$out" != *WARNING* ]]; then
    pass "a public \`latest\` that resolves installs that release, with no WARNING"
  else
    fail "a public \`latest\` that resolves installs that release (rc=$rc): $out"
  fi
fi

unset -f sleep

verdict
