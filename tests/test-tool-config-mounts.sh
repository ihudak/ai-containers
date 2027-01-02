#!/usr/bin/env bash
# Integration tests for tools.d config-dir mounts in sandbox.sh.
#
# Covers the group-scoped mounting of every descriptor's config_dir(s):
#   - an ACTIVE tool's config dir is created in the group and mounted;
#   - an INACTIVE tool's is neither created nor mounted (no silent widening);
#   - config_dir may list SEVERAL space-separated paths, so a tool that keeps its
#     config in one directory and its credentials in another gets both;
#   - the fetch mode (install=release vs install=repo-file) has no bearing on
#     mounting — only the tool's sandbox.conf key does;
#   - the host home is used as a one-time seed, never re-seeded afterwards;
#   - AI_CONTAINER_GROUP=host, which mounted straight from $HOME, is refused.
#
# Uses a fake `docker` on PATH to capture the assembled `docker run` args
# without launching a container, plus a synthetic TOOLS_D_DIR/SANDBOX_CONF so
# the assertions never depend on the shipped descriptors or sandbox.conf.
# (test-tools-d.sh covers descriptor PARSING and the basic dtctl mount; this
# file covers the mount DECISION MATRIX and multi-path config dirs.)
set -uo pipefail

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=portability.sh
source "$REPO_DIR/tests/portability.sh"
fails=0
pass() { printf 'PASS: %s\n' "$1"; }
fail() { printf 'FAIL: %s\n' "$1"; fails=$((fails+1)); }

REAL_HOME="$HOME"

setup() {
  TMP="$(mktemp -d)" || { printf 'SCAFFOLD-FAILED: mktemp -d\n'; exit 1; }
  export HOME="$TMP/home"; mkdir -p "$HOME"
  # Canonicalise HOME up front, independently of resolve_path (the function
  # under test) — p_realdir uses cd + pwd -P, not readlink -f. sandbox.sh's
  # add_mount_if_exists resolve_path()s every mount source before composing
  # `docker run -v`, so on a host where the temp root is itself reached
  # through a symlink (macOS's /var -> /private/var, universal for mktemp -d
  # output), the composed -v argument comes back canonicalised while
  # $GROUP_ROOT-built expectations below stayed in the raw, uncanonicalised
  # form — a mismatch that looked like a missing mount but wasn't one. With
  # HOME itself already physical, every path built from it (GROUP_ROOT, the
  # host-group mounts) is already in the same form resolve_path will produce,
  # so no further divergence is possible.
  HOME="$(p_realdir "$HOME")"; export HOME
  export AI_CONTAINER_GROUP_INIT=clean   # non-interactive group bootstrap
  # Pin the in-container username so the expected mount targets are stable
  # (sandbox.sh derives dev_home from SANDBOX_USER, defaulting to `id -un`).
  export SANDBOX_USER=dev
  unset SANDBOX_COPIES VAULT_PATH SPECS_PATH DOCS_PATH ARCHITECTURE_REPO_PATH EXTRA_MOUNTS REPOS AI_CONTAINER_GROUP

  # Synthetic descriptors: alpha/beta are normally installed tools, gamma is
  # provided from outside the image and splits its state over two dirs.
  export TOOLS_D_DIR="$TMP/tools.d"; mkdir -p "$TOOLS_D_DIR"
  cat > "$TOOLS_D_DIR/alpha.conf" <<'EOF'
repo=acme/alpha
config_dir=.config/alpha
EOF
  cat > "$TOOLS_D_DIR/beta.conf" <<'EOF'
repo=acme/beta
config_dir=.config/beta
EOF
  # gamma: a vendored-binary tool (install=repo-file) whose state spans two dirs.
  cat > "$TOOLS_D_DIR/gamma.conf" <<'EOF'
repo=acme/vendored
binary=gamma-cli
install=repo-file
repo_path=utils/gamma/gamma-cli-linux-${ARCH}
config_dir=.gamma .config/gamma-cli
EOF

  # Minimal config: only the keys these cases care about. Everything else is
  # absent, which get_versions reports as empty (i.e. OFF).
  export SANDBOX_CONF="$TMP/sandbox.conf"
  printf '# schema-version: 3\nalpha=ON\nbeta=OFF\ngamma=ON\n' > "$SANDBOX_CONF"

  CAPTURE="$TMP/docker-args.txt"; : > "$CAPTURE"
  mkdir -p "$TMP/bin"
  cat > "$TMP/bin/docker" <<DOCKER
#!/usr/bin/env bash
source "$REPO_DIR/tests/lib-docker-mounts.sh"; mounts_as_v "\$@"; set -- "\${MOUNTS_AS_V[@]}"
[[ "\$1" == volume ]] && exec bash "$REPO_DIR/tests/lib-fake-docker-volume.sh" "$TMP/volumes" "\$@"
# An image that has the label of the check of ~/.claude/sessions, or has another or none, where set.
if [[ "\$1 \$2" == "image inspect" && "\$*" == *'"ai-containers.claude-sessions"'* && -n "\${FAKE_SESSIONS_LABEL+x}" ]]; then printf '%s\n' "\$FAKE_SESSIONS_LABEL"; exit 0; fi
if [[ "\$1" == "run" ]]; then
  shift; printf '%s\n' "\$@" > "$CAPTURE"
  prev=""
  for a in "\$@"; do
    [[ "\$prev" == -e ]] && case "\$a" in *=*) printf '%s\n' "\$a" ;; *) printf '%s=%s\n' "\$a" "\${!a-}" ;; esac
    prev="\$a"
  done > "$CAPTURE.env"
  # The places the entrypoint compares, each where its mount has to be.
  for a in "\$@"; do
    [[ "\$a" != *:/run/ai-launcher:ro ]] || tr '\0' '\n' < "\${a%:/run/ai-launcher:ro}/manifest" > "$CAPTURE.manifest"
  done
  exit 0
fi
exit 1
DOCKER
  chmod +x "$TMP/bin/docker"
  export PATH="$TMP/bin:$PATH"

  GROUP_ROOT="$HOME/.ai-containers/default"
  mkdir -p "$TMP/app"
}
teardown() {
  rm -rf "$TMP"
  unset TOOLS_D_DIR SANDBOX_CONF AI_CONTAINER_GROUP AI_CONTAINER_GROUP_INIT SANDBOX_USER
  export HOME="$REAL_HOME"
}

# run sandbox.sh restricted <primary>; sets RC, writes stderr to $ERR.
run_sandbox() {
  ERR="$TMP/stderr.txt"
  # Launched from a temp dir: sandbox.sh writes its .agent-blocked/.agent-discovery
  # output dirs into $PWD, which must not be the repo.
  mkdir -p "$TMP/launch"
  ( cd "$TMP/launch" && bash "$REPO_DIR/sandbox.sh" restricted "$@" ) >"$TMP/stdout.txt" 2>"$ERR" </dev/null
  RC=$?
}

# mounted <host-src> <container-dst> — is that exact bind flag in the captured args?
mounted() { grep -qx -- "$1:$2:rw" "$CAPTURE"; }
# The git identity files are mounted read-only, so they need their own predicate
# rather than a mode argument nobody else would pass.
mounted_ro() { grep -qx -- "$1:$2:ro" "$CAPTURE"; }

# ── Case 1: active tool → group dir created and mounted ─────────────────────────
setup
run_sandbox "$TMP/app"
[[ $RC -eq 0 ]] && pass "sandbox.sh exits 0" || fail "sandbox.sh exits 0 (rc=$RC)"
if [[ -d "$GROUP_ROOT/.config/alpha" ]]; then
  pass "active tool: group config dir created"; else fail "active tool: group config dir created"; fi
if mounted "$GROUP_ROOT/.config/alpha" "/home/dev/.config/alpha"; then
  pass "active tool: config dir mounted from group"; else fail "active tool: config dir mounted from group"; fi

# ── Case 2: inactive tool → nothing created, nothing mounted ────────────────────
if [[ ! -e "$GROUP_ROOT/.config/beta" ]]; then
  pass "inactive tool: no group config dir"; else fail "inactive tool: no group config dir"; fi
if ! grep -q '/.config/beta' "$CAPTURE"; then
  pass "inactive tool: not mounted"; else fail "inactive tool: not mounted"; fi

# ── Case 3: a multi-path config_dir gets ALL of its paths ───────────────────────
if [[ -d "$GROUP_ROOT/.gamma" && -d "$GROUP_ROOT/.config/gamma-cli" ]]; then
  pass "multi-path: both group config dirs created"; else fail "multi-path: both group config dirs created"; fi
if mounted "$GROUP_ROOT/.gamma" "/home/dev/.gamma"; then
  pass "multi-path: first config dir mounted"; else fail "multi-path: first config dir mounted"; fi
if mounted "$GROUP_ROOT/.config/gamma-cli" "/home/dev/.config/gamma-cli"; then
  pass "multi-path: second config dir mounted (space-separated list)"; else fail "multi-path: second config dir mounted (space-separated list)"; fi
teardown

# ── Case 4: the fetch mode does not bypass the key ─────────────────────────────
# A repo-file tool switched OFF must be treated exactly like any other OFF tool.
setup
printf '# schema-version: 3\nalpha=ON\nbeta=OFF\ngamma=OFF\n' > "$SANDBOX_CONF"
run_sandbox "$TMP/app"
if ! grep -q '/.gamma' "$CAPTURE"; then
  pass "repo-file tool with key OFF is not mounted"; else fail "repo-file tool with key OFF is not mounted"; fi
if [[ ! -e "$GROUP_ROOT/.gamma" ]]; then
  pass "repo-file tool with key OFF creates no group dir"; else fail "repo-file tool with key OFF creates no group dir"; fi
teardown

# ── Case 5: host home seeds the group copy exactly once ────────────────────────
setup
mkdir -p "$HOME/.gamma"
printf 'token: from-host\n' > "$HOME/.gamma/credentials.yaml"
run_sandbox "$TMP/app"
if [[ "$(cat "$GROUP_ROOT/.gamma/credentials.yaml" 2>/dev/null)" == "token: from-host" ]]; then
  pass "seeded from host home on first use"; else fail "seeded from host home on first use"; fi

printf 'token: group-only\n' > "$GROUP_ROOT/.gamma/credentials.yaml"
printf 'token: host-changed\n' > "$HOME/.gamma/credentials.yaml"
run_sandbox "$TMP/app"
if [[ "$(cat "$GROUP_ROOT/.gamma/credentials.yaml")" == "token: group-only" ]]; then
  pass "never re-seeded once the group has it"; else fail "never re-seeded once the group has it"; fi
