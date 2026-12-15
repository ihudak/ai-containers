#!/usr/bin/env bash
# Drives rvm-reconcile.sh against a STUBBED rvm + curl (no network, no real rvm).
set -uo pipefail
REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
fails=0
pass() { printf 'PASS: %s\n' "$1"; }
fail() { printf 'FAIL: %s\n' "$1"; fails=$((fails+1)); }

# SANDBOX_PATH — the ambient PATH with `rvm` made unresolvable, so a fixture's
# stub directory is the ONLY source of rvm a child can resolve, and a fixture
# that deliberately omits that stub models absence rather than modelling
# "whatever this developer has installed".
#
# Prepending a stub dir is not enough for the omitting case, and that was a real
# defect, not a hypothetical: boot_case's `no_rvm=1` case asserts the reconcile
# hits bash's `rvm: command not found`, and on any machine with rvm on PATH the
# call resolved to the HOST's rvm instead. The reconcile then succeeded, and the
# case failed pointing at the product. CI has no rvm, so CI never saw it — for
# the thirteen days between f95cd57 and 2026-08-25 the only layer that could
# fail was verify-on-host.sh's Phase 5, the one the containment invariant calls
# a superset of nightly.
#
# The construction lives in tests/lib-path-isolation.sh because removing the
# providing DIRECTORY is its own trap (it can take bash and sed with it), and
# tests/test-rvm-fixture-isolation.sh is the guard for both halves.
#
# Applied to EVERY case, not only the omitting one. The other cases prepend a
# stub that shadows the host's rvm anyway, so they are correct today by
# ORDERING; making the invariant hold by construction means the next case to
# omit a stub inherits it instead of rediscovering this.
# shellcheck source=lib-path-isolation.sh
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib-path-isolation.sh"
PATH_SCRATCH="$(mktemp -d)" || { printf 'SCAFFOLD-FAILED: mktemp -d\n'; exit 1; }
trap 'rm -rf "$PATH_SCRATCH"' EXIT
SANDBOX_PATH="$(path_without_tool rvm "$PATH_SCRATCH")"
# No case may reach the network. A curl that fails and records the call is
# first on the base PATH of every case; the bootstrap cases put their own fake
# curl ahead of it. Without it, a mutant that skipped the "rvm is installed"
# check downloaded and ran the real rvm installer, whose gpg left a keyboxd
# running (2026-11-03).
nonet="$PATH_SCRATCH/nonet"; mkdir -p "$nonet"
printf '#!/usr/bin/env bash\necho "curl reached: $*" >> "%s/curl.log"\nexit 7\n' "$nonet" > "$nonet/curl"; chmod +x "$nonet/curl"
SANDBOX_PATH="$nonet:$SANDBOX_PATH"

# A developer host with rvm installed exports rvm_path (and rvm_bin_path, …)
# from its shell startup. rvm reads rvm_path before HOME, so inherited, it sent
# rvm code run under a mutant into the real ~/.rvm: measured 2026-11-03, a
# falsify run downloaded ruby-3.4.5 and rvm 1.29.12 there and left keyboxd
# running. CI has no rvm, so only a developer host could ever see it.
while IFS= read -r _v; do unset "$_v"; done < <(compgen -v | grep -E '^rvm_')
unset GEM_HOME GEM_PATH MY_RUBY_HOME IRBRC

bash -n "$REPO_DIR/rvm-reconcile.sh" && pass "rvm-reconcile.sh bash -n" || fail "rvm-reconcile.sh bash -n"

# rvm_version_curl BIN HOME BODY SET — writes BIN/curl, which answers the URL of
# rvm's stable VERSION file with BODY when SET is non-empty, and fails (22, curl
# -f's 404) when it is empty; every call is recorded in HOME/calls.log. A call
# for any other URL is handed to BIN/curl.next when there is one (boot_case's
# installer download), and otherwise to SANDBOX_PATH's curl, which records it.
rvm_version_curl() {
  local bin="$1" home="$2" body="$3" set="$4"
  [[ -n "$set" ]] && printf '%s\n' "$body" > "$home/rvm-version"
  cat > "$bin/curl" <<EOF
#!/usr/bin/env bash
echo "curl \$*" >> "$home/calls.log"
for __a in "\$@"; do
  if [[ "\$__a" == https://raw.githubusercontent.com/rvm/rvm/stable/VERSION ]]; then
    [[ -f "$home/rvm-version" ]] || exit 22
    cat "$home/rvm-version"; exit 0
  fi
done
if [[ -x "$bin/curl.next" ]]; then exec "$bin/curl.next" "\$@"; fi
exec "$nonet/curl" "\$@"
EOF
  chmod +x "$bin/curl"
}

run_case() {           # $1=preinstalled  $2=RUBY_VERSIONS  [$3=out sink: calls|out (default calls)]
  local pre="$1" want="$2" sink="${3:-calls}"
  local home; home="$(mktemp -d)" || { printf 'SCAFFOLD-FAILED: mktemp -d\n'; exit 1; }
  local bin; bin="$(mktemp -d)" || { printf 'SCAFFOLD-FAILED: mktemp -d\n'; exit 1; }
  # Fake rvm: records calls; 'list strings' prints preinstalled PLUS anything a prior
  # 'install' recorded (so a successful install becomes visible, like real rvm); an
  # install fails when STUB_INSTALL_FAILS=1 or the version is in STUB_FAIL_VERSIONS.
  cat > "$bin/rvm" <<EOF
#!/usr/bin/env bash
echo "rvm \$*" >> "$home/calls.log"
# Any host rvm variable reaching here would point real rvm code at the
# developer's own ~/.rvm whatever HOME says: recorded so the test can refuse it.
compgen -v | grep -E '^(rvm_|GEM_HOME\$|GEM_PATH\$|MY_RUBY_HOME\$)' | sed 's/^/LEAKED-ENV /' >> "$PATH_SCRATCH/leaked.log"
case "\$1 \$2" in
  "list strings") for r in $pre; do echo "ruby-\$r"; done; [[ -f "$home/installed" ]] && cat "$home/installed" ;;
  "alias list")   [[ "\${STUB_HAS_DEFAULT:-0}" == "1" ]] && echo "default => ruby-default (default)" ;;
  "install "*)
    [[ "\${STUB_INSTALL_FAILS:-0}" == "1" ]] && exit 1
    # STUB_FAIL_ONCE=1: the first install fails (stale definitions), a retry works.
    if [[ "\${STUB_FAIL_ONCE:-0}" == "1" && ! -f "$home/failed-once" ]]; then : > "$home/failed-once"; exit 1; fi
    for fv in \${STUB_FAIL_VERSIONS:-}; do [[ "\$2" == "\$fv" ]] && exit 1; done
    echo "ruby-\$2" >> "$home/installed" ;;
