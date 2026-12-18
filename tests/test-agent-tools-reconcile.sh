#!/usr/bin/env bash
# Drives agent-tools-reconcile.sh against STUBBED npm/uv/curl/tar/dpkg (no network).
set -uo pipefail
REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
fails=0
pass() { printf 'PASS: %s\n' "$1"; }
fail() { printf 'FAIL: %s\n' "$1"; fails=$((fails+1)); }

bash -n "$REPO_DIR/agent-tools-reconcile.sh" && pass "agent-tools-reconcile.sh bash -n" || fail "agent-tools-reconcile.sh bash -n"

# Create a fake toolchain in $1(bin dir), writing installs into $2(home). NPM_FAIL=1
# makes npm exit 1 (simulate offline). Each fake records to $2/calls.log.
mk_stubs() {
  local bin="$1" home="$2"
  # The reconcile runs in the container, which has util-linux flock; macOS has
  # none, so `flock -n 9` failed and every run announced a wait. Only where the
  # host lacks one, a stand-in that takes the lock at once.
  if ! command -v flock >/dev/null 2>&1; then
    printf '#!/usr/bin/env bash\nexit 0\n' > "$bin/flock"; chmod +x "$bin/flock"
  fi
  cat > "$bin/npm" <<EOF
#!/usr/bin/env bash
echo "npm \$*" >> "$home/calls.log"
[[ "\${NPM_FAIL:-0}" == "1" ]] && exit 1
# Match the package name anywhere in the argv rather than at a fixed position:
# the real invocation is "install -g --prefix <dir> <pkg>", i.e. the package is
# the LAST arg, not \$3 — a fixed-position check would silently stop detecting
# installs the moment --prefix was inserted, hiding a regression instead of
# catching it.
case "\$*" in
  *@anthropic-ai/claude-code*) b=claude ;; *@github/copilot*) b=copilot ;;
  *@openai/codex*) b=codex ;; *@google/gemini-cli*) b=gemini ;; *) b="" ;;
esac
# The registry's latest version (NPM_LATEST), and what an install records, which
# \`npm ls\` reports back; NPM_VIEW_FAIL=1 is an unreachable registry.
# NPM_VIEW_EMPTY=1 is a registry that answers with nothing: status 0, no version.
if [[ "\$1" == "view" ]]; then [[ "\${NPM_VIEW_FAIL:-0}" == 1 ]] && exit 1; [[ "\${NPM_VIEW_EMPTY:-0}" == 1 ]] && exit 0; echo "\${NPM_LATEST:-1.0.0}"; exit 0; fi
if [[ "\$1" == "ls" && -n "\$b" ]]; then
  for a in "\$@"; do [[ "\$a" == @* ]] && pkg="\$a"; done
  [[ -f "$home/.ai-tools/npm/.ver-\$b" ]] && echo "└── \$pkg@\$(cat "$home/.ai-tools/npm/.ver-\$b")"
  exit 0
fi
if [[ "\$1" == "install" && -n "\$b" ]]; then
  install -d "$home/.ai-tools/npm/bin"; printf '#!/bin/sh\n' > "$home/.ai-tools/npm/bin/\$b"; chmod +x "$home/.ai-tools/npm/bin/\$b"
  echo "\${NPM_LATEST:-1.0.0}" > "$home/.ai-tools/npm/.ver-\$b"
fi
exit 0
EOF
  cat > "$bin/uv" <<EOF
#!/usr/bin/env bash
echo "uv \$*" >> "$home/calls.log"
echo "uv-saw-UV_PYTHON_INSTALL_DIR=\${UV_PYTHON_INSTALL_DIR:-}" >> "$home/calls.log"
echo "uv-cwd=\$PWD" >> "$home/calls.log"
echo "uv-saw-UV_HTTP_RETRIES=\${UV_HTTP_RETRIES:-}" >> "$home/calls.log"
echo "uv-saw-UV_LINK_MODE=\${UV_LINK_MODE:-}" >> "$home/calls.log"
# A version asked for by number is missing with UV_PY_MISSING=1: neither the image
# nor the group has the previous minor, so the fallback must download it.
if [[ "\$1 \$2" == "python find" && "\${3:-}" == [0-9]* && "\${UV_PY_MISSING:-0}" == 1 ]]; then exit 2; fi
if [[ "\$1 \$2" == "python find" ]]; then echo "$bin/fakepython"; exit 0; fi
if [[ "\$1 \$2" == "python install" ]]; then [[ "\${UV_PYINST_FAIL:-0}" == 1 ]] && exit 1; exit 0; fi
if [[ "\$1 \$2" == "tool install" ]]; then
  # UV_FAIL=default fails an install that names no --python, as the image's newest
  # Python does when a dependency has no wheel for it yet; UV_FAIL=all fails every one.
  case "\${UV_FAIL:-}" in
    all) exit 1 ;;
    default) [[ " \$* " == *" --python "* ]] || exit 1 ;;
  esac
  # The executable a package provides: graphify's PyPI name is graphifyy.
  case "\$3" in graphifyy) b=graphify ;; *) b="\$3" ;; esac
  d="\${UV_TOOL_BIN_DIR:-$home/.ai-tools/uv/bin}"; install -d "\$d"; printf '#!/bin/sh\n' > "\$d/\$b"; chmod +x "\$d/\$b"
fi
exit 0
EOF
  cat > "$bin/curl" <<EOF
#!/usr/bin/env bash
echo "curl \$*" >> "$home/calls.log"
echo "curl-saw-PATH=\$PATH" >> "$home/calls.log"
for a in "\$@"; do case "\$a" in *releases/latest) echo "https://github.com/vale-cli/vale/releases/tag/v3.0.0"; exit 0;; esac; done
# Claude Code's NATIVE installer is fetched and piped to bash, so this stub must emit a
# SCRIPT on stdout rather than write a file. What it emits mirrors what the real one does
# — a versions dir plus the ~/.local/bin/claude launcher — because the reconcile keys
# install-if-missing on exactly those two paths. CLAUDE_FAIL=1 makes it emit a script that
# exits non-zero, which is how the offline case is exercised without a second stub.
for a in "\$@"; do case "\$a" in *claude.ai/install.sh)
  if [[ "\${CLAUDE_FAIL:-0}" == "1" ]]; then echo 'exit 1'; exit 0; fi
  # CLAUDE_FAIL=cut: the fetch cut off by its bound (curl exits 28) after the first
  # part of the script arrived.
  if [[ "\${CLAUDE_FAIL:-0}" == "cut" ]]; then echo 'touch "\$HOME/partial-ran"'; exit 28; fi
  # CLAUDE_FAIL=stdin: an installer that reads its stdin, as one that prompts would.
  if [[ "\${CLAUDE_FAIL:-0}" == "stdin" ]]; then echo 'read -r -t 2 x && touch "\$HOME/stdin-read"; exit 1'; exit 0; fi
  cat <<'INNER'
install -d "\$HOME/.local/share/claude/versions/9.9.9" "\$HOME/.local/state/claude" "\$HOME/.local/bin"
printf '#!/bin/sh\n' > "\$HOME/.local/bin/claude"; chmod +x "\$HOME/.local/bin/claude"
INNER
  exit 0;; esac; done
# Codex's STANDALONE installer is fetched whole and then run with sh, so this stub
# emits a script that does what the real one does where the reconcile looks: a
# release under \$CODEX_HOME/packages/standalone/releases, \`current\` naming it, and
# the link in ~/.local/bin. CODEX_FAIL=fetch fails the download, CODEX_FAIL=run
# emits a script that exits non-zero, CODEX_FAIL=empty one that exits 0 and
# installs nothing.
for a in "\$@"; do case "\$a" in *chatgpt.com/codex/install.sh)
  case "\${CODEX_FAIL:-}" in fetch) exit 22 ;; run) echo 'exit 1'; exit 0 ;; empty) echo 'exit 0'; exit 0 ;; esac
  cat <<'INNER'
