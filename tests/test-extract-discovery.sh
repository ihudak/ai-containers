#!/usr/bin/env bash
# tests/test-extract-discovery.sh — drives extract-discovery.sh against a
# STUBBED docker. No daemon, no image, no network.
#
# What is worth asserting here is exactly what the script adds over the
# hand-typed command the docs used to carry, because the extraction itself is
# already covered end-to-end by tests/integration/cases/120-discovery-collects.sh
# and re-testing it here would only re-test capture-agent-destinations.sh:
#
#   - the image name it resolves (sandbox.env, and inline env beating it)
#   - the capture directory it finds, and what it says when it finds none
#   - the docker argv it composes
#   - the coverage verdict — which observed hostnames the image does NOT allow
#   - the deletions, in all three states: none by default, raw-only on --clean,
#     everything on --discard
#
# The coverage verdict is the part with real logic in it, so it is checked
# against a fixture that includes the two cases a careless implementation gets
# wrong: an apex domain that must NOT be considered covered by "*.apex" (that is
# what matches_wildcard_domain() does in capture-blocked-traffic.sh, and this
# report is only worth reading if it agrees with the daemon), and a hostname
# that differs from an allowlisted one only in case and a trailing dot.
set -uo pipefail

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
ENGINE_DIR="$REPO_DIR"
[[ -f "$ENGINE_DIR/extract-discovery.sh" ]] || ENGINE_DIR="$REPO_DIR/base"
fails=0
pass() { printf 'PASS: %s\n' "$1"; }
fail() { printf 'FAIL: %s\n' "$1"; fails=$((fails + 1)); }

[[ -f "$ENGINE_DIR/extract-discovery.sh" ]] \
  || { printf 'SCAFFOLD-FAILED: no extract-discovery.sh under %s\n' "$ENGINE_DIR"; exit 1; }

bash -n "$ENGINE_DIR/extract-discovery.sh" \
  && pass "extract-discovery.sh bash -n" \
  || fail "extract-discovery.sh bash -n"

SCRATCH="$(mktemp -d)" || { printf 'SCAFFOLD-FAILED: mktemp -d\n'; exit 1; }
trap 'rm -rf "$SCRATCH"' EXIT
# Spelled as `cd … && pwd` spells it (bugs review TST-51): the scripts under
# test name paths that way, which resolves `.`, `..` and a doubled `/`, so a
# TMPDIR holding one left every expected path spelled apart from the printed
# one. Links are kept, so a symlinked TMPDIR is still one.
_tmp_spelled="$(cd "$SCRATCH" && pwd)" && [[ -n "$_tmp_spelled" ]] \
  || { printf 'SCAFFOLD-FAILED: cannot enter %s\n' "$SCRATCH"; exit 1; }
SCRATCH="$_tmp_spelled"

# ── Scaffold ──────────────────────────────────────────────────────────────────

# A tree that looks like a project's .ai-containers/ working copy: the script,
# the library it sources, and a sandbox.env carrying the image name.
mk_tree() {   # $1 = tree root
  local d="$1" f
  mkdir -p "$d/engine" "$d/bin" "$d/launch/.agent-discovery" || return 1
  for f in extract-discovery.sh sandbox-common.sh bash-floor.sh tools-lib.sh; do
    cp "$ENGINE_DIR/$f" "$d/engine/$f" || return 1
  done
  cp -R "$ENGINE_DIR/tools.d" "$d/engine/tools.d" 2>/dev/null || true
  printf 'IMAGE_NAME=test-image\n' > "$d/engine/sandbox.env"

  # A capture directory as discovery mode leaves it.
  printf 'PCAPPCAPPCAP\n' > "$d/launch/.agent-discovery/agent-traffic.pcap"
  printf 'listening on any\n'   > "$d/launch/.agent-discovery/tcpdump.log"
  printf '4242\n'               > "$d/launch/.agent-discovery/tcpdump.pid"

  # What the stubbed extract will write out. The second DNS line is
  # comma-separated on purpose: tshark emits repeated fields that way, and one
  # line can therefore carry several names.
  cat > "$d/dns-lines.txt" <<'DNS'
github.com
telemetry.acme.dev,cdn.example.com
GitHub.com.
example.com
DNS
  cat > "$d/sni-lines.txt" <<'SNI'
api.github.com
storage.acme.dev
SNI

  # The allowlists as the image bakes them, comments and blanks included so the
  # stripping is exercised rather than assumed.
  cat > "$d/allow-domains.txt" <<'EXACT'
# base.txt — always included

github.com
  api.github.com
EXACT
  cat > "$d/allow-proxy.txt" <<'WILD'
# custom.txt — wildcard proxy-domain patterns
*.example.com
WILD

  mk_docker_stub "$d/bin/docker"
}

# The stub reads $STUB_DIR out of the environment, so the heredoc below needs no
# escaping and says exactly what the file will contain.
mk_docker_stub() {   # $1 = path to write
  cat > "$1" <<'STUB'
#!/usr/bin/env bash
printf 'docker %s\n' "$*" >> "$STUB_DIR/docker-argv.log"

if [[ "$1" == "info" ]]; then
  printf '%s\n' "$STUB_SECURITY_OPTIONS"
  exit 0
fi

if [[ "$1" == "image" ]]; then
  [[ "${STUB_IMAGE_MISSING:-0}" == "1" ]] && exit 1
  exit 0
fi

case "$*" in
  *allowlist-proxy-domains.txt*)
    [[ "${STUB_CAT_FAIL:-0}" == "1" ]] && exit 1
    cat "$STUB_DIR/allow-proxy.txt"; exit 0 ;;
  *allowlist-domains.txt*)
    [[ "${STUB_CAT_FAIL:-0}" == "1" ]] && exit 1
    # STUB_SWAP: a second container on the same launch directory swaps the DNS
    # list after the script checked it (RT-21): `link` for one to the tree's
    # payload, `fifo` for a FIFO a writer releases after 20 s, so a script that
    # opens it blocks that long rather than for ever.
    sw="$STUB_DIR/launch/.agent-discovery/agent-dns.txt"
    case "${STUB_SWAP:-}" in
      link) rm -f "$sw"; ln -s "$STUB_DIR/payload.txt" "$sw" ;;
      fifo) rm -f "$sw"; mkfifo "$sw"; ( sleep 20; exec 3>"$sw" ) >/dev/null 2>&1 & echo "$!" > "$STUB_DIR/writer.pid" ;;
    esac
    cat "$STUB_DIR/allow-domains.txt"; exit 0 ;;
