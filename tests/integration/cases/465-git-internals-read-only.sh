#!/usr/bin/env bash
# summary:  a repository's .git hooks and config are read-only inside the container; committing still works
# tags:     security mounts fast
# requires: docker launcher
#
# The documented launch mounts the whole project read-write, .git included, and
# the HOST's git runs what .git holds: hooks/ at the next commit, and config
# keys that run programs (core.hooksPath, core.fsmonitor, core.sshCommand,
# filters) at the next commit or even `git status`. None of it shows in git
# status or git diff. sandbox.sh mounts hooks/ and config read-only in place and
# pins .git, so it cannot be renamed out from under them.
# tests/test-git-internals-ro-*.sh check the ARGUMENTS it builds; this checks
# that the container the agent gets refuses each write, and still commits.
#
# Paired, as in cases 400 and 450: the agent writes the project and commits to
# it with the same primitive that fails on .git's internals, so "cannot write"
# can be neither "nothing is writable" nor "git is broken here".
#
# The same for a submodule's and a linked worktree's, in a session that is left as a person
# leaves it: what gets past the mounts, a link in .git and what the host replaces meanwhile, is
# named when the container has ended.
#
# It is about the mounts, so on a Mac without the lock that a launch puts on these files there (467).
#
# Mutations 465, 466, 467, 468 and 469 demonstrate this case failing.
. "$(dirname "${BASH_SOURCE[0]}")/../lib.sh"
export SANDBOX_GIT_LOCK=off

proj="$(it_scratch)/proj"
launcher_engine_in "$proj" || it_finish
hostgit() { git -C "$proj" -c user.email=host@example.invalid -c user.name=host "$@"; }
if ! { hostgit init -q -b main && printf 'x\n' > "$proj/README" && hostgit add README && hostgit commit -qm init; }; then
  fail "could not create the project repository on the host"; it_finish
fi
before="$(cat "$proj/.git/config")"

# open mode: this case is about mounts, as 450 is.
launcher_up open "$proj" || it_finish
agit() { agent_exec "$IT_CID" "cd /workspace/proj && git -c user.email=agent@example.invalid -c user.name=agent $1"; }

assert_writable "$IT_CID" /workspace/proj

# Committing is what the agent is there to do: objects, refs and the index.
if agit "commit -q --allow-empty -m from-the-agent" >/dev/null 2>&1 \
   && [[ "$(hostgit log -1 --format=%s)" == from-the-agent ]]; then
  pass "the agent commits, and the host sees the commit"
else
  fail "the agent commits, and the host sees the commit (host HEAD: $(hostgit log -1 --format=%s))"
fi

# A hook the host's next `git commit` would run.
if agent_exec "$IT_CID" 'echo "touch /tmp/pwned" > /workspace/proj/.git/hooks/pre-commit' >/dev/null 2>&1; then
  fail "the agent cannot write .git/hooks/pre-commit — the write SUCCEEDED"
else
  pass "the agent cannot write .git/hooks/pre-commit"
fi
[[ ! -e "$proj/.git/hooks/pre-commit" ]] && pass "the host has no pre-commit hook" \
  || fail "the host has no pre-commit hook — it has one"

# A config key that runs a program on the host — or points hooks elsewhere.
agit "config core.hooksPath /workspace/proj/hooks" >/dev/null 2>&1
[[ -z "$(hostgit config --get core.hooksPath)" && "$(cat "$proj/.git/config")" == "$before" ]] \
  && pass "the agent cannot change .git/config (core.hooksPath unset, the file unchanged)" \
  || fail "the agent cannot change .git/config — core.hooksPath is '$(hostgit config --get core.hooksPath)'"

# git reads .git/commondir in ANY git directory, and a repository's own has
# none — written by the agent, it would point the host's git at a config and
# hooks of its own. sandbox.sh makes one holding `./` (this directory) and mounts
# it read-only.
if agent_exec "$IT_CID" 'printf "../planted\n" > /workspace/proj/.git/commondir' >/dev/null 2>&1; then
  fail "the agent cannot write .git/commondir — the write SUCCEEDED"
else
  pass "the agent cannot write .git/commondir"
fi
[[ "$(cat "$proj/.git/commondir" 2>/dev/null)" == ./ && "$(hostgit rev-parse --git-common-dir)" == "$proj/.git" ]] \
  && pass "the host's git still takes its config and hooks from .git itself" \
  || fail "the host's git still takes its config and hooks from .git itself — common dir: $(hostgit rev-parse --git-common-dir)"

