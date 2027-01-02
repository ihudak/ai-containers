# Changelog

All notable changes to this project will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/).

## Unreleased

### Added

- **`WORKFLOWS_FABLE_ESCALATION` from your machine reaches the container.** It says whether
  sessions with the AI workflow plugins write the code of a high-risk change on Claude
  Fable, which costs more than Opus: `ask`, `always` or `never`. Until now it had to stand
  in `container.env` or `container.local.env`. A launch passes the one from your shell or
  `sandbox.local.env`, as it does `WORKFLOWS_ANSWER_RECOMMENDED`: it wins over
  `container.env`, and if the two differ, the launch says so. Run `./sync-to-projects.sh`
  to have it.

### Fixed

- **Claude Code sees all its open sessions, also with several containers of one group.**
  Claude Code keeps a file for each open session in `~/.claude/sessions`, named by the
  process id. Containers of a group shared this folder, and two of them often have the
  same process id for Claude Code. Then one wrote over the file of the other, and a
  session that was open was missing from `claude agents --json`, and from everything that
  reads it. Now each container has this folder for itself, in memory. Everything else in
  `~/.claude` stays shared: the login, the settings, the plugins and the conversations.
  `claude agents --json` now shows the sessions of its own container only. Run
  `./sync-to-projects.sh`, then `./build.sh`, and launch again, in every project of the
  group: a container from before goes on using the shared folder, and so does one with an
  image from before, which a `NOTE:` says at the launch. What lies in there now is left
  as it is; `docs/groups.md`, *Claude Code's list of open sessions*, says when you can
  delete it. Case `515-claude-sessions-own-to-each`.

## v0.15.1 — 2027-01-01

Where the container files lie in a folder of their own, a container no longer works in
that folder without a word when the line that names the project is lost. And a setting of
the AI workflow plugins reaches the container from your machine.

**Upgrading an existing project:** run `./sync-to-projects.sh`, then `./build.sh` in the
project (`./runme.sh` does it first). What the image installs is the same as in v0.15.0,
so the build comes from cache; without it a launch warns that the image is older. If you
come from v0.14.0 or before, read the notes on v0.15.0 as well.

### Added

- **`WORKFLOWS_ANSWER_RECOMMENDED` from your machine reaches the container.** With it,
  sessions that use the AI workflow plugins take the recommended answer to a question by
  themselves. Until now it had to stand in `container.env` or `container.local.env`, and
  a value in your shell did nothing, without a word. Now a launch passes the one from
  your shell or `sandbox.local.env`, and it wins over `container.env`. If the two differ,
  the launch says so. If you export it for everything you start, your containers have it
  from now on too. Run `./sync-to-projects.sh` to have it.

### Fixed

- **A launch says so if no project folder is set.** If the container files lie in a
  folder of their own, one line in `sandbox.local.env` names the project. Without that
  line, a container worked in the folder of the container files, which can have the name
  of the project, and nothing was said: `sandbox.env` still had `SANDBOX_WORKDIR=..`.
  `project-init.sh` no longer writes that there. Now such a container starts in an empty
  `/workspace`, with `WARNING: no project folder is set`. If you want to work without a
  project folder, write `SANDBOX_WORKDIR=` into `sandbox.local.env`, with nothing behind
  it, and the warning goes. `./project.sh mv --keep-workdir`, which moves the container
  files out of a project, takes the `..` out too. Container files that lie in a folder of
  their own now keep it until you run `project-init.sh` for them again. Run
  `./sync-to-projects.sh` to have the warning.
- **`./project.sh mv` back into a project leaves it with its project folder.** If
  `sandbox.env` had no `SANDBOX_WORKDIR`, the next container had no project at all. Now
  `mv` writes `SANDBOX_WORKDIR=..` there, and says so.

## v0.15.0 — 2027-01-01

Several containers of one project can now work at the same time without changing
files under each other: each gets its own copy of the project. The container files can
lie outside your project. And many ways are closed in which a container could bring
git, or a script of this repository, to start something on your computer.

**Upgrading an existing project:** run `./sync-to-projects.sh`, which adds
`poppler-utils=OFF` to its `sandbox.conf`. Its next `./build.sh` (`./runme.sh` does it
first) builds a good part of the image again, and downloads Kiro, Heroku's CLI, `dtctl`,
`dtmgd`, `acli` and `glab` again where they are enabled, so one without a pinned version
may be newer than before.

Three things can stop or change a launch that worked until now: a word behind the
working directory and a `container.env` that is a link (see *Changed*), and `/tmp`, or a
folder that holds it, as a mount that can be written to (see *Fixed*). And on a Mac,
`git config` fails in a project's folder while a container has it (see *Added*).

**If you used container copies from `main` before this release:** the next launch in
`@name` makes a copy where it shared the repository until now. Push what a container has
left in the repo volume first, or go on sharing it with `SANDBOX_COPIES=specs` or
`--no-copies`. And a set in which an agent added a submodule is not given to another
container by itself any more: see `docs/container-copies.md`, *A submodule that the copy
does not have*.

### Added

- **Container copies: `SANDBOX_COPIES=on` gives each container its own copy of the
  project and of the specs repository.** Until now all containers of a project
  worked in the same folder. When the agent in one of them switched to another
  branch, the files changed for all the others. With copies on, each `./runme.sh`
  gives its container a set of copies that nobody else has, and brings it up to
  date with the server. You can start a second and a third container without
  preparing anything.

  *To turn it on:* write `SANDBOX_COPIES=on` into the project's
  `sandbox.local.env`. It is off until you do. *Once before that:* have git 2.32
  or newer on your machine, run `./sync-to-projects.sh`, and let the next
  `./runme.sh` rebuild the image. `docs/container-copies.md` starts there, goes
  through a day with three containers, and shows how to move over from copies made
  by hand without losing work.

  *What happens to the work:* it leaves a copy by `git push`, as from any clone. A
  copy with work that is not finished is never given to another container, and
  never removed without a question. `./runme.sh --copy 3` goes back to set 3, and
  `./copies.sh` lists and removes sets. When you remove or move a project with
  `./project.sh rm` or `mv`, or tidy up with `gc`, its sets are taken care of too.
  The copies are ordinary folders in `~/ai-containers-copies`, which your editor
  can open.

  *What it does not do:* it does not bring work back into your own folder by
  itself. It copies no folder without a remote called `origin`; such a one stays
  shared, and the launch says so. And it keeps folders apart, not logins: all
  containers of a group still share those.

  *If your team keeps `.ai-containers` in git:* that works too. Each container has
  this folder for itself, so git can bring in what a sync changed, and an agent
  can change and commit these files. The folder on your machine, from which you
  start containers, is never written by one. What an agent commits there runs on
  your machine as soon as you check it out, or merge and pull it. So look at it
  first: when a container ends, a `NOTE:` names the branches that change this
  folder.
  `docs/container-copies.md` says what else there is to know.

  An agent may have written in the folder that is copied. So making a copy runs no
  program that the repository names, and where your machine allows it, what makes
  the copy can write to that copy alone and has no network. `docs/security.md`
  says what this keeps apart and what stays open. With real containers, cases
  `660-copies-two-at-once`, `661-copies-taken-again`, `662-copies-refresh-hangs`,
  `663-copies-planted-repository` and `664-copies-launcher-in-git` hold it, each
  demonstrated failing by the mutations of its number.
- **Container copies work for repositories in Docker volumes too.** With
  `SANDBOX_COPIES=on`, a container that works in `@bookstore` gets a copy of its own, in a
  Docker volume of its own. So does `SPECS_PATH=@specs`, with `specs` or `on`, and each
  entry of `REPOS` that ends in `:copy`. `--copy 3`, `./copies.sh list`, `rm` and `gc`
  know both kinds, and one set can have copies in folders and in volumes. **Please read
  what deletes such a copy:** `docker volume prune --all` does, without a word about
  unfinished work. `./repo.sh rm`, `reset` and `gc` name these copies and leave them. `./repo.sh sync` and the making of a
  copy do not run at the same time: the second one stops with a message, also if the first
  one is another user's, or another WSL distribution's, on the same Docker. For that, each
  `./repo.sh sync`, `reset` and `rm`, and each new copy, starts a small container that says
  so, and takes about a second longer. See `docs/container-copies.md`, *Repositories in
  Docker volumes*. Cases `665-copies-in-volumes` and `666-claims-of-two-homes`.
  Before you switch copies on, push what a container has left in the repo volume: a copy
  has only what is on the server.
- **On a Mac with Docker Desktop, a container now checks its mounts at the start.** It
  already does so on Linux, on Windows with WSL, and on a Mac with Colima: if another
  container puts a different folder in the place of one while a container starts, that
  one does not start. The check goes by two numbers, that of the disk and that of the
  folder, and with Docker Desktop on a Mac the first one is not the same in the
  container. There the check now goes by the number of the folder and by the time when
  it, or something in it, was last changed. If your folder is on another disk than your
  home folder, only the time counts. Then the container notices a folder in which the
  other one cannot write, such as your `~/.ssh`, but not always another one in which it
  can. This was tried with Docker Desktop 4.103.0, but not with its *Synchronized file
  shares*. If that time does not arrive either, a launch prints a `NOTE:` and goes on, as
  before. If launches are refused although no other container runs, see
  `docs/troubleshooting.md`: `SANDBOX_MOUNT_TIME_CHECK=off` in `sandbox.local.env` leaves
  this check out. Case `460-launcher-mount-verified` covers it. The next `./runme.sh`
  rebuilds the image first.
- **On a Mac, git's settings are locked in your own folders while a container has
  them.** On a Mac, an agent could get at `.git/config` although it is read-only in the
  container. The launcher put the file back when the container had ended, but until then
  git on your computer followed what the agent wrote, and such settings can start
  programs. With the lock, no container can change the file. You
  cannot either: until the container has ended, `git config` fails in this folder,
  `git push -u` does not remember the branch, and `git branch -d` leaves the settings
  of the branch behind. Commit, fetch, push, switch, merge and stash work. A `NOTE:` at
  each launch says so. If you do not want the lock, write `SANDBOX_GIT_LOCK=off` into
  `sandbox.local.env`. If a launch is killed, the next one takes its locks off. Linux
  has no such lock, and nothing changes there. Run `./sync-to-projects.sh` to have it. See `docs/security.md`, *Git on your machine,
  while a container runs*, and `docs/troubleshooting.md`. Case `467-mac-git-lock`
  covers it, on a Mac.
- **`./claude-permission-fix.sh` shows which container groups have the permission fix,
  and applies or revokes it.** Claude Code asks for permission in a container even with
  `--dangerously-skip-permissions`, and the documented workaround is a hook in a group's
  settings, until now put in by hand. `status` lists the groups, `apply <group>` puts
  the hook in, and `revoke <group>` takes it out. Nothing else in the settings changes,
  and a hook that you put in from the documentation is found as well. It needs `jq` on
  the host. A launch that makes a new group as a copy of one with the fix now says so in
  a `NOTE:`. Run `./sync-to-projects.sh` to have both in your projects. See
  `docs/troubleshooting.md`.
- **`project-init.sh` asks where the container files go: into a folder of their own,
  or into the project.** Until now, `.ai-containers` always went into the project. Now
  the first choice is a folder beside it, for example `~/dev/workspace/bookstore` for
  `~/dev/bookstore`. Containers work in the project as before, but do not see that
  folder, your repository stays free of these files, and no branch can change what
  starts on your machine. Until now this took a second folder and a line
  `SANDBOX_WORKDIR=` by hand. `--separate`, `--separate=<folder>` and `--in-project`
  answer the question. A script that runs `project-init.sh` without a terminal is not
  asked, and gets what it got before. Your projects stay where they are. See
  `docs/multiple-projects.md`. Case `475-separate-folder-no-launcher` covers it.
- **A launch says once when settings changed that can come from git**, for example
  `SETTINGS: SANDBOX_MODE was restricted at your last start, and is open now
  (sandbox.env)`. If a team shares `sandbox.env`, `sandbox.conf` or the allowlists, a
  branch can change them, and until now the next start took that without a word. It
  also says when `sandbox.local.env` is another than at the last start, without saying
  what is in it: that file is yours, but a branch can bring one. The launch goes on.
  Run `./sync-to-projects.sh` to have it. See `docs/security.md`.
- **You can choose what git keeps of the container files in a project**: nothing, the
  settings, or everything. Until now it was nothing, or, by hand, all of some 90 files,
  with a commit after each sync. With "the settings", git has `sandbox.env` and
  `sandbox.conf`, and your own allowlists if you say so. A colleague clones the project
  and runs `./project-init.sh <clone>`, which adds the scripts and asks nothing.
  `project-init.sh` asks when it puts the files into a repository; `--git=` and
  `--allowlists` answer that, and `./project.sh git <project>` shows and changes it
  later. `sandbox.local.env` and `container.env` stay out of git in each of these
  forms. Projects that you have now are not changed. See `docs/multiple-projects.md`.
- **`./project.sh mv` can move the container files out of a project that containers go
  on working in**: `./project.sh mv ~/dev/bookstore ~/dev/workspace/bookstore`, and
  Enter at the question, or `--keep-workdir`. Until now, containers worked in the new
  folder afterwards, with the project mounted beside it, and the two could not have one
  name. That is still there, as the second answer, as `--mount-old`, and with `--yes`
  alone. Container files that lie in a folder of their own can now be moved too, also
  back into the project. The sets of copies come along.
- **`container.local.env` holds your own values for the container, such as a token.**
  Until now there was only `container.env`. A team can share that file in git, for
  example for the names of its databases, and a token that somebody added to it was one
  `git commit -a` away from everybody. The new file lies beside it, has the same form,
  wins if a name is in both, and git ignores it. If `container.env` has only the name,
  without `=`, the value comes from there. A sync also says if git has a `container.env`
  that holds something that looks like a token: the name of the variable, never the
  value. Run `./sync-to-projects.sh` to have both. See `docs/configuration.md`. Case
  `325-container-local-env` covers the file with a real container.
- **`poppler-utils=ON | OFF` installs the tools that read PDFs**: Ubuntu's
  `pdftotext`, `pdfinfo`, `pdftoppm` and `pdfimages`. It is off by default. Turn it
  on for Shipwright's `/brd-build` with a customer's PDFs, or for a library such as
  pdf2image: nothing in a running container can install them. Chinese, Japanese and
  Korean text is read too, also where a PDF does not carry its font. After the sync,
  set it in the project's `sandbox.conf` and run `./build.sh`. It takes at most about
  40 MB of image and needs no network. See `docs/components/media-tools.md`. Case
  `840-media-tools-run` covers it, with mutations 843 and 844.

### Changed

- **The ignore file in `.ai-containers` also covers `*.local.*`**, so that a copy such as
  `sandbox.local.env.bak` does not get into git. A sync adds the line. If your project
  keeps `.ai-containers` in git, that is a change to commit.
- **`sandbox.local.env`, `container.env` and `container.local.env` do not get into an
  image.** They are in `.dockerignore` now. The `Dockerfile` here never copied them, so
  this concerns you only if you changed it. A line such as `COPY . /x/` leaves them out
  from now on. With `COPY container.env /x/` the build fails: take that line out, since a
  launch gives the container what is in `container.env` anyway.
- **`container.env` has to be a file in `.ai-containers`,** of at most 1 MiB. A link in its
  place is named in a `WARNING:` and not read. To use a file from another place, name it
  by `SANDBOX_ENV_FILE` in `sandbox.local.env`; the size counts for that one too. And if the
  file cannot be read, the launch says so and goes on without it. Until now it ended there.
- **A launch no longer passes over words behind the working directory in
  silence.** `./sandbox.sh restricted .. extra` used to ignore `extra` without a
  word; it is still ignored, and a `WARNING:` names it. A word there that begins
  with a dash of any kind stops the launch as an `unknown option`, since a
  mistyped `--copy` would decide which folders an agent writes to; so does any
  other word where the launch is to work in copies. `--help` and `--version`
  answer in any place. If your own launcher hands such a word on, take it out.
- **Claude Code gets room for twice as many skills in a container:
  `SLASH_COMMAND_TOOL_CHAR_BUDGET` is 80000 by default, no longer 40000.** Past
  that number Claude Code cuts skill descriptions or leaves them out, and Claude
  then misses the skill that fits. At 40,000, one measured set of plugins lost
  70 of its 148 descriptions. You pay only for what is listed. A new container
  gets it once the project is synced (`./sync-to-projects.sh`), with no rebuild;
  a value you export on the host still wins, so if yours is 40000, raise it.
- **The Java and Ruby versions given as examples are the ones with November's
  security fixes.** `sandbox.conf`, the documentation and the hint that a migrated
  `openjdk=` gets named Java 21.0.11, 25.0.2 and 25.0.3, which SDKMAN no longer lists.
  They are older than the fix of a remote code execution flaw (CVE-2026-114938), which
  concerns x86-64 processors with AVX-512, and not ARM. And they named Ruby 3.4.5,
  3.3.6 and 3.3.0, which lack the security fixes of 2026-11-18. They name Java 25.0.5.1
  now, as SDKMAN writes it (`25.0.5.1+2` for Temurin, `25.6.5.1` for GraalVM
  Community), and Ruby 3.4.13 and 3.3.14. The `native` integration variant installs
  those two Rubies as well. SDKMAN has some versions for one kind of processor only:
  `21.0.13.1+2` and `17.0.21.1+2` were there for x86-64, and not for a Mac with Apple
  Silicon. A sync does not change a version that a project has set: if yours names an
  older one, change it in the project's `sandbox.conf`, and the next `./runme.sh`
  installs the new one. A group that has a default Ruby keeps it: run
  `rvm --default use 3.4.13` in a container, and the next launch links it for every
  shell.

### Fixed

- **The version of an engine no longer depends on the size of your checkout.** It ends in
  a commit's id, and git made that shorter or longer by how much a checkout holds: the same
  engine was `v0.14.0-807-gdb3a204` on one machine and `v0.14.0-807-gdb3a2042` on
  another. So a project that keeps `.ai-containers/` in git showed a change in
  `engine-version` after a sync, though nothing was new. The id has 12 characters now,
  whatever `core.abbrev` says. The rest is git's as before: a clone without the tags, or
  without the history, still says less. The next sync writes the longer form once.
- **On Linux with SELinux (openSUSE, Fedora), `:rwcopy` works for a repository that you
  added from a folder.** With `REPO_BACKEND=volume`, `./repo.sh add <name> <folder>` took the
  SELinux labels of your files into the volume. The container that makes the working copy
  may not read files with such a label, so the launch ended with `Permission denied`. The
  labels stay out now. **If you have such a volume already,** a sync does not mend it: save
  what containers have left in it, then `./repo.sh rm <name>`, and add it again.
- **The integration tests leave nothing in `~/.ai-containers` any more.** Each run of
  `tests/integration/run.sh` added a line to `image-projects.conf` there, for the folder it
  ran in, and made a `project-id.key` where there was none. If you ran them before, lines of
  folders that are gone can be left: `./project.sh gc` lists them, asks, and removes them.
- **A `:rwcopy` working copy is no longer a mixture if `./repo.sh sync` runs while it is
  made.** The first launch with `REPOS="app:rwcopy"` fills the working copy from the repo
  volume, and `sync` or `reset` in another terminal could write to that volume meanwhile.
  Now the second one stops, and says who is at work. The same goes for `./repo.sh rm`.
- **A launch no longer prints what stands alone on a line of `container.env`.** Such a line
  is taken for a name, and a warning said which one. But a token pasted without `NAME=`, or
  the second line of a key, looks the same. Now the warning has only the number of the line.
  And the last line of a key can end in `=`, which makes a name of it: the names no longer
  stand in the arguments of `docker run`, where every user of the machine could read them.
- **`./project.sh mv` back into a project works.** After `mv` had moved the container
  files out, it refused to move them back: the project was still in `EXTRA_MOUNTS`, and
  would have been mounted twice. Now that entry goes, and the listing says so.
- **Running `project-init.sh` again keeps `SANDBOX_WORKDIR` if it names a folder.**
  It wrote `sandbox.local.env` anew without that line, so that the next container
  worked in the folder of the container files and not in the project. The old file was
  in the backup, `sandbox.local.env.pre-init`. This concerns only container files that
  you had put into a folder of their own by hand. The line is kept for a folder that is
  registered in `projects.conf`. For any other you are asked, because a repository that
  you cloned can bring such a file too.
- **`./project.sh rm` and `mv` see a running container also where the container
  files lie in a folder of their own.** If a container was started in `open` mode
  from such a folder, and the image was built again afterwards, neither found it.
  `rm --yes` then removed the scripts and settings under the running session. Your
  project was not touched. This concerns only setups in which `SANDBOX_WORKDIR` in
  `sandbox.local.env` names another folder. There is nothing to sync: update this
  repository.
- **A launch no longer writes into another repository when a container puts a link
  to it in the way.** This needs two containers: one that can write to a folder
  above a repository, and a second one that is launched with this repository. The
  agent in the first one could move the repository away and put a link to another
  repository of yours in its place, at the moment in which the second one starts or
  ends. At the start, Docker made two empty folders in the other repository,
  `.git/commondir` and `.git/config.worktree`, and git did not run there any more:
  `failed to read .git/commondir: Is a directory`. At the end, the launcher could
  write the settings of the first repository over those of the other one; it kept
  the old ones in `~/.ai-containers/.restored/`. The agent itself could not write
  there: the container was refused, except with Docker Desktop on a Mac, which
  cannot check that. Now a missing folder stops the launch, and the launcher writes
  only into the folder that it looked at. With Docker Desktop on Windows (WSL),
  Docker makes the folders all the same. There a `WARNING:` names them when the
  second container has ended, with the command that removes them, and a launch that
  finds them says how they came there. What stays open is in `docs/security.md`.
  This was so in every release so far. To have it, update this repository and run `./sync-to-projects.sh`. If git
  says the sentence above in one of your repositories, no container is running, and
  both are empty folders: `rmdir .git/commondir .git/config.worktree`.
- **A refused launch no longer prints a command that can start an agent's program,
  when the repository has a submodule with `worktrees` in its name.** A launch
  refuses a git directory with a file `commondir` that git did not write, and says
  how to put it right. For the git directory of such a submodule, for example
  `.git/modules/libs/worktrees/parser`, it took it for a linked worktree and gave
  you a command that writes `../..` into that file. git then takes the folder
  above for the repository, and an agent can have put settings there that name a
  program: it ran on your computer at the next `git status` in the submodule. By its
  place alone nobody can tell the two apart. So no command is printed there any more.
  The message says what it can be, how to look without running git, and that a fresh
  clone is the safe way. This was so since v0.11.0. To have it, update this
  repository and run `./sync-to-projects.sh`. If you typed such a command with
  `modules` and `worktrees` in its path, look at the `config` in the folder above.
- **`./repo.sh sync` and `reset` of a git repository run their own script, also when
  another folder has taken the place of yours.** They hand a script to Docker, which
  runs it with your `~/.ssh` and with the network. Docker looks at the path later than
  `repo.sh`. If a container that can write to the folder above puts a link there, the
  script of another folder could run. With Docker Desktop that is so until it is
  restarted, also after the link is gone. Now `repo.sh` makes a copy of its script
  first and hands Docker that. This was so for `reset` since v0.7.0, and for `sync`
  since v0.11.0. To have it, update this repository and run `./sync-to-projects.sh`.
- **A launch runs no script of another folder that has taken the place of yours.** At
  each launch, `sandbox.sh` checks if your image is still up to date, and for that it
  loaded `build.sh` by its path, some time after its own start. If a container that can
  write to the folder above your `.ai-containers` puts another folder there at that
  moment, a script in it would run on your computer. The same was true for the script
  that container copies need. Now a launch, and a build, stay with the folder that they
  started from. If there is another one at its path, they end and say it. The check of
  the image was so in every release since v0.6.0. To have it, update this repository
  and run `./sync-to-projects.sh`.
- **A launch goes by your own `sandbox.conf` and `tools.d`, also when another folder
  takes the place of yours for a moment.** Until its `docker run`, `sandbox.sh` read
  `sandbox.conf` and the descriptions in `tools.d` by their path. Such a description
  can name folders of your home folder, which the launch copies for the container.
  If a container that can write to the folder above your `.ai-containers` put
  another folder there at the right moment, and took it away again, its files said
  which. Now a launch reads both once, at its start, out of the folder that it
  started from. If one of these files cannot be copied, as on a full disk, the
  launch ends and says it. This was so since v0.6.0. To have it, update this
  repository and run `./sync-to-projects.sh`. *Did a container of yours have write
  access to such a folder?* Then look into your groups, `~/.ai-containers/<group>/`,
  for a folder that you did not expect there.
- **A container no longer gets the whole folder for temporary files to write to.**
  With `EXTRA_MOUNTS=/tmp`, or a working directory that holds `/tmp`, an agent could
  change what other programs keep there. The scripts of this repository keep files
  there too, for a moment or for as long as a container runs, and use them again on
  your computer: so an agent could have had something run there. A launch refuses
  that now, and says so. `/tmp:ro` works as before, and so does a folder in it, such
  as `EXTRA_MOUNTS=/tmp/my-files`. On a Mac this is about the folder that `TMPDIR`
  names. This was so in every release so far. To have it, update this repository and
  run `./sync-to-projects.sh`.
- **`./build.sh` builds from your own files, also when another folder has taken the
  place of yours.** It handed Docker the path of your `.ai-containers`, and Docker
  reads what is there a moment later. If a container that can write to the folder
  above puts a link there at that moment, the image could be built from other files,
  and a build can use the network and your `GITHUB_TOKEN`, if you have set one. Now
  `build.sh` copies what the build takes out of your folder first, and builds from
  that copy. Your images are not built anew by this, since Docker takes all steps
  from its cache. A build now needs a temporary folder: in `TMPDIR` or `/tmp`, or in
  your home folder if your Docker is a snap. And it ends with a message if a file
  that the `Dockerfile` copies is a link, or lies behind one. This was so in every
  release so far. To have it, update this repository and run
  `./sync-to-projects.sh`.
- **The small helper image is built from your own file, also when another folder has
  taken the place of yours.** `repo.sh` and container copies use an image called
  `ai-containers-seed`, and build it when it is missing. If a container that can write
  to the folder above your `.ai-containers` puts a link there at that moment, the
  image could be built from a file of its own. That image stays, and all your projects
  use it, also with your `~/.ssh`. Now the file is taken out of your folder first.
  This was so in every release so far. To have it, update this repository and run
  `./sync-to-projects.sh`. An image that you have already cannot be told from a good
  one. If such a container has run on your computer, make it anew:
  `docker image rm ai-containers-seed`. The next use builds it.
- **`./repo.sh sync` and `reset` no longer follow a link that was put in the place of
  a repository's folder.** This is about repositories that `./repo.sh add` copied from
  a folder of yours into a volume, which is what it does on a Mac. `add` notes the
  folder. If a container that can write above it moved the folder away and put a link
  to another one there, the next `sync` copied that one into the volume, whatever it
  was, and the containers got it. Now nothing is copied then, and the message says
  what stands in the way; with `--all`, the other repositories are synced all the same.
  Right before the copying, the folder that Docker shows is compared once more: by its
  number, or on a Mac with Colima by when it was made, to the nanosecond. Case
  `641-sync-knows-the-folder` covers it, tried on a Mac with Colima and with Docker
  Desktop. If your Docker passes on neither, and another folder takes the place while
  `sync` copies, the volume is removed, with a message, and the next `sync` makes it new.
  This was so in every release so far. To have it, update this repository and run
  `./sync-to-projects.sh`. *Did a container of yours have write access to a folder above
  such a repository?* Then look at what is in its volume, or make it new with
  `./repo.sh rm <name>` and `./repo.sh add <name> <path>`. If you moved such a folder
  yourself and left a link there, `sync` stops too: add the repository again, with the
  new path. The same if you added it on a Mac before macOS 12.3 by a path with a link in it.
- **A project folder with a line break in its name is refused.** `project-init.sh` and
  `./project.sh mv` wrote it into `projects.conf` as two lines, so neither was the
  project, and no other command found it. The same for a name that ends in a
  carriage return. Now both say it before they change anything. To have it, update
  this repository.
- **On Windows with Docker Desktop, launches no longer get slower during the day.**
  While Docker Desktop runs, it keeps an entry in WSL's list of mounts for each
  folder that a container was given, also once the container is gone. The launcher
  read this list in a way that takes much longer the longer the list is: with 5,000
  entries, 49 seconds at each launch, before anything was said. Now it is half a
  second. So since v0.12.0, and on every Linux with that many mounts. To have it,
  update this repository and run `./sync-to-projects.sh`; it holds from the next
  launch, with no build of its own.
- **With Colima, a launch says so when a folder is not shared with Colima's
  machine.** The container got an empty folder in its place, without a word. Such a
  launch is refused now, and the message names the folder and how to share it.
- **Building an image no longer runs git in your project's repository.** `docker
  build` notes in each image which commit it was built from, and starts git for
  that, on your computer and with all settings of the repository. `./runme.sh`
  builds first, before the launch looks at any of them. So in a project that was in
  no git repository, a session could make one whose settings had the next
  `./runme.sh` start a program as you, outside the container; and one file in any
  project could keep the build waiting for good. So in every release so far, with a
  Docker that builds with buildx 0.10 or newer. Nothing here read that note; if you
  set `BUILDX_GIT_INFO` or `BUILDX_GIT_LABELS` yourself, these builds no longer go by
  it. To have it, update this repository, run `./sync-to-projects.sh`, and then
  `./build.sh` in each project (`./runme.sh` does it first): that build is covered
  already. What the image installs is the same, so it comes from cache; without it a
  launch warns that the image is older. Look once whether a project has a `.git` that
  you did not make. If so, run no git in there, and move it out of the project before
  the next `./runme.sh`.
- **The check of repositories after a session no longer misses a setting that stands
  behind a damaged one.** It names each repository that a session made whose
  settings have git on your computer run a program, and a launch names those of a
  repository that it protects for the first time. Some damaged settings hid the one
  behind them, and then nothing was said of it. So since v0.10.0 at a launch, and
  since v0.11.0, which brought that check, after a session; on a computer with bash
  5.1 or 5.2, as Ubuntu 22.04 and 24.04 have them, in a UTF-8 language. The same in
  four other places where a launch reads what a repository holds. To have it, update
  and sync as for the entry above; it holds from the next launch, with no build of
  its own.
- **`repo.sh sync` and `reset` no longer miss a branch behind one whose name ends in
  half a letter**, as an old Latin-1 name does. The list before the question did not
  name it, and a sync did not stop for commits of it that are on no remote, so they
  could be lost. So since v0.11.0, and only where the seed image is an old one:
  `repo.sh` makes that image once, and one made up to v0.10.7 has a bash that reads
  so. Update and sync as above; the image can stay as it is. To see whether yours is
  that old: `docker run --rm --entrypoint bash ai-containers-seed --version` says 5.2.
- **A link that a session leaves in `.git` is named.** git on your machine writes
  some files in there by their names, `FETCH_HEAD` at each fetch and pull among
  them. Where an agent had put a link in the place of one, git emptied the file
  that the link led to, a file of yours outside the project, and wrote into it,
  the names of the server's branches for one. This was so in every version, and
  nothing was said. Now a launch names such links when the container has ended,
  with where they lead and a command that lists them all; what is there before a
  session it names once. `git-new-workdir` and `repo` make such links on purpose,
  and those are all right. Where file names tell capital and small letters apart,
  as on Linux, a link cannot take the place of a project's `.git/FETCH_HEAD` at all
  while a container runs. *What to do:* run `./sync-to-projects.sh`; the next launch says
  what is there. If it names a link that is not yours, run no git there before
  you have removed it.
- **What an agent writes into git's settings after your own git has changed them is
  named.** A container has `.git/config` and `.git/hooks` read-only. But when you
  ran `git config` or `git push -u` on your machine while it was running, or a
  program there made the hooks folder anew, git put a new file in the place of the
  old one, and the protection ended with the old one: from then on the agent could
  write settings that start programs on your machine. So since v0.10.0, and on Linux
  nothing was said. The protection still ends then, since it is of a file and not of
  a name. But when the container has ended, a launch names each setting and each hook
  that makes git run a program and was not there at launch, and each setting that
  sends your fetch or push to another address. On a Mac it puts the settings back, as
  it did since v0.11.0, and now says what they would have done.
  *What to do:* change git's settings on your machine while no container has the
  folder.
- **On a Mac a launch no longer ends in silence where a `.git` folder became a file
  while the container ran**, as `git submodule absorbgitdirs` makes one. It ended with
  status 1, and none of the checks after a session was made. So since v0.11.0.
- **The warning about repositories that a session made said that the next launch
  protects them.** It keeps containers from changing them further, but takes nothing
  out of them. The warning says so now, and how to look at them.
- **The commands that a launch prints for you to look at a repository's settings
  start no git.** Typed inside that repository, git went by the very settings you
  were to check, the program that shows long output among them. They are `cat -v
  <file>` now, and the one that removes a setting has git know of no repository. So
  since v0.10.0. `./sync-to-projects.sh` and `./repo.sh reset`, which print a `git
  add` and a `git reset` for your own repository, now say what to read first where
  an agent can have written to it.
- **A launch no longer waits for good on a Mac without `timeout`.** It reads the
  files in `.git` that an agent can write with a time limit, but only where that
  program is installed: macOS has it since version 27, and Homebrew's coreutils
  bring it. Perl, which every Mac has, keeps the time now where it is missing. So
  since v0.11.0, and in `extract-discovery.sh` since v0.12.0.
- **The scripts look for programs in whole paths alone.** With an empty entry in
  your `PATH`, or one such as `.`, a script that you started in a project's folder
  took programs from there that your system does not have, such as `gtimeout` or
  `greadlink`. An agent can put them there. So since v0.3.0. Such entries are passed
  over now.
- **A launch, a sync and `--version` start git in `/`, no longer in the project's
  folder.** A version manager that stands in for git, such as asdf or mise, reads in
  the folder it is started in, and in those above, which git to run. `gh`, which
  `runme.sh` asks for a token, is still started in `.ai-containers`.
- **With Turkish as the language on Linux, every setting counts.** In
  `sandbox.env` and `sandbox.local.env`, a launch passed over each line whose name
  has an `I` in it, such as `PREVIEW_PORTS` or `SELF_HEALING_ENABLED`, and did not
  say so. A sync did not add new keys with an `i`, such as `heroku-cli`, to a
  project's `sandbox.conf`. And a repository, a group, an image name or a PHP
  extension with an `i` was refused. This concerns you if the language of your Linux
  machine is Turkish (`tr_TR`); macOS is not affected. So since v0.6.0, and for the
  names of repositories since v0.3.0. A setting that had no effect until now has one
  at the next launch: look through both files once.
- **With Turkish as the language on Linux, a launch finds a `.git` that is written
  `.GIT`.** Where the disk ignores case, git takes the one for the other, and a
  launch protects both. In Turkish the small letter for `I` is not `i`, so a launch
  passed over a file `.GIT`, and a folder `.GIT` whose `HEAD` an agent had moved
  away, and the agent could go on writing in them. This concerns you only with
  Turkish as above and a disk that ignores case. So since v0.11.0.
- **The checks that this project's maintainers run no longer start programs that the
  settings of the checkout name**, and end after 30 seconds: `verify-on-host.sh`,
  `changelog-coverage.sh`, `check-sandbox-version.sh` and `release-title.sh`. They
  fetch nothing any more, so in a clone that does not have every file
  `check-sandbox-version.sh` refuses, and `changelog-coverage.sh` lists a merge that
  it cannot look into, and says so.
- **A script that gets no temporary file stops, also where `mktemp` says that all is
  well.** It could end without an error and name no file, and the empty name was
  taken for one. Then a sync could empty a project's `sandbox.conf`, or take away its
  record of the engine's version; a launch could pass its check for files with a
  second name, which an agent can write through, without having looked; and
  `verify-on-host.sh` could call a phase passed of which a part had not run. These, and
  the places like them, now stop or say so, as for a `mktemp` that fails. And a
  database server that is not started for that reason is named. To have it, update
  this repository and run `./sync-to-projects.sh`.
- **`./project.sh mv` says why it stops where no temporary folder can be made**, for
  example on a full disk. It ended with no reason of its own. `rm` and `gc` say it
  too, where they cannot look at a set of copies for that. Nothing is changed or
  removed then, as before.

## v0.14.0 — 2026-12-24

A new key for Heroku's command-line tool, off by default, and a fix for syncs that
hung now and then on macOS.

**Upgrading an existing project:** run `./sync-to-projects.sh`, which adds
`heroku-cli=OFF` to its `sandbox.conf`. Nothing else changes for a project that
leaves it off. Its next `./build.sh` (`./runme.sh` does it first) takes most of
the image from cache, but downloads Kiro, `dtctl`, `dtmgd`, `acli` and `glab`
again where they are enabled, so one without a pinned version may be newer than
before.

### Added

- **`heroku-cli=ON | x.y.z | OFF` installs Heroku's CLI.** Apps, logs, config,
  databases and deploys from the container. The key allowlists Heroku's hosts by
  itself. Log in once per container group with `heroku login`, which prints an
  address to open in your own browser, or set `HEROKU_API_KEY` in your shell or a
  project's `sandbox.local.env`: it is passed only to projects that have the key
  on, can be limited to reading, and leaves the group's login out of that
  container. `git push` deploys with either.
  `docs/components/heroku-cli.md` covers both, and what they let an agent do. Case
  `855-heroku-cli-runs` runs it in restricted mode, demonstrated failing by
  mutations 855 to 860.

### Fixed

- **A sync, `project-init.sh` or `--version` no longer hangs now and then on
  macOS.** Each asks git for the engine's version with a time limit, but the limit
  did not cover the moment the two ends of a pipe were opened, where macOS can
  leave one side waiting for good. A sync stopped by it is safe to run again.
- **The GitLab CLI page says which `GITLAB_TOKEN` is used when one is empty.** An
  empty one in your shell hides the one in `sandbox.local.env`; the page said the
  first place with a value wins.

## v0.13.0 — 2026-12-24

Two security fixes, for the tokens and the `container.env` values other users of
the machine could read in its process list, and a new key for GitLab's
command-line tool, off by default.

**Upgrading an existing project:** run `./sync-to-projects.sh`. The token fix is
in the launcher, so it holds from the next launch. Then run `./build.sh` in the
project (`./runme.sh` does it first), which brings the `container.env` fix: most
of the image comes from cache, and `dtctl`, `dtmgd` and `acli`, where enabled, are
downloaded again, so one without a pinned version may be newer than before.

### Added

- **`gitlab-cli=ON | x.y.z | OFF` installs `glab`, GitLab's command-line tool.**
  It is to GitLab what `gh` is to GitHub: merge requests, issues, pipelines and
  the API. The key allowlists GitLab.com by itself. Log in once per container
  group, or set `GITLAB_TOKEN` (and `GITLAB_HOST` for a self-managed GitLab) in
  your shell or a project's `sandbox.local.env`: both are passed into the
  container, only for projects that have the key on. Each repository needs two
  `git config` lines on the host first, because glab wants to write
  `.git/config`, which is read-only in the container.
  `docs/components/gitlab-cli.md` covers that, logging in, the variables and
  who can read them, and pushing over HTTPS. Case `850-gitlab-cli-runs` runs it
  in restricted mode, demonstrated failing by mutations 850 to 853.
- **`latest_url=` in a `tools.d/` descriptor.** For a vendor whose download names
  hold the version and which has no fixed "latest" file: an address that
  redirects to one ending in the newest version. `ON` asks it first; a pin does
  not. A pin for `install=url` may now be written with the tag's `v`.

### Fixed

- **Your tokens no longer show in the machine's process list.** The launcher
  gave `docker run` the values of `GITHUB_PERSONAL_ACCESS_TOKEN` and
  `COPILOT_GITHUB_TOKEN` as arguments, which every user of the machine could read
  with `ps` while the container ran. They go in by name now. On a machine you
  share, replace a token you have passed to a container before.
- **The values of `container.env` no longer show there while a container starts.**
  Each start-up step was given them as arguments of a process that stays until the
  step ends, minutes for a first Ruby install, and on a Linux host every user of
  the machine reads those with `ps`. That matters for a secret passed in through
  `SANDBOX_ENV_PASSTHROUGH`. They go through a pipe now.
- **The Bitbucket and GitLab allowlist notes no longer say the image has no
  `git-lfs`.** `git-lfs=ON` has installed it since v0.12.0.

## v0.12.1 — 2026-12-23

One launcher fix, for Macs, and tests that now run there.

**Upgrading an existing project:** run `./sync-to-projects.sh`, then `./build.sh`
in the project (`./runme.sh` does it first). What the image installs is the same,
so the build comes from cache; without it a launch warns that the image is older.

### Fixed

- **On a Mac, a byte that is no UTF-8 in a vault's plugin list no longer hides
  the plugins' names.** The launcher reads `community-plugins.json` through
  `tr`, which on macOS stops at such a byte, so it said the file "changed while
  it was read" and named no plugin, at every launch. An agent that could write
  the file could plant one. It reads the file in the C locale now.
- **Six launcher checks work on a Mac** (tests only): `G293`, `G336`, `G342`,
  `G344` and two of `T98` failed there on what only Linux has, and `T97`, about
  a share only a Linux kernel makes, is not run there.
- **Integration cases 820 and 825 run from a Mac.** macOS's `tar` writes
  extended attributes, the container's warned about each, and the cases read
  the warning as the directory they had copied the fixture to. They pass
  `--no-xattrs`, which GNU tar takes too.
- **Six tests run where the engine is in `base/`**, as in mgd-ai-containers:
  `test-android-sdk-reconcile.sh`, `test-android-sdk.sh`, `test-git-lfs.sh`,
  `test-media-tools.sh`, `test-php.sh` and `test-project-init-wizard.sh` took
  the repository root for the engine, as three did before #412.

## v0.12.0 — 2026-12-23

New `sandbox.conf` keys, all off by default. For the image: PHP with Composer,
ffmpeg and tesseract, and Git LFS. For a group: the Android SDK, installed at its
first start. For restricted mode: Bitbucket, GitLab, Figma, Google Fonts and
Expo. And what an agent keeps in `~/.cache`, `/var/tmp` and `~/.local/state` now
survives a restart.

**Upgrading an existing project:** run `./sync-to-projects.sh`, then `./build.sh`
in the project. A group's first launch copies its old `.cache` folder into a new
Docker volume and prints the command that removes the old one. A project that
reached Bitbucket only because `ruby=` was set now needs `bitbucket=ON`.

### Added

- **`git-lfs=ON | OFF` installs Git LFS in the image.** Git in the container
  had no LFS filter, so a checkout there wrote each LFS-tracked file's pointer
  instead of the file, even when the file was already downloaded in
  `.git/lfs`: an agent found the 361 design images of a specification to be
  three lines of text each. `git-lfs=ON` installs Ubuntu's git-lfs with its
  filter in the image's `/etc/gitconfig`, so checkouts write the files and
  commits store pointers, in repositories the launcher protects too. GitHub
  and gitlab.com need no allowlist change; a self-hosted LFS server goes in
  `custom.txt`. The image caps git-lfs's connection timeout (5 s) and retries
  (2): with git-lfs's own, a checkout whose LFS server the firewall blocked
  was still waiting after 12 minutes, with these it fails in 92 s;
  self-healing needs about 2 s of one attempt. `docs/components/git-lfs.md`
  covers pointers already in a working tree (`git lfs checkout`), pushing from
  a protected repository, raising the limits, and a host `~/.gitconfig` that
  sets the LFS filter. Case `845-git-lfs-protected-repo` runs it, demonstrated
  failing by mutations 845 to 847.
- **`bitbucket=ON | OFF` and `gitlab=ON | OFF` allowlist Bitbucket Cloud and
  GitLab.com in restricted mode.** GitHub has always been allowed; a project
  hosted on either of the others had its `git clone`, `fetch` and `push`
  blocked. `bitbucket=ON` allows `bitbucket.org`, `api.bitbucket.org`,
  `ssh.bitbucket.org` (where Bitbucket moved git over SSH on 2026-12-10) and
  `altssh.bitbucket.org` (SSH on port 443); `gitlab=ON` allows `gitlab.com`,
  which also serves GitLab's API and package registries, and
  `altssh.gitlab.com`. Each installs nothing and needs a rebuild. Bitbucket's
  Downloads and LFS objects, which live on shared Amazon S3 front ends, and
  GitLab's container registry are not included;
  `docs/components/bitbucket-gitlab.md` says why and how to add them. Case
  `095-bitbucket-gitlab-reachable` probes every host in the nightly run, SSH
  host keys checked against the ones the vendors publish (issue #475).
- **The container's identity reaches the AI workflow plugins' status line:
  `AI_CONTAINER_NAME`, `AI_CONTAINER_VERSION` and `AI_MACHINE_NAME`.** The launcher
  passes the container's `--name`, the engine version `--version` reports, and this
  machine's name (`AI_MACHINE_NAME` from `sandbox.local.env` or the shell, else the
  short hostname). A `container.env` line for any of the three is refused.
- **Figma: `figma=ON | OFF`.** Allowlists Figma's remote MCP server
  (`mcp.figma.com`), its OAuth sign-in (`api.figma.com`) and the download links
  it gives for a frame's images and icons (`www.figma.com`), so an agent in
  restricted mode can read and write designs and fetch their assets; installs
  nothing. The server edits files and uploads images, so turning the key on
  opens a way out through Figma, as the docs say.
  The docs say how to register the server once per group and how to finish the
  sign-in from a container, whose `localhost` callback the host's browser
  cannot reach. See `docs/components/figma.md`.
- **Google Fonts: `google-fonts=ON | OFF`.** Allowlists `fonts.googleapis.com`
  and `fonts.gstatic.com` for builds that download the fonts a site uses;
  installs nothing. In restricted mode a Next.js build using `next/font/google`
  failed without them, and a Next.js 12 build putting a linked font's stylesheet
  into its pages skipped it (measured). The addresses both names resolve to
  also serve Cloud Storage, as the docs say. See
  `docs/components/google-fonts.md`.
- **Android builds: `android-sdk=ON | OFF`, `android-sdk-packages=` and
  `expo=ON | OFF`.** `android-sdk=ON` (with a JDK key) installs an Android SDK
  at the first start of a group into its Docker volume
  `ai-containers-android-sdk-<group>`, mounted at `~/Android/Sdk` with
  `ANDROID_HOME` set: Google's command-line tools at a pinned revision checked
  against a pinned SHA-256, the licences and platform-tools (about 190 MB, 20
  seconds); the Android Gradle Plugin installs the platform, build-tools, NDK
  and CMake a project pins on its first build. `sdkmanager`, `android` and
  `adb` resolve in any shell. `expo=ON` allowlists what the Expo CLI reaches
  without a login, and JitPack, which the Gradle files `npx expo prebuild`
  generates list (no EAS: Expo accounts stay on the host). Measured on an Expo
  SDK 54 app in restricted mode: `./gradlew assembleDebug` built its APK at 16
  GB (8 GB was OOM-killed), so a launch under 16 GB says so; and on an Expo SDK
  58 app, `npx expo prebuild` included, from a cold group. x86-64 hosts only;
  elsewhere the build and the launch warn and go on without it. See
  `docs/components/android-sdk.md` and `docs/components/expo.md`.
- **ffmpeg and tesseract: `ffmpeg=`, `tesseract=` and `tesseract-languages=`.**
  Ubuntu 24.04's ffmpeg 6.1 (`ffmpeg`, `ffprobe`) and tesseract 5.3 (English
  and orientation detection), baked into the image when on, for code that
  shells out to them (pydub, pytesseract). `tesseract-languages=deu,lat`
  adds language packs by tesseract's codes, each checked by name at build time.
  A project that never sets the keys builds exactly as before. ffmpeg costs
  about 410 MB of image, tesseract about 30 MB. See
  `docs/components/media-tools.md`.

- **PHP and Composer: `php=ON | <series> | OFF` and `php-extensions=`.** `ON`
  bakes Ubuntu 24.04's PHP 8.3; a series (`php=8.4`) comes from
  packages.sury.org, its key pinned by fingerprint and trusted for PHP packages
  only, during the build only. Either way the image gets the CLI with the
  extensions a Laravel app needs (mbstring, xml, curl, zip, intl, bcmath, gd,
  pdo_mysql, pdo_pgsql, sqlite3, readline, opcache, redis, pcov), any extras
  `php-extensions=` names (`http`, `xdebug`, `imagick`, …; Xdebug installed off),
  and Composer's latest stable, checked against its published SHA-256. Packagist
  is allowlisted while `php` is on, and Composer's cache is the group's
  `~/.cache/composer`, so `composer install` works in restricted mode and
  downloads a package once per group; a Laravel app's cold install needed no
  GitHub token (measured). About 50 MB of image. See `docs/components/php.md`.

- **What an agent keeps in `/var/tmp`, `~/.cache` and `~/.local/state` survives a
  restart.** Containers run with `--rm`, so a folder an agent believed was kept,
  such as `~/.cache/<run>` or Claude Code's scratch folder under `/tmp`, was gone
  with the container; a long run lost its background agents' output that way.
  The group's `.local/state` is now mounted whole at `~/.local/state`, and
  `~/.cache` and `/var/tmp` are the group's Docker volumes
  `ai-containers-cache-<group>` and `ai-containers-vartmp-<group>`
  (`$REPO_VOLUME_PREFIX-cache-<group>` and `-vartmp-<group>` with that variable
  set), whatever `sandbox.conf` says. They are volumes on every platform, as
  `~/.rvm` is and for the same reason: GNU tar holds back a link whose target
  contains `..` behind a mode-000 placeholder that macOS file sharing cannot
  open, so on a folder shared from a Mac an archive such as a Node.js release
  tarball failed to unpack (measured on Colima, 2026-11-25). `~/.cache` is one
  for speed as well: a cache is thousands of small files, which macOS file
  sharing serves slowly (measured on Colima, 2026-11-26: a `uv pip install`
  8–9× faster on the volume). `~/.local/state` stays a folder of the group
  directory and keeps the tar limit on a Mac. The launch that makes a group's
  cache volume copies the group's old `.cache` folder into it once, as the
  agent's user, so qmd's index and Playwright's browsers are kept; the old
  folder is never changed or removed, and the launch prints the `rm -rf` for it.
  A group made `from:<group>` gets that group's qmd index out of its cache
  volume. Each launch works in a folder of its own,
  `/var/tmp/<YYMMDD-HHMMSS-pid>`, which the container's start-up makes and
  `TMPDIR` names for the agent's shell and what it starts (Claude Code, Codex,
  Gemini, Copilot, Python and `mktemp` follow it), so nothing is configured per
  agent. Root, the start-up steps and the database services never get it, a
  `TMPDIR` in `container.env` wins, and a shell whose folder the start-up could
  not make keeps `/tmp`. At each start, folders of stopped containers that
  nothing has changed for 30 days are removed, as the agent's user and only that
  user's, at most 50 per start from a listing read to 500; a folder kept for
  what it holds is checked again 30 days later. "Changed" is the change time
  (ctime), which unpacking or copying with old dates does not set back; it
  counts from the last change, not from the container's exit, so a container
  that ran for over 30 days without changing its folder can lose it at the first
  start after it exits. Nothing else in those three places is ever pruned.
  `/tmp` and anything made directly in the `/workspace` umbrella are still lost
  on restart. An existing project needs `./sync-to-projects.sh` and an image
  rebuild (`./build.sh`); until the rebuild, `TMPDIR` stays `/tmp` and nothing
  is pruned. A volume of the temp or cache volume's name without the label a
  launch puts on it (one a `docker run -v` of the name made before the group's
  first launch, say) refuses the launch, naming the `docker volume rm` that
  clears the way. For a while before this release, main mounted the group directory's
  `.var-tmp` folder at `/var/tmp` instead: a launch that finds one names it in a
  `NOTE:`, at every launch, with the command that copies it into the volume and
  the `rm -rf` that removes it, and never removes it itself. See
  `docs/groups.md`.

- **`group.sh` manages a group's temp and cache volumes beside its Ruby
  volume.** `list` shows the three (`TEMP VOLUME` and `CACHE VOLUME` beside
  `RVM VOLUME`), `rm` removes the group's directory and all three volumes, and
  `gc` collects this home's orphaned volumes of every kind, each judged as the
  Ruby volume always was: `rm` keeps another home's, `gc` takes it only with
  `--all`, and neither removes one a running container uses. A temp or cache
  volume is the group's only by its label: `list` shows one of the name without
  it as `not the group's`, and `rm` names it with its `docker volume rm` and
  leaves it. Emptying a group's cache is removing its cache volume while no
  container of the group runs.

- **`sync-to-projects.sh` names the synced files a project's git lacks**
  (feature-gaps review GAP-39). For a project that keeps the engine in git, a
  `NOTE:` counts the engine files its index does not record, with the
  `git add -f` that adds each by name. A `.ai-containers/` line in your
  global excludes file kept every new one out of `git status`, so a commit left
  them out and a clone could not build.
- **`group.sh list --sizes` shows each group directory's size** in a `GROUP DIR`
  column; where `du` cannot read all of the directory (a folder the agent made
  unreadable), the total of what it read, as `at least <size>`.
- **Case `086-trusted-nameserver-answer-heals` runs the trusted-answer
  self-healing of issue #464 against a real `tshark`** (feature-gaps review
  GAP-37). Until now only a fake one fed the parser, and every integration
  case ran where the daemon trusts no nameserver. The case mounts a
  `resolv.conf` naming its resolver: an answer for an allowlisted name is
  recorded, and after the resolver is gone and neither set holds the address,
  a dropped connection to it is healed. It passed at its first run: the feature
  works. Mutations `086-trusted-answer-pkttype-wrong` and
  `086-trusted-map-not-consulted` fail it. Case 530 gets the copy-as-root
  mutation its design named, `530-cache-copy-as-root`, which only Colima can
  see fail, and `530-cache-copied-by-root`, which fails it on Linux too
  (GAP-38).

### Changed

- **Ruby no longer allowlists Bitbucket.** `allowlist-domains.d/rvm.txt`
  listed `bitbucket.org` and `api.bitbucket.org` for rvm, which has left
  Bitbucket (both answer `410` for it), so every image with Ruby could reach
  anyone's Bitbucket repositories from restricted mode, for nothing. A project
  that fetches a gem from a Bitbucket repository, a Gemfile `git:` source for
  instance, now sets `bitbucket=ON` (above) and rebuilds (issues #474, #475).
- **An empty `git ls-files` in the test suite now says why.** Two places
  refused an empty listing without git's own error: `tests/test-bash-floor.sh`
  and the falsify tier's seed (`tests/falsify/run.sh: falsify_seed_tree()`). So
  the cause of the one seen under load in CI was never found. Each refusal now
  reports git's exit status, whether the directory was still there, how many
  files a second call lists, and the start of what git printed. A listing git
  cut off part-way, with some files printed, is refused too rather than used
  (feature-gaps review GAP-10).

- **On macOS `verify-on-host.sh` leaves the falsify mutation tier out unless
  `PHASES` names it.** Measured on a Mac on 2026-12-05, the tier's whole corpus
  took about 62 hours at one worker, and Phase 6 at its defaults ended red after
  about 15, a test's 175 s baseline over the 120 s clock. CI runs the whole
  corpus on every pull request and is the reference. On macOS an unset `PHASES`
  is now `4 5 7`, and a note names `PHASES=6 bash ./verify-on-host.sh`. Asked
  for, Phase 6 runs there at up to four workers, where it ran at one, with a
  300 s clock, and without the targets that run only inside a Linux
  container, which `tests/falsify/container-only.conf` names: about 12 hours
  for the targets of 2026-12-05, and more for those made targets since, which
  no Mac has timed. Linux is unchanged (feature-gaps review GAP-32).

- **`VAULT_PATH` and `SPECS_PATH` on a Windows drive are mounted read-only
  instead of refusing the launch.** From WSL, a vault or specs repository under
  `/mnt/<drive>` (or on an SMB share, or a share that ignores case where the
  kernel does not) that held a `.git` refused every launch, telling you to
  "mount it :ro", which these two variables cannot do. Windows reaches every
  name there by other names (another case, an 8.3 short name), so nothing
  mounted over `.git` or `.obsidian` keeps them from the agent. Such a pointer
  is now mounted read-only, with a `WARNING:`, whatever it holds, and nothing
  is made in it (bugs review LNCH-35). For one the agent can write, keep it on
  WSL's own filesystem.
- **A vault that is the working directory is not mounted a second time.**
  `VAULT_PATH` then points at the working directory (`/workspace/<folder>`), as
  `SPECS_PATH` and `DOCS_PATH` already did, and `/workspace/vault` is not
  there; before, a vault folder named `vault` launched this way was refused as
  a name clash. A qmd collection registered at `/workspace/vault` is not found
  in such a launch (bugs review LNCH-36).
- **The refusal for a mount on a Windows drive names the mount and a way out it
  has.** It said "Keep the project on a Linux filesystem, or mount it :ro" for
  every mount, and called a `.git` it holds in place "mounted read-only". It
  now says how the mount was made (the working directory, `EXTRA_MOUNTS`,
  `REPOS`, `DOCS_PATH`, …) and offers `:ro` only where that variable takes it
  (bugs review LNCH-35).
- **The nested `~/.cache/qmd`, `~/.cache/ms-playwright` and
  `~/.local/state/claude` mounts are gone**, replaced by the whole
  `~/.cache` volume and `~/.local/state` mount, which hold the same files at the
  same paths (a group's existing `.cache/qmd` and `.cache/ms-playwright` are
  copied into the volume by its first launch). The launch's walk for planted
  launchers does not enter the group's `.local/state` folder (the git scan
  already skipped group mounts). An image rebuild
  (`./build.sh`) and `./sync-to-projects.sh` are needed for an existing project.
- **CI's falsify tier runs `group.sh` in a shard of its own**, as it already
  does `repo-git-reset.sh`, `version.sh` and `project.sh`: the shard for every
  other target was cancelled at its 90-minute cap once `group.sh` had grown to
  219 mutants. It is two slices since: whole, that shard reached the cap itself
  (bugs review TST-80).
- **CI's falsify tier runs `repo-git-reset.sh` and the shard for every other
  target in two slices each** (`run.sh --slice`, as for `project.sh`). On a
  slow runner they had taken up to 86 and 87 minutes against their 90-minute
  cap, and each was cancelled at it once (bugs review TST-43).
- **`verify-on-host.sh` Phase 6 runs `project.sh` as CI does**, with
  `--select-oracles --stop-at-kill`, in a run of its own scored on its own;
  every other target still runs without them. Without the flags each of its
  1,175 mutants ran all four of its test files to the end. The target is the
  workflow's `FALSIFY_PROJECT_TARGET`; with no workflow beside `tests/`, or a
  name that is no active target, the corpus runs in one pass as before, and a
  `NOTE:` says why. The phase's time estimates are brought up to date: hours
  on Linux, two days or more on macOS (feature-gaps review GAP-32).
- **`sandbox-common.sh` is a falsify target** (feature-gaps review GAP-2). Its
  oracle is 29 of the about 65 tests that reach it, a set measured to kill
  what the larger one did, after five changes of tests (#406 to #411) killed
  what had survived. CI runs it in nine shards of its own, `common-1` to
  `common-9`, with `--select-oracles --stop-at-kill`, and `verify-on-host.sh`
  Phase 6 runs it the same way, reading the workflow's `FALSIFY_COMMON_TARGET`
  as it reads `FALSIFY_PROJECT_TARGET`. What survives in CI, 19 mutants, is
  filed in `tests/falsify/survivors.txt`: 18 `EQUIVALENT` and one `GAP` (the
  user's choice); 13 more, which CI kills and a Mac (or a TMPDIR inside a git
  repository) does not, are `ENV-DEPENDENT`. On the way, the copy program that
  fills a group's cache volume is run on the host by a test, the statuses the
  provenance helpers' headers promise are checked, and the reader of an engine
  checkout's source commit enters a relative directory as the kernel resolves
  it, `-` and `link/..` included, whatever `CDPATH` says (no caller passes
  one).
- **`repo.sh` is a falsify target** (feature-gaps review GAP-2), deferred
  since 2026-08-29. Its oracle is the seven of the nine tests that reach it
  that killed a mutant first, after four batches of tests (#432, #433) killed
  what had survived; the five bugs found on the way, REPO-28 to REPO-32, were
  fixed first. CI runs it in four shards of its own, `reposh-1` to `reposh-4`,
  with `--select-oracles --stop-at-kill`, and `verify-on-host.sh` Phase 6 runs
  it the same way, reading the workflow's `FALSIFY_REPO_TARGET`. Of its 526
  mutants 519 are killed; the five that survive are filed `EQUIVALENT` in
  `tests/falsify/survivors.txt`, each a status nothing reads, and two read
  loops that the damage makes endless stay unproven.
- **`build.sh` is a falsify target** (feature-gaps review GAP-2), deferred
  since stage 1. Its oracle is the 17 tests that killed a mutant first, after
  a batch of tests (#436) pinned what had survived; no bug was found. CI runs
  it in a shard of its own, `buildsh`, with `--select-oracles --stop-at-kill`,
  and `verify-on-host.sh` Phase 6 runs it the same way, reading the workflow's
  `FALSIFY_BUILD_TARGET`. All 230 of its mutants are killed. The quickest
  tests that source `build.sh` first check that sourcing it runs none of its
  build: with the guard broken, a test that sources it ran the build without
  end, and in one run reached the host's `docker` and wrote
  `~/.ai-containers/image-projects.conf` (bugs review TST-56, fixed below).
- **`project-init.sh`, `sync-to-projects.sh`, `multiline-env.sh`,
  `install-tools.sh` and `tests/integration/minimal-conf.sh` are falsify
  targets** (feature-gaps review GAP-2). Each oracle is the tests that killed
  a mutant first, after batches of tests pinned what had survived and the
  bugs found on the way were fixed (above and below: TST-57, PRJ-19 to PRJ-25,
  TST-63 to TST-66). CI runs the first two in a shard each, `projinit` and
  `syncsh`, with `--select-oracles --stop-at-kill`, and `verify-on-host.sh`
  Phase 6 runs them the same way, reading the workflow's
  `FALSIFY_PROJINIT_TARGET` and `FALSIFY_SYNC_TARGET`; the other three run in
  the `rest` shards. Of their 604 mutants 576 are killed; the 19 that survive
  are filed `EQUIVALENT` in `tests/falsify/survivors.txt`, each a status
  nothing reads or a guard a later line repeats, and nine read loops that the
  damage makes endless stay unproven.
- **`bump-sandbox-version.sh` and the three migration hooks are falsify
  targets** (feature-gaps review GAP-2), with `tests/test-sandbox-schema.sh`,
  the one test that runs them, as their oracle. That test now runs each hook
  under a time bound, checks its status, and runs it with a `mktemp` that
  fails, which nothing did; all 68 mutants are killed. They run in the `rest` shards. The
  bugs found on the way are fixed below (PRJ-26 to PRJ-29).

- **A falsify kill names the test that made it.** `tests/falsify/run.sh`'s
  `NOTE|failline` record now reads `L<line> seq <n> by <test>: <FAIL: line>`,
  `<test>` being the member of the oracle set that printed the line, read from
  `tests/run-all.sh`'s header for it. The record named none, so a run could not
  say which tests of a target's set its mutants needed, and measuring
  `sandbox-common.sh` for GAP-2 meant reading each name out of its `FAIL:` line.
  The record is otherwise unchanged; ` by <test>` is left out where no header
  names a member.

- **An engine checkout whose `.git/commondir` is empty records its source
  commit.** `build.sh` stamps an image with the commit it was built from,
  read from the checkout's files rather than by running git. An empty
  `commondir`, or one holding only a newline, now names the git directory
  itself, as git 2.56 reads it, where the image recorded no commit. git 2.34
  and 2.43, Ubuntu's own, refuse such a checkout. Git never writes one empty.
- **`tests/integration/lib.sh` is a falsify target** (feature-gaps review
  GAP-2), for the 25 functions `tests/test-integration-lib.sh` runs. That test
  now reads the statuses of `launcher_run`, `launcher_script`,
  `launcher_conf`, `sandbox_up`, `dns_up` and `it_cleanup`, and
  `launcher_engine_in`'s on failure, through fakes, and checks when
  `it_cleanup` diagnoses, `dns_up`'s Corefile, a report of hard blocks with
  none self-healed, the DNS map and allowlist `dump_blocked_forensics` keeps,
  and its capped image grep; all 130 mutants are killed. It runs in the
  `rest` shards.
- **`verify-on-host.sh` is a falsify target** (feature-gaps review GAP-2).
  `tests/test-verify-exit-code.sh` now calls `_floor_rel_ok()` and
  `floor_git_dir()` on their own, runs the floor container's command on the
  host for one run, and checks Phase 7's file list, Phase 6's reading of the
  workflow and of `container-only.conf`, and Phase 4's runner; 261 mutants,
  all killed but three `|| true`s, which are `EQUIVALENT`. It runs in a
  shard of its own, `verifyhost`.
- **`tests/integration/run.sh` is a falsify target** (feature-gaps review
  GAP-2, which this completes). `tests/test-integration-runner.sh` now runs
  `it_timeout`'s pure-bash fallback, asks the capability probes of a fake
  daemon with nothing forced, and makes a built run end to end in a fake
  repository; it checks the exit statuses of `--help`, `--list` and
  `--list-caps`, what an empty selection blames, the summary's lists, the
  failure report and `IT_DOCKER_HOST`. 301 mutants, all killed but thirteen
  returns and `|| true`s whose status nothing reads, which are `EQUIVALENT`.
  It runs in a shard of its own, `itrun`.

### Fixed

- **Programs in a container draw the colours your terminal can.** docker says
  `TERM=xterm` inside and nothing of 24-bit colour, so Claude Code fell back to 16
  colours: on a light background part of the AI workflow plugins' status line was
  white on white. The launcher passes `COLORTERM` on where it is `truecolor` or
  `24bit`, and `TERM` where it is `xterm-256color`. No rebuild is needed; a
  `COLORTERM` line kept in a `container.env` as a workaround is refused with a
  warning now and can go.
- **`tests/test-version.sh` no longer fails its two GIT-28 descriptor checks
  when the suite runs inside Claude Code.** They run `version.sh` under
  `ulimit -n 10` and need its cleanup's `rm` to work there. Claude Code puts a
  `#!/bin/sh` stand-in for `rm` first on PATH for its commands, and dash,
  Ubuntu's `/bin/sh`, cannot start a script with ten descriptors, so the
  directory stayed and the checks failed whatever `version.sh` did. They now
  try `rm` under that limit first. Where it cannot run, the first check, and
  the second's "nothing left behind", say so in a `NOTE:`, as they do where the
  limit is refused; the second still checks what `_ver_run` returns, kills and
  keeps. In a terminal and in CI both run whole (issue #484).
- **`repo.sh reset` lists the refs and working copies it drops, and keeps
  another home's copies** (bugs review REPO-33, feature-gaps review GAP-36). A
  git note, a `refs/wip/*` save, a `refs/original/*` ref, a linked worktree's
  own refs and detached HEAD went with `.git`, their commits with them, and the
  summary before the question named none; `project.sh rm` called such a copy
  "nothing at risk". Each is listed now, counted at risk where it holds commits
  on no remote. Each `:rwcopy` working copy is named before the question too:
  this home's are removed, counted at risk; another home's, and one made before
  owner labels, are kept, as `gc` keeps them. Remote-tracking refs, and
  commits only the reflog or `ORIG_HEAD` holds, are not listed, and the docs
  say so.
- **A path repo's `reset` rewrites every file, and neither it nor `sync` runs
  under a container that mounts it read-write** (bugs review REPO-34, REPO-35). rsync's quick check kept an edit
  whose size and time matched the source's, under a reset that said "clean";
  and a volume a running container had attached `:rw` was mirrored over, the
  agent's work gone, while the NOTE after it said `:rw` copies are not updated.
  `reset` now passes `--ignore-times`, both refuse a volume mounted read-write
  or one docker cannot say about, and the NOTE says a `:rw` attachment is the
  base volume.
- **`repo.sh reindex` keeps a bind-backend entry whose name a volume also has**
  (bugs review REPO-36). It rewrote the entry from the volume's labels, so
  `REPOS` mounted that volume, perhaps another repo's, in place of your
  checkout, and said bind entries were left as they are.
- **A hook, include, program or hooks path written through `/proc` is named,
  and a git pointer through `/proc` refuses the launch** (bugs review GIT-110).
  git resolves `/proc/self/cwd/x` from where git runs; the launcher resolved it
  from where it runs, so a repository the session made with a `pre-commit`
  linked there was named by no launch, and the host's `git commit` ran it. A
  walk that enters `/proc` or `/dev/fd` is now not followed, and named as such;
  a hook linked so counts as one git runs; and a `gitdir:`, `commondir`, linked
  worktree's `gitdir` or `core.worktree` through `/proc`, or padded past what
  the launcher follows, refuses the launch.
- **`diff.tool`, `merge.tool` and their `guitool`s holding a `/`, and a
  `mergetool.<tool>.layout` that is no layout, are named** (bugs review
  GIT-111, GIT-113). git sources the first from its own `mergetools` directory,
  where `..` leads anywhere, and git's vimdiff tool hands the second to eval;
  neither key was among those a launch names. `svn.authorsProg` and
  `instaweb.modulePath` are named too.
- **A reboot that renumbers a disk no longer names every repository again**
  (bugs review GIT-112). The record of what a launch named was looked up by
  the device, which a reboot renumbers on a WSL disk, LVM, btrfs or APFS; it
  is looked up by the inode and birth time.
- **Seven checks that nothing is named also check that the launch ran**
  (feature-gaps review GAP-33), as G320's and one more G332 check now do too.
- **Root daemons and group locks can no longer be stalled or redirected by
  what a second container leaves behind** (bugs review RT-19 to RT-22). A FIFO
  swapped in for a group lock hung every later start of the group: the locks
  are opened read-write and checked by their descriptor. The discovery capture's
  `tcpdump` opened the pcap by name, so a link put there in time had root
  overwrite its target: it now writes into a descriptor checked like the log's.
  `extract-discovery.sh` reads each hostname list once, right after its check,
  into a private copy of at most 16 MiB. A blocked-traffic list kept from
  earlier sessions is read no further than 1 MiB, and the log not at all: a
  sparse file of terabytes held logging and self-healing off for days.
- **`ALLOW_IPV6_BYPASS=1` hides the whole IPv6 warning** (bugs review RT-23);
  it hid only the hint under the box.
- **The downloads the start-up reconciles make themselves are bounded** (bugs
  review BLD-12). With Google's host dropped by the firewall, an `android-sdk=ON`
  start waited about 13.5 minutes, at every start; the fetch of the rvm and
  Claude Code installers and Vale's had no bound either. The Claude Code
  installer is fetched whole before it runs. What an installer then downloads
  itself comes from hosts the allowlist names, and is not bounded here.
- **`tests/test-integration-lib.sh` no longer runs the host's `docker`** (bugs
  review TST-72): every source of `tests/integration/lib.sh` asked the host's
  `docker context inspect`, and a mutant of its diagnose guard sent `docker
  logs`, `inspect` and `exec` there. A recording `docker` and `curl` sit first on
  its `PATH`, and its last check asserts nothing reached them.
- **The falsify ledger refuses an `ENV-DEPENDENT:` entry for a container-only
  target** (bugs review TST-73): only Linux measures such a target, so the entry
  excused nothing any run could produce, and would have excused a regression in
  CI in advance. The one there was is removed.
- **`tests/test-capture-destinations.sh` no longer forks without end inside
  Claude Code** (bugs review TST-74). Its fake `rm` called the `rm` that
  `command -v` named, which inside Claude Code is a stand-in that runs the next
  `rm` on `PATH`; that was the fake again. A suite run there used up the
  process limit of the terminal it ran in. The fake now calls `rm` with its own
  directory out of `PATH`.
- **Main's falsify shards are green again** (bugs review TST-75). The fixes of
  PRJ-30 to PRJ-35 and LNCH-39 left fourteen mutants of `sandbox-common.sh` and
  `project-init.sh` that no test noticed, among them a refusal of a group's
  volume that returned success; each is now killed by a test, or gone with an
  unread `return`.
- **The falsify tier now damages what follows `${#` on a line** (bugs review
  TST-76, TST-77): its scan took the `#` for a comment and ended the line
  there, so 73 lines in 24 targets were never damaged past it, nor was one past
  a regex's `(#` (nor, in principle, a `!#`). Of the 143 mutants it now makes,
  the tests as they were kill 130, new assertions 12 (the project id's key and
  digest checks, `version.sh`'s three size bounds, an address past a DNS
  answer section, among others), and one is ledgered EQUIVALENT.
- **`tests/test-multiline-env.sh` and `tests/test-git-config-isolation.sh`
  pass on a Mac** (bugs review TST-78, TST-79). macOS's `mktemp -d` ignores
  `TMPDIR`, so a `TMPDIR` that is not there made nothing fail; fdescfs never
  matches `-ef`, so a shim never failed the write it was for; and BSD `wc`
  pads its count. A whole Phase 6 run on a Mac (PLAT-14) found both oracles
  red on the pristine tree and skipped their targets; its survivors that only
  macOS keeps alive are ledgered `ENV-DEPENDENT:`.
- **`tests/test-integration-lib.sh` no longer fails by chance** (bugs review
  TST-81). Two calls of a helper shared a scratch directory when they drew the
  same random number, and the later one could read the earlier one's files:
  about one run in 8,000 failed on a library with nothing wrong.
- **`changelog-coverage.sh` counts entries, not headings** (bugs review
  BLD-16). It reported 111 unreleased entries as 3, and `--check` passed an
  Unreleased section whose headings had nothing under them.
- **Three tests pass where SIGINT or SIGHUP is ignored** (bugs review TST-82),
  as in a suite started with `&` by a script, or with `nohup`:
  `tests/test-falsify-run.sh`, `tests/test-run-all.sh` and
  `tests/test-version.sh` restore the signal for the program they interrupt, or
  say the check does not apply.
- **`group.sh` never takes a repo volume for a Ruby volume** (bugs review
  PRJ-30). Under a nested `REPO_VOLUME_PREFIX` such as `ai-containers-rvm-x`,
  that prefix's repo volume and `:rwcopy` working copy are named like this
  prefix's Ruby volumes: `list` named them as orphans, `gc` removed the working
  copy and `gc --all` the base, and a launch of the group so named would have
  mounted the base as `~/.rvm`. A volume carrying a repo volume's labels is now
  none of a group's.
- **`group.sh gc` exits 1 when docker would not remove a volume** (bugs review
  PRJ-31), and names the `docker ps -a --filter volume=` that shows what holds
  it, most often a stopped container.
- **`group.sh rm` refuses while a running container binds the group's
  directory** (feature-gaps review GAP-35). With every volume another home's,
  none was checked, and the directory, credentials and all, went from under this
  home's own running container. It names the container and asks again after its
  question; a launch labels its container with its home's `ai-containers.owner`,
  so another home's on a shared docker is passed over.
- **The launch's refusal of a temp, cache or Android SDK volume offers
  `docker volume rm` only for one with no label** (bugs review LNCH-39). One
  labelled for another group, or as another kind of volume, is most likely
  another `REPO_VOLUME_PREFIX`'s, in use there; the command, followed, removed it.
- **`project.sh mv` does not carry a working copy whose seeding was cut short**
  (bugs review PRJ-32). Carried to its new name, it lost the record that marks
  it, and the next launch from the new place mounted the partial checkout as
  seeded. It stays, said why, and that launch seeds a fresh one; one a launch
  is still seeding refuses the move.
- **`project.sh init` refuses `$HOME`, and the seed image's name** (bugs review
  PRJ-33, PRJ-35). `$HOME` as the project wrote the engine into
  `~/.ai-containers`, where `group.sh` listed its directories as groups; an
  image name of `ai-containers-seed` was written to `sandbox.env`, which every
  load then ignored. It also registers on a line of its own after a last line
  with no newline, which glued two projects into one line (PRJ-34).
- **The docs count a group's volumes as up to four** (bugs review DOC-21):
  temp and cache always, Ruby with `ruby=`, the Android SDK with
  `android-sdk=ON`.

- **Values from a committed `sandbox.env` or `sandbox.conf` no longer reach the
  terminal with their escape sequences** (bugs review LNCH-37, BLD-14). The
  launch printed `CONTAINER_NAME`, `SELINUX_LABEL`, the `CONTAINER_MEMORY`
  values and the group name as they were; they are rendered now. And a value
  holding a control or bidi character is now refused by its key, before
  anything prints it: from `sandbox.env` as it is read, and from `sandbox.conf`
  at the build and at each launch (`build.sh`'s refusals printed those too).
- **The `rm -rf` printed for a group's old `.cache` or `~/.rvm` is quoted for
  the shell** (bugs review LNCH-38): under a home with a space in its path,
  pasted, it handed `rm` two operands.
- **A git pointer through a directory you cannot search refuses the launch**
  (bugs review GIT-114). A `gitdir:`, a worktree's `gitdir` or a `core.worktree`
  whose way runs through a directory the agent made unsearchable was bound
  read-only and named; a link inside it, into `/proc`, went unseen, and your
  git followed it once you restored the directory. The launch now names the
  directory and the `chmod`, and the next launch judges the whole way. A procfs
  mounted elsewhere than `/proc` (a toolbox's `/run/host/proc`) counts as
  `/proc` does (GIT-115).
- **`android-sdk=ON` is judged by the docker engine's architecture, not the
  terminal's** (bugs review BLD-13): on Apple silicon, a bash running under
  Rosetta said x86_64, and the launch mounted an SDK the arm64 image cannot run.
- **The tests no longer read your git configuration** (bugs review TST-69).
  Thirteen tests committed or tagged in repositories of their own with your
  whole git configuration read, so a `commit.gpgsign` or `tag.gpgSign` of yours
  failed eleven of them, failed a twelfth through the editor a lightweight tag
  then asks for, and had a thirteenth call gpg and pass all the same. Each now
  calls `git_config_isolate` (`tests/lib-git-config.sh`), which gives its git a
  configuration of its own, carrying over only the `safe.directory` entries the
  floor job needs. CI's floor job, and `verify-on-host.sh`'s floor container,
  sign every commit and tag through a gpg and an editor that record their calls,
  and fail on any, so a test that reads your configuration is red there.
- **`tests/test-release-title.sh` checks this repository's own release tags
  in the floor job too** (bugs review TST-71). Its git configuration left out
  the floor job's `safe.directory`, so git refused the checkout there and the
  check passed as "no tags in this repository yet"; a git that cannot read the
  repository now fails it.
- **`tests/test-capture-destinations.sh` no longer fails C4 on a busy
  machine.** It checked that the stub tcpdump was gone the moment its TERM file
  appeared, before the process had necessarily exited and been reaped; it now
  waits for that, within the same 5 s bound (issue #476).
- **Ruby installs when GitHub rate-limits the anonymous API.** A new group's
  first start ran rvm's installer as `stable`, which looks the release up in
  `api.github.com`'s tag list without a token, and then on Bitbucket, which
  rvm has left (`410`). Behind an IP GitHub was throttling, rvm was never
  installed, and no Ruby came with it. The reconcile now reads rvm's stable
  release from its `stable` branch's `VERSION` file on
  `raw.githubusercontent.com` and passes the number, so the installer skips
  the lookup; the `rvm get` retry does the same. If the file cannot be read,
  it falls back to `stable` and says so. The installer and `rvm get` are kept
  off Bitbucket, so its removal from the allowlist (see Changed) costs a failed
  install no connect timeouts (issue #474).
- **Restricted mode reaches allowlisted IPv6 addresses.** The IPv6 firewall
  dropped neighbour discovery, the ICMPv6 messages the kernel sends to find a
  neighbour's hardware address, so on a Docker network with IPv6 enabled no
  IPv6 address was reachable, allowlisted or not, no peer outside the
  allowlist could reach a server in the container, and programs fell back to IPv4 after a delay where
  they could (issue #472). The chain now lets out neighbour solicitations and
  advertisements, which only the kernel can send. Docker leaves IPv6 off by
  default, so most setups were not affected.
  - With IPv6 working, an echo request from a forged address would have been
    let out too: the drop of a source that is not the container's own
    exempted ICMPv6. An allowlisted host's reply would have carried the
    agent's data to any address it chose. That drop now covers ICMPv6.

- **Restricted mode no longer forgets an allowlisted name's address a minute
  after a lookup returned it.** The refresh rebuilt the allowlist's address
  sets from that minute's lookups every 60 s, so it forgot an address a
  program was still connecting to, and with it each address self-healing had
  let through. Some names get another answer on each lookup (`dl.google.com`
  gave one other address in about one lookup in twenty, measured), and the
  self-healing check, which asked the resolver again when the packet was
  dropped, could not confirm the answer a program had been given: a Gradle
  build kept connecting for 22 minutes to two such addresses, 1,364 drops
  logged as "not auto-allowed" (issue #464). Two changes:
  - Every address the refresh's lookups return, and each self-healed one, is
    also kept in `allowed_ipv4_recent` / `allowed_ipv6_recent`, which the
    firewall accepts and the kernel empties of an address an hour after a
    lookup last returned it or self-healing last let it through.
  - Self-healing also believes the answers this container's own nameserver
    gave to any program in it in the last hour, for an allowlisted name.
    Only answers that came in from the network count, and of those only the
    addresses a resolver hands the program that asked: the answer section's
    records for the name asked or a CNAME on the way, never the extra
    addresses a resolver adds, such as an `MX` query's mail servers'.
    Answers from a nameserver the agent could answer as itself are never
    believed: a loopback, IPv6 link-local or unspecified one (Docker's
    127.0.0.11 on a user-defined network among them, where only the
    refresh's lookups count), and one at an address of the container; nor is
    an answer for a name that is no plain host name, or whose first record is
    not for the name asked. The start of the capture names the nameservers it
    believes. **This narrows
    RT-14's guard, the user's choice:** the agent can send the query itself,
    so it knows its ID, and someone outside who can send packets to this host
    that look as if they came from the nameserver needs one packet where they
    needed to guess among 65,536 IDs.
  - The agent can no longer send IPv6 from an address that is not the
    container's own. A process with no privilege could, and so forge a
    nameserver's answer to the refresh's lookups, which the new sets would
    have kept for an hour; IPv4 already refused it.

- **`tests/test-integration-runner.sh` no longer reaches the host's docker
  or the internet** (bugs review TST-70). Its checks that source
  `tests/integration/run.sh` asked the capability probes of the real
  daemon: a probe network, probe containers from an `ai-sandbox-it` image
  where one was there, and a pull of the DNS image from Docker Hub; three
  `--list-caps` checks sent a request to `example.com`. Under the mutation
  tier, a mutant that skipped the sourced-only return ran the real
  `build.sh`, which built an image and recorded it in
  `~/.ai-containers/image-projects.conf`. A stand-in docker and curl now
  sit first on the test's `PATH`, with a `HOME` and an empty cases
  directory of its own, and its last check says what reached them.

- **The launcher warns when an allowlist-only key changed since the build.**
  `figma=`, `expo=` and `android-sdk=`'s allowlist add a fragment to the
  allowlist baked into the image and no build argument, so flipping one
  without `./build.sh` was silent: `figma=OFF` kept Figma's hosts open, and
  `figma=ON` kept them blocked. The image's config digest now covers which
  fragments `sandbox.conf` chooses as well as the build arguments, so the
  launch says the image was not built from "the build-time settings in
  sandbox.conf". An agent key (`claude-code=`, `codex=`, `copilot=`,
  `gemini=`) and `graphify=` and `vale=` count too: each installs at
  container start, but the hosts it needs are in the image. Every image built
  before this change warns at each launch until it is rebuilt, which a sync's
  new files ask for anyway. Reading a `sandbox.conf` key takes one process
  instead of three, which holds the larger digest to about 70 ms more per
  launch where it took 260 (measured on WSL2) and speeds up every other key
  read; a key is matched as text rather than as a regex, and a NUL byte in
  the file no longer makes every key read as unset (issue #462).

- **The stub-repository library and two tests no longer read the
  developer's own git configuration.** `tests/lib-verify-repo.sh`'s
  commits failed under a `commit.gpgsign` of yours, and with them every
  test that builds its stub repository through it;
  `tests/test-verify-exit-code.sh` also stopped where
  `worktree.useRelativePaths` is set to true, and `tests/test-docs-path.sh`
  failed under an exported `GIT_CONFIG_GLOBAL`, which git reads in place of
  the `$HOME/.gitconfig` the test writes, or an `XDG_CONFIG_HOME`, which it
  reads as well. git now reads none of your configuration files there (bugs
  review TST-68; TST-69 tracks eleven more tests that still fail under a
  `commit.gpgsign`).

- **The mutation tier's `projinit` and `rest-1` shards pass again.** Six
  mutants survived with no ledger entry, so both failed on `main`: five in
  `project-init.sh`'s check of an image name, which no test gave a `:tag`, and
  one in the Android SDK reconcile's check of its command-line tools, which no
  test started from tools at the pinned revision with no `sdkmanager`. A test
  now covers each (bugs review TST-67).

- **CI is green again after the Android SDK work.** Three things the hermetic
  CI found after it merged:
  - `GIT_USER_INITIALS` was documented but in neither of `sandbox.env`'s key
    lists. It is now machine-only: a committed `sandbox.env` cannot set it,
    and `sandbox.local.env` can (the one `GIT_*` name it keeps: git reads no
    such variable).
  - `android-sdk-reconcile.sh` feeds `sdkmanager` from `yes`. Where SIGPIPE is
    ignored (GitHub's runners, some init systems) `yes` outlived it and printed
    `yes: standard output: Broken pipe`, after `done.` as often as not. Its
    stderr is now dropped, and the test runs every case with SIGPIPE ignored.
  - Nine mutants of the Android code survived the mutation tier. Each now has a
    test that kills it: an `ANDROID_HOME` that cannot be created, a lock that
    cannot be opened, a `latest.old` beside a whole `latest` (now removed, ~0.5
    GB) or that is a link, a failed swap of the new tools, an `sdkmanager` that
    exits 0 without installing, and `group.sh`'s Android SDK volume whose labels
    docker cannot read, an unlabelled or nested prefix's one, and one with a
    Ruby volume name.

- **`php=<series>` builds again.** Since 2026-12-11, every PHP series
  packages.sury.org builds for Ubuntu 24.04 needs `libpcre2-8-0` 10.47 or
  later, and Ubuntu has 10.42. The PHP layer lets Surý supply only its PHP
  packages, so apt refused the install and every pinned series failed to
  build (`apt refused Surý's packages`). Surý's PCRE2 is now allowed as well,
  the one library its PHP needs newer than Ubuntu's; everything else still
  comes from Ubuntu. See `docs/components/php.md`.

- **`GIT_USER_INITIALS` reaches the container.** The AI workflow plugins name
  the branches they create with it, and their README has you export it on the
  host, but the launcher forwarded only its own list of variables, so inside the
  sandbox it was unset. It is now forwarded when set on the host, as
  `GITHUB_PERSONAL_ACCESS_TOKEN` is; a project's `container.env` can still set
  it where the host does not.
- **The setup wizard offers an image name docker accepts.** It offered
  `<folder>-ai-container` as typed, so a project in a folder named `AI` got
  `AI-ai-container`, and every build of it failed: docker refuses capitals in
  an image name. The name is now lowercased (and spaces or other characters
  docker refuses become dashes), the wizard asks again for a typed name docker
  would refuse, and `migrate-runme.sh` names an old launcher's image the same
  way.

- **No more "SecretsUsedInArgOrEnv" warning on pinned-PHP builds.** The
  Dockerfile's `SURY_PHP_KEY_FPR` is now `SURY_PHP_FINGERPRINT`: BuildKit took
  `KEY` in the name for a secret, though the value is a public fingerprint.

- **`project-init.sh` expands `~user/…` on macOS.** It looked the user up with
  `getent`, which macOS does not have, so a path typed as `~name/…` was written
  as typed. Bash's own tilde expansion does it now, for a name of letters,
  digits and `._@-` that starts with a letter or `_`; any other name (winbind's
  `DOM\user`) is still looked up with `getent` where there is one. `~1`, `~+`
  and `~-` stay as typed: `getent` took `~1`, and `~ 1`, for uid 1's home. So
  does a longer name starting with `-`, which `getent` took for an option
  (`~-sfiles/x` became a list of every home on the machine), or `+` (`~+0/x`
  was root's home) (bugs review PRJ-19).
- **A re-init or a migration no longer replaces a backup made earlier in the
  same second.** A third run in one second chose the second's timestamped
  `.pre-init` or `.pre-migrate` name again and renamed its backup over it.
  Names now go on to `.2` … `.99`. Past that, `project-init.sh` stops before
  writing anything, and `migrate-runme.sh` refuses that project and goes on to
  the next (bugs review PRJ-20).
- **`multiline-env.sh` and `sync-to-projects.sh` make their temporary directory
  before any project.** With none to be had, `multiline-env.sh` skipped every
  project as one whose engine copy was too old and exited 0, and
  `sync-to-projects.sh` ended at the first project with a `sandbox.conf`, that
  project half synced and the rest not at all. Both now stop first, with an
  `ERROR` and status 1. And a command that fails in one project's sync (a
  hook's `exit 1`, a full disk) now ends that project's sync, not the run: it is
  that project's `ERROR`, the projects after it are synced, and the run exits 1
  (bugs review PRJ-21, PRJ-22).
- **A re-init stops before it changes the project.** With no temporary
  directory, with a `sandbox.env` or `sandbox.local.env` it cannot read, or with
  its input ending at `runme.sh`'s `Overwrite?`, `project-init.sh` stopped after
  it had rewritten the shared files, and sometimes `sandbox.env`. It now asks
  that question, checks `.ai-containers` is still the directory it started in,
  reads both files and writes their backups before anything else; only a write
  that fails can still stop it part way (bugs review PRJ-24).
- **`migrate-runme.sh` exits 1 when a project could not be migrated**, and
  counts it in the summary's new `Failed:`; it printed the error and exited 0
  (bugs review PRJ-23).
- **A sync or an init says when it could not make a temporary directory for a
  repair.** With none to be had (a full disk), a sync skipped the `sandbox.env`
  backfill, the `./runme.sh` self-call repoint, GIT-20's `unset CDPATH`, both
  `.gitignore` backfills and the recorded engine version without a word of
  their own; an init, on a disk that filled while it ran, could skip the
  `.gitignore` backfills and the engine version the same way. Each now says so
  in a `NOTE`, as it does for a write that fails (bugs review PRJ-25).
- **Migration 002 keeps a JDK whose `ON` a tab or a CR follows.** A project
  still on the per-version `openjdk-<N>=` keys, with a tab before an inline
  comment or with CRLF line ends, had that JDK left out of the merged
  `openjdk=` (bugs review PRJ-26).
- **A `bump-sandbox-version.sh` that fails leaves no hook behind.** When
  anything after the hook was written failed, the hook stayed and the marker
  did not move, and running it again was refused with advice that made a
  second hook of the same number, both of which a sync runs. A failure now
  removes the hook, except a write of `sandbox.conf` that fails part way (a
  full disk), which keeps the hook and the new text and says how to finish
  or undo it; and a bump refuses while `migrations/` holds a hook numbered
  past the marker, naming it (bugs review PRJ-27).
- **The hook `bump-sandbox-version.sh` scaffolds works as written.** Its
  example `mktemp` guard printed `\n` and no newline; it is now the guard the
  three hooks use, its header names the hook's number, and its rules say a
  hook must exit non-zero on any failure (bugs review PRJ-28).
- **A schema marker with a leading zero is read as a decimal number.** A
  project whose marker read `08` had none of its pending migrations run by a
  sync, which then moved the marker past them; `bump-sandbox-version.sh` and
  `check-sandbox-version.sh` misread it too (bugs review PRJ-29).
- **The falsify tier sees a test that runs a file as `"$BASH" <file>`.**
  `tests/falsify/derive-targets.sh` took `$BASH` for the path of the program it
  runs and looked no further, so `tests/test-rsync-preflight.sh`, which runs
  `project-init.sh` and `sync-to-projects.sh` that way, could not be named
  either one's oracle, and the two mutants only it kills, one in each script,
  survived GAP-2's measurement of them. A `"$BASH" -c` body is walked as a
  `bash -c` one is, one that spans lines too (bugs review TST-57).
- **The falsify tier reads bash's options as bash does.** A test that ran a
  file through `bash -ec '…' _ <file>`, `bash -c -e`, `bash -o pipefail -c`,
  `bash -euo pipefail -c`, `/bin/bash` or `bash < <file>` was not seen
  running it, and a `bash -nc` body that spans lines, which only parses, was
  taken for code, as were `bash -D <file>` and `bash -s <file>`. No test in the
  tree ran a file through those forms yet (bugs review TST-58). Nor was a
  command seen that followed a `bash` and a `;` or `|`, or a redirection
  (`2>/dev/null bash <file>`, `>&2 bash <file>`; TST-59), nor anything after a
  here-string (`<<<word`), which was taken for a heredoc that never closes
  (TST-60), nor a copy made by `cp <src> <dst> 2>/dev/null` and then run,
  whose destination was taken to be the redirection's (TST-61).
- **A container that starts a database server leaves no `sleep 60` behind.**
  The services runner's watchdog, `start-services.sh`'s `run_bounded`, timed
  each server's start with a `sleep` that outlived it: when a start ended
  within the bound, ready or failed, and the watchdog was killed, its `sleep`
  ran on behind the agent's shell to the end of `AI_SERVICES_TIMEOUT`. The
  watchdog now kills and reaps its own `sleep` when it is killed (bugs review
  RT-18). So does the test helper it was copied from, `tests/portability.sh`'s
  `p_timeout`, which left one behind for each bounded test command that ran
  longer than a fork (bugs review TST-62).
- **Every test that reaches `build.sh` checks its sourced guard first.**
  With the guard broken, a test that sourced `build.sh` for its functions ran
  the build without end, and in one run reached the host's `docker` and wrote
  `~/.ai-containers/image-projects.conf`. Every test that sources it, runs it
  as far as its build, or computes its digest (seventeen: `build.sh`'s falsify
  oracle without `tests/test-shared-files-parity.sh`, which runs only
  `build.sh --help`, and with `tests/test-provenance.sh`) now calls
  `build_guard_check`
  (`tests/lib-build-guard.sh`) before its first reach of `build.sh`, which
  stops them at once, and `tests/test-build-guard.sh` sweeps `tests/` for a
  test that does not. The check no longer passes an engine with no
  `build.sh` (bugs review TST-56).
- **Three tests no longer misreport where the mutation tier runs them.**
  `tests/test-demonstrate-needs-rebuild.sh` and
  `tests/test-demonstrate-interrupt.sh` failed wherever they started with
  SIGINT ignored, as a falsify worker or any background job of a script
  starts them: their interrupt checks could not reach the demonstrator. They
  now restore SIGINT for it with GNU env's `--default-signal`, and where
  `env` has no such option, say the checks are not applicable (bugs review
  TST-63).
  `tests/test-project-init-wizard.sh` reported a first init that made no
  `custom.txt`, or failed, as its own setup failing, which the tier reads as
  nothing observed; both are failures of `project-init.sh` now (TST-64).
- **`tests/test-sourced-guards.sh` checks the status of each run.** Its
  runners set the status inside the command substitution that captured
  their output, so every check read 0, and a source guard that returned
  non-zero passed (bugs review TST-65). Three tests that source
  `sync-to-projects.sh` put their own options back, as three others did:
  they kept the errexit it turns on, so a command that failed ended them
  with no `FAIL:` line, and `tests/test-sync-run.sh` and
  `tests/test-sync-project.sh` now sync a project already set up (TST-66).

- **`repo.sh reset` and `sync` no longer say "OK" for a repo they left
  untouched.** A repo whose volume is labelled for another repo is skipped,
  as before, and now named in the "not reset:" or "not synced:" line, with
  status 1; `reset` ended `OK: reset complete.` and exited 0 (bugs review
  REPO-28).
- **The repo registry matches a name only as itself.** A name was used as a
  regular expression, so a hand-edited line named `.*` in
  `~/.ai-containers/repos.conf` read back the file's comment line, and writing
  it removed every other repo. Lookups now compare names as strings (bugs
  review REPO-29).
- **An unreadable repo registry is no longer overwritten.** `repo.sh` copied
  `~/.ai-containers/repos.conf` around the record it wrote and ignored a read
  that failed, so one it could not read was replaced by that record alone.
  It now stops with `ERROR: cannot read …` and leaves the file, and `add`,
  `rm`, `sync` and `reset` refuse before they touch a volume (bugs review
  REPO-30).
- **`repo.sh gc` no longer says `OK` when a working copy is left.** One that
  docker would not remove, because a container, a stopped one too, uses it,
  was warned about and the run still ended `OK:` with status 0. It now ends
  with an `ERROR:` saying how many of them it removed, and exits 1, as `rm`
  does (bugs review REPO-31).
- **`repo.sh reindex` names the label a volume lacks.** It said a volume
  missing only its source label had no labels, and advised `./repo.sh sync`,
  which cannot add one. It now names the label and says to re-create the
  volume: `./repo.sh rm <name>`, then `./repo.sh add <name> <its source>`,
  under a new name where `add` refuses that one, and with `docker volume rm`
  where `rm` refuses the name too. A registry entry it finds is kept, as it
  says (bugs review REPO-32).
- **A repository a launch protected is known whatever locale or `stat` the
  next launch has.** The launcher's record of what it protected
  (`~/.ai-containers/git-reported.conf`) knows a directory by an identity that
  ends in its birth time, which GNU `stat` wrote with the shell's decimal
  point: `,` in `de_DE`, `fr_FR` and most of Europe. A launch from a shell
  with another locale (another terminal, `ssh`, a changed system locale) did
  not match what one from a `de_DE` shell recorded, so a submodule a session
  had dropped from its index was no longer protected, with nothing said, and
  what a launch names once, a repository's keys and hooks, was named again; so
  did a switch between GNU's `stat` and uutils', which writes whole seconds
  (Ubuntu 26.04's default). The time is now written in the C locale and read
  in any locale's form, in whole seconds where either side has no fraction, so
  lines written before keep matching. Sync each project: a copy that is not
  synced still writes and reads it the old way (bugs review GIT-108).
- **The vault's Obsidian plugins are read-only to an agent.** Obsidian runs the
  community plugins in `<vault>/.obsidian/plugins/`, with your rights and
  outside any sandbox, and `VAULT_PATH` mounted the vault read-write, so an
  agent could add or replace one, or change a plugin's settings, and Obsidian
  ran it on the host at its next load of the vault (bugs review LNCH-36). The
  vault's `.obsidian` is now mounted again read-only wherever a writable mount
  shows the vault, made empty first where there is none, unless the vault is the
  working directory, which is how you let an agent write plugins on purpose. A
  `.obsidian` that is a link refuses the launch (make it a folder of the vault);
  one that is not a folder, or not listable, makes the vault read-only. A link
  inside `.obsidian` that leads somewhere the agent can write is warned about,
  not blocked. A launch names, once each, the plugins `community-plugins.json`
  enables and the folders in `.obsidian/plugins/`, since an agent could have
  added one before, or through a launch with the vault as the working
  directory: if you did not install them all yourself, check them on the host
  before you next open the vault in Obsidian, which runs them. Not covered: plugins that run code written in notes (Dataview's
  `dataviewjs`, Templater). A `git pull` inside the container that changes
  `.obsidian` now fails part-way: pull on the host, and keep
  `.obsidian/workspace*.json` out of git.
- **`tests/run-all.sh` removes its scratch directory whatever a test left in
  it.** A directory a test left that could not be written or searched, as
  `tests/test-image-retag.sh`'s own cleanup leaves one under a falsify mutant,
  kept the run's whole scratch directory in `TMPDIR`: every full falsify run of
  `sandbox-common.sh` left one (bugs review TST-45).
- **The falsify runner removes what an oracle left, whatever its mode.** A
  directory an oracle left that could not be written or searched stayed in
  `TMPDIR` when the watchdog killed the oracle; in a worker's tree it made the
  next seed of that tree fail, and later mutants there ran against a tree that
  is not the repo (bugs review TST-49).
- **CI's `common-7` falsify shard no longer goes red at random.** One check in
  `tests/test-provenance.sh` read the exit status of a pipeline into the
  function it tests. Where SIGPIPE is ignored, as on GitHub's runners, a write
  that failed into that pipe stood in for the function's own status, so a
  mutant of `ai_containers_sha256()`'s `return 1` passed it about one run in
  ten under load and failed main's CI twice. The function now reads a
  here-string (bugs review TST-53).
- **`tests/test-image-retag.sh` passes on a Mac again.** One check ran
  `build.sh` with no locale variable set, taking that for the C locale, which
  it is on Linux; Homebrew's bash on macOS takes it for UTF-8, so the launcher
  itself read the line the check needs it to skip. The check now sets
  `LC_CTYPE=C` (bugs review TST-54).
- **`group.sh rm` refuses when docker cannot say whose a volume is.** A label
  docker failed to return was read as no label, so a docker that dropped out
  between two calls had `rm` take the group's own temp volume for another's,
  removing the directory and leaving the volume, and another home's Ruby volume
  for one with no owner label, which it removed. It now refuses and removes
  nothing, as when docker cannot say whether the volume exists. `list` shows
  such a volume, and one docker cannot say exists, as `unknown` (not `none`)
  and exits 1.
- **`group.sh rm` no longer removes another prefix's volume by its name
  alone.** Under nested `REPO_VOLUME_PREFIX` values, prefix `p-rvm-x`'s volumes
  carry the Ruby volume names of groups `x-vartmp-g` and `x-rvm-g` under prefix
  `p`. A volume of the group's Ruby name that carries a temp volume's label or
  another group's Ruby label is now named and left, and `list` shows it as
  `not the group's`. For such a volume, and one of the temp name labelled for
  another group, `rm` no longer prints a `docker volume rm`: it is most likely
  that group's, in use under its own prefix.
- **A launch no longer mounts another prefix's volume as a group's `~/.rvm`.**
  Under nested `REPO_VOLUME_PREFIX` values a group's Ruby volume name can be
  another prefix's temp or Ruby volume; one carrying a temp volume's label or
  another group's Ruby label, or whose labels docker cannot read, is refused,
  and the launch goes on without Ruby. One with no label is still used.
- **`group.sh gc` skips a volume whose labels docker cannot read**, naming it,
  and exits 1; `list` leaves it out of the orphans and exits 1. Read as a
  volume with no labels, `gc --all` removed an orphaned Ruby volume of this
  home, or another prefix's temp volume named like one.
- **A repository in a group folder that `EXTRA_MOUNTS` also lists is
  protected through the group's own mount too.** Its git config and hooks were
  read-only under `/workspace` only, and writable at the group's path (`~/.ssh`,
  `~/.cache`, …), from which the host's git would run what the agent wrote.
- **`group.sh list --sizes` asks `docker system df -v` once per run**, not once
  per volume, and not at all with no group to size: that call walks every
  volume on the daemon.

## v0.11.0 — 2026-11-19

### Added

- **`project.sh` removes, moves and tidies a project's container setup.** A
  project's setup is its `.ai-containers/`, its `projects.conf` line, its
  `image-projects.conf` line, its image and its `:rwcopy` working copies, and
  nothing removed or moved them together. `./project.sh rm <project>` lists and
  removes all of it, naming what each working copy would lose; `mv <project>
  <new-dir>` moves the setup with its working copies and records and mounts the
  old directory through `EXTRA_MOUNTS`; `gc` collects what projects deleted by
  hand left behind. `init`, `report` and `sync` reach `project-init.sh`,
  `ai-containers-report.sh` and `sync-to-projects.sh` from the same place, and
  the old names still work. Groups and repo volumes are only named, never
  removed. See `docs/multiple-projects.md`.

- **A `:rwcopy` working copy records the home that made it.** Docker Desktop
  shares one daemon between WSL distros, and one user name gives each the same
  paths, so a working copy's launch directory did not say whose it was:
  `project.sh gc` offered another distro's copies as gone, unpushed work and
  all, and `rm` and `mv` could take another home's copies of a project at the
  same path. A launch now labels each copy it makes `ai-containers.owner`, a
  keyed hash of this `HOME`'s project-id key that names neither the home nor
  the user (no label, as before, where it cannot be computed; a launch never
  fails over it). `project.sh rm`, `mv` and `gc` leave another home's copies
  alone, and `gc` offers a copy with no label, made before it, only under a
  path this home's registries know; `./project.sh gc --all` offers the rest,
  for copies from before the label or from a distro that no longer exists.

- **`repo-git-reset.sh inspect` reports `WORKTREE|clean|changed|?`**, so a caller
  can tell whether a volume's checkout has uncommitted changes. `repo.sh` can
  now be sourced, and a working copy's git helper borrows its base volume's URL
  only when that volume is its repo's.

- **On Colima, launcher mounts are now verified against a concurrent-container
  swap.** Colima's file sharing does not keep device:inode across a bind, so the
  entrypoint skipped the check on every launch with a `NOTE:`. Colima's VM
  reports the device:inode its containers see, so `sandbox.sh` now records each
  mount source as the VM sees it, in one `colima ssh`, and the check runs as on
  Linux: a swapped source refuses the launch. Docker Desktop for Mac still skips
  it (feature-gaps review GAP-11, platform log PLAT-3).

- **`sync-to-projects.sh` regenerates an unedited `runme.sh`.** A fix to the
  generated launcher never reached a project initialised before it: a launcher
  from before `--version` built an image to answer `./runme.sh --version`. Sync
  now rewrites `runme.sh` with the current template when it is still exactly a
  launcher `project-init.sh` generated, or one earlier syncs edited in place,
  and keeps an edited one with a `NOTE:` naming the `diff` to compare it with.
  Every template there has been is kept in `launcher-templates/`, and the
  launcher now names its template number. The old in-place self-call repair no
  longer rewrites comments: it had turned the template's
  `SANDBOX_MODE=restricted ./runme.sh` hint into `./sandbox.sh` in every synced
  project (feature gaps review GAP-6).

- **`npm=` in `sandbox.conf` sets the default Node's npm.** npm could not be
  updated in a container at all: Node belongs to root and the agent shell never
  is root, so `npm install -g npm@…` failed with `EACCES`. `npm=12.2.2` (or
  `npm=ON` for the newest at build time) now replaces the default Node's npm in
  the image; a pinned version that npm does not then report fails the build.
  `OFF`, the default that sync adds to every project, keeps the npm Node ships
  with. Versions from `node=` keep their own npm, since a newer npm may refuse
  an older Node (npm 12 needs Node 22 or later).

- **A list in `sandbox.local.env` can be written one entry per line.** A long
  `EXTRA_MOUNTS` or `REPOS` had to sit on a single line, because the loader
  read the file a line at a time: a value broken over lines arrived as a bare
  `"` and its other lines were dropped without a word. A value that is a
  bare opening quote, `KEY="` alone on its line, now continues to the line
  that ends with `"`. Each line is trimmed, blank and `#` lines inside are
  skipped, and the entries are joined with single spaces. A line inside that
  looks like an assignment is warned about, since a value left open swallows
  it. A value that never closes is ignored with a warning, and so is
  everything after it in the file. `sandbox.env` is parsed the same way,
  though the lists belong in `sandbox.local.env`. One-line values read as
  before, `KEY="text` with its closing quote missing included; only a bare
  `KEY="`, which used to be stored as `"`, now opens a multi-line value.
- **`project-init.sh` writes two or more extra mounts one per line.** A single
  mount stays on one line.
- **`multiline-env.sh` converts existing projects.** Run from this repository,
  it rewrites the one-line `EXTRA_MOUNTS`, `REPOS` and `PREVIEW_PORTS` in
  every registered project's `sandbox.local.env` one entry per line and backs
  the old file up as `sandbox.local.env.pre-multiline`. `--dry-run` shows the
  change as a diff. It skips a project whose engine copy cannot read the new
  layout yet (run `./sync-to-projects.sh` first), reads every converted file
  back before writing it, never writes through a symbolic link, keeps the
  backup readable by you alone, exits non-zero when a project could not be
  converted, and never touches the shared `sandbox.env`.
### Changed

- **`--version` no longer appends `-dirty` to the engine release.** Deciding
  it meant git reading the engine checkout's index and config, and that config
  can include a file an agent writes when the checkout is mounted: through it
  git ran `core.fsmonitor`, a clean filter, and on a missing commit a fetch that
  ran a remote's `uploadpack` and a credential helper. git now reads nothing of
  the checkout but its objects, on refs read as data in a directory of its own,
  so the release is `v0.7.0-11-g<sha>` whether or not files were edited (bugs
  review GIT-28).

- **Codex installs standalone and updates itself.** The container start used to
  install Codex through npm and reinstall it whenever the registry published a
  new version, because the npm copy's own `codex update` runs a bare `npm install
  -g` and fails on nvm's root-owned prefix. Codex now comes from OpenAI's
  standalone installer, into the group's `~/.codex/packages/standalone`, once.
  `codex update` then re-runs that installer: measured 0.165.0 to 0.166.0 in 15 s,
  and case `700-agent-tools-install-restricted` runs it behind the restricted
  firewall. Rebuild the image to get it. `releases.openai.com` joined the Codex
  allowlist, which is what admits it with `SELF_HEALING_ENABLED=0`. The installer keeps two releases, about 940 MB where the npm
  package was 456 MB. A group's npm Codex is not deleted and is used only while
  no standalone install is present. docs/agent-tools.md has the `rm -rf` that
  reclaims it. Gemini has no such install and is still updated at start
  (feature-gaps review GAP-7).
- **A falsify kill says what the test printed under its `FAIL:` line.** The
  `NOTE|failline` record after a KILLED mutant quoted only the first `FAIL:`
  line, so a ledger entry found KILLED in CI read "a valid owner is applied
  without complaint (rc=1)" and could not say why the helper had exited 1. It
  now adds up to six non-blank lines the test printed under it, to its next
  `PASS:`/`FAIL:` line, joined with ` // ` and cut to 600 bytes (bugs review
  TST-29, still open).
- **CI runs the falsify mutation tier in two jobs.** The single job reached
  its 90-minute cap and was cancelled on 5 of 12 runs, with no verdict;
  `repo-git-reset.sh` alone took 45 of its 77 minutes. It now runs in one job
  and every other target in another, through the new `tests/falsify/run.sh
  --exclude-target <file>`, the complement of `--target <file>`, so the two
  cover the corpus exactly once whatever is added to it. Each job scores the
  survivor ledger against its own run, and `tests/test-falsify-shards.sh` runs
  the CI step once per shard to check that the two cover the corpus exactly
  once. An `--exclude-target` that names no active target is refused, and so
  is an empty `--target` or `--exclude-target`, which used to select the
  whole corpus.

- **A lowercase `on` or `off` in `sandbox.conf` is refused** (bugs review
  BLD-6, BLD-8). `ON` and `OFF` are compared literally, so `c-toolchain=on`
  was silently OFF, `ruby=off` installed a Ruby named `off` on every start and
  `dtctl=on` downloaded a tag named `von`. `./build.sh` and `./sandbox.sh` now
  stop with the corrected line (`ruby=OFF`). A synced project with such a key
  cannot launch until it is fixed.

- **On the day a Node release becomes LTS, the image gets the LTS release before
  it instead of failing to build** (bugs review BLD-9). nodejs.org can list the
  release before its checksums are published, and nvm refuses the binary
  (`Provided checksum to compare to is empty.`): on 2026-10-28 every build
  failed for over an hour. After two such failures the build installs the
  previous LTS release and says so in a `WARNING:`; any other failure still
  fails the build. Docker caches the layer, so `./build.sh --no-cache` later
  picks up the newest.

- **`check_config` is about 25 times faster**, saving about 0.2 s on every
  launch and build (bugs review BLD-8). **`repo.sh list`, `gc` and `reindex`
  make one `docker volume` call** instead of up to three per volume (about 28 ms
  each).

- **Node 26 no longer bundles corepack, and the image does not install it.**
  `npx corepack`, a project devDependency, or `node=24` (Node 24 still bundles
  it) are the ways in; see `docs/components/README.md`.

### Removed

- **`AI_CONTAINER_GROUP=host` is gone, and a launch with it is refused.** It
  mounted your real `~/.ssh`, `~/.aws`, `~/.kube`, `~/.config/gh` and
  `~/.claude` read-write (and `~/.gitconfig` read-only) into the container, where every other group
  gives the agent a copy, and on macOS it half-worked anyway (Keychain-held
  tokens, rvm). The refusal names the replacement: a named group bootstrapped
  once as a copy, `AI_CONTAINER_GROUP=mine AI_CONTAINER_GROUP_INIT=from:host`.
  `from:host` stays; `AI_CONTAINER_HOST_ACK` is no longer read.
  `project-init.sh` refuses a typed `host` and asks again, and
  `migrate-runme.sh` moves a host-group launcher to the default group, saying
  how to start it from your `$HOME`'s credentials. A group directory that is a
  link (to `$HOME`, say), or that is `$HOME` by another route, is refused too.
  **Action needed** for a project made with the `host` group: its
  `.ai-containers/sandbox.local.env` (or, from v0.10.7 and earlier,
  `sandbox.env`) sets `AI_CONTAINER_GROUP=host`; replace it with a group name,
  and for a new group made as a copy add `AI_CONTAINER_GROUP_INIT=from:host` to
  `sandbox.local.env`. `sync-to-projects.sh` names every such project.

### Fixed

- **The agent can no longer lift the restricted firewall through the capture
  daemon** (bugs review RT-13, RT-14). The blocked-traffic daemon runs as root
  and wrote `.agent-blocked/blocked-ips.txt` by name, so a link the agent put
  there made it append addresses to the firewall's own allowlist; it now opens
  each file once, removing a link first, and writes only to what it opened.
  Self-healing trusted any DNS response seen on the wire, and port 53 is open
  to every resolver, so a resolver of the agent's could get any address
  allowed by naming an allowlisted host; an address is now healed only when
  the container's own resolver gives it for that name. docs/security.md had
  said this could not happen.

- **Discovery captures, extracts and reconciles no longer trust what the agent
  left behind** (bugs review RT-15 to RT-17). A `tcpdump.pid` in
  `.agent-discovery` no longer makes the next discovery launch record nothing
  under a banner saying everything is captured; `extract-discovery.sh` no
  longer prints a file a link there pointed at, or a hostname's escape
  sequences, to your terminal; and the tool and Ruby reconciles wait at most
  15 and 30 minutes for the group's lock, rather than forever, so one container
  holding it can no longer stop every later start of the group.

- **`--version` and a sync no longer pass on what the engine checkout's
  writer chose** (bugs review ENV-10, ENV-11). An `engine-version` that is a
  link, or not a regular file, is not read, so a link to a credentials file no
  longer has its first line written into every registered project; and the
  engine version, from that file or from git, and `nvm-version` must be a
  version's characters (`[A-Za-z0-9._+-]`, at most 128), or are reported as
  `unknown` with a `NOTE:`, so no escape sequence reaches the terminal.

- **`repo.sh reset` and `sync` no longer lose work they did not name** (bugs
  review REPO-19 to REPO-23). `reset`'s summary lists the commits of a detached
  HEAD and the submodule repositories in `.git/modules`, counted at risk, and
  `sync` refuses while `.git/modules` holds one. A remote that cannot be cloned
  leaves the repo untouched, its working copies included, with the reason in
  the summary, where it said "LOCAL reset", removed the working copies and
  ended "OK". `inspect` no longer runs git over a repository inside the
  checkout, which could hang every `reset` of the volume, and `reset` writes the
  remote's bytes whatever untracked `.gitattributes` the checkout held.
- **`repo.sh` says what it could not do** (bugs review REPO-24 to REPO-27).
  `sync --all` and `reset --all` go on past a repo they cannot sync or reset and
  name each one at the end, with a non-zero exit; `rm` names a volume docker
  would not remove and keeps its registry line; `add` refuses a source holding
  `|`; and a first clone that fails removes the volume it made, so the next run
  seeds it again.
- **`verify-on-host.sh` fails a `PHASES` that names no phase.** A `PHASES` of
  only whitespace was set, so not defaulted, and named nothing: the run checked
  nothing and reported `RESULT: PASSED`. It is now a recorded failure. Phases
  separated by a newline or a tab, which passed that check and then ran none
  but Phase 0, now run, and a glob is read as written. `PHASES=0`, the
  environment banner alone, still passes (bugs review TST-38).
- **The weekly nvm update takes the release tag as data.** The tag from
  nvm-sh/nvm's latest release was pasted into the job's script and a `sed`
  program unchecked, in a job that can write to the repository. A tag that is
  not `vX.Y.Z` is now refused, and the update step takes it through `env:`
  (bugs review TST-39). Its pull request is opened with an `NVM_BUMP_TOKEN`
  secret where the repository has one, so that its checks run: one opened with
  `GITHUB_TOKEN` starts none until it is reopened (feature-gaps review GAP-27).
- **The hermetic suite runs from a path with a space.** `tests/run-all.sh` split
  every test's path at the space and ran each half (bugs review TST-40).
- **`tests/test-code-references.sh` checks every spelling of a citation.** File
  and snippet inside one pair of backticks, and a backticked file before a
  backticked snippet, were not checked, and nor was either one split across
  lines. They are now, outside the review logs, which quote in them the code
  each entry found wrong (feature-gaps review GAP-25).
- **`project.sh rm` and `mv` no longer take a directory here for another
  project of its name.** A bare name was matched against the registered
  projects' basenames even when it was an unregistered directory in the
  current one, so `./project.sh rm api --yes` beside an unregistered `./api`
  removed the registered project `api` elsewhere, working copies and all. Such
  a name is now refused, naming both; a path (`./api`) picks one. `mv` still
  takes the registered one where it is gone (moved by hand) or where the
  directory here is its destination, and a registered project reached by
  another path to the same directory, a bind mount's, is found (bugs review
  PRJ-13).
- **An interrupted `project.sh mv` can be finished.** Interrupted while it
  removed the old `.ai-containers` after a move across filesystems, it undid
  the new working copies and said to run it again, which then refused because
  both directories existed. Once `.ai-containers` is in place at the new
  directory, it now keeps the new working copies, names what is left of the old
  directory to remove where there is one, and running `mv` again finishes the
  move, on one filesystem too (bugs review PRJ-12).
- **`project.sh mv` names two working copies that would share a name.** Two
  copies of one repo, launched through a link to the project and through its
  real path, both mapped to one new name: the second failed after the question,
  undoing the first, on every run. This is now refused before the question,
  naming both (bugs review PRJ-14).
- **`group.sh gc` and `rm` keep another home's Ruby volume, within a stated limit.** On a docker several homes
  share (Docker Desktop's, by every WSL distro), a group directory missing here
  may be another home's group, and `gc` removed its volume. A Ruby volume now
  carries the `ai-containers.owner` of the home that made it, and `gc` takes
  only this home's; another home's, and one made before the label, are kept and
  named, and `--all` takes them too, still named. `group.sh rm` keeps a volume
  another home made and removes this home's directory. Neither reads a docker
  that cannot list its containers as one none uses, nor one that cannot be
  reached as one with no volume, and `gc` exits 1 when it skipped a volume it
  could not judge. `group.sh list` names orphaned volumes when no group
  directory is left, where it said only that there were no groups; with docker
  unreachable it says that it cannot tell, and exits 1. A launch that mounts another home's volume says so, and
  `docs/troubleshooting.md` says how to keep homes apart with
  `REPO_VOLUME_PREFIX`. The limit: a group of the same name in two homes still
  shares one volume, which the home that made it can remove from under the
  other. Every volume made before
  this change is unlabelled, so collecting one now takes `--all` (bugs review
  PRJ-16).
- **What a launch keeps is no longer a group.** The files a launch keeps from a
  protected git file's place went to `~/.ai-containers/restored`, which
  `group.sh` listed and removed as a group, `project-init.sh` offered, and
  `AI_CONTAINER_GROUP` selected. They now go to the hidden
  `~/.ai-containers/.restored/`, a name no group can have, and `restored` is a
  group name like any other. An earlier launch's `restored` directory is still
  listed as a group: move what it holds into `.restored`, or remove it (bugs
  review PRJ-18).
- **`ai-containers-report.sh` renders what it reads from a project.** Values
  from a project's `sandbox.env` reached the terminal with their escape
  sequences, and a tab in one shifted every later `--tsv` column. Control
  characters are now replaced, as the launcher replaces them (bugs review
  PRJ-15). So is the path in the `NOTE:` that `--version`, a report or a sync
  prints for an `engine-version` it does not read, which printed the project's
  directory names as they were.
- **A working copy whose seeding failed is no longer mounted.** A `:rwcopy`
  working copy is seeded once, by a copy from the repo's volume, and from then
  on an existing one is taken as seeded. When that copy failed (the image not
  built yet, an interrupt, a full disk), the volume stayed, and every later
  launch mounted it, empty or in part, with no word. The volume is now removed
  when the copy fails or the launcher is stopped during it. A seeding is also
  recorded on the host, per docker daemon, before the volume is made, and the
  record goes only once the copy has finished. So a launcher killed outright,
  or a VM stopped under it, leaves a record, and the next launch removes that
  volume, never mounted, and seeds it again. A second launch seeding the same
  working copy at once is refused, rather than copying into the first one's or
  mounting its half copy. An image not built is named before any volume is
  made (bugs review LNCH-31). A volume an earlier failure left has no record
  and is still mounted: if the working copy a launch's `REPO:` line names is
  empty or incomplete, remove that volume alone, `docker volume rm <name>`, and
  launch again.
- **A repo named `ro`, `rw` or `rwcopy` keeps the mode written.** A `REPOS`
  entry with no mode was told by its mode equalling its name, so `rw:rw`
  mounted the repo read-only and `@rw` was refused as a read-only working
  directory (bugs review LNCH-34).
- **On WSL's drvfs and SMB, a pointer inside a writable mount is mounted
  again.** Since every mounted host path joined the launch's checks (LNCH-27),
  a `DOCS_PATH`, `VAULT_PATH` or other pointer inside an `EXTRA_MOUNTS`
  directory there was refused as a read-only bind that an 8.3 name gets round.
  It is a mount of its own, not a bind below the writable one, and is no
  longer judged so (bugs review LNCH-30).
- **The entrypoint renders the name of a mount it refuses.** A mount found
  swapped at container start was named with its control characters as they
  were, and the name holds directories the agent chose. They are replaced as
  the launcher replaces them on the host (bugs review LNCH-33). Takes effect
  after a `./build.sh`.
- **On Colima, the launch checks are read through held directories too.** The
  ids recorded for the container's own check are read in Colima's VM from the
  directory that holds each path, while it is held, as on a Linux host, so a
  directory a concurrent container swaps for a link at that moment is refused;
  the host paths a launch mounts are recorded there as well (platform issues
  PLAT-11).
- **On macOS, a directory that blocks a pointer's way is found however the
  pointer spells it.** A pointer written with the mounted directory in another
  case, or through `/System/Volumes/Data`, reaches the same directory; the
  directory made unsearchable on its way is now read-only whole and named, as
  it is for one spelled as on disk (bugs review GIT-98).

- **`repo.sh gc` keeps another home's working copies.** It removed every
  `:rwcopy` working copy by default, and on a docker daemon several homes
  share (Docker Desktop's, by every WSL distro, or several users') that took
  another home's, unpushed work and all. It now reads each copy's
  `ai-containers.owner` label and removes only this home's by default.
  Another home's copy, and an unlabelled one (made before the label, so
  possibly another's), are listed and kept unless `gc --all` is given; every
  copy made before this release is unlabelled, so the first clean-up takes
  `--all`. `repo.sh list --copies` shows each copy's owner. Asking makes no
  `project-id.key`.

- **`repo.sh` prints what a volume label holds with its control bytes
  replaced**: `list`, `list --copies`, `gc`, `reindex`, and the summaries and
  refusals that name another repo's label. And `reindex` leaves out, saying
  so, a volume whose labels `repos.conf` cannot hold as written (a name that
  is no repo name, a type other than git or path, a source holding `|` or a
  line break): the registry is one line per repo, split at `|`.

- **`project.sh mv` reads `EXTRA_MOUNTS` and `REPOS` from your shell too.**
  The launcher reads an exported `EXTRA_MOUNTS` or `REPOS` over the project's
  `sandbox.local.env`, and `mv` checked only the file: a `<new-dir>` whose
  basename an entry in the shell's list also has passed, and every launch
  from it failed. `mv` now checks both lists for that clash and for relative
  entries. And when the shell's `EXTRA_MOUNTS` does not mount the old
  directory read-write, the line `mv` adds to `sandbox.local.env` is not the
  one the launcher reads: `mv` says so before the question and again at the
  end, since it cannot change your shell.

- **`verify-on-host.sh` runs the bash-floor suite from a git worktree.** The
  floor container mounts the checkout alone, and a linked worktree's `.git`
  names its git directory under the main checkout's `.git`, outside that mount,
  so git in the container found no repository and the floor suite died at its
  first git call (exit 128). Phase 5 now gives the container that git
  directory too, read-only like the checkout, at the path the `.git` names, and
  so for a `.git` link; a relative one that stays inside the checkout needs
  nothing more. What it cannot give fails the phase before docker, naming why:
  a submodule checkout, or any git directory that sets `core.worktree` (it
  leads back to a checkout the container has at `/w` instead; run it from the
  superproject or a clone), a relative pointer out of the checkout or through
  a link with an absolute target, one with `.` or `..` in it, and one outside
  the git directory git uses. What a `.git` holds is printed with its
  control bytes replaced.

- **On macOS, a directory the agent made unreadable is caught again.** A
  read-only mount inside a writable one whose root you cannot list, and a
  directory that blocks a pointer's way, are judged by who owns them and
  their mode, read with `stat`: BSD `find` said nothing about a directory
  at mode 000, so on a Mac they were passed over (bugs review LNCH-28). And
  with `SANDBOX_UID` set to another uid, a directory of yours you cannot
  list counts as the agent's too: on Colima's file share what the agent
  makes shows up as yours, and it can restore the mode later (LNCH-25).

- **A checkout named through a link outside the mounts is protected when it
  cannot be searched.** A checkout the agent has made `chmod 000` is mounted
  read-only whole and named, with the `chmod` that restores it, so that it
  cannot be pointed at a repository of the agent's in the next session. The
  directory was looked for along the path as a worktree's `gitdir` or a
  `core.worktree` writes it: written through a symlink that lies outside
  every mount, it was found under no mount and was neither mounted nor
  named. The path is now followed as the kernel follows it (bugs review
  GIT-96).

- **A `core.worktree` too long for the launcher to enter refuses the launch.**
  git follows an absolute `core.worktree` one directory at a time, whatever its
  length; the launcher entered it in one step, which fails past the length a
  path can have (4096 bytes on Linux, 1024 on macOS). The checkout git used
  was then unknown to the launch: the submodules its index records were not
  looked for, and one under `node_modules` or `vendor` stayed writable, with
  only `no worktree is known` printed. A `core.worktree` of more than 1000
  bytes that cannot be entered now refuses the launch, naming the config file
  and the length. One that can be entered is followed as before (bugs review
  GIT-101).

- **A `core.worktree` set to nothing no longer has a launch change what git
  does there.** git takes an empty `core.worktree` for one that is set, and
  refuses every command in that repository (`cannot chdir to ''`). The
  launcher took it for unset and made its `./` placeholder, beside which git
  ignores the value: the repository worked again, and used with `--git-dir`
  took the current directory for its work tree. Such a repository now gets no
  placeholder, as any other whose `config` sets `core.worktree`; its config
  and hooks are protected as before. A placeholder an earlier launch made
  there is named at the next launch, with the command that removes it; to
  keep the repository working, remove the empty `core.worktree` from its
  `config` instead (bugs review GIT-104).

- **A linked worktree's checkout behind a directory you cannot search is
  protected when the common config names it.** With
  `extensions.worktreeConfig` on, a linked worktree takes the repository's
  `core.worktree`, and a relative one from its own git directory. Where a
  directory on that way could not be searched (the agent can `chmod 000` one
  it owns) and lay where the scan does not look, under `node_modules` say, it
  was neither mounted read-only nor named, though one blocking a git
  directory's own `core.worktree` already was. It now is, with the `chmod`
  that restores it (bugs review GIT-103).

- **A very long `core.worktree` or `gitdir` no longer costs every launch minutes.**
  The search for the directory that blocks such a path took the path apart a
  component at a time, copying what was left at each step, so its cost grew
  with the square of the path's length. A `core.worktree` of 16 KB, which an
  agent can write into the config of a repository it makes, cost every later
  launch a minute, and one of 64 KB did not finish in two minutes. The path
  is now split once, and that launch takes three seconds. The cost still grows
  with the path's length, and nothing bounds it yet (bugs review GIT-97,
  GIT-101).

- **The check after a session no longer names a directory the agent cannot
  reach**, such as a submodule of yours at mode 000 when the agent runs under
  another id, as a repository the session made (bugs review GIT-99). **A `.git`
  file in a mount no longer brings back a warning** about an unreadable index of
  the repository the mount lies in, outside every mount (GIT-100).

- **A dangling `.git` link no longer hides the bare repository a mount lies
  in.** git cannot follow such a link, takes it for no `.git`, and uses the
  directory itself where that is a bare repository; a git before 2.54 does the
  same for a link that loops and for a FIFO. The launch asked the directory
  only where there was no `.git`, or one that is a directory and no
  repository: with such a `.git` there, which an agent can make in a writable
  mount, the bare repository's `config` and `hooks/` were left writable in the
  outer mount, and one outside every mount was not checked (bugs review
  GIT-95).

- **A concurrent container can no longer swap a mounted directory under a
  launch.** Docker resolves each bind's source again, seconds after the
  launcher checked it. A second container running at that moment with the
  tree writable could move a mounted directory aside and put a link in its
  place, and docker followed the link. Every host path a launch mounts (the
  working directory, `EXTRA_MOUNTS` entries, a repo's bind source,
  `VAULT_PATH`, `SPECS_PATH`, `DOCS_PATH`, `ARCHITECTURE_REPO_PATH`) is now in
  the list the container's entrypoint checks against what docker really
  mounted, and a mismatch refuses the start. On a Linux host every entry of
  that list, the read-only overlays and pins included, is now recorded from
  its parent directory while that directory is held, so a swap made at the
  very moment of recording is refused too. Not covered: Colima, whose flow is
  unchanged, and macOS with Docker Desktop, where that check was already
  skipped. A mounted path on a filesystem that renumbers inodes (sshfs, some
  CIFS mounts) may now be refused on occasion. Because a mounted host path is
  now checked, an open-mode launch that mounts any host path (a working
  directory, an `EXTRA_MOUNTS` entry, a pointer) gets the verify mount too, so
  Docker Desktop prints its one-line `NOTE:` about device and inode there as
  it does in the other modes (bugs review LNCH-27).

- **A mounted host path reached through a link the agent can repoint refuses
  the launch.** `VAULT_PATH`, `SPECS_PATH`, `DOCS_PATH`,
  `ARCHITECTURE_REPO_PATH`, an `EXTRA_MOUNTS` entry, the working directory and
  a repo's bind source are resolved afresh at every launch. Where the path
  passed through a symlink inside a writable mount (pnpm's
  `node_modules/<pkg>` is one), the agent could replace the link in one
  session, and the next launch mounted whatever it then led to: any directory
  of the host, writable for a read-write mount. Pointed at nothing, a pointer
  was reported as a directory that does not exist. Such a path, and one that
  steps out (`..`) of a directory in a writable mount, is now refused, naming
  the link or the directory. **This stops a launch that used to work:** give
  the path without that step. A path through a link loop, which only "did not
  exist", is refused too. The refusal does not print where the link leads as the path to
  use, because the agent may have chosen it; look first (`ls -l`). A link
  that no writable mount of the launch holds, or in a read-only one, is
  followed as before (bugs review LNCH-26).

- **A git directory outside the mounts that two checkouts use with two
  different configs is checked with both.** One with a `commondir` of its own,
  named by one checkout's `.git` and by another worktree's `commondir`, was
  checked with whichever config the launch met first, depending on the order
  of the mounts, and a `core.hooksPath` the other checkout's git follows went
  unnamed (bugs review GIT-94).

- **In restricted mode, a `git clone` from GitHub is no longer blocked on first
  contact in an image without Copilot.** GitHub answers from several addresses,
  and the ranges it publishes for them were allowed only when `copilot=ON`;
  every other image knew `github.com` by whatever address DNS had last given,
  so a Claude Code plugin install could fail on its first connection. The
  web, API and git ranges are now in the base list for every image, refreshed
  from `api.github.com/meta`. Every GitHub service that answers from those
  ranges is thereby reachable from every image, the Copilot API and
  `*.github.io` among them. `cafe.github.com`, which `gh` calls, is named in
  the GitHub CLI fragment. **Rebuild the image** to get them (bugs review
  BLD-11).

- **A repository whose `config` sets `core.worktree` keeps its work tree.**
  The `commondir` placeholder the launch makes in every repository it protects
  had git ignore that setting, so `git --git-dir=…` (a "dotfiles" repository,
  say) took the current directory for the work tree, where `add`, `checkout`
  or `reset --hard` would act on the wrong files. No placeholder is made there
  now; one an earlier launch made is named, with the command that removes it, and
  a `commondir` the agent makes there is named when the container exits (bugs
  review GIT-73).

- **A bare repository a mount lies in is protected, and a common directory a
  session makes of a linked worktree's directory is named.** git finds the
  repository a mount lies in by asking each directory on the way up whether its
  `.git` is one, and then whether the directory itself is one; the launch asked
  only the first, so a bare repository there, under another mount's
  `node_modules` say, was neither protected nor named, and git in the mount ran
  what the agent wrote in its `config` (bugs review GIT-72). The check after a
  session read no `config` of a common directory the launch had seen, though
  the launch bound none for a linked worktree's directory: one the session made
  the common directory of a new one ran a program with nothing named (GIT-71).

- **A repository under a mount's `node_modules` that a linked worktree
  outside every mount takes for its common directory is read-only.** git
  takes that repository's `config` and hooks for the worktree's checkout in
  the mount, but the launch looked for it only where the mount's scan goes,
  and the scan skips `node_modules`, so the agent could write a
  `core.fsmonitor` there that your host's git ran. It is now protected, and
  one not there yet is named (bugs review GIT-65). A directory a `commondir`
  or `.git` file names that is not a git directory yet, or not there, is
  checked again when the container exits, and named if the session made it a
  repository that runs something, under `node_modules` and without a `HEAD`
  too (GIT-63).

- **A `commondir` git does not write refuses the launch.** A git directory's
  `commondir` names the directory whose configuration and hooks git takes for
  it. One other than `./` was refused only in a repository's own git
  directory beside a `config`; elsewhere the launch followed it. With no
  `config`, one leading back to the directory had nothing made or bound there,
  and in any git directory one could be steered to a config the agent wrote:
  a spelling git and the kernel resolve apart (`HEAD/..`), a step through a
  directory the agent later swapped for a link, a directory it filled later.
  A `commondir` link, dangling or not, was only named. Your host's git then
  ran that config at the next `git status`. git writes a `commondir` only in a
  linked worktree's directory, as `../..` (libgit2: that directory's full
  path), naming the repository's git directory. Anything else, and any link,
  now refuses the launch, naming the file and what to do about it.
  Linked worktrees, submodules and separate git directories as git makes
  them are unaffected, and so is libgit2's form of a worktree's `commondir`;
  a libgit2 worktree whose repository has moved is refused (bugs review
  GIT-62, GIT-64, GIT-67).

- **A common directory named from outside the mounts must be a repository's
  own.** A git directory outside every writable mount whose `commondir` named,
  inside one, a linked worktree's directory (one with a `commondir` of its
  own), let the launch go ahead with that directory's `config` neither made
  nor bound, and git took it as the common directory: your host's git read
  the config the agent wrote there. Such a `commondir` now refuses the launch,
  saying to point the outside one at its repository's own git directory
  (bugs review GIT-68).

- **A git directory whose `objects` or `refs` is a file is protected.** git
  takes a directory for a git directory when it can reach `objects` and
  `refs`, an executable file as well as a directory, and a reftable
  repository works with `refs` one. The launcher wanted directories, so a bare
  repository or a separate git directory so made in a writable mount was
  neither protected nor named, and your host's git ran the config the agent
  wrote there. They are now taken whatever they are, which is more than git
  takes, and the check after the session reads the config git reads for a
  directory a `commondir` names (bugs review GIT-69).

- **A refusal over a `commondir` no longer tells you to remove one git wrote.**
  The launch refused, rightly, a layout the agent had shaped, and printed an
  `rm` of a file chosen by what the directories held, which the agent writes.
  With `objects` and a `config` planted in a linked worktree's directory and
  the repository's own `objects/` moved aside, that file was the `../..` git
  itself wrote there: once removed, your host's git read the planted config,
  and the next launch started. What a refusal says to do is now built from a
  few fixed parts, chosen by where the directory lies and by which check
  failed, never by what it holds. In a `worktrees/<name>` directory the
  command printed writes `../..` back and removes nothing else. Elsewhere,
  where the launch knows that no read-only overlay covers the directory, it
  removes the `commondir`, and says that git then reads the `config` and
  `hooks/` beside it. A git directory is only ever to be moved out, never
  removed.
  Under a `refs/` or `logs/` directory no command is printed: a branch named
  `commondir` in a bare repository is such a file, and the old `rm` deleted
  the branch. None is printed under a read-only overlay either. Each command
  enters the directory physically and runs only there, so a link swapped in
  by a container still running is not followed; it needs bash or zsh (bugs
  review GIT-70).

- **A linked worktree whose `commondir` was swapped for a link or a FIFO no
  longer slips past the launch.** A linked worktree's directory holds no
  objects, so with its `commondir` a dangling link, in a bare repository or
  in a checkout once the `gitdir` beside it was gone too, the launch did not
  take it for a git directory, bound nothing of it and said nothing; the
  session then made the link's target, and git in that worktree's checkout on
  the host ran the agent's configuration. Every directory under a git
  directory's `worktrees/` is now checked whatever it holds: such a
  `commondir` refuses the launch, and a directory with none gets a
  placeholder, so none can be made later. A `worktrees` that is itself a
  symlink, or a symlink in it, refuses the launch too. Where the scan already
  reached a repository, the worktrees git made are mounted exactly as before;
  a git directory reached only through a `.git` file (under a pruned
  `node_modules`, or in another mount) had none of its worktrees' directories
  bound, and now has (bugs review GIT-78).

- **A branch or a file named `commondir` no longer refuses every launch.** Any
  regular file by that name made its directory a git directory to the
  launcher, which then refused it, since git writes no such `commondir`: a
  branch or tag named `commondir` in a bare repository, a plain file of
  yours, and one in the directory above a mount. With no `HEAD` beside it,
  such a file now counts only when it holds the launcher's own placeholder,
  or lies where git keeps a linked worktree's directory
  (`worktrees/<name>/`). git takes no directory without a `HEAD`, so nothing
  git uses at that moment is left out. A remote-tracking branch named
  `commondir`, which has the remote's `HEAD` beside it, is still refused.
  A tree holding more such look-alikes than `SANDBOX_GIT_MAX` is refused,
  since each takes a read to turn down (bugs review GIT-79).
- **Remote-tracking refs named `HEAD`, `objects` and `refs` are no longer
  taken for a repository.** In a bare repository, a remote whose `HEAD` is set
  and that has branches `objects` and `refs` left three loose refs that
  passed for a git directory; the launch wrote `commondir`, `config` and
  `hooks/` among them, and `git gc` then failed. They are passed over where
  git itself turns them down. A repository this happened to: remove those
  three from `refs/remotes/<name>/` on the host (bugs review GIT-74).
- **A repository whose `config` sets `core.worktree` stays protected when a
  session hides its `HEAD`.** Such a repository gets no `commondir`
  placeholder (GIT-73, above), and the placeholder was what found a protected
  git directory again once its `HEAD`, `objects/` or `refs/` had been moved
  aside: the next launch bound nothing of it, and the session could write its
  `config`. It is now found by the `config` and `hooks/` the launch binds
  there (bugs review GIT-85).
- **A refusal that tells you to remove a linked worktree's `gitdir` now says
  what that costs and what to write in its place.** Left removed, `git gc`
  deletes that worktree's directory, its `HEAD`, index and own refs with it.
  For a checkout's `.git` file it says that removing it detaches the
  checkout. No new command is printed for either (bugs review GIT-82).
- **A launch past `SANDBOX_GIT_MAX` refuses at once.** It read the identity of
  every directory it had found first, and a tree with 20,000 planted ones
  took over a minute and a half to be refused (bugs review GIT-84).
- **A `.git` file that names a directory in another writable mount which is
  no git directory is now named at launch**, and looked at again when the
  container exits; it was passed in silence, and a session that made that
  directory a repository went unnamed (bugs review GIT-86).
- **`config.worktree` is made empty and bound read-only in every repository,
  whatever `extensions.worktreeConfig` says.** It was made only where the
  extension was on, so with it off a session could write one, setting
  `core.fsmonitor` say; the next launch bound it as it was and named nothing,
  and the host's git ran it once anything turned the extension on — a
  `git sparse-checkout set` of yours does. It is now walked whatever the
  extension says, and in a repository an earlier engine protected, one that
  holds something is named once. Upgrading: a project that tracks a bare
  fixture repository gets `<fixture>.git/config.worktree` too, so add it to the
  `.gitignore` lines `commondir` and `config` already have there; a `.git` of
  yours made read-only, which launched before, is refused until it is writable
  for you (as for the other files the launch makes, GIT-48); each repository
  costs one more bind mount, about 50 ms of every start on Docker Desktop
  (bugs review GIT-81).
- **A repository under a read-only overlay — inside a launcher directory, or
  under another repository's `hooks/` — is named once.** It gets no binds of
  its own and never reached the report a first protection makes, so the keys
  its config sets that make git run a program, and its hooks, were never
  named: a repository a session made inside a directory it also made a
  launcher (two empty files do) was named when the container exited, and not
  again. The first launch that sees one now names them, as a first
  protection does (bugs review GIT-80).
- **A submodule's `lfs/`, `annex/` and `svn/` are no longer taken for git
  directories.** git-lfs, git-annex and git-svn keep them inside the git
  directory they serve, and under `.git/modules` each passed the test that keeps
  a submodule's git directory protected with its `HEAD` moved aside: the launch
  made `commondir`, `config`, `config.worktree` and `hooks/` in each and bound
  them, four or five mounts apiece. One that an earlier launch filled so keeps
  being taken while its `commondir` or `config` is there: remove the four
  together, once no container uses the repository (bugs review GIT-75).
- **Two refusals no longer print or imply a step that can do harm.** For a
  `HEAD` that is no regular file the launch printed a `printf … > HEAD`, which
  waits at a FIFO and writes through a link; it now prints no command and says
  what to write, by where the directory lies (a linked worktree's own branch, a
  submodule's commit, else the branch it was on), and to read first the
  `commondir` there and the `config` and `hooks/` git then takes (bugs review
  GIT-76). The refusal for a file with a second hard link now says to keep the
  name git reads, to copy apart another name in a git directory, a hook, a
  checkout's `.git` file or a file of yours, and to remove only one that is
  none of these (bugs review
  GIT-77).
- **A git config of very many keys no longer refuses every launch.** The keys
  that make git run a program were read from every entry in a loop under the
  read bound, and 300,000 aliases refused each launch as "the host may be
  busy". git now lists only those keys, 1200 a file at most, and the cut is
  named; a checkout's `remote.origin.url` is read the same way (bugs review
  GIT-89). A `core.worktree` set in `config.worktree` is named with them
  (GIT-88), and a repository whose path holds a newline is named once, not at
  every launch (GIT-90).
- **A git config key whose subsection is not valid UTF-8 is named and judged.**
  Under a UTF-8 locale neither git's key pattern nor bash's matched it, so a
  `filter` or an `includeIf` so named went unnamed and unjudged; the launcher
  now lists a config's keys in the C locale (bugs review GIT-91).

- **On Ubuntu 26.04, a path that is not UTF-8 is read again.** Its default
  `timeout`, uutils', refuses such an argument and runs nothing, so every read
  the launcher bounds came back empty for a directory named with such a byte,
  and a launch could be refused, or a pointer not followed. The launcher now
  uses GNU's `gnutimeout`, which Ubuntu ships beside it, or no bound, and a
  bound that runs nothing refuses the launch (bugs review GIT-66).

- **A repository or launcher that two writable mounts expose is read-only
  through both.** Each mount's scan protected what it found in that mount's
  view alone. With an outer `EXTRA_MOUNTS` directory holding the primary under
  a `node_modules`, or deeper than the outer scan reaches, the primary's
  `.git/config` and `hooks/` stayed writable at the outer mount's path, while
  the launch said they were read-only. So did a `.git` file there and another
  project's launcher. Whatever one mount's scan finds is now protected in
  every other writable mount that exposes it (bugs review GIT-51). Each place
  counts toward `SANDBOX_GIT_MAX` and `SANDBOX_LAUNCHER_MAX`, so a launch close
  to either limit may now need it raised.

- **A `.git` file or link that no scan reaches is protected too.** A `.git`
  file or link between an inner mount and the outer writable mount that holds
  it, past the outer mount's scan, chooses the repository your host's git
  uses there; the agent could rewrite the file or plant the link, and the
  link was not named. The file is now read-only in the outer mount's view, and
  the link named. A linked worktree's checkout reached only through its
  `gitdir` (under `node_modules`, say) now has its `.git` taken too: a file
  read-only, and the repository it names protected, whatever it names; a link
  named; a directory protected as a repository. A `gitdir`
  whose checkout does not name the worktree back no longer silences "no
  worktree is known" (bugs review GIT-55, GIT-57, GIT-58).

- **A linked worktree checked out in another writable mount has its `.git`
  read-only there.** A worktree of the primary's repository checked out in an
  `EXTRA_MOUNTS` directory, past that mount's scan (under its `node_modules`,
  say), was reached only through the worktree's `gitdir`, which was followed
  only inside the primary's mount. Its `.git` stayed writable, for the agent
  to point at a repository of its own, whose hooks your host's git would run
  there. It is now taken in that mount's view as one there is: a file bound
  read-only and followed, a link named, a directory protected as a repository
  (bugs review GIT-59).

- **A checkout behind a directory the agent made unsearchable is protected.**
  The agent owns the directories it can write and can `chmod 000` one. Under a
  pruned `node_modules`, `vendor` or `target`, where the scan does not look for
  unlistable directories, a linked worktree's checkout, a submodule the index
  records or one its `core.worktree` names behind such a directory was neither
  bound nor named, and in the next session the agent could restore the mode
  and point its `.git` at a repository of its own. The first directory on the
  way that you cannot search is now mounted read-only whole, with a `WARNING:`
  naming the `chmod` that restores it, as the scan does for one it finds (bugs
  review GIT-60).

- **A checkout's `.git` directory a decoy names first is protected.** A `.git`
  file, or a planted worktree `commondir`, naming a checkout's `.git` directory
  whose `HEAD` or `objects/` an earlier session moved aside marked it seen with
  a warning that it is no git directory, and the worktree's `gitdir` then
  skipped it. A `.git` directory now counts as one whatever it holds, as the
  scan counts it, and so does a submodule's embedded one (bugs review GIT-61).

- **The repository above a mount is the one git uses.** Walking up from a
  mount, the launcher stopped at a `.git` directory that is no git directory,
  which git passes over, and passed over a `.git` link to a `.git` file, which
  git reads, so it judged the wrong repository or none (bugs review GIT-52).
  Both need the `.git` outside every writable mount, a layout of your own.

- **A repository mounted read-only inside a writable mount is protected
  there.** A `DOCS_PATH` or `ARCHITECTURE_REPO_PATH` under a writable mount's
  `node_modules`, say, is writable through that mount, and was not scanned
  because its own mount is read-only: its `.git` config and hooks stayed
  writable at the outer mount's path (bugs review GIT-56). So did a launcher
  there, its `sandbox.sh` the host runs next (bugs review LNCH-24).

- **Such a mount is protected when its own root cannot be listed, too.** A
  read-only mount inside a writable one whose root you cannot list was passed
  over in silence, so an agent could make the directory unlistable in one
  session and, in the next, restore the mode and write the `.git` config or the
  launcher your host runs. The root is now read-only whole in the writable
  mount's view, with a `WARNING:` naming the `chmod` that restores it, and the
  launch is refused where you can search it but not list it and the agent could
  have written into it. A `VAULT_PATH`, `SPECS_PATH`, `DOCS_PATH` or
  `ARCHITECTURE_REPO_PATH` that you are not permitted to reach, behind a
  directory you cannot search, now refuses the launch: it was reported as a
  directory that does not exist, and left unmounted and unprotected. **This
  also stops a launch that used to warn:** a pointer exported in your profile
  that leads into a directory you may not enter (another user's home) is
  refused until you unset it or fix the path. One that really is not there
  warns as before (bugs review GIT-93).

- **Fewer false "no worktree is known" warnings.** It was said for a linked
  worktree whose checkout is in another writable mount, though that mount's
  scan read its index and protected its submodules. For one whose checkout was
  deleted and never pruned it is still said, since a `gitdir` the agent
  rewrote looks the same, but now with the `git worktree prune` that stops it
  (bugs review GIT-54).

- **A linked worktree made with `git worktree add --relative-paths` is
  followed to its checkout.** Git 2.48 and later can write a worktree's
  pointers relative. The launcher took the `gitdir` only absolute, so a
  submodule in such a checkout under `node_modules` stayed writable, with a
  "no worktree is known" warning (bugs review GIT-53).

- **A GitHub outage of a few minutes no longer fails graphify's install or the
  wkhtmltopdf layer.** While a dependency has no wheel for the image's Python,
  graphify installs on the previous minor, which uv downloads from GitHub, and
  uv gave up after 3 retries (~10 s); the build's wkhtmltopdf `.deb` gave up
  after 10 s too. Both failed the nightly on 2026-11-08. The Python download now
  runs on its own, retried for ~3 min (a `UV_HTTP_RETRIES` you set wins), and the
  `.deb` for 256 s with exponential backoff. The wkhtmltopdf change makes the next
  `./build.sh` rebuild from that layer on.

- **npm no longer tells you to run a command that fails.** Its "New major
  version of npm available! … run `npm install -g npm@…`" notice asked for what
  nobody in the container can do (see `npm=` above). The image sets
  `NPM_CONFIG_UPDATE_NOTIFIER=false`; a value in `container.env` wins. Last in
  the Dockerfile, so the next `./build.sh` rebuilds only that.

- **Installing graphify or mkdocs at container start no longer warns
  `Failed to hardlink files`.** uv's download cache is in the container and
  the tools are in the group's folder, two filesystems, so uv always fell back
  to copying, and said so on every install. The installer now asks uv for a
  copy (`UV_LINK_MODE=copy`; one you set wins). The script is baked into the
  image, so the next `./build.sh` brings it.

- **`repo.sh reset` no longer refuses a sound repository at random.** The git
  helper read the status of its search for nested repositories with
  `wait "$!"` on a process substitution, which in bash 5.1 to 5.3 reports
  failure now and then under load once the search is done, though it went
  fine: `cannot check …: find could not search all of it`. The failing
  `wait` was measured in the seed image's bash, today's and the alpine 3.20
  one an older seed image still has; a second run would normally succeed. The
  status now travels in the search's own output. It showed first in CI's
  falsify runs (bugs review TST-29).

- **`--version` no longer reports an unknown engine at random.** It reads the
  checkout's refs and asks git through a bounded helper that took each
  command's status from a `wait` on a process substitution, the same `wait`
  that bash 5.1 to 5.3 report failed now and then under load (TST-29). So
  `--version` could say `unknown`, and a sync could drop a project's recorded
  version until the next one. Each command now runs as a background job writing
  into a FIFO of its own (bugs review GIT-50).

- **`kiro=ON` builds again with Kiro CLI 3.x.** Since 3.1.0 (2026-11-05) the
  Linux packages ship `kiro-cli` alone, without `kiro-cli-chat` and
  `kiro-cli-term`. The layer copied the three in a loop whose `[ -f ] && cp`
  returned 1 for the last, missing one, so a successful install failed the
  build with `ERROR: kiro-cli not found after install`. The two extra binaries
  are now optional. The integration suite's `agents` image now builds with
  `kiro=ON`, the only agent it left out, so CI catches the next such change.
- **A long git config key no longer stalls a launch.** Each entry the
  launcher reads from a protected repository's config was split from its key
  by a pattern quadratic in the key's length: three planted `includeIf`
  conditions of 64 KB took a launch from 2 s to 19 s, or had it refused. The
  split now looks at no more than 257 characters, and a key over 256 is not
  split, its include not followed, with the walk's `WARNING:` (bugs review
  GIT-49).

- **`repo.sh`, `extract-discovery.sh`, the rvm migration and `verify-on-host.sh`
  bind a host path holding `:` too.** Each handed docker its host path with
  `-v`, which splits at every `:`, so `repo.sh add` of such a directory, a git
  seed under a `$HOME` holding one, or an extract from a launch directory
  named with one failed at docker; a path that is not valid UTF-8, which the
  CLI rewrites, is refused instead of seeding an empty volume. The launch's
  verify directory now lies under the physical `~/.ai-containers` (bugs review
  LNCH-23).
- **A registered repo whose source path is not UTF-8 is read back whole.**
  GNU grep took its registry line for binary, so the lookup came back empty:
  a `sync` or `reset` copied the current directory into its volume, and a
  registry rewrite for another repo dropped the line. An empty source is now
  refused, never the current directory (bugs review REPO-18).
- **A relative `core.hooksPath` is protected where push hooks run, too.**
  git runs the push hooks (`pre-receive`, `update`, `post-receive`, …) in
  the repository's git directory, a non-bare one's and a linked worktree's
  too, and a relative `core.hooksPath` is relative to where hooks run. So a
  husky `core.hooksPath=.husky/_` meant `.git/.husky/_` for a push into the
  repository on the host, which the agent could make and fill. The launcher
  now binds the path's first directory inside `.git` read-only, made where
  there is none (`.git/.husky`); a file or a link there refuses the launch,
  hooks already there are named once, and a path that climbs out of `.git`
  is judged from it and named where the agent can change it (bugs review
  GIT-45).
- **A second name on a filesystem mounted inside a writable mount is looked
  for.** A hard link to a file git reads (an include, a hook) or a launcher
  link leads to, made where the agent can write it, is what the launcher
  searches each writable mount for, and it searched only the mounts whose
  root is on the file's device. docker's binds are recursive, so a directory
  of that filesystem mounted inside a writable mount on another (`/home` on
  its own partition, a directory of `/` bound into a project there) was the
  agent's too, and unseen. Such a mount is now listed on its own, read from
  `/proc/self/mountinfo`, or `mount` on macOS (bugs review GIT-43).
- **A host path holding `:` can be mounted, and one that is not UTF-8 is
  refused.** docker splits a `-v` value at every `:`, so a primary, an
  `EXTRA_MOUNTS` entry, a pointer or a launch directory named with one failed
  the launch with `invalid mode`. Such a bind now reaches docker through
  `--mount`, as the launcher overlays already did, and the overlay scan reads it
  there. A name that is not valid UTF-8, which docker rewrote to name a
  directory other than the one the launcher had checked, now refuses the launch,
  naming it. In `EXTRA_MOUNTS` a trailing `:ro`, `:rw` or other `-v` option list
  is still the mode; any other `:` is part of the path, and a path holding one
  takes only `:ro` or `:rw` (bugs review LNCH-22).

- **`claude` no longer fails with "… is truncated" after an interrupted
  update.** An interrupted `claude update` leaves a partial download such as
  `2.1.312.tmp.298.<ts>.1` in the group's `~/.local/share/claude/versions`.
  `sort -V` ranked it above `2.1.312`, so the container-start reconcile linked
  `~/.local/bin/claude` to the truncated file. Only plain `X.Y.Z` names are now
  considered, both when choosing the launcher and when deciding whether a
  native install exists. The partial file is left in place; delete it by hand
  to reclaim the space.

- **The leftover npm Claude is used again when no native version runs**
  (bugs review RT-5). The fallback fired only when `~/.local/share/claude` was
  missing, but `sandbox.sh` creates and mounts that directory for every named
  group with `claude-code` on, so it never fired, and `~/.local/bin/claude` was
  missing whenever the native install failed. It now fires when the directory
  has no executable version, the same check the native install uses.

- **Images built on 2026-10-28 before the fix had a `node` that would not
  start** (bugs review BLD-10). Node 26's binary links `libatomic.so.1`, which
  the image's cleanup step removed with the build toolchain; `npm` and every
  npm-installed agent failed with it, and an image with yarn, pnpm, bun,
  angular-cli or playwright failed to build. `libatomic1` is now installed in
  its own right. Rebuild any image from that afternoon.

- **`repo.sh sync` refuses rather than delete what a fast-forward would**
  (bugs review REPO-10). It overwrote an ignored file where the remote now
  tracks one, and deleted the files in a directory or a submodule's directory
  that the remote turned into a file or a link, as `git pull --ff-only` does.
  It also refuses staged changes a hand-made index could hide, a submodule path
  that is a link or a file, unmerged entries, an index over 512 MiB and a
  packed-refs line it would cut; an intent-to-add entry no longer counts as a
  staged change.

- **`repo.sh sync` reads a split index** (bugs review REPO-3). A checkout with
  `core.splitIndex` on was refused, at first with `use reset` (which drops
  untracked files and every other branch), then with the
  `git update-index --no-split-index` that made it readable. The shared part
  the index names is now read with it, so its staged changes are still found.

- **`repo.sh reset`'s summary is complete** (bugs review REPO-15, REPO-16,
  REPO-17). A summary whose inspection was cut short says so, counted at risk;
  a tag the remote has at another commit is shown as replaced; a commit kept
  only by one of the remote's tags is no longer counted as lost; and a
  repository whose path holds `[`, `*` or `?` keeps its own `.git`. Git
  repositories inside the checkout are listed and removed by `reset` (REPO-5).

- **`repo.sh rm`, `reset` and `gc` no longer delete the base volume of a legacy
  repo named like `docs--wc-ui`** (bugs review REPO-12). Made before volumes
  were labelled, it read as `docs`' working copy `ui`.

- **`sh -l` works in the image** (bugs review RT-12). `/etc/profile.d/ai-tools.sh`
  and `/etc/profile.d/rvm.sh` stopped a POSIX login shell with a syntax error
  and `source: not found`; both now do their work only under bash.

- **The report shows a key that `sandbox.local.env` sets empty as the launcher
  reads it** (bugs review REPO-12): an empty `AI_CONTAINER_GROUP=` there means
  the `default` group, not `sandbox.env`'s. **Re-init keeps a multi-line value
  in `sandbox.env` whole**: only its first line was kept, and every key after it
  was lost.

- **`./build.sh` no longer takes a project on an unmounted drive for a moved
  one** (bugs review ENV-9). A committed `IMAGE_NAME` whose image was built
  for a project path that is not there was rebuilt for this project, on the
  reasoning that the project had moved. When the nearest directory of that
  path that does exist is empty, as the mount point of a drive that is not
  mounted is, or is where removable drives are mounted (`/Volumes` on macOS,
  `/media/<user>`, `/run/media/<user>`), the build is now refused, saying to
  mount it, remove the image, or set `IMAGE_NAME` in `sandbox.local.env`. A
  parent you emptied by moving its only project out is refused the same way.

- **The group checks are tighter and say more** (bugs review LNCH-19,
  LNCH-20). A group directory that is `$HOME` under another path — a bind
  mount, a macOS firmlink, another case of the name — is refused, as one that
  is `$HOME` by path already was: the two are compared by device and inode.
  `./build.sh` refuses `AI_CONTAINER_GROUP=host` (and any name that is no
  group) before building, where it built the whole image for a launch that
  was then refused, and names the file that sets it, as the launch does. The NOTE naming the file that sets the host group, and
  `sync-to-projects.sh`'s warning, now read the files as the launcher does:
  `AI_CONTAINER_GROUP = host`, which the loader ignores, a second line after
  the one it keeps, and a `sandbox.env` overridden by `sandbox.local.env` are
  no longer named. A refused group link now says it leads to something that
  is not a directory, rather than nowhere, for a file; names another group
  only when the target is one; and, for a link into `$HOME`, says to remove
  it rather than to move groups to another disk. The bootstrap menu's list of
  groups to copy from is its own function, `group_menu_choices`, now tested.

- **The launcher protects more of what your host's git reads, and refuses
  instead of warning where the agent could slip something past it.** An agent
  that moved a repository's `HEAD` (or a submodule's `objects/`) aside hid it
  from the next launch; any directory with a `commondir` now counts, and a
  `.git`, or a worktree's or submodule's git directory inside one, is protected
  whatever its `HEAD` holds. Small git files the agent can write (`.git` files,
  `commondir`, `gitdir`, a config) are read under a time bound, and one whose
  read is cut off refuses the launch. The search for FIFOs in what the launch
  binds read-only is bounded (90 s per launch) and runs again just before
  docker. **Changed:** a launch is now refused when an index records more than
  1000 submodules, when a scan passes `SANDBOX_GIT_MAX`, when a directory you
  can search but not list is yours or one the agent could write (an ACL, read
  with `getfacl`, counts); inside the agent's own output directories such a
  directory only warns. A `.git` you can search but not list refuses the
  launch, whoever owns it. Every bare repository gets the launcher's
  placeholder files wherever it is found, one you push to among them, and so
  does a test fixture a project tracks: ignore `<fixture>.git/commondir` and
  `<fixture>.git/config` in the project's `.gitignore` (and
  `<fixture>.git/config.worktree` where the fixture turns
  `extensions.worktreeConfig` on). An output directory
  (`.agent-blocked`, `.agent-discovery`) that is a link is refused, even one
  you made on purpose (bugs review section 10).
- **`./build.sh` no longer retags another project's image, or a base image,
  that a committed `sandbox.env` names.** Images now record their project
  (`ai-containers.project`), and a committed `IMAGE_NAME` that names an image
  this tool did not build, or another project's, is refused; one built for a
  project path that no longer exists (a project that moved) is rebuilt with a
  NOTE. The label is a hash of the project's path keyed with a random key of
  yours (`~/.ai-containers/project-id.key`), so a pushed image neither
  publishes your user and directory names nor lets anyone confirm a guess at
  them. `./build.sh` keeps each with its path in
  `~/.ai-containers/image-projects.conf`, and an image whose project that file
  does not name (built on another machine, by another user, or with a key
  since lost) is refused too, saying how to remove, rename or replace it
  (bugs review ENV-8). **Changed:** a committed `IMAGE_NAME` must be a local
  name — one with a `/` (a registry or a namespace) is ignored with a WARNING;
  set such a name in `sandbox.local.env` (bugs review ENV-7).
- **`repo.sh sync` and `reset` no longer run git on a repo volume's own `.git`.**
  They ran git as root, with your SSH keys, on a repository the agent can
  write through any `:rw` repo volume, so what it planted in `.git` — a
  `core.fsmonitor`, an include, a hook, a remote pointing at another of your
  private repositories, a tag or replace ref that redirected the reset — ran
  or steered them. Each run now clones the URL `repo.sh add` recorded into a
  private directory and works from that clone; the volume's `.git` is replaced
  by the clone's. **Changed:** `reset` needs the remote (offline, it leaves the
  repo untouched instead of resetting to the last fetched state), and `sync`
  refuses when the checkout has uncommitted changes or a branch has unpushed
  or diverged commits, instead of pulling around them. Both refuse while a
  running container mounts the volume read-write (review of batch 2).
- **A committed `sandbox.env` can no longer run code on your machine through
  docker or git.** It refused the keys that control the shell, but exported
  every other key into docker, git and every tool the launcher runs —
  `DOCKER_CONFIG=./ci` in a pull request made the next `./build.sh` run a
  "docker plugin" committed beside it, with your `GITHUB_TOKEN`. The shared
  `sandbox.env` now accepts only the launcher's own variables and ignores
  anything else with a warning; move a token or any other machine-specific
  key into `sandbox.local.env`, which still accepts them but now refuses the
  `DOCKER_*`, `BUILDX_*`, `BUILDKIT_*`, `GIT_*` and `SSH_*` families (bugs review
  ENV-1). It also cannot set what reaches into a machine — a host path to mount
  (`EXTRA_MOUNTS`, `VAULT_PATH`, `SPECS_PATH`, `DOCS_PATH`,
  `ARCHITECTURE_REPO_PATH`), `REPOS`, `SANDBOX_UID`/`SANDBOX_GID`,
  `SANDBOX_ENV_FILE`, a working dir other than the project
  itself (`..`) — and no `docker run` of the project image pulls one it has
  not built (`--pull=never`). **If your `sandbox.env` sets
  any of these, they now print a warning and are ignored: move them to
  `sandbox.local.env`.** (The `host` group is gone altogether; see Removed.)
- **`repo.sh` refuses a `SANDBOX_UID`/`SANDBOX_GID` that is not a number.**
  It pasted the values into the shell script its seeding containers run as
  root — with your `~/.ssh` mounted, for a git repository — so a value such as
  `1000 /dst; curl … | sh` ran there. They are now checked as `sandbox.sh`
  checks them, before any container starts, and passed to the script as an
  argument (bugs review ENV-2).
- **The agent never runs as root.** Launched by a root host user — `sudo`, a
  root WSL distro — or with `SANDBOX_UID=0`, the agent shell was root with
  most of its capabilities, and could rewrite the allowlist the firewall
  reloads every minute. `sandbox.sh` now refuses a UID or GID of 0 and says to
  set a non-root `SANDBOX_UID`/`SANDBOX_GID`; the entrypoint refuses it as well
  (rebuild with `./build.sh` to get that half) (bugs review ENV-4). The refusal
  comes before anything else, so no group is created and no credential copied
  for a launch that is going to be refused.
- **A symlinked `~/.aws`, `~/.ssh` or tool config dir is copied into the group,
  not linked.** The copy kept the link, so the group's "copy" was your real
  directory, mounted read-write — the agent could change your real
  credentials, which the group exists to prevent. New copies take what the
  link points at; a group that already holds such a link is named in a
  warning on every launch, with the command that replaces it with a copy
  (bugs review ENV-3). A dangling link an older copy left behind is replaced
  by a real copy instead of failing with `mkdir: File exists` on every launch.
- **A committed `container.env` can no longer copy your tokens into the agent's
  shell.** A line holding only a name (`GITHUB_TOKEN`) makes docker fill it
  from the shell you launch from, so whoever wrote the file chose which of
  your secrets the agent got. Such a line is now refused with a warning unless
  `SANDBOX_ENV_PASSTHROUGH` — in `sandbox.local.env` or your shell — lists the
  name (bugs review ENV-6).
- **The CRLF check covers the database adapters and migration hooks too**, and
  says what it cannot catch: a checkout where every script has Windows line
  endings fails on its own first line before any check runs (bugs review
  ENV-5).
- **A repository under a writable mount can no longer make the launcher run a
  program on the host.** Before each launch the launcher reads every
  repository's index with the host's git, to find its submodules. In a partial
  clone with a sparse index that read fetched a missing tree from the promisor
  remote, running `remote.<name>.uploadpack` from the repository's own config —
  which the agent can write — as you, before the container started. The read
  now runs with lazy fetch and every transport disabled; an index that cannot
  be read without them is named in a `WARNING:` (bugs review GIT-1). Since
  the independent review of that fix, the index is read without the
  repository at all — through an empty repository of the launcher's own — so
  nothing the agent writes in a repository's config is read: an include of a
  FIFO no longer hangs the launch, and git 2.34, which exits 0 on a partial
  read, still gets the warning. A gitlink path the index records is followed
  only while it stays inside the mount (a hand-written `../../x` reached a
  repository outside every mount, and the launcher wrote into it), and a split
  index whose shared part is a FIFO is refused rather than read.
- **What an agent plants can no longer make every later launch slow and noisy.**
  Two empty files make a directory count as a launcher, so an agent could plant
  hundreds, each adding a read-only bind mount, a `READ-ONLY:` line and up to
  200 link warnings to every launch (1,000 of them cost 78 s before
  `docker run`). Past `SANDBOX_LAUNCHER_MAX` (50) launchers and unlistable
  directories the launch is now refused, naming where, and the links of every
  launcher but the one running share one budget of 200; any launcher whose links that
  budget did not cover is named (bugs review LNCH-1). The limit counts
  overlays, so launchers nested inside one that is overlaid count once.
- **An include the agent can write is found two files down, and cannot be
  silenced.** A protected git config that includes a file the agent can write
  gets a `WARNING:`; an include inside an included file did not. The chain is
  now followed. And because the launcher runs from inside the project, every
  git it ran there read the project's config first: an include loop written
  into the file that config includes made each of those reads fail, and every
  include warning disappear. The config files are now read as plain files.
  Each included file is read once per config, however its path is spelled,
  and at most 100 include entries and 20 files per config and 1000 files per
  launch are followed, with a warning naming any
  config whose includes were not all followed: two spellings of a
  self-include made the first version of this walk take minutes.

- **A submodule the launcher protected stays protected when a session drops
  it from the index.** A git directory under `vendor/` or `node_modules/`, or
  deeper than the scan goes, is found only through its repository's index,
  which stays writable in the container. A session that dropped the entry
  (`git update-index --force-remove`, a checkout of a branch without the
  submodule) left it with no read-only binds at the next launch and no word
  said; the session after that could write its `config`, and once you put the
  entry back, your host's `git status` ran the `core.fsmonitor` it had set. The
  launcher's record of what it protected (`~/.ai-containers/git-reported.conf`)
  now leads the scan to such a directory, and to a `.git` file a launch bound,
  while it is still the one recorded; a directory on the way that the session
  made unsearchable is bound read-only whole, and what lies behind it is
  protected once it can be reached. A record that cannot be written is said in
  a `WARNING:`. The record is this home's: removing `~/.ai-containers` loses it
  (bugs review GIT-105).

- **A config key's program is named when the shell reaches it another way.**
  The launch names a program that a git config key runs when the agent can
  change it, and says so when it cannot follow the command. It said nothing
  for `. ./x`, `eval ./x`, `time ./x`, `PATH=./bin tool`,
  `BASH_ENV=./x bash …`, `node -r ./x.js …`, `perl -I ./lib …`,
  `ruby -r ./x …` or `php -d auto_prepend_file=…`, and your host's `git status`
  ran the file in each case. Now what the shell itself runs or reads, an
  assignment before the program, an option that is not known to load nothing
  and a module loaded by name are named as not followed, and what an option
  loads by path is judged like the program. Found on the way, and closed the
  same way: a wrapper named by a path (`./env true`) was not judged; a
  wrapper's option the launcher did not know had its argument taken for the
  program (`ionice -c 3 ./x`, `stdbuf -o L ./x`); `env -C dir ./x` was judged
  from the wrong directory; an interpreter given no script
  (`diff.x.textconv = sh`) runs the file git hands it; and a `~` that is no
  home directory to the shell (`"~/x"` in quotes, `perl -I~/lib`,
  `python3 -m ~.x`), which names a directory called `~` in the checkout, was
  judged in your home. The keys git runs with no shell (`core.askpass`,
  `core.gitproxy`, `gpg.ssh.defaultKeyCommand`) and a credential helper git
  prefixes with `git-credential-` are read as git runs them. A remote's helper
  (`remote.<name>.vcs`) and `gc.recentObjectsHook` are among the keys now. A program found on `PATH` is
  still not judged, and its arguments are still not read. Two costs: a command
  with any assignment before the program (`LESS=FRX less`), and a
  `gpg.program = ~/…` in a repository's own config, now get a `NOTE:` at each
  launch (bugs review GIT-106).

- **A remote kept in a file is named.** git still reads a remote from
  `.git/remotes/<name>` or `.git/branches/<name>` where the config sets no
  url for a remote of that name, and a container can write both directories:
  with no `origin` in the config, a bare `git push` on the host went to the
  URL such a file held (measured, git 2.53; a remote whose url the config sets
  wins). A launch now names the git directories that hold one in a `WARNING:`,
  with the `git remote rename` that moves one into the config, and the exit of
  a session names each new one it made. They are named, not mounted read-only:
  that would add two bind mounts to every repository (feature-gaps review
  GAP-31).

- **An alias that is not a shell command is named too.** The first protection
  of a repository lists the config keys that make your host's git run a
  program, and of the aliases only those starting with `!`. But
  `alias.st = rebase --exec ./x` has no `!`, `git st` runs `./x` from the
  checkout, and git uses a repository's alias over one of the same name in your
  own config (measured, git 2.53). Every alias in a repository's own config is
  now in that list, marked as a git command that may itself run a program, and
  so is one in a repository a session made, in the warning when the container
  exits. A repository an earlier engine already reported has its aliases named
  once, ten and then a count, at the next launch where git runs. A config git
  cannot read or parse is named as not checked, with what to do, and is read
  again by the next launch: read as setting nothing, one the agent left
  unreadable was recorded as named. Where the launch cannot hold a config
  read-only (it is a link), its aliases are named at every launch, for the
  first twenty such repositories. Two limits: what such an alias runs is not
  checked at each launch, as a `!` alias's program is, and an alias in a file
  the config includes is not named, only the include (feature-gaps review
  GAP-30).

- **Planted `.git` files no longer make a refused launch slow.** Past
  `SANDBOX_GIT_MAX` git directories the scan stops and the launch is refused,
  but `.git` files were not counted: 3000 of them were each read and resolved
  first, 43 seconds for a refusal. They count with the directories now. Those
  inside a launcher directory, which is read-only whole, count toward no limit
  as before and are still read; past the limit a `NOTE:` says how many there
  are and where (bugs review GIT-107).

- **A rebase the agent left stopped is named, with what continuing it would
  run.** `git rebase --continue` on your host runs every `exec` line of the
  rebase's todo, a file in `.git` that stays writable because a rebase in the
  container needs it, and `git status` shows only its next two lines. It also
  runs the rebase's merge strategy when that is not one of git's own: a
  strategy of `../../x`, beside a directory named `git-merge-..`, ran `./x`
  with no `exec` line at all (measured with git 2.53). And a stopped `git am`
  hands `git apply` its saved options, one of which writes a file it names;
  any but the few that only say how a patch is matched are named, so your own
  `git am --reject` or `--directory=…`, stopped, is named at each launch.
  At a launch that finds a rebase, a cherry-pick or a `git am` stopped, and
  when the container exits if the session stopped one or changed what one
  would run, a `WARNING:` names each such repository, with the number of
  `exec` lines, a strategy that is not git's own, and options that could write
  a file; read the todo (`git rebase --edit-todo`) before you continue, or
  abort (feature-gaps review GAP-15).

- **git-lfs's own program keys are named and judged.** git-lfs reads
  `lfs.customtransfer.<name>.path` from the repository's config and runs it
  when a checkout has to fetch an object; `lfs.standalonetransferagent` chooses
  it, and an `lfs.extension`'s `clean` and `smudge` are commands too. They are
  now among the keys a first protection names, a launch judges, and the check
  after a session reads (feature-gaps review GAP-16).

### Security

- **The Copilot token is no longer read through a link the agent planted.**
  With `copilot=ON` and no `COPILOT_GITHUB_TOKEN` set, every launch takes the
  token from the group's `~/.config/gh/hosts.yml`. That file lies in a
  directory the agent writes. A link planted there to your own
  `~/.config/gh/hosts.yml`, or to another group's, handed the next container
  that token, and a file at mode 000 ended every launch of the group. The file
  is now read only when it is a regular file and not a link, and only through
  an open that is that very file, under a time bound where a `timeout(1)` is
  installed (a Mac needs Homebrew's coreutils), so a sibling container swapping
  a link or a FIFO in at that moment gets nothing and hangs nothing.
  Anything else is a `WARNING:`, and the launch goes on with no token (bugs
  review LNCH-29).
- **A program a git config has the host's git run is judged where it lies.**
  The keys that make git run a program (`core.fsmonitor`, a filter, a diff
  driver, a credential helper, a `!` alias, …) were named once, at a
  repository's first protection, and the programs they name never judged. One
  named by a path the agent can change — in a writable mount, through a link
  there, or outside every mount with a second name in one — could be
  rewritten in a session and run by the host's git at the next commit. On
  every launch, each such program named by a path — after a `!`, an
  assignment, `exec` or `env`, or the script an interpreter runs — is now
  judged as a `core.hooksPath` is and named in a `NOTE:`; one the launcher
  cannot follow (a shell expansion, `~user/`) is named as not judged, by its
  key, never its value (bugs review GIT-42).

- **A launch refuses a git directory of yours where it cannot make what it
  binds read-only.** The launch makes `config`, `hooks/`, the `./` commondir
  and, where the extension is on, `config.worktree` in a repository that
  lacks them, so there is something to bind. The agent, running as you,
  could make `.git` read-only in one session so none could be made at the
  next launch, which then warned (or said nothing, for `config` and
  `config.worktree`), and make it writable again in that session to write a
  hook or a `core.fsmonitor`. Such a launch is now refused, naming the
  `chmod u+w` that undoes it; a git directory the agent cannot write still
  only warns. And they are made in every `.git` whatever it holds: one whose
  `objects/` the agent moved aside, an empty one it made, or a linked
  worktree's whose `commondir` it removed got nothing, and in the next session
  could take a hook or a `core.fsmonitor` the host's git ran (bugs review
  GIT-48).

- **A writable project under WSL's `/mnt/<drive>` that needs a read-only bind
  is refused.** There each spelling of a name is a name of its own to the
  kernel, and a read-only bind covers only one. Measured from a Docker Desktop
  container on drvfs: `.git/CONFIG` wrote the host's `.git/config`,
  `sandbox.sh` through `.AI-CONTAINERS` wrote the launcher the host runs next, and a
  pinned directory could be renamed away. Windows also answers to a name's 8.3
  short name (`.ai-containers` as `AI-CON~1`) on a drive that makes them, C: by
  default, and does so in a case-sensitive directory too: a write through it
  passed a read-only bind there. No bind closes either, and nothing on Linux
  lists short names, so a launch that needs a read-only bind on drvfs, on an
  SMB mount or on NTFS mounted from Linux, now stops with an `ERROR:` naming the directory (bugs review
  GIT-41). Keep the project on the distro's own filesystem (`~/dev`, which is
  also faster), or mount it `:ro`. Elsewhere, a directory that ignores case on a
  filesystem whose kernel does not is refused the same way. On those
  filesystems the launcher now spells paths from the directory listing,
  because `getcwd` there prints whatever spelling a directory was reached by,
  and refuses the launch when the listing does not name one (on a Windows
  filesystem every name is checked so, which turns away a path written with
  a short name, such as `PROGRA~1`); a name with no
  ASCII letter is turned over in a UTF-8 locale, so it is seen to ignore case
  under `LC_ALL=C` too (platform-issues PLAT-8). macOS is covered by the
  next entry.
- **A git config written under another spelling is put back when the
  container exits.** On macOS, a container reaches the project through a file
  share that ignores case, and its kernel takes `.git/CONFIG` for a file of its
  own, not the read-only `.git/config`. Measured on Colima: the agent wrote
  `core.fsmonitor` into the host's config that way, pointed `commondir`
  elsewhere, and rewrote a worktree's `.git` file. Directories such as
  `hooks/` held. The launcher now keeps each read-only git file whose name
  ignores case at launch and, when `docker run` returns, puts back any that
  changed. What it held is copied to `~/.ai-containers/restored/`, and a
  `WARNING:` names the copy with the `diff` to compare, in case the change was
  yours. Your host's git still reads the changed file until the container
  exits. Where names are case-sensitive (Linux), nothing changes (bugs review
  GIT-41).

- **A git repository the agent makes during a session is named when the
  container exits.** The launch protects every repository it finds, so one the
  agent created while the container ran was unprotected until the next launch,
  and your host's git would run its hooks and config before then. When the
  container exits, the launcher scans the writable mounts again and names, in
  a `WARNING:`, each new repository whose config or hooks make git run
  something, and each new `.git` file or link. A plain `git init` or clone is
  not named, and the container's exit status is unchanged. A repository an
  earlier version protected now gets the one-time list of the config keys and
  hooks that run programs on its next launch, as a newly protected one does.
  `~/.ai-containers/git-reported.conf` records which repositories have had it
  (feature gaps review GAP-12), by device, inode and birth time to the
  nanosecond, so a repository deleted and made again at the same path within a
  second is still a new one. The rescan runs only when `docker run` returns
  normally, gives up after 30 s, and says when its search was cut short.

- **`sync-to-projects.sh` no longer writes through a link in a project.** The
  agent can write the project, and its `.ai-containers/` when that is a
  writable mount. A `.gitignore`, `sandbox.conf`, shared script or fragment
  directory replaced by a link to one of your files had the next sync append
  to or overwrite that file, and a FIFO among the `*.sh` files hung the
  `sandbox.env` backfill. Every file sync writes there is now built privately
  and renamed in, and the files it decides from are read once through a
  checked open; a linked `sandbox.conf` or project `.gitignore` is named and
  left alone. A write that fails no longer stops the sync of the projects
  after it: it is an `ERROR:`, and the run exits 1 (bugs review PRJ-10).
- **`project-init.sh` and `migrate-runme.sh` do the same.** Re-initialising a
  project whose `sandbox.local.env` the agent had replaced by a link to a
  0600 file of yours copied that file into `sandbox.local.env.pre-init`, where
  the agent could read it, and then overwrote it; the other files were
  written through their links too. Backups, `sandbox.env`,
  `sandbox.local.env`, the shared files, `custom.txt` and `runme.sh` are now
  written by rename, the old launcher is read through one checked open, and
  a `.ai-containers` that is itself a link is refused (bugs review PRJ-11).

- **The seed image is built on Alpine 3.24, for CVE-2026-111497.** Alpine 3.20,
  which is past end of life, ships `brotli-libs` 1.1.0, which git's libcurl
  links and which is affected; 3.24 ships the fixed 1.2.1. `repo.sh` builds the
  seed image only when it is missing, so remove the old one with
  `docker rmi ai-containers-seed` and the next `repo.sh` command rebuilds it.
  The sandbox image needs no change: its nvm layer installs the newest Node LTS
  and Ubuntu 24.04's `libbrotli1` carries the fix, but an image built from an
  older cache still has the affected versions. Rebuild it with
  `./build.sh --no-cache`.

## v0.10.7 — 2026-10-18

### Fixed

- **Linux hosts with SELinux work: openSUSE Tumbleweed, Fedora.** Their Docker
  daemons confine containers with SELinux, and a confined container could read
  none of the host directories the launcher mounts (`Permission denied` on the
  project, the vault, the group's agent config), while restricted mode could
  not build its firewall: the kernel would not load the `ipset` and NFLOG
  modules for it (`set type not supported`). When `docker info` reports
  SELinux, every container that mounts a host directory — `sandbox.sh`'s,
  `repo.sh`'s seeding containers, `extract-discovery.sh`'s, the floor
  suite `verify-on-host.sh` runs, and the integration suite's own — now runs
  with `--security-opt label=disable`. SELinux then does not confine it, and
  the sandbox relies on its firewall, capability drop and non-root shell.
  Without it the integration suite failed its network cases there, or
  skipped them all when the firewall modules were not loaded yet.
  `SELINUX_LABEL=keep` keeps the label, for a host whose mounted directories
  are labelled for containers; `disable` forces it off; anything else stops
  the launch. `:z` was not used: it would relabel your real repositories on
  every launch. Sync existing projects (`./sync-to-projects.sh`); no rebuild
  is needed.
- **The launcher-mount check no longer turns itself off without a word.**
  Each launch records the directories it mounts read-only, and the container
  refuses to start if one was swapped before Docker mounted it. When the
  container could not read that record, it skipped the check in silence. That
  is what happens on an SELinux host with `SELINUX_LABEL=keep` when
  `~/.ai-containers` is not labelled for containers. It now prints
  `NOTE: launcher mounts are not verified against a concurrent-container swap`,
  naming the cause. The `keep` instructions in `docs/troubleshooting.md` said
  to label only the group under `~/.ai-containers`, which leads to exactly
  this; they now say to label `~/.ai-containers` itself, so the record's new
  directory inherits the label. Rebuild the image to pick it up.

## v0.10.6 — 2026-10-11

### Fixed

- **`graphify` installs again on Python 3.15.** The image takes pyenv's
  newest Python, which became 3.15.0 this week; graphify pins
  `tree-sitter<0.26`, whose wheels stop at 3.14, so uv built it from source
  and failed for want of `gcc` (the image has none unless `c-toolchain=ON`).
  The container still started, with no `graphify`. A failed `uv tool install`
  is now retried once on the previous Python minor, which uv downloads into
  the group's `~/.ai-tools/uv/python` when the image lacks it, so the tool
  survives restarts. The version is computed from the image's, so the next
  CPython release needs no change. Rebuild the image to pick it up.

## v0.10.5 — 2026-10-10

### Added

- **`mkdocs=ON` installs MkDocs with the Material theme.** A project that
  builds or serves a docs site (a `/docs-init` scaffold checks for `mkdocs`
  before it writes anything) had no way to get it: nothing installed it, and
  the agent cannot either, since a `uv tool install` puts the binary in
  `~/.ai-tools/uv/bin`, which is deliberately not on `PATH`. It is an
  agent-tier tool like `graphify`: installed at container start into the
  group's `~/.ai-tools` (`uv tool install mkdocs --with mkdocs-material`,
  because a uv tool sees only what it was installed with), linked onto
  `PATH`, kept current with `uv tool upgrade mkdocs`. Off by default; PyPI is
  already allowlisted, so it works in `restricted` mode. Existing projects get
  the key, as `mkdocs=OFF`, on their next sync; the reconcile and link scripts
  are baked into the image, so rebuild after turning it on (`./runme.sh` does).

### Fixed

- **Gradle and Maven no longer download everything again on every start.**
  Containers run with `--rm`, and `~/.gradle` and `~/.m2` lived in the
  container layer, so `./gradlew build` after a restart fetched the Gradle
  distribution and every dependency anew. Both are now group-scoped
  (`~/.ai-containers/<group>/.gradle`, `.m2`) whenever any JVM key is set,
  since `./gradlew` and `./mvnw` need only a JDK. They are caches, so a group
  bootstrapped `from:host` or `from:<group>` starts with them empty. Two
  containers of one group building at once can make the second wait out
  Gradle's 60-second lock timeout, because Gradle's lock hand-off goes over
  loopback, which does not cross containers. Nothing to rebuild.
- **`REPOS_PATH` no longer hands the container a host path.** The plugins
  that read it run on the host too, so a host profile exporting
  `REPOS_PATH=~/dev/code` is ordinary, and the launcher forwarded that value
  as it was: a path that does not exist in the container. A value under
  `/workspace` is still kept; any other is now translated to where that host
  directory appears in the container (the same place under a bind mount's
  mount point when one holds it), or `/workspace` when none does, the usual
  case being a directory that holds the mounted checkouts. Nothing to
  rebuild: the launcher computes it at each start.

## v0.10.4 — 2026-10-08

### Security

- **Root's git no longer trusts the agent's repositories.** v0.10.3 fixed git
  on Colima by setting `safe.directory=*` in the image's system git config,
  which root reads too. git's ownership check had been what kept root from
  running settings someone else wrote into a repository, so from v0.10.3 a
  `docker exec` without `-u` (root, since the image names no user) that ran
  git in a repository the agent made, such as `git status` in a new
  subdirectory or a writable repo volume, ran whatever command the agent had
  put in its `core.fsmonitor`, as root, with the container's `NET_ADMIN`.
  Repositories that existed at launch were not exposed, because their config
  is mounted read-only. The setting now lives in the sandbox user's own
  `~/.config/git/config`, written by the entrypoint as that user, so git on
  Colima still works for the agent and root refuses as before. Rebuild the
  image to pick it up.

### Fixed

- **The mutation tier seeds from a worktree of a bare repository.** The seed
  copied the bare repository's `core.bare=true`, and git would not use the
  scratch tree.

## v0.10.3 — 2026-10-08

### Fixed

- **git works in a host-path primary on Colima.** Every git command in a
  directory mounted from a host path — the positional `[primary]`, an
  `EXTRA_MOUNTS` entry — failed with `fatal: detected dubious ownership`,
  because Colima reports a bind mount's root as owned by root inside the
  container, though the host and the VM both show your uid. Repo volumes
  (`@repo`, `REPOS`) were never affected: `repo.sh` chowns them. The image
  now sets `safe.directory=*` in its own system git config — never in a
  group's `.gitconfig` and never on the host. Everything writable under
  `/workspace` is the agent's, and nothing in the container runs git as root;
  run a `docker exec` into a container with `-u` as the agent, not as root.
  Rebuild the image to pick it up.
- **On a macOS host, a symlink target that ends in a newline is followed
  exactly.** macOS `readlink` adds a newline only when the target does not
  already end in one, so the launcher's link check stripped the target's own
  and judged a different path. It now reads with `readlink -n`.

## v0.10.2 — 2026-10-07

### Fixed

- **A rebuild no longer says it left the old image behind when it did not.**
  On Docker Desktop, every `./build.sh` that replaced an image printed
  `NOTE: the replaced image … still carries a tag — left in place`. Docker's
  containerd image store had already deleted that image, and Docker 29's
  `docker image inspect` prints an empty line even when the image is not
  there, which the check read as a tag. Nothing was ever left behind; the note
  was wrong, and it also kept the `docker builder prune` tip from showing.

## v0.10.1 — 2026-10-07

### Security

- **The first launch that protects a repository also names the hooks it
  already holds.** Alongside the config settings it already listed, it now
  names the hooks in `.git/hooks/` that your host's git would run (names
  only), with an `ls -l` to review them. That covers a `.git` an agent
  created in a subdirectory: protecting it freezes whatever hooks it put
  there, and until now nothing said so. Hooks git would not run are left out:
  `.sample` files, names git never calls, files that are not executable, and
  everything in `hooks/` when `core.hooksPath` points elsewhere. A git-lfs or
  hook-manager repository shows the note once.

### Changed

- **A key `sync-to-projects.sh` adds to a project's `sandbox.conf` now brings
  its explanation.** New keys used to arrive under a dated banner as a bare
  `key=value`, so a project's file named an option without saying what it
  does. Each appended key now carries the comment written above it in the
  central `sandbox.conf`, starting from the section header when the comment
  opens a section. A key with no comment upstream still arrives bare, and keys
  a project already has are still never touched.

### Fixed

- **yarn, pnpm, bun, qmd and the Angular CLI's `ng` now run in every shell.**
  They are installed into the default Node, whose directory only nvm puts on
  `PATH`. A non-interactive `docker exec … bash -c` did not find them, and
  neither did any shell after `nvm use` to another `node` version. A Rails
  test suite that runs `yarn install` failed 20 specs on that alone. Their
  commands are now linked onto `/usr/local/bin`, like `node` and `npm`. yarn
  and `ng` run under whichever Node is active, so the native modules they build
  match it. qmd always runs under the default Node: it requires Node 22 or
  later, and Node 20.9 cannot load it. bun had a link of its own that never
  worked. Rebuild the image to get the fix.

## v0.10.0 — 2026-10-07

### Security

- **An agent can no longer edit a launcher from inside the container.** The
  usual launch mounts the whole project read-write, and that included
  `<project>/.ai-containers/` — `sandbox.sh`, `build.sh`, the `Dockerfile` and
  `entrypoint.sh` it builds, `sandbox.env`, `sandbox.conf` and `container.env`.
  An agent in restricted mode could therefore set `SANDBOX_MODE=open` for the
  next launch, add a mount of your home directory, or change code your host runs
  on the next `./runme.sh` — in a directory that is gitignored, so `git status`
  never showed it. `sandbox.sh` now mounts that directory again, read-only,
  inside every writable mount that contains it, and does the same for any other
  project's launcher a writable mount exposes (a parent directory in
  `EXTRA_MOUNTS`, a project attached as a `:rw` repo). Directories between a
  mount root and a launcher are pinned so they cannot be renamed out from under
  it. Each protected path is printed at launch (`READ-ONLY: …`); everything else
  stays writable. A project reached through a symlink that sits inside a
  writable mount gets a `WARNING:` naming the real path to launch from, since a
  link can be replaced rather than renamed. A writable mount whose root you
  cannot list now refuses the launch, naming it; a directory inside one that you
  cannot list, but the agent could still reach into, is mounted read-only with a
  warning. A symlink inside a launcher whose way out leads somewhere the agent
  can change is named in a warning too; replace it with the file it points at.
  When several containers share one workspace, a launcher mount could be swapped
  between the host scan and the mount; the container now records each mount's
  identity and refuses to start, before the agent shell, if what was mounted is
  not what was checked (where the filesystem does not preserve device/inode
  across a bind — macOS Docker Desktop, Colima — it notes that in one line and
  proceeds). If your team versions
  `.ai-containers/` in git, switch branches on the host: inside the container
  git cannot update those files, warns `unable to unlink`, and exits 0 anyway. **Behaviour change:** edit `sandbox.conf`, the allowlist
  fragments and the other launcher files on the host, not from inside the
  container. Launching with a launcher's own directory as the working directory
  (developing ai-containers itself) keeps it writable and prints a `NOTE:`.
- **`container.env` no longer reaches the container's root setup.** It is a
  project file, written by whoever can commit to the project, and `docker run
  --env-file` handed it to the root process that builds the firewall:
  `XTABLES_LIBDIR` chose the plugins `iptables` loads, `ALLOWLIST_CIDRS_FILE` the
  allowlist itself, `PATH` the bash the entrypoint runs. The container now sets
  every variable from the file aside before root reads anything, and gives them
  back only to processes that run as you — your shell, and what it starts,
  in-container servers included. Variables that act before even that step
  (`PATH`, any `LD_*`, `GLIBC_TUNABLES`, `BASH_ENV`, …) and variables the launcher
  sets itself (`SANDBOX_UID`, `IMAGE_NAME`, …), as well as `HOME`, `USER` and
  `LOGNAME`, are not passed at all: the launch prints a `WARNING:` naming the line,
  never its value. The same widened list — every `LD_*`/`DYLD_*` rather than five
  of them, plus `GCONV_PATH`, `LOCPATH`, `GLIBC_TUNABLES`, `POSIXLY_CORRECT`,
  `BASH_COMPAT`, `BASH_XTRACEFD` and `GLOBIGNORE` — is refused from `sandbox.env`
  and `sandbox.local.env`. A line docker would refuse (`export NAME=…`, a space
  in a name, invalid UTF-8) used to stop the launch with docker's error; now only
  that line is skipped, with a warning. **Behaviour change:**
  `SELF_HEALING_ENABLED` and `ALLOW_IPV6_BYPASS` in `container.env` are refused
  with a warning — they configure root, so set them in `sandbox.env`.
- **An agent can no longer plant code your host's git runs.** The usual launch
  mounts the whole project read-write, `.git` included, and your host's git runs
  what `.git` holds: its `hooks/` when you commit, and `.git/config` settings
  that start programs (`core.hooksPath`, `core.fsmonitor`, `core.sshCommand`,
  filters) when you commit or merely run `git status`. None of it shows in `git
  status` or `git diff`. Every repository a writable mount exposes (past 200 the
  launch is refused instead) now has `.git/hooks/`, `.git/config` and `.git/commondir` (and
  `config.worktree`, a worktree's `commondir`, a worktree's or submodule's `.git`
  file) mounted read-only, with `.git` pinned so it cannot be renamed away; each
  is printed at launch (`READ-ONLY: …`). **Behaviour changes:** each repository
  gains a `.git/commondir` holding `./` — git, libgit2, dulwich and gitoxide read
  it as "this directory", and it stops an agent creating one that points git
  elsewhere; the one visible difference is that `git rev-parse --git-common-dir`
  prints an absolute path, so a script comparing it with `--git-dir` as text
  takes a protected repository for a linked worktree. A `commondir` already
  there holding anything else stops the launch, naming it. Past 200 git
  directories the launch is refused, naming some; `SANDBOX_GIT_MAX` raises it.
  Commit, branch, push and rebase work as before, but `git config`, `git remote
  add`, `git submodule update --init` and the upstream `git push -u` or a
  tracking `git checkout -b` records fail inside the container — git claims
  tracking was set up and it was not — so push and pull with the branch named
  there, and set up remotes, tracking and submodules on the host. A repository
  that existed at launch cannot be deleted from inside the container. What
  the protection cannot freeze is named at launch: a `core.hooksPath`, or a
  hook in `.git/hooks/` that is a link, leading to files the agent can change
  (`NOTE:`), and an `include.path` or `includeIf` pointing at a file it can
  write (`WARNING:`), since that file can set anything `.git/config` can. The
  first launch that protects a repository lists, once, the settings its config
  already has that make git run programs (`core.sshCommand`, filters, `!`
  aliases, …) — names only, never values — because they were set before the
  protection existed; if you did not set them, review them on the host.

### Fixed

- **In-container PostgreSQL provisioning.** Five bugs, each now covered by a
  test that fails without its fix:
  - `POSTGRES_DATABASES` naming the database that carries your own user's
    name, or `postgres`, warned "already exists" and dropped the owner it was
    listed with. Both exist before provisioning, so a listed owner is now
    applied, and with no owner there is nothing to do.
  - Spaces around the `:` (`myapp_test : app_user`) made the entry invalid.
  - A database listed twice with different owners silently kept the first.
    It now warns, naming both owners.
  - `postgres=017` passed validation and failed later, inside the build,
    looking for `postgresql-017`. A leading zero is now refused with the fix
    in the message.
  - An `AI_SERVICES_PG_SOCKET_DIR` in `container.env` moved the server's
    socket to a directory nobody had made, so the server failed to start with
    only its log to go on. The container now makes such a directory when it
    can, and otherwise names it and skips the server.
- **The mutation tier no longer stops partway through a run.** On bash 5.2,
  `wait -n -p` leaves its variable unset when it reaps nothing, and under the
  runner's `set -u` that ended the whole corpus run with `reaped: unbound
  variable`, every later target unscored — seen in CI after two oracle
  timeouts. The pool tests never ran with `-u`, because the runner returns
  before its own `set -uo pipefail` when sourced; the new one does.

- **For contributors: integration cases 450 and 460 no longer fail one CI run
  in four.** The test harness runs the launched container detached, so
  `sandbox.sh` exited, and removed its launcher verify directory, while the
  entrypoint was still reading the manifest in it; the entrypoint died, and
  `--rm` erased the one line that said why. The harness now waits for the
  entrypoint to hand over first. A real launch was never affected: it runs in
  the foreground, so the directory outlives the container.

### Changed

- **For contributors: no `CLAUDE.md` in the repository.** Claude Code 2.1.277
  and later reads `AGENTS.md` itself, but only when no `CLAUDE.md` is in the
  working directory or above it, so the symlink stood in for the file it
  pointed at. On an older Claude Code, put `@AGENTS.md` in an untracked
  `CLAUDE.local.md` (gitignored).

### Added

- **A PostgreSQL server inside the container: `postgres=ON | <major> | OFF`.**
  Test suites that need a real database now run inside the sandbox, in every
  network mode, with nothing on the host and nothing else to start. The key bakes
  the server from PGDG at build time (`ON` is whatever PGDG's `postgresql`
  package depends on — 18 today; a pin is a major, and a minor is refused), and
  every container starts an empty, throwaway cluster as your user on
  `localhost:5432` and `/var/run/postgresql`, before the prompt — your user is
  the superuser and has a database of its own, so a bare `psql` connects.
  Loopback is always allowed, so restricted mode needs no allowlist change.
  `POSTGRES_ROLES` and `POSTGRES_DATABASES` in `container.env` create roles
  (superuser) and databases at every start; the official image's
  `POSTGRES_USER`/`POSTGRES_DB` are not read. A server that fails to start
  leaves you a shell and a warning with its log; an image built for another
  major starts anyway and says so. It runs on a new shared runner,
  `start-services.sh` with one adapter per server under `services.d/`, which
  Redis, MySQL and MongoDB will reuse. See `docs/components/postgres.md`.
- **A Redis server inside the container: `redis=ON | OFF`.** Ubuntu 24.04's
  `redis-server` (7.0), started in every container before the prompt, as your
  user, on `redis://localhost:6379` — the IPv4 and IPv6 loopback only, so a
  Node client that looks up `localhost` as `::1` connects too. No password, and
  nothing written to disk. For the test suites and dev servers that expect one
  (Sidekiq, Action Cable, Celery, BullMQ). It takes no version, because Ubuntu
  carries one Redis; `./build.sh` refuses `redis=7.2` rather than ignore it. A
  `REDIS_PORT` an app sets in `container.env` does not move the server. See
  `docs/components/redis.md`.
- **A MySQL server inside the container: `mysql=ON | OFF`.** Ubuntu 24.04's
  `mysql-server` (8.0), started in every container before the prompt, as your
  user, on `localhost:3306` and `/var/run/mysqld/mysqld.sock`, loopback only.
  `root` and your user have no password, so a bare `mysql` connects and so does
  a Rails app with its generated `database.yml`. `MYSQL_USERS`
  (`name` or `name:password`) and `MYSQL_DATABASES` in `container.env` create
  users (every privilege) and databases at every start; the official image's
  `MYSQL_ROOT_PASSWORD`/`MYSQL_DATABASE` are not read. The data directory is
  initialised once, at build time, with the time zone tables loaded, so a start
  takes under a second. `performance_schema` is off, which saves about 230 MB
  of RAM. It takes no version, because Ubuntu carries one MySQL. See
  `docs/components/mysql.md`.
- **A MariaDB server inside the container: `mariadb=ON | <series> | OFF`.** For
  projects whose production runs MariaDB (a MySQL app keeps `mysql=`: MariaDB's
  SQL has drifted from MySQL 8's). `ON` is Ubuntu 24.04's MariaDB 10.11; a pin
  such as `mariadb=11.4` installs that series from MariaDB's own repository, and
  a series it does not publish for Ubuntu 24.04 fails the build by name. It
  behaves like `mysql=` — `root` and your user with no password, the same
  `MYSQL_USERS` / `MYSQL_DATABASES` — and serves the character set its package
  intends (utf8mb4), as the official `mariadb` image of the same series does.
  `mysql=` and `mariadb=` cannot both be on. With `db-clients=mysql`, `mysql`
  becomes MariaDB's client and `libmysqlclient-dev` stays. See
  `docs/components/mariadb.md`.
- **A MongoDB server inside the container: `mongo=ON | <series> | OFF`.**
  `mongod` and `mongosh` from MongoDB's own repository — `ON` is the 8.0 series,
  and a pin is a series (`mongo=8.2`) — started in every container before the
  prompt, as your user, on `mongodb://localhost:27017`, loopback only, with no
  authentication and nothing to create first. Its cache is capped at 0.25 GB,
  where MongoDB's default would take 1.5 GB of a 4 GB container. A release
  (`8.0.32`) or a bare major (`8`) is refused with the value to write instead,
  and a series MongoDB does not publish for Ubuntu 24.04 fails the build by
  name. On x86-64 it needs a CPU with AVX. See `docs/components/mongo.md`.
- **Copilot CLI describes every installed skill to the model:
  `SKILL_CHAR_BUDGET=25000`.** Copilot lists installed skills for the model
  within a character budget, read from `SKILL_CHAR_BUDGET` in its own
  environment and 15,000 by default. It fills that budget plugin by plugin, in
  load order, and lists a skill past it by name only, without its description,
  so the model cannot tell when to use that skill. Each entry costs 93
  characters plus its name and its XML-escaped description, so a few plugins
  with many skills overflow the default: one measured set needs about 22,700.
  Every container now gets `SKILL_CHAR_BUDGET=25000`. If your host exports
  `SKILL_CHAR_BUDGET`, or `sandbox.env`/`sandbox.local.env` sets it, that value
  is passed instead. Like the other variables the launcher sets, it is refused
  from `container.env` with a warning.
- **Claude Code describes every installed skill to the model too:
  `SLASH_COMMAND_TOOL_CHAR_BUDGET=40000`.** Claude Code's skill listing gets
  4 characters per token of the context window times
  `skillListingBudgetFraction` (0.01 by default): 8,000 characters at a 200K
  window, which every 200K subagent gets as well. Over budget it shortens every
  skill's description, and `claude --debug` logs `Skill listing over budget`.
  One measured plugin set needs about 31,100 characters. Every container now
  gets `SLASH_COMMAND_TOOL_CHAR_BUDGET=40000`, the 1M-window default. If your
  host exports `SLASH_COMMAND_TOOL_CHAR_BUDGET`, or `sandbox.env`/
  `sandbox.local.env` sets it, that value is passed instead. **Behaviour
  change:** the variable overrides `skillListingBudgetFraction` in your Claude
  Code settings, so inside the container that setting no longer has any
  effect. To choose a different budget there, export
  `SLASH_COMMAND_TOOL_CHAR_BUDGET` on the host. Your settings file is not
  changed. Like the other variables the launcher sets, it is refused from
  `container.env` with a warning.

## v0.9.20 — 2026-10-05

### Fixed

- **`tests/test-parsers.sh` no longer fails when your shell exports the memory
  limits.** Its `validate_memory_limits` defaults case ran with no values of
  its own and inherited an exported `CONTAINER_MEMORY`,
  `CONTAINER_MEMORY_RESERVATION` and `CONTAINER_MEMORY_SWAP`, so with
  `CONTAINER_MEMORY=8g` in a host profile it read `8g 4g 8g` and failed
  against the `4g 2g 4g` defaults. The case now clears the three first. Found
  by running the hermetic suite at v0.9.19 with a realistic host profile
  exported. Every other test passed that way.

## v0.9.19 — 2026-10-05

### Fixed

- **No launcher variable exported in your shell reaches an integration case
  any more.** v0.9.18 stopped the host pointers from leaking, but fifteen
  other documented launcher variables still passed straight through. They
  include `AI_CONTAINER_GROUP`, the `CONTAINER_*` resource limits and
  `CONTAINER_NAME`, and `GITHUB_PERSONAL_ACCESS_TOKEN` and
  `COPILOT_GITHUB_TOKEN`, which the launcher forwards into the container, so
  real tokens reached every test container. `tests/integration/lib.sh` now
  clears every variable `docs/configuration.md` documents for `sandbox.sh`,
  except the `SANDBOX_UID`/`GID`/`USER`/`GROUP` identity overrides, which the
  harness reads to know which user the container runs as. A case that sets a
  variable itself still gets it. `tests/test-integration-lib.sh` takes the
  list from that documented table rather than from `lib.sh`, so a launcher
  variable documented later either joins the list or turns that test red.
  Its failure messages report only those variables, never the rest of your
  environment.

## v0.9.18 — 2026-10-05

### Added

- **`ARCHITECTURE_REPO_PATH` mounts an architecture repository**, the fourth
  host pointer beside `VAULT_PATH`, `SPECS_PATH` and `DOCS_PATH`. Export it
  once in your shell profile and every container mounts the repository
  read-only at `/workspace/architecture`, and sees the variable re-exported
  at that path. It takes the `DOCS_PATH` grammar unchanged: `@<name>` for a
  registered repo volume, a `:ro`/`:rw` suffix, and re-pointing at an
  existing mount when the directory is already the working dir or a repo in
  `REPOS`. The name comes from product-architecture's own tooling, whose MCP
  server and `/check-radar`, `/create-adr` and `/validate-service` commands
  read it as the repository root, so they work inside the container
  unchanged. It is also listed in the qmd startup warning, like the other
  markdown corpora.

### Fixed

- **A host pointer exported in your shell no longer leaks into integration
  cases.** `tests/integration/lib.sh` neutralised a `sandbox.env` value but
  passed an exported `DOCS_PATH`, `REPOS` or `EXTRA_MOUNTS` straight through
  to every case that launches `sandbox.sh`, although its comment said
  otherwise. The pointers are meant to be exported once in a host profile, so
  the person running the corpus is the one most likely to carry them in.
  `lib.sh` now clears the launcher keys when it is sourced, before a case can
  set its own, and `tests/test-integration-lib.sh` checks that an exported
  value is dropped and a case's own value still arrives.

## v0.9.17 — 2026-10-02

### Changed

- **Code is cited by what it says, not by line number.** Comments and docs
  pointed at code as `file:line`, and those numbers had rotted: 21 of the ~55
  under `tests/` named the wrong line (fixed in #260). Nothing caught them,
  because the only guard checked AGENTS.md and the docs pages for a reference
  landing on a blank line. Every reference is now a snippet citation, a file
  name followed by a short quoted piece of the code meant, and
  `tests/test-code-references.sh` checks each one still occurs in its file. The
  same test refuses new numbered references unless the line carries a
  `ref-lint: allow:` marker with a reason. `tests/test-integration-shim.sh`
  stops pinning the launcher's `docker run -it` to a line number and checks it
  by content, so an edit higher up in `sandbox.sh` no longer fails it.

## v0.9.16 — 2026-10-02

### Added

- **The shell utilities agents reach for are baked into every image:** `rg`,
  `fd`, `tree`, `file`, `column`, `bc`, `make`, `sqlite3`, `zstd`, `xxd` and
  `less`. A missing one costs a failed turn, and the agent cannot install it,
  because nothing in the container can `apt-get`. Four of them were already
  failing with `command not found` in real sessions: `rg` (Codex prompts its
  model to prefer it), plus `file`, `column` and `bc`. `make` is the subtle
  one. The pyenv layer installs it with `build-essential`, but the cleanup purge
  removes it again, so an image without `ruby`, `db-clients` or `c-toolchain`
  had no `make`, and `make test` failed. They go in one unconditional layer
  after that purge, with no `sandbox.conf` key, adding roughly 20 MB. Changing
  the layer therefore does not recompile Python. Integration case
  `310-agent-utilities-delivered` checks that each tool is on PATH and actually
  runs, on every PR.

## v0.9.15 — 2026-09-29

### Changed

- **`.aws`, `.azure`, `.kube` and `.yarn` are mounted from the container group
  instead of straight from `$HOME`.** They were the last four host-shared paths,
  and not by design: they predate the group system and were never revisited, so
  a container could write the developer's real AWS credentials and `kubectl
  config use-context` inside the sandbox flipped the host's current context.
  They now behave like `.claude` and every other group-scoped dir, gated on
  their component key (`aws-cli`, `azure-cli`, `kubectl`, `yarn`), and
  `AI_CONTAINER_GROUP=host` still mounts `$HOME` as that group's contract says.
  A group bootstrapped `from:host` or `from:<group>` inherits `.aws`/`.azure`/
  `.kube` through `_copy_group_slice`; `.yarn` is mounted but not copied, being
  a regenerable package cache like `.ai-tools` and `.cache/ms-playwright`.

  **Action required for groups that already exist.** The bootstrap runs only at
  group creation, so an existing group gets an empty directory and the first
  container after upgrading starts with no AWS credentials and no kubeconfig.
  Nothing errors — the symptom looks like expired credentials. Copy them across
  once, per group:

  ```bash
  cp -a ~/.aws ~/.azure ~/.kube ~/.ai-containers/<group>/
  ```

- **`project-init.sh` lists the existing container groups to pick from.** The
  group prompt was free text: Enter gave `default`, but any other group had to
  be typed exactly, and a typo went straight on to the "Initialize from" menu
  as a brand-new, empty group, with no way back. It now shows a numbered list —
  `default` always row 1, so Enter is unchanged, then every group under
  `~/.ai-containers/` — and accepts either a row number or a name. A name with
  no group directory asks `Create it? [y/N]` first; Enter declines and shows
  the list again. `host` is not listed (it mounts the real `$HOME`), but typing
  it still selects it.

- **The testing evidence moved out of `AGENTS.md` into `docs/testing.md`.**
  `AGENTS.md` is loaded into every agent session, and `## Commands` alone was
  6,948 words — 47% of the file — most of it testing narrative: measurements,
  what was tried and refuted, how each guard came to be shaped that way. That
  is worth keeping and is not worth 20k tokens a session for work that never
  touches `tests/`. 24 paragraphs (3,447 words) now live in a new
  `docs/testing.md`; `AGENTS.md` drops from 14,912 to 11,958 words (−20%) and
  keeps every *rule* — every case must have been seen failing, the fixtures
  must not be consolidated, mutations and falsify must not be unified, phases
  1-3 are permanently burned, the floor is 5.1, shellcheck is a gate, runners
  are pinned — each now carrying a pointer to the evidence.

  The move was mechanical and asserted, not editorial: paragraphs were
  relocated verbatim and the script then verified that all 148 original
  paragraphs are still present across the two files. Rewriting while
  relocating is how a rule disappears with nobody noticing.

  Two guards had to follow the text, and this is the part worth reading. The
  `file:line` guard added days earlier scanned `AGENTS.md` only, and
  `tests/test-integration-shim.sh`'s stale-reference scan covered `'*.sh'` and
  `'AGENTS.md'` — so `sandbox.sh:1036`, which moved into `docs/testing.md`,
  would have become unguarded by both, silently re-opening the exact hole they
  exist to close. Both now scan the docs pages, with `docs/superpowers/**`
  excluded explicitly: a git pathspec's `*` crosses `/`, so `docs/*.md` alone
  also matches eight deliberately stale line numbers in the superpowers plans.
  Demonstrated by breaking the moved reference and requiring both to fail.

  One consequence was only visible once the new page was tracked, which is its
  own lesson: `test-docs.sh` derives its page list from `git ls-files`, so an
  untracked `docs/testing.md` was invisible to every check — the guards
  reported success having examined one reference instead of two. Staging it
  then surfaced nine bare script names (`run-all.sh`, `test-mutations.sh`, …)
  that a docs page must write as resolvable paths, and one (`run.sh`) that is
  ambiguous between the falsify and integration runners and was resolved per
  occurrence rather than by a blanket rule.

### Fixed

- **`tests/test-host-preflight.sh` failed on every Mac and passed in CI.** Its
  CRLF assertion normalises `host_crlf_files`'s unordered output with `sort`
  and compares it against a byte-ordered expectation (`Dockerfile` first), but
  `sort` collates by locale: under a developer's `en_US.UTF-8` the uppercase
  name sorts *after* `allowlist-domains.d/custom.txt`, so the assertion failed
  for a reason that has nothing to do with CRLF detection. Pinned to `LC_ALL=C
  sort`. Same class as the `/private/var` and `/bin/true` divergences
  `tests/portability.sh` exists for — the product was right, the test's
  assumption was not, and CI being ubuntu-only is why it went unnoticed.

- **Four stale claims in `AGENTS.md`, and the gap that let one of them rot.**
  `entrypoint.sh:203` pointed at a blank line (the pcap daemon moved to `:225`);
  two `tools.d` passages said "currently `dtctl`, `dtmgd`" although `acli` is
  both a descriptor and a `sandbox.conf` key, and one of them additionally
  claimed the `ON | x.y.z | OFF` grammar for every `tools.d` tool when `acli`
  is fetched from a vendor `/latest/` URL and can only be `ON | OFF`; the
  `bash-floor.sh` entry-point count said six and is nine; and the
  per-component allowlist-fragment list read as exhaustive while naming 8 of
  27, so it rots on every fragment added — it now points at
  `ls allowlist-domains.d/` instead of trying to enumerate.

  The line-number rot was invisible because nothing checked it:
  `tests/test-integration-shim.sh` scans for `sandbox.sh:NNN` only, pinning its
  own premise. `tests/test-docs.sh` now resolves **every** `file:line`
  reference in `AGENTS.md` and fails on a missing file, a line past the end of
  one, or a line gone blank — demonstrated against all three, including the
  exact `entrypoint.sh:203` defect. It deliberately cannot catch a reference
  that drifted onto another non-blank line; that needs a content assertion
  naming what belongs there, which is what the shim test does for its one line.

- **The group picker's one guaranteed property was untested: `default` on row
  1.** Every fixture in `tests/test-project-init.sh` planted groups that sort
  *after* `default` (`docs`, `work`), so building the menu without pinning
  `default` to row 1 produced byte-identical output and all eleven picker
  assertions stayed green — verified by mutation. On a machine with a group
  sorting before it (`alpha`, `backend`), row 1 becomes that group and Enter —
  the one gesture the picker exists to leave unchanged — silently selects the
  wrong group. A fixture with an `alpha` group now pins it; the mutant fails
  with `got 'alpha', want 'default'`.

  The same pass found `existing_groups`'s `LC_ALL=C sort` has no test and
  cannot have a hermetic one: glibc's `en_US.UTF-8` collates a dashed name
  differently, but macOS's `sort` does not reorder that pair and the
  bash-floor container ships only `C`/`C.utf8`/`POSIX`, so any test would pass
  whether or not the `LC_ALL=C` survived. That is now recorded at the line
  instead of left as an invisible, deletable defence.

## v0.9.14 — 2026-09-26

### Fixed

- **A tool set `OFF` in `sandbox.conf` was still runnable when another project in
  the same group had it `ON`.** Observed with `copilot=OFF`: `copilot` started in
  the container. `~/.ai-tools` is group-shared, so the sibling project's install
  sat in it, and two routes exposed it regardless of this project's config —
  `link-agent-tools.sh` linked every binary *present* into `/usr/local/bin`, and
  `/etc/profile.d/ai-tools.sh` put the tool home's `npm/bin`, `uv/bin` and `bin`
  on `PATH` wholesale. The linker now links only the tools in `AI_RUNTIME_TOOLS`
  (and removes its own link for one that is not), and the shared bin directories
  are off `PATH`, leaving `/usr/local/bin` the single route. The reconcile's
  leftover-npm-Claude fallback is gated on `claude-code` for the same reason.
  **Needs a rebuild** (`./build.sh`) for the `PATH` half. A package installed by
  hand with `npm-agent-tools install -g` is no longer on `PATH` automatically;
  call it by its full path under `~/.ai-tools/npm/bin`.
- **`project-init.sh`/`sync-to-projects.sh` died silently without `rsync`**
  (ported from mgd-ai-containers). Git for Windows' bundled bash ships none, and
  under `set -euo pipefail` `sync-to-projects.sh` printed `Syncing → …` and then
  stopped at `rsync: command not found`, copying nothing. Both now refuse up
  front, naming the fix (run from WSL, or install rsync). The check sits after
  `project-init.sh`'s sourcing guard, so `migrate-runme.sh` — which sources it
  and never calls rsync — still works without it.
- **A Windows checkout could look healthy and not be.** Native Windows git commonly
  checks the scripts out with CRLF line endings (bash then fails on `$'\r'`, and a CRLF
  allowlist line silently allows nothing), and without Developer Mode it turns the
  repo's symlinks into 9-byte text files while `git status` stays clean. A WSL clone
  under `/mnt/c` produces symlinks Windows git tools cannot read, plus slow mounts.
  A new `.gitattributes` pins LF. New `host-preflight.sh`, called by `build.sh`,
  `sandbox.sh`, `project-init.sh` and `sync-to-projects.sh`, **refuses** a CRLF
  script, Dockerfile, `tools.d` descriptor or allowlist fragment, naming the files
  and the fix, and **warns** about a checkout under `/mnt/<drive>` on WSL. Getting
  started now says to clone inside WSL on its own filesystem. `host-preflight.sh`
  is a shared file, so a project picks it up on the next sync.

### Added

- **Containers get a legible `--name`** (ported from mgd-ai-containers):
  `<project-folder>-<PID>` by default, `CONTAINER_NAME` to override, printed at
  launch. Several containers can already run from one image on one project;
  this makes them tell-apart-able in `docker ps` instead of Docker's random
  `adjective_surname`. The project folder is the launch dir's parent (a leading
  `.` from `.ai-containers` is rejected by Docker), sanitised to Docker's name
  rule. `docker-shim.sh` strips the launcher's `--name` before injecting its own.
  New `tests/test-container-name.sh`.

### Changed

- **nvm pinned to v0.40.8.**
- **Docs: Rancher Desktop is documented as a runtime on macOS and Windows**, alongside
  Docker Desktop and Colima (`docs/getting-started.md`), including the one setting
  it needs (`dockerd (moby)`) and, on Windows, WSL integration.
- **CI: `actions/checkout` v5 → v7** (ported from mgd-ai-containers).

## v0.9.13 — 2026-09-04

### Fixed

- **One unmeasurable control voided a 95-minute mutation corpus.** Phase 6 of a
  full local cycle failed with the ledger unscored — not on a mutant, but because
  1 of 34 **pristine** controls self-aborted at 27.2s (`signal=exit+scaffold`)
  while the other 33 passed and every mutant already had a verdict. Two causes.
  `tests/test-bash-dialect-lint.sh` bounded three single-file lints at a flat
  **10s** while the harness governing it allows **120** — a bound tighter than the
  governing clock cannot protect anything, since the harness expiry it pre-empts
  is the better verdict (the runner classifies its own timeout as `UNPROVEN`
  against the real budget). And `fr_run_control` mapped only `SURVIVED` to PASS,
  folding **`UNPROVEN`** — timed out, `SCAFFOLD-FAILED`, or killed by a signal —
  in with `KILLED`. Everywhere else in this tier that word is a property of the
  **host**: a mutant landing there is `UNPROVEN` rather than a false `KILL`, and
  AGENTS.md exempts it from the ledger outright. An unmeasurable control is now
  **retried once**, which measures the difference instead of guessing a threshold:
  transient load passes the second time, a persistently unmeasurable oracle fails
  twice and stays fatal, and a control that is genuinely **red on undamaged code
  is never retried**. Every retry is counted and reported, because a rising retry
  count is how a host says it is losing the ability to measure this tier.

- **The token reached `git` but not `curl`, and the naive fix would have broken
  builds without one.** Both clone layers set up a credential helper for `git`,
  and both then fetch their installer from `raw.githubusercontent.com` with
  `curl` — anonymously, in a layer where the token is already mounted. Stated
  plainly: unlike the git clones there is **no recorded curl failure** here
  (`raw.githubusercontent.com` is Fastly-cached and answers 200 anonymously); the
  warrant is that the token is already in the layer and costs one flag. But an
  unconditional `-H "Authorization: Bearer $GH_TOKEN"` sends an **empty bearer**
  when no secret is passed, and GitHub answers **404** — turning a working
  anonymous build into a failing one. The header now goes in a curl **config
  file**, written only when the secret exists and empty otherwise: one
  invocation covering both paths, the token kept out of the process command line,
  and removed with the installer because `/tmp` ships in the image. wkhtmltopdf
  is deliberately **not** changed — its release URL redirects cross-host, where
  curl strips the header by default.
- **Three version installs ran outside the retry loops that were added for
  exactly this.** nvm's `NODE_EXTRA_VERSIONS` loop, pyenv's always-installed
  latest, and its `PYTHON_EXTRA_VERSIONS` loop each download over the network,
  and one transient failure failed the whole build with no second attempt. The
  clean slate differs per tool, from the vendor source rather than by analogy:
  `nvm install <v>` on an already-present version **does not reinstall** — it
  prints *"is already installed"*, runs `nvm use`, and returns that status
  (`nvm.sh:3953`), with no `--force`, so a partial directory would make the retry
  **report success on a broken install**; the retry therefore uninstalls first,
  and deactivates before it, because `nvm uninstall` refuses the currently-active
  version (`nvm.sh:4120`). `pyenv install -f` is documented as *"install even if
  version appears already installed"* and is itself the clean slate.

- **A stale `GITHUB_TOKEN` failed builds that work fine without one.** The
  previous entry made `curl` present the token through a config file, and got the
  ABSENT case right — an empty config sends no header, so a build with no secret
  still fetches anonymously. There is a third state it did not cover, and it is
  the one a real machine reaches: a token that **exists and is stale**, rotated in
  `gh` but still exported from a shell profile — a case `AGENTS.md` already names
  as live. `-K` puts the header on the **first** request unconditionally, so with
  `-f` a credential the server will not honour fails the fetch outright.
  Measured 2026-09-03 against both installer URLs: no token `200`, valid token
  `200`, **stale token `404`**.
- **And GitHub answers such a credential with 404, not 401**, so the symptom is
  indistinguishable from *"the vendor moved the installer"* — the very diagnosis
  the `-f` on those lines is documented as making loud. A build that works
  anonymously stopped working because a variable was set, and the error blamed
  pyenv.
- **The `git` half of the same layer never had the problem**, which is what makes
  this an asymmetry rather than a cost of authenticating: git tries anonymously
  and presents the credential only **when challenged**. `curl` has no such
  protocol, so each layer now fetches its installer a second time **without** the
  config when the authenticated attempt fails. A stale token costs one wasted
  retry budget instead of the image. Verified end to end against the live URL —
  stale token, first attempt fails, fallback returns the real 17870-byte
  installer — and the guard is demonstrated failing two ways: a bare
  (untestable) authenticated `curl`, and a fallback that still sends the config.

- **`actions/upload-artifact@v5` is still node20, so a v4 → v5 bump fixes
  nothing.** GitHub is retiring the node20 action runtime. An action's runtime is
  declared in its own `action.yml` (`runs.using:`) and is **not** implied by how
  new the tag looks — which is the trap, because such a bump reads like a fix and
  passes review. Measured 2026-09-03 by reading each tag's own `action.yml`:
  `upload-artifact` is node20 at **v4 and v5**, and node24 at **v6 and v7**. Both
  call sites (`integration.yml`, `nightly.yml`) now pin **v7**, the current
  release. Input compatibility was checked in the same pass — v4..v7 share the
  whole input surface (v7 only *adds* `archive`, defaulted) and
  `if-no-files-found` stays `warn`, which matters because both sites upload a
  directory that need not exist under `if: failure()`.
- **And nothing was looking at action runtimes, which is why the half-fix would
  have landed.** `tests/test-workflow-runner-pinned.sh` already refuses an
  unpinned *runner*; it now also holds every `actions/*` pin at or above a major
  **measured** to be node24. The floor is a recorded fact with a date, not a
  derived one — a hermetic test has no network and cannot ask an action what
  runtime it uses — so what the guard claims is narrow: a pin cannot drift below
  what was verified by hand. A row naming an action no workflow uses fails as
  vacuous rather than passing as coverage. Demonstrated failing on `@v4`, on
  `@v5`, and on its own vacuity.

- **A stale `GITHUB_TOKEN` silently dropped a public tool.** #234 gave the
  Dockerfile's installer fetches an anonymous fallback for a credential the
  server rejects; `install-tools.sh` was the one place outside that change.
  Measured against `dynatrace-oss/dtctl`'s `releases/latest`: **no token 200,
  valid token 200, stale token 401**. `-f` turns that 401 into a failed transfer,
  `api_get` returns empty, and the tool is skipped — so a **public** tool that
  installs fine with *no* token stops installing because a variable was set. Every
  failure here is non-fatal by design, which is what made it quiet: the build
  stays green and the image simply ships without a tool `sandbox.conf` asked for,
  while the diagnostic advised *"set GITHUB_TOKEN"* — which is set. Both optional
  paths now retry anonymously, and the message distinguishes a stale token from
  an absent one. The **private** release-asset path deliberately does not: there
  the token is a requirement rather than headroom, so an anonymous retry cannot
  succeed. The fallback is written out at each site rather than wrapped in a
  helper, because a wrapper forwarding `"$@"` hides the `-f`/`--retry` flags from
  `test-build-fetch-retry.sh`'s per-site scan.
- `api_get`'s call-count assertions now pin the credential state explicitly.
  The new fallback makes the count depend on whether a token was configured, so
  inheriting `AUTH_ARGS` from the environment would have made those tests mean
  different things on different machines — green where `GITHUB_TOKEN` is unset,
  red where it is exported, for a reason unrelated to the code.

- **The new anonymous fallback ignored `private=yes`, contradicting the rule the
  same file states.** The previous entry added an anonymous retry so a stale
  token cannot silently drop a public tool, and scoped it deliberately: *"only
  where the token is optional… the private release-asset path therefore has no
  fallback, because an anonymous retry there cannot succeed"*. `install_repo_file`
  did not apply that rule — its fallback was unconditional. For a **private**
  repo-file tool with a token the server rejects, it spends a guaranteed-404
  request and then prints *"is GITHUB_TOKEN stale?"* over a case whose real cause
  is usually a missing or un-SSO-authorized token. `install_one`'s guard already
  covers an **absent** token; this is the other half.
- **It is latent in this repo and live in the port, which is why it is tested
  rather than observed.** Nothing here installs `repo-file` from a private repo
  (`dtctl`/`dtmgd` are public release installs, `acli` is `url`), but `tools.d/`
  is designed so a descriptor is all it takes — and the mgd port already ships
  one. The test drives the branch directly.
- **A count idiom that broke exactly on the failure path.** `grep -c` and
  `grep -vc` *always* print a count and exit 1 when it is **zero**, so the
  `|| printf 0` guarding four of them appended a second zero and the `(( ))`
  below died with `syntax error in expression`. Harmless while both counts were
  expected non-zero — and wrong precisely where an assertion has to explain
  itself. Demonstrated: with the old idiom the new private-tool assertion fails
  on **correct** code.

- **A fifth `grep -c` count kept the idiom #237 fixed at four others.** `grep -c`
  and `grep -vc` always print a count *and* exit 1 when that count is **zero**, so
  guarding one with a printing fallback appends a second zero and the arithmetic
  reading it dies with a syntax error instead of failing cleanly. It is wrong only
  on the zero path — which is the failure path, i.e. exactly when the assertion
  needs to explain itself, and why it survives review. Since the class has now
  recurred, the file gets a **sweep** rather than a third individual fix; the
  sweep assembles its own pattern and skips whole-line comments so it is genuinely
  subject to its own rule rather than exempted by path.

- **The count idiom survived in three more places, and the sweep is now
  mechanical.** #237 fixed four sites and #238 a fifth, each believed complete.
  Three more were live: `tests/falsify/run.sh` twice and
  `tests/test-integration-shim.sh` once. They break in three different ways, all
  observed rather than imagined — `(( n > 0 ))` dying with
  `((: 0\n0: syntax error in expression`; a `SKIPPED|…` record **split across two
  lines**, which the harvester reads as two malformed ones (silent corruption of
  the tier's own output); and a one-line `SCAFFOLD-FAILED` diagnostic splitting
  in two, precisely in the fork-failure case it exists to report.
- **The shim site was wrong twice over**, so fixing only the formatting would
  have left a bug: testing the *pipeline's status* cannot tell "`ps` failed"
  from "zero processes", and the fallback existed to say **unknown**. It now
  tests `ps`'s output, so `?` still means unknown and a count still means a
  count.
- **`|| true` is not the defect, and that distinction is the rule.** A fallback
  that prints *nothing* only discards grep's exit status — correct, and the
  dominant idiom here (18 lines of it). Only a fallback that **prints** appends a
  second value. A first version of the checker missed this and flagged 18 correct
  lines; a rule that flags correct code gets switched off.
- **`tests/test-count-idiom.sh`** now sweeps every tracked and
  untracked-but-not-ignored script for a counting `grep` whose `||` binds to it
  *and* prints. It judges each `||` against the command it actually guards, so a
  match-printing `grep … || echo '<absent>'` and an `[[ … ]] && x || y` ternary
  are left alone. The rule is tested on known-bad and known-good vectors before
  it is trusted on the tree, and is demonstrated catching **all eight** original
  sites.
- **And the in-file sweep it made redundant was removed.** `tests/test-tools-d.sh`
  had grown a 25-line self-sweep of the same class, written before the tree-wide
  rule existed. The tree-wide rule subsumes it and is strictly wider on both
  sides: it catches `|| echo 0`, which the in-file version missed, and it leaves
  an `[[ … ]] && x || y` ternary alone, which the in-file version flagged. Checked
  by planting a violation in that very file and watching the tree-wide sweep name
  it by `file:line`.

- **The `umask` guarding the curl credential file was a no-op.** Both clone
  layers write the token into a `curl -K` config, and that file was created with
  `: > /tmp/gh-curl.cfg` — under the **default** umask, 0644 for root — and only
  then written inside `(umask 077; … > cfg)`. A redirect does not change an
  existing file's mode, so the umask never applied. Measured: **644**
  pre-created, against **600** when created under the umask. The protection was
  written and did not protect.
- **Created mode-restricted instead**, with `install -m 600 /dev/null`, which
  sets the mode at creation, forces it even if the file somehow already exists,
  and still leaves it empty — the property the no-token path depends on, since
  an empty bearer would be a 404. Verified **inside a real build**:
  `CFG-MODE=600 SIZE=74`, where the same probe reported 644 before.
- **Exploitability was nil and the guard is here anyway.** Only root exists in
  that layer and the file is removed inside the same `RUN`, so it never reached
  a committed layer. But that is a property of the surrounding code, not of this
  line, and it is one moved `rm` away from mattering. Four assertions in
  `tests/test-build-fetch-retry.sh`, all seen failing against the exact form
  they replace. The neighbouring *emptied-first* check now matches the property
  rather than the `: >` spelling — it failed on a change that preserved the
  behaviour it names.

## v0.9.12 — 2026-09-02

### Added

- **`REPOS_PATH`, so an in-container tool can find the repositories without
  hardcoding the layout.** Forwarded into every container, defaulting to
  `/workspace` — the umbrella everything the launcher attaches lands under: the
  positional `[primary]`, every `REPOS` entry, every `EXTRA_MOUNTS` path.
  Consumers should filter (e.g. for a `.git` directory) rather than treat every
  entry as a repo, because `vault`/`specs`/`docs` and the `.agent-*` output dirs
  share that umbrella. Distinct from `REPOS`, which selects *which* repo volumes
  to attach.
- **The default lives in `sandbox.sh`, deliberately not in `sandbox.env`.**
  `sandbox.env` is written once by `project-init.sh` and `sync-to-projects.sh`
  never overwrites it, so a default placed there would reach new projects and
  silently miss every existing one. In code, it applies everywhere immediately
  and the env files stay pure override — which is also what makes the ordinary
  precedence (inline > `sandbox.local.env` > `sandbox.env`) work for free. The
  `sandbox.local.env` template gains a commented example rather than a live key,
  so no project pins a value that would outlive a future change to the default.

### Changed

- **`GITHUB_TOKEN` is now documented as strongly recommended for building**,
  where it was previously described as "always an optional rate-limit
  convenience, never a requirement". That was true of `tools.d/` and false of the
  image as a whole: two layers run vendor installers that `git clone` from
  github.com, and an anonymous clone GitHub chooses to throttle fails the build
  with a 401 on a *public* repo. Documented in `AGENTS.md`, `README.md`, and a
  new section in `docs/configuration.md`, including the quiet failure mode where
  a token rotated in `gh` but stale in a shell profile silently reverts the build
  to the anonymous path.

### Fixed

- **The pyenv layer downloaded a shim that piped the real installer into `bash`.**
  This Dockerfile states the rule at its nvm layer — *"`-o` then `bash FILE`, not
  `curl | bash`: a pipe hands bash whatever arrived, so a TRUNCATED download
  executes its prefix and reports success"* — and the pyenv layer obeyed it for a
  **270-byte stub** and then broke it for the 2850 bytes that matter.
  `https://pyenv.run` is not the installer; its entire body is
  `curl -s -S -L .../pyenv-installer | bash`, and that inner fetch carries no
  `-f`, no `--retry`, and runs in a shell with no `pipefail`, so curl's exit
  status is discarded outright.
- **What it would have cost, traced rather than assumed.** On a mid-transfer
  reset curl exits 18 while bash has *already executed the prefix*, and the
  pipeline reports bash's status. The installer's last four statements are its
  four `checkout` calls, so a truncation after the first yields pyenv with no
  plugins and **exit 0** — a silently, subtly broken image rather than a failed
  build. The layer now fetches the installer itself, with `-o` and `--retry`, and
  runs it as `bash FILE`, exactly as the nvm layer already does. The URL is the
  one `pyenv.run` resolves to, so it is the same installer rather than a new
  dependency; if pyenv moves it, `-f` makes that a loud 404.
- **The guard that would have caught it was written vacuous first, and that is
  recorded.** A check built on the existing `fetch_sites` extractor could never
  fire: that helper ends every segment at the first `| && || ;`, so a pipe is
  precisely what it discards. It passed, and was found hollow only by planting a
  `curl … | bash` and watching it stay green. It now has its own scan, joining
  continuations the way Docker does, and is demonstrated in both directions — it
  catches a piped fetch and does not mistake `| shasum` for a shell.
- **The two layers that clone from GitHub ran anonymous while a perfectly good
  token sat unused on the host.** `build.sh` has passed `GITHUB_TOKEN` as the
  `github_token` BuildKit secret for months, but only `install-tools.sh` ever
  mounted it — so the nvm and pyenv bootstraps, which are the layers that
  actually `git clone` from github.com, had no credentials at all. Anonymous git
  traffic sits in GitHub's low-budget tier; when that tier throttles an IP the
  build has nothing to fall back on. Both layers now mount the same secret and
  present it if it is there.
- **It stays optional, and that is asserted.** With no secret the clones are
  anonymous exactly as before — this repo ships no private tool and the token
  remains a rate-limit convenience, never a requirement. Verified by building a
  secret-mounting layer with no secret passed: the mount is empty and the build
  proceeds.
- **The token is presented through a credential helper, never a URL.** The
  obvious form — an `insteadOf` rewrite of the `https://github.com/` remote
  carrying `x-access-token` and the token as the URL's userinfo — embeds
  the secret in the remote URL — and git echoes remote URLs in some failure
  messages, which would publish it into the build log, the one place a BuildKit
  secret must never reach. `tests/test-build-fetch-retry.sh` refuses that form;
  the assertion was seen failing against it.
- **A bounded retry loop around each bootstrap, with a clean slate per attempt.**
  Necessary but not sufficient on its own: run against the live condition at 3
  attempts over 30s and again at 5 over ~150s, both failed every attempt. It is
  kept because it is what makes a genuinely transient failure survivable, and
  the reset was observed doing its job in a real build — clone 1 of 4 got
  through, clone 2 took the 401, leaving `$PYENV_ROOT` populated.
- **pyenv's reset is load-bearing for a stronger reason than nvm's, and the
  difference is a trap.** `pyenv-installer` refuses to run at all when
  `$PYENV_ROOT` exists — *"Can not proceed with installation. Kindly remove the
  '…' directory first."*, exit 1, before it touches the network. So without
  `rm -rf` a retry loop converts one failure into three deterministic ones.
  And unlike nvm's, that reset must **not** be followed by `mkdir -p`: nvm's
  `install.sh` needs its directory to exist, pyenv's exits 1 because it does, so
  copying nvm's loop verbatim breaks pyenv every time. Both directions asserted.
- **What the failure actually was, since the first diagnosis was wrong.** It
  presents as `fatal: could not read Username for 'https://github.com'` — a 401
  on a *public* repo. It is intermittent, not sustained: it cleared for about two
  minutes mid-session and returned. It is not protocol negotiation (v0 and v2
  both fail), and it is not a simple IP block — during one failing window `curl`
  of the same `info/refs` URL returned 200 from the same container while `git`
  got 401, and an authenticated clone succeeded where the anonymous one failed.
- **The new pyenv guard's extractor never terminated, so its strongest assertion
  could not fail.** `tests/test-build-fetch-retry.sh` cuts each vendor-installer
  layer out of the `Dockerfile` between a start anchor and an end anchor, then
  greps what it cut. pyenv's end anchor was written `uvx \/usr\/local\/bin\/uvx$`
  and the line it targets is `ln -sf "$PYENV_ROOT/shims/uvx" /usr/local/bin/uvx`
  — the **quote** between the two `uvx`es means it never matched, awk ran to EOF,
  and "the pyenv layer" became the whole rest of the file: **501 lines instead of
  105**, including `install-tools.sh`'s own `RUN`, which mounts the same
  `github_token` secret. So *"the pyenv clone layer mounts the secret"* passed
  with that mount **deleted from the pyenv layer** — demonstrated, not inferred.
- **Found-too-much is now its own verdict, separate from found-nothing.** The
  `-z` guard each block carried catches only a drifted *start* anchor; the half
  that actually broke was invisible to it. `awk` now prints a sentinel on the
  line it exits at, and a block that reaches EOF without one fails by name
  instead of silently widening to swallow every later layer. Both blocks — nvm
  and pyenv — are extracted and checked through the one helper, so neither can
  regain the hole alone. All three failure shapes were demonstrated: the deleted
  secret mount, a drifted end anchor, and a drifted start anchor.

## v0.9.11 — 2026-09-02

**A retry rule that stopped at the edge of the thing it was protecting.** v0.9.9
made every build-time `curl` carry `-f` and `--retry`, and
`tests/test-build-fetch-retry.sh` enforces that at every fetch site in the tree.
But a *fetch site* is where this repo asks the network — not where the script it
just downloaded does. Six vendor installers run in this Dockerfile, and nvm's
`install.sh` defaults to `install_nvm_from_git`: a bare `git clone --depth=1`
against github.com with no retry of its own.

**On 2026-09-02 that cost a whole cycle.** GitHub answered an unauthenticated
clone of a **public** repo with 401 — `could not read Username for
'https://github.com'`, which is its rate-limiting shape — and the build failed in
all three image variants, taking **all 36 integration cases** with it. The
identical build succeeded minutes later with nothing changed. The failure was
transient; the gap was not.

**The retry now wraps the installer, and the clean slate between attempts is the
half that is easy to leave out.** A failed clone leaves `$NVM_DIR/.git` behind,
and `install.sh` then takes its *already installed* branch and fetches into
whatever the last attempt left — so a retry over that debris is not a retry. The
loop resets `$NVM_DIR` first, and both halves are asserted in both directions.

**Scoped to the one installer with a recorded failure**, deliberately. Five
others run in this Dockerfile and none has failed; each would need its own
argument for what a second attempt does to a half-finished install, and that
argument wants evidence rather than symmetry.

### Fixed

- **A vendor installer's own network fetch was not retried, and it failed a whole
  cycle.** v0.9.9 required every build-time `curl` to carry `-f` and `--retry`, and
  `tests/test-build-fetch-retry.sh` enforces it — but that rule can only see the
  fetch that downloads an installer, never the fetches the installer then makes.
  nvm's `install.sh` defaults to `install_nvm_from_git`, a bare
  `git clone --depth=1` against github.com with no retry of its own. On 2026-09-02
  GitHub answered an unauthenticated clone of a **public** repo with 401
  (`could not read Username for 'https://github.com'` — its rate-limiting shape),
  which failed all three image variants and therefore **all 36 integration cases**;
  the identical build succeeded minutes later with nothing changed. The nvm
  bootstrap now runs inside a bounded retry loop that resets `$NVM_DIR` between
  attempts — a retry over a half-finished clone is not a retry, because `install.sh`
  then takes its *already installed* branch and fetches into broken debris.
  Asserted, in both directions, by two new checks in the same guard.
  **Narrowly scoped on purpose:** five other vendor installers run in this
  Dockerfile and none has a recorded failure; each would need its own idempotency
  argument for what a second attempt does, so widening this wants evidence.

## v0.9.10 — 2026-09-02

**A guard that was right by accident, and a review of the fix that found three
more of the same shape.** `build.sh` decided whether it had been sourced by
comparing `"${BASH_SOURCE[0]}"` to `"${0}"` as *strings* — a question about how
the caller happened to type the path, not about the shell. `ai_containers_config_digest`
sources `build.sh` by an absolute path; execute it by that same path and the two
are byte-identical, so the guard concluded "not sourced", the whole build body
ran inside the digest subshell, and that body computed the digest again.
**1077 processes over two hours, never reaching `docker build`.**

**It was found by running a test in order to delete it.** `tests/test-agent-tools-smoke.sh`
called itself a BLOCKING pre-merge gate and had never run in any layer — nothing
set `AGENT_TOOLS_SMOKE=1`, for four weeks. Its claims were each weaker than the
`packages`-tier case that absorbed them, so it went; but it was also the only
caller invoking `build.sh` by an absolute path — the *more* robust idiom — and
running it once before deleting it is what surfaced the recursion.

**A hand review of that fix found two more instances. A class sweep found
eight.** The two polarities fail in opposite directions: the `!=` form skips the
body of an executed script, the `==` form runs `main` during a source. All eight
were latent — no caller sources any of them by a path equal to its own `$0`
*today*, which is exactly what `build.sh` was on the day before
`ai_containers_config_digest` arrived. "No such caller today" is a fact about
callers, not about these files.

**Then the review of THAT work found three more, and every one of them was a
check that reported coverage it did not have.** Two new assertions used
`$REPO_DIR` in a file whose every other line resolves `$ENGINE_DIR` — so in the
`base/`-layout repo they passed against a `build.sh` that was not there, and
against the very fork bomb they exist for. A per-invocation cleanup `rmdir`ed a
parent that a concurrent worker's `mkdir -p` was still creating in two steps,
turning a real verdict into `SCAFFOLD-FAILED`. And a sweep that had just been
taught to skip synced working copies turned out to have a twin door left open:
this repo's own `.ai-containers/` was ignored by the developer's *global*
gitignore and by nothing in the repo, so `verify-on-host.sh` Phase 7 lints 22
scripts from whatever release that copy last synced.

**The through-line is one rule.** A check is not coverage until it has been seen
failing — in every layout it claims to run in.

### Fixed

- **`build.sh` fork-bombed when executed by an absolute path.** Its re-entry
  guard asked whether `"${BASH_SOURCE[0]}"` and `"${0}"` differed as *strings* —
  how the caller typed the path, not what the shell is doing.
  `ai_containers_config_digest` (`sandbox-common.sh`) computes the provenance
  label by **sourcing** `"$dir/build.sh"` after deliberately unsetting the
  re-entry guards, so executing `build.sh` by that same absolute path made `$0`
  byte-identical to `BASH_SOURCE[0]`: the guard concluded "not sourced", the
  whole build body ran inside the digest subshell, and that body computed the
  digest again. Measured 2026-09-01: **1077 `build.sh` processes over two hours**,
  one new level roughly every seven seconds, never reaching `docker build` at
  all. Every ordinary caller types `./build.sh` — including the `runme.sh`
  `project-init.sh` generates — so the blast radius was contained, but an
  absolute path is the *more* robust idiom and this was waiting for the next
  caller who used one. The guard now asks the shell: `(return 0 2>/dev/null)`
  succeeds outside a function only in a sourced file. Verified across all three
  cases — relative exec, absolute exec, and sourced-by-that-same-absolute-path,
  where the string form gets the third wrong — and asserted by
  `tests/test-provenance.sh` by effect, bounded, in its own process group,
  because a test for a fork bomb must not be able to leave one behind.
- **A documented command was not runnable.** `tests/integration/mutate.sh apply <id>`
  is printed in AGENTS.md as a copy-pasteable command and the file was committed
  `100644`, so that invocation failed with `Permission denied`. The repo's own
  tests call it as `bash "$MUTATE"`, which is why nothing noticed. `test-docs.sh`
  now checks that every script the docs show **as a command** — the first token of
  a line inside a fenced block — is committed executable; naming an interpreter
  (`bash ./verify-on-host.sh`) is deliberately not such a claim.
- **The test suite littered `/tmp`.** `falsify_run_oracle` roots the oracle's
  TMPDIR at `"$FR_SCRATCH/tmp/$token"`, and `FR_SCRATCH` is declared empty and set
  only by the run function — so a **direct caller** (a test sourcing `run.sh` to
  drive one oracle) got an absolute `/tmp/$token` that ignored its own `TMPDIR`
  and was never removed. Measured: **11 directories per hermetic suite run**, and
  513 accumulated in one developer's `/tmp` over three days. The root now falls
  back to the caller's `TMPDIR`, and the directory is removed per invocation.
  Verified by measurement: 11 → **0** new `/tmp` entries across a full suite run.

- **The sourced-or-executed guard compared argv strings in eight more files.**
  v0.9.9 fixed `build.sh`, whose guard asked whether `$0` and `BASH_SOURCE[0]`
  differed as *strings* — a question about how the caller typed the path, not
  about the shell. A hand review afterwards found two more instances; a scan
  matching **both polarities** found eight. The `!=` form (`project-init.sh`,
  `sync-to-projects.sh`) skips the body of an executed script; the `==` form
  (`install-tools.sh`, `install-agent-skills.sh`, and four `tests/falsify/`
  scripts) fails the other way round — sourced by the invoking path, the
  comparison is true and `main` runs during the source. All eight were latent:
  no caller sources any of them by a path equal to its own `$0` today, which is
  exactly what `build.sh` was until such a caller arrived. All eight now ask the
  shell: `return` outside a function succeeds only in a sourced file.
- `tests/test-sourced-guards.sh` asserts this by **effect** in both polarities
  and both directions — a guard that always returned early would satisfy the
  "sourced" assertion while breaking every invocation — and sweeps the tree so
  the idiom cannot return. It runs its subjects against a scratch copy holding
  no `projects.conf`, because a broken `sync-to-projects.sh` guard would
  otherwise sync every registered project on the machine.
- **…and that sweep then failed on any checkout that runs containers.** It swept
  every `*.sh` under the repo, including the `.ai-containers/` working copy
  `project-init.sh` puts beside a project — this repo included, when registered
  against itself. That copy holds the shared files as of the release it last
  synced, so a copy predating the fix above still carries the string compare it
  forbids. Measured on macOS: 76 of 77 hermetic tests passed, the one failure
  naming three hits, all in a v0.9.9 working copy and **none in the tree**. CI
  has no working copy, so it was green there — green where that is cheap, red
  where the developer is. A hit in a synced copy is a report about the copy's
  **age**, fixable only by `./sync-to-projects.sh` and already visible in
  `ai-containers-report.sh`'s per-project `VERSION`/`SCHEMA` columns, so the
  sweep now skips `*/.ai-containers/*` — with the exclusion demonstrated in both
  directions, since a filter matching too much would empty the ratchet and
  report success.

- **Two of the assertions added above were blind in the `base/`-layout repo.**
  `tests/test-provenance.sh` resolves the engine through an `ENGINE_DIR`
  fallback — the mgd port keeps the engine under `base/` with tests at the root
  — and every reference in the file uses it except the two new fork-bomb
  assertions, which used `$REPO_DIR`. In that layout there is no `build.sh`
  there at all, so `source` failed instantly, the bound saw a process that
  terminated, and the assertion PASSED. Measured by restoring the pre-#218
  string guard in both layouts: the flat one FAILS, the `base/` one PASSES
  against the very fork bomb the assertion exists for. `tests/test-sourced-guards.sh`
  had the same assumption in its scratch-engine copy, where it SCAFFOLD-FAILs
  instead — loud, but the class ratchet never runs there. Both now resolve the
  engine the way the rest of the suite does, and the provenance assertions state
  the subject must be present rather than reporting "not where I looked" as
  "correct".
- **The per-invocation cleanup added above raced its own `mkdir -p`.**
  `falsify_run_oracle` `rmdir`s the parent of the token directory, chosen over
  `rm -rf` so a concurrent worker's populated parent survives. That covers the
  wrong window: `mkdir -p "$parent/$token"` creates the two levels in separate
  steps, so an `rmdir` landing between them removes the parent, the second step
  fails `ENOENT`, and the `|| true` swallows it — `TMPDIR` is then exported
  pointing at a directory that does not exist, the oracle's `mktemp -d` fails,
  and the mutant leaves the measured set as `SCAFFOLD-FAILED`. Measured by
  hammering that interleaving: **19 missing directories in the first
  200-iteration round**. The same flaky-verdict class F30/F32/F64 are about, and
  nothing is bought by it — when a run scratch exists `fr_cleanup`'s
  `rm -rf "$FR_SCRATCH"` already owns that parent. The `rmdir` is now confined to
  the direct-caller case it was added for, where callers are tests running one
  oracle at a time.
- **This repo's own synced working copy was ignored only by the developer's
  global gitignore.** `project-init.sh` writes `/.ai-containers/` into every
  project it initialises; this repo, registered against itself, never got the
  line. Without the global one, `git ls-files --others --exclude-standard '*.sh'`
  lists 22 working-copy scripts, so `verify-on-host.sh` Phase 7 lints an engine
  copy as of whatever release it last synced — green in CI, which has no working
  copy, red on the machine that runs containers. The same shape as the sweep
  exclusion above, through the other door.

### Removed

- **`tests/test-agent-tools-smoke.sh`, which called itself a BLOCKING pre-merge
  gate and had never run in any layer.** Nothing set `AGENT_TOOLS_SMOKE=1` — not
  CI, not nightly, not `verify-on-host.sh` — for the four weeks since it landed,
  and its own plan's "BLOCKING gate" checkbox was still unticked. Three `SKIP`
  lines per `verify-on-host.sh` run reported this honestly and a `SKIP` reads
  like a pass at a glance. It is **superseded, not neglected**: read against the
  `packages`-tier cases line by line, both its assertions are *weaker* — it
  polled as **root** where case 700 asserts each binary resolves as the non-root
  agent in a non-login shell and proves it EXECUTES, and its second run passed
  even on a full reinstall, which is precisely what case 710 exists to detect.
  The one property it did not share — building from the developer's real
  `sandbox.conf` against their real `$HOME` — makes it a sanity check of one
  machine's configuration, and a check whose verdict depends on an untracked
  local file cannot gate a merge.
- **It earned one credit on the way out.** It was the only caller invoking
  `build.sh` by an absolute path, so running it once before deleting it is what
  found the fork bomb above. That detection is now permanent and cheaper: no
  docker, no network, under a second.

## v0.9.9 — 2026-08-31

**A patch, and a hardening release whose own hardening needed hardening.**
Fifteen build-time `curl`s gained `--retry`; three of them had no `-f`, which
makes a retry decoration — without it curl calls a 404 a successful transfer of
an error page, exits 0, and there is nothing to retry. `curl -LO` on a missing
kubectl release therefore left a 260-byte XML document in a file named
`kubectl`, and the next line installed it as the binary. A build that succeeds
and ships an error page is the worst shape a fetch failure can take, and it was
reachable for the whole of one afternoon.

**Every defect fixed here was introduced here.** Four merges went in; the review
of those four found three problems, and all three shared one cause — **a
convention that lived only in prose.** The retry rule was written down, correct,
and applied fifteen times by hand; hands missed three. A fixture copied the tool
it tested but not the file that tool sources, so fourteen assertions ran against
a script whose bash floor never loaded — and deleting the `source` line outright
would not have failed one of them. A paragraph documenting a new tool landed
between two rows of a table.

**So the rules are mechanical now.** `tests/test-build-fetch-retry.sh` requires
`-f` **and** `--retry` at every fetch in the `Dockerfile` and `install-tools.sh`,
reading command position off the *joined* logical line as Docker does — a first
cut that knew only separators found six of thirteen sites and pronounced the
file clean. `tests/test-changelog-coverage.sh`'s worlds now carry the floor, and
assert both that it is genuinely sourced and that one which refuses can stop the
tool.

**Two things in this release exist to stop a measurement lying.** All four time
bounds in the dialect-lint oracle called `fail` on expiry, and under
`tests/falsify/run.sh` a `FAIL:` line **is a kill** — so a slow machine credited
that oracle with catching mutations it never noticed, the one error the tier
cannot detect from its own output. Two constants had already failed there under
one mechanism before the instrument itself was changed. And
`changelog-coverage.sh` reports, before a tag is cut, which merges the notes are
supposed to describe: twice in two days a release was nearly published
describing none of the fixes it shipped.

### The other fifteen build-time fetches now retry, and five stopped piping into a shell

v0.9.8 hardened **one** `curl` — nvm's — and established the right convention.
Twelve network fetches in the `Dockerfile` and three in `install-tools.sh` still
carried the same exposure, and five of them still had the truncation hazard that
release fixed only for nvm.

`--retry 5 --retry-delay 2 --retry-all-errors` now covers go, kubectl (×2),
aws-cli, azure-cli, the github-cli keyring, the mongodb key, wkhtmltopdf, sdkman,
pyenv, rustup and kiro, plus `install-tools.sh`'s `api_get` and its three
release/asset downloads.

**`--retry-all-errors` was contested and the measurement settled it.** The
argument against was that a 404 from a genuinely wrong URL should fail now rather
than five attempts later. v0.9.8's entry carries the counter-evidence: several
builds in one morning could not fetch nvm v0.40.6 while v0.40.7 succeeded, and
v0.40.6 worked again later. That is a CDN edge serving one path inconsistently,
so the 404 **is** the transient case — and it also reconciles two reported build
failures with six clean installs measured the following day.

**And five more pipes became files.** `curl | bash` hands the interpreter whatever
arrived, so a truncated download executes its prefix and reports success. sdkman,
pyenv, rustup, azure-cli and kiro now fetch to a file first, as nvm already did.
`rustup`'s `sh -s --` becomes `sh FILE`, since `-s` means "read the script from
stdin" and there is no longer a stdin to read.

Verified by building with **all eleven affected components enabled** — the default
`sandbox.conf` turns on exactly one of them, so a default build would have proved
nothing — and by reading the build log to confirm the reshaped commands are what
ran, with zero occurrences of the old pipe form.

### Three build-time fetches could not fail, so their retries were inert

v0.9.9's sweep put `--retry 5 --retry-delay 2 --retry-all-errors` on fifteen
fetches. Three of them had no `-f`, and without `-f` curl treats an HTTP error
as a **successful transfer of an error page**: it exits 0, writes the body to
the output file, and `--retry-all-errors` retries nothing because nothing
failed. Measured against a real 404 — `rc=0` and a 260-byte XML document
without `-f`, `rc=22` and a retry with it.

kubectl was the one with teeth. `curl -LO` on a 404 leaves that XML in a file
named `kubectl`, and the next command is `install kubectl /usr/local/bin/kubectl`
— a build that succeeds and ships an error page as the binary. aws-cli and
azure-cli fail more loudly (unzip and bash both choke on HTML) but retried
nothing either.

**The convention existed only in prose, which is how three sites missed it.**
`tests/test-build-fetch-retry.sh` now requires every fetch in the `Dockerfile`
and `install-tools.sh` to carry both `-f` and `--retry`, and names the line when
one does not. It reads command position off the **joined** logical line, as
Docker does: `apt-get install … ca-certificates curl gnupg` puts `curl` at
column 0 of a continuation line, and a rule judging physical lines calls that a
fetch. Seven of the thirteen Dockerfile sites sit behind `then` or a `case` arm,
so the keyword list is load-bearing rather than decorative. Demonstrated red on
the three lines as merged, green after.

### A timeout was being reported as an assertion failure, which the tier reads as a kill

`tests/bash-dialect-lint.sh` is a falsify **oracle**, and all four of its time
bounds called `fail` when they expired. Under `tests/falsify/run.sh` a `FAIL:`
line **is a kill** — so a slow machine credited this oracle with catching
mutations it never noticed, which is precisely the error the tier cannot detect
from its own output.

**The file already said so.** Its own calibration note reads: *"A `p_timeout`
whose expiry calls `fail` converts SLOWNESS into a `FAIL:` line, and under
`tests/falsify/run.sh` a `FAIL:` line is a KILL."* The diagnosis was written
down, and then the remedy applied twice was a bigger constant.

**Two constants have now failed here, one mechanism:**

| date | bound | outcome |
|---|---|---|
| 2026-08-30 | whole-tree, flat 30 s | control red at 35.6 s, corpus unscored |
| 2026-08-31 | whole-tree floor raised to 120 s | held — but a flat 10 s **single-file** bound went red at 49.6 s |

The second was on a quiet machine with `--jobs auto` resolving to **one** worker,
and this file's own note already records two pristine controls of itself, in one
run, taking 8 s and 132 s. **No constant spans 16×**, so raising the 10 s would
only have scheduled the third failure.

The right channel already existed and is named for exactly this: `SCAFFOLD-FAILED:`,
which `falsify_verdict` checks *before* the kill branch and scores UNPROVEN. All
four bounds now print it and exit 1 rather than calling `fail`. Slowness costs a
verdict, which is honest, instead of manufacturing one.

### A release-time report for what the notes should cover

Twice in two days a release was nearly cut with merged fixes described nowhere
(#200/#201, then #211/#212). `changelog-coverage.sh` lists the non-docs merges
since the last tag alongside the `Unreleased` entry count, so the notes can be
read against what they actually ship. `--check` turns its one mechanical
condition — non-docs commits exist and `Unreleased` is empty — into a non-zero
exit; by default it always exits 0, because it reports rather than gates.

**A per-PR gate was designed first and rejected on measurement.** "You changed
code, so add an entry" fires on about twenty of this repo's 43 merges since
v0.9.3, most of them test-coverage slices this project deliberately summarises
at release time. The refined "Unreleased must be non-empty" variant additionally
fires on **every release commit**, because a release moves entries out of
`Unreleased` and empties it by construction — eight false positives in fourteen
sampled commits. A check that cries wolf on half of all commits is suppressed
within a week and then catches nothing, which is worse than no check because it
looks like coverage.

**One heuristic was written and then removed**, for the same reason: matching PR
numbers from merge subjects against the `Unreleased` text flagged both merges it
was pointed at, and both were already described in full without their numbers
spelled out. 100% noise on first contact. What ships has no false-positive
concept at all.

The classifier reads each merge's **first-parent diff**, not `git show`: a merge
commit has no diff of its own, so `git show --name-only` prints nothing and a
classifier built on it calls every merge docs-only, leaving the alarm unable to
fire. `tests/test-changelog-coverage.sh` lands a real `--no-ff` merge for that
reason — a squashed commit would pass against the broken implementation too.

### A fixture that could not load the tool it was testing

`tests/test-changelog-coverage.sh` copied `changelog-coverage.sh` into its
worlds but not the `bash-floor.sh` it sources from beside itself. The source
failed, bash wrote `No such file or directory` into every assertion's captured
output, and — the script does not `set -e` — the floor guard was simply never
loaded. All fourteen assertions passed that way, and **deleting the source line
outright would not have failed one of them**.

The fixtures now carry the floor, one assertion proves it is genuinely sourced
rather than merely named, another proves a floor that refuses stops the tool
before it reports anything, and a third fails if any world makes the script
report a missing file.

### A paragraph inside a table

`docs/contributing.md`'s note about `changelog-coverage.sh` landed between two
rows of the workflow table, ending it early and leaving the
`update-nvm-version.yml` row to render as literal pipes. Moved below the table.

## v0.9.8 — 2026-08-31

**A patch. No new key, no new column** — and the one entry that reads like a
feature is a repair: `sandbox.conf` shipped `nvm-version=` **pinned**, and the
pin was defeating the weekly job meant to keep it current. `sync-to-projects.sh`
never touches a key a project already has, so that PR reached no existing
project while every new one froze its own copy. The version now lives only in
the `Dockerfile`, which a sync *does* refresh. Its download also retries, and is
fetched to a file before being run — a pipe hands `bash` whatever arrived, so a
truncated download executes its prefix and reports success.

**This release closes the register.** Every finding from two adversarial reviews
is resolved: nine fixed, one that needed no action (measured, not assumed), one
tried and refuted with the measurement recorded at the site, and the three
"cosmetic" items — of which one was not cosmetic at all. `has_run` matched a
bind-mount path as a **regular expression**, so `tmp.XXXXXXXXXX`'s dots meant
*any character* and an assertion could pass on a mount it never asked for.

**The theme across all of it is guards that could not fire.** A scan that skipped
the files most exposed to it, because a sourced file runs under its caller's
shell options and the scan only read files that set them themselves — which left
`docker logs … | grep -qE` reporting **no match for a log that matched**. A check
exempted by any mention of its own regex anywhere in a file. An assertion whose
subject never ran. None broke anything; all advertised protection they did not
provide.

**Three defects were introduced by these fixes**, which is the honest measure of
the work. Two were caught by the repo's own gates within a minute each. The third
was not, and the reason is worth keeping: it made `run-all.sh` resolve its
"real" `mktemp` to another shim when nested inside itself, so the two exec'd each
other forever — and its only symptom was **slowness**, which nothing asserts. It
cost twenty minutes of a stalled suite run and an oracle reported as hanging,
neither naming a cause.

### The nvm version now lives in one place, and its download retries

- **`nvm-version=` in `sandbox.conf` is empty by default.** It shipped pinned,
  and the pin was the problem: `sync-to-projects.sh` never touches a key a
  project already has, so every project carried a frozen copy of the version and
  the weekly `update-nvm-version.yml` PR reached none of them. The one file a
  sync *does* refresh is the `Dockerfile`, so keeping the version only in its
  `ARG NVM_VERSION` means a project on the default tracks it for free. Setting a
  tag still pins a project deliberately.
- **The weekly job updates the `Dockerfile` alone**, and now verifies its own
  edit landed — `sed -i` reports success when its pattern matched nothing, so a
  renamed `ARG` would have opened a PR changing no file while reporting the
  version as updated.
- **The nvm installer download retries, and is fetched before it is run.**
  `raw.githubusercontent.com` fails intermittently: measured 2026-08-31, several
  builds in one morning could not fetch `v0.40.6` while `v0.40.7` succeeded, and
  `v0.40.6` worked again later — nothing about the tag had changed.
  `--retry-all-errors`, because the failures are not only the transient classes
  curl retries by default; a missing tag still fails, five attempts later and no
  less clearly (measured: rc 22 in 10s).
- **`-o` then `bash FILE`, not `curl | bash`.** A pipe hands bash whatever
  arrived, so a truncated download executes its prefix and reports success. With
  a file, a short read is curl's failure and the build stops there. That hazard
  was not what was reported, and it was in the same line.

**An existing project keeps the tag it was created with** — no sync will clear
it. Blank that one line and it follows the `Dockerfile` from then on. That is a
one-time edit per project, deliberately not automated: a migration cannot tell a
value someone chose from one they merely inherited.

### Three "cosmetic" findings, one of which was not

The last three items from the review, taken because *"no behavioural effect"* is
not a reason to leave a trap for the next editor.

- **`grep` was reading a path as a regular expression**, and this one is not
  cosmetic at all. `has_run` matched a bind-mount argument containing
  `tmp.XXXXXXXXXX`, whose dots a basic regular expression reads as *any
  character* — so `/tmp/tmpXAAAAAAAAAA/...` satisfies an assertion asking for
  `/tmp/tmp.AAAAAAAAAA/...`. Demonstrated both ways; `-F` now.
- **`runs()` was redefined mid-file** with a different output shape — the first
  strips the leading `run `, the second kept it — while `run_has()` went on
  consuming the first shape. Renamed to `runs_raw()`, so two shapes are two
  names.
- A `printf` de-indented to column 0 inside an `if` block, now aligned.

### The rest of the review, and a recursion the fix for it introduced

The findings left open at v0.9.7, taken in full.

- **The `grep -q`-under-`pipefail` guard could not see the files most exposed to
  it.** It scanned only scripts that set `pipefail` *themselves* — but a sourced
  file runs under its caller's options, so `tests/integration/lib.sh` (no `set`
  line, sourced into a runner that sets `pipefail`) sat outside the rule with two
  live pipelines. One mattered: `docker logs … | grep -qE` on a log large enough
  that grep exits first, the producer takes SIGPIPE, and a **matching** log is
  reported as no match — a false FAIL on the assertion hardest to disbelieve,
  since the evidence for it is the output being discarded. Both captured now, and
  the scan follows `source` lines.
- **Two scans read only tracked files**, so a test written but not yet `git
  add`ed was outside every rule here — exactly when a new offender is most
  likely and least likely to be noticed.
- **A claim measured and corrected rather than repeated.** The `--suffix`
  assertions were said to guard against the shim "silently dropping the
  steering". They cannot: GNU implies `--tmpdir` when given no template, so those
  calls land in `TMPDIR` whether the shim intervenes or not. What they *do* pin
  is that an operand-looking argument makes the shim pass through instead of
  appending a second template.
- **`/usr/bin/mktemp` hardcoded in two places**, which on a host that keeps it
  elsewhere collapses every `mktemp` call in the suite, and in the test made four
  assertions skip citing the wrong reason.
- One finding needed no action: the shim's pass-through set already handles
  `--tmpdir` in both spellings, measured.

**And the mktemp fix introduced a recursion, which is the part worth reading.**
`run-all.sh` **nests** — a falsify oracle *is* `run-all.sh`, and fixtures inside
it run `run-all.sh` again — so resolving the real `mktemp` with a bare
`command -v` in the inner one returns the **outer shim**. The two then exec each
other forever. It cost 20 minutes of a suite run stuck in one test and an oracle
reported as hanging 180 seconds without asserting, neither of which named a
cause. The resolution now strips shim directories from `PATH` first, and a test
asserts it — including that the exclusion in the test and the one in
`run-all.sh` have not drifted apart.

## v0.9.7 — 2026-08-31

**A patch, and it is mostly about measurements correcting each other.**

**An adversarial review of v0.9.3–v0.9.6** returned eleven findings and led the
release: a platform probe that was not valid on the platform it existed for, an
exit-trap rule whose guard check was file-scoped (so any mention of `BASHPID`
anywhere exempted a file, including the rule's own regex), two assertions that
passed on paths where their subject never ran, and a scratch directory leaked on
an early return.

**Then executing the derived arm refuted part of the review's own reasoning.**
The probe fix was justified by BSD getopt treating any `--`-prefixed argument as
the end-of-options marker, generalised from `mktemp --tmpdir` — and its commit
said plainly that the BSD arm was *derived, not executed*. Run on macOS 26.6.2
the next day, BSD `script` **rejects** `--version` at getopt: no file, no shell,
no hang to close. The generalisation was the error, and the durable lesson is
sharper than the claim it replaced — **`--`-prefixed handling is per utility,
not a property of BSD getopt**. The change is kept on the grounds that survive.
Both arms are executed now rather than one derived.

**A third correction followed the second:** the `.gitignore` note repeating that
refuted mechanism outlived the commit that refuted it, because the fix reached
`portability.sh` and the CHANGELOG and not the one place a reader meets the
claim first.

**And a bound that was calibrated on one platform.** The whole-tree lint ratio is
97× on the reference machine and 227× on macOS, so the multiplier derived a
bound *below* the honest cost there. Measured: idle 10.2s, eight CPU-bound loops
12.1s — load alone is not it — eight fork-heavy loops past 300s. Fork
contention, not CPU, and macOS is slow at forking. Floor raised 30s → 120s.

Two defects were introduced while fixing the review's findings, both caught by
the repo's own gates within a minute: an assertion that named a variable which
did not exist, so its subject never ran; and a `grep -q` pipeline under
`pipefail`, flagged by the test that exists for exactly that. One recommendation
was tried, measured to break three assertions, and reverted with the measurement
recorded at the site.

### Phase 6 could not complete on macOS, and the control mechanism is what said so

`tests/bash-dialect-lint.sh` is a falsify **oracle**, and it carried a
load-sensitive time budget — the exact class its own comment records being
bitten by on 2026-08-22. On a Mac an **unmutated** tree scored a kill:

```
CONTROL FAILED — the PRISTINE oracle went red under this run's own load
  (signal=exit+failline, 35.6s): tests/bash-dialect-lint.sh
FAIL: the whole-tree run did not terminate within 30s
  (calibrated from a worst single-file lint of 45ms)
```

The run then refused to trust the kills around it and declined to score the
ledger. **That is the guard working**, and it is why this was found at all
rather than shipping as a handful of unexplained verdicts.

**The calibration assumed a platform-stable ratio, and there isn't one.**
Reference: single-file ~6 ms, whole tree ~580 ms — 97×. macOS: worst sample
45 ms, idle tree 10.2 s — **227×**. And the cause is not CPU but **fork
contention**, the property already recorded beside `fr_fork_cost_cap`:

| condition | whole-tree lint |
|---|---|
| idle | 10.2 s |
| 8 CPU-bound loops | 12.1 s — load alone is not it |
| 8 fork-heavy loops | **> 300 s** |
| the real tier, one worker | > 30 s |

No constant survives that third row, and none needs to: the bound exists only
to tell *terminated* from *hung*, and past it `run.sh`'s own per-mutant clock
takes over and scores UNPROVEN — which the surrounding rule already says to
prefer over a false KILL. The floor moves 30 s → **120 s** (4× the observed
real-tier cost, 12× idle); the multiplier is deliberately **unchanged**,
because re-tuning it to another constant would only relocate the same platform
assumption.

The middle test point had to move with it — at a 120 s floor a 300 ms sample is
floored, so the case would no longer distinguish the derivation from the
constant, which is the one job those three points have. Re-pointed to
600 ms → 180 s. All three demonstrated failing: reverting the floor (1 assertion),
weakening the multiplier (2), replacing the derivation with a flat constant (2).

**Not a product regression.** On the same tree, phases 5 (75/75 in all three
arms), 7 (shellcheck 0 over 165 scripts) and 4 (36 of 36 integration cases) all
passed. Phase 6 failed to **measure**, not to pass.

### A stray `typescript` reached the repo root

`script(1)` writes `typescript` in the **current** directory when given no file
argument, so a bare `script` run while testing `p_pty` left an empty one behind
and it was committed. That is the same mechanism the `p_pty` probe fix above
addresses — BSD `script --version` names no file, so it opens this and execs an
interactive shell.

`tests/test-portability.sh` already asserts that sourcing `portability.sh`
creates no file in the current directory, and that assertion **passes**: it
guards the code path, but the artefact predated it and nothing checked that a
stray one is not *committed*. Removed, and `/typescript` added to `.gitignore`
so the recurrence is structurally impossible rather than dependent on someone
reading `git status` before `git add -A`.

### What an adversarial review of v0.9.3–v0.9.6 found

A review of the four releases returned PASS WITH RECOMMENDATIONS and eleven
findings, none a correctness bug on Linux. These are the ones worth fixing, and
the macOS one is the reason this could not wait for the port.

**The list below does not add up to eleven, and that gap is recorded rather than
rounded away.** Counting what is here: three named findings, four gathered under
"Smaller", and one recommendation tried and refuted — eight or nine depending on
whether the two stale assertions count once or twice. The remaining two or three
were not individually written down at the time, so nobody can now say what they
were or why they were dropped. "Not worth fixing" is a legitimate answer; an
unrecorded one is not, because it cannot be checked. The count is left as the
review's own total rather than trimmed to match the list, so the discrepancy
stays visible.

- **`p_pty`'s probe was hardened, and the reason given for it was wrong.** The
  probe ran `script --version`; it is now `script -q /dev/null --version
  </dev/null`, captured rather than piped. That change is right and stays: no
  BSD variant *can* write a stray `typescript` when the output file is named,
  nothing can read the terminal, and `$( )` avoids `grep -q` under `pipefail`
  selecting the wrong arm from a SIGPIPE. **The stated mechanism, however, was
  derived rather than executed — the entry said so — and executing it refuted
  it.** Measured on macOS 26.6.2 in a clean directory: `script --version` exits
  **1** with `script: illegal option -- -`, creates **no** file and execs **no**
  shell, and the old probe line answered `BSD` — correctly. BSD `script`
  *rejects* `--version` at getopt rather than treating `--` as the
  end-of-options marker, so there was no default `typescript`, no interactive
  `$SHELL` and no hang on this platform, and the stray `typescript` once
  committed here did not come from this probe. The generalisation is the lesson:
  it was reasoned from `/usr/bin/mktemp --tmpdir -u`, which this repo *did*
  measure exiting 0 on BSD, but the `--`-prefixed-argument behaviour is
  **per-utility**, not a property of BSD getopt. One measured utility licenses no
  conclusion about another — which is itself the argument for a probe that does
  not depend on which way any of them jumps.
- **The exit-trap rule advertised coverage it did not have.** Its guard check
  was file-scoped, so a file was exempted by *any* mention of `BASHPID`
  anywhere in it — including the assertion that the guard must not be inert, and
  the rule's own regex. Two of the in-scope files were permanently un-flaggable,
  one of them the file where the hazard was first observed. And it matched only
  `trap … rm -rf … EXIT`, so `trap 'sweep' EXIT` and `trap fr_cleanup EXIT` —
  the two most destructive EXIT traps in the repo, both in files that fork —
  were invisible to it. Now per trap line, and it sees named cleanups.
- **The trap hazard, measured exactly.** A backgrounded `( … ) &` subshell does
  **not** run the parent's EXIT trap, on normal exit or on SIGTERM. A
  backgrounded **function** does, but only when signalled. Neither of the two
  newly-visible traps is a live bug — falsify only TERMs those workers from
  inside the cleanup itself, and every `it_timeout` caller passes an *external*
  command, which execs — but both are guarded now rather than exempted, so the
  first fork of a shell function does not reintroduce it.
- Smaller: `probe_launcher` leaked its scratch on an early return (F66's class,
  relocated by the fix for it); one of five `--timeout 1` sites was missed by the
  flake fix; two assertions passed on paths where their subject never ran; and
  `FALSIFY_SOURCE_ONLY=1` gated nothing, the variable existing nowhere in the
  runner.
- **One recommendation was tried and refuted.** Narrowing the fake docker's
  `run *)` arm to the reclaim cannot work — that `case` matches on two words, so
  no pattern naming a later flag can match, and the runner legitimately starts
  other containers through it. Measured: three assertions red. Reverted, with
  the measurement recorded at the site.
- The probe rewrite drops the corpus from 552 mutants to 551: a `case` has no
  condition to negate where an `if` had one. Stated rather than absorbed.

## v0.9.6 — 2026-08-30

**No product code changed in this release.** `sandbox.sh`, `repo.sh`, `build.sh`,
the Dockerfile and every runtime script are byte-identical to v0.9.5. This is a
release about what the tests now catch — and it closes **F1**, the oldest open
finding in the backlog, leaving that file with **no open entry for the first
time**.

### F1 closed: `repo.sh`'s destructive commands are asserted, not merely executed

`repo.sh` owns the operations that delete data shared by every project on the
machine. Two weeks ago the hermetic suite executed two of its functions. It now
executes all 22 — and, more to the point, **asserts** them: mutation score went
from 185 killed / 102 survived to **208 / 79** over the same 289 mutants, with
the ledger cost of adopting the file dropping from 67 to **58 identities**.

Three gaps closed, each guarding a different way to lose data:

* **`ensure_seed_image`'s three refusals had never executed at all.** The
  function was reported covered by the "22 of 22" pass and was — *at function
  granularity*. The fake `docker` answered `image inspect` with an unconditional
  `exit 0`, so every run returned at its second line. The refusals below guard
  building over a deliberately pinned image, seeding from a helper that was never
  built, and — worst — continuing past a **failed** build to run the seed with an
  image that does not exist. That last one is asserted on "no seed run followed",
  not on the exit status: a command that exits 1 *after* seeding passes a status
  check.
* **`cmd_gc`'s confirmation** was filed as needing a tty and did not. Inverting
  `[[ -t 0 ]]` yields the same status *and* the same untouched volumes, because
  `read` meets EOF, the reply is empty, and it aborts. Only the wording separates
  them.
* **The consent comparison** — the line that decides whether typing something
  other than `yes` actually stops a destructive command — is now driven through a
  **real tty**, on all three of `rm`, `reset` and `gc`, in both directions.

**Closed to the practical limit, not abandoned.** 58 identities remain,
overwhelmingly `cond-negate`/`logic-flip`, and they are named as out of scope
rather than quietly dropped.

### A correction that outlives its numbers: the ledger counts identities, not mutants

The survivor ledger keys on `<file>:<operator>:<sha-of-the-line>`, so **two
byte-identical lines are one identity**. For a week the decision on whether to
adopt `repo.sh` rested on a written figure of "103 exemptions" — that was the
*record* count, and the real cost was 58. Wrong by 45, in the sentence that was
the stated basis of the decision.

Both directions of that collision are now recorded, because they pull opposite
ways: two identical lines can **split** one identity's verdict across them (one
killed, one hanging), and a slice touching three identical lines **multiplies**
into far fewer ledger entries than its record count suggests.

### `p_pty`, and the arm no CI job here can run

`tests/portability.sh` gains `p_pty`, which gives a command a real tty — GNU
`script` takes the command as one string, BSD takes argv, and no single
invocation satisfies both.

Both arms are measured rather than assumed: the GNU arm on Linux and in the
bash-floor container, the BSD arm on macOS 15. And because **every CI job here
runs `ubuntu-24.04`**, the BSD arm is executed by nothing in this project — so it
is pinned mechanically as well, or a typo in it would ship green forever and
surface only on a developer's Mac.

Adding it also demonstrated a hazard worth stating: `tests/portability.sh` is a
mutation target, so a two-armed platform probe added to it creates mutants no
single-platform run can kill. That failed the ledger ratchet with three
unclassified survivors while every other gate stayed green.

### Measuring the mutation tier is a Linux job, and that is now written down

Measured over the same corpus: CI scores 548 mutants in ~11 minutes (~1.2 s
each); a macOS host scores 289 mutants of one deferred target in ~100 minutes
(~21 s each) — **~17× slower**, and not buyable with workers, since more of them
converts KILLED into UNPROVEN.

So `AGENTS.md` now states the cadence: **per slice, demonstrate** — damage the
line and require the new assertion to go red, which is the causal claim and costs
minutes; **per batch, score, on Linux**. A score moving by +12 does not say which
assertion earned it.

## v0.9.5 — 2026-08-30

**A patch, and both entries are repairs to this project's checks on itself.** No
new `sandbox.conf` key, no new column, nothing a consumer has to adopt.

**Each one corrects a claim this repo made about its own tests, and neither
correction came from reading.** v0.9.4 said the EXIT-trap hazard was "latent in
47 files"; counting what actually forks put the exposure at 6. The artefact
guard shipped saying a token-sized probe was enough, verified against a Linux
stand-in; the first real APFS reserve band showed the probe silently passing
while artefact writes were truncated — the guard carrying the defect it was
written to catch. Both were settled by running something on the machine that
disagreed.

### A kill is only a kill if the scratch could still hold a file (F31)

F31's addendum measured, on the affected host, four kinds of damage injected
into an **unmutated** tree — each scored `KILLED | exit+failline`. The tier
reported kills with no mutation present at all. A false KILL inflates the
coverage claim exactly as a false green does, and unlike a survivor it is owed
no ledger entry, so nothing downstream ever questions it.

`falsify_verdict` now probes the scratch at the moment a kill is about to be
recorded, and scores `UNPROVEN | …+artefact` when it cannot hold a file.

**The probe writes a block and reads it back**, because the filesystem shapes
fail differently and an existence check sees none of them. HFS+ fails at
`open()` so the artefact is absent; APFS lets `cat > f` succeed and leaves the
file **empty** — 17 of 30 measured. `[[ -e ]]` and `[[ -r ]]` are true for the
second, which is why F31's first guard never fired. `df` is no help either
way: it reported ~1.8 MB free while writes were already coming back empty.

**A token was not enough, and finding that out needed a real filesystem.** The
probe first shipped writing ~25 bytes, verified on Linux with `/dev/full`. Its
first meeting with a real APFS ENOSPC — a 20 MB sparse image driven into its
reserve band — it did not fire:

| write | result |
|---|---|
| 25 B | **succeeds** |
| 96 KiB | succeeds |
| 128 KiB | file exists, truncated |
| 1 MiB | file exists, 98304 of 1048576 |

In that band a token-sized write *sticks*, so the read-back returned intact and
the verdict stayed `KILLED` while real artefact writes were being truncated —
this guard's own defect, of exactly the class it exists to catch. `/dev/full`
could not have found it: it fails **every** write, so every probe size passes
against it. The stand-in was right about the shape and silent about the size.

The probe now writes **1 MiB** and checks the read-back by size, keeping the
token as a prefix so the check still means "the bytes came back" rather than
trusting a `stat`. It is built with `printf '%*s'` — no `/dev/zero`, no
`head -c`, nothing that differs between GNU and BSD userland. **1 MiB is a proxy
and not a proof**: a probe of N bytes answers "can this filesystem still take
N", and an oracle writing more than N in a band that admits N would still slip
through. It is sized above anything this suite writes to its scratch, and costs
~1 ms per probed kill, paid only on the `KILLED` path.

Sampled on the KILLED path only. An end-of-run probe passes because the scratch
removal frees the exhausted space two lines earlier, and a SURVIVED verdict
observed nothing failing, so there is nothing to misattribute.

Guarded by `tests/test-falsify-artefact-guard.sh`, which poses both shapes
hermetically: `/dev/full` for the write that cannot stick, and **`ulimit -f`**
for the reserve band, where a tiny write survives and a block write is
truncated. Neither needs root, a loopback mount, or a platform branch, and
`ulimit -f` constrains uid 0 as well — unlike `chmod`, so the band case runs in
the bash-floor arm too, where the unwritable-directory case correctly skips.
Both were demonstrated failing first: the broken-scratch case scores
`KILLED|exit+failline` against the pre-guard `run.sh`, and the band case reads
`INTACT` against the token-sized probe.

Measured unchanged where it must be: the whole corpus still scores 548 mutants,
538 killed, 10 survived, **0 unproven**, with the ledger clean.

**Validated on APFS, which is how the second defect was found.** The entry that
carried this work said the guard "has never met a real APFS ENOSPC" and named
that as the whole of what remained. It has now met one, was found insufficient,
and was fixed — which is the argument for not closing an entry on a stand-in.

### The EXIT-trap hazard is now a rule, and the sweep it demanded

v0.9.4 fixed F30/F32/F64 in one file and said the mechanism was "latent in 47
files". **That number was wrong, and it overstated the hazard.** 47 was the count
of files matching the trap *pattern*; a trap can only fire in a child if the
script *has* a child. Measured: **52** files carry a temp-removing `EXIT` trap,
and **6** of them fork — via `p_timeout`, which backgrounds two children, or a
plain background job. Those six are the exposure. Five were unguarded and now
are not.

`tests/test-exit-trap-ownership.sh` makes it a mechanical rule rather than a
one-time sweep, in the same shape as `test-grep-q-pipelines.sh`: a script that
removes a temp dir on `EXIT` *and* forks must confine the removal to its owning
process, or opt out with a stated reason. A file that gains its first `&` next
year gains the rule with it. The check demonstrates the hazard in both
directions before judging any file — an unguarded trap run in a forked child
destroys the fixture, a guarded one does not, and a guarded one still cleans up
for its owner, so the guard cannot be a no-op that trades a deleted fixture for
a leaked one.

**One measurement error is recorded because it nearly shipped a wrong
conclusion.** Mid-sweep, guarding `test-falsify-run.sh` appeared to make it leak
two files — reproducibly, three runs against three. It does not. The metric was
counting entries in a shared `/tmp` on a machine running other work, including
this session's own background jobs. Re-measured with each run given its own
`TMPDIR`, both versions leave exactly zero, three runs each. A derived
hypothesis — that the file was line-count sensitive — rested on the same bad
metric and is withdrawn. **Counting a shared directory is not a measurement.**

## v0.9.4 — 2026-08-30

**A patch, and every entry is again a repair.** No new `sandbox.conf` key, no new
column, nothing a consumer has to adopt.

**This release closes three long-running intermittent failures, and the common
thread is that each was finally settled by REPRODUCING it rather than by reading
the evidence again.** F30/F32/F64 had five sightings across nine days, a failed
macOS reproduction, and an addendum of mine concluding that the useful next step
was to wait for a sixth. That conclusion was wrong: re-creating the *old*
configuration in a scratch tree on the right platform, deliberately
oversubscribed, reproduced it three times in minutes and an instrumented trap
named the mechanism outright. F66 followed the same shape — five probes by
reading found nothing, and a watcher capturing the process table on each removal
cracked it in one run.

**The F30/F32/F64 mechanism is worth stating plainly, because it is latent in 47
files.** `p_timeout` backgrounds two children, and a forked child inherits its
caller's `trap 'rm -rf "$TMP"' EXIT`. When one of those children exits, it
deletes the fixture the test is still using — and the four `p_*` helpers then
return empty and report four symptoms of that one fact. The fixture now has an
owner (`$BASHPID`, not `$$`, which is unchanged in a subshell and would guard
nothing), so the removal is confined to the process entitled to make it.

**Two wrong turns are recorded rather than edited away**, because in both cases
the wrong step is the useful part. A fix inside `p_timeout` — clearing the
caller's trap across the forks and restoring it after — made the failure
*deterministic*, because bash neutralises an inherited trap in a subshell but
fires an explicitly re-armed one. And the F64 addendum reasoned from *where the
evidence was* to *what the cause must be*; the flat shared `/tmp` was only where
the fixture happened to sit, not what destroyed it.

**None of this makes the TMPDIR rootings redundant.** They remove the shared
namespace a cross-worker collision would need, and nothing here proves that
mechanism absent — only that these sightings were not it.

### F30/F32/F64 settled: a test's EXIT trap was firing in its own forked child

Five sightings over nine days of a falsify CONTROL going red with
`dir=n exists=n size=? left=0` — a fixture's whole `mktemp -d` directory gone
while the test still needed it. A macOS reproduction had already failed and was
recorded as a negative result.

**macOS was the wrong platform.** The sightings are Linux, on a real host
`/tmp`. On a Linux host, in a scratch tree with both TMPDIR rootings reverted to
restore `189ebda`'s flat shared `/tmp`, and the tier run deliberately
oversubscribed (`--jobs 32` on 16 cores, `--controls 12`), it reproduced **three
times** — at iterations 23, 11 and 2 of separate loops — with the sightings'
exact signature.

**The mechanism was then caught directly**, by an `rm` shim logging every
fixture removal with its parent chain, and an instrumented trap:

```
TRAPFIRE pid=2284480 bashpid=2285462 subshell=1
         cmd=[local cmd_pid=$!] fn=[p_timeout main]
```

`BASH_SUBSHELL=1`, `BASHPID != $$`: the script's own `trap 'rm -rf "$TMP"' EXIT`
running **in a forked child of the script**, inside `p_timeout`, at its `"$@" &`
fork. `p_timeout` backgrounds two children, and **47 test files** set that same
trap — so each of those children carries a loaded `rm -rf` aimed at its caller's
fixture. The four `p_*` helpers then return empty and report four symptoms of
that one fact.

The fix gives the fixture an owner: `TMP_OWNER="$BASHPID"`, and the trap acts
only when `$BASHPID` matches. `$BASHPID` rather than `$$`, because `$$` is
unchanged in a subshell and would guard nothing.

**A fix in `p_timeout` was tried first and reverted**, and that is recorded
rather than hidden: clearing the caller's trap across the forks and restoring it
after made the failure *deterministic*. Bash neutralises an inherited trap in a
subshell, but an explicitly re-armed one fires — the restore converted a dormant
trap into a live one in every subshell `p_timeout` runs inside.

Verified by re-running the identical reproduction with the guard in place:
**1404 controls, 0 failures**, against roughly one failure per 144 controls
without it.

This does not make the TMPDIR rootings redundant. It shows the `dir=n` sightings
were never cross-worker: the destroyer was always the test's own forked child.

### The last shared scratch namespace in the mutation tier

`falsify_run_oracle` pointed every concurrent worker's `TMPDIR` at one
`$FR_SCRATCH/tmp`, and `FR_SCRATCH` is a single `mktemp -d` **per run**. Two
oracles running at `--jobs N` therefore shared one temp namespace — the last
place in the tier where they could see each other's scratch at all.

F64's addendum named exactly this as "the one shared surface that survives and
the first place to look if this recurs". Removing it is cheaper than waiting for
a recurrence to indict it: each invocation now gets `$FR_SCRATCH/tmp/$token`.

**Per invocation, not per slot** — slots are *reused* across mutants, so a
per-slot directory would still be shared between a timed-out oracle whose
children outlive the `kill -KILL` and the next mutant dispatched into that slot.
`fr_token` is unique per invocation; the slot number is not.

**This does not close F64, and is not written up as if it did.** A deliberate
reproduction was run first — both rootings reverted so the flat `/tmp` of all
five sightings was restored, three runs at `--jobs 12` with `--controls 6`
against the target that failed — and it produced **0 `dir=n` and 0 control
failures**. The flat namespace alone did not trigger it. That is a negative
result recorded in the entry, not evidence of a fix: the sightings were on Linux
CI, this attempt was on macOS, and three runs is a small sample against a
failure seen about once in several days. The entry stays OPEN.

### F66 — a capability probe littered the developer's real cache, one directory per call

`probe_launcher` needs a directory to hold a single `docker` symlink for `PATH`.
It hung that off `$IT_SCRATCH`, so `mkdir -p "$IT_SCRATCH/launcher-probe"`
created the **scratch root** as a side effect, and the `rm -rf` afterwards
removed only the child — leaving an empty, `logs`-less, `IT_RUN_ID`-shaped
directory behind.

It is permanent litter rather than a transient one: `--list-caps` exits **before**
`run.sh` installs `trap 'sweep' EXIT` and before it creates `$IT_SCRATCH/logs`,
so nothing ever collects it, and every invocation computes a fresh `IT_RUN_ID`
from `$$`, so they accumulate one per call instead of overwriting. One macOS host
had banked **61**.

**Caught by watching, after five probes had failed to find it by reading.** A
Phase 4 run against an emptied cache left exactly four, created 22:24:12–22:24:15
with four distinct pids, each holding `launcher-probe` at birth and nothing
afterwards — while the run's own scratch was swept correctly in the same run,
which is what tells the two apart. The probe now uses its own `mktemp -d` and
creates nothing it does not remove.

**Why the backlog's own `--list-caps` measurement read zero**, and why the first
version of this test passed against the unfixed code: `detect_caps` only
*attempts* `probe_launcher` when `--reuse-image` is set or `docker image inspect`
succeeds. A stub whose `image inspect` fails never reaches the probe at all. The
regression test therefore passes `--reuse-image` and a stub that satisfies the
liveness check, redirects `HOME` so it asserts the real default path, and
deliberately leaves `IT_SCRATCH` unset — setting it is precisely what hides the
defect. Demonstrated FAIL before, PASS after.

## v0.9.3 — 2026-08-29

**A patch, and every entry is again a repair.** No new `sandbox.conf` key, no new
column, nothing a consumer has to adopt.

**Where v0.9.2 was about tests that could not fail, this release is about tools
and gates that reported something other than what they measured.** Read as a
set, the six entries are one failure mode seen six ways: a `--help` that
documented less than its script implemented; a capability probe that answered
yes on the very platform it existed to protect; a collapse that had *also*
asserted, reported as the environment rather than as the failure it was; a
timeout that only ever measured the machine it ran on; a label naming a flag
that does not exist; and five defects an adversarial review found in v0.9.2's
own new code.

**The sharpest is the capability probe, because of where it came from.**
`tests/test-run-all-shim.sh` was added in v0.9.2 to close that release's largest
coverage gap — the `mktemp` shim injected on `PATH` for every test in the suite,
which nothing asserted. It gated its GNU long-option assertions on
`mktemp --tmpdir -u` exiting 0. BSD exits 0 there too, treating `--` as the
end-of-options marker, so on macOS the probe reported GNU support and four
`--suffix` assertions ran against an option BSD does not have. Green on Linux,
red on a Mac. The gate written to make the file portable is precisely what made
it fail on the other platform, and it asked a question where this repo's own
rule is to measure an effect. It now probes by effect.

**Two of the six were reachable only by running on a Mac, and five only by
reviewing the previous release's fixes.** That is the same pattern v0.9.2
recorded and the reason both layers exist: CI is ubuntu-only and cannot see the
BSD class by construction, and no gate reviews the code that was written to
satisfy it.

**One entry is a correction to the correction.** The adversarial review found
that v0.9.2's failure-report fix — added so a failing case could say *why* —
still dropped the one line explaining a dead container, because `assert_runs`
captured the tool's stderr but not the docker CLI's. The fix whose entire
purpose was legibility was itself illegible in the case that motivated it.

### `--help` truncated at a line number, and four record types sat below the cut

`fr_usage` was `sed -n '2,60p'`. The header block it prints has grown to 157
lines, so `--help` ended **mid-sentence** — on *"They are one invocation, not
several: a"* — and everything past the cut was invisible to a caller.

What was past the cut mattered. The block is headed **"the output format (parse
THIS, not stderr)"**, and `CONTROL`, `CONTROLS`, `SKIPPED` and `UNATTEMPTED` were
all being emitted and none of the four was listed. `check-ledger.sh`,
`verify-on-host.sh` and the tests parse those records positionally, so this is a
stated contract that had drifted, not a formatting nicety. `SKIPPED`'s `<reason>`
field is documented with all three of its values, because
`no-test-matched` / `baseline-scaffold` / `baseline-not-green` send a reader to
three different places.

`FALSIFY_BASELINE_ATTEMPTS` is documented too — an environment-only knob with no
flag, previously discoverable only by reading the source.

**The cut is now a marker, not a number.** A line number cannot notice it has
gone stale; a marker moves with the text it delimits.

**And the drift is now guarded, by derivation rather than by a second list.**
A hand-maintained list of expected record types would be a third thing to keep
in sync and would drift exactly as the other two did. The check reads what the
runner *prints* — every `printf 'X|'` in the source — and requires `--help` to
mention it, so a new record type fails on the commit that introduces it. It also
pins both edges: the help must reach the end of the usage block, and must stop
at the marker rather than dumping the design notes. Demonstrated against the
unfixed runner: it reports the mid-sentence last line verbatim and names all four
missing types.

### A capability probe that said yes on the platform it was protecting

`tests/test-run-all-shim.sh` gates its GNU long-option assertions on
`/usr/bin/mktemp --tmpdir -u` exiting 0. **BSD exits 0 there** — it treats `--`
as the end-of-options marker, shrugs, and prints an ordinary path — so on a stock
macOS the probe reports "GNU long options supported" and four `--suffix`
assertions then run against an option BSD does not have. Measured 2026-08-29:
both failed with `mktemp: unrecognized option` in Phase 5 on this host while the
whole file passed on Linux. That is this repo's most-repeated defect shape, this
time wearing a capability probe.

Probed by EFFECT now: `--tmpdir=DIR` must actually place the path in `DIR`, and
`--suffix` must be accepted. BSD satisfies neither, GNU both, and nothing in
between is read as a yes.

### A collapse that also asserted was reported as the environment

`FALSIFY_SIGNAL` is built **additively** — `falsify_verdict` appends `failline`
and then appends `scaffold` on top of it — so `exit+failline+scaffold` is an
ordinary value rather than a contradiction. The baseline retry added in v0.9.2
tested for `scaffold` alone at all three of its sites, which reads a run that
**did** observe an assertion failing as one that observed nothing.

It bites on the oracle **sets**. `tests/lib-verify-repo.sh` names three tests run
as one `run-all.sh` invocation into one log. Let one member go genuinely red
while another's `mktemp -d` collapses, and both markers land together: the
baseline is then re-run `FALSIFY_BASELINE_ATTEMPTS` times against a 360-second
clock, the target is skipped as `baseline-scaffold`, and the run reports "that is
the ENVIRONMENT rather than the oracle" directly above the excerpt showing the
assertion that failed. The reader is sent at the machine while the tree is
broken. Demonstrated against the pre-fix runner: the retry counter reads 3.

This is the rule `falsify_verdict` already applies one channel over, in its own
words — *"A FAIL: line printed before the signal still wins"*. The scaffold
channel was the one place it was not applied. `fr_scaffold_only` now states it
once and all three sites use it.

Checked in the other direction rather than assumed: every real test in the suite
`exit`s immediately after printing `SCAFFOLD-FAILED:`, so a genuine collapse
carries no `^FAIL:` line and is still retried. The only files emitting both are
two fixtures whose baselines are green by construction.

### A one-second clock that only ever measured the machine

Three `--max-unproven-pct` cases ran the slow fixture at `--timeout 1`. The
mutant `sleep 300`s, so any clock from about 2 to 250 trips it equally — the one
second was doing nothing for the case and leaving the **baseline** no headroom.
On a loaded macOS host it went over, which times out the baseline, skips the
target, and fails the run for a reason having nothing to do with the budget
under test. Measured 2026-08-29: `control: a run AT the budget passes` reported
rc=1 in Phase 5 while the same assertion passed 205/205 in the bash-floor
container minutes later on the same commit. Raised to 5s — 5× the headroom for a
fixture that needs none, still 60× below the sleep it must catch.

### An assertion label naming a flag that does not exist

`--baseline-attempts` is not a flag; the knob is the environment variable
`FALSIFY_BASELINE_ATTEMPTS`. The label now names what a reader can actually set.

### What an adversarial review of v0.9.2 found

Five defects, all in the release's own new code, plus the first assertion the
`mktemp` shim has ever had.

- **The failure report still lost the one line explaining a dead container.**
  `assert_runs` captured `docker exec`'s output with the `2>&1` *inside* the
  container's `bash -c`, which merges the tool's stderr but not the docker
  CLI's. Against a removed container `out` came back empty, the dump printed a
  bare `error:` label, and the daemon's `Error response from daemon: …` escaped
  **unindented** — where the report's context rule drops it and `it_diagnose`'s
  dump has already pushed it out of the tail window. Fixed at the source with a
  second, outer redirect, so the message lands on the `error:` line rather than
  needing the runner to learn docker-specific text.
- **The ownership reclaim shared the image removal's gate.** `it_reclaim_scratch`
  sat inside `[[ $v != default && $reuse_image -eq 0 && $keep -eq 0 ]]` — but
  whether an image was *reused*, or the user asked to *keep* it, says nothing
  about whether a case left root-owned files behind. Two live consequences:
  under `--reuse-image` the reclaim never ran with the variant's image, so the
  sweep fell back to `$IT_IMAGE` — the default tag a `--variant agents` run
  never builds, and `docker run` on a missing tag reaches for the **registry**,
  from inside the `EXIT` trap (nightly's `packages-agents` job is that shape
  exactly); under `--keep` nothing was reclaimed at all, leaving the kept
  scratch root-owned and needing `sudo`. The reclaim is now unconditional and
  only the `docker rmi` stays gated, and the container runs `--pull=never` so a
  missing image fails locally instead of fetching one to run as root over a
  host bind mount.
- **The resource registry leaked any path containing a space.** `it_track`
  joined with spaces and `it_cleanup` iterated `for r in $_it_resources`
  unquoted, so a tracked path was split into fragments matching no
  `container:`/`dir:` prefix and silently survived — reproduced with
  `TMPDIR="/tmp/sp ace"`. Newline-delimited now, read back with
  `IFS= read -r`. The quoted trap this registry replaced did not have the hole,
  so it was a regression introduced by the cure.
- **The `mktemp` shim turned `--tmpdir` into an error.** `--tmpdir` and
  `--tmpdir=DIR` fell into the generic `-*` arm, so the shim appended an
  absolute template and GNU refused it outright. They are the caller naming a
  directory, exactly like `-p`.
- **A comment claimed both `safe.directory` lines were needed.** `*` subsumes
  `/w`; the `/w` entry is kept for what it documents, not because anything
  depends on it.

`tests/test-run-all-shim.sh` is new, and closes the review's largest structural
gap: the shim is injected on `PATH` for **every** test in the suite, and
`run-all.sh` cannot be covered by the falsify tier (`targets.conf` excludes it as
the measuring instrument), so the most widely-executed new code in the release
had no assertion at all. It extracts the shim from `run-all.sh`'s heredoc rather
than copying it, so a change to the shim is a change to what is tested.

Adding the dead-container assertion also made
`tests/test-falsify-historical.sh`'s hole-#4 reconstruction unfaithful: that
pair reverts the *one* line asserting the error value and requires the defective
copy not to notice, and the new assertion reads the same value. The
reconstruction now neutralises both, so it once again models a file where
nothing asserts that value. The ship-gate scorecard is unchanged at 2 of 3 —
correctly, because the generator still has no value-damage operator; what
changed is the test file's coverage, not the tier's power.

## v0.9.2 — 2026-08-29

**A patch, and every entry is again a repair.** No new key, no new column,
nothing to adopt.

**The whole release came out of running the suite on real hosts.** Two full
`verify-on-host` runs — one macOS, one Linux — each turned up defects that CI
cannot reach by construction, and a comprehensive review of those fixes found
five more. The pattern across all of them is one thing: **a test that could not
fail, or could fail for the wrong reason.**

**The sharpest was an assertion that passed on the value of HEAD.** A schema
check grepped the whole `--version` report for `77`, and that report's first line
is the engine version — so it passed whenever the short git sha happened to
contain those two digits, whatever the schema field said. CI killed that mutant
at one commit and reported it SURVIVED at the next, with nothing in between but
a merge. The ledger caught it by refusing an unclassified survivor; nobody
noticed it by reading.

**Four fixes concern scratch state**, which turned out to be one thread pulled
end to end: four tests leaking a temp directory on every *passing* run, a sweep
that could not remove what its own cases left behind, a suite that did not
contain its own temp, and — after the containment landed — the realisation that
it had removed the only signal by which such leaks were ever found. That signal
is now a report rather than debris, and it earned itself immediately: on its
first run in the downstream repo it named a duplicated scaffold block that had
been orphaning a directory per run, invisible upstream because only the other
repo's directory layout exposed it.

**Two defects were introduced by fixes in this same release and caught by the
gates within minutes** — an apostrophe closing a single-quoted awk program, and
a comment line beginning with the word shellcheck being read as a directive.
Both are recorded at the site rather than quietly corrected.

Verified end to end on a host before tagging: Phase 4 36/36, Phase 5 71/71
across all three arms, Phase 6 **548/548 verdicts with zero unproven and zero
timeouts**, Phase 7 clean over 161 scripts.

### An assertion that passed on the value of HEAD

- **`grep -q '77'` searched the whole `--version` report**, and that report
  contains the engine version. So the schema assertion passed whenever the short
  git sha happened to contain those two digits — whatever the schema field
  actually said.
- Found by CI going red on `main` with a survivor that had been killed **at the
  previous commit and nothing in between but a merge**:
  `version.sh:cond-negate:c26ba37…`, the `[[ -f "$conf" ]]` guard in
  `version_schema`. Negate it and the report reads `schema unknown`; the
  assertion still passed at commit `9a3f774`, because of the `77` inside `f774`.
- **A mutant whose verdict depends on the commit hash** is the sharpest form of
  the thing this tier exists to find, and the ledger caught it by refusing an
  unclassified survivor rather than by anyone noticing.
- Both assertions are now anchored to their own line and field. The mutant is
  killed: `version.sh` goes 27/3 → **29/1**, and the one survivor left is the
  entry the ledger already holds.
- Nothing was added to `survivors.txt`. A gap that can be closed by making the
  assertion say what it meant is not a gap to classify.

### What a review of the last five fixes found

An Opus review of the five host-found repairs returned PASS WITH
RECOMMENDATIONS and eleven findings. None was a correctness bug in shipped
behaviour; five were worth fixing before tagging, and all five are shapes this
repo purges elsewhere.

- **The leak fix leaked.** `run-all.sh` created its per-test log, then its
  scratch root, then one trap covering both — so a failing `mktemp -d` exited
  between them and orphaned the log. Demonstrated with a stub `mktemp` that
  fails only on `-d`: HEAD leaves `run-all-log.XXXXXX` behind, the fix leaves
  nothing. The log now lives *inside* the scratch root, needing no `mktemp` and
  no second trap, so the window cannot reopen.
- **Containment was applied to the test of the falsify runner, not the runner.**
  `tests/falsify/run.sh` still handed its oracle the developer's `TMPDIR`, and
  the watchdog ends that oracle with `kill -KILL`, which no `EXIT` trap
  survives. Rooted in `$FR_SCRATCH` now, so the run's own cleanup is the
  backstop the kill removed.
- **Three assertions were red for the wrong reason.** They grepped the *whole*
  runner output rather than the extract, and were failing pre-fix only because
  filler pushed the context past `tail -40`. They now assert against the
  extract, and the marker is matched without its line count — hardcoding
  `last 40 lines` meant changing the tail would silently make the extract the
  entire output and every check below it vacuous.
- **A comment named a guard that has never existed** (`tests/test-temp-leaks.sh`,
  zero commits in any branch) — and the containment fix had removed the only
  signal by which those leaks were originally found. `run-all.sh` now counts
  what each test leaves in its own `TMPDIR` and prints `left in TMPDIR:` after
  the totals. It **reports and never judges**: every falsify oracle is
  `run-all.sh <name>`, so failing a test for untidiness would manufacture a
  false KILL.
- **The failure-context window ended at the first unindented line** — which is
  exactly what `docker exec` prints against a dead container, landing between
  the `FAIL:` and the `error:` line and dropping the reason. `CONTEXT_MAX` was
  already the real bound; the reset only cost information.

Three claims that were overstated are now corrected rather than removed: the
generated `mktemp` shim escapes `bash -n` and the shellcheck pass exactly as a
tracked unsuffixed file would (only the dialect linter still sees it); the
symlinked-`TMPDIR` arm is no longer inert on macOS, so the comment saying it is
described a mechanism that no longer exists; and the `SKIP:` line in
`test-integration-runner.sh` is *not* visible in the CI arm where it fires.

Two defects were introduced while writing these fixes and caught by the gates
within minutes: an apostrophe in an awk comment closed the single-quoted program
(six assertions red at once), and a comment line beginning with the word
`shellcheck` was parsed as a directive (`SC1072`/`SC1073`). Both are recorded at
the site.

### A failing assertion reached the report; the reason attached to it did not

The integration runner's failure report extracted assertion lines with
`grep -E '^(PASS|FAIL|SKIP):'`, which by construction cannot carry the context
a helper prints *under* its `FAIL:` — that context is indented, so it does not
start with the keyword, and every line of it was dropped. `lib.sh`'s
`assert_runs` is the case in point: beneath its "X is present but FAILED TO
RUN" it prints `path:`, `shebang:` and `error:`, which is the entire record of
why a binary that resolves on `PATH` would not execute.

Measured on the 2026-08-29 nightly. `700-agent-tools-install-restricted` failed
with **"codex is present but FAILED TO RUN"** and the artifact contained none of
the three, so the run named what broke and could not say why. The `tail -40`
below the extract did not stand in for them either: by that point the log's last
lines are `it_diagnose`'s ipset/capture dump. That is the *same* truncation this
block already existed to correct, one level further in — the assertion was
rescued, the reason attached to it was not.

The extract now carries an indented, non-blank run directly beneath a `FAIL:`,
capped at 8 lines per failure. Unbounded would pull a case's whole trailing dump
into the extract and recreate the defect from the other side; real helpers print
a handful of labelled lines, so the cap is generous for every current caller and
still refuses a runaway.

The test that guards it is deliberately awkward: its synthetic case prints 60
lines of trailing noise after the context. With a short log the `tail -40` alone
would surface those lines and the assertion would pass against the unfixed
runner — the filler is what puts the context out of the tail's reach, so only
the extract can carry it.

This does not explain the codex failure itself, which is not reproducible on a
Linux host — the same case passes there. It makes the next occurrence legible.

### The suite now contains its own temp, and the macOS TMPDIR arm finally reaches it

Two problems, one mechanism, and they turned out to be the same problem seen
from opposite ends.

**Leaks.** The four fixed in the previous entry were found by hand, and only two
of them were reviewable in principle — a `trap … EXIT` silently replaced by a
later one leaves no trace at the call site, and in one case the replacing trap
was in a different file entirely. The fifth would arrive the same way.

**The symlinked-`TMPDIR` arm.** `verify-on-host.sh` Phase 5 and CI's
`suite-symlinked-tmp` job re-run the suite with `TMPDIR` pointed at a **symlink**
to catch the macOS path-shape class (`/var/folders` vs `/private/var/folders`)
that has cost this repo 22 assertions across two increments. On Linux it works.
On a Mac it largely did not: a bare `mktemp` honours `$TMPDIR` on GNU and
**ignores** it on BSD, where the per-user directory comes from `confstr` and no
environment variable reaches it. Measured 2026-08-29 by instrumenting every
call: of 60 tests, **zero** honoured a symlinked `TMPDIR` fully, **53 ignored it
entirely**, and **622 of 834 calls escaped** to `/var/folders`. The arm that
exists *because CI is not a Mac* was, on a Mac, mostly a second ordinary run.

`run-all.sh` now gives each test its own `TMPDIR` under one scratch root it
removes at exit, and generates a `mktemp` shim on `PATH` that supplies an
explicit `$TMPDIR`-rooted template when the caller gives none — so BSD and GNU
agree, the per-test directory is genuinely reached, and what a test forgets goes
with the run either way.

**It contains; it does not judge.** Nothing here fails a test for leaking. Every
falsify oracle is `tests/run-all.sh <name>`, so a test turned red by its own
untidiness would score as the mutation being noticed — a false `KILL`, which is
exactly what the survivor ledger exists to prevent.

**The shim is generated, not committed**, because a tracked file named `mktemp`
has no `.sh` suffix and every gate here discovers scripts by that suffix
(`git ls-files '*.sh'`) — it would have escaped `bash -n`, the dialect linter and
shellcheck alike.

**And the arm immediately earned itself.** Handing tests a real `TMPDIR` on macOS
broke ten assertions in `test-extract-discovery.sh` and one in
`test-integration-shim.sh` — because **macOS exports `TMPDIR` with a trailing
slash**, so `"${TMPDIR}/x"` yields `//x`. `extract-discovery.sh` canonicalises
the path it prints while the assertion holds the raw value, and the two compare
unequal. That is precisely the path-shape class the arm was built for, invisible
until tests actually received a `TMPDIR`. Stripped once in `run-all.sh`, so every
path it hands out is already clean.

### Four tests left a temp directory behind on every PASSING run

A macOS host had accumulated **447 stale entries in the user temp directory**,
90 MB, and 281 of them carried one signature. None came from a failure: a clean,
71/71 suite run leaked on its own. Four causes, deliberately listed apart
because only the first two share a mechanism and none share a fix.

**`tests/test-mutations.sh`** installed `trap 'rm -rf "$stale_root"' EXIT` at
line 57 and then `trap 'rm -rf "$tmp"' EXIT` at line 256. Bash keeps exactly ONE
EXIT handler, so the second DISCARDED the first and `$stale_root` was never
removed. This file is also the oracle for the `tests/integration/mutate.sh`
falsify target, so one corpus run invoked it ~63 times and left ~63 directories.

**`tests/test-integration-lib.sh`** lost its handler the same way, but to
ANOTHER FILE: `. "$LIB"` at line 60 sources `tests/integration/lib.sh`, whose
top level runs `trap 'it_cleanup' EXIT`. `it_cleanup` removes every resource
`it_track` was given and knew nothing of this file's `$TMP`. The cure is that
registry — `it_track "dir:$TMP"` — rather than a combined trap, so one handler
owns all teardown and nothing rots the day `lib.sh` renames its own.

**`tests/test-db-clients.sh`** removed `"$F2"` where it meant `"$F4"`. `$F2` was
already gone forty lines above, so the removal was a no-op. That file also had
no trap at all, so an interrupted run left all six of its fixtures; it has one
now, backstopping the inline removals rather than replacing them.

**`tests/test-falsify-run.sh` was not a cleanup defect**, and treating it as one
would have fixed nothing. `tests/run-all.sh` removes its per-test log correctly
on a normal exit — demonstrated — and leaks exactly one when SIGKILLed, also
demonstrated. The three it left came from the cases that SIGKILL a driver ON
PURPOSE to exercise the watchdog path, and no trap runs on SIGKILL. So the cure
is containment: `run-all.sh` now creates that log from an explicit
`${TMPDIR:-/tmp}` template and `fx_run` points `TMPDIR` at its own scratch, so
what the trap cannot reach lands somewhere the test already deletes.

**That last change fixes a second thing.** A bare `mktemp` honours `$TMPDIR` on
GNU and IGNORES it on BSD/macOS, where the per-user directory comes from
`confstr` and no environment variable reaches it (measured: `TMPDIR=/x mktemp -d`
returns `/var/folders/…`). `run-all.sh` therefore ignored `TMPDIR` on every Mac,
which is the mechanism Phase 5's symlinked-`TMPDIR` arm relies on. With an
explicit template both platforms agree.

**The measurement needed fixing before the defects could be.** Snapshot-diffing
the temp directory around each test attributed the same directory to two
different tests and flagged entries belonging to other software on the machine
entirely. The replacement is a `mktemp` shim on `PATH` that supplies a
`$TMPDIR`-rooted template when the caller gives none: each test then runs in a
private temp root and whatever remains in it is unambiguously that test's. Under
that method the suite leaks **0**.

### The floor container trusted the mount, but not the copies the suite makes of it

Phase 5 re-runs the hermetic suite as root inside the bash-floor container
against the working tree bind-mounted `:ro` at `/w`, and trusted exactly that
one path through git's `safe.directory`. The narrow scope was reasoned from
"this container is single-purpose and throwaway (`--rm`) and never touches any
other directory", and that premise is false:
`tests/test-falsify-historical.sh` seeds a scratch copy of the repo — `.git`
included — into a `mktemp` dir, and `cp -a` running as root **preserves the
host uid on the copy**. git then refuses the copy as dubious ownership,
`_fr_tracked_state` folds that `fatal:` into the tree's state (`2>&1`,
deliberately), and the seed-faithfulness guard fires. The guard was right: no
oracle could have run in that tree. The trust was too narrow.

**The class cannot appear in the three environments this repo had run in until
now**, which is why it surfaced only on 2026-08-29, in the first full
`verify-on-host.sh` run on a Linux host. On a macOS host the Docker
file-sharing layer interposes and the container never sees a host uid at all;
in a daemon-less container Phase 5's floor container does not run; and in
Actions `actions/checkout` clones *inside* the container as root, so the uids
match by construction. A Linux host is the first place a real bind mount
carries a real uid that differs from the container's root.

Fixed by trusting `*` in addition to `/w`. Not a narrower pattern: the floor
image ships git 2.34.1, where prefix globs do not exist — measured, not
assumed, `safe.directory '/tmp/*'` still refuses the same repo and only the
literal `*` is honoured. The trust that adds is bounded to a `--rm` container
whose one mount is the developer's own `:ro` tree — the same trust `/w` already
granted, extended to copies of `/w` at paths nothing can predict.

### The integration sweep could not remove what its own cases left behind

`$IT_SCRATCH` is a host directory bind-mounted into containers that run as
root — and `docker exec` defaults to root too — so a case can leave a
**root-owned directory** in it. Unlinking a file needs write permission on its
*parent*, so one such directory makes its whole subtree unremovable by the
non-root user doing the sweeping: `rm -rf` prints `Permission denied` per
entry, leaves everything above it on disk, and the run still exits 0.

Measured 2026-08-29: case 700 execs `graphify --version`, and of the six
agent-tier tools graphify is the only Python one, so CPython writes
`__pycache__/` as root into the uid-1000 group tree. Two such directories per
run, surviving every sweep of every run.

Fixed in the sweep rather than in the case. Stopping *this* leak at the source
would have meant suppressing Python bytecode for one `docker exec`, leaving the
next root-run command that writes anything to reopen the same hole; the sweep
is what owns the "scratch is removed" invariant. `it_remove_scratch` tries a
plain `rm -rf` first and starts **no container at all** when that succeeds, so
an ordinary green run costs nothing extra. Only when something survives does it
escalate — to a container that does nothing but **chown**: the deletion stays
on the host side under the user's own account, and the container's entire power
is handing ownership back, through one explicit mount of one directory. It is
non-fatal at every step, because it runs from the `EXIT` trap where aborting
would discard the exit status the whole run exists to produce; a leak it cannot
clear is now reported **by path** instead of being silent to the exit code and
illegible in the output.

Ownership is also reclaimed **inside the variant loop**, against each variant's
own image, immediately before that image is discarded. Doing it only in the
sweep would have fixed the full local run and not nightly: `--variant agents`
never builds the default image, so by sweep time that run has nothing left to
start a recovery container from — and it is precisely the run that produces
these leftovers.

**Only a Linux host can see any of this.** macOS's Docker file-sharing layer
never hands the container a host uid, and CI discards the whole VM, so the leak
is free there. It surfaced in this repo's first full `verify-on-host.sh` run on
a Linux host.

## v0.9.1 — 2026-08-29

**A patch: five repairs, no new keys.** Every one was found by running the local
layer on a Mac, and **none of them can happen on Linux CI** — which is the whole
argument for that layer existing.

**The costly one was a single transient `chmod`.** A corpus came back 508 killed,
11 survived, **zero** unproven, all 30 controls green — and exited non-zero,
because one scaffold step returned 137 during the one pristine-baseline
invocation an oracle gets. `scaffold` is the runner's own word for *"the oracle
never ran"*, and a scaffold-failed **mutant** was already scored UNPROVEN for
exactly that reason; the baseline gate was the single place reading it as a claim
about the oracle's **code**. Ninety-seven minutes of measurement discarded by an
event the tier already knew how to classify.

**Two blocks of the tier's own tests only ever ran one branch** — they faked
`uname` for the Darwin arm and then read the real machine for the negative one,
so the assertion was about the host: green on the Linux that runs CI, red on
every Mac. And **a test wrote its fixture into the working tree**, which Phase 5
mounts `:ro`; CI's floor job checks out *inside* its container, so that whole
class is structurally invisible there. The `:ro` mount's comment had cited a grep
as proof no test does this. The grep was wrong; the mount is the evidence.

**The parallelism question is now measured rather than retracted.** `--jobs 6`
against `--jobs 1` on the same host and corpus bought **1.21×** — and turned two
KILLED mutants UNPROVEN, which no ledger entry is owed, so the run scored green
while the coverage claim quietly shrank by two. The ceiling is global fork
throughput; workers divide it rather than add to it. The cap stays at 1, for a
reason that now has numbers behind it.

Verified end to end on a host: Phase 4 36/36, Phase 5 71/71 across all three
arms, Phase 6 **548/548 verdicts with zero unproven and zero timeouts**, Phase 7
clean over 161 scripts.

### Two things the mgd port found, carried back

- **A fixture path that worked here only by coincidence of layout.** The
  relocated `cantrun` fixture resolved its sibling as
  `$ENGINE_DIR/tests/portability.sh`, which is correct here because `tests/`
  sits under the engine — and wrong in the fork, where `tests/` is at the repo
  root. There it broke outright: three assertions red, reporting on a generator
  that had failed to source anything. `$TESTS_DIR/portability.sh` is
  layout-independent and is what the mirror fixture 70 lines above already uses.
  **Latent here, not broken** — the demonstration is the fork's run.
- **A mutant count in prose, which had already gone stale.** The Cadence row
  said "~10 min over 251 mutants" for long enough that the corpus more than
  doubled underneath it. It states a *standing property*, so any number in it
  has to be maintained forever; "the whole corpus" cannot rot. Adopted from the
  fork, which had it right.
- Deliberately **not** swept: the other counts in this repo
  (`the same 264-mutant corpus`, `249 mutants gave 4 unproven`, `97 min over 519
  mutants on 2026-08-28`) record *what was measured*, and the count is part of
  the evidence. A number describing what is true now rots; a number describing
  what was measured then is data.

### One transient `chmod` retired a target and discarded ninety-seven minutes

A macOS Phase 6 run came back 508 killed, 11 survived, **zero** unproven, with
all 30 controls green — and exited non-zero. One `chmod +x` inside
`test-integration-shim.sh`'s scaffold returned 137 (SIGKILL, nothing on stderr,
`ulimit -u` at 10666 against 417 processes in use, so not fork exhaustion)
during the single pristine-baseline invocation each target gets. That retired
all 29 mutants of `tests/integration/docker-shim.sh`, and because the corpus
then exits non-zero, the survivor ratchet the phase exists to pair with it never
ran at all.

`scaffold` is this runner's own word for "the oracle said it could not set
ITSELF up", and every other place that reads it treats the event as the
machine's rather than the code's: `falsify_verdict` scores a scaffold-failed
mutant UNPROVEN for exactly that reason, and the record format says so outright.
The baseline gate was the one place that did not — it read the same event as
"the oracle is not green on the PRISTINE tree", which is a claim about the
oracle's code, and skipped the target on it.

`fr_run_baseline` now retries that one channel, `FALSIFY_BASELINE_ATTEMPTS`
times (default 3), and nothing else: an oracle that goes red with a `FAIL:` line
is a statement about the code and is still taken at its word on the first
attempt — pinned by a counter that must read exactly one. A collapse that
persists still retires the target and still fails the run, but it must now be
persistent, it is named as the environment rather than as a red oracle, and the
`SKIPPED` record carries a third reason (`baseline-scaffold`) so a summary
reader can tell the two apart without the stderr they filter out.

### More workers on macOS buy 21 %, and cost two mutants

`fr_fork_cost_cap` capped `--jobs auto` at one worker on Darwin, and the comment
under it recorded a **retraction** rather than a measurement: the `--jobs 2` run
it once cited had been taken under two confounds of ours, which left everything
above 1 unmeasured rather than refuted. That comment asked for the run. Here it
is — same host, whole corpus, `--jobs 6 --timeout 120` against the previous
night's `--jobs 1`:

| | mutants | wall | per mutant | controls | unproven | timeouts |
|---|---|---|---|---|---|---|
| `--jobs 1` | 519 | 97.1 min | 11.22 s | 30 / 30 | 0 | 1 |
| `--jobs 6` | 548 | 84.9 min | 9.29 s | 32 / 32 | 2 | 8 |

Six workers bought **1.21×**, because the ceiling is a *global* fork/exec
throughput one rather than a per-core one — so workers divide the same
throughput instead of adding to it. The most expensive target paid 4.8× per
mutant for it (median 43.5 s → 207.0 s on `tests/lib-verify-repo.sh`, taking
66 % of that target's clock where one worker took 14 %).

And it cost measurement. Every one of the 519 shared mutants got the same
verdict at six workers as at one **except two**, and both moved KILLED →
UNPROVEN — `tests/bash-dialect-lint.sh`'s `f204b4ce` pair ran 128.9 s under one
worker and ~300 s under six, never reaching the assertion that had been observed
failing. An unproven mutant is not owed a ledger entry, so `check-ledger.sh`
scored that run OK: the coverage claim stayed green while the coverage dropped
by two. Controls stayed green and no verdict was *inverted*, so the failure mode
is fewer answers rather than wrong ones.

The cap therefore stays at 1, now for a measured reason. The knobs stay open for
an operator who wants the 21 %, and the banner says to raise `FALSIFY_TIMEOUT`
alongside `FALSIFY_JOBS`, because the clock is what load consumes first. It also
now names where the time actually goes: 36 % of the run is one target.

### Two blocks of the mutation tier's own tests only ever ran one branch

`tests/test-falsify-run.sh` faked `uname` to exercise `fr_fork_cost_cap`'s
Darwin arm and then read the **real** machine for the negative arm, so "the cap
is empty off Darwin" was an assertion about the host: green on Linux CI, red on
every Mac. The `--jobs auto` core-mix section had the same shape one probe
further out — it stubbed `sysctl` and `nproc` but not `uname`, so the Darwin cap
collapsed all four of its expectations to 1 on a Mac while CI stayed green. Five
assertions, all failing only on the platform the code is written for. Both arms
are now faked in both directions.

### A test wrote its fixture into the working tree, and only the local layer could see it

`tests/test-falsify-generate.sh` dropped a rewritten copy of `generate.sh` at
`tests/falsify/tmp-cantrun-$$.sh` — beside the original, because the copy sources
`../portability.sh` relative to its own directory. `verify-on-host.sh`'s Phase 5
mounts the working tree `:ro` into the bash-floor container, where that redirect
simply fails, and every assertion below it then reported on a file that was
never written. CI's `suite-floor` job checks out *inside* its container, so the
tree is writable there and the whole class is invisible to it.

The `:ro` mount was right and stays; the fixture now reproduces the two-file
layout it needs inside `mktemp -d`. The comment above that mount claimed the
property was confirmed by grepping every redirect in `tests/*.sh` — it was not,
and the mount itself is what caught it, which is the only guard in this repo
that could have.

## v0.9.0 — 2026-08-28

**A minor bump, and the reason is `shellcheck=ON`.** A new `sandbox.conf` key
installs Ubuntu's `shellcheck` — deliberately Ubuntu's, because the base is
`ubuntu:24.04` and CI pins `runs-on: ubuntu-24.04`, so apt hands back the same
version the lint gate runs. It exists because its absence cost two red pull
requests in one day: an agent working inside a container with no linter cannot
check its own work before pushing. `ai-containers-report.sh` also gained
`VERSION` and `SCHEMA` columns, read through `version.sh` so they cannot
disagree with what `./sandbox.sh --version` reports in the same project.

**The rest is the mutation tier learning to say what went wrong.** Most of the
entries below are one shape: the tier detected a failure and reported something
else, or nothing at all — a killed `git apply` read as a stale patch, a syntax
gate that could not run counted as a rejected candidate, a skipped target that
would not name what went red, four scaffold steps that failed silently, a
re-seed that reported itself as a success. Each was found by a host run, because
none of them can happen on Linux CI.

**The worst was a scratch tree that was not the repo.** Worker trees were seeded
and never checked, and the tier recorded the damaged tree's `git status` as the
**reference** every later check compared against — so a tree born broken had its
damage adopted as normal, and the only post-seed guard asked whether the
directory *existed*, which a partial copy always satisfies. Three consecutive
Phase 6 runs blamed the code the oracles test.

**Two defects here were introduced by fixes in this same release**, which is the
honest measure of how much of this was diagnosis rather than repair. Both were
Darwin-only: a worker cap in the wrong place, and a banner change that moved
`→ 1 worker on macOS` between two values a `grep` asserts. CI is Linux, so
neither could be seen there, and the second surfaced as an unrelated target
failing three targets deep into a two-hour run. The rule this repo already had —
a platform conditional needs a faked `uname`, or it is an untested claim — now
covers both branches of each.

**Diagnosis no longer costs two hours.** `docs/contributing.md` says to chase a
falsify failure with `--target`, which reproduces in a minute or two what the
corpus takes hours to reach, and Phase 0 no longer demands a Docker daemon for
phases that have no container in them.

### The Phase 6 banner broke its own assertion, on macOS only

- **`(jobs=X, timeout=Y)` is an asserted contract, not prose.**
  `test-verify-exit-code.sh` greps for that substring literally, so an operator
  who raised a knob can see in the log they paste back which one the run used.
- The runtime-estimate change put `→ 1 worker on macOS` **between** the two
  values. Only the Darwin branch changed, CI is Linux, so CI stayed green — and
  the failure surfaced on a Mac as **`tests/lib-verify-repo.sh` not green on the
  pristine tree**, three targets into a two-hour corpus run, naming neither the
  file nor the platform. Two host runs were spent on it.
- **The banner is written twice, once per platform, and only the Linux half was
  ever asserted.** `uname` is now faked — the same way `test-falsify-run.sh`
  exercises `fr_fork_cost_cap`'s Darwin arm — so Linux CI runs the macOS branch
  too, and the new assertion is demonstrated failing against the broken banner.
- Extra detail goes on its own line now, where it cannot come between two values
  something greps for.

### A `mktemp -d` in a subshell leaked a directory per invocation

- `sha="$(falsify_sha1_string …)"` called the scratch-dir helper **inside a
  command substitution**. `mktemp -d` made the directory on disk while the
  variables tracking it were set in the subshell and died with it, so the
  parent's release had nothing to release.
- Exactly one per invocation, which is why it never looked like a leak: one
  target run left 1, a 16-target corpus 16, and a container running the tier for
  weeks held **4,877 directories at 644 MB**. On macOS those land in
  `/var/folders`, shared with everything else on the machine.
- The scratch directory is now claimed in the **parent**, before anything reaches
  a subshell. Measured both paths: `delta=1` → `delta=0`.

### `(no error text)` was true, and useless

- **A non-zero exit that wrote nothing is a different finding** from a command
  that failed and said why. The scaffold helper printed `(no error text)` for
  both.
- A 2026-08-28 host run hit exactly that on **`chmod +x`** — a command that says
  *"No such file or directory"* when its target is missing. Silence rules that
  out and points somewhere else: at the command substitution never having run.
  On macOS the per-user process limit is low, and a **failed fork** yields empty
  output and a non-zero status, indistinguishable from a failed command unless
  the limit is reported next to it.
- The silent branch now reports the exit status, says plainly that the command
  may never have run, and prints `ulimit -u`, the caller's live process count,
  and `ls -l` of the file the step was acting on — the three facts that separate
  "fork exhaustion" from "the file went away" from "the command genuinely
  failed".

### Phase 0 demanded a daemon for phases that have no container in them

- **`PHASES=6` exited 1 without Docker.** Phase 0's environment banner made the
  daemon check unconditional, so the mutation tier and the linters — neither of
  which touches Docker anywhere — could not run without one.
- **That is not a technicality.** Phase 6 runs *serially* on macOS and takes
  hours, and the obvious way to give it the whole machine is to stop the VM
  holding 12 vCPUs and 36 GiB. The check turned the single configuration that
  makes the slowest phase fastest into an immediate `exit 1`.
- Fatal now only when the selected phases include one that needs a daemon
  (`4`, `5`), and it says which. Otherwise the banner reports the daemon
  unreachable and carries on.
- The header's advice to use `PHASES="5 7"` to *"skip the phases that need
  Docker"* was **wrong about 5** — it re-runs the suite inside the bash-floor
  container. `PHASES="6 7"` is the Docker-free selection.
- Both directions asserted, and the new assertions demonstrated failing against
  the old script: a gate that never fires and a gate that always fires are
  equally useless.

### Phase 6 promised 45 minutes and took 110

- **The estimate was measured at `--jobs 6` and never re-measured.** Its own
  comment said so. `fr_fork_cost_cap` narrows `auto` to **one** worker on macOS —
  deliberately, because `--jobs 2` put 2 of 24 controls red — so the real figure
  had been several-fold higher than the banner for every run since that cap
  existed.
- **A 2026-08-28 run took 110 minutes and its operator concluded the tier had
  hung.** That is the failure mode: an estimate nothing re-measures is worse than
  none, because the banner is what decides whether a healthy run gets killed.
- Now states that macOS runs **serially**, gives the measured figure *as*
  measured with its date, says the number grows with the corpus, and names the
  measurement behind the cap so `--jobs 2` is not rediscovered by hand.
- Part of that growth is real progress: the same run was the first to measure two
  targets that had been silently skipped.
### A failed re-seed reported itself as a successful one

- **Introduced by the seed-fidelity guard itself.** Once `fr_seed_slot` could
  fail, the mid-run re-seed could fail too — and its `NOTE` said *"re-seeded"*
  unconditionally, was never counted, and left the run exiting 0 on verdicts
  produced in a tree that is not the repo.
- **It also retried forever.** The fingerprint is the slot's reference; a failed
  re-seed left the stale one in place, so the very next mutant saw the same
  mismatch and paid another full tree copy. One bad slot became a copy storm, on
  the slowest platform the tier runs on.
- Now: the failure is named on stderr where it happens, counted, and makes the
  run exit non-zero; and the tree is fingerprinted as it actually is so the
  retry stops.

### Four unchecked scaffold steps, and a diagnostic that pointed nowhere

- **`test-integration-shim.sh` built its fixture with four unchecked commands** —
  `mkdir`, a heredoc, `chmod`, `ln -sf` — so a failure in *any* of them surfaced
  only as the symptom of the last: `link-exists=n`.
- A 2026-08-28 host run reported exactly that, as a falsify CONTROL failure, with
  the tmpdir present. Reproduced locally by failing the **`mkdir`**: the old code
  emits that identical diag line, naming nothing.
- Each step now reports itself and the error it gave, and the diag reports
  `$TMP/bin` — the directory the link lives in, which it never mentioned.

### A scratch tree that was not the repo, and three runs that blamed the code

- **The falsify tier seeded worker trees and never checked it had copied the
  repo.** Three consecutive Phase 6 runs died the same way: an oracle red on the
  *pristine* tree, the target skipped, every one of its mutants gone from the
  measured set, and the report naming the code the oracle tests —
  `no *.yml files found under .../w0/.github/workflows`.
- **The tier had the evidence and threw it away.** `fr_seed_slot` records the
  fresh tree's `git status` as the *reference* fingerprint every later debris
  check compares against, so a tree born damaged had its damage written down as
  normal. The only post-seed guard asked whether the slot **directory exists** —
  which a partial copy always satisfies, so it could never fire for the one
  failure mode that happens.
- **And the seeding ran backgrounded**, so `fr_seed_slot`'s exit status went to a
  bare `wait` and was discarded outright.
- **Fixed by verifying the seed against its origin** — a tracked-file
  `git status` comparison at both hops (repo → cache, cache → slot), fatal and
  naming the drift, before the fingerprint is taken. Slot seeding now collects
  its exit status per pid.
- **`cp -Pp` does not always preserve file modes.** Measured on a virtiofs mount:
  the one 0600 file in this repo arrives 0755, so the copy reads as ` M` to git
  while the origin is clean — and `tests/test-verify-lint-scope.sh` asserts an
  **empty** porcelain, so that alone reddens an oracle for a reason having
  nothing to do with any mutant. Every run in that environment had been doing
  this silently. Git-visible modes are now aligned after the copy.
- Demonstrated both directions: the damaged tree the Mac produced is now
  **rejected in seconds** naming the missing file, where the previous code
  returned 0 and ran the corpus for 45 minutes against it.

### `shellcheck=ON` — the linter the gate uses, in the container

- **A new `sandbox.conf` key** (default `OFF`) installing Ubuntu's `shellcheck`
  package.
- **The version match is the point, not a detail.** This base is `ubuntu:24.04`
  and CI pins `runs-on: ubuntu-24.04`, so apt hands back **the same shellcheck
  the lint gate runs**. A newer binary — Homebrew's, say — reports findings the
  gate does not, and time spent on those is time spent on a lint nobody is
  blocked by. Matching the gate beats being current here.
- **It exists because its absence cost two red pull requests in one day.** An
  agent working inside a container with no `shellcheck` cannot check its own work
  before pushing; the first fix for an `SC2034` was wrong, and the correction to
  it was wrong too, because the only place the real check ran was CI. Both were
  the same one-line directive.
- **A key rather than always-installed**, matching `vale`, `goreleaser` and every
  other optional tool: most projects in these containers write no shell at all,
  and the repo's size discipline is deliberate. Turn it **ON** in any project
  whose work *is* shell — above all this engine's own checkout, where Phase 7 and
  `hermetic-checks.yml`'s `lint` job both gate on it.
- Placed after the cleanup purge alongside `imagemagick`/`wkhtmltopdf`/
  `playwright`; `apt-get install` marks it manual, so the later qmd-layer
  `--auto-remove` does not reclaim it.

### A partial `cp -a` nested the scratch tree, and three oracles took the blame

- **`cp -R src dst` means two different things.** "Copy src TO dst" when dst is
  absent; "copy src INSIDE dst" when it exists. So a `cp -a` that creates the
  destination and **then** fails turns the fallback into a nested tree: part of
  the files at the top level, the rest under `dst/<basename>/`, and whatever
  `cp -a` never reached missing outright.
- **macOS produces exactly that shape.** Its `cp -a` (`= -pRP`) returns non-zero
  when it cannot copy extended attributes, *having already copied contents*. A
  2026-08-27 host run showed the result:

  ```
  FAIL: no *.yml files found under …/work/w0/.github/workflows — nothing was enumerated
  FAIL: ARCH: uname -m x86_64 -> linux/ (want linux/amd64)
  ```

  The workflows were sitting under `w0/pristine/` instead. **Three oracles went
  red in one run for this single reason**, each reported as a defect in the code
  it tests — `tests/lib-verify-repo.sh` and `tools-lib.sh` skipped entirely,
  retiring every one of their mutants.
- **Both copies had it**, and the `.git` one is worse: a partial `cp -a` there
  yields `$dest/.git/.git`, a work tree whose git directory is one level too
  deep, so every oracle that shells out to git in the scratch tree fails for a
  reason unrelated to the mutant.
- **Fixed by clearing the destination before the retry**, and **demonstrated**
  with a `cp` that copies part of the tree and exits 1 — driven through the real
  `fr_seed_slot`, because the bug lives in the recovery path and a
  reimplementation in the test would repeat the same mistake. Against the old
  code the assertion fails with the nested tree in its `got:`; against the fixed
  code it passes.
- **It explains the two SEEDING failures and nothing else — a scope this entry
  originally overstated.** The claim written here first was that this was "the
  cause of the vanishing files this session kept meeting", covering
  `test-portability.sh`'s `exists=n` and the shim's lost recorder too. That is
  wrong, and the evidence arrived the same day: a CI control run on **Linux**
  reported `dir=n exists=n left=0` for `test-portability.sh` — its whole
  `mktemp -d` gone. That directory is the test's own, never seeded from the
  cache, so no `cp` in this file can touch it, and the platform rules out the
  macOS xattr path entirely.
- **So there are two separate faults, and only one is fixed here.** The seeded
  worker tree being nested is this one, demonstrated and closed. Test-owned
  `mktemp -d` directories disappearing mid-run is a different, still-open
  problem, seen now on both macOS and Linux CI and not reproduced in 24
  consecutive control runs locally. The diagnostics added earlier are what
  separated them; without `dir=n` the two would still read as one story.

### The shim's scaffold guard watched one third of the scaffold

- **A macOS Phase 6 run reported the shim broken. It was not.**

  ```
  FAIL: volume create: labelled
        expected: volume|create|--label|ai-containers.it-run=unit|ai-containers-rvm-g|
        got:
  ```

  The first four cases passed and every later one failed with an empty capture —
  the same partway-through loss this file's header already records from
  2026-08-21, one component over.
- **`shim_scaffold_ok` watched the `docker` symlink and nothing else.** The
  scaffold is three things: the symlink, the **recorder** the shim `exec`s
  (`IT_REAL_DOCKER`), and the directory holding both. Lose the recorder and the
  shim still runs, the symlink check still passes, `$REC` stays empty, and the
  file reports a run of assertion failures about the shim's *behaviour* — the
  exact misreading the `docker` check was added to prevent.
- **Each piece is named separately**, because they point at different culprits:
  "the recorder is gone while the symlink survives" is a finding; "the scaffold
  is gone" is not.
- **The directory is checked FIRST, and the order is load-bearing.** Asked after
  the two files, `-e "$TMP/bin/docker"` is already false when the directory is
  gone, so that branch fires and the directory branch can never run — a line no
  assertion can watch. Caught while demonstrating the arms, not in review.
- **All three demonstrated by removing each in turn**, against a control that
  stays green. With the recorder removed, the old guard produces the Mac's exact
  line and the new one produces `SCAFFOLD-FAILED: the recorder … is gone
  mid-run`. That channel matters: `run-all.sh` reports it as "could not set
  itself up", and the falsify tier scores such a mutant UNPROVEN rather than
  KILLED, so a scaffold that evaporates stops manufacturing false kills.
- **This is the second test this week losing files from its own `mktemp -d`
  mid-run on that host**, after `test-portability.sh`. Both intermittent, both
  macOS-only, neither reproducible on Linux. The cause is still unknown and is
  deliberately not guessed at; both now say precisely what went missing, which is
  what the next occurrence needs.

### The empty-helper diagnostic fired for real, and now splits its two causes

- **It worked.** On 2026-08-27 the diagnostic added a release earlier fired for
  the first time on a genuine failure and reported the fact three prior
  occurrences could not:

  ```
  FAIL: p_stat_mode returned empty … [fixture=/tmp/tmp.E2JLz5Q8Ru/f exists=n size=?
        | p_stat_mode stderr: stat: cannot statx '…/f': No such file or directory]
  ```

  **`exists=n` — the fixture file is gone.** Across 2026-08-21, 08-23 and 08-26
  nobody knew that; the explanation never reached the log.
- **The trail stops there, and that is recorded rather than guessed past.** Not
  reproducible standalone (3/3 clean, both repos), not reproducible over repeated
  full-suite runs (3 further runs, 72/72 each), no glob `rm` anywhere in
  `tests/`, `run-all.sh` runs nothing in parallel, and bash does **not** fire an
  `EXIT` trap inside a `( )` subshell — measured, not assumed. Four hypotheses
  this session have now been killed by measurement; a fifth is not worth writing
  down.
- **So the instrument gets sharper instead.** The diagnostic now reports the
  **directory** and what is left in it, which separates the two remaining
  candidates on sight:

  | | `dir` | `exists` | `left` |
  |---|---|---|---|
  | something removed the file specifically | `y` | `n` | non-zero |
  | something removed the whole scratch dir | `n` | `n` | 0 |

  Both arms demonstrated by removing each in turn, rather than reasoned about.

### The Darwin worker cap was in the wrong place, and broke a test only macOS could see

- **A host run finally named it**, one release after the baseline learned to say
  what went red:

  ```
  FAIL: phase 6: the defaults survive an operator who exported the knobs
        -- got '--jobs 1 --timeout 120', so the suite is reading the developer's shell instead of the code
  ```

  `test-verify-exit-code.sh` scrubs `FALSIFY_*` and asserts the corpus is invoked
  with the script's **own** defaults. Putting the Darwin cap in
  `verify-on-host.sh` made "the default" platform-dependent, so on macOS the
  assertion saw `--jobs 1` and concluded the operator's shell had leaked in. On
  Linux the branch never fires, so **no CI job could see it** — and the failure
  skipped `tests/lib-verify-repo.sh` entirely, retiring all 55 of its mutants.
- **`auto` means "work out a sensible number", so a platform needing a different
  number needs a different `auto`, not a different caller.** The cap moves to
  `fr_fork_cost_cap`, beside the probes that already narrow the budget by
  reported CPUs, cgroup quota and performance cores — each narrows, none widens.
- **It also fixes a case the caller-side version never covered**: anyone running
  `tests/falsify/run.sh --jobs auto` directly on a Mac got no benefit at all.
- **Both branches are now exercised on every machine.** `uname` is faked rather
  than the platform sniffed, so Linux CI runs the Darwin arm too — and asserts
  the cap is **inert** off Darwin, since a narrowing probe that fired everywhere
  would silently serialise CI. A Darwin conditional with no Linux-visible test is
  the untested claim this repo keeps purging, and this one had already proved why.
- **The measurements move with the cap** — and one of them is retracted. See
  below.

### A skipped target would not say what went red

- **The most consequential failure the mutation tier can report was also the only
  one that said nothing.** An oracle that is not green on the PRISTINE tree gets
  its whole target **skipped** — every one of its mutants retired from the
  measured set — and the report was an `rc` and a signal name:

  ```
  ERROR: oracle '…' is not green on the PRISTINE tree (rc=1, signal=exit+failline) — Skipping …
  ```

- **Three macOS host runs in a row hit this and none of them could be diagnosed.**
  Two oracle sets went red on the pristine tree every time, and every time the
  only way forward was to guess — which is how this session spent an hour on a
  memory hypothesis that turned out to be unsupported.
- **`fr_run_control` has captured exactly this since 2026-08-21.** The control
  path extracts the `FAIL:` lines *and their indented evidence*, for a failure
  strictly less severe than a skipped target. The baseline never got it.
- **One definition now, used by both.** `fr_oracle_excerpt` carries the extraction
  and the reasoning behind it — the continuation lines matter as much as the
  `FAIL:` line, because this repo's `check` helper puts the assertion's name on
  one and the `expected:`/`got:` evidence on the others. Two copies would drift
  into disagreeing about what counts as evidence.
- **Demonstrated in both directions** against a deliberately red pristine oracle:
  the old code prints the skip and nothing else; the new one prints the `FAIL:`
  line and its two evidence lines. An oracle that goes red *silently* is reported
  as that rather than as "no output was captured", the same distinction the
  control path already draws.

### A killed `git apply` was reported as a stale mutation patch

- **A macOS Phase 6 run reported `410-workspace-root-not-chowned` stale**, with
  the remedy *"the code it breaks has changed; regenerate the patch"* — while the
  patch applied cleanly on every other machine and its target, `entrypoint.sh`,
  had not been touched in weeks.
- **`git apply --check` answers three ways and the caller flattened two of them.**
  Measured: **0** applies, **1** does not apply, **128** (and any other status,
  including 128+N when the process is SIGKILLed under memory or process pressure)
  means it never judged the patch at all. `mutate.sh check` returned that status
  verbatim and `test-mutations.sh` read every non-zero as "the code changed".
- **The remedy is what made it expensive.** A wrong verdict that says nothing
  costs a reader a minute; one that confidently instructs them to regenerate a
  patch nobody examined costs an investigation — and invites an edit to a file
  that was never wrong.
- **`mutate.sh check` now returns 3 for could-not-determine** (3, not 2 — 2 is
  already its usage error, and a caller must be able to tell "you called me
  wrong" from "git could not answer"), `verify` prints `UNCHECKED` rather than
  `STALE`, and `test-mutations.sh` reports the three answers separately.
- **Reproduced before fixing, and the old message reproduces byte-for-byte.**
  With a `git` that dies on exactly one mid-run `apply --check` — the shape a
  loaded machine produces — the old caller emits the Mac's line verbatim and the
  new one says the patch was never examined. Real `git`: 0 failures, unchanged.
- **The falsify tier immediately found a hole in the new code, and it was a real
  one.** Splitting the return into three answers created a `1) return 0` mutant
  that nothing killed: with it, `mutate.sh` would report every **stale** patch as
  applying, and the staleness guard — the entire reason `cmd_check` exists —
  would pass while detecting nothing. Until then no assertion had ever handed it
  a patch that does not apply, because every patch in `mutations/` applies. Now
  one does, through a fixture repo rather than a temporary file dropped into the
  real `mutations/` (which the coverage loops would count, and an interrupted run
  would leave behind). That target now measures **60 mutants, 60 killed, 0
  survivors**.
- **This is the second instance of one shape in one day**, after
  `tests/falsify/generate.sh` conflating "this candidate does not parse" with
  "`bash -n` never ran". Both turn machine trouble into a confident, wrong,
  actionable-looking verdict. The pattern is worth looking for wherever a
  checker's exit status is passed straight through to a caller that only asks
  whether it was zero.

### A diagnostic that has been lost three times now travels on the failure line

- **`test-portability.sh` reports four helpers "returned empty" and, three times
  running, has failed to say why.** `2026-08-21` (mgd PR #76, run 32523718531),
  `2026-08-23` (main, run 32635611521), `2026-08-26` (PR #134, run 32980406406).
  Each time the explanation existed, in the same file, written for that purpose.
- **The first loss was diagnosed as the wrong stream** and fixed by moving the
  diagnostic from stderr to stdout. It went missing twice more anyway. The third
  occurrence supplies the fact that settles it: **all four `FAIL:` lines reached
  the log and not one continuation line did.** The harness is not the culprit —
  feeding its own extraction `awk` a synthetic block keeps continuation lines
  correctly. Whatever drops them, the failure line is the transport observed
  surviving every recurrence.
- **So the diagnosis now travels on that line**, and needs no second line to
  arrive. A diagnostic whose explanation travels separately is one transport away
  from being no diagnostic at all, and this repo has paid that three times.
- **The fixture is also asserted before any helper is consulted.** Every helper
  is handed one file; if it was never written they all return empty and the
  report is four symptoms of one fact. That is now a `SCAFFOLD-FAILED:` — its own
  channel in the harness — naming the cause once.
- **The rewording is load-bearing, not cosmetic.** A whitespace-prefixed `FAIL:`
  inside a `pass`/`fail` string makes the falsify harness read the oracle as red
  on the pristine tree and **skip the whole target**. The natural phrasing here —
  "the FAIL: line" — is exactly the poison that cost 13 unmeasured mutants on
  2026-08-23, so the guard caught this change reintroducing it, and the comment
  now says why the wording cannot be tidied back.

### `--jobs auto` was wrong on Darwin, and it is why Phase 6 could not complete

- **`fr_cpu_budget` resolves `auto` to `min(nproc, cgroup quota)`. macOS has no
  cgroup**, so it takes `nproc` — 12 on the measured host — and every falsify
  worker runs a whole `run-all.sh`. The budget measures how many CPUs may be
  burned; the binding constraint on macOS is fork throughput.
- **Measured**, one Apple Silicon host, one target (`version.sh`, 30 mutants):

  | | result |
  |---|---|
  | oracle baseline | **136 ms** on Linux vs **2514 ms** here (~18×, unloaded) |
  | `--jobs auto` (12) | many controls red, oracles red on pristine trees, no score |
  | `--jobs 4` | 2 of 26 controls red, 4 mutants over a 300 s clock, no score |
  | `--jobs 1` | clean — 29 killed / 1 survived / 0 unproven, controls 2/2 green |

- **`--jobs 2` was reported here as a clean negative. RETRACTED — it was not
  measured cleanly, and the write-up was the mistake.** Two confounds, both ours:
  an assistant was running the hermetic suite and a second falsify job on the
  same machine throughout that run, and the run predates the fix that moved the
  Darwin cap out of `verify-on-host.sh` — so one of the oracles it reported red
  on the pristine tree was red **deterministically**, from that bug, not from
  load. A number obtained under a bug the number is being used to reason about is
  not a measurement. Above 1 is **unmeasured**, not refuted.
- **The memory hypothesis built on that run is RETRACTED too.** `rc=137` in the
  failing assertions was read as evidence of host memory pressure, and Colima's
  36 GiB was proposed as the cause. It does not hold: a later run with every
  other application closed and the assistant idle failed the same way, the host
  has 64 GB, and the concrete causes turned out to be two status-code
  conflations and one misplaced platform conditional — none of them memory. The
  rc=137 remains unexplained and is recorded as that, rather than as a theory.
- **`verify-on-host.sh` now defaults `FALSIFY_JOBS` to 1 on Darwin**, and only
  there — an unset environment on Linux runs exactly what it always ran, and an
  explicit `FALSIFY_JOBS` still wins everywhere. A failed control invalidates
  every kill near it, so the default is the only value **observed** clean rather
  than the largest that might work. **2 is untested and deliberately not chosen**;
  measure it and raise this the same hour.
- **Phase 5's symlinked-TMPDIR arm is INERT on Darwin, not merely redundant**,
  and the comment now says so: macOS's `mktemp` ignores `TMPDIR` when given no
  template, so the export steers nothing there. The arm still runs — the point it
  exists to make is made on Linux, where CI's `suite-symlinked-tmp` job runs.

### A syntax gate that could not run counted as a rejected candidate

- **`generate.sh` conflated "this candidate does not parse" with "the check never
  ran".** It returned `bash -n`'s status straight through, and the caller
  discarded on any non-zero. `bash -n` distinguishes them cleanly and always has
  — measured, not assumed: **rc 2** is a syntax error, **rc 0** parses, and
  anything else (an unreadable scratch file, and the shape a failed fork takes
  under memory or process pressure) means bash never judged the candidate.
- **The consequence is the one failure a mutation tier must never have.** With
  the gate un-runnable, the old generator exits **0** and reports
  `0 mutant(s), 17 discarded` — a plausible tally, a successful exit, and an
  empty corpus. Coverage shrinks without the number that reports it moving. On a
  loaded macOS host — where oracle runs are **~18× slower than Linux** before any
  contention, and every falsify worker runs a whole `run-all.sh` — that is
  reachable, not theoretical.
- **A gate that cannot run now aborts the generation and names the cause**,
  rather than blaming the candidate. Demonstrated by making the gate return 127:
  the generator exits non-zero, emits no mutants, says `bash -n could not run`,
  and prints **no discard tally** — because a tally would read as a completed
  run. A stubbed gate (which the tests use to prove the gate is load-bearing)
  still yields 0 and still reads as "parses", so that demonstration is untouched.

### Two tests that went red because the machine was busy

- **`test-blocked-capture.sh` allowed the daemon 2 seconds** to record one packet
  — work that takes milliseconds. The budget was never about the work; it is
  headroom against the machine, and 2s went red on a Mac running two suites at
  once. Now 30s, which **costs nothing when the daemon is prompt** (the loop
  breaks on the first poll — the file still runs in 0.16s), and the failure
  message now says how long it waited, so a slow pass is never mistaken for a
  fast one.
- **`test-falsify-generate.sh` compared the walked count against the pinned
  total**, so a generator that came up short and a walk that could not read its
  own input produced the identical sentence: `independently re-applied 36
  mutants — walked 34 instead`. Those are different defects with different
  owners. The two facts are now separate assertions, and the one that fired on
  macOS — the **generator** came up short — says so.
- **Neither is a tolerance raised to hide a defect.** A test that goes red
  because a laptop was busy teaches people to ignore red, which is the one thing
  this suite cannot afford. Both still fail on a real defect, and both now say
  which defect.

### The symlinked-TMPDIR guard could not run on the platform it exists for

- **`test-symlinked-tmp-guard.sh` failed on every Mac**, in both repositories,
  while passing in CI and in the floor container. Its whole demonstration rests
  on `TMPDIR` steering `mktemp -d` — GNU coreutils behaviour, and **not
  universal**. macOS's `mktemp`, given no template, ignores `TMPDIR` entirely and
  uses the per-user directory from `confstr(_CS_DARWIN_USER_TEMP_DIR)`. Measured
  on Darwin arm64: `TMPDIR=/Users/x/tmp-plain mktemp -d` returns
  `/var/folders/w9/…/T/tmp.UuY97xwbZb`.
- **The guard was right to fail, which is the point.** With no lever, the naive
  fixture fails under *both* arms — every path it is handed is symlinked
  whatever `TMPDIR` says — so assertion 1 passed **for the wrong reason** and
  assertion 2, the control that exists to catch exactly that, failed. It refused
  to certify a demonstration it could not perform. What it must not do is report
  a platform lacking the lever as though the mechanism were broken.
- **The lever is now measured, not assumed**, and where it is absent the same
  property is demonstrated through an explicit `mktemp -d "$dir/…XXXXXX"`, which
  every `mktemp` honours — the symlink still has to be what makes the naive
  comparison fail. Only the claim that *`TMPDIR` is the lever* is lost, and that
  is printed as a `NOTE` naming what went unexercised rather than quietly
  skipped. Probed rather than sniffed with `uname`: the question is what
  `mktemp` does here, and a platform test is a proxy that can drift.
- **Reproduced before fixing, with a fake `mktemp` of the macOS shape** — no Mac
  required. The old guard under it emits the identical
  `the same fixture passes under an ordinary TMPDIR (got rc=1, wanted 0)`, and
  passes under GNU `mktemp` as a control; the new guard passes under both.
- **This is the third instance of the shape the file itself was written to
  prevent** — an assumption true in CI's environment and false in a developer's.
  That it happened to the guard *for* that class is the sharpest possible
  argument for the local layer: nothing but a real host run could have found it.

### `--version` answered for whatever git repo it was standing in

- **A project copy that was never told its version reported the PROJECT's own
  release.** `git -C` resolves the *enclosing* repository, and it does so for an
  ignored directory exactly as for a tracked one — so `<project>/.ai-containers/`
  with no `engine-version` fell through to `git describe` on the project itself.
  A project tagged `v9.1.2` reported `ai-containers  v9.1.2`: a real release
  string, for entirely the wrong tree, with nothing marking it a guess.
- **This was the common case, not a corner.** Every project synced before
  `engine-version` existed is in exactly that state until its next sync — and
  `docs/configuration.md` promises those report `unknown` "rather than guessing",
  while `version.sh`'s own header said it "does not fall back to the git repo the
  caller happens to be standing in". Both were describing an intent the code did
  not implement. Demonstrated against this repository's own `.ai-containers/`,
  which reported `v0.8.1-2-g17caa8f-dirty` and now reports `unknown`.
- **Git is now asked only about an engine tree**, identified by `project-init.sh`
  — base-repo-only by construction, deliberately absent from
  `AI_CONTAINERS_SHARED_FILES`, so no project copy has ever had one while every
  engine tree does. A predicate over the directory's own contents also keeps
  working where "is this a git repo" cannot: a release tarball has no `.git`, and
  a project copy is ignored by, but still inside, its project's repository.

### `ai-containers-report.sh` reports each project's version and schema

- **Two new columns, `VERSION` and `SCHEMA`**, after `BASE` — and leading the
  table when `BASE` is absent, which is the single-base default.
- **They are per PROJECT, which is the whole point.** A project's
  `.ai-containers/` is a working *copy* that drifts from the base it was made
  from until someone runs `sync-to-projects.sh`, and until now nothing showed
  that drift: two projects from one base could sit on different engine releases
  and different schema versions with the report saying nothing about it.
- **Read through `version.sh`**, not re-derived, so a column cannot disagree with
  what `./sandbox.sh --version` reports inside the same project. `version_schema`
  was extracted from `version_report` for the second caller rather than the
  marker-parsing being written twice. That makes `version.sh` a hard dependency
  beside the script, exactly as `bash-floor.sh` already is.
- **`unknown` and `n/a` mean different things and are kept distinct**: `unknown`
  is a copy that was never told (or has no `sandbox.conf`), `n/a` is a registry
  entry whose path does not exist, so nothing could be read at all.
- **The sort keys moved with the columns.** They name `GROUP` and `PROJECT` by
  field number, and inserting two columns ahead of them would otherwise have
  silently re-sorted the report by version while the header went on promising
  "sorted by group, then project name".

### `--version` could report a release the copy did not come from

- **`version_record()` left a stale record standing.** When the source tree
  cannot state its own version it correctly declines to write `unknown` — a file
  saying `unknown` is worse than no file, because it stops a later sync telling
  "never recorded" from "recorded once, badly". But declining to *write* is not
  the same as leaving whatever is already there, and that is what it did: a
  project recorded once from a git checkout and then re-synced from a `.git`-less
  export of the engine — a release tarball, an `rsync`ed copy, a Docker build
  context — kept reporting the **old release forever**, with nothing in the
  output hinting that the number described a tree the copy no longer came from.
  Reproduced before it was fixed, not reasoned about.
- **It is the one thing this feature's own header says must never happen.**
  "The engine release is the only one that can lie, and the design is shaped
  around that" — every other part of it is: `git describe` keeps its suffix, the
  recorded value beats the git repo the caller happens to be standing in, and an
  unrecorded copy says `unknown` rather than guessing. This was the remaining
  path where it lied, confidently.
- **Fixed by removing the stale record, not by writing `unknown`**, so absence
  keeps meaning exactly one thing and the rule above survives intact.
- **The mutation tier found the new line's one weakness and it turned out to be
  equivalent** — `|| true` against `&& true` on the `rm`. The site looked like it
  should discriminate, because it sits in a function whose callers run `set -euo
  pipefail`; it does not, since bash suppresses errexit for the non-final command
  of an AND-OR list. Measured directly, recorded in `survivors.txt` as
  EQUIVALENT, and the `|| true` kept: it states the intent at the point of the
  risk and stops being redundant the moment anything is added after it.
- **A second assertion came out of it that does discriminate**, covering a path
  nothing reached before: non-fatality when a stale record exists and **cannot**
  be removed. The pre-existing non-fatality assertion uses a destination
  directory that does not exist, where `rm -f` succeeds by definition, so only an
  existing-but-unwritable directory reaches the failure. It checks its own
  premise and reports a skip rather than passing vacuously where the mode is
  ignored (root, or a filesystem that does not enforce it).

## v0.8.1 — 2026-08-26

**A patch release that exists because v0.8.0 could not publish itself.** The tag
push failed before any of this repository's scripts ran, and the repair that
followed was wrong twice — first in a way that failed loudly, then in a way that
published a release titled `v0.8.0` and looked fine. Nothing else changed: no
key, no script, no behaviour inside the container.

**This section exists at all because the fixes were recorded against the wrong
release.** Both landed after `v0.8.0` was tagged and both wrote their entries
into that tag's section, so `CHANGELOG.md` on `main` described work the tag did
not contain and no longer matched the release body published from it. The
entries are unchanged; only the version they are filed under is. A changelog
that misreports which tag carries a fix is the same class of defect as a test
that passes without asserting anything — it is consulted, it agrees, and it is
wrong.

### The release workflow could not check itself out

- **v0.8.0's first tag push failed before any of this repo's scripts ran.**
  `de3c706` added `fetch-tags: true` so the release title could come from the
  annotated tag's message. That flag drops `actions/checkout`'s `--no-tags`, so
  git's automatic tag-following targets `refs/tags/<tag>` at the same moment as
  checkout's own explicit `+<sha>:refs/tags/<tag>` refspec, and git refuses two
  sources for one destination: `fatal: Cannot fetch both <sha> and
  refs/tags/v0.8.0 to refs/tags/v0.8.0`.
- **It had never been exercised.** v0.7.0 was published from the previous
  configuration, and v0.8.0 was the first release after the change — so a
  modification to the release path shipped green and broke on first use, which
  is the failure mode this repo's whole test posture exists to prevent.
- **The obvious repair is a trap, and this was measured rather than reasoned.**
  Removing `fetch-tags` makes the fetch succeed and leaves `refs/tags/<tag>`
  pointing at a **commit**: `git cat-file -t` reports `commit`,
  `release-title.sh` correctly reads that as a lightweight tag, and the release
  publishes the bare tag name — exactly the defect `de3c706` existed to fix.
  `fetch-depth: 0` yields a real tag object and a rendered title.
- **`fetch-depth: 0` was necessary and not sufficient, which took a second
  failed attempt to learn.** With it, the workflow ran green and published a
  release titled `v0.8.0` — the bare tag name — with a perfectly good body.
  `actions/checkout` fetches real tag objects and then, on a tag push,
  force-updates `refs/tags/<tag>` to the commit SHA. Two fetches, the second
  undoing the first, straight from the runner log:

  ```
  git fetch ... +refs/heads/*:... +refs/tags/*:refs/tags/*   <- the tag object
  git fetch --no-tags ... +<sha>:refs/tags/v0.8.0            <- clobbers it
  ```

  No checkout configuration prevents that second fetch, so the workflow now
  restores the tag object itself and **fails loudly** if it is not an annotated
  tag — a wrong title on a published release is much more annoying to correct
  than a failed workflow.
- **`tests/test-release-checkout.sh` pins it by effect, not by key name**, and
  its first version was itself wrong in the instructive way: it simulated ONE
  fetch, so it passed on the configuration that published a bare-titled release.
  A guard that is consulted and agrees is worse than no guard. It now issues the
  sequence the runner actually issues, and **executes the workflow's own recovery
  step** rather than assuming it — a `release.yml` that stops restoring the tag
  object fails three of its assertions, and `fetch-tags: true` fails it outright.

## v0.8.0 — 2026-08-26

**A minor bump, and the reason is `playwright=ON`.** A new `sandbox.conf` key
bakes the OS packages Playwright's browsers link against — it has to be
build-time, because `entrypoint.sh` drops root before the agent shell exists and
nothing in the container can ever `apt-get install`. `sandbox.sh` gained
`--version`, and a new `CONTAINER_SHM_SIZE` alongside it: headless Chromium dies
on Docker's 64 MB `/dev/shm`, and `CONTAINER_MEMORY` does not govern that.

The rest is repair, and two of the three defects fixed here were **tests that
passed in one environment and covered nothing in another** — a fixture that
modelled "rvm is absent" by finding the developer's rvm, and a version check
that asserted the git path only where the checkout happened to have tags. Both
had been green on somebody's machine while asserting nothing on everybody
else's. The lesson each time was the same: construct the state the test needs
instead of inheriting it.

### `--version`, and a PATH repair that took bash with it

- **`./runme.sh --version` (and `./sandbox.sh --version`) reports three numbers
  from three places**: the engine release, `sandbox.conf`'s schema version, and
  the pinned `nvm-version`. It is pure output — the generated launcher
  short-circuits **before** its own `./build.sh`, so asking what version this is
  never builds an image to answer.
- **The engine release is the only one that can lie, and the design is shaped
  around that.** In this repo it comes from `git describe --tags`, suffix
  included, so a tree eleven commits past a release says so instead of claiming
  to be the release. A project's `.ai-containers/` is a working *copy*, not a git
  repo, so `project-init.sh` and `sync-to-projects.sh` write `engine-version`
  into it at copy time; the recorded value is preferred over git precisely so a
  copy sitting inside an unrelated repo cannot report that repo's version, and a
  copy that was never told reports `unknown` rather than guessing.
- **`nvm-version` is in the report because it is pinned rather than detected** —
  nvm's latest cannot be resolved at build time behind a rate limit, and
  `update-nvm-version.yml` exists solely to keep the key current, so the field is
  that job's output. An empty key reports the Dockerfile's `ARG NVM_VERSION`
  default instead, labelled, because the question is what the *image* gets.
- **Sourcing it from `sandbox-common.sh` was tried and reverted within the
  hour.** Several fixtures copy a hand-picked set of engine files into an
  isolated tree, and one new hard dependency there broke twelve tests at once.
  `version.sh` is sourced directly by the three entry points that call into it —
  the same reasoning that has six entry points sourcing `bash-floor.sh` directly.
- **The PATH sanitising from the previous entry could take `bash` and `sed` with
  it.** It dropped any directory providing `rvm`, which is harmless when rvm has
  a directory of its own and catastrophic when a system-wide install is
  symlinked into `/usr/local/bin`. This repo had already sprung that exact trap
  once with `shellcheck` in place of `rvm`. A directory is now dropped only when
  the tool is *all* it provides; otherwise it is replaced by a shadow of symlinks
  to everything else, so nothing is built in the common case and nothing is lost
  in the rare one.
- **The mutation tier found a real flaw in the guard for that fix.** Five mutants
  came back `UNPROVEN` with a `scaffold` channel, because the guard built its own
  benign PATH *with the function under test* — so a broken helper broke the
  test's own setup, and an oracle that cannot set itself up reports nothing. The
  benign arm is now derived by a deliberately different algorithm, and the guard
  asserts its own premise. That target went from 7 killed / 2 survived / 5
  unproven to **12 killed / 2 survived / 0 unproven**, with both survivors
  classified in the ledger.

### A test fixture that modelled "rvm is absent" by finding the developer's rvm

- **`test-rvm-reconcile.sh` failed on any machine with rvm installed, and passed
  everywhere else.** Its `boot_case` models "rvm bootstrapped but the loader
  gave us no usable rvm" by *omitting* its own `rvm` stub, then asserts the
  reconcile hits bash's `rvm: command not found`. It composed the child's PATH
  as `"$bin:$PATH"` — the stub directory prepended to whatever the developer
  had. Omitting the stub therefore meant "unresolvable" only on a machine with
  no rvm. On one that had it, the call reached the **host's** rvm, the reconcile
  succeeded, and the case failed pointing at the product: it reported
  `ruby-3.4.5 already present`, which was the version in the developer's
  `~/.rvm`, not in the test's temp home.
- **CI could never see it.** GitHub's runners have no rvm, so the case passed
  there for the thirteen days between `f95cd57` — the commit that made the case
  reach that branch at all — and its discovery. `verify-on-host.sh`'s Phase 5
  runs the same suite, so the **local** layer, the one `local ⊇ nightly ⊇ PR`
  calls a superset, was the only layer that could fail, and did. This is the
  third instance of that shape here, after macOS's `/var`→`/private/var` and the
  symlinked `TMPDIR`: an assumption true in CI's environment and false in a
  developer's, invisible to the layer that runs most often.
- **Fixed at the fixture's PATH contract, and applied to all three cases** — not
  only the one that broke. The other two prepend a stub that shadows the host's
  rvm anyway, so they were correct by *ordering*; making the invariant hold by
  construction means the next case to omit a stub inherits it rather than
  rediscovering this.
- **`tests/test-rvm-fixture-isolation.sh` is the guard, and it works by
  demonstration.** It plants an rvm on `PATH` — so it runs identically on a
  clean CI runner and on a developer's machine — and shows a naive composition
  finding it, a sanitised one not, and the real fixture surviving end to end,
  with a clean-host control so the assertion cannot be satisfied by a test that
  fails everywhere equally. Reverting the single fixed line turns it red; the
  control stays green throughout.

### `playwright=ON` — browser OS dependencies, baked at build time

- **A new `sandbox.conf` key: `playwright=ON | x.y.z | OFF`** (default `OFF`).
  It installs the operating-system packages Playwright's browsers link against
  — `libnss3`, `libgbm1`, `libatk-bridge2.0-0t64`, the font set — by running
  Playwright's own `install-deps` in a build layer. The package list is
  Playwright's, deliberately not ours: a hardcoded list rots against both new
  Playwright releases and Ubuntu's own renames, and the t64 transition already
  moved most of that set once.
- **It has to be a build-time key, and that is the whole point.**
  `entrypoint.sh` permanently drops root via `capsh --user=` before the agent
  shell exists, so the runtime-reconcile pattern the agent-tier tools and rvm
  use is simply unavailable here — nothing in the container can ever `apt-get
  install`. That is also why `npx playwright install --with-deps` fails inside
  the container: the `--with-deps` half needs root.
- **Only the libraries are baked; the browsers are not.** Those are ~500 MB
  downloaded at run time into `~/.cache/ms-playwright`, which `sandbox.sh` now
  group-mounts exactly as it does `~/.cache/qmd` — containers run with `--rm`,
  so without it every start re-downloads all of them.
  `allowlist-domains.d/playwright.txt` admits `cdn.playwright.dev` for that
  download, gated on `is_active` so a **pinned** version counts as on, not just
  the literal `ON`.
- **`/dev/shm` is the resource that actually bites, and `CONTAINER_MEMORY` does
  not govern it.** It is a tmpfs sized independently of the memory cgroup, so a
  container given 16g still gets Docker's 64m default and headless Chromium
  dies with `Target closed` — a message pointing nowhere near the cause. A new
  `CONTAINER_SHM_SIZE` variable sets it, and `sandbox.sh` passes `--shm-size=1g`
  automatically when the key is active and **nothing at all** otherwise, so
  every container that does not ask for Playwright composes the `docker run` it
  always did. Playwright's own docs suggest `--ipc=host` here; that shares the
  host IPC namespace and is not a trade this project makes.
- **`install-deps --dry-run` changed contract mid-development, which is why the
  case does not rest on it alone.** Three measurements, each on a real image:
  `playwright@1.58.2`, on a host with none of the packages installed, printed
  the `apt-get` command it would run and exited **0** without consulting dpkg;
  `playwright@1.62.1`, in an image with every package present, printed `All
  system dependencies are installed.` and exited 0; the same 1.62.1 with
  `libnss3` and `libgbm1` removed exited **1** naming them. So on 1.62 it is the
  dpkg-backed check its documentation describes, and on 1.58 it was not — and
  `playwright=ON` means *latest at build time*, so which contract an image meets
  depends on when it was built. Case `770-playwright-deps-present` therefore
  asserts primarily against `dpkg-query`, over a fixed set of packages measured
  to be installed by no other layer of the `native` variant, and adds
  Playwright's own verdict as a second assertion that reports explicitly when the
  installed version does not verify anything rather than counting that as a pass.
  The image records the resolved version at
  `/etc/ai-containers-playwright-version` so the case pins to what it was *built*
  against rather than to whatever is current.
- **Cost, stated rather than buried.** The deps for all three browser engines
  add several hundred MB, most of it WebKit's GStreamer and codec set, and the
  `native` image variant carries them so nightly actually builds the layer.
  `nightly.yml`'s cost-switch comment now names Playwright alongside
  `IT_RUBY_VERSIONS` as a contributor, and says which lever to throw first.

### The release title comes from the tag, like the notes already did

- **Every release published so far was titled `v0.6.0`, `v0.7.0`.**
  `release.yml` passed only `body_path` to `softprops/action-gh-release`, so the
  name defaulted to the tag string, and every descriptive title in this repo's
  history was typed in by hand afterwards — a manual step invisible until
  someone notices a bare title, and therefore one that gets forgotten. It now
  comes from the annotated tag's own message, so `git tag -a v0.8.0 -m "v0.8.0 —
  …"` supplies both halves and the tag is the single author of the release, the
  same principle `changelog-section.sh` already established for the body.
- **Absent is not the same as lightweight, and conflating them is the bug this
  is shaped around.** A lightweight tag and an annotated tag whose object was
  never fetched both yield an empty `%(contents:subject)`. If both fell back to
  the tag name, a shallow checkout would publish a bare title that looks exactly
  like a deliberate choice and nobody would learn the fetch was wrong. The two
  are told apart by the object's TYPE — `git cat-file -t` returns `tag`,
  `commit`, or an error — so a lightweight tag falls back, an empty message
  falls back, and a missing tag object **fails the release**. The checkout now
  passes `fetch-tags: true` for the same reason.
- **In a script, not three lines of YAML.** Nothing in the hermetic suite can
  execute a `run:` block, so logic living there is read but never run —
  `changelog-section.sh` was extracted for exactly that reason.
  `tests/test-release-title.sh` drives `release-title.sh` against real
  annotated, multi-line, empty-message, lightweight and absent tags in a
  throwaway repository, and one of its assertions checks **this repository's own
  most recent tag** carries a descriptive message, so the convention the script
  rests on cannot quietly stop being followed. 7 mutants, 7 killed.

## v0.7.0 — 2026-08-24

**A minor bump, not a patch, and the reason is `repo.sh reset`.** It is a
destructive command that now destroys *more*: it switches to the remote's
primary branch and deletes every other local branch, where before it reset
whichever branch you happened to be on and left the rest alone. It lists what it
will delete and flags branches carrying commits that are on no remote before
asking, so this is not silent loss — but it is a changed contract, and a patch
number would tell a reader they could skip these notes.

Two new commands ship (`extract-discovery.sh`, `ai-containers-report.sh`), and
`ai-containers-report.sh` reports its own repository's registry rather than
searching the filesystem.

### The suite runs a third time, with TMPDIR pointed at a symlink

- **CI is ubuntu-only, and that is a blind spot with a name.** macOS's temp
  directory is reached through a symlink — `/var` points at `/private/var` — so
  `mktemp -d` hands back `/var/folders/…` while anything canonicalising reports
  `/private/var/folders/…`. A test comparing one against the other passes in
  `suite` **and** in `suite-floor` and fails on every Mac. That shape has now
  cost this repo twice: 19 assertions in increment 4, and three more on
  2026-08-24 (`test-report.sh`, `test-docs-path.sh`, and the docs orphan gate).
  `suite-symlinked-tmp` runs the same suite with `TMPDIR` pointed at a symlink —
  a stand-in for a Mac, on Linux, in parallel with the other jobs so the gate's
  latency barely moves. `verify-on-host.sh` Phase 5 mirrors it, because
  `tests/test-layer-containment.sh` requires every PR-gate check to exist
  locally too.
- **Two things stop it becoming a green gate that gates nothing.** The CI step
  asserts its own arm is a symlink *and* resolves elsewhere before running
  anything. And `tests/test-symlinked-tmp-guard.sh` demonstrates the premise
  rather than describing it: a deliberately path-naive comparison must FAIL
  under the symlinked arm and PASS under an ordinary one, and a
  `p_realdir`-correct one must pass under both. The second half is the
  load-bearing one — without it, a fixture that failed for some unrelated reason
  would look like proof that the symlink was doing the detecting.
- **The witness can tell the two runs apart.** Phase 5 now invokes
  `tests/run-all.sh` twice, and both emit an identical `STUB:run-all.sh`, so
  that line alone would be satisfied by the ordinary run while the symlinked one
  had been deleted. `lib-verify-repo.sh`'s repo-script stubs now also record
  `STUB-TMPDIR:<name> <dir>`, and the registry row keys on the arm's name.
  Verified by deleting the symlinked run (caught) and by pointing it at a plain
  directory instead of the symlink (also caught) — the second being exactly the
  mistake that would otherwise leave the job green and inert.
- **Phase 5's copy is gated on the ordinary run having passed.** The two
  exercise one suite in two environments, so a suite that is already broken
  fails both and reports the same problem twice — into a verdict that counts
  failures rather than distinct phases, where one broken test would read as
  "2 phase(s)".
- **It does not replace running on a Mac, and the docs say so.** It catches the
  path-resolution class only. The GNU-vs-BSD class — `realpath -m
  --relative-to`, flags BSD does not have — is invisible to it, and was found by
  a real host run.

### Fixed — the two nightly failures

- **`models.inference.ai.azure.com` went NXDOMAIN and the firewall quietly
  stopped allowing GitHub Models.** GitHub retired that endpoint in favour of
  `models.github.ai`; the nightly allowlist-health job caught it on 2026-08-22
  and had failed every night since. This is the failure mode that job exists
  for: a dead allowlist entry is not harmless, it is a capability silently
  withdrawn whose only symptom is a tool that mysteriously cannot reach a model
  from behind the firewall. Every one of the 135 concrete hostnames across the
  fragments now resolves.
- **Case `710-agent-tools-reused-not-reinstalled` still asserted the npm
  layout.** Claude Code installs natively now, so `command -v claude` resolved
  while `~/.ai-tools/npm/bin/claude` was absent, and the case failed nightly
  from 2026-08-23 — correctly reporting that the file it expected was not
  there. It now keys on the native install, and **which artifact it watches is
  the whole question**: `~/.local/bin/claude` is re-created on every start by
  design (that directory does not survive the container), so its mtime can
  never show reuse; the `versions/` directory's mtime moves whenever any new
  version lands, so a self-update — which is not a reinstall of the group's
  tool home — would read as a failure. The version binary itself,
  `versions/<v>`, is group-mounted, written once by the install of that version
  and by nothing else, and is left untouched by a self-update. The version is
  resolved after the first launch rather than hardcoded, using the same
  `sort -V` selection `install_claude_native` uses, because 2.1.99 must not
  outrank 2.1.241.
- **When the case cannot find a native install it now names both layouts**, so
  a future fallback to npm is diagnosable from the failure message instead of
  from a guess.

### `reset` says what it did, in prose

- **The git helper's records were reaching the terminal raw.** A real run ended
  with `DELETED|throwaway`, `ON|master`, `AT|3500160`, `DELETED-COUNT|1` — the
  helper's machine-readable protocol, correct and honest and reading exactly
  like debug output that escaped. `reset_git` now captures that stream and
  renders it: `removed branch throwaway`, then `now on master at 3500160`.
- **A record it does not recognise is printed verbatim, not dropped.** The
  tidier-looking loop ignores unknown kinds, and would silently swallow the
  output of any record type added to the helper later. Silence is the one thing
  a destructive command must never report, so unknown records fall through to
  the terminal unchanged.
- **stderr is deliberately not captured**, so the helper's own `die` messages
  still arrive unaltered and immediately; `KEPT` (a branch git refused to
  delete) and `WARN` (a failed chown) are rendered *to* stderr for the same
  reason — they must not be lost in a successful run's output.
- The records themselves are unchanged: the tests read them, and
  `tests/test-repo-git-reset.sh` still asserts against the protocol rather than
  the prose.

### Fixed — extract-discovery could not find the capture in this repository

- **The launch directory is not always the directory the script ships in.**
  `extract-discovery.sh` looked for `.agent-discovery/` in `$PWD` and beside
  itself, on the reasoning that it ships next to `sandbox.sh` and that *is* the
  launch directory. True in a consumer project, where `runme.sh` cd's into
  `.ai-containers/` before launching — and false in this repository, where the
  engine sits at the repository root while the container is launched from the
  synced `.ai-containers/` working copy. The capture landed one level below
  everywhere the script looked. It now searches `./.ai-containers/` and the
  `.ai-containers/` beside itself as well. Reported from a macOS host against a
  real capture; no test had the base repo's shape, and the one that has it now
  needed a second fixture to be worth anything (see below).
- **The error listed the same directory twice.** In that same repository `$PWD`
  and the script's own directory are the same place, so both candidates printed
  identically — which reads as a bug in the error message rather than as an
  answer to the question. The candidate list is deduplicated.
- **A launch directory is now accepted as the argument.** Passing
  `.ai-containers/` is the natural thing to reach for, and being told there is
  no pcap *inside* it was a worse answer than looking one level down for the one
  that obviously is.
- **The first fixture for this could not have caught it.** Testing from the base
  repo's root exercises `$PWD/.ai-containers` and the script-relative
  `.ai-containers` at once — they are the same directory there — so either
  candidate alone still found the capture and deleting one went unnoticed. A
  second fixture stands in a *project* root with the script elsewhere, which is
  what tells the two apart; each candidate is now independently pinned, checked
  by deleting each in turn.

### `ai-containers-report.sh` reports THIS repo's projects

- **A new base-repo tool**, beside `project-init.sh` and `sync-to-projects.sh`:
  one row per project in this repo's `projects.conf`, showing its container
  group, network mode, CPUs, memory as limit/reservation/swap, the size of its
  `.agent-discovery`, and its path — each resolved from the project's own
  `sandbox.env` with `sandbox.local.env` overriding, the same precedence
  `sandbox-common.sh` applies. It is deliberately **not** in
  `AI_CONTAINERS_SHARED_FILES`: a project is a leaf with no registry of its own.
- **It does not search the filesystem.** It previously walked a configurable
  root to a fixed depth collecting every `project-init.sh` it could find, which
  answers a different question — "what does this whole machine have" rather than
  "what is this checkout responsible for keeping in sync" — and made the answer
  depend on where it was run from. To report another base you name it; the
  argument is a path, not a search.
- **The BASE column appears only when it distinguishes rows.** With one base it
  was the same 37-character string on every line; it is now stated once above
  the table. With several it returns, and the rows stay grouped by base.
  `--tsv` always emits it, because a machine-readable schema that changed shape
  with the argument count would not be one.

### Fixed — three defects in that script, two of which shellcheck found

- **Two `BASE_DIR` arguments concatenated into one nonexistent path.** The
  separator was `$(printf '\n')` — the empty string, because command
  substitution strips trailing newlines. Latent while a filesystem walk supplied
  the base list and nobody passed two; load-bearing the moment naming them
  became the only way to report on more than one.
- **A path containing a glob character was stripped wrongly.** `${_hp#$_from}`
  and `${_dp#$HOME}` leave the pattern unquoted inside `${…}`, where it is
  matched as a **glob**, so a project path containing `[`, `*` or `?` produced a
  mangled prefix strip. Both are now quoted.
- **`tr 'A-Z' 'a-z'` replaced with the POSIX character classes** — hygiene, not
  a third defect, and the entry says so because measuring it showed the claim it
  first carried ("makes the case folding correct outside ASCII") was false: GNU
  `tr` does not case-fold multibyte characters under `[:upper:]` either, and
  both forms produce identical output for every input tested. The change
  silences a shellcheck note in a file being rewritten anyway. The same
  spelling elsewhere in the repo (`sandbox.sh`'s git-URL host lowercasing,
  `tests/test-docs.sh`'s anchor generation) was left alone deliberately: a
  hostname is ASCII by protocol, and no tracked heading contains a non-ASCII
  letter, so neither can observe the difference.

### Documentation

- **The two workflows that verify nothing are now listed as such.**
  `docs/contributing.md`'s "What CI covers" table described three workflows;
  `release.yml` appeared only in prose further down and `update-nvm-version.yml`
  was undocumented entirely. Both are now in a second table, kept out of the
  first on purpose — listing a publisher and a dependency bumper as "coverage"
  would overstate what CI checks.

### `repo.sh reset` is a real reset

- **It lands on the primary branch, not wherever you were standing.** `reset`
  discarded local changes and reset the *current* branch to its upstream, which
  left you on whatever half-finished branch the volume happened to be on, with
  every other local branch still there. It now fetches (pruning), works out the
  remote's primary branch, checks that branch out at the remote's tip, cleans
  the tree, and deletes every other local branch.
- **The primary branch is asked for, never assumed.** It comes from the
  remote's own `HEAD` — refreshed with `git remote set-head origin -a`, so a
  default branch renamed since the clone is picked up — falling back to
  `origin/main`, then `origin/master`, then the checked-out branch. Nothing
  hardcodes `main`; a repo whose default is `master` or `trunk` lands on its own
  default, and a repo with no usable remote and a detached HEAD is left
  untouched with a message rather than reset onto a guess.
- **It tells you what it will delete before deleting it, on every run.** The
  summary names the branch it will switch to and each branch it will drop,
  marking those carrying commits that are on no remote, and raises a separate
  warning when there are any. It prints under `--yes` too — partly so that
  non-interactive runs leave a record of what went, and partly because the
  hermetic tier has no tty and could never assert a listing shown only at the
  prompt.
- **The listing is measured after the fetch, not before.** A read-only `inspect`
  pass does the fetch and reports the branches, and the destructive pass is
  handed the branch name that listing displayed rather than deriving its own —
  so what was approved is what happens. "Not on any remote" is
  `git rev-list --count <branch> --not --remotes`, i.e. against every remote,
  not just a configured upstream: a branch pushed under a different name is not
  reported as work about to be lost.
- **A failed fetch no longer stops the clean-up.** No network, no credentials,
  or a vanished remote warns loudly, does the local half, and reports `STALE`:
  the tree is clean and on the primary branch, at the remote tip as last
  fetched. `reset` could always be run offline and still can.

### The git half moved into its own file, to be testable at all

- **`repo-git-reset.sh`** is mounted read-only into the seed container instead of
  being embedded as a `docker run … bash -c '…'` string like `seed_from_git` and
  `sync_from_git`. Those are one git call each; this is a dozen, with branch
  detection, fallbacks and a destructive loop — and `tests/test-repo-destructive.sh`'s
  fake `docker` can only record the string, never run it, so every assertion
  about it would have been an assertion about configuration. As a file it runs
  directly against real repositories in `tests/test-repo-git-reset.sh`: real
  branches, real unpushed commits, real remotes (a local bare repo, so no
  network), with the offline path exercised by deleting the remote rather than
  by pretending. Mounting rather than baking it into `Dockerfile.seed` keeps
  every existing seed image working with no rebuild.
- **It is a hard member of `AI_CONTAINERS_SHARED_FILES`.** `repo.sh` mounts it
  from its own directory, so a project copy without it has a broken `reset` —
  the same class of dependency as `bash-floor.sh`.
- **The old reset coverage could not have noticed the git half disappearing.**
  `tests/test-repo-destructive.sh` asserted that `reset` removed the working
  copies and kept the base volume, and both stay true if the reset never
  happens; its fake `docker` answered `run` with silence, which would have sent
  every reset down the "no branch to reset onto" path with the suite green. The
  fake now answers the `inspect` call with a canned report, and five new
  assertions cover the helper being mounted, the inspect-before-destroy order,
  the primary branch being threaded through rather than re-derived, the summary
  and its warning, and the primary branch never appearing in the deletion list.

- **One defect, caught by the existing destructive tests within a minute of
  being written.** The summary line was built with an inline
  `$([[ -n "$stale" ]] && printf …)`; a command substitution's exit status
  becomes the status of the assignment containing it, so on every run where the
  fetch **succeeded** — the normal case — the non-zero status met `set -e` and
  killed the script.

### A script for the thing the discovery banner used to only describe

- **`extract-discovery.sh` turns a discovery capture into hostname lists from the
  host.** Discovery mode ends with a `docker run --rm --entrypoint …` line printed
  into a banner that has scrolled away by the time anyone needs it, carrying three
  things the reader has to get right — the image tag, the host path to mount, and
  the in-container capture path — all three of which are already knowable from
  where the script sits. It ships in `AI_CONTAINERS_SHARED_FILES`, so it lands
  beside `sandbox.sh` in every project, which is the launch directory itself, which
  is why the normal invocation is `./extract-discovery.sh` with no arguments at
  all. `entrypoint.sh`'s banner now names it first and keeps the raw `docker run`
  underneath, for a launch directory that has no working copy in it.
- **It also answers the question the extract only sets up: which of those
  hostnames restricted mode would still block.** That verdict is read out of the
  image's own baked `/tmp/allowlist-domains.txt` and
  `/tmp/allowlist-proxy-domains.txt`, applying the same two rules
  `capture-blocked-traffic.sh` applies at runtime — exact full-line match, and
  leading-`*` stripped and suffix-matched, so `example.com` is **not** covered by
  `*.example.com`. Reading the image rather than re-assembling the fragments is
  what makes the report unable to disagree with the running container; it also
  duplicates none of `build.sh`.
- **It deletes nothing by default.** The pcap is the only file here that reaches
  gigabytes and the only raw evidence, and re-extracting is possible exactly as
  long as it exists — so the default prints its size and the command to drop it,
  `--clean` removes it once the extract has succeeded (keeping the hostname
  lists), and `--discard` drops a capture you have decided not to analyse at all,
  prompting unless `--yes`. Both remove only the specific filenames inside that
  one directory, never `rm -rf` on a path handed in.

- **The mutation tier took the survivor count from 18 to 1.** Adding the script
  as an `EXECUTED-WHOLE` target generated 63 mutants, and the first run killed
  45 — every survivor an assertion that had not been written: the counts line
  nothing read, `--discard`'s exit status and its "freed" receipt, the
  confirmation prompt actually answered rather than declined, an empty capture
  directory, an image whose allowlists cannot be read, a comments-only proxy
  list (the configuration that once killed `capture-blocked-traffic.sh`
  outright), and every size branch above bytes. Nine assertions later, 62 of 63
  die. The last one is recorded in `tests/falsify/survivors.txt` as a GAP, with
  the reason it cannot be written here: it needs a file that exists and cannot
  be opened, and the suite runs as root, where mode bits deny nothing.
- **One of those survivors was a defect, not a missing assertion.** The two
  allowlist reads nested a command substitution inside a here-string word, whose
  exit status bash discards — so `read_from_image`'s `|| true` fallback was
  inert, and an image whose `cat` failed was indistinguishable from one whose
  allowlist was empty. Both now assign to a variable first, which is what makes
  the fallback observable at all.
- **Two defects were caught by its tests rather than by review, and one of them
  was in the test.** An unconfirmed `--discard` died instead of doing nothing:
  `read` fails at EOF, `set -e` turned that into an exit, and the "nothing
  removed" message never printed — so piping input, or answering with Ctrl-D,
  looked like a crash. Separately, the test invoked the script behind an `env`
  prefix carrying an array of per-call assignments, which
  `tests/falsify/derive-targets.sh` cannot see through: its `env` rule stops at
  the first token that is neither a flag nor an assignment, so the `bash` behind
  it was never found and the script classified as `NOT-EXECUTED`. It would have
  entered the mutation tier claiming no oracle, and every mutant would have
  "survived" a test that in fact kills them — the derivation was right that
  nothing it could see executed the file, which is exactly why the invocation is
  now a bare `bash <path>` at a command position.

### Release notes come from the CHANGELOG, and only one thing writes them

- **`generate_release_notes: true` is gone from `.github/workflows/release.yml`.**
  It published GitHub's list of merged pull requests — every branch that landed,
  none of them explained — and it **raced** with anyone who also ran
  `gh release create`, because both write the same body and neither waits for the
  other. v0.5.0's release still carries the generated block twice for that reason,
  and v0.6.0 needed a hand edit to remove a duplicated "Full Changelog" line. The
  tag push is now the only author: `changelog-section.sh` extracts the `## <tag>`
  section and the workflow publishes exactly that. `docs/contributing.md` says so
  in as many words, because the fix is only half mechanical — the other half is
  not running the CLI as well.
- **Four ways to publish a wrong release now fail instead.** A tag whose version
  has no section, a version with two sections, an empty section, and a section
  over GitHub's 125,000-character release-body limit each stop the workflow before
  anything is published, each naming what is wrong. The size ceiling is nearer
  than it sounds: v0.6.0's section is 92,088 characters, 74% of it, because it
  absorbed everything that had accumulated under `Unreleased`. A warning fires at
  80% so the next one is not a surprise.
- **The missing-version error lists the headings the file does have.** Without
  that, a typo and an unwritten section produce the same message, and the reader
  cannot tell which they have.

### Fixed

- **Two defects in the new script, both found by the mutation tier rather than by
  review — which is the entire argument for having one.** Its first draft looped
  with `while read … || [[ -n "$line" ]]` and `while [[ "$body" == *$'\n\n' ]]`.
  Negating either condition produces a *genuine infinite loop* — `read` fails at
  EOF with an empty line forever, and `${body%…}` strips nothing forever — so four
  mutants scored `UNPROVEN`-by-timeout rather than `KILLED` and left the measured
  set in silence. Every loop is now bounded by an array length. Separately, the
  trailing-trim assertion compared against `$(…)`, which strips trailing newlines,
  so it passed whether or not the trim had run and **survived** a comparison flip
  that disabled the trim outright; it now reads the file. `changelog-section.sh`
  is a falsify target: 49 mutants, 49 killed, 0 survivors, 0 unproven.
- **The script did not source `bash-floor.sh`**, so it could run under a bash
  older than the declared 5.1 floor while using `mapfile`, `printf -v` and array
  slicing. Caught by `tests/test-bash-floor.sh`, which is exactly the guard that
  exists for it.
- **An apostrophe in an error message defeated the falsify derivation.**
  `derive-targets.sh` tracks quote parity to decide what a script executes, and
  `GitHub's` inside a double-quoted string read as an unterminated single-quoted
  string — after which it stopped scanning and said so. It warned rather than
  guessing, which is why this is a one-word fix and not a silent gap in the target
  map.

## v0.6.0 — 2026-08-23

This section covers everything since **v0.4.1**. `v0.5.0` was tagged without
moving the then-`Unreleased` entries under a version heading, so a handful of
the items below shipped in that tag; they are left where they are rather than
split out retroactively on a guess about which was which.

### The falsify mutation tier — a test of the tests

`tests/falsify/` damages the code on purpose and asks whether anything notices.
It generates mutants of nine targets, runs each target's declared oracle set,
and scores every mutant **killed**, **survived**, or **unproven**. It runs on
every CI run and as Phase 6 of `verify-on-host.sh`: **264 mutants, 262 killed,
2 survivors, 0 unproven**, in ~76 seconds inside the container.

- **Every survivor is owed a classified ledger entry.** `tests/falsify/survivors.txt`
  distinguishes `GAP:` (no test kills it today), `EQUIVALENT:` (no test *could*),
  and `ENV-DEPENDENT:` (the verdict moves with the machine and neither reading is
  wrong) — different claims, and conflating them is how a ledger stops protecting
  anything. `check-ledger.sh` is the ratchet: an unclassified survivor, an entry
  for a mutant that no longer exists, and an entry for a mutant that is now killed
  each fail the gate. **There are two entries today and neither is a `GAP`.**
- **`UNPROVEN` is not `KILLED`, and it has three channels.** The oracle timed out,
  it printed `SCAFFOLD-FAILED:` (it could not set *itself* up), or it was killed by
  a signal — the OOM killer's signature on a memory-capped host. All three used to
  read as `KILLED`, which removes a survivor the ledger was owed and grows the
  coverage claim without growing the coverage.
- **A kill is only trustworthy if the oracle was green under the same load.**
  Control runs execute the *unmutated* code alongside the mutants; a failed control
  means the kill count cannot be believed, and the run now says *what* went red
  rather than only that something did.
- **An oracle must be observed executing its target.** The gate that enforces this
  found oracles that never ran the file they were named for — a mutant they could
  not possibly have killed was scoring as killed. Making a target's oracle a *set*
  rather than a single test turned eight real kills that had been reading as
  survivors back into kills.
- **Most of what the tier found were defects in the suite's own ability to fail**,
  which is what it exists for: an unchecked `mktemp -d` scored as a kill, four
  oracles that hung, kills arriving with no assertion, and a cluster of guards that
  could not fail at all.
- **The clock had to be fixed before the results meant anything.** Two timers
  measured the machine's load rather than the code under test, the watchdog paid
  three forks a second to read the clock, and `--jobs auto` counted a Mac's twelve
  efficiency cores as equals — the same corpus takes ~76s in the container and
  ~45 minutes natively on macOS, so a worker budget that over-reports costs real
  time. `--jobs auto` now reads the cgroup CPU quota and the performance-core count.

### Agent CLIs can update themselves again

Moving the agent tools to a runtime `~/.ai-tools` home traded the old rebuild
machinery for "each tool's own updater takes over". Three days later an unrelated
fix removed the npm prefix those updaters depended on. Neither half was in place
for the sixteen days between `bc2e551` and a user hitting it, and the documentation
kept promising the updater worked throughout.

- **Claude Code installs natively** into a group-mounted `~/.local/share/claude`,
  involving npm at no point — so `claude update` works and nvm's `nvm_die_on_prefix`
  never fires, keeping the `node=22,20` multi-version workflow intact. Verified
  end-to-end in a **restricted-mode** container: the install, the self-update, and
  `nvm use` afterwards.
- **Codex and Gemini have no self-updater at all**, so the reconcile updates them on
  every container start (~7s with a warm npm cache). **Copilot was never affected.**
  Each row of that table was established by running the tool in a container rather
  than reasoned from its install method — see `AGENTS.md`.
- **The install is no longer redone on every start.** The presence check keyed on
  `~/.local/bin/claude`, a launcher that dies with the container, instead of the
  group-mounted version tree that persists — so every container start re-ran
  `curl … | bash`.

### An image records which files built it, and the launcher checks

`./build.sh` stamps the image with a **payload digest** (the engine files that went
into it), a **config digest** (only the `sandbox.conf` keys that are build-time
inputs), the build time, and the source commit. `sandbox.sh` compares both on every
launch and names *which* drifted, because "you synced and did not rebuild" and "you
changed a build-time key and did not rebuild" send you to different places — even
though both end in `./build.sh`. The config digest deliberately ignores runtime-only
keys, so flipping a mode does not cry rebuild. An image built before this existed
carries no label and stays silent: absence is not evidence of drift.

### Documentation

- **The 1133-line README is now eleven task-oriented guides** under `docs/` —
  overview, getting started, configuration, groups, repos and mounts, security,
  agent tools, multiple projects, troubleshooting, resources, contributing — plus
  nine per-component pages under `docs/components/`. The root README is 86 lines
  and `docs/README.md` is the map.
- **A contributing page** (`docs/contributing.md`), because a green PR is not a green
  repository: it states the rules, what CI structurally cannot check (there is no
  macOS runner in any workflow), which `verify-on-host.sh` phases to run while you
  work versus before you open a PR, how to read a falsify result, and — measured —
  how long each takes, so nobody kills a 45-minute phase thinking it has hung.
- **Status is gated, not remembered.** Every spec and every backlog heading must say
  where it stands, and a check enforces it. A status nobody can see is a status
  nobody acts on, and one that is wrong is worse — that bookkeeping failure cost
  real work three times.
- Skip messages now say plainly when a check had nothing to check, rather than
  passing silently and reading as coverage.

### CI

- **Every job is pinned to `ubuntu-24.04`, never `ubuntu-latest`.** An unpinned
  runner is an unpinned toolchain underneath a blocking merge gate: what passes
  could change with nobody having edited this repo. Not hypothetical — `cd ""` is a
  silent no-op on bash 5.1 and 5.2 and an **error** on 5.3, so a label rolled onto a
  bash-5.3 image changes what the falsify tier reports. A test enforces that all
  pinned jobs name the *same* image, so "CI passed" keeps meaning one toolchain.
- **The lint job's `apt-get` is bounded and retried** (three attempts, five minutes
  each). It is the only network operation in the gate, and a mirror stall once left
  it running for 72 minutes against a normal 40 seconds. Both layers now report the
  shellcheck version they ran rather than pinning a number that can drift from the
  image.

### Added

- **`c-toolchain=ON`** keeps a C compiler in the finished image (`build-essential`
  plus the headers `ruby`/`db-clients` already pull in). Turn it on when something
  compiles *inside* the container — `go test -race`, cgo, a source-only wheel,
  `node-gyp`. Before this key there was no way to *ask* for a compiler: one arrived
  only as a side effect of an unrelated language runtime.
- **The runtime integration corpus is now 35 cases** with 35 known-bad mutations, one
  per case in every covered tier, so a new case with no mutation fails at review time.
- **`repo.sh` and the group isolation boundary are asserted**, on the volumes they
  destroy rather than on their exit codes — `rm`, `reset`, `gc`, `add`, `sync`,
  `reindex`.
- **The per-mode output mounts are now asserted** rather than assumed — restricted
  bind-mounts `.agent-blocked`, discovery bind-mounts `.agent-discovery` and arms the
  capture flag, open mounts neither. And the capability drop in **open** mode is
  checked by a case that actually launches open mode: the case named for that job had
  been launching discovery instead, so nothing verified it.

### Fixed

- **Two start-up warnings that were not true**, printed on every container start.
- **A lint that scanned nothing reported a clean bill of health.** The local lint also
  could not see a script you had just written — `git ls-files` skips an untracked
  file — so a new script was linted by CI and never by its author.
- **Phase 5's schema gate compared a commit to itself and reported OK**, and Phase 7
  linted only the engine directory rather than the whole repository.
- **`it_wait` bounded poll count, not wall clock**, so its timeout meant nothing on a
  loaded machine; and three 900-second waits polled a condition that had already been
  decided.
- **`api_get` returned a failed transfer's partial body** as if it were a response.
- **The isolation check stopped checking when `git` could not answer**, reporting an
  environment failure as repository contamination.
- **A fix verified on Linux had been red on macOS from the moment it merged**, because
  the assertion read the host's topology instead of fixing it. Assertions that touch
  the machine now stub it.
- **A host pointer no longer fights a mount that is already there**, and
  `project-init.sh` takes no arguments — the README had claimed otherwise since it
  was written.

### Undiscardable failure signalling in the stub-repo library

Closes all three open items in the follow-up backlog left by the layer-containment registry — the work the 2026-08-12 ruling scheduled before increment 5.

- **13 caller guards deleted, not policed.** `tests/lib-verify-repo.sh`'s `mk_repo` is invoked as `r="$(mk_repo 0)"` — a command-substitution subshell — so *nothing raised inside it can reach the caller*, whatever verb it uses. That is why 13 call sites each carried a hand-written `[[ -n "$r" ]] || { …; exit 1; }`, and why nothing policed the set: a 14th site needed no entry to go green. The backlog recorded three candidate fixes and two do not survive contact — `exit` inside `mk_repo` kills only the subshell, and enumerating call sites from source is a pattern match defeated by reformatting. So every check that can fail moved to **source time**, where a plain `exit 1` from a sourced file terminates the sourcing script, and the guards were deleted rather than kept under supervision.
- **The old idiom never exited at all.** Three guards used `return 1 2>/dev/null || exit 1`. In a sourced file `return` *succeeds* and returns immediately, so the `|| exit 1` half is never evaluated and the status lands on a `source` line nobody reads. That idiom only reaches its `exit` when the file is executed — which this one, by its own header, never is. All five negative cases in the new test are red against the pre-fix library, not the two the backlog predicted.
- **The library's first test.** `tests/test-lib-verify-repo.sh` drives every abort path by effect: a sentinel line after the `source` that must never print, plus the specific guard's own stderr message, so a case cannot pass because some *other* guard fired. Two positive controls are load-bearing rather than decorative — without them a library hard-wired to `exit 1` would satisfy every negative case.
- **A `git` probe at source time.** `mk_repo`'s stub repo must be a real repository with tracked files, because Phase 7 runs `git ls-files '*.sh'` against it. When git could not deliver that, Phase 7 failed with `bash -n parsed no files` — a *different* failure that still satisfies any assertion merely expecting the phase under test to fail, quietly converting a real test into a vacuous one.
- **`DOCKER_RUN_RC` was a knob nothing turned.** It appeared in exactly two places — the `docker` stub's own default and the `floor-suite` registry row — and no test set it, so `verify-on-host.sh`'s `hermetic suite at the declared floor exited` branch had never run and the registry's `rc_var` column was inert. The new case reads the variable's *name* from the registry, which makes the column load-bearing by effect: rename it in the stub and the assertion goes red at its cause, where asserting that two strings match would have passed while the branch stayed unexercised.
- **Two of this branch's own new guards were found defeatable in final review**, consistent with the four found the same way last increment. The `-f "$ENGINE_DIR/bash-floor.sh"` clause added mid-branch had no case at all — deleting it left all three consuming tests at `0 failure(s)`, and it bites the sibling port specifically, whose probe tests only for `verify-on-host.sh`. And the comment asserting `mk_repo` cannot print an empty path was false: an arg-less call leaves `$1` unbound, `set -u` kills the substitution, and that is the one thing the deleted guards caught which nothing else did. Fixed by *removing* the failure — the parameter now defaults — rather than by `${1:?…}`, which fires inside the command substitution and would have improved the error message while leaving `$r` empty. The invariant is now stated with its two residual routes named (unsetting `TMP` after sourcing; `set -e` **combined with** `shopt -s inherit_errexit`, since errexit alone does not reach inside a command substitution) rather than absolutely.
- **`git -C ""` is a no-op since Git 2.9**, so a control probing an empty `$r` would have been answered by the *ambient* repository. Not defeated in practice — a sibling condition caught it — but it is the same shape as `cd ""` succeeding and staying put, which in this repo once committed an entire real working tree under a fake identity. Now gated on a non-empty path.
- **The registry's `-` rc_var sentinel no longer indirects through `$-`.** `${-}` is not an undefined variable — it is the shell's own option flags — so `${rc_var:-0}` and `${!rc_var:-0}` turned a row declaring "no canned exit code" into `exit huB`, dying with `numeric argument required` and reporting 2. Deferred once as unreachable (the only `-` row is `kind=probe`, which neither stub loop touches) and then fixed anyway, because the registry exists precisely so a new row can be added *without* reading `lib-verify-repo.sh`, and `rc_var=-` on a `repo-script` or `path-bin` row is the natural thing to write. Both stub kinds needed it and needed it differently — a path-bin stub is written at source time and reads the variable when it *runs*, a repo-script stub is written inside `mk_repo` with the value already resolved — so a fix to one form would not have fixed the other. Each form is demonstrated failing on its own.
- **One minor closed as recorded rather than in code**, so the accounting reconciles against an enumerated list: `_gitprobe` leaking into the sourcing namespace. Not a defect — `lib-verify-repo.sh` is a sourced script, not a function, so `local` is unavailable and *every* source-time variable is a global by construction (`_n_pathbin`, `_n_reposcript`, the eight read-loop columns, `WITNESS_LOG`); the `_` prefix already marks them, and singling one out would be inconsistent rather than cleaner.

### Layer-containment registry, and the nightly checks leg

- **One registry replaces three hand-maintained lists.** `tests/layer-checks.conf` declares each hermetic check once — its CI step, how it is stubbed, and the witness line proving it ran. `tests/lib-verify-repo.sh` builds stubs from it and `tests/test-layer-containment.sh` asserts witnesses from it, replacing two independent lists plus a per-job step-count baseline. Adding a fourth CI job produced **zero failures** before this change; the job list is now derived from the workflow file, and every step must classify as a registry check or as declared setup with a stated reason.
- **`nightly ⊇ PR` now holds over checks, not only over integration cases.** `suite`, `suite-floor` and `lint` moved verbatim into `.github/workflows/hermetic-checks.yml` (`on: workflow_call`), called by both `tests.yml` and `nightly.yml`. Measured at 2¼ runner-minutes; duplication, not cost, decided the shape. Nightly's caller is schedule-gated so mutation dispatches — which break the tree on purpose — do not bury their own signal.
- **The floor's test image is declared with the floor.** `bash-floor.sh` gains a map keyed on the declared floor, so raising it without extending the map yields the empty string and fails loudly rather than running the "floor" suite at the wrong bash. The floor stays **5.1**: at 5.2 the `suite-floor` job would run ubuntu:24.04's bash 5.2.21, identical to what `suite` already runs on ubuntu-latest, returning the floor to *asserted* rather than *tested*.
- **The last two guards that could not fail are now demonstrated failing** — `bash-dialect-lint.sh`'s "examined no files" refusal and `verify-on-host.sh`'s "bash -n parsed no files" branch. Both were correct; neither had ever run.
- **Eight further parked defects cleared**: `EXTRA_MOUNTS`/`PREVIEW_PORTS` glob expansion, the GNU `stat -f` fallback trap, `xargs` without `-r` double-counting one failure, Phase 7's silent success, `boot_case()`'s unreachable branch, `test-parsers.sh`'s divergent fixture list, a stale "only remaining phase" comment in `verify-on-host.sh`, and three drift-prone `IT_SOURCE_ONLY` comments now cross-referenced to each other.
- **The eleventh, closed as recorded rather than in code.** Spec §6.11 (report-hygiene nits in increment 4's task reports) has nothing to change in code — those reports are historical artifacts in `.superpowers/sdd/2026-08-11-execution-layers-and-portability/`, already written and already reviewed, and editing them now would falsify the record rather than correct it. Noted here so the "none dropped" rule has a visible resolution for all eleven parked items, not ten and a silence.

### Fixed

- **The nightly `packages` job could not fail, and never had.** `verify-on-host.sh` recorded a failed phase by *printing* it: Phase 1 printed `PHASE 1 exit: N`, Phase 2 printed `BUILD FAILED`, Phase 3 set a variable it used only to decide whether to keep the image, Phase 4 printed `PHASE 4 exit: N`, and the script's last statement was a `printf`. So `PHASES="1 2 3" bash ./verify-on-host.sh` — the whole of the nightly packages job in both repos — exited 0 whatever happened, and every green night since increment 1 wired it in proved only that the runner could reach the checkout. The root cause is a conversion that was never made: the script was born (`08ea799`) as a human-read **diagnostic**, something you run, read and paste back, and was later reused as a **gate**. A report says what it saw; a gate has to be able to say no. Phases now record into a failure ledger, still run independently (one broken phase must not hide the state of the other three), and the script prints a `RESULT:` verdict naming each failed phase and exits 1. Pinned by `tests/test-verify-exit-code.sh`, whose last assertion strips the verdict block back out and requires the same failing run to exit 0 again — without that, the file would have passed against the broken original.
  - **Two dead checks found in the same pass, both the same shape.** Phase 2's tool loop printed `MISSING` and returned 0, so an image that built successfully but produced none of `psql`/`mysql`/`mongosh`/`convert`/`wkhtmltopdf`/`gcc` completed the phase quietly. And both phases tested the wrong process's status: `if out="$("$c" --version 2>&1 | head -1)"` reports **`head`'s** exit code, and `head` succeeds on the empty output of a binary that just died — so Phase 3's `PRESENT BUT FAILED TO RUN` branch, written specifically to catch a `bundle` killed by an rvm-rewritten `#!/usr/bin/env ruby_executable_hooks` shebang, was unreachable. Both now capture first and `head` afterwards, and Phase 2 distinguishes absent from present-but-broken rather than calling both `MISSING` — the two send you to completely different places. `bundler` is reported but not required — a caution that turned out to rest on a wrong premise, corrected here rather than left standing: `link-default-ruby.sh` has linked `ruby`/`gem`/`bundle`/`bundler`/`rake`/`irb`/`erb` since the day it was written (`aad8ab2`), all **seven**, so `bundler` was always part of the contract. The five-name list propagated from `AGENTS.md` into this entry and from there into increment 3's spec and plan before a case that actually asserts the property (`740-ruby-bootstraps-and-resolves`) counted them against the script.
  - **Phase 3's "aborting phase 3" did not abort.** When `rvm_volume_ensure` produced no volume name the script printed that line and fell through to `docker run -v :/home/<user>/.rvm`, which docker rejects — so the phase died several steps later for a reason unrelated to the one just printed. The remainder of the body is now guarded.

- **`sync-to-projects.sh` deleted every provisioned project's `runme.sh`.** `migrate_launcher_naming()` removed any `runme.sh` that lacked an `export IMAGE_NAME=` marker, treating the absence as proof of a stale pre-migration "engine" file. But the *current* thin `runme.sh` carries no such marker either — only the retired "fat launcher" era did — so the discriminator could no longer tell "current and correct" apart from "genuinely stale", and every sync silently deleted the project's real launcher. The delete/rename steps are removed outright rather than narrowed: the migration window they served has long closed, and `sync_project` now only repoints a stale `./runme.sh` self-call to `./sandbox.sh` in place. A project still on the genuinely old two-file layout (`runme.sh` = engine plus `<project>-container.sh` = launcher) is now left untouched rather than half-migrated; re-run `project-init.sh` for those.
- **`migrate-runme.sh` could not complete a single run.** It sourced `project-init.sh` to reuse an `emit_launcher()` that had never existed, on the stated assumption of a `BASH_SOURCE` guard that also did not exist. With empty stdin — its documented non-interactive use case — `project-init.sh`'s first `read -r -p` returned non-zero on EOF and `set -euo pipefail` killed the process at the `source` line: **exit 1, no output at all**, and because the `source` preceded argument parsing, `--dry-run` could not prevent it. With non-empty stdin the full interactive wizard ran as a side effect, rsyncing files and appending to `projects.conf` for whatever path happened to be on stdin. `emit_launcher()` is now a real function in `project-init.sh` (one launcher template, two callers, no drift), `valid_group_name()` moved alongside it, and a sourcing guard sits after the globals a caller needs and before the first prompt. Pinned by `tests/test-migrate-runme.sh`, which fails 11 assertions against the pre-fix code.
- **Backups could clobber each other.** `project-init.sh`'s `sandbox.local.env.pre-init` and `migrate-runme.sh`'s `*.pre-migrate` both used a fixed filename and a plain `cp`, so a second re-init overwrote the first backup and the original hand-edited `EXTRA_MOUNTS`/`REPOS` became unrecoverable, with no warning printed either time. Both now fall back to a timestamped name when a backup already exists, and the `.gitignore` patterns cover the timestamped and `*.pre-migrate` forms.

- **The blocked-traffic capture had never recorded a single IPv4 packet.** `capture-blocked-traffic.sh` read tshark's output with `IFS=$'\t'`. Tab is IFS *whitespace*, so bash collapses runs of it and strips leading/trailing separators; `ipv6.dst` is always empty for an IPv4 packet, so `"IP\t\tPORT\t"` parsed as `dst4=IP`, `dst6=PORT`, `tcp_port=""`, and the next line's `[[ -z "$dst" || -z "$port" ]] && continue` discarded **every** packet. The DNS-map builder had the same defect, which also made self-healing unreliable. Both parse sites now use `tshark -E "separator=|"` with a matching `IFS='|'`, which preserves empty fields. This is the *second* bug in this file: fixing the earlier `grep|grep` startup death let the daemon reach `init_output_files`, so it started, announced itself, and created all three output files — while silently recording nothing. Any check based on those files existing reported it healthy.
- **A baked npm prefix broke `nvm use`.** `/etc/skel/.npmrc` carried `prefix=${HOME}/.ai-tools/npm`, and nvm's `nvm_die_on_prefix` check **fails** `nvm use <version>` outright rather than merely warning, which broke the multi-version `node=22,20` workflow `sandbox.conf` advertises. `agent-tools-reconcile.sh` now passes `--prefix` per invocation (nvm inspects `.npmrc`/`$PREFIX`/`$NPM_CONFIG_PREFIX`, never a command's own flags), and a baked `npm-agent-tools` shell function preserves the `npm update -g` self-update workflow.
- **Discovery mode announced nothing.** It is the only mode combining unrestricted egress with a pcap that persists on the host after the container exits, and it was the only mode without a startup banner. It now states both facts plainly, and a test asserts all three modes announce themselves.
- **Removed three dead allowlist domains** — `cdn.azureedge.net`, `dist.sdkman.io`, `download.sdkman.io`. All NXDOMAIN: historical delivery paths that moved to GitHub releases, which is already allowlisted. `refresh-ipset-allowlist.sh` resolved them at every container start, warned, and admitted nothing.
- **rvm's prebuilt-binary mirrors were blocked** — all THREE of them, though the first fix only caught two. rvm HEAD-probes every mirror in its `config/db` on every `rvm install`, whichever Ruby you asked for: `rvm-io.global.ssl.fastly.net` (both `-` and `_` spellings — identical addresses, but self-healing matches by **name**), `rubies.travis-ci.org`, and `repo1.maven.org` under `maven2/org/jruby/jruby-dist`. The last is Maven Central, because that is where JRuby is published, and rvm asks it for CRuby too — installing 3.4.5 issues a HEAD for `…/jruby-dist/ruby-3.4.5.tar.bz2`, which cannot exist. Blocking them was never fatal (rvm compiles from source instead) but each cost a 5-second stall per address and left a permanent `blocked-domains.txt` entry that read like a misconfiguration. `repo1.maven.org` is listed in **both** `rvm.txt` and `openjdk.txt`: the latter is only assembled when a JVM key is set, so a Ruby-only image would never get it from there — which is the configuration it was found in.
  - **How the third one hid.** The first pass through `config/db` grepped for `fastly|travis|binary`, which matched the two mirrors whose hostnames contain those words and silently skipped `rvm_remote_server_url1=https://repo1.maven.org`, whose hostname contains none of them. The grep pattern chose the answer. Rediscovering it took two verification rounds, three intermediate PRs and a live `/proc/net/tcp` probe that caught the `curl` mid-flight — after a filesystem grep had pointed at pyenv's jython definitions, which turned out to be an unrelated file that merely mentions the same host. The comment in `rvm.txt` now says to grep the field name `rvm_remote_server` and read every hit.

- **A hard-blocked destination could not be checked.** `verify-on-host.sh` reported bare domain names under "add these to the allowlist", and the name comes from a reverse lookup through the sniffed DNS map — IP → first-seen name — so a CDN address shared by several zones can be labelled with a domain nothing ever contacted. One run reported `repo1.maven.org` blocked inside a Ruby-only container with no JVM component enabled, and the claim was neither confirmable nor refutable. The report now prints the destination IP, port, hit count and first timestamp from `blocked.log` beside each name, states that the name (not the address) is the inferred part, and the phase keeps `blocked.log` in `~/.cache/ai-containers-verify/last-blocked/` on **success** as well as failure — its own cleanup used to delete the only record of what the firewall dropped.
  - **Follow-up: the report now dumps the container's own lookup tables too.** Naming the address was still not enough to close `repo1.maven.org` — it reproduced identically in a second repo, on a container with every JVM key empty, so no SDKMAN, no `maven`, and no `openjdk.txt` in its allowlist. Two questions decide such a case and neither could be answered after the fact, because both tables die with the container: whether the name is allowlisted in **this** image (`/tmp/allowlist-domains.txt`), and which names the container actually resolved to the dropped address (the DNS map in the root-only `/run/agent-blocked-internal/`). Phase 3 now reads both over `docker exec` while the container is still up, prints the allowlist verdict and every name mapped to each dropped IP, and lists every name the container resolved during the run. One `PHASES=3` run now says what asked for the address instead of only where it went.

- **`verify-on-host.sh` reported `Phase 3 FAILED` for runs that passed.** "Keep the artifacts" and "the phase failed" shared one variable: the failure path set `KEEP_RUBY_IMAGE=1`, and the cleanup block read that same variable as the verdict. So setting `KEEP_RUBY_IMAGE=1` to probe a *healthy* image printed `Phase 3 FAILED — kept for re-probing` directly beneath a log showing Ruby installed, every binary resolving through a non-login shell, and the second run reusing the volume with no recompile. A verifier that reports the opposite of what it just measured is worse than one that reports nothing — it is "green because we did not look" inverted, and it teaches you to distrust the line that matters. The two reasons are now separate variables, the banner is chosen by the failure flag alone, a kept-but-passing run says so and names `KEEP_RUBY_IMAGE` as the reason, and the variable is documented as a supported input. Pinned by `tests/test-verify-on-host-keep.sh`, which fails three assertions against the pre-fix code.

### Documentation

- **Corrected the discovery-mode `NET_RAW` claim.** `AGENTS.md` and `entrypoint.sh` stated that discovery keeps `NET_RAW` so the sandbox user can run tcpdump. It never did: `capsh --user=` setuids from root, and the kernel clears the permitted and effective capability sets on that transition unless `PR_SET_KEEPCAPS` is set (`capsh --keep=1`, which is not used). So `--drop=cap_net_admin` and `--drop=cap_net_admin,cap_net_raw` are equivalent. Fixed the documentation rather than the code: the pcap daemon starts as root *before* the exec and needs nothing from the agent shell, so granting the agent raw-socket access to make a comment true would widen its capability surface for a convenience nobody has asked for.

### Added

- **A runtime integration test suite** (`tests/integration/`), 16 cases covering all three network modes, the blocked-traffic capture tier, self-healing, capability drops, and allowlist delivery. Cases assert **effect, not configuration** — they observe from outside the container whether the packet arrived, the file exists, the log line is present. `tests/test-entrypoint-wiring.sh` asserts the capture daemon is *wired into* `entrypoint.sh`, and it passed every day of a months-long outage, because the wiring was correct and the daemon died after being started.
  - Cases declare `tags:` and `requires:` in header comments; `tests/integration/run.sh` detects capabilities and selects. **Selection and skipping are reported as separate counts**, and `--require <tag>` makes a skip inside the selected set fatal — a case that cannot run is never counted as a pass. A run that selects *nothing* fails outright.
  - Every security case has been **demonstrated failing** against a known-bad configuration, including against the two real pre-fix daemons, which are kept as fixtures in `tests/integration/fixtures/` and must not be repaired or consolidated.
  - CI runs the `fast` tier on every PR and the whole corpus nightly, so a case excluded on cost is still a case that runs. The nightly also checks that every domain in `allowlist-domains.d/` still resolves.
- **Integration suite, increment 2** — eleven cases covering **mounts, container groups and volume lifecycle**, the domains increment 1 deferred. They test the launcher, not just the image: `launcher_up` drives **the real `sandbox.sh`**, because every mount decision lives there and a harness that recomposed those `-v` flags would be testing the recomposition. The hermetic fake-`docker` tests stay — they assert the argument string, which is the right check for "did the launcher decide `:ro`" and no check at all for "is it read-only in the container the agent gets".
  - `400` a `:ro` repo refuses the agent's writes while its `:rw` sibling accepts them, on **both** backends (bind, as Linux `auto` resolves; volume, as macOS always does). `410` the agent shell starts in the selected workdir and can write there — including the bare `/workspace` umbrella, which belongs to root until `chown_workspace_root` fixes it. `420` a `/workspace` name collision is refused **before any container starts**. `440` `PREVIEW_PORTS` actually publishes.
  - `430` closes a real gap left by increment 1: every capture case so far read its evidence with `docker exec`, **inside** the container, so all of them stay green when the host bind mount is wrong and the operator's `.agent-blocked/` is empty. That is the motivating incident one layer out — the record exists, nobody can see it. `430` only reads the host filesystem.
  - `500` one group's agent credentials are invisible from another group's container, asserted in both directions with a marker per group, because "B cannot see A's token" is also true when nothing is mounted at all. `510` what the agent writes to `~/.claude` survives into the group directory on the host, owned by the invoking user.
  - `600` a `:rwcopy` write stays in the per-workspace working copy and never reaches the shared base volume. `610`/`620` `group.sh rm` removes directory **and** volume and refuses while a container holds it; `gc` collects the orphan and leaves live groups and repo volumes alone. `630` the group's rvm home is a named volume the agent can write to (`chown_rvm_root`).
  - **`tests/integration/docker-shim.sh`** makes this possible without a test-only code path in a security-relevant launcher: a pass-through `docker` on `PATH` that rewrites the launcher's `-it` to `-d -i` and adds a `--name`/`--label`. `sandbox.sh:768` is the only `docker run -it` a launcher run can reach, and `tests/test-integration-shim.sh` pins that premise by file:line. `launcher` is a **probed** capability, so a machine that cannot drive the shim SKIPs those cases by name instead of failing them as if mounts were broken.
  - **`tests/integration/mutations/` + `mutate.sh`** turn the authoring rule — *not accepted until demonstrated failing against the known-bad configuration* — from prose into a mechanism. Increment 2's known-bad configurations live in production files, so they are patches, one per case, applied and reverted by `mutate.sh`. Patches rather than `sed`: a patch that no longer applies is a loud failure, while a stale `sed` matches nothing and reports success. `tests/test-mutations.sh` enforces both directions — every patch still applies, **and** every `mounts`/`groups`/`volumes` case has one, so a case added without a mutation fails at review time rather than sitting green forever.
- **Integration suite, increment 3** — seven cases covering the **`packages` tier**: the agent-tier tool installs, the native package builds, and the Ruby/rvm bootstrap that `verify-on-host.sh` used to check as Phases 1-3. Those phases are now **deleted**, not kept alongside: two implementations of one property drift, and the one that is not in CI is the one that rots. The corpus now runs the identical checks on Linux CI and on a macOS + Colima workstation, from the same case files.
  - The tier needs images that actually have those components on, so `run.sh` gained **image variants** — `agents` (the six agent-tier keys, plus `node=22,20`) and `native` (`db-clients`, `imagemagick`, `wkhtmltopdf`, `ruby`, so `KEEP_BUILD_TOOLCHAIN` is kept). The split is the one the **Dockerfile itself** makes: an image that strips `build-essential` versus one that keeps it. A case picks its variant with an `# image:` header; the runner builds each selected variant once, runs its cases, and reclaims it before the next, so peak disk is one image rather than three.
  - `700` every enabled agent-tier tool resolves and runs in a **non-interactive, non-login** shell — the shape `link-agent-tools.sh` exists for, and the one a `docker exec -T … bash -c` from CI actually uses. `710` a second container in the same group **reuses** the group-mounted `~/.ai-tools` instead of reinstalling (asserted on the binary's mtime, not on a log line). `720` `nvm use 20` and `nvm use 22` both succeed, which a baked npm `prefix` would fail outright — the defect that shipped.
  - `730` `psql`/`mysql`/`mongosh`/`convert`/`wkhtmltopdf`/`gcc` all run on the `native` image. `740` rvm bootstraps into a cold group volume and all **seven** linked binaries resolve non-interactively. `750` with two versions configured, both install and a project's `.ruby-version` selects the non-default one. `760` a second launch in the same group does **not** recompile — the rvm named volume, the fix for the macOS virtiofs `tar` failure, verified by effect.
  - Each of the seven has been **demonstrated failing** against a patch in `tests/integration/mutations/` that restores the real defect it guards, and each failure was compared against a prediction written *before* the run — looking for red is not the same as checking that the right thing went red. For 710/720/730/750/760 the case's unaffected assertions still passed, which is what separates a targeted demonstration from a case that merely falls over. For 700 and 740 there were no unaffected assertions to survive: their patches remove `link-agent-tools.sh`'s and `link-default-ruby.sh`'s symlinks, and every assertion those cases make goes through exactly that provider — so a wholesale failure *is* the targeted result, not a sloppy one. Two of the seven needed isolating dispatches after one mutation was found to mask another through a shared readiness gate.
  - `verify-on-host.sh` is now Phase 0 (an environment banner) plus Phase 4 (the corpus). Its `PHASES` input is validated against the phases it actually has, so a stale `PHASES="1 2 3"` is a recorded failure rather than a silent no-op that exits 0 having verified nothing.
- **Integration suite, increment 3 — follow-up: the fourteen parked minors.** Every finding the increment-3 reviews deferred, cleared in one pass. The two that were more than hygiene:
  - **Case `730`'s `gcc` assertion could not fail for the reason it was written for.** Its header claimed that if the Dockerfile ever stripped the build toolchain despite `KEEP_BUILD_TOOLCHAIN=1`, "nothing else in this corpus would notice" — and the corpus did not notice either. Measured, not argued: a mutation making the restore layer unreachable while `build.sh` still passes the flag left the case passing all six assertions. `gcc` survives `apt-get purge --auto-remove build-essential` on its own, because build-essential is a metapackage and `--auto-remove` keeps what other packages still need. The discriminating fingerprint is `libyaml-dev`, which appears exactly once in the Dockerfile — in that restore layer — so `/usr/include/yaml.h` is present if and only if it ran; it is also the header rvm needs to build psych, which is why a stripped toolchain really surfaces as a Ruby bootstrap failure rather than a missing compiler. The case now asserts it, and the mutation's header keeps the record of the attempt that did not demonstrate rather than quietly presenting the second one as the first.
  - **`assert_runs`'s "present but FAILED TO RUN" branch has now fired against a real rvm binstub.** The new `745-ruby-hooks-not-exposed` mutation removes `link-default-ruby.sh`'s `ruby_executable_hooks` exposure and its wrapper fallback — the state the file shipped in before those blocks were added — and case `740` reports `bundle` and `bundler` present-but-not-running while `ruby`/`gem`/`rake`/`irb`/`erb` still pass. That branch had hermetic vector coverage but no proof a container could produce the state, and its predecessor in `verify-on-host.sh` was unreachable for its whole existence.
  - Two mutation **ids** renamed to stop naming defects their patches do not create (`730-toolchain-stripped` → `730-db-clients-not-space-split`, `740-rvm-bind-mount-restored` → `740-default-ruby-not-linked`); the `# what:` headers were always accurate, only the filenames lied, and nothing enforced them.
  - `run.sh`'s `IT_SOURCE_ONLY` guard now refuses when the script is **executed** rather than sourced, instead of falling through `return` into a real image build. `mutate.sh`'s mid-batch rollback reports a failed reversal instead of swallowing it, names what it undid, and leaves `.applied` describing the tree; `revert` clears a state file whose patch is already absent rather than failing and blocking the next `apply` — a branch switch between demonstrations is ordinary, and this had already cost two wasted CI dispatches. The forensics report recognises IPv6 literals as addresses, and its blocked-ips merge no longer fabricates its target from a zero-byte source.
  - Declined, with the reasoning recorded in the code: `detect_caps`' real `curl https://example.com`. A cheaper probe either answers a narrower question than the capability claims or risks a false negative that `--require packages` turns into a red nightly blaming the wrong thing. A slow honest probe beats a fast one that cannot fail.
- **`tests/test-exec-bits.sh`** — guards the executable bit on the scripts that are *run as programs*, which is the fifth-plus recurrence of this defect here. The existing guard covered only `tests/integration/fixtures/`; the two classes that actually broke did not. A workflow step running `./tests/run-all.sh` with no interpreter dies with exit 126 the moment that file is `100644` (this shipped, and needed its own PR), and a `COPY` into `/usr/local/bin/` whose `chmod +x` was forgotten yields a container that starts normally and silently never refreshes the ipset or captures blocked traffic. Both sets are **derived** — from the workflow files and from the Dockerfile — so a new step or a new `COPY` is covered the day it is written; a hardcoded list would go stale exactly when it mattered. Working-tree mode and git index mode are checked separately, because `git update-index --chmod=+x` flips one and a later `git add` silently undoes it. Demonstrated failing against all three mutations.

### Breaking

- **BREAKING: The six agent-tier tools (Copilot CLI, Claude Code, Codex CLI, Gemini CLI, `graphify`, `vale`) moved from baked, unpinned build-time installs to a per-user `~/.ai-tools` installed at container runtime, and the periodic agent-refresh mechanism is removed.** Nothing agent-tier is baked into the image anymore — only scaffolding (an npm prefix, and `PATH`/`uv` env in `/etc/profile.d/ai-tools.sh`) ships in the build. At container start, `agent-tools-reconcile.sh` (sandbox user, `flock`-guarded against concurrent same-group starts) installs whichever enabled tool (`AI_RUNTIME_TOOLS`, derived from the existing `sandbox.conf` agent/`graphify`/`vale` keys) is missing from the group-mounted `~/.ai-tools` — **install-if-missing only**; keeping a tool current afterwards is that tool's own job (its own auto-updater, `npm update -g`, `uv tool upgrade`, …), which now works because the install lives in a user-writable directory instead of a root-owned image layer. `link-agent-tools.sh` then symlinks each installed binary onto `/usr/local/bin` (root, after the reconcile) so non-interactive, non-login shells resolve them too. Because the tool home is group-mounted like the agent dotfile dirs, an install is shared by every project using that group and persists across container restarts and rebuilds. This retires the entire `AGENTS_CACHE_BUST` build-arg / `.agents-cache-bust` persistence mechanism and the `AGENT_REBUILD_MAX_AGE_HOURS`/`AGENT_REBUILD_ACK`-driven staleness prompt in `sandbox.sh` — there is no longer a periodic "image is N hours old, refresh the agents?" rebuild step, and no build-arg to bust. **Kiro CLI** and every `tools.d`-described tool (`dtctl`, `dtmgd`, `acli`) are unaffected: they remain baked into the image at build time and refresh the same way any other baked component does — `./build.sh --no-cache`, or by pinning an exact version where the tool supports it (`dtctl=x.y.z`/`dtmgd=x.y.z`).

- **BREAKING: Ruby moved from a baked, single-version system rvm to a per-user `~/.rvm` installed at container runtime, and `rails=` is removed.** `ruby=` now accepts a **comma-separated list** of versions (e.g. `ruby=3.3.6,3.4.5`), exactly like `node`/`python`/`openjdk` — handy for migrating a project between Ruby versions. rvm itself, every configured Ruby version, and installed gems now live in the container-group-mounted `~/.rvm` (one more entry in the group home-dir mount list, alongside `~/.claude`/`~/.codex`/`~/.gemini`) instead of being baked into the image at build time. An additive reconcile at container start (`rvm-reconcile.sh`, run as the sandbox user, `flock`-guarded against concurrent same-group starts) installs any configured-but-missing version: the first start after adding a version compiles it from source (can take a few minutes), every later start is instant, and nothing is ever removed, so rubies and gems persist per group and accumulate across runs. `restricted` mode allowlists the Ruby-source hosts this needs (`cache.ruby-lang.org`, `www.ruby-lang.org`, alongside the existing RubyGems hosts). The `rails` key is removed entirely — Rails is an ordinary per-project gem installed with `bundle`/`gem install`, and never needed its own build-time key. `sandbox.conf` schema bumps to **v4**; the new `migrations/004-drop-rails.sh` hook strips a synced project's old `rails` line automatically (idempotent, comments/other keys untouched) — see [sandbox.conf schema versioning](#sandboxconf-schema-versioning). After the reconcile, the entrypoint (as root) symlinks the default Ruby's `ruby`/`gem`/`bundle`/`bundler`/`rake`/`irb`/`erb` onto `/usr/local/bin` (`link-default-ruby.sh`) so they resolve in **non-interactive, non-login** shells too — e.g. `docker exec -T <container> bash -c "bin/rails runner …"`, which otherwise got `command not found`; these expose the **default** Ruby only, and per-project gemset selection still comes from a project's `.ruby-version` via a login shell. If a requested version fails to install (every attempt, including the `rvm get stable` retry), reconcile now logs a clear `FAILED: ruby-<version>` line and sets the default to the first version that actually installed, rather than pointing it at a missing one.

- **BREAKING: `runme.sh` renamed, and the per-project launcher reclaims the name.** The run-the-container engine is now **`sandbox.sh`** (same CLI: `restricted` / `discovery`). The generated per-project launcher, previously `<project>-container.sh`, is now **`runme.sh`** — a single, stable entry point across every project. Running `./sync-to-projects.sh` **auto-migrates** existing projects: it removes the old-engine `runme.sh`, renames `<project>-container.sh` to `runme.sh`, and repoints its internal call to `./sandbox.sh` (idempotent). If you invoke the engine directly, use `./sandbox.sh`. Update any aliases, CI, or scripts that referenced `<project>-container.sh` or the old top-level `runme.sh`.

- **`VAULT_PATH` now mounts at `/workspace/vault` (was `/workspace/obsidian`)** and is re-exported as `VAULT_PATH=/workspace/vault` inside the container, consistent with `SPECS_PATH → /workspace/specs` and `DOCS_PATH → /workspace/docs`. The collision-guard name changed `obsidian → vault`. Runtime-safe for workflows that read `$VAULT_PATH` (they resolve the new value); update anything that hard-coded the literal `/workspace/obsidian`.

- **`install-dt-tools.sh` is renamed to `install-tools.sh`, and its `DTCTL_VERSION`/`DTMGD_VERSION` build args are removed in favor of a single `TOOL_VERSIONS` build arg.** `dtctl` and `dtmgd` are now driven by the generic `tools.d/` descriptor mechanism (see the **Added** entry below) instead of tool-specific Dockerfile code. The `sandbox.conf` grammar is unchanged (`dtctl=ON|x.y.z|OFF`, `dtmgd=ON|x.y.z|OFF`) — only the internal build-arg plumbing moved. This only affects a direct `docker build` invocation that passed `--build-arg DTCTL_VERSION=...`/`--build-arg DTMGD_VERSION=...` by hand, bypassing `build.sh`; normal `./build.sh` usage is unaffected. Update any such invocation to pass `--build-arg TOOL_VERSIONS="dtctl=0.25.0;dtmgd=0.0.23"` instead (semicolon-separated `name=version` pairs; `version` may also be `latest`).

### Added

- **New `open` network mode.** `./sandbox.sh open [primary]` runs with unrestricted egress and **no** capture — no firewall, no allowlist, no traffic logging — dropping both `NET_ADMIN` and `NET_RAW` from the agent shell. Equivalent to the historical `DISCOVERY_CAPTURE_ENABLED=0 ./sandbox.sh discovery`, but as an explicit, honestly named mode instead of a flag buried on `discovery`.

- **Project env-file injection: `container.env` / `SANDBOX_ENV_FILE`.** `sandbox.sh` now injects `<project>/.ai-containers/container.env` (or an explicit `SANDBOX_ENV_FILE` override) into the running container via `docker run --env-file`, for non-secret in-container **application** env (e.g. `DB_HOST`, `REDIS_URL`) — not a place for credentials. A missing explicit `SANDBOX_ENV_FILE` warns and is skipped rather than failing the run; the default `container.env` is silently skipped if absent.

- **`imagemagick=ON` and `wkhtmltopdf=ON` toggles.** Two new independent `sandbox.conf` flags. `imagemagick` installs the `imagemagick` apt package (`mini_magick`/`image_processing`/`carrierwave`). `wkhtmltopdf` installs the Qt/X11/font runtime libraries the `wkhtmltopdf` binary links against (so a gem-vendored binary, e.g. `wkhtmltopdf-binary`, can run) **and** the official standalone `wkhtmltox` binary from the `wkhtmltopdf/packaging` GitHub releases — no conflict between the two. Both off by default.

- **Database client tools: `db-clients=pg,mysql,mongo`.** New comma-separated `sandbox.conf` key installing **client-side** shells and dev libraries only — never a database server — for any subset of `pg` (`libpq-dev` + `postgresql-client`), `mysql` (`default-libmysqlclient-dev` + `default-mysql-client`), and `mongo` (`mongosh`, from MongoDB's own apt repository). Language-agnostic: serves Ruby's `pg`/`mysql2`, Python's `psycopg2`/`mysqlclient`, Node's `pg`, and similar drivers in any language. Selecting `mongo` adds `repo.mongodb.org` to the generated domain allowlist automatically. Setting `ruby=` to any version, or `db-clients=` to a non-empty value, makes `build.sh` set `KEEP_BUILD_TOOLCHAIN=1`, so the Dockerfile keeps `build-essential`/`libyaml-dev`/`zlib1g-dev`/`libssl-dev` (normally stripped after build) so native extensions can still compile **at container runtime**.

- **The official Atlassian CLI (`acli`) can now be installed: `acli=ON`.** Closes the gap where the sandbox had no Jira/Confluence path at all. Off by default. Two deliberate differences from the other `tools.d` tools, documented next to the key: the grammar is `ON | OFF` with **no version pinning** (Atlassian publishes every package behind a `latest` URL — a versioned path returns 403 — and supports each release for six months, so `acli --version` is how you check what you got; the existing 72-hour agent refresh re-fetches it), and **no `GITHUB_TOKEN` is involved** since the download is vendor-hosted. `acli` keeps its profiles *and* credentials in `~/.config/acli`, which the descriptor group-scopes, and the binary is static with no OS keyring dependency — verified by installing it in a container — so `echo "$TOKEN" | acli jira auth login --email … --site … --token` once per container group persists for every later container in that group. Endpoints arrive via `allowlist_fragment=atlassian` (new `allowlist-domains.d/atlassian.txt` with `api.`/`auth.atlassian.com` plus `acli.atlassian.com` for re-downloading the CLI itself, and `allowlist-proxy-domains.d/atlassian.txt` with `*.atlassian.net` for the per-organisation site host). The binary embeds a Segment analytics client (`https://api.segment.io`, no opt-out flag in 1.3.22); that host is deliberately **not** allowlisted, so telemetry fails closed in a `restricted` container.

- **New `tools.d` install mode: `install=url`** for a tool published outside GitHub. `url=` accepts `${OS}`, `${ARCH}` and `${VERSION}` placeholders; a `.tar.gz`/`.tgz` is unpacked and `binary=` is located **anywhere inside** the archive, because vendors commonly nest it in a version-named directory (`acli_1.3.22-stable_linux_arm64/acli`), while any other URL is treated as the binary itself. No GitHub API, no token, no release to resolve. Failures stay non-fatal and are all checked: an empty `url=`, a failed or empty download, an unpackable archive, an archive with no matching binary, and an unwritable install directory each warn and skip rather than reporting success. `${OS}`/`${ARCH}`/`${VERSION}` expansion is now shared with `repo_path=`, and accepts the **braced** forms only — an unbraced `$OS` is a plain substring match that also fires inside `$OSNAME`. Two further guards came out of review: a `.tar.gz` URL carrying a `?query`/`#fragment` is still recognised as an archive (matching the whole URL would have installed the tarball itself and reported success), and an archive holding two files with the target `binary=` name is refused instead of picking one by unspecified `find` order. A pinned version whose `url=` has no `${VERSION}` placeholder now prints a NOTE rather than silently installing whatever the URL serves.

- **`tools.d/` gains a second install mode for vendored binaries, and `config_dir=` accepts several paths.** `install=repo-file` (vs the default `release`) fetches a **prebuilt binary committed in the repo** at `repo_path=` — GitHub's contents API with `Accept: application/vnd.github.raw`, written straight to `/usr/local/bin` with no archive to unpack — for tools whose build artifacts are vendored into a git repo instead of published as releases. `repo_path` may contain `${ARCH}` (expanded to `amd64`/`arm64`), and `ref=` pins a branch/tag/commit with the `sandbox.conf` value taking precedence, so such a tool's key grammar is `ON | <git-ref> | OFF`. `private=yes`, the non-fatal skip on failure and the preflight token warning all apply unchanged, and because the tools layer sits after the `AGENTS_CACHE_BUST` marker, the existing 72-hour agent refresh re-fetches an unpinned vendored tool as well. Separately, `config_dir=` now accepts **several space-separated paths** for a tool that splits its state across directories (e.g. profile in one, credentials in another); every listed path is group-scoped, seeded once from `$HOME`, and mounted. `install-tools.sh`'s install directory is now overridable via `TOOLS_BIN_DIR` so both fetch modes are unit-testable. The fetch is defensive by design: the download goes to a `mktemp` file (not a guessable `/tmp` name that a pre-planted symlink could redirect), a JSON response is rejected rather than installed (GitHub answers a *directory* path with HTTP 200 and a JSON listing, which `curl -f` cannot distinguish from a file), and `mv`/`chmod` are checked so an unwritable install directory warns instead of printing "Installed". The multi-path `config_dir` is split with `read -ra` rather than an unquoted expansion, since bare word-splitting also globs — a descriptor containing a metacharacter would otherwise expand against the launch directory.

- **`sandbox.conf` is reconciled per-project on sync, via a schema-version marker and key-aware migrations.** A `# schema-version: N` comment marker (invisible to the parser) now lives in `sandbox.conf`; `sync-to-projects.sh` reconciles each project's hand-owned copy on every sync instead of only warning: it runs pending `migrations/NNN-*.sh` hooks, additively appends any new upstream keys under a dated banner (never touching a key the project already set), and ensures the marker — backfilling pre-existing projects with no one-time bootstrap. A migration hook is added only for a rare semantic change (rename / split / removal); plain new keys need neither a hook nor a bump. New authoring/CI helpers `bump-sandbox-version.sh` (scaffold the next idempotent key-only hook + bump the marker) and `check-sandbox-version.sh --check` (fail CI on a key removed/renamed without a matching hook and bump; additions pass silently) support the workflow. `check_config()` now exits with a clear error on a duplicate `key=` line, so a bad manual edit or interrupted reconcile is caught immediately instead of silently taking the first match.

- **`DOCS_PATH` mounts a product-documentation repo read-only at `/workspace/docs`.** Set `DOCS_PATH` to a host docs repo (e.g. `dynatrace-docs`) and `runme.sh` bind-mounts it **read-only** at `/workspace/docs` and re-exports `DOCS_PATH=/workspace/docs`, so grounding workflows (idea / VI / release-notes) resolve existing documentation at a stable path they cannot modify. To edit docs, mount the repo as the working dir instead. The `qmd=OFF` startup warning is now consolidated into one message naming all mounted markdown corpora (vault / specs / docs), replacing the vault-only warning. `DOCS_PATH` and `SPECS_PATH` also accept `@<name>` to mount a registered repo volume at `/workspace/<name>`; `DOCS_PATH` additionally accepts a `:ro`/`:rw` suffix (default `:ro`). When the docs repo is the working directory, `DOCS_PATH` re-points to that writable mount automatically. This re-introduces the previously removed `DOCS_PATH`, now under the `/workspace` umbrella, read-only by default, with env re-export and a name-collision guard.

- **`SPECS_PATH` mounts a specs/design/plans repo at `/workspace/specs`.** Set `SPECS_PATH` to a host directory and `runme.sh` bind-mounts it read-write at `/workspace/specs` and re-exports `SPECS_PATH=/workspace/specs` inside the container, mirroring `VAULT_PATH`. Spec-driven agent workflows (e.g. the dev-workflows plugin) resolve specifications at a stable path regardless of the host location. Export it in your host shell profile to make it the per-container default. This re-introduces the previously removed `SPECS_PATH`, now correctly placed under the `/workspace` umbrella with env re-export and a name-collision guard.

- **`qmd`'s search index persists across container restarts.** When `qmd=ON`, its cache (`~/.cache/qmd`, holding `index.sqlite`) is now group-scoped and mounted at the sandbox user's `~/.cache/qmd`, the same way agent dotfile dirs already are. Previously every container start reindexed `/workspace/vault`, `/workspace/specs`, and `/workspace/docs` from scratch; now a warm index carries over. Since a container group is reused across projects while `VAULT_PATH`/`SPECS_PATH`/`DOCS_PATH` can point at different host content each run, entries keyed by a reused in-container path (e.g. `/workspace/docs`) can go stale until qmd reindexes them — mount `DOCS_PATH`/`SPECS_PATH` via `@name` to give each source a distinct path (e.g. `/workspace/docs2`) and avoid the collision.

- **Generic `tools.d/` descriptor mechanism for external CLI tools.** Each tool the image can install (currently `dtctl`, `dtmgd`) is now described by one `tools.d/<name>.conf` file — `repo=`, `binary=`, `private=yes|no`, `config_dir=`, `allowlist_fragment=`, `skills=yes|no`, `skills_crossclient=` — parsed by the new shared `tools-lib.sh`. `build.sh` auto-discovers active descriptors, folds every enabled tool's `sandbox.conf` version into the single `TOOL_VERSIONS` build arg, and includes each tool's `allowlist_fragment` automatically (both `dtctl` and `dtmgd` share the existing `dynatrace` fragment). Adding a new tool no longer touches `build.sh`, the Dockerfile, or the allowlist-generation logic — only a new `.conf` file. The descriptor format supports private-repo tools (`private=yes`, requiring `GITHUB_TOKEN`) though this repo ships none; `build.sh` prints a non-fatal preflight warning if a private tool is enabled with no token set.

- **Automatic Agent Skill installation.** Tools whose descriptor sets `skills=yes` (both `dtctl` and `dtmgd` do) have their Agent Skill installed for every enabled AI agent automatically at container start (`install-agent-skills.sh`, run as the sandbox user just before the capability drop), including a cross-client skill install when the descriptor declares one (`skills_crossclient=`). A version-stamped marker (`~/.agents/.ai-containers-skills-stamp`) skips reinstall when no installed tool's version changed, so this never slows down a normal container start. `AI_AGENTS_ENABLED` (comma-separated enabled `sandbox.conf` agent keys, computed by `runme.sh`) is now passed into the container to drive this — no manual per-agent skill registration step, unlike `graphify`.

### Changed

- **Launcher config moved out of the generated `runme.sh` into two env files.** `project-init.sh` now writes a **portable** `sandbox.env` (tracked) — `IMAGE_NAME`, `AI_CONTAINER_GROUP`, `CONTAINER_*`, `SANDBOX_MODE`, `SANDBOX_WORKDIR` — and a **this-machine** `sandbox.local.env` (gitignored, always written — backing up any existing copy to `sandbox.local.env.pre-init` first) holding `EXTRA_MOUNTS`/`REPOS`, a commented `SANDBOX_MODE` override example, and any per-machine override. `runme.sh` becomes a thin wrapper (`gh` token → `./build.sh` → bare `./sandbox.sh`) with no config baked in, so regenerating it never clobbers your settings. `sandbox-common.sh`'s new `load_env_defaults` parses both files (never sources them — only `KEY=value`, so no arbitrary code runs) with set-if-unset semantics, loading local before portable, giving precedence **inline env > `sandbox.local.env` > `sandbox.env`**. `sandbox.sh`'s positional `<mode> <workdir>` now fall back to `SANDBOX_MODE`/`SANDBOX_WORKDIR` (a positional arg or inline env still wins; with neither, mode → help, workdir → the `/workspace` umbrella), which is what lets `runme.sh` call a bare `./sandbox.sh`. **Behavior change:** a `./sandbox.sh` run directly (not via `runme.sh`) now also applies `CONTAINER_*`/`EXTRA_MOUNTS`/`REPOS` from the env files — before, only `IMAGE_NAME` was read. Existing fat `runme.sh` launchers keep working (their inline `export`s win); re-run `project-init.sh` to adopt the split. The in-container `container.env` (application env, `--env-file`) is a separate layer and is unchanged.

- **`tests/run-all.sh` now fails a test file that exits 0 without asserting anything.** A file that exited cleanly but printed no `PASS`/`ok` line used to be reported as `PASS (0 assertion(s))` and counted towards the green total, which is precisely the shape of a test that silently stopped working (a bad guard, an early return, a renamed helper). It is now reported as `FAIL (exited 0 but asserted nothing)`.

- **Tool config dirs are now group-scoped and host-seeded, not host-direct.** `dtctl`'s and `dtmgd`'s config directory (and any future `tools.d`-described tool's `config_dir`) now lives under `~/.ai-containers/<group>/` like other agent credentials, instead of mounting `~/.config/dtctl`/`~/.config/dtmgd` directly from `$HOME`. The first time a group needs it, the directory is seeded once from the host's `$HOME` copy if one exists there (otherwise created empty); every later run mounts the group's copy, so a sandboxed agent never writes to the developer's real host config. The `host` group is unaffected — it still mounts directly from `$HOME`.

### Fixed

- **Every Ruby bootstrap printed a spurious `umask g+w` deprecation warning.** rvm decides whether `/etc/profile.d/rvm.sh` is the old "deprecated" loader by grepping it for `rvm_stored_umask`; the baked loader was a single `source` line, so the check failed and rvm warned that it *"causes you to have `umask g+w` set in your shell"*. It does not: the check never measures a umask, nothing in rvm 1.29.12 sets one (`__rvm_call_with_restored_umask` only saves and restores), and the `g+w` loader it refers to was the old SYSTEM-WIDE multi-user install that made a shared `/usr/local/rvm` group-writable. The baked loader now captures the umask before sourcing rvm — what rvm's own modern loader does, and what `__rvm_call_with_restored_umask` expects — so the warning is gone and the loader is correct rather than merely quiet. `verify-on-host.sh` Phase 3 now prints the measured umask in both a login and a non-login shell (expected `0022`), so this is evidence rather than assertion.

- **SECURITY-RELEVANT: the blocked-traffic capture daemon died silently at startup whenever an allowlist file had no entries, taking self-healing with it.** `capture-blocked-traffic.sh` runs `set -euo pipefail` and built its allowlist caches with `grep -v '^\s*#' F | grep -v '^\s*$' | sed …`. With no non-comment, non-blank line in `F`, the second `grep` exits 1, `pipefail` propagates it, and `set -e` killed the daemon roughly 150 lines before `init_output_files` — so `restricted` mode produced **no `blocked.log`, no `blocked-domains.txt`, no `blocked-ips.txt`, no NFLOG watcher, and no self-healing**, with nothing logged to say so. The firewall still dropped traffic (enforcement was never affected), but you lost every record of *what* it dropped, and dynamic CDN IPs behind an allowlisted wildcard stopped being auto-admitted, turning a working allowlist into intermittent failures. An empty allowlist is a perfectly legal configuration — the generated `allowlist-proxy-domains.txt` is nothing but its two header comments whenever no proxy-fragment component (`copilot`, `kiro`, `claude-code`, `codex`, `gemini`, `graphify`, or a `tools.d` tool declaring one) is enabled — which is exactly why this stayed invisible to anyone running with Copilot or Claude Code on. Both caches are now built by a single `awk`, which exits 0 whether or not it prints anything; the content it produces is unchanged (comments and blanks dropped, surrounding whitespace trimmed). `tests/test-blocked-capture.sh` drives the real script with fake `tshark`/`ipset` and asserts it reaches `init_output_files` and announces itself for comments-only, both-comments-only, and missing allowlist files, and guards against the `grep | grep` construct returning. `BLOCKED_INTERNAL_DIR` was added purely so the suite can run the daemon without root; the entrypoint never sets it and the internal state directory stays root-only in production.

- **BREAKING (macOS especially): the group's Ruby home `~/.rvm` moved from a host bind mount to a Docker named volume, and group deletion now needs `./group.sh rm`.** rvm could never bootstrap on macOS: it installs by extracting its release tarball, and GNU tar defers symlinks whose target contains `..` by first writing a **mode-000 placeholder file** — an operation macOS virtiofs (Colima / Docker Desktop) cannot service. tar failed on exactly the four such members in the rvm tarball (`bin/rvm-installer`, two `patches/ree/1.8.7/*.diff`, `scripts/zsh/Completion/_rvm`), exited non-zero, and the installer aborted with `Could not extract RVM sources` — so `ruby=` produced a container with no Ruby at all, on every start, in every group. Plain `ln -s ../x` on the same mount works fine (verified), which is why `~/.ai-tools` (npm/uv, direct `symlink()`) was never affected and stays a bind mount. `~/.rvm` is now `ai-containers-rvm-<group>`, a named volume, on **every** platform — one code path, since a macOS-only branch is precisely the divergence that let this sit undetected. The volume is created on first use and a pre-existing *healthy* bind-mounted `~/.rvm` is migrated into it once (predicate: a non-empty `scripts/rvm`, the same check the reconcile uses), leaving the old directory in place and telling you to remove it; the debris of a bootstrap that failed on this bug is deliberately not migrated. `entrypoint.sh` gained `chown_rvm_root`, because a fresh named volume mounts root-owned and `setup_sandbox_user`'s recursive `chown` uses `-xdev`, which by design does not cross into mounts — without it the sandbox user could not even open the reconcile lock. **`AI_CONTAINER_GROUP=host` keeps the plain bind mount** (that group's contract is "mount my real `$HOME`"), so rvm still cannot bootstrap there on macOS — use a named group for Ruby work. **Deleting a group is no longer just `rm -rf`**: it would orphan the volume. New `group.sh` (`list [--sizes]` / `rm <group> [--yes]` / `gc [--yes]`) removes directory and volume together and collects volumes orphaned by a manual `rm -rf`; it refuses while a running container mounts the volume, refuses the `host` group, and never touches repo volumes. The `-rvm-` infix is load-bearing — it is what keeps `repo.sh`'s discovery (`name=<prefix>-repo-`) and its registry-driven `sync/reset --all` from ever reaching a group's compiled rubies — and both `tests/test-repo-registry.sh` and the new `tests/test-rvm-volume.sh` assert that isolation directly, so widening the filter or renaming an infix fails in CI rather than in a workspace.

- **`bundle` resolved in a non-login shell but died on exec: `env: 'ruby_executable_hooks': No such file or directory`.** rvm rewrites gem binstub shebangs to `#!/usr/bin/env ruby_executable_hooks` (the `executable-hooks` gem, installed into the `@global` gemset), and a non-interactive, non-login shell has neither `~/.rvm/bin` nor that gemset's bin directory on `PATH`. `link-default-ruby.sh` symlinked the binstub and reported success, so `ruby` and `gem` (no rewritten shebang) worked while `bundle`/`bundler` were broken — invisible until the bootstrap itself started succeeding. The linker now also exposes `ruby_executable_hooks`, and then **verifies each link actually runs**, re-pointing any that doesn't at rvm's own `wrappers/` entry (generated by the `gem-wrappers` gem, which sets `GEM_HOME`/`GEM_PATH`/`PATH` and execs) — the direct binstub stays the fast path, the wrapper is the fallback, and a binary that can neither run nor be wrapped is now logged instead of silently shipped broken.

- **A failing rvm bootstrap blamed the network for errors that had nothing to do with it.** `rvm-reconcile.sh` ran `curl -fsSL https://get.rvm.io | bash -s stable` under `set -o pipefail`, so a *single* status covered two unrelated components, and the one message it printed — `FAILED: rvm bootstrap (network unreachable, or get.rvm.io not allowlisted)` — asserted a firewall/allowlist cause for what could equally be a GPG-verification, unpack, or permission failure inside the installer. The download and the run are now separate steps with separate messages, and the installer's own output (stdout **and** stderr) is echoed into the container log prefixed `[rvm-installer]`, so the actual error is attributable instead of being replaced by a guess. The installer-failure path says explicitly that it is *not* a blocked host.

- **The runtime rvm bootstrap could never succeed in `restricted` mode: `https://get.rvm.io` redirects to `bitbucket.org`, which was not allowlisted.** `rvm-reconcile.sh` fetches the installer with `curl -fsSL`, and `get.rvm.io` answers `301 → https://bitbucket.org/mpapis/rvm/raw/master/binscripts/rvm-installer`; `-L` follows the hop, the firewall dropped it, and every first start in a fresh container group logged `FAILED: rvm bootstrap (network unreachable, or get.rvm.io not allowlisted)` and left the container with no Ruby at all — on every subsequent start too, since nothing was ever written to `~/.rvm`. `allowlist-domains.d/rvm.txt` now includes the hosts the bootstrap and compile actually reach: `bitbucket.org` (the redirect target — also used by `rvm get stable`, reconcile's install-failure retry, which re-fetches through the same redirect and derives the signature URL from its `Location:` header), `api.bitbucket.org` (the installer's tag-resolution fallback when anonymous `api.github.com` is rate-limited — a per-public-IP limit shared by every container behind one NAT, where a 403 with the fallback blocked means "Exhausted all sources trying to fetch version"), and `ftp.ruby-lang.org` (rvm's `ruby_url_fallback_1` when `cache.ruby-lang.org` fails to serve the source tarball). The rest of the download path was already covered by `base.txt` (`github.com`, `codeload.github.com`, `release-assets.githubusercontent.com`, `api.github.com`), and `tests/test-rvm-config.sh` now asserts both sets so moving a host out of either fragment cannot silently break Ruby again.

- **`sandbox.env` / `sandbox.local.env` can no longer hand control of the shell to the launcher.** `load_env_defaults` parses rather than sources, which stops a *stray command* in the file from running — but it then `export`ed every well-formed `KEY=value` it accepted, including `BASH_ENV`. Since `sandbox.env` is designed to be **committed and shared with a team**, a single `BASH_ENV=./x.sh` line was enough to execute arbitrary code on a teammate's machine: the loader exported it, and the next child `bash` that `build.sh`/`sandbox.sh`/`repo.sh` spawn sourced it. Keys that configure the shell rather than the launcher — `BASH_ENV`, `ENV`, `SHELLOPTS`, `BASHOPTS`, `CDPATH`, `IFS`, `PS4`, `PATH`, the `LD_*`/`DYLD_*` loader vars, and `BASH_FUNC_*` — are now refused with a warning, and parsing of the remaining keys continues. Surrounding double quotes are also stripped only as a **matched pair**, so a value legitimately containing one `"` is no longer silently mangled.

- **A version-list key set to the literal `OFF` now means "skip", like the documented empty `key=`.** `sandbox.conf` mixes boolean keys (whose skip value *is* `OFF`) with version-list keys (whose skip value is empty), so `ruby=OFF` is a natural thing to write — but `has_versions()` only tested for non-empty while `is_active()` excluded `OFF`, and the two disagreed. The result for `ruby=OFF` was the worst of both: `build.sh` set `RUBY_RUNTIME=1` and `KEEP_BUILD_TOOLCHAIN=1` (baking the entire Ruby build toolchain into the image), `sandbox.sh` passed `RUBY_VERSIONS=OFF` into the container, and `rvm-reconcile.sh` therefore bootstrapped rvm and ran `rvm install OFF` — failing on **every single container start** — into an `~/.rvm` that `sandbox.sh` (correctly using `is_active`) had never mounted, so the work was thrown away each time. `has_versions()` now treats `OFF` as unset, and a new `version_list()` helper normalises the *value* to empty everywhere one is emitted (`ruby`, `rust`, `go`, `db-clients`, `node`, `python`, and the JVM keys), so no build arg or container env var can carry the literal string `OFF`. `get_versions()` is unchanged — boolean keys still need it to return `OFF` verbatim.

- **`sync-to-projects.sh` now backfills the project's inner `.ai-containers/.gitignore`.** `sandbox.local.env` holds this machine's absolute mount paths, and its only protection from git is that inner ignore file — written solely by `project-init.sh`. Any project initialised before that pattern existed therefore had no protection, and sync never repaired it. This mattered most in exactly the case sync had just learned to support: a project that deliberately **tracks** `.ai-containers/` is skipped by the root-`.gitignore` step, so the inner file is the *only* guard. The backfill is append-only and idempotent — missing required patterns are appended, existing lines and the project's own additions are never removed or reordered, and a second sync adds nothing.

- **`rvm-reconcile.sh` no longer wedges a container group on a failed first bootstrap.** The `curl … | bash -s stable` bootstrap was unchecked, so an offline or interrupted first run left `~/.rvm` half-written; the `[[ ! -s scripts/rvm ]]` guard then considered it bootstrapped, sourced a broken rvm, and every later `rvm` call became "command not found" — on every start, for that group, forever, with no recovery short of deleting the group's `~/.rvm` by hand. The bootstrap result is now verified (and a zero-byte `scripts/rvm` triggers a re-bootstrap), a failure logs a clear `FAILED: rvm bootstrap` and exits cleanly instead of cascading, and version presence is matched with `grep -Fqx` so a version's dots are literal rather than regex wildcards.

- **A `db-clients` typo is rejected up front instead of silently enlarging the image.** `db-clients` is a closed set (`pg`/`mysql`/`mongo`), but an entry outside it only produced a warning buried in the `docker build` output — after `KEEP_BUILD_TOOLCHAIN=1` had already been flipped on. `build.sh`'s `validate_config` now fails with a clear error naming the bad entry and the allowed values.

- **Both container-start reconciles now say when they are waiting on another container.** `rvm-reconcile.sh` and `agent-tools-reconcile.sh` run *before* the interactive shell and `flock` on the shared group mount, so a second same-group container blocked silently for the whole multi-minute first-run Ruby compile and looked hung. They now try the lock without waiting first and print what they are waiting for before blocking. Vale's version resolution also rejects a value that is not version-shaped, rather than passing a whole URL into the download path.

- **The open-mode startup banner's box is aligned** (its last two lines were one column short of the border).

- **A `#` inside a `tools.d/` descriptor value is no longer treated as a comment.** The parser stripped from the first `#` on the whole line, so a `url=` carrying a URL fragment or a `#` in a query string was silently truncated — losing the rest of the value, placeholders included, with no warning. `#` now starts a comment only at the beginning of a line or after whitespace.

- **An accepted agent refresh is no longer undone by the next build, and the staleness prompt no longer reappears every launch.** `build.sh` now **persists** the `AGENTS_CACHE_BUST` token it used in `.agents-cache-bust` (gitignored, per project) and defaults to that value instead of `0`. Docker's build cache is keyed by build-arg *value*, so after `sandbox.sh`'s targeted refresh minted a fresh token, the next plain `./build.sh` with `0` cache-hit the pre-refresh image — and since that result is bit-identical to the original build, Docker moved the tag back onto the *same image ID* with the *same* `.Created`. The refreshed image was left dangling, the container started from the stale one, and `sandbox.sh` reported the same "image is N hour(s) old" prompt on every launch (most visibly because the generated `runme.sh` runs `./build.sh` before `./sandbox.sh`). An explicit `AGENTS_CACHE_BUST` still wins and replaces the persisted value; `--no-cache` mints a fresh token, since such a build refreshes the agent layers by definition and later plain builds must reproduce it; the token is written only after a successful build. Images built before this release have no token file, read as `0`, and self-heal on their first refresh.

- **A rebuild now removes the image it replaced.** Every build that produces a new image previously left the predecessor dangling — a few hundred MB per targeted agent refresh, the whole multi-GB image per `--no-cache` build, multiplied by every project. `build_image()` records the tag's image ID before building and `remove_replaced_image` (new, in `sandbox-common.sh`) drops it afterwards. Deliberately narrow: one explicit image ID, skipped when that image still carries any tag, and `docker rmi` **without** `--force`, so an image a container still references is kept and reported instead. Build-cache records are never removed automatically — a one-line hint suggests `docker builder prune --filter unused-for=720h`.

- **`repo.sh list` no longer shows a phantom concatenated repo.** `repo_name_from_volume` emitted each name without a trailing newline (`printf '%s'`), so `cmd_list`'s per-volume loop ran the names together — with two repos `cluster` and `docs` it produced a bogus `clusterdocs` entry (`TYPE ?`, `MISSING`), and more with additional repos. It now emits one name per line (`printf '%s\n'`). The artifact was display-only — `repos.conf` and the volumes were never affected — so existing setups self-heal on the next `list`.

- **Registry reads/writes are robust to a missing final newline in `repos.conf`.** On GNU coreutils (Linux), `grep`/`cut` preserve a final line that lacks a trailing newline, so a hand-edited or partially written registry could glue two records on the next `repo.sh add`/`sync` (`repo_registry_upsert` now adds the missing newline before appending) or yield an unterminated last name in the `list` union (`repo_registry_names` now uses `awk`, which always newline-terminates its output). No effect on well-formed registries; harmless on macOS/BSD, which already normalize the newline.

- **`.gitconfig` and `.gitignore_global` are now group-scoped.** `runme.sh` copies both files from `$HOME` into `~/.ai-containers/<group>/` on every container start and mounts from the group copy instead of directly from `$HOME`. This fixes a macOS VirtioFS stale-inode bug: when git, editors, or any tool atomically replace a file on the host after a container starts, Docker's bind mount still references the old inode (now with link count 0), so the file appears in directory listings but all reads fail with "No such file or directory". Mounting from the group copy — which nothing replaces while a container is running — avoids the issue. The `host` group is unchanged (still mounts directly from `$HOME`). If either file is edited on the host while a container is running, restart the container to pick up the changes.

### Added

- **Three named execution layers — PR, nightly, local — with an enforced `local ⊇ nightly ⊇ PR` containment invariant**, instead of the unstated, backwards relationship that had existed until now: `verify-on-host.sh` ran the integration corpus and nothing else, so a developer verifying locally before pushing checked *less* than CI would. `tests/test-layer-containment.sh` (new) holds the invariant up mechanically. It does **not** grep `verify-on-host.sh`'s source for a filename — an earlier version of this exact guard did, and a reviewer defeated it in one edit: commenting out the real `tests/run-all.sh` invocation while leaving a comment that still named it left the check passing, because that filename also appears in an existence guard and a failure message elsewhere in the file, and a substring search cannot tell "invoked" from "merely mentioned" apart. The fixed version (`tests/lib-verify-repo.sh`) builds a stub repo out of instrumented fakes that each record their own invocation to a witness log, runs the real `verify-on-host.sh` against it, and asserts the witness line — effect, not text. It also pins the **step count** of each CI job it mirrors against a recorded baseline, so a new CI step silently widens the PR gate past the local layer only if nobody updates that one number, not if nobody notices at all.
  - **The phase table gains 5 and 7; 1, 2 and 3 stay permanently retired; 6 is reserved.** Phase **5** runs the hermetic suite (`tests/run-all.sh`) plus the `sandbox.conf` schema gate, then the same suite again inside a container pinned to the declared bash floor. Phase **7** runs `bash -n` over every tracked script, the new dialect linter, and `shellcheck` as a gate. Both mirror a whole `tests.yml` CI job rather than a hand-picked step, which is what makes containment checkable by construction. Execution order is **0, 5, 7, 4** — cheap checks first, so a broken hermetic suite is reported in seconds rather than after an hour of image builds. `PHASES` now defaults to `"4 5 7"` (was `"4"`); a local layer nobody selects by default is not a local layer. 1, 2 and 3 (removed by increment 3) and 6 (reserved for increment 5's mutation tier) must never be filled in — reusing a retired number would make a stale `PHASES="1 2 3"` valid again and silently defeat the guard that exists specifically to reject it.
- **A single declared bash floor, raised to 5.1.** `bash-floor.sh` (new, sourced — never a second copy of the version check) replaces three contradictory claims that had accumulated in the repo: `sandbox-common.sh` enforced ≥4.3, `README.md` documented ≥4.4, and three test files claimed to target "bash 3.2" while already using `local -A`/`local -n`, which fails outright below 4.3 — a claim nothing could ever have exercised, since the product itself refuses to start under 4.3. 5.1 costs macOS nothing (any floor above 3.2 already needs a Homebrew bash there) and excludes only Ubuntu 20.04 (ESM-only since April 2025) and RHEL/Rocky 8 (a host-script-only concern; the container is `ubuntu:24.04`, bash 5.2.21, regardless of host). 5.2 was considered, to match what CI and the container both already run, and rejected: it would additionally drop RHEL/Rocky 9, Ubuntu 22.04 LTS, and Debian 11 for a floor that would keep drifting upward with the runner image anyway. **The floor is tested, not asserted** — CI's new `suite-floor` job and `verify-on-host.sh`'s new Phase 5 both run the full hermetic suite inside `ubuntu:22.04` (bash 5.1.16), and `tests/test-layer-containment.sh` fails if that image and the declared floor ever drift apart, closing the exact hole that let the 3.2 claim survive untested for months.
- **`tests/bash-dialect-lint.sh`** rejects any script construct newer than the declared floor (`${ cmd; }` value substitution, `BASH_MONOSECONDS`/`BASH_TRAPSIG`/`GLOBSORT`, post-5.1 `shopt` options, and more), reading the permitted ceiling from `bash-floor.sh` so raising or lowering the floor needs no second edit. Matching is deliberately raw-line and not shell-aware — an earlier version stripped comments first, which is unsound (a `#` opening a real comment cannot be told apart from one inside a quoted string or a parameter-expansion prefix by regex alone) — with a per-line, reason-required opt-out (`# dialect-lint: allow RULE-ID: reason`) for the handful of lines that must legitimately contain the construct they name (the rule's own definition, a test vector). This exists because the container/CI run bash 5.2, a developer's Mac typically runs 5.3 via Homebrew, and the floor is 5.1 — three different versions with nothing previously comparing them, so a `${ cmd; }` written comfortably on a Mac would have sailed through review and died at container start.
- **`tests/integration/run.sh --dry-run`** prints the case basenames the current `--tags`/`--exclude`/`--cases`/`--variant` selection would run and exits — no image build, no container, no docker call at all. An empty selection is fatal here exactly as in a real run. `--list` is deliberately unchanged and keeps its documented whole-corpus contract regardless of any selection flag — redefining an existing flag's meaning while keeping its name is the failure mode this project refuses everywhere (see `sandbox.conf`'s schema-versioning rule). `--dry-run` is what makes containment checkable as a set comparison: the new layer-containment guard asks `run.sh` what each layer's actual flags would select, rather than reimplementing the selection logic a second time and risking it going quietly wrong in the mgd port.
- **`tests/portability.sh`** — GNU/BSD-neutral helpers (`p_stat_mode`, `p_stat_meta`, `p_sha1`, `p_md5`, `p_realdir`) for the four call sites that used GNU-only `stat -c`/`sha1sum`/`md5sum` with no fallback, inconsistent with the rest of the suite, which already handled BSD correctly elsewhere. Written ahead of the hermetic suite's first-ever run on real BSD userland (macOS, via `verify-on-host.sh` Phase 5) — CI has always been ubuntu-only.
- **`shellcheck` now gates**, in CI (`tests.yml`'s `lint` job) and locally (Phase 7) — the `|| true` that made it advisory-only, and had been since it was added with a comment calling the tightening "a deliberate follow-up," is gone.

### Fixed

- **The two production bugs the macOS run surfaced, neither caught by CI because CI never runs on BSD userland or a developer's real project registry.**
  - **macOS canonicalises `/var/folders/…` to `/private/var/folders/…`, and `/bin/true` does not exist there** (it ships at `/usr/bin/true`). Together these accounted for 27 of the 29 hermetic-suite assertion failures the first real macOS run produced: `test-parsers.sh`, `test-mutations.sh`, and `test-tool-config-mounts.sh` each compared a resolved path against an unresolved `mktemp -d` expectation (19 failures), and `test-integration-lib.sh` hardcoded `/bin/true` as a stand-in executable (8 failures). Both are test-assumption bugs, not product defects — fixed via `tests/portability.sh`'s new `p_realdir` (an independently-derived canonical path, not a second call to the same `readlink -f` the code under test already uses) and by fabricating the stand-in executable in each test's own scratch directory instead of assuming a fixed path exists.
  - **`tests/test-parsers.sh` reported the developer's real, untouched `projects.conf` as modified — while the check that actually could have caught a real edit to that file was structurally blind to it.** `projects.conf` is gitignored, so `git diff --quiet -- projects.conf` and `git status --porcelain` can never observe a change to it; on a git failure (a real one turned up separately, see below) the same code reported a false "was touched." Fixed by hashing the file directly with `p_md5`, independent of git, matching the pattern already in use at `tests/test-sync-project.sh:34`.
- **Every project created or synced after the bash-floor change would have hard-crashed on its very first `build.sh`/`sandbox.sh` run.** `project-init.sh` and `sync-to-projects.sh` each copy a hand-maintained list of shared engine files into a project's `.ai-containers/` working copy, and both lists omitted the new `bash-floor.sh` — which `sandbox-common.sh` (itself copied) sources unconditionally. The 40/40 hermetic suite was green with this bug present, because `tests/test-sync-project.sh`'s own pinned file-list contract had the identical omission and ratified it instead of catching it. Root cause: three independent hand-maintained copies of "which files get copied" (`project-init.sh`, `sync-to-projects.sh`, and the test's expectation), which had *already* silently diverged once before this — `sync-to-projects.sh` copied `group.sh` and `project-init.sh` did not, so a freshly-initialised project had no `group.sh` until its first sync, and nothing had ever compared the two lists. Fixed by extracting the one true list into `shared-files.sh` (new, an array both callers source) and adding `tests/test-shared-files-parity.sh` to guard the two callers against drifting apart again.
- **`link-default-ruby.sh` silently linked a broken Ruby binstub onto `/usr/local/bin` with zero warning, in exactly the case its own comment claimed to prevent.** The verify-and-warn step that checks whether a linked binary (e.g. `bundle`) actually runs, and falls back to an rvm wrapper if not, was gated on an rvm wrapper directory existing at all — so when no wrapper directory existed, the check that was supposed to catch and report a broken binstub never ran, and the broken symlink shipped without a word. The verify-and-warn step is now unconditional; only the repair/fallback step stays gated on a wrapper directory actually being available to fall back to.

## v0.4.1 — 2026-06-16

### Added

- **pnpm component.** New optional `pnpm` flag in `sandbox.conf` (`ON`/`OFF`, default `OFF`) installs the [pnpm](https://pnpm.io) Node package manager globally via `npm install -g pnpm` at build time, mirroring the `yarn` component. Needed for projects whose CONTRIBUTING workflow uses pnpm/corepack: the non-root sandbox user cannot run `corepack enable` or `npm install -g` at runtime because the nvm Node directory is root-owned, so pnpm must be baked into the image. No allowlist change — pnpm fetches from `registry.npmjs.org`, already in `base.txt`.

## v0.4.0 — 2026-06-16

### Added

- **Vale component.** New optional `vale` flag in `sandbox.conf` (`ON`/`OFF`, default `OFF`) installs the [Vale](https://vale.sh) prose/style linter — a single self-contained Go binary — from GitHub releases (`vale-cli/vale`) at build time. Installed **unpinned** (latest), with the version resolved from the `releases/latest` redirect (no GitHub API token or rate limit). Useful in docs workspaces whose style-check phase otherwise warns that "Vale isn't installed". A new `allowlist-domains.d/vale.txt` fragment (`vale.sh`) is included when `vale=ON`; the binary download and `vale sync` style packages use GitHub hosts already in `base.txt`.

- **Docker volumes are now the source of truth for repo state, via labels.** Each base repo volume is created with `ai-containers.repo`/`.type`/`.source` labels, and each `:rwcopy` working copy with `ai-containers.repo`/`.workcopy`/`.launch-dir`. `repo.sh list` now reads existence and metadata directly from Docker (union of labeled volumes + registry; a registry entry whose volume is gone shows `MISSING`, and a `WC` column counts working copies). The registry (`repos.conf`) is demoted to a cache — authoritative only for Linux `bind`-backend repos (no volume to label) and the mutable last-synced timestamp (Docker labels are immutable after creation).

- **`repo.sh reindex`** — rebuild `repos.conf` from the base-volume labels. Recovers a lost or stale registry, or adopts repos seeded on another machine/checkout. Additive and non-destructive: it inserts/updates volume-backed repos (preserving known added/synced timestamps) and leaves `bind`-backend entries untouched.

- **`repo.sh gc [--repo <name>] [--unused] [--yes]`** — prune `:rwcopy` working-copy volumes. Removes all by default; `--repo` scopes to one repo, `--unused` keeps copies currently mounted by a running container, `--yes` skips confirmation. Working copies can hold uncommitted work, so it confirms before deleting.

- **`repo.sh list --copies`** — list `:rwcopy` working copies with their parent repo, originating launch directory (from the volume label), whether a running container currently mounts them, and (with `--sizes`) on-disk size.

### Changed

- **Repo volumes are now global (image-independent).** The backing Docker volume name dropped its `IMAGE_NAME` prefix and is now `ai-containers-repo-<name>` (working copies: `ai-containers-repo-<name>--wc-<tag>`). Previously it was `<image>-repo-<name>`, so a single (already global) registry entry resolved to a *different* volume in every project — seeding a repo from one project left it "missing" in another, and sharing one volume across projects required matching `IMAGE_NAME` by hand. Now you register a repo **once** with `./repo.sh add` and attach the same volume to any number of containers across any project or container group, with no `IMAGE_NAME` juggling. Set `REPO_VOLUME_PREFIX` to restore the legacy per-image scoping (e.g. `REPO_VOLUME_PREFIX="$IMAGE_NAME"`).

  **Upgrade note:** existing volumes keep their old `<image>-repo-<name>` names and will appear "missing." Recreate each affected repo: `./repo.sh rm <name>` (then `docker volume rm <old-volume>` if it lingers) and `./repo.sh add <name> <source>`, or re-seed in place with `./repo.sh sync <name>` (which creates the new global volume from source).

## v0.3.0 — 2026-06-12

### Breaking

- **`runme.sh` no longer builds.** The entry point was split into three scripts sharing a `sandbox-common.sh` library: `build.sh` (build only), `runme.sh` (run only — `restricted`/`discovery`), and `repo.sh` (repo-volume manager). `runme.sh build` now prints an error pointing to `./build.sh`. Update any scripts, launchers, or habits that called `runme.sh build`. Generated project launchers and `project-init.sh`/`sync-to-projects.sh` were updated to match.

- **`/workspace` is now an umbrella, not the primary repo.** Everything mounts as a subdirectory under `/workspace`: `REPOS` at `/workspace/<name>`, `EXTRA_MOUNTS` at `/workspace/<basename>`, the Obsidian vault at `/workspace/obsidian`. The `/repos/*` tree is gone — `EXTRA_MOUNTS` now lands under `/workspace/<basename>` instead of `/repos/<basename>`. A host-path positional argument (`runme.sh restricted /path/to/repo`) now mounts at `/workspace/<basename>` (not `/workspace`) and becomes the working directory.

- **`DOCS_PATH` and `SPECS_PATH` removed.** The `/docs` and `/specs` mounts are gone; if either env var is set, `runme.sh` prints a one-line note and ignores it. Keep documentation and specs inside a repo (mounted under `/workspace`) or in the Obsidian vault.

- **Obsidian vault path changed.** `VAULT_PATH` now mounts at `/workspace/obsidian` (was `/obsidian`) and is re-exported as `VAULT_PATH=/workspace/obsidian` inside the container.

- **Agent outputs moved to the launch directory.** `.agent-blocked/` and `.agent-discovery/` are now written to the host directory where `runme.sh` is invoked (surfaced under `/workspace/.agent-*`), instead of inside the workspace repo. They are added to `.gitignore` and `.dockerignore`.

### Added

- **`AGENTS.md` is now the canonical agent-instructions file.** The contents formerly in `CLAUDE.md` were promoted to `AGENTS.md` (the open standard read natively by Codex, GitHub Copilot, Gemini CLI, Cursor, and others). `CLAUDE.md` and `.github/copilot-instructions.md` are now **symlinks** to it, and a new `.kiro/steering/AGENTS.md` symlink exposes the same content to Kiro CLI (which loads `.kiro/steering/**/*.md`, not a root file). Edit `AGENTS.md` only — the rest follow. This also removes the duplicated condensed Copilot instructions, eliminating cross-file drift.

- **`repo.sh reset <name|--all> [--yes]`** — restore a repo volume to a clean state ("start clean"), distinct from `sync` (which fetches latest). Git sources: `git reset --hard` to the upstream (drops uncommitted changes and local commits) + `git clean -ffdx` (removes untracked and git-ignored files) — fully local, no re-clone. Path sources: re-mirror from the host source. Either way it also removes any `:rwcopy` working copies so they re-seed clean. Destructive — prompts for confirmation unless `--yes`. The Linux `bind` backend is left untouched (it prints how to clean the live host checkout).

- **`repo.sh` — shared repo-volume manager** (`add` / `sync` / `reset` / `list` / `rm`; `sync` and `reset` accept `<name | --all>`). Big repositories can be seeded **once** into a Docker named volume living inside the Docker/Colima VM, then attached to any number of containers at native in-VM speed — avoiding the macOS virtio-fs bind-mount penalty (~30–50× slower metadata ops). Repo volumes are global (shared across all container groups) and tracked in a registry at `~/.ai-containers/repos.conf`. Authentication for `git`-URL sources uses the host `~/.ssh` (mounted read-only into a short-lived seeding container); local-path sources need no credentials.

- **`REPOS` env var** — space-separated list of registered repos to attach under `/workspace/<name>`. Modes: `:ro` (shared, read-only; `GIT_OPTIONAL_LOCKS=0` set so read-only git works), `:rw` (shared base volume mounted writable directly, single-writer), `:rwcopy` (isolated per-workspace writable working copy seeded by a fast local copy). Unregistered or missing repos abort before the container starts; a name appearing in both `EXTRA_MOUNTS` and `REPOS` is an error.

- **`REPO_BACKEND` env var** (`auto` | `volume` | `bind`, default `auto`). On macOS `auto` uses named volumes; on Linux it uses direct host bind mounts for `path` repos (already native-speed there), so one `REPOS` line works on both platforms. The backend is decided at `repo.sh add` time and stored in the registry.

- **`@<repo>` positional argument** — selects a registered repo as the working directory at `/workspace/<repo>`, attached writable automatically (errors if explicitly listed `:ro`). This is the fast primary-repo path on macOS.

- **`rsync`** added to the image so `repo.sh sync` mirrors path-sourced repos exactly (with deletions); it falls back to `cp -a` if absent.

- **`repo.sh` honours `SANDBOX_UID`/`SANDBOX_GID`.** It previously hardcoded `id -u`/`id -g` for the `chown` of seeded/synced volume contents, while `runme.sh` creates the sandbox user from `SANDBOX_UID`/`SANDBOX_GID` (defaulting to `id -u`/`id -g`). Overriding those for `runme.sh` therefore left repo volumes owned by the wrong UID and caused in-container permission errors. `repo.sh` now resolves the identity the same way, so the override is symmetric — but you must export the **same** values for both `repo.sh` and `runme.sh` (with no override, the host user is used on both sides automatically). The Linux `bind` backend mounts the host path directly with no `chown` and is unaffected.

- **Dedicated `repo.sh` seed image (`Dockerfile.seed`).** `repo.sh add`/`sync` no longer require the sandbox image to exist. The copy/clone/rsync work runs in a small, shared helper image (`ai-containers-seed`, ~40 MB: Alpine + `git`, `openssh-client`, `rsync`, `bash`), built automatically on first use. Repo volumes can now be seeded **before** `./build.sh` is ever run. The seed image name is fixed and **project-independent** (not derived from `IMAGE_NAME`), so it is built once and reused by every project instead of producing a near-identical copy per project image. Override with `REPO_SEED_IMAGE` to reuse an existing image (e.g. `REPO_SEED_IMAGE="$IMAGE_NAME"`); a named-but-missing `REPO_SEED_IMAGE` errors instead of building. `Dockerfile.seed` is synced to projects by `project-init.sh`/`sync-to-projects.sh` and excluded from the main image build context. Because this helper runs as root while repo volumes are owned by the host UID, `repo.sh sync` of a git-sourced repo sets `git config --global safe.directory /dst` before `git pull --ff-only`, avoiding git's "dubious ownership" refusal.

- **`project-init.sh` ignores `.ai-containers/` in the project's root `.gitignore`.** The per-project `.ai-containers/` is a synced working copy of the central repo whose launcher embeds machine-specific paths (`EXTRA_MOUNTS`) and whose `custom.txt` may hold internal hostnames, so it should not be committed to the project. The rule is added idempotently (git repos only); `sync-to-projects.sh` backfills it for existing projects. Remove the line to version it instead, or set `AI_CONTAINERS_NO_GITIGNORE=1` to skip.

- **`sandbox.env` — persisted per-project `IMAGE_NAME`.** `project-init.sh` now writes `<project>/.ai-containers/sandbox.env` (`IMAGE_NAME=<image>`), and `sandbox-common.sh` sources it (when `IMAGE_NAME` is not already exported) before resolving the image name. This makes `build.sh`, `runme.sh`, and `repo.sh` agree on the image — and therefore the repo-volume names (`<image>-repo-<name>`) — even when a script is run directly instead of through the generated launcher. Previously `repo.sh` run standalone fell back to the default `ai-sandbox`, creating volumes a custom-named project's `runme.sh` could not find. An exported `IMAGE_NAME` still takes precedence. `sync-to-projects.sh` backfills `sandbox.env` for pre-existing projects (from the launcher's `IMAGE_NAME`) and never overwrites it.

- **`sandbox-common.sh`** — shared library (config parsing, container-group helpers, path/volume helpers, repo registry) sourced by `build.sh`, `runme.sh`, and `repo.sh`.

### Removed

- `runme.sh build` subcommand (use `./build.sh`).
- `DOCS_PATH` / `SPECS_PATH` env vars and the `/docs` / `/specs` mounts.
- The `/repos/*` mount tree (replaced by `/workspace/*`).

## v0.2.1

### Added

- **GoReleaser component.** New optional `goreleaser` flag in `sandbox.conf` (`ON`/`OFF`, default `OFF`) installs the latest GoReleaser OSS from the official apt repository at build time. It is self-contained and does **not** require `go` to be enabled — the apt package's recommended `golang` dependency is skipped via `--no-install-recommends`. A new `allowlist-domains.d/goreleaser.txt` fragment (`repo.goreleaser.com`, `goreleaser.com`, plus the already-baseline GitHub release hosts) is included when the component is enabled.

## v0.2.0

### Breaking

- **Linux default behavior changed.** Dotfile directories (`.claude`, `.copilot`, `.kiro`, `.codex`, `.gemini`, `.config/gh`, `.agents`, `.ssh`) are no longer auto-shared with the host on Linux. They now live under `~/.ai-containers/default/` by default on both Linux and macOS. To restore the previous Linux behavior and mount dotfiles directly from `$HOME`, set `AI_CONTAINER_GROUP=host`. On the first run after upgrade, an interactive prompt (TTY required) offers to copy host dotfiles into the `default` group. Non-interactive callers must set `AI_CONTAINER_GROUP_INIT=from:host` or `AI_CONTAINER_GROUP_INIT=clean` to avoid a hard failure.

- **`SSH_SCOPE_DIR` removed.** `.ssh` is now part of the container group and lives at `~/.ai-containers/<group>/.ssh/`. If `SSH_SCOPE_DIR` is set, `runme.sh` prints a one-line deprecation note to stderr and ignores the variable. To migrate a custom SSH directory: copy keys manually into `~/.ai-containers/<group>/.ssh/`, or initialize a new group with `AI_CONTAINER_GROUP_INIT=from:host` to copy the entire group-scoped slice from `$HOME`.

- **macOS `host` group requires explicit acknowledgement.** Setting `AI_CONTAINER_GROUP=host` on macOS prints a warning that Claude Code, GitHub Copilot CLI, Kiro CLI, and GitHub CLI store OAuth tokens in the macOS Keychain (unreachable from the container) and prompts `Type 'yes' to continue, anything else to abort:`. For non-interactive use, set `AI_CONTAINER_HOST_ACK=1`. On Linux, `AI_CONTAINER_GROUP=host` requires no acknowledgement and behaves identically to the previous default.

### Added

- **Container-group system.** A new env var `AI_CONTAINER_GROUP` selects which dotfile tree mounts into the container. The default group is `default`; use `host` to mount from `$HOME`; use any lowercase name (e.g. `docs`, `java-backend`, `ui`) for a purpose-specific isolated profile. Each named group is a directory at `~/.ai-containers/<group>/` containing its own agent auth state, skills, MCP config, and SSH keys. New supporting vars:
  - `AI_CONTAINER_GROUP` — selects the group (default: `default`).
  - `AI_CONTAINER_GROUP_INIT` — non-interactive bootstrap override when a group directory does not yet exist. Values: `clean` (start empty), `from:host` (copy group-scoped dotfiles from `$HOME`), `from:<existing-group>` (copy from another group under `~/.ai-containers/`).
  - `AI_CONTAINER_HOST_ACK` — set to `1` to silently bypass the macOS warning when `AI_CONTAINER_GROUP=host`. Per-invocation; not persisted.

### Removed

- `SSH_SCOPE_DIR` env var. See the breaking-change entry above for migration steps.

- Pre-grouping macOS auto-migration code (was an internal one-shot for moving the legacy flat `~/.ai-containers/.claude`-style layout into `~/.ai-containers/default/`). The only host that ever had that layout has been migrated by hand; new installs go straight to the group structure.

### Changed

- **`.ssh` is now mounted read-write.** The mount was previously read-only. Because `.ssh` now lives inside the group directory (`~/.ai-containers/<group>/.ssh/`) rather than the host's `$HOME/.ssh/`, the original rationale for read-only (preventing container writes from corrupting host SSH keys) no longer applies. The change allows SSH to update `known_hosts` inside the container, restores `ControlMaster` multiplexing, and eliminates `Failed to add the host to the list of known hosts` stderr noise.

- **macOS and Linux dotfile mount paths are now identical.** The previous platform-specific redirect (active only on macOS for Claude Code, Copilot CLI, Kiro CLI, and GitHub CLI) has been replaced by the unified group-root logic. Both platforms now resolve agent dotfile mounts through `~/.ai-containers/<group>/` (or `$HOME` when `AI_CONTAINER_GROUP=host`).