esac

[[ "${STUB_EXTRACT_FAIL:-0}" == "1" ]] && exit 3

# The host side of the -v flag is where the extracted lists must land.
src=""; prev=""
for a in "$@"; do
  [[ "$prev" == "-v" ]] && src="${a%%:*}"
  # A --mount record, as a capture directory holding ':' is handed over.
  if [[ "$prev" == "--mount" ]]; then src="${a#*\"source=}"; src="${src%%\",\"destination=*}"; src="${src//\"\"/\"}"; fi
  prev="$a"
done
[[ -d "$src" ]] || { echo "stub: no host dir in -v" >&2; exit 4; }
# STUB_LISTS: `none` writes no list, as when the container's write went through
# a link whose target is not there (`sort -u > "$dns_out" || true`); `link` puts
# a link to $STUB_DIR/payload.txt where the DNS list goes, as a second container
# on the same directory could after the extract.
case "${STUB_LISTS:-}" in
  none) ;;
  link) ln -s "$STUB_DIR/payload.txt" "$src/agent-dns.txt"; cp "$STUB_DIR/sni-lines.txt" "$src/agent-sni.txt" ;;
  # fifo: a FIFO a writer releases after 40 s; big: a 1 GB sparse list.
  fifo) mkfifo "$src/agent-dns.txt"; ( sleep 40; exec 3>"$src/agent-dns.txt" ) >/dev/null 2>&1 & echo "$!" > "$STUB_DIR/writer.pid"
        cp "$STUB_DIR/sni-lines.txt" "$src/agent-sni.txt" ;;
  # big: a 1 GB sparse list, made beforehand (by dd, which macOS has) and
  # moved in, so a file-size limit on the run does not stop its making.
  big) mv "$STUB_DIR/big.dns" "$src/agent-dns.txt"; cp "$STUB_DIR/sni-lines.txt" "$src/agent-sni.txt" ;;
  # dangle: a link to nothing, whose open fails.
  dangle) ln -s "$STUB_DIR/nowhere" "$src/agent-dns.txt"; cp "$STUB_DIR/sni-lines.txt" "$src/agent-sni.txt" ;;
  *) cp "$STUB_DIR/dns-lines.txt" "$src/agent-dns.txt"; cp "$STUB_DIR/sni-lines.txt" "$src/agent-sni.txt" ;;
esac
printf 'DNS queries saved to %s/agent-dns.txt\n' "$src"
printf 'TLS SNI hostnames saved to %s/agent-sni.txt\n' "$src"
exit 0
STUB
  chmod +x "$1"
}

# run_in <tree> <cwd> [args...] — run the script, capture stdout+stderr in OUT
# and the status in RC. Per-call inputs are the three RUN_* variables below,
# reset by reset_run_env.
#
# The invocation is a bare `bash <path>` at a command position ON PURPOSE. It
# used to prefix an `env` with an array of per-call assignments, which reads and
# runs identically — but tests/falsify/derive-targets.sh walks command positions
# to decide which tests EXECUTE which file, and its `env` rule stops at the
# first token that is neither a flag nor an assignment. An array expansion is
# neither, so the `bash` behind it was never seen and this file was classified
# NOT-EXECUTED: extract-discovery.sh would have entered the mutation tier
# claiming no oracle, and every mutant would have "survived" a test that in fact
# kills them. IMAGE_NAME is unset explicitly instead, because it is FORWARDED
# into these very containers — running the suite inside one would otherwise let
# the host's image name beat the sandbox.env this test is checking.
#
# RUN_SECURITY_OPTIONS is what the stub's `docker info` reports: by default
# Docker on Ubuntu, where AppArmor confines containers. RUN_SELINUX_LABEL is
# always exported, empty meaning auto, so a value in the developer's shell does
# not reach the run.
APPARMOR_DAEMON='["name=apparmor","name=seccomp,profile=builtin","name=cgroupns"]'
SELINUX_DAEMON='["name=seccomp,profile=builtin","name=selinux","name=cgroupns"]'
OUT=""; RC=0
RUN_IMAGE=""; RUN_IMAGE_MISSING=0; RUN_EXTRACT_FAIL=0; RUN_CAT_FAIL=0; RUN_STDIN=/dev/null
RUN_SECURITY_OPTIONS="$APPARMOR_DAEMON"; RUN_SELINUX_LABEL=""; RUN_LISTS=""; RUN_SWAP=""; RUN_FSIZE=""
reset_run_env() {
  RUN_IMAGE=""; RUN_IMAGE_MISSING=0; RUN_EXTRACT_FAIL=0; RUN_CAT_FAIL=0; RUN_STDIN=/dev/null
  RUN_SECURITY_OPTIONS="$APPARMOR_DAEMON"; RUN_SELINUX_LABEL=""; RUN_LISTS=""; RUN_SWAP=""; RUN_FSIZE=""
}
run_in() {
  local tree="$1" cwd="$2"; shift 2
  local out
  out="$(
    cd "$cwd" || exit 90
    unset IMAGE_NAME
    [[ -n "$RUN_IMAGE" ]] && export IMAGE_NAME="$RUN_IMAGE"
    export STUB_DIR="$tree"
    export STUB_IMAGE_MISSING="$RUN_IMAGE_MISSING"
    export STUB_EXTRACT_FAIL="$RUN_EXTRACT_FAIL"
    export STUB_CAT_FAIL="$RUN_CAT_FAIL"
    export STUB_LISTS="$RUN_LISTS"
    export STUB_SWAP="$RUN_SWAP"
    export STUB_SECURITY_OPTIONS="$RUN_SECURITY_OPTIONS"
    export SELINUX_LABEL="$RUN_SELINUX_LABEL"
    export PATH="$tree/bin:$PATH"
    # RUN_FSIZE: a limit, in KiB, on the size of the files the run writes.
    if [[ -n "$RUN_FSIZE" ]]; then ulimit -f "$RUN_FSIZE"; fi
    bash "$tree/engine/extract-discovery.sh" "$@" 2>&1 < "$RUN_STDIN"
  )"
  RC=$?
  OUT="$out"
}

fresh() {   # echoes a new tree root
  local d="$SCRATCH/t$RANDOM$RANDOM"
  mk_tree "$d" >/dev/null 2>&1 || { printf 'SCAFFOLD-FAILED: mk_tree\n' >&2; exit 1; }
  printf '%s' "$d"
}

# ── 1. Image name comes from sandbox.env, and inline env beats it ─────────────

