# Feature-gaps review — 2026-11-17

- **Review date:** 2026-11-17
- **Updated 2026-12-15:** gaps found since, in `104fcc8..949705a`, are GAP-33 to GAP-38 in [2026-12-15-feature-gaps-review.md](2026-12-15-feature-gaps-review.md).
- **Last reviewed commit:** `104fcc8` (`104fcc8f5db456c1aef4bb11737da4f30c056c8c`, main, 2026-11-16)
- **Scope:** the window `bec1c57..104fcc8` (since the [2026-10-26 review](2026-10-26-feature-gaps-review.md)): every design, plan and backlog written or changed in it, the docs' promises, and the tests the code changed in it needs. Found by the same seven reviewers as the companion bugs review; GAP-1 to GAP-14 are known and not repeated.
- **Companion:** [2026-11-17-bugs-review.md](2026-11-17-bugs-review.md), which holds the method, the numbering and each reviewer's coverage.
- **A gap** is something promised, or needed to keep a promise, that is not there at the reviewed commit: a design or doc claim the code lacks, a test that cannot fail, a behaviour that matters with no test. Most here are the missing test of a bug in the companion log, named in the entry.
- **Who picks up what:** assigned 2026-11-17 in the "Who picks up what" table of [2026-10-26-platform-issues.md](2026-10-26-platform-issues.md), each gap with the bugs of its area.

## Summary

