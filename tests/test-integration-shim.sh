#!/usr/bin/env bash
# Hermetic tests for tests/integration/docker-shim.sh — the pass-through `docker`
# the mounts/groups/volumes cases put on PATH while driving the REAL sandbox.sh.
#
# No daemon: IT_REAL_DOCKER points at a recorder that writes its argv to a file,
# so every assertion here is about the exact command the shim would have run.
# The shim working against a real daemon is proven separately by run.sh's
# probe_launcher, which is the only honest way to test that half.
#
# The load-bearing test in this file is the LAST one — the single-`-it` premise.
# The shim identifies the container under test by the `-it` flag, which is sound
# only while sandbox.sh: `docker run -it --rm` is the only `docker run -it` a
# launcher run can reach. If that stops being true, the shim silently renames and detaches
# somebody else's container and the affected case fails somewhere far away. This
# test makes the premise itself the thing that breaks.
set -uo pipefail
# Hermetic: the developer's own pointers must not reach a launch — sandbox.sh
# mounts them writable and writes into the git repositories it protects there.
unset VAULT_PATH SPECS_PATH DOCS_PATH ARCHITECTURE_REPO_PATH EXTRA_MOUNTS REPOS SANDBOX_ENV_FILE SANDBOX_WORKDIR

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SHIM="$REPO_DIR/tests/integration/docker-shim.sh"
# shellcheck source=portability.sh
source "$REPO_DIR/tests/portability.sh"
fails=0
pass() { printf 'PASS: %s\n' "$1"; }
fail() { printf 'FAIL: %s\n' "$1"; fails=$((fails + 1)); }
check() { if [[ "$2" == "$3" ]]; then pass "$1"; else fail "$1"$'\n'"       expected: $2"$'\n'"       got:      $3"; fi; }

TMP="$(mktemp -d)" || { printf 'SCAFFOLD-FAILED: mktemp -d\n'; exit 1; }
# Confined to the owning process — the fixture must survive a forked child
# running this trap (F30/F32/F64; tests/test-exit-trap-ownership.sh).
# $BASHPID, not $$: $$ is unchanged in a subshell and would guard nothing.
TMP_OWNER="$BASHPID"
trap '[[ "$BASHPID" == "$TMP_OWNER" ]] && rm -rf "$TMP"' EXIT

bash -n "$SHIM" && pass "docker-shim.sh bash -n" || fail "docker-shim.sh bash -n"
[[ -x "$SHIM" ]] && pass "docker-shim.sh is executable" || fail "docker-shim.sh is executable"

# ── A recorder standing in for the real docker ─────────────────────────────────
# EVERY STEP CHECKED, and each one says which step it was. Four unchecked
# commands built this fixture, so a failure in any of them surfaced only as the
# symptom of the LAST one — a 2026-08-28 host run reported `link-exists=n` with
# the tmpdir present, which is what a failed `mkdir`, a failed heredoc, a failed
# `chmod` and a failed `ln` all look like from the outside. The step that failed
# and the reason it gave are what a reader needs; neither was recorded.
scaffold_step() {   # <what> <command...>
  local what="$1"; shift
  local err rc
  err="$("$@" 2>&1)"; rc=$?
  (( rc == 0 )) && return 0
  if [[ -n "$err" ]]; then
    printf 'SCAFFOLD-FAILED: %s: rc=%s: %s\n' "$what" "$rc" "$err"
  else
    # A NON-ZERO EXIT THAT WROTE NOTHING is a different finding from a command
    # that failed and said why, and the first version of this helper printed
    # "(no error text)" for it -- true, and useless. A 2026-08-28 host run hit
    # exactly this on `chmod +x`, a command that reports "No such file or
    # directory" when its target is missing, so silence rules that out and
    # points at the command substitution never having run: on macOS the
    # per-user process limit is low and a fork that fails yields empty output
    # and a non-zero status, indistinguishable from a failed command unless the
    # limit is reported beside it.
    printf 'SCAFFOLD-FAILED: %s: rc=%s, NOTHING on stderr — the command may never have run (a failed fork looks exactly like this)\n' \
      "$what" "$rc"
    # `grep -c . || printf '?'` was wrong twice over: grep -c ALWAYS prints a
    # count and exits 1 when it is ZERO, so a failed `ps` produced BOTH — the
    # value became "0\n?" and split this one-line diagnostic in two, precisely
    # in the fork-failure case it exists to report. Testing `ps` OUTPUT instead
    # of the pipeline's status also keeps the two meanings apart, which the old
    # form could not: an empty result is UNKNOWN ('?'), not a count of zero.
    printf 'SCAFFOLD-FAILED:   procs: ulimit -u=%s in-use=%s | target: %s\n' \
      "$(ulimit -u 2>/dev/null || printf '?')" \
      "$(_ps="$(ps -o pid= -u "$(id -u)" 2>/dev/null)"; \
         if [ -n "$_ps" ]; then grep -c . <<< "$_ps"; else printf '?'; fi)" \
      "$(ls -ld "${!#}" 2>&1 | head -1)"
  fi
  exit 1
}
scaffold_step "mkdir -p \$TMP/bin" mkdir -p "$TMP/bin"
# `inspect` and `exec` are the shim's handover wait asking about the container;
# they are answered, counted in $REC.polls, and never overwrite $REC. The answers
# are scripted: FAKE_RUNNING (default true), FAKE_ROOT_POLLS (how many `exec`s
# still find PID 1 as root, default 0), FAKE_RUN_RC (what `run` exits with).
if ! cat > "$TMP/bin/realdocker" <<'EOF'
#!/usr/bin/env bash
case "$1" in
  inspect) printf 'inspect\n' >> "$REC.polls"; printf '%s\n' "${FAKE_RUNNING:-true}"; exit 0 ;;
  exec)    printf 'exec\n' >> "$REC.polls"
           if (( $(grep -c '^exec$' "$REC.polls") <= ${FAKE_ROOT_POLLS:-0} )); then echo 0; else echo 1000; fi
           exit 0 ;;