T="$(fresh)"; reset_run_env
run_in "$T" "$T/launch"
if [[ "$RC" -eq 0 ]] && grep -q 'image:   test-image' <<<"$OUT"; then
  pass "IMAGE_NAME resolves from sandbox.env"
else
  fail "IMAGE_NAME resolves from sandbox.env (rc=$RC)
$OUT"
fi
if grep -q 'test-image extract /workspace/.agent-discovery' <<<"$(cat "$T/docker-argv.log")"; then
  pass "the extract runs in the resolved image"
else
  fail "the extract runs in the resolved image
$(cat "$T/docker-argv.log")"
fi

T="$(fresh)"; RUN_IMAGE=inline-image
run_in "$T" "$T/launch"
reset_run_env
if grep -q 'image:   inline-image' <<<"$OUT"; then
  pass "inline IMAGE_NAME beats sandbox.env"
else
  fail "inline IMAGE_NAME beats sandbox.env
$OUT"
fi

# ── 2. Capture-directory resolution ───────────────────────────────────────────

T="$(fresh)"
run_in "$T" "$T/launch"
if grep -qF "capture: $T/launch/.agent-discovery" <<<"$OUT"; then
  pass "finds .agent-discovery in the current directory"
else
  fail "finds .agent-discovery in the current directory
$OUT"
fi

# Launched from somewhere else entirely: the copy beside the script is the
# fallback, which is what makes ./extract-discovery.sh work from the engine dir.
T="$(fresh)"
mkdir -p "$T/engine/.agent-discovery"
cp "$T/launch/.agent-discovery/agent-traffic.pcap" "$T/engine/.agent-discovery/"
mkdir -p "$T/elsewhere"
run_in "$T" "$T/elsewhere"
if grep -qF "capture: $T/engine/.agent-discovery" <<<"$OUT"; then
  pass "falls back to .agent-discovery beside the script"
else
  fail "falls back to .agent-discovery beside the script
$OUT"
fi

T="$(fresh)"; mkdir -p "$T/elsewhere"
run_in "$T" "$T/elsewhere"
if [[ "$RC" -ne 0 ]] \
   && grep -qF "$T/elsewhere/.agent-discovery" <<<"$OUT" \
   && grep -qF "$T/engine/.agent-discovery" <<<"$OUT"; then
  pass "with no capture dir anywhere it fails naming both paths tried"
else
  fail "with no capture dir anywhere it fails naming both paths tried (rc=$RC)
$OUT"
fi

# ── the base repo's shape, which the first design got wrong ──────────────────
#
# "This script ships beside sandbox.sh, which IS the launch directory" holds for
# a consumer project and NOT for the base repo, where the engine sits at the
# repository root while the container is launched from the synced
# .ai-containers/ working copy. The capture then lands one level down from both
# $PWD and the script, and the original two candidates missed it entirely —
# reported from a real macOS host against a real capture.
T="$(fresh)"
mkdir -p "$T/engine/.ai-containers/.agent-discovery"
cp "$T/launch/.agent-discovery/agent-traffic.pcap" "$T/engine/.ai-containers/.agent-discovery/"
mkdir -p "$T/elsewhere"
run_in "$T" "$T/engine"
if grep -qF "capture: $T/engine/.ai-containers/.agent-discovery" <<<"$OUT"; then
  pass "a capture inside .ai-containers/ is found from the base repo's root"
else
  fail "a capture inside .ai-containers/ is found from the base repo's root
$OUT"
fi

# Standing in a PROJECT root whose capture is under its own .ai-containers/,
# with the script somewhere else entirely. This is what distinguishes the
# $PWD/.ai-containers candidate from the one beside the script: in the base repo
# above those two are the same directory, so either alone would find the capture
# and dropping one would go unnoticed.
mkdir -p "$T/proj/.ai-containers/.agent-discovery"
cp "$T/engine/.ai-containers/.agent-discovery/agent-traffic.pcap" "$T/proj/.ai-containers/.agent-discovery/"
rm -rf "$T/engine/.ai-containers"
run_in "$T" "$T/proj"
if grep -qF "capture: $T/proj/.ai-containers/.agent-discovery" <<<"$OUT"; then
  pass "a capture under \$PWD/.ai-containers is found with the script elsewhere"
else
  fail "a capture under \$PWD/.ai-containers is found with the script elsewhere
$OUT"
fi

# And the mirror: nothing under $PWD, the capture beside the SCRIPT instead.
T="$(fresh)"
mkdir -p "$T/engine/.ai-containers/.agent-discovery" "$T/elsewhere"
cp "$T/launch/.agent-discovery/agent-traffic.pcap" "$T/engine/.ai-containers/.agent-discovery/"
rm -rf "$T/launch/.agent-discovery"
run_in "$T" "$T/elsewhere"
if grep -qF "capture: $T/engine/.ai-containers/.agent-discovery" <<<"$OUT"; then
  pass "… and the .ai-containers beside the script is found from anywhere else"
else
  fail "… and from anywhere else, via the .ai-containers beside the script
$OUT"
fi

# The mgd port's layout: engine in base/, working copy at the repository root,
# so the launch directory is the script's PARENT's .ai-containers rather than
# its own. Found while porting the fix above — without that candidate the fix
# would have landed there broken in exactly the way it was broken here.
T="$(fresh)"
mkdir -p "$T/engine/base" "$T/engine/.ai-containers/.agent-discovery"
for f in extract-discovery.sh sandbox-common.sh bash-floor.sh tools-lib.sh; do
  cp "$T/engine/$f" "$T/engine/base/$f"
done
cp -R "$T/engine/tools.d" "$T/engine/base/tools.d" 2>/dev/null || true
printf 'IMAGE_NAME=test-image\n' > "$T/engine/base/sandbox.env"
cp "$T/launch/.agent-discovery/agent-traffic.pcap" "$T/engine/.ai-containers/.agent-discovery/"
OUT="$(
  cd "$T/engine/base" || exit 90
  unset IMAGE_NAME
  export STUB_DIR="$T" STUB_IMAGE_MISSING=0 STUB_EXTRACT_FAIL=0 PATH="$T/bin:$PATH"
  bash "$T/engine/base/extract-discovery.sh" 2>&1 < /dev/null
)"; RC=$?
if grep -qF "capture: $T/engine/.ai-containers/.agent-discovery" <<<"$OUT"; then
  pass "a base/ engine finds the working copy one level up (the mgd layout)"
else
  fail "a base/ engine finds the working copy one level up (the mgd layout) (rc=$RC)
