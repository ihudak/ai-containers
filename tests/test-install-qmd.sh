#!/usr/bin/env bash
# tests/test-install-qmd.sh — the qmd layer's install, run against a fake npm
# and node (bugs review BLD-15): the plain install is all there is when it
# works; stdout-update 4.1.1's broken release, and only that, is worked round;
# and every failure, the layer's own included, fails the build.
set -uo pipefail

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# Layout-tolerant: the engine is here at the repo root, and in base/ in a
# checkout that keeps it there (mgd-ai-containers).
[[ -f "$REPO_DIR/sandbox.sh" ]] || REPO_DIR="$REPO_DIR/base"
SCRIPT="$REPO_DIR/install-qmd.sh"
fails=0
pass() { printf 'PASS: %s\n' "$1"; }
fail() { printf 'FAIL: %s\n' "$1"; fails=$((fails + 1)); }

TMP="$(mktemp -d)" || { printf 'SCAFFOLD-FAILED: mktemp -d\n'; exit 1; }
TMP_OWNER="$BASHPID"; trap '[[ "$BASHPID" == "$TMP_OWNER" ]] && rm -rf "$TMP"' EXIT
# Physical: the calls are logged by $PWD, which never spells the `/./` a TMPDIR may.
TMP="$(cd "$TMP" && pwd -P)" || { printf 'SCAFFOLD-FAILED: cd to the scratch directory\n'; exit 1; }

# The fake npm logs each call with the directory it ran in.
#   FAKE_PLAIN=ok|broken|other  how the plain install ends
#   FAKE_FAIL=<word>            the later npm call whose arguments hold it fails
#   FAKE_IMPORT_FAILS           node cannot import node-llama-cpp
mkdir -p "$TMP/bin" "$TMP/tmp"
cat > "$TMP/bin/npm" <<'NPM'
#!/usr/bin/env bash
printf '%s: %s\n' "${PWD#"$ROOT"}" "$*" >> "$LOG"
if [[ "$*" == "root -g" ]]; then echo "$ROOT"; exit 0; fi
if [[ "$*" == "install -g @tobilu/qmd" ]]; then
  case "$FAKE_PLAIN" in
    ok) echo "added 200 packages"; exit 0 ;;
    broken) echo "npm error Cannot find module '$ROOT/@tobilu/qmd/node_modules/stdout-update/lib/index.js'" >&2; exit 1 ;;
    *) echo "npm error network" >&2; exit 1 ;;
  esac
fi
if [[ -n "${FAKE_FAIL:-}" && "$*" == *"$FAKE_FAIL"* ]]; then exit 1; fi
if [[ "$*" == *--ignore-scripts\ @tobilu/qmd ]]; then mkdir -p "$ROOT/@tobilu/qmd/node_modules/node-llama-cpp"; fi
exit 0
NPM
cat > "$TMP/bin/node" <<'NODE'
#!/usr/bin/env bash
printf '%s: node %s\n' "${PWD#"$ROOT"}" "${2%%.catch*}" >> "$LOG"
[[ -z "${FAKE_IMPORT_FAILS:-}" ]]
NODE
chmod +x "$TMP/bin/npm" "$TMP/bin/node"

N=0
run() {  # VAR=value... → $rc, $out, $calls
  N=$((N + 1)); local d="$TMP/run$N"; mkdir -p "$d/root"; : > "$d/log"
  cd "$d" || { printf 'SCAFFOLD-FAILED: cd %s\n' "$d"; exit 1; }
  # Not `env … bash`, which tests/falsify/derive-targets.sh does not read as a run.
  # shellcheck disable=SC2163  # each argument is a NAME=value, not a name
  out="$(export "$@"
    PATH="$TMP/bin:$PATH" TMPDIR="$TMP/tmp" ROOT="$d/root" LOG="$d/log" bash "$SCRIPT" 2>&1)"; rc=$?
  cd "$TMP" || exit 1
  calls="$(sed "s|^$d: |: |" "$d/log")"
}
is() {  # $1=label $2=got $3=want
  if [[ "$2" == "$3" ]]; then pass "$1"; else fail "$1 (got: $2; want: $3)"; fi
}

PLAIN=": install -g @tobilu/qmd"
run FAKE_PLAIN=ok
is "an install that works succeeds" "$rc" 0
is "and is the only thing run" "$calls" "$PLAIN"

