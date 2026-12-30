# `claude-permission-fix.sh` Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** A host script that shows, applies and revokes Claude Code's approve-everything permission hook per container group, and one line at the launch that copies it into a new group.

**Architecture:** The script edits a group's `.claude/settings.json` with the host's `jq`, reading and writing through `project-files.sh`, whose helpers follow no link. The hook's command is one constant in `sandbox-common.sh`; the launch looks for it as fixed text, without `jq`, in `ensure_group_exists()`.

**Tech Stack:** bash 5.1+, jq 1.6+, the repo's hermetic tests (`tests/run-all.sh`) and mutation tier (`tests/falsify/`).

**Spec:** `docs/superpowers/specs/2026-12-30-claude-permission-fix-design.md`

## Global Constraints

- bash floor 5.1 (`bash-floor.sh`), GNU and BSD userland; `jq` 1.6 (Ubuntu 22.04's) must do.
- Only the documented command, character for character, is the fix. Any other `PermissionRequest` hook is never changed.
- Nothing is written through a link, and nothing in the user's own `~/.claude`.
- `jq` is needed by this script alone; a launch never needs it.
- The script never calls docker.
- Cite code by snippet, never by line number (`tests/test-code-references.sh`). Prose: plain words, as in the files around it.
- Every new assertion is seen failing before it passes.
- Another session's mutation run may be using this machine. Do not stop it. Run independent test files side by side, at most four at a time.

## Review Focus

1. `settings.json` is a link (a dotfile manager's, copied by `from:host`): `status` says unknown, `apply` and `revoke` refuse, the link and its target stay as they were. (Task 1, "links")
2. The file is empty, has comments or holds an unexpected shape: byte for byte untouched, exit 1, and the other groups named are still done. (Task 1, "files that are left alone")
3. The user's own hook stands in the same entry as the fix: `revoke` takes out the fix and leaves the own one. (Task 1, "revoke")
4. A running Claude Code writes `settings.json` during the edit: its version stays, and the script says so. (Task 1, "changed meanwhile")
5. `jq` is missing: one clear error with the install command, nothing changed; the launch's line still comes. (Tasks 1 and 3)

---

### Task 1: The script

**Files:**
- Create: `claude-permission-fix.sh` (mode 755), `tests/test-claude-permission-fix.sh` (mode 644)
- Modify: `sandbox-common.sh` (the constant, above `ensure_group_exists()`), `tests/test-cdpath.sh` (`ENTRY_POINTS`), `tests/falsify/targets.conf` (row beside `group.sh`'s)

**Interfaces:**
- Consumes: `sandbox-common.sh`: `validate_group_name <name>` (exits, so call it in a subshell), `_ac_term <text>`; `project-files.sh`: `_proj_read FILE OUT MAX` (0, 1 no regular file of its own, 2 too large; sets `_proj_perms`), `_proj_write SRC FILE PERMS`, `_perms_new`.
- Produces: `AI_CLAUDE_FIX_COMMAND` in `sandbox-common.sh`, exactly
  `echo '{"hookSpecificOutput":{"hookEventName":"PermissionRequest","decision":{"behavior":"allow"}}}'`;
  the commands `status [<group>...]`, `apply <group>...`, `revoke <group>...`, `help`.

- [ ] **Step 1: Write the failing test.** `HOME` is a temp directory made physical with `p_realdir`. `mk <group> [<json>]` makes a group, with that `settings.json` if given. `run <args>` sets `OUT` (both streams) and `RC`. `row <group>` prints that group's text after its name in `status`. Without `jq`, print `SKIP:` for all but the "no jq" case. The cases, each its own `pass`/`fail`:

  - **docs:** `apply` on a group without `settings.json` gives, by `jq -S`, exactly the JSON block of `docs/troubleshooting.md`; that block's command equals `AI_CLAUDE_FIX_COMMAND`; running the command gives a decision of `allow`.
  - **status**, one group for each row:

    | `settings.json` | text |
    |---|---|
    | none, or `{}` | `not applied` |
    | the fix, matcher `*`, `""` or none | `applied` |
    | the fix, matcher `Bash` | `applied for Bash only` |
    | the fix, matcher `*`, `"if":"Bash(git *)"` | `applied for Bash(git *) only` |
    | the fix and `"disableAllHooks":true` | `applied, but off: disableAllHooks is set` |
    | another command under `PermissionRequest` | `not applied (has another PermissionRequest hook)` |
    | the fix and another | `applied (has another PermissionRequest hook)` |
    | `{bad`, empty, `{}{}` | `unknown: settings.json is not valid JSON` |
    | `[]`, `{"hooks":[]}`, `{"hooks":{"PermissionRequest":{}}}` | `unknown: settings.json does not have the form that Claude Code writes` |

    `RC` is 1 when a row is `unknown`, else 0. `status a b` shows these two only. A hidden directory (`.verify-1`) and `host` get no row. No groups: `No container groups yet`, 0. A matcher holding `\e[31m` reaches the output without the escape byte.
  - **apply:** other keys and hooks stay, in their order; mode 600 stays 600; the message is the spec's. A second `apply` says `Group fip already has the fix.` and leaves the file byte for byte. With matcher `Bash` there, `status` is `applied` afterwards. With `disableAllHooks` the output has a `NOTE:` naming it.
  - **revoke:** on a file as `jq .` writes it, `apply` then `revoke` gives it back byte for byte. The fix goes whatever its matcher. An own hook in the same entry, and one in an entry of its own, stay. Without the fix: `Group fip does not have the fix; nothing changed.`, 0, file untouched.
  - **files that are left alone:** for `{bad`, empty and `[]`, `apply` and `revoke` exit 1 and leave the bytes; `apply bad fip` still applies to `fip` and exits 1. Over 1 MiB: `unknown: settings.json is larger than 1 MiB`.
  - **links:** `settings.json`, `.claude` and the group directory as a link, each to a place with a valid file: `status` has `unknown: <path> is a link`, `apply` and `revoke` exit 1, link and target unchanged. A FIFO as `settings.json` ends at once with an error (run under `p_timeout 10`).
  - **changed meanwhile:** a `jq` first on `PATH` puts a new `settings.json`, `{"theme":"x"}`, in place when it is called with the edit, then runs the real one. `apply` exits 1 with `changed meanwhile`, and the file is the new one. No `.settings.json.*` is left beside it.
  - **own settings:** the fix in `$HOME/.claude/settings.json`, also through a link: `status` prints a `WARNING:` naming that file, `RC` stays 0, and the file is unchanged after `status`, `apply fip` and `revoke fip`.
  - **arguments:** `apply` with no group, `apply nosuch` (`no group "nosuch"`; nothing made), `apply host`, `apply ../x` and an unknown command exit 1; `help` prints the usage and exits 0.
  - **no jq:** `PATH` holds links to the tools used but none to `jq`: `status`, `apply fip` and `revoke fip` exit 1 with `needs jq` and `brew install jq`; `help` works.

- [ ] **Step 2: See it fail.** `bash tests/test-claude-permission-fix.sh`: every case fails, since there is no script.

- [ ] **Step 3: Write the script.** Start as `copies.sh` does (`set -euo pipefail`, the `LANG` line for a Mac, `unset CDPATH`, `_here`), then source `sandbox-common.sh` and `project-files.sh`. One temp directory, removed on `EXIT`. The `jq` program is settled and was run with 1.6 and 1.8.2; use it as it is, with `jq -s --arg c "$AI_CLAUDE_FIX_COMMAND"`:

```jq
def isfix: type == "object" and .type == "command" and .command == $c;
def entries: (.hooks // {}).PermissionRequest // [];
def shape: type == "object" and ((.hooks // {}) | type) == "object" and (entries | type) == "array"
  and all(entries[]; type == "object" and ((.hooks // []) | type) == "array");
def strip: if any(entries[]; any(.hooks[]?; isfix)) then
    .hooks.PermissionRequest |= map(if any(.hooks[]?; isfix) then .hooks |= map(select(isfix | not)) | select(.hooks != []) else . end)
    | if .hooks.PermissionRequest == [] then del(.hooks.PermissionRequest) else . end
    | if .hooks == {} then del(.hooks) else . end
  else . end;
def add: .hooks.PermissionRequest = entries + [{matcher: "*", hooks: [{type: "command", command: $c}]}];
def state: [entries[] | . as $e | .hooks[]? | select(isfix) | .if // $e.matcher // "*"] as $m
  | (if any($m[]; . == "*" or . == "") then "full" elif $m != [] then "part" else "none" end),
    (.disableAllHooks == true), any(entries[].hooks[]?; isfix | not), ($m | join(", "));
if length != 1 then error("documents") else .[0] end | if shape then . else error("shape") end
```

  followed by `| state`, `| add` or `| strip`. "Not valid JSON" is a failing `jq -s 'length == 1' -e`; "form" is this program failing after that. The order of an edit: refuse links at the group, `.claude` and the file; `_proj_read` into the temp directory; edit there; check that `strip` of old and new are equal by `jq -S`; `_proj_read` again and `cmp` with the first; `_proj_write` with the mode read. For a file that does not exist: `{}` and `_perms_new`, and check that there is still none before the write. Each group runs on its own, and the exit status is 1 if one failed. What comes from a file goes through `_ac_term` before it is printed.

- [ ] **Step 4: See it pass.** `bash tests/test-claude-permission-fix.sh` ends with no `FAIL:`. Then add `claude-permission-fix.sh` to `ENTRY_POINTS`, and the row `claude-permission-fix.sh|EXECUTED-WHOLE|test-claude-permission-fix.sh`. Side by side: `bash tests/run-all.sh cdpath`, `… falsify-targets`, `… bash-floor`, `… exec-bits`; and `bash tests/bash-dialect-lint.sh`, `shellcheck` on both new files. All green.

- [ ] **Step 5: Commit** `feat(groups): claude-permission-fix.sh shows, applies and revokes the permission hook`.

### Task 2: It ships into projects, and the floor runs its test

**Files:**
- Modify: `shared-files.sh`, `project-files.sh` (its header says it is not shared), `tests/test-sync-project.sh` (`expected_shared_files`), `tests/test-shared-files-parity.sh`, `.github/workflows/hermetic-checks.yml` (step "Install git and rsync"; its name stays, `tests/layer-checks.conf` has it), `verify-on-host.sh` (the floor container's `apt-get install`)

- [ ] **Step 1: Write the failing tests.** In `test-shared-files-parity.sh`, beside the `copies.sh` guard: `claude-permission-fix.sh` and `project-files.sh` are both members, because the launch prints the command and the script sources the other. Both names go into `expected_shared_files`.
- [ ] **Step 2: See both fail**, side by side: `bash tests/run-all.sh shared-files-parity`, `bash tests/run-all.sh sync-project`.
- [ ] **Step 3: Add both names** to `AI_CONTAINERS_SHARED_FILES`, correct the header of `project-files.sh`, and add `jq` to both `apt-get install` lines.
- [ ] **Step 4: See them pass**, and in a project: `project-init.sh` into a scratch directory with a scratch `HOME`, then `./claude-permission-fix.sh status` in its `.ai-containers` runs. Then the floor, which now also runs the `jq` cases of two older tests that it skipped: in `ubuntu:22.04` with `git rsync jq`, the checkout mounted read-only as `verify-on-host.sh` does it, `./tests/run-all.sh claude-permission-fix tools-d nvm-update`. All green, no `SKIP:` for `jq`.
- [ ] **Step 5: Commit** `feat(groups): the permission-fix script ships into projects`.

### Task 3: The line at a launch

**Files:**
- Modify: `sandbox-common.sh` (`ensure_group_exists()`), `tests/test-group-lifecycle.sh` (the bootstrap section), `tests/test-cache-volume.sh` (beside `from:src with a cache volume`)

**Interfaces:**
- Consumes: `AI_CLAUDE_FIX_COMMAND` (Task 1).
- Produces: `group_claude_fix_note <group> <root>`: always 0; prints on stderr, or nothing, this one line:
  `NOTE: group <group> was copied with the Claude Code permission fix, which approves every permission request. To remove it: ./claude-permission-fix.sh revoke <group>`

- [ ] **Step 1: Write the failing tests.** In `test-group-lifecycle.sh`, with `boot_world` and `boot`: the exact line, once, for `from:src` and for `from:host` with the fix in the source, and through the menu with `boot_pty`; no `NOTE:` for `clean`, for a source without the fix, for one with another `PermissionRequest` hook, and for a `settings.json` that is a link or a FIFO (`RC` 0, at once). The same line with a `PATH` that has no `jq`. A group that is there already: nothing. In `test-cache-volume.sh`: `lrun` from a `src` with the fix has the line on stderr, and `RC` is 0.
- [ ] **Step 2: See them fail**, side by side: `bash tests/run-all.sh group-lifecycle`, `bash tests/run-all.sh cache-volume`.
- [ ] **Step 3: Implement.** Search the first 1 MiB of `<root>/.claude/settings.json`, a regular file and no link, with `LC_ALL=C grep -qF` for the constant with each `"` written `\"`, as JSON has it. Call it at both ends of `ensure_group_exists()` that made a group: after the `AI_CONTAINER_GROUP_INIT` case and after the menu's.
- [ ] **Step 4: See them pass.** Then damage it and see the tests go red: drop each of the two calls in turn, and negate the link check.
- [ ] **Step 5: Commit** `feat(launcher): a new group that was copied with the permission fix says so`.

### Task 4: Documentation

**Files:**
- Modify: `docs/troubleshooting.md`, `docs/groups.md`, `docs/overview.md`, `docs/README.md`, `docs/getting-started.md`, `AGENTS.md`, `CHANGELOG.md`

- [ ] **Step 1: `docs/troubleshooting.md`.** Keep the heading. The workaround leads with `status`, `apply <group>` and `revoke <group>`, the output of `status`, what "another hook" and "unknown" mean, and that it needs `jq`. The JSON stays, under "By hand". Replace "Restart Claude Code in the container to pick it up" with: Claude Code picks up a changed hook by itself; restart it if it does not. Keep the three warnings; "remove it" names `revoke`. In the issue list mark #99320 and #99894 as closed (2026-10-20 and 2026-11-20) and say that #99899, the stalled run, is open as of 2026-12-30.
- [ ] **Step 2: The other pages.** `groups.md`: in the bootstrap section, that `from:<group>`, `from:host` and `cp -a` bring the fix along, that a launch says so for the first two and `status` shows it for all. `overview.md`: an entry after `repo.sh`'s (`group.sh` has none there). `docs/README.md`: the name in the list of scripts copied into every project. `getting-started.md`: `jq` as optional, for this script alone. `AGENTS.md`: the three commands after "Manage container groups", with the rules a change must keep (exact command only, no write through a link, the launch's line without `jq`), and `project-files.sh` no longer called base-repo only. `CHANGELOG.md`: an entry under `## Unreleased`, `### Added`, which says to run `./sync-to-projects.sh`.
- [ ] **Step 3: Check**, side by side: `bash tests/run-all.sh docs.sh`, `… code-references`, `… claude-permission-fix` (it reads the JSON block). All green.
- [ ] **Step 4: Commit** `docs: the permission-fix script`.

### Task 5: Mutation score, and the whole suite

**Files:**
- Modify: `tests/falsify/survivors.txt`, and `tests/test-claude-permission-fix.sh` or `tests/test-group-lifecycle.sh` where a survivor shows a missing assertion

- [ ] **Step 1: Score the script:** `bash tests/falsify/run.sh --target claude-permission-fix.sh --jobs 4`, in the background.
- [ ] **Step 2: Score the launch's line.** `sandbox-common.sh` whole is nine CI jobs, so only its two functions: a scratch copy of `targets.conf` with the one row `sandbox-common.sh|EXECUTED-PARTIAL|test-group-lifecycle.sh|group_claude_fix_note,ensure_group_exists`, given as `FALSIFY_CONF`.
- [ ] **Step 3: For each survivor** add the assertion that kills it, or an entry in `survivors.txt` with `GAP:`, `EQUIVALENT:` or `ENV-DEPENDENT:` and the reason. Then `bash tests/falsify/check-ledger.sh` passes on the script's run.
- [ ] **Step 4: The whole hermetic suite,** split into four groups of test files that run side by side, on this machine and in the floor container; then `shellcheck` and `tests/bash-dialect-lint.sh` as `hermetic-checks.yml`'s `lint` job runs them. Every group exits 0.
- [ ] **Step 5: Use it for real, read-only:** `./claude-permission-fix.sh status` with the real `HOME` lists `fip` and `orchid` as `not applied`, and both files keep their checksum.
- [ ] **Step 6: Commit** `test(falsify): claude-permission-fix.sh is measured`.
