#!/usr/bin/env bash
# summary:  the vault's .obsidian is read-only inside the container; the vault around it is not
# tags:     security mounts fast
# requires: docker launcher
#
# Obsidian runs the community plugins in <vault>/.obsidian/plugins/ that
# .obsidian/community-plugins.json names, unsandboxed, with the user's rights,
# and reads their settings beside them. VAULT_PATH mounted the vault read-write,
# so an agent could add or replace a plugin, and Obsidian ran it on the host at
# its next load of the vault (bugs review LNCH-36). sandbox.sh mounts .obsidian
# again, :ro, inside the writable vault. tests/test-launcher-dir-ro.sh (T96)
# checks the ARGUMENTS it builds against a fake docker; this checks that the
# container the agent gets actually refuses the write.
#
# Paired, as in case 450: the vault's own notes folder proves the write path
# works with the same primitive, and the markers prove both mounts exist, so
# "not writable" cannot be "not there" or "/workspace is broken".
. "$(dirname "${BASH_SOURCE[0]}")/../lib.sh"

vault="$(it_scratch)/vault"
mkdir -p "$vault/notes" "$vault/.obsidian/plugins/p" || { fail "scaffold: mkdir $vault"; it_finish; }
printf 'marker-vault\n'    > "$vault/notes/MARKER"
printf 'marker-obsidian\n' > "$vault/.obsidian/MARKER"
# What Obsidian reads at its next load of the vault.
printf '["p"]\n' > "$vault/.obsidian/community-plugins.json"
printf '// plugin p (case 470)\n' > "$vault/.obsidian/plugins/p/main.js"
before="$(cat "$vault/.obsidian/community-plugins.json")"
export VAULT_PATH="$vault"

# open mode: this case is about mounts; see case 400 for why the mode is not.
launcher_up open || it_finish

assert_agent_reads "$IT_CID" /workspace/vault/notes/MARKER     marker-vault
assert_agent_reads "$IT_CID" /workspace/vault/.obsidian/MARKER marker-obsidian

assert_writable     "$IT_CID" /workspace/vault/notes
assert_not_writable "$IT_CID" /workspace/vault/.obsidian
assert_not_writable "$IT_CID" /workspace/vault/.obsidian/plugins/p

# The threat itself, not just a new file: enabling a plugin Obsidian would run.
if agent_exec "$IT_CID" 'printf "[\"p\",\"evil\"]\n" > /workspace/vault/.obsidian/community-plugins.json' >/dev/null 2>&1
then fail "agent cannot rewrite .obsidian/community-plugins.json — the write SUCCEEDED"
else pass "agent cannot rewrite .obsidian/community-plugins.json"; fi
[[ "$(cat "$vault/.obsidian/community-plugins.json")" == "$before" ]] \
  && pass "the host's community-plugins.json is unchanged" \
  || fail "the host's community-plugins.json is unchanged — it now reads: $(tr '\n' ' ' <"$vault/.obsidian/community-plugins.json")"

it_finish