esac
printf '%s\n' "$@" > "$REC"
[[ "$1" == run ]] && exit "${FAKE_RUN_RC:-0}"
exit 0
EOF
then
  printf 'SCAFFOLD-FAILED: could not write the recorder at %s\n' "$TMP/bin/realdocker"
  exit 1
fi
scaffold_step "chmod +x the recorder" chmod +x "$TMP/bin/realdocker"
# LEFT AT COMMAND POSITION, DELIBERATELY, and not wrapped like the three steps
# above. tests/falsify/derive-targets.sh reads this file STATICALLY and learns
# that docker-shim.sh is EXECUTED from seeing `ln` as the command -- it is the
# only path by which this oracle reaches that target. Wrapping it in a helper
# hides it, the target derives as NOT-EXECUTED, and targets.conf's
# EXECUTED-WHOLE row becomes a --check error. Its status is captured on the next
# line instead, which changes nothing the walker reads.
ln -sf "$SHIM" "$TMP/bin/docker"
ln_rc=$?
# CHECKED, AND CHECKED THROUGH THE SYMLINK. `-e` on a dangling link is false, so
# this catches both "the link was never made" and "its target is gone" — and the
# target is $SHIM in the repo under test, not a file this test owns.
#
# Without it, a scaffolding LOSS reads as ten assertion FAILURES about the shim's
# behaviour. Measured on macOS, 2026-08-21: a falsify CONTROL run reported every
# one of this file's cases failing, and the only line that said why was
# "rc=127, out=env: …/bin/docker: No such file or directory". SCAFFOLD-FAILED: is
# the channel for that — tests/run-all.sh reports it as "could not set itself
# up", and tests/falsify/run.sh scores such a mutant UNPROVEN rather than
# KILLED, so a scaffold that evaporates under load stops manufacturing false
# kills (backlog F31, F30).
if [[ ! -e "$TMP/bin/docker" || ! -x "$TMP/bin/docker" ]]; then
  printf 'SCAFFOLD-FAILED: %s does not resolve to an executable (symlink to %s)\n' \
    "$TMP/bin/docker" "$SHIM"
  # See the matching note in tests/test-bash-dialect-lint.sh. `-e` follows the
  # symlink, so this guard fires both when the LINK is missing and when the link
  # exists but its TARGET is gone — and those are different findings. link-exists
  # separates them, which is exactly what the recorded occurrence could not do.
  printf 'SCAFFOLD-FAILED: diag src=%s src-exists=%s | tree=%s tree-exists=%s | tmp=%s tmp-exists=%s | bin-exists=%s ln-rc=%s | link-exists=%s link-target=%s\n' \
    "$SHIM"      "$([[ -e "$SHIM" ]] && printf y || printf n)" \
    "$REPO_DIR"  "$([[ -d "$REPO_DIR" ]] && printf y || printf n)" \
    "$TMP"       "$([[ -d "$TMP" ]] && printf y || printf n)" \
    "$([[ -d "$TMP/bin" ]] && printf y || printf n)" \
    "$ln_rc" \
    "$([[ -L "$TMP/bin/docker" ]] && printf y || printf n)" \
    "$(readlink "$TMP/bin/docker" 2>/dev/null || printf '<none>')"
  exit 1
