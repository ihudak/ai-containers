#!/usr/bin/env bash
# summary:  the entrypoint refuses to start when a launcher mount is not the directory sandbox.sh recorded
# tags:     security mounts fast
# requires: docker launcher
#
# A container already running on an overlapping writable tree could swap the
# SOURCE of a launcher overlay/pin for a symlink between sandbox.sh's scan and
# the moment Docker resolves it, so this new container would mount an arbitrary
# host path. sandbox.sh records each launcher mount's source device:inode and
# destination in /run/ai-launcher/manifest (mounted read-only, the anchor), and
# the entrypoint re-checks every mount as root before the agent shell exists.
# The host paths a launch mounts are recorded there too, for the same swap
# (LNCH-27).
#
# The check rests on the launcher knowing the device:inode a container sees.
# Linux engines keep the host's across a bind mount; file-sharing layers (macOS
# Docker Desktop, Colima) do not. On Colima the launcher asks Colima's VM, which
# reports what the containers see (PLAT-3). Where nothing does, the launch goes by
# when each source was last changed; where that does not arrive either, the guard is designed to step aside with a one-line NOTE rather than
# refuse every launch. So
# the case first PROBES which kind of host this is and asserts the behaviour that
# host must have — every branch is a real assertion, none a skip, but for the
# one check of the recorded host paths, which only a host of the first kind
# below makes and the other says it did not:
#
#   verifiable:  the host's ids survive the bind, or Colima's VM reports them.
#                A real launch verifies (no NOTE); a crafted mismatch REFUSES;
#                a wrong anchor notes and proceeds. The working directory and
#                the EXTRA_MOUNTS entry are in the manifest, with the ids the
#                container sees.
#   by times:    on a Mac the ids do not survive, but the time of a change does
#                (Docker Desktop): a real launch
#                verifies (no NOTE). The crafted lists of times are tried on every
#                host where such a time arrives. Docker Desktop passes on the
#                inode as well, so that has to be right, too.
#   not:         a real launch comes up and NOTEs; a crafted mismatch is NOT
#                refused (nothing here can be verified, and a launch must not be
#                blocked for it).
#   all:         an anchor with no manifest to read NOTEs and proceeds.
. "$(dirname "${BASH_SOURCE[0]}")/../lib.sh"
# shellcheck source=tests/portability.sh
. "$(dirname "${BASH_SOURCE[0]}")/../../portability.sh"

host_id() { p_dev_ino "$1" | tr ' ' ':'; }
# What Colima's VM reports for a path, when docker is Colima's (the same test as
# sandbox.sh: `_colima_profile()`); nothing elsewhere.
colima_prof=""
if command -v colima >/dev/null 2>&1; then
  cbase="${COLIMA_HOME:-$HOME/.colima}"
  if [[ "${IT_DOCKER_HOST:-}" == "unix://$cbase/"*/docker.sock ]]; then
    colima_prof="${IT_DOCKER_HOST#"unix://$cbase/"}"; colima_prof="${colima_prof%/docker.sock}"
  fi
fi
vm_id() {
  [[ -n "$colima_prof" ]] || return 0
  printf '%s\0' "$1" | colima ssh -p "$colima_prof" -- xargs -0 stat '--printf=%d:%i' -- 2>/dev/null
}

# ── which kind of host is this? ───────────────────────────────────────────────
# IT_SELINUX_OPT here and in entry_run, as sandbox.sh passes it: an SELinux
# daemon's labelled container cannot stat the probe, which would read as a host
# that does not preserve device:inode
# (tests/integration/run.sh: `resolve_selinux_opt()`).
probe="$(it_scratch)/probe"; mkdir -p "$probe"
ctr="$(docker run --rm --label "$IT_LABEL" ${IT_SELINUX_OPT:+"$IT_SELINUX_OPT"} -v "$probe:/p:ro" --entrypoint stat "$IT_IMAGE" -c '%d:%i' /p 2>/dev/null)"
# id_of: the device:inode the launcher records for a path on this host.
if [[ -n "$ctr" && "$ctr" == "$(host_id "$probe")" ]]; then preserving=1; id_of() { host_id "$1"; }
elif [[ -n "$ctr" && "$ctr" == "$(vm_id "$probe")" ]]; then preserving=1; id_of() { vm_id "$1"; }
else preserving=0; id_of() { host_id "$1"; }; fi
# Whether the time when a folder was last changed arrives, to the nanosecond: then the entrypoint goes by
# that where the numbers do not (Docker Desktop on a Mac).
time_id() { LC_ALL=C stat -c '%.9Z' "$1" 2>/dev/null || LC_ALL=C stat -f '%.9Fc' "$1"; }
times_here=0; t="$(time_id "$probe")"
[[ ! "$t" =~ ^[1-9][0-9]*\.[0-9]{9}$ || "$t" == *0000000 ]] \
  || [[ "$(docker run --rm --label "$IT_LABEL" ${IT_SELINUX_OPT:+"$IT_SELINUX_OPT"} -v "$probe:/p:ro" --entrypoint stat "$IT_IMAGE" -c '%.9Z' /p 2>/dev/null)" != "$t" ]] || times_here=1
