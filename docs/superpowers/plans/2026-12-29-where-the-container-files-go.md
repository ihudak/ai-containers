# Where the Container Files Go: Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** `project-init.sh` asks whether a project's container files go into a folder of their own or into the project, and what git keeps of them there; `project.sh mv` can leave the project as the working folder; a launch says once which shared settings changed.

**Architecture:** No new script. A setup is still `<root>/.ai-containers`, and `<root>` is still the line in `projects.conf`. In a setup of its own folder, `<root>` is that folder and `SANDBOX_WORKDIR=<project>` in `sandbox.local.env` names the project. That line is the only link between the two, and every tool reads it with the launcher's own loader. The form that git keeps is one marker line at the top of `.ai-containers/.gitignore`; no marker means today's behaviour.

**Tech Stack:** bash (5.1 floor), git on the host, the hermetic suite with its fake docker, the integration harness.

**Spec:** `docs/superpowers/specs/2026-12-29-where-the-container-files-go-design.md`

**Order:** part 1 (Tasks 1 to 6), part 3 (Tasks 7 to 9), part 2 (Tasks 10 to 13), part 4 (Task 14). Each part ends with its own pages and CHANGELOG entry, and is of use without the next. It starts from a `main` that holds the two repairs under way in the same files.

**Marks:** *(call)* is a choice of the plan's author that the design left open. *(Q1)* to *(Q11)* change what a user sees, wait for an answer, and are listed at the end; the tasks are written for the proposal.

## Global Constraints

- Without a terminal on standard input and without a new option, `project-init.sh` asks the same questions in the same order and writes the same files as before. `tests/test-project-init-wizard.sh`, `tests/test-project-init.sh`, `tests/test-init-no-follow.sh` pass **unchanged**.
- A new question is asked only where `[[ -t 0 ]]`. Each has an option that answers it. All questions come before the first write.
- `project.sh mv … --yes` without a new option does what it did. `tests/test-project-mv.sh` passes unchanged.
- No git runs in a project's repository. What is read of it goes through `_proj_index_tracks`, `_proj_gitdir`, `_proj_common`; commands for the user are printed, each path through `printf %q`, each file by name with `git add -f`.
- Files in a project are read by `_proj_read` and written by `_proj_write`, never by path or through a link.
- What comes from git (`sandbox.env`, the marker, `sandbox.conf`, `custom.txt`) is data. `sandbox.env` is read by `load_env_defaults … portable` alone. Nothing of it is ever copied into `sandbox.local.env`.
- "Inside" and "the same folder" are decided with `-ef` on each folder on the way up, never by comparing text: links, bind mounts and disks that ignore case count.
- `sandbox.local.env`, `container.env`, backups and what a build or a capture makes are kept by git in none of the new forms.
- Every test is seen failing first, and the commit message says so. Code is cited by what it says, never by line number. No construct newer than bash 5.1; the interval quantifier not in awk.
- New test files are added to the rows of `project-init.sh`, `project.sh` and `sync-to-projects.sh` in `tests/falsify/targets.conf`; the ledger is written from a CI run, never from one with `CONTROL FAILED`.

## Review Focus

1. **A `.ai-containers/` line in the user's global excludes file.** Form 2 then looks right and shares nothing: `git status` shows none of the files and `git add .ai-containers` fails (measured). So each command that is printed names the files and has `-f`. Task 10, `global_excludes`.
2. **A branch from before the change of form, or one that brings a script with `git add -f`.** The scripts are ignored files in form 2, and git replaces ignored files without a word at `git switch` and `git merge`, and removes them on the way back (measured, exit 0). Colleagues lose their scripts at the pull that changes "everything" to "the settings". Tasks 12 and 13; *(Q1)*.
3. **A second `project-init.sh` run on a setup in a folder of its own, also one made by hand.** Today `sandbox.local.env` is written anew without `SANDBOX_WORKDIR`, so the next container works in the folder of the launcher and not in the project. Task 4, `rerun_keeps_workdir`.
4. **`mv --keep-workdir` that is cut short after the move, and run again.** The second run finds a setup moved by hand; with `--yes` alone it would mount the project beside. Each command that `mv` prints to run again carries the option. Task 7, `cut_short`.
5. **`rm` or `mv` while a container in open mode runs from a separate folder, and the image was built again since.** That container mounts nothing of `.ai-containers`, and the filter by image name no longer finds it: `rm --yes` removes the setup under it (measured with the fake docker). Task 5, `running_separate`.