if [[ "$(cat "$HOME/.gamma/credentials.yaml")" == "token: host-changed" ]]; then
  pass "host copy left untouched"; else fail "host copy left untouched"; fi
teardown

# ── Case 6: AI_CONTAINER_GROUP=host is refused, and nothing is mounted ────────
# It mounted your real $HOME dot-directories read-write; it was removed, and a
# group bootstrapped from:host replaces it (the user's choice).
setup
mkdir -p "$HOME/.gamma" "$HOME/.config/gamma-cli" "$HOME/.config/alpha"
# The old acknowledgement is set on purpose: it no longer lets anything through.
export AI_CONTAINER_GROUP=host AI_CONTAINER_HOST_ACK=1
run_sandbox "$TMP/app"
if [[ "$RC" != 0 && ! -s "$CAPTURE" ]] && grep -qF 'AI_CONTAINER_GROUP_INIT=from:host' "$ERR"; then
  pass "host group: refused before docker, naming the from:host replacement"; else fail "host group: refused before docker (rc=$RC; $(head -2 "$ERR" | tr '\n' ' '))"; fi
if [[ ! -e "$HOME/.ai-containers/host" ]]; then
  pass "host group: no group dir created"; else fail "host group: no group dir created"; fi
unset AI_CONTAINER_HOST_ACK
teardown

# ── Case 7: an inactive tool's host config is not pulled in ─────────────────────
setup
mkdir -p "$HOME/.config/beta"
printf 'secret: host-beta\n' > "$HOME/.config/beta/config.yaml"
run_sandbox "$TMP/app"
if ! grep -q '/.config/beta' "$CAPTURE"; then
  pass "inactive tool: host config not mounted"; else fail "inactive tool: host config not mounted"; fi
if [[ ! -e "$GROUP_ROOT/.config/beta" ]]; then
  pass "inactive tool: host config not copied into the group"; else fail "inactive tool: host config not copied into the group"; fi
teardown

# ── Case 7b: a glob metacharacter in config_dir is NOT expanded ─────────────────
# The list used to be split by an unquoted expansion, which also globs: a
# descriptor like `config_dir=.config/*` would have expanded against the launch
# directory and mounted whatever happened to match.
setup
cat > "$TOOLS_D_DIR/delta.conf" <<'EOF'
repo=acme/delta
config_dir=.config/delta-*
EOF
printf '# schema-version: 3\nalpha=ON\nbeta=OFF\ngamma=ON\ndelta=ON\n' > "$SANDBOX_CONF"
mkdir -p "$HOME/.config/delta-one" "$HOME/.config/delta-two"
( cd "$HOME/.config" && run_sandbox "$TMP/app" )
if [[ -d "$GROUP_ROOT/.config/delta-*" ]]; then
  pass "glob in config_dir taken literally, not expanded"; else fail "glob in config_dir taken literally, not expanded"; fi
if ! grep -q '/.config/delta-one' "$CAPTURE" && ! grep -q '/.config/delta-two' "$CAPTURE"; then
  pass "glob in config_dir mounts no matching sibling dirs"; else fail "glob in config_dir mounts no matching sibling dirs"; fi
teardown

# ── Case 8: group bootstrap from the host copies every config_dir ──────────────
# _copy_group_slice (sandbox-common.sh) pulls each descriptor's config dirs, so a
# group created with AI_CONTAINER_GROUP_INIT=from:host inherits all of them.
setup
mkdir -p "$HOME/.gamma" "$HOME/.config/gamma-cli"
printf 'a\n' > "$HOME/.gamma/one.yaml"
printf 'b\n' > "$HOME/.config/gamma-cli/two.yaml"
export AI_CONTAINER_GROUP_INIT=from:host
run_sandbox "$TMP/app"
if [[ -f "$GROUP_ROOT/.gamma/one.yaml" && -f "$GROUP_ROOT/.config/gamma-cli/two.yaml" ]]; then
  pass "from:host bootstrap copies both config dirs"; else fail "from:host bootstrap copies both config dirs"; fi
teardown

# ── Case 9: the git identity comes from the GROUP, never from the host ────────
# `gitconfig_src` starts at "$HOME/.gitconfig" and is REPOINTED at the group copy
# for every group but `host`. Invert that one condition and a named group mounts
# the host's real git identity into the container — the isolation boundary open,
# with every test still green. Nothing asserted on these two mounts at all until
# now: all three mutants of that line SURVIVED the whole hermetic suite
# (falsify, 2026-08-20).
setup
printf 'name = host-identity\n' > "$HOME/.gitconfig"
printf 'host-ignores\n'         > "$HOME/.gitignore_global"
run_sandbox "$TMP/app"
if mounted_ro "$GROUP_ROOT/.gitconfig" "/home/dev/.gitconfig"; then
  pass "named group: .gitconfig mounted from the group root"; else fail "named group: .gitconfig mounted from the group root"; fi
if mounted_ro "$GROUP_ROOT/.gitignore_global" "/home/dev/.gitignore_global"; then
  pass "named group: .gitignore_global mounted from the group root"; else fail "named group: .gitignore_global mounted from the group root"; fi
# THE ONE THAT MATTERS. The group copy existing does not prove the host copy is
# not ALSO the mount source — that is the shape the flip produces.
if ! grep -qx -- "$HOME/.gitconfig:/home/dev/.gitconfig:ro" "$CAPTURE"; then
  pass "named group: the HOST .gitconfig is not the mount source"; else fail "named group: the HOST .gitconfig is not the mount source — the git identity crosses the group boundary"; fi
if ! grep -qx -- "$HOME/.gitignore_global:/home/dev/.gitignore_global:ro" "$CAPTURE"; then
  pass "named group: the HOST .gitignore_global is not the mount source"; else fail "named group: the HOST .gitignore_global is not the mount source"; fi
teardown

# ── Case 10: every BUILT-IN config dir is group-scoped, one assertion each ─────
# The tools.d descriptors above go through one code path; these eleven are
# hardcoded in run_container, each with its own `if [[ "$group" != "host" ]];
# then install -d …` guard, and the mount that follows is OUTSIDE the guard. So
# inverting a guard does not redirect the mount — it stops the directory being
# created, `add_mount_if_exists` then finds nothing, and that tool's credentials
# silently stop reaching the container. One assertion per directory, because one
# aggregate would kill all eleven mutants without saying which line moved.
#
# The last four — .aws/.azure/.kube/.yarn — were mounted straight from $HOME
# until they joined the group, which is why the host copies below matter: with
# no $HOME/.aws on disk, the "not mounted from the bare host home" assertion
# cannot fail even when the mount source IS the host home, because
# add_mount_if_exists skips a source that does not exist. Creating them makes
# that assertion load-bearing for all eleven rather than vacuous. (~/.cache, a
# twelfth once, is the group's Docker volume now: tests/test-cache-volume.sh.)
BUILTIN_DIRS=(.config/gh .copilot .kiro .claude .codex .gemini .ai-tools
              .aws .azure .kube .yarn)
setup
printf '# schema-version: 3\nalpha=OFF\nbeta=OFF\ngamma=OFF\ngithub-cli=ON\ncopilot=ON\nkiro=ON\nclaude-code=ON\ncodex=ON\ngemini=ON\nqmd=ON\naws-cli=ON\nazure-cli=ON\nkubectl=ON\nyarn=ON\n' > "$SANDBOX_CONF"
for _d in "${BUILTIN_DIRS[@]}"; do mkdir -p "$HOME/$_d"; done
run_sandbox "$TMP/app"
for _d in "${BUILTIN_DIRS[@]}"; do
  if mounted "$GROUP_ROOT/$_d" "/home/dev/$_d"; then
    pass "named group: $_d mounted from the group root"; else fail "named group: $_d mounted from the group root"; fi
done
_leaked=""
for _d in "${BUILTIN_DIRS[@]}"; do
  grep -qx -- "$HOME/$_d:/home/dev/$_d:rw" "$CAPTURE" && _leaked="$_leaked $_d"
done
if [[ -z "$_leaked" ]]; then
  pass "named group: no built-in config dir is mounted from the bare host home"; else fail "named group: no built-in config dir is mounted from the bare host home —$_leaked"; fi
mkdir -p "$HOME/.cache"; : > "$CAPTURE"; run_sandbox "$TMP/app"
if ! grep -q -- ":/home/dev/.cache:rw$" "$CAPTURE" && grep -qx -- "ai-containers-cache-default:/home/dev/.cache" "$CAPTURE"; then
  pass "named group: ~/.cache is the group's volume, never a host folder"; else fail "named group: ~/.cache is a host folder ($(grep -F /home/dev/.cache "$CAPTURE" | tr '\n' ' '))"; fi
teardown

# ── Case 10b: `host` no longer mounts the eleven straight from $HOME ────────
setup
printf '# schema-version: 3\nalpha=OFF\nbeta=OFF\ngamma=OFF\ngithub-cli=ON\ncopilot=ON\nkiro=ON\nclaude-code=ON\ncodex=ON\ngemini=ON\nqmd=ON\naws-cli=ON\nazure-cli=ON\nkubectl=ON\nyarn=ON\n' > "$SANDBOX_CONF"
for _d in "${BUILTIN_DIRS[@]}"; do mkdir -p "$HOME/$_d"; done
export AI_CONTAINER_GROUP=host
run_sandbox "$TMP/app"
if [[ "$RC" != 0 && ! -s "$CAPTURE" ]]; then
  pass "host group: no built-in config dir is mounted from \$HOME"; else fail "host group: launched (rc=$RC)"; fi
teardown

# ── Case 11: the REPOS mode gate accepts exactly three modes ──────────────────
# `[[ "$rmode" != "ro" && "$rmode" != "rw" && "$rmode" != "rwcopy" ]]` decides
# whether a repo may be mounted writable. Every mutant of it survived. Asserted
# from BOTH sides, and deliberately without registering anything: the mode gate
# runs BEFORE the registry lookup, so an accepted mode falls through to "is not
# a registered repo" — which is the observable that says the gate let it past.
# Rejecting a valid mode is the direction that costs nothing and hides forever;
# accepting an invalid one is the direction that widens the mount.
setup
export REPOS="acme:bogus"
run_sandbox "$TMP/app"
if grep -q "invalid mode 'bogus'" "$ERR"; then
  pass "REPOS: an unknown mode is refused by name"; else fail "REPOS: an unknown mode is refused by name"; fi