# Whether the inode alone does, as with Docker Desktop on a Mac: then it has to be right besides the time.
numbers_here=0; probe_id="$(id_of "$probe")"; [[ -z "$ctr" || "${ctr#*:}" != "${probe_id#*:}" ]] || numbers_here=1
printf '     (this daemon %s device:inode across a bind mount%s)\n' \
  "$([[ "$ctr" == "$(host_id "$probe")" ]] && echo preserves || echo does NOT preserve)" \
  "$([[ "$preserving" == 1 && "$ctr" != "$(host_id "$probe")" ]] && echo "; Colima's VM reports them")"

# ── a real launch with launcher mounts ───────────────────────────────────────
grp="$(it_scratch)/grp"
launcher_engine_in "$grp/proj" || it_finish
export EXTRA_MOUNTS="$grp"
# The launcher removes its verify directory when it exits, so the harness's
# docker keeps a copy of the manifest for the assertion below
# (tests/integration/docker-shim.sh: `IT_KEEP_MANIFEST`).
kept="$(it_scratch)/manifest.kept"
export IT_KEEP_MANIFEST="$kept"
launcher_up open "$grp/proj" || it_finish
unset IT_KEEP_MANIFEST
# By the container's own list of mounts: the launcher, which has ended by now, has removed the directory on the
# host, and with Docker Desktop on a Mac nothing is found at such a mount any more (measured on 4.103.0).
said="$(docker exec "$IT_CID" awk '$5 == "/run/ai-launcher" {print $6}' /proc/self/mountinfo 2>&1)"
if [[ "$said" == ro || "$said" == ro,* ]]; then
  pass "a launch with launcher mounts carries the read-only verify mount"
else
  fail "a launch with launcher mounts carries the read-only verify mount"
  printf '     its options: %s\n     the container: %s\n' "$said" \
    "$(docker inspect -f '{{.State.Status}}, exit {{.State.ExitCode}}, started {{.State.StartedAt}}, ended {{.State.FinishedAt}}' "$IT_CID" 2>&1)"
  docker logs "$IT_CID" 2>&1 | tail -20 | sed 's/^/     /'
fi
# The host paths the launch mounts are in the manifest too, by where each way
# ends: docker resolves a source again seconds after the launch judged it, and
# a concurrent container could swap it for a link in between (LNCH-27). Here
# the EXTRA_MOUNTS entry and the working directory inside it, each with the
# device:inode this container sees at its mount point: the host's own on a
# Linux engine, the VM's on Colima, where the launcher records them from it
# (PLAT-11). Where no ids survive there is nothing to compare.
if [[ "$preserving" == 1 && ! -s "$kept" ]]; then
  fail "the mounted host paths are in the manifest (no manifest was kept at $kept: the harness's docker copies it from a -v mount only)"
elif [[ "$preserving" == 1 ]]; then
  man="$(tr '\0' '\n' < "$kept" \
    | awk 'NR % 3 == 1 {d = $0} NR % 3 == 2 {i = $0} NR % 3 == 0 {print d ":" i " " $0}')"
  miss=""
  for mdst in /workspace/grp /workspace/proj; do
    mid="$(docker exec "$IT_CID" stat -c '%d:%i' "$mdst" 2>/dev/null)"
    [[ -n "$mid" ]] && grep -qxF -- "$mid $mdst" <<<"$man" || miss+=" $mdst($mid)"
  done
  [[ -z "$miss" ]] \
    && pass "the mounted host paths are in the manifest, each as this container sees it" \
    || fail "the mounted host paths are in the manifest (missing or other ids:$miss; manifest: $(tr '\n' ' ' <<<"$man"))"