18 gaps, by the priority each reviewer gave (GAP-30 and GAP-31 were found while GIT-106 was fixed; GAP-32 on 2026-11-27, planning Phase 6's oracle selection):

| ID | Area | Priority | Gap |
|---|---|---|---|
| GAP-15 | GIT | MEDIUM | a rebase the session leaves stopped runs `exec` lines on the host at `git rebase --continue`, and nothing names it |
| GAP-16 | GIT | LOW | git-lfs keys that run a program are not among the keys named or judged |
| GAP-30 | GIT | LOW | an alias that is not a shell command is named by no launch, though its git command can run a program |
| GAP-31 | GIT | LOW | a legacy `.git/remotes` or `.git/branches` file, which stays writable, defines a remote the config does not |
| GAP-17 | LNCH | MEDIUM | nothing tests what the launcher reads from inside a group directory the agent writes |
| GAP-18 | LNCH | LOW | the case/Windows refusal is not tested against the host paths LNCH-27 added to the verify list |
| GAP-19 | PRJ | MEDIUM | no test interrupts `mv` after the checked copy has landed |
| GAP-20 | PRJ | LOW | `prj_running()` is asserted only against a fake that reports host paths |
| GAP-21 | REPO | MEDIUM | nothing tests that `inspect` leaves a nested `.git` unread |
| GAP-22 | REPO | LOW | `repo.sh reset`'s STALE path has no test |
| GAP-23 | REPO | MEDIUM | no test pins what `reset` and `sync` do with a detached HEAD's commits or with `.git/modules` |
| GAP-24 | RT | HIGH | no test puts a link, or a stale file, where a root daemon writes its output |
| GAP-25 | TST | LOW | the code-citation lint checks one of the three spellings in use; about 350 citations are never looked at |
| GAP-26 | TST | LOW | a handful of "nothing is named / nothing is mounted" checks pass when their launch is refused outright |
| GAP-27 | TST | LOW | the weekly nvm bump PR is opened with `GITHUB_TOKEN`, so no `pull_request` workflow runs on it |
| GAP-32 | TST | MEDIUM | `verify-on-host.sh` Phase 6 takes two days or more on macOS, which AGENTS.md says runs it before a release |
| GAP-28 | DOC | LOW | project.sh was to be an active falsify target; it is DEFERRED and its spec says IMPLEMENTED |
| GAP-29 | DOC | LOW | `REPO_HELPER_MEMORY` is documented only in AGENTS.md |

---

## 1. Host-side launcher: git internals

### GAP-15: a rebase the session leaves stopped runs `exec` lines on the host at `git rebase --continue`, and nothing names it
- Status: DONE (2026-11-17, Fable 5.2 session). `sandbox.sh`: `_git_seq_exec()` counts the `exec` and `x` lines of `rebase-merge/git-rebase-todo` (and `sequencer/todo`) as git reads a line, under the bound every read of an agent-writable file gets; a todo, or its directory, that is a link or no regular file is named as not read. `_git_after_session()` names, in a `WARNING:` of its own, every git directory the scan finds whose todo holds such lines, with their count, unless the launch named it and it is as it was; a launch says the same for a rebase already stopped, since the check after the session does not run for a launcher that is killed. Found while fixing it, and named the same way: the merge strategy. `git rebase --continue` runs a strategy that is not git's own as the program `git-merge-<name>`, and a name holding a `/` is a path from the checkout: with `rebase-merge/strategy` holding `../../x` and a directory named `git-merge-..` in the checkout, it ran `./x` with no `exec` line in the todo (measured, git 2.53). So a `rebase-merge/strategy`, or a `strategy` in a cherry-pick's `sequencer/opts`, that is not one of the six git ships is named too. The review of the fix found a third thing a continue acts on: a stopped `git am` hands `git apply` its saved options (`rebase-apply/apply-opt`), and `--build-fake-ancestor=<path>` there writes an index over the file it names (measured, git 2.53); options other than the few that only say how a patch is matched are named too (`--reject` among them, which writes `.rej` files, and `--directory`, `--include` and `--exclude`, so a user's own such `git am`, stopped, is named at each launch). A stopped rebase with none of the three is not named: continued, it runs nothing of the agent's. And one named at launch is named again on exit only if a file it is about has changed (a SHA-256 of what each holds: the re-review forged a todo with the cksum and length of the one the launch saw; where no digest can be taken the file counts as changed), so a user's own `git rebase -x "make test"`, stopped, is said once a launch. AGENTS.md's "Not covered" says the todo stays writable and an `exec` line is named, not prevented. `tests/test-git-internals-ro-reports.sh` G330, with a real rebase stopped by `-x false`; seen failing first.
- **Area:** git internals, the launch scan and `_git_after_session()`
- **Source:** AGENTS.md: "the **host's** git runs what a repository's `.git` holds … and nothing under `.git/` shows in `git status` or `git diff`", and "Objects, refs and the index stay writable: commit, branch, push, rebase and stash work". The "Not covered" list does not mention sequencer state.
- **Current state:** `.git/rebase-merge/git-rebase-todo` (and `.git/sequencer/todo`) are writable, and an `exec <command>` line there is run by the host's `git rebase --continue`. `git status` on the host says a rebase is in progress and lists only the next two commands, so an `exec` placed third or later is not shown. Reproduced: in a session, `GIT_SEQUENCE_EDITOR="sed -i 1s/^pick/edit/" git rebase -i HEAD~3`, then `printf 'exec echo RAN > %s/ran\n' "$T" >> .git/rebase-merge/git-rebase-todo`; the launcher says nothing after the session or at the next launch; `git status` shows two `pick` lines; `git rebase --continue` on the host creates the file. `repo-git-reset.sh`'s `pull` already refuses these states (`rebase-merge/`, `sequencer/`, …) for volumes.
- **Value / priority:** MEDIUM. Host code execution from a file under `.git` that `git status` does not show, after an ordinary step (finishing a rebase the agent said it left for you). It needs the user to continue rather than abort.
- **Suggested approach:** when `docker run` returns (and at launch), name in a `WARNING:` every protected git directory that holds `rebase-merge/`, `rebase-apply/` or `sequencer/`, and say whether its todo holds an `exec` (or `x`) line; add the limit to AGENTS.md's "Not covered".

### GAP-16: git-lfs keys that run a program are not among the keys named or judged
- Status: DONE (2026-11-17, Fable 5.2 session). `_git_prog_keys` holds `lfs.customtransfer.<name>.path` and `.args`, `lfs.standalonetransferagent` (and `lfs.<url>.standalonetransferagent`), and `lfs.extension.<name>.clean` and `.smudge`, which git-lfs also runs. The `.path` is judged as a whole path, like `gpg.program`; an extension's command as a command line; `.args` and the agent's name are named at a first protection and are no program. The review of the fix checked the keys against git-lfs's source and found them right. Still not run against a real git-lfs (none on this host): from its documented configuration, as filed. `tests/test-git-internals-ro-config.sh` G329: named at a first protection, judged at a launch, and a repository the session makes with them named on exit; seen failing first.
- **Area:** `_git_prog_keys` (`_git_exec_keys()`, `_git_runs()`, the program check)
- **Source:** AGENTS.md: the first protection "names, once, the keys its config already sets that make git run a program", and the check after a session names a new repository "whose config or hooks make git run something. A plain `git init` or clone is not named."
- **Current state:** the list covers git's own keys (and `guitool`, `instaweb`, `sendemail`, p4 hooks) but not git-lfs's `lfs.customtransfer.<name>.path` (with `lfs.standalonetransferagent` / `lfs.<url>.standalonetransferagent`), which git-lfs reads from the repository's config and runs as the transfer program whenever a smudge has to fetch an object (checkout, pull, stash, restore) on a host where `git lfs install` put the lfs filter in the global config. A repository the session makes with those keys is "plain" to `_git_after_session()`, and the first protection lists nothing. Not run here: git-lfs is not installed on this host; from git-lfs's documented custom-transfer configuration. PLAUSIBLE.
- **Value / priority:** LOW. A third-party tool, but a very common one, and its smudge runs on ordinary git commands.
- **Suggested approach:** add `lfs\.customtransfer\..+\.(path|args)` and `lfs\.(.+\.)?standalonetransferagent` to `_git_prog_keys`, the `path` one judged as a whole path like `gpg.program`.

### GAP-30: an alias that is not a shell command is named by no launch, though its git command can run a program
- Status: DONE (2026-11-17, Fable 5.2 session; the user chose to name every such alias once). `_git_exec_keys()` names each, after the keys that run a program for certain, as "a git command, which may itself run a program"; `_git_alias_once()` names them once for a repository an earlier engine reported (`al:` in `git-reported.conf`). A review of the fix found that a config git could not read or parse was recorded as naming none, so one the agent left unreadable hid its aliases for good: it is now named as not checked and not recorded as named (`_git_keys_unread()`); and that the record was made where the launch cannot hold the config read-only, where the aliases are now named at every launch. A second review found that such a directory was then missing from the record the scan reads, which reopened GIT-105 for it (it is recorded as `hooks:` and `unread:` now, and `read:` once its keys are named; G333 in `tests/test-git-internals-ro-index.sh`), and two more places where the config is not held: a link under a read-only overlay, and a directory with nothing to bind. Limits kept: an alias in an included file is not named, only the include; git 2.53 uses no alias from `config.worktree`, which is named all the same. G332 in `tests/test-git-internals-ro-reports.sh`; G26 there pinned the opposite and now asserts this.
- **Area:** `_git_exec_keys()`, `_git_runs()`, the record of reported repositories
- **Source:** AGENTS.md: the first protection "names, once, the keys its config already sets that make git run a program". Found while GIT-106 was fixed; left for the user, since a test pinned that a plain alias is not named.
- **Current state:** only an alias starting with `!` was named. `alias.st = rebase --exec ./x` has none, and `git st` on the host runs `./x` from the checkout, a file the agent writes (`difftool --extcmd=`, `bisect run` likewise). Measured, git 2.53: a repository's alias is used over one of the same name in the global config, so a shorthand the user already types is enough; an alias cannot stand in for a built-in command (`alias.status` ran nothing).
- **Value / priority:** LOW. The alias must be in a config the agent could write before its first protection, or in a repository it made.
- **Suggested approach:** name every alias of a repository's own config once; a list of the git options that run a program would miss some. Not judged at each launch: after the first protection the agent cannot write the config.

### GAP-31: a legacy `.git/remotes` or `.git/branches` file, which stays writable, defines a remote the config does not
- Status: DONE (2026-11-18, Fable 5.2 session; the user chose the first approach, a warning). `_git_legacy_warn()` and `_git_legacy_flush()` name, at every launch, the git directories that hold one, and `_git_after_session()` each new one the session made. A review of the fix measured one more case: a remote the config defines with no `url` does not win over the file. G334 in `tests/test-git-internals-ro-reports.sh`.
- **Area:** the git-internals overlay (`launcher_ro_overlay()`), the check after a session (`_git_after_session()`)
- **Source:** AGENTS.md: "What writes `config` fails with `Resource busy`: `git config`, `git remote add`". A remote can still be defined from inside a container, in a file.
- **Current state:** git reads a remote's URL and refspecs from `.git/remotes/<name>` and `.git/branches/<name>` when the config sets no url for a remote of that name. Neither directory is bound, and no launch looks at them. Measured, git 2.53:
  - with no `origin` in the config, a bare `git push` went to the URL in `.git/remotes/origin`, and `git fetch origin` made tracking refs from it; `git push up main` went to the URL in `.git/branches/up`;
  - a remote whose `url` the config sets wins over a file of the same name (one with only a fetch refspec there does not: measured in the review of the fix);
  - `git remote` lists none of them, and `git remote add origin` then fails with "remote origin already exists";
  - git prints "reading remote from "remotes/origin", which is nominated for removal" each time it reads one;
  - an `ext::` URL there runs nothing: the `ext` transport is refused unless `protocol.ext.allow` permits it, a key the first protection names.
- **Value / priority:** LOW. It needs a repository whose config has no remote of the name the user then pushes to or pulls from (a repository never given an `origin`, or a name typed on the agent's word). What it gains is a push of the repository's commits, over the host's network and with its credentials, to a place the agent chose, which a restricted container cannot reach itself. A pull brings nothing the agent could not write into the work tree.
- **Suggested approach:** one of
  1. warn: a `WARNING:` at launch for each protected git directory that holds a file in either directory, and when the container exits for each that appeared in the session, with the `git remote rename <name> <name>` that moves one into the config. No bind mount;
  2. bind both directories read-only, made empty where there are none, as `hooks/` is: two more bind mounts for every repository (five today), each about 50 ms of every container start on Docker Desktop;
  3. state it as a limit. Git 3.0 drops both directories.


---

## 2. Host-side launcher: mounts, binds and the verify manifest

### GAP-17: nothing tests what the launcher reads from inside a group directory the agent writes
- Status: DONE (2026-11-17, with LNCH-29). `tests/test-tool-config-mounts.sh` makes the group's `hosts.yml` a link to the host's own, a FIFO and a mode-000 file, each asserting no token, a `WARNING:` and rc 0 (the last skipped as root, where mode 000 is readable).
- **Area:** LNCH (group mounts)
- **Source:** AGENTS.md, "Host directory mounts": "so a sandboxed agent never writes to the
  developer's real host config", and the feature-gaps review's slice for
  `tests/test-tool-config-mounts.sh`: "`COPILOT_GITHUB_TOKEN` comes from the group's `gh`
  login when Copilot is on and none is set … (5)".
- **Current state:** the five assertions use a regular `hosts.yml`. None makes it a link, a
  FIFO or unreadable, so LNCH-29 passes the suite. It is the one file the host launcher
  reads from inside a mounted group directory.
- **Value / priority:** MEDIUM: it is the path by which a host credential crosses the group
  boundary.
- **Suggested approach:** with the fix for LNCH-29, add the link, the mode-000 and the
  non-regular-file cases, each asserting no `COPILOT_GITHUB_TOKEN` and rc 0.

### GAP-18: the case/Windows refusal is not tested against the host paths LNCH-27 added to the verify list
- Status: DONE (2026-11-17, with LNCH-30). `tests/test-launcher-dir-ro.sh` T92 runs the case/Windows refusal against pointers inside a writable mount, with a planted launcher as the control that it still refuses.
- **Area:** LNCH (verify manifest)
- **Source:** AGENTS.md, "Mount layout": "a launch that needs any overlay, pin or file bind
  below a writable mount root is refused".
- **Current state:** T90 asserts that every mounted host path is in the manifest; T62, T63
  and G121 to G123 assert the refusal for overlays. No test launches with a host path inside
  a writable mount where `_win_fs` or `_ci_alias_fs` holds, which is LNCH-30.
- **Value / priority:** LOW.
- **Suggested approach:** a T-case that overrides `_win_fs` for one scratch directory (as T63
  does for `_disk_spell`) and expects rc 0 for a nested pointer with nothing to protect.

---

## 3. Host lifecycle scripts

### GAP-19: no test interrupts `mv` after the checked copy has landed
- Status: DONE (2026-11-17, with PRJ-12). `tests/test-project-tool.sh` sends TERM while the old `.ai-containers` is removed and just after, and follows each with the way out the message names.
- **Area:** PRJ / tests
- **Source:** `docs/multiple-projects.md`: "An interrupt (Ctrl-C) before the old copies start to go removes the copies made so far; the old ones are untouched, and running `mv` again starts over."; `tests/test-project-tool.sh` has `FAKE_CP_TERM` (during `cp`) and `FAKE_RUN_TERM` (during a volume copy) only.
- **Current state:** the window between the rename of the checked copy and the end of the old directory's removal is untested, and behaves as PRJ-12 describes.
- **Value / priority:** MEDIUM: it is the one point where `mv` has two setups on disk.
- **Suggested approach:** a fake `rm` that signals the caller on the old `.ai-containers`, asserting the state and that a re-run finishes.

### GAP-20: `prj_running()` is asserted only against a fake that reports host paths
- Status: CLOSED BY MEASUREMENT (2026-11-17, with PRJ-17). On Docker Desktop 29.9.3 with WSL, `.Mounts[].Source` is the host path, as the fake reports it; a native Engine reports host paths too, and CI has no other engine. Docker Desktop for Mac stays unmeasured (PLAT-3).
- **Area:** PRJ / tests
- **Source:** design: "Tests … an integration case for what needs a real daemon"; `tests/integration/cases/650-project-mv-moves-workcopy.sh` is the only case that names `project.sh`, and it covers the volume copy.
- **Current state:** nothing runs `rm` or `mv` against a real running container, so what a real daemon reports for mount sources (PRJ-17) is unobserved on every platform.
- **Value / priority:** LOW to MEDIUM: the refusal is what keeps `rm` from deleting a live setup.
- **Suggested approach:** an integration case that launches through `sandbox.sh`, runs `project.sh rm <root> --yes` with `IMAGE_NAME` unset in the project's files, and expects the refusal.

Checked and found sound (no finding): the registry edits (`_prj_edit()`, `_prj_rewrite()`: other bytes kept, a link refused, failed writes leave the file); `_prj_guard()` (HOME, `~/.ai-containers`, the engine, a linked `.ai-containers`); `rm`'s order and re-run after each failure point; `mv`'s re-run after a failure at steps 3 to 6 and after a same-filesystem interrupt; the copy check and undo in `prj_copy_volume()`; a pre-existing target volume refused unless an exact, labelled copy; `gc`'s keeps (maybe-unmounted, in use, other owner, unlabelled and unknown) and that nothing is removed that was not listed; `prj_copy_risk()` never reading "could not check" as safe (detached HEAD, cut-short inspection, stale remote, missing base); the label table against a comma, quote or newline in a launch directory; `prj_add_mount()`'s read-back; no-follow writes in `sync-to-projects.sh`, `project-init.sh` and `migrate-runme.sh` through `_proj_read()`/`_proj_write()`; functions ending in an `&&` list under `set -e` (all are called in conditions).

---

## 4. Repo volumes, env layers, version and build

### GAP-21: nothing tests that `inspect` leaves a nested `.git` unread
- Status: FIXED (2026-11-17, WSL native agent): the fixture runs through `inspect` in `tests/test-repo-git-reset.sh` (REPO-19's test), under `p_timeout` with the FIFO writer, and requires `WORKTREE|?` and `END|inspect` before the writer opens the FIFO. Was: OPEN (filed 2026-11-17).
- **Area:** repo
- **Source:** AGENTS.md, "Manage shared repo volumes": "`reset`, which deletes such a repository anyway, lists each in its confirmation (`NESTED|` records) and removes it with `rm -rf` before any git runs"; `repo-git-reset.sh` header: "so git never reads one"
- **Current state:** `tests/test-repo-git-reset.sh` plants the gitlink-and-FIFO fixture for `reset` only (the block after "remote has a gitlink at sub, checkout reads sub/.git"). The WORKTREE tests (section 1c) run `inspect` on volumes with no nested `.git`. REPO-19 passed the whole file.
- **Value / priority:** MEDIUM: it is the one property the REPO-5 design rests on, and a feature added afterwards broke it unnoticed.
- **Suggested approach:** run that fixture through `inspect` under `p_timeout`, with the FIFO writer, and require `WORKTREE|?` and `END|inspect` before the writer opens the FIFO.

### GAP-22: `repo.sh reset`'s STALE path has no test
- Status: FIXED (2026-11-17, WSL native agent): `tests/test-repo-destructive.sh`'s fake helper prints `STALE|…` (`HELPER_STALE`), or nothing at all (`HELPER_INSPECT_FAILS`); the cases assert the reason in the summary, no `volume rm` and a non-zero status (REPO-22's tests). Was: OPEN (filed 2026-11-17).
- **Area:** repo
- **Source:** `docs/repos-and-mounts.md`: "leaves the repo **untouched**, with the reason in the summary (`STALE`)"; AGENTS.md: "when the recorded URL cannot be cloned, `inspect` reports `STALE`, names no primary and counts nothing, and the repo is left untouched"
- **Current state:** `tests/test-repo-git-reset.sh` asserts the helper's `STALE|` record. `tests/test-repo-destructive.sh` has no fake helper that prints one (`grep STALE` finds nothing there), so the summary text, the "LOCAL reset" warning, the removal of working copies and the exit status of REPO-22 are unasserted.
- **Value / priority:** LOW: one fake-helper case.
- **Suggested approach:** a fake `docker run` printing `STALE|x` and `END|inspect`; assert the summary names the reason, no `volume rm` is logged, and the status is non-zero.

### GAP-23: no test pins what `reset` and `sync` do with a detached HEAD's commits or with `.git/modules`
- Status: FIXED (2026-11-17, WSL native agent): `tests/test-repo-git-reset.sh` builds both with real git: a deinitialised submodule with an unpushed commit (sync refuses, the commit is still readable, `inspect` prints `MODULE|sub`) and a detached HEAD with commits (`DETACHED|2`); `tests/test-repo-destructive.sh` and `tests/test-project-tool.sh` assert the summary and the risk line (REPO-20's and REPO-21's tests). Was: OPEN (filed 2026-11-17).
- **Area:** repo
- **Source:** `repo-git-reset.sh` usage: "pull … Refused when … anything would be lost" (header: "refused if anything would be lost"); AGENTS.md's list of what `sync` refuses and what `reset` lists
- **Current state:** the detached-HEAD tests assert only `WORKTREE|?` and the no-remote, no-primary case; no fixture has a `.git/modules` directory. REPO-20 and REPO-21 pass the suite.
- **Value / priority:** MEDIUM: both are losses of committed work.
- **Suggested approach:** two fixtures with real git, as the file already builds them: assert the refusal (sync) and the at-risk record (inspect), and that the commit is still readable after a refused sync.

---

## 5. Container-start runtime and the capture daemons

### GAP-24: no test puts a link, or a stale file, where a root daemon writes its output
- Status: DONE (2026-11-18, WSL native agent, with RT-13 to RT-15). `tests/test-blocked-capture.sh` puts a link at every output of the blocked-traffic daemon, a hard link, a FIFO, a link swapped in mid-open and a stale list from an earlier session, and forges a DNS answer for an allowlisted name against a fake resolver (RT-14). `tests/test-capture-destinations.sh` C2 now means a second `start` in the same container; C9 to C11 put a live pid file and links where discovery's capture writes. Integration case `090-agent-link-not-written-by-root` plants the link as the agent in a real launch, waits one refresh and checks the address is still dropped, with mutation `090-blocked-ips-written-by-name`. Not added: an integration case forging a DNS response, which would need a crafted packet; the hermetic forged-answer case covers the decision, and case 080 that a real resolver's answer still heals.
- **Area:** RT (capture daemons)
- **Source:** `capture-blocked-traffic.sh`'s header: "Internal state … is stored under a root-only directory … so the sandbox user cannot tamper with the self-healing lookup tables"; docs/security.md item 5, "This cannot be exploited by the sandbox user".
- **Current state:** `tests/test-blocked-capture.sh` pins what self-healing decides from a given DNS feed, never where the feed may come from, and no scenario has an output file that is a link. `tests/test-capture-destinations.sh` (C2) asserts that a pid file with a live pid means "already running", which is the behaviour RT-15 abuses. No integration case writes into `.agent-blocked` from the agent's side and then checks the allowlist or the ipset.
- **Value / priority:** HIGH. These are the two daemons that hold root and NET_ADMIN for the whole session, and RT-13 and RT-14 both went unseen.
- **Suggested approach:** hermetic cases with each output path a link to a sentinel file that must stay unchanged; an integration case (`security`, `needs-netadmin`) that plants the link as the agent, triggers a block, waits one refresh and asserts the address is still dropped; one that forges a response for an allowlisted name and asserts no `ipset add`.

---

## 6. Test harness and CI

### GAP-25: the code-citation lint checks one of the three spellings in use; about 350 citations are never looked at
- Status: DONE (2026-11-17, review agent). `tests/test-code-references.sh` checks the two other spellings (`` `<file>: snippet` `` and `` `<file>`: `snippet` ``) as it checks the first, a path that is no tracked file there being prose; the fixture has a good and a stale citation of each. Each spelling is refused when wrapped or split across lines, as the first is. Five quoted error messages written that way carry the `ref-lint: allow:` marker or were reworded. The review logs in docs/reviews/ are checked for the first spelling, as before, but not the other two, in which their entries quote the code each found wrong, which its fix removes: the first fix skipped docs/reviews/ whole, which its review found checked 87 fewer citations than before. AGENTS.md, "Citing code", and docs/testing.md say so.
- **Area:** TST (`tests/test-code-references.sh`)
- **Source:** AGENTS.md, "Citing code": "`tests/test-code-references.sh` checks that every such snippet still occurs in the file it names."
- **Current state:** `ref_check()`'s `cite_re` matches only a bare file name followed by `: ` and a backticked snippet. Two other spellings are common, AGENTS.md's own among them, and match nothing. One has file and snippet inside one pair of backticks, as in `sandbox.sh: _pointer_missing()` or `entrypoint.sh: as_sandbox_user()`: about 310 in the scanned files. The other backticks the file on its own, as in `sandbox.sh`: `repos_path_in_container()`: about 37. A function renamed tomorrow leaves those citations stale and the test green. None is stale today: I resolved every one of both forms against the tree, and the only misses were quoted error messages, which are not citations.
- **Value / priority:** LOW. The guard exists because 21 of about 55 references had rotted; most of today's citations sit outside it.
- **Suggested approach:** teach `cite_re` the two other forms (same resolution, same `grep -qF`), with fixture lines for each; treat a snippet that names no tracked file as prose, as the numbered rule already does.

### GAP-26: a handful of "nothing is named / nothing is mounted" checks pass when their launch is refused outright
- Status: DONE (2026-11-17, review agent). Each of the eight checks also requires `LAUNCH_RC` 0. Six pass here; the two G117 checks run only where `tests/test-git-internals-ro-casefold.sh` does (a casefold tmpfs in a user namespace, or macOS), which neither this host nor CI offers, so the Mac agent ran them (2026-11-17, at `859662f`, macOS 26.7.3, APFS `TMPDIR`): the file passes with 0 failures, both G117 checks included.
- **Area:** TST (git-internals and launcher tests)
- **Source:** AGENTS.md, "Every case must have been seen failing"; the brief's "a fixture that never reaches the code path its name claims".
- **Current state:** `launch()` leaves an empty mount list and only an `ERROR:` in `$ERR` when the launcher refuses, and these checks assert only absences, with no `LAUNCH_RC` and no positive check on the same launch:
  - `tests/test-git-internals-ro-scan.sh`: "G11 a stray HEAD file is not taken for a git directory", "G18 a repository inside another's read-only hooks/ is left under it", "G63 removed, deinit'd and outside-worktree git directories do not warn".
  - `tests/test-git-internals-ro-config.sh`: "G72 empty include entries in planted repositories do not cut the walk of yours".
  - `tests/test-git-internals-ro-index.sh`: "G47 a target the other mount's own scan protects is not named".
  - `tests/test-git-internals-ro-casefold.sh`: "G117 the group's directories are not scanned with HOME written in another case", "G117 a worktree outside the mounts, its gitdir in another case, is known".
  - `tests/test-launcher-dir-ro.sh`: "T38 a link planted in the launcher's output directory is not walked".

  Today they do reach their code: the three scan launches exit 0 with mounts captured (instrumented run), and G72 goes red under a planted mutant. The other four were read, not run. The gap is that a later change which makes any of these fixtures refuse (a new refusal rule is the common kind of change here) turns the check into one that cannot fail, silently. For the mutation tier, a mutant that makes the launch die is still caught by neighbouring checks.
- **Value / priority:** LOW.
- **Suggested approach:** add `[[ "$LAUNCH_RC" == 0 ]] &&` to each, as the neighbouring checks have. A lint in the style of `tests/test-grep-q-pipelines.sh` could refuse a check whose every conjunct is negated.

### GAP-27: the weekly nvm bump PR is opened with `GITHUB_TOKEN`, so no `pull_request` workflow runs on it
- Status: DONE (2026-11-17, review agent; the user added the `NVM_BUMP_TOKEN` secret the same day). Confirmed first: the checks on the bump PRs #245 and #335 were started by the user (their runs' triggering actor), not by the job. The job now opens the PR with an `NVM_BUMP_TOKEN` secret where the repository has one (a fine-grained token with Contents and Pull requests write), falling back to `GITHUB_TOKEN` as before, and the PR body says to close and reopen it when no checks show.
- **Area:** CI (`.github/workflows/update-nvm-version.yml`)
- **Source:** AGENTS.md, "Execution layers": the PR layer is "every pull request … blocks merge".
- **Current state:** the PR is created by `peter-evans/create-pull-request` with `token: ${{ secrets.GITHUB_TOKEN }}`. GitHub starts no workflow run for events caused by that token (other than `workflow_dispatch` and `repository_dispatch`), so `tests.yml` and `integration.yml` do not run on the one PR that changes the Dockerfile's nvm pin. Either it shows no checks and is merged unverified (the first real run is the push to main), or required checks keep it unmergeable until someone closes and reopens it. PLAUSIBLE: this is GitHub's documented behaviour; I could not look at this repository's PR history or branch protection.
- **Value / priority:** LOW. A broken nvm release would first show on main.
- **Suggested approach:** create the PR with a fine-grained PAT or a GitHub App token, or have the job start the two workflows on the branch by `workflow_dispatch` after opening the PR. One PR's check list would confirm which case applies.


### GAP-32: `verify-on-host.sh` Phase 6 takes two days or more on macOS, which AGENTS.md says runs it before a release
- Status: FIXED (2026-12-06, Linux agent; the user's choice, 2026-12-06, on the measurements in the note dated 2026-12-05 below). On macOS an unset `PHASES` leaves Phase 6 out of `verify-on-host.sh`, and a `NOTE:` names the `PHASES=6` that runs it: CI runs the whole corpus on every pull request and is the reference. Asked for there, Phase 6 runs at up to four workers (`tests/falsify/run.sh: fr_fork_cost_cap()`, which allowed one), with a 300 s clock (Linux keeps 120), and without the 19 targets that run only inside a Linux container, named in `tests/falsify/container-only.conf`: about 12 hours, estimated. That also ends the red run below, `repo-git-reset.sh` being one of the 19. Linux is unchanged. Two things a Mac has not measured, the largest targets at four workers and the macOS-only survivors among the 85 % of host-side mutants no sample ran, are asked of the Mac agent as PLAT-14 in [the platform-issues doc](2026-10-26-platform-issues.md): measured 2026-12-22, in the note of that date below (33 h 47 min at four workers, not 12; the survivors are ledgered). Before: OPEN (logged 2026-11-27), the decision left for later (the user's choice, 2026-11-27), its measurements asked of the Mac agent as PLAT-13 (2026-12-02).
- **Area:** TST (`verify-on-host.sh` Phase 6)
- **Source:** AGENTS.md: "**macOS runs the tier in `verify-on-host.sh` Phase 6**, before a release — not per change."
- **Current state:** the corpus was 519 mutants when a Mac last ran it whole (97 minutes at one worker, 2026-08-28: about nine times CI's wall time per mutant); it is over 4,000 now, `project.sh`'s 1,175 among them, and CI's four-worker jobs spend about 380 minutes on it (2026-11-27). At that rate Phase 6 takes two days or more on a Mac, a day of it `project.sh`'s run even with CI's `--select-oracles --stop-at-kill`, which Phase 6 now passes it. `fr_fork_cost_cap` keeps macOS at one worker, for a measured reason (six workers bought 1.21x and turned two kills UNPROVEN). `project.sh`'s oracles have not run on macOS since they were split (2026-11-18), and `confirm`'s test needs util-linux `script -qec`.
- **Value / priority:** MEDIUM. A release check nobody can run in time is one nobody runs; the BSD-userland findings it exists for (F31's APFS band, the assertless kills of 2026-08-20) come from the hermetic suite (Phase 5) and a few targets, not from the whole corpus.
- **Suggested approach:** decide what macOS's Phase 6 is for. Candidates: a subset of targets (those with BSD-specific code paths, or all but the largest), named and counted rather than silent; the tier as an opt-in there, CI being the reference; or more workers once fork cost is measured again on current macOS.
- **Measured on a Mac, 2026-12-05 (PLAT-13, Mac agent).** Apple M5 Pro (18 cores: 6 performance, 12 efficiency), 64 GB, macOS 27.2.1 (26B131), Homebrew bash 5.3.20, BSD `find`, `chmod` and `stat` first on `PATH` (`/usr/bin/find`, `/bin/chmod`, `/usr/bin/stat`). A clean clone under `~` at `e7e0ef9`, the tree `229287a` merged, run under `caffeinate -i` with Colima idle and nothing else running but the machine's endpoint-security agents, which took about 70 % of one core between them throughout. PLAT-13's step 1 is a row in docs/testing.md's "Platforms exercised".
  - **What a mutant costs (step 2).** Every target `--list-targets` names (42), each `--jobs 1 --timeout 120 --slice 1/10`, `project.sh` and `sandbox-common.sh` with `--select-oracles --stop-at-kill`, a target whose slice kept fewer than 5 mutants run whole, and `repo-git-reset.sh` with `--timeout 300` (below). Each estimate scales the summed `MUTANT|` time by the `SLICE|` record's generated over kept and adds the rest of the `TARGET|` time once. Sorted by estimate:

    | Target | Mutants run | Killed | Survived | Unproven | Clock fired | Sample wall | Whole target, estimated |
    |---|---|---|---|---|---|---|---|
    | `repo-git-reset.sh` | 40 of 394 | 38 | 2 | 0 | 0 | 7,573 s | 69,623 s (19.3 h) |
    | `project.sh` | 118 of 1,178 | 114 | 4 | 0 | 1 | 6,384 s | 56,935 s (15.8 h) |
    | `sandbox-common.sh` | 85 of 838 | 81 | 3 | 1 | 3 | 6,587 s | 45,698 s (12.7 h) |
    | `group.sh` | 27 of 263 | 27 | 0 | 0 | 0 | 1,865 s | 16,792 s (4.7 h) |
    | `version.sh` | 18 of 171 | 18 | 0 | 0 | 0 | 605 s | 4,897 s (1.4 h) |
    | `tests/lib-verify-repo.sh` | 7 of 55 | 6 | 0 | 1 | 0 | 818 s | 4,170 s (1.2 h) |
    | `entrypoint.sh` | 7 of 75 | 6 | 1 | 0 | 0 | 362 s | 2,776 s |
    | `agent-tmp.sh` | 8 of 66 | 6 | 2 | 0 | 0 | 416 s | 2,557 s |
    | `project-files.sh` | 28 of 269 | 28 | 0 | 0 | 0 | 301 s | 2,523 s |
    | `agent-tools-reconcile.sh` | 9 of 93 | 6 | 3 | 0 | 0 | 319 s | 2,400 s |
    | `capture-blocked-traffic.sh` | 12 of 106 | 12 | 0 | 0 | 0 | 230 s | 1,730 s |
    | `start-services.sh` | 8 of 68 | 8 | 0 | 0 | 1 | 204 s | 1,480 s |
    | `migrate-runme.sh` | 11 of 111 | 11 | 0 | 0 | 0 | 152 s | 1,098 s |
    | `tests/lib-layer-checks.sh` | 33 of 306 | 33 | 0 | 0 | 0 | 136 s | 1,042 s |
    | `capture-agent-destinations.sh` | 5 of 38 | 5 | 0 | 0 | 0 | 148 s | 1,008 s |
    | `services.d/redis.sh` | 18 of 18 (whole) | 18 | 0 | 0 | 5 | 1,007 s | 1,003 s |
    | `extract-discovery.sh` | 9 of 85 | 9 | 0 | 0 | 0 | 140 s | 955 s |
    | `ai-containers-report.sh` | 7 of 64 | 7 | 0 | 0 | 0 | 129 s | 811 s |
    | `services.d/postgres.sh` | 6 of 58 | 6 | 0 | 0 | 0 | 121 s | 777 s |
    | `services.d/mariadb.sh` | 12 of 12 (whole) | 12 | 0 | 0 | 3 | 719 s | 715 s |
    | `tests/lib-path-isolation.sh` | 14 of 14 (whole) | 13 | 1 | 0 | 0 | 702 s | 698 s |
    | `tests/bash-dialect-lint.sh` | 6 of 53 | 6 | 0 | 0 | 0 | 119 s | 669 s |
    | `services.d/mysql.sh` | 8 of 58 | 8 | 0 | 0 | 0 | 115 s | 606 s |
    | `refresh-ipset-allowlist.sh` | 34 of 34 (whole) | 34 | 0 | 0 | 4 | 574 s | 570 s |
    | `tests/integration/mutate.sh` | 7 of 60 | 7 | 0 | 0 | 0 | 92 s | 537 s |
    | `rvm-reconcile.sh` | 42 of 42 (whole) | 42 | 0 | 0 | 0 | 520 s | 516 s |
    | `link-default-ruby.sh` | 5 of 44 | 5 | 0 | 0 | 0 | 97 s | 447 s |
    | `install-node-lts.sh` | 27 of 27 (whole) | 25 | 0 | 2 | 3 | 425 s | 421 s |
    | `services.d/mongo.sh` | 17 of 17 (whole) | 17 | 0 | 0 | 0 | 247 s | 243 s |
    | `tests/portability.sh` | 30 of 30 (whole) | 27 | 3 | 0 | 0 | 169 s | 164 s |
    | `link-node-globals.sh` | 6 of 54 | 6 | 0 | 0 | 0 | 33 s | 161 s |
    | `link-agent-tools.sh` | 5 of 51 | 4 | 1 | 0 | 0 | 29 s | 156 s |
    | `tools-lib.sh` | 17 of 17 (whole) | 17 | 0 | 0 | 0 | 151 s | 146 s |
    | `tests/integration/docker-shim.sh` | 6 of 58 | 6 | 0 | 0 | 0 | 28 s | 136 s |
    | `bash-floor.sh` | 11 of 11 (whole) | 11 | 0 | 0 | 0 | 139 s | 135 s |
    | `changelog-section.sh` | 5 of 49 | 5 | 0 | 0 | 0 | 28 s | 119 s |
    | `install-agent-skills.sh` | 6 of 60 | 4 | 2 | 0 | 0 | 22 s | 106 s |
    | `changelog-coverage.sh` | 17 of 17 (whole) | 17 | 0 | 0 | 0 | 75 s | 70 s |
    | `host-preflight.sh` | 13 of 13 (whole) | 13 | 0 | 0 | 0 | 70 s | 65 s |
    | `shared-files.sh` | 5 of 5 (whole) | 5 | 0 | 0 | 0 | 48 s | 44 s |
    | `check-sandbox-version.sh` | 15 of 15 (whole) | 15 | 0 | 0 | 0 | 44 s | 40 s |
    | `release-title.sh` | 7 of 7 (whole) | 7 | 0 | 0 | 0 | 14 s | 10 s |

    In all, 771 of 5,004 mutants ran, in 8.9 h of samples: 745 killed (20 of them with a clock firing), 22 survived, 4 unproven. **The whole corpus at one worker: about 225,000 s, 62.5 h, 45 s a mutant.** Four targets are 52.5 h of it; the other 38 together are 10.0 h. The deep pass Phase 6 also runs is not in these numbers. This Mac's last whole run, at 893 mutants on 2026-10-09, took about 3.9 h, 15.7 s a mutant: the cost of a mutant has nearly tripled since, as the heavy oracle sets joined. A worker here pays about 1.2 times what one of CI's falsify jobs pays per mutant for `project.sh` (48 s against 39) and `sandbox-common.sh` (55 s against 44), 2.1 times for `group.sh` (64 s against 31) and 3.9 times for `repo-git-reset.sh` (177 s against 46), and 1.7 times over the whole corpus (62.5 h against at most 38 worker-hours). CI's figures come from run 47530179067, whose 21 falsify jobs took 566 minutes, and count each job's minutes four times, once per worker, which makes them an upper bound. So CI's edge is its 21 parallel jobs more than its speed per mutant.
  - **Phase 6 at its defaults ends red here.** `tests/test-repo-git-reset.sh` alone takes 174 to 179 s on this Mac, over the 120 s its baseline gets (`--timeout` times one oracle, tests/falsify/run.sh: `fr_effective_timeout()`). So `repo-git-reset.sh` is `SKIPPED|…|baseline-not-green`, `tests/falsify/run.sh` exits 1, and about 15 h in Phase 6 reports "the falsify corpus did not complete — the ledger was not scored" for the whole main pass. `project.sh`'s and `sandbox-common.sh`'s passes then take another 28.5 h, about 43 h in all. With `--timeout 300` the slice ran: 40 of 394 mutants, 38 killed, both survivors in the ledger, 175 s a mutant.
  - **Whether more workers pay (step 3).** `group.sh`'s slice of 27 mutants, `--timeout 120`: 1,865 s at one worker, 939 s at two (1.99 times faster), 588 s at four (3.17 times). All 27 were killed in every run, and no verdict changed. The summed mutant time grew 11 % at four workers (from 1,709 s to 1,903 s), so contention costs something, but far less than the gain. On 2026-08-29, on an earlier macOS, six workers had bought only 1.21 times. But the load eats the clock first. `group.sh:cond-negate:87d557d4c095e878cc0592162ba5ffcc22106e95` took 115 s at one worker and 109 s at two. At four it reached its 120 s clock and was killed only because its `FAIL:` line came first (`timeout+failline`). That clock is `--timeout` times the oracle count, so the test's own clock (250 s here) was never reached. So `FALSIFY_TIMEOUT` has to rise with `FALSIFY_JOBS`, as `fr_fork_cost_cap()`'s comment says. If `group.sh`'s 3.17 times held across the corpus, `FALSIFY_JOBS=4 FALSIFY_TIMEOUT=300` would take about 20 h. Not measured: more than four workers, and `repo-git-reset.sh` or `project.sh` under load.
  - **The ratchet failed here too.** `tests/falsify/check-ledger.sh` against each sample found no obsolete entry. It found three survivors with no ledger entry, each a line that decides nothing on macOS; CI's ratchet passed without them on the same tree, so Linux kills all three:
    - `install-agent-skills.sh:logic-flip:77eae5cd67f2b6d4e7ae5c6fc0a034f665a18a6b`: macOS has no `flock(1)`, so the lock is skipped before that line.
    - `project.sh:cond-negate:02464449e8227e071306cc8e843cc8030daeb711`: BSD `mv` has no `-T`, so `_prj_mv_to()`'s probe fails either way.
    - `sandbox-common.sh:return-flip:427cd72a05f3f225ef092e8f6a779a2ca4681369`: in a UTF-8 locale, macOS's `[[:space:]]` already matches a no-break space, as glibc's does not (checked). So `_mount_representable()`'s loop over Unicode spaces never decides.

    Each now has an `ENV-DEPENDENT:` entry in `tests/falsify/survivors.txt`, which check D exempts. The 85 % of the corpus left unsampled will hold more, and only a whole run finds them.
  - **What that means for the candidates above** (the decision stays the user's). As Phase 6 stands: about 43 h, ending red. A subset: everything but the four largest targets is 10.0 h at one worker. Opt-in, with CI as the reference: the Mac keeps Phase 5 and the per-slice demonstrations. More workers: about 20 h at four with a 300 s clock, if the scaling holds, plus the ledger entries a whole run finds.
  - **Run on a Mac, 2026-12-21 to 2026-12-22 (PLAT-14, Mac agent).** The same Mac, doing nothing else, under `caffeinate -i`, a clean clone under `~` at `eb67fbb`: `PHASES=6 bash ./verify-on-host.sh`, with neither `FALSIFY_JOBS` nor `FALSIFY_TIMEOUT` set. The banner named `jobs=auto, timeout=300` and `up to 4 workers on macOS`, `--jobs auto` resolved to 4, and macOS skipped the 21 targets `tests/falsify/container-only.conf` names, `repo-git-reset.sh` among them. It took **33 h 47 min** and ended `RESULT: FAILED — 4 phase(s) of [6]`:

    | Pass | Mutants | Killed | Survived | Unproven | Timeouts | Wall | Ledger |
    |---|---|---|---|---|---|---|---|
    | the corpus, 29 of its 31 targets | 2,633 | 2,567 | 52 | 14 | 20 | 9.3 h | not scored: two oracles red on the pristine tree (scored after: 9 survivors with no entry, 8 identities) |
    | `project.sh` | 1,210 | 1,148 | 34 | 28 | 38 | 8.1 h | rejected: 4 survivors with no entry, 3 identities |
    | `sandbox-common.sh` | 974 | 933 | 36 | 5 | 16 | 6.2 h | rejected: 2 |
    | `repo.sh` | 587 | 581 | 5 | 1 | 4 | 4.8 h | OK |
    | `build.sh` | 319 | 316 | 0 | 3 | 3 | 1.8 h | OK |
    | `project-init.sh` | 285 | 280 | 1 | 4 | 3 | 2.2 h | OK |
    | `sync-to-projects.sh` | 210 | 205 | 2 | 3 | 3 | 1.0 h | OK |
    | the deep pass (`version.sh`, `stmt-delete`) | 111 | 107 | 1 | 3 | 3 | 0.3 h | rejected: 1 |

  - **Against the estimate.** The banner said more than 12 hours: the 38 h PLAT-13 estimated at one worker for the targets of 2026-12-05, divided by the 3.17 times its 27-mutant `group.sh` slice gained at four. Those targets took 19.7 h here (the corpus's 5.3 h, `project.sh` 8.1 h and `sandbox-common.sh` 6.2 h), for two reasons. They grew: `project.sh` from 1,178 mutants to 1,210, `sandbox-common.sh` from 838 to 974, `group.sh` from 263 to 362. And four workers gained about two times a mutant, not 3.17: from 48.3 s to 24.1 s on `project.sh` (2.0 times), 54.5 s to 23.1 s on `sandbox-common.sh` (2.4) and 63.8 s to 32.2 s on `group.sh` (2.0). The targets activated since, which no Mac had timed, took 13.8 h: `repo.sh` 4.8 h, `verify-on-host.sh` 2.7 h, `project-init.sh` 2.2 h, `build.sh` 1.8 h, `sync-to-projects.sh` and `tests/integration/run.sh` 1.0 h each, `tests/integration/lib.sh` 0.3 h, the five smallest 0.1 h together. The deep pass took 0.3 h.
  - **Verdicts and load.** 61 of 6,329 mutants were unproven (1 %), 28 of them in `project.sh`'s pass, each stopped by a test's own clock (300 s, or 585 s for `tests/test-project-mv.sh`); no pass printed the `NOTE:` that more than a tenth timed out. One of the corpus pass's 58 controls failed: `tests/test-migrate-runme.sh` went red on the pristine tree under the run's load (18.5 s), so a kill near it may be the machine's. Run alone three times after, it passed each time, in 17 to 20 s. CI keeps a falsify job's records only when the job fails, so this run cannot be compared with CI's mutant by mutant; that every falsify job of CI's run at `eb67fbb` passed its ratchet is what says each survivor below is killed there.
  - **What it found.** Two test bugs, TST-78 and TST-79 (2026-12-15 bugs review, section 9, where findings after that review go), each a way of making a failure that does not work on macOS, so the corpus pass skipped `multiline-env.sh` and `tests/lib-git-config.sh` and was not scored. And sixteen survivors with no ledger entry, fourteen identities on twelve lines, all `ENV-DEPENDENT:` now, each on a line that decides nothing on that Mac: BSD `mv` has no `-T` (`project.sh` twice, `project-files.sh`); fdescfs's `/dev/fd` never matches `-ef` and is no link (`project-files.sh`); BSD `mktemp -u` fails in a read-only directory before the line is reached (`project-files.sh`); APFS cannot hold a name that is not UTF-8, and the `uname == Linux` half is false (`sandbox-common.sh`); Homebrew's git is not `/usr/bin/git`, and BSD `env` cannot restore an ignored SIGINT (`version.sh`); Homebrew coreutils gives `gtimeout` the same bound (`extract-discovery.sh`). With them, `tests/falsify/check-ledger.sh` passes against all eight passes the run kept, the corpus pass's included.
  - **The two targets skipped,** run after with the fixed oracles, `--jobs auto --timeout 300`: `tests/lib-git-config.sh`, 34 mutants, every one killed, in 5.5 min; `multiline-env.sh`, 89, of which 86 killed, 1 survived (its `&& true`, already an `EQUIVALENT:` entry) and 2 unproven (a read loop made endless, which the test bounds at 60 s and reports as a scaffold failure, never a kill), in 3.5 min. The ledger passes against both.

---

## 7. Designs, plans and docs

### GAP-28: project.sh was to be an active falsify target; it is DEFERRED and its spec says IMPLEMENTED
- Status: DONE (2026-11-18 to 2026-11-19, WSL native agent). tests/test-project-tool.sh is four files by command, `tests/test-project-{tool,rm,mv,gc}.sh`, sharing `tests/lib-project-tool.sh`, and `project.sh` is an active row with the four as its oracle. Split, it still did not fit a shard: its 1,175 mutants took 405 min on four workers with `--select-oracles --stop-at-kill` (965 killed, 174 survived, 36 unproven). So `run.sh --slice K/N` deals a target's identities to N slices, each to the slice with the fewest mutants so far (195 to 197 each here), records the identities it dealt elsewhere (`ELSEWHERE|`) so that `tests/falsify/check-ledger.sh` skips their entries rather than calling them stale, and CI runs `project-1` to `project-6`, one slice each; `tests/test-falsify-shards.sh` checks that the matrix and `FALSIFY_PROJECT_SLICES` give each slice one job. The survivors were killed (158 of the 210 non-kills, each seen failing under its mutant) or classified: 18 EQUIVALENT, one ENV-DEPENDENT group (`confirm`'s test needs util-linux `script -qec`), 33 unproven left (loops damaged into never ending). The six slices, run as CI runs them: 1,118 killed, 24 survived, 33 unproven, every slice green under `tests/falsify/check-ledger.sh --strict`, 63 to 69 min each with 176 to 199 mutants (89 min for one of 250, before the deal was balanced). Found on the way: a test that reads its stdin ate the rest of the runner's list of mutants, every worker having inherited it, and the run exited 0 having measured 5 of 250; the list is read on a descriptor of its own now, workers get `/dev/null`, and a list cut short fails the run (`tests/test-falsify-run.sh`, seen failing first).
- **Area:** tests / falsify
- **Source:** docs/superpowers/specs/2026-11-14-project-tool-design.md, Constraints: "`project.sh` registered as a falsify target"; docs/superpowers/plans/2026-11-14-project-tool.md, Task 8: "Modify: `tests/falsify/targets.conf` (active row `project.sh|EXECUTED-WHOLE|test-project-tool.sh`)", "Expected: no unledgered survivor". The spec's status line reads "IMPLEMENTED 2026-11-15" and lists its amendments, this one not among them.
- **Current state:** tests/falsify/targets.conf: `#DEFERRED|project.sh|EXECUTED-WHOLE|test-project-tool.sh|-|scored once 2026-11-15 at 37fd86b … 1129 mutants, 800 killed, 6 survived … 323 unproven (oracle timeouts under load, not verdicts)`. So CI never scores a 2300-line tool whose commands delete directories, images and volumes; 29% of its mutants have no verdict at all, and the fixes made after `37fd86b` (`7733768` and later: owner labels in mv, the shell's `EXTRA_MOUNTS`/`REPOS`) were never scored. The row states the reason, so it is not hidden, but neither the spec, the plan nor the feature-gaps review records it as owed (GAP-2 covers the files deferred at the time of that review, not this one).
- **Value / priority:** LOW to MEDIUM. The anti-goals of the spec ("removes anything it did not list first", "removes a working copy without having named it as at risk") are exactly what a surviving mutant in `cmd_rm()`/`cmd_gc()` would break.
- **Suggested approach:** split tests/test-project-tool.sh by command (rm, mv, gc, plumbing) so each oracle fits a shard, activate the row per `--target` shard as `repo-git-reset.sh` has, and note the deferral in the spec's status line until then.

### GAP-29: `REPO_HELPER_MEMORY` is documented only in AGENTS.md
- Status: DONE (2026-11-17, review agent). docs/configuration.md's table has the row.
- **Area:** docs / repo.sh
- **Source:** docs/reviews/2026-10-26-bugs-review.md, REPO-7: "Status: FIXED (batch 4) … `REPO_HELPER_MEMORY` validated, documented and machine-only"; docs/multiple-projects.md says `sandbox.env` may set only the launcher's own variables, "those in configuration.md".
- **Current state:** the variable is in AGENTS.md's table and in repo.sh: `git_helper_run()` (default `4g`), and in no user doc: `grep -rn REPO_HELPER_MEMORY docs/*.md docs/components README.md` prints nothing. It is the only row of AGENTS.md's variable table missing from docs/configuration.md (diffed by script). A user learns of it only from the out-of-memory error text.
- **Value / priority:** LOW.
- **Suggested approach:** add the row to docs/configuration.md and a line under `reset`/`sync` in docs/repos-and-mounts.md.