esac
exit 0
EOF
  chmod +x "$bin/rvm"
  # A no-op flock: rvm-reconcile.sh takes the group-serialization lock
  # unconditionally, on every invocation, before anything else — this test
  # never exercises real cross-process contention (it is a single hermetic
  # process), so lock acquisition always trivially "succeeds". Stubbed for the
  # same reason curl and rvm are: real flock(1) is a Linux util-linux tool
  # that is not part of a base macOS install, so a hermetic test that
  # incidentally shells out to the HOST's flock (rather than a fixture of its
  # own) is not actually hermetic — it silently depends on a tool this suite
  # never declared it needed, and its absence surfaces as bash's own
  # "flock: command not found" text leaking into captured output instead of a
  # clear, attributable failure.
  # FLOCK_BUSY=1: another container holds the lock, so the non-blocking try
  # reports it held (-E 75); FLOCK_HELD=1: it keeps it past the bounded wait.
  printf '#!/usr/bin/env bash\ncase " $* " in\n  *" -n "*) [[ "${FLOCK_BUSY:-0}" == 1 ]] && exit 75 ;;\n  *" -w "*) [[ "${FLOCK_HELD:-0}" == 1 ]] && exit 75 ;;\nesac\nexit 0\n' > "$bin/flock"; chmod +x "$bin/flock"
  # The install retry reads rvm's stable release (issue #474): a curl that
  # serves that one file, holding STUB_RVM_VERSION, or fails as curl -f does
  # when it is unset. Any other URL goes to SANDBOX_PATH's curl, which records it.
  rvm_version_curl "$bin" "$home" "${STUB_RVM_VERSION-}" "${STUB_RVM_VERSION+set}"
  # A pre-existing rvm script so no bootstrap fetch runs (and if a damaged
  # check fetches anyway, SANDBOX_PATH's curl fails and records it).
  install -d "$home/.rvm/scripts"; printf 'true\n' > "$home/.rvm/scripts/rvm"
  PATH="$bin:$SANDBOX_PATH" HOME="$home" RUBY_VERSIONS="$want" \
    STUB_HAS_DEFAULT="${STUB_HAS_DEFAULT:-0}" STUB_INSTALL_FAILS="${STUB_INSTALL_FAILS:-0}" \
    STUB_FAIL_VERSIONS="${STUB_FAIL_VERSIONS:-}" STUB_FAIL_ONCE="${STUB_FAIL_ONCE:-0}" \
    FLOCK_BUSY="${FLOCK_BUSY:-0}" FLOCK_HELD="${FLOCK_HELD:-0}" \
    bash "$REPO_DIR/rvm-reconcile.sh" >"$home/out.log" 2>&1
  printf '%s\n' "$?" > "${RC_FILE:-/dev/null}"
  # Return the requested stream: 'out' = the reconcile's own log lines; 'calls' = the rvm calls.
  if [[ "$sink" == "out" ]]; then cat "$home/out.log" 2>/dev/null; else cat "$home/calls.log" 2>/dev/null; fi
  rm -rf "$home" "$bin"
}

log="$(run_case "3.3.6" "3.3.6 3.4.5")"
grep -q 'rvm install 3.4.5' <<<"$log"      && pass "installs the missing version (3.4.5)" || fail "installs the missing version (3.4.5)"
grep -q 'rvm install 3.3.6' <<<"$log"       && fail "must NOT reinstall present 3.3.6"      || pass "does not reinstall present 3.3.6"
grep -qE 'rvm (--default use|use .*--default|default use)' <<<"$log" \
  && pass "sets a default when none exists" || fail "sets a default when none exists"

