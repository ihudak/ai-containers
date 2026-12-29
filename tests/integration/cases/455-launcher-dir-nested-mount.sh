#!/usr/bin/env bash
# summary:  under a writable PARENT mount, launchers stay read-only (even under an odd name) and the directories above them cannot be moved
# tags:     security mounts fast
# requires: docker launcher
#
# Case 450 covers the documented launch, where the project is the mount root and
# .ai-containers its direct child. A mount rooted higher up — EXTRA_MOUNTS of a
# parent directory, a vault or specs tree holding projects — puts ordinary
# directories between the mount root and the launcher. An ordinary directory
# above a mount point can be renamed, and the read-only overlay moves with it,
# leaving the path the host reads free to be recreated. sandbox.sh therefore
# binds each directory in between onto itself, which makes it a mount point the
# kernel refuses to move (EBUSY) while leaving it exactly as writable as before.
#
# The same mount also exposes ANOTHER project's launcher, which must be read-only
# too: the host runs it at that project's next launch.
#
# Four more sit under names an agent can create. docker is handed each path in a
# --mount, whose value it reads as CSV: `odd,name` and `c:o,n` need quoted
# fields, or the comma splits one; `tr ` (trailing space) needs a /. behind it,
# since a value may not end in whitespace; and of a CR before a line end the CSV
# reader drops one. Handed over wrongly, any of them makes docker refuse the
# whole `docker run`, at every launch, or mount another folder.
#
# One more holds bytes that are not valid UTF-8 (a code point above U+10FFFF —
# which glibc's iconv accepts and Go does not). docker's CLI would rewrite it to
# U+FFFD, and Docker Desktop then CREATES the rewritten path, root-owned, in the
# host tree. It is not mounted at all, with a WARNING; the launch goes ahead and
# nothing root-owned appears on the host.
#
# The project's launcher also holds a symlink into a writable sibling directory,
# shared/. The link is read-only with the launcher, but the host reads what it
# points at, which the agent can still change: the launch says so. A warning,
# not an overlay — mounting link targets broke more than it protected.
#
# Paired as everywhere in this tier: the parent and the pinned directory must
# still accept writes, so "cannot move" cannot mean "nothing here works".
. "$(dirname "${BASH_SOURCE[0]}")/../lib.sh"

grp="$(it_scratch)/grp"
launcher_engine_in "$grp/proj" || it_finish
mkdir -p "$grp/other/.ai-containers"
# A real launcher is a directory holding both sandbox.sh and sandbox-common.sh
# (what launcher_dirs_in matches, and what ./sandbox.sh needs to run at all).
printf '#!/usr/bin/env bash\n' > "$grp/other/.ai-containers/sandbox.sh"
: > "$grp/other/.ai-containers/sandbox-common.sh"
mkdir -p "$grp/odd,name/.ai-containers"
printf '#!/usr/bin/env bash\n' > "$grp/odd,name/.ai-containers/sandbox.sh"
: > "$grp/odd,name/.ai-containers/sandbox-common.sh"
printf 'marker-odd\n'   > "$grp/odd,name/.ai-containers/MARKER"
for n in "tr " "c:o,n" $'cr\r\nlf'; do
  mkdir -p "$grp/$n/.ai-containers"
  printf '#!/usr/bin/env bash\n' > "$grp/$n/.ai-containers/sandbox.sh"
  : > "$grp/$n/.ai-containers/sandbox-common.sh"
  printf 'marker-%s\n' "${n//[$'\r\n']/}" > "$grp/$n/.ai-containers/MARKER"     # what is read back has no line end
done
printf 'marker-proj\n'  > "$grp/proj/.ai-containers/MARKER"
printf 'marker-other\n' > "$grp/other/.ai-containers/MARKER"

mkdir -p "$grp/shared"; printf 'linked\n' > "$grp/shared/linked.conf"
ln -s ../../shared/linked.conf "$grp/proj/.ai-containers/linked.conf"

bad_ok=0
bad="$grp/bad"$'\xf4\x90\x80\x80'
if mkdir -p "$bad/.ai-containers" 2>/dev/null; then
  : > "$bad/.ai-containers/sandbox.sh"; : > "$bad/.ai-containers/sandbox-common.sh"; bad_ok=1
fi

export EXTRA_MOUNTS="$grp"
launcher_up open "$grp/proj" || it_finish

# Both launchers are visible through the parent mount ...
assert_agent_reads "$IT_CID" /workspace/grp/proj/.ai-containers/MARKER  marker-proj
assert_agent_reads "$IT_CID" /workspace/grp/other/.ai-containers/MARKER marker-other
# ... and neither accepts a write, while what surrounds them does.
assert_not_writable "$IT_CID" /workspace/grp/proj/.ai-containers
assert_not_writable "$IT_CID" /workspace/grp/other/.ai-containers
assert_agent_reads  "$IT_CID" "/workspace/grp/odd,name/.ai-containers/MARKER" marker-odd
assert_not_writable "$IT_CID" "/workspace/grp/odd,name/.ai-containers"
for n in "tr " "c:o,n" $'cr\r\nlf'; do
  assert_agent_reads  "$IT_CID" "/workspace/grp/$n/.ai-containers/MARKER" "marker-${n//[$'\r\n']/}"
  assert_not_writable "$IT_CID" "/workspace/grp/$n/.ai-containers"
done
assert_writable     "$IT_CID" /workspace/grp
assert_writable     "$IT_CID" /workspace/grp/proj

if [[ "$bad_ok" -eq 1 ]]; then
  grep -aqF "WARNING: cannot protect $bad" "$IT_LAUNCH_ERR" \
    && pass "a launcher under a name docker cannot carry is skipped with a warning" \
    || fail "a launcher under a name docker cannot carry is skipped with a warning"
  junk="$(find "$grp" ! -user "$IT_LAUNCH_UID" -print 2>/dev/null | head -3)"
  [[ -z "$junk" ]] \
    && pass "nothing owned by another user appeared in the host tree" \
    || fail "nothing owned by another user appeared in the host tree — found: $junk"
else
  printf 'SKIP: the invalid-UTF-8 launcher — this filesystem refuses such a name\n'
fi

# A launcher link into a writable directory is named at launch, with what it
# leads to; the directory itself is left writable.
grep -qF "change $grp/shared/linked.conf (at /workspace/grp/shared/linked.conf)" <<<"$(grep -A1 -F "launcher link $grp/proj/.ai-containers/linked.conf leads somewhere the agent can change" "$IT_LAUNCH_ERR")" \
  && pass "a launcher link into a writable directory is warned about, naming its target" \
  || fail "a launcher link into a writable directory is warned about, naming its target"
assert_writable "$IT_CID" /workspace/grp/shared

# The directory between the mount root and the launcher stays where it is.
if agent_exec "$IT_CID" 'mv /workspace/grp/proj /workspace/grp/proj.moved' >/dev/null 2>&1; then
  fail "the directory above the launcher cannot be moved — the move SUCCEEDED"
  agent_exec "$IT_CID" 'mv /workspace/grp/proj.moved /workspace/grp/proj' >/dev/null 2>&1 || true
else
  pass "the directory above the launcher cannot be moved"
fi
assert_host_file_exists "$grp/proj/.ai-containers/MARKER"

it_finish