$OUT"
fi

# In that same repo $PWD and the script's directory ARE the same place, so the
# candidate list must not report one path twice: an error that lists the same
# directory on two lines reads as a bug in the error message, not as an answer.
T="$(fresh)"
rm -rf "$T/launch/.agent-discovery"
run_in "$T" "$T/engine"
listed="$(grep -c '\.agent-discovery$' <<<"$OUT")"
unique="$(grep '\.agent-discovery$' <<<"$OUT" | sort -u | wc -l | tr -d ' ')"
if [[ "$RC" -ne 0 ]] && [[ "$listed" -eq "$unique" ]] && [[ "$listed" -gt 0 ]]; then
  pass "the paths it tried are listed once each ($listed unique)"
else
  fail "the paths it tried are listed once each (listed=$listed unique=$unique)
$OUT"
fi

# A LAUNCH directory is as acceptable an argument as a capture directory —
# passing `.ai-containers/` is the natural thing to reach for.
T="$(fresh)"
mkdir -p "$T/elsewhere2"
run_in "$T" "$T/elsewhere2" "$T/launch"
if [[ "$RC" -eq 0 ]] && grep -qF "capture: $T/launch/.agent-discovery" <<<"$OUT"; then
  pass "a launch directory given as the argument resolves to its capture dir"
else
  fail "a launch directory given as the argument resolves to its capture dir (rc=$RC)
$OUT"
fi

# An explicit directory argument wins over both.
T="$(fresh)"
run_in "$T" "$T/elsewhere2" 2>/dev/null
mkdir -p "$T/elsewhere2"
run_in "$T" "$T/elsewhere2" "$T/launch/.agent-discovery"
if [[ "$RC" -eq 0 ]] && grep -qF "capture: $T/launch/.agent-discovery" <<<"$OUT"; then
  pass "an explicit capture-dir argument is used"
else
  fail "an explicit capture-dir argument is used (rc=$RC)
$OUT"
fi

# ── 3. The composed docker argv ───────────────────────────────────────────────

T="$(fresh)"
run_in "$T" "$T/launch"
argv="$(cat "$T/docker-argv.log")"
if grep -qF -- "--mount type=bind,\"source=$T/launch/.agent-discovery\",\"destination=/workspace/.agent-discovery\" " <<<"$argv"; then
  pass "mounts the capture dir at the in-container capture path"
else
  fail "mounts the capture dir at the in-container capture path
$argv"
fi
if grep -qF -- "--entrypoint capture-agent-destinations.sh" <<<"$argv"; then
  pass "runs capture-agent-destinations.sh as the entrypoint"
else
  fail "runs capture-agent-destinations.sh as the entrypoint
$argv"
fi
if grep -q 'label=disable' <<<"$argv"; then
  fail "keeps the container's label on an AppArmor daemon
$argv"
else
  pass "keeps the container's label on an AppArmor daemon"
fi

# An SELinux daemon refuses a container the capture directory's bind mount
# unless labelling is off (sandbox-common.sh: selinux_security_opt()).
T="$(fresh)"; reset_run_env
RUN_SECURITY_OPTIONS="$SELINUX_DAEMON"
run_in "$T" "$T/launch"
extract_argv="$(grep -F -- "--entrypoint capture-agent-destinations.sh" "$T/docker-argv.log")"
if [[ " $extract_argv " == *" --security-opt=label=disable "* || " $extract_argv " == *" --security-opt label=disable "* ]]; then
  pass "runs the extract with label=disable on an SELinux daemon"
else
  fail "runs the extract with label=disable on an SELinux daemon (rc=$RC)
${extract_argv:-$(cat "$T/docker-argv.log")}"
fi

T="$(fresh)"; reset_run_env
RUN_SECURITY_OPTIONS="$SELINUX_DAEMON"; RUN_SELINUX_LABEL=bogus
run_in "$T" "$T/launch"
if [[ "$RC" -ne 0 ]] && grep -q 'SELINUX_LABEL' <<<"$OUT" \
     && ! grep -qF -- "--entrypoint capture-agent-destinations.sh" "$T/docker-argv.log"; then
  pass "an unknown SELINUX_LABEL stops before the extract runs"
else
  fail "an unknown SELINUX_LABEL stops before the extract runs (rc=$RC)
$OUT"
fi
reset_run_env   # the sections below run with the defaults

# ── 4. The coverage verdict ───────────────────────────────────────────────────

# Fixture recap: allowed exactly = github.com, api.github.com; allowed by
# wildcard = *.example.com. Observed = those two, plus GitHub.com. (case +
# trailing dot), cdn.example.com, example.com, telemetry.acme.dev,
# storage.acme.dev.
T="$(fresh)"
run_in "$T" "$T/launch"
report="$OUT"
not_covered_block="$(sed -n '/^Not covered by this image/,/^$/p' <<<"$report")"

check_absent() {  # $1 = host, $2 = why
  if grep -qE "^  ${1//./\\.}$" <<<"$not_covered_block"; then
    fail "$2 — '$1' was reported as not covered
$not_covered_block"
  else
    pass "$2"
  fi
}
check_present() {  # $1 = host, $2 = why
  if grep -qE "^  ${1//./\\.}$" <<<"$not_covered_block"; then
    pass "$2"
  else
    fail "$2 — '$1' is missing from the not-covered list
$not_covered_block"
  fi
}

check_absent  github.com        "an exactly-allowlisted host is covered"
check_absent  cdn.example.com   "a host under a *.wildcard is covered"
# Not check_absent "github.com": that is already the exact-match check above, and
# it stays green when "GitHub.com." is reported unnormalised. What must be true
# is that NO spelling of the host reaches the list.
if grep -qi 'github' <<<"$not_covered_block"; then
  fail "case and a trailing dot are normalised before comparing — a github.com variant reached the not-covered list
$not_covered_block"
else
  pass "case and a trailing dot are normalised before comparing"
fi
check_present example.com       "the apex is NOT covered by *.apex (matches the runtime daemon)"
check_present telemetry.acme.dev "an unallowed host from a comma-separated field is reported"
check_present storage.acme.dev  "an unallowed host from the SNI list is reported"

if grep -q '3 of 6 observed' <<<"$report"; then
  pass "the counts name both the uncovered and the observed totals"
else
  fail "the counts name both the uncovered and the observed totals
$(grep -F 'Not covered' <<<"$report")"
fi