[[ $RC -ne 0 ]] && pass "REPOS: an unknown mode fails the launch" || fail "REPOS: an unknown mode fails the launch (rc=$RC)"
teardown
for _m in ro rw rwcopy; do
  setup
  export REPOS="acme:$_m"
  run_sandbox "$TMP/app"
  if ! grep -q 'invalid mode' "$ERR"; then
    pass "REPOS: :$_m is accepted by the mode gate"; else fail "REPOS: :$_m is accepted by the mode gate — a valid mode is being refused"; fi
  if grep -q 'is not a registered repo' "$ERR"; then
    pass "  … and reaches the registry check, so the gate really let it past"; else fail "  … and reaches the registry check, so the gate really let it past"; fi
  teardown
done

# ── Case 11: the group slice carries cloud CREDENTIALS, not package caches ────
# _copy_group_slice decides what a new group inherits. .aws/.azure/.kube are
# credentials and config — small, and inheriting them is the entire point of
# bootstrapping a group from the host. .yarn is a regenerable package cache
# (berry's reaches gigabytes), so it is group-MOUNTED but deliberately left out
# of the slice, exactly like .ai-tools, .rvm and .cache/ms-playwright.
#
# The .yarn assertion has to look for the host's FILE, not for the directory:
# run_container install -d's the group's .yarn whenever yarn=ON, so the
# directory exists either way and only its contents distinguish the two.
setup
printf '# schema-version: 3\nalpha=OFF\nbeta=OFF\ngamma=OFF\naws-cli=ON\nazure-cli=ON\nkubectl=ON\nyarn=ON\n' > "$SANDBOX_CONF"
mkdir -p "$HOME/.aws" "$HOME/.azure" "$HOME/.kube" "$HOME/.yarn"
printf 'aws-host\n'   > "$HOME/.aws/credentials"
printf 'azure-host\n' > "$HOME/.azure/msal_token_cache.json"
printf 'kube-host\n'  > "$HOME/.kube/config"
printf 'yarn-host\n'  > "$HOME/.yarn/marker"
printf 'machine example.com login me password host-secret\n' > "$HOME/.netrc"
export AI_CONTAINER_GROUP_INIT=from:host
run_sandbox "$TMP/app"
for _d in .aws/credentials .azure/msal_token_cache.json .kube/config; do
  if [[ -f "$GROUP_ROOT/$_d" ]]; then
    pass "from:host bootstrap copies $_d into the group"; else fail "from:host bootstrap copies $_d into the group"; fi
done
if [[ ! -e "$GROUP_ROOT/.yarn/marker" ]]; then
  pass "from:host bootstrap does NOT copy the .yarn cache"; else fail "from:host bootstrap does NOT copy the .yarn cache"; fi
# ~/.netrc is not one tool's file: yours can hold a login for any server, so it is
# never copied, although a group keeps one of its own for heroku-cli=ON.
if [[ ! -e "$GROUP_ROOT/.netrc" ]]; then
  pass "from:host bootstrap does NOT copy ~/.netrc, which can hold logins for any server"; else fail "from:host bootstrap copied ~/.netrc"; fi
teardown

# ── Case 12: a group bootstrapped from ANOTHER GROUP inherits the same slice ──
# from:<group> and from:host walk the same _copy_group_slice, but nothing
# asserted the group→group direction at all until now — a slice entry could be
# reachable from the host and not from a sibling group with every test green.
setup
printf '# schema-version: 3\nalpha=OFF\nbeta=OFF\ngamma=OFF\naws-cli=ON\nazure-cli=ON\nkubectl=ON\nyarn=ON\nclaude-code=ON\n' > "$SANDBOX_CONF"
SRC_ROOT="$HOME/.ai-containers/src"
DST_ROOT="$HOME/.ai-containers/derived"
mkdir -p "$SRC_ROOT/.aws" "$SRC_ROOT/.azure" "$SRC_ROOT/.kube" "$SRC_ROOT/.claude" "$SRC_ROOT/.yarn"
printf 'aws-from-src\n'   > "$SRC_ROOT/.aws/credentials"
printf 'azure-from-src\n' > "$SRC_ROOT/.azure/msal_token_cache.json"
printf 'kube-from-src\n'  > "$SRC_ROOT/.kube/config"
printf 'claude-from-src\n' > "$SRC_ROOT/.claude/SECRET"
printf 'yarn-from-src\n'  > "$SRC_ROOT/.yarn/marker"
printf 'netrc-from-src\n' > "$SRC_ROOT/.netrc"
# The host's copies must NOT be what lands in the derived group: from:<group>
# names a source, and silently preferring $HOME would defeat the whole point of
# keeping one group's credentials out of another's.
mkdir -p "$HOME/.aws"; printf 'aws-from-host\n' > "$HOME/.aws/credentials"
export AI_CONTAINER_GROUP=derived
export AI_CONTAINER_GROUP_INIT=from:src
run_sandbox "$TMP/app"
for _pair in ".aws/credentials:aws-from-src" ".azure/msal_token_cache.json:azure-from-src" \
             ".kube/config:kube-from-src" ".claude/SECRET:claude-from-src" ".netrc:netrc-from-src"; do
  _f="${_pair%%:*}"; _want="${_pair##*:}"
  if [[ "$(cat "$DST_ROOT/$_f" 2>/dev/null)" == "$_want" ]]; then
    pass "from:<group> bootstrap copies $_f from the source group"; else fail "from:<group> bootstrap copies $_f from the source group"; fi
done
if mounted "$DST_ROOT/.aws" "/home/dev/.aws"; then
  pass "from:<group>: the derived group's .aws is what gets mounted"; else fail "from:<group>: the derived group's .aws is what gets mounted"; fi
# The exclusion holds in BOTH directions, and the docs claim it in both. One
# function serves from:host and from:<group>, so this follows structurally —
# which is the reason to assert it rather than leave it inferred: a future
# special case for one direction would contradict the documentation silently.
if [[ ! -e "$DST_ROOT/.yarn/marker" ]]; then
  pass "from:<group> bootstrap does NOT copy the .yarn cache either"; else fail "from:<group> bootstrap does NOT copy the .yarn cache either"; fi
teardown

# ── Case 13: a JDK makes ~/.gradle and ~/.m2 group-scoped ─────────────────────
# Containers run with --rm, and these two hold the Gradle wrapper's
# distributions and every downloaded dependency, so without the mounts each
# start re-downloaded all of it (reported 2026-10-10: `./gradlew build` fetching
# Gradle again after a restart). The gate is ANY JVM key, not gradle=/maven=:
# gradlew and mvnw need only a JDK. The host copies make the "not from the bare
# host home" assertion load-bearing, as in Case 10.
JVM_CACHE_DIRS=(.gradle .m2)
setup
printf '# schema-version: 3\nalpha=OFF\nbeta=OFF\ngamma=OFF\nopenjdk=21.0.5\n' > "$SANDBOX_CONF"
for _d in "${JVM_CACHE_DIRS[@]}"; do mkdir -p "$HOME/$_d"; done
run_sandbox "$TMP/app"
for _d in "${JVM_CACHE_DIRS[@]}"; do
  if mounted "$GROUP_ROOT/$_d" "/home/dev/$_d"; then
    pass "JDK on: $_d mounted from the group root"; else fail "JDK on: $_d mounted from the group root"; fi
  if ! grep -qx -- "$HOME/$_d:/home/dev/$_d:rw" "$CAPTURE"; then
    pass "JDK on: $_d not mounted from the bare host home"; else fail "JDK on: $_d not mounted from the bare host home"; fi
done
teardown

# ── Case 13b: no JVM key → neither created nor mounted ────────────────────────
# `openjdk=OFF` is the literal a user writes, and must read as off like `openjdk=`.
setup
printf '# schema-version: 3\nalpha=OFF\nbeta=OFF\ngamma=OFF\nopenjdk=OFF\n' > "$SANDBOX_CONF"
run_sandbox "$TMP/app"
for _d in "${JVM_CACHE_DIRS[@]}"; do
  if [[ ! -e "$GROUP_ROOT/$_d" ]] && ! grep -q -- ":/home/dev/$_d:" "$CAPTURE"; then
    pass "no JVM key: $_d neither created nor mounted"; else fail "no JVM key: $_d neither created nor mounted"; fi
done
teardown

# ── Case 13c: a from:host bootstrap does not copy them ─────────────────────
# Caches, like .yarn: a group cloned from the host starts with an empty one
# rather than gigabytes of jars. The FILE is what tells the two apart, since
# the launch install -d's the directory either way.
setup
printf '# schema-version: 3\nalpha=OFF\nbeta=OFF\ngamma=OFF\nopenjdk=21.0.5\n' > "$SANDBOX_CONF"
for _d in "${JVM_CACHE_DIRS[@]}"; do mkdir -p "$HOME/$_d"; printf 'host\n' > "$HOME/$_d/marker"; done
export AI_CONTAINER_GROUP_INIT=from:host
run_sandbox "$TMP/app"
for _d in "${JVM_CACHE_DIRS[@]}"; do
  if [[ -d "$GROUP_ROOT/$_d" && ! -e "$GROUP_ROOT/$_d/marker" ]]; then
    pass "from:host bootstrap does NOT copy the $_d cache"; else fail "from:host bootstrap does NOT copy the $_d cache"; fi
done
teardown

# ── Hermeticity: the real home and repo are untouched ───────────────────────────
if [[ ! -e "$REAL_HOME/.ai-containers/default/.gamma" ]]; then
  pass "real home untouched"; else fail "real home untouched"; fi

# ── Case 13: a credential dir that is a SYMLINK on the host (dotfile managers,
# ~/.aws -> ~/Dropbox/aws) is copied as what it points to. cp -a kept the link,
# so the group's "copy" pointed at the host's real directory and the container
# mounted that read-write (bugs review ENV-3).
setup
printf '# schema-version: 3\nalpha=ON\nbeta=OFF\ngamma=OFF\naws-cli=ON\n' > "$SANDBOX_CONF"
mkdir -p "$TMP/dotfiles/aws" "$TMP/dotfiles/alpha"
printf 'aws-real\n' > "$TMP/dotfiles/aws/credentials"; printf 'alpha-real\n' > "$TMP/dotfiles/alpha/conf"
ln -s "$TMP/dotfiles/aws" "$HOME/.aws"
mkdir -p "$HOME/.config"; ln -s ../../dotfiles/alpha "$HOME/.config/alpha"
export AI_CONTAINER_GROUP_INIT=from:host
run_sandbox "$TMP/app"
if [[ -d "$GROUP_ROOT/.aws" && ! -L "$GROUP_ROOT/.aws" && -f "$GROUP_ROOT/.aws/credentials" ]] \
   && mounted "$GROUP_ROOT/.aws" "/home/dev/.aws" && ! grep -qF "$TMP/dotfiles" "$CAPTURE"; then
  pass "a symlinked ~/.aws is copied into the group as a directory, and the group copy is mounted"
