# Where a project's container files go, and what git keeps of them

**Status:** Approved

2026-12-29, with these answers: the separate folder is the default; it is `workspace/<project>` beside the project; one's own
allowlists are asked for, with no as the default; part 4 is in. After the plan's questions (Q1 to Q11 there, all taken as
proposed) the parts below say what is built.

Three small additions to commands that exist: `project-init.sh`, `project.sh mv`, and the
`.gitignore` that both keep.

## Why

`project-init.sh` puts `.ai-containers` into the project, always. Many people want it beside the code: a container then never
sees the launcher, no branch can change what they start, and the code repository stays free of some 90 files. Today that takes
a second folder by hand and a line `SANDBOX_WORKDIR=…` that one has to know of.

Those who keep it in the project have two choices in git: nothing of it (the default), or all of it, and then each sync is a
change to 90 files in each repository. What a team wants to share is little: the settings and, perhaps, the allowlists.

`project.sh mv` can move the folder out already. But then the new folder is what containers work in, and the project is only
mounted beside it. That is right for several repositories in one container, and wrong for one project whose files move out.

## Goals

- One question in `project-init.sh` decides where the files go. After it, `./runme.sh` works, with nothing to set by hand.
- One question decides what git keeps: nothing, the settings, or everything.
- `project.sh mv` can leave the project as the folder that containers work in.
- What worked keeps working: the same calls with the same answers do the same, for scripts too.

Not goals: moving projects without being asked; another form of the files themselves; anything about copies, which work the
same in each layout.

## Ways that were looked at

| | What | For | Against |
|---|---|---|---|
| **A (taken)** | Questions and options in the commands that exist | small; each part is useful alone | three forms of git to explain |
| B | Only the settings per project; the scripts run from the central ai-containers folder | no sync, no 90 files anywhere | each project loses its own version; every path in the engine that means "my folder" changes; large |
| C | Always a separate folder | one form only | breaks what people have; a clone brings no settings |

## 1. project-init.sh: where the files go

After "Project path", where the project has no `.ai-containers` yet:

```
Where should the container files go?
  1) in a folder of their own: ~/dev/workspace/bookstore      (containers of this project never see it; nothing gets into your repository)
  2) in the project:           ~/dev/bookstore/.ai-containers
[1]:
```

- **1** makes `<folder>/.ai-containers` and writes `SANDBOX_WORKDIR=<project>` into its `sandbox.local.env`, since the path is of
  this machine. The next question offers another folder. The first proposal is `workspace/<project>` beside the project, and beside its repository where
  it lies in a subfolder of one; where a
  registered project of the same parent folder has such a layout, its folder is taken as the pattern. The name of the project,
  the image and the copies is the one of the project, as now.
- **2** is what happens today.
- Without a terminal, or with `--in-project`, nothing is asked and it is 2, so that a script goes on as before. `--separate`
  or `--separate=<folder>` is 1 without the question.
- Refused, in words: a folder inside the project (the agent could write it), a project inside the folder, a folder that has an
  `.ai-containers` of another project, one below the folder for the copies.
- A project that has its files in the project already, or a second run: no question; the line says where they are, and that
  `project.sh mv` moves them.

## 2. What git keeps, where the files are in the project

Asked only for form 2 in a git repository, and only where git does not track the folder already:

```
What should git keep of .ai-containers?
  1) nothing                      (each of you sets the project up for himself)
  2) the settings                 (sandbox.env, sandbox.conf; a colleague adds the scripts with one command)
  3) everything                   (about 90 files; each sync is a change to commit)
[1]:
```

With 2, one more: `Your own allowlists (custom.txt) too? They can hold internal server names. [y/N]`.

- The rules are in `.ai-containers/.gitignore` alone: `*`, then `!` for what is kept, with a first line that names the form. The
  root `.gitignore` gets no line then. `ensure_inner_gitignore()`, which adds missing patterns at each sync, reads that line and
  leaves the form as it is: a pattern added behind the `!` lines would hide what the team shares.
- Never kept, in no form: `sandbox.local.env`, `container.env` (it can hold passwords), backups, what a build or a capture
  makes.
- **A colleague's clone** has the settings and no scripts. `./project-init.sh <project>` sees that (settings, no `sandbox.sh`),
  asks nothing that the settings answer, adds the scripts, `runme.sh` and a `sandbox.local.env`, and registers the project.
  Today a second run asks everything again and writes `sandbox.env` anew.
- **What this does for safety:** little, and no page may promise more. None of the kept files is a script, and they are read as
  data. But a branch can still bring a `runme.sh`, by `git add -f`, and `git switch` or `git merge` writes it over the ignored one
  without a word. Only a folder of its own, outside the repository, rules that out. And a branch can change settings, for
  example `SANDBOX_MODE=restricted` to `open`. See 4.
- With copies nothing changes: what git keeps is in the copy, and a container has its own folder for it.

`./project.sh git <project>` shows the form, and changes it: it rewrites the ignore file and prints the git commands for the
rest (`git rm -r --cached …`, `git add …`). It runs no git in the project itself, as the rest of these scripts.

## 3. project.sh mv: the project stays the working folder

Where `.ai-containers` leaves a folder that has more in it, `mv` asks before the listing:

```
Containers work in ~/dev/bookstore now. After the move they can
  1) go on working there     (SANDBOX_WORKDIR)
  2) work in ~/dev/workspace/bookstore, with ~/dev/bookstore mounted beside it, as for several repositories
[1]:
```

- `--keep-workdir` and `--mount-old` answer it. With `--yes` and neither of them it is 2, as today.
- With 1 no `EXTRA_MOUNTS` entry is added, and the rule that both folders may not have one name does not apply, since only one
  of them is mounted: `mv ~/dev/bookstore ~/dev/workspace/bookstore` works.
- Sets of copies are carried as now. The working folder is copied by `SANDBOX_COPIES=on` itself, so there is no `:copy` entry, and
  the copy keeps its name with the number.
- Where git has the files, the listing says that they will show as deleted there, and at the end the two commands to commit that.

## 4. Settings that changed

Settings that come with a branch take effect at the next start without a word. A launch keeps what it started with, and
says it once when something that git brings is different: `SETTINGS: SANDBOX_MODE was restricted at your last start, and is open
now (sandbox.env)`. It is small, and it helps in every layout where git keeps the settings. It comes last.

## Tests

- Each question with each answer, by a terminal's input and by option; a script without a terminal gets what it got before
  (the wizard tests that exist stay as they are, and must pass unchanged).
- The ignore rules by `git status --ignored` in a scratch repository, for each form, before and after a sync.
- A colleague's clone: settings alone, then one command, then a launch with the fake docker.
- `mv` with each answer: what the next launch mounts and where it starts, with sets of copies, and back again.
- One integration case: init in a separate folder, launch, and in the container no `.ai-containers` of the launcher's anywhere.

## Pages

`getting-started.md` starts with the question; `multiple-projects.md` gets the table of layouts (separate, in the project with
nothing, settings or everything in git) and what each means for a team; `security.md` says what a branch can change in each.

## Left to whoever builds it

The words of the messages, how the form is marked in the ignore file, and the order of the commits: 1, 3, 2, 4, each with its
tests, each of use without the next.