fi

export REC="$TMP/recorded.txt"
export IT_REAL_DOCKER="$TMP/bin/realdocker"
export IT_LABEL="ai-containers.it-run=unit"
export IT_LAUNCH_NAME="it-launch-unit"

# argv joined with | so a rewrite that merges or splits arguments is visible.
# Re-checked on EVERY call, not only at setup: the loss observed on macOS
# happened PARTWAY THROUGH the file — the first four cases passed and every
# later one failed — so a one-time check at the top would have let the run
# continue and report the rest as assertion failures.
#
# ON STDERR, and that is not a detail. `shim` is called inside `$( … )`, so
# stdout is CAPTURED as the value being asserted on and an `exit` there leaves
# only the subshell. stderr escapes both: run-all.sh merges it into the per-test
# log (`2>&1`) and checks `^SCAFFOLD-FAILED:` BEFORE the generic failure branch,
# deliberately, so the channel wins over "true-but-irrelevant" assertion noise.
# tests/falsify/run.sh's falsify_has_scaffold_failure reads the same merged
# stream. Written to stdout instead, this line is swallowed by the command
# substitution and nothing sees it — measured, in the first draft of this guard.
# THREE PIECES, NOT ONE. The guard originally watched only the `docker` symlink,
# and that is not the whole scaffold: the shim `exec`s IT_REAL_DOCKER, and the
# RECORDER is what writes $REC. Lose either of those and the shim still runs, the
# symlink check still passes, `$REC` stays empty, and the file reports a run of
# assertion failures about the shim's BEHAVIOUR — which is the exact misreading
# the docker check was added to prevent, one component over.
#
# Observed 2026-08-27, a falsify baseline on macOS: the first four cases passed
# and `volume create` onward failed with `got:` empty, no SCAFFOLD-FAILED: line
# anywhere, because the one component being watched was the one still present.
# That is the same partway-through loss this file's header already records from
# 2026-08-21 — same shape, different piece of the scaffold.
#
# Each is named separately. "the scaffold is gone" is not a finding; "realdocker
# is gone while the symlink survives" is, and it points somewhere different from
# "the temp directory is gone".
shim_scaffold_ok() {
  # DIRECTORY FIRST, and the order is the whole reason this branch is reachable.
  # Checked after the two files, `-e "$TMP/bin/docker"` is already false when the
  # directory is gone, so the docker branch fires and this one can never run — a
  # line no assertion can watch, which is the thing this repo removes rather than
  # excuses. Asked first, it separates "the whole fixture went" from "one file of
  # it went", which point at different culprits.
  if [[ ! -d "$TMP/bin" ]]; then
    printf 'SCAFFOLD-FAILED: the scratch directory %s is gone mid-run — the whole fixture went, not one file of it\n' \
      "$TMP/bin" >&2
    return 1
  fi
  if [[ ! -e "$TMP/bin/docker" || ! -x "$TMP/bin/docker" ]]; then
    printf 'SCAFFOLD-FAILED: %s does not resolve to an executable mid-run (symlink to %s)\n' \
      "$TMP/bin/docker" "$SHIM" >&2
    return 1
  fi
  # The shim execs this; without it the shim exits non-zero having recorded
  # nothing, and `shim`'s own 2>/dev/null swallows the reason.
  if [[ ! -e "$IT_REAL_DOCKER" || ! -x "$IT_REAL_DOCKER" ]]; then
    printf 'SCAFFOLD-FAILED: the recorder %s is gone mid-run (docker symlink still present) — every later case would report an empty capture as a shim defect\n' \
      "$IT_REAL_DOCKER" >&2
    return 1
  fi
  return 0
}
shim() {
  shim_scaffold_ok || { exit 1; }
  : > "$REC"; "$TMP/bin/docker" "$@" >/dev/null 2>&1; tr '\n' '|' < "$REC"
}

# ── The container under test: -it → -d -i, plus name and label ─────────────────
check "main run: -it becomes -d -i, name and label injected" \
  "run|--label|ai-containers.it-run=unit|--name|it-launch-unit|-d|-i|--rm|ai-sandbox|" \
  "$(shim run -it --rm ai-sandbox)"

check "main run: -ti is the same flag pair and is rewritten too" \
  "run|--label|ai-containers.it-run=unit|--name|it-launch-unit|-d|-i|--rm|ai-sandbox|" \
  "$(shim run -ti --rm ai-sandbox)"