else
  fail "symlinked ~/.aws (group .aws: $(ls -ld "$GROUP_ROOT/.aws" 2>&1); mounts: $(grep -F '.aws' "$CAPTURE" | tr '\n' ' '))"
fi
if [[ -d "$GROUP_ROOT/.config/alpha" && ! -L "$GROUP_ROOT/.config/alpha" && -f "$GROUP_ROOT/.config/alpha/conf" ]] \
   && mounted "$GROUP_ROOT/.config/alpha" "/home/dev/.config/alpha"; then
  pass "a tool's config_dir that is a relative symlink is seeded as a directory too"
else
  fail "symlinked config_dir (group: $(ls -ld "$GROUP_ROOT/.config/alpha" 2>&1); mounts: $(grep -F 'alpha' "$CAPTURE" | tr '\n' ' '))"
fi
printf 'agent-wrote\n' > "$GROUP_ROOT/.aws/credentials"
[[ "$(cat "$TMP/dotfiles/aws/credentials")" == aws-real ]] \
  && pass "writing the group copy leaves the host's real credentials alone" \
  || fail "the group copy is still the host directory"
teardown
# A refused identity is refused before anything is done: no group created, no
# credential copied (review of batch 2, F8).
setup
mkdir -p "$HOME/.aws"; printf 'x\n' > "$HOME/.aws/credentials"
printf '# schema-version: 3\nalpha=OFF\nbeta=OFF\ngamma=OFF\naws-cli=ON\n' > "$SANDBOX_CONF"
export AI_CONTAINER_GROUP_INIT=from:host
SANDBOX_UID=0 run_sandbox "$TMP/app"
if [[ "$RC" != 0 && ! -e "$GROUP_ROOT" ]] && grep -q 'must not run as root' "$ERR"; then
  pass "a root identity is refused before the group is created or credentials copied"
else
  fail "uid 0 refused late (rc=$RC; group exists: $([[ -e "$GROUP_ROOT" ]] && echo yes || echo no))"
fi
teardown
# The old copy of a RELATIVE link (GNU stow) left a dangling link in the group:
# it is replaced by a real copy, not stumbled over with `mkdir: File exists` on
# every launch (review of batch 2, F5).
setup
printf '# schema-version: 3\nalpha=ON\nbeta=OFF\ngamma=OFF\n' > "$SANDBOX_CONF"
mkdir -p "$TMP/dotfiles/alpha" "$HOME/.config" "$GROUP_ROOT/.config"
printf 'alpha-real\n' > "$TMP/dotfiles/alpha/conf"
ln -s ../../dotfiles/alpha "$HOME/.config/alpha"
ln -s ../../dotfiles/alpha "$GROUP_ROOT/.config/alpha"   # what cp -a made: dangling from inside the group
run_sandbox "$TMP/app"
if [[ -d "$GROUP_ROOT/.config/alpha" && ! -L "$GROUP_ROOT/.config/alpha" && -f "$GROUP_ROOT/.config/alpha/conf" ]] \
   && ! grep -q 'File exists' "$ERR" && mounted "$GROUP_ROOT/.config/alpha" "/home/dev/.config/alpha"; then
  pass "a dangling link an older copy left in the group is replaced by a real copy"
else
  fail "dangling group link (group: $(ls -ld "$GROUP_ROOT/.config/alpha" 2>&1); stderr: $(grep -E 'File exists|alpha' "$ERR" | tr '\n' ' '))"
fi
teardown
# A group seeded before this fix already holds such a link: its mount is named
# in a WARNING on every launch, with the copy that fixes it.
setup
printf '# schema-version: 3\nalpha=OFF\nbeta=OFF\ngamma=OFF\naws-cli=ON\n' > "$SANDBOX_CONF"
mkdir -p "$TMP/dotfiles/aws" "$GROUP_ROOT"; ln -s "$TMP/dotfiles/aws" "$GROUP_ROOT/.aws"
run_sandbox "$TMP/app"
grep -qF "WARNING: $GROUP_ROOT/.aws is a link out of the group" "$ERR" \
  && pass "a group path that links out of the group is named in a WARNING" \
  || fail "no WARNING for a group link out (stderr: $(tr '\n' ' ' < "$ERR"))"
teardown

# ── What else run_container decides from the group and the shell (GAP-2 slice 8) ─
# Claude Code's ~/.claude.json is made once, as `{}`, and never written over:
# it holds the agent's login and settings.
setup
unset CONTAINER_CPUS CONTAINER_MEMORY PREVIEW_PORTS SSH_SCOPE_DIR COPILOT_GITHUB_TOKEN REPO_VOLUME_PREFIX
printf '# schema-version: 3\nalpha=ON\nbeta=OFF\ngamma=OFF\nclaude-code=ON\n' > "$SANDBOX_CONF"
: > "$CAPTURE"; run_sandbox "$TMP/app"
[[ "$RC" -eq 0 && "$(cat "$GROUP_ROOT/.claude.json" 2>/dev/null)" == '{}' ]] && grep -qx -- "$GROUP_ROOT/.claude.json:/home/dev/.claude.json:rw" "$CAPTURE" \
  && pass "claude-code: a group with no .claude.json gets one holding {}, mounted" \
  || fail "claude-code: .claude.json not made ($(cat "$GROUP_ROOT/.claude.json" 2>&1); $(grep -F claude.json "$CAPTURE"))"
# A first launch makes the tool's config directory without the NOTE about a
# dangling link, which is for a link an older copy left, not for an absent one.
! grep -qF 'replacing the dangling link' "$ERR" \
  && pass "a config directory made on first use draws no NOTE about a dangling link" \
  || fail "a NOTE about a dangling link where there was none ($(grep -F dangling "$ERR"))"
# PREVIEW_PORTS: nothing is published without it.
if grep -qx -- '-p' "$CAPTURE"; then fail "a port was published with no PREVIEW_PORTS"; else pass "no PREVIEW_PORTS publishes no port"; fi
# The default-limits HINT is for a launch that sets neither CPUs nor memory.
grep -qF 'HINT: running at default limits' "$ERR" \
  && pass "neither CONTAINER_CPUS nor CONTAINER_MEMORY: the default-limits HINT" || fail "no default-limits HINT at the defaults"
# SSH_SCOPE_DIR is gone: it is named only when set.
! grep -qF 'SSH_SCOPE_DIR is no longer used' "$ERR" \
  && pass "no SSH_SCOPE_DIR: no note about it" || fail "a note about SSH_SCOPE_DIR, which is not set"
# No Ruby, no rvm volume: nothing asks docker for one.
! grep -qF 'rvm volume' "$ERR" && ! grep -qF '/.rvm' "$CAPTURE" \
  && pass "ruby off: no rvm volume asked for or mounted" || fail "ruby off, yet ($(grep -F rvm "$ERR" | head -1); $(grep -F .rvm "$CAPTURE"))"
printf '{"oauthAccount":"kept"}\n' > "$GROUP_ROOT/.claude.json"
: > "$CAPTURE"; run_sandbox "$TMP/app"
[[ "$RC" -eq 0 && "$(cat "$GROUP_ROOT/.claude.json")" == '{"oauthAccount":"kept"}' ]] \
  && pass "claude-code: an existing .claude.json is kept as it is" \
  || fail "claude-code: .claude.json written over ($(cat "$GROUP_ROOT/.claude.json"))"
# PREVIEW_PORTS publishes each entry.
: > "$CAPTURE"; PREVIEW_PORTS="3000 8080:80" run_sandbox "$TMP/app"
[[ "$(awk '$0 == "-p" { getline; printf "%s ", $0 }' "$CAPTURE")" == "3000 8080:80 " ]] \
  && pass "PREVIEW_PORTS publishes each entry with -p" \
  || fail "PREVIEW_PORTS (got: $(awk '$0 == "-p" { getline; printf "%s ", $0 }' "$CAPTURE"))"
: > "$CAPTURE"; CONTAINER_CPUS=2 run_sandbox "$TMP/app"
[[ "$RC" -eq 0 ]] && ! grep -qF 'HINT: running at default limits' "$ERR" \
  && pass "CONTAINER_CPUS set: no default-limits HINT" || fail "the default-limits HINT with CONTAINER_CPUS=2 (rc=$RC)"
: > "$CAPTURE"; SSH_SCOPE_DIR="$TMP/ssh" run_sandbox "$TMP/app"
[[ "$RC" -eq 0 ]] && grep -qF 'SSH_SCOPE_DIR is no longer used' "$ERR" \
  && pass "SSH_SCOPE_DIR set: the note says it is no longer used" || fail "no note for SSH_SCOPE_DIR"
teardown
# With Ruby, the group's rvm volume is mounted at ~/.rvm.
setup
unset CONTAINER_CPUS CONTAINER_MEMORY PREVIEW_PORTS SSH_SCOPE_DIR COPILOT_GITHUB_TOKEN REPO_VOLUME_PREFIX
printf '# schema-version: 3\nalpha=OFF\nbeta=OFF\ngamma=OFF\nruby=3.3.6\n' > "$SANDBOX_CONF"
cat > "$TMP/bin/docker" <<DOCKER
#!/usr/bin/env bash
source "$REPO_DIR/tests/lib-docker-mounts.sh"; mounts_as_v "\$@"; set -- "\${MOUNTS_AS_V[@]}"
if [[ "\$1" == "run" ]]; then shift; printf '%s\n' "\$@" > "$CAPTURE"; exit 0; fi
[[ "\$1" == volume && ( "\$*" == *-vartmp-* || "\$*" == *-cache-* ) ]] && exec bash "$REPO_DIR/tests/lib-fake-docker-volume.sh" "$TMP/volumes" "\$@"
[[ "\$1 \$2" == "volume inspect" ]] && exit 0
exit 1
DOCKER
: > "$CAPTURE"; run_sandbox "$TMP/app"
grep -qx -- 'ai-containers-rvm-default:/home/dev/.rvm' "$CAPTURE" && ! grep -qF 'no rvm volume' "$ERR" \
  && pass "ruby on: the group's rvm volume is mounted at ~/.rvm" \
  || fail "ruby on: no rvm mount ($(grep -F rvm "$ERR" | head -1); $(grep -F rvm "$CAPTURE"))"