# Empty RUBY_VERSIONS → no-op.
log2="$(run_case "" "")"
[[ -z "$log2" ]] && pass "empty RUBY_VERSIONS is a no-op" || fail "empty RUBY_VERSIONS is a no-op"
# …that exits 0, the reconcile's status for "nothing to do".
# A damaged guard must not reach the network from this test (it did, under a
# mutant, on 2026-11-03): SANDBOX_PATH's curl fails and records the call.
HOME="$PATH_SCRATCH" RUBY_VERSIONS=" " PATH="$SANDBOX_PATH" bash "$REPO_DIR/rvm-reconcile.sh" >/dev/null 2>&1
rc=$?
[[ ! -e "$nonet/curl.log" ]] && pass "empty RUBY_VERSIONS fetches nothing" \
  || fail "empty RUBY_VERSIONS fetched: $(cat "$nonet/curl.log")"
rm -f "$nonet/curl.log"
[[ $rc -eq 0 ]] && pass "empty RUBY_VERSIONS exits 0" || fail "empty RUBY_VERSIONS exits $rc"

# The lock: uncontended, it is taken without a word; held by another container,
# the reconcile says it is waiting rather than look hung.
out_lock="$(run_case "3.4.5" "3.4.5" out)"
[[ "$out_lock" != *"waiting for it to finish"* ]] && pass "an uncontended lock is taken without announcing a wait" \
  || fail "an uncontended lock announced a wait ($out_lock)"
out_busy="$(FLOCK_BUSY=1 run_case "3.4.5" "3.4.5" out)"
[[ "$out_busy" == *"another container in this group is installing Ruby — waiting for it to finish"* ]] \
  && pass "a lock held elsewhere is announced as a wait" \
  || fail "a lock held elsewhere was not announced ($out_busy)"
# RT-17: held past the bounded wait, the start goes on without installing Ruby.
calls_held="$(FLOCK_BUSY=1 FLOCK_HELD=1 run_case "" "3.4.5" calls)"
out_held="$(FLOCK_BUSY=1 FLOCK_HELD=1 run_case "" "3.4.5" out)"
rc_held="$PATH_SCRATCH/rc-held"
out_held="$(RC_FILE="$rc_held" FLOCK_BUSY=1 FLOCK_HELD=1 run_case "" "3.4.5" out)"
[[ "$out_held" == *"is still held after 1800s; starting without installing Ruby"* && "$calls_held" != *"rvm install"* \
   && "$(cat "$rc_held")" == 0 ]] \
  && pass "a lock held past the bounded wait starts the container without installing Ruby, exit 0 (RT-17)" \
  || fail "a lock held past the wait (rc: $(cat "$rc_held"); out: $out_held; calls: $calls_held)"
# The bound is AI_CONTAINERS_RECONCILE_LOCK_WAIT when that is a number of
# seconds, and 1800 otherwise (container.env reaches this step).
out_w="$(AI_CONTAINERS_RECONCILE_LOCK_WAIT=7 FLOCK_BUSY=1 FLOCK_HELD=1 run_case "" "3.4.5" out)"
out_bad="$(AI_CONTAINERS_RECONCILE_LOCK_WAIT='7; x' FLOCK_BUSY=1 FLOCK_HELD=1 run_case "" "3.4.5" out)"
[[ "$out_w" == *"waiting for it to finish (up to 7s)"* && "$out_w" == *"still held after 7s"* && "$out_bad" == *"still held after 1800s"* ]] \
  && pass "the lock wait is AI_CONTAINERS_RECONCILE_LOCK_WAIT when a number, 1800 s otherwise (RT-17)" \
  || fail "the lock wait (7: $out_w; '7; x': $out_bad)"
# A FIFO at the lock path would block the open: not used. A lock file that
# cannot be opened: neither. Both start without installing, exit 0.
for kind in fifo unreadable; do
  [[ "$kind" == unreadable && "$(id -u)" == 0 ]] && continue
  home="$PATH_SCRATCH/lock-$kind"; mkdir -p "$home/.rvm"
  if [[ "$kind" == fifo ]]; then mkfifo "$home/.rvm/.reconcile.lock"; want='NOTE: .*reconcile.lock is not a regular file; starting without installing Ruby'
  else : > "$home/.rvm/.reconcile.lock"; chmod 000 "$home/.rvm/.reconcile.lock"; want='NOTE: cannot open .*reconcile.lock; starting without installing Ruby'; fi
  HOME="$home" RUBY_VERSIONS=3.4.5 PATH="$SANDBOX_PATH" timeout 20 bash "$REPO_DIR/rvm-reconcile.sh" >"$home/out.log" 2>&1
  rc=$?
  [[ "$rc" -eq 0 ]] && grep -q "$want" "$home/out.log" && [[ ! -e "$nonet/curl.log" ]] \
    && pass "a lock path that is a $kind file starts without installing Ruby, exit 0 (RT-17)" \
    || fail "a $kind lock path: rc=$rc, out: $(tr '\n' ' ' < "$home/out.log" | cut -c1-300)"
  chmod 600 "$home/.rvm/.reconcile.lock" 2>/dev/null; rm -rf "$home"; rm -f "$nonet/curl.log"
done
# RT-19: the lock path is tested and then opened, and another container of the
# group can swap a FIFO in between: the write-only open then blocked for ever,
# and every later start of the group with it. No test can time that swap (ten
# starts against a swapping loop passed the old code), so a copy of the script
# with the path test taken out meets the FIFO at the open, as the swap leaves
# it: the start must still end, saying why it went on without the lock.
rt19="$PATH_SCRATCH/lock-rt19"; mkdir -p "$rt19"
pre='if [[ -L "$lock" || ( -e "$lock" && ! -f "$lock" ) ]]; then'
src="$(cat "$REPO_DIR/rvm-reconcile.sh")"
if [[ "$src" != *"$pre"* ]]; then
  fail "SCAFFOLD: rvm-reconcile.sh has no lock path test to take out"