---

## Part 1: where the files go

### Task 1: read a setup's settings as its launcher does

**Files:** Modify `project-files.sh`, `sync-to-projects.sh` (`warn_host_group`). Test `tests/test-project-files.sh`.

**Produces:**
- `_proj_loader ENGINE FILE portable|local KEY OUTVAR`: the value `load_env_defaults` of `ENGINE/sandbox-common.sh` gives `KEY` from `FILE`; 1 where the file does not set it, 2 where the loader did not load (the probe that `warn_host_group` has now moves here).
- `proj_env_get DOT KEY OUTVAR [ENGINE]`: `sandbox.local.env` over `sandbox.env` of `DOT`, whatever the shell exports; same status. `ENGINE` defaults to `script_dir`.

- [ ] **Red** in `tests/test-project-files.sh`:
  - local over portable: `SANDBOX_MODE=open` in `sandbox.env`, `SANDBOX_MODE=restricted` in `sandbox.local.env` gives `restricted`; with `SANDBOX_MODE=discovery` exported, still `restricted`.
  - `EXTRA_MOUNTS=/x` in `sandbox.env` alone: status 1, empty value.
  - `SANDBOX_WORKDIR=/a b` in `sandbox.local.env` gives `/a b`.
  - an engine whose `sandbox-common.sh` is empty: status 2.
- [ ] **Green**, with `warn_host_group` on top of `_proj_loader`. Run `bash tests/run-all.sh -v test-project-files.sh`, then `test-sync-project.sh`, which passes unchanged.
- [ ] Commit.

### Task 2: the folder that is proposed, and the ones that are refused

**Files:** Modify `project-init.sh` (above its sourcing guard). Create `tests/test-project-init-where.sh`, `tests/lib-project-init.sh`.

**Produces:**
- `init_holds OUTER INNER`: 0 when `INNER`, which need not exist, is `OUTER` or lies in it. From the nearest existing folder of `INNER` upwards, each compared with `-ef`.
- `init_setups_of PROJECT`: each registered root, other than `PROJECT`, whose `SANDBOX_WORKDIR` (`proj_env_get`, a leading `~` expanded) is `PROJECT` by `-ef`; one per line, in the order of `projects.conf`.
- `init_folder_proposal PROJECT`: the folder for answer 1.
- `init_folder_refused PROJECT FOLDER`: 0, with the reason on stderr, or 1.
- `tests/lib-project-init.sh`: the engine copy and homes as `tests/test-project-init-wizard.sh` makes them, `wiz` (piped), and `wiz_tty HOME ANSWERS ARG…`, which runs the wizard under `p_pty` and gives each answer once its question stands there, as `asked` in `tests/lib-project-tool.sh` does; sets `out` and `rc`.

- [ ] **Red**, proposal, for a project `$T/dev/bookstore`:

  | State | Proposal |
  |---|---|
  | nothing registered | `$T/dev/workspace/bookstore` |
  | `$T/dev/api` registered at `$T/dev/boxes/api` | `$T/dev/boxes/bookstore` |
  | the same, but the folder is called `$T/dev/boxes/api-box` *(call: a pattern only where folder and project have one name)* | `$T/dev/workspace/bookstore` |
  | a project of another parent folder has such a layout | `$T/dev/workspace/bookstore` |
  | `workspace/bookstore/.ai-containers` there, for another project *(call)* | `$T/dev/workspace/bookstore-2` |
  | project `$T/dev/mono/apps/shop`, `$T/dev/mono/.git` there *(Q2)* | `$T/dev/workspace/shop` |
  | the same, and `.git` in `$HOME`, which holds `$T/dev` | `$T/dev/workspace/shop`: a repository at `$HOME` or above it does not count |
  | `$T/dev` cannot be written *(call)* | `$HOME/workspace/bookstore` |

