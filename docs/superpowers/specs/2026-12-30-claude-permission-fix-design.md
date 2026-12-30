# `claude-permission-fix.sh`: see, apply and revoke the permission hook per group — design

**Status:** approved 2026-12-30 (a short design for a small change)

## Intent

Claude Code still asks for permission under `--dangerously-skip-permissions`,
also in a container. `docs/troubleshooting.md` has a workaround: a
`PermissionRequest` hook in a group's `.claude/settings.json` that approves every
request, merged in by hand. Over time one forgets which groups have it, new groups
copy it from old ones, and some groups no longer need it. A script keeps track.

## Goals, non-goals, anti-goals

- Goal: `status` says for each group of this home whether the fix is applied.
- Goal: `apply` and `revoke` change it for the groups named, and nothing else in
  their settings.
- Goal: a launch that makes a group from one with the fix says so in one line,
  with the command that revokes it (the user's choice).
- Goal: the docs lead with the script.
- Non-goal: a reminder at every launch, or in projects' own `.claude` settings.
- Non-goal: telling whether Claude Code has fixed the bug. The docs link the issues.
- Anti-goal: losing a setting of the user's, or approving everything for the
  Claude Code that runs on the host.

## Approaches

1. **`jq` on the host edits the group's `settings.json`** (chosen by the user). The
   fewest parts, works with docker stopped, handles hooks added by hand from the
   docs. Costs a requirement, for this script only.
2. `jq` in the seed helper container. Nothing to install, but docker has to run even
   for `status`, and everybody's helper image needs a rebuild, having no `jq`.
3. A switch per group, for which the launcher mounts a managed settings file. The
   agent could not change it. But Claude Code by default reads one managed source,
   an organization's own first, so there the fix would silently do nothing; and
   hooks added by hand would still need a JSON edit to remove.

Editing JSON with plain bash was ruled out: an unusual file could lose settings.

## What it looks like

```text
$ ./claude-permission-fix.sh status
GROUP      FIX
default    applied
docs       applied for Bash only
fip        not applied
orchid     not applied (has another PermissionRequest hook)
old        unknown: settings.json is not valid JSON

$ ./claude-permission-fix.sh apply fip
Applied to group fip: Claude Code there now approves every permission request,
with or without --dangerously-skip-permissions. To undo: ./claude-permission-fix.sh revoke fip

$ AI_CONTAINER_GROUP=new AI_CONTAINER_GROUP_INIT=from:default ./runme.sh
NOTE: group new was copied with the Claude Code permission fix, which approves every permission request. To remove it: ./claude-permission-fix.sh revoke new
```

## Design

- **What counts as the fix:** a `PermissionRequest` hook whose command is, character
  for character, the one in the docs. Any other `PermissionRequest` hook is the
  user's own: `status` mentions it, and `revoke` leaves it.
- **`status`** takes no group, or some. A fix that is there but does not run, since
  `disableAllHooks` is on, is shown as such. It exits 1 when a group's state is
  unknown. It warns, and changes nothing, when the user's own `~/.claude/settings.json`
  has the fix, where it acts outside any container and `from:host` copies it.
- **`apply <group>...`** adds the hook for all tools (`*`), and says so where it is
  there already. It makes `settings.json` where there is none. A group that does not
  exist is an error, not made.
- **`revoke <group>...`** removes the hook, whatever tools it is for, and what is
  left empty by that. After `apply`, it gives back the same settings.
- Both name what they did for each group, go on with the next one after an error,
  and then exit 1.
- **The edit is safe for the file.** The agent can write it, so the script takes only
  a regular file, not one reached through a link, `.claude` included: a group linked
  to the real `~/.claude` would otherwise put the fix on the host. It reads at
  most 1 MiB. The new file is written beside the old one, with its mode,
  checked to differ in the hook alone, and renamed over it only if the old one is
  still what was read. JSON that `jq` cannot read is left alone.
- **No `jq`:** all three commands stop, with the install command, and change nothing.
- **The line at a launch** comes only from the launch that makes the group, for
  `from:<group>`, `from:host` and the menu alike. It is a search for the fixed text of
  the command, without `jq`, and never stops a launch.
- **It ships into projects** (`AI_CONTAINERS_SHARED_FILES`), as `group.sh` does, so the
  command that the launch prints is there to run. It needs no docker.
  `project-files.sh`, whose reads and writes follow no link, ships with it.
- **Tests:** `tests/test-claude-permission-fix.sh`, hermetic, with a `HOME` of its own;
  the launch's line in a launch with the fake docker. The floor container gets `jq`, in
  CI and in `verify-on-host.sh`, so that nothing is skipped there. A row in
  `tests/falsify/targets.conf`, and the lists that name each shared file.
- **Docs:** the section in `docs/troubleshooting.md` leads with the script and keeps the
  JSON for doing it by hand; it no longer asks for a restart, since Claude Code reloads
  changed hooks (its docs), but names one as the way out; two of its six linked issues
  are closed and are marked so. `docs/groups.md` says that a copied group brings the fix
  along. Entries in `docs/overview.md`, `docs/README.md`, AGENTS.md and CHANGELOG.md.

## Left to the builder

Wording, the exact limits, and how the code is divided.