echo "codex-installer-saw CODEX_HOME=\$CODEX_HOME CODEX_NON_INTERACTIVE=\$CODEX_NON_INTERACTIVE PATH=\$PATH" >> "\$HOME/calls.log"
r="\$CODEX_HOME/packages/standalone/releases/9.9.9-x86_64-unknown-linux-musl"
mkdir -p "\$r/bin" "\$HOME/.local/bin"
printf '#!/bin/sh\n' > "\$r/bin/codex"; chmod +x "\$r/bin/codex"
ln -sfn "\$r" "\$CODEX_HOME/packages/standalone/current"
ln -sfn "\$CODEX_HOME/packages/standalone/current/bin/codex" "\$HOME/.local/bin/codex"
INNER
  exit 0;; esac; done
prev=""; for a in "\$@"; do [[ "\$prev" == "-o" ]] && : > "\$a"; prev="\$a"; done
exit 0
EOF
  cat > "$bin/tar" <<EOF
#!/usr/bin/env bash
echo "tar \$*" >> "$home/calls.log"
d=""; prev=""; for a in "\$@"; do [[ "\$prev" == "-C" ]] && d="\$a"; prev="\$a"; done
[[ -n "\$d" ]] && { printf '#!/bin/sh\n' > "\$d/vale"; chmod +x "\$d/vale"; }
exit 0
EOF
  printf '#!/usr/bin/env bash\necho amd64\n' > "$bin/dpkg"
  # The image's default Python, as `uv python find` reports it: 3.15, or FAKEPY_OUT.
  printf '#!/usr/bin/env bash\necho "${FAKEPY_OUT:-3 15}"\n' > "$bin/fakepython"; chmod +x "$bin/fakepython"
  printf '#!/usr/bin/env bash\n[ "$1" = "-m" ] && echo x86_64 || echo Linux\n' > "$bin/uname"
  chmod +x "$bin/npm" "$bin/uv" "$bin/curl" "$bin/tar" "$bin/dpkg" "$bin/uname"
}

# run_case WANT [HOME] [NPM_FAIL] -> echoes the home dir it used (caller inspects & cleans).
run_case() {
  local want="$1" home="${2:-$(mktemp -d)}" npm_fail="${3:-0}"
  local bin; bin="$(mktemp -d)" || { printf 'SCAFFOLD-FAILED: mktemp -d\n'; exit 1; }
  mk_stubs "$bin" "$home"
  PATH="$bin:$PATH" HOME="$home" AI_RUNTIME_TOOLS="$want" NPM_FAIL="$npm_fail" UV_FAIL="${UV_FAIL:-}" \
    CODEX_FAIL="${CODEX_FAIL:-}" UV_PY_MISSING="${UV_PY_MISSING:-0}" UV_PYINST_FAIL="${UV_PYINST_FAIL:-0}" \
    NPM_LATEST="${NPM_LATEST:-1.0.0}" NPM_VIEW_FAIL="${NPM_VIEW_FAIL:-0}" \
    NPM_VIEW_EMPTY="${NPM_VIEW_EMPTY:-0}" FAKEPY_OUT="${FAKEPY_OUT:-3 15}" \
    bash "$REPO_DIR/agent-tools-reconcile.sh" >"$home/out.log" 2>&1
  echo "$?" > "$home/rc"
  rm -rf "$bin"
  printf '%s' "$home"
}

# ── All six install on a fresh home ──
h="$(run_case "claude-code,copilot,codex,gemini,graphify,vale")"
c="$h/calls.log"
# Claude Code installs NATIVELY, never through npm. Both directions are asserted: the
# installer must be fetched, AND no npm install may name the package. Checking only the
# first would still pass if npm were reintroduced alongside, which is the configuration
# that reinstates ~300 MB of dead weight and lets the npm copy shadow the native launcher.
grep -q 'curl .*claude\.ai/install\.sh' "$c" && pass "installs claude-code natively" || fail "installs claude-code natively"
# The installer is told the truth about PATH. It runs from the entrypoint via
# runuser — non-interactive, non-login — so /etc/profile.d/ai-tools.sh has not
# been sourced and ~/.local/bin is absent unless this script puts it there.
# Without it a clean install ends with "Native installation exists but
# ~/.local/bin is not in your PATH", which is false in every shell the user
# actually gets, and is the first thing a new user sees.
grep -q "curl-saw-PATH=.*$h/\.local/bin" "$c" \
  && pass "the native installer sees ~/.local/bin on PATH, so it does not warn about it" \
  || fail "the native installer sees ~/.local/bin on PATH, so it does not warn about it"
! grep -q 'npm install .*@anthropic-ai/claude-code' "$c" && pass "claude-code is NOT installed via npm" || fail "claude-code is NOT installed via npm"
grep -q 'npm install -g --prefix .*@github/copilot' "$c"           && pass "installs copilot"     || fail "installs copilot"
# Codex installs STANDALONE, never through npm, both directions asserted as for Claude
# Code: an npm copy's `codex update` runs a bare `npm install -g` and dies EACCES.
grep -q 'curl .*chatgpt\.com/codex/install\.sh' "$c" && [[ -x "$h/.codex/packages/standalone/current/bin/codex" ]] \
  && pass "installs codex standalone" || fail "installs codex standalone"
! grep -q 'npm .*@openai/codex' "$c" && pass "codex is NOT installed via npm" || fail "codex is NOT installed via npm"
# Into the group-mounted Codex home, non-interactively, told that ~/.local/bin is on
# PATH (it otherwise appends a PATH line to a profile).
grep -q "codex-installer-saw CODEX_HOME=$h/\.codex CODEX_NON_INTERACTIVE=1 PATH=$h/\.local/bin:" "$c" \
  && pass "the codex installer runs non-interactively into ~/.codex, with ~/.local/bin on PATH" \
  || fail "the codex installer's environment ($(grep codex-installer-saw "$c"))"
grep -q 'npm install -g --prefix .*@google/gemini-cli' "$c"        && pass "installs gemini"      || fail "installs gemini"
grep -q 'uv tool install graphifyy' "$c"                && pass "installs graphify"    || fail "installs graphify"
grep -q 'tar ' "$c"                                     && pass "installs vale (tar)"  || fail "installs vale (tar)"
{ grep -q 'vale_.*_Linux_64-bit\.tar\.gz' "$c" && ! grep -q 'Linux_amd64' "$c"; } \
  && pass "vale downloads the correct GoReleaser arch asset (64-bit on x86_64)" \
  || fail "vale downloads the correct GoReleaser arch asset (64-bit on x86_64)"
[[ -x "$h/.ai-tools/bin/vale" ]] && pass "vale binary lands at .ai-tools/bin/vale" || fail "vale binary lands at .ai-tools/bin/vale"
# The native installer owns ~/.local/bin/claude. It must be a REAL executable, not a
# symlink into the npm prefix — a symlink here would mean the leftover-npm fallback fired
# and shadowed the native install, which is the one that can self-update.
[[ -x "$h/.local/bin/claude" ]] && pass "claude launcher present at ~/.local/bin/claude" || fail "claude launcher present at ~/.local/bin/claude"
[[ ! -L "$h/.local/bin/claude" ]] && pass "claude launcher is the native one, not an npm symlink" || fail "claude launcher is the native one, not an npm symlink"
[[ -d "$h/.local/share/claude" ]] && pass "native install dir ~/.local/share/claude created" || fail "native install dir ~/.local/share/claude created"
[[ -f "$h/.ai-tools/.reconcile.lock" ]] && pass "reconcile lock file created" || fail "reconcile lock file created"
# Every install succeeded, so nothing may say it failed: a FAILED line on success
# reads as a broken container on every start (install_npm's and Vale's tar's).
! grep -q 'FAILED' "$h/out.log" && pass "a clean install of every tool logs no FAILED" \
  || fail "a clean install logged FAILED ($(grep FAILED "$h/out.log" | tr '\n' ';'))"
# Nobody else holds the lock, so the reconcile must not say it is waiting for one.
! grep -q 'another container in this group is installing' "$h/out.log" \
  && pass "an uncontended lock is taken without announcing a wait" \
  || fail "an uncontended lock announced a wait"