- [ ] **Red**, refusals. Each names both folders, exits the function with 0, and makes nothing:
  - `FOLDER` is the project, or lies in it, also through a link to the project: `lies in the project, where an agent could write it`.
  - the project lies in `FOLDER`: `holds the project`.
  - `FOLDER/.ai-containers` is there and its `SANDBOX_WORKDIR` is not this project: `has the container files of` and what it names, or `of another project`.
  - a folder on the way up holds `.sets/project`, or is `SANDBOX_COPIES_DIR`, the default `$HOME/ai-containers-copies`, or a line of `~/.ai-containers/copies-dirs.conf`: `is in the folder for the copies`.
  - `FOLDER` is a link *(call, as `mv` refuses one)*; a file; holds a line break; is, holds or lies in `~/.ai-containers`, or holds the engine (`init_dest_refused`).
  - not refused: a folder that is there with other files in it and no `.ai-containers`; one whose `SANDBOX_WORKDIR` is this project.
- [ ] **Green.** `bash tests/run-all.sh -v test-project-init-where.sh`. Commit.

### Task 3: the question and its options

**Files:** Modify `project-init.sh`. Test `tests/test-project-init-where.sh`.

**Produces:** `./project-init.sh [--in-project | --separate[=<folder>]] [path] [name]` *(Q3: `=`, since a word after `--separate` could be the project)*. `setup_root` is the folder that holds `.ai-containers`: it is what `dest`, `ensure_ai_containers_ignored` and the registry use. `project_path` stays the project, and gives the name and the image their defaults.

The question stands right after "Project path", in the words of the design, with `~` for `$HOME`. With 1, `Folder [<proposal>]: ` follows, through `expand_path`; a refused folder is said and asked again. A refused `--separate=<folder>` ends with status 1 before any other question.

- [ ] **Red:**
  - `wiz_tty` with Enter at both questions: `workspace/bookstore/.ai-containers/runme.sh` is there and executable; `sandbox.local.env` has the whole line `SANDBOX_WORKDIR=$T/dev/bookstore`, once; `sandbox.env` has `SANDBOX_WORKDIR=..` and `IMAGE_NAME=bookstore-ai-container`; `projects.conf` has the line `$T/dev/workspace/bookstore` and none for the project; in the project, `find` gives what it gave before, `.gitignore` included.
  - the last lines name `$T/dev/workspace/bookstore/.ai-containers/runme.sh`.
  - answer 2: the tree equals that of a piped run with the same answers, file by file but for `engine-version`.
  - answer 3, then 1: asked again, status 0.
  - `wiz` (piped), no option: the output has no `Where should the container files go?`, and the files are in the project. The same with `--in-project` at a terminal.
  - `wiz` with `--separate` and with `--separate="$T/x y/box"`: the folder is made, the path with a blank reads back by `proj_env_get`.
  - `--separate --in-project`, `--separate=`, `--bogus`: status 1, `ERROR:`, nothing written.
  - a project path that does not read back from `sandbox.local.env` as written (one that ends in a carriage return): status 1 before the first write.
  - with the fake docker of `tests/test-copies-launch.sh`, `./sandbox.sh` in the new folder: `-w /workspace/bookstore`, the project mounted there, and no mount whose source is, holds or lies in `workspace/bookstore`.
- [ ] **Green.** Run the new file and the three wizard files. Commit.

### Task 4: a project that is set up already

**Files:** Modify `project-init.sh`. Test `tests/test-project-init-where.sh`.