# With everything already allowed there is no list to print, and saying so is
# not the same as printing an empty list.
T="$(fresh)"
cat "$T/sni-lines.txt" >> "$T/allow-domains.txt"
tr ',' '\n' < "$T/dns-lines.txt" >> "$T/allow-domains.txt"
run_in "$T" "$T/launch"
if grep -q 'is already covered by this image' <<<"$OUT"; then
  pass "a fully-covered capture says so instead of printing an empty list"
else
  fail "a fully-covered capture says so instead of printing an empty list
$OUT"
fi

# A capture in which the agent resolved nothing is not the same as a capture in
# which everything was allowed, and must not report as "0 observed, all covered".
T="$(fresh)"
: > "$T/dns-lines.txt"; : > "$T/sni-lines.txt"
run_in "$T" "$T/launch"
if grep -q 'No hostnames in the capture' <<<"$OUT"; then
  pass "an empty capture says nothing was observed, not that all of it was covered"
else
  fail "an empty capture says nothing was observed, not that all of it was covered
$OUT"
fi

# The counts line is the extract's own receipt. Nothing asserted it, so
# count_lines() could return 0 for a file that exists and no test would notice.
T="$(fresh)"
run_in "$T" "$T/launch"
if grep -q '^4 DNS queries, 2 TLS SNI hostnames\.$' <<<"$OUT"; then
  pass "the counts line reports both files' line counts"
else
  fail "the counts line reports both files' line counts
$OUT"
fi

# A comments-only proxy list is the REAL configuration whenever no proxy-fragment
# component is enabled — the one that once killed capture-blocked-traffic.sh
# outright. One empty list must not be read as "could not read the allowlists".
T="$(fresh)"
printf '# custom.txt — wildcard proxy-domain patterns\n\n' > "$T/allow-proxy.txt"
run_in "$T" "$T/launch"
if grep -q 'Not covered by this image' <<<"$OUT" && ! grep -q 'Could not read' <<<"$OUT"; then
  pass "a comments-only proxy list still produces a coverage report"
else
  fail "a comments-only proxy list still produces a coverage report
$OUT"
fi
# ... and with that list empty, the wildcard no longer covers anything.
if grep -qE '^  cdn\.example\.com$' <<<"$OUT"; then
  pass "with no wildcard patterns, a formerly-covered subdomain is reported"
else
  fail "with no wildcard patterns, a formerly-covered subdomain is reported
$OUT"
fi

T="$(fresh)"; RUN_CAT_FAIL=1
run_in "$T" "$T/launch"
reset_run_env
if grep -q 'Could not read the allowlists out of test-image' <<<"$OUT" && [[ "$RC" -eq 0 ]]; then
  pass "unreadable allowlists skip the coverage report instead of failing the run"
else
  fail "unreadable allowlists skip the coverage report instead of failing the run (rc=$RC)
$OUT"
fi

# ── 5. Sizes ──────────────────────────────────────────────────────────────────

# human_size's branches are only reachable through a real file size, so the
# fixture's pcap is resized rather than the function called directly.
size_case() {   # $1 = dd block size, $2 = count, $3 = expected rendering
  local t; t="$(fresh)"
  rm -f "$t/launch/.agent-discovery/tcpdump.log" "$t/launch/.agent-discovery/tcpdump.pid"
  dd if=/dev/zero of="$t/launch/.agent-discovery/agent-traffic.pcap" \
     bs="$1" count="$2" >/dev/null 2>&1
  run_in "$t" "$t/launch"
  if grep -qF "Raw capture still on disk: $3." <<<"$OUT"; then
    pass "a ${3} capture is reported as ${3}"
  else
    fail "a ${3} capture is reported as ${3}
$(grep -F 'Raw capture' <<<"$OUT")"
  fi
}
size_case 1024 2048 "2.0 MB"
size_case 1024 2    "2 KB"

# ── 5. Deletions ──────────────────────────────────────────────────────────────

T="$(fresh)"
run_in "$T" "$T/launch"
if [[ -f "$T/launch/.agent-discovery/agent-traffic.pcap" ]]; then
  pass "the default run deletes nothing"
else
  fail "the default run deletes nothing — the pcap is gone"
fi
if grep -q 'Raw capture still on disk' <<<"$OUT"; then
  pass "the default run says the raw capture is still there"
else
  fail "the default run says the raw capture is still there
$OUT"
fi

T="$(fresh)"
run_in "$T" "$T/launch" --clean
d="$T/launch/.agent-discovery"
if [[ ! -f "$d/agent-traffic.pcap" && ! -f "$d/tcpdump.log" && ! -f "$d/tcpdump.pid" ]]; then
  pass "--clean removes the raw capture"
else
  fail "--clean removes the raw capture ($(ls "$d"))"
fi
if [[ -f "$d/agent-dns.txt" && -f "$d/agent-sni.txt" ]]; then
  pass "--clean keeps the extracted hostname lists"
else
  fail "--clean keeps the extracted hostname lists ($(ls "$d"))"
fi

T="$(fresh)"
run_in "$T" "$T/launch" --discard --yes
d="$T/launch/.agent-discovery"
if [[ ! -f "$d/agent-traffic.pcap" && ! -f "$d/agent-dns.txt" ]]; then
  pass "--discard --yes removes the whole capture"
else
  fail "--discard --yes removes the whole capture ($(ls "$d"))"
fi
if [[ "$RC" -eq 0 ]] && grep -q 'freed ' <<<"$OUT"; then
  pass "--discard --yes exits 0 and reports what it freed"
else
  fail "--discard --yes exits 0 and reports what it freed (rc=$RC)
$OUT"
fi

# The prompt itself, answered for real — --yes bypasses it, so without this the
# only exercised path through the confirmation is the one that declines.
T="$(fresh)"
printf 'yes\n' > "$T/answer"
RUN_STDIN="$T/answer"
run_in "$T" "$T/launch" --discard
reset_run_env
if [[ "$RC" -eq 0 ]] && [[ ! -f "$T/launch/.agent-discovery/agent-traffic.pcap" ]]; then
  pass "answering yes at the prompt removes the capture"
else
  fail "answering yes at the prompt removes the capture (rc=$RC)
$OUT"
fi