else
  printf '%s\n' "${src/"$pre"/if false; then}" > "$rt19/script.sh"
  mkdir -p "$rt19/.rvm"; mkfifo "$rt19/.rvm/.reconcile.lock"
  HOME="$rt19" RUBY_VERSIONS=3.4.5 PATH="$SANDBOX_PATH" timeout 10 bash "$rt19/script.sh" >"$rt19/out.log" 2>&1
  rc19=$?
  [[ "$rc19" -eq 0 ]] && grep -q 'reconcile.lock is not a regular file; starting without installing Ruby' "$rt19/out.log" \
    && pass "RT-19 a FIFO swapped in after the path test does not hold the start" \
    || fail "RT-19 a FIFO met at the open: rc=$rc19 (124: it hung), out: $(tr '\n' ' ' < "$rt19/out.log" | cut -c1-300)"
fi
rm -rf "$rt19"; rm -f "$nonet/curl.log"

# entrypoint wires the reconcile in all three modes, before agent-skill install.
grep -q 'run_ruby_reconcile' "$REPO_DIR/entrypoint.sh" \
  && pass "entrypoint calls run_ruby_reconcile" || fail "entrypoint calls run_ruby_reconcile"

# An EXISTING default must never be re-pointed.
log_def="$(STUB_HAS_DEFAULT=1 run_case "3.3.6 3.4.5" "3.3.6 3.4.5")"
grep -q 'rvm --default use' <<<"$log_def" \
  && fail "must NOT re-point an existing default" \
  || pass "does not re-point an existing default"

# An install failure triggers the get-stable + reload retry, IN THAT ORDER
# (reconcile runs `rvm get stable && rvm reload && rvm install`).
log_fail="$(STUB_INSTALL_FAILS=1 run_case "" "3.4.5")"
gs_ln="$(grep -n 'rvm get stable' <<<"$log_fail" | head -1 | cut -d: -f1)"
rl_ln="$(grep -n 'rvm reload'     <<<"$log_fail" | head -1 | cut -d: -f1)"
{ [[ -n "$gs_ln" && -n "$rl_ln" && "$gs_ln" -lt "$rl_ln" ]]; } \
  && pass "install failure triggers get-stable BEFORE reload retry" \
  || fail "install failure triggers get-stable+reload retry (in order; gs=$gs_ln rl=$rl_ln)"

# …and the retry is a real install: a version whose first install failed on stale
# definitions is installed after `rvm get stable`, defaulted, and not reported FAILED.
calls_once="$(STUB_FAIL_ONCE=1 run_case "" "3.4.5")"
out_once="$(STUB_FAIL_ONCE=1 run_case "" "3.4.5" out)"
rl_ln="$(grep -n 'rvm reload' <<<"$calls_once" | head -1 | cut -d: -f1)"
ri_ln="$(grep -n 'rvm install 3.4.5' <<<"$calls_once" | sed -n 2p | cut -d: -f1)"
{ [[ -n "$rl_ln" && -n "$ri_ln" && "$ri_ln" -gt "$rl_ln" ]] \
  && grep -q 'rvm --default use 3.4.5' <<<"$calls_once" && ! grep -q 'FAILED' <<<"$out_once"; } \
  && pass "after get-stable + reload the install is retried, and its success counts" \
  || fail "the install was not retried after reload (calls: $(tr '\n' ';' <<<"$calls_once"); out: $(tr '\n' ';' <<<"$out_once"))"

# Issue #474: where rvm's stable VERSION file can be read, the retry refreshes
# rvm to that release by number, which `rvm get` installs without the tag
# lookup on api.github.com; `rvm get stable` above is the fallback.
calls_rv="$(STUB_RVM_VERSION=1.29.12 STUB_INSTALL_FAILS=1 run_case "" "3.4.5")"
out_rv="$(STUB_RVM_VERSION=1.29.12 STUB_INSTALL_FAILS=1 run_case "" "3.4.5" out)"
{ grep -qx 'rvm get 1.29.12 --source github.com/rvm/rvm' <<<"$calls_rv" && ! grep -q 'rvm get stable' <<<"$calls_rv" \
  && grep -qF 'refreshing rvm definitions (rvm get 1.29.12) and retrying' <<<"$out_rv"; } \
  && pass "the install retry refreshes rvm to the stable release by number, from GitHub alone (#474)" \
  || fail "the install retry (calls: $(tr '\n' ';' <<<"$calls_rv"); out: $(tr '\n' ';' <<<"$out_rv"))"
grep -qx 'rvm get stable --source github.com/rvm/rvm' <<<"$log_fail" \
  && pass "with no VERSION to read, the retry gets 'stable', from GitHub alone (#474)" \
  || fail "the retry with no VERSION (calls: $(tr '\n' ';' <<<"$log_fail"))"
# The VERSION file is read only to install or refresh rvm: a start whose Ruby
# is there already, or installs at the first try, reaches for no network at
# all, so it pays no fetch and no timeout.
calls_ss="$(run_case "3.4.5" "3.4.5")"; calls_ok="$(run_case "3.3.6" "3.3.6 3.4.5")"
! grep -q '^curl ' <<<"$calls_ss$calls_ok" \
  && pass "a start that installs or refreshes no rvm fetches nothing (#474)" \
  || fail "a start that needs no rvm install fetched: $(grep '^curl ' <<<"$calls_ss$calls_ok" | tr '\n' ';')"