# The image must stay last and every injected flag must precede it, or docker
# reads the injection as the container's command.
out="$(shim run -it --rm -v /a:/b:ro -w /workspace ai-sandbox)"
check "main run: injected flags precede the image, image stays last" \
  "run|--label|ai-containers.it-run=unit|--name|it-launch-unit|-d|-i|--rm|-v|/a:/b:ro|-w|/workspace|ai-sandbox|" \
  "$out"

# sandbox.sh now passes its own --name (a legible default, or CONTAINER_NAME).
# Docker's flag parsing takes the LAST --name on a command line, so if the
# shim just appended its own after the launcher's, ordering alone would decide
# which one wins — and it did, silently, the first time this landed: the
# harness looked for it-launch-unit and found the launcher's own name instead.
# The launcher's --name must be stripped outright, not merely out-ordered.
check "main run: launcher's own --name is stripped, shim's own wins" \
  "run|--label|ai-containers.it-run=unit|--name|it-launch-unit|-d|-i|--rm|-v|/a:/b:ro|ai-sandbox|" \
  "$(shim run -it --rm --name mission-control-99999 -v /a:/b:ro ai-sandbox)"

# lib.sh's launcher_start keeps sandbox.sh in the foreground, as a person's terminal
# does, so that what it does after the session comes after one. -d would end that.
check "main run, attached: -it becomes -i alone, name and label as ever" \
  "run|--label|ai-containers.it-run=unit|--name|it-launch-unit|-i|--rm|ai-sandbox|" \
  "$(IT_LAUNCH_ATTACHED=1 shim run -it --rm --name shop-1-99999 ai-sandbox)"
check "main run, attached: -ti too" \
  "run|--label|ai-containers.it-run=unit|--name|it-launch-unit|-i|--rm|ai-sandbox|" \
  "$(IT_LAUNCH_ATTACHED=1 shim run -ti --rm ai-sandbox)"

# ── A run that mounts a verify directory waits for the handover ────────────────
# Detached, sandbox.sh exits the moment the shim returns, and its EXIT trap
# removes the directory mounted at /run/ai-launcher — while the entrypoint could
# still be reading the manifest in it. Measured in CI, 2026-10-06: cases 450 and
# 460 failed one run in four with "entrypoint never handed over"; with a 2 s
# pause put into that window, every run failed, the kept log reading
# "/run/ai-launcher/manifest: No such file or directory".
#
# $1=label, $2=expected polls ("inspect exec …"), $3=expected rc; the rest is
# the shim's argv. IT_SETTLE=3 bounds a wait that should not have started (the
# falsify tier's mutants: 3 s each instead of 20); p_timeout bounds one that
# would never end.
wait_case() {
  local what="$1" want_polls="$2" want_rc="$3" rc got; shift 3
  shim_scaffold_ok || exit 1
  : > "$REC"; : > "$REC.polls"
  IT_SETTLE=3 p_timeout 20 "$TMP/bin/docker" "$@" >/dev/null 2>&1; rc=$?
  got="$(tr '\n' ' ' < "$REC.polls")"; got="${got% }"
  check "$what: polls" "$want_polls" "$got"
  check "$what: exit status" "$want_rc" "$rc"
}
VMOUNT=(-v /h/.ai-containers/.verify-1-2:/run/ai-launcher:ro)
FAKE_ROOT_POLLS=2 wait_case "verify mount: returns once PID 1 has left root" \
  "inspect exec inspect exec inspect exec" 0 run -it --rm "${VMOUNT[@]}" ai-sandbox
check "verify mount: the run itself is rewritten as before" \
  "run|--label|ai-containers.it-run=unit|--name|it-launch-unit|-d|-i|--rm|-v|/h/.ai-containers/.verify-1-2:/run/ai-launcher:ro|ai-sandbox|" \
  "$(tr '\n' '|' < "$REC")"
FAKE_ROOT_POLLS=0 wait_case "verify mount without :ro is recognised too" \
  "inspect exec" 0 run -it --rm -v /h/v:/run/ai-launcher ai-sandbox
FAKE_RUNNING=false FAKE_ROOT_POLLS=99 wait_case "verify mount: a container that stopped ends the wait" \
  "inspect" 0 run -it --rm "${VMOUNT[@]}" ai-sandbox
FAKE_ROOT_POLLS=99 wait_case "no verify mount: no wait" \
  "" 0 run -it --rm -v /a:/run/ai-launcher-not:ro ai-sandbox
