#!/usr/bin/env bash
# Unit tests for the `git-lfs` sandbox.conf key
# (spec docs/superpowers/specs/2026-12-15-git-lfs-design.md).
#
# git-lfs=ON bakes Ubuntu's git-lfs into the image, its filter in
# /etc/gitconfig: a build arg only when on, validation in build.sh, one layer.
#
# WHAT THIS FILE CANNOT COVER, and what does: wiring and the layer's shape. That
# git in a real container writes an LFS file rather than its pointer, in a
# repository the launcher protects, is integration case 845-git-lfs-protected-repo
# (`services` variant), demonstrated failing by its mutations.
set -uo pipefail

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
[[ -f "$REPO_DIR/sandbox.sh" ]] || REPO_DIR="$REPO_DIR/base"
TESTS_HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=portability.sh
source "$TESTS_HERE/portability.sh"
fails=0
pass() { printf 'PASS: %s\n' "$1"; }
fail() { printf 'FAIL: %s\n' "$1"; fails=$((fails+1)); }
TMP_ROOT="$(mktemp -d)" || { printf 'SCAFFOLD-FAILED: mktemp -d\n'; exit 1; }
TRAP_OWNER="$BASHPID"
trap '[[ "$BASHPID" == "$TRAP_OWNER" ]] && rm -rf "$TMP_ROOT"' EXIT

# shellcheck source=lib-build-guard.sh
source "$(dirname "${BASH_SOURCE[0]}")/lib-build-guard.sh"
build_guard_check "$REPO_DIR" || { printf '\n%d failure(s)\n' "$fails"; exit 1; }

# ── Part A: the build arg, only when on ────────────────────────────────────────
ba() {  # $1 = sandbox.conf body → every docker build arg, one per line
  local d
  d="$(mktemp -d "$TMP_ROOT/ba.XXXXXX")" || { printf 'SCAFFOLD-FAILED: mktemp\n' >&2; return 1; }
  printf '# schema-version: 4\n%s\n' "$1" > "$d/sandbox.conf"
  ( export SANDBOX_CONF="$d/sandbox.conf"; cd "$d" || exit 1
    # shellcheck source=/dev/null
    source "$REPO_DIR/build.sh"
    declare -a args=(); build_args_from_config args; printf '%s\n' "${args[@]}" )
}
out="$(ba 'git-lfs=ON')"
grep -qx 'INSTALL_GIT_LFS=1' <<<"$out" && pass "git-lfs=ON → INSTALL_GIT_LFS=1" \
  || fail "git-lfs=ON → INSTALL_GIT_LFS=1 (got: $(grep -E '^INSTALL_GIT_LFS=' <<<"$out" | tr '\n' ' '))"
# Review Focus 2: off, or a project that never sets the key, gets no new arg at
# all, so its config digest does not move.
for off in 'git-lfs=OFF' 'copilot=ON'; do
  out="$(ba "$off")"
  if [[ -z "$out" ]]; then fail "'$off': no build args at all — nothing verified"
  elif grep -q '^INSTALL_GIT_LFS=' <<<"$out"; then fail "'$off' emits $(grep '^INSTALL_GIT_LFS=' <<<"$out")"
  else pass "'$off' → no INSTALL_GIT_LFS build arg (the config digest does not move)"; fi
done

# ── Part B: validate_config ────────────────────────────────────────────────────
VC_TMP="$(mktemp -d "$TMP_ROOT/vc.XXXXXX")"
vc() { printf '# schema-version: 4\n%s\n' "$1" > "$VC_TMP/sandbox.conf"
  VC_OUT="$(cd "$VC_TMP" && SANDBOX_CONF="$VC_TMP/sandbox.conf" bash -c "source '$REPO_DIR/build.sh'; check_config; validate_config" 2>&1)"; VC_RC=$?; }
good() { vc "$1"; [[ "$VC_RC" -eq 0 ]] && pass "accepts '$1'" || fail "accepts '$1' (rc=$VC_RC, out=$VC_OUT)"; }
bad() { vc "$1"; [[ "$VC_RC" -ne 0 && "$VC_OUT" == *"$2"* ]] && pass "refuses '$1': $2" || fail "refuses '$1' with '$2' (rc=$VC_RC, out=$VC_OUT)"; }
good 'git-lfs=ON'; good 'git-lfs=OFF'
bad 'git-lfs=yes' 'git-lfs takes ON or OFF'
bad 'git-lfs=1' 'git-lfs takes ON or OFF'
# Review Focus 3: lowercase is check_config's refusal, by the key's name.
bad 'git-lfs=on' 'git-lfs=on must be written in capitals'

# ── Part F: the shipped default ────────────────────────────────────────────────
grep -qx 'git-lfs=OFF' "$REPO_DIR/sandbox.conf" && pass "sandbox.conf ships git-lfs=OFF" || fail "sandbox.conf ships git-lfs=OFF"

# ── Part E: the Dockerfile layer ───────────────────────────────────────────────
DF="$REPO_DIR/Dockerfile"
gl="$(awk '/^ARG INSTALL_GIT_LFS=0$/{g=1} g{print} g && /^$/{exit}' "$DF")"
purge_at="$(grep -n '^# ── Cleanup: remove compile-time -dev packages' "$DF" | cut -d: -f1)"
g_at="$(grep -n '^ARG INSTALL_GIT_LFS=0$' "$DF" | cut -d: -f1)"
[[ -n "$gl" && -n "$purge_at" && -n "$g_at" && "$g_at" -gt "$purge_at" ]] \
  && pass "E the layer exists, after the cleanup purge" || fail "E layer / order (purge=$purge_at git-lfs=$g_at)"
grep -qF 'if [ "$INSTALL_GIT_LFS" = "1" ]; then' <<<"$gl" && grep -qF 'apt-get install -y --no-install-recommends git-lfs' <<<"$gl" \
  && grep -qF 'rm -rf /var/lib/apt/lists/*' <<<"$gl" \
  && pass "E skipped when off; Ubuntu's package; apt's lists are dropped" || fail "E git-lfs install"
grep -qF 'git lfs install --system --skip-repo' <<<"$gl" \
  && pass "E the filter goes in /etc/gitconfig (--system), with no repository touched (--skip-repo)" || fail "E git lfs install --system --skip-repo"
grep -qF 'git lfs version >/dev/null' <<<"$gl" && grep -qF 'git config --system --get filter.lfs.process >/dev/null' <<<"$gl" \
  && pass "E the build fails unless git-lfs runs and the filter is set" || fail "E final checks"
# A blocked LFS server: git-lfs's own limits kept a checkout waiting past 12
# minutes; the image's fail it in 92 s, and 5 s outlasts the ~2 s
# self-healing takes within one connection attempt (both measured 2026-12-16).
grep -qF 'git config --system lfs.dialtimeout 5' <<<"$gl" && grep -qF 'git config --system lfs.transfer.maxretries 2' <<<"$gl" \
  && pass "E the image caps git-lfs's dial timeout (5 s) and retries (2) in /etc/gitconfig" || fail "E git-lfs limits"

printf '\n%d failure(s)\n' "$fails"
exit "$fails"