| `project-init.sh` is given | What happens |
|---|---|
| a project with `.ai-containers` in it | no question; `The container files are in the project: <path>. ./project.sh mv moves them.`; then as before. With `--separate`: status 1 and the `mv` command *(call)* |
| a project with one setup elsewhere (`init_setups_of`), at a terminal | the same line with that folder, then a second run there |
| the same without a terminal and without an option *(Q4)* | in the project, as before, and a `NOTE:` that names the other setup |
| a project with two or more setups elsewhere | status 1, names them: give the folder itself, `--in-project`, or `--separate=<folder>` |
| the folder of a separate setup itself | a second run there; the default name is the project's, not the folder's |

`rerun_keeps_workdir`: a second run writes the old `SANDBOX_WORKDIR` of `sandbox.local.env` again when it is an absolute path or starts with `~/`, as it stood. Any other value (`@app`) goes to the backup alone, as now. So does everything else in the file.

- [ ] **Red:** each row; `rerun_keeps_workdir` for a setup that the wizard made and for one made by hand with `SANDBOX_WORKDIR=~/dev/bookstore`, piped and at a terminal; the old file is in `sandbox.local.env.pre-init`; a project that is not there any more keeps its line and gets a `NOTE:`; the registry has no second line afterwards, also where the folder was given through a link.
- [ ] **Green.** Commit.

### Task 5: project.sh knows such a setup

**Files:** Modify `project.sh` (`prj_running`, `prj_resolve`), `sync-to-projects.sh` (the `SKIP` line), `tests/lib-project-tool.sh` (the fake `ps` takes `label=`). Test `tests/test-project-rm.sh`, `tests/test-project-tool.sh`, `tests/test-sync-run.sh`.

- `prj_running` also asks `docker ps --filter label=ai-containers.project=<prj_id>`. A container has the labels of the image it was made from, so this finds it after the image was built again *(call; no change to a launch)*.
- `prj_resolve`, where nothing matches and the argument is the working folder of registered setups, adds to its error: `Its container files are in <folder>: give that path.` It does not take it by itself *(call: `mv` run again after a failure depends on the old path being unknown)*. `sync-to-projects.sh <project>` says the same in its `SKIP` line.

- [ ] **Red:** `running_separate`: a running container that mounts the project alone, with another image name and the label: `rm --yes` ends with 1, `a container of this project is running: bookstore-1`, and the setup is there. The same for `mv`. A container with another project's label does not count. `docker ps` that fails for that filter refuses, as for the others.
- [ ] **Green.** Commit.

### Task 6: on a real daemon, and the pages of part 1

**Files:** Create `tests/integration/cases/475-separate-folder-no-launcher.sh` (`tags: mounts fast`, `requires: docker launcher`), `tests/integration/mutations/475-separate-workdir-not-written.patch`. Modify `docs/getting-started.md`, `docs/multiple-projects.md`, `docs/security.md`, `AGENTS.md`, `CHANGELOG.md`.

The case copies the engine into its scratch folder first, since the wizard writes `projects.conf` beside itself.

- [ ] **Red:** with the mutation applied, the case fails at `no .ai-containers in the container`.
- [ ] The case: `--separate`, a launch, `agent can write: /workspace/bookstore`, and `find /workspace -iname '.ai-containers'` in the container prints nothing.
- [ ] Pages: `getting-started.md` begins its set-up part with the question; `multiple-projects.md` gets the table of layouts with its first two rows; `security.md` says that a branch can change nothing that starts the container where the files are in a folder of their own. `bash tests/run-all.sh test-docs.sh test-code-references.sh` after `git add`.
- [ ] Commit.

---

## Part 3: `mv` leaves the project as the working folder

### Task 7: `--keep-workdir`, `--mount-old`, and the question

**Files:** Modify `project.sh` (`cmd_mv`, `_prj_shell`, `usage`). Test: create `tests/test-project-mv-workdir.sh`, on `tests/lib-project-tool.sh`.

**Produces:**
- `./project.sh mv <project> <new-dir> [--keep-workdir | --mount-old] [--yes]`.
- `prj_set_workdir DOT VALUE [check]`: sets `SANDBOX_WORKDIR` in `DOT/sandbox.local.env`, or removes it for an empty `VALUE`; read back as `prj_add_mount` does it: the value as given and every other key as it was, or nothing is written and rc 1. The line work is one function for both, `_prj_env_rewrite FILE KEY LINES`; `_prj_mounts_rewrite` keeps its name and calls it, since the tests replace it by name.