elif [[ "$numbers_here" == 1 && -s "$kept" ]]; then
  miss=""; man="$(tr '\0' '\n' < "$kept" | awk 'NR % 3 == 2 {i = $0} NR % 3 == 0 {print i " " $0}')"
  for mdst in /workspace/grp /workspace/proj; do
    mid="$(docker exec "$IT_CID" stat -c '%i' "$mdst" 2>/dev/null)"
    [[ -n "$mid" ]] && grep -qxF -- "$mid $mdst" <<<"$man" || miss+=" $mdst($mid)"
  done
  [[ -z "$miss" ]] \
    && pass "the mounted host paths are in the manifest, each with the inode that this container sees" \
    || fail "the mounted host paths are in the manifest (missing or other inodes:$miss; manifest: $(tr '\n' ' ' <<<"$man"))"
else
  printf '     (the mounted host paths in the manifest are asserted only where ids survive a bind or the VM reports them; not here)\n'
fi
# Captured, not piped: see lib.sh. Of a container that is gone there is no log, and so no NOTE in it.
logs="$(docker logs "$IT_CID" 2>&1)" || fail "the launch's log can be read: $logs"
noted=0; if grep -q 'launcher mounts are not verified' <<<"$logs"; then noted=1; fi
if [[ "$preserving" == 1 ]]; then
  [[ "$noted" == 0 ]] \
    && pass "the guard is active here: the launch verified its mounts (no NOTE)" \
    || fail "the guard is active here: the launch verified its mounts — it NOTEd a skip instead"
elif (( times_here )) && [[ "$OSTYPE" == darwin* ]]; then
  [[ "$noted" == 0 ]] \
    && pass "the guard is active here by the times of the mounts: the launch verified them (no NOTE)" \
    || fail "the times of a folder reach a container here, so the launch must verify its mounts by them — it NOTEd a skip instead"
else
  [[ "$noted" == 1 ]] \
    && pass "the guard steps aside here, and the launch says so in one NOTE" \
    || fail "on a non-preserving host the launch must NOTE that mounts are not verified"
fi
sandbox_down "$IT_CID"
unset EXTRA_MOUNTS

# Drive the baked entrypoint directly with a crafted manifest.
d="$(it_scratch)"
# $1=anchor-ok(1/0) $2=entry-ok(1/0) → prints "<rc>\n<output>"
entry_run() {
  local vr dd dev ino manino anchor out rc
  vr="$d/vr$RANDOM"; dd="$d/dd$RANDOM"; mkdir -p "$vr" "$dd"
  IFS=: read -r dev ino < <(id_of "$dd"; echo)
  manino="$ino"; [[ "$2" == 0 ]] && manino=$((ino + 4096))
  printf '%s\0%s\0%s\0' "$dev" "$manino" "/workspace/dd" > "$vr/manifest"
  anchor="$(id_of "$vr")"; [[ "$1" == 0 ]] && anchor="999999:999999"
  out="$(docker run --rm --label "$IT_LABEL" ${IT_SELINUX_OPT:+"$IT_SELINUX_OPT"} \
    -e DEV_CONTAINER_MODE=open -e SANDBOX_UID="$IT_LAUNCH_UID" -e SANDBOX_GID="$IT_LAUNCH_GID" \
    -e SANDBOX_USER=tester -e SANDBOX_GROUP=tester \
    -e AI_LAUNCHER_ANCHOR="$anchor" \
    -v "$vr:/run/ai-launcher:ro" -v "$dd:/workspace/dd" \
    "$IT_IMAGE" 2>&1 </dev/null)"; rc=$?
  printf '%s\n%s' "$rc" "$out"
}

# ── a mount that is not what was recorded ─────────────────────────────────────
res="$(entry_run 1 0)"; rc="${res%%$'\n'*}"; out="${res#*$'\n'}"
if [[ "$preserving" == 1 ]]; then
  if [[ "$rc" -ne 0 ]] && grep -q 'is not the directory it was checked as' <<<"$out" \
     && grep -q 'refusing to' <<<"$out"; then
    pass "a mount that is not what sandbox.sh recorded refuses the launch, naming it"
  else
    fail "a crafted mismatch refuses the launch (rc=$rc, out: $(tr '\n' ' ' <<<"$out"))"
  fi
else
  if ! grep -q 'refusing to' <<<"$out" && grep -q 'does not preserve device/inode' <<<"$out"; then
    pass "here nothing can be verified: a mismatch is noted, never a refused launch"
  else
    fail "a non-preserving host must not refuse (out: $(tr '\n' ' ' <<<"$out"))"
  fi
fi

# ── the anchor itself does not survive → note and proceed ─────────────────────
res="$(entry_run 0 0)"; out="${res#*$'\n'}"
if grep -q 'does not preserve device/inode' <<<"$out" \
   && ! grep -q 'is not the directory it was checked as' <<<"$out"; then
  pass "an anchor that does not survive the mount: noted, not refused"