# Prefix collision: 3.4.50 present must NOT satisfy a request for 3.4.5.
log_pfx="$(run_case "3.4.50" "3.4.5")"
grep -q 'rvm install 3.4.5' <<<"$log_pfx" \
  && pass "prefix-collision: installs 3.4.5 despite 3.4.50 present" \
  || fail "prefix-collision: installs 3.4.5 despite 3.4.50 present"

# Total install failure must be VISIBLE (a FAILED line per version) …
out_totalfail="$(STUB_INSTALL_FAILS=1 run_case "" "3.4.5" out)"
grep -q 'FAILED: ruby-3.4.5' <<<"$out_totalfail" \
  && pass "total install failure logs FAILED: ruby-3.4.5" \
  || fail "total install failure logs FAILED: ruby-3.4.5"

# … and must NOT set a default to a version that failed to install.
calls_totalfail="$(STUB_INSTALL_FAILS=1 run_case "" "3.4.5")"
grep -q 'rvm --default use' <<<"$calls_totalfail" \
  && fail "must NOT set a default when no version installed" \
  || pass "does not set a default when no version installed"

# A version that installs successfully must NOT be reported FAILED.
out_ok="$(run_case "3.3.6" "3.3.6 3.4.5" out)"
grep -q 'FAILED:' <<<"$out_ok" \
  && fail "successful installs must not be reported FAILED" \
  || pass "successful installs are not reported FAILED"

# Partial failure: the default must skip the failed first version and use the first
# version that is actually present (3.4.5), not the first configured (3.3.6).
calls_partial="$(STUB_FAIL_VERSIONS='3.3.6' run_case "" "3.3.6 3.4.5")"
{ grep -q 'FAILED: ruby-3.3.6' <(STUB_FAIL_VERSIONS='3.3.6' run_case "" "3.3.6 3.4.5" out) \
  && grep -q 'rvm --default use 3.4.5' <<<"$calls_partial" \
  && ! grep -q 'rvm --default use 3.3.6' <<<"$calls_partial"; } \
  && pass "partial failure: default uses first PRESENT version (3.4.5), not failed 3.3.6" \
  || fail "partial failure: default uses first PRESENT version (3.4.5), not failed 3.3.6"

# Regression guard: rvm is not nounset-safe, so the reconcile must NOT enable set -u.
if grep -qE '^set +-[a-z]*u|nounset' "$REPO_DIR/rvm-reconcile.sh"; then
  fail "rvm-reconcile.sh must NOT enable nounset (breaks real rvm)"
else
  pass "rvm-reconcile.sh does not enable nounset"
fi

# Regression guard: rvm install must pass --autolibs=disable (non-root; deps pre-baked).
if grep -q 'rvm install "$v" --autolibs=disable' "$REPO_DIR/rvm-reconcile.sh"; then
  pass "reconcile passes --autolibs=disable to rvm install"
else
  fail "reconcile passes --autolibs=disable to rvm install"
fi

# ── Bootstrap failure + broken-~/.rvm repair ────────────────────────────────────
# run_case above pre-creates a working ~/.rvm/scripts/rvm, so it never exercises the
# bootstrap path. These cases do. The reconcile must (a) notice a failed bootstrap
# instead of sourcing nothing and then reporting every `rvm` call as not-found, and
# (b) RE-bootstrap a half-written ~/.rvm rather than sourcing it forever — a group left
# with a broken ~/.rvm by an interrupted/offline first run would otherwise fail on every
# later start with no recovery short of deleting the group's ~/.rvm by hand.
boot_case() {   # $1=curl exit code  $2=the installer body the fake curl delivers
                # $3=1 to OMIT the rvm stub entirely (default 0), so the
                #    reconcile hits `rvm: command not found` rather than the
                #    "No such file" source failure. Both branches of that guard
                #    now have a case; only the second one ever did.
  local curl_rc="$1" payload="$2" no_rvm="${3:-0}"
  local home bin; home="$(mktemp -d)" || { printf 'SCAFFOLD-FAILED: mktemp -d\n'; exit 1; }; bin="$(mktemp -d)" || { printf 'SCAFFOLD-FAILED: mktemp -d\n'; exit 1; }
  # Only curl is stubbed (stubbing bash would shadow the reconcile's own
  # interpreter). The reconcile downloads the installer to a file with `curl -o`
  # and runs it as a SEPARATE step, so the stub honours -o; a stub that only ever
  # wrote to stdout would make every case look like a failed download.
  cat > "$bin/curl.next" <<EOF
#!/usr/bin/env bash
__out=""; __prev=""
for __a in "\$@"; do
  [[ "\$__prev" == "-o" ]] && __out="\$__a"
  __prev="\$__a"
done
if [[ -n "\$__out" ]]; then printf '%s' '$payload' > "\$__out"; else printf '%s' '$payload'; fi
exit $curl_rc
EOF
  chmod +x "$bin/curl.next"
  # BOOT_RVM_VERSION: what rvm's stable VERSION file holds; unset, it cannot be read.
  rvm_version_curl "$bin" "$home" "${BOOT_RVM_VERSION-}" "${BOOT_RVM_VERSION+set}"
  if [[ "$no_rvm" != "1" ]]; then
    printf '#!/usr/bin/env bash\nexit 0\n' > "$bin/rvm"; chmod +x "$bin/rvm"
  fi
  # A no-op flock (see the identical stub + comment in run_case above): the
  # group-serialization lock at the top of rvm-reconcile.sh runs before the
  # bootstrap logic under test even begins, unconditionally, on every
  # platform — without this stub the case would silently depend on the HOST
  # having a real flock(1), which a base macOS install does not.
  printf '#!/usr/bin/env bash\nexit 0\n' > "$bin/flock"; chmod +x "$bin/flock"
  # BOOT_NO_MKTEMP=1: no temp file can be made for the installer.
  if [[ "${BOOT_NO_MKTEMP:-0}" == 1 ]]; then printf '#!/usr/bin/env bash\nexit 1\n' > "$bin/mktemp"; chmod +x "$bin/mktemp"; fi
  local rc
  PATH="$bin:$SANDBOX_PATH" HOME="$home" RUBY_VERSIONS="3.4.5" \
    bash "$REPO_DIR/rvm-reconcile.sh" >"$home/out.log" 2>&1
  rc=$?
  # Every bootstrap failure is non-fatal by contract: exit 0, retried next start.
  printf '%s\n---CALLS---\n%s\n---RC=%s---\n' "$(cat "$home/out.log" 2>/dev/null)" "$(cat "$home/calls.log" 2>/dev/null)" "$rc"
  rm -rf "$home" "$bin"
}