# Bug 1: every npm install must target ~/.ai-tools/npm via an explicit --prefix flag,
# NOT a baked ~/.npmrc — a baked prefix makes nvm's nvm_die_on_prefix fail `nvm use
# <version>` outright (see agent-tools-reconcile.sh / AGENTS.md "Agent-tier tools").
# TWO, not four: claude-code left the npm set when it moved to the native installer,
# and codex when it moved to the standalone one.
# The number is asserted rather than a mere ">0" because the failure this guards against
# is an EXTRA npm call reappearing, not a missing one.
n_prefix_calls="$(grep -cE -- '--prefix[[:space:]]+[^[:space:]]*/\.ai-tools/npm([[:space:]]|$)' "$c")"
[[ "$n_prefix_calls" -eq 2 ]] && pass "both npm installs pass --prefix .../.ai-tools/npm explicitly ($n_prefix_calls)" \
  || fail "both npm installs pass --prefix .../.ai-tools/npm explicitly (got $n_prefix_calls, want 2)"
rm -rf "$h"

# ── Idempotent for the install-if-missing tools ──
# claude-code (native, self-updates), copilot (self-updates), graphify (uv tool
# upgrade) and vale (never refreshed) are install-if-missing, so a second run on
# the same home must not re-fetch them.
h="$(mktemp -d)" || { printf 'SCAFFOLD-FAILED: mktemp -d\n'; exit 1; }; run_case "claude-code,copilot,graphify,vale" "$h" >/dev/null; : > "$h/calls.log"; run_case "claude-code,copilot,graphify,vale" "$h" >/dev/null
{ ! grep -q 'claude\.ai/install\.sh' "$h/calls.log" \
  && ! grep -q '@github/copilot' "$h/calls.log" \
  && ! grep -q 'uv tool install' "$h/calls.log"; } \
  && pass "idempotent: install-if-missing tools not reinstalled" || fail "idempotent: install-if-missing tools not reinstalled"
rm -rf "$h"

# An install that fails says so, naming the package (install_npm, not update_npm).
h="$(run_case "copilot" "" 1)"
grep -q 'FAILED: npm install -g --prefix .* @github/copilot' "$h/out.log" \
  && pass "a failed copilot install logs FAILED naming the package" \
  || fail "a failed copilot install logged no FAILED ($(tr '\n' ';' < "$h/out.log"))"
rm -rf "$h"

# ── mkdocs: installed WITH mkdocs-material, once ──
# /docs-init scaffolds a site whose only requirement is mkdocs-material, and a
# uv tool's environment holds only what it was installed with — so a bare
# `uv tool install mkdocs` gives an mkdocs that cannot build that site.
h="$(run_case "mkdocs")"
grep -qx 'uv tool install mkdocs --with mkdocs-material --no-managed-python' "$h/calls.log" \
  && pass "installs mkdocs with mkdocs-material in its environment" \
  || fail "installs mkdocs with mkdocs-material in its environment (calls: $(grep '^uv' "$h/calls.log" | tr '\n' ';'))"
[[ -x "$h/.ai-tools/uv/bin/mkdocs" ]] && pass "mkdocs lands at .ai-tools/uv/bin/mkdocs" || fail "mkdocs lands at .ai-tools/uv/bin/mkdocs"
: > "$h/calls.log"; run_case "mkdocs" "$h" >/dev/null
! grep -q 'uv tool install' "$h/calls.log" && pass "idempotent: mkdocs not reinstalled" || fail "idempotent: mkdocs not reinstalled"
rm -rf "$h"
h="$(run_case "graphify")"
! grep -q 'mkdocs' "$h/calls.log" && pass "mkdocs not installed when not enabled" || fail "mkdocs not installed when not enabled"
rm -rf "$h"

# ── A dependency with no wheel for the image's Python: one retry, previous minor ──
# The image takes pyenv's newest CPython, weeks ahead of the wheels some packages
# publish, and has no C compiler. 2026-10-10: Python 3.15.0 arrived, graphify pins
# tree-sitter<0.26, tree-sitter shipped wheels to 3.14 only, and the install died
# building it from source ("No such file or directory: 'gcc'").
h="$(mktemp -d)" || { printf 'SCAFFOLD-FAILED: mktemp -d\n'; exit 1; }
UV_FAIL=default run_case "graphify,mkdocs" "$h" >/dev/null
grep -qx 'uv tool install graphifyy --no-managed-python' "$h/calls.log" \
  && pass "the first attempt uses the image's own Python, never a managed one" \
  || fail "the first attempt uses the image's own Python, never a managed one"
grep -qx 'uv tool install graphifyy --python 3.14' "$h/calls.log" \
  && pass "a failed uv tool install is retried on the previous Python minor (3.15 → 3.14)" \
  || fail "a failed uv tool install is retried on the previous Python minor (calls: $(grep '^uv tool' "$h/calls.log" | tr '\n' ';'))"
grep -qx 'uv tool install mkdocs --with mkdocs-material --python 3.14' "$h/calls.log" \
  && pass "the retry keeps the tool's own install arguments" \
  || fail "the retry keeps the tool's own install arguments"
[[ -x "$h/.ai-tools/uv/bin/graphify" ]] && pass "the retry installs the tool" || fail "the retry installs the tool"
! grep -q 'FAILED' "$h/out.log" && pass "no FAILED when the retry succeeds" || fail "no FAILED when the retry succeeds"
# A tool's environment links to its interpreter: a managed Python kept in the
# container layer would vanish on restart and take the tool with it.
grep -qx "uv-saw-UV_PYTHON_INSTALL_DIR=$h/.ai-tools/uv/python" "$h/calls.log" \
  && pass "uv-managed Pythons go in the group's tool home" \
  || fail "uv-managed Pythons go in the group's tool home"
rm -rf "$h"
h="$(run_case "graphify")"
! grep -q -- '--python ' "$h/calls.log" && pass "no retry when the image's Python works" || fail "no retry when the image's Python works"
rm -rf "$h"
# The previous minor, where neither the image nor the group has it, comes from
# GitHub, and uv's default 3 retries gave up in ~10 s during an outage of a few
# minutes (the nightly of 2026-11-08). That download runs on its own, retried
# for ~3 min; the tool install keeps uv's default retries.
retries_of() { grep -A3 -x "uv $2" "$1/calls.log" | sed -n 's/^uv-saw-UV_HTTP_RETRIES=//p' | head -1; }
h="$(UV_PY_MISSING=1 UV_FAIL=default run_case "graphify")"
{ grep -qx 'uv python install 3.14' "$h/calls.log" && [[ "$(retries_of "$h" 'python install 3.14')" == 12 ]]; } \
  && pass "a previous minor the image lacks is downloaded on its own, retried 12 times" \
  || fail "previous minor download (calls: $(grep -E '^uv (python|tool)|RETRIES' "$h/calls.log" | tr '\n' ';'))"
{ [[ "$(retries_of "$h" 'tool install graphifyy --python 3.14')" == "" ]] && [[ -x "$h/.ai-tools/uv/bin/graphify" ]]; } \
  && pass "  … and the tool install keeps uv's default retries, and installs" \
  || fail "  … tool install retries '$(retries_of "$h" 'tool install graphifyy --python 3.14')'"
rm -rf "$h"
h="$(UV_FAIL=default run_case "graphify")"
! grep -q '^uv python install' "$h/calls.log" \
  && pass "a previous minor the image has is not downloaded" \
  || fail "a previous minor the image has was downloaded"
rm -rf "$h"
h="$(UV_HTTP_RETRIES=5 UV_PY_MISSING=1 UV_FAIL=default run_case "graphify")"
[[ "$(retries_of "$h" 'python install 3.14')" == 5 ]] \
  && pass "a UV_HTTP_RETRIES of the user's wins for that download" \
  || fail "the user's UV_HTTP_RETRIES was replaced ('$(retries_of "$h" 'python install 3.14')')"
rm -rf "$h"
# The cache is in the container layer and the tools in the group's bind mount, so
# uv could only copy, and warned on every install that it could not hardlink.
# Every uv call the fallback makes is asked for a copy; a user's value wins.
link_modes() { sed -n 's/^uv-saw-UV_LINK_MODE=//p' "$1/calls.log" | sort -u | tr '\n' ' '; }
h="$(unset UV_LINK_MODE; UV_PY_MISSING=1 UV_FAIL=default run_case "graphify")"
{ [[ "$(link_modes "$h")" == "copy " ]] && [[ "$(grep -c '^uv-saw-UV_LINK_MODE=' "$h/calls.log")" -ge 3 ]]; } \
  && pass "every uv call is asked to copy, not hardlink (no cross-filesystem warning)" \
  || fail "uv link modes seen: '$(link_modes "$h")'"