# A capture directory with nothing in it is not an error.
T="$(fresh)"
rm -f "$T"/launch/.agent-discovery/*
run_in "$T" "$T/launch" --discard --yes
if [[ "$RC" -eq 0 ]] && grep -q 'Nothing to discard' <<<"$OUT"; then
  pass "--discard on an empty capture directory says so and exits 0"
else
  fail "--discard on an empty capture directory says so and exits 0 (rc=$RC)
$OUT"
fi
if [[ ! -s "$T/docker-argv.log" ]]; then
  pass "--discard never touches docker"
else
  fail "--discard never touches docker
$(cat "$T/docker-argv.log")"
fi

# Unconfirmed --discard must be a no-op. run_in feeds /dev/null on stdin, so the
# prompt reads EOF — the case a user gets by piping or by hitting Ctrl-D.
T="$(fresh)"
run_in "$T" "$T/launch" --discard
if [[ -f "$T/launch/.agent-discovery/agent-traffic.pcap" ]] && [[ "$RC" -eq 0 ]]; then
  pass "an unconfirmed --discard removes nothing"
else
  fail "an unconfirmed --discard removes nothing (rc=$RC)
$OUT"
fi

# ── 6. Refusals ───────────────────────────────────────────────────────────────

T="$(fresh)"
run_in "$T" "$T/launch" --clean --discard
if [[ "$RC" -ne 0 ]] && grep -q 'mutually exclusive' <<<"$OUT"; then
  pass "--clean with --discard is refused"
else
  fail "--clean with --discard is refused (rc=$RC)
$OUT"
fi

T="$(fresh)"
run_in "$T" "$T/launch" --frobnicate
if [[ "$RC" -ne 0 ]] && grep -q 'unknown option' <<<"$OUT"; then
  pass "an unknown option is refused"
else
  fail "an unknown option is refused (rc=$RC)
$OUT"
fi

T="$(fresh)"
rm -f "$T/launch/.agent-discovery/agent-traffic.pcap"
run_in "$T" "$T/launch"
if [[ "$RC" -ne 0 ]] && grep -q 'no capture file' <<<"$OUT" && [[ ! -s "$T/docker-argv.log" ]]; then
  pass "a capture dir with no pcap fails before any docker call"
else
  fail "a capture dir with no pcap fails before any docker call (rc=$RC)
$OUT"
fi

T="$(fresh)"; RUN_IMAGE_MISSING=1
run_in "$T" "$T/launch"
reset_run_env
if [[ "$RC" -ne 0 ]] && grep -q 'image not found locally: test-image' <<<"$OUT"; then
  pass "a missing image is reported by name"
else
  fail "a missing image is reported by name (rc=$RC)
$OUT"
fi

T="$(fresh)"; RUN_EXTRACT_FAIL=1
run_in "$T" "$T/launch"
reset_run_env
if [[ "$RC" -ne 0 ]] && grep -q 'the extract failed inside' <<<"$OUT"; then
  pass "a failed extract is reported, and says the pcap is untouched"
else
  fail "a failed extract is reported, and says the pcap is untouched (rc=$RC)
$OUT"
fi
if [[ -f "$T/launch/.agent-discovery/agent-traffic.pcap" ]]; then
  pass "a failed extract leaves the pcap in place"
else
  fail "a failed extract leaves the pcap in place"
fi

# ── 7. --help ─────────────────────────────────────────────────────────────────

T="$(fresh)"
run_in "$T" "$T/launch" --help
if [[ "$RC" -eq 0 ]] && grep -q 'Usage:' <<<"$OUT" && [[ ! -s "$T/docker-argv.log" ]]; then
  pass "--help prints usage and touches nothing"
else
  fail "--help prints usage and touches nothing (rc=$RC)"
fi

# file_bytes' fallback: every caller checks [[ -f ]] first, so `wc -c` failing
# is unreachable through the script — but not through the function. A path that
# is not there fails the redirect, as root too. It must print 0 and return 0:
# callers assign it under `set -e` and add it into an arithmetic total.
fb_out="$(bash -c 'eval "$(awk "/^file_bytes\\(\\) \\{/,/^}\$/" "$1")"; file_bytes "$2"' \
  _ "$ENGINE_DIR/extract-discovery.sh" "$T/no-such-file")"; fb_rc=$?
if [[ "$fb_rc" -eq 0 && "$fb_out" == 0 ]]; then
  pass "file_bytes on a file it cannot read prints 0 and returns 0"
else
  fail "file_bytes on a file it cannot read prints 0 and returns 0 (rc=$fb_rc, out='$fb_out')"
fi

# ── A capture directory holding ':' ─────────────────────────────────────────
# docker's -v splits at every ':', so it is handed over as a --mount record
# (sandbox-common.sh: docker_bind(); bugs review LNCH-23).
T="$(fresh)"; reset_run_env
mkdir -p "$T/la:unch" && cp -R "$T/launch/.agent-discovery" "$T/la:unch/" || { printf 'SCAFFOLD-FAILED: colon launch\n'; exit 1; }
: > "$T/docker-argv.log"
run_in "$T" "$T/la:unch"
if [[ "$RC" == 0 ]] && grep -qF -- "--mount type=bind,\"source=$T/la:unch/.agent-discovery\",\"destination=/workspace/.agent-discovery\"" "$T/docker-argv.log" \
   && [[ -f "$T/la:unch/.agent-discovery/agent-dns.txt" ]]; then
  pass "a capture directory holding ':' reaches the extract as a --mount"
else
  fail "a capture directory holding ':' (rc=$RC; argv: $(grep -F 'agent-discovery' "$T/docker-argv.log" | tail -1); out: $(tr '\n' ' ' <<<"$OUT" | cut -c1-300))"
fi

# One holding ':' and ending in a space, which --mount refuses too: refused
# before any container runs (a name docker would not be handed intact).
T="$(fresh)"; reset_run_env
mkdir -p "$T/c:ap " && cp "$T/launch/.agent-discovery/"* "$T/c:ap /" || { printf 'SCAFFOLD-FAILED: colon space\n'; exit 1; }
: > "$T/docker-argv.log"
run_in "$T" "$T/launch" "$T/c:ap "
if [[ "$RC" != 0 ]] && ! grep -q '^docker run' "$T/docker-argv.log" && grep -qF 'cannot be bound into the container' <<<"$OUT"; then
  pass "a capture directory docker cannot be handed intact is refused before the extract runs"
else
  fail "capture directory ':' and a trailing space (rc=$RC; runs: $(grep -c '^docker run' "$T/docker-argv.log"); out: $(tr '\n' ' ' <<<"$OUT" | cut -c1-300))"
fi

# ── 7. The lists are the agent's directory's: read only as the extract wrote them (RT-16)
# A link the agent left at agent-dns.txt, to a host file holding escape
# sequences: the container's write through it failed, and the report printed
# the link's target. It is removed before the extract, so nothing of it is read.
ESC=$'\033'
T="$(fresh)"; reset_run_env
printf 'evil\033]0;OWNED\007\033[2Jhost.example\n' > "$T/payload.txt"
ln -s "$T/payload.txt" "$T/launch/.agent-discovery/agent-dns.txt"
RUN_LISTS="none"
run_in "$T" "$T/launch"
if [[ "$RC" -eq 0 && "$OUT" != *"$ESC"* && "$OUT" != *host.example* && ! -L "$T/launch/.agent-discovery/agent-dns.txt" ]]; then
  pass "a link left at agent-dns.txt is removed before the extract, its target never read (RT-16)"
else
  fail "a link at agent-dns.txt (rc=$RC; out: $(cat -v <<<"$OUT" | tr '\n' ' ' | cut -c1-300))"
fi
[[ "$(cat "$T/payload.txt")" == $'evil\033]0;OWNED\007\033[2Jhost.example' ]] \
  && pass "  … and the file it led to is untouched" || fail "  … the link's target was changed"

# One swapped in after the extract is named and not read.
T="$(fresh)"; reset_run_env
printf 'evil\033]0;OWNED\007host.example\n' > "$T/payload.txt"
RUN_LISTS="link"
run_in "$T" "$T/launch"
if [[ "$RC" -eq 0 && "$OUT" == *"agent-dns.txt is not a regular file of its own; not read."* && "$OUT" != *"$ESC"* && "$OUT" != *host.example* ]] \
   && [[ "$OUT" == *"0 DNS queries, 2 TLS SNI hostnames."* ]]; then
  pass "a list that is a link after the extract is named and not read (RT-16)"
else
  fail "a link at agent-dns.txt after the extract (rc=$RC; out: $(cat -v <<<"$OUT" | tr '\n' ' ' | cut -c1-300))"
fi
# RT-21: the lists are read once, right after the check, into copies: a link a
# second container swaps in two docker runs later is not followed (its target
# was printed under "Not covered"), and a FIFO does not hold the script (it hung
# it for good; here a writer releases it after 20 s).
T="$(fresh)"; reset_run_env
printf 'evil\033]0;OWNED\007host.example\n' > "$T/payload.txt"
RUN_SWAP="link"
run_in "$T" "$T/launch"
if [[ "$RC" -eq 0 && "$OUT" != *host.example* && "$OUT" != *"$ESC"* && "$OUT" == *"TLS SNI hostnames."* ]]; then
  pass "a list swapped for a link after the check is not read through it (RT-21)"
else
  fail "a list swapped for a link after the check (rc=$RC; out: $(cat -v <<<"$OUT" | tr '\n' ' ' | cut -c1-300))"
fi
T="$(fresh)"; reset_run_env
RUN_SWAP="fifo"
t21=$SECONDS
run_in "$T" "$T/launch"
t21=$((SECONDS - t21))
# The stub's writer, if the script never opened the FIFO, is not left behind.
[[ -s "$T/writer.pid" ]] && { pkill -P "$(cat "$T/writer.pid")" sleep 2>/dev/null; kill "$(cat "$T/writer.pid")" 2>/dev/null; }
if [[ "$RC" -eq 0 && "$t21" -lt 15 && "$OUT" == *"TLS SNI hostnames."* ]]; then
  pass "a list swapped for a FIFO after the check does not hold the script (RT-21)"
else
  fail "a list swapped for a FIFO after the check (rc=$RC; ${t21}s; out: $(cat -v <<<"$OUT" | tr '\n' ' ' | cut -c1-200))"
fi

# The path test above can pass and the name be swapped before the open, which no
# test can time: so a tree whose engine has the path test taken out meets the
# link or FIFO at the open, as such a swap leaves it. The descriptor's identity
# check refuses the link, and the 10 s bound ends the FIFO's open (the review of
# the RT-21 fix: deleting either passed every test).
ed_nocheck() {  # $1 = tree: its engine without the path test before the copy
  local e="$1/engine/extract-discovery.sh" src pre='if [[ ! -L "$f" && -f "$f" ]]; then'
  src="$(cat "$e")"
  [[ "$src" == *"$pre"* ]] || { fail "SCAFFOLD: extract-discovery.sh has no path test to take out"; return 1; }
  printf '%s\n' "${src/"$pre"/if true; then}" > "$e"
}
T="$(fresh)"; reset_run_env
printf 'evil\033]0;OWNED\007host.example\n' > "$T/payload.txt"
if ed_nocheck "$T"; then
  RUN_LISTS="link"
  run_in "$T" "$T/launch"
  if [[ "$RC" -eq 0 && "$OUT" == *"agent-dns.txt is not a regular file of its own; not read."* && "$OUT" != *host.example* ]]; then
    pass "a link met at the open is refused by the descriptor's identity check (RT-21)"
  else
    fail "a link met at the open (rc=$RC; out: $(cat -v <<<"$OUT" | tr '\n' ' ' | cut -c1-300))"
  fi
fi
if command -v timeout >/dev/null 2>&1 || command -v gtimeout >/dev/null 2>&1; then
  T="$(fresh)"; reset_run_env
  if ed_nocheck "$T"; then
    RUN_LISTS="fifo"
    t21=$SECONDS
    run_in "$T" "$T/launch"
    t21=$((SECONDS - t21))
    [[ -s "$T/writer.pid" ]] && { pkill -P "$(cat "$T/writer.pid")" sleep 2>/dev/null; kill "$(cat "$T/writer.pid")" 2>/dev/null; }
    if [[ "$RC" -eq 0 && "$t21" -lt 30 && "$OUT" == *"agent-dns.txt is not a regular file of its own; not read."* ]]; then
      pass "a FIFO met at the open is given up on within the bound (RT-21; ${t21}s)"
    else
      fail "a FIFO met at the open (rc=$RC; ${t21}s; out: $(cat -v <<<"$OUT" | tr '\n' ' ' | cut -c1-200))"
    fi
  fi
else
  printf 'SKIP: RT-21 the FIFO bound needs timeout(1) or gtimeout(1)\n'
fi
# without_timeout <folder>: makes it, with all of the system's programs but any timeout(1).
without_timeout() {
  local p
  mkdir "$1" || return 1
  for p in "$(command -v bash)" /usr/bin/* /bin/*; do       # that one first: a Mac's own is too old
    case "${p##*/}" in timeout|gtimeout|gnutimeout) continue ;; esac
    [[ -e "$1/${p##*/}" ]] || ln -s "$p" "$1/${p##*/}"
  done
}
# …and with no timeout(1), as on a Mac before macOS 27: perl keeps the time. The folder of the
# list is the agent's, and with an entry like . in PATH its programs were run there.
if command -v perl >/dev/null 2>&1; then
  T="$(fresh)"; reset_run_env
  without_timeout "$T/no-timeout"
  for p in stat head; do printf '#!/bin/sh\necho %s >> "%s"\nexit 1\n' "$p" "$T/ran-there" > "$T/launch/.agent-discovery/$p"; chmod +x "$T/launch/.agent-discovery/$p"; done
  if ed_nocheck "$T"; then
    RUN_LISTS="fifo"
    t21=$SECONDS
    ( PATH=".:$T/no-timeout"; run_in "$T" "$T/launch"; printf '%s\n%s\n' "$RC" "$OUT" > "$T/said" )
    t21=$((SECONDS - t21))
    [[ -s "$T/writer.pid" ]] && { pkill -P "$(cat "$T/writer.pid")" sleep 2>/dev/null; kill "$(cat "$T/writer.pid")" 2>/dev/null; }
    if [[ "$(head -n 1 "$T/said")" == 0 && "$t21" -lt 30 && "$(cat "$T/said")" == *"agent-dns.txt is not a regular file of its own; not read."* ]]; then
      pass "with no timeout(1), such a FIFO is given up on as well (${t21}s)"
    else
      fail "a FIFO met at the open with no timeout(1) (${t21}s; $(cat -v "$T/said" | tr '\n' ' ' | cut -c1-200))"
    fi
    if [[ ! -e "$T/ran-there" ]]; then pass "no program in the capture folder is run, with . in PATH"
    else fail "programs in the capture folder were run: $(tr '\n' ' ' < "$T/ran-there")"; fi
  fi
