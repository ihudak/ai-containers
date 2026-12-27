#!/usr/bin/env bash
# The three variables sandbox.sh passes so a status line inside the container can
# show where it runs: AI_CONTAINER_NAME (the --name), AI_CONTAINER_VERSION (what
# --version reports) and AI_MACHINE_NAME (the host's AI_MACHINE_NAME, else its
# short hostname).
#
# Hermetic: fake `docker` capturing the run args, fake `hostname`, no daemon.
set -uo pipefail
# Hermetic: the developer's own pointers must not reach a launch — sandbox.sh
# mounts them writable and writes into the git repositories it protects there.
unset SANDBOX_COPIES VAULT_PATH SPECS_PATH DOCS_PATH ARCHITECTURE_REPO_PATH EXTRA_MOUNTS REPOS SANDBOX_ENV_FILE SANDBOX_WORKDIR AI_MACHINE_NAME

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# Layout-tolerant: this repo keeps the engine at the root, the mgd port under base/.
if [[ -f "$ROOT/base/sandbox.sh" ]]; then ENGINE="$ROOT/base"; else ENGINE="$ROOT"; fi
fails=0
pass() { printf 'PASS: %s\n' "$1"; }
fail() { printf 'FAIL: %s\n' "$1"; fails=$((fails + 1)); }

TMP="$(mktemp -d)" || { printf 'SCAFFOLD-FAILED: mktemp -d\n'; exit 1; }; REAL_HOME="$HOME"
trap 'rm -rf "$TMP"; export HOME="$REAL_HOME"' EXIT

export HOME="$TMP/home"; mkdir -p "$HOME"
export AI_CONTAINER_GROUP=default AI_CONTAINER_GROUP_INIT=clean SANDBOX_USER=tester
unset CONTAINER_NAME
CAPTURE="$TMP/docker-args.txt"
mkdir -p "$TMP/bin"
cat > "$TMP/bin/docker" <<DOCKER
#!/usr/bin/env bash
[[ "\$1" == volume ]] && exec bash "$ROOT/tests/lib-fake-docker-volume.sh" "$TMP/volumes" "\$@"
if [[ "\$1" == "run" ]]; then shift; printf '%s\n' "\$@" > "$CAPTURE"; exit 0; fi
exit 0
DOCKER
chmod +x "$TMP/bin/docker"
printf '#!/usr/bin/env bash\necho testbox.lan\n' > "$TMP/bin/hostname"; chmod +x "$TMP/bin/hostname"
export PATH="$TMP/bin:$PATH"
SANDBOX_CONF="$TMP/sandbox.conf"; export SANDBOX_CONF; : > "$SANDBOX_CONF"
mkdir -p "$TMP/app"

# $1 = project folder name; launches from <it>/.ai-containers. Prints the --name value.
name_for() {
  local launch="$TMP/p/$1/.ai-containers"
  mkdir -p "$launch"; : > "$CAPTURE"
  ( cd "$launch" && bash "$ENGINE/sandbox.sh" restricted "$TMP/app" ) \
    >/dev/null 2>"$TMP/err.txt" </dev/null
  awk 'prev=="--name"{print; exit} {prev=$0}' "$CAPTURE"
}

has_arg() { grep -qxF -- "$1" "$CAPTURE"; }
n="$(name_for myproj)"
[[ -s "$CAPTURE" ]] && pass "sandbox.sh reached docker run" || { fail "sandbox.sh reached docker run"; tail -5 "$TMP/err.txt"; }
has_arg "AI_CONTAINER_NAME=$n"           && pass "AI_CONTAINER_NAME is the --name ($n)"     || fail "AI_CONTAINER_NAME is the --name"
has_arg "AI_MACHINE_NAME=testbox"        && pass "no AI_MACHINE_NAME passes the short hostname" || fail "AI_MACHINE_NAME defaults to the short hostname"
want="$( source "$ENGINE/version.sh"; version_engine "$ENGINE" 2>/dev/null )"
has_arg "AI_CONTAINER_VERSION=$want"     && pass "AI_CONTAINER_VERSION is what --version reports ($want)" || fail "AI_CONTAINER_VERSION ($want)"
AI_MACHINE_NAME=studio name_for myproj >/dev/null
has_arg "AI_MACHINE_NAME=studio"         && pass "the host's AI_MACHINE_NAME wins"           || fail "the host's AI_MACHINE_NAME wins"
CONTAINER_NAME=chosen name_for myproj >/dev/null
has_arg "AI_CONTAINER_NAME=chosen"       && pass "a chosen CONTAINER_NAME is passed"         || fail "a chosen CONTAINER_NAME is passed"

printf '\n%d failure(s)\n' "$fails"
exit $(( fails > 0 ))