# A $HOME holding ':' puts the verify directory in a --mount record (LNCH-22).
FAKE_ROOT_POLLS=0 wait_case "verify mount as a --mount record is recognised too" \
  "inspect exec" 0 run -it --rm --mount 'type=bind,"source=/h:1/.ai-containers/.verify-1-2","destination=/run/ai-launcher",readonly' ai-sandbox
FAKE_ROOT_POLLS=99 wait_case "a --mount record for another destination: no wait" \
  "" 0 run -it --rm --mount 'type=bind,"source=/a:1","destination=/run/ai-launcher-not",readonly' ai-sandbox
FAKE_RUN_RC=125 FAKE_ROOT_POLLS=99 wait_case "a failed run: no wait, and its status is the shim's" \
  "" 125 run -it --rm "${VMOUNT[@]}" ai-sandbox
FAKE_RUN_RC=3 wait_case "no verify mount: the run's status is the shim's" \
  "" 3 run -it --rm ai-sandbox
# Attached, docker run returns when the container is gone, and the launcher's
# directory is there until then.
export IT_LAUNCH_ATTACHED=1
FAKE_ROOT_POLLS=99 wait_case "verify mount, attached: no wait" \
  "" 0 run -it --rm "${VMOUNT[@]}" ai-sandbox
FAKE_RUN_RC=7 wait_case "verify mount, attached: the container's status is the shim's" \
  "" 7 run -it --rm "${VMOUNT[@]}" ai-sandbox
unset IT_LAUNCH_ATTACHED
# Bounded by IT_SETTLE: a PID 1 that never leaves root must not hold the case.
shim_scaffold_ok || exit 1
: > "$REC"; : > "$REC.polls"
t0=$SECONDS
FAKE_ROOT_POLLS=99999 IT_SETTLE=1 p_timeout 20 "$TMP/bin/docker" run -it --rm "${VMOUNT[@]}" ai-sandbox >/dev/null 2>&1; rc=$?
el=$(( SECONDS - t0 ))
if [[ "$rc" -eq 0 ]] && (( el <= 3 )) && grep -q '^exec$' "$REC.polls"; then
  pass "verify mount: the wait gives up after IT_SETTLE (${el}s, rc 0)"
else
  fail "verify mount: the wait gives up after IT_SETTLE (took ${el}s, rc=$rc, polls: $(grep -c . "$REC.polls"))"
fi
# Without IT_LAUNCH_NAME there is nothing to ask about.
shim_scaffold_ok || exit 1
: > "$REC"; : > "$REC.polls"
( unset IT_LAUNCH_NAME; export FAKE_ROOT_POLLS=99
  p_timeout 20 "$TMP/bin/docker" run -it --rm "${VMOUNT[@]}" ai-sandbox >/dev/null 2>&1 )
check "verify mount without IT_LAUNCH_NAME: no wait" "" "$(tr '\n' ' ' < "$REC.polls")"

# ── A case can keep the manifest the launcher recorded ─────────────────────────
# sandbox.sh removes its verify directory when it exits, which here is as soon
# as the shim returns: a case that asserts what the launcher RECORDED (the host
# paths of a launch, LNCH-27) finds /run/ai-launcher empty in the container. So
# the shim copies the manifest to the file IT_KEEP_MANIFEST names, from the
# host side of the mount, before docker runs. Byte for byte: its fields end in
# NULs.
VD="$TMP/vd"
mkdir -p "$VD" && printf '2049\0004242\000/workspace/a b\000' > "$VD/manifest" || { printf 'SCAFFOLD-FAILED: the verify directory\n'; exit 1; }
shim_scaffold_ok || exit 1
: > "$REC"; : > "$REC.polls"
FAKE_ROOT_POLLS=0 IT_SETTLE=3 IT_KEEP_MANIFEST="$TMP/kept" p_timeout 20 "$TMP/bin/docker" run -it --rm -v "$VD:/run/ai-launcher:ro" ai-sandbox >/dev/null 2>&1
if cmp -s "$VD/manifest" "$TMP/kept"; then pass "verify mount: the manifest is kept where IT_KEEP_MANIFEST names"
else fail "verify mount: the manifest is kept where IT_KEEP_MANIFEST names ($(ls "$TMP" | tr '\n' ' '))"; fi
check "verify mount, manifest kept: the run is rewritten as before" \
  "run|--label|ai-containers.it-run=unit|--name|it-launch-unit|-d|-i|--rm|-v|$VD:/run/ai-launcher:ro|ai-sandbox|" \
  "$(tr '\n' '|' < "$REC")"