teardown
# ~/.claude/sessions is each container's own: a tmpfs over the group's folder. Claude
# Code names a file there by its process id alone, which two containers of a group
# have in common, so one wrote over the other's and sessions vanished from its list.
# Docker sets the tmpfs up where a link leads, and makes a missing folder as root.
setup
unset CONTAINER_CPUS CONTAINER_MEMORY PREVIEW_PORTS SSH_SCOPE_DIR COPILOT_GITHUB_TOKEN REPO_VOLUME_PREFIX
cs_conf() { printf '%s\n' '# schema-version: 3' alpha=OFF beta=OFF gamma=OFF "$@" > "$SANDBOX_CONF"; }
cs_dir="$GROUP_ROOT/.claude/sessions" cs_at=/home/dev/.claude/sessions
cs_tmpfs() { awk 'prev == "--tmpfs" { printf "%s ", $0 } { prev = $0 }' "$CAPTURE"; }
cs_told() { grep '^AI_CLAUDE_SESSIONS=' "$CAPTURE.env"; }
cs_run() { : > "$CAPTURE"; : > "$CAPTURE.env"; : > "$CAPTURE.manifest"; run_sandbox "$TMP/app"; }
# The launch went on, with the tmpfs, and there is nothing else at its place or below it, nor
# in what the entrypoint compares: it would find the tmpfs there, and refuse to start.
cs_alone() { [[ "$RC" -eq 0 && "$(cs_tmpfs)" == "$cs_at:"* ]] && ! grep -qE -- ":$cs_at(/|:)" "$CAPTURE" && ! grep -qE -- "^$cs_at(/|\$)" "$CAPTURE.manifest"; }
cs_shared() { [[ "$RC" -eq 0 && -s "$CAPTURE" && -z "$(cs_tmpfs)$(cs_told)" ]]; }
cs_shown() { printf 'rc=%s; %s; manifest: %s; %s' "$RC" "$(grep -F "$cs_at" "$CAPTURE" | tr '\n' ' ')" "$(grep -F "$cs_at" "$CAPTURE.manifest" | tr '\n' ' ')" "$(grep -F sessions "$ERR" | tr '\n' ' ')"; }
cs_launcher() { mkdir -p "$1"; : > "$1/sandbox.sh"; : > "$1/sandbox-common.sh"; }
cs_conf claude-code=ON
# Only for an image whose entrypoint looks where the tmpfs landed, which its label says. With
# any other the group shares the folder as before, a link and all, and one line says so.
mkdir -p "$GROUP_ROOT/.claude"
for v in none other unasked; do
  case "$v" in none) export FAKE_SESSIONS_LABEL="" ;; other) export FAKE_SESSIONS_LABEL="<no value>" ;; unasked) unset FAKE_SESSIONS_LABEL ;; esac
  cs_run; cs_first=no; if cs_shared && [[ ! -e "$cs_dir" ]] && grep -q '^NOTE: .*~/.claude/sessions.* does not say that it can .*\./build\.sh' "$ERR"; then cs_first=yes; fi
  ln -s /tmp "$cs_dir"; cs_run; rm "$cs_dir"
  [[ "$cs_first" == yes ]] && cs_shared && mounted "$GROUP_ROOT/.claude" /home/dev/.claude \
    && pass "claude-code: an image without the check ($v) gets no tmpfs, and the launch says so and goes on" \
    || fail "claude-code: an image without the check, $v (first: $cs_first; then $(cs_shown))"
done
export FAKE_SESSIONS_LABEL=checked
( umask 022; SANDBOX_UID=4242 SANDBOX_GID=4343 cs_run; printf '%s' "$RC" > "$TMP/cs.rc" )
[[ "$(cat "$TMP/cs.rc")" == 0 && "$(cs_tmpfs)" == "$cs_at:uid=4242,gid=4343,mode=0700 " ]] \
  && pass "claude-code: the container gets a ~/.claude/sessions of its own, the sandbox user's alone" \
  || fail "claude-code: no ~/.claude/sessions of its own (rc=$(cat "$TMP/cs.rc"); tmpfs: '$(cs_tmpfs)')"
[[ "$(cs_told)" == "AI_CLAUDE_SESSIONS=$cs_at" ]] && ! grep -qF build.sh <(grep -F sessions "$ERR") \
  && pass "claude-code: the container's start-up is told which folder to check" || fail "claude-code: AI_CLAUDE_SESSIONS ('$(cs_told)')"
[[ -d "$cs_dir" && ! -L "$cs_dir" && "$(p_stat_mode "$cs_dir")" == 700 ]] && mounted "$GROUP_ROOT/.claude" /home/dev/.claude \
  && pass "claude-code: the group's own folder is made before docker makes it as root, and the rest of ~/.claude is the group's" \
  || fail "claude-code: the group's folder ($(ls -ld "$cs_dir" 2>&1); $(cs_shown))"
# What the group's folder holds is left as it is, and its mode. The tmpfs is the agent's: yours,
# or whom SANDBOX_UID and SANDBOX_GID name, as run-all.sh has them where the suite runs as root.
printf 'old\n' > "$cs_dir/340.json"; chmod 755 "$cs_dir"
cs_run
cs_alone && [[ "$(cs_tmpfs)" == "$cs_at:uid=${SANDBOX_UID:-$(id -u)},gid=${SANDBOX_GID:-$(id -g)},mode=0700 " && "$(cat "$cs_dir/340.json")" == old && "$(p_stat_mode "$cs_dir")" == 755 ]] \
  && pass "claude-code: a folder that is there is not touched" \
  || fail "claude-code: the group's folder was changed ($(ls -la "$cs_dir"); $(cs_shown))"
rm -r "$cs_dir"
# Another launch of the group makes the folder in the same moment: mkdir finds it there.
printf '#!/usr/bin/env bash\nPATH=%q\nif [[ "$*" == %q ]]; then mkdir "$@"; fi\nexec mkdir "$@"\n' "${PATH#"$TMP/bin:"}" "$cs_dir" > "$TMP/bin/mkdir"; chmod +x "$TMP/bin/mkdir"
cs_run; rm "$TMP/bin/mkdir"
cs_alone && [[ -d "$cs_dir" ]] && pass "claude-code: two launches that make the group's folder at once both go on" \
  || fail "claude-code: the folder made by another launch ($(cs_shown); $(tail -3 "$ERR" | tr '\n' ' '))"

# What an agent can leave in the group's folder, and what protects it on the host: mounts that
# would land where the tmpfs is. None does, whichever way the launch comes to it, and where
# another mount of the launch shows the same folder, that one has them.
cs_repo() { mkdir -p "$1/objects" "$1/refs/heads" "$1/hooks"; printf 'ref: refs/heads/main\n' > "$1/HEAD"; printf '[core]\n\trepositoryformatversion = 0\n%b' "${2:-}" > "$1/config"; }
for v in launcher launcher-deep launcher-deep-ro launcher-outer repo-named repo-named-outer repo-mounted repo-twice repo-hooks repo-linked; do
  rm -rf "$GROUP_ROOT/.claude" "$TMP/own" "$TMP/app"; mkdir -p "$cs_dir" "$TMP/app/sub"; cs_want=""
  case "$v" in
    launcher) cs_launcher "$cs_dir/x"; cs_launcher "$cs_dir/y" ;;
    # Too deep for the search from ~/.claude, and found through another mount.
    launcher-deep) cs_launcher "$cs_dir/1/2/3/4/5/6/7/l"; export EXTRA_MOUNTS="$cs_dir/1/2/3/4/5/6/7"; cs_want="$cs_dir/1/2/3/4/5/6/7/l:/workspace/7/l:ro" ;;
    launcher-deep-ro) cs_launcher "$cs_dir/1/2/3/4/5/6/7/l"; export EXTRA_MOUNTS="$cs_dir/1/2/3/4/5/6/7:ro"; cs_want="$cs_dir/1/2/3/4/5/6/7:/workspace/7:ro" ;;
    # Too deep for the search of the outer mount, and found from ~/.claude.
    launcher-outer) cs_launcher "$cs_dir/1/2/3/4/l"; export EXTRA_MOUNTS="$GROUP_ROOT"; cs_want="$cs_dir/1/2/3/4/l:/workspace/default/.claude/sessions/1/2/3/4/l:ro" ;;
    # The host's git uses it: a .git file of the project names it.
    repo-named) cs_repo "$cs_dir/r.git"; printf 'gitdir: %s\n' "$cs_dir/r.git" > "$TMP/app/sub/.git" ;;
    repo-named-outer) cs_repo "$cs_dir/r.git"; printf 'gitdir: %s\n' "$cs_dir/r.git" > "$TMP/app/sub/.git"; export EXTRA_MOUNTS="$GROUP_ROOT"
      cs_want="$cs_dir/r.git/config:/workspace/default/.claude/sessions/r.git/config:ro" ;;
    repo-mounted) cs_repo "$cs_dir/1/r/.git"; export EXTRA_MOUNTS="$cs_dir/1"; cs_want="$cs_dir/1/r/.git/config:/workspace/1/r/.git/config:ro" ;;
    repo-twice) cs_repo "$cs_dir/1/r/.git"; printf 'gitdir: %s\n' "$cs_dir/1/r/.git" > "$TMP/app/sub/.git"; export EXTRA_MOUNTS="$cs_dir/1 $cs_dir/1/r"
      cs_want="$cs_dir/1/r/.git/hooks:/workspace/r/.git/hooks:ro" ;;
    # The group's ~/.claude is the repository, and its hooks for a push are in that folder.
    repo-hooks) cs_repo "$GROUP_ROOT/.claude" '\thooksPath = sessions\n'; printf 'gitdir: %s\n' "$GROUP_ROOT/.claude" > "$TMP/app/sub/.git"
      cs_want="$GROUP_ROOT/.claude/config:/home/dev/.claude/config:ro" ;;
    # A ~/.claude that is a link out of the group is searched for repositories.
    repo-linked) cs_repo "$cs_dir/r/.git"; mv "$GROUP_ROOT/.claude" "$TMP/own"; ln -s "$TMP/own" "$GROUP_ROOT/.claude" ;;
  esac
  cs_run; unset EXTRA_MOUNTS
  cs_alone && { [[ -z "$cs_want" ]] || grep -qxF -- "$cs_want" "$CAPTURE"; } \
    && pass "claude-code: what protects what is in the group's folder lands at no place of the tmpfs ($v)" \
    || fail "claude-code: what is in the group's folder, $v ($(cs_shown); wanted: $cs_want; $(grep ERROR "$ERR"))"
