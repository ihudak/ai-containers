#!/usr/bin/env bash
# summary:  ~/.claude/sessions is each container's own, and the rest of ~/.claude the group's
# tags:     groups fast
# requires: docker launcher
#
# Claude Code keeps a file there for each open session, named by its process id
# alone. Every container counts those from 1, so two of a group had the same name
# for two sessions: the one written last stood there, and the other was missing
# from `claude agents --json`. The launcher puts a tmpfs over the group's folder.
#
# Two containers at once, each with a file of one name, as two Claudes with one
# process id write them. That neither sees the other's would be true as well where
# ~/.claude is not mounted at all, so the same two have to share a file beside it.
. "$(dirname "${BASH_SOURCE[0]}")/../lib.sh"

launcher_prepare || it_finish
# .claude is only mounted when claude-code is enabled; the minimal conf has it off.
launcher_conf claude-code=ON || it_finish

export AI_CONTAINER_GROUP=sess
group_dir="$IT_LAUNCH_HOME/.ai-containers/sess/.claude"
at="$IT_LAUNCH_HOME_IN/.claude"
# What a container of before left there.
mkdir -p "$group_dir/sessions"
printf 'before\n' > "$group_dir/sessions/207.json"

check_own() {  # $1=cid $2=which
  local got
  got="$(agent_exec "$1" "stat -f -c %T '$at/sessions'; stat -c '%a %u %g' '$at/sessions'; ls -A '$at/sessions'" 2>&1 | tr '\n' ' ')"
  if [[ "$got" == "tmpfs 700 $IT_LAUNCH_UID $IT_LAUNCH_GID " ]]; then
    pass "$2: the folder is in memory, the sandbox user's alone, and empty"
  else
    fail "$2: the folder is in memory, the sandbox user's alone, and empty — got '$got'"
  fi
}

launcher_up open || it_finish
a="$IT_CID"
launcher_up open || it_finish
b="$IT_CID"
check_own "$a" "the first container"
check_own "$b" "the second container"

agent_exec "$a" "printf 'a\n' > '$at/sessions/207.json'; printf 'shared\n' > '$at/it-shared'" >/dev/null 2>&1
agent_exec "$b" "printf 'b\n' > '$at/sessions/207.json'" >/dev/null 2>&1
assert_agent_reads "$a" "$at/sessions/207.json" a
assert_agent_reads "$b" "$at/sessions/207.json" b
assert_agent_reads "$b" "$at/it-shared" shared
if [[ "$(cat "$group_dir/sessions/207.json")" == before && "$(ls -A "$group_dir/sessions")" == 207.json ]]; then
  pass "what the group's folder holds is not touched"
else
  fail "what the group's folder holds is not touched — $(ls -A "$group_dir/sessions" | tr '\n' ' ')"
fi
sandbox_down "$a"; sandbox_down "$b"

launcher_up open || it_finish
check_own "$IT_CID" "the next container"

it_finish