# So too from the form in which the launcher hands it over, a name with a quote and a comma among them.
VQ="$TMP/v\"d,x"; mkdir -p "$VQ" && cp "$VD/manifest" "$VQ/manifest" || { printf 'SCAFFOLD-FAILED: the verify directory\n'; exit 1; }
for vd in "$VD" "$VQ"; do
  shim_scaffold_ok || exit 1
  rm -f "$TMP/kept"; FAKE_ROOT_POLLS=0 IT_SETTLE=3 IT_KEEP_MANIFEST="$TMP/kept" p_timeout 20 "$TMP/bin/docker" run -it --rm \
    --mount "type=bind,\"source=${vd//\"/\"\"}\",\"destination=/run/ai-launcher\",readonly" ai-sandbox >/dev/null 2>&1
  if cmp -s "$VD/manifest" "$TMP/kept"; then pass "verify mount, as a --mount: the manifest is kept (${vd##*/})"
  else fail "verify mount, as a --mount: the manifest is kept (${vd##*/}; $(ls "$TMP" | tr '\n' ' '))"; fi
done
# And the list of times beside it, which the launcher writes on a Mac alone: case 460 reads it there. From
# either form, byte for byte as well; and where there is none, none is made up, and cp has nothing to say.
VT="$TMP/vt"; mkdir -p "$VT" && cp "$VD/manifest" "$VT/manifest" && printf '1.000000002\000/workspace/a b\000-\000' > "$VT/times" || { printf 'SCAFFOLD-FAILED: the verify directory\n'; exit 1; }
for vd in "$VT" "$VD"; do
  for form in -v --mount; do
    shim_scaffold_ok || exit 1
    rm -f "$TMP/kept" "$TMP/kept.times"; mount=(-v "$vd:/run/ai-launcher:ro")
    [[ "$form" == -v ]] || mount=(--mount "type=bind,\"source=$vd\",\"destination=/run/ai-launcher\",readonly")
    FAKE_ROOT_POLLS=0 IT_SETTLE=3 IT_KEEP_MANIFEST="$TMP/kept" p_timeout 20 "$TMP/bin/docker" run -it --rm "${mount[@]}" ai-sandbox >/dev/null 2>"$TMP/kept.err"
    if [[ "$vd" == "$VT" ]]; then what="the list of times is kept beside it"; cmp -s "$VT/times" "$TMP/kept.times"
    else what="no list of times is kept where there is none"; [[ -s "$TMP/kept" && ! -e "$TMP/kept.times" ]] && ! grep -q times "$TMP/kept.err"; fi \
      && pass "verify mount ($form): $what" || fail "verify mount ($form): $what ($(ls "$TMP" | tr '\n' ' '); $(tr '\n' ' ' < "$TMP/kept.err"))"
  done
done
# Another mount's manifest is not the launcher's.
shim_scaffold_ok || exit 1
FAKE_ROOT_POLLS=0 IT_SETTLE=3 IT_KEEP_MANIFEST="$TMP/kept-other" p_timeout 20 "$TMP/bin/docker" run -it --rm -v "$VD:/run/ai-launcher-not:ro" ai-sandbox >/dev/null 2>&1
[[ ! -e "$TMP/kept-other" ]] && pass "another mount's manifest is not kept" || fail "another mount's manifest is not kept"

# ── Helper runs are labelled but NEVER renamed or detached ─────────────────────
# seed_workcopy_volume's copy container and repo.sh's seeding containers are
# synchronous and their output is parsed by the caller. Detaching one would
# return an empty result to a script that expected content; renaming two of them
# in the same run would collide outright.
check "helper run: labelled, not renamed, not detached" \
  "run|--label|ai-containers.it-run=unit|--rm|--entrypoint|bash|img|-c|cp -a /src/. /dst/|" \
  "$(shim run --rm --entrypoint bash img -c 'cp -a /src/. /dst/')"

# ── Volumes and networks are labelled so the runner's sweep can find them ──────
check "volume create: labelled" \
  "volume|create|--label|ai-containers.it-run=unit|ai-containers-rvm-g|" \
  "$(shim volume create ai-containers-rvm-g)"
check "network create: labelled" \
  "network|create|--label|ai-containers.it-run=unit|netname|" \
  "$(shim network create netname)"
check "volume rm is passed through untouched (no label injection)" \
  "volume|rm|somevol|" \
  "$(shim volume rm somevol)"
check "an unrelated subcommand is passed through untouched" \
  "ps|-aq|--filter|name=x|" \
  "$(shim ps -aq --filter name=x)"
check "inspect is passed through untouched" \
  "volume|inspect|v|" \
  "$(shim volume inspect v)"

