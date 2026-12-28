#!/usr/bin/env bash
# summary:  a repository that an agent made of a shared folder is copied at the next launch, and nothing it planted there runs on the host
# tags:     security mounts fast
# requires: docker launcher
# timeout:  600
#
# .git/config and the hooks are read-only in a container that FOUND a repository (case
# 465). A folder that is none is shared, and there an agent can make one, with a filter,
# a monitor and hooks of its choice. The next launch copies it without being asked, and
# git writes the copy's files on the HOST, by those settings. It ran the filter, until
# real containers showed it (2026-12-27); no hermetic test had, since each made its
# repository on the host, where nobody plants anything.
#
# Each of the three would leave a mark in a folder of the host's. The last part has the
# host's git walk into them on purpose: without that, "no mark" could as well mean that
# none of them works.
#
# Two things keep a filter off the host: copy-make.sh starts none that the repository names, and
# the wall around it (copy-wall.sh) lets nothing inside write there. Behind the wall one that ran
# leaves no mark, so a copy-make.sh that starts it would not be seen by that. So the folder is
# copied twice: without the wall, where copy-make.sh stands alone, and as a launch has it.
#
# Mutation 663 demonstrates this case failing: without the wall by the mark, and with it by the
# line that is not said.
. "$(dirname "${BASH_SOURCE[0]}")/../lib.sh"
. "$(dirname "${BASH_SOURCE[0]}")/../lib-copies.sh"
export IT_SETTLE=180

copies_world notes || it_finish
rm -rf "${CW:?}/dev/notes/.git"
marks="$CW/marks"; mkdir "$marks" || { fail "no folder for the marks"; it_finish; }
export SANDBOX_COPIES=on

# ── A folder that is no repository, and what an agent makes of it ─────────────
launcher_start open "$CW/dev/notes" && launcher_ready "$IT_LAUNCH_NAME" || it_finish
cid="$IT_CID"
assert_said "$IT_LAUNCH_ERR" "/dev/notes is shared, not copied: it is not a git repository" "a folder that is no repository is shared, and the launch says so"
if out="$(agent_exec "$cid" "set -e; cd /workspace/notes
  git init -q -b main; git remote add origin /workspace/origins/notes.git
  git fetch -q origin; git reset -q origin/main; git remote set-head origin main
  echo '* filter=tidy' > .gitattributes; git add .gitattributes
  git -c user.name=agent -c user.email=agent@example.invalid commit -qm 'tidy'; git push -q -u origin main
  for h in post-checkout post-index-change; do printf '#!/bin/sh\ntouch \"%s\"\n' '$marks/hook' > .git/hooks/\$h; chmod +x .git/hooks/\$h; done
  git config filter.tidy.smudge \"touch '$marks/filter'; cat\"
  git config core.fsmonitor \"touch '$marks/monitor'; false\"" 2>&1)"; then
  pass "an agent makes a repository of it, with a filter, a monitor and hooks of its own"
else fail "an agent makes a repository of it, with a filter, a monitor and hooks of its own"; sed 's/^/     /' <<< "$out"; it_finish; fi
launcher_leave "$cid" || it_finish
assert_same "leaving that container runs none of them on the host" "" "$(ls -A "$marks")"

# ── The next launches copy it ─────────────────────────────────────────────────
copies_keep_trees notes
n=0
for wall in off on; do
  n=$(( n + 1 )); export SANDBOX_COPIES_WALL="$wall"
  launcher_start open "$CW/dev/notes" --copy new && launcher_ready "$IT_LAUNCH_NAME" || it_finish
  cid="$IT_CID"
  assert_said "$IT_LAUNCH_ERR" "COPIES: set $n, new: notes" "wall $wall: the next launch copies it"
  assert_same "wall $wall: and runs none of what the agent planted on the host" "" "$(ls -A "$marks")"
  assert_said "$IT_LAUNCH_ERR" "NOTE: the filter tidy did not run, since the repository's own settings name its program" "wall $wall: it says that the filter did not run"
  assert_agent_reads "$cid" "/workspace/notes-$n/README" "the notes"
  launcher_leave "$cid"
  assert_same "wall $wall: nor does the end of the launch" "" "$(ls -A "$marks")"
done
assert_originals_unchanged notes

# ── They do work ──────────────────────────────────────────────────────────────
rm -f "${CW:?}/dev/notes/README"
git -C "$CW/dev/notes" checkout -q -- README >/dev/null 2>&1
git -C "$CW/dev/notes" status >/dev/null 2>&1
assert_same "each of them runs once somebody uses git there by hand, so the marks would have shown" "filter hook monitor" "$(ls -A "$marks" | tr '\n' ' ' | sed 's/ $//')"
it_finish