else
  printf 'SKIP: a FIFO with no timeout(1): no perl here\n'
fi
# Which of them keeps the time: timeout(1) where there is one, else gtimeout(1), as Homebrew
# names it. Each stand-in says that it was asked, and runs what it is given.
T="$(fresh)"; reset_run_env
without_timeout "$T/no-timeout"; mkdir "$T/both" "$T/homebrew"
for p in both/timeout both/gtimeout homebrew/gtimeout; do
  printf '#!/bin/sh\necho "%s $1" >> "%s"\nshift\nexec "$@"\n' "${p##*/}" "$T/asked" > "$T/$p"; chmod +x "$T/$p"
done
for p in "both|timeout 10" "homebrew|gtimeout 10"; do
  rm -f "$T/asked"
  ( PATH="$T/${p%%|*}:$T/no-timeout"; run_in "$T" "$T/launch"; printf '%s\n%s\n' "$RC" "$OUT" > "$T/said" )
  if [[ "$(head -n 1 "$T/said")" == 0 && "$(sort -u "$T/asked" 2>/dev/null)" == "${p#*|}" && "$(cat "$T/said")" != *"not read"* ]]; then
    pass "the lists are read within the time that ${p#*|} keeps"
  else
    fail "the lists are read within the time that ${p#*|} keeps (asked: $(sort -u "$T/asked" 2>&1 | tr '\n' ' '); $(cat -v "$T/said" | tr '\n' ' ' | cut -c1-200))"
  fi