rm -rf "$h"
h="$(UV_LINK_MODE=symlink run_case "graphify")"
[[ "$(link_modes "$h")" == "symlink " ]] \
  && pass "a UV_LINK_MODE of the user's wins" \
  || fail "the user's UV_LINK_MODE was replaced ('$(link_modes "$h")')"
rm -rf "$h"
h="$(UV_PYINST_FAIL=1 UV_PY_MISSING=1 UV_FAIL=default run_case "graphify")"
{ grep -q 'could not download Python 3.14' "$h/out.log" && grep -qx 'uv tool install graphifyy --python 3.14' "$h/calls.log" \
  && [[ "$(cat "$h/rc")" == 0 ]]; } \
  && pass "a failed download is named, the install still tried, and the start goes on" \
  || fail "failed download (rc=$(cat "$h/rc"); out: $(tr '\n' ';' < "$h/out.log"))"
rm -rf "$h"
# The retry needs a version to step back from: a probe that reports no numeric
# major, or a minor of 0 (no previous minor), means no retry and a FAILED line,
# never `--python junk.14` or `--python 3.-1`.
for pyout in "junk 15" "3 0"; do
  h="$(FAKEPY_OUT="$pyout" UV_FAIL=default run_case "graphify")"
  { ! grep -q -- '--python ' "$h/calls.log" && grep -q 'FAILED: uv tool install graphifyy' "$h/out.log"; } \
    && pass "no retry when the image's Python reports '$pyout'" \
    || fail "a retry was attempted when the image's Python reports '$pyout' ($(grep '^uv tool' "$h/calls.log" | tr '\n' ';'))"
  rm -rf "$h"
done
# RT-3: a uv tool's environment links to the interpreter it was installed with,
# behind pyenv's shim (/opt/pyenv/versions/3.15.0/bin/python3). ~/.ai-tools
# outlives the image, so after a rebuild onto 3.15.1 that link dangles, while
# the entry point in uv/bin is still an executable file: "already present" for
# ever, and `graphify` dies with "bad interpreter" (bugs review RT-3).
h="$(mktemp -d)" || { printf 'SCAFFOLD-FAILED: mktemp -d\n'; exit 1; }
install -d "$h/.ai-tools/uv/graphifyy/bin" "$h/.ai-tools/uv/bin"
ln -s "$h/gone/versions/3.15.0/bin/python3" "$h/.ai-tools/uv/graphifyy/bin/python"
printf '#!%s\n' "$h/.ai-tools/uv/graphifyy/bin/python" > "$h/.ai-tools/uv/graphifyy/bin/graphify"
chmod +x "$h/.ai-tools/uv/graphifyy/bin/graphify"
ln -s ../graphifyy/bin/graphify "$h/.ai-tools/uv/bin/graphify"
run_case "graphify" "$h" >/dev/null
grep -qx 'uv tool install graphifyy --no-managed-python --reinstall' "$h/calls.log" \
  && pass "a uv tool whose interpreter is gone is reinstalled" \
  || fail "a uv tool whose interpreter is gone is not repaired (calls: $(grep '^uv tool' "$h/calls.log" | tr '\n' ';'); out: $(tr '\n' ';' < "$h/out.log"))"
rm -rf "$h"
# RT-4: the reconcile runs in the entrypoint's working directory, the project,
# and uv honours a .python-version, a .venv and a uv.toml there: the fallback's
# `uv python find` read the project's Python, not the image's, and failed
# outright on a version the image lacks (bugs review RT-4).
h="$(mktemp -d)" || { printf 'SCAFFOLD-FAILED: mktemp -d\n'; exit 1; }
proj="$(mktemp -d)"; echo 3.12 > "$proj/.python-version"
(cd "$proj" && UV_FAIL=default run_case "graphify" "$h" >/dev/null)
grep -q '^uv-cwd=' "$h/calls.log" && ! grep -q '^uv-cwd=[^/]\|^uv-cwd=/.' "$h/calls.log" \
  && pass "uv runs from /, never from the project's directory" \
  || fail "uv ran in the project's directory ($(grep '^uv-cwd' "$h/calls.log" | sort -u | tr '\n' ';'))"
rm -rf "$h" "$proj"
h="$(mktemp -d)" || { printf 'SCAFFOLD-FAILED: mktemp -d\n'; exit 1; }
UV_FAIL=all run_case "graphify,vale" "$h" >/dev/null
{ grep -q 'FAILED: uv tool install graphifyy' "$h/out.log" && [[ -x "$h/.ai-tools/bin/vale" ]]; } \
  && pass "a failed retry is logged and non-fatal; other tools proceed" \
  || fail "a failed retry is logged and non-fatal; other tools proceed"
rm -rf "$h"

# ── A FRESH CONTAINER over a WARM GROUP: the case the block above cannot see ──
# The idempotency check above runs twice against the SAME home, so
# ~/.local/bin/claude survives between the two runs and the presence check is
# satisfied by a path that, in a real container, does not persist at all.
#
# Reality: ~/.local/share/claude is group-mounted and warm; ~/.local/bin lives
# in the container's writable layer and is EMPTY on every start. Keying the
# check on the launcher therefore re-ran `curl … install.sh | bash` on every
# single start — a network dependency at container start even in restricted
# mode, and a silent move of the whole group onto a new "stable" whenever
# upstream published one. Observed on a real start (2026-08-23) before this
# fixture existed to catch it.
h="$(mktemp -d)" || { printf 'SCAFFOLD-FAILED: mktemp -d\n'; exit 1; }
install -d "$h/.local/share/claude/versions/9.9.9" "$h/.local/state/claude"   # warm, mounted
# and NO $h/.local/bin/claude — that is the whole point
run_case "claude-code" "$h" >/dev/null
if grep -q 'claude\.ai/install\.sh' "$h/calls.log"; then
  fail "a fresh container over a warm group does not re-run the installer"
else
  pass "a fresh container over a warm group does not re-run the installer"
fi
# …and it still ends up usable: the launcher is rebuilt locally, pointing at the
# version that persisted, without fetching anything.
if [[ -L "$h/.local/bin/claude" && "$(readlink "$h/.local/bin/claude")" == "$h/.local/share/claude/versions/9.9.9" ]]; then
  pass "the ephemeral launcher is rebuilt from the version that persisted"
else
  fail "the ephemeral launcher is rebuilt from the version that persisted (got: $(readlink "$h/.local/bin/claude" 2>/dev/null || echo none))"
fi
# Version ORDER matters: a plain lexicographic pick puts 2.1.99 above 2.1.241.
install -d "$h/.local/share/claude/versions/9.9.100"
rm -f "$h/.local/bin/claude"; : > "$h/calls.log"
run_case "claude-code" "$h" >/dev/null
[[ "$(readlink "$h/.local/bin/claude" 2>/dev/null)" == "$h/.local/share/claude/versions/9.9.100" ]] \
  && pass "the newest version wins by VERSION order, not string order" \
  || fail "the newest version wins by VERSION order, not string order (got: $(readlink "$h/.local/bin/claude" 2>/dev/null || echo none))"
# An interrupted `claude update` leaves its partial download beside the versions,
# executable and named <v>.tmp.<pid>.<ts>.<n> — which sort -V ranks ABOVE every
# real version. Linking it made claude die with "… is truncated. Part of its
# embedded program is missing." Observed on a real group, 2026-11-03.
printf '#!/bin/sh\n' > "$h/.local/share/claude/versions/9.9.100.tmp.298.1793196190258.1"
chmod +x "$h/.local/share/claude/versions/9.9.100.tmp.298.1793196190258.1"
rm -f "$h/.local/bin/claude"; : > "$h/calls.log"
run_case "claude-code" "$h" >/dev/null
[[ "$(readlink "$h/.local/bin/claude" 2>/dev/null)" == "$h/.local/share/claude/versions/9.9.100" ]] \
  && pass "a leftover partial download (<v>.tmp.*) is never linked as the launcher" \
  || fail "a leftover partial download (<v>.tmp.*) is never linked as the launcher (got: $(readlink "$h/.local/bin/claude" 2>/dev/null || echo none))"