# curl fails → a clear FAILED line, and no attempt to source a nonexistent rvm.
boot_fail="$(boot_case 1 "")"
grep -q 'FAILED: rvm bootstrap' <<<"$boot_fail" \
  && pass "failed bootstrap logs 'FAILED: rvm bootstrap'" \
  || fail "failed bootstrap logs 'FAILED: rvm bootstrap' (got: $boot_fail)"
# This must match ONLY an rvm-attributable not-found — the defect it guards is
# the reconcile falling through past its early `exit 0`s and calling `rvm`
# (or `source`ing scripts/rvm) after bootstrap failed, which surfaces as bash's
# own "rvm: command not found" or ".../scripts/rvm: No such file or directory"
# (confirmed by reproducing the historical defect: neutering every early
# `exit 0` produces exactly
# `rvm-reconcile.sh: line 70: .../.rvm/scripts/rvm: No such file or directory`).  # ref-lint: allow: a quoted error message
# A bare `command not
# found|No such file` used to match ANY leaked shell error in the captured
# output, attributable or not — it happened to be flock's (fixed by stubbing
# flock above), but the same looseness would false-fail on the next missing
# PATH tool too, masquerading as this guarded defect. Anchoring on the token
# immediately before the colon being `rvm` (bare, or path-suffixed via a
# preceding `/`, e.g. `scripts/rvm:`) rules that out: it cannot match
# `rvm-reconcile.sh: line N: <anything-else>: ...` (the script's own name has  # ref-lint: allow: a quoted error message
# more than "rvm" before that colon) or an unrelated tool's bare name.
# Filtering out every bash "<script>: line N: ..." shaped line instead (the
# alternative considered) was rejected: the real defect's own error is in
# that exact shape, so that filter would discard the very signal being
# checked for, not just the noise.
grep -q -- '---RC=0---' <<<"$boot_fail" && pass "a failed download exits 0" || fail "a failed download exits non-zero ($boot_fail)"
# A download that "succeeds" but delivers nothing is a failed download too — not
# an empty installer to run.
boot_empty="$(boot_case 0 "")"
{ grep -q 'could not download the installer' <<<"$boot_empty" && grep -q -- '---RC=0---' <<<"$boot_empty"; } \
  && pass "an empty download is reported as a failed download (exit 0)" \
  || fail "an empty download is not reported as a failed download (got: $boot_empty)"
# No temp file for the installer → said so, nothing fetched, exit 0.
boot_notmp="$(BOOT_NO_MKTEMP=1 boot_case 0 'true')"
{ grep -q 'could not create a temp file' <<<"$boot_notmp" && ! grep -q '^curl ' <<<"$boot_notmp" && grep -q -- '---RC=0---' <<<"$boot_notmp"; } \
  && pass "no temp file for the installer is reported, nothing fetched (exit 0)" \
  || fail "no temp file for the installer (got: $boot_notmp)"
# An rvm that bootstraps but cannot be sourced → said so, no rvm call, exit 0.
boot_nosrc="$(boot_case 0 'mkdir -p "$HOME/.rvm/scripts"; printf "return 1\n" > "$HOME/.rvm/scripts/rvm"')"
{ grep -q 'FAILED: could not source' <<<"$boot_nosrc" && ! grep -q 'installing ruby' <<<"$boot_nosrc" && grep -q -- '---RC=0---' <<<"$boot_nosrc"; } \
  && pass "an rvm that cannot be sourced is reported and skipped (exit 0)" \
  || fail "an rvm that cannot be sourced (got: $boot_nosrc)"
grep -qE '(^|[[:space:]/])rvm: (command not found|No such file)' <<<"$boot_fail" \
  && fail "failed bootstrap must not fall through into not-found errors" \
  || pass "failed bootstrap exits cleanly (no not-found fallthrough)"

