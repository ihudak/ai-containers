#!/usr/bin/env bash
# The launcher's own directory is read-only inside the container.
#
# A project's .ai-containers/ holds what the HOST runs next time: sandbox.sh,
# build.sh, the Dockerfile and entrypoint it builds, sandbox.env (SANDBOX_MODE,
# EXTRA_MOUNTS), sandbox.conf and container.env. The default launch mounts the
# whole project read-write (SANDBOX_WORKDIR=..), so without an overlay the agent
# could rewrite any of them — and .ai-containers/ is gitignored, so `git status`
# would never show it. sandbox.sh therefore mounts its own directory again,
# :ro, inside every writable bind mount that contains it — and any other
# launcher such a mount exposes (matched by content: a dir with sandbox.sh and
# sandbox-common.sh, so an ai-containers checkout counts too) — pins every
# directory between a mount root and a launcher, and skips a launcher nested in
# another (T9–T19); robust to stray files and odd names, and warns about a
# symlink it cannot pin (T20–T23); never mounts a name docker would mangle, and
# never scans blind past a directory you cannot list (T24–T28, T31), warns
# about launcher links that lead somewhere the agent can change (T29, T32–T38),
# names a writable mount inside a launcher (T40), records every launcher
# mount for the entrypoint to re-verify against a concurrent-container swap (T41,
# T42), works with a BSD-only stat (T43) from any working directory (T45), sweeps
# only stale verify dirs and never fatally (T44), bounds what the agent can plant
# per launch (T46), and
# refuses a non-numeric identity (T30).
#
# Hermetic: fake `docker` capturing the run args, no daemon. Integration cases
# 450-launcher-dir-read-only and 455-launcher-dir-nested-mount check that the
# container the agent gets actually enforces it.
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# Layout-tolerant: this repo keeps the engine at the root, the mgd port under base/.
if [[ -f "$ROOT/base/sandbox.sh" ]]; then ENGINE="$ROOT/base"; else ENGINE="$ROOT"; fi
# shellcheck source=tests/portability.sh
source "$ROOT/tests/portability.sh"
fails=0
pass() { printf 'PASS: %s\n' "$1"; }
fail() { printf 'FAIL: %s\n' "$1"; fails=$((fails + 1)); }

TMP="$(mktemp -d)" || { printf 'SCAFFOLD-FAILED: mktemp -d\n'; exit 1; }; REAL_HOME="$HOME"
# Physical path: on macOS mktemp hands out /var/..., which is a symlink to
# /private/var/..., and sandbox.sh resolves every mount source.
TMP="$(cd "$TMP" && pwd -P)"
t100_out=""   # T100's folder outside $TMP
trap 'chmod -R u+rwx "$TMP" 2>/dev/null; rm -rf "$TMP"; [[ -z "$t100_out" ]] || rm -rf "$t100_out"; export HOME="$REAL_HOME"' EXIT

export HOME="$TMP/home"; mkdir -p "$HOME"
export AI_CONTAINER_GROUP=default AI_CONTAINER_GROUP_INIT=clean SANDBOX_USER=tester
unset SANDBOX_COPIES CONTAINER_NAME EXTRA_MOUNTS REPOS VAULT_PATH SPECS_PATH DOCS_PATH ARCHITECTURE_REPO_PATH \
      SANDBOX_MODE SANDBOX_WORKDIR SANDBOX_ENV_FILE SANDBOX_LAUNCHER_MAX DOCKER_HOST COLIMA_HOME
CAPTURE="$TMP/docker-args.txt"
mkdir -p "$TMP/bin"
cat > "$TMP/bin/docker" <<DOCKER
#!/usr/bin/env bash
source "$ROOT/tests/lib-docker-mounts.sh"; mounts_as_v "\$@"; set -- "\${MOUNTS_AS_V[@]}"
[[ "\$1" == volume ]] && exec bash "$ROOT/tests/lib-fake-docker-volume.sh" "$TMP/volumes" "\$@"
# The endpoint sandbox.sh asks for to tell Colima's socket (T66); none otherwise.
if [[ "\$1" == context ]]; then [[ -z "\${FAKE_DOCKER_ENDPOINT:-}" ]] || printf '%s\n' "\$FAKE_DOCKER_ENDPOINT"; exit 0; fi
# A mode changed while the launch runs, as a concurrent container can change
# one: sandbox.sh asks for the image between making its binds and judging them (T78).
if [[ "\$1 \$2" == "image inspect" && -n "\${FAKE_CHMOD:-}" ]]; then chmod 000 "\$FAKE_CHMOD"; fi
# A link swapped for a directory at the same moment (T85).
if [[ "\$1 \$2" == "image inspect" && -n "\${FAKE_SWAP:-}" ]]; then rm -f "\$FAKE_SWAP" && mkdir "\$FAKE_SWAP"; fi
# <path>|<target>: <path>, a directory, becomes a link to <target> (T96).
if [[ "\$1 \$2" == "image inspect" && -n "\${FAKE_RELINK:-}" ]]; then rm -r -- "\${FAKE_RELINK%%|*}" && ln -s "\${FAKE_RELINK#*|}" "\${FAKE_RELINK%%|*}"; fi
if [[ "\$1" == "run" ]]; then
  shift; printf '%s\n' "\$@" > "$CAPTURE"
  # Before sandbox.sh's EXIT trap removes it, copy out the verify dir's manifest
  # and its own device:inode, so the test can inspect them.
  prev=""
  for a in "\$@"; do
    if [[ "\$prev" == -v && "\$a" == *:/run/ai-launcher:ro ]]; then
      vsrc="\${a%:/run/ai-launcher:ro}"
      cp "\$vsrc/manifest" "$CAPTURE.manifest" 2>/dev/null
      # When each was last changed, and the manifest itself (T43b).
      rm -f "$CAPTURE.times"; [[ ! -e "\$vsrc/times" ]] || cp "\$vsrc/times" "$CAPTURE.times"
      if [[ "$_P_STAT_GNU" == 1 ]]; then LC_ALL=C stat -c '%.9Z' "\$vsrc/manifest"; else LC_ALL=C stat -f '%.9Fc' "\$vsrc/manifest"; fi > "$CAPTURE.vtimes" 2>/dev/null
      if [[ "$_P_STAT_GNU" == 1 ]]; then stat -c '%i' "\$vsrc/manifest"; else stat -f '%i' "\$vsrc/manifest"; fi > "$CAPTURE.vlist" 2>/dev/null
      printf '%s' "\$vsrc" > "$CAPTURE.vdir"
      if [[ "$_P_STAT_GNU" == 1 ]]; then stat -c '%d:%i' "\$vsrc"; else stat -f '%d:%i' "\$vsrc"; fi > "$CAPTURE.anchor" 2>/dev/null
    fi
    prev="\$a"
  done
  exit 0
fi
exit 0
DOCKER
chmod +x "$TMP/bin/docker"
export PATH="$TMP/bin:$PATH"
SANDBOX_CONF="$TMP/sandbox.conf"; export SANDBOX_CONF; : > "$SANDBOX_CONF"

# A project's working copy, as project-init.sh / sync-to-projects.sh lay it out.
# shellcheck source=shared-files.sh
source "$ENGINE/shared-files.sh"
PROJ="$TMP/proj"; LAUNCHER="$PROJ/.ai-containers"
mkdir -p "$LAUNCHER" "$TMP/app" "$TMP/pro"
for f in "${AI_CONTAINERS_SHARED_FILES[@]}"; do cp -p "$ENGINE/$f" "$LAUNCHER/$f"; done
cp -R "$ENGINE/tools.d" "$LAUNCHER/"
# services.d only where the engine has one: mgd-ai-containers has no database servers.
[[ ! -d "$ENGINE/services.d" ]] || cp -R "$ENGINE/services.d" "$LAUNCHER/"
ln -s "$PROJ" "$TMP/link"

# $1 = directory to launch from (the engine copy), $2 = primary. Extra env via
# the caller's `VAR=x launch ...`. Leaves the run args in $CAPTURE, stderr in $ERR.
ERR="$TMP/err.txt"
launch() {
  : > "$CAPTURE"
  ( cd "$1" && bash ./sandbox.sh restricted "$2" ) >/dev/null 2>"$ERR" </dev/null
  LAUNCH_RC=$?
}
# Whether an ERROR: line of the last launch names $1. Captured first: under
# pipefail `grep | grep -q` can report the opposite of what it saw.
err_names() { grep -aF "ERROR:" "$ERR" > "$TMP/err-lines.txt"; grep -aqF -- "$1" "$TMP/err-lines.txt"; }
# Every mount, rendered `src:dst[:opts]`, one per line — both the `-v` pairs the
# rest of sandbox.sh emits and the `--mount` values the launcher overlay emits.
# docker parses a --mount value as one CSV record, so this does too: quoted
# fields, `""` for a quote, commas inside quotes kept.
mounts() {
  awk '
    function csv(s, f,   n, i, c, q, cur) {
      n = 0; cur = ""; q = 0
      for (i = 1; i <= length(s); i++) {
        c = substr(s, i, 1)
        if (q) {
          if (c == "\"") { if (substr(s, i + 1, 1) == "\"") { cur = cur "\""; i++ } else q = 0 }
          else cur = cur c
        } else if (c == "\"") q = 1
        else if (c == ",") { f[++n] = cur; cur = "" }
        else cur = cur c
      }
      f[++n] = cur
      return n
    }
    prev == "-v" { print }
    prev == "--mount" {
      n = csv($0, f); src = dst = ""; ro = 0
      for (k = 1; k <= n; k++) {
        if (f[k] ~ /^source=/)           src = substr(f[k], 8)
        else if (f[k] ~ /^destination=/) dst = substr(f[k], 13)
        else if (f[k] == "readonly" || f[k] == "ro") ro = 1
      }
      printf "%s:%s:%s\n", src, dst, (ro ? "ro" : "rw")
    }
    { prev = $0 }
  ' "$CAPTURE"
}
# The overlay lines for THIS launcher ($LAUNCHER), read-only.
ro_overlays() { mounts | grep -F -- "$LAUNCHER:" | grep ':ro$'; }

# ── T1: the documented launch — project mounted rw, its .ai-containers ro on top
launch "$LAUNCHER" ..
if [[ -s "$CAPTURE" ]]; then pass "T1 sandbox.sh reached docker run"
else fail "T1 sandbox.sh reached docker run (no args captured)"; tail -5 "$ERR"; fi
# IMAGE_NAME can come from a committed sandbox.env: an image this machine never
# built must not be pulled from a registry and run with the group's credentials
# mounted (bugs review ENV-1, the security review of 5e338f8).
grep -qxF -- '--pull=never' "$CAPTURE" \
  && pass "T1 the launch never pulls an image (--pull=never)" \
  || fail "T1 docker run may pull the image (no --pull=never in the run args)"
[[ "${LAUNCH_RC:-1}" -eq 0 ]] && pass "T1 the launcher exits 0 (cleanup/trap included)"   || fail "T1 the launcher exits 0 — got $LAUNCH_RC ($(tail -1 "$ERR"))"
grep -qxF -- "$PROJ:/workspace/proj:rw" <<<"$(mounts)" \
  && pass "T1 the project itself is still mounted read-write" \
  || fail "T1 the project itself is still mounted read-write (mounts: $(mounts | tr '\n' ' '))"
[[ "$(ro_overlays)" == "$LAUNCHER:/workspace/proj/.ai-containers:ro" ]] \
  && pass "T1 .ai-containers is mounted again, read-only, at its place inside the project" \
  || fail "T1 read-only overlay (got: $(ro_overlays | tr '\n' ' '))"
grep -qF '/workspace/proj/.ai-containers' "$ERR" && grep -qi 'read-only' "$ERR" \
  && pass "T1 the launch says which path is read-only" \
  || fail "T1 the launch says which path is read-only (stderr: $(tr '\n' ' ' <"$ERR"))"

# ── T2: a primary that does not contain the launcher → no overlay
launch "$LAUNCHER" "$TMP/app"
[[ -s "$CAPTURE" && -z "$(ro_overlays)" ]] \
  && pass "T2 no overlay when no mount contains the launcher" \
  || fail "T2 no overlay when no mount contains the launcher (got: $(ro_overlays | tr '\n' ' '))"

# ── T3: a writable EXTRA_MOUNTS parent contains it → overlay at that mount's path
EXTRA_MOUNTS="$TMP" launch "$LAUNCHER" "$TMP/app"
tbase="$(basename "$TMP")"
[[ "$(ro_overlays)" == "$LAUNCHER:/workspace/$tbase/proj/.ai-containers:ro" ]] \
  && pass "T3 a writable EXTRA_MOUNTS parent gets the overlay at its own path" \
  || fail "T3 EXTRA_MOUNTS parent (got: $(ro_overlays | tr '\n' ' '))"

# ── T4: the same parent mounted :ro is already read-only → nothing added
EXTRA_MOUNTS="$TMP:ro" launch "$LAUNCHER" "$TMP/app"
[[ -s "$CAPTURE" && -z "$(ro_overlays)" ]] \
  && pass "T4 a :ro parent needs no overlay" \
  || fail "T4 a :ro parent needs no overlay (got: $(ro_overlays | tr '\n' ' '))"

# ── T5: two writable mounts contain it → one overlay under each
EXTRA_MOUNTS="$TMP" launch "$LAUNCHER" ..
want="$(printf '%s\n' "$LAUNCHER:/workspace/$tbase/proj/.ai-containers:ro" \
                      "$LAUNCHER:/workspace/proj/.ai-containers:ro" | sort)"
[[ "$(ro_overlays | sort)" == "$want" ]] \
  && pass "T5 every writable mount that contains it gets its own overlay" \
  || fail "T5 two containing mounts (got: $(ro_overlays | tr '\n' ' '))"

# ── T6: a sibling whose NAME is a prefix of the project's does not contain it
EXTRA_MOUNTS="$TMP/pro" launch "$LAUNCHER" "$TMP/app"
[[ -s "$CAPTURE" && -z "$(ro_overlays)" ]] \
  && pass "T6 $TMP/pro does not contain $TMP/proj/.ai-containers" \
  || fail "T6 prefix is not containment (got: $(ro_overlays | tr '\n' ' '))"

# ── T7: launched through a symlinked path → still found, resolved
launch "$TMP/link/.ai-containers" ..
[[ "$(ro_overlays)" == "$LAUNCHER:/workspace/proj/.ai-containers:ro" ]] \
  && pass "T7 a launch through a symlinked path still gets the overlay" \
  || fail "T7 symlinked launch path (got: $(ro_overlays | tr '\n' ' '))"
grep -qF 'is a symlink inside a writable mount' "$ERR" \
  && fail "T7 ... and no symlink warning, since no mount contains $TMP/link (stderr: $(grep WARNING "$ERR" | tr '\n' ' '))" \
  || pass "T7 ... and no symlink warning, since no mount contains the symlink"

# ── T8: the launcher directory IS the mount (developing the engine itself) →
# it cannot be read-only without making the work impossible; say so instead.
launch "$LAUNCHER" .
grep -qxF -- "$LAUNCHER:/workspace/.ai-containers:rw" <<<"$(mounts)" \
  && [[ -z "$(ro_overlays)" ]] \
  && pass "T8 the launcher's own directory as the working dir stays writable" \
  || fail "T8 launcher dir as primary (mounts: $(mounts | tr '\n' ' '))"
grep -q 'NOTE:.*writable' "$ERR" \
  && pass "T8 ... and the launch says so" \
  || fail "T8 ... and the launch says so (stderr: $(tr '\n' ' ' <"$ERR"))"

# What lands under a destination prefix: one "<src>:<dst>:<opts>" per line.
mounts_under() { mounts | awk -F: -v p="$1" 'index($2, p) == 1'; }

# ── T9: the documented launch needs nothing between the mount root and the
# launcher — the project IS the mount root and .ai-containers its child.
launch "$LAUNCHER" ..
[[ "$(mounts_under /workspace/proj/)" == "$LAUNCHER:/workspace/proj/.ai-containers:ro" ]] \
  && pass "T9 the documented launch adds the overlay and nothing else under the project" \
  || fail "T9 only the overlay under /workspace/proj/ (got: $(mounts_under /workspace/proj/ | tr '\n' ' '))"

# ── T10: a mount rooted ABOVE the project pins every directory in between,
# each bound onto itself read-write: an ordinary directory above a mount point
# can be renamed, and the overlay would move with it.
EXTRA_MOUNTS="$TMP" launch "$LAUNCHER" "$TMP/app"
want="$(printf '%s\n' "$PROJ:/workspace/$tbase/proj:rw" \
                      "$LAUNCHER:/workspace/$tbase/proj/.ai-containers:ro")"
[[ "$(mounts_under "/workspace/$tbase/")" == "$want" ]] \
  && pass "T10 the directory between the mount root and the launcher is pinned, writable" \
  || fail "T10 pinned intermediate (got: $(mounts_under "/workspace/$tbase/" | tr '\n' ' '))"

# ── T11: deeper still — one pin per directory, in order, none twice.
DEEP="$TMP/deep"; mkdir -p "$DEEP/a/b"
cp -R "$LAUNCHER" "$DEEP/a/b/"
EXTRA_MOUNTS="$DEEP" launch "$LAUNCHER" "$TMP/app"
want="$(printf '%s\n' "$DEEP/a:/workspace/deep/a:rw" "$DEEP/a/b:/workspace/deep/a/b:rw" \
                      "$DEEP/a/b/.ai-containers:/workspace/deep/a/b/.ai-containers:ro")"
[[ "$(mounts_under /workspace/deep/)" == "$want" ]] \
  && pass "T11 every directory between is pinned exactly once" \
  || fail "T11 pins at depth 2 (got: $(mounts_under /workspace/deep/ | tr '\n' ' '))"

# ── T12: ANOTHER project's launcher inside a writable mount is protected too —
# e.g. this engine launching `./sandbox.sh restricted ~/other`. A directory
# that only holds a name (no sandbox.sh + sandbox-common.sh) is not a launcher.
OTHER="$TMP/other"; mkdir -p "$OTHER/.ai-containers" "$OTHER/sub/.ai-containers"
: > "$OTHER/.ai-containers/sandbox.sh"; : > "$OTHER/.ai-containers/sandbox-common.sh"
launch "$LAUNCHER" "$OTHER"
[[ "$(mounts_under /workspace/other/)" == "$OTHER/.ai-containers:/workspace/other/.ai-containers:ro" ]] \
  && pass "T12 another launcher (sandbox.sh + sandbox-common.sh) in the mount is read-only; a bare .ai-containers is not" \
  || fail "T12 other launcher (got: $(mounts_under /workspace/other/ | tr '\n' ' '))"

# ── T13–T15: the other writable mount sources reach the overlay too.
VAULT_PATH="$TMP" launch "$LAUNCHER" "$TMP/app"
grep -qxF -- "$LAUNCHER:/workspace/vault/proj/.ai-containers:ro" <<<"$(mounts_under /workspace/vault/)" \
  && pass "T13 VAULT_PATH (writable) gets the overlay" \
  || fail "T13 VAULT_PATH (got: $(mounts_under /workspace/vault/ | tr '\n' ' '))"
SPECS_PATH="$TMP" launch "$LAUNCHER" "$TMP/app"
grep -qxF -- "$LAUNCHER:/workspace/specs/proj/.ai-containers:ro" <<<"$(mounts_under /workspace/specs/)" \
  && pass "T14 SPECS_PATH (writable) gets the overlay" \
  || fail "T14 SPECS_PATH (got: $(mounts_under /workspace/specs/ | tr '\n' ' '))"
mkdir -p "$HOME/.ai-containers"
printf 'otherrepo|path|%s|0|0|bind\n' "$OTHER" >> "$HOME/.ai-containers/repos.conf"
REPOS="otherrepo:rw" launch "$LAUNCHER" "$TMP/app"
[[ "$(mounts_under /workspace/otherrepo/)" == "$OTHER/.ai-containers:/workspace/otherrepo/.ai-containers:ro" ]] \
  && pass "T15 a :rw bind repo gets the overlay" \
  || fail "T15 bind repo (got: $(mounts_under /workspace/otherrepo/ | tr '\n' ' '); stderr: $(tail -3 "$ERR" | tr '\n' ' '))"
DOCS_PATH="$TMP:rw" ARCHITECTURE_REPO_PATH="$TMP:rw" launch "$LAUNCHER" "$TMP/app"
grep -qxF -- "$LAUNCHER:/workspace/docs/proj/.ai-containers:ro" <<<"$(mounts_under /workspace/docs/)" \
  && grep -qxF -- "$LAUNCHER:/workspace/architecture/proj/.ai-containers:ro" <<<"$(mounts_under /workspace/architecture/)" \
  && pass "T16 DOCS_PATH / ARCHITECTURE_REPO_PATH mounted :rw get the overlay" \
  || fail "T16 docs/architecture :rw (got: $(mounts_under /workspace/docs/ | tr '\n' ' ') | $(mounts_under /workspace/architecture/ | tr '\n' ' '))"

# ── T17: an engine checkout (named "ai-containers", NOT ".ai-containers")
# exposed by a writable mount is protected too — matched by content, not name.
ENG="$TMP/devroot/ai-tools/ai-containers"; mkdir -p "$ENG"
: > "$ENG/sandbox.sh"; : > "$ENG/sandbox-common.sh"
EXTRA_MOUNTS="$TMP/devroot" launch "$LAUNCHER" "$TMP/app"
grep -qxF -- "$ENG:/workspace/devroot/ai-tools/ai-containers:ro" <<<"$(mounts)" \
  && pass "T17 an ai-containers checkout in a writable mount is read-only" \
  || fail "T17 engine checkout (got: $(mounts | grep -F devroot | tr '\n' ' '))"
# and the directories above it are pinned, writable, so it cannot be moved
grep -qxF -- "$TMP/devroot/ai-tools:/workspace/devroot/ai-tools:rw" <<<"$(mounts)" \
  && pass "T17 ... with its parent directories pinned writable" \
  || fail "T17 engine parents pinned (got: $(mounts | grep -F devroot | tr '\n' ' '))"

# ── T18: a launcher NESTED in another launcher gets no writable pin inside the
# outer read-only overlay — the whole nested path is already read-only.
NEST="$TMP/nest"; mkdir -p "$NEST/.ai-containers/sub/.ai-containers"
: > "$NEST/.ai-containers/sandbox.sh"; : > "$NEST/.ai-containers/sandbox-common.sh"
: > "$NEST/.ai-containers/sub/.ai-containers/sandbox.sh"; : > "$NEST/.ai-containers/sub/.ai-containers/sandbox-common.sh"
launch "$LAUNCHER" "$NEST"
[[ "$(mounts | grep -F "/workspace/nest/.ai-containers")" == "$NEST/.ai-containers:/workspace/nest/.ai-containers:ro" ]] \
  && pass "T18 a launcher nested in another is covered by the outer overlay, with no writable pin punched into it" \
  || fail "T18 nested launcher (got: $(mounts | grep -F /workspace/nest | tr '\n' ' '))"

# ── T19: a mount whose ROOT is a launcher cannot be made read-only (it is the
# mount); it stays writable and says so with a NOTE, rather than silently.
EXTRA_MOUNTS="$OTHER/.ai-containers" launch "$LAUNCHER" "$TMP/app"
obase="$(basename "$OTHER/.ai-containers")"   # ".ai-containers"
[[ -z "$(mounts | grep -F "/workspace/$obase:" | grep ':ro$')" ]] \
  && grep -q "NOTE:.*holds a launcher" "$ERR" \
  && pass "T19 a mount rooted at a launcher stays writable and prints a NOTE" \
  || fail "T19 launcher-as-mount NOTE (mounts: $(mounts | grep -F "/workspace/$obase" | tr '\n' ' '); stderr: $(grep NOTE "$ERR" | tr '\n' ' '))"

# ── T20: a file named sandbox.sh that is NOT a launcher (no sandbox-common.sh
# beside it — any repo may have a script by that name), in a mount scanned
# BEFORE the project, must not cost the project its overlay. sandbox.sh runs
# under `set -euo pipefail`, and a scan that returned non-zero once ended the
# whole candidate loop there — failing OPEN for every mount after it.
STRAY="$TMP/stray"; mkdir -p "$STRAY/tool"; : > "$STRAY/tool/sandbox.sh"
EXTRA_MOUNTS="$STRAY" launch "$LAUNCHER" ..
[[ "$(ro_overlays)" == "$LAUNCHER:/workspace/proj/.ai-containers:ro" ]] \
  && pass "T20 a stray sandbox.sh in an earlier mount does not drop the project's overlay" \
  || fail "T20 stray sandbox.sh in an earlier mount (got: $(ro_overlays | tr '\n' ' '))"

# ── T21: a launcher under a directory whose name holds a comma, a double quote
# and a tab — characters an agent can put in a name. docker reads --mount as
# CSV, so unquoted a ',' splits the field and the next launch fails; a tab
# once corrupted the scan's tab-separated records.
ODD="$TMP/odd"; oname='a,b"c'$'\t''d'; od="$ODD/$oname"
mkdir -p "$od/.ai-containers"; : > "$od/.ai-containers/sandbox.sh"; : > "$od/.ai-containers/sandbox-common.sh"
EXTRA_MOUNTS="$ODD" launch "$LAUNCHER" "$TMP/app"
want="$(printf '%s\n' "$od:/workspace/odd/$oname:rw" "$od/.ai-containers:/workspace/odd/$oname/.ai-containers:ro")"
[[ "$(mounts_under /workspace/odd/)" == "$want" ]] \
  && pass "T21 a launcher under a name with , \" and a tab is pinned and overlaid intact" \
  || fail "T21 odd name (got: $(mounts_under /workspace/odd/ | tr '\n\t' '|^'))"

# ── T22: a symlink on the path this launcher was reached through, sitting in
# a writable mount, cannot be pinned — the agent could replace it, and the next
# `cd <that path>` on the host would land in the replacement. Say so.
LINKS="$TMP/links"; mkdir -p "$LINKS"; ln -s "$PROJ" "$LINKS/proj"
EXTRA_MOUNTS="$LINKS" launch "$LINKS/proj/.ai-containers" ..
grep -qF "WARNING: $LINKS/proj is a symlink inside a writable mount" "$ERR" \
  && grep -qxF "         Launch through the real path instead: $LAUNCHER" "$ERR" \
  && pass "T22 a symlink on the launch path inside a writable mount is warned about, naming the real path" \
  || fail "T22 symlink warning (stderr: $(tr '\n' ' ' <"$ERR"))"
[[ "$(ro_overlays)" == "$LAUNCHER:/workspace/proj/.ai-containers:ro" ]] \
  && pass "T22 ... and the real launcher is still overlaid" \
  || fail "T22 real launcher overlay (got: $(ro_overlays | tr '\n' ' '))"

# ── T23: launcher_dirs_in itself, on a launcher under a name holding a newline.
# The fake docker above records one argument per line, so it cannot carry one;
# the scan is checked directly instead. Read NUL-delimited, the name arrives
# whole; read line by line, it would arrive as two halves, neither a launcher.
NL="$TMP/nl"; nlname='x'$'\n''y'; mkdir -p "$NL/$nlname/.ai-containers"
: > "$NL/$nlname/.ai-containers/sandbox.sh"; : > "$NL/$nlname/.ai-containers/sandbox-common.sh"
got="$(bash -c '
  set -euo pipefail
  eval "$(awk "/^launcher_dirs_in\\(\\) \\{/,/^}\$/" "$1")"
  out=(); unr=(); launcher_dirs_in out unr "$2" "$(id -u)" "$(id -g)" "$(id -u)"; printf "%s\0" "${out[@]}"' _ "$ENGINE/sandbox.sh" "$NL" | tr '\0\n' '|^')"
[[ "$got" == "$NL/x^y/.ai-containers|" ]] \
  && pass "T23 launcher_dirs_in finds a launcher under a name with a newline, whole" \
  || fail "T23 newline in a name (got: $got)"

# A launcher at <base>/<name>/.ai-containers, a real one (both files).
mk_launcher() { mkdir -p "$1/.ai-containers" && : > "$1/.ai-containers/sandbox.sh" && : > "$1/.ai-containers/sandbox-common.sh"; }
# The argument after each `-v` / `--mount`, raw, one per line, prefixed by the flag.
raw_mounts() { awk 'prev=="-v"||prev=="--mount"{print prev " " $0} {prev=$0}' "$CAPTURE"; }

# ── T24: how each launcher is handed to docker. `-v` carries every name docker
# accepts except one holding ':' (its separator); `--mount` carries the ':' but
# refuses a value ending in whitespace. What neither can carry faithfully — a
# ':' plus a trailing space, or a name that is not valid UTF-8, which docker
# rewrites (and Docker Desktop then CREATES, root-owned, inside the project) —
# is not mounted at all, with a WARNING, rather than wedging the launch.
REP="$TMP/rep"
mk_launcher "$REP/c:o,n"; mk_launcher "$REP/tr "; mk_launcher "$REP/c:o "; mk_launcher "$REP/p:q/in"
# A launcher whose OWN directory has the unrepresentable name — nothing above it
# to pin, so only the check on the launcher itself can catch it.
mkdir -p "$REP/l:x "; : > "$REP/l:x /sandbox.sh"; : > "$REP/l:x /sandbox-common.sh"
EXTRA_MOUNTS="$REP" launch "$LAUNCHER" "$TMP/app"
grep -aqxF -- "--mount type=bind,\"source=$REP/c:o,n/.ai-containers\",\"destination=/workspace/rep/c:o,n/.ai-containers\",readonly" <<<"$(raw_mounts)" \
  && pass "T24 a name with ':' goes through --mount, CSV-quoted" \
  || fail "T24 ':' via --mount (got: $(raw_mounts | grep -aF 'c:o,n' | tr '\n' ' '))"
grep -aqxF -- "-v $REP/tr /.ai-containers:/workspace/rep/tr /.ai-containers:ro" <<<"$(raw_mounts)" \
  && grep -aqxF -- "-v $REP/tr :/workspace/rep/tr :rw" <<<"$(raw_mounts)" \
  && pass "T24 a name ending in a space goes through -v, which keeps it" \
  || fail "T24 trailing space via -v (got: $(raw_mounts | grep -aF '/tr ' | tr '\n' ' '))"
if ! grep -aqF -- "c:o /" <<<"$(raw_mounts)" && grep -aqF "WARNING: cannot protect $REP/c:o /.ai-containers" "$ERR"; then
  pass "T24 ':' plus a trailing space is not mounted, and is warned about"
else
  fail "T24 unrepresentable ':'+space (mounts: $(raw_mounts | grep -aF 'c:o ' | tr '\n' ' '); stderr: $(grep -aF 'c:o ' "$ERR" | tr '\n' ' '))"
fi
grep -aqxF -- "--mount type=bind,\"source=$REP/p:q\",\"destination=/workspace/rep/p:q\"" <<<"$(raw_mounts)" \
  && grep -aqxF -- "--mount type=bind,\"source=$REP/p:q/in\",\"destination=/workspace/rep/p:q/in\"" <<<"$(raw_mounts)" \
  && grep -aqxF -- "--mount type=bind,\"source=$REP/p:q/in/.ai-containers\",\"destination=/workspace/rep/p:q/in/.ai-containers\",readonly" <<<"$(raw_mounts)" \
  && pass "T24 pins under a ':' go through --mount, writable; the launcher read-only" \
  || fail "T24 ':' in a pinned directory (got: $(raw_mounts | grep -aF 'p:q' | tr '\n' ' '))"
if ! grep -aqF -- "l:x " <<<"$(raw_mounts)" && grep -aqF "WARNING: cannot protect $REP/l:x " "$ERR"; then
  pass "T24 a launcher whose own name is unrepresentable is not mounted, and is warned about"
else
  fail "T24 launcher's own name (mounts: $(raw_mounts | grep -aF 'l:x' | tr '\n' ' '); stderr: $(grep -aF 'l:x' "$ERR" | tr '\n' ' '))"
fi
[[ -s "$CAPTURE" ]] && pass "T24 ... and the launch still goes ahead" || fail "T24 the launch still goes ahead"
# Not valid UTF-8 as Go (hence docker) reads it: a stray byte, an overlong, a
# surrogate, a code point above U+10FFFF, a five-byte form. glibc's iconv
# accepts the last two, which is why the check is not iconv.
BAD="$TMP/bad"; made=0
for b in $'\xff' $'\xc0\xaf' $'\xed\xa0\x80' $'\xf4\x90\x80\x80' $'\xf8\x88\x80\x80\x80'; do
  mk_launcher "$BAD/x$b" 2>/dev/null && made=$((made + 1))
done
if (( made > 0 )); then
  EXTRA_MOUNTS="$BAD" launch "$LAUNCHER" "$TMP/app"
  nwarn="$(grep -ac "WARNING: cannot protect $BAD/x" "$ERR")"
  if ! grep -aqF -- "$BAD/x" <<<"$(raw_mounts)" && [[ "$nwarn" -eq "$made" ]] && [[ -s "$CAPTURE" ]]; then
    pass "T24 names that are not valid UTF-8 ($made kinds) are not mounted, each is warned about, and the launch goes ahead"
  else
    fail "T24 invalid UTF-8 ($made made, $nwarn warned; mounts: $(raw_mounts | grep -aF "$BAD/x" | od -An -c | tr -s ' \n' ' '))"
  fi
else
  printf 'SKIP: T24 invalid-UTF-8 names — this filesystem refuses them\n'
fi
# Valid UTF-8 must NOT be refused: a check that over-rejects leaves every
# non-ASCII project unprotected. Cyrillic, an emoji (4 bytes), U+10FFFF.
GOOD="$TMP/good"; gname=$'\xd0\xbf\xd1\x80\xd0\xbe\xd0\xb5\xd0\xba\xd1\x82'; ename=$'e\xf0\x9f\x98\x80'; mname=$'m\xf4\x8f\xbf\xbf'
# APFS refuses U+10FFFF, a noncharacter ("Illegal byte sequence"), so a name
# the filesystem will not make is skipped, as the invalid-UTF-8 names above are.
gmade=()
for n in "$gname" "$ename" "$mname"; do
  if mk_launcher "$GOOD/$n" 2>/dev/null; then gmade+=("$n")
  else printf 'SKIP: T24 valid UTF-8 %q — this filesystem refuses it\n' "$n"; fi
done
EXTRA_MOUNTS="$GOOD" launch "$LAUNCHER" "$TMP/app"
ok=1
for n in "${gmade[@]}"; do
  grep -aqxF -- "-v $GOOD/$n/.ai-containers:/workspace/good/$n/.ai-containers:ro" <<<"$(raw_mounts)" || ok=0
done
[[ "$ok" -eq 1 && ${#gmade[@]} -gt 0 ]] && ! grep -aq 'cannot protect' "$ERR" \
  && pass "T24 valid non-ASCII names (Cyrillic, an emoji, U+10FFFF) are protected through -v" \
  || fail "T24 valid UTF-8 (mounts: $(raw_mounts | grep -aF "$GOOD" | tr '\n' ' '); stderr: $(grep -a WARNING "$ERR" | tr '\n' ' '))"
# With a ':' (so --mount): Unicode whitespace at the end and a CR anywhere are
# refused by docker, so not mounted; a '"' is fine, doubled inside its quotes.
COL="$TMP/col"
mk_launcher "$COL/n:b"$'\xc2\xa0'; mk_launcher "$COL/i:d"$'\xe3\x80\x80'; mk_launcher "$COL/c:r"$'\r'"x"; mk_launcher "$COL/q:\"x"
EXTRA_MOUNTS="$COL" launch "$LAUNCHER" "$TMP/app"
[[ "$(grep -ac "WARNING: cannot protect $COL/" "$ERR")" -eq 3 ]] \
  && grep -aqxF -- "--mount type=bind,\"source=$COL/q:\"\"x/.ai-containers\",\"destination=/workspace/col/q:\"\"x/.ai-containers\",readonly" <<<"$(raw_mounts)" \
  && grep -aqxF -- "--mount type=bind,\"source=$COL/q:\"\"x\",\"destination=/workspace/col/q:\"\"x\"" <<<"$(raw_mounts)" \
  && [[ "$(raw_mounts | grep -ac -- "$COL/")" -eq 2 ]] \
  && pass "T24 with a ':', NBSP/U+3000 at the end or a CR are not mounted; a '\"' is, doubled" \
  || fail "T24 ':' plus whitespace/CR/quote (mounts: $(raw_mounts | grep -aF "$COL/" | tr '\n\r' ' ^'); warned: $(grep -ac "cannot protect $COL/" "$ERR"))"

# ── T25: a directory the agent owns but has made unreadable cannot be looked
# inside, so a launcher in it would go unseen and stay writable at the next
# launch. One you can still search (0311) is refused: a FIFO inside it can be
# opened by name and written through a read-only overlay (automated security
# review of c687370). One you cannot search either (0200) is treated as a
# launcher: overlaid read-only, its parents pinned, warned.
LOCK="$TMP/lockp"; mk_launcher "$LOCK/inner/proj2"; chmod 0311 "$LOCK/inner"
EXTRA_MOUNTS="$LOCK" launch "$LAUNCHER" "$TMP/app"
if [[ "$(id -u)" -eq 0 ]]; then
  # Root lists anything, so nothing is hidden: the launcher inside is found.
  grep -qxF -- "$LOCK/inner/proj2/.ai-containers:/workspace/lockp/inner/proj2/.ai-containers:ro" <<<"$(mounts_under /workspace/lockp/)" \
    && ! grep -q 'cannot be listed' "$ERR" \
    && pass "T25 (as root) a 0311 directory hides nothing: the launcher in it is found" \
    || fail "T25 as root (got: $(mounts_under /workspace/lockp/ | tr '\n' ' '))"
else
  [[ "$LAUNCH_RC" != 0 ]] && grep -qF "ERROR: $LOCK/inner can be searched but not listed by you" "$ERR" \
    && grep -qF 'Restore: chmod u+rx' "$ERR" \
    && pass "T25 a directory of the agent's you can search but not list refuses the launch" \
    || fail "T25 searchable unlistable directory (rc=$LAUNCH_RC; stderr: $(grep -F "$LOCK" "$ERR" | tr '\n' ' '))"
  chmod 0200 "$LOCK/inner"
  EXTRA_MOUNTS="$LOCK" launch "$LAUNCHER" "$TMP/app"
  [[ "$LAUNCH_RC" == 0 && "$(mounts_under /workspace/lockp/)" == "$LOCK/inner:/workspace/lockp/inner:ro" ]] \
    && grep -qF "WARNING: $LOCK/inner cannot be listed by you" "$ERR" && grep -qF 'Restore: chmod u+rx' "$ERR" \
    && pass "T25 one you cannot search either is mounted read-only, with a warning" \
    || fail "T25 unsearchable directory (rc=$LAUNCH_RC; got: $(mounts_under /workspace/lockp/ | tr '\n' ' '); stderr: $(grep -F "$LOCK" "$ERR" | tr '\n' ' '))"
fi
chmod 0755 "$LOCK/inner"

# ── T25b/c: a directory the agent does NOT own (agent identity overridden). It
# hides a launcher only if the agent can still search it (T25b, o+x). One of
# yours counts whatever its mode (T25c): on a share that remaps ownership
# (Docker Desktop, Colima) what the agent made shows up as yours, and from a
# later container it could restore the mode (LNCH-25, measured on Colima).
# Another user's the agent cannot enter is left alone: T25j, by _agent_reaches.
# Root lists everything: n/a.
if [[ "$(id -u)" -ne 0 ]]; then
  OWN="$TMP/own"; mk_launcher "$OWN/srch/p"; mk_launcher "$OWN/shut/p"; chmod 0311 "$OWN/srch"
  SANDBOX_UID=4242 SANDBOX_GID=4343 EXTRA_MOUNTS="$OWN" launch "$LAUNCHER" "$TMP/app"
  chmod 0755 "$OWN/srch"
  # Yours, though the agent's identity is another: on a file share that remaps
  # ownership (Docker Desktop, Colima) what the agent makes shows up as yours, so
  # it is refused, and you can always fix your own (LNCH-5). Another user's the
  # agent cannot write keeps the overlay and the WARNING (review of 7b41327).
  [[ "$LAUNCH_RC" != 0 ]] && grep -qF "ERROR: $OWN/srch can be searched but not listed" "$ERR" \
    && pass "T25b one you own that the agent can search refuses the launch" \
    || fail "T25b agent-reach (got: $(mounts_under /workspace/own/ | tr '\n' ' '); stderr: $(grep -F "$OWN" "$ERR" | tr '\n' ' '))"
  rm -rf "$OWN/srch"; chmod 0310 "$OWN/shut"
  SANDBOX_UID=4242 SANDBOX_GID=4343 EXTRA_MOUNTS="$OWN" launch "$LAUNCHER" "$TMP/app"
  chmod 0755 "$OWN/shut"
  [[ "$LAUNCH_RC" != 0 ]] && grep -qF "ERROR: $OWN/shut can be searched but not listed" "$ERR" \
    && pass "T25c one of yours that only you may enter refuses the launch too (LNCH-25)" \
    || fail "T25c yours, another agent uid (rc=$LAUNCH_RC; stderr: $(grep -F "$OWN" "$ERR" | tr '\n' ' '))"
  # Not the agent's, but writable and searchable by it through its group or the
  # other bits: it could have planted a FIFO there, so refused (automated
  # security review of cd83cb7).
  OWN2="$TMP/own2g"; OWN3="$TMP/own2o"; mk_launcher "$OWN2/grp/p"; mk_launcher "$OWN3/oth/p"
  chmod 0331 "$OWN2/grp"; chmod 0303 "$OWN3/oth"
  SANDBOX_UID=4242 SANDBOX_GID="$(id -g)" EXTRA_MOUNTS="$OWN2" launch "$LAUNCHER" "$TMP/app"
  rc_g=$LAUNCH_RC; err_g="$(grep -F ERROR "$ERR" | head -1)"
  SANDBOX_UID=4242 SANDBOX_GID=4343 EXTRA_MOUNTS="$OWN3" launch "$LAUNCHER" "$TMP/app"
  rc_o=$LAUNCH_RC; err_o="$(grep -F ERROR "$ERR" | head -1)"
  chmod 0755 "$OWN2/grp" "$OWN3/oth"
  [[ "$rc_g" != 0 && "$err_g" == *"can be searched but not listed"* && "$rc_o" != 0 && "$err_o" == *"can be searched but not listed"* ]] \
    && pass "T25d one the agent can write through its group or the other bits refuses the launch" \
    || fail "T25d agent-writable, not the agent's (group rc=$rc_g: $err_g; other rc=$rc_o: $err_o)"
  # One with an ACL: an entry can let the agent write whatever the mode bits say,
  # and those entries are not read here, so it is refused (automated security
  # review of 63503a9).
  if command -v setfacl >/dev/null 2>&1; then
    OWN4="$TMP/own2a"; mk_launcher "$OWN4/acl/p"; chmod 0311 "$OWN4/acl"
    if setfacl -m u:4242:wx "$OWN4/acl" 2>/dev/null; then
      SANDBOX_UID=4242 SANDBOX_GID=4343 EXTRA_MOUNTS="$OWN4" launch "$LAUNCHER" "$TMP/app"
      [[ "$LAUNCH_RC" != 0 ]] && grep -qF "ERROR: $OWN4/acl can be searched but not listed" "$ERR" \
        && pass "T25e one with an ACL refuses the launch" \
        || fail "T25e ACL directory (rc=$LAUNCH_RC; $(grep -F ERROR "$ERR" | head -1))"
    else
      printf 'SKIP: T25e — this filesystem takes no ACL\n'
    fi
    chmod 0755 "$OWN4/acl"
  else
    printf 'SKIP: T25e — no setfacl\n'
  fi
  # T25f: fails closed where ls cannot say there is no ACL — macOS prints @ in
  # place of a + when there are extended attributes too, and an ls that fails
  # says nothing (automated security review of 64f8841). A shim ls answers for
  # this one directory and passes everything else through.
  OWN5="$TMP/own2f"; mk_launcher "$OWN5/srch/p"; chmod 0311 "$OWN5/srch"
  SHIM="$TMP/lsshim"; mkdir -p "$SHIM"
  printf '#!/bin/bash\nfor a; do last="$a"; done\nif [[ "$last" == %q ]]; then\n  [[ "$LS_SHIM" == fail ]] && exit 1\n  printf "drwx--x--x@ 2 u g 64 Jan 1 00:00 %%s\\n" "$last"; exit 0\nfi\nexec %q "$@"\n' \
    "$OWN5/srch" "$(command -v ls)" > "$SHIM/ls"; chmod +x "$SHIM/ls"
  for v in at fail; do
    LS_SHIM=$v PATH="$SHIM:$PATH" SANDBOX_UID=4242 SANDBOX_GID=4343 EXTRA_MOUNTS="$OWN5" launch "$LAUNCHER" "$TMP/app"
    [[ "$LAUNCH_RC" != 0 ]] && grep -qF "ERROR: $OWN5/srch can be searched but not listed" "$ERR" \
      && pass "T25f an ls that shows $v refuses the launch" \
      || fail "T25f ls $v (rc=$LAUNCH_RC; $(grep -F ERROR "$ERR" | head -1))"
  done
  chmod 0755 "$OWN5/srch"
  # T25g: the mode and ACL half on its own. T25d-f now refuse also because the
  # directory is yours (LNCH-5), so each rule of _agent_bits_writable is checked
  # directly, against an agent that is not you.
  eval "$(awk 'index($0, "_agent_bits_writable() {") == 1 {p = 1} p {print} p && /^}/ {exit}' "$ENGINE/sandbox.sh")"
  B25="$TMP/bits25"; mkdir -p "$B25/plain" "$B25/grp" "$B25/oth" "$B25/acl"
  chmod 0311 "$B25/plain"; chmod 0331 "$B25/grp"; chmod 0303 "$B25/oth"; chmod 0311 "$B25/acl"
  g25="$(id -g)"; r25=""
  _agent_bits_writable "$B25/plain" 4242 4343 && r25+=" plain"
  _agent_bits_writable "$B25/grp" 4242 4343 && r25+=" grp-other-gid"
  _agent_bits_writable "$B25/grp" 4242 "$g25" || r25+=" grp-missed"
  _agent_bits_writable "$B25/oth" 4242 4343 || r25+=" oth-missed"
  _agent_bits_writable "$B25/plain" "$(id -u)" 4343 || r25+=" own-uid-missed"
  if command -v setfacl >/dev/null 2>&1 && setfacl -m u:4242:wx "$B25/acl" 2>/dev/null; then
    _agent_bits_writable "$B25/acl" 4242 4343 || r25+=" acl-missed"
  fi
  LS_SHIM=at PATH="$SHIM:$PATH" _agent_bits_writable "$OWN5/srch" 4242 4343 || r25+=" at-missed"
  LS_SHIM=fail PATH="$SHIM:$PATH" _agent_bits_writable "$OWN5/srch" 4242 4343 || r25+=" fail-missed"
  # T25i: uutils' ls marks an ACL with +, so with no getfacl it is trusted too
  # (LNCH-21) — but not its `.`, which takes the place of a + where a security
  # context is set. Run where neither the host's ls, its getfacl nor its kernel
  # can decide: a PATH of find, a uname that says Linux (on a Mac the version
  # check is skipped), and a shim ls that says it is uutils.
  UU="$TMP/uu25"; mkdir -p "$UU"
  ln -sf "$(command -v find)" "$UU/find"
  printf '#!/bin/sh\necho Linux\n' > "$UU/uname"; chmod +x "$UU/uname"
  printf '#!/bin/sh\ncase "$1" in --version) echo "ls (uutils coreutils) 0.10.0"; exit 0;; esac\nprintf "%%s 2 u g 64 Jan 1 00:00 %%s\\n" "$UU_MODE" "$2"\n' > "$UU/ls"; chmod +x "$UU/ls"
  UU_MODE="d-wx--x--x" PATH="$UU" _agent_bits_writable "$B25/plain" 4242 4343 && r25+=" uutils-plain-counted"
  UU_MODE="d-wx--x--x+" PATH="$UU" _agent_bits_writable "$B25/plain" 4242 4343 || r25+=" uutils-acl-missed"
  UU_MODE="d-wx--x--x." PATH="$UU" _agent_bits_writable "$B25/plain" 4242 4343 || r25+=" uutils-dot-trusted"
  # A uutils that reports a version before 0.1.0 is not trusted (fails closed).
  sed 's/0\.10\.0/0.0.23/' "$UU/ls" > "$UU/ls.old" && mv "$UU/ls.old" "$UU/ls" && chmod +x "$UU/ls"
  UU_MODE="d-wx--x--x" PATH="$UU" _agent_bits_writable "$B25/plain" 4242 4343 || r25+=" uutils-old-trusted"
  # T25h: an ls that does not mark ACLs (busybox; GNU's on CIFS) is not taken at
  # its word (LNCH-6). getfacl decides where there is one, and one that fails
  # counts as an ACL; with no getfacl, only GNU's or a BSD ls is trusted.
  BB="$TMP/bb25"; mkdir -p "$BB"
  printf '#!/bin/sh\ncase "$1" in --version) echo "BusyBox v1.36"; exit 1;; esac\nprintf "d-wx--x--x 2 u g 64 Jan 1 00:00 %%s\\n" "$2"\n' > "$BB/ls"
  printf '#!/bin/sh\nexit 1\n' > "$BB/getfacl"; chmod +x "$BB/ls" "$BB/getfacl"
  PATH="$BB:$PATH" _agent_bits_writable "$B25/plain" 4242 4343 || r25+=" busybox-ls-failing-getfacl-trusted"
  # …and with no getfacl at all, an ls that is not GNU's, BSD's or uutils' is not
  # trusted either (LNCH-18): the same PATH of find and a Linux uname as T25i, with
  # the busybox ls — so neither the host's getfacl nor its ls decides.
  NB="$TMP/nb25"; mkdir -p "$NB"
  ln -sf "$(command -v find)" "$NB/find"; cp "$UU/uname" "$BB/ls" "$NB/"
  PATH="$NB" _agent_bits_writable "$B25/plain" 4242 4343 || r25+=" unknown-ls-without-getfacl-trusted"
  if command -v setfacl >/dev/null 2>&1 && command -v getfacl >/dev/null 2>&1 && setfacl -m u:4242:wx "$B25/acl" 2>/dev/null; then
    mkdir -p "$BB/l"; cp "$BB/ls" "$BB/l/ls"
    PATH="$BB/l:$PATH" _agent_bits_writable "$B25/acl" 4242 4343 || r25+=" acl-unmarked-by-ls-missed"
    _agent_bits_writable "$B25/plain" 4242 4343 && r25+=" plain-with-getfacl"
  fi
  chmod -R u+rwx "$B25"
  [[ -z "$r25" ]] && pass "T25g the mode, group, other, ACL and ls rules each decide on their own" \
    || fail "T25g _agent_bits_writable:$r25"
else
  printf 'SKIP: T25b/c — as root every directory can be listed\n'
fi

# ── T25j: _agent_reaches, the rule the read-only mount's root (GIT-93) and a
# blocked pointer (_gdi_blocked) are judged by, read with stat: BSD find refused
# a start point it could not read and evaluated nothing, so on macOS a mode-000
# directory matched no rule (LNCH-28). A stat stub answers for another user's
# directory, which no unprivileged test can make. Agent 4242:4343, you 501.
fns25j="$TMP/fns25j.sh"
awk 'index($0, "_agent_reaches() {") == 1 {p = 1} p {print} p && /^}/ {exit}' "$ENGINE/sandbox.sh" > "$fns25j"
r25j=""
# "<stat: gnu|bsd|fail> <owner> <group> <mode>:<expected>"
for c25j in "bsd 9 9 750:no" "bsd 9 9 711:yes" "bsd 9 4343 710:yes" "bsd 9 4343 701:no" "bsd 9 9 000:no" \
            "bsd 4242 9 000:yes" "bsd 501 9 000:yes" "gnu 9 9 711:yes" "gnu 9 9 000:no" "bsd x 9 000:yes" "fail 9 9 000:yes"; do
  read -r k25j o25j g25j m25j <<< "${c25j%:*}"
  got25j="$(K="$k25j" O="$o25j" G="$g25j" M="$m25j" bash -c 'source "$1"
    if [[ "$K" == gnu ]]; then _launcher_stat_gnu=1; else _launcher_stat_gnu=0; fi
    stat() {
      [[ "$K" != fail && "$3" == -- && "$4" == /d ]] || return 1
      if [[ "$K" == gnu ]]; then [[ "$1 $2" == "-c %u %g %a" ]] || return 1
      else [[ "$1 $2" == "-f %u %g %Lp" ]] || return 1; fi
      printf "%s %s %s\n" "$O" "$G" "$M"
    }
    if _agent_reaches /d 4242 4343 501; then echo yes; else echo no; fi' _ "$fns25j" 2>&1)"
  [[ "$got25j" == "${c25j#*:}" ]] || r25j+=" [$c25j got $got25j]"
done
[[ -z "$r25j" ]] \
  && pass "T25j another user's directory the agent cannot enter is left alone; its own, yours, or one its group or other bits let it search count, under GNU and BSD stat" \
  || fail "T25j _agent_reaches:$r25j"
rm -f "$fns25j"

# ── T26: an unreadable writable mount ROOT cannot be overlaid (it is the mount)
# or looked inside, so the launch is refused, naming it — never started blind.
ROOTL="$TMP/rootl"; mk_launcher "$ROOTL/p"; chmod 0311 "$ROOTL"
EXTRA_MOUNTS="$ROOTL" launch "$LAUNCHER" "$TMP/app"
chmod 0755 "$ROOTL"
if [[ "$(id -u)" -eq 0 ]]; then
  grep -qxF -- "$ROOTL/p/.ai-containers:/workspace/rootl/p/.ai-containers:ro" <<<"$(mounts)" \
    && pass "T26 (as root) a 0311 mount root can be listed, so the launch goes ahead, protected" \
    || fail "T26 as root (got: $(mounts | grep -F rootl | tr '\n' ' '))"
else
  [[ "$LAUNCH_RC" != 0 && ! -s "$CAPTURE" ]] && grep -qF "ERROR: $ROOTL cannot be listed by you" "$ERR" \
    && pass "T26 a writable mount root you cannot list refuses the launch, naming it" \
    || fail "T26 unlistable mount root (docker run reached: $([[ -s "$CAPTURE" ]] && echo yes || echo no); stderr: $(grep -E 'ERROR|WARNING' "$ERR" | tr '\n' ' '))"
fi

# ── T27: the documented limits, so code and docs cannot drift: six levels
# down, and dependency/VCS trees are not searched.
LIM="$TMP/lim"; mk_launcher "$LIM/1/2/3/4/5"; mk_launcher "$LIM/a/b/c/d/e/f"; mk_launcher "$LIM/node_modules/p"
EXTRA_MOUNTS="$LIM" launch "$LAUNCHER" "$TMP/app"
[[ "$(mounts_under /workspace/lim/ | grep ':ro$')" == "$LIM/1/2/3/4/5/.ai-containers:/workspace/lim/1/2/3/4/5/.ai-containers:ro" ]] \
  && pass "T27 a launcher six levels down is found; seven levels, or under node_modules, is not" \
  || fail "T27 limits (got: $(mounts_under /workspace/lim/ | grep ':ro$' | tr '\n' ' '))"

# ── T28: a launcher whose sandbox.sh is a symlink is still a launcher.
SL="$TMP/sl"; mkdir -p "$SL/p/.ai-containers"; : > "$SL/p/.ai-containers/sandbox-common.sh"
ln -s "$ENGINE/sandbox.sh" "$SL/p/.ai-containers/sandbox.sh"
EXTRA_MOUNTS="$SL" launch "$LAUNCHER" "$TMP/app"
grep -qxF -- "$SL/p/.ai-containers:/workspace/sl/p/.ai-containers:ro" <<<"$(mounts)" \
  && pass "T28 a launcher whose sandbox.sh is a symlink is found and protected" \
  || fail "T28 symlinked sandbox.sh (got: $(mounts | grep -F /workspace/sl | tr '\n' ' '))"

# ── T29: symlinks INSIDE a launcher. The link is read-only with the launcher,
# but what the host reads is at its other end. When the way there leads into a
# writable mount — to a file there, or through a link there the agent could
# repoint — the launch warns, once per link, naming the first such place. It
# does not overlay targets (that made wrong mounts and broke git checkouts).
# Resolution is the kernel's, component by component: `sub/../x` steps out of
# where `sub` really leads. A link staying inside its launcher, or ending
# outside every mount, is not reported.
LK="$TMP/lk"; mk_launcher "$LK/p"; A="$LK/p/.ai-containers"
mkdir -p "$LK/shared/tools.d" "$LK/shared/subdir" "$LK/shared/config"
echo c > "$LK/shared/sandbox.conf"; echo r > "$LK/shared/real.conf"; echo e > "$LK/shared/cfg.env"; echo k > "$LK/shared/config/sandbox.conf"
ln -s ../../shared/sandbox.conf "$A/sandbox.conf"            # file in a writable mount
ln -s "$LK/shared/tools.d" "$A/tools.d"                      # directory there, absolute link
ln -s real.conf "$LK/shared/hop"; ln -s ../../shared/hop "$A/hop.conf"   # through a link there
ln -s ../../shared/subdir "$A/sub"; ln -s sub/../cfg.env "$A/wrong.conf"  # `..` after a symlinked dir
ln -s shared/config "$LK/config"; ln -s ../../config/sandbox.conf "$A/via.conf"  # symlinked component
ln -s sandbox.sh "$A/alias.sh"                               # stays inside: silent
ln -s "$ENGINE/AGENTS.md" "$A/outside.md"                    # outside every mount: silent
mk_launcher "$LK/q"; ln -s ../../q/.ai-containers/sandbox-common.sh "$A/peer.sh"  # into another launcher, read-only already: silent
mkdir -p "$LK/p/real"; ln -s ../real/../../q/.ai-containers/sandbox-common.sh "$A/step.conf"  # steps out of an ordinary dir
ln -s ../../shared/real.conf "$A/target"                     # named like a pruned directory: still checked
ln -s ../../../lk/shared/real.conf "$A/up3.conf"             # steps out of the mount root itself: that is safe
ln -s loop2 "$LK/shared/loop1"; ln -s loop1 "$LK/shared/loop2"; ln -s ../../shared/loop1 "$A/loop.conf"
EXTRA_MOUNTS="$LK" launch "$LAUNCHER" "$TMP/app"
[[ "$(mounts_under /workspace/lk/ | sort)" == "$(printf '%s\n' "$A:/workspace/lk/p/.ai-containers:ro" "$LK/p:/workspace/lk/p:rw" \
                                                  "$LK/q/.ai-containers:/workspace/lk/q/.ai-containers:ro" "$LK/q:/workspace/lk/q:rw" | sort)" ]] \
  && pass "T29 a launcher's links add no mounts (the two launchers are overlaid, nothing else)" \
  || fail "T29 no mounts for link targets (got: $(mounts_under /workspace/lk/ | tr '\n' ' '))"
t29() {  # $1 link name, $2 change|repoint, $3 the place named
  grep -qF "WARNING: launcher link $A/$1 leads somewhere the agent can change" "$ERR" \
    && grep -qF "it can $2 $3 (at " <<<"$(grep -A1 -F "launcher link $A/$1 leads" "$ERR")"
}
ok=1
t29 sandbox.conf change  "$LK/shared/sandbox.conf" || { ok=0; fail "T29 file target"; }
t29 tools.d      change  "$LK/shared/tools.d"      || { ok=0; fail "T29 directory target"; }
t29 hop.conf     repoint "$LK/shared/hop"          || { ok=0; fail "T29 a link on the way"; }
t29 sub          change  "$LK/shared/subdir"       || { ok=0; fail "T29 symlinked dir member"; }
t29 wrong.conf   replace "$LK/shared/subdir"       || { ok=0; fail "T29 sub/../x resolved as the kernel does (steps out of where sub leads)"; }
t29 step.conf    replace "$LK/p/real"              || { ok=0; fail "T29 a .. out of an ordinary directory"; }
t29 target       change  "$LK/shared/real.conf"    || { ok=0; fail "T29 a link named like a pruned directory"; }
t29 up3.conf     change  "$LK/shared/real.conf"    || { ok=0; fail "T29 stepping out of a mount root is not reported"; }
t29 via.conf     repoint "$LK/config"              || { ok=0; fail "T29 a symlinked component in a writable mount"; }
t29 loop.conf    repoint "$LK/shared/loop1"        || { ok=0; fail "T29 a loop"; }
[[ "$ok" -eq 1 ]] && pass "T29 each link leading into a writable mount is warned about, naming what the agent could change or repoint"
[[ "$(grep -c 'leads somewhere the agent can change' "$ERR")" -eq 10 ]] \
  && ! grep -qF "$A/alias.sh" "$ERR" && ! grep -qF "$A/outside.md" "$ERR" && ! grep -qF "$A/peer.sh" "$ERR" \
  && pass "T29 exactly once per link; one staying inside its launcher, into another (read-only) launcher, or out of every mount is silent" \
  || fail "T29 warning count/silence (got $(grep -c 'leads somewhere the agent can change' "$ERR"): $(grep -F 'leads into' "$ERR" | tr '\n' ' '))"
# A launcher under a path with a space: its own link is not mistaken for a
# repointable link on the way (membership must not split the path).
SPL="$TMP/spl"; mk_launcher "$SPL/sp ace"; echo s > "$SPL/shared.conf"
ln -s ../../shared.conf "$SPL/sp ace/.ai-containers/shared.conf"
EXTRA_MOUNTS="$SPL" launch "$LAUNCHER" "$TMP/app"
[[ "$(grep -c 'leads somewhere the agent can change' "$ERR")" -eq 1 ]] \
  && grep -qF "change $SPL/shared.conf (at " <<<"$(grep -A1 -F "launcher link $SPL/sp ace/.ai-containers/shared.conf leads" "$ERR")" \
  && pass "T29 a launcher under a path with a space: its link is followed out, and named once" \
  || fail "T29 space in a launcher path (stderr: $(grep -A1 -F 'leads into' "$ERR" | tr '\n' ' '))"

# ── T30: the agent's identity must be numeric; find would error on anything
# else and the search would quietly find nothing. Refuse instead.
SANDBOX_UID=abc launch "$LAUNCHER" ..
[[ ! -s "$CAPTURE" ]] && grep -qF 'ERROR: SANDBOX_UID/SANDBOX_GID must be numeric' "$ERR" \
  && pass "T30 a non-numeric SANDBOX_UID refuses the launch" \
  || fail "T30 non-numeric SANDBOX_UID (docker run reached: $([[ -s "$CAPTURE" ]] && echo yes || echo no); stderr: $(grep ERROR "$ERR" | tr '\n' ' '))"
# Nor root: capsh switching 0 to 0 clears no capabilities, so the agent keeps
# DAC_OVERRIDE and owns the allowlist the root refresh loop reloads every 60 s
# (bugs review ENV-4). A root host user — sudo, a root WSL distro — included.
for id47 in UID GID; do
  if [[ "$id47" == UID ]]; then SANDBOX_UID=0 launch "$LAUNCHER" ..; else SANDBOX_GID=0 launch "$LAUNCHER" ..; fi
  [[ "$LAUNCH_RC" != 0 && ! -s "$CAPTURE" ]] && grep -qF 'ERROR: the agent must not run as root' "$ERR" \
    && pass "T30 SANDBOX_$id47=0 refuses the launch" \
    || fail "T30 SANDBOX_$id47=0 (rc=$LAUNCH_RC; docker run reached: $([[ -s "$CAPTURE" ]] && echo yes || echo no); stderr: $(grep ERROR "$ERR" | tr '\n' ' '))"
done

SANDBOX_UID=4294967296 launch "$LAUNCHER" ..
[[ ! -s "$CAPTURE" ]] && grep -qF 'ERROR: SANDBOX_UID/SANDBOX_GID must be numeric' "$ERR" \
  && pass "T30 ... and so does one beyond a 32-bit id, which find would reject" \
  || fail "T30 SANDBOX_UID=4294967296 (docker run reached: $([[ -s "$CAPTURE" ]] && echo yes || echo no))"

# ── T31: a directory you do not own, which you cannot list only because of a
# SUPPLEMENTARY group the agent does not have (root:<group> 0705: your class is
# that group, with nothing; the agent's is "other", with r-x). Mode bits alone
# guess your class wrong; only the kernel knows. Needs root to build another
# owner's directory and to run the search as an ordinary user.
if [[ "$(id -u)" -eq 0 ]] && command -v setpriv >/dev/null 2>&1; then
  SG="$TMP/sg"; mk_launcher "$SG/locked/p"; chown -R 1500:1500 "$SG/locked/p"
  chown 0:2600 "$SG/locked"; chmod 0705 "$SG/locked"; chmod 0755 "$TMP" "$SG"
  # tests/run-all.sh gives each test a 0700 TMPDIR: let the ordinary user
  # traverse (o+x only, no listing) every directory above the tree we own.
  d="$TMP"; while d="${d%/*}"; [[ -n "$d" ]]; do if [[ -O "$d" ]]; then chmod o+x "$d"; fi; done
  got="$(setpriv --reuid=1500 --regid=1500 --groups=2600 bash -c '
    set -euo pipefail
    eval "$(awk "/^launcher_dirs_in\\(\\) \\{/,/^}\$/" "$1")"
    out=(); unr=(); launcher_dirs_in out unr "$2" 1500 1500 1500; printf "%s|" ${unr[@]+"${unr[@]}"}' _ "$ENGINE/sandbox.sh" "$SG")"
  [[ "$got" == "$SG/locked|" ]] \
    && pass "T31 a directory hidden from you only by a supplementary group is reported" \
    || fail "T31 supplementary-group blind spot (got: ${got:-nothing})"
else
  printf 'SKIP: T31 — needs root and setpriv to build another owner'"'"'s directory (runs in the floor job)\n'
fi

# ── T32: the launcher you launch from is searched even when no mount holds it
# (an @repo primary, or launching another project from the engine checkout): a
# sandbox.env linked into a writable vault is what the host reads next time.
SOLO="$TMP/solo/.ai-containers"; mkdir -p "$TMP/solo" "$TMP/vault32"; cp -R "$LAUNCHER" "$SOLO"
rm -f "$SOLO/sandbox.env"; : > "$TMP/vault32/sandbox.env"; ln -s "$TMP/vault32/sandbox.env" "$SOLO/sandbox.env"
VAULT_PATH="$TMP/vault32" launch "$SOLO" "$TMP/app"
grep -qF "change $TMP/vault32/sandbox.env (at /workspace/vault/sandbox.env)" <<<"$(grep -A1 -F "launcher link $SOLO/sandbox.env leads somewhere the agent can change" "$ERR")" \
  && pass "T32 this launcher's own links are checked even when no mount holds it" \
  || fail "T32 unmounted launcher's link (stderr: $(grep -A1 -F 'leads into' "$ERR" | tr '\n' ' '))"

# ── T33: an engine checkout as the working dir is a writable mount root (NOTE)
# whose CLAUDE.md-style links point inside it: no warning, and no file bind
# that would make `git checkout` of the target fail with EBUSY.
ln -s sandbox.sh "$LAUNCHER/CLAUDE-like.md"
launch "$LAUNCHER" .
rm -f "$LAUNCHER/CLAUDE-like.md"
! grep -q 'leads somewhere the agent can change' "$ERR" && [[ -z "$(ro_overlays)" ]] \
  && ! grep -qF -- "$LAUNCHER/sandbox.sh:" <<<"$(mounts)" \
  && pass "T33 links inside a checkout used as the working dir: no warning, no file bind" \
  || fail "T33 engine-as-workdir links (stderr: $(grep -F 'leads into' "$ERR" | tr '\n' ' '); overlays: $(ro_overlays | tr '\n' ' '))"

# ── T34: a link is judged by EVERY writable mount that exposes its target. A
# peer launcher too deep for mount A's search (seven levels) but near the root
# of mount B is read-only through both: what B's scan finds is carried into A's
# view (GIT-51), so the link into it is not warned about. Through a mount rooted
# at the peer launcher itself, which cannot be overlaid, it stays writable:
# warned, naming that view.
MA="$TMP/ma"; PD="$MA/a/b/c/d/e/f/g"; mk_launcher "$PD/peer"
ln -s "$PD/peer/.ai-containers/sandbox-common.sh" "$LAUNCHER/deep-peer.sh"
EXTRA_MOUNTS="$PD $MA" launch "$LAUNCHER" ..   # the protecting mount first
m34="$(mounts)"
grep -qxF -- "$PD/peer/.ai-containers:/workspace/ma/a/b/c/d/e/f/g/peer/.ai-containers:ro" <<<"$m34" \
  && grep -qxF -- "$PD/peer/.ai-containers:/workspace/g/peer/.ai-containers:ro" <<<"$m34" \
  && ! grep -qF "launcher link $LAUNCHER/deep-peer.sh leads" "$ERR" \
  && pass "T34 a peer read-only through every mount that exposes it: the link into it is not warned about" \
  || fail "T34 deep peer (got: $(grep -F 'peer/.ai-containers' <<<"$m34" | tr '\n' ' '); stderr: $(grep -A1 -F 'deep-peer' "$ERR" | tr '\n' ' '))"
EXTRA_MOUNTS="$PD $PD/peer/.ai-containers" launch "$LAUNCHER" ..
rm -f "$LAUNCHER/deep-peer.sh"
grep -qF "it can change $PD/peer/.ai-containers/sandbox-common.sh (at /workspace/.ai-containers/sandbox-common.sh)" \
     <<<"$(grep -A1 -F "launcher link $LAUNCHER/deep-peer.sh leads" "$ERR")" \
  && pass "T34 a target read-only through one mount but writable through another is warned about" \
  || fail "T34 two mounts, one unprotected (stderr: $(grep -A1 -F 'deep-peer' "$ERR" | tr '\n' ' '))"

# ── T35: a link into a writable directory INSIDE the launcher (its blocked-
# traffic output, mounted read-write on its own) is not "staying home".
ln -s .agent-blocked/x.conf "$LAUNCHER/blk.conf"
launch "$LAUNCHER" ..
rm -f "$LAUNCHER/blk.conf"
grep -qF "it can change $LAUNCHER/.agent-blocked/x.conf (at /workspace/.agent-blocked/x.conf)" \
     <<<"$(grep -A1 -F "launcher link $LAUNCHER/blk.conf leads" "$ERR")" \
  && pass "T35 a link into a writable bind inside the launcher is warned about" \
  || fail "T35 link into .agent-blocked (stderr: $(grep -A1 -F 'blk.conf' "$ERR" | tr '\n' ' '))"

# ── T36: a link into a launcher that could not be overlaid (a name docker
# cannot carry) is not protected by that launcher: warned.
UR="$TMP/ur"; mk_launcher "$UR/c:o "
ln -s "$UR/c:o /.ai-containers/sandbox.sh" "$LAUNCHER/unrep.sh"
EXTRA_MOUNTS="$UR" launch "$LAUNCHER" "$TMP/app"
rm -f "$LAUNCHER/unrep.sh"
grep -qF "launcher link $LAUNCHER/unrep.sh leads somewhere the agent can change" "$ERR" \
  && pass "T36 a link into a launcher that could not be overlaid is warned about" \
  || fail "T36 link into an unrepresentable launcher (stderr: $(grep -F 'unrep' "$ERR" | tr '\n' ' '))"

# ── T37: _link_walk reads a link's target byte for byte — a target ending in a
# newline names a different file than the same text without it.
NLT="$TMP/nlt"; mkdir -p "$NLT/d"; : > "$NLT/d/f"$'\n'; ln -s "f"$'\n' "$NLT/d/l"
got="$(bash -c '
  set -euo pipefail
  for fn in _cd_phys _cd_bash _ci_path _case_flip _u8_locale _win_path _win_fs _win_mounts _disk_spell _link_walk _path_walk _readlink_exact; do eval "$(awk "/^$fn\\(\\) \\{/,/^}\$/" "$1")"; done
  _link_walk "$2"' _ "$ENGINE/sandbox.sh" "$NLT/d/l" | tr '\0\n' '|^')"
[[ "$got" == "$NLT/d/l|=$NLT/d/f^|" ]] \
  && pass "T37 a link target ending in a newline is followed exactly" \
  || fail "T37 trailing newline in a target (got: $got)"
# A link whose target cannot be read (removed between the scan and the read; a
# readlink that fails stands in) ends the walk at the link: nothing is taken for
# its target, and the read says it failed (GAP-2 slice 3).
mkdir -p "$TMP/rlfail"; printf '#!/bin/sh\nexit 1\n' > "$TMP/rlfail/readlink"; chmod +x "$TMP/rlfail/readlink"
got="$(PATH="$TMP/rlfail:$PATH" bash -c '
  set -uo pipefail
  for fn in _cd_phys _cd_bash _ci_path _disk_spell _link_walk _path_walk _readlink_exact; do eval "$(awk "/^$fn\\(\\) \\{/,/^}\$/" "$1")"; done
  v=kept; rc=0; _readlink_exact v "$2" || rc=$?; printf "rc=%s v=%s|" "$rc" "$v"
  _link_walk "$2"' _ "$ENGINE/sandbox.sh" "$NLT/d/l" | tr '\0\n' '|^')"
[[ "$got" == "rc=1 v=kept|$NLT/d/l|" ]] \
  && pass "T37 a link whose target cannot be read ends the walk there" \
  || fail "T37 an unreadable link target (got: $got)"

# ── T62: where readdir must spell a directory (one that ignores case on a
# filesystem whose kernel does not: WSL's drvfs) and its listing names nothing
# that is it, the launch is refused; the path as given was kept (automated
# security review of 1ed3de8). Here a directory that cannot be listed, the
# filesystem's case taken as drvfs's.
UNL="$TMP/unl"; mkdir -p "$UNL/d/sub" && UNLP="$(cd "$UNL/d/sub" && pwd -P)" && chmod 311 "$UNL/d"
if ls "$UNL/d" >/dev/null 2>&1; then
  printf 'NOTE: T62, T63 not run: a mode-311 directory can be listed here (root)\n'
else
  out="$(bash -c '
    set -euo pipefail
    for fn in _ci_path _case_flip _u8_locale _win_path _win_fs _win_mounts _disk_spell _ds_readdir _ci_name _q _term; do eval "$(awk "/^$fn\\(\\) \\{/,/^}\$/" "$1")"; done
    _ci_path() { return 0; }; _ci_name() { return 0; }; _ci_alias_fs() { return 0; }
    v="$2"; _disk_spell v; printf "SPELLED:%s\n" "$v"' _ "$ENGINE/sandbox.sh" "$UNLP" 2>&1)"; rc=$?
  [[ "$rc" != 0 && "$out" == *"names is sub"*"refusing the launch"* && "$out" != *SPELLED:* ]] \
    && pass "T62 a directory readdir must spell and cannot is refused" \
    || fail "T62 unlistable directory on a case-aliasing filesystem (rc=$rc; out: $out)"
  # ── T63: where Windows looks names up (_win_fs), every name is spelled from
  # readdir even where no directory on the way ignores case (ntfs3 is
  # case-sensitive): an 8.3 short name is never listed (automated security
  # review of 0e0ea9a). Here the same unlistable directory, the filesystem's
  # kind taken as Windows's and nothing else overridden.
  out="$(bash -c '
    set -euo pipefail
    for fn in _ci_path _case_flip _u8_locale _win_path _win_fs _win_mounts _disk_spell _ds_readdir _ci_name _ci_alias_fs _q _term; do eval "$(awk "/^$fn\\(\\) \\{/,/^}\$/" "$1")"; done
    _win_fs() { return 0; }
    v="$2"; _disk_spell v; printf "SPELLED:%s\n" "$v"' _ "$ENGINE/sandbox.sh" "$UNLP" 2>&1)"; rc=$?
  [[ "$rc" != 0 && "$out" == *"names is sub"*"refusing the launch"* && "$out" != *SPELLED:* ]] \
    && pass "T63 where Windows looks names up, a name readdir cannot list is refused, case-sensitive too" \
    || fail "T63 Windows filesystem, no directory ignoring case (rc=$rc; out: $out)"
fi
chmod 755 "$UNL/d"; rm -rf "$UNL"

# ── T71: where /proc/self/mountinfo cannot be read, _win_fs decides by statfs's
# type, and statfs names every FUSE filesystem fuse (virtiofs, smbnetfs,
# ntfs-3g and sshfs alike), so each counts as Windows on any kernel: the
# launch fails closed (bugs review GIT-47). 9p counts as drvfs, SMB and NTFS as
# themselves; ext4 and tmpfs do not.
out="$(bash -c '
  for fn in _win_fs; do eval "$(awk "/^$fn\\(\\) \\{/,/^}\$/" "$1")"; done
  OSTYPE=linux-gnu
  for c in fuse:0 fuse:1 fuseblk:0 v9fs:0 smb2:0 cifs:0 ntfs:0 ext2/ext3:1 tmpfs:1; do
    unset _wf_made; T="${c%:*}"
    _win_mounts() { _wm_ok=0; _wm_wsl="${c#*:}"; }
    stat() { printf "%s\n" "$T"; }
    if _win_fs /d; then r=1; else r=0; fi
    printf "%s=%s " "$c" "$r"
  done' _ "$ENGINE/sandbox.sh" 2>&1)"
[[ "$out" == "fuse:0=1 fuse:1=1 fuseblk:0=1 v9fs:0=1 smb2:0=1 cifs:0=1 ntfs:0=1 ext2/ext3:1=0 tmpfs:1=0 " ]] \
  && pass "T71 without mountinfo, every FUSE filesystem counts as Windows on any kernel, 9p, SMB and NTFS too, ext4 not" \
  || fail "T71 stat fallback (got '$out')"

# ── T38: what the agent can write cannot make the link check noisy or slow.
# Links planted in the launcher's own output directory are not walked; a
# launcher that is itself the working dir (writable by design, with a NOTE) is
# not walked; and at most 200 links per launcher are, with a NOTE beyond that.
OUT38="$TMP/out38"; mkdir -p "$OUT38" "$LAUNCHER/.agent-blocked"
ln -s "$OUT38/x" "$LAUNCHER/.agent-blocked/planted"
EXTRA_MOUNTS="$OUT38" launch "$LAUNCHER" ..
rm -f "$LAUNCHER/.agent-blocked/planted"
# A refused launch mounts nothing and names nothing: these absences count only for one that ran (GAP-26).
[[ "$LAUNCH_RC" == 0 ]] && ! grep -q 'leads somewhere the agent can change' "$ERR" \
  && pass "T38 a link planted in the launcher's output directory is not walked" \
  || fail "T38 planted output-dir link (rc=$LAUNCH_RC; stderr: $(grep -F 'leads somewhere' "$ERR" | tr '\n' ' '))"
ln -s "$OUT38/x" "$LAUNCHER/outward.conf"
EXTRA_MOUNTS="$OUT38" launch "$LAUNCHER" .
rm -f "$LAUNCHER/outward.conf"
! grep -q 'leads somewhere the agent can change' "$ERR" && grep -q 'NOTE:.*holds a launcher' "$ERR" \
  && pass "T38 a launcher that is the working dir is not walked (its NOTE says it is writable)" \
  || fail "T38 launcher-as-mount-root walked (stderr: $(grep -E 'NOTE|leads somewhere' "$ERR" | tr '\n' ' '))"
MANY="$TMP/many"; mk_launcher "$MANY/p"; mkdir -p "$MANY/w"
for n in $(seq 1 205); do ln -s "../../w/f$n" "$MANY/p/.ai-containers/l$n"; done
EXTRA_MOUNTS="$MANY" launch "$LAUNCHER" "$TMP/app"
[[ "$(grep -c 'leads somewhere the agent can change' "$ERR")" -eq 200 ]] \
  && grep -qF "NOTE: the other launchers the writable mounts expose hold more than 200 symlinks between them;" "$ERR" \
  && pass "T38 at most 200 links of the other launchers are walked, and the cap is named" \
  || fail "T38 cap (warnings: $(grep -c 'leads somewhere' "$ERR"); stderr: $(grep -F 'more than 200' "$ERR"))"

# ── T39: a launcher nested in one that cannot be overlaid needs that outer
# directory pinned, and it cannot be (same name): so it is not protected
# either, and must not be reported READ-ONLY.
NEST39="$TMP/n39"; mkdir -p "$NEST39/a: "; : > "$NEST39/a: /sandbox.sh"; : > "$NEST39/a: /sandbox-common.sh"
mk_launcher "$NEST39/a: /in"
EXTRA_MOUNTS="$NEST39" launch "$LAUNCHER" "$TMP/app"
[[ "$(grep -c "WARNING: cannot protect $NEST39/a: " "$ERR")" -eq 2 ]] && ! grep -qF "READ-ONLY: /workspace/n39/" "$ERR" \
  && pass "T39 a launcher nested in an unprotectable one is not reported READ-ONLY" \
  || fail "T39 nested in unprotectable (stderr: $(grep -E 'cannot protect|READ-ONLY: /workspace/n39' "$ERR" | tr '\n' ' '))"

# ── T40: a writable mount of a directory INSIDE a launcher (its tools.d, say)
# keeps those files writable whatever overlay the launcher gets: named. The
# launcher's own output directory, meant to be written, is not.
EXTRA_MOUNTS="$LAUNCHER/tools.d" launch "$LAUNCHER" ..
grep -qF "NOTE: $LAUNCHER/tools.d, part of launcher $LAUNCHER, is mounted writable at /workspace/tools.d;" "$ERR" \
  && ! grep -qF "NOTE: $LAUNCHER/.agent-blocked, part of launcher" "$ERR" \
  && pass "T40 a writable mount inside a launcher is named; its output directory is not" \
  || fail "T40 inner writable mount (stderr: $(grep -F 'part of launcher' "$ERR" | tr '\n' ' '))"

# ── T41: every launcher mount is recorded for the entrypoint to re-verify, so
# a concurrent container cannot swap a mount's source between the scan and the
# mount. For each overlay (:ro) and pin (:rw) the manifest carries the source's
# device:inode and the container-side destination; the anchor env carries the
# verify dir's own device:inode, and the verify dir is mounted :ro from under
# $HOME/.ai-containers, never from /workspace.
EXTRA_MOUNTS="$TMP" launch "$LAUNCHER" ..
# the verify mount exists, sourced from the group tree, read-only
vline="$(mounts | grep ':/run/ai-launcher:ro$' || true)"
[[ -n "$vline" && "${vline%%:*}" == "$HOME/.ai-containers/.verify-"* ]] \
  && pass "T41 the verify dir is mounted read-only at /run/ai-launcher, from under \$HOME/.ai-containers" \
  || fail "T41 verify mount (got: $vline)"
# the anchor env equals the verify dir's own device:inode
aenv="$(awk 'prev=="-e"{print} {prev=$0}' "$CAPTURE" | sed -n 's/^AI_LAUNCHER_ANCHOR=//p')"
[[ -n "$aenv" && "$aenv" == "$(cat "$CAPTURE.anchor" 2>/dev/null)" ]] \
  && pass "T41 AI_LAUNCHER_ANCHOR is the verify dir's own device:inode" \
  || fail "T41 anchor env (got: '$aenv', dir: '$(cat "$CAPTURE.anchor" 2>/dev/null)')"
# the manifest lists each overlay and pin, with its SOURCE's device:inode and dest
declare -A man=()
while IFS= read -r -d '' dev && IFS= read -r -d '' ino && IFS= read -r -d '' dst; do
  man["$dst"]="$dev:$ino"
done < "$CAPTURE.manifest"
ok=1
# the project overlay (an overlay source) and the pin above it (a pin source)
for pair in "$LAUNCHER=/workspace/$tbase/proj/.ai-containers" "$PROJ=/workspace/$tbase/proj"; do
  src="${pair%%=*}"; dst="${pair#*=}"
  want="$(p_dev_ino "$src" | tr ' ' ':')"
  [[ "${man[$dst]:-}" == "$want" ]] || { ok=0; fail "T41 manifest $dst -> ${man[$dst]:-MISSING} (want $want for $src)"; }
done
[[ "$ok" -eq 1 ]] && pass "T41 the manifest records each overlay and pin by its source's device:inode and its destination"
# nothing under /workspace is a verify source
[[ "${vline%%:*}" != /workspace/* ]] && pass "T41 the verify source is never under /workspace" || fail "T41 verify source is under /workspace: $vline"

# ── T42: nothing to guard → no verify mount and no anchor at all. An open-mode
# launch has no output directories, and here it mounts no host path of yours:
# no working directory, so nothing that a launcher or a swap could reach. (A
# restricted launch always guards its .agent-blocked: T61. A mounted host path
# is guarded too: LNCH-27, T90.)
: > "$CAPTURE"; ( cd "$LAUNCHER" && bash ./sandbox.sh open ) >/dev/null 2>"$ERR" </dev/null
[[ -z "$(mounts | grep ':/run/ai-launcher:ro$' || true)" ]] \
  && [[ -z "$(awk 'prev=="-e"{print} {prev=$0}' "$CAPTURE" | grep '^AI_LAUNCHER_ANCHOR=' || true)" ]] \
  && pass "T42 a launch with nothing to guard adds no verify mount or anchor" \
  || fail "T42 spurious verify machinery (mounts: $(mounts | grep -F /run/ai-launcher | tr '\n' ' '))"
# …and a restricted one guards only its output directory and its working directory.
launch "$LAUNCHER" "$TMP/app"
[[ "$(tr '\0' '\n' < "$CAPTURE.manifest" 2>/dev/null | grep -c '^/workspace/')" == 2 ]] \
  && grep -qxF /workspace/.agent-blocked <<<"$(tr '\0' '\n' < "$CAPTURE.manifest" 2>/dev/null)" \
  && grep -qxF /workspace/app <<<"$(tr '\0' '\n' < "$CAPTURE.manifest" 2>/dev/null)" \
  && pass "T42 a restricted launch with no launcher mounts guards only its .agent-blocked and its working directory" \
  || fail "T42 restricted manifest ($(tr '\0' '\n' < "$CAPTURE.manifest" 2>/dev/null | grep '^/workspace/' | tr '\n' ' '))"

# ── T43: the host launcher must not use GNU-only `stat -c` (macOS has only BSD
# `stat -f`). A shim that rejects -c and serves -f stands in for a BSD host:
# the launch must still reach docker run, with a well-formed anchor, not abort
# under set -euo pipefail. (The manifest's dev:ino need not match anything here;
# on a real macOS host the entrypoint then goes by the times: T43b.)
BSD="$TMP/bsdbin"; mkdir -p "$BSD"
REAL_STAT="$(command -v stat)"
if [[ "$_P_STAT_GNU" == 1 ]]; then f_via="-c"; else f_via="-f"; fi
cat > "$BSD/stat" <<SH
#!/usr/bin/env bash
# BSD-only: no -c. -f FMT is served by the real stat — natively on a BSD host,
# through GNU's -c (same %d/%i letters) on a GNU one.
if [[ "\$1" == -c ]]; then echo "stat: illegal option -- c" >&2; exit 1; fi
if [[ "\$1" == -f ]]; then fmt="\$2"; shift 2; exec "$REAL_STAT" $f_via "\$fmt" "\$@"; fi
exec "$REAL_STAT" "\$@"
SH
chmod +x "$BSD/stat"
: > "$CAPTURE"
( cd "$LAUNCHER" && PATH="$BSD:$PATH" bash ./sandbox.sh restricted .. ) >/dev/null 2>"$ERR"; bsd_rc=$?
[[ "$bsd_rc" -eq 0 && -s "$CAPTURE" ]] \
  && pass "T43 a BSD-only stat host still reaches docker run (no GNU stat -c in the launcher)" \
  || fail "T43 BSD stat launch (rc=$bsd_rc, reached docker=$([[ -s "$CAPTURE" ]] && echo yes || echo no); $(tail -1 "$ERR"))"
aenv="$(awk 'prev=="-e"{print} {prev=$0}' "$CAPTURE" | sed -n 's/^AI_LAUNCHER_ANCHOR=//p')"
[[ "$aenv" =~ ^[0-9]+:[0-9]+$ ]] \
  && pass "T43 the anchor is still a well-formed device:inode via stat -f" \
  || fail "T43 anchor via BSD stat (got: '$aenv')"


# ── T43b: beside the manifest, on a Mac, when each entry was last changed. The file sharing of a Mac gives
# a container other device and inode numbers, but that time, so with Docker Desktop there the entrypoint
# goes by it (tests/test-launcher-verify.sh, 8). First that of the manifest, then for each entry of the
# manifest, in its order, its own, those of some of the things in it, and its destination. The manifest
# itself stays as it was, since an image built before this reads that alone. Here sandbox.sh takes itself
# to be on a Mac, on every host.
changed43() { if [[ "$_P_STAT_GNU" == 1 ]]; then LC_ALL=C stat -c '%.9Z' "$1"; else LC_ALL=C stat -f '%.9Fc' "$1"; fi; }
of43() { local i; for (( i = 3; i < ${#t43[@]}; i += 3 )); do [[ "${t43[i]}" != "$1" ]] || printf '%s %s' "${t43[i-2]}" "${t43[i-1]}"; done; }
# mac43 [<NAME=value>…]: a launch on a Mac, with $M43 mounted beside the project; t43 is its list then.
mac43() {
  rm -f "$CAPTURE.times" "$CAPTURE.manifest"; : > "$CAPTURE"
  ( cd "$LAUNCHER" && env PATH="$TMP/bin43:$PATH" EXTRA_MOUNTS="$M43" "$@" bash ./sandbox43.sh restricted .. ) >/dev/null 2>"$ERR" </dev/null; LAUNCH_RC=$?
  t43=(); [[ ! -e "$CAPTURE.times" ]] || mapfile -d '' -t t43 < "$CAPTURE.times"
}
H43="$TMP/h43"; mkdir -p "$H43"; mk_launcher "$H43/.ai-containers"
M43="$TMP/m43"; mkdir -p "$M43/dir.d" "$M43/sp ace" "$M43/shut" "$TMP/bin43"; mk_launcher "$M43/l43"
for f in a-b_c.d .hidden second odd,name odd=name; do : > "$M43/$f"; done; ln "$M43/second" "$TMP/second43"; ln -s a-b_c.d "$M43/link"
awk 'NR == 2 { print "OSTYPE=darwin24" } { print }' "$LAUNCHER/sandbox.sh" > "$LAUNCHER/sandbox43.sh"
if [[ ! "$(changed43 "$M43")" =~ ^[1-9][0-9]*\.[0-9]{9}$ || "$(changed43 "$M43")" == *0000000 ]]; then
  printf 'SKIP: T43b: this disk does not say exactly when a folder was changed (%s)\n' "$(changed43 "$M43")"
else
  mac43; mapfile -d '' -t m43 < "$CAPTURE.manifest"
  [[ "$LAUNCH_RC" == 0 && -n "${t43[0]:-}" && "${t43[0]}" == "$(cat "$CAPTURE.vtimes")" ]] && pass "T43b the list begins with when the manifest was last changed" \
    || fail "T43b first '${t43[0]:-}', seen '$(cat "$CAPTURE.vtimes")' (rc=$LAUNCH_RC; $(tail -1 "$ERR"))"
  told43() { awk 'prev=="-e"{print} {prev=$0}' "$CAPTURE" | sed -n 's/^AI_LAUNCHER_LIST=//p'; }
  [[ -n "$(told43)" && "$(told43)" == "$(cat "$CAPTURE.vlist")" ]] && pass "T43b the container is told the manifest's inode, to see whether that of a file arrives" \
    || fail "T43b the manifest's inode: told '$(told43)', seen '$(cat "$CAPTURE.vlist")'"
  aenv="$(awk 'prev=="-e"{print} {prev=$0}' "$CAPTURE" | sed -n 's/^AI_LAUNCHER_ANCHOR=//p')"
  [[ -n "$aenv" && "$aenv" == "$(cat "$CAPTURE.anchor")" ]] && pass "T43b and the numbers of its own folder as ever, without which it checks nothing" || fail "T43b the anchor: told '$aenv', seen '$(cat "$CAPTURE.anchor")'"
  d43="" e43=""
  for (( i = 2; i < ${#m43[@]}; i += 3 )); do d43+="${m43[i]}"$'\n'; done
  for (( i = 3; i < ${#t43[@]}; i += 3 )); do e43+="${t43[i]}"$'\n'; done
  [[ -n "$d43" && "$d43" == "$e43" ]] && pass "T43b it has each destination of the manifest, in the same order" \
    || fail "T43b destinations: $(diff <(printf '%s' "$d43") <(printf '%s' "$e43") | head -5 | tr '\n' ' ')"
  ok=1
  for pair in "$LAUNCHER=/workspace/proj/.ai-containers" "$PROJ=/workspace/proj" "$M43=/workspace/m43" "$M43/l43=/workspace/m43/l43" "$LAUNCHER/.agent-blocked=/workspace/.agent-blocked"; do
    got="$(of43 "${pair#*=}")"; [[ "${got%% *}" == "$(changed43 "${pair%%=*}")" ]] || { ok=0; fail "T43b ${pair#*=}: '$got' (want $(changed43 "${pair%%=*}"))"; }
  done
  [[ "$ok" -eq 1 ]] && pass "T43b with when its source was last changed: an overlay, a pin, a mounted folder, an output directory"
  # Of the things in it: files and folders, but no link, no file with a second name, which another folder
  # could have as well, nothing that is a mount of its own, and no name that would need quoting.
  want43=".hidden=$(changed43 "$M43/.hidden"),a-b_c.d=$(changed43 "$M43/a-b_c.d"),dir.d=$(changed43 "$M43/dir.d"),shut=$(changed43 "$M43/shut")"
  # In any order: that of a glob goes by the locale, and the entrypoint takes whichever of them it finds.
  got="$(of43 /workspace/m43)"; [[ "$(tr ',' '\n' <<<"${got#* }" | LC_ALL=C sort | paste -sd , -)" == "$want43" ]] && pass "T43b and with the times of the things in it that no other folder can have" || fail "T43b things: '${got#* }' (want $want43)"
  mkdir "$M43/shut/many"; for (( i = 10; i < 40; i++ )); do : > "$M43/shut/many/f$i"; done
  mac43 EXTRA_MOUNTS="$M43/shut/many"; got="$(of43 /workspace/many)"; [[ "$(tr ',' '\n' <<<"${got#* }" | grep -c =)" == 12 ]] && pass "T43b twelve of them at the most" || fail "T43b of thirty: $got"
  if [[ "$(id -u)" -ne 0 ]]; then
    chmod 0300 "$M43/shut"; mac43 EXTRA_MOUNTS="$M43/shut:ro"; got="$(of43 /workspace/shut)"; [[ "$LAUNCH_RC" == 0 && "$got" == "$(changed43 "$M43/shut") -" ]] && pass "T43b a folder that you cannot list has its own time alone" || fail "T43b one that cannot be listed: '$got' (rc=$LAUNCH_RC; $(tail -1 "$ERR"))"
    chmod 0000 "$M43/shut"; mac43 EXTRA_MOUNTS="$M43/shut:ro"; got="$(of43 /workspace/shut)"; [[ "$LAUNCH_RC" == 0 && "$got" == "$(changed43 "$M43/shut") -" ]] && pass "T43b so has one that you cannot enter" || fail "T43b one that cannot be entered: '$got' (rc=$LAUNCH_RC; $(tail -1 "$ERR"))"
    chmod 0700 "$M43/shut"
  else printf 'SKIP: T43b folders without rights — chmod does not constrain root\n'; fi
  # A disk that keeps no exact time (seven zeros at the end, or nothing), a stat that gives whole seconds
  # (uutils'), and a folder that is another one by the time it is entered.
  cat > "$TMP/bin43/stat" <<STAT43
#!/usr/bin/env bash
out="\$("$(type -P stat)" "\$@")"; rc=\$?; n="\${!#}"
if [[ "\$2" == *%.9* ]]; then
  [[ "\$LC_ALL" == C ]] || : > "$TMP/locale43"
  case "\$STAT43" in
    none)  [[ "\$PWD" != "$M43" ]] || out="\$(sed -E 's/[0-9]+\\.[0-9]{9} /0.000000000 /' <<<"\$out")" ;;
    exfat) [[ "\$PWD" != "$M43" ]] || out="\$(sed -E 's/[0-9]{7} \\./0000000 ./' <<<"\$out")" ;;
    man)   [[ "\$n" != */manifest ]] || out="\$(sed -E 's/\\.[0-9]{9} /.000000000 /' <<<"\$out")" ;;
    uutils) out="\$(sed -E 's/\\.[0-9]{9} / /' <<<"\$out")" ;;
    other) [[ "\$PWD" != "$M43" ]] || out="\$(sed -E '1s/^([0-9]+) [0-9]+ /\\1 7 /' <<<"\$out")" ;;
  esac
fi
[[ -z "\$out" ]] || printf '%s\n' "\$out"; exit "\$rc"
STAT43
  chmod +x "$TMP/bin43/stat"; rm -f "$TMP/locale43"
  # A folder with nothing in it but what is mounted there has nothing to be known by where Docker Desktop changes it for
  # each such mount: the word mounts says so.
  mac43 EXTRA_MOUNTS="$H43"; [[ "$LAUNCH_RC" == 0 && "$(of43 /workspace/h43)" == "$(changed43 "$H43") mounts" ]] && pass "T43b a folder with nothing in it but a launcher, which is mounted there, is said to be such a one" \
    || fail "T43b nothing but mounts: '$(of43 /workspace/h43)' (want $(changed43 "$H43") mounts; rc=$LAUNCH_RC; $(tail -1 "$ERR"))"
  : > "$H43/sp ace"; mac43 EXTRA_MOUNTS="$H43"; [[ "$LAUNCH_RC" == 0 && "$(of43 /workspace/h43)" == "$(changed43 "$H43") -" ]] && pass "T43b … but not with something else in it, whatever it is called" \
    || fail "T43b nothing but mounts, and one more: '$(of43 /workspace/h43)' (rc=$LAUNCH_RC; $(tail -1 "$ERR"))"
  for k in none exfat; do mac43 STAT43="$k"; [[ "$LAUNCH_RC" == 0 && "$(of43 /workspace/m43)" == "- -" && "$(of43 /workspace/proj)" == [1-9]* ]] && pass "T43b a disk that keeps no exact time ($k) is said to" || fail "T43b $k: '$(of43 /workspace/m43)' (rc=$LAUNCH_RC; $(tail -1 "$ERR"))"; done
  for k in man uutils; do mac43 STAT43="$k"; [[ "$LAUNCH_RC" == 0 && "${#t43[@]}" == 0 && -s "$CAPTURE.manifest" ]] && pass "T43b no list where the manifest's own is not exact ($k)" || fail "T43b $k: ${#t43[@]} in the list (rc=$LAUNCH_RC; $(tail -1 "$ERR"))"; done
  mac43 STAT43=other; [[ "$LAUNCH_RC" != 0 && ! -s "$CAPTURE" ]] && err_names "$M43 is no longer what was checked" && pass "T43b a folder that is another one once it is entered refuses the launch" || fail "T43b another one (rc=$LAUNCH_RC; $(tail -1 "$ERR"))"
  [[ ! -e "$TMP/locale43" ]] && pass "T43b and every time is asked for in the C locale" || fail "T43b a time was asked for in another locale"
  rm "$TMP/bin43/stat"
  # Switched off there is none, and the manifest is as ever. It is this machine's to say, never a file that comes with a branch.
  mac43 SANDBOX_MOUNT_TIME_CHECK=off; [[ "$LAUNCH_RC" == 0 && "${#t43[@]}" == 0 && -z "$(told43)" && -s "$CAPTURE.manifest" ]] && pass "T43b SANDBOX_MOUNT_TIME_CHECK=off: no list of times, and the manifest" || fail "T43b off (rc=$LAUNCH_RC, ${#t43[@]} in the list)"
  printf 'SANDBOX_MOUNT_TIME_CHECK=off\n' > "$LAUNCHER/sandbox.env"; mac43; rm -f "$LAUNCHER/sandbox.env"
  [[ "${#t43[@]}" -gt 0 ]] && grep -q 'ignoring SANDBOX_MOUNT_TIME_CHECK' "$ERR" && pass "T43b off in sandbox.env, which git can bring, is ignored, and that is said" \
    || fail "T43b off in sandbox.env ($(grep -F SANDBOX_MOUNT_TIME_CHECK "$ERR" | head -2 | tr '\n' ' '))"
fi
# On Linux the numbers arrive, and a launch is what it was.
if [[ "$OSTYPE" == linux* ]]; then
  launch "$LAUNCHER" ..; [[ "$LAUNCH_RC" == 0 && ! -e "$CAPTURE.times" && -z "$(told43)" && -s "$CAPTURE.manifest" ]] && pass "T43b on Linux there is no list of times" || fail "T43b a list of times on Linux (rc=$LAUNCH_RC)"
fi
rm -rf "$LAUNCHER/sandbox43.sh" "$TMP/bin43" "$M43" "$TMP/second43"
SANDBOX_MOUNT_TIME_CHECK=maybe launch "$LAUNCHER" ..
[[ "$LAUNCH_RC" -ne 0 && ! -s "$CAPTURE" ]] && err_names 'SANDBOX_MOUNT_TIME_CHECK takes on or off; it is: maybe' \
  && pass "T43b any other value of SANDBOX_MOUNT_TIME_CHECK refuses the launch" || fail "T43b maybe (rc=$LAUNCH_RC; $(tail -1 "$ERR"))"

# ── T44: the sweep of verify dirs a crashed launch left behind. Swept only when
# BOTH older than an hour and its launcher pid is gone; a fresh one is kept even
# with a dead pid (it may belong to a launch still setting up — a pid can look
# dead from another namespace or host); and a dir that will not go must not
# abort this launch under set -e.
VBASE="$HOME/.ai-containers"; mkdir -p "$VBASE"
sleep 0 & deadpid=$!; wait "$deadpid" 2>/dev/null || true
mkdir -p "$VBASE/.verify-$deadpid-1" "$VBASE/.verify-$deadpid-2" "$VBASE/.verify-$$-3"
touch -t 202001010000 "$VBASE/.verify-$deadpid-1"            # stale: old + dead pid
touch -t 202001010000 "$VBASE/.verify-$$-3"                  # old, but its pid ($$, this test) is alive
launch "$LAUNCHER" ..
[[ ! -e "$VBASE/.verify-$deadpid-1" && -d "$VBASE/.verify-$deadpid-2" && -d "$VBASE/.verify-$$-3" ]] \
  && pass "T44 an old verify dir of a dead launch is swept; a fresh one, or an old one whose pid lives, is kept" \
  || fail "T44 sweep (old+dead: $([[ -e "$VBASE/.verify-$deadpid-1" ]] && echo kept || echo gone), fresh: $([[ -d "$VBASE/.verify-$deadpid-2" ]] && echo kept || echo gone), old+live: $([[ -d "$VBASE/.verify-$$-3" ]] && echo kept || echo gone))"
rm -rf "$VBASE/.verify-$deadpid-2" "$VBASE/.verify-$$-3"
if [[ "$(id -u)" -ne 0 ]]; then
  stuck="$VBASE/.verify-$deadpid-3"; mkdir -p "$stuck/ro"; : > "$stuck/ro/f"; chmod 0500 "$stuck/ro"
  touch -t 202001010000 "$stuck"
  launch "$LAUNCHER" ..
  chmod 0700 "$stuck/ro"; rm -rf "$stuck"
  [[ "${LAUNCH_RC:-1}" -eq 0 && -s "$CAPTURE" ]] \
    && pass "T44 a stale dir that cannot be removed does not abort the launch" \
    || fail "T44 unremovable stale dir aborted the launch (rc=${LAUNCH_RC:-?}; $(tail -1 "$ERR"))"
else
  printf 'SKIP: T44 unremovable stale dir — chmod does not constrain root\n'
fi

# ── T45: the GNU/BSD stat probe must not depend on the working directory. Run
# from one that cannot be searched, a probe of `.` fails, a GNU host is taken
# for BSD, and `stat -f` (GNU: filesystem status) hands the entrypoint garbage
# for an anchor. The anchor must still be two numbers.
if [[ "$(id -u)" -ne 0 ]]; then
  UNS="$TMP/unsearchable"; mkdir -p "$UNS"; : > "$CAPTURE"
  ( cd "$UNS" && chmod 000 "$UNS" && bash "$LAUNCHER/sandbox.sh" open "$PROJ" ) >/dev/null 2>"$ERR" </dev/null
  chmod 0755 "$UNS"
  aenv="$(awk 'prev=="-e"{print} {prev=$0}' "$CAPTURE" | sed -n 's/^AI_LAUNCHER_ANCHOR=//p')"
  [[ "$aenv" =~ ^[0-9]+:[0-9]+$ ]] \
    && pass "T45 launched from an unsearchable directory, the anchor is still device:inode" \
    || fail "T45 unsearchable cwd (anchor: '$aenv'; $(tail -1 "$ERR"))"
else
  printf 'SKIP: T45 — chmod does not constrain root\n'
fi

# ── T46: the agent decides how many launchers there are — two empty files make
# one — so what it plants is bounded per LAUNCH, not per launcher. Past
# SANDBOX_LAUNCHER_MAX (50) launchers and unlistable directories to overlay, the
# launch is refused, naming where; the links of every launcher but this one
# share one budget of 200, and this launcher keeps its own.
FAKE="$TMP/fake46"; mkdir -p "$FAKE/w"
for n in $(seq 1 51); do mk_launcher "$FAKE/p$n"; done
EXTRA_MOUNTS="$FAKE" launch "$LAUNCHER" "$TMP/app"
[[ "$LAUNCH_RC" != 0 && ! -s "$CAPTURE" ]] \
  && grep -qF 'ERROR: the writable mounts hold more than 50 launchers and unlistable directories' "$ERR" \
  && grep -qE "^         $FAKE/p[0-9]+/\.ai-containers\$" "$ERR" && grep -qF 'raise SANDBOX_LAUNCHER_MAX' "$ERR" \
  && pass "T46 past SANDBOX_LAUNCHER_MAX the launch is refused, naming where" \
  || fail "T46 cap not enforced (rc=$LAUNCH_RC; stderr: $(grep -A3 ERROR "$ERR" | tr '\n' ' '))"
[[ "$(grep -cE "^         $FAKE/" "$ERR")" -le 5 ]] \
  && pass "T46 the refusal names at most five of them" \
  || fail "T46 refusal floods (named: $(grep -cE "^         $FAKE/" "$ERR"))"
# A name the agent chose reaches your terminal: quoted, never raw escapes.
ESC46="$TMP/esc46"; mk_launcher "$ESC46/a"; mk_launcher "$ESC46/z"$'\e]0;pwned\a'
SANDBOX_LAUNCHER_MAX=1 EXTRA_MOUNTS="$ESC46" launch "$LAUNCHER" "$TMP/app"
! grep -q $'\e' "$ERR" && grep -q 'pwned' "$ERR" && grep -qF 'ERROR: the writable mounts hold more than 1' "$ERR" \
  && pass "T46 a planted name in the refusal is quoted, not printed raw" \
  || fail "T46 raw escape in the refusal (stderr: $(grep -A7 ERROR "$ERR" | cat -v | tr '\n' ' '))"
rm -rf "$ESC46"
SANDBOX_LAUNCHER_MAX=60 EXTRA_MOUNTS="$FAKE" launch "$LAUNCHER" "$TMP/app"
[[ "$LAUNCH_RC" == 0 && -s "$CAPTURE" ]] \
  && pass "T46 raising SANDBOX_LAUNCHER_MAX lets the launch through" \
  || fail "T46 raised cap still refused (rc=$LAUNCH_RC; stderr: $(grep -A2 ERROR "$ERR" | tr '\n' ' '))"
SANDBOX_LAUNCHER_MAX=abc EXTRA_MOUNTS="$FAKE" launch "$LAUNCHER" "$TMP/app"
[[ "$LAUNCH_RC" != 0 ]] && grep -qF 'ERROR: SANDBOX_LAUNCHER_MAX must be a whole number from 1 to 999999' "$ERR" \
  && pass "T46 a SANDBOX_LAUNCHER_MAX that is not a number refuses the launch" \
  || fail "T46 bad SANDBOX_LAUNCHER_MAX (rc=$LAUNCH_RC; stderr: $(tr '\n' ' ' < "$ERR"))"
rm -rf "$FAKE"
# A candidate that cannot be mounted (a name that is not UTF-8) gets no overlay,
# so it covers nothing: what is nested in it counts toward the cap. It was
# discounted, and 3,000 launchers under one passed SANDBOX_LAUNCHER_MAX=5 with a
# WARNING each (review of the batch 1 hotfix; LNCH-4).
# APFS refuses a name that is not UTF-8 ("Illegal byte sequence"); there the
# candidate is one with a ':' and a CR, which no form of the bind carries either.
BAD47="$TMP/bad47"; b47="bad"$'\xff'
mk_launcher "$BAD47/$b47" 2>/dev/null || { b47="bad:"$'\r'"x"; mk_launcher "$BAD47/$b47"; }
for n in $(seq 1 8); do mk_launcher "$BAD47/$b47/.ai-containers/n$n"; done
SANDBOX_LAUNCHER_MAX=5 EXTRA_MOUNTS="$BAD47" launch "$LAUNCHER" "$TMP/app"
[[ "$LAUNCH_RC" != 0 ]] && grep -qF 'ERROR: the writable mounts hold more than 5 launchers' "$ERR" \
  && pass "T46 launchers nested in one that cannot be overlaid count toward the cap" \
  || fail "T46 an unrepresentable launcher still discounts what it holds (rc=$LAUNCH_RC)"
rm -rf "$BAD47"
# A launcher candidate you can search but not list can hide a FIFO by name — a
# sandbox.sh the host runs at the next launch, written through the read-only
# overlay — so it refuses, as such a git directory does (automated security
# review of c687370). One nobody can search (chmod 000) keeps the WARNING.
if [[ "$(id -u)" != 0 ]]; then
  SRCH47="$TMP/srch47"; mkdir -p "$SRCH47/d"; chmod 0300 "$SRCH47/d"
  EXTRA_MOUNTS="$SRCH47" launch "$LAUNCHER" "$TMP/app"
  [[ "$LAUNCH_RC" != 0 ]] && grep -qF "can be searched but not listed" "$ERR" \
    && pass "T46 a launcher candidate searchable but not listable refuses the launch" \
    || fail "T46 searchable unlistable directory not refused (rc=$LAUNCH_RC)"
  chmod 0755 "$SRCH47/d"; rm -rf "$SRCH47"
fi
# The same when only a PIN on the way cannot be handed to docker (a parent named
# `x: `): the overlay loop refuses the whole candidate, so counting must too
# (security review of 019392c).
PIN47="$TMP/pin47"; mkdir -p "$PIN47/x: "; mk_launcher "$PIN47/x: /p"
for n in $(seq 1 8); do mk_launcher "$PIN47/x: /p/.ai-containers/n$n"; done
SANDBOX_LAUNCHER_MAX=5 EXTRA_MOUNTS="$PIN47" launch "$LAUNCHER" "$TMP/app"
[[ "$LAUNCH_RC" != 0 ]] && grep -qF 'ERROR: the writable mounts hold more than 5 launchers' "$ERR" \
  && pass "T46 … and nested in one whose pins cannot be made" \
  || fail "T46 an unmountable pin still discounts what the launcher holds (rc=$LAUNCH_RC)"
rm -rf "$PIN47"
# …and counting them stays cheap: the test above, run per candidate before the
# refusal, cost two od|awk pipelines a launcher — 2,000 planted ones took 52 s
# to be refused, 1 s before it (review of batch 9, finding 1).
MANY47="$TMP/many47"; for n in $(seq 1 2000); do mk_launcher "$MANY47/a/b/n$n"; done
t47=$SECONDS
SANDBOX_LAUNCHER_MAX=5 EXTRA_MOUNTS="$MANY47" launch "$LAUNCHER" "$TMP/app"
t47=$((SECONDS - t47))
[[ "$LAUNCH_RC" != 0 && "$t47" -lt 20 ]] && grep -qF 'ERROR: the writable mounts hold more than 5 launchers' "$ERR" \
  && pass "T46 2,000 planted launchers are refused in seconds (${t47}s)" \
  || fail "T46 counting 2,000 launchers took ${t47}s (rc=$LAUNCH_RC)"
rm -rf "$MANY47"
if [[ "$(id -u)" != 0 ]]; then
  UNR="$TMP/unr46"
  for n in $(seq 1 51); do mkdir -p "$UNR/d$n"; chmod 000 "$UNR/d$n"; done
  EXTRA_MOUNTS="$UNR" launch "$LAUNCHER" "$TMP/app"
  [[ "$LAUNCH_RC" != 0 ]] && grep -qF 'ERROR: the writable mounts hold more than 50 launchers and unlistable directories' "$ERR" \
    && pass "T46 unlistable directories count toward the same limit" \
    || fail "T46 unlistable dirs not capped (rc=$LAUNCH_RC; stderr: $(grep -A2 ERROR "$ERR" | tr '\n' ' '))"
  chmod -R u+rwx "$UNR"; rm -rf "$UNR"
else
  printf 'SKIP: T46 unlistable directories — chmod does not constrain root\n'
fi
FAKE="$TMP/fake46l"; mkdir -p "$FAKE/w"
for n in 1 2 3; do
  mk_launcher "$FAKE/p$n"
  for m in $(seq 1 150); do ln -s "../../w/f$m" "$FAKE/p$n/.ai-containers/l$m"; done
done
ln -s "$FAKE/w/own" "$LAUNCHER/own46.conf"
# And one with no links, in a mount scanned after: past the budget it is named
# without being searched, so the budget bounds what the search costs too.
FAKE2="$TMP/fake46e"; mk_launcher "$FAKE2/e"
EXTRA_MOUNTS="$FAKE $FAKE2" launch "$LAUNCHER" "$TMP/app"
rm -f "$LAUNCHER/own46.conf"
w46="$(grep -c 'leads somewhere the agent can change' "$ERR")"
[[ "$w46" -eq 201 ]] && grep -qF "WARNING: launcher link $LAUNCHER/own46.conf leads somewhere" "$ERR" \
  && [[ "$(grep -c 'hold more than 200 symlinks between them' "$ERR")" -eq 1 ]] \
  && pass "T46 the other launchers share one 200-link budget; this launcher's own links are still checked" \
  || fail "T46 link budget (warnings: $w46; stderr: $(grep -E 'more than 200|own46' "$ERR" | tr '\n' ' '))"
# Planted launchers can use the budget up before a real one is reached, so
# every launcher whose links went unchecked is named — never a silent stop.
unc46="$(sed -n '/hold more than 200 symlinks between them/,/^[^ ]/p' "$ERR")"
# 150 links each against a 200 budget: the first one walked is checked whole,
# the other two are not — whichever order find hands them over in.
[[ "$(grep -cE "^ +$FAKE/p[123]/\.ai-containers\$" <<<"$unc46")" -eq 2 ]] \
  && pass "T46 the launchers whose links were not all checked are named" \
  || fail "T46 unchecked launchers not named (stderr: $(tr '\n' ' ' <<<"$unc46"))"
grep -qE "^ +$FAKE2/e/\.ai-containers\$" <<<"$unc46" \
  && pass "T46 a launcher reached past the budget is named without being searched" \
  || fail "T46 launcher past the budget searched (stderr: $(tr '\n' ' ' <<<"$unc46"))"
rm -rf "$FAKE" "$FAKE2"

# ── T47: the limit counts what is overlaid, not every launcher found. One
# read-only overlay covers whatever is nested inside it, so launchers there
# cost nothing (review of 643d9bd).
NEST47="$TMP/nest47"; mk_launcher "$NEST47/outer"
for n in 1 2 3; do mk_launcher "$NEST47/outer/.ai-containers/in$n"; done
SANDBOX_LAUNCHER_MAX=1 EXTRA_MOUNTS="$NEST47" launch "$LAUNCHER" "$TMP/app"
[[ "$LAUNCH_RC" == 0 && -s "$CAPTURE" ]] && ! grep -q 'ERROR: the writable mounts hold more than' "$ERR" \
  && pass "T47 launchers nested in one overlay count as that one overlay" \
  || fail "T47 nested launchers counted (rc=$LAUNCH_RC; stderr: $(grep -A3 ERROR "$ERR" | tr '\n' ' '))"
rm -rf "$NEST47"

# ── T48: … but only an overlay that is MADE covers what is nested in it. A
# writable mount whose root holds a launcher stays writable (with a NOTE), so
# every launcher nested in it gets an overlay of its own and counts — the agent
# can write those two files at the root (security review of c0d48d9).
ROOT48="$TMP/root48"; mkdir -p "$ROOT48"; : > "$ROOT48/sandbox.sh"; : > "$ROOT48/sandbox-common.sh"
for n in 1 2 3; do mk_launcher "$ROOT48/p$n"; done
SANDBOX_LAUNCHER_MAX=2 EXTRA_MOUNTS="$ROOT48" launch "$LAUNCHER" "$TMP/app"
[[ "$LAUNCH_RC" != 0 ]] && grep -qF 'ERROR: the writable mounts hold more than 2 launchers' "$ERR" \
  && pass "T48 launchers under a mount-root launcher, which is not overlaid, each count" \
  || fail "T48 mount-root launcher hid its nested ones from the limit (rc=$LAUNCH_RC; stderr: $(grep -E 'ERROR|NOTE' "$ERR" | tr '\n' ' '))"
rm -rf "$ROOT48"

# ── T49: names the agent chose reach your terminal without their escapes ──────
# The refusal listings used %q (T46); every other launcher message printed a
# scanned path raw, so a name with ESC ] 0 ; … BEL retitled the terminal, and
# cursor movement could rewrite the warnings around it (LNCH-3).
ESC48="$TMP/esc48"; mk_launcher "$ESC48/p"; mkdir -p "$ESC48/shared"; : > "$ESC48/shared/real.conf"
ln -s ../../shared/real.conf "$ESC48/p/.ai-containers/x"$'\e]0;pwned48\a'".conf"
# …and the C1 CSI (U+009B) and a right-to-left override (U+202E), as UTF-8 writes them.
ln -s ../../shared/real.conf "$ESC48/p/.ai-containers/c1"$'\xc2\x9b'"pwned48c1.conf"
ln -s ../../shared/real.conf "$ESC48/p/.ai-containers/bidi"$'\xe2\x80\xae'"pwned48bd.conf"
EXTRA_MOUNTS="$ESC48" launch "$LAUNCHER" "$TMP/app"
grep -q 'pwned48c1' "$ERR" && grep -q 'pwned48bd' "$ERR" \
  && ! grep -q $'\xc2\x9b' "$ERR" && ! grep -q $'\xe2\x80\xae' "$ERR" \
  && pass "T49 … nor a C1 control or a bidi override" \
  || fail "T49 a C1 control or bidi override reached the terminal: $(grep -a pwned48 "$ERR" | od -c | head -3 | tr '\n' ' ')"
grep -q 'pwned48' "$ERR" && ! grep -q $'\e' "$ERR" && ! grep -q $'\a' "$ERR" \
  && pass "T49 a planted link name in a launcher WARNING carries no raw control characters" \
  || fail "T49 raw control characters reached the terminal: $(grep -a pwned48 "$ERR" | cat -v | head -2 | tr '\n' ' ')"
rm -rf "$ESC48"

# ── T50: the FIFO check does not search what stays writable inside an overlay:
# nothing on the host reads the agent's output directories, and a FIFO or a
# mode-000 directory there refused every later launch (review of c687370). One
# elsewhere in the overlay is still refused, naming the directory it could not
# search.
mkdir -p "$LAUNCHER/.agent-blocked"; mkfifo "$LAUNCHER/.agent-blocked/f50"; mkdir -p "$LAUNCHER/.agent-blocked/d50"; chmod 000 "$LAUNCHER/.agent-blocked/d50"
launch "$LAUNCHER" "$PROJ"
[[ "$LAUNCH_RC" == 0 ]] && pass "T50 a FIFO or a 000 directory in .agent-blocked does not refuse the launch" \
  || fail "T50 .agent-blocked contents refused the launch (rc=$LAUNCH_RC; $(grep -F ERROR "$ERR" | head -1))"
chmod 755 "$LAUNCHER/.agent-blocked/d50"; rm -rf "$LAUNCHER/.agent-blocked/f50" "$LAUNCHER/.agent-blocked/d50"
if [[ "$(id -u)" != 0 ]]; then
  mkdir -p "$LAUNCHER/tools.d/d50"; chmod 000 "$LAUNCHER/tools.d/d50"
  launch "$LAUNCHER" "$PROJ"
  [[ "$LAUNCH_RC" != 0 ]] && grep -qF "$LAUNCHER/tools.d/d50" "$ERR" \
    && pass "T50 a directory the FIFO check cannot search is named in the refusal" \
    || fail "T50 unsearchable directory in an overlay (rc=$LAUNCH_RC; $(grep -F ERROR "$ERR" | head -1))"
  chmod 755 "$LAUNCHER/tools.d/d50"; rm -rf "$LAUNCHER/tools.d/d50"
fi

# ── T51: a stale TMPDIR (LNCH-14). The FIFO search needs a temporary file only
# when something is bound read-only; a launch that binds nothing read-only must
# not be stopped by it, and one that does is refused naming the TMPDIR.
TMPDIR="$TMP/no-such-tmp51" launch "$LAUNCHER" "$TMP/app"
[[ "$LAUNCH_RC" == 0 ]] && pass "T51 a stale TMPDIR does not refuse a launch that binds nothing read-only" \
  || fail "T51 a stale TMPDIR refused a launch with nothing to search (rc=$LAUNCH_RC; $(grep -F ERROR "$ERR" | head -1))"
TMPDIR="$TMP/no-such-tmp51" launch "$LAUNCHER" "$PROJ"
[[ "$LAUNCH_RC" != 0 ]] && grep -qF "in $TMP/no-such-tmp51 (TMPDIR)" "$ERR" \
  && pass "T51 a stale TMPDIR refuses a launch with read-only binds, naming the TMPDIR" \
  || fail "T51 the refusal does not name the TMPDIR (rc=$LAUNCH_RC; $(grep -F ERROR "$ERR" | head -1))"
# The index read needs a temporary directory too: it says so once per launch,
# naming the TMPDIR, rather than once per index (LNCH-15). Two repositories
# with an index each, so "once" is tested.
for r in r51a r51b; do
  mkdir -p "$TMP/g51/$r" && git -C "$TMP/g51/$r" init -q && : > "$TMP/g51/$r/f" && git -C "$TMP/g51/$r" add f
done
TMPDIR="$TMP/no-such-tmp51" EXTRA_MOUNTS="$TMP/g51" launch "$LAUNCHER" "$TMP/app"
[[ "$(grep -cF "cannot make a temporary directory in $TMP/no-such-tmp51 (TMPDIR)" "$ERR")" == 1 ]] \
  && pass "T51 the index read names the TMPDIR it could not use, once" \
  || fail "T51 the index read's TMPDIR warning (count: $(grep -cF 'cannot make a temporary directory' "$ERR"))"
# …and each index it could not read is named as unread, its submodules not
# followed: the read fails, it does not pass for an empty index (GAP-2's
# whole-file run, batch 2, item 2).
grep -qF "cannot read the index of $TMP/g51/r51a/.git;" "$ERR" && grep -qF "cannot read the index of $TMP/g51/r51b/.git;" "$ERR" \
  && pass "T79 with no temporary directory, each index is named as not read" \
  || fail "T79 an index read with no temporary directory passed for read ($(grep -F 'cannot read the index' "$ERR" | head -2 | tr '\n' ' '))"
rm -rf "$TMP/g51"

# ── T52: %q prints a bidi override raw, so every scanned name goes through _q ─
# glibc counts U+202A-U+202E and U+2066-U+2069 printable, and %q passed them to
# the terminal, reordering the name a refusal or a hint points at (LNCH-8).
B52="$TMP/bidi52"; for n in 1 2 3; do mk_launcher "$B52/p$n"$'\xe2\x80\xae'"x"; done
SANDBOX_LAUNCHER_MAX=1 EXTRA_MOUNTS="$B52" launch "$LAUNCHER" "$TMP/app"
rc52=$LAUNCH_RC; raw52=0; grep -q $'\xe2\x80\xae' "$ERR" && raw52=1
rm -rf "$B52"; mk_launcher "$B52/q"; mkdir -p "$B52/q/.ai-containers/d"$'\xe2\x81\xa6'"z"; mkfifo "$B52/q/.ai-containers/d"$'\xe2\x81\xa6'"z/f"
EXTRA_MOUNTS="$B52" launch "$LAUNCHER" "$TMP/app"
grep -q $'\xe2\x81\xa6' "$ERR" && raw52=$((raw52 + 2))
# …and the rm hint stays exact when pasted: `$'…'` with the bytes escaped, never
# a `?` in their place, which an unquoted paste reads as a glob (automated
# security review of f999f25).
[[ "$rc52" != 0 && "$LAUNCH_RC" != 0 && "$raw52" == 0 ]] && grep -qF 'Remove it on the host (rm ' "$ERR" \
  && { grep -qF '\342\201\246' "$ERR" || grep -qF '\xe2\x81\xa6' "$ERR"; } \
  && ! grep -qF 'd?z' <<<"$(grep -F 'Remove it on the host (rm ' "$ERR")" \
  && pass "T52 a bidi override in a refusal listing or an rm hint does not reach the terminal" \
  || fail "T52 bidi reached the terminal (listing rc=$rc52, rm rc=$LAUNCH_RC, raw=$raw52; $(grep -aF 'rm ' "$ERR" | head -1))"
rm -rf "$B52"

# ── T100: the folder for temporary files, whole, to write to ──────────────────
# What the launcher keeps there for a while is used on the host again, so an agent that can
# change it has a say there. A folder in it is nobody's but its own, and :ro changes nothing.
mkdir -p "$TMP/t100/tmp/inner" "$TMP/t100/beside"; ln -s "$TMP/t100/tmp" "$TMP/t100-link"; t100="$(cd -P "$TMP/t100" && pwd -P)"
for how in "the folder itself:$TMP/t100/tmp" "one that holds it:$TMP/t100" "a link to it:$TMP/t100-link"; do
  TMPDIR="$TMP/t100/tmp" EXTRA_MOUNTS="${how#*:}" launch "$LAUNCHER" "$TMP/app"
  [[ "$LAUNCH_RC" != 0 && ! -s "$CAPTURE" ]] && grep -qF "holds $t100/tmp, the folder for temporary files" "$ERR" && grep -qF ":ro" "$ERR" \
    && pass "T100 TMPDIR in EXTRA_MOUNTS, to write to, refuses the launch: ${how%%:*}" \
    || fail "T100 TMPDIR in EXTRA_MOUNTS, to write to: ${how%%:*} (rc=$LAUNCH_RC; $(grep -F ERROR "$ERR" | head -2))"
done
TMPDIR="$TMP/t100/tmp" launch "$LAUNCHER" "$TMP/t100/tmp"
[[ "$LAUNCH_RC" != 0 && ! -s "$CAPTURE" ]] && grep -qF "as the working directory, and it" "$ERR" && ! grep -qF ":ro" "$ERR" \
  && pass "T100 as the working directory too" || fail "T100 as the working directory too (rc=$LAUNCH_RC; $(grep -F ERROR "$ERR" | head -2))"
for how in "a folder in it:$TMP/t100/tmp/inner" "one beside it:$TMP/t100/beside" "the folder itself, read-only:$TMP/t100/tmp:ro"; do
  TMPDIR="$TMP/t100/tmp" EXTRA_MOUNTS="${how#*:}" launch "$LAUNCHER" "$TMP/app"
  [[ "$LAUNCH_RC" == 0 ]] && pass "T100 not refused: ${how%%:*}" || fail "T100 refused: ${how%%:*} (rc=$LAUNCH_RC; $(grep -F ERROR "$ERR" | head -2))"
done
# Another program, or a launch from another shell, can go without TMPDIR. A Mac's has a folder of its own then.
# That other folder lies outside /tmp, where this test's own mostly is: else /tmp holds it, and it is
# what the launch names, with the check for /tmp itself or without.
if [[ "$(uname -s)" == Linux ]]; then
  t100_out="$(mktemp -d /var/tmp/t100.XXXXXX 2>/dev/null)" || t100_out=""
  if [[ -z "$t100_out" || "$(cd -P "$t100_out" && pwd -P)/" == "$(cd -P /tmp && pwd -P)"/* ]]; then
    printf 'SKIP: T100 /tmp with another TMPDIR — /var/tmp cannot be written to, or leads into /tmp\n'
  else
    TMPDIR="$t100_out" EXTRA_MOUNTS=/tmp launch "$LAUNCHER" "$TMP/app"
    [[ "$LAUNCH_RC" != 0 && ! -s "$CAPTURE" ]] && grep -qF "holds $(cd -P /tmp && pwd -P), the folder for temporary files" "$ERR" \
      && pass "T100 /tmp is refused also where TMPDIR names another folder" || fail "T100 /tmp with another TMPDIR (rc=$LAUNCH_RC; $(grep -F ERROR "$ERR" | head -2))"
  fi
  [[ -z "$t100_out" ]] || rm -rf "$t100_out"; t100_out=""
fi
rm "$TMP/t100-link"

# ── T53: a stale TMPDIR stops only a launch that needs a temporary file ──────
# The FIFO search's file was made on every launch, and the error did not say
# which directory it could not write (LNCH-14).
TMPDIR=/nonexistent53 launch "$LAUNCHER" "$TMP/app"; rc53a=$LAUNCH_RC
TMPDIR=/nonexistent53 launch "$LAUNCHER" "$PROJ"
[[ "$rc53a" == 0 && "$LAUNCH_RC" != 0 ]] && grep -qF '/nonexistent53' "$ERR" && grep -qF 'TMPDIR' "$ERR" \
  && pass "T53 a bad TMPDIR stops only a launch with something to search, and is named" \
  || fail "T53 bad TMPDIR (nothing to search rc=$rc53a; to search rc=$LAUNCH_RC: $(grep -F ERROR "$ERR" | head -1))"

# ── T55: what the agent leaves in its output directories cannot block a launch
# .agent-blocked is a writable mount root of its own, so a 0100 or 0311
# directory the agent made there was refused as an unlistable candidate on
# every later launch; the host reads that directory only as data (LNCH-9).
if [[ "$(id -u)" != 0 ]]; then
  mkdir -p "$LAUNCHER/.agent-blocked/d55" "$LAUNCHER/.agent-blocked/e55"; chmod 0100 "$LAUNCHER/.agent-blocked/d55"; chmod 0311 "$LAUNCHER/.agent-blocked/e55"
  launch "$LAUNCHER" "$TMP/app"; rc55a=$LAUNCH_RC
  chmod 0755 "$LAUNCHER/.agent-blocked/d55" "$LAUNCHER/.agent-blocked/e55"; rm -rf "$LAUNCHER/.agent-blocked/d55" "$LAUNCHER/.agent-blocked/e55"
  # …and launched from the project root, where the output directories are the
  # project's own and the project mount reaches them too (review of the batch 10
  # branch).
  mkdir -p "$PROJ/.agent-blocked/e55"; chmod 0311 "$PROJ/.agent-blocked/e55"; : > "$CAPTURE"
  ( cd "$PROJ" && bash ./.ai-containers/sandbox.sh restricted "$PROJ" ) >/dev/null 2>"$ERR" </dev/null; LAUNCH_RC=$?
  chmod 0755 "$PROJ/.agent-blocked/e55"; rm -rf "$PROJ/.agent-blocked" "$PROJ/.agent-discovery"
  [[ "$rc55a" == 0 && "$LAUNCH_RC" == 0 ]] && pass "T55 an unlistable directory the agent left in .agent-blocked does not refuse the launch, whichever mount reaches it" \
    || fail "T55 .agent-blocked blocked the launch (own mount rc=$rc55a; project root rc=$LAUNCH_RC; $(grep -F ERROR "$ERR" | head -1))"
fi

# ── T56, T57: the FIFO search is bounded, and runs again just before docker ──
# It walked every file of every read-only source with no bound, the agent
# deciding how many (LNCH-10); and a FIFO a concurrent container made after it,
# before docker ran, went unseen (LNCH-11). A stand-in find answers for the FIFO
# search only (the one with -quit) and passes everything else through.
FS="$TMP/fshim"; mkdir -p "$FS"; REALFIND="$(command -v find)"
printf '#!/bin/bash\ncase " $* " in *" -quit "*) printf "%%s\\n" "$*" >> %q; [[ "${FIND_SHIM:-}" == slow ]] && exit 124;; esac\nexec %q "$@"\n' \
  "$TMP/fshim.log" "$REALFIND" > "$FS/find"; chmod +x "$FS/find"
: > "$TMP/fshim.log"; FIND_SHIM=slow PATH="$FS:$PATH" launch "$LAUNCHER" "$PROJ"
[[ "$LAUNCH_RC" != 0 ]] && grep -qF "could not be searched for FIFOs within" "$ERR" && grep -qF "$LAUNCHER" "$ERR" \
  && pass "T56 a FIFO search that runs out of time refuses the launch, naming the directory" \
  || fail "T56 unbounded FIFO search (rc=$LAUNCH_RC; $(grep -F ERROR "$ERR" | head -1))"
: > "$TMP/fshim.log"; PATH="$FS:$PATH" launch "$LAUNCHER" "$PROJ"
n57="$(grep -cF -- "$LAUNCHER " "$TMP/fshim.log")"
[[ "$LAUNCH_RC" == 0 && "$n57" -ge 2 ]] \
  && pass "T57 the FIFO search runs again just before docker ($n57 searches of the launcher)" \
  || fail "T57 FIFO re-search (rc=$LAUNCH_RC; $n57 searches of the launcher)"
rm -rf "$FS" "$TMP/fshim.log"

# ── T58: a FIFO inside .git/objects is searched for too ──────────────────────
# git reads objects/info/alternates, and the packs, so skipping .git/objects let
# the agent feed the host's git which object stores it uses (automated security
# review of f1817ce).
mk_launcher "$TMP/obj58/p"; git init -q "$TMP/obj58/p/.ai-containers" 2>/dev/null \
  && mkfifo "$TMP/obj58/p/.ai-containers/.git/objects/info/alternates"
EXTRA_MOUNTS="$TMP/obj58" launch "$LAUNCHER" "$TMP/app"
[[ "$LAUNCH_RC" != 0 ]] && grep -qF 'objects/info/alternates is a FIFO' "$ERR" \
  && pass "T58 a FIFO at .git/objects/info/alternates refuses the launch" \
  || fail "T58 FIFO in .git/objects (rc=$LAUNCH_RC; $(grep -F ERROR "$ERR" | head -1))"
( exec 3<>"$TMP/obj58/p/.ai-containers/.git/objects/info/alternates" ) 2>/dev/null; rm -rf "$TMP/obj58"

# ── T59: the FIFO search has one budget per launch ──────────────────────────
# 30 s per source, with the agent deciding how many sources there are, and a
# second run before docker, let planted launchers each kept just under 30 s make
# a launch take hours (review of the batch 10 branch). One budget covers both
# runs; spent, the launch is refused. Started here with it already spent.
fns59="$TMP/fns59.sh"
for f59 in _term _q _timeout_prefix _ro_fifo_search; do
  awk -v f="$f59() {" 'index($0, f) == 1 {p = 1} p {print} p && /^}/ {exit}' "$ENGINE/sandbox.sh"
done > "$fns59"
mkdir -p "$TMP/src59"
bash -c 'source "$1"; srcs=("$2"); rw=(); _fs_deadline=$((SECONDS - 1)); _ro_fifo_search srcs rw; echo continued' _ "$fns59" "$TMP/src59" >"$TMP/o59" 2>"$TMP/e59"; rc59=$?
[[ "$rc59" != 0 && ! -s "$TMP/o59" ]] && grep -qF 'budget' "$TMP/e59" \
  && pass "T59 a FIFO search past the launch's budget refuses the launch" \
  || fail "T59 FIFO search budget (rc=$rc59; $(cat "$TMP/o59" "$TMP/e59" | tr '\n' ' '))"
rm -rf "$fns59" "$TMP/src59" "$TMP/o59" "$TMP/e59"

# ── T60: an output directory that is a link refuses the launch ──────────────
# The launch dir's .agent-blocked is mounted writable at /workspace/.agent-
# blocked, and docker follows a link there: launched from the project root, a
# link the agent left in an earlier session mounted wherever it pointed — a
# launcher, ~/.ssh — writable for the agent (automated security review of
# 8da6755). A link, or anything but a directory, is refused, before docker.
mkdir -p "$TMP/target60"; rm -rf "$PROJ/.agent-blocked"; ln -s "$TMP/target60" "$PROJ/.agent-blocked"; : > "$CAPTURE"
( cd "$PROJ" && bash ./.ai-containers/sandbox.sh restricted "$PROJ" ) >/dev/null 2>"$ERR" </dev/null; LAUNCH_RC=$?
[[ "$LAUNCH_RC" != 0 && ! -s "$CAPTURE" ]] && grep -qF '.agent-blocked' "$ERR" && ! grep -qF "$TMP/target60" "$CAPTURE" \
  && pass "T60 an output directory that is a link refuses the launch, before docker" \
  || fail "T60 a linked output directory (rc=$LAUNCH_RC; $(grep -F ERROR "$ERR" | head -1); mounted: $(grep -c target60 "$CAPTURE"))"
rm -f "$PROJ/.agent-blocked"; rm -rf "$TMP/target60"

# ── T61: the output directories join the verify manifest ────────────────────
# T60 checks them before docker, but a concurrent container of the same project
# could swap .agent-blocked for a link in between; recorded by device:inode, a
# swap is refused by the entrypoint like any overlay's (automated security
# review of 1665dce; review of the batch 10 branch, reproduced). Restricted
# mode's .agent-blocked and discovery mode's .agent-discovery alike.
ok61=""
for m61 in restricted discovery; do
  : > "$CAPTURE"; rm -f "$CAPTURE.manifest"
  ( cd "$PROJ" && bash ./.ai-containers/sandbox.sh "$m61" "$PROJ" ) >/dev/null 2>"$ERR" </dev/null
  d61=/workspace/.agent-blocked; [[ "$m61" == discovery ]] && d61=/workspace/.agent-discovery
  # …with the directory's own device:inode, which is what the entrypoint compares
  # (a 0 0 passed the name-only check; review of the batch 10 branch).
  want61="$(p_dev_ino "$PROJ/${d61#/workspace/}")"; got61=""
  mapfile -d '' -t man61 < "$CAPTURE.manifest" 2>/dev/null || man61=()
  for (( i61 = 0; i61 + 2 < ${#man61[@]}; i61 += 3 )); do
    [[ "${man61[i61+2]}" == "$d61" ]] && got61="${man61[i61]} ${man61[i61+1]}"
  done
  [[ -n "$got61" && "$got61" == "$want61" ]] && ok61+=" $m61"
done
rm -rf "$PROJ/.agent-blocked" "$PROJ/.agent-discovery"
[[ "$ok61" == " restricted discovery" ]] && pass "T61 each output directory is recorded in the verify manifest, in both modes" \
  || fail "T61 output directories in the manifest (recorded for:$ok61)"

# ── T64: a launcher left writable stays home ────────────────────────────────
# A launcher whose name docker cannot carry gets no overlay (T24), so the agent
# can change all of it and was told so once, by name. A link inside it that
# stays inside it is not warned about again, once per link: the step is in no
# writable bind of the launcher's own (sandbox.sh: `_walk_exposed()`, its
# <home>). One that leads out of it into a writable mount still is, which shows
# its links were walked at all (GAP-2 slice 3: every damage to the <home> test
# survived, because a launcher with an overlay is read-only either way).
UR64="$TMP/ur64"; mk_launcher "$UR64/c:o "; L64="$UR64/c:o /.ai-containers"
: > "$TMP/app/x64"
ln -s sandbox.sh "$L64/home64.sh"; ln -s "$TMP/app/x64" "$L64/out64.sh"
EXTRA_MOUNTS="$UR64" launch "$LAUNCHER" "$TMP/app"
rm -f "$TMP/app/x64"; rm -rf "$UR64"
if grep -aqF "WARNING: cannot protect $L64" "$ERR" \
   && grep -aqF "launcher link $L64/out64.sh leads somewhere the agent can change" "$ERR" \
   && ! grep -aqF "launcher link $L64/home64.sh" "$ERR"; then
  pass "T64 in a launcher that could not be overlaid, a link that stays inside it is not warned about again"
else
  fail "T64 a writable launcher's own links (rc=$LAUNCH_RC; stderr: $(grep -aF 'ur64' "$ERR" | tr '\n' ' '))"
fi
# One with a writable bind of its own inside it (here the primary, a directory
# there, which gets a NOTE): a step inside the launcher is judged only where it
# lies in that bind. The launcher's name, a ':' and a trailing space, is one
# docker cannot carry; the bind's, which holds the ':' but does not end in the
# space, goes through --mount (LNCH-22). Skipped where the filesystem refuses
# the name, as T24's are.
B64="$TMP/b64"; L64b="$B64/c:o /.ai-containers"
if mk_launcher "$B64/c:o " 2>/dev/null; then
  mkdir -p "$L64b/inner64"; : > "$L64b/inner64/x64"
  ln -s sandbox.sh "$L64b/home64.sh"; ln -s inner64/x64 "$L64b/in64.sh"
  EXTRA_MOUNTS="$B64" launch "$LAUNCHER" "$L64b/inner64"
  if [[ "$LAUNCH_RC" == 0 ]] && grep -aqF "WARNING: cannot protect $B64/c:o " "$ERR" \
     && grep -aqF "/in64.sh leads somewhere the agent can change" "$ERR" \
     && ! grep -aqF "home64.sh" "$ERR"; then
    pass "T64 in a launcher that could not be overlaid, with a writable bind inside it, a link that stays out of that bind is not warned about"
  else
    fail "T64 a writable launcher with a bind inside it (rc=$LAUNCH_RC; stderr: $(grep -aF 'b64' "$ERR" | tr '\n' ' '))"
  fi
else
  printf 'SKIP: T64 a launcher whose name holds a colon — this filesystem refuses it\n'
fi
rm -rf "$B64"

# ── T65: a link to a writable mount's root ──────────────────────────────────
# A mount point cannot be swapped for a link, so a way that steps OUT of one
# (`..`) is safe there; what lies in it can still be changed. A launcher link to
# the root of the working dir is warned about (GAP-2 slice 3: taking every step
# at a mount root as safe survived).
ln -s "$TMP/app" "$LAUNCHER/approot65"
launch "$LAUNCHER" "$TMP/app"
rm -f "$LAUNCHER/approot65"
grep -qF "it can change $TMP/app (at /workspace/app)" \
     <<<"$(grep -A1 -F "launcher link $LAUNCHER/approot65 leads" "$ERR")" \
  && pass "T65 a launcher link to a writable mount's root is warned about" \
  || fail "T65 link to a mount root (rc=$LAUNCH_RC; stderr: $(grep -A1 -F 'approot65' "$ERR" | tr '\n' ' '))"

# ── T66: on Colima the manifest holds the VM's device:inode ──────────────────
# Colima's file sharing does not keep device:inode across a bind, so the host's
# stat let the entrypoint skip the check on every launch (PLAT-3, GAP-11). Its VM
# reports what the containers see; every recorded source and the anchor come from
# there, through one `colima ssh` whose argv holds no path (the agent names the
# directories). A fake `colima` stands in for the VM: it runs the command it is
# given here, the program that holds each path's directory (PLAT-11), with a
# `stat` that prints GNU's form, device 77 and the inode a checksum of the path
# it is asked about as the directory it is in spells it, so a record mapped to the
# wrong path, or read through a link, shows.
T66="$TMP/t66"; odd66=$'a:b\nc'
mkdir -p "$T66/$odd66" "$TMP/bin66" && cp -R "$LAUNCHER" "$T66/$odd66/"
cat > "$TMP/bin66/stat" <<'STAT66'
#!/usr/bin/env bash
[[ "$1 $2 $3" == "-c %d %i --" ]] || exit 2
n="${4#./}"; if [[ "$n" == . ]]; then f="$(pwd -P)"; else f="$(pwd -P)/$n"; fi
[[ -n "${FAKE_COLIMA_MISS:-}" && "$f" == "$FAKE_COLIMA_MISS" ]] && exit 1
printf '77 %s\n' "$(printf '%s' "$f" | cksum | cut -d' ' -f1)"
STAT66
chmod +x "$TMP/bin66/stat"
# The VM's mount table: its file shares, $TMP's directory among them unless a
# check says otherwise (FAKE_COLIMA_SHARES).
cat > "$TMP/bin66/cat" <<'CAT66'
#!/usr/bin/env bash
if [[ "$1" == /proc/self/mounts ]]; then
  printf 'proc /proc proc rw 0 0\nmount0 %s virtiofs rw 0 0\n' ${FAKE_COLIMA_SHARES-"${TMP66%/*}"}; exit 0
fi
exec /bin/cat "$@"
CAT66
chmod +x "$TMP/bin66/cat"
cat > "$TMP/bin/colima" <<COLIMA
#!/usr/bin/env bash
printf '%s\n' "\$@" > "$CAPTURE.colima"
[[ -z "\${FAKE_COLIMA_FAIL:-}" ]] || exit 1
# A directory swapped for a link to its copy just before the VM is asked, as a
# concurrent container can swap one; put back after.
if [[ -n "\${FAKE_COLIMA_SWAP:-}" ]]; then mv "\$FAKE_COLIMA_SWAP" "\$FAKE_COLIMA_SWAP.real" && ln -s "\${FAKE_COLIMA_SWAP##*/}.real" "\$FAKE_COLIMA_SWAP"; fi
while [[ \$# -gt 0 && "\$1" != -- ]]; do shift; done; shift
TMP66="$TMP" PATH="$TMP/bin66:\$PATH" "\$@"; rc=\$?
if [[ -n "\${FAKE_COLIMA_SWAP:-}" ]]; then rm -f "\$FAKE_COLIMA_SWAP" && mv "\$FAKE_COLIMA_SWAP.real" "\$FAKE_COLIMA_SWAP"; fi
exit \$rc
COLIMA
chmod +x "$TMP/bin/colima"
vm66() { printf '77 %s' "$(printf '%s' "$1" | cksum | cut -d' ' -f1)"; }
# man66 <dst>: what the manifest records for that destination.
man66() {
  local -a m; local i
  mapfile -d '' -t m < "$CAPTURE.manifest" 2>/dev/null || m=()
  for (( i = 0; i + 2 < ${#m[@]}; i += 3 )); do [[ "${m[i+2]}" == "$1" ]] && printf '%s %s' "${m[i]}" "${m[i+1]}"; done
}
src66="$T66/$odd66/.ai-containers"; dst66="/workspace/t66/$odd66/.ai-containers"
colima66="unix://$HOME/.colima/default/docker.sock"
rm -f "$CAPTURE.colima" "$CAPTURE.manifest"
FAKE_DOCKER_ENDPOINT="$colima66" EXTRA_MOUNTS="$T66" launch "$LAUNCHER" "$TMP/app"
aenv66="$(awk 'prev=="-e"{print} {prev=$0}' "$CAPTURE" | sed -n 's/^AI_LAUNCHER_ANCHOR=//p')"
vdir66="$(cat "$CAPTURE.vdir" 2>/dev/null)"
[[ ! -e "$CAPTURE.times" ]] && pass "T66 on Colima, where the VM says the numbers, there is no list of times" || fail "T66 a list of times beside the VM's numbers"
if [[ "$(man66 "$dst66")" == "$(vm66 "$src66")" && "$(man66 "/workspace/t66/$odd66")" == "$(vm66 "$T66/$odd66")" \
      && "$(man66 /workspace/.agent-blocked)" == "$(vm66 "$LAUNCHER/.agent-blocked")" \
      && "$(man66 /workspace/t66)" == "$(vm66 "$T66")" \
      && -n "$vdir66" && "$aenv66" == "$(vm66 "$vdir66" | tr ' ' ':')" ]]; then
  pass "T66 on Colima the manifest and the anchor hold the VM's device:inode, each for its own path"
else
  fail "T66 VM ids (rc=$LAUNCH_RC; $dst66 -> '$(man66 "$dst66")' want '$(vm66 "$src66")'; anchor '$aenv66'; stderr: $(tail -3 "$ERR" | tr '\n' ' '))"
fi
# Only fixed arguments reach the VM: the paths go on stdin.
# The shares are listed once, by _vm_hold_main, which then has xargs run the
# per-path program, _vm_hold_prog, its argument (LNCH-32).
eval "$(awk '/^_vm_hold_[a-z]*=/ {p = 1} p {print} p && /'\''$/ {p = 0}' "$ENGINE/sandbox.sh")"
[[ "$(head -n 7 "$CAPTURE.colima" 2>/dev/null)" == "$(printf '%s\n' ssh -p default -- sh -c 'cat /proc/self/mounts 2>/dev/null | while read -r _ m t _; do')" \
   && "$(cat "$CAPTURE.colima" 2>/dev/null)" == "$(printf '%s\n' ssh -p default -- sh -c "${_vm_hold_main:-}" sh "${_vm_hold_prog:-}")" \
   && "${_vm_hold_main:-}" == *$'\nexec xargs -0 sh -c "$1" sh' ]] && ! grep -qF "$TMP" "$CAPTURE.colima" \
  && pass "T66 colima ssh gets the profile and a fixed command, no path" \
  || fail "T66 colima argv: $(tr '\n' ' ' < "$CAPTURE.colima" 2>/dev/null)"
# The VM reads each id from the directory that holds the path, while it holds
# it: a directory swapped for a link just before gives no id for what lies in it,
# nor for itself, and is recorded 0:0, which the entrypoint refuses. Read by
# path, the ids of the link's target were recorded (PLAT-11).
FAKE_COLIMA_SWAP="$T66/$odd66" FAKE_DOCKER_ENDPOINT="$colima66" EXTRA_MOUNTS="$T66" launch "$LAUNCHER" "$TMP/app"
[[ "$(man66 "$dst66")" == "0 0" && "$(man66 "/workspace/t66/$odd66")" == "0 0" \
   && "$(man66 /workspace/.agent-blocked)" == "$(vm66 "$LAUNCHER/.agent-blocked")" ]] \
  && pass "T66 a directory swapped for a link before the VM reads it is recorded as 0:0 (PLAT-11)" \
  || fail "T66 VM swap: $dst66 -> '$(man66 "$dst66")', /workspace/t66/$odd66 -> '$(man66 "/workspace/t66/$odd66")'"
# A mounted host path whose directory the VM cannot enter, under none of its
# shares, lies outside them, where docker cannot mount it: the launch is refused,
# and says why, where -v had an empty folder made there. Under a share, the agent could have made that directory
# unsearchable for the moment it is read: recorded 0:0, which refuses (security
# review of PLAT-11's fix). With no share listed at all, so too.
cat > "$TMP/bin66/sh" <<'SH66'
#!/usr/bin/env bash
# The VM without the share that holds $T66's parent: its directory cannot be
# entered. Moved aside, not chmod 000, which root (the floor run) enters anyway.
if [[ -n "${FAKE_COLIMA_OUT:-}" ]]; then mv "$FAKE_COLIMA_OUT" "$FAKE_COLIMA_OUT.away"; trap 'mv "$FAKE_COLIMA_OUT.away" "$FAKE_COLIMA_OUT"' EXIT; fi
/bin/sh "$@"
SH66
chmod +x "$TMP/bin66/sh"
mkdir -p "$TMP/out66/m" "$TMP/app"
FAKE_COLIMA_SHARES="/nowhere66 $HOME" FAKE_COLIMA_OUT="$TMP/out66" FAKE_DOCKER_ENDPOINT="$colima66" EXTRA_MOUNTS="$TMP/out66/m" launch "$LAUNCHER" "$TMP/app"
[[ "$LAUNCH_RC" == 1 && ! -s "$CAPTURE" ]] && grep -qF "ERROR: $TMP/out66/m is not shared with the machine of Colima" "$ERR" && grep -qF 'colima start --edit' "$ERR" \
  && pass "T66 a mounted path outside the VM's shares refuses the launch, and says why" \
  || fail "T66 VM outside: rc=$LAUNCH_RC, docker ran: $([[ -s "$CAPTURE" ]] && echo yes || echo no); stderr: $(grep -F ERROR "$ERR" | head -2 | tr '\n' ' ')"
for sh66 in "$TMP" ""; do
  FAKE_COLIMA_SHARES="$sh66" FAKE_COLIMA_OUT="$TMP/out66" FAKE_DOCKER_ENDPOINT="$colima66" EXTRA_MOUNTS="$TMP/out66/m" launch "$LAUNCHER" "$TMP/app"
  [[ "$(man66 /workspace/m)" == "0 0" ]] \
    && pass "T66 one in a share$([[ -n "$sh66" ]] || printf ', or with no share listed,') whose directory the VM cannot enter is recorded as 0:0" \
    || fail "T66 VM unsearchable in a share ('$sh66'): /workspace/m -> '$(man66 /workspace/m)'"
done
rm -f "$TMP/bin66/sh"; rm -rf "$TMP/out66"
# A source the VM cannot stat is recorded 0:0, which the entrypoint refuses, not
# the host's device:inode, which would pass for nothing there.
FAKE_COLIMA_MISS="$src66" FAKE_DOCKER_ENDPOINT="$colima66" EXTRA_MOUNTS="$T66" launch "$LAUNCHER" "$TMP/app"
[[ "$(man66 "$dst66")" == "0 0" && "$(man66 /workspace/.agent-blocked)" == "$(vm66 "$LAUNCHER/.agent-blocked")" ]] \
  && pass "T66 a source the VM cannot stat is recorded as 0:0" \
  || fail "T66 VM miss: $dst66 -> '$(man66 "$dst66")'"
# No answer from the VM, or a socket that is not Colima's: the host's, as before
# (the entrypoint then skips with its NOTE: where they do not survive the bind).
FAKE_COLIMA_FAIL=1 FAKE_DOCKER_ENDPOINT="$colima66" EXTRA_MOUNTS="$T66" launch "$LAUNCHER" "$TMP/app"
[[ "$(man66 "$dst66")" == "$(p_dev_ino "$src66")" ]] \
  && pass "T66 when the VM does not answer, the host's device:inode is recorded" \
  || fail "T66 VM failure: $dst66 -> '$(man66 "$dst66")' want '$(p_dev_ino "$src66")'"
for ep66 in unix:///var/run/docker.sock "unix://$HOME/.colima/../x/docker.sock"; do
  rm -f "$CAPTURE.colima"
  FAKE_DOCKER_ENDPOINT="$ep66" EXTRA_MOUNTS="$T66" launch "$LAUNCHER" "$TMP/app"
  [[ ! -e "$CAPTURE.colima" && "$(man66 "$dst66")" == "$(p_dev_ino "$src66")" ]] \
    && pass "T66 docker at $ep66 is not Colima's: colima is not asked" \
    || fail "T66 $ep66: colima asked ($(tr '\n' ' ' < "$CAPTURE.colima" 2>/dev/null)), $dst66 -> '$(man66 "$dst66")'"
done
# Paths past the VM's xargs limit: xargs runs the program again for the rest,
# and every path is still recorded once, with its own id. The header (the
# shares) was printed by each run, and the reader, taking one, lost its place in
# every later batch: those paths were dropped and recorded 0:0, refusing the
# launch (bugs review LNCH-32, ~128 KiB of paths under the VM's GNU xargs). The
# fake xargs splits at 4 KiB, so a few dozen paths show it.
printf '#!/usr/bin/env bash\nexec /usr/bin/xargs -s 4096 "$@"\n' > "$TMP/bin66/xargs" && chmod +x "$TMP/bin66/xargs"
mkdir -p "$TMP/big66"; big66=()
for i66 in $(seq 40); do big66+=("$TMP/big66/$i66$(printf 'y%.0s' $(seq 200))"); mkdir -p "${big66[-1]}"; done
got66="$(
  for f66 in _colima_profile _timeout_prefix _vm_dev_ino_load; do
    eval "$(awk -v f="$f66() {" 'index($0, f) == 1 {p = 1} p {print} p && /^}/ {exit}' "$ENGINE/sandbox.sh")"
  done
  eval "$(awk '/^_vm_hold_[a-z]*=/ {p = 1} p {print} p && /'\''$/ {p = 0}' "$ENGINE/sandbox.sh")"
  declare -A m66=(); DOCKER_HOST="$colima66" _vm_dev_ino_load m66 "${big66[@]}"
  n66=0; for p66 in "${big66[@]}"; do [[ "${m66[$p66]:-}" == "$(vm66 "$p66")" ]] && n66=$((n66 + 1)); done
  printf '%s of %s' "$n66" "${#m66[@]}"
)"
if [[ "$got66" == "40 of 40" ]]; then
  pass "T66 paths past the VM's xargs limit are each recorded with their own id (LNCH-32)"
else
  fail "T66 xargs batches: $got66 recorded with their own id, of 40 (LNCH-32)"
fi
rm -rf "$TMP/big66" "$TMP/bin66/xargs"
rm -f "$TMP/bin/colima"; rm -rf "$T66" "$TMP/bin66"

# ── T67: a host path holding ':', or bytes that are not UTF-8 ──────────────
# docker splits a `-v` value at every ':', and refused the whole launch over a
# primary, an EXTRA_MOUNTS entry, a pointer or a launch directory named with
# one; the overlay scan, splitting the same way, searched a directory of
# another name in its place. Every bind now goes through _bind_mount_arg, which
# hands such a name to --mount, and the scan reads that form too (bugs review
# LNCH-22).
P67="$TMP/p:67"; mk_launcher "$P67"; mk_launcher "$TMP/f:67"; mkdir -p "$TMP/e:67" "$TMP/v:67"
EXTRA_MOUNTS="$TMP/e:67 $TMP/f:67:ro" VAULT_PATH="$TMP/v:67" launch "$LAUNCHER" "$P67"
m67="$(mounts)"
if [[ "$LAUNCH_RC" == 0 ]] \
   && grep -qxF -- "type=bind,\"source=$P67\",\"destination=/workspace/p:67\"" "$CAPTURE"; then
  pass "T67 a primary whose name holds ':' reaches docker through --mount"
else
  fail "T67 primary with ':' (rc=$LAUNCH_RC; stderr: $(grep -a 'ERROR' "$ERR" | head -2 | tr '\n' ' '); args: $(grep -F 'p:67' "$CAPTURE" | tr '\n' ' '))"
fi
grep -qxF -- "$P67/.ai-containers:/workspace/p:67/.ai-containers:ro" <<<"$m67" \
  && pass "T67 a launcher inside a mount whose name holds ':' is overlaid read-only (the scan read the --mount form)" \
  || fail "T67 launcher inside a ':' mount not overlaid (mounts: $(grep -F 'p:67' <<<"$m67" | tr '\n' ' '))"
grep -qxF -- "type=bind,\"source=$TMP/e:67\",\"destination=/workspace/e:67\"" "$CAPTURE" \
  && grep -qxF -- "type=bind,\"source=$TMP/f:67\",\"destination=/workspace/f:67\",readonly" "$CAPTURE" \
  && pass "T67 an EXTRA_MOUNTS entry holding ':' is mounted, a trailing :ro read as its mode" \
  || fail "T67 EXTRA_MOUNTS with ':' (rc=$LAUNCH_RC; stderr: $(grep -a 'ERROR' "$ERR" | head -2 | tr '\n' ' '); args: $(grep -F ':67' "$CAPTURE" | tr '\n' ' '))"
grep -qxF -- "type=bind,\"source=$TMP/v:67\",\"destination=/workspace/vault\"" "$CAPTURE" \
  && pass "T67 a VAULT_PATH holding ':' is mounted through --mount" \
  || fail "T67 VAULT_PATH with ':' (args: $(grep -F 'v:67' "$CAPTURE" | tr '\n' ' '))"
# Read-only (--mount's `readonly`) is read back as such: nothing in it is
# overlaid, as nothing in a `-v …:ro` is.
! grep -qF -- "$TMP/f:67/.ai-containers:" <<<"$m67" && grep -qxF -- "$TMP/f:67:/workspace/f:67:ro" <<<"$m67" \
  && pass "T67 a launcher inside a read-only mount whose name holds ':' gets no overlay" \
  || fail "T67 read-only ':' mount scanned as writable (mounts: $(grep -F 'f:67' <<<"$m67" | tr '\n' ' '))"
rm -rf "$P67" "$TMP/e:67" "$TMP/f:67" "$TMP/v:67"
# The --mount record is CSV: a name holding ',' and '"' (doubled) is read back
# whole, so a launcher in it is overlaid (review of the LNCH-22 fix: splitting at
# a quoted comma, or not taking "" for one quote, switched the overlay off).
Q67="$TMP/q:r,\"s67"; mk_launcher "$Q67"
launch "$LAUNCHER" "$Q67"
grep -qxF -- "$Q67/.ai-containers:/workspace/q:r,\"s67/.ai-containers:ro" <<<"$(mounts)" \
  && pass "T67 a launcher inside a mount named with ':', ',' and '\"' is overlaid read-only" \
  || fail "T67 CSV-quoted mount name (rc=$LAUNCH_RC; stderr: $(grep -a 'ERROR' "$ERR" | head -2 | tr '\n' ' '); mounts: $(mounts | grep -F 's67' | tr '\n' ' '))"
rm -rf "$Q67"
# A suffix of options `-v` takes is still the mode, passed through as before;
# a path holding ':' whose mode is more than ro or rw, which --mount as written
# cannot carry, refuses the launch rather than lose the option.
mkdir -p "$TMP/c67" "$TMP/d:67"
EXTRA_MOUNTS="$TMP/c67:ro,z" launch "$LAUNCHER" "$TMP/app"
grep -qxF -- "$TMP/c67:/workspace/c67:ro,z" "$CAPTURE" \
  && pass "T67 an EXTRA_MOUNTS entry's option list (:ro,z) still reaches -v as its mode" \
  || fail "T67 EXTRA_MOUNTS :ro,z (rc=$LAUNCH_RC; stderr: $(grep -a 'ERROR' "$ERR" | head -2 | tr '\n' ' '); args: $(grep -F 'c67' "$CAPTURE" | tr '\n' ' '))"
EXTRA_MOUNTS="$TMP/d:67:ro,z" launch "$LAUNCHER" "$TMP/app"
if [[ "$LAUNCH_RC" != 0 && ! -s "$CAPTURE" ]] && err_names "$TMP/d:67"; then
  pass "T67 a path holding ':' with an option --mount is not given refuses the launch, naming it"
else
  fail "T67 ':' with ro,z (rc=$LAUNCH_RC; docker ran: $([[ -s "$CAPTURE" ]] && echo yes || echo no); stderr: $(grep -a 'ERROR' "$ERR" | head -2 | tr '\n' ' '))"
fi
# A trailing comma is no option list: the entry is read as a path, which does
# not exist.
EXTRA_MOUNTS="$TMP/c67:ro," launch "$LAUNCHER" "$TMP/app"
[[ "$LAUNCH_RC" != 0 && ! -s "$CAPTURE" ]] && grep -aqF "EXTRA_MOUNTS path does not exist: $TMP/c67:ro," "$ERR" \
  && pass "T67 an EXTRA_MOUNTS suffix ending in a comma is not read as a mode" \
  || fail "T67 EXTRA_MOUNTS :ro, (rc=$LAUNCH_RC; stderr: $(grep -a 'ERROR' "$ERR" | head -2 | tr '\n' ' '))"
# The mode refusal names the name holding the ':': here the destination, a
# link's own name, not the directory it leads to.
ln -s "$TMP/c67" "$TMP/a:b67"
EXTRA_MOUNTS="$TMP/a:b67:ro,z" launch "$LAUNCHER" "$TMP/app"
[[ "$LAUNCH_RC" != 0 && ! -s "$CAPTURE" ]] && grep -aqF "/workspace/a:b67 holds a \":\"" "$ERR" \
  && pass "T67 the mode refusal names the destination when the ':' is there" \
  || fail "T67 mode refusal at the destination (rc=$LAUNCH_RC; stderr: $(grep -a -A1 'ERROR' "$ERR" | head -3 | tr '\n' ' '))"
rm -f "$TMP/a:b67"
rm -rf "$TMP/c67" "$TMP/d:67"
# SPECS_PATH, and DOCS_PATH and ARCHITECTURE_REPO_PATH asked for :rw: each
# reaches docker through --mount (review of the LNCH-22 fix: these call sites,
# reverted to a raw -v, survived).
mkdir -p "$TMP/s:67" "$TMP/d:67" "$TMP/a:67"
SPECS_PATH="$TMP/s:67" DOCS_PATH="$TMP/d:67:rw" ARCHITECTURE_REPO_PATH="$TMP/a:67:rw" launch "$LAUNCHER" "$TMP/app"
grep -qxF -- "type=bind,\"source=$TMP/s:67\",\"destination=/workspace/specs\"" "$CAPTURE" \
  && grep -qxF -- "type=bind,\"source=$TMP/d:67\",\"destination=/workspace/docs\"" "$CAPTURE" \
  && grep -qxF -- "type=bind,\"source=$TMP/a:67\",\"destination=/workspace/architecture\"" "$CAPTURE" \
  && pass "T67 SPECS_PATH, DOCS_PATH and ARCHITECTURE_REPO_PATH holding ':' reach docker through --mount" \
  || fail "T67 pointers with ':' (rc=$LAUNCH_RC; stderr: $(grep -a 'ERROR' "$ERR" | head -2 | tr '\n' ' '); args: $(grep -F ':67' "$CAPTURE" | tr '\n' ' '))"
rm -rf "$TMP/s:67" "$TMP/d:67" "$TMP/a:67"
# A REPOS entry this host bind-mounts (the Linux bind backend).
mkdir -p "$TMP/r:67src" "$HOME/.ai-containers"; cp -p "$HOME/.ai-containers/repos.conf" "$TMP/repos67.bak" 2>/dev/null
printf 'r67|path|%s|2026-11-08|2026-11-08|bind\n' "$TMP/r:67src" >> "$HOME/.ai-containers/repos.conf"
REPOS="r67:rw" launch "$LAUNCHER" "$TMP/app"
grep -qxF -- "type=bind,\"source=$TMP/r:67src\",\"destination=/workspace/r67\"" "$CAPTURE" \
  && pass "T67 a REPOS bind whose source holds ':' reaches docker through --mount" \
  || fail "T67 REPOS bind with ':' (rc=$LAUNCH_RC; stderr: $(grep -a 'ERROR' "$ERR" | head -2 | tr '\n' ' '); args: $(grep -F 'r67' "$CAPTURE" | tr '\n' ' '))"
if [[ -f "$TMP/repos67.bak" ]]; then mv "$TMP/repos67.bak" "$HOME/.ai-containers/repos.conf"; else rm -f "$HOME/.ai-containers/repos.conf"; fi
rm -rf "$TMP/r:67src"
# A HOME holding ':': the group's directories, its files (.gitconfig, read-only)
# and the verify directory.
H67="$TMP/h:67"; mkdir -p "$H67"; printf '[user]\n' > "$H67/.gitconfig"
HOME="$H67" launch "$LAUNCHER" "$TMP/app"
if [[ "$LAUNCH_RC" == 0 ]] \
   && grep -qxF -- "type=bind,\"source=$H67/.ai-containers/default/.ssh\",\"destination=/home/tester/.ssh\"" "$CAPTURE" \
   && grep -qxF -- "type=bind,\"source=$H67/.ai-containers/default/.gitconfig\",\"destination=/home/tester/.gitconfig\",readonly" "$CAPTURE" \
   && grep -qF -- '"destination=/run/ai-launcher",readonly' "$CAPTURE"; then
  pass "T67 under a HOME holding ':', the group's directories and files and the verify directory reach docker through --mount"
else
  fail "T67 HOME with ':' (rc=$LAUNCH_RC; stderr: $(grep -a 'ERROR' "$ERR" | head -2 | tr '\n' ' '); args: $(grep -F 'h:67' "$CAPTURE" | head -3 | tr '\n' ' '))"
fi
rm -rf "$H67"
# A HOME that is not UTF-8 whose ~/.ai-containers links to a directory that is:
# the verify directory lies under the link's target, as the group's mounts do,
# and the launch goes on (final review of the LNCH-22 fix: it was refused).
H67u="$TMP/hu67"$'\xff'; G67u="$TMP/g67u"
if mkdir "$H67u" 2>/dev/null; then
  mkdir -p "$G67u" && ln -s "$G67u" "$H67u/.ai-containers"
  HOME="$H67u" launch "$LAUNCHER" "$TMP/app"
  if [[ "$LAUNCH_RC" == 0 ]] && grep -qaF -- "$G67u/.verify-" "$CAPTURE"; then
    pass "T67 a HOME that is not UTF-8, with ~/.ai-containers linked to one that is, launches, its verify directory under the link's target"
  else
    fail "T67 non-UTF-8 HOME, linked group root (rc=$LAUNCH_RC; stderr: $(grep -a 'ERROR' "$ERR" | head -2 | tr '\n' ' '))"
  fi
  rm -rf "$H67u" "$G67u"
else
  printf 'SKIP: T67 a HOME that is not UTF-8 \xe2\x80\x94 this filesystem refuses the name\n'
fi

# Launched from a directory holding ':': the output directory and this
# launcher's own overlay.
L67="$TMP/l:67/.ai-containers"; mkdir -p "$TMP/l:67"; cp -R "$LAUNCHER" "$L67"; rm -rf "$L67/.agent-blocked"
launch "$L67" ..
if [[ "$LAUNCH_RC" == 0 ]] \
   && grep -qxF -- "type=bind,\"source=$L67/.agent-blocked\",\"destination=/workspace/.agent-blocked\"" "$CAPTURE" \
   && grep -qxF -- "$L67:/workspace/l:67/.ai-containers:ro" <<<"$(mounts)"; then
  pass "T67 launched from a directory holding ':', its output directory is mounted and the launcher overlaid"
else
  fail "T67 launch dir with ':' (rc=$LAUNCH_RC; stderr: $(grep -a 'ERROR' "$ERR" | head -2 | tr '\n' ' '); args: $(grep -F 'l:67' "$CAPTURE" | tr '\n' ' '))"
fi
rm -rf "$TMP/l:67"

# What no form carries is refused before docker runs, naming it: a name that is
# not UTF-8 (the CLI rewrites it to U+FFFD, and docker mounts, or makes, the
# directory of that name instead: unscanned), and one holding ':' that ends in
# whitespace (--mount refuses it). Skipped where the filesystem refuses a name.
U67="$TMP/u67"$'\xff'; W67="$TMP/w:67 "
if mkdir "$U67" 2>/dev/null; then
  launch "$LAUNCHER" "$U67"
  if [[ "$LAUNCH_RC" != 0 && ! -s "$CAPTURE" ]] && err_names "$U67"; then
    pass "T67 a primary whose name is not UTF-8 refuses the launch, naming it, before docker runs"
  else
    fail "T67 non-UTF-8 primary (rc=$LAUNCH_RC; docker ran: $([[ -s "$CAPTURE" ]] && echo yes || echo no); stderr: $(grep -a 'ERROR' "$ERR" | head -2 | tr '\n' ' '))"
  fi
  mkdir -p "$U67/inner"
  EXTRA_MOUNTS="$U67/inner" launch "$LAUNCHER" "$TMP/app"
  if [[ "$LAUNCH_RC" != 0 && ! -s "$CAPTURE" ]] && err_names "$U67/inner"; then
    pass "T67 an EXTRA_MOUNTS entry that is not UTF-8 refuses the launch, naming it, before docker runs"
  else
    fail "T67 non-UTF-8 EXTRA_MOUNTS (rc=$LAUNCH_RC; docker ran: $([[ -s "$CAPTURE" ]] && echo yes || echo no); stderr: $(grep -a 'ERROR' "$ERR" | head -2 | tr '\n' ' '))"
  fi
  rm -rf "$U67"
  # A link whose own name is not UTF-8: the source it leads to is fine, the
  # destination named after the link is not, and the refusal names that.
  ln -s "$TMP/app" "$TMP/ln67"$'\xff'
  EXTRA_MOUNTS="$TMP/ln67"$'\xff' launch "$LAUNCHER" "$TMP/app"
  if [[ "$LAUNCH_RC" != 0 && ! -s "$CAPTURE" ]] && err_names "at /workspace/ln67"$'\xff'; then
    pass "T67 an EXTRA_MOUNTS link whose name is not UTF-8 refuses the launch, naming the destination at fault"
  else
    fail "T67 non-UTF-8 destination (rc=$LAUNCH_RC; stderr: $(grep -a 'ERROR' "$ERR" | head -2 | tr '\n' ' '))"
  fi
  rm -f "$TMP/ln67"$'\xff'
  # Not UTF-8 in the destination, with a source that ends in a space: the
  # destination is named, as the name at fault.
  mkdir -p "$TMP/tgt67 "; ln -s "$TMP/tgt67 " "$TMP/lm67"$'\xff'
  EXTRA_MOUNTS="$TMP/lm67"$'\xff' launch "$LAUNCHER" "$TMP/app"
  if [[ "$LAUNCH_RC" != 0 && ! -s "$CAPTURE" ]] && grep -aqF "/workspace/lm67"$'\xff'" is not valid UTF-8" "$ERR"; then
    pass "T67 a destination that is not UTF-8 is named even when the source ends in a space"
  else
    fail "T67 non-UTF-8 destination, spaced source (rc=$LAUNCH_RC; stderr: $(grep -a -A1 'ERROR' "$ERR" | head -3 | tr '\n' ' '))"
  fi
  rm -f "$TMP/lm67"$'\xff'; rm -rf "$TMP/tgt67 "
  # SPECS_PATH not UTF-8: refused, as the primary is.
  mkdir "$U67"; SPECS_PATH="$U67" launch "$LAUNCHER" "$TMP/app"; rmdir "$U67"
  if [[ "$LAUNCH_RC" != 0 && ! -s "$CAPTURE" ]] && err_names "SPECS_PATH $U67"; then
    pass "T67 a SPECS_PATH that is not UTF-8 refuses the launch, naming it, before docker runs"
  else
    fail "T67 non-UTF-8 SPECS_PATH (rc=$LAUNCH_RC; docker ran: $([[ -s "$CAPTURE" ]] && echo yes || echo no); stderr: $(grep -a 'ERROR' "$ERR" | head -2 | tr '\n' ' '))"
  fi
else
  printf 'SKIP: T67 a name that is not UTF-8 — this filesystem refuses it\n'
fi
if mkdir "$W67" 2>/dev/null; then
  launch "$LAUNCHER" "$W67"
  if [[ "$LAUNCH_RC" != 0 && ! -s "$CAPTURE" ]] && err_names "$W67"; then
    pass "T67 a primary holding ':' and ending in a space refuses the launch, naming it, before docker runs"
  else
    fail "T67 ':' and trailing space (rc=$LAUNCH_RC; docker ran: $([[ -s "$CAPTURE" ]] && echo yes || echo no); stderr: $(grep -a 'ERROR' "$ERR" | head -2 | tr '\n' ' '))"
  fi
  rm -rf "$W67"
else
  printf 'SKIP: T67 a name holding a colon — this filesystem refuses it\n'
fi

# ── T68: a read-only source that is itself a FIFO or a device ───────────────
# A file the launch binds read-only (a git config, a .git file) that a
# concurrent container swaps for a FIFO between the scan and the search before
# docker (LNCH-11) is refused by name, as one inside a bound directory is; so is
# a device. Driven directly, as T59 is (GAP-2 slice 4: dropping either test
# survived).
fns68="$TMP/fns68.sh"
for f68 in _term _q _timeout_prefix _ro_fifo_search; do
  awk -v f="$f68() {" 'index($0, f) == 1 {p = 1} p {print} p && /^}/ {exit}' "$ENGINE/sandbox.sh"
done > "$fns68"
mkfifo "$TMP/fifo68"
for src68 in "$TMP/fifo68" /dev/null; do
  bash -c 'source "$1"; srcs=("$2"); rw=(); _ro_fifo_search srcs rw; echo continued' _ "$fns68" "$src68" >"$TMP/o68" 2>"$TMP/e68"; rc68=$?
  [[ "$rc68" != 0 && ! -s "$TMP/o68" ]] && grep -qF "$src68 is a FIFO or device inside what this launch binds read-only" "$TMP/e68" \
    && pass "T68 a read-only source that is itself a FIFO or device ($src68) refuses the launch" \
    || fail "T68 FIFO or device source $src68 (rc=$rc68; $(cat "$TMP/o68" "$TMP/e68" | tr '\n' ' '))"
done
rm -f "$fns68" "$TMP/fifo68" "$TMP/o68" "$TMP/e68"

# ── T69: each FIFO search gets at most 30 s, and a failed one refuses ───────
# One search may take what is left of the launch's 90 s, but never more than
# 30 s, so a planted launcher cannot hold one search for the whole budget; and a
# find that fails or runs out of time where no writable mount lies inside the
# source refuses the launch, as it does where one does (T56). Driven directly,
# as T59 is, with stand-ins for timeout and find (GAP-2 slice 4: the cap and
# the failure check, damaged, survived).
fns69="$TMP/fns69.sh"
for f69 in _term _q _timeout_prefix _ro_fifo_search; do
  awk -v f="$f69() {" 'index($0, f) == 1 {p = 1} p {print} p && /^}/ {exit}' "$ENGINE/sandbox.sh"
done > "$fns69"
sh69="$TMP/sh69"; mkdir -p "$sh69" "$TMP/src69"
# timeout -k 2 <seconds> <command…>: records the seconds, runs the command.
# Its one probe by the launcher (an argument holding byte 0xff, last;
# _timeout_prefix, GIT-66) runs and is not logged.
printf '#!/bin/bash\n[[ "${!#}" == $'"'"'\\xff'"'"' ]] || printf "%%s\\n" "$3" >> %q\nshift 3\nexec "$@"\n' "$TMP/to69.log" > "$sh69/timeout"
cp "$sh69/timeout" "$sh69/gtimeout"; chmod +x "$sh69/timeout" "$sh69/gtimeout"
for case69 in fresh:30 spent:10; do
  : > "$TMP/to69.log"
  PATH="$sh69:$PATH" bash -c 'source "$1"; srcs=("$2"); rw=()
    [[ "$3" == spent ]] && _fs_deadline=$((SECONDS + 10))
    _ro_fifo_search srcs rw' _ "$fns69" "$TMP/src69" "${case69%%:*}" >/dev/null 2>&1
  got69="$(head -1 "$TMP/to69.log")"
  [[ -n "$got69" ]] && (( got69 <= ${case69#*:} && got69 >= ${case69#*:} - 2 )) \
    && pass "T69 a FIFO search with the budget ${case69%%:*} gets ${got69} s (at most 30, at most what is left)" \
    || fail "T69 FIFO search bound, budget ${case69%%:*} (want ${case69#*:} s, got '${got69}')"
done
# find fails (exit 124: out of time) where nothing inside the source is a
# writable mount to prune.
printf '#!/bin/bash\ncase " $* " in *" -quit "*) exit 124;; esac\nexec %q "$@"\n' "$(command -v find)" > "$sh69/find"; chmod +x "$sh69/find"
PATH="$sh69:$PATH" bash -c 'source "$1"; srcs=("$2"); rw=(); _ro_fifo_search srcs rw; echo continued' _ "$fns69" "$TMP/src69" >"$TMP/o69" 2>"$TMP/e69"; rc69=$?
[[ "$rc69" != 0 && ! -s "$TMP/o69" ]] && grep -qF "could not be searched for FIFOs within" "$TMP/e69" \
  && pass "T69 a FIFO search that runs out of time, with nothing to prune, refuses the launch" \
  || fail "T69 failed search with nothing to prune (rc=$rc69; $(cat "$TMP/o69" "$TMP/e69" | tr '\n' ' '))"
rm -rf "$fns69" "$sh69" "$TMP/src69" "$TMP/to69.log" "$TMP/o69" "$TMP/e69"

# ── T70: the hard-link check of what git reads by name, driven directly ─────
# Its file list alone (no hooks/ directory to search) still refuses a config
# with a second name, and the `find` it gives searches the widest writable mount
# that holds the file (not another, shorter one beside it). Its search gets at
# most 30 s, and at least 1 once the launch's budget is spent; one that runs
# out of time, or a temporary file that cannot be made, refuses the launch
# (GAP-2 slice 4: with both lists always given, swapping them survived, and so
# did each of the others).
fns70="$TMP/fns70.sh"
for f70 in _term _q _timeout_prefix _ro_fifo_search _fs_other_names _fs_reachable; do
  awk -v f="$f70() {" 'index($0, f) == 1 {p = 1} p {print} p && /^}/ {exit}' "$ENGINE/sandbox.sh"
done > "$fns70"
M70="$TMP/m70"; mkdir -p "$M70/g" && : > "$M70/g/config" && ln "$M70/g/config" "$M70/x70"
sh70="$TMP/sh70"; mkdir -p "$sh70"
# Its one probe by the launcher (an argument holding byte 0xff, last;
# _timeout_prefix, GIT-66) runs and is not logged.
printf '#!/bin/bash\n[[ "${!#}" == $'"'"'\\xff'"'"' ]] || printf "%%s\\n" "$3" >> %q\nshift 3\nexec "$@"\n' "$TMP/to70.log" > "$sh70/timeout"
cp "$sh70/timeout" "$sh70/gtimeout"; chmod +x "$sh70/timeout" "$sh70/gtimeout"
# run70 <spent|fresh>: the check over $M70/g/config alone, $M70 writable and,
# beside it, $TMP/o6, whose name is shorter.
run70() {
  bash -c 'source "$1"; declare -A _fs_reach_cache=(); git_hook_names=(pre-commit)
    srcs=(); rw=("$2" "${2%/*}/o6"); declare -A lc=(["$3"]=file)
    [[ "$4" == spent ]] && _fs_deadline=$((SECONDS - 5))
    _ro_fifo_search srcs rw lc; echo continued' _ "$fns70" "$M70" "$M70/g/config" "$1" >"$TMP/o70" 2>"$TMP/e70"
}
for case70 in fresh:30 spent:1; do
  : > "$TMP/to70.log"; PATH="$sh70:$PATH" run70 "${case70%%:*}"; rc70=$?
  got70="$(head -1 "$TMP/to70.log")"
  if [[ "$rc70" != 0 && ! -s "$TMP/o70" ]] && grep -qF "$M70/g/config has more than one hard link" "$TMP/e70" \
     && grep -qF "find $M70 -xdev -samefile $M70/g/config" "$TMP/e70" && [[ "$got70" == "${case70#*:}" ]]; then
    pass "T70 the file list alone refuses a config with a second name; its search, budget ${case70%%:*}, gets ${got70} s"
  else
    fail "T70 hard-link check, budget ${case70%%:*} (rc=$rc70; bound '${got70}', want ${case70#*:}; $(cat "$TMP/o70" "$TMP/e70" | tr '\n' ' '))"
  fi
done
# Out of time: refused.
printf '#!/bin/bash\ncase " $* " in *" -links "*) exit 124;; esac\nexec %q "$@"\n' "$(command -v find)" > "$sh70/find"; chmod +x "$sh70/find"
PATH="$sh70:$PATH" run70 fresh; rc70=$?
[[ "$rc70" != 0 && ! -s "$TMP/o70" ]] && grep -qF "could not be checked for hard links within" "$TMP/e70" \
  && pass "T70 a hard-link search that runs out of time refuses the launch" \
  || fail "T70 hard-link search out of time (rc=$rc70; $(cat "$TMP/o70" "$TMP/e70" | tr '\n' ' '))"
rm -f "$sh70/find"
# No temporary file: refused.
TMPDIR="$TMP/none70" run70 fresh; rc70=$?
[[ "$rc70" != 0 && ! -s "$TMP/o70" ]] && grep -qF "cannot make a temporary file in" "$TMP/e70" \
  && pass "T70 a hard-link search with no temporary file refuses the launch" \
  || fail "T70 hard-link search, no temporary file (rc=$rc70; $(cat "$TMP/o70" "$TMP/e70" | tr '\n' ' '))"
# Nor with a mktemp that says nothing, and that all is well.
printf '#!/bin/sh\nexit 0\n' > "$sh70/mktemp"; chmod +x "$sh70/mktemp"
PATH="$sh70:$PATH" run70 fresh; rc70=$?
[[ "$rc70" != 0 && ! -s "$TMP/o70" ]] && grep -qF "cannot make a temporary file in" "$TMP/e70" \
  && pass "T70 a hard-link search whose mktemp says nothing refuses the launch, and says why" \
  || fail "T70 hard-link search, a mktemp that says nothing (rc=$rc70; $(cat "$TMP/o70" "$TMP/e70" | tr '\n' ' '))"
rm -rf "$fns70" "$M70" "$sh70" "$TMP/to70.log" "$TMP/o70" "$TMP/e70"

# ── T72: small launcher helpers, on their own, under the launcher's options ──
# GAP-2 slice 5: a condition or a return of each, turned, survived every test.
fns72="$TMP/fns72.sh"
{ awk -v f="resolve_path() {" 'index($0, f) == 1 {p = 1} p {print} p && /^}/ {exit}' "$ENGINE/sandbox-common.sh"
  for f72 in _term _q _repo_volume_foreign _warn_group_link_out add_file_mount_if_exists validate_sandbox_ids split_env_list \
             _fs_ml_devof _bind_opts_ok _bind_read _ci_alias_fs; do
    awk -v f="$f72() {" 'index($0, f) == 1 {p = 1} p {print} p && /^}/ {exit}' "$ENGINE/sandbox.sh"
  done; } > "$fns72"
t72() { bash -c 'set -euo pipefail; source "$1"; shift; eval "$1"' _ "$fns72" "$1" 2>&1; }
# A volume labelled for another repo: the line naming the prefix it collides
# under appears only where the names do collide.
o72="$(t72 'docker_volume_label() { printf app; }; ( _repo_volume_foreign ui ai-containers-repo-app ) || true; echo ==; ( _repo_volume_foreign ui somevol ) || true')"
[[ "${o72%%==*}" == *"REPO_VOLUME_PREFIX=ai-containers"* && "${o72#*==}" != *REPO_VOLUME_PREFIX* ]] \
  && pass "T72 a foreign repo volume names the prefix it collides under only when it does" \
  || fail "T72 _repo_volume_foreign (got: $o72)"
# The group's files: one that is a link out of the group warns; one inside does
# not; one outside the guard is not judged; none ends the launch under set -e.
mkdir -p "$TMP/g72/grp" "$TMP/g72/out" && printf x > "$TMP/g72/out/f" && printf x > "$TMP/g72/grp/in" \
  && ln -s ../out/f "$TMP/g72/grp/link" || { printf 'SCAFFOLD-FAILED: T72 group\n'; exit 1; }
o72="$(t72 "_group_guard_root='$TMP/g72/grp'; _bind_add() { :; }; a=()
  add_file_mount_if_exists a '$TMP/g72/grp/link' /d; echo L; add_file_mount_if_exists a '$TMP/g72/grp/in' /d; echo I
  add_file_mount_if_exists a '$TMP/g72/out/f' /d; echo O; _group_guard_root=''; add_file_mount_if_exists a '$TMP/g72/grp/link' /d; echo E")"
[[ "$o72" == *"WARNING: $TMP/g72/grp/link is a link out of the group"*$'\nL\nI\nO\nE' && "$(grep -c WARNING <<< "$o72")" == 1 ]] \
  && pass "T72 a group file that links out of the group warns, one inside or unguarded does not, and none ends the launch" \
  || fail "T72 group files (got: $o72)"
rm -rf "$TMP/g72"
# Ids: either one not a number, either one too large, and the refusal's status.
bad72=""
for c72 in "abc 1000" "1000 abc" "4294967295 1000" "1000 4294967295"; do
  o72="$(t72 "SANDBOX_UID=${c72% *} SANDBOX_GID=${c72#* }; ( validate_sandbox_ids ) || echo rc=\$?")" || true
  [[ "$o72" == *"must be numeric ids"*"rc=1" ]] || bad72+="[$c72: $o72] "
done
for c72 in "0 1000" "1000 0"; do
  o72="$(t72 "SANDBOX_UID=${c72% *} SANDBOX_GID=${c72#* }; ( validate_sandbox_ids ) || echo rc=\$?")" || true
  [[ "$o72" == *"must not run as root"*"rc=1" ]] || bad72+="[$c72: $o72] "
done
o72="$(t72 'SANDBOX_UID=1000 SANDBOX_GID=1000; validate_sandbox_ids; echo ok')"
[[ -z "$bad72" && "$o72" == ok ]] && pass "T72 an id not numeric, too large or root, either one, is refused with status 1; a good one passes" \
  || fail "T72 validate_sandbox_ids (${bad72}good: $o72)"
# split_env_list leaves the caller's globbing as it was.
o72="$(t72 'set +f; split_env_list "a b" >/dev/null; echo "[$-]"')"
[[ "$o72" != *f* ]] && pass "T72 split_env_list leaves globbing on where it was on" || fail "T72 split_env_list (got: $o72)"
# Cached, asked twice; an empty option list; a flag that is no bind.
o72="$(C72="$TMP/c72" t72 'declare -A _fs_ml_dev=(); : > "$C72"; _launcher_dev_ino() { printf x >> "$C72"; printf "5 6"; }; _fs_ml_devof /x; _fs_ml_devof /x; printf "%s:%s|" "${_fs_ml_dev[/x]}" "$(wc -c < "$C72" | tr -d " ")"
  _bind_opts_ok "" && printf "empty-ok|" || printf "empty-no|"; _bind_read -x foo && printf "x-ok" || printf "x-no"')"
[[ "$o72" == "5:1|empty-no|x-no" ]] \
  && pass "T72 a device asked twice is stat'ed once, an empty option list is no bind's, nor is another flag" \
  || fail "T72 small helpers (got: $o72)"
# Where a directory ignores case, whether the filesystem aliases names: Linux
# only; ext4, f2fs and tmpfs do not.
o72="$(t72 'stat() { printf "%s\n" "${*: -1}"; }; for t in ext2/ext3 tmpfs cifs; do OSTYPE=linux-gnu; _caf_made=""; _ci_alias_fs "$t" && printf "%s=1 " "$t" || printf "%s=0 " "$t"; done
  OSTYPE=darwin21; _ci_alias_fs cifs && printf "mac=1" || printf "mac=0"')"
[[ "$o72" == "ext2/ext3=0 tmpfs=0 cifs=1 mac=0" ]] \
  && pass "T72 a filesystem aliases names unless its kernel ignores case, on Linux only" \
  || fail "T72 _ci_alias_fs (got: $o72)"
rm -f "$fns72"

# ── T73: working copies, Colima, a pointer's path, a name quoted, launchers ──
# GAP-2 slice 5: a condition or a return of each, turned, survived every test.
fns73="$TMP/fns73.sh"
{ # A seeding is recorded under ~/.ai-containers (review of the LNCH-31 fix): here a scratch one.
  printf 'ai_containers_root=%q; _seed_dir="$ai_containers_root/.seeding"\n' "$TMP/t73root"
  printf '_seed_wc_vol="" _seed_wc_name="" _seed_wc_rec="" _seed_wc_pid=""\n'
  awk -v f="resolve_path() {" 'index($0, f) == 1 {p = 1} p {print} p && /^}/ {exit}' "$ENGINE/sandbox-common.sh"
  awk '/^_vm_hold_[a-z]*=/ {p = 1} p {print} p && /'\''$/ {p = 0}' "$ENGINE/sandbox.sh"
  # The seeding records' helpers are sandbox-common.sh's (project.sh mv reads
  # them too, PRJ-32), the rest sandbox.sh's.
  for f73 in _seed_proc _seed_rec_state seed_record_path; do
    awk -v f="$f73() {" 'index($0, f) == 1 {p = 1} p {print} p && /^}/ {exit}' "$ENGINE/sandbox-common.sh"
  done
  for f73 in _term _q _timeout_prefix _seed_vol_state seed_workcopy_volume _colima_profile _vm_dev_ino_load _bind_read repos_path_in_container launcher_dirs_in; do
    awk -v f="$f73() {" 'index($0, f) == 1 {p = 1} p {print} p && /^}/ {exit}' "$ENGINE/sandbox.sh"
  done
  # The claim on the base volume has tests of its own (tests/test-docs-path.sh, tests/test-repo-base-claim.sh).
  echo 'repo_base_claim() { :; }; repo_base_still() { :; }; repo_base_release() { :; }'; } > "$fns73"
t73() { bash -c 'set -euo pipefail; source "$1"; shift; eval "$1"' _ "$fns73" "$1" 2>&1; }
# A working copy: made once, with the labels it has a value for, and copied;
# an existing one is left alone.
o73="$(T73L="$TMP/t73.log" t73 'image_name=img; L="$T73L"; : > "$L"; docker() { printf "%s\n" "$*" >> "$L"; case "$1 $2" in "volume inspect") [[ "${INSPECT:-1}" == 0 || "$3" == base ]] && return 0; echo "Error: no such volume" >&2; return 1 ;; esac; }
  seed_workcopy_volume base wc app /launch 2>/dev/null; echo == >> "$L"; seed_workcopy_volume base wc2 "" "" 2>/dev/null; echo == >> "$L"
  INSPECT=0 seed_workcopy_volume base wc3 app /l; echo done >> "$L"; cat "$L"')"
w1="${o73%%==*}"; r73="${o73#*==}"; w2="${r73%%==*}"; w3="${r73#*==}"
if [[ "$w1" == *"volume create --label ai-containers.workcopy=1 --label ai-containers.repo=app --label ai-containers.launch-dir=/launch wc"* \
      && "$w1" == *"run --rm --pull=never"*"base:/src:ro"*"wc:/dst"* \
      && "$w2" == *"volume create --label ai-containers.workcopy=1 wc2"* && "$w2" != *"ai-containers.repo="* \
      && "$w3" == *"volume inspect wc3"* && "$w3" != *"volume create"* && "$w3" == *done ]]; then
  pass "T73 a working copy is made once, labelled for what it has, and copied; an existing one is left alone"
else
  fail "T73 seed_workcopy_volume (got: $(tr '\n' ' ' <<< "$o73"))"
fi
# It carries this HOME's id (ai-containers.owner), which project.sh tells this
# home's copies from another's by on a shared daemon; with no id to give it is
# made and copied all the same, unlabelled, under the launcher's set -e.
o73="$(T73L="$TMP/t73o.log" t73 'image_name=img; L="$T73L"; : > "$L"; docker() { printf "%s\n" "$*" >> "$L"; case "$1 $2" in "volume inspect") [[ "$3" == base ]] && return 0; echo "Error: no such volume" >&2; return 1 ;; esac; }
  ai_containers_owner_id() { printf sha256:own73; }; seed_workcopy_volume base wc4 app /launch 2>/dev/null; echo == >> "$L"
  ai_containers_owner_id() { return 1; }; seed_workcopy_volume base wc5 app /l 2>/dev/null; echo done >> "$L"; cat "$L"')"
w4="${o73%%==*}"; w5="${o73#*==}"
if [[ "$w4" == *"volume create --label ai-containers.workcopy=1 --label ai-containers.repo=app --label ai-containers.launch-dir=/launch --label ai-containers.owner=sha256:own73 wc4"* \
      && "$w5" == *"volume create --label ai-containers.workcopy=1 --label ai-containers.repo=app --label ai-containers.launch-dir=/l wc5"* \
      && "$w5" != *"ai-containers.owner"* && "$w5" == *"run --rm --pull=never"*"wc5:/dst"*done ]]; then
  pass "T73 a working copy carries this HOME's owner id; with none to give it is made and copied, unlabelled"
else
  fail "T73 seed_workcopy_volume's owner label (got: $(tr '\n' ' ' <<< "$o73"))"
fi
# Colima: no colima, or no docker endpoint, is no profile, and nothing is
# loaded (a load with no profile recorded every source 0:0, refusing every
# launch); a record without numeric ids is dropped, and so is one whose
# directory the VM did not find where it was judged; one it could not enter is N.
o73="$(t73 '( PATH=/nonexistent73; _colima_profile ) && printf "p0|" || printf "n0|"; declare -A m=(); ( PATH=/nonexistent73; _vm_dev_ino_load m /a ) && printf "l0|" || printf "nl0|"
  _timeout_prefix() { :; }; colima() { if [[ "$1" == ssh ]]; then cat >/dev/null; printf "/s\\040h\n\0/s h/f\0\0N\0/a\0/\n\00012 34\0/b\0/\n\0x 5\0/c\0/\n\0007 y\0/d\0/elsewhere\n\0001 2\0/e\0\0N\0"; fi; }
  docker() { return 1; }; DOCKER_HOST=""; _colima_profile && printf "p1|" || printf "n1|"
  DOCKER_HOST="unix://$HOME/.colima/default/docker.sock"; COLIMA_HOME="$HOME/.colima"; printf "%s|" "$(_colima_profile)"
  declare -A m=(); _vm_dev_ino_load m /a /b /c /d /e; for k in /a /b /c /d /e "/s h/f"; do printf "%s=%s " "$k" "${m[$k]:-}"; done')"
[[ "$o73" == "n0|nl0|n1|default|/a=12 34 /b= /c= /d= /e=N /s h/f= " ]] \
  && pass "T73 with no colima or no endpoint there is no profile and nothing loaded; records without numeric ids, or read elsewhere, are dropped" \
  || fail "T73 Colima (got: $o73)"
# A pointer's host path, translated only through a host bind into /workspace.
o73="$(t73 'repos_path_in_container /h/sub -v /h:/elsewhere; printf "|"; repos_path_in_container /h/sub -v /h:/workspace/h')"
[[ "$o73" == "/workspace|/workspace/h/sub" ]] \
  && pass "T73 a host path is translated only through a bind into /workspace" || fail "T73 repos_path_in_container (got: $o73)"
# A launcher is a directory holding both files: a sandbox.sh alone, or a link
# to nothing beside sandbox-common.sh, is not one.
mkdir -p "$TMP/t73/a" "$TMP/t73/b" "$TMP/t73/c" && : > "$TMP/t73/a/sandbox.sh" && : > "$TMP/t73/a/sandbox-common.sh" \
  && : > "$TMP/t73/b/sandbox.sh" && ln -s nowhere "$TMP/t73/c/sandbox.sh" && : > "$TMP/t73/c/sandbox-common.sh" \
  || { printf 'SCAFFOLD-FAILED: T73 launchers\n'; exit 1; }
o73="$(t73 "o=(); u=(); launcher_dirs_in o u '$TMP/t73' \$(id -u) \$(id -g) \$(id -u); printf '%s ' \"\${o[@]#$TMP/t73/}\"")"
[[ "$o73" == "a " ]] && pass "T73 a launcher holds both its files; a sandbox.sh alone, or one that leads nowhere, is none" \
  || fail "T73 launcher_dirs_in (got: $o73)"
rm -rf "$TMP/t73" "$TMP/t73.log" "$fns73"

# ── T74: what one mount's scan finds is protected in every writable mount that
# exposes it (GIT-51). An outer EXTRA_MOUNTS directory whose scan does not reach
# the inner primary (node_modules is pruned) left another project's launcher
# there writable in the outer mount's view.
O74="$TMP/o74"; mk_launcher "$O74/node_modules/x"
EXTRA_MOUNTS="$O74" launch "$LAUNCHER" "$O74/node_modules/x"
m74="$(mounts)"
[[ "$LAUNCH_RC" == 0 ]] && grep -qxF -- "$O74/node_modules/x/.ai-containers:/workspace/x/.ai-containers:ro" <<<"$m74" \
  && grep -qxF -- "$O74/node_modules/x/.ai-containers:/workspace/o74/node_modules/x/.ai-containers:ro" <<<"$m74" \
  && grep -qxF -- "$O74/node_modules/x:/workspace/o74/node_modules/x:rw" <<<"$m74" \
  && pass "T74 a launcher only the inner mount's scan finds is read-only, its parents pinned, in the outer mount's view too" \
  || fail "T74 nested mounts (rc=$LAUNCH_RC; got: $(grep -F /o74/ <<<"$m74" | tr '\n' ' '))"
# A directory there you cannot list, which could hide one, likewise.
mkdir -p "$O74/node_modules/x/hid" && chmod 0200 "$O74/node_modules/x/hid"
if [[ -r "$O74/node_modules/x/hid" ]]; then
  printf 'SKIP: T74 unlistable — chmod does not constrain root\n'
else
  EXTRA_MOUNTS="$O74" launch "$LAUNCHER" "$O74/node_modules/x"
  m74="$(mounts)"
  [[ "$LAUNCH_RC" == 0 ]] && grep -qxF -- "$O74/node_modules/x/hid:/workspace/x/hid:ro" <<<"$m74" \
    && grep -qxF -- "$O74/node_modules/x/hid:/workspace/o74/node_modules/x/hid:ro" <<<"$m74" \
    && pass "T74 a directory you cannot list, only the inner mount's scan finds, is read-only in the outer mount's view too" \
    || fail "T74 unlistable (rc=$LAUNCH_RC; got: $(grep -F hid <<<"$m74" | tr '\n' ' '); stderr: $(grep -F hid "$ERR" | head -2 | tr '\n' ' '))"
fi
chmod 0755 "$O74/node_modules/x/hid"; rm -rf "$O74"
# A launcher the agent planted as the root of its own output directory gets no
# NOTE there: the host reads what is there as data and never launches from it,
# so "runs on the host at the next launch" was false, and the agent's to print
# (review of the GIT-51 fix).
mkdir -p "$LAUNCHER/.agent-blocked" && : > "$LAUNCHER/.agent-blocked/sandbox.sh" && : > "$LAUNCHER/.agent-blocked/sandbox-common.sh"
launch "$LAUNCHER" ..
[[ "$LAUNCH_RC" == 0 ]] && ! grep -qF "holds a launcher and stays writable at /workspace/.agent-blocked" "$ERR" \
  && pass "T74 a launcher planted as the root of an output directory gets no NOTE there" \
  || fail "T74 output root (rc=$LAUNCH_RC; $(grep -F '.agent-blocked' "$ERR" | head -2 | tr '\n' ' '))"
rm -f "$LAUNCHER/.agent-blocked/sandbox.sh" "$LAUNCHER/.agent-blocked/sandbox-common.sh"

# ── T75: a launcher in a read-only mount inside a writable mount (LNCH-24) ────
# A read-only mount was not scanned for launchers, since nothing can be written
# through it. But one inside a writable mount whose scan does not reach it (an
# EXTRA_MOUNTS directory, its node_modules pruned) is writable through that
# mount, and a launcher there stayed so. It is now overlaid in that mount's view
# only: the read-only mount's own view gets nothing, a :rw pin least of all.
O75="$TMP/o75"; mk_launcher "$O75/node_modules/x"
EXTRA_MOUNTS="$O75" DOCS_PATH="$O75/node_modules/x" launch "$LAUNCHER" ..
m75="$(mounts)"
[[ "$LAUNCH_RC" == 0 ]] && grep -qxF -- "$O75/node_modules/x/.ai-containers:/workspace/o75/node_modules/x/.ai-containers:ro" <<<"$m75" \
  && grep -qxF -- "$O75/node_modules/x:/workspace/o75/node_modules/x:rw" <<<"$m75" \
  && pass "T75 a launcher in a read-only mount inside a writable one is read-only, its parents pinned, in the writable mount's view" \
  || fail "T75 read-only inside writable (rc=$LAUNCH_RC; got: $(grep -F /o75/ <<<"$m75" | tr '\n' ' '))"
! grep -qF ":/workspace/docs/" <<<"$m75" \
  && pass "T75 nothing is bound in the read-only mount's own view" \
  || fail "T75 binds in the read-only view ($(grep -F ':/workspace/docs/' <<<"$m75" | tr '\n' ' '))"
rm -rf "$O75"

# ── T78: a read-only mount inside a writable one that you cannot list (GIT-93) ─
# T75's mount is scanned in the writable mount's view. One whose own root you
# cannot list could not be, and was passed over in silence: the agent, which
# owns the directory, could make it so in one session, and in the next restore
# the mode and write the launcher, or the .git/config, your host runs. Its root
# is now taken as an unlistable directory a scan finds is: read-only whole in
# the writable mount's view, its parents pinned, named with the chmod that
# restores it; refused where you can search it but not list it.
mkdir -p "$TMP/probe78"; chmod 000 "$TMP/probe78"
if [[ -r "$TMP/probe78" ]]; then
  printf 'SKIP: T78 — chmod does not constrain root\n'
else
  O78="$TMP/o78"
  for md78 in 000 400; do
    mk_launcher "$O78/node_modules/x"; chmod "$md78" "$O78/node_modules/x"
    EXTRA_MOUNTS="$O78" DOCS_PATH="$O78/node_modules/x" launch "$LAUNCHER" ..
    m78="$(mounts)"
    [[ "$LAUNCH_RC" == 0 ]] && grep -qxF -- "$O78/node_modules/x:/workspace/o78/node_modules/x:ro" <<<"$m78" \
      && grep -qxF -- "$O78/node_modules:/workspace/o78/node_modules:rw" <<<"$m78" \
      && grep -qxF -- "$O78/node_modules/x:/workspace/docs:ro" <<<"$m78" \
      && grep -qF "WARNING: $O78/node_modules/x cannot be listed by you" "$ERR" \
      && grep -qF "Restore: chmod u+rx $O78/node_modules/x" "$ERR" \
      && pass "T78 a read-only mount you cannot list (mode $md78) inside a writable one is read-only whole in that mount's view, and named" \
      || fail "T78 mode $md78 (rc=$LAUNCH_RC; got: $(grep -F /o78/ <<<"$m78" | tr '\n' ' '); $(grep -E 'WARNING|ERROR' "$ERR" | head -2 | tr '\n' ' '))"
    chmod 755 "$O78/node_modules/x"; rm -rf "$O78"
  done
  # Searchable but not listable: what is inside can be opened by name and cannot
  # be checked, so the launch is refused, as for such a directory a scan finds.
  mk_launcher "$O78/node_modules/x"; chmod 100 "$O78/node_modules/x"
  EXTRA_MOUNTS="$O78" DOCS_PATH="$O78/node_modules/x" launch "$LAUNCHER" ..
  [[ "$LAUNCH_RC" != 0 && ! -s "$CAPTURE" ]] && err_names "$O78/node_modules/x can be searched but not listed by you" \
    && pass "T78 one you can search but not list refuses the launch" \
    || fail "T78 mode 100 (rc=$LAUNCH_RC; docker run reached: $([[ -s "$CAPTURE" ]] && echo yes || echo no); $(grep -E 'WARNING|ERROR' "$ERR" | head -2 | tr '\n' ' '))"
  chmod 755 "$O78/node_modules/x"; rm -rf "$O78"
  # With another identity for the agent, a directory of yours counts whatever
  # its mode: on a share that remaps ownership what the agent made shows up as
  # yours (LNCH-25). Which modes of another user's let the agent in is T25j's.
  for md78 in 000 001; do
    mk_launcher "$O78/node_modules/x"; chmod "$md78" "$O78/node_modules/x"
    SANDBOX_UID=4242 SANDBOX_GID=4343 EXTRA_MOUNTS="$O78" DOCS_PATH="$O78/node_modules/x" launch "$LAUNCHER" ..
    m78="$(mounts)"
    [[ "$LAUNCH_RC" == 0 ]] && grep -qxF -- "$O78/node_modules/x:/workspace/o78/node_modules/x:ro" <<<"$m78" \
      && grep -qF "WARNING: $O78/node_modules/x cannot be listed by you" "$ERR" \
      && pass "T78 one of yours (mode $md78) under another agent uid is read-only whole, and named (LNCH-25)" \
      || fail "T78 another identity, mode $md78 (rc=$LAUNCH_RC; got: $(grep -F /o78/ <<<"$m78" | tr '\n' ' '); $(grep -E 'WARNING|ERROR' "$ERR" | head -2 | tr '\n' ' '))"
    chmod 755 "$O78/node_modules/x"; rm -rf "$O78"
  done
  # The same one directory up: a pointer you are not permitted to reach, behind
  # a directory you cannot search, was taken for one that is not there, with a
  # WARNING saying so, and left unmounted and unprotected; the agent, which can
  # chmod a directory it owns, could restore the mode in that session. Each
  # pointer now refuses. The launcher walks no path and judges no directory: it
  # asks the kernel, through `cd`, and "Permission denied" is the answer that
  # refuses. No chmod is printed, since it cannot say which directory.
  for v78 in VAULT_PATH SPECS_PATH DOCS_PATH ARCHITECTURE_REPO_PATH; do
    mk_launcher "$O78/node_modules/x"; chmod 000 "$O78/node_modules"
    ( export "$v78=$O78/node_modules/x" EXTRA_MOUNTS="$O78"; launch "$LAUNCHER" ..; exit "$LAUNCH_RC" ); LAUNCH_RC=$?
    [[ "$LAUNCH_RC" != 0 && ! -s "$CAPTURE" ]] && err_names "$v78 is set to $O78/node_modules/x, which you are not permitted to reach" \
      && ! grep -qF "does not exist" "$ERR" && ! grep -qF "chmod" "$ERR" && ! grep -qF "unset" "$ERR" \
      && pass "T78 $v78 behind a directory you cannot search refuses the launch" \
      || fail "T78 $v78 behind an unsearchable directory (rc=$LAUNCH_RC; docker run reached: $([[ -s "$CAPTURE" ]] && echo yes || echo no); $(grep -E 'WARNING|ERROR' "$ERR" | head -2 | tr '\n' ' '))"
    chmod 755 "$O78/node_modules"; rm -rf "$O78"
  done
  # Whatever the way there is made of: the pointer a link of yours outside every
  # mount, to a checkout an earlier launch protected (the third review's
  # layout); a link in the middle of it; a link to a directory you cannot search.
  mk_launcher "$O78/node_modules/x"; mkdir -p "$TMP/lock78/x"
  ln -s "$O78/node_modules/x" "$TMP/dl78"; ln -s "$O78/node_modules" "$TMP/ml78"; ln -s "$TMP/lock78" "$O78/nm"
  chmod 000 "$O78/node_modules" "$TMP/lock78"
  for p78 in "$TMP/dl78" "$TMP/ml78/x" "$O78/nm/x"; do
    EXTRA_MOUNTS="$O78" DOCS_PATH="$p78" launch "$LAUNCHER" ..
    [[ "$LAUNCH_RC" != 0 && ! -s "$CAPTURE" ]] && err_names "DOCS_PATH is set to $p78, which you are not permitted to reach" \
      && ! grep -qF "chmod" "$ERR" \
      && pass "T78 a pointer through a link (${p78#"$TMP"/}) that you are not permitted to reach refuses the launch" \
      || fail "T78 a pointer through a link, ${p78#"$TMP"/} (rc=$LAUNCH_RC; docker run reached: $([[ -s "$CAPTURE" ]] && echo yes || echo no); $(grep -E 'WARNING: DOCS|ERROR' "$ERR" | head -2 | tr '\n' ' '))"
  done
  # In whatever language the host speaks: the answer is read in the C locale.
  # Only where a locale translates the message: one that is defined without
  # glibc's message files prints English, and would prove nothing.
  loc78=""
  while IFS= read -r l78; do
    m78="$( ( LC_ALL="$l78"; cd -- "$O78/node_modules/x" ) 2>&1 )" || true
    if [[ -n "$m78" && "$m78" != *': Permission denied' ]]; then loc78="$l78"; break; fi
  done < <(locale -a 2>/dev/null | grep -E '^[a-z][a-z]_[A-Z][A-Z]\.(utf8|UTF-8)$' | grep -v '^en_' || true)
  if [[ -n "$loc78" ]]; then
    LC_ALL="$loc78" LANG="$loc78" EXTRA_MOUNTS="$O78" DOCS_PATH="$O78/node_modules/x" launch "$LAUNCHER" ..
    [[ "$LAUNCH_RC" != 0 && ! -s "$CAPTURE" ]] && err_names "which you are not permitted to reach" \
      && pass "T78 the refusal does not depend on the host's language ($loc78)" \
      || fail "T78 under $loc78 (rc=$LAUNCH_RC; $(grep -E 'WARNING: DOCS|ERROR' "$ERR" | head -2 | tr '\n' ' '))"
  else
    printf 'SKIP: T78 another language — no installed locale translates the message\n'
  fi
  chmod 755 "$O78/node_modules" "$TMP/lock78"; rm -rf "$O78" "$TMP/lock78" "$TMP/dl78" "$TMP/ml78"
  # A `..` after a link is the kernel's to follow, not bash's to work out on
  # paper: there the path as written names a twin the agent could make, which
  # can be entered, while the pointer's own way is closed (the fourth review).
  mk_launcher "$O78/node_modules/pkg/y/x"; mkdir -p "$O78/node_modules/pkg/sub" "$TMP/u78/y/x"
  ln -s "$O78/node_modules/pkg/sub" "$TMP/u78/cur"; chmod 000 "$O78/node_modules/pkg/y"
  EXTRA_MOUNTS="$O78" DOCS_PATH="$TMP/u78/cur/../y/x" launch "$LAUNCHER" ..
  [[ "$LAUNCH_RC" != 0 && ! -s "$CAPTURE" ]] && err_names "DOCS_PATH is set to $TMP/u78/cur/../y/x, which you are not permitted to reach" \
    && pass "T78 a pointer with .. after a link is followed as the kernel follows it, and refuses" \
    || fail "T78 a pointer with .. after a link (rc=$LAUNCH_RC; docker run reached: $([[ -s "$CAPTURE" ]] && echo yes || echo no); $(grep -E 'WARNING: DOCS|ERROR' "$ERR" | head -2 | tr '\n' ' '))"
  chmod 755 "$O78/node_modules/pkg/y"; rm -rf "$O78" "$TMP/u78"
  # A mode changed while the launch runs, which a concurrent container can do.
  # After the pointer's bind was made: the source is gone when the binds are
  # judged, and was dropped in silence, while docker, which runs as root, would
  # have mounted it. The fake docker changes the mode when asked for the image.
  mk_launcher "$O78/node_modules/x"
  FAKE_CHMOD="$O78/node_modules" EXTRA_MOUNTS="$O78" DOCS_PATH="$O78/node_modules/x" launch "$LAUNCHER" ..
  [[ "$LAUNCH_RC" != 0 && ! -s "$CAPTURE" ]] && err_names "$O78/node_modules/x, mounted read-only, was there when the launch looked" \
    && pass "T78 a read-only source that vanishes while the launch runs refuses the launch" \
    || fail "T78 a source gone meanwhile (rc=$LAUNCH_RC; docker run reached: $([[ -s "$CAPTURE" ]] && echo yes || echo no); $(grep -E 'WARNING: DOCS|ERROR' "$ERR" | head -2 | tr '\n' ' '))"
  chmod 755 "$O78/node_modules"; rm -rf "$O78"
  # And the other way, between the test that found no directory and the cd that
  # asks why: a cd that succeeds is not "does not exist". A cd of the test's
  # own, exported to the launcher, opens the way as it is asked.
  mk_launcher "$O78/nm/x"; chmod 000 "$O78/nm"
  # shellcheck disable=SC2164  # its status is cd's own, which every caller reads
  cd() { if [[ "${*: -1}" == "${FAKE_CD_PATH:-}" ]]; then chmod 755 "$FAKE_CD_OPEN"; fi; builtin cd "$@"; }
  export -f cd
  FAKE_CD_PATH="$O78/nm/x" FAKE_CD_OPEN="$O78/nm" EXTRA_MOUNTS="$O78" DOCS_PATH="$O78/nm/x" launch "$LAUNCHER" ..
  unset -f cd
  [[ "$LAUNCH_RC" != 0 && ! -s "$CAPTURE" ]] && err_names "DOCS_PATH is set to $O78/nm/x, which was no directory when the launch" \
    && pass "T78 a pointer that becomes reachable while the launch asks refuses the launch" \
    || fail "T78 a pointer opened meanwhile (rc=$LAUNCH_RC; docker run reached: $([[ -s "$CAPTURE" ]] && echo yes || echo no); $(grep -E 'WARNING: DOCS|ERROR' "$ERR" | head -2 | tr '\n' ' '))"
  chmod 755 "$O78/nm" 2>/dev/null; rm -rf "$O78"
  # The path asked about is the resolved one: written with ~, it is still found.
  mkdir -p "$HOME/t78/nm/x"; chmod 000 "$HOME/t78/nm"
  # shellcheck disable=SC2088  # the tilde is meant to reach the launcher unexpanded
  DOCS_PATH='~/t78/nm/x' launch "$LAUNCHER" ..
  [[ "$LAUNCH_RC" != 0 && ! -s "$CAPTURE" ]] && err_names "DOCS_PATH is set to ~/t78/nm/x, which you are not permitted to reach" \
    && pass "T78 a pointer written with ~ that you are not permitted to reach refuses the launch" \
    || fail "T78 a pointer written with ~ (rc=$LAUNCH_RC; $(grep -E 'WARNING: DOCS|ERROR' "$ERR" | head -2 | tr '\n' ' '))"
  chmod 755 "$HOME/t78/nm"; rm -rf "$HOME/t78"
  # One that is not there still only warns, and so does a link to nothing and a
  # file in the way: none of them is a refusal of permission. The link lies
  # outside every writable mount: one the agent can reach refuses (LNCH-26; T85).
  mkdir -p "$O78"; : > "$O78/file"; ln -s "$TMP/nowhere78" "$TMP/dang78"
  for p78 in "$O78/none/x" "$TMP/dang78" "$O78/file/x"; do
    EXTRA_MOUNTS="$O78" DOCS_PATH="$p78" launch "$LAUNCHER" ..
    [[ "$LAUNCH_RC" == 0 && -s "$CAPTURE" ]] && grep -qF "WARNING: DOCS_PATH is set but directory does not exist: $p78" "$ERR" \
      && pass "T78 a pointer that is not there (${p78#"$TMP"/}) still warns and launches" \
      || fail "T78 a missing pointer, ${p78#"$TMP"/} (rc=$LAUNCH_RC; $(grep -E 'WARNING: DOCS|ERROR' "$ERR" | head -2 | tr '\n' ' '))"
  done
  rm -rf "$O78" "$TMP/dang78"
  # One no writable mount holds is no way round a mount: nothing is said.
  mkdir -p "$TMP/o78b"; chmod 000 "$TMP/o78b"
  DOCS_PATH="$TMP/o78b" launch "$LAUNCHER" ..
  m78="$(mounts)"
  [[ "$LAUNCH_RC" == 0 ]] && grep -qxF -- "$TMP/o78b:/workspace/docs:ro" <<<"$m78" && ! grep -qF "o78b" "$ERR" \
    && pass "T78 a read-only mount you cannot list that no writable mount holds is mounted as before" \
    || fail "T78 outside every writable mount (rc=$LAUNCH_RC; got: $(grep -F /o78b <<<"$m78" | tr '\n' ' '); $(grep -F o78b "$ERR" | head -2 | tr '\n' ' '))"
  chmod 755 "$TMP/o78b"; rmdir "$TMP/o78b"
  # Where it lies is told by its name in its directory, which can be entered:
  # with no `readlink -f` (an older macOS), the path arrives as it was written,
  # through a link here. One that is itself a link cannot be placed, and refuses.
  # (resolve_path asks greadlink first, Homebrew's on a Mac, so both stand in.)
  mkdir -p "$TMP/rl78"; printf '#!/bin/sh\n[ "$1" = -f ] && exit 1\nexec %s "$@"\n' "$(command -v readlink)" > "$TMP/rl78/readlink"
  cp "$TMP/rl78/readlink" "$TMP/rl78/greadlink"; chmod +x "$TMP/rl78/readlink" "$TMP/rl78/greadlink"
  mk_launcher "$O78/node_modules/x"; chmod 000 "$O78/node_modules/x"; ln -s o78 "$TMP/l78"; ln -s x "$O78/node_modules/lk"
  PATH="$TMP/rl78:$PATH" EXTRA_MOUNTS="$O78" DOCS_PATH="$TMP/l78/node_modules/x//" launch "$LAUNCHER" ..
  m78="$(mounts)"
  [[ "$LAUNCH_RC" == 0 ]] && grep -qxF -- "$O78/node_modules/x:/workspace/o78/node_modules/x:ro" <<<"$m78" \
    && pass "T78 one written through a link, with trailing slashes, is placed by its directory" \
    || fail "T78 through a link (rc=$LAUNCH_RC; got: $(grep -F /o78/ <<<"$m78" | tr '\n' ' '); $(grep -E 'WARNING|ERROR' "$ERR" | head -2 | tr '\n' ' '))"
  PATH="$TMP/rl78:$PATH" EXTRA_MOUNTS="$O78" DOCS_PATH="$O78/node_modules/lk" launch "$LAUNCHER" ..
  [[ "$LAUNCH_RC" != 0 && ! -s "$CAPTURE" ]] && err_names "$O78/node_modules/lk" && err_names "cannot be entered by you" \
    && grep -qF "cannot tell whether a writable mount holds it" "$ERR" \
    && pass "T78 one that is a link to a directory you cannot enter refuses the launch" \
    || fail "T78 a link (rc=$LAUNCH_RC; docker run reached: $([[ -s "$CAPTURE" ]] && echo yes || echo no); $(grep -E 'WARNING|ERROR' "$ERR" | head -2 | tr '\n' ' '))"
  chmod 755 "$O78/node_modules/x"; rm -rf "$O78" "$TMP/l78" "$TMP/rl78"
fi
chmod 755 "$TMP/probe78"; rmdir "$TMP/probe78"

# ── T85: a host path reached through a link the agent can repoint (LNCH-26) ───
# Every host path a launch mounts is resolved afresh at each launch. One whose
# way passes through a symlink inside a writable mount (pnpm's node_modules/d ->
# .pnpm/d@1/node_modules/d) is the agent's to redirect: it replaces the link in
# one session, and the next launch mounts whatever the link then leads to, your
# ~/.ssh as the vault say, or takes a pointer for one that is not there. Such a
# way refuses the launch, for the four pointers, an EXTRA_MOUNTS entry, the
# working directory and a repo's bind source alike.
W85="$TMP/w85"; O85="$TMP/out85"
mk85() {
  rm -rf "$W85" "$O85" "$TMP/v85" "$TMP/d85rel"
  mkdir -p "$W85/nm/.pnpm/d1" "$W85/sub" "$W85/docs85" "$O85/real" "$TMP/v85" "$TMP/d85rel" \
    && ln -s .pnpm/d1 "$W85/nm/d" && ln -s real "$O85/l" && ln -s "$W85/nm/d" "$O85/l2" \
    && ln -s b "$O85/a" && ln -s a "$O85/b" \
    || { printf 'SCAFFOLD-FAILED: T85\n'; exit 1; }
}
refused85() {  # $1 = what the ERROR line says, $2 = words the refusal holds, $3 = where the agent sees the step ('' = not asked)
  [[ "$LAUNCH_RC" != 0 && ! -s "$CAPTURE" ]] && err_names "$1" && grep -qF -- "$2" "$ERR" \
    && { [[ -z "$3" ]] || grep -qF -- "$3" "$ERR"; }
}
said85() { printf 'rc=%s; docker run reached: %s; %s' "$LAUNCH_RC" "$([[ -s "$CAPTURE" ]] && echo yes || echo no)" "$(grep -E 'WARNING|ERROR' "$ERR" | head -2 | tr '\n' ' ')"; }
mk85
# Each pointer, through pnpm's kind of link.
for v85 in VAULT_PATH SPECS_PATH DOCS_PATH ARCHITECTURE_REPO_PATH; do
  export "$v85=$W85/nm/d"; EXTRA_MOUNTS="$W85" launch "$LAUNCHER" "$TMP/app"; unset "$v85"
  refused85 "$v85 ($W85/nm/d) is reached through the link $W85/nm/d" "in a writable mount" "/workspace/w85/nm/d" \
    && grep -qF "ls -l -- $W85/nm/d" "$ERR" && ! grep -qF ".pnpm/d1" "$ERR" \
    && pass "T85 $v85 through a link in a writable mount refuses the launch, naming the link and never where it leads" \
    || fail "T85 $v85 through a link ($(said85))"
done
# With a trailing slash, and through a path relative to where the launch runs.
DOCS_PATH="$W85/nm/d/" EXTRA_MOUNTS="$W85" launch "$LAUNCHER" "$TMP/app"
refused85 "DOCS_PATH ($W85/nm/d/) is reached through the link $W85/nm/d" "in a writable mount" "" \
  && pass "T85 a trailing slash changes nothing" || fail "T85 trailing slash ($(said85))"
DOCS_PATH="../../w85/nm/d" EXTRA_MOUNTS="$W85" launch "$LAUNCHER" "$TMP/app"
refused85 "DOCS_PATH (../../w85/nm/d) is reached through the link $W85/nm/d" "in a writable mount" "" \
  && pass "T85 a relative pointer through such a link refuses too" || fail "T85 relative pointer through a link ($(said85))"
# A link that leads nowhere is the same link: before, the pointer "did not exist".
ln -sfn .pnpm/gone "$W85/nm/d"
DOCS_PATH="$W85/nm/d" EXTRA_MOUNTS="$W85" launch "$LAUNCHER" "$TMP/app"
refused85 "DOCS_PATH ($W85/nm/d) is reached through the link $W85/nm/d" "in a writable mount" "/workspace/w85/nm/d" \
  && pass "T85 a link that leads nowhere refuses the launch, where the pointer only did not exist before" \
  || fail "T85 dangling link ($(said85))"
mk85
# A link out of reach, whose target comes back through one the agent can reach.
DOCS_PATH="$O85/l2" EXTRA_MOUNTS="$W85" launch "$LAUNCHER" "$TMP/app"
refused85 "DOCS_PATH ($O85/l2) is reached through the link $W85/nm/d" "in a writable mount" "/workspace/w85/nm/d" \
  && pass "T85 a link out of reach whose target passes through one the agent can reach refuses" \
  || fail "T85 link through a link ($(said85))"
# A launcher planted around the link earns it nothing: its read-only overlay is
# the agent's to arrange (two empty files), and it chose the target before.
ln -s ../nm/.pnpm/d1 "$W85/sub/l" && : > "$W85/sub/sandbox.sh" && : > "$W85/sub/sandbox-common.sh"
DOCS_PATH="$W85/sub/l" EXTRA_MOUNTS="$W85" launch "$LAUNCHER" "$TMP/app"
refused85 "DOCS_PATH ($W85/sub/l) is reached through the link $W85/sub/l" "in a writable mount" "/workspace/w85/sub/l" \
  && pass "T85 a launcher planted around the link does not make it safe" \
  || fail "T85 planted launcher around the link ($(said85))"
rm -f "$W85/sub/l" "$W85/sub/sandbox.sh" "$W85/sub/sandbox-common.sh"
# Out (..) of a directory the agent can swap for a link.
DOCS_PATH="$W85/sub/../docs85" EXTRA_MOUNTS="$W85" launch "$LAUNCHER" "$TMP/app"
refused85 "DOCS_PATH ($W85/sub/../docs85) steps out (..) of $W85/sub" "in a writable mount" "/workspace/w85/sub" \
  && pass "T85 a way that steps out of a directory in a writable mount refuses" \
  || fail "T85 .. out of a directory ($(said85))"
# A way never followed to its end is not known to be safe.
DOCS_PATH="$O85/a" EXTRA_MOUNTS="$W85" launch "$LAUNCHER" "$TMP/app"
refused85 "DOCS_PATH ($O85/a) could not be followed to its end" "not known to be safe" "" \
  && pass "T85 a way that could not be followed to its end refuses" || fail "T85 link loop ($(said85))"
# The other host paths a launch mounts: an EXTRA_MOUNTS entry, the working
# directory, a repo's bind source.
EXTRA_MOUNTS="$W85 $W85/nm/d" launch "$LAUNCHER" "$TMP/app"
refused85 "EXTRA_MOUNTS entry ($W85/nm/d) is reached through the link $W85/nm/d" "in a writable mount" "/workspace/w85/nm/d" \
  && pass "T85 an EXTRA_MOUNTS entry through such a link refuses" || fail "T85 EXTRA_MOUNTS entry ($(said85))"
EXTRA_MOUNTS="$W85" launch "$LAUNCHER" "$W85/nm/d"
refused85 "the working directory ($W85/nm/d) is reached through the link $W85/nm/d" "in a writable mount" "/workspace/w85/nm/d" \
  && pass "T85 a working directory through such a link refuses" || fail "T85 working directory ($(said85))"
mkdir -p "$HOME/.ai-containers"; cp -p "$HOME/.ai-containers/repos.conf" "$TMP/repos85.bak" 2>/dev/null
printf 'r85|path|%s|2026-11-14|2026-11-14|bind\n' "$W85/nm/d" >> "$HOME/.ai-containers/repos.conf"
REPOS="r85:rw" EXTRA_MOUNTS="$W85" launch "$LAUNCHER" "$TMP/app"
refused85 "repo 'r85' bind source ($W85/nm/d) is reached through the link $W85/nm/d" "in a writable mount" "/workspace/w85/nm/d" \
  && pass "T85 a repo's bind source through such a link refuses" || fail "T85 repo bind source ($(said85))"
if [[ -f "$TMP/repos85.bak" ]]; then mv "$TMP/repos85.bak" "$HOME/.ai-containers/repos.conf"; else rm -f "$HOME/.ai-containers/repos.conf"; fi
# A pointer that is the working directory is mounted once, and judged all the same.
DOCS_PATH="$W85/nm/d" EXTRA_MOUNTS="$W85" launch "$LAUNCHER" "$W85/nm/.pnpm/d1"
refused85 "DOCS_PATH ($W85/nm/d) is reached through the link $W85/nm/d" "in a writable mount" "" \
  && pass "T85 a pointer that is the working directory is judged too" || fail "T85 pointer equal to the working directory ($(said85))"
# The link swapped for a directory while the launch runs: nothing on the way is
# a link any more, and what the launch resolved is not where the way leads.
FAKE_SWAP="$W85/nm/d" DOCS_PATH="$W85/nm/d" EXTRA_MOUNTS="$W85" launch "$LAUNCHER" "$TMP/app"
[[ "$LAUNCH_RC" != 0 && ! -s "$CAPTURE" ]] && err_names "DOCS_PATH ($W85/nm/d) led somewhere else when the launch resolved it" \
  && pass "T85 a way that leads elsewhere than what the launch resolved refuses" \
  || fail "T85 swapped while the launch runs ($(said85); now: $(ls -ld "$W85/nm/d" 2>&1 | cut -c1-10))"
mk85
# What must still launch. A writable pointer with no link on the way: its own
# directory is the agent's to write, and is not what is judged.
VAULT_PATH="$TMP/v85" SPECS_PATH="$W85/docs85" EXTRA_MOUNTS="$W85" launch "$LAUNCHER" "$TMP/app"
m85="$(mounts)"
[[ "$LAUNCH_RC" == 0 ]] && grep -qxF -- "$TMP/v85:/workspace/vault:rw" <<<"$m85" && grep -qxF -- "$W85/docs85:/workspace/specs:rw" <<<"$m85" \
  && pass "T85 writable pointers with no link on the way launch, one inside a writable mount too" \
  || fail "T85 plain writable pointers ($(said85); $(grep -E 'vault|specs' <<<"$m85" | tr '\n' ' '))"
# A link the agent cannot reach, in no mount or in a read-only one.
DOCS_PATH="$O85/l" EXTRA_MOUNTS="$W85" launch "$LAUNCHER" "$TMP/app"
[[ "$LAUNCH_RC" == 0 ]] && grep -qxF -- "$O85/real:/workspace/docs:ro" <<<"$(mounts)" \
  && pass "T85 a link outside every writable mount is followed as before" || fail "T85 link out of reach ($(said85))"
DOCS_PATH="$W85/nm/d" EXTRA_MOUNTS="$W85:ro" launch "$LAUNCHER" "$TMP/app"
[[ "$LAUNCH_RC" == 0 ]] && grep -qxF -- "$W85/nm/.pnpm/d1:/workspace/docs:ro" <<<"$(mounts)" \
  && pass "T85 a link in a read-only mount is followed as before" || fail "T85 link in a read-only mount ($(said85))"
# Out (..) of a mount's own root, which cannot be swapped; and a relative path,
# which is taken from where the launch physically runs: the launcher's own
# directory, in the writable project, is no step the way takes.
DOCS_PATH="$W85/../d85rel" EXTRA_MOUNTS="$W85" launch "$LAUNCHER" "$TMP/app"
[[ "$LAUNCH_RC" == 0 ]] && grep -qxF -- "$TMP/d85rel:/workspace/docs:ro" <<<"$(mounts)" \
  && pass "T85 a way that steps out of a mount's own root launches" || fail "T85 .. out of a mount root ($(said85))"
for r85 in ../../d85rel ./../../d85rel; do
  DOCS_PATH="$r85" launch "$LAUNCHER" ..
  [[ "$LAUNCH_RC" == 0 ]] && grep -qxF -- "$TMP/d85rel:/workspace/docs:ro" <<<"$(mounts)" \
    && pass "T85 a relative pointer ($r85) from the launcher's directory in a writable project launches" \
    || fail "T85 relative pointer $r85 ($(said85))"
done
rm -rf "$W85" "$O85" "$TMP/v85" "$TMP/d85rel"

# ── T90: every mounted host path is verified, each recorded through its held parent (LNCH-27) ─
# docker resolves a bind's source again, seconds after the launch judged the way
# to it. A concurrent container that has the tree writable can move the
# directory aside and put a link in its place in between, and docker follows the
# link. So every host path a launch mounts joins the verify manifest, which the
# entrypoint compares with what docker really mounted. And every entry's
# device:inode is taken from the directory that holds it while that directory is
# held, its true path the one judged: read by path, a parent swapped a moment
# earlier gave the id of whatever the link led to, and the comparison passed.
W90="$TMP/w90"; O90="$TMP/other90"
# man90 <dst>: what the manifest records for that destination, one line per entry.
man90() {
  local -a m; local i
  mapfile -d '' -t m < "$CAPTURE.manifest" 2>/dev/null || m=()
  for (( i = 0; i + 2 < ${#m[@]}; i += 3 )); do [[ "${m[i+2]}" == "$1" ]] && printf '%s %s\n' "${m[i]}" "${m[i+1]}"; done
  return 0
}
mkdir -p "$W90/specs" "$W90/a/specs" "$TMP/ro90" "$TMP/v90" "$TMP/d90" "$TMP/a90" "$TMP/rb90" "$O90/dir" "$O90/a/specs" \
  && mk_launcher "$W90/p" && mk_launcher "$O90/p" || { printf 'SCAFFOLD-FAILED: T90\n'; exit 1; }
mkdir -p "$HOME/.ai-containers"; cp -p "$HOME/.ai-containers/repos.conf" "$TMP/repos90.bak" 2>/dev/null
printf 'r90|path|%s|2026-11-14|2026-11-14|bind\n' "$TMP/rb90" >> "$HOME/.ai-containers/repos.conf"
rm -f "$CAPTURE.manifest"
REPOS="r90:rw" EXTRA_MOUNTS="$W90 $TMP/ro90:ro" VAULT_PATH="$TMP/v90" SPECS_PATH="$W90/specs" DOCS_PATH="$TMP/d90" \
  ARCHITECTURE_REPO_PATH="$TMP/a90" launch "$LAUNCHER" "$TMP/app"
if [[ -f "$TMP/repos90.bak" ]]; then mv "$TMP/repos90.bak" "$HOME/.ai-containers/repos.conf"; else rm -f "$HOME/.ai-containers/repos.conf"; fi
bad90=""
while IFS='|' read -r s90 d90; do
  [[ "$(man90 "$d90")" == "$(p_dev_ino "$s90")" ]] || bad90+=" $d90=[$(man90 "$d90" | tr '\n' ';')]"
done <<LIST90
$TMP/app|/workspace/app
$W90|/workspace/w90
$TMP/ro90|/workspace/ro90
$TMP/v90|/workspace/vault
$W90/specs|/workspace/specs
$TMP/d90|/workspace/docs
$TMP/a90|/workspace/architecture
$TMP/rb90|/workspace/r90
LIST90
[[ "$LAUNCH_RC" == 0 && -z "$bad90" ]] \
  && pass "T90 every mounted host path is in the verify manifest, once, with its directory's device:inode" \
  || fail "T90 mounted host paths in the manifest (rc=$LAUNCH_RC; wrong or missing:$bad90)"
# Swapped where the ids are recorded. Recording begins with asking whether
# docker is Colima's (G170's hook): a `colima` on PATH, and a `docker context
# inspect` that makes the swap and names no Colima socket.
mkdir -p "$TMP/hook90"
printf '#!/bin/sh\nexit 0\n' > "$TMP/hook90/colima"
cat > "$TMP/hook90/docker" <<HOOK90
#!/usr/bin/env bash
if [[ "\$1 \$2" == "context inspect" ]]; then
  mv "\$SWAP90" "\$SWAP90.aside" && if [[ "\$SWAP90_TO" == fifo ]]; then mkfifo "\$SWAP90"; else ln -s "\$SWAP90_TO" "\$SWAP90"; fi
  exit 0
fi
exec "$TMP/bin/docker" "\$@"
HOOK90
chmod +x "$TMP/hook90/colima" "$TMP/hook90/docker"
swap90() {  # $1 = what is moved aside, $2 = where the link put in its place leads, or `fifo` for a FIFO there; the rest is the launch's environment
  local from="$1" to="$2"; shift 2
  : > "$CAPTURE"
  ( cd "$LAUNCHER" && env "$@" DOCKER_HOST="" SWAP90="$from" SWAP90_TO="$to" PATH="$TMP/hook90:$PATH" \
      bash ./sandbox.sh restricted "$TMP/app" ) >/dev/null 2>"$ERR" </dev/null
  LAUNCH_RC=$?
  swapped90=no; [[ -L "$from" || -p "$from" ]] && swapped90=yes
  rm -f "$from"; [[ ! -e "$from.aside" ]] || mv "$from.aside" "$from"
}
said90() { printf 'rc=%s; swapped: %s; docker run reached: %s; %s' "$LAUNCH_RC" "$swapped90" "$([[ -s "$CAPTURE" ]] && echo yes || echo no)" "$(grep -F ERROR "$ERR" | head -1)"; }
# Where the entries are read through their held parents: on Linux, and on a Mac
# where Colima's VM does not give the ids (PLAT-11), as with Docker Desktop.
if [[ "$OSTYPE" != linux* && "$OSTYPE" != darwin* ]]; then
  printf 'NOTE: T90 the swaps where the ids are recorded are refused on Linux and on a Mac; not run here\n'
else
# The mounted directory itself, a link in its place.
swap90 "$W90/specs" "$O90/dir" EXTRA_MOUNTS="$W90" SPECS_PATH="$W90/specs"
[[ "$swapped90" == yes && "$LAUNCH_RC" != 0 && ! -s "$CAPTURE" ]] && err_names "$W90/specs is no longer what was checked" \
  && pass "T90 a mounted directory swapped for a link where its id is recorded refuses the launch" \
  || fail "T90 the mounted directory swapped ($(said90))"
# Its parent, a link to a tree that holds the same name: read by path, the id
# recorded was that tree's, and the launch went on.
swap90 "$W90/a" "$O90/a" EXTRA_MOUNTS="$W90" SPECS_PATH="$W90/a/specs"
[[ "$swapped90" == yes && "$LAUNCH_RC" != 0 && ! -s "$CAPTURE" ]] && err_names "$W90/a/specs is no longer what was checked" \
  && pass "T90 a mounted directory whose parent was swapped for a link refuses the launch" \
  || fail "T90 the parent swapped ($(said90))"
# A FIFO in its place: no link, and no directory to mount either.
swap90 "$W90/specs" fifo EXTRA_MOUNTS="$W90" SPECS_PATH="$W90/specs"
[[ "$swapped90" == yes && "$LAUNCH_RC" != 0 && ! -s "$CAPTURE" ]] && err_names "$W90/specs is no longer what was checked" \
  && pass "T90 a mounted directory swapped for a FIFO where its id is recorded refuses the launch" \
  || fail "T90 the mounted directory swapped for a FIFO ($(said90))"
# On a Mac alone the refusal says where to read on: a name that is spelled otherwise on the disk ends there, too.
if [[ "$OSTYPE" == darwin* ]]; then n90=1; else n90=0; fi
[[ "$(grep -cF 'docs/troubleshooting.md, "is no longer what was checked"' "$ERR")" == "$n90" ]] \
  && pass "T90 the refusal names the page on a Mac, and nowhere else" || fail "T90 the page is named ($(tail -2 "$ERR" | tr '\n' ' '))"
# An entry the launch recorded before, a launcher's read-only overlay, the same
# way. One swap of its parent was caught later, by the entrypoint, the parent
# being a pin recorded as the link it then was; a second swap back between the
# two entries was not. Held, either is refused here, at the first entry that is
# not what it was: the pin of the directory swapped.
swap90 "$W90/p" "$O90/p" EXTRA_MOUNTS="$W90"
[[ "$swapped90" == yes && "$LAUNCH_RC" != 0 && ! -s "$CAPTURE" ]] && err_names "$W90/p is no longer what was checked" \
  && pass "T90 an overlay whose parent was swapped for a link refuses the launch" \
  || fail "T90 an overlay's parent swapped ($(said90))"
fi
# Nothing swapped: the same hook, a launch as any other. A pointer that is the
# working directory adds no second entry for it.
swap90 "$O90/nothing" "$O90/dir" EXTRA_MOUNTS="$W90" SPECS_PATH="$W90/a/specs" DOCS_PATH="$TMP/app"
[[ "$LAUNCH_RC" == 0 && -s "$CAPTURE" ]] && [[ "$(man90 /workspace/specs)" == "$(p_dev_ino "$W90/a/specs")" ]] \
  && [[ "$(man90 /workspace/app)" == "$(p_dev_ino "$TMP/app")" ]] \
  && pass "T90 with nothing swapped the launch goes on, the ids recorded as read by path, each destination once" \
  || fail "T90 nothing swapped ($(said90); specs: $(man90 /workspace/specs | tr '\n' ';') app: $(man90 /workspace/app | tr '\n' ';'))"
# On Colima the ids come from its VM, where a hold on the host proves nothing:
# the VM holds each directory itself (PLAT-11, T66), and the mounted host paths
# are recorded there too. A fake VM runs the program it is handed, with a stat
# that prints GNU's form.
mkdir -p "$TMP/hook90c" "$TMP/hook90s"
cat > "$TMP/hook90s/stat" <<'STAT90'
#!/usr/bin/env bash
n="${4#./}"; if [[ "$n" == . ]]; then f="$(pwd -P)"; else f="$(pwd -P)/$n"; fi
printf '77 %s\n' "$(printf '%s' "$f" | cksum | cut -d' ' -f1)"
STAT90
cat > "$TMP/hook90c/colima" <<COLIMA90
#!/usr/bin/env bash
while [[ \$# -gt 0 && "\$1" != -- ]]; do shift; done; shift
PATH="$TMP/hook90s:\$PATH" "\$@"
COLIMA90
chmod +x "$TMP/hook90c/colima" "$TMP/hook90s/stat"
rm -f "$CAPTURE.manifest"
PATH="$TMP/hook90c:$PATH" FAKE_DOCKER_ENDPOINT="unix://$HOME/.colima/default/docker.sock" EXTRA_MOUNTS="$W90" SPECS_PATH="$W90/specs" \
  launch "$LAUNCHER" "$TMP/app"
[[ "$LAUNCH_RC" == 0 ]] && [[ "$(man90 /workspace/.agent-blocked)" == 77\ * ]] \
  && [[ "$(man90 /workspace/app)" == 77\ * && "$(man90 /workspace/w90)" == 77\ * && "$(man90 /workspace/specs)" == 77\ * ]] \
  && [[ "$(man90 /workspace/w90/p/.ai-containers)" == 77\ * ]] \
  && pass "T90 on Colima the mounted host paths are recorded with the VM's ids, as every other entry (PLAT-11)" \
  || fail "T90 Colima's flow (rc=$LAUNCH_RC; blocked: $(man90 /workspace/.agent-blocked | tr '\n' ';') app: $(man90 /workspace/app | tr '\n' ';') overlay: $(man90 /workspace/w90/p/.ai-containers | tr '\n' ';'))"
rm -rf "$W90" "$O90" "$TMP/ro90" "$TMP/v90" "$TMP/d90" "$TMP/a90" "$TMP/rb90" "$TMP/hook90" "$TMP/hook90c" "$TMP/hook90s"

# ── T76: this launcher itself, where a mount's scan cannot reach it ──────────
# The scan finds a launcher to six levels and not under a pruned name; this
# launcher is added by where it was reached from, so one deeper than that is
# overlaid all the same. And it is one launcher, found once however many routes
# find it: one walk of its links, one warning that it cannot be protected.
mk_engine() {
  mkdir -p "$1" || return 1
  for f in "${AI_CONTAINERS_SHARED_FILES[@]}"; do cp -p "$ENGINE/$f" "$1/$f" || return 1; done
  cp -R "$ENGINE/tools.d" "$1/" || return 1
  [[ ! -d "$ENGINE/services.d" ]] || cp -R "$ENGINE/services.d" "$1/"
}
D76="$TMP/d76"; L76="$D76/a/b/c/d/e/f/.ai-containers"
mk_engine "$L76" && mkdir -p "$D76/w76" && : > "$D76/w76/t" && ln -s "$D76/w76/t" "$L76/lnk76" \
  || { printf 'SCAFFOLD-FAILED: T76 deep\n'; exit 1; }
launch "$L76" "$D76"
[[ "$LAUNCH_RC" == 0 ]] && grep -qxF -- "$L76:/workspace/d76/a/b/c/d/e/f/.ai-containers:ro" <<<"$(mounts)" \
  && pass "T76 this launcher, seven levels below a writable mount root, is read-only there" \
  || fail "T76 deep own launcher (rc=$LAUNCH_RC; got: $(mounts | grep -F /d76/ | tr '\n' ' '))"
[[ "$(grep -cF "WARNING: launcher link $L76/lnk76 leads somewhere the agent can change" "$ERR")" == 1 ]] \
  && pass "T76 a link in this launcher is warned about once" \
  || fail "T76 own link warned $(grep -cF "launcher link $L76/lnk76" "$ERR") times"
rm -rf "$D76"
# Launched from a launcher nested in another: the outer one is read-only, and
# nothing in it is pinned writable.
N76="$TMP/n76"; mk_launcher "$N76" && mk_engine "$N76/.ai-containers/sub/.ai-containers" \
  || { printf 'SCAFFOLD-FAILED: T76 nested\n'; exit 1; }
launch "$N76/.ai-containers/sub/.ai-containers" "$N76"
m76="$(mounts)"
[[ "$LAUNCH_RC" == 0 ]] && grep -qxF -- "$N76/.ai-containers:/workspace/n76/.ai-containers:ro" <<<"$m76" \
  && [[ -z "$(grep -F ':/workspace/n76/.ai-containers' <<<"$m76" | grep -v ':ro$')" ]] \
  && pass "T76 launched from a launcher nested in another, the outer one is read-only, with no writable pin in it" \
  || fail "T76 nested own launcher (rc=$LAUNCH_RC; got: $(grep -F /n76/ <<<"$m76" | tr '\n' ' '))"
rm -rf "$N76"
# One docker cannot be handed: named once. Launched from a directory of its
# own, so the output directories, which sit in the launch directory, can be
# handed over, and nothing is left where later tests launch.
U76="$TMP/u76"; u76="x"$'\xff'
mk_engine "$U76/$u76/.ai-containers" 2>/dev/null || { rm -rf "$U76"; u76="x:"$'\r'"y"; mk_engine "$U76/$u76/.ai-containers"; } \
  || { printf 'SCAFFOLD-FAILED: T76 unrepresentable\n'; exit 1; }
: > "$CAPTURE"
mkdir -p "$TMP/run76" && ( cd "$TMP/run76" && bash "$U76/$u76/.ai-containers/sandbox.sh" restricted "$U76" ) >/dev/null 2>"$ERR" </dev/null; LAUNCH_RC=$?
[[ "$LAUNCH_RC" == 0 && "$(grep -c 'WARNING: cannot protect' "$ERR")" == 1 ]] \
  && pass "T76 this launcher under a name docker cannot be handed is warned about once" \
  || fail "T76 unrepresentable own launcher (rc=$LAUNCH_RC; warned $(grep -c 'WARNING: cannot protect' "$ERR") times)"
rm -rf "$U76" "$TMP/run76"
# One whose script is not named sandbox.sh (a renamed copy) is no launcher to
# the scan, which matches by name; as a mount root it is this launcher still.
R76="$TMP/r76/.ai-containers"; mk_engine "$R76" && mv "$R76/sandbox.sh" "$R76/launch76.sh" \
  || { printf 'SCAFFOLD-FAILED: T76 renamed\n'; exit 1; }
: > "$CAPTURE"
( cd "$R76" && bash ./launch76.sh restricted . ) >/dev/null 2>"$ERR" </dev/null; LAUNCH_RC=$?
[[ "$LAUNCH_RC" == 0 ]] && grep -qF "NOTE: $R76 holds a launcher and stays writable at /workspace/.ai-containers;" "$ERR" \
  && pass "T76 this launcher as a mount root stays writable and says so, its script renamed too" \
  || fail "T76 renamed own launcher as mount root (rc=$LAUNCH_RC; $(grep -E 'NOTE|ERROR' "$ERR" | head -2 | tr '\n' ' '))"
rm -rf "$TMP/r76"
# A .git link inside a launcher another mount exposes lies under that
# launcher's read-only overlay: the agent cannot repoint it, so it is not named.
G76="$TMP/g76"; mk_launcher "$G76/p" && mkdir -p "$G76/p/.ai-containers/sub" "$G76/r" \
  && ln -s "$G76/r" "$G76/p/.ai-containers/sub/.git" || { printf 'SCAFFOLD-FAILED: T76 .git link\n'; exit 1; }
EXTRA_MOUNTS="$G76" launch "$LAUNCHER" "$TMP/app"
[[ "$LAUNCH_RC" == 0 ]] && grep -qxF -- "$G76/p/.ai-containers:/workspace/g76/p/.ai-containers:ro" <<<"$(mounts)" \
  && ! grep -qF "$G76/p/.ai-containers/sub/.git is a symlink" "$ERR" \
  && pass "T76 a .git link under a launcher's read-only overlay is not named" \
  || fail "T76 .git link under an overlay (rc=$LAUNCH_RC; $(grep -F 'sub/.git' "$ERR" | head -1))"
rm -rf "$G76"

# ── T77: what the SANDBOX_LAUNCHER_MAX refusal names ────────────────────────
# A launcher two mounts expose is named once per place, not once per scan that
# found it: the outer mount's scan and the inner one's both find y/p.
X77="$TMP/x77"; mk_launcher "$X77/a" && mk_launcher "$X77/y/p" || { printf 'SCAFFOLD-FAILED: T77\n'; exit 1; }
SANDBOX_LAUNCHER_MAX=1 EXTRA_MOUNTS="$X77 $X77/y" launch "$LAUNCHER" "$TMP/app"
l77="$(awk '/Among them:/ {p = 1; next} p && /^         / {print} p && !/^         / {p = 0}' "$ERR" | sort)"
w77="$(printf '         %s\n' "$X77/a/.ai-containers" "$X77/y/p/.ai-containers" "$X77/y/p/.ai-containers" | sort)"
[[ "$LAUNCH_RC" != 0 && ! -s "$CAPTURE" && "$l77" == "$w77" ]] \
  && pass "T77 past SANDBOX_LAUNCHER_MAX the refusal names each place a launcher is exposed once" \
  || fail "T77 launcher cap listing (rc=$LAUNCH_RC; named: $(tr '\n' '|' <<<"$l77"))"
rm -rf "$X77"

# ── T91: the launcher's exit status for what it does not run ─────────────────
# `sandbox.sh build`, removed, and a command it does not know both say so on
# stderr and exit 1, never 0, and run no container: a caller (runme.sh, a
# script) reads the status, not the words (feature-gaps review GAP-2, the
# whole-file run, batch 7, item 4).
for c91 in build nonsense; do
  : > "$CAPTURE"
  ( cd "$LAUNCHER" && bash ./sandbox.sh "$c91" ) >/dev/null 2>"$ERR" </dev/null; rc91=$?
  if [[ "$c91" == build ]]; then w91='ERROR: "sandbox.sh build" has been removed. Use ./build.sh instead.'; else w91='Usage:'; fi
  [[ "$rc91" == 1 && ! -s "$CAPTURE" ]] && grep -qF -- "$w91" "$ERR" \
    && pass "T91 sandbox.sh $c91 exits 1, says why and runs no container" \
    || fail "T91 sandbox.sh $c91 (rc=$rc91; $(head -2 "$ERR" | tr '\n' ' '))"
done

# ── T92: the case/Windows refusal judges binds below a writable mount, not the mounted host paths (LNCH-30) ─
# GIT-41's refusal is for a read-only overlay, pin or file bind below a writable
# mount root on a filesystem where another spelling, or an 8.3 short name,
# reaches what the bind covers. LNCH-27 put every mounted host path into the
# list it walks, so a pointer inside a writable mount there was refused too,
# though it is a mount root of its own and needs no bind below anything. Here an
# engine copy takes one directory for a Windows filesystem (_win_fs).
W92="$TMP/win92"; L92="$TMP/l92/.ai-containers"
mkdir -p "$W92/data/docs" "$W92/data/notes" "$TMP/l92" && cp -R "$LAUNCHER" "$L92" \
  && awk -v w="$W92" 'index($0, "command=\"${1:-") == 1 { print "_win_fs() { [[ \"$1\" == \"" w "\" || \"$1\" == \"" w "\"/* ]]; }" } { print }' \
       "$LAUNCHER/sandbox.sh" > "$L92/sandbox.sh" && grep -q '^_win_fs() { \[\[ "\$1" == "' "$L92/sandbox.sh" \
  || { printf 'SCAFFOLD-FAILED: T92\n'; exit 1; }
EXTRA_MOUNTS="$W92/data" DOCS_PATH="$W92/data/docs" launch "$L92" "$TMP/app"
[[ "$LAUNCH_RC" == 0 ]] && grep -qxF "$W92/data/docs:/workspace/docs:ro" <<<"$(mounts)" \
  && pass "T92 a :ro pointer inside a writable mount on a Windows filesystem is mounted, not refused" \
  || fail "T92 DOCS_PATH inside a writable Windows mount (rc=$LAUNCH_RC; $(grep -F ERROR "$ERR" | head -1))"
EXTRA_MOUNTS="$W92/data $W92/data/notes" launch "$L92" "$TMP/app"
[[ "$LAUNCH_RC" == 0 ]] && grep -qxF "$W92/data/notes:/workspace/notes:rw" <<<"$(mounts)" \
  && pass "T92 a writable mount inside a writable mount on a Windows filesystem is mounted, not refused" \
  || fail "T92 a nested EXTRA_MOUNTS entry inside a writable Windows mount (rc=$LAUNCH_RC; $(grep -F ERROR "$ERR" | head -1))"
# VAULT_PATH's own mount there is read-only (T94), but the writable mount
# around it reaches the vault, where the agent could make a .obsidian no bind
# could keep read-only: refused, naming that mount and its way out (LNCH-36;
# automated security review of 414e1fd). Nothing is made in the vault.
EXTRA_MOUNTS="$W92/data" VAULT_PATH="$W92/data/notes" launch "$L92" "$TMP/app"
[[ "$LAUNCH_RC" != 0 && ! -s "$CAPTURE" && ! -e "$W92/data/notes/.obsidian" ]] \
  && err_names "the vault $W92/data/notes has no .obsidian, and $W92/data, mounted writable at /workspace/data by EXTRA_MOUNTS" \
  && grep -qF 'end its EXTRA_MOUNTS entry in :ro' "$ERR" \
  && pass "T92 a vault with no .obsidian inside a writable mount on a Windows filesystem is refused" \
  || fail "T92 VAULT_PATH inside a writable Windows mount (rc=$LAUNCH_RC; $(grep -F ERROR "$ERR" | head -1))"
# The control: a launcher planted there still needs a read-only overlay below
# the writable mount, which is refused, so _win_fs took effect.
mk_launcher "$W92/data/proj"
EXTRA_MOUNTS="$W92/data" launch "$L92" "$TMP/app"
[[ "$LAUNCH_RC" != 0 && ! -s "$CAPTURE" ]] && err_names "would be pinned in place (a mount of its own), but $W92/data is on a filesystem where" \
  && pass "T92 an overlay below a writable mount on a Windows filesystem is still refused" \
  || fail "T92 the control overlay (rc=$LAUNCH_RC; $(grep -F ERROR "$ERR" | head -1))"
rm -rf "$W92" "$TMP/l92"

# ── T93: the group's ~/.local/state is not walked for launchers ─────────────────
# The container keeps this group folder across restarts, mounted outside
# /workspace (~/.cache and /var/tmp, the other two, are the group's Docker
# volumes, no host folder). The host never runs a launcher or git from inside a
# group folder (the git scan already skips the group's mounts), and walking it
# cost every launch a pass over its trees, locked read-only any copy of
# ai-containers an agent cloned there, and refused the launch past
# SANDBOX_LAUNCHER_MAX such copies or for a folder there the agent made
# unlistable. Mounted into /workspace (G92) the group's folder is the agent's
# like any mount and is walked; one that is a link out of the group is another
# directory, and is walked too. The group's old host .cache, the bind ~/.cache
# was before its volume, is not mounted at all.
G93="$HOME/.ai-containers/default"
mk_launcher "$G93/.cache/pip/p"; mk_launcher "$G93/.local/state/p"
launch "$LAUNCHER" "$TMP/app"
m93="$(mounts)"
if [[ "$LAUNCH_RC" == 0 && -s "$CAPTURE" ]] \
   && ! grep -aqF -e "$G93/.cache" -e "$G93/.local/state/p" <<<"$m93"; then
  pass "T93 a launcher in the group's ~/.local/state is not overlaid, and its old .cache is not mounted"
else
  fail "T93 launchers in the group's scratch folders (rc=$LAUNCH_RC; mounts: $(grep -aF -e '/.cache' -e '/.local/state/' <<<"$m93" | tr '\n' ' '))"
fi
rm -rf "$G93/.cache/pip" "$G93/.local/state/p"
# Unlistable two ways: 000 (you cannot search it either) and 100 (you can
# search it, so a launch that walked it refused: what is inside can be opened
# by name and cannot be checked).
mkdir -p "$G93/.local/state/locked" "$G93/.local/state/sealed"
chmod 000 "$G93/.local/state/locked"; chmod 100 "$G93/.local/state/sealed"
if ls "$G93/.local/state/locked" >/dev/null 2>&1; then
  # Root lists both, so nothing here is unlistable, and each check below would
  # pass whether the group's cache is walked or not (CI's floor job runs as root).
  printf "NOTE: T93's unlistable folders not run: a mode-000 folder can be listed here (root)\n"
else
  launch "$LAUNCHER" "$TMP/app"
  m93="$(mounts)"
  if [[ "$LAUNCH_RC" == 0 && -s "$CAPTURE" ]] && ! err_names "$G93/.local/state/locked" && ! err_names "$G93/.local/state/sealed" \
     && ! grep -aqF -e "$G93/.local/state/locked" -e "$G93/.local/state/sealed" <<<"$m93"; then
    pass "T93 a folder the agent made unlistable in the group's ~/.local/state does not refuse the launch"
  else
    fail "T93 unlistable folders in the group's ~/.local/state (rc=$LAUNCH_RC; $(grep -aF -e ERROR -e WARNING "$ERR" | head -2 | tr '\n' ' '))"
  fi
  # The group's ~/.local/state mounted into /workspace too (G92) is walked there
  # like any mount: a folder you can search but not list refuses the launch, and
  # one you cannot search either is read-only in both views, /workspace's and
  # ~/.local/state's, each named. Left writable through ~/.local/state, it would
  # be a folder of the mount the agent could fill unchecked.
  EXTRA_MOUNTS="$G93/.local/state" launch "$LAUNCHER" "$TMP/app"
  [[ "$LAUNCH_RC" != 0 && ! -s "$CAPTURE" ]] && err_names "$G93/.local/state/sealed can be searched but not listed by you" \
    && pass "T93 the group's ~/.local/state also in EXTRA_MOUNTS: a folder you can search but not list refuses the launch" \
    || fail "T93 a searchable unlistable folder in the group's ~/.local/state in EXTRA_MOUNTS (rc=$LAUNCH_RC; $(grep -aF ERROR "$ERR" | head -1))"
  chmod 700 "$G93/.local/state/sealed"; rm -rf "$G93/.local/state/sealed"
  EXTRA_MOUNTS="$G93/.local/state" launch "$LAUNCHER" "$TMP/app"
  m93="$(mounts)"
  [[ "$LAUNCH_RC" == 0 ]] && grep -aqxF "$G93/.local/state/locked:/workspace/state/locked:ro" <<<"$m93" \
    && grep -aqxF "$G93/.local/state/locked:/home/tester/.local/state/locked:ro" <<<"$m93" \
    && grep -aqF "launchers; it is mounted read-only at /workspace/state/locked." "$ERR" \
    && grep -aqF "launchers; it is mounted read-only at /home/tester/.local/state/locked." "$ERR" \
    && pass "T93 the group's ~/.local/state also in EXTRA_MOUNTS: an unsearchable folder is read-only in both views, each named" \
    || fail "T93 an unsearchable folder in the group's ~/.local/state in EXTRA_MOUNTS (rc=$LAUNCH_RC; mounts: $(grep -aF locked <<<"$m93" | tr '\n' ' '); $(grep -aF -e ERROR -e 'read-only at' "$ERR" | head -3 | tr '\n' ' '))"
fi
chmod 700 "$G93/.local/state/locked" "$G93/.local/state/sealed" 2>/dev/null; rm -rf "$G93/.local/state/locked" "$G93/.local/state/sealed"
# The control, scope: the rest of the group is walked as before.
printf 'claude-code=ON\n' > "$TMP/conf93"
mk_launcher "$G93/.claude/p"
SANDBOX_CONF="$TMP/conf93" launch "$LAUNCHER" "$TMP/app"
[[ "$LAUNCH_RC" == 0 ]] && grep -aqxF "$G93/.claude/p/.ai-containers:/home/tester/.claude/p/.ai-containers:ro" <<<"$(mounts)" \
  && pass "T93 the skip covers only ~/.local/state, not the rest of the group" \
  || fail "T93 a launcher in the group's ~/.claude (rc=$LAUNCH_RC; mounts: $(mounts | grep -aF '/.claude' | tr '\n' ' '))"
rm -rf "$G93/.claude/p" "$TMP/conf93"
# The control, G92: the group's ~/.local/state mounted into /workspace is the
# agent's like any mount. Overlaid there, and in ~/.local/state too, which
# exposes the same launcher.
mk_launcher "$G93/.local/state/p"
EXTRA_MOUNTS="$G93/.local/state" launch "$LAUNCHER" "$TMP/app"
m93="$(mounts)"
[[ "$LAUNCH_RC" == 0 ]] && grep -aqxF "$G93/.local/state/p/.ai-containers:/workspace/state/p/.ai-containers:ro" <<<"$m93" \
  && grep -aqxF "$G93/.local/state/p/.ai-containers:/home/tester/.local/state/p/.ai-containers:ro" <<<"$m93" \
  && pass "T93 the group's ~/.local/state mounted into /workspace is walked like any mount" \
  || fail "T93 G92 control (rc=$LAUNCH_RC; $(grep -aF ERROR "$ERR" | head -1); mounts: $(grep -aF '/.local/state/p' <<<"$m93" | tr '\n' ' '))"
rm -rf "$G93/.local/state/p"
# A group ~/.local/state that is a link out of the group mounts another
# directory: the skip, which matches the group's own folder by its physical
# path, does not reach it.
mkdir -p "$TMP/elsewhere93"; mk_launcher "$TMP/elsewhere93/p"
rm -rf "$G93/.local/state" && ln -s "$TMP/elsewhere93" "$G93/.local/state" || { printf 'SCAFFOLD-FAILED: T93 link\n'; exit 1; }
launch "$LAUNCHER" "$TMP/app"
[[ "$LAUNCH_RC" == 0 ]] && grep -aqF "WARNING: $G93/.local/state is a link out of the group" "$ERR" \
  && grep -aqxF "$TMP/elsewhere93/p/.ai-containers:/home/tester/.local/state/p/.ai-containers:ro" <<<"$(mounts)" \
  && pass "T93 a group ~/.local/state that links out of the group is walked" \
  || fail "T93 a group ~/.local/state linked out (rc=$LAUNCH_RC; $(grep -aF -e ERROR -e 'link out' "$ERR" | head -2 | tr '\n' ' '); mounts: $(mounts | grep -aF elsewhere93 | tr '\n' ' '))"
rm -f "$G93/.local/state" && mkdir "$G93/.local/state"; rm -rf "$TMP/elsewhere93"
# The launcher that is running is overlaid wherever it lies, the group's
# ~/.local/state included: finding it costs no walk (security review of the skip).
mkdir -p "$G93/.local/state/run93" && cp -R "$LAUNCHER" "$G93/.local/state/run93/.ai-containers" \
  || { printf 'SCAFFOLD-FAILED: T93 launcher copy\n'; exit 1; }
launch "$G93/.local/state/run93/.ai-containers" "$TMP/app"
[[ "$LAUNCH_RC" == 0 ]] && grep -aqxF "$G93/.local/state/run93/.ai-containers:/home/tester/.local/state/run93/.ai-containers:ro" <<<"$(mounts)" \
  && pass "T93 a launcher run from inside the group's ~/.local/state is still overlaid there" \
  || fail "T93 the running launcher in the group's ~/.local/state (rc=$LAUNCH_RC; $(grep -aF ERROR "$ERR" | head -1); mounts: $(mounts | grep -aF run93 | tr '\n' ' '))"
rm -rf "$G93/.local/state/run93"

# ── T94: VAULT_PATH and SPECS_PATH on a Windows filesystem are mounted read-only (LNCH-35) ─
# GIT-41 refuses a launch that needs a read-only bind or a pin below a writable
# mount where Windows looks names up: 8.3 short names and other spellings reach
# what the bind covers. VAULT_PATH and SPECS_PATH have no read-only form, so the
# refusal's ":ro" could not be followed (reported 2026-12-03: a vault on /mnt/d,
# a git repository, Obsidian on Windows). Such a pointer is now mounted
# read-only, with a WARNING, decided before anything is made in it. An engine
# copy takes one directory for a Windows filesystem (_win_fs), as T92's does.
W94="$TMP/win94"; L94="$TMP/l94/.ai-containers"
mkdir -p "$W94/v/notes" "$W94/s" "$W94/plain" "$TMP/l94" && cp -R "$LAUNCHER" "$L94" \
  && awk -v w="$W94" 'index($0, "command=\"${1:-") == 1 { print "_win_fs() { [[ \"$1\" == \"" w "\" || \"$1\" == \"" w "\"/* ]]; }" } { print }' \
       "$LAUNCHER/sandbox.sh" > "$L94/sandbox.sh" && grep -q '^_win_fs() { \[\[ "\$1" == "' "$L94/sandbox.sh" \
  && git -C "$W94/v" init -q && git -C "$W94/s" init -q \
  || { printf 'SCAFFOLD-FAILED: T94\n'; exit 1; }
VAULT_PATH="$W94/v" launch "$L94" "$TMP/app"
[[ "$LAUNCH_RC" == 0 ]] && grep -qxF "$W94/v:/workspace/vault:ro" <<<"$(mounts)" \
  && grep -qF "WARNING: VAULT_PATH ($W94/v) is mounted read-only at /workspace/vault" "$ERR" \
  && ! grep -qF 'ERROR' "$ERR" \
  && pass "T94 a VAULT_PATH repository on a Windows filesystem is mounted read-only, with a WARNING" \
  || fail "T94 VAULT_PATH on a Windows filesystem (rc=$LAUNCH_RC; $(grep -E 'ERROR|WARNING' "$ERR" | head -1); mounts: $(mounts | grep -F /workspace/vault | tr '\n' ' '))"
SPECS_PATH="$W94/s" launch "$L94" "$TMP/app"
[[ "$LAUNCH_RC" == 0 ]] && grep -qxF "$W94/s:/workspace/specs:ro" <<<"$(mounts)" \
  && grep -qF "WARNING: SPECS_PATH ($W94/s) is mounted read-only at /workspace/specs" "$ERR" \
  && pass "T94 a SPECS_PATH repository on a Windows filesystem is mounted read-only, with a WARNING" \
  || fail "T94 SPECS_PATH on a Windows filesystem (rc=$LAUNCH_RC; $(grep -E 'ERROR|WARNING' "$ERR" | head -1))"
# Whatever it holds: the agent could make a .git or .obsidian there in a
# session, which no later launch could protect either.
VAULT_PATH="$W94/plain" launch "$L94" "$TMP/app"
[[ "$LAUNCH_RC" == 0 ]] && grep -qxF "$W94/plain:/workspace/vault:ro" <<<"$(mounts)" \
  && pass "T94 a VAULT_PATH with no repository on a Windows filesystem is read-only too" \
  || fail "T94 plain VAULT_PATH on a Windows filesystem (rc=$LAUNCH_RC; $(grep -E 'ERROR|WARNING' "$ERR" | head -1))"
# Nothing was made in it: the decision comes before the git pass.
[[ ! -e "$W94/v/.git/commondir" && ! -e "$W94/v/.git/config.worktree" && ! -e "$W94/v/.obsidian" ]] \
  && pass "T94 nothing is made in a vault that is mounted read-only, in its .git or as its .obsidian" \
  || fail "T94 made in the read-only vault ($(ls -A "$W94/v" "$W94/v/.git" | tr '\n' ' '))"

# ── T95: GIT-41's refusal names what mounted the directory, and a way out it has (LNCH-35) ─
# It said "Keep the project on a Linux filesystem, or mount it :ro" for every
# mount, and "is mounted read-only" of a .git it pins.
mkdir -p "$W94/proj/src" "$W94/x/p" "$W94/d" && git -C "$W94/proj" init -q && git -C "$W94/d" init -q \
  && mk_launcher "$W94/x/p" || { printf 'SCAFFOLD-FAILED: T95\n'; exit 1; }
launch "$L94" "$W94/proj"
[[ "$LAUNCH_RC" != 0 && ! -s "$CAPTURE" ]] && err_names "/workspace/proj/.git would be pinned in place (a mount of its own), but" \
  && grep -qF "mounted writable at /workspace/proj as the working directory" "$ERR" \
  && grep -qF 'Keep the project on a Linux filesystem' "$ERR" && ! grep -qF ':ro' "$ERR" \
  && pass "T95 the working directory: a pinned .git is named as pinned, and the way out is a Linux filesystem" \
  || fail "T95 the working directory's message ($(grep -A7 ERROR "$ERR" | tr '\n' ' '))"
EXTRA_MOUNTS="$W94/x" launch "$L94" "$TMP/app"
[[ "$LAUNCH_RC" != 0 && ! -s "$CAPTURE" ]] && err_names "/workspace/x/p would be pinned in place (a mount of its own), but" \
  && grep -qF "mounted writable at /workspace/x by EXTRA_MOUNTS" "$ERR" \
  && grep -qF 'end its EXTRA_MOUNTS entry in :ro' "$ERR" \
  && pass "T95 an EXTRA_MOUNTS entry: the way out is :ro on that entry" \
  || fail "T95 the EXTRA_MOUNTS message ($(grep -A7 ERROR "$ERR" | tr '\n' ' '))"
DOCS_PATH="$W94/d:rw" launch "$L94" "$TMP/app"
[[ "$LAUNCH_RC" != 0 && ! -s "$CAPTURE" ]] && grep -qF "mounted writable at /workspace/docs by DOCS_PATH" "$ERR" \
  && grep -qF 'drop the :rw from DOCS_PATH' "$ERR" \
  && pass "T95 DOCS_PATH given :rw: the way out is dropping the :rw" \
  || fail "T95 the DOCS_PATH message ($(grep -A7 ERROR "$ERR" | tr '\n' ' '))"
mkdir -p "$HOME/.ai-containers"; cp -p "$HOME/.ai-containers/repos.conf" "$TMP/repos95.bak" 2>/dev/null
printf 'r95|path|%s|2026-12-03|2026-12-03|bind\n' "$W94/d" >> "$HOME/.ai-containers/repos.conf"
REPOS="r95:rw" launch "$L94" "$TMP/app"
[[ "$LAUNCH_RC" != 0 && ! -s "$CAPTURE" ]] && grep -qF "mounted writable at /workspace/r95 by REPOS" "$ERR" \
  && grep -qF 'attach it :ro in REPOS' "$ERR" \
  && pass "T95 a REPOS bind: the way out is attaching it :ro" \
  || fail "T95 the REPOS message ($(grep -A7 ERROR "$ERR" | tr '\n' ' '))"
if [[ -f "$TMP/repos95.bak" ]]; then mv "$TMP/repos95.bak" "$HOME/.ai-containers/repos.conf"; else rm -f "$HOME/.ai-containers/repos.conf"; fi
# The vault as the working directory is judged as the working directory.
VAULT_PATH="$W94/v" launch "$L94" "$W94/v"
[[ "$LAUNCH_RC" != 0 && ! -s "$CAPTURE" ]] && grep -qF "mounted writable at /workspace/v as the working directory" "$ERR" \
  && pass "T95 a vault that is the working directory on a Windows filesystem is refused as the working directory" \
  || fail "T95 the vault as working directory (rc=$LAUNCH_RC; $(grep -A7 ERROR "$ERR" | tr '\n' ' '))"
# The mount named is the one whose view holds the bind: the working directory
# inside a writable EXTRA_MOUNTS entry is exposed by both.
mkdir -p "$W94/data/proj" && git -C "$W94/data/proj" init -q || { printf 'SCAFFOLD-FAILED: T95 nested\n'; exit 1; }
EXTRA_MOUNTS="$W94/data" launch "$L94" "$W94/data/proj"
d95="$(grep -m1 -oE '^ERROR: /workspace/[^ ]+ would be' "$ERR" | sed 's/^ERROR: //; s/ would be$//')"
m95="$(grep -m1 -oE 'is mounted writable at /workspace/[^ ]+ ' "$ERR" | sed 's/^is mounted writable at //; s/ $//')"
[[ "$LAUNCH_RC" != 0 && ! -s "$CAPTURE" && -n "$d95" && -n "$m95" && "$d95" == "$m95"/* ]] \
  && pass "T95 the mount named is the one whose view holds the bind ($d95 in $m95)" \
  || fail "T95 the mount named for a bind two mounts expose (bind: $d95; mount: $m95)"
rm -rf "$W94" "$TMP/l94"

# ── T96: the vault's .obsidian is read-only unless the vault is the working directory (LNCH-36) ─
# Obsidian runs the plugins in <vault>/.obsidian/plugins, unsandboxed, with the
# user's rights, the ones community-plugins.json names, with the settings
# beside them: written from the container, they ran on the host.
V96="$TMP/v96"; mkdir -p "$V96/.obsidian/plugins/p" "$V96/notes" || { printf 'SCAFFOLD-FAILED: T96\n'; exit 1; }
VAULT_PATH="$V96" launch "$LAUNCHER" "$TMP/app"
m96="$(mounts)"
[[ "$LAUNCH_RC" == 0 ]] && grep -qxF "$V96:/workspace/vault:rw" <<<"$m96" \
  && grep -qxF "$V96/.obsidian:/workspace/vault/.obsidian:ro" <<<"$m96" \
  && grep -qF 'READ-ONLY: /workspace/vault/.obsidian' "$ERR" \
  && pass "T96 the vault is writable and its .obsidian read-only" \
  || fail "T96 .obsidian in a writable vault (rc=$LAUNCH_RC; $(grep -E 'ERROR|WARNING' "$ERR" | head -1); mounts: $(grep -F /workspace/vault <<<"$m96" | tr '\n' ' '))"
V96b="$TMP/v96b"; mkdir -p "$V96b/notes"
VAULT_PATH="$V96b" launch "$LAUNCHER" "$TMP/app"
[[ "$LAUNCH_RC" == 0 && -d "$V96b/.obsidian" && ! -L "$V96b/.obsidian" ]] \
  && grep -qxF "$V96b/.obsidian:/workspace/vault/.obsidian:ro" <<<"$(mounts)" \
  && pass "T96 a vault with no .obsidian gets one, read-only, so the agent cannot plant it" \
  || fail "T96 a vault with no .obsidian (rc=$LAUNCH_RC; made: $([[ -d "$V96b/.obsidian" ]] && echo yes || echo no))"
VAULT_PATH="$V96" launch "$LAUNCHER" "$V96"
[[ "$LAUNCH_RC" == 0 ]] && ! grep -qF '.obsidian:' <<<"$(mounts)" && ! grep -qF 'is mounted read-only at /workspace/vault' "$ERR" \
  && pass "T96 a vault that is the working directory keeps .obsidian writable" \
  || fail "T96 the vault as working directory (rc=$LAUNCH_RC; mounts: $(mounts | grep -F .obsidian | tr '\n' ' '))"
# An @repo working directory whose bind source is the vault is the vault too;
# the same repo attached otherwise is not, and the overlay lands in its view.
mkdir -p "$HOME/.ai-containers"; cp -p "$HOME/.ai-containers/repos.conf" "$TMP/repos96.bak" 2>/dev/null
printf 'r96|path|%s|2026-12-03|2026-12-03|bind\n' "$V96" >> "$HOME/.ai-containers/repos.conf"
VAULT_PATH="$V96" launch "$LAUNCHER" "@r96"
[[ "$LAUNCH_RC" == 0 ]] && grep -qxF "$V96:/workspace/r96:rw" <<<"$(mounts)" && ! grep -qF '.obsidian:' <<<"$(mounts)" \
  && pass "T96 an @repo working directory that is the vault keeps .obsidian writable" \
  || fail "T96 @repo working directory (rc=$LAUNCH_RC; $(grep -E 'ERROR' "$ERR" | head -1); mounts: $(mounts | grep -F -e r96 -e .obsidian | tr '\n' ' '))"
VAULT_PATH="$V96" REPOS="r96:rw" launch "$LAUNCHER" "$TMP/app"
[[ "$LAUNCH_RC" == 0 ]] && grep -qxF "$V96/.obsidian:/workspace/r96/.obsidian:ro" <<<"$(mounts)" \
  && pass "T96 a vault reached through a writable REPOS bind gets the overlay there" \
  || fail "T96 the vault as a REPOS bind (rc=$LAUNCH_RC; $(grep -E 'ERROR' "$ERR" | head -1); mounts: $(mounts | grep -F .obsidian | tr '\n' ' '))"
if [[ -f "$TMP/repos96.bak" ]]; then mv "$TMP/repos96.bak" "$HOME/.ai-containers/repos.conf"; else rm -f "$HOME/.ai-containers/repos.conf"; fi
# A writable mount inside .obsidian is named.
EXTRA_MOUNTS="$V96/.obsidian/plugins" VAULT_PATH="$V96" launch "$LAUNCHER" "$TMP/app"
[[ "$LAUNCH_RC" == 0 ]] && grep -qF "NOTE: $V96/.obsidian/plugins, the vault's .obsidian or part of it, is mounted writable at /workspace/plugins" "$ERR" \
  && pass "T96 a writable mount inside .obsidian is named in a NOTE" \
  || fail "T96 a writable mount inside .obsidian (rc=$LAUNCH_RC; $(grep -E 'ERROR|NOTE' "$ERR" | head -2 | tr '\n' ' '))"
# One you cannot list cannot be checked: the vault is read-only.
if [[ "$(id -u)" != 0 ]]; then
  V96e="$TMP/v96e"; mkdir -p "$V96e/notes" "$V96e/.obsidian" && chmod 000 "$V96e/.obsidian"
  VAULT_PATH="$V96e" launch "$LAUNCHER" "$TMP/app"
  [[ "$LAUNCH_RC" == 0 ]] && grep -qxF "$V96e:/workspace/vault:ro" <<<"$(mounts)" \
    && grep -qF "WARNING: VAULT_PATH ($V96e) is mounted read-only at /workspace/vault" "$ERR" \
    && pass "T96 a vault whose .obsidian you cannot list is mounted read-only" \
    || fail "T96 an unlistable .obsidian (rc=$LAUNCH_RC; $(grep -E 'ERROR|WARNING' "$ERR" | head -1))"
  chmod 700 "$V96e/.obsidian"
else
  printf 'NOTE: T96 unlistable .obsidian not run: root lists anything\n'
fi
# A file of it with a second name elsewhere in the vault is written through
# that name: refused, as for git's files (GIT-31).
V96f="$TMP/v96f"; mkdir -p "$V96f/notes" "$V96f/.obsidian/plugins/p" && : > "$V96f/.obsidian/plugins/p/main.js" \
  && ln "$V96f/.obsidian/plugins/p/main.js" "$V96f/notes/x.js" || { printf 'SCAFFOLD-FAILED: T96 hard link\n'; exit 1; }
VAULT_PATH="$V96f" launch "$LAUNCHER" "$TMP/app"
[[ "$LAUNCH_RC" != 0 && ! -s "$CAPTURE" ]] && err_names "in the vault's .obsidian, has more than one hard link" \
  && pass "T96 a hard link out of .obsidian refuses the launch" \
  || fail "T96 a hard link out of .obsidian (rc=$LAUNCH_RC; $(grep -E 'ERROR' "$ERR" | head -1))"
# A link in it that leads into the writable vault is named, as a launcher's is.
V96g="$TMP/v96g"; mkdir -p "$V96g/notes" "$V96g/.obsidian/plugins/p" && : > "$V96g/notes/x.js" \
  && ln -s ../../../notes/x.js "$V96g/.obsidian/plugins/p/main.js" || { printf 'SCAFFOLD-FAILED: T96 symlink\n'; exit 1; }
VAULT_PATH="$V96g" launch "$LAUNCHER" "$TMP/app"
[[ "$LAUNCH_RC" == 0 ]] && grep -qF "WARNING: Obsidian link $V96g/.obsidian/plugins/p/main.js leads somewhere the agent can change" "$ERR" \
  && pass "T96 a link in .obsidian that leads into the writable vault is named" \
  || fail "T96 a link out of .obsidian (rc=$LAUNCH_RC; $(grep -E 'ERROR|WARNING' "$ERR" | head -2 | tr '\n' ' '))"
mkdir -p "$TMP/e96/v/notes"
EXTRA_MOUNTS="$TMP/e96" VAULT_PATH="$TMP/e96/v" launch "$LAUNCHER" "$TMP/app"
[[ "$LAUNCH_RC" == 0 ]] && grep -qxF "$TMP/e96/v/.obsidian:/workspace/e96/v/.obsidian:ro" <<<"$(mounts)" \
  && grep -qxF "$TMP/e96/v/.obsidian:/workspace/vault/.obsidian:ro" <<<"$(mounts)" \
  && pass "T96 .obsidian is read-only in every writable mount that exposes the vault" \
  || fail "T96 the vault inside a writable EXTRA_MOUNTS (rc=$LAUNCH_RC; mounts: $(mounts | grep -F .obsidian | tr '\n' ' '))"
# A linked .obsidian refuses the launch, wherever it leads: judging where it
# leads without an overlay there failed open three reviews running (the user's
# choice). The vault as the working directory keeps it, as it keeps .obsidian
# writable.
V96c="$TMP/v96c"; mkdir -p "$V96c/notes" "$TMP/conf96" && ln -s "$TMP/conf96" "$V96c/.obsidian"
VAULT_PATH="$V96c" launch "$LAUNCHER" "$TMP/app"
[[ "$LAUNCH_RC" != 0 && ! -s "$CAPTURE" ]] && err_names "the vault's .obsidian ($V96c/.obsidian) is a link. Obsidian runs the plugins where it" \
  && pass "T96 a linked .obsidian refuses the launch" \
  || fail "T96 a linked .obsidian (rc=$LAUNCH_RC; $(grep -E 'ERROR|WARNING' "$ERR" | head -1))"
VAULT_PATH="$V96c" launch "$LAUNCHER" "$V96c"
[[ "$LAUNCH_RC" == 0 ]] && ! grep -qF '.obsidian:' <<<"$(mounts)" \
  && pass "T96 a vault that is the working directory keeps a linked .obsidian" \
  || fail "T96 a linked .obsidian, the vault the working directory (rc=$LAUNCH_RC; $(grep -E 'ERROR' "$ERR" | head -1))"
mkfifo "$V96/.obsidian/plugins/p/main.js" || { printf 'SCAFFOLD-FAILED: T96 fifo\n'; exit 1; }
VAULT_PATH="$V96" launch "$LAUNCHER" "$TMP/app"
[[ "$LAUNCH_RC" != 0 && ! -s "$CAPTURE" ]] && err_names "$V96/.obsidian/plugins/p/main.js is a FIFO or device inside what this launch binds read-only" \
  && pass "T96 a FIFO in .obsidian refuses the launch, as one under any read-only overlay does" \
  || fail "T96 a FIFO in .obsidian (rc=$LAUNCH_RC; $(grep -E 'ERROR' "$ERR" | head -1))"
# The vault as the working directory: VAULT_PATH points there, with no second
# mount, so a vault folder named "vault" is no name clash (final review of 414e1fd).
mkdir -p "$TMP/x96/vault/notes"
VAULT_PATH="$TMP/x96/vault" launch "$LAUNCHER" "$TMP/x96/vault"
[[ "$LAUNCH_RC" == 0 ]] && grep -qx "VAULT_PATH=/workspace/vault" "$CAPTURE" \
  && [[ "$(grep -cF ':/workspace/vault:' <<<"$(mounts)")" == 1 ]] && grep -qxF "$TMP/x96/vault:/workspace/vault:rw" <<<"$(mounts)" \
  && pass "T96 a vault folder named vault that is the working directory launches, mounted once" \
  || fail "T96 a vault named vault as working directory (rc=$LAUNCH_RC; $(grep -E 'ERROR' "$ERR" | head -1); mounts: $(mounts | grep -F /workspace/vault | tr '\n' ' '))"
# A volume-backed @repo working directory is a copy: the vault itself, writable
# through another mount, still gets the overlay there.
V96h="$TMP/e96h/v"; mkdir -p "$V96h/notes" "$V96h/.obsidian"
cp -p "$HOME/.ai-containers/repos.conf" "$TMP/repos96h.bak" 2>/dev/null
printf 'r96h|path|%s|2026-12-03|2026-12-03|volume\n' "$V96h" >> "$HOME/.ai-containers/repos.conf"
docker volume create --label ai-containers.repo=r96h --label ai-containers.type=path --label "ai-containers.source=$V96h" ai-containers-repo-r96h >/dev/null \
  || { printf 'SCAFFOLD-FAILED: T96 volume\n'; exit 1; }
EXTRA_MOUNTS="$TMP/e96h" VAULT_PATH="$V96h" launch "$LAUNCHER" "@r96h"
[[ "$LAUNCH_RC" == 0 ]] && grep -qxF "$V96h/.obsidian:/workspace/e96h/v/.obsidian:ro" <<<"$(mounts)" \
  && pass "T96 a volume-backed @repo working directory is not the vault: the vault's .obsidian is still read-only" \
  || fail "T96 volume-backed @repo (rc=$LAUNCH_RC; $(grep -E 'ERROR' "$ERR" | head -1); mounts: $(mounts | grep -F .obsidian | tr '\n' ' '))"
if [[ -f "$TMP/repos96h.bak" ]]; then mv "$TMP/repos96h.bak" "$HOME/.ai-containers/repos.conf"; else rm -f "$HOME/.ai-containers/repos.conf"; fi
# Made a link after run_container looked: refused, not passed over.
V96i="$TMP/v96i"; mkdir -p "$V96i/notes" "$V96i/.obsidian"
FAKE_RELINK="$V96i/.obsidian|$V96i/notes" VAULT_PATH="$V96i" launch "$LAUNCHER" "$TMP/app"
[[ "$LAUNCH_RC" != 0 && ! -s "$CAPTURE" ]] && err_names "the vault's .obsidian ($V96i/.obsidian) is no longer a directory you can enter" \
  && pass "T96 a .obsidian made a link while the launch looked refuses it" \
  || fail "T96 .obsidian swapped for a link (rc=$LAUNCH_RC; $(grep -E 'ERROR' "$ERR" | head -1))"
# One that is no directory, the vault writable through another mount: refused.
mkdir -p "$TMP/e96j/v/notes" && : > "$TMP/e96j/v/.obsidian"
EXTRA_MOUNTS="$TMP/e96j" VAULT_PATH="$TMP/e96j/v" launch "$LAUNCHER" "$TMP/app"
[[ "$LAUNCH_RC" != 0 && ! -s "$CAPTURE" ]] && err_names "the vault's .obsidian ($TMP/e96j/v/.obsidian) is not a directory, and $TMP/e96j," \
  && pass "T96 a .obsidian that is no directory, the vault writable through another mount, refuses the launch" \
  || fail "T96 a file .obsidian with the vault writable elsewhere (rc=$LAUNCH_RC; $(grep -E 'ERROR' "$ERR" | head -1))"
# A plugin's node_modules, which pnpm fills with hard links, is not judged.
V96k="$TMP/v96k"; mkdir -p "$V96k/notes" "$V96k/.obsidian/plugins/p/node_modules" "$TMP/store96" && : > "$TMP/store96/a.js" \
  && ln "$TMP/store96/a.js" "$V96k/.obsidian/plugins/p/node_modules/a.js" || { printf 'SCAFFOLD-FAILED: T96 pnpm\n'; exit 1; }
VAULT_PATH="$V96k" launch "$LAUNCHER" "$TMP/app"
[[ "$LAUNCH_RC" == 0 ]] && grep -qxF "$V96k/.obsidian:/workspace/vault/.obsidian:ro" <<<"$(mounts)" \
  && pass "T96 hard links in a plugin's node_modules do not refuse the launch" \
  || fail "T96 pnpm hard links in node_modules (rc=$LAUNCH_RC; $(grep -E 'ERROR' "$ERR" | head -1))"
# Only a plugin's own node_modules is passed over: a plugin whose id is
# node_modules is a plugin (automated security review of 39541d1).
V96l="$TMP/v96l"; mkdir -p "$V96l/notes" "$V96l/.obsidian/plugins/node_modules" && : > "$V96l/notes/x.js" \
  && ln "$V96l/notes/x.js" "$V96l/.obsidian/plugins/node_modules/main.js" || { printf 'SCAFFOLD-FAILED: T96 id\n'; exit 1; }
VAULT_PATH="$V96l" launch "$LAUNCHER" "$TMP/app"
[[ "$LAUNCH_RC" != 0 && ! -s "$CAPTURE" ]] && err_names "$V96l/.obsidian/plugins/node_modules/main.js, in the vault's .obsidian, has more than one hard link" \
  && pass "T96 a plugin whose id is node_modules is checked for hard links" \
  || fail "T96 a plugin named node_modules (rc=$LAUNCH_RC; $(grep -E 'ERROR' "$ERR" | head -1))"
# .obsidian's own .git is the git scan's to judge: its hard links (a clone
# from a local path) do not refuse the launch (review of 5297f26).
V96q="$TMP/v96q"; mkdir -p "$V96q/notes" "$V96q/.obsidian/.git/objects" "$TMP/store96q" && : > "$TMP/store96q/o" \
  && ln "$TMP/store96q/o" "$V96q/.obsidian/.git/objects/o" || { printf 'SCAFFOLD-FAILED: T96 .git\n'; exit 1; }
VAULT_PATH="$V96q" launch "$LAUNCHER" "$TMP/app"
[[ "$LAUNCH_RC" == 0 ]] && grep -qxF "$V96q/.obsidian:/workspace/vault/.obsidian:ro" <<<"$(mounts)" \
  && pass "T96 hard links in .obsidian's own .git do not refuse the launch" \
  || fail "T96 hard links in .obsidian/.git (rc=$LAUNCH_RC; $(grep -E 'ERROR' "$ERR" | head -1))"
# The link walk passes over only what is inside a plugin's own folder: a
# plugin whose id is vendor is walked (review of 5297f26).
V96p="$TMP/v96p"; mkdir -p "$V96p/notes" "$V96p/.obsidian/plugins/vendor" && : > "$V96p/notes/x.js" \
  && ln -s ../../../notes/x.js "$V96p/.obsidian/plugins/vendor/main.js" || { printf 'SCAFFOLD-FAILED: T96 vendor\n'; exit 1; }
VAULT_PATH="$V96p" launch "$LAUNCHER" "$TMP/app"
[[ "$LAUNCH_RC" == 0 ]] && grep -qF "WARNING: Obsidian link $V96p/.obsidian/plugins/vendor/main.js leads somewhere the agent can change" "$ERR" \
  && pass "T96 a link in a plugin whose id is vendor is named" \
  || fail "T96 a link in a plugin named vendor (rc=$LAUNCH_RC; $(grep -E 'ERROR|WARNING' "$ERR" | head -2 | tr '\n' ' '))"
rm -rf "$V96" "$V96b" "$V96c" "$TMP/v96e" "$V96f" "$V96g" "$TMP/e96" "$TMP/conf96" \
       "$TMP/x96" "$TMP/e96h" "$V96i" "$TMP/e96j" "$V96k" "$TMP/store96" \
       "$V96l" "$V96p" "$V96q" "$TMP/store96q"

# ── T97: where a directory ignores case and its kernel does not, the same (LNCH-35) ─
# A share of a host that ignores case: another spelling of a name there is a
# name of its own no bind covers (GIT-41's case branch). An engine copy takes
# one directory for such a share (_ci_alias_fs, _ci_name), as T92's takes one
# for a Windows filesystem: casefold tmpfs, which tests it for real, needs a
# kernel CI's runner does not have.
# Linux only, as the launcher's own check is (_ci_dir_aliases): where a Mac's
# directory ignores case, so does its kernel.
if [[ "$OSTYPE" == linux* ]]; then
C97="$TMP/ci97"; L97="$TMP/l97/.ai-containers"
mkdir -p "$C97/v/notes" "$C97/s" "$TMP/l97" && cp -R "$LAUNCHER" "$L97" \
  && awk -v w="$C97" 'index($0, "command=\"${1:-") == 1 {
         print "_ci_alias_fs() { [[ \"$1\" == \"" w "\" || \"$1\" == \"" w "\"/* ]]; }"
         print "_ci_name() { [[ \"$1\" == \"" w "\" || \"$1\" == \"" w "\"/* ]]; }" } { print }' \
       "$LAUNCHER/sandbox.sh" > "$L97/sandbox.sh" && grep -q '^_ci_alias_fs() { \[\[ "\$1" == "' "$L97/sandbox.sh" \
  && git -C "$C97/s" init -q || { printf 'SCAFFOLD-FAILED: T97\n'; exit 1; }
VAULT_PATH="$C97/v" SPECS_PATH="$C97/s" launch "$L97" "$TMP/app"
m97="$(mounts)"
[[ "$LAUNCH_RC" == 0 ]] && grep -qxF "$C97/v:/workspace/vault:ro" <<<"$m97" && grep -qxF "$C97/s:/workspace/specs:ro" <<<"$m97" \
  && grep -qF "WARNING: VAULT_PATH ($C97/v) is mounted read-only at /workspace/vault" "$ERR" \
  && grep -qF 'it ignores case and its kernel does not' "$ERR" && [[ ! -e "$C97/v/.obsidian" ]] \
  && pass "T97 VAULT_PATH and SPECS_PATH where case is ignored and the kernel does not are mounted read-only" \
  || fail "T97 pointers on a case-aliasing share (rc=$LAUNCH_RC; $(grep -E 'ERROR|WARNING' "$ERR" | head -2 | tr '\n' ' '); mounts: $(grep -F -e /workspace/vault -e /workspace/specs <<<"$m97" | tr '\n' ' '))"
rm -rf "$C97" "$TMP/l97"
else
  printf 'NOTE: T97 the case-aliasing share check not run: only a Linux kernel makes such a share\n'
fi
# _ci_dir_aliases judges a name that is no link: _ci_name takes no link for
# another spelling, so a link first at the top (.claude before .git) made it
# answer no, and GIT-41 refused instead (final review of 414e1fd).
o97="$(
  for fn in _ci_dir_aliases _case_flip _u8_locale; do eval "$(awk "/^$fn\\(\\) \\{/,/^}\$/" "$LAUNCHER/sandbox.sh")"; done
  _ci_name() { printf '%s ' "$2"; [[ ! -L "$1/$2" ]]; }
  _ci_alias_fs() { return 0; }
  OSTYPE=linux-gnu
  d="$TMP/d97"; mkdir -p "$d/.git" && ln -s "$d/.git" "$d/.claude" || exit 1
  if _ci_dir_aliases "$d"; then printf 'yes'; else printf 'no'; fi
)"
[[ "$o97" == ".git yes" ]] \
  && pass "T97 a link at the top is passed over when judging whether a directory ignores case" \
  || fail "T97 _ci_dir_aliases with a link first (got: $o97)"
rm -rf "$TMP/d97"

# ── T98: the plugins a vault's .obsidian holds are named, each once (LNCH-36) ─
# Read-only freezes what is there, and a session before the protection could
# have planted a plugin. Obsidian runs, on the host, every plugin
# community-plugins.json enables, from the folder in plugins/ whose
# manifest.json has its id, so each enabled id and each folder there is named
# once, recorded in git-reported.conf as git's first protection is: what is
# added later, through a mount that still leaves it writable, is named by the
# next launch.
R98="$HOME/.ai-containers/git-reported.conf"
obs98() { grep -aF "NOTE: the vault's .obsidian ($1/.obsidian) holds community plugins no launch has named before." "$ERR" >/dev/null; }
V98="$TMP/v98"; mkdir -p "$V98/notes" "$V98/.obsidian/plugins/alpha" && printf '[\n  "alpha",\n  "beta"\n]' > "$V98/.obsidian/community-plugins.json" \
  || { printf 'SCAFFOLD-FAILED: T98\n'; exit 1; }
VAULT_PATH="$V98" launch "$LAUNCHER" "$TMP/app"
[[ "$LAUNCH_RC" == 0 ]] && obs98 "$V98" && grep -aqxF '        enabled: alpha, beta' "$ERR" \
  && grep -aqxF '        folders in plugins/: alpha' "$ERR" \
  && grep -aqF "grep -H '\"id\"' $V98/.obsidian/plugins/*/manifest.json | cat -v" "$ERR" \
  && grep -aqF "cat -v $V98/.obsidian/community-plugins.json" "$ERR" && grep -aqF "ls -la $V98/.obsidian/plugins | cat -v" "$ERR" \
  && grep -aqF "before you next open the vault in Obsidian, which runs them" "$ERR" \
  && grep -aqF " obsidian-id=beta:$V98/.obsidian" "$R98" && grep -aqF " obsidian-dir=alpha:$V98/.obsidian" "$R98" \
  && [[ -z "$(grep -aE ' obsidian-(id|dir)=' "$R98" | grep -av '^obs ')" ]] \
  && pass "T98 the enabled plugins and the plugin folders are named, and recorded" \
  || fail "T98 first naming (rc=$LAUNCH_RC; $(grep -aE 'ERROR|NOTE: the vault|enabled:|folders in' "$ERR" | head -3 | tr '\n' ' '); record: $(grep -aF obsidian- "$R98" 2>/dev/null | tr '\n' ' '))"
VAULT_PATH="$V98" launch "$LAUNCHER" "$TMP/app"
[[ "$LAUNCH_RC" == 0 ]] && ! obs98 "$V98" \
  && pass "T98 a later launch does not name them again" \
  || fail "T98 named again (rc=$LAUNCH_RC; $(grep -aE 'ERROR|NOTE: the vault' "$ERR" | head -1))"
# One enabled later, and a folder planted later: each named, alone.
printf '["alpha","beta","gamma"]' > "$V98/.obsidian/community-plugins.json" && mkdir "$V98/.obsidian/plugins/zz"
VAULT_PATH="$V98" launch "$LAUNCHER" "$TMP/app"
[[ "$LAUNCH_RC" == 0 ]] && obs98 "$V98" && grep -aqxF '        enabled: gamma' "$ERR" && grep -aqxF '        folders in plugins/: zz' "$ERR" \
  && pass "T98 an id enabled later and a folder added later are named by the next launch, alone" \
  || fail "T98 added later (rc=$LAUNCH_RC; $(grep -aE 'NOTE: the vault|enabled:|folders in' "$ERR" | head -3 | tr '\n' ' '))"
# A folder removed, then put back, is another folder: named again (review of
# b1c251d: by name alone, a plugin the user removed came back unnamed). The old
# one is moved aside, so the new one cannot get its inode back.
mv "$V98/.obsidian/plugins/zz" "$TMP/zz98-old" && mkdir "$V98/.obsidian/plugins/zz"
VAULT_PATH="$V98" launch "$LAUNCHER" "$TMP/app"
[[ "$LAUNCH_RC" == 0 ]] && obs98 "$V98" && grep -aqxF '        folders in plugins/: zz' "$ERR" && ! grep -aqF 'enabled:' "$ERR" \
  && pass "T98 a plugin folder removed and put back is named again" \
  || fail "T98 a folder put back (rc=$LAUNCH_RC; $(grep -aE 'NOTE: the vault|enabled:|folders in' "$ERR" | head -3 | tr '\n' ' '))"
# A folder named -, which GNU stat takes for its standard input even after --
# (review of 336540b): its own identity, so put back it is named again.
mkdir -- "$V98/.obsidian/plugins/-"
VAULT_PATH="$V98" launch "$LAUNCHER" "$TMP/app"
c98=0; [[ "$LAUNCH_RC" == 0 ]] && grep -aqxF '        folders in plugins/: -' "$ERR" && c98=1
mv -- "$V98/.obsidian/plugins/-" "$TMP/dash98-old" && mkdir -- "$V98/.obsidian/plugins/-"
VAULT_PATH="$V98" launch "$LAUNCHER" "$TMP/app"
[[ "$c98" == 1 && "$LAUNCH_RC" == 0 ]] && grep -aqxF '        folders in plugins/: -' "$ERR" \
  && pass "T98 a folder named - is named, and named again when put back" \
  || fail "T98 a folder named - (first: $c98; rc=$LAUNCH_RC; $(grep -aE 'folders in' "$ERR" | head -1))"
# Where the locale writes a decimal comma (de_DE) and LC_ALL is not exported, a
# function's local LC_ALL=C does not reach stat, and no identity was read as
# one: nothing was recorded (review of 336540b). A stat that writes the comma
# unless LC_ALL=C reaches it stands in for that locale, which a runner may not
# have.
mkdir -p "$TMP/comma98" && cat > "$TMP/comma98/stat" <<STAT98_EOF
#!/usr/bin/env bash
# pipefail: stat's own status, by which the launcher tells GNU's from BSD's.
set -o pipefail
if [[ "\${LC_ALL:-}" == C ]]; then exec $(command -v stat) "\$@"; fi
$(command -v stat) "\$@" | sed -E 's/ ([0-9]+)\.([0-9]{9})( |\$)/ \1,\2\3/'
STAT98_EOF
chmod +x "$TMP/comma98/stat"
V98c="$TMP/v98c"; mkdir -p "$V98c/notes" "$V98c/.obsidian/plugins/kappa" && printf '["kappa"]' > "$V98c/.obsidian/community-plugins.json"
lc98="${LC_ALL-}"; unset LC_ALL
PATH="$TMP/comma98:$PATH" VAULT_PATH="$V98c" launch "$LAUNCHER" "$TMP/app"
c98=0; [[ "$LAUNCH_RC" == 0 ]] && obs98 "$V98c" && grep -aqE "^obs [0-9]+ [0-9.]+ obsidian-dir=kappa:$V98c/" "$R98" \
  && grep -aqE "^obs [0-9]+ [0-9.]+ obsidian-id=kappa:$V98c/" "$R98" && c98=1
PATH="$TMP/comma98:$PATH" VAULT_PATH="$V98c" launch "$LAUNCHER" "$TMP/app"
if [[ -n "$lc98" ]]; then export LC_ALL="$lc98"; fi
# No NOTE of either kind: an id whose identity could not be read is "named at
# every launch" (re-review of e64f7f1).
[[ "$c98" == 1 && "$LAUNCH_RC" == 0 ]] && ! grep -aqF "NOTE: the vault's .obsidian ($V98c/.obsidian)" "$ERR" \
  && pass "T98 names are recorded where the locale writes a decimal comma" \
  || fail "T98 a decimal-comma locale (first: $c98; rc=$LAUNCH_RC; $(grep -aE 'NOTE: the vault|cannot be recorded' "$ERR" | head -2 | tr '\n' ' '); record: $(grep -aF ":$V98c/" "$R98" | head -2 | tr '\n' ' '))"
# Made again, it is another .obsidian, whatever it holds. The old one is moved
# aside, not removed, so the new one cannot get its inode back.
mv "$V98/.obsidian" "$TMP/obs98-old" && mkdir -p "$V98/.obsidian" && printf '["alpha"]' > "$V98/.obsidian/community-plugins.json"
VAULT_PATH="$V98" launch "$LAUNCHER" "$TMP/app"
[[ "$LAUNCH_RC" == 0 ]] && obs98 "$V98" && grep -aqxF '        enabled: alpha' "$ERR" \
  && pass "T98 a .obsidian made again is named again" \
  || fail "T98 .obsidian made again (rc=$LAUNCH_RC; $(grep -aE 'ERROR|NOTE: the vault' "$ERR" | head -1))"
# The vault as the working directory: .obsidian stays writable, the user's
# choice: nothing named or recorded then.
V98w="$TMP/v98w"; mkdir -p "$V98w/notes" "$V98w/.obsidian" && printf '["gamma"]' > "$V98w/.obsidian/community-plugins.json"
VAULT_PATH="$V98w" launch "$LAUNCHER" "$V98w"
[[ "$LAUNCH_RC" == 0 ]] && ! obs98 "$V98w" && ! grep -aqF ":$V98w/" "$R98" \
  && pass "T98 a vault that is the working directory has nothing named or recorded" \
  || fail "T98 the vault as working directory (rc=$LAUNCH_RC; $(grep -aE 'NOTE: the vault' "$ERR" | head -1); record: $(grep -aF ":$V98w/" "$R98" | tr '\n' ' '))"
# The vault read-only on a Windows filesystem (T94's engine copy): named too.
W98="$TMP/win98"; L98="$TMP/l98/.ai-containers"
mkdir -p "$W98/v/notes" "$W98/v/.obsidian" "$TMP/l98" && cp -R "$LAUNCHER" "$L98" \
  && awk -v w="$W98" 'index($0, "command=\"${1:-") == 1 { print "_win_fs() { [[ \"$1\" == \"" w "\" || \"$1\" == \"" w "\"/* ]]; }" } { print }' \
       "$LAUNCHER/sandbox.sh" > "$L98/sandbox.sh" && grep -q '^_win_fs() { \[\[ "\$1" == "' "$L98/sandbox.sh" \
  && printf '["delta"]' > "$W98/v/.obsidian/community-plugins.json" || { printf 'SCAFFOLD-FAILED: T98 win\n'; exit 1; }
VAULT_PATH="$W98/v" launch "$L98" "$TMP/app"
[[ "$LAUNCH_RC" == 0 ]] && grep -qxF "$W98/v:/workspace/vault:ro" <<<"$(mounts)" && obs98 "$W98/v" \
  && grep -aqxF '        enabled: delta' "$ERR" \
  && pass "T98 a vault mounted read-only on a Windows filesystem has its plugins named" \
  || fail "T98 the read-only vault (rc=$LAUNCH_RC; $(grep -aE 'ERROR|NOTE: the vault' "$ERR" | head -2 | tr '\n' ' '))"
# Fifty a launch, the rest by the next: none is lost in a count.
V98n="$TMP/v98n"; mkdir -p "$V98n/notes" "$V98n/.obsidian"
{ printf '['; for i in $(seq -w 1 54); do printf '"p%s",' "$i"; done; printf '"p55"]'; } > "$V98n/.obsidian/community-plugins.json"
VAULT_PATH="$V98n" launch "$LAUNCHER" "$TMP/app"
c98=0; [[ "$LAUNCH_RC" == 0 ]] && grep -aqF 'p49, p50' "$ERR" && ! grep -aqF 'p51' "$ERR" \
  && grep -aqxF '        and 5 more, which the next launch names' "$ERR" && c98=1
VAULT_PATH="$V98n" launch "$LAUNCHER" "$TMP/app"
[[ "$c98" == 1 && "$LAUNCH_RC" == 0 ]] && grep -aqxF '        enabled: p51, p52, p53, p54, p55' "$ERR" \
  && pass "T98 fifty are named a launch, and the rest by the next" \
  || fail "T98 many plugins (first: $c98; rc=$LAUNCH_RC; $(grep -aE 'enabled:|more' "$ERR" | head -2 | cut -c1-200 | tr '\n' ' '))"
# A name that is not plain shows as the bytes it is, an escape sequence or a
# zero-width space included, and one with a control character is named at
# every launch, never recorded.
rm -rf "$V98n/.obsidian" && mkdir "$V98n/.obsidian"
printf '["x\033]0;t\007y","data\342\200\213view"]' > "$V98n/.obsidian/community-plugins.json"
VAULT_PATH="$V98n" launch "$LAUNCHER" "$TMP/app"
c98=0; [[ "$LAUNCH_RC" == 0 ]] && ! grep -aq $'\033' "$ERR" && grep -aqF "x\\E]0" "$ERR" && grep -aqF 'data\342\200\213view' "$ERR" && c98=1
VAULT_PATH="$V98n" launch "$LAUNCHER" "$TMP/app"
[[ "$c98" == 1 && "$LAUNCH_RC" == 0 ]] && grep -aqF "x\\E]0" "$ERR" && ! grep -aqF 'data\342\200\213view' "$ERR" \
  && pass "T98 names that are not plain show as their bytes, and one with a control character is named at every launch" \
  || fail "T98 names not plain (first: $c98; rc=$LAUNCH_RC; $(grep -aF 'enabled:' "$ERR" | head -1 | cat -v))"
# Names that can be recorded come first: fifty with a control character, named
# at every launch, cannot keep one after them from being named.
rm -rf "$V98n/.obsidian" && mkdir "$V98n/.obsidian"
{ printf '['; for i in $(seq 1 51); do printf '"c\001%s",' "$i"; done; printf '"real"]'; } > "$V98n/.obsidian/community-plugins.json"
VAULT_PATH="$V98n" launch "$LAUNCHER" "$TMP/app"
[[ "$LAUNCH_RC" == 0 ]] && grep -aqxF '        enabled: real' "$ERR" && grep -aqxF '        and 46 more such names' "$ERR" \
  && pass "T98 names that cannot be recorded cannot keep one that can from being named" \
  || fail "T98 fifty unrecordable names first (rc=$LAUNCH_RC; $(grep -aF 'enabled:' "$ERR" | head -1 | cut -c1-120 | cat -v))"
# Names that cannot be recorded are said at every launch, five of them and a
# count, never "by the next launch" (review of b1c251d): a folder among them
# is shown first, and named again at the next launch.
rm -rf "$V98n/.obsidian" && mkdir -p "$V98n/.obsidian/plugins/$(printf 'evil\177')"
{ printf '['; for i in $(seq 1 60); do printf '"d\177%s",' "$i"; done; printf '"d"]'; } > "$V98n/.obsidian/community-plugins.json"
VAULT_PATH="$V98n" launch "$LAUNCHER" "$TMP/app"
c98=0; [[ "$LAUNCH_RC" == 0 ]] && grep -aqF "named at every launch, since they cannot be recorded: \$'evil\\177'" "$ERR" && c98=1
VAULT_PATH="$V98n" launch "$LAUNCHER" "$TMP/app"
[[ "$c98" == 1 && "$LAUNCH_RC" == 0 ]] && grep -aqF "named at every launch, since they cannot be recorded: \$'evil\\177'" "$ERR" \
  && grep -aqxF '        and 56 more such names' "$ERR" && ! grep -aqF 'which the next launch names' "$ERR" \
  && pass "T98 names that cannot be recorded are said at every launch, a folder first" \
  || fail "T98 unrecordable names (first: $c98; rc=$LAUNCH_RC; $(grep -aE 'cannot be recorded|more' "$ERR" | head -2 | cut -c1-150 | cat -v | tr '\n' ' '))"
# Ids cannot hold folders back: each has its own fifty, folders first.
rm -rf "$V98n/.obsidian" && mkdir -p "$V98n/.obsidian/plugins/zfolder"
{ printf '['; for i in $(seq 1 80); do printf '"q%s",' "$i"; done; printf '"q"]'; } > "$V98n/.obsidian/community-plugins.json"
VAULT_PATH="$V98n" launch "$LAUNCHER" "$TMP/app"
[[ "$LAUNCH_RC" == 0 ]] && grep -aqxF '        folders in plugins/: zfolder' "$ERR" && grep -aqxF '        and 31 more, which the next launch names' "$ERR" \
  && pass "T98 many ids do not keep a folder from being named" \
  || fail "T98 ids before folders (rc=$LAUNCH_RC; $(grep -aE 'folders in|more' "$ERR" | head -2 | cut -c1-150 | tr '\n' ' '))"
# A byte that is no UTF-8 does not hide the ids after it. With LANG alone, as a
# user's shell has it: a LC_ALL the launch inherits reaches grep through the
# function's own, and hid that it ran in the user's locale.
rm -rf "$V98n/.obsidian" && mkdir "$V98n/.obsidian" && printf '["\377","evil"]' > "$V98n/.obsidian/community-plugins.json"
# Only a locale that is installed shows it: in one that is not, grep runs in C
# anyway and the check would pass with the bug there.
lc98="${LC_ALL-}"; lang98="${LANG-}"; u98=""
for l98 in "${LC_ALL:-}" "${LANG:-}" C.UTF-8 en_US.UTF-8; do
  # shellcheck disable=SC2016  # the inner script is single-quoted on purpose
  if [[ -n "$l98" ]] && LC_ALL="$l98" bash -c 'x=$'"'"'\xd0\xb6'"'"'; [[ ${#x} == 1 ]]' 2>/dev/null; then u98="$l98"; break; fi
done
if [[ -n "$u98" ]]; then
  unset LC_ALL; export LANG="$u98"
  VAULT_PATH="$V98n" launch "$LAUNCHER" "$TMP/app"
  if [[ -n "$lc98" ]]; then export LC_ALL="$lc98"; fi
  if [[ -n "$lang98" ]]; then export LANG="$lang98"; else unset LANG; fi
  [[ "$LAUNCH_RC" == 0 ]] && grep -aqF ", evil" "$ERR" \
    && pass "T98 a byte that is no UTF-8 does not hide the ids after it" \
    || fail "T98 a non-UTF-8 byte (rc=$LAUNCH_RC; $(grep -aF 'enabled:' "$ERR" | head -1 | cat -v))"
else
  printf 'NOTE: T98 the UTF-8 locale check not run: no UTF-8 locale is installed\n'
fi
# More than a list of names (Obsidian may take [1] for the id "1"): said at
# every launch.
printf '[1]' > "$V98n/.obsidian/community-plugins.json"
VAULT_PATH="$V98n" launch "$LAUNCHER" "$TMP/app"
c98=0; [[ "$LAUNCH_RC" == 0 ]] && grep -aqF "NOTE: the vault's .obsidian ($V98n/.obsidian) has a community-plugins.json that holds more than a list of" "$ERR" && c98=1
VAULT_PATH="$V98n" launch "$LAUNCHER" "$TMP/app"
[[ "$c98" == 1 && "$LAUNCH_RC" == 0 ]] && grep -aqF "has a community-plugins.json that holds more than a list of" "$ERR" \
  && pass "T98 a community-plugins.json that holds more than a list of names is said at every launch" \
  || fail "T98 [1] (first: $c98; rc=$LAUNCH_RC; $(grep -aE 'NOTE: the vault' "$ERR" | head -1))"
printf '[["a","b"]]' > "$V98n/.obsidian/community-plugins.json"
VAULT_PATH="$V98n" launch "$LAUNCHER" "$TMP/app"
[[ "$LAUNCH_RC" == 0 ]] && grep -aqF "has a community-plugins.json that holds more than a list of" "$ERR" \
  && pass "T98 a nested list is more than a list of names" \
  || fail "T98 a nested list (rc=$LAUNCH_RC; $(grep -aE 'NOTE: the vault' "$ERR" | head -1))"
printf '"evil"' > "$V98n/.obsidian/community-plugins.json"
VAULT_PATH="$V98n" launch "$LAUNCHER" "$TMP/app"
[[ "$LAUNCH_RC" == 0 ]] && grep -aqF "has a community-plugins.json that holds more than a list of" "$ERR" \
  && pass "T98 a bare string is more than a list of names" \
  || fail "T98 a bare string (rc=$LAUNCH_RC; $(grep -aE 'NOTE: the vault' "$ERR" | head -1))"
printf '"a" ["b"]' > "$V98n/.obsidian/community-plugins.json"
VAULT_PATH="$V98n" launch "$LAUNCHER" "$TMP/app"
[[ "$LAUNCH_RC" == 0 ]] && grep -aqF "has a community-plugins.json that holds more than a list of" "$ERR" \
  && pass "T98 a name outside the brackets is more than a list of names" \
  || fail "T98 a name outside the brackets (rc=$LAUNCH_RC; $(grep -aE 'NOTE: the vault' "$ERR" | head -1))"
# One that cannot be read is said at every launch until it can be.
V98l="$TMP/v98l"; mkdir -p "$V98l/notes" "$V98l/.obsidian" "$TMP/away98" && printf '["epsilon"]' > "$TMP/away98/c.json" \
  && ln -s "$TMP/away98/c.json" "$V98l/.obsidian/community-plugins.json"
VAULT_PATH="$V98l" launch "$LAUNCHER" "$TMP/app"
c98=0; [[ "$LAUNCH_RC" == 0 ]] && grep -aqF "NOTE: the vault's .obsidian ($V98l/.obsidian) has a community-plugins.json that could not be read (it is a link)" "$ERR" && c98=1
VAULT_PATH="$V98l" launch "$LAUNCHER" "$TMP/app"
[[ "$c98" == 1 && "$LAUNCH_RC" == 0 ]] && grep -aqF "NOTE: the vault's .obsidian ($V98l/.obsidian) has a community-plugins.json that could not be read (it is a link)" "$ERR" \
  && pass "T98 a community-plugins.json that is a link is said at every launch" \
  || fail "T98 a linked community-plugins.json (first: $c98; rc=$LAUNCH_RC; $(grep -aE 'NOTE: the vault' "$ERR" | head -1))"
rm -f "$V98l/.obsidian/community-plugins.json"; head -c 70000 /dev/zero | tr '\0' a | sed 's/^/["/; s/$/"]/' > "$V98l/.obsidian/community-plugins.json"
VAULT_PATH="$V98l" launch "$LAUNCHER" "$TMP/app"
[[ "$LAUNCH_RC" == 0 ]] && grep -aqF "has a community-plugins.json that could not be read (it is over 64 KiB)" "$ERR" \
  && pass "T98 a community-plugins.json over 64 KiB is said as not read" \
  || fail "T98 a huge community-plugins.json (rc=$LAUNCH_RC; $(grep -aE 'NOTE: the vault' "$ERR" | head -1))"
rm -f "$V98l/.obsidian/community-plugins.json"; mkdir "$V98l/.obsidian/community-plugins.json"
VAULT_PATH="$V98l" launch "$LAUNCHER" "$TMP/app"
[[ "$LAUNCH_RC" == 0 ]] && grep -aqF "has a community-plugins.json that could not be read (it is not a regular file)" "$ERR" \
  && pass "T98 a community-plugins.json that is no regular file is said as not read" \
  || fail "T98 a directory community-plugins.json (rc=$LAUNCH_RC; $(grep -aE 'ERROR|NOTE: the vault' "$ERR" | head -1))"
rmdir "$V98l/.obsidian/community-plugins.json"
# Where .obsidian is overlaid, a folder in it you cannot list already refuses
# the launch (_ro_fifo_search); in a vault mounted read-only whole it is said.
if [[ "$(id -u)" != 0 ]]; then
  printf '["x"]' > "$V98l/.obsidian/community-plugins.json" && chmod 000 "$V98l/.obsidian/community-plugins.json"
  VAULT_PATH="$V98l" launch "$LAUNCHER" "$TMP/app"
  [[ "$LAUNCH_RC" == 0 ]] && grep -aqF "has a community-plugins.json that could not be read (you cannot read it)" "$ERR" \
    && pass "T98 a community-plugins.json you cannot read is said" \
    || fail "T98 an unreadable list (rc=$LAUNCH_RC; $(grep -aE 'ERROR|NOTE: the vault' "$ERR" | head -1))"
  rm -f "$V98l/.obsidian/community-plugins.json"
  mkdir -p "$W98/v2/.obsidian/plugins" && chmod 300 "$W98/v2/.obsidian/plugins"
  VAULT_PATH="$W98/v2" launch "$L98" "$TMP/app"
  [[ "$LAUNCH_RC" == 0 ]] && grep -aqF "has a plugins folder that could not be looked through (you cannot list it)" "$ERR" \
    && pass "T98 a plugins folder you cannot list, in a read-only vault, is said" \
    || fail "T98 an unlistable plugins folder (rc=$LAUNCH_RC; $(grep -aE 'ERROR|NOTE: the vault' "$ERR" | head -1))"
  chmod 700 "$W98/v2/.obsidian/plugins"
else
  printf 'NOTE: T98 unreadable list and plugins folder not run: root reads anything\n'
fi
mkdir -p "$V98l/.obsidian/plugins" && ( cd "$V98l/.obsidian/plugins" && mkdir $(seq -f 'k%g' 1 1001) ) || { printf 'SCAFFOLD-FAILED: T98 1001\n'; exit 1; }
VAULT_PATH="$V98l" launch "$LAUNCHER" "$TMP/app"
[[ "$LAUNCH_RC" == 0 ]] && grep -aqF "has a plugins folder that could not be looked through (it holds more than 1000 entries)" "$ERR" \
  && pass "T98 a plugins folder of more than 1000 entries is said" \
  || fail "T98 1001 entries (rc=$LAUNCH_RC; $(grep -aE 'ERROR|NOTE: the vault' "$ERR" | head -1))"
rm -rf "$V98l/.obsidian/plugins"
# A plugins folder that is a link is not looked into, and said at every launch.
rm -f "$V98l/.obsidian/community-plugins.json"; mkdir -p "$TMP/away98/p/x" && ln -s "$TMP/away98/p" "$V98l/.obsidian/plugins"
VAULT_PATH="$V98l" launch "$LAUNCHER" "$TMP/app"
[[ "$LAUNCH_RC" == 0 ]] && grep -aqF "NOTE: the vault's .obsidian ($V98l/.obsidian) has a plugins folder that could not be looked through (it is a link)" "$ERR" \
  && pass "T98 a plugins folder that is a link is said" \
  || fail "T98 a linked plugins folder (rc=$LAUNCH_RC; $(grep -aE 'ERROR|WARNING|NOTE: the vault' "$ERR" | head -2 | tr '\n' ' '))"
# The read takes only the regular file at that name: given a link, as one
# swapped in after the type checks would be, it reads nothing (review of
# b1c251d). The program, from sandbox.sh, run as _rd_run runs it.
# shellcheck disable=SC2154  # _obs_read_prog: set by the eval of sandbox.sh's own definition
o98="$(
  eval "$(awk '/^_obs_read_prog=/,/^exec head/' "$LAUNCHER/sandbox.sh")"
  if stat -c '%i' / >/dev/null 2>&1; then g=1; else g=0; fi
  d="$TMP/rd98"; mkdir -p "$d" && printf '["a"]' > "$d/f" && printf 'secret' > "$d/s" && ln -s "$d/s" "$d/l" || exit 1
  printf 'file:%s ' "$(bash -c "$_obs_read_prog" _ "$d/f" "$g")"
  bash -c "$_obs_read_prog" _ "$d/l" "$g" > "$d/out" 2>/dev/null; printf 'link:%s:%s' "$?" "$(cat "$d/out")"
)"
[[ "$o98" == 'file:["a"] link:3:' ]] \
  && pass "T98 the read of community-plugins.json refuses what a link leads to" \
  || fail "T98 the read through a link (got: $o98)"
rm -rf "$TMP/rd98"
# A record that cannot be written is said, and the plugins are named again.
V98r="$TMP/v98r"; mkdir -p "$V98r/notes" "$V98r/.obsidian" && printf '["eta"]' > "$V98r/.obsidian/community-plugins.json"
mkdir -p "${R98%/*}"; if [[ -e "$R98" ]]; then mv "$R98" "$TMP/rec98.bak"; fi
ln -s "$TMP/rec98-away" "$R98" || { printf 'SCAFFOLD-FAILED: T98 record\n'; exit 1; }
VAULT_PATH="$V98r" launch "$LAUNCHER" "$TMP/app"
c98=0; [[ "$LAUNCH_RC" == 0 ]] && obs98 "$V98r" && grep -aqF 'This launch could not record that it named them (it is a link): the next launch names them again.' "$ERR" && c98=1
VAULT_PATH="$V98r" launch "$LAUNCHER" "$TMP/app"
[[ "$c98" == 1 && "$LAUNCH_RC" == 0 ]] && obs98 "$V98r" && [[ ! -e "$TMP/rec98-away" ]] \
  && pass "T98 a record that cannot be written is said, and the plugins are named again" \
  || fail "T98 the record a link (first: $c98; rc=$LAUNCH_RC; $(grep -aE 'NOTE: the vault|could not record' "$ERR" | head -2 | tr '\n' ' '))"
rm -f "$R98"; if [[ -e "$TMP/rec98.bak" ]]; then mv "$TMP/rec98.bak" "$R98"; fi
rm -rf "$V98" "$TMP/obs98-old" "$TMP/zz98-old" "$TMP/dash98-old" "$TMP/comma98" "$V98c" "$V98w" "$V98n" "$V98l" "$TMP/away98" "$V98r" "$W98" "$TMP/l98"

# ── T101: a launch with no project folder says so ───────────────────────────
# Without SANDBOX_WORKDIR a container worked in an empty /workspace, and nothing said that the
# line was lost. Left out on purpose it is set, and empty.
NOFOLDER='WARNING: no project folder is set, so this container works in /workspace itself.'
says101() { grep -aqxF -- "$NOFOLDER" "$ERR"; }
envs101() { printf '%s' "$1" > "$LAUNCHER/sandbox.env"; printf '%s' "$2" > "$LAUNCHER/sandbox.local.env"; }
envs101 "" ""; launch "$LAUNCHER" ""
[[ "$LAUNCH_RC" == 0 ]] && says101 && grep -qx '/workspace' "$CAPTURE" && ! grep -qE ':/workspace/(proj|app)(:|$)' <<<"$(mounts)" \
  && grep -aqF 'SANDBOX_WORKDIR=' "$ERR" \
  && pass "T101 a launch with no project folder goes on, and says so" \
  || fail "T101 no project folder (rc=$LAUNCH_RC; $(grep -aE 'ERROR|WARNING' "$ERR" | head -2 | tr '\n' ' '))"
bad101=""
envs101 $'SANDBOX_WORKDIR=..\n' ""; launch "$LAUNCHER" ""; if [[ "$LAUNCH_RC" != 0 ]] || says101; then bad101+=" shared"; fi
envs101 "" "SANDBOX_WORKDIR=$TMP/app"$'\n'; launch "$LAUNCHER" ""; if [[ "$LAUNCH_RC" != 0 ]] || says101; then bad101+=" local"; fi
envs101 "" ""; launch "$LAUNCHER" "$TMP/app"; if [[ "$LAUNCH_RC" != 0 ]] || says101; then bad101+=" argument"; fi
SANDBOX_WORKDIR="$TMP/app" launch "$LAUNCHER" ""; if [[ "$LAUNCH_RC" != 0 ]] || says101; then bad101+=" shell"; fi
[[ -z "$bad101" ]] && pass "T101 … and says nothing where one is set, in whatever way" || fail "T101 said where a folder is set:$bad101"
envs101 $'SANDBOX_WORKDIR=..\n' $'SANDBOX_WORKDIR=\n'; launch "$LAUNCHER" ""
[[ "$LAUNCH_RC" == 0 ]] && ! says101 && ! grep -qF "$PROJ:/workspace/proj" <<<"$(mounts)" \
  && pass "T101 … nor where it is set to nothing, which is none on purpose" \
  || fail "T101 set to nothing (rc=$LAUNCH_RC; $(grep -aE 'ERROR|WARNING' "$ERR" | head -2 | tr '\n' ' '))"
rm -f "$LAUNCHER/sandbox.env" "$LAUNCHER/sandbox.local.env"

printf '\n%d failure(s)\n' "$fails"
exit "$fails"