The question stands before the listing, only at a terminal, without `--yes`, and only where the old folder keeps something besides `.ai-containers` and is the working folder now. In every other case nothing is asked.

- [ ] **Red**, for `mv dev/bookstore dev/workspace/bookstore --keep-workdir --yes`:
  - status 0; `sandbox.local.env` has `SANDBOX_WORKDIR=<old root>` and no `EXTRA_MOUNTS`; the listing has `  works in    <old root> (SANDBOX_WORKDIR, as before)`; the registry line is rewritten. The two folders have one name.
  - the same without an option: status 1, as today, and the message gains `or keep working in the project: --keep-workdir`.
  - at a terminal: Enter gives the same as `--keep-workdir`, 2 the same as `--mount-old`; no question where the old folder holds nothing else, or with either option.
  - an old root with a blank in its name is refused by `--mount-old` as today, and taken by `--keep-workdir`.
  - a file with `SANDBOX_WORKDIR=..`, a multi-line `EXTRA_MOUNTS` and comments: only that line changes.
  - `cut_short`: `prj_conf_replace` cannot write (as the existing test for that does it); the command that is printed has `--keep-workdir`, and running it finishes: one `SANDBOX_WORKDIR` line, no `EXTRA_MOUNTS`. An interrupt at each of the points that `tests/test-project-mv.sh` has leaves a printed command with the option.
  - refused, nothing changed: both options; `--keep-workdir` where the old folder holds nothing else; a `<new-dir>` in the old root; one that holds the old root *(Q5)*.
  - the shell exports `SANDBOX_WORKDIR` *(call)*: a `WARNING:` that the launcher reads that one.
- [ ] **Green.** Commit.

### Task 8: a setup that has its project elsewhere: on, and back

**Files:** Modify `project.sh` (`cmd_mv`). Test `tests/test-project-mv-workdir.sh`.

Today `mv` refuses each `SANDBOX_WORKDIR` other than `..`, so nothing that Task 7 or the wizard makes could be moved again. An absolute one (or `~/…`) is now taken; `@app` and a relative one are refused as before.

| `mv` from a separate folder to | Result |
|---|---|
| another folder | `SANDBOX_WORKDIR` as it stood; no question; the old folder is not added to `EXTRA_MOUNTS`, since no container saw it |
| the project itself | the `SANDBOX_WORKDIR` line goes, the project works in `..`; the old folder is removed if it is empty |
| a folder in the project, or one that holds it | refused, in the words of Task 2 |

And after `--mount-old`, back into the project: its own `EXTRA_MOUNTS` entry goes, since it is the working folder again; today this is refused as two mounts of one name (measured) *(Q6)*. Only an entry for that very folder goes, and the listing says so: `EXTRA_MOUNTS - <entry>`.

- [ ] **Red:** each row; there and back with `--keep-workdir` leaves `.ai-containers` as `_prj_tree` had it, `sandbox.local.env` included; there and back with `--mount-old` the same; `--keep-workdir` and `--mount-old` on a separate setup: status 1, `works in <project> already`; a setup moved by hand that has its absolute `SANDBOX_WORKDIR` is finished without a question.
- [ ] After a move into a repository, `ensure_ai_containers_ignored <new-dir>` runs *(call: the next sync would do it, and a `git add -A` before that would take 90 files)*. Red: the root `.gitignore` has the line once, for a project that had none.
- [ ] **Green.** Commit.

### Task 9: sets of copies, files that git has, and the pages of part 3

**Files:** Modify `project.sh`, `docs/multiple-projects.md`, `docs/container-copies.md`, `AGENTS.md`, `CHANGELOG.md`. Test `tests/test-project-mv-workdir.sh`.

