#!/usr/bin/env bash
# What build.sh hands `docker build`: the --build-arg values
# build_args_from_config makes from sandbox.conf, the flags build_image adds
# (--no-cache, the token's --secret), and the entry point's refusal of a
# checkout with CRLF files. Each was a line of build.sh whose mutants no test
# killed (feature-gaps review GAP-2).
#
# The values are read by sourcing build.sh with a copy of the shipped
# sandbox.conf, one key changed; the flags by running build.sh against a fake
# `docker` that logs its arguments. Both in an engine copy, with HOME a temp
# directory, since a build records the project under ~/.ai-containers.
set -uo pipefail

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
ENGINE_DIR="$REPO_DIR"
[[ -f "$ENGINE_DIR/build.sh" ]] || ENGINE_DIR="$REPO_DIR/base"

fails=0
pass() { printf 'PASS: %s\n' "$1"; }
fail() { printf 'FAIL: %s\n' "$1"; fails=$((fails + 1)); }

TMP="$(mktemp -d)" || { printf 'SCAFFOLD-FAILED: mktemp -d\n'; exit 1; }
TMP_OWNER="$BASHPID"
trap '[[ "$BASHPID" == "$TMP_OWNER" ]] && { find "$TMP" -type d ! -perm -700 -exec chmod u+rwx {} \; 2>/dev/null; rm -rf "$TMP"; }' EXIT
export HOME="$TMP/home"; mkdir -p "$HOME"

# The fake docker is on PATH before anything sources build.sh: answers "no such
# image" to `image inspect`, and succeeds silently at everything else. For a
# `build` it also records the GITHUB_TOKEN in its environment, which is how the
# --secret's value reaches the build.
mkdir -p "$TMP/bin"
cat > "$TMP/bin/docker" <<'FAKE_DOCKER_EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$DOCKER_LOG"
[[ "$1" == build ]] && printf '%s\n' "${GITHUB_TOKEN-<unset>}" >> "$DOCKER_ENV_LOG"
[[ "$1" == build ]] && printf '%s|%s\n' "${BUILDX_GIT_INFO-<unset>}" "${BUILDX_GIT_LABELS-<unset>}" > "$DOCKER_ENV_LOG.buildx"
[[ "$1 ${2:-}" == "image inspect" ]] && { printf '\n'; exit 1; }
exit 0
FAKE_DOCKER_EOF
chmod +x "$TMP/bin/docker"
export PATH="$TMP/bin:$PATH"
export DOCKER_LOG="$TMP/docker.log"; : > "$DOCKER_LOG"
export DOCKER_ENV_LOG="$TMP/docker-env.log"
# What would change a build's arguments, from the developer's shell: a
# GITHUB_TOKEN exported as AGENTS.md recommends would add --secret to every
# build below.
unset GITHUB_TOKEN GITHUB_PERSONAL_ACCESS_TOKEN NO_CACHE AI_CONTAINER_GROUP SANDBOX_CONF TOOLS_D_DIR IMAGE_NAME

# The engine copy: its tracked files, without what a checkout may hold beside
# them (a built one's allowlists, a project's env files).
E="$TMP/eng"; mkdir -p "$E"
( cd "$ENGINE_DIR" && git ls-files -z 2>/dev/null | xargs -0 -I{} cp --parents {} "$E/" ) 2>/dev/null \
  || cp -R "$ENGINE_DIR"/. "$E/"
rm -f "$E"/allowlist-*.txt "$E"/allowlist-*.d/custom.txt "$E/sandbox.env" "$E/sandbox.local.env" "$E/container.env" "$E/container.local.env"
[[ -f "$E/build.sh" && -f "$E/sandbox.conf" && -f "$E/Dockerfile" ]] \
  || { printf 'SCAFFOLD-FAILED: the engine copy has no build.sh, sandbox.conf or Dockerfile\n'; exit 1; }

# build.sh's sourced guard, checked before anything here reaches build.sh;
# tests/lib-build-guard.sh says why (bugs review TST-56).
# shellcheck source=lib-build-guard.sh
source "$(dirname "${BASH_SOURCE[0]}")/lib-build-guard.sh"
build_guard_check "$E" || { printf '\n%d failure(s)\n' "$fails"; exit 1; }