else
  fail "the skip path notes and does not refuse (out: $(tr '\n' ' ' <<<"$out"))"
fi

# ── the numbers do not survive, but the time of a change does ─────────────────
# So with Colima, and with Docker Desktop on a Mac as far as anybody could say without one: then each mount
# goes by when it, or a thing in it, was last changed (entrypoint.sh: `verify_launcher_mounts()`, the list
# `times`). The anchor here is a wrong one, as if it had not survived, so that it is tried on every host, a
# Linux engine too.
# With NUMBER_OFF the inode of the verify directory arrives, and that of the mount is off by so much.
times_run() {   # <seconds its own time is off> <seconds that of the thing in it is off> [<a command between the list and the start>]
  local vr="$d/vt$RANDOM" dd="$d/dt$RANDOM" rc out anchor=999999:999999 id; mkdir -p "$vr" "$dd"; : > "$dd/thing"
  printf '0\0000\0/workspace/dd\0' > "$vr/manifest"
  if [[ -n "${NUMBER_OFF:-}" ]]; then
    id="$(id_of "$vr")"; anchor="999999:${id#*:}"; id="$(id_of "$dd")"
    printf '999999\0%s\0/workspace/dd\0' "$(( ${id#*:} + NUMBER_OFF ))" > "$vr/manifest"
  fi
  printf '%s\0' "$(time_id "$vr/manifest")" "$(off_by "$(time_id "$dd")" "$1")" "thing=$(off_by "$(time_id "$dd/thing")" "$2")" /workspace/dd > "$vr/times"
  ( cd "$dd" && eval "${3:-:}" )
  out="$(docker run --rm --label "$IT_LABEL" ${IT_SELINUX_OPT:+"$IT_SELINUX_OPT"} \
    -e DEV_CONTAINER_MODE=open -e SANDBOX_UID="$IT_LAUNCH_UID" -e SANDBOX_GID="$IT_LAUNCH_GID" \
    -e SANDBOX_USER=tester -e SANDBOX_GROUP=tester -e AI_LAUNCHER_ANCHOR="$anchor" \
    -v "$vr:/run/ai-launcher:ro" -v "$dd:/workspace/dd" "$IT_IMAGE" 2>&1 </dev/null)"; rc=$?
  printf '%s\n%s' "$rc" "$out"
}
off_by() { printf '%s.%s' "$(( ${1%.*} + $2 ))" "${1#*.}"; }
if (( ! times_here )); then
  printf '     (the time of a change does not reach a container from here to the nanosecond: nothing to try)\n'
else
  while IFS='|' read -r what o1 o2 cmd; do
    res="$(times_run "$o1" "$o2" "$cmd")"; rc="${res%%$'\n'*}"; out="${res#*$'\n'}"
    [[ "$rc" == 0 && "$out" != *'is not the directory it was checked as'* && "$out" != *'does not preserve device/inode'* ]] \
      && pass "by the times a mount is verified: $what" || fail "by the times a mount is verified: $what (rc=$rc, out: $(tr '\n' ' ' <<<"$out"))"
  done <<'GOOD'
nothing was changed since|0|0|
somebody made a file in it before docker mounted it|0|0|touch new
its own time is the one written down|0|60|
GOOD
  while IFS='|' read -r what o1 o2 cmd; do
    res="$(times_run "$o1" "$o2" "$cmd")"; rc="${res%%$'\n'*}"; out="${res#*$'\n'}"
    [[ "$rc" != 0 && "$out" == *'/workspace/dd is not the directory it was checked as (expected last changed at '*'refusing to'* ]] \
      && pass "by the times a mount refuses the launch, and is named: $what" || fail "by the times a mount refuses the launch: $what (rc=$rc, out: $(tr '\n' ' ' <<<"$out"))"
  done <<'BAD'