# Strict X.Y.Z: names with fewer or more dotted parts sort above 9.9.100 too.
for name in 10 9.9.100.1; do
  printf '#!/bin/sh\n' > "$h/.local/share/claude/versions/$name"; chmod +x "$h/.local/share/claude/versions/$name"
done
rm -f "$h/.local/bin/claude"; : > "$h/calls.log"
run_case "claude-code" "$h" >/dev/null
[[ "$(readlink "$h/.local/bin/claude" 2>/dev/null)" == "$h/.local/share/claude/versions/9.9.100" ]] \
  && pass "a non-X.Y.Z entry (10, 9.9.100.1) is never linked as the launcher" \
  || fail "a non-X.Y.Z entry (10, 9.9.100.1) is never linked as the launcher (got: $(readlink "$h/.local/bin/claude" 2>/dev/null || echo none))"
rm -rf "$h"
# …nor counted as a native install, which would keep the leftover npm Claude
# from being used when the partial is the only thing in versions/.
h="$(mktemp -d)" || { printf 'SCAFFOLD-FAILED: mktemp -d\n'; exit 1; }
install -d "$h/.local/share/claude/versions" "$h/.local/state/claude" "$h/.ai-tools/npm/bin"
printf '#!/bin/sh\n' > "$h/.local/share/claude/versions/2.1.0.tmp.1.2.1"; chmod +x "$h/.local/share/claude/versions/2.1.0.tmp.1.2.1"
printf '#!/bin/sh\n' > "$h/.ai-tools/npm/bin/claude"; chmod +x "$h/.ai-tools/npm/bin/claude"
bin="$(mktemp -d)"; mk_stubs "$bin" "$h"
PATH="$bin:$PATH" HOME="$h" AI_RUNTIME_TOOLS="claude-code" CLAUDE_FAIL=1 \
  bash "$REPO_DIR/agent-tools-reconcile.sh" >"$h/out.log" 2>&1
rm -rf "$bin"
[[ "$(readlink "$h/.local/bin/claude" 2>/dev/null)" == "$h/.ai-tools/npm/bin/claude" ]] \
  && pass "a partial download alone does not count as a native install" \
  || fail "a partial download alone does not count as a native install (got: $(readlink "$h/.local/bin/claude" 2>/dev/null || echo none))"
rm -rf "$h"
# A fetch cut off by its bound runs nothing of what arrived: piped into bash, the
# part that had arrived ran (the review of the BLD-12 fix).
h="$(mktemp -d)" || { printf 'SCAFFOLD-FAILED: mktemp -d\n'; exit 1; }
bin="$(mktemp -d)"; mk_stubs "$bin" "$h"
PATH="$bin:$PATH" HOME="$h" AI_RUNTIME_TOOLS="claude-code" CLAUDE_FAIL=cut \
  bash "$REPO_DIR/agent-tools-reconcile.sh" >"$h/out.log" 2>&1
rm -rf "$bin"
[[ ! -e "$h/partial-ran" ]] && grep -q 'FAILED: native Claude Code install (skipped)' "$h/out.log" \
  && pass "a Claude Code installer fetch cut off by its bound runs nothing (BLD-12)" \
  || fail "a cut-off installer fetch (ran: $([[ -e "$h/partial-ran" ]] && echo yes || echo no); out: $(tr '\n' ' ' < "$h/out.log" | cut -c1-200))"
rm -rf "$h"
# … and the installer it runs reads /dev/null, as it did from the pipe: not the
# start's own stdin, a terminal under docker run -it (the review of the fix).
h="$(mktemp -d)" || { printf 'SCAFFOLD-FAILED: mktemp -d\n'; exit 1; }
bin="$(mktemp -d)"; mk_stubs "$bin" "$h"
PATH="$bin:$PATH" HOME="$h" AI_RUNTIME_TOOLS="claude-code" CLAUDE_FAIL=stdin \
  bash "$REPO_DIR/agent-tools-reconcile.sh" >"$h/out.log" 2>&1 <<<"a line for whoever reads it"
rm -rf "$bin"
[[ ! -e "$h/stdin-read" ]] \
  && pass "the Claude Code installer reads /dev/null, not the start's stdin (BLD-12)" \
  || fail "the Claude Code installer read the start's stdin"
rm -rf "$h"
# Strict X.Y.Z: an entry with fewer or more dotted parts is not a version either,
# neither as the launcher nor as proof of a native install.
for name in 2 2.1 2.1.0.1; do
  h="$(mktemp -d)" || { printf 'SCAFFOLD-FAILED: mktemp -d\n'; exit 1; }
  install -d "$h/.local/share/claude/versions" "$h/.local/state/claude" "$h/.ai-tools/npm/bin"
  printf '#!/bin/sh\n' > "$h/.local/share/claude/versions/$name"; chmod +x "$h/.local/share/claude/versions/$name"
  printf '#!/bin/sh\n' > "$h/.ai-tools/npm/bin/claude"; chmod +x "$h/.ai-tools/npm/bin/claude"
  bin="$(mktemp -d)"; mk_stubs "$bin" "$h"
  PATH="$bin:$PATH" HOME="$h" AI_RUNTIME_TOOLS="claude-code" CLAUDE_FAIL=1 \
    bash "$REPO_DIR/agent-tools-reconcile.sh" >"$h/out.log" 2>&1
  rm -rf "$bin"
  [[ "$(readlink "$h/.local/bin/claude" 2>/dev/null)" == "$h/.ai-tools/npm/bin/claude" ]] \
    && pass "a non-X.Y.Z entry ('$name') is not a native install" \
    || fail "a non-X.Y.Z entry ('$name') is not a native install (got: $(readlink "$h/.local/bin/claude" 2>/dev/null || echo none))"
  rm -rf "$h"
done
# An EMPTY versions directory (sandbox.sh makes and mounts its parent) holds no
# version: the glob comes back literal, and that must not count as installed.
h="$(mktemp -d)" || { printf 'SCAFFOLD-FAILED: mktemp -d\n'; exit 1; }
install -d "$h/.local/share/claude/versions" "$h/.local/state/claude"
run_case "claude-code" "$h" >/dev/null
{ grep -q 'claude\.ai/install\.sh' "$h/calls.log" && [[ ! -L "$h/.local/bin/claude" ]]; } \
  && pass "an empty versions directory runs the native installer" \
  || fail "an empty versions directory counted as installed (launcher: $(readlink "$h/.local/bin/claude" 2>/dev/null || echo none))"
rm -rf "$h"

# ── A standalone codex is install-if-missing: `codex update` keeps it current ──
h="$(mktemp -d)" || { printf 'SCAFFOLD-FAILED: mktemp -d\n'; exit 1; }; run_case "codex" "$h" >/dev/null; : > "$h/calls.log"
NPM_LATEST=1.1.0 run_case "codex" "$h" >/dev/null
{ ! grep -q 'chatgpt\.com/codex' "$h/calls.log" && ! grep -q '^npm' "$h/calls.log" \
  && grep -q 'codex already present (standalone, 9\.9\.9)' "$h/out.log"; } \
  && pass "an installed standalone codex is not reinstalled, and named with its version" \
  || fail "an installed standalone codex was reinstalled or not named ($(tr '\n' ';' < "$h/out.log"))"
rm -rf "$h"
# Each way the install can fail is FAILED, and non-fatal: a download that fails, an
# installer that fails, and one that exits 0 having installed nothing.
for f in fetch run empty; do
  h="$(CODEX_FAIL=$f run_case "codex,graphify")"
  { grep -q 'FAILED: standalone Codex install' "$h/out.log" && grep -q 'uv tool install graphifyy' "$h/calls.log" \
    && [[ "$(cat "$h/rc")" == 0 ]]; } \
    && pass "a codex install that fails ($f) is FAILED, non-fatal; other tools proceed" \
    || fail "a codex install that fails ($f): $(tr '\n' ';' < "$h/out.log")"
  rm -rf "$h"
done
# A group provisioned before this change keeps its npm Codex until the standalone
# install succeeds, and says so; one without an npm Codex does not claim one.
h="$(mktemp -d)" || { printf 'SCAFFOLD-FAILED: mktemp -d\n'; exit 1; }
install -d "$h/.ai-tools/npm/bin"; printf '#!/bin/sh\n' > "$h/.ai-tools/npm/bin/codex"; chmod +x "$h/.ai-tools/npm/bin/codex"
CODEX_FAIL=fetch run_case "codex" "$h" >/dev/null
grep -q "using the npm Codex in $h/\.ai-tools/npm/bin until the standalone install succeeds" "$h/out.log" \
  && pass "a failed standalone install names the npm Codex still in use" \
  || fail "a failed standalone install does not name the npm Codex ($(tr '\n' ';' < "$h/out.log"))"