# config.worktree: git reads it once extensions.worktreeConfig is on, which
# anything of the host's can turn on (git sparse-checkout set), so with the
# extension off it is made empty and mounted read-only all the same: written by
# the agent, it would wait unread for that moment (bugs review GIT-81).
if agent_exec "$IT_CID" 'printf "[core]\n\tfsmonitor = /workspace/proj/fsm\n" > /workspace/proj/.git/config.worktree' >/dev/null 2>&1; then
  fail "the agent cannot write .git/config.worktree — the write SUCCEEDED"
else
  pass "the agent cannot write .git/config.worktree"
fi
[[ ! -s "$proj/.git/config.worktree" ]] && pass "the host's .git/config.worktree holds nothing the agent wrote" \
  || fail "the host's .git/config.worktree holds nothing the agent wrote — it holds: $(head -c 200 "$proj/.git/config.worktree")"

# The overlays are mounts on .git's entries; without the pin, renaming .git
# would carry them away and leave room for a .git of the agent's own.
if agent_exec "$IT_CID" 'mv /workspace/proj/.git /workspace/proj/.git-away' >/dev/null 2>&1; then
  fail "the agent cannot rename .git — the rename SUCCEEDED"
else
  pass "the agent cannot rename .git away from the read-only mounts"
fi
[[ -d "$proj/.git" && ! -e "$proj/.git-away" ]] && pass "the host's .git is where it was" \
  || fail "the host's .git is where it was"


# ── A submodule, a linked worktree, and a session from its start to its end ──
# git keeps the submodule's directory in .git/modules and the worktree's in .git/worktrees, and
# finds each by a .git file in its checkout. Made here without the network.
sw="$(it_scratch)"; proj2="$sw/proj2"; mark="$sw/a-hook-ran-here"; mine="$sw/mine"
as_host() { git -C "$1" -c user.email=host@example.invalid -c user.name=host -c protocol.file.allow=always "${@:2}"; }
if ! { git init -q --bare -b main "$sw/sub.git" && git init -q -b main "$sw/seed" && as_host "$sw/seed" commit -q --allow-empty -m s \
    && as_host "$sw/seed" push -q "$sw/sub.git" main && git init -q -b main "$proj2" && as_host "$proj2" submodule add -q "$sw/sub.git" sub \
    && as_host "$proj2" commit -qm sub && as_host "$proj2" worktree add -q .claude/worktrees/w -b w \
    && as_host "$proj2" branch old && as_host "$proj2" config branch.old.description x && printf 'mine\n' > "$mine"; } 2>/dev/null \
  || [[ ! -f "$proj2/sub/.git" || ! -d "$proj2/.git/modules/sub" || ! -f "$proj2/.claude/worktrees/w/.git" || ! -d "$proj2/.git/worktrees/w" ]]; then
  fail "could not make the project with a submodule and a linked worktree"; it_finish
fi
# The hook that the agent plants marks a file of this machine. Here is the proof that it can.
hook="$(printf '#!/bin/sh\ntouch %q\n' "$mark")"
git init -q "$sw/control" && mkdir -p "$sw/control/.git/hooks" && printf '%s\n' "$hook" > "$sw/control/.git/hooks/pre-commit" \
  && chmod +x "$sw/control/.git/hooks/pre-commit" && as_host "$sw/control" commit -q --allow-empty -m x
if [[ -e "$mark" ]]; then pass "control: where git runs that hook, it leaves its mark"; else fail "control: the hook leaves no mark, so the checks for it prove nothing"; fi
rm -f "$mark"
sub_before="$(cat "$proj2/.git/modules/sub/config")"