# ── Refusals ───────────────────────────────────────────────────────────────────
# These call $TMP/bin/docker DIRECTLY rather than through shim(), so they need
# the guard in their own right — and here it runs in the OUTER shell, where the
# exit actually stops the file instead of just a substitution.
shim_scaffold_ok || exit 1
# A shim that silently did nothing when misconfigured would run the case against
# an un-renamed, foreground container — i.e. hang, then time out.
out="$(env -u IT_REAL_DOCKER "$TMP/bin/docker" run -it img 2>&1)"; rc=$?
if [[ "$rc" -eq 127 ]] && grep -q 'IT_REAL_DOCKER is unset' <<< "$out"; then
  pass "refuses with 127 when IT_REAL_DOCKER is unset"
else
  fail "refuses with 127 when IT_REAL_DOCKER is unset (rc=$rc, out=$out)"
fi

out="$(IT_REAL_DOCKER="$TMP/bin/nonexistent" "$TMP/bin/docker" run -it img 2>&1)"; rc=$?
if [[ "$rc" -eq 127 ]] && grep -q 'not executable' <<< "$out"; then
  pass "refuses with 127 when IT_REAL_DOCKER is not executable"
else
  fail "refuses with 127 when IT_REAL_DOCKER is not executable (rc=$rc, out=$out)"
fi

# Pointing the shim at itself would exec it over and over, never returning.
# BOUNDED, and the bound is the whole point of this line. The assertion itself
# has been here since the guard was written and is exactly the one the falsify
# backlog asked for -- but a mutant of the guard makes the shim accept the
# self-reference and exec ITSELF, so this command substitution never returns
# and the assertion below is never reached. The oracle hung instead of failing,
# and run.sh scored the mutant UNPROVEN (backlog F22). `env` rather than a
# prefix assignment because p_timeout is a shell function, where a prefix
# assignment's lifetime is a bash-mode detail.
out="$(p_timeout 10 env IT_REAL_DOCKER="$TMP/bin/docker" "$TMP/bin/docker" run -it img 2>&1)"; rc=$?
if [[ "$rc" -eq 124 ]]; then
  fail "refuses when IT_REAL_DOCKER points back at the shim — the shim did not terminate within 10s, i.e. it accepted the self-reference and re-exec'd itself"
elif [[ "$rc" -eq 127 ]] && grep -q 'points back at the shim' <<< "$out"; then
  pass "refuses when IT_REAL_DOCKER points back at the shim"
else
  fail "refuses when IT_REAL_DOCKER points back at the shim (rc=$rc, out=$out)"
fi
# …however that path is spelled (bugs review TST-52). The guard compared the
# directory's name as text with `cd … && pwd`, which resolves `.`, `..` and a
# doubled `/`, so the shim given itself as `bin/./docker`, or under a TMPDIR
# spelled so, exec'd itself without end.
out="$(p_timeout 10 env IT_REAL_DOCKER="$TMP/bin/./docker" "$TMP/bin/docker" run -it img 2>&1)"; rc=$?
if [[ "$rc" -eq 124 ]]; then
  fail "refuses IT_REAL_DOCKER naming the shim by another spelling — the shim did not terminate within 10s, i.e. it re-exec'd itself"
elif [[ "$rc" -eq 127 ]] && grep -q 'points back at the shim' <<< "$out"; then
  pass "refuses IT_REAL_DOCKER naming the shim by another spelling"
else
  fail "refuses IT_REAL_DOCKER naming the shim by another spelling (rc=$rc, out=$out)"
fi

# Without IT_LAUNCH_NAME there is nothing to exec into, but the shim must still
# detach — otherwise a caller that forgot it blocks forever instead of failing.
check "main run without IT_LAUNCH_NAME: still detached, no --name" \
  "run|--label|ai-containers.it-run=unit|-d|-i|--rm|img|" \
  "$(: > "$REC"; env -u IT_LAUNCH_NAME "$TMP/bin/docker" run -it --rm img >/dev/null 2>&1; tr '\n' '|' < "$REC")"