- [ ] **Red**, with sets 1 and 3 (`mvsets`) and `SANDBOX_COPIES=on`:
  - `--keep-workdir`: the folder of the sets is carried, no `:copy` entry is written, `original.bookstore` still names the project, and the next launch (`launch … copies_pick 3; copies_ensure`) takes set 3 with `COPIES_NEW` empty. Its working folder is `/workspace/bookstore-3`, the name it had.
  - and back: the same set, the same copy.
  - `--mount-old`: as today.
- [ ] **Red**, where the index has `.ai-containers/Dockerfile`: the listing has `git has these files: they will show as deleted in <old root>, and are removed at your colleagues' at their next pull`; the end has the two commands, and run in the scratch repository they leave `git status --porcelain` empty:
  `git -C <old root> rm -r -q --cached -- .ai-containers` and `git -C <old root> commit -m 'Move the container files out' -- .ai-containers`.
- [ ] **Green**, pages, commit.

---

## Part 2: what git keeps

### Task 10: the forms

**Files:** Modify `project-files.sh`. Create `tests/test-git-forms.sh`.

**Produces:**
- Forms: `settings`, `settings+allowlists`, `everything`, `everything+allowlists`. "Nothing" is today's state and has no marker: the root line, and the inner patterns.
- `proj_git_rules FORM`: the whole ignore file. Line 1 is the marker: `# git keeps: settings` (or `settings, allowlists`; `everything`; `everything, allowlists`). Then, for settings: `*`, `!.gitignore`, `!sandbox.env`, `!sandbox.conf`, with allowlists also `!<dir>/` and `!<dir>/custom.txt` for the three folders. Last, in every form, the names never kept.
- `proj_git_form DOT OUTVAR`: the form line 1 names, or empty. A `# git keeps:` line with other words: 2, and the callers leave the file alone with a `NOTE:`.
- `ensure_inner_gitignore DOT`: with a marker, only a never-kept name that does not stand **behind the last `!` line** is appended. The file comes from git, so a branch could add `!sandbox.local.env`; this puts the name behind it again. Without a marker, as today *(Q7: `container.env` is not added there)*.
- `ensure_ai_containers_ignored PROJECT`: with a marker it adds no root line, whatever the index holds: right after init it holds nothing yet.
- `proj_git_add_command PROJECT FORM`: prints `git -C <project> add -f -- <each file by name>`, with the caution of `proj_untracked_note` about settings that start programs.

- [ ] **Red**, in a scratch repository with every file of a setup in place, a `container.env` and a `sandbox.env.pre-init`:
  - for each form, `git status --porcelain -uall` lists exactly the expected files: `settings` gives `.gitignore`, `sandbox.conf`, `sandbox.env`; with allowlists three `custom.txt` more; `everything` gives what `sync_engine_files` lists, `runme.sh` and `sandbox.env`, no `custom.txt`.
  - the same list after `sync-to-projects.sh`, once before and once after the commit, and the ignore file is unchanged, byte for byte.
  - `!sandbox.local.env` put into the file: after a sync `git status` does not show it, and what is shared still shows.
  - `global_excludes`: with `.ai-containers/` in the global excludes file, `git status` shows nothing, and the printed command adds exactly the files of the form.
  - `container.env` in no form.
  - a project without a marker: `.gitignore` files as today, byte for byte.
- [ ] **Green.** Run `test-project-files.sh`, `test-sync-project.sh` too, unchanged. Commit.

### Task 11: the question in the wizard

**Files:** Modify `project-init.sh`. Create `tests/test-project-init-git.sh`.

**Produces:** `--git=nothing|settings|everything` and `--allowlists` *(Q8)*. The question comes after the one of Task 3, for answer 2 alone, where `_proj_gitdir` finds a repository at the project's root, `_proj_index_tracks` answers 1, and `AI_CONTAINERS_NO_GITIGNORE` is not 1 *(call: a repository further up counts as none, as for the root line today)*. After 2 or 3 the question about `custom.txt` follows *(Q9)*.

