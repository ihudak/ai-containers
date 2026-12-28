# Container Copies Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** `SANDBOX_COPIES=on` gives every container its own copy of the specs repository and of the working directory, made, chosen, kept up to date and tidied by the launcher.

**Architecture:** Four small scripts with one job each: `copy-judge.sh` says what is unfinished in one repository, `copy-make.sh` makes one copy, `copies-lib.sh` knows sets, records and which set a launch gets, `copies-refresh.sh` brings a set up to date inside the container. `sandbox.sh` turns each original into its copy's folder before it composes any mount; `copies.sh` and `project.sh` list and remove sets through the same library.

**Tech Stack:** bash (5.1 floor), git (host: whatever is there; seed helper image: Alpine's), Docker, the repository's hermetic suite and integration harness.

**Spec:** `docs/superpowers/specs/2026-12-26-container-copies-design.md`

This plan is the design's first step, host folders. Repo volumes get a plan of their own once this step has been used on a real machine; until then `@name` stays shared, with a line that says so (Task 6).

## Global Constraints

- `SANDBOX_COPIES`: unset or `off`, `specs`, `on`; anything else refuses the launch. Portable (`env_key_portable`).
- `SANDBOX_COPIES_DIR` (default `$HOME/ai-containers-copies`) is machine-only. `SANDBOX_COPIES_IGNORED`: unset or `on`, `off`; portable.
- Layout: `<copies dir>/<project>/<n>/<repository>`; everything the launcher records lies in `<copies dir>/<project>/.sets/`, never in a folder a container sees.
- The working directory of set `n` is `/workspace/<basename>-<n>`; the specs stay `/workspace/specs`.
- With copies off, the `docker run` a launch composes is the one of today, byte for byte.
- Nothing writes to an original: host git there runs with `GIT_OPTIONAL_LOCKS=0`, `core.hooksPath=/dev/null` and `core.fsmonitor=false`.
- The host's git never runs in a copy after it was made. Reading one happens in the seed helper image: read-only, `--network none`, as the user, with a time limit.
- What cannot be checked counts as unfinished. Nothing unfinished is ever removed without being listed and asked about.
- No construct newer than bash 5.1, no GNU-only flag outside a container (`tests/bash-dialect-lint.sh`, `docs/contributing.md`).
- Code is cited by what it says, never by line number (`tests/test-code-references.sh`).
- Every test is seen failing first, and the commit message says so.
- Every user-visible string goes through `_term`/`_q` where it holds a path or a branch name.

## Review Focus

1. **A worktree under an ignored folder with uncommitted work.** `git status` in the main checkout says nothing, so the set would be handed to the next container and `gc` would offer it. It must count as unfinished. Task 1, `worktree_in_ignored`.
2. **A launch killed with Ctrl-C or by a closed terminal while it makes a copy.** The next launch must remove that half copy alone, and must never take it for a finished one. Task 4, `stopped_while_making`; Task 6, `ctrl_c`.
3. **Two terminals, `./runme.sh` in both within the same second.** Two sets, never one. Task 4, `two_at_once`.
4. **An original whose default branch is not `main`, or whose `origin/HEAD` is not set.** The copy must stand on the right branch and be free. Task 3, `default_named_develop`, `no_origin_head`.
5. **Folder names with spaces, an apostrophe or a letter such as `ü`** in the project, the specs path or a branch. Everything works, and nothing prints raw control characters. Task 3 and Task 4, `odd_names`; Task 8, `odd_names`.

---

### Task 1: `copy-judge.sh`, what is unfinished in one repository

**Files:**
- Create: `copy-judge.sh`, `tests/test-copy-judge.sh`
- Modify: `tests/falsify/targets.conf` (a DEFERRED row, made ACTIVE in Task 11)

**Interfaces:**
- Produces: `copy-judge.sh <dir> [--first] [--ignored-since <epoch>]`. With `--first` it stops at the first `WORK`, the cheapest questions asked first (operation, branch, stash, commits, then the files), and ends without `DONE`. Records on stdout, one per line, fields split by a tab, a newline or tab in a name printed as `?`:

      HEAD	<where>	<branch, or "-" where detached>
      WORK	<where>	<change|untracked|stash|operation|commits|branch|unread>	<detail>
      IGNORED	<path>
      DONE

  `<where>` is `.`, or the path of a linked worktree or nested repository inside `<dir>`. `DONE` is the last line and comes only where everything was read; without it the caller counts the repository as unfinished. Exit 0 with `DONE`, 1 without.
- The default branch is what `refs/remotes/origin/HEAD` names; without it, `WORK . unread "origin/HEAD is not set"`.

- [ ] **Step 1: Write `tests/test-copy-judge.sh`.** Scaffold as `tests/test-repo-git-reset.sh` (real repositories, `HOME` and git configuration of its own). A helper `world` makes a bare remote and a clone on `main` with one commit pushed and `origin/HEAD` set. Each case below asserts the exact records:

  | case | made by | expects |
  |---|---|---|
  | `clean` | nothing | `HEAD . main`, `DONE`, no `WORK` |
  | `change` | edit a tracked file | `WORK . change 1` |
  | `staged` | `git add` of an edit | `WORK . change 1` |
  | `untracked` | a new file | `WORK . untracked 1` |
  | `stash` | `git stash` | `WORK . stash 1` |
  | `commit_here` | a commit on `main` | `WORK . commits main: 1` |
  | `branch_pushed` | `feat/x` pushed, back on `main` | `WORK . branch feat/x` |
  | `branch_local` | `feat/x` with 2 commits, not pushed | `WORK . branch feat/x`, `WORK . commits feat/x: 2` |
  | `detached` | commit on a detached HEAD | `HEAD . -`, `WORK . commits (detached): 1` |
  | `merging`, `rebasing`, `picking` | each stopped at a conflict | `WORK . operation merge` (`rebase`, `cherry-pick`) |
  | `worktree_in_ignored` | `.claude/` ignored, worktree `.claude/worktrees/x`, an uncommitted file there | `WORK .claude/worktrees/x change` or `untracked` |
  | `worktree_gone` | the same, its folder removed by hand | `WORK .claude/worktrees/x branch …`, `DONE` |
  | `nested` | a repository with a commit and no remote in an ignored folder | `WORK vendor/y commits …` |
  | `ignored_since` | an ignored file older, one newer than the epoch | `IGNORED` for the newer alone; with no option none |
  | `fifo` | a FIFO in the worktree, one as `.git/index` | `WORK . unread …`, returns within 5 s |
  | `no_git`, `broken_head`, `lost_object` | folder with no `.git`; `HEAD` of garbage; an object deleted | `WORK . unread …`, no `DONE` |
  | `lfs_without_client` | `.gitattributes` names `filter=lfs`, no such filter configured | no `WORK` for a file whose index entry fits |
  | `odd_names` | branch `feat/ü 'x'`, file with a newline | one line per record |

- [ ] **Step 2: Run it:** `bash tests/run-all.sh copy-judge`. Expected: FAIL, `copy-judge.sh` is not there.
- [ ] **Step 3: Write `copy-judge.sh`.** Every git call: `GIT_OPTIONAL_LOCKS=0 GIT_NO_LAZY_FETCH=1 GIT_ALLOW_PROTOCOL=none`, `-c core.hooksPath=/dev/null -c core.fsmonitor=false -c core.checkStat=minimal -c core.trustctime=false -c safe.directory='*'`. The FIFO and device search comes before the first git call. `commits` counts `git rev-list --count <ref> --not --remotes`. Linked worktrees come from `git worktree list --porcelain -z`, nested repositories from a search for `.git` below `<dir>` that enters ignored folders and stops at each find; each is judged by the same function.
- [ ] **Step 4: Run it again.** Expected: PASS. Run it on macOS and in the seed helper image too: `docker run --rm --network none -v "$PWD":/w:ro --entrypoint bash ai-containers-seed /w/tests/test-copy-judge.sh`.
- [ ] **Step 5: Commit** `feat(copies): copy-judge.sh says what is unfinished in a repository`.

### Task 2: Is judging fast enough? A decision before the rest is built

**Files:**
- Create: `docs/superpowers/2026-12-26-container-copies-measurements.md`

- [x] **Step 1: Measure** on macOS with Colima (needs the user's word to start it) and on Linux, for a repository of about 6,000 files and one of about 50,000: `docker run --rm --network none -v <copy>:<its path in the container>:ro ai-containers-seed copy-judge.sh`, five times each, the first apart from the others; once after a container worked in the copy, once after the host's editor touched ten files.
- [x] **Step 2: Write the numbers down** with machine, versions and commands.
- [x] **Step 3: Decide.** Done 2026-12-26: way (a), refined, see the page. As planned: at most 2 s for the common case (6,000 files, not the first time): go on. Above it: stop and bring the user the numbers with these two ways out. (a) `sandbox.sh` judges when the container ends and keeps the answer beside a fingerprint of `HEAD`, the index and the refs, so that a launch only judges a set whose fingerprint differs. (b) Judging runs before the prompt of the next container for sets that are not wanted, so that no launch waits for it.
- [ ] **Step 4: Commit** `docs(copies): what judging a set costs`.

### Task 3: `copy-make.sh`, one copy of one original

**Files:**
- Create: `copy-make.sh`, `tests/test-copy-make.sh`

**Interfaces:**
- Produces: `copy-make.sh <original> <dest> [--no-ignored]`. `<dest>` does not exist and its parent does. Exit 0: the copy stands. Exit 3: not copied, one word on stdout: `not-git`, `not-top` (inside a repository, not its top), `no-origin`. Exit 1: failed, `ERROR:` on stderr, `<dest>` removed.

- [ ] **Step 1: Write `tests/test-copy-make.sh`** with these cases, each against real repositories. `same_original` runs after every case: a listing of the original with content hash, mode and mtime of each file, `.git` included, is unchanged.

  - `plain`: the copy is on `main` at `origin/main`; `git log` equals the original's; `origin` is the remote's URL; `git status` is empty; `copy-judge.sh` on it prints no `WORK`.
  - `pull_and_push`: `git pull` and `git push` with no arguments work on `main`.
  - `alone`: no object file has a second hard link; no `objects/info/alternates`; no `commondir`.
  - `original_is_busy`: the original on `feat/x`, with an edit, a stash and an unpushed branch: none of them is in the copy.
  - `default_named_develop`: the default branch is the one the original's `origin/HEAD` names, and the copy's `origin/HEAD` is set to it.
  - `no_origin_head`: where the original has none, it is the one of `origin/main` and `origin/master` that exists; with none or both, exit 1, and the message gives `git remote set-head origin -a` to run in the original.
  - `settings`: `user.name`, `workflows.sessionBranch` and a filter come along; `branch.feat/x.merge` does not; `.git/hooks/pre-commit` comes along with its mode; a line in `.git/info/exclude` still hides its file in the copy.
  - `ignored`: `.env` (mode 600 kept), `node_modules/` with a link in it; with `--no-ignored` neither. `.claude/worktrees/x` and a nested repository in an ignored folder stay out; their siblings come.
  - `launcher_dir`: `.ai-containers` of the original stays out, and an empty one is there; where the project tracks files in it, those are there from git.
  - `submodule`, `lfs` (objects in `.git/lfs`, no network): the submodule is checked out at its commit; the LFS object folder is there.
  - `linked_worktree_as_original`: a whole repository on the default branch.
  - `not_git`, `not_top`, `no_origin`: exit 3 and the word; nothing made.
  - `partial_clone`, `shallow`: the copy is one too, and works.
  - `odd_names`: spaces, an apostrophe and `ü` in both paths.
  - `no_space`: `cp` fails (stub on `PATH`): exit 1, `<dest>` gone.
- [ ] **Step 2: Run it.** Expected: FAIL.
- [ ] **Step 3: Write `copy-make.sh`.** Copying without writing: `cp -c` on macOS, `cp --reflink=auto` elsewhere, a plain `cp` where that flag is refused. The refs come by `git fetch <original>` of `refs/remotes/origin/*` and `refs/tags/*` into the same names. Ignored files come from `git ls-files -o -i --exclude-standard --directory -z` in the original.
- [ ] **Step 4: Run it again** on macOS and Linux. Expected: PASS.
- [ ] **Step 5: Measure** a repository of about 400 MB on each and add both numbers to the measurements page.
- [ ] **Step 6: Commit** `feat(copies): copy-make.sh makes a separate copy of a repository`.

### Task 4: `copies-lib.sh`, sets, records and the choice

**Files:**
- Create: `copies-lib.sh`, `tests/test-copies-lib.sh`
- Modify: `sandbox-common.sh` (`env_key_portable()`, `env_key_machine_only()`), `shared-files.sh`, `tests/test-shared-files-parity.sh`, `tests/test-sync-project.sh` (`expected_shared_files`), `AGENTS.md` (variable table), `project-init.sh` (commented lines in `sandbox.local.env`)

**Interfaces:**
- Consumes: `copy-judge.sh`, `copy-make.sh`; `_seed_proc()`, `sanitize_volume_token()`, `workcopy_tag()`, `ai_containers_owner_id()` of `sandbox-common.sh`.
- Produces, for Tasks 5 to 9:

      copies_dir                                    # prints SANDBOX_COPIES_DIR or the default, absolute
      copies_project <launcher dir> [--make]        # sets COPIES_PROJECT, the project's folder; rc 1 where there is none
      copies_sets                                   # the numbers of the project's sets, ascending, one per line
      copies_hold <n>                               # record: this launch has set n; rc 1 where another has it
      copies_release                                # drops this launch's record
      copies_holder <n>                             # prints who has it (container name or "a launch"); rc 1 where nobody
      copies_repos <n>                              # "<repository>\0<original>\0" for each finished copy
      copies_ensure <n> <original> <path in container>   # makes the copy where it is missing; sets COPIES_PATH, its folder on the host; rc 3 as copy-make.sh, word in COPIES_WHY
      copies_judge <n> [--first] [--ignored]        # copy-judge.sh for each repository of the set; records prefixed "<repository>\t"
      copies_remember <n>                           # judges the set and keeps the answer; what sandbox.sh calls when its container has ended
      copies_work <n>                               # one short line of what is unfinished; rc 0 where the set is free, 1 where not; by the kept answer where nothing has changed since
      copies_pick <"" | new | number>               # sets COPIES_SET and COPIES_NEW, holds it; says what it passed over
      copies_drop <n>                               # removes the set, its records last; rc 1 where somebody has it

- Records in `<project>/.sets/`: `project` (the launcher directory's physical path), `<n>/launch` (`_seed_proc`'s line), `<n>/making.<repository>`, `<n>/original.<repository>` (the original's physical path; there only once the copy is finished), `<n>/path.<repository>` (where the set's container has it), `<n>/made.<repository>` (its mtime is when), `<n>/judged` (the kept answer; its mtime is the moment before it was asked, on the host's clock). `<repository>` is the original's basename; a second original of that name in one set gets the suffix `workcopy_tag()` gives, since a specs repository and a working directory may well be named alike.
- `copies_judge` makes one `docker run --rm --network none --user <uid>:<gid>` of the seed helper image for the whole set: `copy-judge.sh` and each copy mounted read-only, each copy at its recorded path in the container, because a linked worktree names its place by an absolute one; the file that the user's `core.excludesFile` names, else `~/.config/git/ignore`, mounted and set the same way, without which what it hides would count as unfinished. It is ended after 30 s.
- `ensure_seed_image()` moves from `repo.sh` to `sandbox-common.sh`, unchanged, for both to use.
- `copies_ensure` hands `--no-ignored` on where `SANDBOX_COPIES_IGNORED=off`.
- The container carries the label `ai-containers.copyset=<project folder's name>/<n>` beside `ai-containers.owner`.

- [ ] **Step 1: Write `tests/test-copies-lib.sh`** (real repositories; a fake `docker` that runs `copy-judge.sh` on the mounted folder and answers `docker ps` from a file). Cases:
  - `first_set` is 1, `lowest_free`: with 1 in use, 2 free, 3 unfinished: 2; `gap`: with 1 and 3 there and unfinished, a new one is 2.
  - `unfinished_unasked`: the launch asks for the specs alone, the set's code repository has an edit: passed over.
  - `judge_fails`, `judge_hangs` (killed at its limit), `no_done`: passed over, never free.
  - `two_at_once`: 20 pairs started together, never one number twice.
  - `held_by_launch`, `held_by_container` (record gone, label there), `stale_record` (its process is gone, no container): the first two are in use, the third is not.
  - `other_daemon`: `docker ps` shows nothing, the record's process lives: in use.
  - `docker_silent`: `docker ps` fails: every set counts as in use, and the launch says why.
  - `stopped_while_making`: `making.x` with a gone process: `x` alone is removed, its finished neighbour with an edit in it stays as it is.
  - `same_name_other_original`: two originals named `api`: two copies, each found again by its original, never one given for the other.
  - `global_ignore`: `.claude/` stands in the user's global ignore file alone: a new set is free; without the file mounted it would not be.
  - `worktree_judged_at_its_path`: a linked worktree made in the container under `/workspace/bookstore-1/.claude/worktrees/x`, with an edit: unfinished.
  - `seed_image_missing`: it is built once, with a line that says so; where that fails, every set counts as unfinished and the launch makes a new one.
  - `two_projects_one_name`: the second gets the suffix; each finds its own again.
  - `number_given`: 3 with work: taken; 3 held: refused, by whom; 9: `there is no set 9`; `x`, `0`, `03`: refused as no number.
  - `remembered`: judged once, two launches later docker was asked no more; `remembered_unfinished`: the same for a set with work, and its line is the one of the first time.
  - `changed_since`: an edit that keeps size and date, a file made and removed again, a `git fetch`, an ignored file, a folder renamed: each is judged anew. `changed_while_judged`: an edit during the judging is not missed by the next launch.
  - `not_remembered`: a kept answer without `DONE` and without `WORK`, an empty one, one that is a link; a copies' folder on a Windows drive (`_win_mounts`).
  - `drop`: a held one is refused; an interrupted drop leaves no set that looks finished.
  - `odd_names`; `copies_dir_is_a_link`, `copies_dir_not_writable`, `copies_dir_in_an_original`: refused with the reason.
- [ ] **Step 2: Run it.** Expected: FAIL.
- [ ] **Step 3: Write the library.** A record is written beside and hard-linked into place, as `seed_workcopy_volume()` does, since that fails where one is there.
- [ ] **Step 4: Run it again,** and `bash tests/run-all.sh shared`, `sandbox-env`, `sync-project`. Expected: PASS.
- [ ] **Step 5: Commit** `feat(copies): sets of copies, who has one, and which one a launch gets`.

### Task 5: Settings and arguments of a launch

**Files:**
- Modify: `sandbox.sh` (`usage()`, the entry point), `sandbox-common.sh`
- Create: `tests/test-copies-launch.sh`

**Interfaces:**
- Consumes: `copies_pick`.
- Produces: `sandbox.sh [--copy <n|new>] [--no-copies] [mode] [primary]`, the two in any place; `_copies_mode` (`off`, `specs`, `on`) and `_copies_want` (empty, `new`, a number) for Task 6; `_bind_opts_ok` takes `copy` for `EXTRA_MOUNTS` alone.

- [ ] **Step 1: Write the cases** in `tests/test-copies-launch.sh`, scaffold of `tests/test-docs-path.sh`:
  - `off_is_today`: for nine launches (each pointer, `REPOS`, `EXTRA_MOUNTS`, with and without a working directory) the captured `docker run` equals that of the commit before this feature, kept in `tests/fixtures/copies-off/`.
  - `bad_value`: `SANDBOX_COPIES=yes` refuses, naming the three values.
  - `args`: `--copy 3 restricted ..`, `restricted --copy 3 ..`, `restricted .. --copy=3`; `--copy` with nothing behind it, `--copy 3 --no-copies` and an unknown `--x` refuse.
  - `copy_turns_on`: `--copy 3` with copies off uses what set 3 holds.
  - `mark_when_off`: `~/dev/ui:copy` is mounted `rw`, with the line that the mark had no effect; `:copy,ro` refuses.
  - `old_runme`: a `runme.sh` of launcher template 1 (it drops arguments): the docs' line, and `SANDBOX_COPIES=on ./runme.sh` works.
- [ ] **Step 2: Run, see it fail. Step 3: Write it. Step 4: Run, see it pass,** with `bash tests/run-all.sh launcher`, `docs-path`, `sandbox-env`.
- [ ] **Step 5: Commit** `feat(copies): SANDBOX_COPIES, --copy, --no-copies and the :copy mark`.

### Task 6: The launch works in the copies

**Files:**
- Modify: `sandbox.sh` (`run_container()`, `launcher_ro_overlay()`'s way check, taken out into a function both can call), `tests/test-copies-launch.sh`

**Interfaces:**
- Consumes: all of Task 4 and 5.
- Produces: env `AI_CONTAINER_COPIES` for Task 7: the in-container paths of the set's repositories, one per line; `AI_CONTAINER_NAME` is `<project>-<n>-<pid>`.

Order within `run_container()`: resolve each original as today; judge its way against the writable mounts this launch would have without copies; `copies_pick`; `copies_ensure` for each; put the copy's folder in the original's place; go on as today.

- [ ] **Step 1: Write the cases:**
  - `on`: `/workspace/bookstore-1` and `/workspace/specs` are binds of the copies, `-w` is `/workspace/bookstore-1`, `SPECS_PATH=/workspace/specs`; no argument names an original.
  - `specs_only`: the working directory is the original at `/workspace/bookstore`.
  - `one_copy_for_two_names`: specs repository = working directory; `DOCS_PATH` = working directory; vault = working directory: one copy, each pointer at `/workspace/bookstore-1`.
  - `marked_mount`; `marked_and_specs` (the same folder under both).
  - `shared_with_a_line`: not a repository, a folder inside one, no `origin`, an `@name`, an original that `REPOS` attaches as well.
  - `pointer_not_to_volume`: a repo volume of the same remote is registered: `SPECS_PATH` still names the copy.
  - `link_on_the_way`: the original reached by a link inside a writable mount: refused as today, and no copy was made.
  - `parent_mounted`: `EXTRA_MOUNTS=~/dev` holds the original: a `WARNING:` with both paths. `copies_exposed`: a writable mount, the vault or a `REPOS` bind that shows the copies' folder: refused with copies on, a `WARNING:` with copies off.
  - `planted_launcher`: `.ai-containers` of a copy is mounted read-only; one that the project tracks is overlaid as today.
  - `git_internals`: the copy's `.git/config` and `hooks` are mounted read-only.
  - `label_and_name`: the label, and two projects of one name running at once.
  - `record_until_the_end`: the set is held while `_git_after_session` and `copies_remember` run, and released after them, also where docker fails and on `ctrl_c` in each phase; a Ctrl-C during `copies_remember` keeps no answer and is no error.
  - `messages`: the lines of the design's *Launching*, word for word; the count and size from the fourth set on.
- [ ] **Step 2: Run, see them fail. Step 3: Write it. Step 4: Run the whole hermetic suite:** `bash tests/run-all.sh`. Expected: all pass, `off_is_today` among them.
- [ ] **Step 5: Commit** `feat(copies): a launch works in its own set`.

### Task 7: `copies-refresh.sh`, up to date before the prompt

**Files:**
- Create: `copies-refresh.sh`, `tests/test-copies-refresh.sh`
- Modify: `entrypoint.sh` (all three modes, after `run_agent_tools_reconcile`, as the sandbox user, never fatal), `Dockerfile`, `shared-files.sh` and its two tests

**Interfaces:**
- Consumes: `AI_CONTAINER_COPIES`.

- [ ] **Step 1: Cases** against real repositories: `behind` moves forward and prints one line; `up_to_date` prints nothing; `on_a_branch`, `changed`, `ahead`, `diverged` move nothing, each with its line; `new_set` is brought up to date as well; `hangs`: the fetch ends at 30 s (a stub that sleeps; the cap set to 1 s in the test) and no `index.lock` is left; `no_network`: one line with the date of the last commit; `move_not_capped`: a slow filter outlasts the cap and the move is whole; `one_fails_others_go_on`; an ignored file in the way of the new state stays and stops the move.
- [ ] **Step 2 to 4: Fail, write, pass.**
- [ ] **Step 5: Commit** `feat(copies): a set is brought up to date when its container starts`.

### Task 8: `copies.sh`, looking and tidying

**Files:**
- Create: `copies.sh`, `tests/test-copies-cli.sh`
- Modify: `shared-files.sh` and its two tests

**Interfaces:**
- Consumes: Task 4's library.
- Produces: `copies.sh list [--sizes]`, `copies.sh rm <n>…`, `copies.sh gc [--yes]`, `--help`. `--yes` skips the question of `gc` alone, which offers only free sets; `rm` always asks.

- [ ] **Step 1: Cases:** `list` equals the design's table; `list_none`; `list_sizes`; a set whose original is gone is shown with it; `rm` prints every unfinished thing and the ignored files that are newer than the copy (at most ten, then how many more), then asks; `rm_no`; `rm_held`; `rm_no_terminal` removes nothing; `rm_two`; `gc` offers the free ones alone, and says of the others why not; `gc_yes`; `docker_silent`; a launch that takes a set between the question and the removal wins; `odd_names`; run outside a project.
- [ ] **Step 2 to 4: Fail, write, pass.**
- [ ] **Step 5: Commit** `feat(copies): copies.sh lists and removes sets`.

### Task 9: `project.sh` knows sets

**Files:**
- Modify: `project.sh` (`prj_running()`, `_prj_mount_opt()`, `rm`, `mv`, `gc`), `tests/test-project-rm.sh`, `tests/test-project-tool.sh`, `tests/lib-project-tool.sh`

- [ ] **Step 1: Cases:** a container in `open` mode that works in a set is found by its label, and `rm` and `mv` refuse; `rm` lists the sets with their risk and removes them on yes; `mv` renames the project's folder and rewrites `.sets/project`, and the next launch from the new place finds the sets; `mv` where a folder of the new name is there; `gc` offers the sets of a project that is gone, asking for unfinished ones as it does for working copies; `:copy` stays an option through `mv`.
- [ ] **Step 2 to 4: Fail, write, pass.**
- [ ] **Step 5: Commit** `feat(copies): project.sh lists, moves and removes a project's sets`.

### Task 10: Documentation

**Files:**
- Create: `docs/container-copies.md`
- Modify: `docs/README.md`, `README.md`, `docs/getting-started.md`, `docs/repos-and-mounts.md`, `docs/multiple-projects.md`, `docs/configuration.md`, `docs/security.md`, `docs/troubleshooting.md`, `docs/overview.md`, `AGENTS.md`, `CHANGELOG.md`

- [ ] **Step 1: Write `docs/container-copies.md`** in the order the design's *Documentation* gives. Its examples are output of real runs, pasted. The part on moving over from copies made by hand is a numbered list: push what is unfinished in each copy; point `SPECS_PATH` and `SANDBOX_WORKDIR` at one of them; switch copies on; launch; delete the other copies by hand once `git status` and the unpushed commits of each were looked at, with the two commands that show them.
- [ ] **Step 2: Change the other pages** as the design lists them; each links to the new page and repeats none of it.
- [ ] **Step 3: Run** `bash tests/run-all.sh docs` and `code-references`. Expected: PASS.
- [ ] **Step 4: The reader's trial.** A fresh agent that has read nothing but the page sets the feature up on a scratch project, runs two containers, finishes work in one, gets back to it, frees it and tidies up. Every place where it had to guess is mended, and the trial is made again by another fresh reader.
- [ ] **Step 5: Commit** `docs(copies): each container works in a copy of its own`.

### Task 11: The whole of it on real systems

**Files:**
- Create: `tests/integration/cases/660-copies-two-at-once.sh`, `661-copies-taken-again.sh`, `662-copies-refresh-hangs.sh`, with their mutations
- Modify: `tests/falsify/targets.conf`, `tests/falsify/survivors.txt`, `docs/superpowers/to-test.md`

- [ ] **Step 1: Integration cases.** 660: two containers of one project, each makes a branch, commits and pushes; neither sees the other's branch or files; the originals are unchanged. 661: work finished in set 1, the branch deleted, `main` moved on at the remote: the next launch takes set 1 and stands at the new tip. 662: a remote that accepts and never answers: the prompt comes within the cap and the set is usable.
- [ ] **Step 2: Falsify targets.** `copy-judge.sh` and `copies-lib.sh` ACTIVE and EXECUTED-WHOLE, with their tests as oracles; every survivor killed or entered in the ledger with its reason.
- [ ] **Step 3: `PHASES="5 7 4" bash ./verify-on-host.sh`** on macOS with Colima and on Linux. Expected: `RESULT:` with no failed phase. The outputs go into the pull request.
- [ ] **Step 4: `docs/superpowers/to-test.md`:** what only the user's own machine can show: a day with several containers, a set reused after `/workflows-core:after-merge`, WSL.
- [ ] **Step 5: Port to `mgd-ai-containers`** is listed there too, with the files and the order; it is done where that repository stands.
- [ ] **Step 6: Commit** `test(copies): two containers at once, on a real daemon`.
