# Managing projects — setup, launching and updates

If you use ai-containers across several projects, two scripts help you keep them in sync without manual copying.

## project-init.sh — initialise a project

Copies the shared infrastructure into a folder `.ai-containers`, generates a ready-to-edit launch script, and registers the project in `projects.conf`.

```bash
./project-init.sh [--separate[=<folder>] | --in-project] [--git=<form>] [path] [name]   # path and name prefill their prompts
```

### Where the container files go

`.ai-containers` can lie in a folder of its own, beside the project, or in the project. At a terminal, `project-init.sh` asks. The two options answer that question.

| | In a folder of their own | In the project |
|---|---|---|
| Example | `~/dev/workspace/bookstore/.ai-containers` | `~/dev/bookstore/.ai-containers` |
| Option | `--separate`, or `--separate=<folder>` | `--in-project` |
| What containers see of it | nothing | the folder, read-only |
| In your repository | nothing | [what you choose](#what-git-keeps-of-them): nothing but a line in `.gitignore`, the settings, or everything |
| What a branch can change | nothing that starts on your machine | what is in `.ai-containers`, [also when git ignores it](security.md#what-a-branch-can-change) |
| Good for | most projects | a team that shares these files through git |

**The folder that is proposed** is `workspace/<project>` beside the project. If the project is a subfolder of a repository, it is beside that repository. If another project next to this one has its files in a folder of their own already, the new folder goes to the same place. You can name any other folder, but not one inside the project, one that holds the project, or one that has the container files of another project.

**What ties the two** is one line in the `sandbox.local.env` of that folder: `SANDBOX_WORKDIR=/home/you/dev/bookstore`. If that line gets lost, a container starts in an empty `/workspace`, and the launch says `WARNING: no project folder is set`. Write the line again. The other tools go by the folder, not by the project: `./sync-to-projects.sh` and `./project.sh rm` take `~/dev/workspace/bookstore`. If you give them the project, they tell you which folder to give.

**If you run `project-init.sh` again** for the same project, it says where the files are and goes on there. To move them out of the project, into it, or elsewhere, use [`./project.sh mv`](#moving-a-project).

**In a script,** without a terminal, nothing new is asked, and the files go into the project, as before. Use `--separate` for the other place. The questions that were always there still read their answers from the script.

### What git keeps of them

This is about container files **in** the project. If the project is a repository, `project-init.sh` asks what git should keep of `.ai-containers`:

```
What should git keep of .ai-containers?
  1) nothing                      (each of you sets the project up for themselves)
  2) the settings                 (sandbox.env, sandbox.conf; a colleague adds the scripts with one command)
  3) everything                   (about 90 files; each sync is a change to commit)
[1]:
```

| | nothing | the settings | everything |
|---|---|---|---|
| Option | `--git=nothing` | `--git=settings` | `--git=everything` |
| In git | nothing | `sandbox.env`, `sandbox.conf` and an ignore file | these, and all scripts |
| Your colleagues | set the project up themselves | clone, and run `./project-init.sh <clone>` | clone, and run `./runme.sh` |
| `./sync-to-projects.sh` | is nobody else's business | is nobody else's business | changes files that you then commit |

**Your own allowlists.** With 2 and 3 you are asked whether git keeps your `custom.txt` files too (`--allowlists`). They can hold internal server names, so the answer is no unless you say yes.

**Not in git,** whatever you choose: `sandbox.local.env`, [`container.local.env`](configuration.md#variables-for-your-application), backups, any other file with `.local.` in its name, and what a build or a launch makes. `container.env` is left out too, because it can hold a password. If your team wants to share that file, look at what is in it, and give it to git yourself. It then stays there, also after a sync:

```bash
git -C ~/dev/bookstore add -f -- .ai-containers/container.env
```

**The first commit.** `project-init.sh` prints the command that gives git the files. Use it as it is. It names each file, and works also if your global gitignore hides `.ai-containers`. `git add .ai-containers` would then do nothing.

**A colleague's clone.** With "the settings", a clone has the settings and no scripts. One command, in the ai-containers folder, adds the rest:

```bash
./project-init.sh ~/dev/bookstore
```

It asks nothing and leaves the settings as they are, so `git status` stays empty. It tells you which image, container group and mode the settings choose. Read that line: these settings are your team's choice, and they decide which of your container groups the project uses. If there is a `sandbox.local.env` in the clone and the project is not registered on your machine, you are asked whether that file is yours.

It also names what came with the repository and matters for your safety: what the allowlists that came with it let through the firewall, address ranges and whole endings such as `*.example.com` first, the widest at the front, and files that are not from ai-containers. Long lists are cut: the message then says how many more there are. A `WARNING:` means one of two things: a line opens the firewall very far, for example to every `.com` name, or a launch or a build uses that file. Look at both before you launch.

**To see or change it later,** use `./project.sh git`:

```bash
./project.sh git ~/dev/bookstore                          # what git keeps now
./project.sh git ~/dev/bookstore settings                 # keep the settings from now on
./project.sh git ~/dev/bookstore settings --allowlists    # and your own allowlists
```

It changes the ignore files, and prints the git commands for the rest. It runs no git itself.

**If files leave git, tell your colleagues first.** From "everything" to "the settings", the next `git pull` removes the scripts in their folders. The same happens in yours if you switch to an older branch and back. `./project-init.sh <project>` brings them back.

**The settings in git do not protect you from a branch.** A branch can still bring a `runme.sh` of its own: see [What a branch can change](security.md#what-a-branch-can-change). Only [a folder of their own](#where-the-container-files-go) rules that out.

### What it does

In the place you chose (`<project>` below stands for it), it:

- Creates `<project>/.ai-containers/` and copies all shared files (Dockerfile, scripts, allowlist fragment files).
- Copies `sandbox.conf` as a starting point (only if one does not already exist).
- Writes two launcher-config files. **`sandbox.env`** (tracked, PORTABLE) holds the project-level settings that are the same on any machine — `IMAGE_NAME`, `AI_CONTAINER_GROUP`, the `CONTAINER_*` resource values, `SANDBOX_MODE` (default `open`), `SANDBOX_WORKDIR` (`..`, the project; left out where the files lie in a folder of their own, whose `sandbox.local.env` names the project) — plus commented `EXTRA_MOUNTS`/`REPOS` examples. **`sandbox.local.env`** (gitignored, THIS MACHINE) is always written — backing up an existing file to `sandbox.local.env.pre-init` first — and documents every override (including a commented-out `SANDBOX_MODE` example — the live default lives in `sandbox.env`) and holds `AI_CONTAINER_GROUP_INIT` (the host-referential group bootstrap, e.g. `from:host`), `EXTRA_MOUNTS`, and is where `REPOS`, a named-volume `SANDBOX_WORKDIR=@app`, or per-machine resource **overrides** go. Both are read by `sandbox-common.sh`, so `build.sh`, `sandbox.sh`, and `repo.sh` resolve the same config even when run directly. **Precedence: inline env > `sandbox.local.env` > `sandbox.env`** (the highest-precedence source that defines a key wins) — so an exported `IMAGE_NAME`, or a one-off `CONTAINER_MEMORY=8g ./sandbox.sh`, still wins. Both files are **parsed, never sourced** (only `KEY=value` lines; values are literal, `$VAR` is not expanded), and keys that would control the **shell** rather than the launcher — `BASH_ENV`, `ENV`, `SHELLOPTS`, `BASHOPTS`, `CDPATH`, `IFS`, `PS4`, `PATH`, `POSIXLY_CORRECT`, `BASH_COMPAT`, `BASH_XTRACEFD`, `GLOBIGNORE`, every `LD_*`/`DYLD_*` loader var, `GCONV_PATH`, `LOCPATH`, `GLIBC_TUNABLES`, `BASH_FUNC_*` — are refused with a warning. Because a committed `sandbox.env` is shared, it is stricter still: it may set **only the launcher's own variables** (those in [configuration.md](configuration.md)), and not the ones that reach into a machine — a host path to mount (`EXTRA_MOUNTS`, `VAULT_PATH`, `SPECS_PATH`, `DOCS_PATH`, `ARCHITECTURE_REPO_PATH`), `REPOS`, `SANDBOX_UID`/`SANDBOX_GID`, `SANDBOX_ENV_FILE`, any working dir but the project itself (`..`), a token. Any other key — `DOCKER_CONFIG`, `GIT_SSH_COMMAND` — is ignored with a warning too, so it cannot run code on a teammate's machine through docker or git either. Those all go in `sandbox.local.env`, which refuses only the shell keys and the `DOCKER_*`, `BUILDX_*`, `BUILDKIT_*`, `GIT_*` and `SSH_*` families. (Repo-volume names are global — `ai-containers-repo-<name>` — so they are shared across projects regardless of `IMAGE_NAME`.)
- Generates a **thin** `<project>/.ai-containers/runme.sh` launcher: it resolves a build-time `GITHUB_TOKEN` via `gh`, runs `./build.sh`, then a bare `./sandbox.sh` (network mode + working dir come from `SANDBOX_MODE`/`SANDBOX_WORKDIR`). No config is baked into the launcher itself, so regenerating `runme.sh` never clobbers your settings; re-running `project-init.sh` also backs up an existing `sandbox.local.env` to `sandbox.local.env.pre-init` before rewriting it, so a hand-added override there survives too.
  - **Migrating an existing (fat) `runme.sh`:** move the portable `export`s (`IMAGE_NAME`, `CONTAINER_*`, `AI_CONTAINER_GROUP`) into `sandbox.env` as `KEY=value`, move `EXTRA_MOUNTS`/`REPOS` into `sandbox.local.env` (values are **literal** — write absolute paths, not `$HOME/…`, since the loader parses rather than sources), and replace the launch line with `./sandbox.sh` — or just re-run `project-init.sh`. An existing fat launcher keeps working meanwhile (its inline `export`s win, per the precedence above). **Cross-platform:** on macOS put `REPOS`/`SANDBOX_WORKDIR=@app` in `sandbox.local.env`; on Linux put `EXTRA_MOUNTS` there — the shared `sandbox.env` is identical on both.
- Registers the project path in `projects.conf` (created from `projects.conf.example` on first run).
- Adds `/.ai-containers/` to the project's **root `.gitignore`** (git repos only, idempotent), so the synced working copy — whose `sandbox.local.env` holds machine-specific paths (`EXTRA_MOUNTS`) and whose `custom.txt` may hold internal hostnames — isn't accidentally committed. To share the settings with a team, [choose another form](#what-git-keeps-of-them) instead: then there is no such line. Set `AI_CONTAINERS_NO_GITIGNORE=1` to skip this step entirely. `sync-to-projects.sh` applies the same rule to existing projects. Neither runs git in the project's repository, whose config an agent can write: a project is a repository when it has a `.git` of its own at its root, so a directory inside a monorepo gets no line. It already ignores the copy when its `.gitignore`, its `.git/info/exclude` or your global excludes file names it plainly (`/.ai-containers/`, `.ai-containers`, …); a broader pattern such as `.ai-*` gets the line once more. A project that tracks files under `.ai-containers/` gets none. Where that cannot be known (git does not run, the index cannot be read), no line is added and a `NOTE:` says why.

> **Note on resource defaults:** the CPU/memory values `project-init.sh` pre-fills in its prompts (`4.0` CPU, `8g` memory, `4g` reservation, swap = memory) reflect the recommended **comfortable** tier from [Resource limits](resources.md), not `sandbox.sh`'s conservative fallback (`1.0` CPU / `4g` / `2g` / `4g`). This is intentional: the generated `sandbox.env` records the comfortable values as `CONTAINER_*`, while `sandbox.sh`'s fallbacks remain the bare minimum for a single agent doing light work. Edit `sandbox.env` to lower them if your Docker/Colima VM is smaller (or override just this machine in `sandbox.local.env`).

After init, edit `sandbox.conf` to choose components, then launch from the place you chose:

```bash
cd ~/dev/workspace/bookstore/.ai-containers
./runme.sh
```

`runme.sh` runs `build.sh` itself, so there is no separate build step — running both would build twice.

## ai-containers-report.sh — what is registered, and how it is configured

```bash
./ai-containers-report.sh                     # this repo's registry
./ai-containers-report.sh --markdown          # a pipe table to paste somewhere
./ai-containers-report.sh --tsv               # for a script to read
```

Reads **this repo's `projects.conf`** and, for each registered project, resolves its settings from `<project>/.ai-containers/sandbox.env` (with `sandbox.local.env` overriding, exactly as the launcher resolves them). One row per project: the engine version and `sandbox.conf` schema that project's copy is on, its container group, network mode, CPUs, memory as limit/reservation/swap, the size of its `.agent-discovery`, and its path.

```
base: ~/dev/ai-tools/ai-containers

VERSION                  SCHEMA  GROUP    PROJECT                NETWORK    CPUS  MEM(L/R/S)  DISCOVERY  PATH
-----------------------  ------  -------  ---------------------  ---------  ----  ----------  ---------  -----------------------------------
v0.8.1                   4       ihudak   ai-containers          DISCOVERY  4.0   16g/4g/16g  352M       ~/dev/ai-tools/ai-containers
v0.7.0-11-gefce881e96c7  3       ihudak   ihudak-claude-plugins  DISCOVERY  4.0   8g/4g/8g    6.2G       ~/dev/ai-tools/ihudak-claude-plugins

2 registered project(s).
```

**`VERSION` and `SCHEMA` are per project, not per base** — that is the point of reporting them. A project's `.ai-containers/` is a working *copy*, and it drifts from the base it was made from until someone runs `sync-to-projects.sh`. The row above is the case worth catching: two projects from one base, on different engine releases and different schema versions, because only one of them has been synced recently.

- **`VERSION`** is the `engine-version` file `project-init.sh` / `sync-to-projects.sh` write into the copy at copy time. It is the same number [`./runme.sh --version`](configuration.md#reporting-versions) reports inside that project, from the same function.
- **`SCHEMA`** is the `# schema-version:` marker in that project's own `sandbox.conf`, which says which [migrations](#sandboxconf-schema-versioning) it has had applied.
- **`unknown`** means the copy was never told — it predates the `engine-version` file, or has no `sandbox.conf` — or that what it was told is not a version: an `engine-version` that is a link or not a regular file, or one holding anything but `[A-Za-z0-9._+-]` (a `NOTE:` on stderr says which). It is not a guess: a copy is never asked its enclosing project's git tags, which would report a version belonging to an entirely different tree.
- **`n/a`** means the registry entry's path does not exist, so nothing could be read at all.

**It does not search your filesystem.** The registry is the whole input, so what you get back is what *this* checkout is responsible for keeping in sync — the same set `sync-to-projects.sh` writes to. To report on another checkout, name it; the argument is a path, not a search:

```bash
./ai-containers-report.sh ~/dev/other/ai-containers          # that base instead
./ai-containers-report.sh . ~/dev/other/ai-containers        # both
```

With more than one base a `BASE` column is added and the rows stay grouped by base; with one, the base is stated once above the table rather than repeated on every row. `--tsv` always emits the base column, so a script reading it sees one schema either way.

Footnotes call out what needs attention: a registry entry whose path no longer exists, a project with no `.ai-containers/sandbox.env` (run `sync-to-projects.sh`), a project whose `sandbox.env` sets no group (so it is on `default` implicitly), and any surviving pre-rename `<project>-container.sh` launcher. `--no-notes` suppresses them.

Other flags: `--full-paths` (do not abbreviate `$HOME` to `~`), and `--path-map HOST=LOCAL` (repeatable) which changes only where the report **looks**, never what it prints — useful when running it inside a container where the host's paths are mounted elsewhere.

---

## sync-to-projects.sh — propagate updates

After pulling changes to this repo, run this to push the updated shared files to all registered projects:

```bash
./sync-to-projects.sh              # sync all projects in projects.conf
./sync-to-projects.sh /path/to/p   # sync a single project
```

**What is synced:** Dockerfile, `Dockerfile.seed`, all `*.sh` scripts, `.dockerignore`, the `tools.d/` tool descriptors, and the per-component allowlist fragments in `allowlist-*.d/` (excluding `custom.txt`).

**What is never touched:** `sandbox.conf`, `sandbox.env`, `sandbox.local.env`, `allowlist-*.d/custom.txt`, and the project's launch script, with one exception: a `runme.sh` that is still exactly a launcher `project-init.sh` generated — byte for byte, apart from the project name, or as earlier syncs left it — is **regenerated** with the current template, so a fix to the template reaches it (`launcher-templates/` holds every one there has been). An edited `runme.sh` is kept, and the sync prints a `NOTE:` with the `diff` that shows what the current template would change. Such a launcher still gets two narrow in-place edits: a stale `./runme.sh` self-call on a command line is repointed to `./sandbox.sh`, and one generated before `unset CDPATH` was added gets that line just before its `cd`, so a `CDPATH` in your shell cannot send it to another project's launcher. A `runme.sh` that is a link is never written through. `sandbox.env` is **backfilled** (created from the launcher's `IMAGE_NAME`) if a project predates it, but an existing one is never overwritten. The project's inner `.ai-containers/.gitignore` is **backfilled append-only** — any required pattern it is missing (notably `sandbox.local.env`) is appended, existing lines and your own additions are never removed or reordered, and re-running sync adds nothing further. This matters for a project that deliberately **tracks** `.ai-containers/`: sync leaves such a project's root `.gitignore` alone, so this inner file is the only thing keeping the machine-specific `sandbox.local.env` out of the shared repo.

**A project that keeps `.ai-containers/` in git:** the sync's changes are yours to commit. `git status` shows a new file only where no ignore rule covers it, and a `.ai-containers/` line in your global excludes file covers every one, so a commit can leave out files the image build needs. Where the project's index records the engine (its `.ai-containers/Dockerfile`), the sync prints a `NOTE:` that counts the synced files it lacks, with the `git add -f` command that adds each by name. Do not add the whole directory with `-f`: that takes `sandbox.local.env` too, which holds this machine's paths and may hold tokens.

#### Container copies, and `.ai-containers` in git

With [container copies](container-copies.md), commit in your own folder what the sync changed, and push it. A free set takes the change over at its next launch, as any other change on the server. An agent that works on a branch gets it with `git merge origin/main`.

This works because each set has a folder `.ai-containers` of its own. Git can replace the files in it, and an agent can change and commit them. The folder that you see in the copy on your machine stays as it was: [The folder .ai-containers in a copy](container-copies.md#the-folder-ai-containers-in-a-copy) says what this means for you.

**If the repository has a second `.ai-containers` further down,** for a project in a subfolder, that one is read-only in every container. No set takes over a change in it. The container says so when it starts: `apps/shop/.ai-containers/sandbox.conf changes with them, and is read-only here`. The same line says how you get a new set, which has the change.

**Look at `.ai-containers` before you check out or merge a branch of an agent.** What is in this folder runs on your machine. If you switch your own folder to the branch, that is so at once. If the branch is merged, it is so after your `git pull`. So read these changes first, as you would read a program that you are about to start:

```bash
git fetch origin
git diff origin/main...origin/<branch> -- ':(icase)*.ai-containers*'
```

This finds the folder wherever it lies, and in capital letters too: for the disk of a Mac, `.AI-Containers` is the same folder. But there are letters that only look like others. So look at the list of all changed files as well:

```bash
git diff --name-only origin/main...origin/<branch>
```

Git writes a name with such letters in quotation marks, and with numbers in it. A Mac takes `".ai-container\305\277/runme.sh"`, for example, for `.ai-containers/runme.sh`.

When a container ends, the launcher reminds you of such branches: `NOTE: feat/x in bookstore changes .ai-containers (runme.sh), which runs on your computer as soon as you check it out, or merge and pull it: look at it first`. This is a help and not a protection. It does not see:

- what the agent pushed to `main` itself. A rule on your git server can forbid that;
- a branch that the agent pushed and then deleted in its copy;
- what the agent pushed from another clone.

So look at the pull request as well.

**A set from before this version** gets the folder at its next launch. Perhaps a merge had stopped in it with `unable to unlink old '.ai-containers/...': Read-only file system`. Git had then written some of the other files already, and `git status` shows them. They stop the next merge too: `would be overwritten by merge`. In the container, put aside what stands there, and merge again:

```bash
git stash -u
git merge origin/main
```

If the merge finds a conflict, solve it as any other. If the first command said `No local changes to save`, there is nothing more to do after the merge.

**If the merge stops again with the same words** (`unable to unlink old`), this folder is read-only here too. If the first command said `Saved working directory`, everything of yours is in the stash. So take away what this merge has written, `git reset --hard`, and take back what is yours, `git stash pop`. (If it said `No local changes to save`, leave out the second one.) Then push your branch. [How the branch gets the change, and how you get a new set](container-copies.md#the-folder-ai-containers-in-a-copy).

If the merge went through, look at what is in the stash:

```bash
git stash show --include-untracked --name-only
```

Most of these files are from `main`, and the merge has brought them again. Is one of them yours, or the agent's? Then take it back:

```bash
git stash pop
```

What git says to this:

- `Dropped`: everything is back, and the stash is gone. You are done.
- `already exists, no checkout`, and at the end `The stash entry is kept`: this file is from `main`, and everything else is back. If it is a file of yours, your version is in the stash alone. This prints it: `git show 'stash@{0}^3:<file>'`.
- `CONFLICT`: your edit, or what the stopped merge had written, does not fit what `main` has now. Solve it as any other conflict. In a file that you have not edited, take the version of `main`: `git checkout HEAD -- <file>`.
- `Aborting`: your edits are not back. They are in the stash alone. `git status` shows what is in their way.

As long as there is a stash, the set is not free. Look into your files first. When all that is yours is there, let go of the stash: `git stash drop`. **Not after `Aborting` or `CONFLICT`,** before that is solved: what is not back would be gone.

Do not take `git add -A` and `git commit` instead. That would commit files that git had ignored until then, if `main` has changed `.gitignore`: a file with a password, for example.

**sandbox.conf reconcile:** Instead of a bare drift warning, `sync-to-projects.sh` now reconciles each project's `sandbox.conf` against this repo's on every sync — pending `migrations/` hooks run, any new upstream keys are appended under a dated banner, and the `# schema-version:` marker is ensured. A key the project already set is never touched, so per-project tool selections are preserved. See [sandbox.conf schema versioning](components/README.md#schema-versioning).

## project.sh — moving and removing a project

`./project.sh` is the front door: `init`, `report` and `sync` run `project-init.sh`, `ai-containers-report.sh` and `sync-to-projects.sh` unchanged (the old names still work), and `rm`, `mv` and `gc` keep a project's pieces in step: its `.ai-containers/`, its `projects.conf` line, its line in `~/.ai-containers/image-projects.conf`, its image and its `:rwcopy` working-copy volumes. `<project>` is a registered path, a path to it, or the basename of exactly one registered project. A bare name that is also an unregistered directory where you stand is refused, both named: give the path of the one you mean (`./api`). `mv` takes the registered one where it is gone (moved by hand) or where that directory is its `<new-dir>`. Groups and repo volumes are shared and are never removed: `rm` names one no other project in this checkout's `projects.conf` uses, with the `./group.sh rm` or `./repo.sh rm` command to run (never for the `default` group, which every launch that names no group uses).

A working copy is this home's when its `ai-containers.owner` label says so: every launch labels the copies it makes with an id of your `HOME` (a keyed hash; it names neither you nor the directory). One Docker daemon can serve several homes — Docker Desktop shares one between all your WSL distros, and the same user name gives each the same paths — so a copy launched from `~/dev/app` in one distro looks, by its launch directory alone, like a copy of `~/dev/app` in another. `rm`, `mv` and `gc` leave another home's copies alone and list them as kept. A copy made before the label existed has no owner: `rm` and `mv` take it by its launch directory, as before, and `gc` takes it only under a path this home's registries know.

### Moving a project

`mv` moves the container files of a project to another folder, with everything that is tied to them. Before you move them, decide where containers work afterwards. At a terminal, `mv` asks:

```
$ ./project.sh mv ~/dev/bookstore ~/dev/workspace/bookstore
Containers work in /home/you/dev/bookstore now. After the move they can
  1) go on working there     (SANDBOX_WORKDIR)
  2) work in /home/you/dev/workspace/bookstore, with /home/you/dev/bookstore mounted beside it, as for several repositories
[1]:
```

| | 1, `--keep-workdir` | 2, `--mount-old` |
|---|---|---|
| Good for | one project whose container files move out of it | several repositories in one container, side by side |
| Containers work in | the project, as before | the new folder |
| Written into `sandbox.local.env` | `SANDBOX_WORKDIR=/home/you/dev/bookstore` | the project, in `EXTRA_MOUNTS` |
| Taken out of `sandbox.env` | `SANDBOX_WORKDIR=..`, which would be the new folder then | nothing |
| Both folders may have one name | yes | no: both would be `/workspace/bookstore` |

With `--yes` and neither option it is 2, as it always was.

**What does not simply go along.** If git has your `sandbox.local.env`, `mv` stops: that file decides what containers get of your machine, and a branch can have brought it. If it is yours, take it out of git first (`git rm --cached`). Or move the file away, run `mv`, and add its lines to the `sandbox.local.env` at the new place, because `mv` can have written one there. Sometimes it cannot be told whether git has the file. Then `mv` shows at a terminal what the file sets, and asks whether it is yours. If git has the `runme.sh`, `mv` writes it anew, and puts the old one into a backup beside it, `runme.sh.pre-init`. Other scripts that git has are replaced as well, if they are not as they are in your ai-containers folder: `mv` runs `./sync-to-projects.sh` for the new place at the end, and the listing says so. That is the same as after any pull of ai-containers, and your settings stay. If the sync fails, `mv` ends with an `ERROR:` and the command to run before you launch there.

A sync leaves some files that a launch or a build uses: files in `tools.d`, `services.d` and the allowlist folders that are not from ai-containers, `container.env` and `container.local.env`. If git has such files, a `WARNING:` names them. Look at them before you launch.

**And back.** `./project.sh mv ~/dev/workspace/bookstore ~/dev/bookstore` puts the files into the project again, after 1 and after 2. The line that `mv` wrote goes, and if `sandbox.env` does not say `SANDBOX_WORKDIR=..` yet, `mv` adds that there. Container files that lie in a folder of their own also move to any other folder this way, and containers go on in the same project.

**If git has the files,** the listing says so. After the move they show as deleted in the project, and `mv` prints the two commands that commit that. Your colleagues lose their files at the next pull, so tell them before.

This is what `mv` does in detail. It moves `.ai-containers` to `<new-dir>/.ai-containers` (creating `<new-dir>`), rewrites the `projects.conf` line in place, copies each working copy to the name and launch-dir label the next launch from the new place uses (an rsync, then a checksum dry run that must come back empty, and only then is the old volume removed), removes the old image and its `image-projects.conf` line (the next `./runme.sh` rebuilds from cache), and adds the old directory to `EXTRA_MOUNTS` in `sandbox.local.env`, one entry per line, so the repository stays mounted. If the old directory held nothing but `.ai-containers`, it is removed instead; if it lies inside the new directory, the container sees it there; if an existing read-write entry already covers it, nothing is added (a `:ro` entry does not count: the old directory was the read-write working directory, so it is added itself). If your shell exports `EXTRA_MOUNTS`, the launcher reads that list instead of `sandbox.local.env`'s, and `mv` cannot change it: when it does not mount the old directory read-write, `mv` says so before the question and again at the end, so you can add it there. The copies it makes carry this home's owner label; another home's copies stay where they are.

If you already moved the directory by hand, `mv` does everything but the file move, whether or not `projects.conf` still lists the old path. With [container copies](container-copies.md), run it before the first launch in the new place if you can. If you have launched there already, that launch told you what to do: `had 2 sets of copies, and is not there any more`. End that container, run `./copies.sh gc` in the new `.ai-containers`, and then `mv`. Run `mv` **before** `./project.sh gc`: `gc` removes the working copies whose launch directory is gone, and a project moved by hand has exactly that, so after `gc` there is nothing left for `mv` to carry — it registers the new place and says no copy is left. (The old image costs nothing either way: `mv` removes it too, and the next `./runme.sh` rebuilds it from cache.) If `<new-dir>` is already registered, the listing warns first, naming its `IMAGE_NAME`, and its one `projects.conf` line is kept. An interrupt (Ctrl-C) before `.ai-containers` has moved removes the copies made so far; the old ones are untouched, and running `mv` again starts over. One after it has moved keeps the new copies and says what is left: on a move between filesystems, the leftover of the old directory to remove first; then running `mv` again finishes the move. For a setup you moved by hand, an interrupt while copying removes the copies made, and one later lists what was done; either way, running `mv` again finishes the move.

It refuses, before anything changes, when a container of the project runs, or a stopped one uses an old working copy (`docker rm` it first: docker would not let `mv` remove the old copy once copied), or a launch is still seeding a working copy it would carry; a working copy whose seeding a launch never finished (it was stopped while copying) is not carried, since it holds no work, and the next launch from the new place seeds a fresh one; when both places have a `.ai-containers`; when git has the `sandbox.local.env`, or it cannot be told whether it does (the message says why); on a basename clash, since all of these land at `/workspace/<basename>`: the new directory's basename against the old root's, an `EXTRA_MOUNTS` entry's, a `REPOS` name, and the pointers' — `vault` for `VAULT_PATH`, `specs`, `docs` and `architecture` for `SPECS_PATH`, `DOCS_PATH` and `ARCHITECTURE_REPO_PATH`, or the repo an `@name` pointer attaches — read as the launcher reads them, your shell's value over `sandbox.local.env`'s, and for `EXTRA_MOUNTS` and `REPOS` both, since the file's list is the one read once the shell's is gone (a pointer that names the new directory itself is not mounted twice, except `VAULT_PATH`); and the old root, when added to `EXTRA_MOUNTS`, against the same but your shell's `EXTRA_MOUNTS` entries, which the launcher never mounts together with the file's (when one of them has the old root's basename, the warning about the shell's list says that adding the old root there would clash); when the old root has whitespace it would have to mount; when `sandbox.local.env` or your shell's `EXTRA_MOUNTS` holds a relative entry, or `sandbox.local.env` a relative pointer path, or a `SANDBOX_WORKDIR` that is a repo volume (`@app`) or a relative path other than `..`; with `--keep-workdir`, and for container files in a folder of their own, when `<new-dir>` lies in the project or holds it; when the project's `sandbox.local.env` sets another `REPO_VOLUME_PREFIX` than this run uses (it prints the command to run instead); and when `<new-dir>` is a link or inside `~/.ai-containers` or the old `.ai-containers`. Across filesystems it copies to a temporary name, compares file lists and checksums, renames, then removes the old. After the move it checks where the setup landed. If the old repository's index tracks `.ai-containers/` files, `mv` says so: they now show as deleted there. `--yes` skips only the question.

### Removing a project

```bash
./project.sh rm ~/dev/workspace/app
```

It lists everything first, each working copy with what it would lose (unpushed branches, a stash, uncommitted changes; a copy it cannot check is "not checked" and counted at risk), then removes `.ai-containers`, the `projects.conf` line, the `image-projects.conf` line (once no image carries its id), the image (only when its `ai-containers.project` label is this project's id; a tag naming a base or another project's image is kept and named) and this home's working copies made for launches inside the project, each listed with where it was launched from; a copy launched from a directory there that holds a launcher of its own belongs to that project, and is kept. The project's root directory is removed only if it is then empty. `--yes` skips only the question.

It refuses while a container of the project runs (checked again after the question), when docker cannot be reached, for a `.ai-containers` that is a link, for a project registered at `$HOME` or whose `.ai-containers` is, holds or lies in `~/.ai-containers`, or holds the engine, and when the project's `sandbox.local.env` sets another `REPO_VOLUME_PREFIX` than this run uses. It can be re-run after a partial failure, and works when you already deleted `.ai-containers` by hand (the image is then left to `gc`, which finds it through `image-projects.conf`; with no line there, the listing prints the `docker images --filter` that does). When `.ai-containers` is not there, the listing says why it may only look gone (a drive that is not mounted) and that a project **moved** by hand wants `mv`, which carries its working copies, not `rm`.

If you deleted projects by hand, `./project.sh gc` collects what they left: `projects.conf` lines whose project has no `.ai-containers`, `image-projects.conf` lines whose path is gone, their images, and this home's working copies whose launch directory is gone, each with its risk. It keeps and names anything whose path may be on an unmounted drive (an empty nearest directory, a removable-media root, a link that leads nowhere, an unsearchable directory), a copy a container (running or stopped) uses, a `.ai-containers` that is a link, a copy another home made, and a copy with no owner label under no path this home's registries know (a `projects.conf` root, gone or not, or a project `image-projects.conf` maps). For each vanished project, and on the line of each copy launched from it, it says what to do if the project was moved rather than deleted: answer no and run `./project.sh mv <root> <new-dir>` first. `gc` would remove those copies, which `mv` carries to the new place; after `gc`, `mv` only registers the new place. With nothing stale it prints "Nothing to collect.".

`./project.sh gc --all` also offers the copies `gc` keeps as another home's or as unlabelled and unknown: copies made before owner labels existed, or by a WSL distro or user that no longer exists. They are listed with their risk and whose they are, the question is asked as always, and a copy that may only look gone or that a container uses is still kept. The owner label is a keyed hash made with `~/.ai-containers/project-id.key`: if that file is lost or replaced, this home's own copies look like another home's, and `rm`, `mv` and `gc` leave them until `gc --all` collects them. `./repo.sh gc` reads it too, and removes only this home's copies unless given `--all`: another home's, and an unlabelled one (made before the label, so possibly another's), are kept. `./repo.sh list --copies` shows each copy's owner.

### A project with container copies

With [container copies](container-copies.md), a project also owns sets of copies, by default in `~/ai-containers-copies/<project>/`. They can hold work that is on no server, so `rm`, `mv` and `gc` take care of them. They need Docker for that, and say `looking for unfinished work` while they look.

**`rm`** lists the sets of the project, each with what you would lose, and removes them together with the project once you have said yes:

```
$ ./project.sh rm ~/dev/bookstore
COPIES: looking for unfinished work; this can take up to 120 s for each set
About to remove project /home/you/dev/bookstore:
  directory   /home/you/dev/bookstore/.ai-containers
  registry    /home/you/dev/bookstore (projects.conf)
  registry    /home/you/dev/bookstore/.ai-containers (image-projects.conf, once no image carries its id)
  image       bookstore
  copies      /home/you/ai-containers-copies/bookstore (its sets of copies)
  set 1       /home/you/ai-containers-copies/bookstore/1 (specs, bookstore) — nothing unfinished
  set 2       /home/you/ai-containers-copies/bookstore/2 (specs, bookstore) — nothing unfinished
  set 3       /home/you/ai-containers-copies/bookstore/3 (specs, bookstore) — UNFINISHED WORK
              bookstore, on feat/PRD-12-3:
                2 commits not pushed
                1 file changed
                ignored files that are new or changed since the copy was made, or not in the original:
                  .env
1 set(s) of copies with unfinished work or not checked: 3.
Remove all of the above? [y/N] n
Nothing was removed.
```

[How to read what is listed under a set](container-copies.md#looking-and-tidying) is the same as for `./copies.sh rm`. Your own folders, `~/dev/bookstore` and `~/dev/specs`, are not on this list, and they stay.

**`mv`** takes the sets along. If containers [go on working in the project](#moving-a-project), that is all: they use the same copies as before. With the project mounted beside, the folder that the project leaves is added to `EXTRA_MOUNTS` with the mark `:copy`, so that containers go on working in the copies of it. Finish the work in second checkouts (`git worktree`) in the sets before you move a project, because they still name the old place afterwards.

```
$ ./project.sh mv ~/dev/bookstore ~/aic/shop --mount-old
About to move project /home/you/dev/bookstore to /home/you/aic/shop:
  ...
  copies      /home/you/ai-containers-copies/bookstore → /home/you/ai-containers-copies/shop (its 3 set(s) of copies)
  EXTRA_MOUNTS + /home/you/dev/bookstore:copy (in /home/you/aic/shop/.ai-containers/sandbox.local.env)
              :copy, so that its containers go on working in copies of it
```

The next `./runme.sh` in `~/aic/shop/.ai-containers` uses the same sets. In the container, the copy of the old project folder is now at `/workspace/bookstore`, without a number.

**`gc`** offers the sets of projects that are gone. It asks twice: once for everything that is finished, and once for the sets with unfinished work alone:

```
Remove everything listed under About to remove? [y/N] y
Remove the sets with unfinished work too? [y/N] n
```

**`--yes` never removes unfinished work.** `rm --yes` stops before it removes anything, and tells you how to go on. `gc --yes` removes the rest, leaves these sets, and says so.

**Copies in Docker volumes.** If a set has [copies of registered repositories](container-copies.md#repositories-in-docker-volumes), `rm` and `gc` remove their volumes together with the set, after the same question. The list names each volume. `mv` leaves the volumes where they are, and the sets find them again. A set whose volume is in another Docker is kept by `gc`. `rm` removes what is on record of it here, says so before the question, and leaves the volume in the other Docker. Repo volumes themselves are never removed by `project.sh`: that is what `./repo.sh rm` is for.

**A container that still runs:** `rm` and `mv` stop, and name it: `ERROR: a container of this project is running: bookstore-2-48211 (set 2). Stop it first; nothing was removed.`

**Two users, or two WSL distributions, on one Docker** must not share one folder for the copies. `gc` of the one takes the projects of the other for gone, because their folders are not there. It keeps a set in which a container works, and asks about unfinished work, but it offers all other sets. Give each its own folder with [`SANDBOX_COPIES_DIR`](container-copies.md#where-the-copies-are-and-how-to-open-them); the usual one in the home directory is right.

To remove single sets and keep the project, use [`./copies.sh rm`](container-copies.md#looking-and-tidying).

## Which sources produced an image?

Syncing and rebuilding are two steps, and getting only the second one done is
invisible: `./build.sh` faithfully rebuilds whatever is in the project's
`.ai-containers/`, so a project that was never synced produces a freshly-built
image carrying month-old engine files. Nothing about the image looks stale.

Every build now stamps the image with three labels:

| label | what it records |
| --- | --- |
| `ai-containers.payload-digest` | a digest of every file that reaches the image — the engine scripts, `Dockerfile`, the allowlist fragments and `tools.d/` |
| `ai-containers.built-at` | when the build ran, in UTC |
| `ai-containers.source-commit` | the commit, **when the build ran from the engine in a git checkout** (one holding `project-init.sh`, as this repository and a port's `base/` do). It is read from the checkout's files, not by running git, so nothing in the repository's config can hold the build. A project's `.ai-containers/` is a copy with no history, so this is absent there, even inside the project's own repository — which is itself the answer to "was this built from the central repo or from a project copy?" |

Read them back with:

```bash
docker image inspect ai-sandbox --format '{{json .Config.Labels}}' | tr ',' '\n' | grep ai-containers
```

`sandbox.sh` compares the stamped digest against the files sitting next to it at
every launch, and prints a warning — never a refusal — when they disagree:

```
WARNING: this image was NOT built from the files in /path/to/.ai-containers.
         Rebuild before trusting it:  ./build.sh    (or ./runme.sh, which builds first)
```

That is what you should expect to see immediately after a sync, and it clears
on the next build. An image built before this existed carries no label and is
never warned about, since an absent stamp is not evidence of drift.

**`sandbox.conf` is covered too, but not by digesting the file.** The file
holds more than what the build uses — comments, the order of its lines, and
keys for tools installed at container start, such as `mkdocs=` — and digesting
it whole would demand a rebuild after an edit that rebuilds nothing. A warning
that fires when nothing is wrong is one you learn to dismiss, and it takes the
true ones with it. (The network mode is not in `sandbox.conf` at all: it is
`SANDBOX_MODE` in `sandbox.env`.)

So a second label, `ai-containers.config-digest`, records what `build.sh`
*derives* from the config: the `--build-arg` list, and which allowlist
fragments the build bakes into the image, which between them contain every
build-time key by construction and nothing else. Change `ruby=`, or an
allowlist-only key such as `figma=` or `expo=`, and the launcher says so;
reorder the file or rewrite a comment and it stays quiet. An agent key
(`claude-code=`, `codex=`, …), `graphify=` and `vale=` count too: each installs
at container start, but the hosts it needs are in the image's allowlist. A
build-time key added to the tool in future is covered automatically, because
it becomes a build arg or a fragment with no list to update. What the
fragments hold, your `custom.txt` included, is the files' digest above.

The two are reported separately, because they mean different things:

```
WARNING: this image was NOT built from the build-time settings in sandbox.conf in /path/.ai-containers.
         settings: built from 881d7e28e230, sandbox.conf now asks for 8763665c2041
         Rebuild before trusting it:  ./build.sh    (or ./runme.sh, which builds first)
```

**What it still does not cover:** `sandbox.env` and `sandbox.local.env`, which
are runtime-only, and anything that changes outside this directory.

## sandbox.conf schema versioning

Every project keeps its **own** hand-edited `sandbox.conf` (its tool selection is exactly what must not be clobbered), so `sync-to-projects.sh` cannot simply overwrite it the way it does the other shared files. Instead it **reconciles**:

- **A `# schema-version: N` marker** lives inside `sandbox.conf` (a comment line, invisible to the parser). Central's copy and every project's copy carry it; a file missing the line is treated as version `0`.
- **The vast majority of changes are additive** — one new `newtool=OFF` line. These need **nothing extra**: no marker bump, no hook. On the next sync, reconcile appends the new key to every project (with central's default, and the comment written above it in central) under a `# New options synced from upstream (<date>)` banner, and never touches keys a project already has.
- **A genuinely semantic change** — renaming a key, splitting one key into several, removing a key, or changing what an existing key's value *means* — is rare (twice in this file's entire history). Each one gets a small, idempotent, key-only hook under **`migrations/NNN-*.sh`** (named by the version it migrates *to*), plus a marker bump. Reconcile runs every hook whose `NNN` is above a project's recorded version, in order, before the additive step.

**Authoring a semantic change:** run `./bump-sandbox-version.sh <slug>`. It scaffolds the next `migrations/NNN-<slug>.sh` (an idempotent, key-only skeleton) and bumps the marker in one step. Implement the translation in the hook (check a precondition and `exit 0` if already applied; touch only `key=value` lines, never comments), then commit both files. A hook must exit non-zero on any failure: a sync moves a project's marker past a hook that exits 0 and never runs it again. If anything after the hook is written fails, `./bump-sandbox-version.sh` removes the hook and leaves the marker as it was, except a write of `sandbox.conf` that fails part way (a full disk), after which it keeps the hook and the new text and prints how to finish the bump or undo it; and it refuses while `migrations/` holds a hook numbered past the marker (one whose bump did not finish, or one written by hand), naming it, since a sync would run that hook at every run. The marker is a decimal number, so `08` reads as 8.

**CI gate:** `./check-sandbox-version.sh --check` compares the working tree's key set against a base ref's (`BASE_REF`, default `HEAD`) and **fails** if a key was removed or renamed without both a marker bump and a matching `migrations/` hook. Ordinary additions pass silently.

> **In CI, `BASE_REF` must be set explicitly to a ref that predates the change under review.** The default `HEAD` only works as a *local, uncommitted* pre-commit check — it compares the working tree against the last commit, so it catches an in-progress edit before you `git commit` it. Once the change is committed (as it always is by the time CI checks out and runs a PR), the working tree *is* `HEAD`, the diff is empty, and the gate silently reports "OK" even for a genuinely uncovered key removal. Point it instead at the merge-base with the target branch, or the PR's base SHA:
>
> ```bash
> BASE_REF="$(git merge-base HEAD origin/main)" ./check-sandbox-version.sh --check
> ```

`check_config()` also guards against a duplicate `key=` line from a bad manual edit or interrupted reconcile, exiting immediately with a clear error.

> **Never redefine an existing key's meaning in place.** Reconcile assumes a key's semantics never change silently underneath a project that already set it. Always introduce a *new* key name for a semantic change — that is what the marker + hook + CI gate protect. A same-key meaning change is not automatically detectable by the tooling.

## projects.conf

`projects.conf` is the registry of project paths: of each project, the folder that holds its `.ai-containers`. It is gitignored (to avoid committing personal paths). `projects.conf.example` is the committed template — `project-init.sh` copies it automatically on first use.

You can also edit `projects.conf` manually: one absolute project path per line, blank lines and `#` comments are ignored.

---

[← Documentation index](README.md)