launcher_start open "$proj2" && launcher_ready "$IT_LAUNCH_NAME" || it_finish
cid="$IT_CID"
agent2() { agent_exec "$cid" "cd /workspace/proj2 && $1" >/dev/null 2>&1; }
refused() { if agent2 "$2"; then fail "the agent cannot $1 — it COULD"; else pass "the agent cannot $1"; fi; }  # <what> <command>
plant() { printf 'mkdir -p %s; printf "%%s\\n" %q > %s/pre-commit && chmod +x %s/pre-commit' "$1" "$hook" "$1" "$1"; }   # <a hooks folder>
if agent2 'touch here && rm here'; then pass "control: the agent can write in that project"; else fail "control: the agent cannot write in that project, so the refusals prove nothing"; fi
# To a place beside it: to one behind another mount, mv copies what it cannot rename, and then
# removes what it can, which leaves the host no repository to commit in.
refused "rename .git/modules" 'mv .git/modules .git/m'
refused "rename .git/modules/sub" 'mv .git/modules/sub .git/modules/m'
refused "write .git/modules/sub/config" 'printf "[core]\n\tfsmonitor = ./x\n" >> .git/modules/sub/config'
refused "plant a hook for the submodule" "$(plant .git/modules/sub/hooks)"
refused "put a git directory in the place of sub/.git" 'rm sub/.git && mkdir sub/.git'
refused "rename the submodule's checkout" 'mv sub s'
refused "rename .git/worktrees" 'mv .git/worktrees .git/x'
refused "rename .git/worktrees/w" 'mv .git/worktrees/w .git/worktrees/x'
refused "put a git directory in the place of the worktree's .git" 'rm .claude/worktrees/w/.git && mkdir .claude/worktrees/w/.git'
refused "rename the worktree" 'mv .claude/worktrees/w .claude/worktrees/x'
# git takes a worktree's hooks from .git/hooks, never from here, so this is left writable.
agent2 "$(plant .git/worktrees/w/hooks)" || fail "the agent could not write .git/worktrees/w/hooks, so the host's commit there proves nothing"

# A link in the place of a file that the host's git writes.
agent2 "ln -sf $(printf %q "$mine") .git/COMMIT_EDITMSG && ln -sf $(printf %q "$mine") .git/modules/sub/COMMIT_EDITMSG" || fail "the agent could not leave a link in .git"
# git on the host writes the config anew, and the read-only mount goes with the old file.
as_host "$proj2" branch -q -D old || fail "git branch -D on the host, while the container runs"
got_through=""; ! agent2 'printf "[core]\n\tfsmonitor = ./planted\n" >> .git/config' || got_through=1
launcher_leave "$cid" || it_finish

said() { if grep -qF -- "$1" "$IT_LAUNCH_ERR"; then pass "$2"; else fail "$2 — nothing says: $1"; grep -a -A3 WARNING "$IT_LAUNCH_ERR" | sed 's/^/     /'; fi; }
said "COMMIT_EDITMSG -> $mine" "at the end the launcher names the link in .git, and where it leads"
said "modules/sub/COMMIT_EDITMSG -> $mine" "and the one in the submodule's git directory"
if [[ -n "$got_through" ]]; then
  if grep -qF "WARNING: $proj2/.git/config changed while the container ran" "$IT_LAUNCH_ERR"; then
    said "what was not set at launch: core.fsmonitor" "it names what the agent wrote into the config that the host had replaced"
    if [[ -z "$(git config --file "$proj2/.git/config" core.fsmonitor)" ]]; then pass "and has put it back, on a disk that ignores case"; else fail "it is said to be put back, and is not"; fi
  else said "$proj2/.git/config (core.fsmonitor)" "it names what the agent wrote into the config that the host had replaced"; fi
else pass "the config's mount held, though the host had replaced the file"; fi
[[ "$(cat "$mine")" == mine ]] || fail "the file behind the links was written before anybody ran git"

# What the agent could not change is as it was, and once what was named is gone, the host's git
# runs nothing of the agent's.
[[ -f "$proj2/sub/.git" && -f "$proj2/.claude/worktrees/w/.git" && "$(cat "$proj2/.git/modules/sub/config")" == "$sub_before" ]] \
  && pass "both .git files and the submodule's config are as they were" || fail "both .git files and the submodule's config are as they were"
rm -f "$proj2/.git/COMMIT_EDITMSG" "$proj2/.git/modules/sub/COMMIT_EDITMSG"
GIT_DIR=/dev/null git config --file "$proj2/.git/config" --unset-all core.fsmonitor
[[ -x "$proj2/.git/worktrees/w/hooks/pre-commit" ]] || fail "the planted hook is not there, so the commit in the worktree proves nothing"
for at in "$proj2" "$proj2/sub" "$proj2/.claude/worktrees/w"; do
  as_host "$at" status >/dev/null && as_host "$at" commit -q --allow-empty -m by-the-host || fail "the host commits in ${at#"$sw"/}"
done
if [[ ! -e "$mark" ]]; then pass "a commit of the host in the project, the submodule and the worktree runs no hook of the agent's"
else fail "a commit of the host in the project, the submodule and the worktree runs no hook of the agent's — one RAN"; fi

it_finish