- [ ] **Red:** each answer at a terminal and by its option gives the ignore file of `proj_git_rules` and no root line; an old root line that this tool wrote is taken out for 2 and 3, one of the user's own is named; 1 and Enter give today's tree; no question for a second run, a tracked folder, a project without `.git`, a piped run; `--git=` with `--separate`, and `--allowlists` with `nothing`: status 1; the end prints the `git add` command for 2 and 3.
- [ ] The text of answer 2 does not promise that no script can come from a branch *(Q1)*.
- [ ] **Green.** Commit.

### Task 12: a colleague's clone

**Files:** Modify `project-init.sh`. Test `tests/test-project-init-git.sh`.

A clone is recognised by three things together: the marker of a `settings` form, a regular `sandbox.env`, and no `sandbox.sh` *(Q10)*. No project from before has the marker, so no script of today meets this path, with a terminal or without. It is the same state after a pull that changed "everything" to "the settings", and after a `git switch` to an old branch and back.

`./project-init.sh <clone>` then asks nothing, "Project path" included, and:
- adds the engine's files, `runme.sh`, and the `custom.txt` that are missing, and registers the project;
- leaves `sandbox.env`, `sandbox.conf`, `.gitignore` and each `custom.txt` that is there as they are, byte for byte, so that `git status` stays empty;
- writes `sandbox.local.env` only where there is none, with the usual comments and no setting;
- names the group and mode that the shared settings choose, and what the loader ignores in them, in the loader's words;
- names files that are neither the form's nor the engine's nor never-kept ones: `NOTE: this came with the repository, and is not from ai-containers`.