rm -rf "$h"
h="$(CODEX_FAIL=fetch run_case "codex")"
! grep -q 'using the npm Codex' "$h/out.log" && pass "no npm Codex, none claimed" || fail "an npm Codex claimed where there is none"
rm -rf "$h"

# ── gemini is kept at the registry's LATEST version ──
# It cannot update itself in this environment — its auto-update runs a bare `npm install
# -g`, the command that dies EACCES 243 on nvm's root-owned prefix — so the reconcile is
# what keeps it current. A newer published version MUST be installed; if this ever
# stops, it has silently frozen at whatever version the group first saw.
h="$(mktemp -d)" || { printf 'SCAFFOLD-FAILED: mktemp -d\n'; exit 1; }; run_case "codex,gemini" "$h" >/dev/null; : > "$h/calls.log"
NPM_LATEST=1.1.0 run_case "codex,gemini" "$h" >/dev/null
{ ! grep -q 'npm .*@openai/codex' "$h/calls.log" \
  && grep -q 'npm install -g --prefix .*@google/gemini-cli' "$h/calls.log"; } \
  && pass "gemini is updated when a newer version is published (codex is not, through npm)" || fail "gemini is not updated to a newer version, or codex is through npm"
# RT-7: …but not re-extracted in place when already current: a sibling container in
# the group may be running the package that a reinstall rewrites under it (bugs
# review RT-7), and it cost ~7 s per start.
: > "$h/calls.log"; NPM_LATEST=1.1.0 run_case "codex,gemini" "$h" >/dev/null
! grep -q 'npm install' "$h/calls.log" && pass "a current gemini is not reinstalled" \
  || fail "a current gemini is reinstalled ($(grep '^npm' "$h/calls.log" | tr '\n' ';'))"
# An unreachable registry keeps what is installed, rather than failing a reinstall.
: > "$h/calls.log"; NPM_VIEW_FAIL=1 run_case "codex,gemini" "$h" >/dev/null
{ ! grep -q 'npm install' "$h/calls.log" && ! grep -q 'FAILED' "$h/out.log"; } \
  && pass "an unreachable registry keeps the installed gemini" \
  || fail "an unreachable registry reinstalled or failed ($(tr '\n' ';' < "$h/out.log"))"
# A registry that answers with no version is as good as unreachable: keep what is
# installed rather than reinstall against an empty "latest".
: > "$h/calls.log"; NPM_VIEW_EMPTY=1 run_case "codex,gemini" "$h" >/dev/null
{ ! grep -q 'npm install' "$h/calls.log" && grep -q 'gemini: the registry cannot be reached; keeping 1.1.0' "$h/out.log"; } \
  && pass "a registry that reports no version keeps the installed gemini" \
  || fail "a registry that reports no version reinstalled ($(tr '\n' ';' < "$h/out.log"))"
rm -rf "$h"

# ── A group still carrying the pre-native npm Claude keeps working ──
# Those groups exist (~300 MB under ~/.ai-tools/npm) and are deliberately not deleted, so
# the fallback must fire ONLY when no native install is present. sandbox.sh makes
# and mounts ~/.local/share/claude (and .local/state/claude) for every named group
# with claude-code on, so "absent" means no version in it, never no directory: a
# test without the directory modelled a state that cannot occur (bugs review RT-5).
h="$(mktemp -d)" || { printf 'SCAFFOLD-FAILED: mktemp -d\n'; exit 1; }
install -d "$h/.local/share/claude" "$h/.local/state/claude"
install -d "$h/.ai-tools/npm/bin"; printf '#!/bin/sh\n' > "$h/.ai-tools/npm/bin/claude"; chmod +x "$h/.ai-tools/npm/bin/claude"
bin="$(mktemp -d)"; mk_stubs "$bin" "$h"
PATH="$bin:$PATH" HOME="$h" AI_RUNTIME_TOOLS="claude-code" CLAUDE_FAIL=1 \
  bash "$REPO_DIR/agent-tools-reconcile.sh" >"$h/out.log" 2>&1
rm -rf "$bin"
{ [[ -L "$h/.local/bin/claude" ]] && [[ "$(readlink "$h/.local/bin/claude")" == "$h/.ai-tools/npm/bin/claude" ]]; } \
  && pass "leftover npm claude is used when the native install is absent" || fail "leftover npm claude is used when the native install is absent"
rm -rf "$h"
# …and with an EMPTY versions directory, which holds no native install either.
h="$(mktemp -d)" || { printf 'SCAFFOLD-FAILED: mktemp -d\n'; exit 1; }
install -d "$h/.local/share/claude/versions" "$h/.local/state/claude"
install -d "$h/.ai-tools/npm/bin"; printf '#!/bin/sh\n' > "$h/.ai-tools/npm/bin/claude"; chmod +x "$h/.ai-tools/npm/bin/claude"
bin="$(mktemp -d)"; mk_stubs "$bin" "$h"
PATH="$bin:$PATH" HOME="$h" AI_RUNTIME_TOOLS="claude-code" CLAUDE_FAIL=1 \
  bash "$REPO_DIR/agent-tools-reconcile.sh" >"$h/out.log" 2>&1
rm -rf "$bin"
[[ "$(readlink "$h/.local/bin/claude" 2>/dev/null)" == "$h/.ai-tools/npm/bin/claude" ]] \
  && pass "leftover npm claude is used when the versions directory is empty" \
  || fail "an empty versions directory counted as a native install (launcher: $(readlink "$h/.local/bin/claude" 2>/dev/null || echo none))"
rm -rf "$h"
# …and never once a native version is there, whatever else the directory holds.
h="$(mktemp -d)" || { printf 'SCAFFOLD-FAILED: mktemp -d\n'; exit 1; }
install -d "$h/.local/share/claude/versions" "$h/.local/state/claude" "$h/.ai-tools/npm/bin"
printf '#!/bin/sh\n' > "$h/.local/share/claude/versions/2.1.0"; chmod +x "$h/.local/share/claude/versions/2.1.0"
printf '#!/bin/sh\n' > "$h/.ai-tools/npm/bin/claude"; chmod +x "$h/.ai-tools/npm/bin/claude"
bin="$(mktemp -d)"; mk_stubs "$bin" "$h"
PATH="$bin:$PATH" HOME="$h" AI_RUNTIME_TOOLS="claude-code" CLAUDE_FAIL=1 \
  bash "$REPO_DIR/agent-tools-reconcile.sh" >"$h/out.log" 2>&1
rm -rf "$bin"
[[ "$(readlink "$h/.local/bin/claude" 2>/dev/null)" != "$h/.ai-tools/npm/bin/claude" ]] && ! grep -q 'leftover npm Claude' "$h/out.log" \
  && pass "leftover npm claude is NOT used once a native version exists" \
  || fail "leftover npm claude shadows the native install ($(readlink "$h/.local/bin/claude"))"
rm -rf "$h"

# ── ...but NOT when claude-code is OFF: the npm copy is in the GROUP's tool home, so a
# project that did not enable Claude must not pick it up because a sibling project did.
h="$(mktemp -d)" || { printf 'SCAFFOLD-FAILED: mktemp -d\n'; exit 1; }
install -d "$h/.ai-tools/npm/bin"; printf '#!/bin/sh\n' > "$h/.ai-tools/npm/bin/claude"; chmod +x "$h/.ai-tools/npm/bin/claude"
bin="$(mktemp -d)"; mk_stubs "$bin" "$h"
PATH="$bin:$PATH" HOME="$h" AI_RUNTIME_TOOLS="codex" \
  bash "$REPO_DIR/agent-tools-reconcile.sh" >"$h/out.log" 2>&1
rm -rf "$bin"
[[ ! -e "$h/.local/bin/claude" && ! -L "$h/.local/bin/claude" ]] \
  && pass "leftover npm claude is NOT linked when claude-code is off" || fail "leftover npm claude is NOT linked when claude-code is off"
