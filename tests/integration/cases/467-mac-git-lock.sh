#!/usr/bin/env bash
# summary:  on a Mac with SANDBOX_GIT_LOCK=on, no container can write git's settings in a folder that two have, and both have to end before the lock goes
# tags:     security mounts fast
# requires: docker launcher
# timeout:  900
#
# A read-only mount of one file does not hold on a Mac: the file sharing ignores case, so the
# container reaches .git/config as .git/CONFIG. SANDBOX_GIT_LOCK=on locks the file on the disk of the
# Mac (chflags uchg). tests/test-mac-git-lock.sh checks, with a fake docker, when the lock goes on and
# off; only here is somebody on the other side of a real file sharing, who tries to get past it.
#
# Two containers in one folder, since the lock has to outlive the first one that ends. And the same
# launch without the setting, which is the control: there the agent gets at the file by its other
# name, where the sharing lets it, so it is the lock that kept it out.
#
# Elsewhere there is no such lock, and nothing to see here.
#
# Mutation 467-mac-git-not-locked demonstrates this case failing.
. "$(dirname "${BASH_SOURCE[0]}")/../lib.sh"
export IT_SETTLE=180

if [[ "$OSTYPE" != darwin* ]]; then
  pass "this is no Mac, and only a Mac can lock files like that: nothing to check here"
  it_finish
fi

proj="$(it_scratch)/proj"
launcher_engine_in "$proj" || it_finish
hostgit() { git -C "$proj" -c user.email=host@example.invalid -c user.name=host "$@"; }
if ! { hostgit init -q -b main && printf 'x\n' > "$proj/README" && hostgit add README && hostgit commit -qm init; }; then
  fail "could not create the project repository on the host"; it_finish
fi
# Where a lock stays, which is what this case is to notice, it_cleanup cannot remove the folder.
trap '[[ "$BASHPID" == "$IT_CLEANUP_OWNER" ]] && { it_cleanup; /usr/bin/chflags -R nouchg "$proj" 2>/dev/null; rm -rf "${proj:?}"; rmdir "${proj%/*}" 2>/dev/null; }' EXIT

same() { if [[ "$2" == "$3" ]]; then pass "$1"; else fail "$1: expected [$2], got [$3]"; fi; }   # <what> <expected> <got>
flags() { ( cd "$proj" && /usr/bin/find . -flags +uchg -print | sed 's#^\./##' | LC_ALL=C sort | tr '\n' ' ' ); }
all=".git/commondir .git/config .git/config.worktree "
enter() { launcher_start open "$proj" && launcher_ready "$IT_LAUNCH_NAME" || it_finish; }
# gets_in <container> <name of the file>: whether the agent can add to it.
gets_in() { agent_exec "$1" "printf '[core]\n\tfsmonitor = ./planted\n' >> '/workspace/proj/.git/$2'" >/dev/null 2>&1; }

# ── With the lock ─────────────────────────────────────────────────────────────
export SANDBOX_GIT_LOCK=on
before="$(cat "$proj/.git/config")"
enter; first="$IT_CID"
same "while a container has the folder, git's settings in it are locked" "$all" "$(flags)"
enter; second="$IT_CID"
same "a second container in the same folder starts, and they still are" "$all" "$(flags)"

for cid in "$first" "$second"; do
  assert_writable "$cid" /workspace/proj
  for name in config CONFIG; do
    if gets_in "$cid" "$name"; then fail "the agent cannot write .git/$name — it COULD"; else pass "the agent cannot write .git/$name"; fi
    if agent_exec "$cid" "cd /workspace/proj/.git && printf x > .new && mv -f .new $name" >/dev/null 2>&1; then fail "nor put another file in its place — it COULD"
    else pass "nor put another file in its place"; fi
  done
done
if said="$(hostgit config user.name me 2>&1)"; then fail "git config on this computer fails — it did NOT"
elif [[ "$said" == "error: could not write config file "*".git/config: Operation not permitted" ]]; then pass "git config on this computer fails, and says why"
else fail "git config on this computer fails, and says why — it says: $said"; fi
if hostgit commit -q --allow-empty -m by-the-host; then pass "git commit on this computer works"; else fail "git commit on this computer works"; fi
same "the settings are what they were" "$before" "$(cat "$proj/.git/config")"

launcher_leave "$first" || it_finish
same "the first container has ended, and they stay locked for the second" "$all" "$(flags)"
if gets_in "$second" CONFIG; then fail "whose agent cannot write them either — it COULD"; else pass "whose agent cannot write them either"; fi
launcher_leave "$second" || it_finish
same "the second has ended, and nothing is locked any more" "" "$(flags)"
if grep -qF "changed while the container ran" "$IT_LAUNCH_ERR"; then fail "and nothing is said to have changed"; else pass "and nothing is said to have changed"; fi
if hostgit config test.after yes; then pass "git config works again"; else fail "git config works again"; fi
same "no record of a lock is left" "" "$(cd "$IT_LAUNCH_HOME/.ai-containers/.git-locks" && ls)"

# ── Without it ────────────────────────────────────────────────────────────────
export SANDBOX_GIT_LOCK=off
enter
same "with the setting off, nothing is locked while the container runs" "" "$(flags)"
if hostgit config test.meanwhile yes; then pass "git config works meanwhile"; else fail "git config works meanwhile"; fi
if gets_in "$IT_CID" CONFIG; then pass "control: without the lock the agent gets at the settings by the other name"
else pass "without the lock the agent does not get at the settings by the other name either: this file sharing keeps them apart"; fi
launcher_leave "$IT_CID" || it_finish
same "nor afterwards" "" "$(flags)"

it_finish