# ── build_args_from_config ────────────────────────────────────────────────────
# ba <key=value>… — the --build-arg values made from the shipped sandbox.conf
# with each key's line replaced, one per line, in BA_OUT.
ba() {
  local kv key
  cp "$E/sandbox.conf" "$TMP/sandbox.conf"
  for kv in "$@"; do
    key="${kv%%=*}"
    sed -i.bak "/^${key}=/d" "$TMP/sandbox.conf" && rm -f "$TMP/sandbox.conf.bak"
    printf '%s\n' "$kv" >> "$TMP/sandbox.conf"
  done
  BA_OUT="$(cd "$E" && SANDBOX_CONF="$TMP/sandbox.conf" bash -c '
    source ./build.sh
    declare -a a=()
    build_args_from_config a
    for ((i = 0; i < ${#a[@]}; i++)); do
      if [[ "${a[i]}" == --build-arg ]]; then printf "%s\n" "${a[i+1]}"; fi
    done' 2>&1)"
  BA_RC=$?
}
# last <NAME> — the value docker takes for NAME: the last one given.
last() { grep "^$1=" <<<"$BA_OUT" | tail -n 1 | cut -d= -f2-; }
count() { grep -c "^$1=" <<<"$BA_OUT"; }

# Copilot authenticates through gh, so copilot=ON installs gh whatever
# github-cli says; with copilot off, github-cli=OFF installs none.
ba 'copilot=ON' 'github-cli=OFF'
[[ "$BA_RC" == 0 && "$(last INSTALL_GITHUB_CLI)" == 1 ]] && pass "copilot=ON with github-cli=OFF installs gh" \
  || fail "copilot=ON with github-cli=OFF: INSTALL_GITHUB_CLI=$(last INSTALL_GITHUB_CLI) (rc=$BA_RC)"
ba 'copilot=OFF' 'github-cli=OFF'
[[ "$BA_RC" == 0 && "$(last INSTALL_GITHUB_CLI)" == 0 ]] && pass "copilot=OFF with github-cli=OFF installs no gh" \
  || fail "copilot=OFF with github-cli=OFF: INSTALL_GITHUB_CLI=$(last INSTALL_GITHUB_CLI) (rc=$BA_RC)"

# angular-cli: ON is the newest (npm's `latest`), a version is passed as it is,
# and OFF or nothing installs none (an empty ANGULAR_CLI_VERSION).
for case in 'ON|latest' '19|19' 'OFF|' '|'; do
  v="${case%%|*}" want="${case#*|}"
  ba "angular-cli=$v"
  [[ "$BA_RC" == 0 && "$(count ANGULAR_CLI_VERSION)" == 1 && "$(last ANGULAR_CLI_VERSION)" == "$want" ]] \
    && pass "angular-cli=$v → ANGULAR_CLI_VERSION=$want" \
    || fail "angular-cli=$v → $(grep '^ANGULAR_CLI_VERSION=' <<<"$BA_OUT" | tr '\n' ' ')(rc=$BA_RC; want ANGULAR_CLI_VERSION=$want once)"
done

# nvm-version: empty defers to the Dockerfile's ARG NVM_VERSION, so no
# NVM_VERSION is passed at all (an empty one would replace that default with
# nothing); a pin is passed.
ba 'nvm-version='
[[ "$BA_RC" == 0 && "$(count NVM_VERSION)" == 0 ]] && pass "an empty nvm-version passes no NVM_VERSION" \
  || fail "an empty nvm-version passed $(grep '^NVM_VERSION=' <<<"$BA_OUT" | tr '\n' ' ')(rc=$BA_RC)"
ba 'nvm-version=v0.40.5'
[[ "$BA_RC" == 0 && "$(count NVM_VERSION)" == 1 && "$(last NVM_VERSION)" == v0.40.5 ]] \
  && pass "nvm-version=v0.40.5 passes NVM_VERSION=v0.40.5" \
  || fail "nvm-version=v0.40.5 passed $(grep '^NVM_VERSION=' <<<"$BA_OUT" | tr '\n' ' ')(rc=$BA_RC)"

# ── build_image and the entry point, run ──────────────────────────────────────
# build_run [VAR=value…] -- [build.sh args…] — runs build.sh in the copy with
# those variables set, a new tag so the retag guard has nothing to check. BR_RC
# is its status, BUILD_LINE the `docker build` it ran (empty if none),
# BUILD_TOKEN the GITHUB_TOKEN that docker build had (`<unset>` if none).
build_run() {
  local setvar=()
  while [[ "$1" != -- ]]; do setvar+=("$1"); shift; done; shift
  : > "$DOCKER_LOG"; : > "$DOCKER_ENV_LOG"
  ( cd "$E" && env ${setvar[@]+"${setvar[@]}"} bash ./build.sh "$@" ) >/dev/null 2>"$TMP/build.err"
  BR_RC=$?
  BUILD_LINE="$(grep '^build ' "$DOCKER_LOG" | tail -n 1)"
  BUILD_TOKEN="$(tail -n 1 "$DOCKER_ENV_LOG")"
}
secret='--secret id=github_token,env=GITHUB_TOKEN'

build_run -- other:tag
[[ "$BR_RC" == 0 && -n "$BUILD_LINE" && "$BUILD_LINE" != *--no-cache* && "$BUILD_LINE" != *"$secret"* \
   && "$BUILD_TOKEN" == '<unset>' ]] \
  && pass "a plain build passes neither --no-cache nor a --secret" \
  || fail "a plain build (rc=$BR_RC: $BUILD_LINE; $(head -n 2 "$TMP/build.err" | tr '\n' ' '))"

# buildx asks git about the project's repository, by all of that repository's settings,
# unless both of these say no, whatever the shell has them at.
is_buildx() {
  [[ "$BR_RC" == 0 && "$(cat "$DOCKER_ENV_LOG.buildx" 2>/dev/null)" == '0|0' ]] && pass "$1" \
    || fail "$1 (rc=$BR_RC; the build had: $(cat "$DOCKER_ENV_LOG.buildx" 2>/dev/null))"
}
is_buildx "docker build has buildx start no git in the project's repository"
rm -f "$DOCKER_ENV_LOG.buildx"; build_run BUILDX_GIT_INFO=1 BUILDX_GIT_LABELS=full -- other:tag
is_buildx "nor where the shell asks it to"

build_run -- --no-cache other:tag
[[ "$BR_RC" == 0 && "$BUILD_LINE" == *--no-cache* ]] && pass "./build.sh --no-cache passes --no-cache to docker build" \
  || fail "./build.sh --no-cache (rc=$BR_RC: $BUILD_LINE)"

# The token goes to the build as a BuildKit secret, never as an argument: the
# line holds the secret's id, not its value, and docker build reads the value
# from its environment's GITHUB_TOKEN, which a PAT alone is exported as.
build_run GITHUB_TOKEN=fake-token-1 -- other:tag
[[ "$BR_RC" == 0 && "$BUILD_LINE" == *"$secret"* && "$BUILD_LINE" != *fake-token-1* && "$BUILD_TOKEN" == fake-token-1 ]] \
  && pass "GITHUB_TOKEN reaches the build as the github_token secret" \
  || fail "GITHUB_TOKEN and the build's secret (rc=$BR_RC, docker build's GITHUB_TOKEN: $BUILD_TOKEN: $BUILD_LINE)"
build_run GITHUB_PERSONAL_ACCESS_TOKEN=fake-token-2 -- other:tag
[[ "$BR_RC" == 0 && "$BUILD_LINE" == *"$secret"* && "$BUILD_LINE" != *fake-token-2* && "$BUILD_TOKEN" == fake-token-2 ]] \
  && pass "GITHUB_PERSONAL_ACCESS_TOKEN alone reaches the build as the github_token secret" \
  || fail "GITHUB_PERSONAL_ACCESS_TOKEN and the build's secret (rc=$BR_RC, docker build's GITHUB_TOKEN: $BUILD_TOKEN: $BUILD_LINE)"

# With both set, GITHUB_TOKEN is the one read first (AGENTS.md: build.sh reads
# GITHUB_TOKEN first and falls back to GITHUB_PERSONAL_ACCESS_TOKEN).
build_run GITHUB_TOKEN=fake-token-1 GITHUB_PERSONAL_ACCESS_TOKEN=fake-token-2 -- other:tag
[[ "$BR_RC" == 0 && "$BUILD_LINE" == *"$secret"* && "$BUILD_TOKEN" == fake-token-1 ]] \
  && pass "with both tokens set, the build gets GITHUB_TOKEN's" \
  || fail "with both tokens set (rc=$BR_RC, docker build's GITHUB_TOKEN: $BUILD_TOKEN)"

# Last, since it leaves the copy refused: a file with CRLF line endings, which
# host_checkout_preflight finds, ends build.sh with an error before docker build.
printf 'crlf.example\r\n' > "$E/allowlist-domains.d/custom.txt"
build_run -- other:tag
[[ "$BR_RC" != 0 && -z "$BUILD_LINE" ]] && grep -qF 'Windows (CRLF)' "$TMP/build.err" \
  && pass "a checkout with a CRLF file is refused, with an error status, before docker build" \
  || fail "a checkout with a CRLF file (rc=$BR_RC; docker build: ${BUILD_LINE:-none}; $(head -n 1 "$TMP/build.err"))"

printf '\n%d failure(s)\n' "$fails"
exit "$fails"