done
# Where letters count, a folder in other letters is another one: the container reaches it, and
# a launcher in it is read-only. (Where they do not: tests/test-git-internals-ro-casefold.sh.)
rm -rf "$GROUP_ROOT/.claude" "$TMP/app"; mkdir -p "$cs_dir" "$TMP/app"; cs_launcher "$GROUP_ROOT/.claude/Sessions/x"
if [[ -d "$cs_dir/x" ]]; then printf 'SKIP: letters do not count here\n'
else
  cs_run
  cs_alone && grep -qxF -- "$GROUP_ROOT/.claude/Sessions/x:/home/dev/.claude/Sessions/x:ro" "$CAPTURE" \
    && pass "claude-code: a launcher in .claude/Sessions, another folder here, is read-only" \
    || fail "claude-code: a launcher in .claude/Sessions ($(grep -F Sessions "$CAPTURE" | tr '\n' ' '))"
fi
# And nothing else is another than with an image that gets no tmpfs, whose mounts are those of
# the launcher before there was one: the same flags but for the tmpfs, its variable, and what
# is different at each launch.
cs_flags() { grep -v "^-e\$\|^--tmpfs\$\|^$cs_at:uid=\|^AI_CLAUDE_SESSIONS=\|/run/ai-launcher\|^AI_LAUNCHER_ANCHOR=\|tmpslot=\|^AI_AGENT_TMPDIR=" "$CAPTURE"; }
rm -rf "$GROUP_ROOT/.claude" "$TMP/app"; cs_repo "$TMP/app/.git"; cs_repo "$GROUP_ROOT/.claude/plugins/p.git"; printf 'gitdir: %s\n' "$GROUP_ROOT/.claude/plugins/p.git" > "$GROUP_ROOT/.claude/plugins/.git"
mkdir "$TMP/app/sub"; printf 'gitdir: %s\n' "$GROUP_ROOT/.claude/plugins/p.git" > "$TMP/app/sub/.git"; cs_launcher "$TMP/app/.ai-containers"; cs_launcher "$GROUP_ROOT/.claude/l"
export CONTAINER_NAME=cs; FAKE_SESSIONS_LABEL="" cs_run; FAKE_SESSIONS_LABEL="" cs_run; cs_shared && cs_flags > "$TMP/cs.without"
cs_run; unset CONTAINER_NAME; cs_alone && cs_flags > "$TMP/cs.with"
[[ "$(grep -c ':ro$' "$TMP/cs.with")" -ge 8 ]] && cmp -s "$TMP/cs.without" "$TMP/cs.with" \
  && pass "claude-code: the flags for docker are the same as without the tmpfs, but for it" \
  || fail "claude-code: other flags than without the tmpfs ($(diff "$TMP/cs.without" "$TMP/cs.with" | head -5 | tr '\n' ' '))"
rm -rf "$GROUP_ROOT/.claude" "$TMP/app"; mkdir -p "$GROUP_ROOT/.claude" "$TMP/app"

# A link, or a file: docker would mount the tmpfs wherever the link leads, so the launch is refused.
for v in link dangling-link file; do
  case "$v" in link) ln -s /tmp "$cs_dir" ;; dangling-link) ln -s nowhere "$cs_dir" ;; file) : > "$cs_dir" ;; esac
  cs_run
  [[ "$RC" -ne 0 && ! -s "$CAPTURE" && ! -e "$GROUP_ROOT/.claude/nowhere" ]] && grep -qF "ERROR: $cs_dir is not a directory" "$ERR" \
    && pass "claude-code: a $v in place of the group's folder refuses the launch, and is named" \
    || fail "claude-code: a $v in place of the group's folder ($(cs_shown))"
  rm "$cs_dir"
done
# A mount of your own at that place, or below it, however it is written: no tmpfs, so that what
# is in it is found and protected as in any other, and the launch names it.
for v in .claude/sessions .claude/sessions/ .claude//sessions .claude/./sessions .claude/x/../sessions .claude/sessions/sub .claude//sessions/./sub .claude/sessions/x/../sub; do
  printf 'repo=acme/own\nconfig_dir=%s\n' "$v" > "$TOOLS_D_DIR/own.conf"
  cs_conf claude-code=ON own=ON; mkdir -p "$GROUP_ROOT/.claude/x" "$cs_dir/x"; cs_launcher "$cs_dir/sub/deep/l"; cs_run
  cs_src="$cs_dir"; [[ "$v" != *sub ]] || cs_src="$cs_dir/sub"
  cs_shared && mounted "$cs_src" "/home/dev/$v" && grep -qF "NOTE: the group shares ~/.claude/sessions, as before: $cs_src at /home/dev/$v is mounted there" "$ERR" \
    && grep -qE -- "^$cs_dir/sub/deep/l:/home/dev/.*/deep/l:ro\$" "$CAPTURE" \
    && pass "claude-code: with config_dir=$v the group shares the folder, and a launcher in it is read-only" \
    || fail "claude-code: config_dir=$v ($(cs_shown))"
  rm -rf "$GROUP_ROOT/.claude"
done
# One beside it is no such mount.
printf 'repo=acme/own\nconfig_dir=.claude/sessions2\n' > "$TOOLS_D_DIR/own.conf"; cs_run
cs_alone && mounted "$GROUP_ROOT/.claude/sessions2" /home/dev/.claude/sessions2 \
  && pass "claude-code: a mount beside that place leaves the container its own folder" || fail "claude-code: config_dir=.claude/sessions2 ($(cs_shown))"
rm -r "$TOOLS_D_DIR/own.conf" "$GROUP_ROOT/.claude"
cs_conf claude-code=OFF; cs_run
unset FAKE_SESSIONS_LABEL
cs_shared && [[ ! -e "$GROUP_ROOT/.claude" ]] \
  && pass "claude-code=OFF: no folder and no tmpfs" || fail "claude-code=OFF ($(cs_shown); $(ls -ld "$GROUP_ROOT/.claude" 2>&1))"
teardown
# GITLAB_TOKEN and GITLAB_HOST, which glab reads, go in only where the project
# turned glab on: a token exported on the host for other tools is not handed to
# every container. Each is a launcher -e like any other, so container.env can set
# one only where the host does not (tests/test-env-file.sh: E5).
setup
unset CONTAINER_CPUS CONTAINER_MEMORY PREVIEW_PORTS SSH_SCOPE_DIR COPILOT_GITHUB_TOKEN REPO_VOLUME_PREFIX GITLAB_TOKEN GITLAB_HOST
gl_passed() { [[ -s "$CAPTURE" ]] && grep -E '^GITLAB_(TOKEN|HOST)=' "$CAPTURE.env" | sort | tr '\n' ' '; }
for v in ON 1.141.0; do
  printf '# schema-version: 3\nalpha=OFF\nbeta=OFF\ngamma=OFF\ngitlab-cli=%s\n' "$v" > "$SANDBOX_CONF"
  : > "$CAPTURE"; GITLAB_TOKEN=glpat-host GITLAB_HOST=gitlab.example.com run_sandbox "$TMP/app"
  [[ "$RC" -eq 0 && "$(gl_passed)" == 'GITLAB_HOST=gitlab.example.com GITLAB_TOKEN=glpat-host ' ]] \
    && ! grep -qF glpat-host "$CAPTURE" \
    && pass "gitlab-cli=$v: the host's GITLAB_TOKEN and GITLAB_HOST are passed, the token's value in no argument of docker's" \
    || fail "gitlab-cli=$v: passed '$(gl_passed)' (rc=$RC; $(grep -cF glpat-host "$CAPTURE") argument(s) hold the token)"
done
: > "$CAPTURE"; GITLAB_TOKEN=glpat-host run_sandbox "$TMP/app"
[[ "$RC" -eq 0 && "$(gl_passed)" == 'GITLAB_HOST=gitlab.com GITLAB_TOKEN=glpat-host ' ]] \
  && pass "gitlab-cli on: a token alone goes in with GITLAB_HOST=gitlab.com, not to whatever server a login made glab's default" \
  || fail "gitlab-cli on, token only: passed '$(gl_passed)' (rc=$RC)"
: > "$CAPTURE"; GITLAB_HOST=gitlab.example.com run_sandbox "$TMP/app"
[[ "$RC" -eq 0 && "$(gl_passed)" == 'GITLAB_HOST=gitlab.example.com ' ]] \
  && pass "gitlab-cli on: a GITLAB_HOST with no token is passed too" \
  || fail "gitlab-cli on, GITLAB_HOST only: passed '$(gl_passed)' (rc=$RC)"
: > "$CAPTURE"; GITLAB_TOKEN='' run_sandbox "$TMP/app"
[[ "$RC" -eq 0 && -s "$CAPTURE" && -z "$(gl_passed)" ]] \
  && pass "gitlab-cli on, no GITLAB_HOST and an empty GITLAB_TOKEN: neither is passed" || fail "gitlab-cli on, neither set: passed '$(gl_passed)' (rc=$RC)"
for v in gitlab-cli=OFF gitlab=ON; do
  printf '# schema-version: 3\nalpha=OFF\nbeta=OFF\ngamma=OFF\n%s\n' "$v" > "$SANDBOX_CONF"
  : > "$CAPTURE"; GITLAB_TOKEN=glpat-host GITLAB_HOST=gitlab.example.com run_sandbox "$TMP/app"
  [[ "$RC" -eq 0 && -s "$CAPTURE" && -z "$(gl_passed)" ]] \
    && pass "$v, no glab: the host's GITLAB_TOKEN and GITLAB_HOST stay on the host" \
    || fail "$v: passed '$(gl_passed)' (rc=$RC)"