# rvm absent from PATH entirely → the reconcile must still report an
# rvm-attributable failure, not crash or silently succeed. This is the branch
# the fixture could not reach while it always stubbed rvm as a real binary.
# The payload MUST create a working (non-empty, sourceable) scripts/rvm —
# unlike boot_partial's 'true' or a bare 'echo installing', which leave
# scripts/rvm missing and trip the "still missing after bootstrap" guard
# (line 65) before the code ever reaches a live `rvm` call. Do not
# "simplify" this back to one of those: a first version of this case did
# exactly that and produced BYTE-IDENTICAL output for no_rvm=0 and
# no_rvm=1 — proof the parameter was doing nothing. Real rvm defines `rvm`
# as a shell FUNCTION when scripts/rvm is sourced, so a sourceable stub
# that defines no such function models "rvm bootstrapped, but the loader
# gave us no usable rvm": with the binary stub also omitted (no_rvm=1),
# the first live call (`rvm list strings`, line 79) hits a genuine bash
# "command not found", not a synthetic one.
# Quoting constraint: boot_case splices $payload, UNescaped, inside a
# single-quoted `printf` argument in a generated heredoc script, so the
# payload itself must contain NO single quotes — and $HOME must stay
# literal here (it is expanded later, when `bash "$installer" stable`
# actually runs, with HOME already pointing at this case's own temp home).
boot_nocmd="$(boot_case 0 'mkdir -p "$HOME/.rvm/scripts"; printf ": # sourceable stub, defines no rvm function\n" > "$HOME/.rvm/scripts/rvm"' 1)"
grep -qE '(^|[[:space:]/])rvm: command not found' <<<"$boot_nocmd" \
  && pass "a missing rvm binary produces a genuine 'command not found', reaching rvm's first live call" \
  || fail "a missing rvm binary produced no diagnostic (got: $boot_nocmd)"
grep -q 'still missing after bootstrap' <<<"$boot_nocmd" \
  && fail "this case must reach past the bootstrap-missing guard, not re-trip it (got: $boot_nocmd)" \
  || pass "the case reaches past the bootstrap-missing guard (distinct from boot_partial's branch)"

# Same payload, rvm binary PRESENT (no_rvm=0 — the default): output must
# DIFFER from the no_rvm=1 case above. Identical output in both modes would
# mean the parameter does nothing — exactly the defect this case exists to
# rule out, verified directly rather than assumed.
boot_withcmd="$(boot_case 0 'mkdir -p "$HOME/.rvm/scripts"; printf ": # sourceable stub, defines no rvm function\n" > "$HOME/.rvm/scripts/rvm"' 0)"
grep -qE '(^|[[:space:]/])rvm: command not found' <<<"$boot_withcmd" \
  && fail "an rvm binary IS present here; must not report command not found (got: $boot_withcmd)" \
  || pass "with the rvm binary present, the same payload does not report command not found"

# curl succeeds but the installer writes no scripts/rvm (aborted mid-way) → still caught,
# and still no attempt to source a file that is not there.
boot_partial="$(boot_case 0 'true')"
grep -q 'FAILED:.*still missing after bootstrap' <<<"$boot_partial" \
  && pass "bootstrap that produces no scripts/rvm is caught" \
  || fail "bootstrap that produces no scripts/rvm is caught (got: $boot_partial)"
grep -q -- '---RC=0---' <<<"$boot_partial" && pass "  … and exits 0" || fail "  … exits non-zero ($boot_partial)"

# An installer that DOWNLOADS fine but exits non-zero (GPG failure, bad unpack,
# unwritable target) must not be reported as a network/allowlist problem. Piping
# curl into bash under `set -o pipefail` collapsed both into one message that
# blamed the firewall, which sent a real investigation after the wrong component.
boot_inst_fail="$(boot_case 0 'echo "gpg: Cannot check signature: No public key" >&2; exit 2')"
grep -q 'installer downloaded fine but exited non-zero' <<<"$boot_inst_fail" \
  && pass "installer failure is reported as an installer failure" \
  || fail "installer failure is reported as an installer failure (got: $boot_inst_fail)"
grep -q -- '---RC=0---' <<<"$boot_inst_fail" && pass "  … and exits 0" || fail "  … exits non-zero ($boot_inst_fail)"
grep -q 'could not download the installer' <<<"$boot_inst_fail" \
  && fail "installer failure must NOT be reported as a download failure" \
  || pass "installer failure is not reported as a download failure"
# The installer's own output is the diagnosis — it must reach the container log,
# attributed, including anything it wrote to stderr.
grep -q '\[rvm-installer\] gpg: Cannot check signature' <<<"$boot_inst_fail" \
  && pass "installer output (incl. stderr) is surfaced with an [rvm-installer] prefix" \
  || fail "installer output (incl. stderr) is surfaced with an [rvm-installer] prefix (got: $boot_inst_fail)"

# Issue #474: the installer is given rvm's stable release by number, read from
# the stable branch's VERSION file, so it never looks the version up on
# api.github.com, whose anonymous quota a throttled IP has spent, and it is
# told to look for rvm on GitHub alone, so no failure waits on Bitbucket, which
# rvm has left. A file that cannot be read, or holds anything but a plain x.y.z
# (a page served in its place, master's 1.29.12-next), leaves `stable`, each
# said so in its own words. The installer here prints the arguments it was run
# with and leaves a sourceable scripts/rvm.
inst_args='echo "INSTALLER-ARGS=$*"; mkdir -p "$HOME/.rvm/scripts"; printf ": stub\n" > "$HOME/.rvm/scripts/rvm"'
boot_ver="$(BOOT_RVM_VERSION=1.29.12 boot_case 0 "$inst_args")"
{ grep -qx '\[rvm-installer\] INSTALLER-ARGS=1.29.12 --source github.com/rvm/rvm' <<<"$boot_ver" \
  && grep -qF "installing rvm 1.29.12, rvm's stable release" <<<"$boot_ver" \
  && grep -qF ' https://raw.githubusercontent.com/rvm/rvm/stable/VERSION' <<<"$boot_ver" \
  && ! grep -qE "could not read rvm's stable release|did not hold a plain" <<<"$boot_ver" \
  && grep -q -- '---RC=0---' <<<"$boot_ver"; } \
  && pass "the installer is run with rvm's stable release by number, from GitHub alone (#474)" \
  || fail "the installer was not given the stable release by number (got: $boot_ver)"