done
# A link to nothing met at the open: the open fails, and the list is named as
# not read, not counted as an empty list.
T="$(fresh)"; reset_run_env
if ed_nocheck "$T"; then
  RUN_LISTS="dangle"
  run_in "$T" "$T/launch"
  if [[ "$RC" -eq 0 && "$OUT" == *"agent-dns.txt is not a regular file of its own; not read."* ]]; then
    pass "a list whose open fails is named as not read (RT-21)"
  else
    fail "a dangling link met at the open (rc=$RC; out: $(cat -v <<<"$OUT" | tr '\n' ' ' | cut -c1-300))"
  fi
fi
# A list past 16 MiB (a sparse file costs the agent nothing) is not copied, and
# the copy itself stops there: under a 64 MiB limit on the files the run
# writes, a copy of the whole 1 GB dies, and the list is named as not a regular
# file instead (the review of the RT-21 fix: the size check after the copy
# alone passed every test).
T="$(fresh)"; reset_run_env
dd if=/dev/null of="$T/big.dns" bs=1 count=0 seek=1073741824 2>/dev/null || { printf 'SCAFFOLD-FAILED: big list\n'; exit 1; }
RUN_LISTS="big"; RUN_FSIZE=65536
run_in "$T" "$T/launch"
if [[ "$RC" -eq 0 && "$OUT" == *"agent-dns.txt is larger than this script reads (16 MiB); not read."* \
      && "$OUT" == *"0 DNS queries, 2 TLS SNI hostnames."* ]]; then
  pass "a list past 16 MiB is not read (the review of RT-21)"
else
  fail "a list past 16 MiB (rc=$RC; out: $(cat -v <<<"$OUT" | tr '\n' ' ' | cut -c1-300))"
fi

# A name the agent queried holding an escape sequence is shown, rendered.
T="$(fresh)"; reset_run_env
printf 'evil\033]0;owned\007.example.net\n' >> "$T/dns-lines.txt"
run_in "$T" "$T/launch"
if [[ "$RC" -eq 0 && "$OUT" != *"$ESC"* && "$OUT" == *'  evil?]0;owned?.example.net'* ]]; then
  pass "a hostname holding control characters is printed rendered, never raw (RT-16)"
else
  fail "a hostname with an escape (rc=$RC; out: $(cat -v <<<"$OUT" | tr '\n' ' ' | cut -c1-300))"
fi

# A mktemp that says nothing, and that all is well: the lists were copied to /.
T="$(fresh)"; reset_run_env
printf '#!/bin/sh\nexit 0\n' > "$T/bin/mktemp"; chmod +x "$T/bin/mktemp"
run_in "$T" "$T/launch"
if [[ "$RC" -ne 0 && "$OUT" == *"ERROR: cannot make a temporary directory."* && "$OUT" != *"not read."* ]]; then
  pass "a mktemp that says nothing ends the run, and that is said"
else
  fail "a mktemp that says nothing (rc=$RC; out: $(cat -v <<<"$OUT" | tr '\n' ' ' | cut -c1-300))"
fi

printf '\n%s\n' "----------------------------------------"
if [[ "$fails" -eq 0 ]]; then
  printf 'test-extract-discovery.sh: all checks passed\n'
  exit 0
fi
printf 'test-extract-discovery.sh: %s check(s) failed\n' "$fails"
exit 1