done
teardown
# heroku-cli: `heroku login` writes ~/.netrc, a file directly in the home, so the
# group keeps that one file, and its plugins' folder. Yours is not touched: it can
# hold logins for other servers.
setup
unset CONTAINER_CPUS CONTAINER_MEMORY PREVIEW_PORTS SSH_SCOPE_DIR COPILOT_GITHUB_TOKEN REPO_VOLUME_PREFIX HEROKU_API_KEY
printf 'machine example.com login me password host-secret\n' > "$HOME/.netrc"
hk_passed() { [[ -s "$CAPTURE" ]] && grep -E '^HEROKU_' "$CAPTURE.env" | sort | tr '\n' ' '; }
hk_quiet='HEROKU_DISABLE_AUTOUPDATE=1 HEROKU_SKIP_NEW_VERSION_CHECK=1 '
for v in ON 11.15.0; do
  printf '# schema-version: 3\nalpha=OFF\nbeta=OFF\ngamma=OFF\nheroku-cli=%s\n' "$v" > "$SANDBOX_CONF"
  rm -f "$GROUP_ROOT/.netrc"; : > "$CAPTURE"; ( umask 022; run_sandbox "$TMP/app"; printf '%s' "$RC" > "$TMP/hk.rc" )
  [[ "$(cat "$TMP/hk.rc")" == 0 && -f "$GROUP_ROOT/.netrc" && ! -s "$GROUP_ROOT/.netrc" && "$(p_stat_mode "$GROUP_ROOT/.netrc")" == 600 ]] \
    && grep -qx -- "$GROUP_ROOT/.netrc:/home/dev/.netrc:rw" "$CAPTURE" \
    && pass "heroku-cli=$v: the group gets an empty ~/.netrc of its own, mode 600, mounted writable" \
    || fail "heroku-cli=$v: ~/.netrc (rc=$(cat "$TMP/hk.rc"); $(ls -l "$GROUP_ROOT/.netrc" 2>&1); $(grep -F netrc "$CAPTURE"))"
  mounted "$GROUP_ROOT/.local/share/heroku" "/home/dev/.local/share/heroku" \
    && pass "heroku-cli=$v: the CLI's plugins live in the group" || fail "heroku-cli=$v: ~/.local/share/heroku is not the group's"
  [[ "$(hk_passed)" == "$hk_quiet" ]] \
    && pass "heroku-cli=$v: its background updater and its advice to run npm are off, with no key to pass" \
    || fail "heroku-cli=$v: passed '$(hk_passed)'"
done
printf 'machine api.heroku.com login a password kept\n' > "$GROUP_ROOT/.netrc"
: > "$CAPTURE"; HEROKU_API_KEY='' run_sandbox "$TMP/app"
[[ "$RC" -eq 0 && "$(cat "$GROUP_ROOT/.netrc")" == 'machine api.heroku.com login a password kept' && "$(hk_passed)" == "$hk_quiet" ]] \
  && grep -qx -- "$GROUP_ROOT/.netrc:/home/dev/.netrc:rw" "$CAPTURE" \
  && pass "heroku-cli on, an empty HEROKU_API_KEY: a login already in the group is kept, and mounted" \
  || fail "heroku-cli on: the group's login ($(cat "$GROUP_ROOT/.netrc"); $(grep -F netrc "$CAPTURE"); passed '$(hk_passed)')"
# With a key, the group's login stays out: git reads ~/.netrc before it asks the CLI
# for the key, so a deploy would use the login, and the agent could read it: a key
# with fewer rights would limit nothing.
: > "$CAPTURE"; HEROKU_API_KEY=HRKU-host run_sandbox "$TMP/app"
[[ "$RC" -eq 0 && -s "$CAPTURE" && "$(cat "$GROUP_ROOT/.netrc")" == 'machine api.heroku.com login a password kept' ]] && ! grep -qF netrc "$CAPTURE" \
  && pass "heroku-cli on with a HEROKU_API_KEY: the group's login is not mounted, and is kept for the others" \
  || fail "heroku-cli on with a key: the group's login ($(cat "$GROUP_ROOT/.netrc"); $(grep -F netrc "$CAPTURE"))"
mounted "$GROUP_ROOT/.local/share/heroku" "/home/dev/.local/share/heroku" \
  && pass "heroku-cli on with a HEROKU_API_KEY: the plugins are still the group's" || fail "heroku-cli on with a key: ~/.local/share/heroku is not the group's"
[[ "$(hk_passed)" == "HEROKU_API_KEY=HRKU-host $hk_quiet" ]] && ! grep -qF HRKU-host "$CAPTURE" \
  && pass "heroku-cli on: the host's HEROKU_API_KEY is passed, its value in no argument of docker's" \
  || fail "heroku-cli on: passed '$(hk_passed)' ($(grep -cF HRKU-host "$CAPTURE") argument(s) hold the key)"
[[ "$(cat "$HOME/.netrc")" == 'machine example.com login me password host-secret' ]] && ! grep -qF "$HOME/.netrc:" "$CAPTURE" \
  && pass "heroku-cli on: your own ~/.netrc is neither mounted nor changed" || fail "heroku-cli on: the host's ~/.netrc was used"
printf '# schema-version: 3\nalpha=OFF\nbeta=OFF\ngamma=OFF\nheroku-cli=OFF\n' > "$SANDBOX_CONF"
: > "$CAPTURE"; HEROKU_API_KEY=HRKU-host run_sandbox "$TMP/app"
[[ "$RC" -eq 0 && -s "$CAPTURE" && -z "$(hk_passed)" ]] && ! grep -qF -e netrc -e share/heroku "$CAPTURE" \
  && pass "heroku-cli=OFF: the key stays on the host, and the group's login is not mounted" \
  || fail "heroku-cli=OFF: passed '$(hk_passed)'; $(grep -F -e netrc -e share/heroku "$CAPTURE" | tr '\n' ' ') (rc=$RC)"
teardown
# COPILOT_GITHUB_TOKEN comes from the group's gh login when Copilot is on and
# none is set; without one, a HINT says how to log in.
setup
unset CONTAINER_CPUS CONTAINER_MEMORY PREVIEW_PORTS SSH_SCOPE_DIR COPILOT_GITHUB_TOKEN REPO_VOLUME_PREFIX
mkdir -p "$GROUP_ROOT/.config/gh"
printf 'github.com:\n    oauth_token: gho_test8\n    user: me\n' > "$GROUP_ROOT/.config/gh/hosts.yml"
printf '# schema-version: 3\nalpha=OFF\nbeta=OFF\ngamma=OFF\ncopilot=ON\n' > "$SANDBOX_CONF"
: > "$CAPTURE"; run_sandbox "$TMP/app"
grep -qx 'COPILOT_GITHUB_TOKEN=gho_test8' "$CAPTURE.env" && ! grep -qF gho_test8 "$CAPTURE" && ! grep -qF 'No gh auth token' "$ERR" \
  && pass "copilot on: the token comes from the group's gh hosts.yml, its value in no argument of docker's (LNCH-40), with no HINT" \
  || fail "copilot on: no token from hosts.yml ($(grep -c COPILOT_GITHUB_TOKEN "$CAPTURE"); $(grep -F HINT "$ERR" | head -1))"
: > "$CAPTURE"; COPILOT_GITHUB_TOKEN=gho_mine8 run_sandbox "$TMP/app"
grep -qx 'COPILOT_GITHUB_TOKEN=gho_mine8' "$CAPTURE.env" && ! grep -qF gho_ "$CAPTURE" && ! grep -qF gho_test8 "$CAPTURE.env" \
  && pass "copilot on: a COPILOT_GITHUB_TOKEN that is set wins over the group's" \
  || fail "copilot on: the token set was not the one passed"
rm -f "$GROUP_ROOT/.config/gh/hosts.yml"
: > "$CAPTURE"; run_sandbox "$TMP/app"
[[ "$RC" -eq 0 ]] && ! grep -qE '^COPILOT_GITHUB_TOKEN(=|$)' "$CAPTURE" && grep -qF 'No gh auth token found for group "default"' "$ERR" \
  && pass "copilot on, no gh login: no token, and a HINT to log in" \
  || fail "copilot on without a login ($(grep -cE '^COPILOT_GITHUB_TOKEN(=|$)' "$CAPTURE"); $(grep -F HINT "$ERR" | head -1))"
printf 'github.com:\n    oauth_token: gho_test8\n' > "$GROUP_ROOT/.config/gh/hosts.yml"
printf '# schema-version: 3\nalpha=OFF\nbeta=OFF\ngamma=OFF\ncopilot=OFF\n' > "$SANDBOX_CONF"
: > "$CAPTURE"; run_sandbox "$TMP/app"
[[ "$RC" -eq 0 ]] && ! grep -qE '^COPILOT_GITHUB_TOKEN(=|$)' "$CAPTURE" && ! grep -qF 'No gh auth token' "$ERR" \
  && pass "copilot off: the group's token is not passed, and no HINT" \
  || fail "copilot off, yet ($(grep -cE '^COPILOT_GITHUB_TOKEN(=|$)' "$CAPTURE"); $(grep -F HINT "$ERR" | head -1))"
rm -f "$GROUP_ROOT/.config/gh/hosts.yml"
: > "$CAPTURE"; run_sandbox "$TMP/app"
[[ "$RC" -eq 0 ]] && ! grep -qF 'No gh auth token' "$ERR" \
  && pass "copilot off, no gh login: no HINT" || fail "copilot off: a HINT to log in for Copilot"
# The group's .config/gh is the agent's ~/.config/gh, so hosts.yml is the
# agent's to replace (bugs review LNCH-29). A link to the host's own hosts.yml
# handed the container the host's token; a file it cannot read ended every
# launch of the group under set -e. Each is a WARNING now, with no token, rc 0.
printf '# schema-version: 3\nalpha=OFF\nbeta=OFF\ngamma=OFF\ncopilot=ON\n' > "$SANDBOX_CONF"
mkdir -p "$HOME/.config/gh"
printf 'github.com:\n    oauth_token: gho_HOST8\n' > "$HOME/.config/gh/hosts.yml"
ln -s "$HOME/.config/gh/hosts.yml" "$GROUP_ROOT/.config/gh/hosts.yml"
: > "$CAPTURE"; run_sandbox "$TMP/app"
[[ "$RC" -eq 0 && -s "$CAPTURE" ]] && ! grep -qE '^COPILOT_GITHUB_TOKEN(=|$)' "$CAPTURE" \
  && grep -qF "WARNING: $GROUP_ROOT/.config/gh/hosts.yml is a link or not a regular file" "$ERR" \
  && pass "LNCH-29: a hosts.yml that is a link is not followed: no token, a WARNING, the launch goes on" \
  || fail "LNCH-29: a linked hosts.yml (rc=$RC; $(grep -cE '^COPILOT_GITHUB_TOKEN(=|$)' "$CAPTURE"); $(grep -F hosts.yml "$ERR" | head -1))"