for body in 1.29.12-next next-1.29.12 '' UNREADABLE; do
  if [[ "$body" == UNREADABLE ]]; then
    out_body="$(boot_case 0 "$inst_args")"; why="could not read rvm's stable release from raw.githubusercontent.com;"
  else
    out_body="$(BOOT_RVM_VERSION="$body" boot_case 0 "$inst_args")"; why="rvm's stable VERSION file did not hold a plain x.y.z;"
  fi
  { grep -qx '\[rvm-installer\] INSTALLER-ARGS=stable --source github.com/rvm/rvm' <<<"$out_body" \
    && grep -qF "$why" <<<"$out_body" \
    && grep -qF 'the installer looks it up on api.github.com' <<<"$out_body" \
    && grep -q -- '---RC=0---' <<<"$out_body"; } \
    && pass "a VERSION of '${body}' leaves the installer on 'stable', said so (#474)" \
    || fail "a VERSION of '${body}' (got: $out_body)"
done

# Regression guard on the property that caused the misdiagnosis: download and run
# must stay separate, never `curl … | bash`. Comment lines are stripped first —
# the code documents the pipe it deliberately avoids, and matching that prose
# would make this guard fire on a correct script.
grep -qE 'curl[^|]*\|[[:space:]]*bash' \
  < <(grep -vE '^[[:space:]]*#' "$REPO_DIR/rvm-reconcile.sh") \
  && fail "reconcile must NOT pipe curl straight into bash (collapses two failures into one)" \
  || pass "reconcile downloads the installer and runs it as separate steps"

# An EMPTY (zero-byte) ~/.rvm/scripts/rvm must trigger a re-bootstrap, not be sourced.
rebootstrap_home="$(mktemp -d)" || { printf 'SCAFFOLD-FAILED: mktemp -d\n'; exit 1; }; rebootstrap_bin="$(mktemp -d)" || { printf 'SCAFFOLD-FAILED: mktemp -d\n'; exit 1; }
install -d "$rebootstrap_home/.rvm/scripts"; : > "$rebootstrap_home/.rvm/scripts/rvm"   # zero bytes
printf '#!/usr/bin/env bash\necho "curl $*" >> %s/calls.log\nexit 1\n' "$rebootstrap_home" > "$rebootstrap_bin/curl"
chmod +x "$rebootstrap_bin/curl"
PATH="$rebootstrap_bin:$SANDBOX_PATH" HOME="$rebootstrap_home" RUBY_VERSIONS="3.4.5" \
  bash "$REPO_DIR/rvm-reconcile.sh" >"$rebootstrap_home/out.log" 2>&1
grep -q 'bootstrapping rvm' "$rebootstrap_home/out.log" \
  && pass "a zero-byte ~/.rvm/scripts/rvm triggers a re-bootstrap" \
  || fail "a zero-byte ~/.rvm/scripts/rvm triggers a re-bootstrap ($(cat "$rebootstrap_home/out.log"))"
rm -rf "$rebootstrap_home" "$rebootstrap_bin"

# Version matching must be LITERAL (grep -F), so a version's dots are not regex wildcards.
grep -q 'grep -Fqx "ruby-\$v"' "$REPO_DIR/rvm-reconcile.sh" \
  && pass "version match uses grep -Fqx (dots are literal)" \
  || fail "version match uses grep -Fqx (dots are literal)"

# The flock wait must be reported, not silent: a first-run Ruby compile takes minutes and
# this runs BEFORE the shell, so a silent block is indistinguishable from a hung container.
grep -q 'flock -n -E 75 9' "$REPO_DIR/rvm-reconcile.sh" \
  && pass "reconcile tries a non-blocking flock first" \
  || fail "reconcile tries a non-blocking flock first"
grep -q 'waiting for it to finish' "$REPO_DIR/rvm-reconcile.sh" \
  && pass "reconcile announces that it is waiting on another container" \
  || fail "reconcile announces that it is waiting on another container"

# The base PATH's curl recorded any case that reached for the network without
# a fake curl of its own.
if [[ -s "$nonet/curl.log" ]]; then
  fail "a case reached the network: $(sort -u "$nonet/curl.log" | tr '\n' ' ')"
else
  pass "no case reached the network"
fi
# Every fake rvm call above recorded any host rvm variable it inherited.
if [[ -s "$PATH_SCRATCH/leaked.log" ]]; then
  fail "the reconcile ran with the host's rvm environment: $(sort -u "$PATH_SCRATCH/leaked.log" | tr '\n' ' ')"
else
  pass "no host rvm variable reaches the reconcile's rvm"
fi

printf '\n%d failure(s)\n' "$fails"
exit "$fails"