# ── The premise the whole mechanism rests on ───────────────────────────────────
# Scope: the scripts a launcher run can actually reach through the shim. Not
# entrypoint.sh (runs inside the container, never under this PATH) and not
# verify-on-host.sh (a host entry point that calls the runner, never the reverse)
# — constraining those would fail this test for a change that cannot affect the
# shim, and a test that cries wolf gets deleted.
#
# Comments are stripped first. A comment mentioning `docker run -it` — this
# file's own header does exactly that — is prose, not an invocation, and a
# scanner that cannot tell the difference flags the text explaining the rule.
# Layout-tolerant, like run.sh and lib.sh: upstream keeps the engine beside
# tests/, mgd-ai-containers keeps it in base/. Hits are reported by BARE
# filename so the expected value is one string in both repos.
#
# The hit is identified by its CONTENT, not its line number. It used to be pinned
# by number, so every edit above it in sandbox.sh failed this file and every
# comment repeating the number went stale — the churn the repo-wide citation
# rule (tests/test-code-references.sh) exists to end. What the shim relies on is
# that there is exactly one `-it`, that it is sandbox.sh's, and that it sits on
# the `docker run` the shim rewrites; that is what is checked. Flag order is not
# part of the premise, so it is not part of the check.
ENGINE_DIR="$REPO_DIR"
[[ -f "$ENGINE_DIR/sandbox.sh" ]] || ENGINE_DIR="$REPO_DIR/base"
if [[ ! -f "$ENGINE_DIR/sandbox.sh" ]]; then
  fail "cannot locate sandbox.sh at the repo root or in base/ — the premise scan checked nothing"
  printf '\n%d failure(s)\n' "$fails"
  exit "$fails"
fi
reachable=(sandbox.sh sandbox-common.sh repo.sh group.sh tools-lib.sh)
hits=""
for f in "${reachable[@]}"; do
  [[ -f "$ENGINE_DIR/$f" ]] || continue
  while IFS= read -r n; do
    hits="${hits:+$hits }$f:$n"
  done < <(awk '!/^[[:space:]]*#/ && /(^|[[:space:]])-(it|ti)([[:space:]]|$)/ { print NR }' "$ENGINE_DIR/$f")
done
hit_file="${hits%%:*}"; hit_line="${hits#*:}"
check "exactly one -it/-ti in the scripts a launcher run reaches, and it is sandbox.sh's" \
  "sandbox.sh" "$( [[ "$hits" == *" "* ]] && printf '%s' "$hits" || printf '%s' "$hit_file" )"
hit_text=""
[[ "$hit_file" == sandbox.sh && "$hit_line" =~ ^[0-9]+$ ]] \
  && hit_text="$(sed -n "${hit_line}p" "$ENGINE_DIR/sandbox.sh")"
if [[ "$hit_text" == *"docker run "* ]]; then
  pass "that one -it is on sandbox.sh's docker run, the call the shim rewrites"
else
  fail "that one -it is on sandbox.sh's docker run, the call the shim rewrites (the line reads: ${hit_text:-nothing})"
fi
if [[ "$hit_file" != "sandbox.sh" || "$hits" == *" "* ]]; then
  printf '       The shim identifies the container under test by the -it flag.\n'
  printf '       If a second one now exists, either give the new call a distinct\n'
  printf '       marker or teach docker-shim.sh to tell them apart — and update\n'
  printf '       its header, which states this premise as verified.\n'
fi

# The handover wait keys on the verify mount's destination. Passed in any other
# form than the two _bind_add makes (-v, or a --mount record for a path holding
# ':'), or at another path, the shim would stop waiting without a word, and
# cases 450-465 would go back to failing one run in four.
vm="$(grep -c -F -- '_bind_add launcher_verify_flags "$_vdir" /run/ai-launcher ro' "$ENGINE_DIR/sandbox.sh")"
check "sandbox.sh mounts its verify directory at /run/ai-launcher through _bind_add, whose forms the shim waits on" "1" "$vm"

# The scan must be capable of finding a violation, or it is decorative. Prove it
# against a file that has one, rather than trusting a clean result.
printf 'docker run -ti --rm x\n' > "$TMP/violator.sh"
found="$(awk '!/^[[:space:]]*#/ && /(^|[[:space:]])-(it|ti)([[:space:]]|$)/ { print NR }' "$TMP/violator.sh")"
check "the -it scan actually detects a violation" "1" "$found"
# …and must not be fooled by the same text in a comment.
printf '# docker run -it --rm x\n' > "$TMP/commented.sh"
found="$(awk '!/^[[:space:]]*#/ && /(^|[[:space:]])-(it|ti)([[:space:]]|$)/ { print NR }' "$TMP/commented.sh")"
check "the -it scan ignores a commented-out occurrence" "" "$found"

# ── References to that line ─────────────────────────────────────────────────
# A section here used to require every `sandbox.sh:<line>` reference in the repo
# to match the pinned number, because two had sat 30 lines stale. Nothing cites
# it by number any more: tests/test-code-references.sh refuses numbered
# references outright and checks each citation's snippet, sandbox.sh's included.

printf '\n%d failure(s)\n' "$fails"
exit "$fails"