rm -rf "$h"

# ── Empty AI_RUNTIME_TOOLS → no-op ──
h="$(run_case "")"; { [[ ! -s "$h/calls.log" ]] && [[ "$(cat "$h/rc")" == 0 ]]; } && pass "empty AI_RUNTIME_TOOLS is a no-op, exit 0" || fail "empty AI_RUNTIME_TOOLS is a no-op, exit 0 (rc $(cat "$h/rc"))"; rm -rf "$h"

# ── Selective: only codex requested → only codex installed ──
h="$(run_case "codex")"; { grep -q 'chatgpt\.com/codex/install\.sh' "$h/calls.log" && ! grep -q '@google/gemini-cli' "$h/calls.log"; } && pass "installs only requested tools" || fail "installs only requested tools"; rm -rf "$h"

# ── Offline npm: FAILED logged, non-fatal, other tools still attempted ──
# Driven through gemini: claude-code and codex no longer touch npm, so NPM_FAIL would
# not reach them and this case would assert nothing while still reporting a pass.
h="$(run_case "gemini,graphify" "" 1)"
{ grep -q 'FAILED: npm install' "$h/out.log" && grep -q 'uv tool install graphifyy' "$h/calls.log"; } && pass "npm failure is non-fatal; other tools proceed" || fail "npm failure is non-fatal; other tools proceed"; rm -rf "$h"

# ── Offline native installer: FAILED logged, non-fatal, other tools still attempted ──
# The claude-code equivalent of the case above. Without it, a broken native install would
# be the one failure path with no coverage.
h="$(mktemp -d)" || { printf 'SCAFFOLD-FAILED: mktemp -d\n'; exit 1; }
bin="$(mktemp -d)"; mk_stubs "$bin" "$h"
PATH="$bin:$PATH" HOME="$h" AI_RUNTIME_TOOLS="claude-code,graphify" CLAUDE_FAIL=1 \
  bash "$REPO_DIR/agent-tools-reconcile.sh" >"$h/out.log" 2>&1
rm -rf "$bin"
{ grep -q 'FAILED' "$h/out.log" && grep -q 'uv tool install graphifyy' "$h/calls.log"; } \
  && pass "native install failure is non-fatal; other tools proceed" || fail "native install failure is non-fatal; other tools proceed"; rm -rf "$h"

# ── Exit code: script must exit 0 whether or not an install fails (non-fatal) ──
h="$(mktemp -d)" || { printf 'SCAFFOLD-FAILED: mktemp -d\n'; exit 1; }; bin="$(mktemp -d)" || { printf 'SCAFFOLD-FAILED: mktemp -d\n'; exit 1; }; mk_stubs "$bin" "$h"
PATH="$bin:$PATH" HOME="$h" AI_RUNTIME_TOOLS="claude-code,copilot,codex,gemini,graphify,vale" NPM_FAIL=0 \
  bash "$REPO_DIR/agent-tools-reconcile.sh" >"$h/out.log" 2>&1
rc=$?
rm -rf "$bin" "$h"
[[ "$rc" -eq 0 ]] && pass "exit code 0 when all installs succeed" || fail "exit code 0 when all installs succeed"

h="$(mktemp -d)" || { printf 'SCAFFOLD-FAILED: mktemp -d\n'; exit 1; }; bin="$(mktemp -d)" || { printf 'SCAFFOLD-FAILED: mktemp -d\n'; exit 1; }; mk_stubs "$bin" "$h"
PATH="$bin:$PATH" HOME="$h" AI_RUNTIME_TOOLS="claude-code,graphify" NPM_FAIL=1 \
  bash "$REPO_DIR/agent-tools-reconcile.sh" >"$h/out.log" 2>&1
rc=$?
rm -rf "$bin" "$h"
[[ "$rc" -eq 0 ]] && pass "exit code 0 when npm install fails (non-fatal)" || fail "exit code 0 when npm install fails (non-fatal)"

# ── Guards ──
grep -qE '^[[:space:]]*flock -w "\$lock_wait" -E 75 9' "$REPO_DIR/agent-tools-reconcile.sh" && pass "flock-guarded, with a bounded wait (real call, not just the header comment)" || fail "flock-guarded, with a bounded wait (real call, not just the header comment)"

# ── RT-17: the group's lock is waited for within a bound, and nothing keeps it ──
# The lock file is in the group's home, which the agent writes: a holder that
# never lets go (`flock ~/.ai-tools/.reconcile.lock sleep infinity`) stopped every
# later start of the group before its shell. Needs util-linux flock, which the
# container has; skipped where the host has none. That is asked of a file of the
# test's own: /dev/null is every process's, so a lock held on it elsewhere (this
# probe in a parallel falsify worker) read as no flock and skipped these cases,
# and a mutant only they kill survived (TST-44).
flock_probe="$(mktemp)" || { printf 'SCAFFOLD-FAILED: mktemp\n'; exit 1; }
flock -E 75 -n "$flock_probe" true 2>/dev/null; flock_rc=$?
rm -f "$flock_probe"
if [[ "$flock_rc" -eq 0 ]]; then
  h="$(mktemp -d)" || { printf 'SCAFFOLD-FAILED: mktemp -d\n'; exit 1; }; bin="$(mktemp -d)"; mk_stubs "$bin" "$h"
  mkdir -p "$h/.ai-tools"
  flock "$h/.ai-tools/.reconcile.lock" sleep 30 & holder=$!
  for _ in $(seq 1 50); do flock -n "$h/.ai-tools/.reconcile.lock" true 2>/dev/null || break; sleep 0.1; done
  start=$SECONDS
  PATH="$bin:$PATH" HOME="$h" AI_RUNTIME_TOOLS="gemini" AI_CONTAINERS_RECONCILE_LOCK_WAIT=1 \
    timeout 20 bash "$REPO_DIR/agent-tools-reconcile.sh" >"$h/out.log" 2>&1
  rc=$?; took=$(( SECONDS - start ))
  kill "$holder" 2>/dev/null; wait "$holder" 2>/dev/null
  if [[ "$rc" -eq 0 && "$took" -lt 10 ]] && grep -q "NOTE: the group's lock .* is still held after 1s; starting without installing tools" "$h/out.log" \
     && ! grep -q '^npm ' "$h/calls.log" 2>/dev/null; then
    pass "a lock held by another is waited for within the bound, then the start goes on without installing (RT-17)"
  else
    fail "a held lock: rc=$rc after ${took}s, out: $(tr '\n' ' ' < "$h/out.log" | cut -c1-300)"
  fi
  rm -rf "$bin" "$h"

  # An installer that leaves a process running must not leave it holding the
  # lock: the installers ran with fd 9 open, and a process they left inherited it.
  h="$(mktemp -d)" || { printf 'SCAFFOLD-FAILED: mktemp -d\n'; exit 1; }; bin="$(mktemp -d)"; mk_stubs "$bin" "$h"
  mv "$bin/npm" "$bin/npm.real"
  printf '#!/usr/bin/env bash\nsleep 30 </dev/null >/dev/null 2>&1 &\necho $! >> "%s/lingering"\nexec "%s/npm.real" "$@"\n' "$h" "$bin" > "$bin/npm"
  chmod +x "$bin/npm"
  PATH="$bin:$PATH" HOME="$h" AI_RUNTIME_TOOLS="gemini" \
    timeout 60 bash "$REPO_DIR/agent-tools-reconcile.sh" >"$h/out.log" 2>&1
  if [[ -s "$h/lingering" ]] && flock -n "$h/.ai-tools/.reconcile.lock" true; then
    pass "a process an installer leaves running does not hold the group's lock (RT-17)"
  else
    fail "the lock is still held after the reconcile exited (lingering: $(tr '\n' ' ' < "$h/lingering" 2>/dev/null))"
  fi
  while read -r p; do kill "$p" 2>/dev/null; done < "$h/lingering" 2>/dev/null
  rm -rf "$bin" "$h"

  # A FIFO at the lock path would block the open itself: not used, and the
  # start goes on.
  h="$(mktemp -d)" || { printf 'SCAFFOLD-FAILED: mktemp -d\n'; exit 1; }; bin="$(mktemp -d)"; mk_stubs "$bin" "$h"
  mkdir -p "$h/.ai-tools"; mkfifo "$h/.ai-tools/.reconcile.lock"
  PATH="$bin:$PATH" HOME="$h" AI_RUNTIME_TOOLS="gemini" timeout 20 bash "$REPO_DIR/agent-tools-reconcile.sh" >"$h/out.log" 2>&1
  rc=$?
  [[ "$rc" -eq 0 ]] && grep -q 'reconcile.lock is not a regular file; starting without installing tools' "$h/out.log" \
    && pass "a FIFO at the lock path does not hold up the start (RT-17)" \
    || fail "a FIFO at the lock path: rc=$rc, out: $(tr '\n' ' ' < "$h/out.log" | cut -c1-300)"
  rm -rf "$bin" "$h"

  # A lock file that cannot be opened (made unwritable): the start goes on
  # without installing, and the reconcile still exits 0. Root opens any file.
  if [[ "$(id -u)" != 0 ]]; then
    h="$(mktemp -d)" || { printf 'SCAFFOLD-FAILED: mktemp -d\n'; exit 1; }; bin="$(mktemp -d)"; mk_stubs "$bin" "$h"
    mkdir -p "$h/.ai-tools"; : > "$h/.ai-tools/.reconcile.lock"; chmod 000 "$h/.ai-tools/.reconcile.lock"
    PATH="$bin:$PATH" HOME="$h" AI_RUNTIME_TOOLS="gemini" timeout 20 bash "$REPO_DIR/agent-tools-reconcile.sh" >"$h/out.log" 2>&1
    rc=$?
    [[ "$rc" -eq 0 ]] && grep -q 'NOTE: cannot open .*reconcile.lock; starting without installing tools' "$h/out.log" \
      && ! grep -q '^npm ' "$h/calls.log" 2>/dev/null \
      && pass "a lock file that cannot be opened starts without installing, exit 0 (RT-17)" \
      || fail "an unopenable lock file: rc=$rc, out: $(tr '\n' ' ' < "$h/out.log" | cut -c1-300)"
    chmod 600 "$h/.ai-tools/.reconcile.lock"; rm -rf "$bin" "$h"
  fi