run FAKE_PLAIN=other
if (( rc != 0 )); then pass "any other failed install fails"; else fail "any other failed install fails (rc 0)"; fi
is "and is not worked round" "$calls" "$PLAIN"
if [[ "$out" == *"npm error network"* ]]; then pass "npm's own error is shown"; else fail "npm's own error is shown (got: $out)"; fi

run FAKE_PLAIN=broken
is "the broken stdout-update release is worked round" "$rc" 0
is "with 4.0.1 put in before any install script runs, and the import checked" "$calls" "$PLAIN
: install -g --ignore-scripts @tobilu/qmd
: root -g
/@tobilu/qmd: install --no-save --no-package-lock --omit=dev --ignore-scripts stdout-update@4.0.1
/@tobilu/qmd: rebuild
/@tobilu/qmd/node_modules/node-llama-cpp: node import(\"node-llama-cpp\")"
if [[ "$out" == *"WARNING: qmd's dependency stdout-update is broken"* ]]; then pass "and the build log says so"; else fail "and the build log says so (got: $out)"; fi

for f in "--ignore-scripts @tobilu/qmd" stdout-update@4.0.1 rebuild; do
  run FAKE_PLAIN=broken FAKE_FAIL="$f"
  if (( rc != 0 )); then pass "a workaround whose '$f' step fails, fails"; else fail "a workaround whose '$f' step fails, fails (rc 0)"; fi
done
run FAKE_PLAIN=broken FAKE_IMPORT_FAILS=1
if (( rc != 0 )); then pass "a workaround that leaves node-llama-cpp unloadable fails"; else fail "a workaround that leaves node-llama-cpp unloadable fails (rc 0)"; fi

left="$(ls -A "$TMP/tmp")"
is "no log file is left behind" "$left" ""

# The layer itself, run as docker runs it (SHELL is bash -euo pipefail -c) with
# its paths moved into the scratch directory: a failed install must be the
# layer's status, whatever cleanup follows it.
layer="$(awk '/^RUN if \[ "\$INSTALL_QMD" = "1" \]/ { on = 1 } on { l = $0; sub(/^RUN /, "", l); c = sub(/\\$/, "", l); print l; if (!c) exit }' "$REPO_DIR/Dockerfile" | tr '\n' ' ')"
if [[ "$layer" == *"bash /tmp/install-qmd.sh"* ]]; then pass "the qmd layer runs install-qmd.sh"; else fail "the qmd layer runs install-qmd.sh (got: $layer)"; fi
printf '#!/usr/bin/env bash\nexit 0\n' > "$TMP/bin/apt-get"; chmod +x "$TMP/bin/apt-get"
mkdir -p "$TMP/lists"
layer="${layer//\/tmp\/install-qmd.sh/$TMP/layer.sh}"; layer="${layer//\/var\/lib\/apt\/lists/$TMP/lists}"
run_layer() {  # $1=INSTALL_QMD $2=the install's status → $rc
  printf 'exit %s\n' "$2" > "$TMP/layer.sh"
  env PATH="$TMP/bin:$PATH" INSTALL_QMD="$1" KEEP_BUILD_TOOLCHAIN=0 bash -euo pipefail -c "$layer" >/dev/null 2>&1; rc=$?
}
if [[ "$layer" == *"$TMP/layer.sh"* && "$layer" != *"/var/lib/apt/"* && "$layer" != *"/tmp/install-qmd.sh"* ]]; then
  run_layer 1 1
  if (( rc != 0 )); then pass "a failed install fails the layer"; else fail "a failed install fails the layer (rc 0)"; fi
  run_layer 1 0
  is "an install that works passes the layer" "$rc" 0
  if [[ ! -e "$TMP/layer.sh" ]]; then pass "and the script is gone from the image"; else fail "and the script is gone from the image"; fi
  run_layer 0 1
  is "qmd=OFF passes the layer without installing" "$rc" 0
else
  fail "the layer's paths could be moved into the scratch directory (got: $layer)"
fi

# The Dockerfile copies it, so a project builds it: it must be a shared file.
# shellcheck source=../shared-files.sh
source "$REPO_DIR/shared-files.sh"
case " ${AI_CONTAINERS_SHARED_FILES[*]} " in
  *" install-qmd.sh "*) pass "install-qmd.sh is a shared file" ;;
  *) fail "install-qmd.sh is not in AI_CONTAINERS_SHARED_FILES" ;;
esac

if (( fails )); then printf '\n%d check(s) failed\n' "$fails"; exit 1; fi
printf '\nAll checks passed.\n'