`IMAGE_NAME` that the loader does not take from `sandbox.env` is asked for as now, and goes into `sandbox.local.env` *(call: the shared file is not this person's to change in passing)*.

- [ ] **Red:** a real `git clone` of a scratch repository in each settings form, `</dev/null`: status 0, `git status --porcelain` empty, `runme.sh` is the current template, and a launch with the fake docker has the image name and the memory of the shared file. `EXTRA_MOUNTS=/etc`, `SANDBOX_WORKDIR=/` and `GITHUB_TOKEN=x` in the shared `sandbox.env`: none reaches the launch, none stands in `sandbox.local.env`. An existing `sandbox.local.env` with a token is untouched, and no backup is made. `sandbox.env` a link: not a clone, the usual questions. `tools.d/other.conf` in the clone is named. `IMAGE_NAME=team/img` and no input: status 1, the message of `eof_die`. `--separate` on a clone: status 1, says why.
- [ ] **Green.** Commit.

### Task 13: `project.sh git`, and the pages of part 2

**Files:** Modify `project.sh`, `docs/multiple-projects.md`, `docs/security.md`, `docs/getting-started.md`, `docs/container-copies.md`, `AGENTS.md`, `CHANGELOG.md`. Test `tests/test-project-git.sh`.

**Produces:** `./project.sh git <project> [nothing|settings|everything] [--allowlists]`. Without a form it shows: the form by the marker; else `nothing`, or `everything (kept by hand, without a form)` where the index has `.ai-containers/Dockerfile`; and what the index holds that the form does not. With one it rewrites `.ai-containers/.gitignore`, takes out or puts back the root line, and prints the commands. It asks nothing: no file but the two ignore files changes.

- [ ] **Red:** all changes between `nothing`, `settings`, `everything`: after the printed commands, run in the scratch repository, `git ls-files .ai-containers` is exactly the form's list and nothing on disk is gone; no git ran in the project (a `git` first on `PATH` that records its folder and arguments); a separate setup: `git keeps nothing of it: the files are in <folder>`; an unreadable index: says so, prints no `rm --cached`.
- [ ] **Red:** where files leave the index, the text says what that does elsewhere: `At the next pull, git removes these files at your colleagues' too, and here when you switch to an older branch and back. ./project-init.sh <project> brings them back.` Proven by a clone that pulls and then runs Task 12's command.
- [ ] Pages: the last rows of the table of layouts; `security.md` as *(Q1)*. Commit.

---

## Part 4: settings that changed

### Task 14: a launch says it once

**Files:** Modify `sandbox-common.sh`, `sandbox.sh` (in its `restricted|discovery|open` branch, before `_copies_setting`), the pages, `CHANGELOG.md`. Create `tests/test-settings-changed.sh`.

**Produces:**
- `settings_now DIR`: one line each, in C order: `sandbox.env|KEY|value` as the loader takes it (portable), `sandbox.conf|key|value`, `<dir>/custom.txt|name|` for the three lists.
- `settings_changed_say DIR`: compares with the record, prints, writes the record.

The record is `~/.ai-containers/.settings/<project id>`, written by a rename, mode 600. It lies outside the project *(call)*: in there a branch could bring a record that already agrees. It is written once the lines are printed, whether the launch then starts or not.

Lines: `SETTINGS: SANDBOX_MODE was restricted at your last start, and is open now (sandbox.env)`; `was not set`, `is not set now`; for lists `SETTINGS: 2 names are new in allowlist-domains.d/custom.txt: a.example, b.example` (five, then a count); at most 20 lines, then a count *(Q11)*.

- [ ] **Red:** the line above, once, and not at the next launch; no record: no line, a record is written; `SANDBOX_MODE` also in `sandbox.local.env` or in the shell: no line, since that one counts; a new key in `sandbox.conf` with `OFF` or nothing, as each sync adds them: no line; `ruby=` to `ruby=3.4.5`: a line; a value with an escape sequence is refused by the loader and prints nothing raw; a record that cannot be written: one `NOTE:`, and the launch goes on; `--version` and `usage` read and write nothing; two launches at once leave a whole record.
- [ ] **Green**, pages, commit.
- [ ] At the end of all parts: `bash tests/run-all.sh`, integration `410,450,455,460,465,475,660,661,664`, the falsify slices of the changed targets in CI, and the review of the tree that is to be merged.

---

## Questions for the user

| | Where design and code part, or a user sees the choice | Proposal, which the tasks follow |
|---|---|---|
| Q1 | The design says that with "the settings" a branch can no longer bring a `runme.sh`. It can: `git add -f` puts one into a branch, and `git switch` or `git merge` writes it over the ignored one without a word (measured). | Say it as it is: only a folder of its own rules that out. With "the settings" a script in a branch is a clear sign, since none belongs there, and the check before a merge in `multiple-projects.md` finds it. |
| Q2 | "Beside the project" lies **inside** the repository for a project in a subfolder of one (`mono/apps/shop`), against "nothing gets into your repository". | Propose the folder beside the repository. |
| Q3 | `--separate [<folder>]` cannot be told from `--separate <project>`. | `--separate=<folder>`. |
| Q4 | A script runs the wizard for a project whose files are in a folder of their own: "no question, says where they are" against "a script gets what it got". | The script gets what it got, a setup in the project, and a `NOTE:`. |
| Q5 | `mv --keep-workdir` to a folder that holds the project. The wizard refuses such a folder, `mv` allows it today. | Refuse it with `--keep-workdir`; without, as today. |
| Q6 | "And back again" fails today after answer 2: the project is still an `EXTRA_MOUNTS` entry. | `mv` takes that entry out, and lists it. |
| Q7 | `container.env` "in no form": projects that keep everything today may keep it on purpose, and the documentation speaks of a committed one. | Only in the new forms. Old projects stay as they are until `project.sh git`. |
| Q8 | Part 2 has no option, but the tests want each answer by option. | `--git=<form>` and `--allowlists`. |
| Q9 | The allowlists are asked for "each time" in the status line, and only "with 2" in the text. | With 2 and with 3. |
| Q10 | A clone is to be known by "settings, no `sandbox.sh`". A script that answers the wizard for such a folder today would get something else. | The marker line has to be there too. Then "Project path" is not asked either, if the path is given. |
| Q11 | Part 4: `runme.sh` builds before it launches, so the line comes after the build that used the changed `sandbox.conf`. And it names one's own edits too. | Leave both, and say so in the page. Include `sandbox.conf` and the allowlists. |

Not changed, and worth knowing: two projects with one name still get one image name, and the second build is refused with a message, as today.