else
  printf 'SKIP: RT-17 lock cases need util-linux flock\n'
fi
grep -qE '^set +-[a-z]*u|nounset' "$REPO_DIR/agent-tools-reconcile.sh" && fail "must NOT enable nounset" || pass "does not enable nounset"

# ── Bug 1 static guards: no baked npm global prefix; reconcile targets ~/.ai-tools/npm ──
# A $HOME/.npmrc `prefix=` (or `globalconfig=`) line is what makes nvm's
# nvm_die_on_prefix fail `nvm use <version>` outright (verified against nvm's
# upstream source, not assumed) — so nothing baked into the image may write one.
if grep -q '/etc/skel/.npmrc' "$REPO_DIR/Dockerfile"; then
  fail "Dockerfile no longer bakes a global npm prefix via /etc/skel/.npmrc (breaks nvm use <version>)"
else
  pass "Dockerfile bakes no /etc/skel/.npmrc (no global npm prefix)"
fi
grep -qE "printf[^|]*(^|[^A-Za-z_])(prefix|globalconfig)=" "$REPO_DIR/Dockerfile" \
  && fail "Dockerfile must not bake a prefix=/globalconfig= line anywhere" \
  || pass "Dockerfile bakes no prefix=/globalconfig= line anywhere"
grep -qF 'npm-agent-tools() { npm --prefix "$HOME/.ai-tools/npm" "$@"; }' "$REPO_DIR/Dockerfile" \
  && pass "Dockerfile bakes an npm-agent-tools wrapper targeting ~/.ai-tools/npm (preserves 'npm update -g' workflow)" \
  || fail "Dockerfile bakes an npm-agent-tools wrapper targeting ~/.ai-tools/npm (preserves 'npm update -g' workflow)"
grep -qE 'npm install -g --prefix "\$npm_prefix"' "$REPO_DIR/agent-tools-reconcile.sh" \
  && pass "reconcile passes --prefix explicitly per npm invocation (not via a baked .npmrc)" \
  || fail "reconcile passes --prefix explicitly per npm invocation (not via a baked .npmrc)"

# ── the CONSEQUENCE of having no prefix, which the docs have to carry ─────────
# The two assertions above keep the prefix out of the image. The price of that
# is paid by the user: with no prefix configured anywhere, `npm prefix -g`
# resolves to nvm's own root-owned node directory, so an agent CLI's built-in
# auto-updater fails there rather than in ~/.ai-tools/npm where it is actually
# installed. That is a design consequence and it is permanent — nvm inspects all
# four npmrc locations (builtin, global, user, project) plus $PREFIX and
# $NPM_CONFIG_PREFIX, so no configuration satisfies both it and the updater.
#
# It reached a user as an error with no explanation on 2026-08-22, because
# docs/agent-tools.md said the opposite: that each tool "can self-update in
# place using its own updater (e.g. the agent CLI's own /update or
# auto-updater, npm update -g …)". Both of those are wrong here, and the one
# command that works — the baked npm-agent-tools wrapper — appeared only in
# AGENTS.md. A guard on the Dockerfile alone cannot notice that: the image was
# correct and the documentation was not.
#
# $REPO_DIR is the ENGINE root in both repos (the mgd port sets it to base/),
# so this path resolves without either copy needing its own logic.
doc="$REPO_DIR/docs/agent-tools.md"
if [[ ! -f "$doc" ]]; then
  fail "docs/agent-tools.md exists to document the no-prefix consequence"
else
  # The wrapper by name: it is the only supported way to update the npm-based
  # CLIs, and a rewrite of that paragraph that drops it leaves the user with
  # nothing that works.
  if grep -Fq 'npm-agent-tools update -g' "$doc"; then
    pass "the docs name the npm-agent-tools wrapper the no-prefix design requires"
  else
    fail "the docs name the npm-agent-tools wrapper the no-prefix design requires"
  fi
  # And the SYMPTOM, verbatim, so the person reading the error can find the
  # page by searching for what their terminal actually said.
  if grep -Fq 'no write permission to npm prefix' "$doc"; then
    pass "the docs quote the error the built-in updater fails with"
  else
    fail "the docs quote the error the built-in updater fails with"
  fi
fi
grep -qF 'npm_prefix="$home_root/npm"' "$REPO_DIR/agent-tools-reconcile.sh" \
  && pass "reconcile's npm_prefix resolves to \$home_root/npm (~/.ai-tools/npm)" \
  || fail "reconcile's npm_prefix resolves to \$home_root/npm (~/.ai-tools/npm)"


# RT-19: the lock path is tested and then opened, and another container of the
# group can swap a FIFO in between: the write-only open then blocked for ever,
# and every later start of the group with it. No test can time that swap (ten
# starts against a swapping loop passed the old code), so a copy of the script
# with the path test taken out meets the FIFO at the open, as the swap leaves
# it: the start must still end, saying why it went on without the lock.
rt19="$(mktemp -d)" || { printf 'SCAFFOLD-FAILED: RT-19 mktemp\n'; exit 1; }
pre='if [[ -L "$lock" || ( -e "$lock" && ! -f "$lock" ) ]]; then'
src="$(cat "$REPO_DIR/agent-tools-reconcile.sh")"
if [[ "$src" != *"$pre"* ]]; then
  fail "SCAFFOLD: agent-tools-reconcile.sh has no lock path test to take out"
else
  printf '%s\n' "${src/"$pre"/if false; then}" > "$rt19/script.sh"
  mkdir -p "$rt19/.ai-tools"; mkfifo "$rt19/.ai-tools/.reconcile.lock"
  HOME="$rt19" AI_RUNTIME_TOOLS=nosuch timeout 10 bash "$rt19/script.sh" >"$rt19/out.log" 2>&1
  rc19=$?
  [[ "$rc19" -eq 0 ]] && grep -q 'reconcile.lock is not a regular file; starting without installing tools' "$rt19/out.log" \
    && pass "RT-19 a FIFO swapped in after the path test does not hold the start" \
    || fail "RT-19 a FIFO met at the open: rc=$rc19 (124: it hung), out: $(tr '\n' ' ' < "$rt19/out.log" | cut -c1-300)"
fi
rm -rf "$rt19"

printf '\n%d failure(s)\n' "$fails"
exit "$fails"
