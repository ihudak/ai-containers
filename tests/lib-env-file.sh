#!/usr/bin/env bash
# What tests/test-env-file.sh and tests/test-container-local-env.sh share: a project's working
# copy with a launcher, a docker that records what it is given, and launch() with what it said.
# Sourced; the caller ends with `(( fails == 0 ))`.
# shellcheck disable=SC2034  # used by the tests that source this
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# Layout-tolerant: this repo keeps the engine at the root, the mgd port under base/.
if [[ -f "$ROOT/base/sandbox.sh" ]]; then ENGINE="$ROOT/base"; else ENGINE="$ROOT"; fi
fails=0
pass() { printf 'PASS: %s\n' "$1"; }
fail() { printf 'FAIL: %s\n' "$1"; fails=$((fails + 1)); }

bash -n "$ENGINE/sandbox.sh" && pass "sandbox.sh passes bash -n" || fail "sandbox.sh bash -n"
bash -n "$ENGINE/entrypoint.sh" && pass "entrypoint.sh passes bash -n" || fail "entrypoint.sh bash -n"

TMP="$(mktemp -d)" || { printf 'SCAFFOLD-FAILED: mktemp -d\n'; exit 1; }; REAL_HOME="$HOME"
TMP="$(cd "$TMP" && pwd -P)"
TMP_OWNER="$BASHPID"
trap '[[ "$BASHPID" == "$TMP_OWNER" ]] && { rm -rf "$TMP"; export HOME="$REAL_HOME"; }' EXIT

export HOME="$TMP/home"; mkdir -p "$HOME"
export AI_CONTAINER_GROUP=default AI_CONTAINER_GROUP_INIT=clean SANDBOX_USER=tester
unset SANDBOX_COPIES SANDBOX_ENV_PASSTHROUGH CONTAINER_NAME EXTRA_MOUNTS REPOS VAULT_PATH SPECS_PATH DOCS_PATH ARCHITECTURE_REPO_PATH \
      SANDBOX_MODE SANDBOX_WORKDIR SANDBOX_ENV_FILE GITHUB_PERSONAL_ACCESS_TOKEN COPILOT_GITHUB_TOKEN \
      SELF_HEALING_ENABLED ALLOW_IPV6_BYPASS GIT_USER_INITIALS WORKFLOWS_ANSWER_RECOMMENDED WORKFLOWS_FABLE_ESCALATION AI_MACHINE_NAME COLORTERM GITLAB_TOKEN GITLAB_HOST HEROKU_API_KEY
CAPTURE="$TMP/docker-args.txt"
mkdir -p "$TMP/bin"
# Records the run args one per line, and copies out what --env-file names while
# sandbox.sh still holds the descriptor open.
cat > "$TMP/bin/docker" <<DOCKER
#!/usr/bin/env bash
[[ "\$1" == volume ]] && exec bash "$ROOT/tests/lib-fake-docker-volume.sh" "$TMP/volumes" "\$@"
if [[ "\$1" == "run" ]]; then
  shift; printf '%s\n' "\$@" > "$CAPTURE"
  prev=""
  for a in "\$@"; do
    [[ "\$prev" == -e ]] && case "\$a" in *=*) printf '%s\n' "\$a" ;; *) printf '%s=%s\n' "\$a" "\${!a-}" ;; esac
    prev="\$a"
  done > "$CAPTURE.env"
  prev=""
  for a in "\$@"; do
    [[ "\$prev" == --env-file ]] && cat "\$a" > "$CAPTURE.envfile"
    prev="\$a"
  done
fi
exit 0
DOCKER
chmod +x "$TMP/bin/docker"
export PATH="$TMP/bin:$PATH"
SANDBOX_CONF="$TMP/sandbox.conf"; export SANDBOX_CONF; : > "$SANDBOX_CONF"

# A project's working copy, as project-init.sh / sync-to-projects.sh lay it out,
# so container.env is auto-detected beside the launcher and nothing a developer
# keeps beside the repo's own sandbox.sh can leak in.
# shellcheck source=shared-files.sh
source "$ENGINE/shared-files.sh"
PROJ="$TMP/proj"; LAUNCHER="$PROJ/.ai-containers"
mkdir -p "$LAUNCHER"
for f in "${AI_CONTAINERS_SHARED_FILES[@]}"; do cp -p "$ENGINE/$f" "$LAUNCHER/$f"; done
cp -R "$ENGINE/tools.d" "$LAUNCHER/"
# services.d only where the engine has one: mgd-ai-containers has no database servers.
[[ ! -d "$ENGINE/services.d" ]] || cp -R "$ENGINE/services.d" "$LAUNCHER/"
CENV="$LAUNCHER/container.env" LENV="$LAUNCHER/container.local.env"
# A CRLF container.env beside the launcher is refused before any of this, by
# host_checkout_preflight (a Windows-side checkout); docker's own CR handling
# matters for a SANDBOX_ENV_FILE kept elsewhere, which is where E1/E2 put theirs.
AENV="$TMP/app.env"
ENVF="$CENV"

ERR="$TMP/err.txt"
launch() {  # extra env via the caller's `VAR=x launch`
  rm -f "$CAPTURE" "$CAPTURE.env" "$CAPTURE.envfile"
  ( cd "$LAUNCHER" && bash ./sandbox.sh open "$PROJ" ) >"$TMP/out.txt" 2>"$ERR" </dev/null
  LAUNCH_RC=$?
}
ran()       { [[ -s "$CAPTURE" ]]; }
envfile()   { cat "$CAPTURE.envfile" 2>/dev/null; }
# The names of these variables, which docker gets as it gets a token: by the name of that list alone.
keys_arg()  { ! grep -q '^AI_CONTAINER_ENV_KEYS=' "$CAPTURE" 2>/dev/null && sed -n 's/^AI_CONTAINER_ENV_KEYS=//p' "$CAPTURE.env" 2>/dev/null; }
has_flag()  { grep -qxF -- "$1" "$CAPTURE" 2>/dev/null; }
# What -e NAME=value, or -e NAME with its value in docker's own environment, gives
# the container; and a token's value must be in none of docker's arguments, which
# every user of the machine can read (bugs review LNCH-40).
gives()     { grep -qxF -- "$1" "$CAPTURE.env" 2>/dev/null; }
hidden()    { [[ -s "$CAPTURE" ]] && ! grep -qF -- "$1" "$CAPTURE"; }
warned()    { grep -qF "$ENVF line $1 not passed to the container: $2" "$ERR"; }
silent()    { ! grep -qF -- "$1" "$ERR" "$TMP/out.txt"; }   # printed nowhere
nwarnings() { grep -c '^WARNING: .* not passed to the container' "$ERR"; }