neither time is the one written down|60|60|
nor is it after somebody gave both of them those dates|-60|-60|touch -d "@$(off_by "$(time_id .)" -60)" . thing 2>/dev/null || touch -t "$(date -r "$(( $(date +%s) - 60 ))" +%Y%m%d%H%M.%S)" . thing
BAD
fi
if (( times_here && numbers_here )); then
  res="$(NUMBER_OFF=0 times_run 0 0)"; rc="${res%%$'\n'*}"; out="${res#*$'\n'}"
  [[ "$rc" == 0 && "$out" != *'is not the directory it was checked as'* && "$out" != *'does not preserve device/inode'* ]] \
    && pass "where the inode arrives as well: with the right one a mount is verified" || fail "with the right inode a mount is verified (rc=$rc, out: $(tr '\n' ' ' <<<"$out"))"
  res="$(NUMBER_OFF=4096 times_run 0 0)"; rc="${res%%$'\n'*}"; out="${res#*$'\n'}"
  [[ "$rc" != 0 && "$out" == *'/workspace/dd is not the directory it was checked as (expected the number '*'refusing to'* ]] \
    && pass "  … and with another one the launch is refused, though the time is the right one" || fail "with another inode the launch is refused (rc=$rc, out: $(tr '\n' ' ' <<<"$out"))"
fi
# A real launch that goes this way: on a Mac with Colima, whose machine this launch is not told of, as it
# would find nothing to ask with Docker Desktop.
if [[ -n "$colima_prof" ]]; then
  # With a repository, of whose .git single files are mounted, too.
  git -c init.defaultBranch=main init -q "$grp/repo" || fail "no repository could be made in $grp"
  # Without the lock on git's settings: the harness gives the container another name, so the launcher takes it for
  # gone and unlocks the files, which changes their times before they are compared below.
  export EXTRA_MOUNTS="$grp" IT_KEEP_MANIFEST="$d/kept" SANDBOX_GIT_LOCK=off
  colima_was="$IT_COLIMA_HOME" IT_COLIMA_HOME="$d/no-colima"
  if launcher_up open "$grp/proj"; then
    logs="$(docker logs "$IT_CID" 2>&1)"
    [[ "$logs" != *'does not preserve device/inode'* && "$logs" != *'not verified against'* ]] \
      && pass "a launch on a Mac that cannot ask Docker's machine verifies its mounts by their times (no NOTE)" \
      || fail "a launch on a Mac by the times (NOTE: $(grep -F NOTE <<<"$logs" | tr '\n' ' '))"
    # The list of that launch, against what this container sees at each destination: its own time, or, where
    # the container has changed a folder by now, that of a thing in it.
    n=0 miss="" files=0
    { IFS= read -r -d '' t
      while IFS= read -r -d '' t && IFS= read -r -d '' things && IFS= read -r -d '' mdst; do
        n=$((n + 1)); got="$(docker exec -u 0 "$IT_CID" stat -c '%.9Z' "$mdst" 2>/dev/null </dev/null)"
        if [[ "$got" != "$t" ]]; then
          for thing in ${things//,/ }; do [[ "$(docker exec -u 0 "$IT_CID" stat -c '%.9Z' "$mdst/${thing%=*}" 2>/dev/null </dev/null)" != "${thing#*=}" ]] || got="$t"; done
        fi
        [[ "$got" == "$t" ]] || miss+=" $mdst($t, seen $got)"
        [[ "$mdst" != /workspace/grp/repo/.git/config ]] || files=1
      done; } < "$d/kept.times"
    [[ "$files" == 1 && -z "$miss" ]] && pass "each of its $n mounts, a repository's config among them, has in the container the time that the launch wrote down" \
      || fail "the times of a launch ($n mounts, the config among them: $files; other ones:$miss)"
    sandbox_down "$IT_CID"
  fi
  unset EXTRA_MOUNTS IT_KEEP_MANIFEST; IT_COLIMA_HOME="$colima_was"
fi

# ── an anchor with no manifest to read → note and proceed, never in silence ──
# sandbox.sh passes the anchor only with the manifest mount, so this is a check
# that cannot run, not one with nothing to do. Under SELinux with
# SELINUX_LABEL=keep a confined container cannot read a manifest in an
# unlabelled ~/.ai-containers, and the entrypoint skipped the check without a
# word. No manifest mount at all reaches the same test on every host.
out="$(docker run --rm --label "$IT_LABEL" \
  -e DEV_CONTAINER_MODE=open -e SANDBOX_UID="$IT_LAUNCH_UID" -e SANDBOX_GID="$IT_LAUNCH_GID" \
  -e SANDBOX_USER=tester -e SANDBOX_GROUP=tester -e AI_LAUNCHER_ANCHOR=1:1 \
  "$IT_IMAGE" 2>&1 </dev/null)"
if grep -q 'manifest cannot be read' <<<"$out" && ! grep -q 'refusing to' <<<"$out"; then
  pass "an anchor with no manifest to read: noted, not refused"
else
  fail "an anchor with no manifest to read must NOTE that nothing is verified (out: $(tr '\n' ' ' <<<"$out"))"
fi

it_finish