rm -f "$GROUP_ROOT/.config/gh/hosts.yml"; mkfifo "$GROUP_ROOT/.config/gh/hosts.yml"
: > "$CAPTURE"; run_sandbox "$TMP/app"
[[ "$RC" -eq 0 && -s "$CAPTURE" ]] && ! grep -qE '^COPILOT_GITHUB_TOKEN(=|$)' "$CAPTURE" \
  && grep -qF "WARNING: $GROUP_ROOT/.config/gh/hosts.yml is a link or not a regular file" "$ERR" \
  && pass "LNCH-29: a hosts.yml that is a FIFO is not opened: no token, a WARNING, the launch goes on" \
  || fail "LNCH-29: a FIFO hosts.yml (rc=$RC; $(grep -F hosts.yml "$ERR" | head -1))"
rm -f "$GROUP_ROOT/.config/gh/hosts.yml"
printf 'github.com:\n    oauth_token: gho_test8\n' > "$GROUP_ROOT/.config/gh/hosts.yml"
chmod 000 "$GROUP_ROOT/.config/gh/hosts.yml"
if [[ -r "$GROUP_ROOT/.config/gh/hosts.yml" ]]; then
  printf 'SKIP: LNCH-29 the unreadable-hosts.yml check: mode 000 is still readable here (root)\n'
else
  : > "$CAPTURE"; run_sandbox "$TMP/app"
  [[ "$RC" -eq 0 && -s "$CAPTURE" ]] && ! grep -qE '^COPILOT_GITHUB_TOKEN(=|$)' "$CAPTURE" \
    && grep -qF "WARNING: $GROUP_ROOT/.config/gh/hosts.yml cannot be read" "$ERR" \
    && pass "LNCH-29: a hosts.yml that cannot be read is a WARNING, not the end of the launch" \
    || fail "LNCH-29: an unreadable hosts.yml (rc=$RC; $(tr '\n' ' ' < "$ERR" | cut -c1-300))"
fi
chmod 600 "$GROUP_ROOT/.config/gh/hosts.yml"
teardown

# ── LNCH-29's read, against a sibling container that swaps hosts.yml (review of its fix) ──
# The group's .config/gh is shared by every container of the group, so one can
# swap hosts.yml while a launch reads it. The function is run alone here.
GT="$(mktemp -d)" || { printf 'SCAFFOLD-FAILED: mktemp -d\n'; exit 1; }
{ printf '_tp_cmd="" _tp_path=$'"'"'\\n'"'"'\n'
  awk '/^_gh_read_prog=/ { p = 1 } p { print } p && /^  fi'"'"'$/ { exit }' "$REPO_DIR/sandbox.sh"
  for fn in _term _q _timeout_prefix _group_gh_token; do
    awk -v f="$fn() {" 'index($0, f) == 1 { p = 1 } p { print } p && /^}/ { exit }' "$REPO_DIR/sandbox.sh"
  done; } > "$GT/fns.sh"
grep -q '^_group_gh_token() {' "$GT/fns.sh" && grep -q '^_gh_read_prog=' "$GT/fns.sh" \
  || { printf 'SCAFFOLD-FAILED: _group_gh_token not extracted\n'; exit 1; }
mkdir -p "$GT/gh" "$GT/host" "$GT/bin"
printf 'github.com:\n    oauth_token: gho_HOSTX\n' > "$GT/host/hosts.yml"
printf 'github.com:\n    oauth_token: gho_GROUPX\n' > "$GT/reg"
cp "$GT/reg" "$GT/gh/hosts.yml"
# A FIFO swapped in between the launcher's check and the open is read under a
# bound, not waited on for ever. The swap is made by a `timeout` on PATH, which
# the bounded read runs, just before it runs the real one: a read without the
# bound never swaps, and takes the token.
# The real one is chosen as the launcher chooses it (sandbox.sh: `_timeout_prefix()`:
# one that takes an argument that is not UTF-8), and the wrapper takes each of
# the names it looks for.
real_to=""
for c in gtimeout timeout gnutimeout; do
  command -v "$c" >/dev/null 2>&1 && "$c" -k 2 5 bash -c : $'\xff' >/dev/null 2>&1 && { real_to="$(command -v "$c")"; break; }
done
if [[ -z "$real_to" ]]; then
  printf 'SKIP: LNCH-29 the bounded hosts.yml read: no timeout(1) here, so the launch does not bound it either\n'
else
  for c in gtimeout timeout gnutimeout; do
    cat > "$GT/bin/$c" <<TO
#!/usr/bin/env bash
for a in "\$@"; do
  if [[ "\$a" == "$GT/gh/hosts.yml" && -n "\${SWAP_FIFO:-}" ]]; then rm -f "\$a"; mkfifo "\$a"; fi
  if [[ "\$a" == "$GT/gh/hosts.yml" && -n "\${SWAP_LINK:-}" ]]; then rm -f "\$a"; ln -s "$GT/host/hosts.yml" "\$a"; fi
done
exec "$real_to" "\$@"
TO
    chmod +x "$GT/bin/$c"
  done
  t0=$SECONDS
  out="$(PATH="$GT/bin:$PATH" SWAP_FIFO=1 bash -c 'set -euo pipefail; source "$1"; _group_gh_token "$2"' _ "$GT/fns.sh" "$GT/gh/hosts.yml" 2>"$GT/err")"; rc=$?
  [[ "$rc" == 0 && -z "$out" && $(( SECONDS - t0 )) -lt 15 ]] && grep -qF 'could not be read within 5 s' "$GT/err" \
    && pass "LNCH-29 a FIFO swapped in after the check is read under a bound: no token, a WARNING, the launch goes on" \
    || fail "LNCH-29 a FIFO swapped in after the check (rc=$rc; out=$out; $(( SECONDS - t0 )) s; $(head -c 300 "$GT/err"))"
  rm -f "$GT/gh/hosts.yml"; cp "$GT/reg" "$GT/gh/hosts.yml"
  # A link to the host's own hosts.yml swapped in between the check and the
  # open: the open is not the file judged, by its inode, and nothing is read.
  out="$(PATH="$GT/bin:$PATH" SWAP_LINK=1 bash -c 'set -euo pipefail; source "$1"; _group_gh_token "$2"' _ "$GT/fns.sh" "$GT/gh/hosts.yml" 2>"$GT/err")"; rc=$?
  [[ "$rc" == 0 && -z "$out" ]] && grep -qF 'changed while it was being opened' "$GT/err" \
    && pass "LNCH-29 a link swapped in between the check and the open is caught by the opened file's inode: no token" \
    || fail "LNCH-29 a link swapped in after the check (rc=$rc; out=$out; $(head -c 300 "$GT/err"))"
  rm -f "$GT/gh/hosts.yml"; cp "$GT/reg" "$GT/gh/hosts.yml"
fi
# The open is checked to be the file the name names: swapped to a link to the
# host's file just before the open and back just after, the name looks as it
# did and only that check sees the swap. Raced: a sibling swaps without pause.
# What is asserted is that the host's token is never read. That some reads take
# the group's is no promise of the launcher's, which may refuse every one while
# the file changes under it: on a CI runner every one of 300 was refused, and
# the check failed with no token leaked. Each read must end one of the two ways,
# though: the group's token, or a WARNING and nothing.
( while [[ -e "$GT/gh" ]]; do
    ln -s "$GT/host/hosts.yml" "$GT/gh/.l" 2>/dev/null && mv -f "$GT/gh/.l" "$GT/gh/hosts.yml" 2>/dev/null
    cp "$GT/reg" "$GT/gh/.r" 2>/dev/null && mv -f "$GT/gh/.r" "$GT/gh/hosts.yml" 2>/dev/null
  done ) & swapper=$!
leaks=0 reads=0 refused=0 odd=0
for _ in $(seq 1 300); do
  out="$(bash -c 'set -euo pipefail; source "$1"; _group_gh_token "$2"' _ "$GT/fns.sh" "$GT/gh/hosts.yml" 2>"$GT/race.err")"
  if [[ "$out" == gho_HOSTX ]]; then leaks=$(( leaks + 1 ))
  elif [[ "$out" == gho_GROUPX ]]; then reads=$(( reads + 1 ))
  elif [[ -z "$out" ]] && grep -qF 'WARNING:' "$GT/race.err"; then refused=$(( refused + 1 ))
  else odd=$(( odd + 1 )); fi
done
kill "$swapper" 2>/dev/null; wait "$swapper" 2>/dev/null
(( leaks == 0 && odd == 0 && reads + refused == 300 )) \
  && pass "LNCH-29 a sibling swapping hosts.yml for a link never hands over the host's token ($reads of 300 reads took the group's, $refused were refused)" \
  || fail "LNCH-29 the host's token was read $leaks time(s) of 300 while a sibling swapped hosts.yml ($reads took the group's, $refused refused with a WARNING, $odd neither)"
rm -rf "$GT"

# ── The bootstrap menu offers only groups a launch could select (LNCH-20) ───────
# Not `host` (refused), not a hidden directory (the launcher's own .verify-*), not
# a name that is no group, nor `default` or the group being made, which have
# lines of their own. The menu itself needs a terminal; the list is its own function.
MT="$(mktemp -d)" || { printf 'SCAFFOLD-FAILED: mktemp -d\n'; exit 1; }
mkdir -p "$MT/.ai-containers"/{default,host,.verify-1-2,Bad_Name,new,mine,other}
# Newest first, not by name: `mine` is made older than `other`.
touch -t 202001010000 "$MT/.ai-containers/mine"; touch -t 202101010000 "$MT/.ai-containers/other"
menu="$(HOME="$MT" bash -c '
  eval "$(sed -n "/^[A-Za-z_][A-Za-z0-9_]*() *{/,/^}/p" "$1")"
  group_menu_choices new
' _ "$REPO_DIR/sandbox-common.sh" 2>&1 | tr '\n' ' ')"
[[ "$menu" == "other mine " ]] \
  && pass "the bootstrap menu lists only selectable groups, newest first" || fail "the bootstrap menu lists only selectable groups, newest first (got: $menu)"
rm -rf "$MT"

printf '\n%s failure(s)\n' "$fails"
(( fails == 0 )) || exit 1
