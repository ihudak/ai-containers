# Container copies — each container works in a copy of its own

**Status:** APPROVED by the user, 2026-12-26, and built. Checked before that by a reader
who was to plan from it. What was learned while it was built is worked in where it
changed the design, marked as amended.

Date: 2026-12-26.

## Why

Many containers run at once, and every one of them works in the same specs
repository; several work in the same code repository. They share one checkout,
so a branch one agent switches to changes the files under all the others, and
two of them writing at once can stop each other at a git lock. The user's way
round it today is to make N copies of the specs and of the code repositories by
hand, and to keep them apart, up to date and tidy by hand too: "a real pain".

`:rwcopy` does half of this for a repository in a Docker volume. Its copy is
named after the launch directory alone, so two containers of one project still
share it, and a host folder cannot have one.

## What the user decided (2026-12-26)

- The copies of host folders are **ordinary folders on the host**, which an
  editor or Obsidian can open, not Docker volumes.
- They are **optional**: a huge repository can stay shared.
- Copied are **the specs repository and the working directory**. Other
  `EXTRA_MOUNTS`, docs and vault stay shared, unless one of them is the working
  directory.
- A single `EXTRA_MOUNTS` entry can be **marked** to be copied too.
- A repository in a Docker volume is copied **to another volume**, never to a
  plain folder.
- The working directory carries its set's number in its path in the container.

## Goals, and what this is not

- A second container of a project starts with one command and no preparation.
- Work in a copy is never lost without a question, and never taken over by
  another container.
- With the setting off, a launch composes the `docker run` it composes today.
- Not a sync tool: work gets from one copy to another, and to the user's own
  folder, by commit, push and pull.

## Terms

- The **original** is the folder the user names today (`SANDBOX_WORKDIR`,
  `SPECS_PATH`, a marked `EXTRA_MOUNTS` entry). Nothing here writes to it.
- A **set** holds one copy of each original that its launches asked to copy. Sets
  belong to a project and are numbered from 1. One running container has one set.

## What the user sees

### Switching it on

| `SANDBOX_COPIES` | Copied |
|---|---|
| unset or `off` | nothing: as today |
| `specs` | the specs repository |
| `on` | the specs repository and the working directory |

It can stand in `sandbox.env`, `sandbox.local.env` or inline.
`EXTRA_MOUNTS="~/dev/ui:copy ~/dev/lib:ro"` marks one entry; the mark works with
`specs` and with `on`. With copies off the entry is mounted read-write, and the
launch says that the mark had no effect.

### Launching

    $ ./runme.sh
    COPIES: set 1 is in use by bookstore-1-48211
    COPIES: set 2, new: specs, bookstore (6 s)

    $ ./runme.sh
    COPIES: set 3 holds unfinished work (bookstore: feat/PRD-12-3, 2 commits not
            pushed) and is left alone. To go on there: ./runme.sh --copy 3
    COPIES: set 1: specs, bookstore

- `./runme.sh` takes the lowest set that is **free**, or makes a new one.
- `./runme.sh --copy 3` takes set 3 as it stands, unfinished work and all, also
  where copies are off for the project. It is refused while a launch has it.
- `./runme.sh --copy new` always makes one.
- `./runme.sh --no-copies` shares the originals for this launch.
- The container's name holds its set, `bookstore-3-<pid>`; the prompt and the
  status line show `bookstore-3`.
- There is no limit on sets. From the fourth on, a launch that makes one says how
  many there are and what they take.

### When a set is free

No launch has it, and **every repository in it**, whether this launch asks for it
or not, has nothing unfinished. Unfinished is:

- a change that is not committed, a file git does not know, a stash, or an
  operation half done (a merge, a rebase);
- a commit that is on no remote;
- any local branch besides the default one, pushed or not. Nothing would be lost
  there, but the user will come back to it: its pull request may still be open.
  `/workflows-core:after-merge` deletes a merged one, and so frees the set;
- any of these in a **linked worktree** or a **repository inside** the copy, in
  ignored folders too: agents put worktrees under `.claude/worktrees/`, where the
  main checkout's `git status` says nothing of them;
- anything that could not be checked.

Other files that git ignores (`.env`, a local database, notes) do not hold a set
back: they stay in it when it is taken again. They go only when the set is
removed, and then those that are new or changed since the set was made are
listed first.

### Looking and tidying: `./copies.sh`

    $ ./copies.sh list
    SET  CONTAINER          REPOSITORY  BRANCH         STATE
    1    bookstore-1-48211  specs       main           in use
                            bookstore   feat/PRD-12-4  in use
    2    -                  specs       main           free
                            bookstore   main           free
    3    -                  specs       main           free
                            bookstore   feat/PRD-12-3  2 commits not pushed

- `./copies.sh list [--sizes]`: the table, with the folder of each set.
- `./copies.sh rm <n>…`: removes sets. It prints first what each would lose, and
  asks; a set that a launch has is refused.
- `./copies.sh gc`: offers every free set, and never one with unfinished work.

### Where the copies are

`~/ai-containers-copies/<project>/<n>/<repository>`, for example
`~/ai-containers-copies/bookstore/3/specs`. In plain sight, since the user opens
them; under `$HOME`, since Colima mounts nothing else by default.
`SANDBOX_COPIES_DIR` names another place; it is a path of this machine, so it
stands in `sandbox.local.env` or inline and never in `sandbox.env`.

A project's folder there belongs to one launcher directory, which a file in it
names; a second project of the same name gets the suffix that a working copy's
volume has today (`workcopy_tag()`). Each set keeps, outside the folders a
container sees, which original each copy was made from. A copy is never used for
another original of the same name.

## What a copy is

A repository of its own, made from the original without the network:

- **History:** all of it, sharing nothing with the original: no hard links, no
  alternates, no linked worktree. A container can write to every object file it
  owns, and a shared one would let it damage the original. Where the disk can
  copy without writing (APFS, btrfs, XFS), it does; elsewhere the first copy is
  a full one. No name in the copy's object store comes from the original (amended
  2026-12-27): git does not check that an object's content fits its name, so an agent
  can put its own text under the name of a file's true version, with `git status`
  clean. Only the packs are brought, and git works every name out anew from the
  content, as a clone does. It costs seconds, once for each new set.
- **Branches:** the remote's, and the default branch at the remote's tip, set up
  to pull from and push to it. The agent could not set that up itself: `.git/config`
  is read-only in the container. The original's own branches, stashes and
  uncommitted changes stay in the original, which is the user's.
- **`origin`** is the original's own remote, never the original's folder.
- **Settings, twice** (amended 2026-12-27). The user opens a copy in an editor, and an
  editor runs git by itself. So the copy on the host has a `.git/config` of a few keys
  that start nothing and lead nowhere, an address only of another machine, and no
  hooks. The container gets the original's own settings and hooks, from a folder beside
  the set that is mounted read-only over the copy's. What is new in a copy's own
  settings since it was made is named by a launch, once, and by `copies.sh list`.
- **Files git ignores** (`.env`, `node_modules`, `.venv`) come along, so that the
  project runs at once. Left out, and said, is every ignored folder that holds a repository,
  a linked worktree or another version control's folder, and a link that leads back into
  the original. `SANDBOX_COPIES_IGNORED=off` leaves out all of them.
- **`.ai-containers`** is there, empty unless the project has it in git. No container
  can write into it: an agent could put a `runme.sh` there, unseen by `git status`, in
  a folder the user opens on the host. What the container has in its place is another
  folder (amended 2026-12-28: *A container's own `.ai-containers`*).
- **LFS objects and submodules** come along where the original has them.

**Bringing it up to date.** Every set, new or taken again, is brought up to date
when its container starts: each repository on its default branch is fetched and
moved forward, and nothing else. A new one needs it as much, since no container
fetches in the original any more. It runs in the container, before the prompt, as
the agent, with the group's own login and within the network mode's rules. The
fetch is capped at 30 seconds; the move is not, since a move that is killed
leaves a lock and half its files behind. Where the fetch fails, one line says so,
with the date of the last commit there is.

**A copy shows a container nothing that the original does not show it today**
(amended after the review of 2026-12-26). Most of a `.git` is writable for an
agent, and a link it leaves there names a place on the host which its container
cannot see, but the host's copy could read. So what a link or a pointer inside
the repository names counts only where it lies in the original or in its own git
directory (for a linked worktree also the main repository's). Anything else is
left out, with a `WARNING:` that names it. `core.excludesFile` counts only where
the original's own `.git/config` names a file inside it. Objects borrowed from another
repository (`objects/info/alternates`) are refused, with the way out (amended
2026-12-27: they were a way in). A `.git` file that names another repository counts only where that
one names this folder in turn, as a linked worktree's and a submodule's do.

**Making a copy runs nothing that a container can have chosen** (amended after the
first launches with real containers, 2026-12-27). `.git/config` is read-only only in
a container that found the repository there. A folder that is no repository is shared,
and an agent can make one of it, with a filter that the next launch would run on the
host. So nothing the original's own settings name runs while the copy is made,
whatever file they stand in, and no program is taken from inside the original. Two
texts are the exception, and then the launcher's own form of them runs: what
`git lfs install` and git-crypt write. A filter of the user's own configuration runs,
unless its command names something in the repository. Of any other filter the file is
as git stores it, and a `NOTE:` says so.

**A container's own `.ai-containers`** (amended 2026-12-28). At first the copy's folder was
mounted read-only over itself. Some teams keep it in git, and there git has to replace
its files after every sync: a free set could not come forward, and an agent could not
merge main (`unable to unlink old '.ai-containers/x': Read-only file system`). A sparse
checkout that leaves the folder out was built and given up: ordinary commands then commit
the deletion of the team's files, and an agent can make a set with holes that counts as
free. So the copy stays a whole checkout, and the container gets a folder of the set's own
in that place, writable, the *twin*: `.sets/<n>/launcher/<repository>/.ai-containers`.

- *One rule for all copies*, whether the project has the folder in git or not. It is made
  once, from the copy's own, whole or not at all; a set from before gets it at its next
  launch, from the files as they are.
- *The user agreed to the price:* an agent may change and commit these files, and they run
  on the host as soon as somebody checks them out there, or merges and pulls them. And in the copy on the host git shows them
  as changed after a sync, since that folder stays as it was made.
- *Everything that says whether a set is free sees the twin in that place*, and what
  concerns git on the host sees the copy's own. What the user changes in the copy's own is
  hidden from the container, so it is compared with checksums from when the twin was made, and
  with the twin, and holds the set. A list that a walk did not finish never counts as
  "nothing there".
- *A launcher from before this* does not know the twin, and would remove a set with work in
  it. A file beside the copies, `@needs-a-newer-ai-containers`, makes it say that the set
  could not be checked.
- *There is none, and the copy's own is mounted read-only as before,* where the folder has a
  `.git` in it, or a file that goes through a filter. To git all files of a twin are
  touched, so it would run the filter at each status, and the image may not have it.
- *The host opens no file in it.* It asks for names and dates, and follows no link. A twin
  that somebody removed is not made again in silence, and one with a file that is one with
  a file outside of it (a hard link, as tools make them to save room) is given to no
  container.

**What is not copied, and stays shared with one line that says so:** a folder
that is no git repository, or lies inside one without being its top, and a
repository with no remote. Nothing would bring the work back. An original that is
itself a linked worktree becomes a whole repository. A folder that was marked
`:copy`, or that a set has a copy of, and is suddenly none of what can be copied ends
the launch (amended 2026-12-28): an agent could take its `.git` away, and would get
the folder itself.

**Making a copy is walled in twice** (amended 2026-12-27 and 28, after seven readers).
The script that makes it, `copy-make.sh`, believes nothing in the original: every
step to a place it writes is a real folder of its own, git goes by a stand-in for the
original's settings, and by a list of the user's, and at the end one look goes over the
finished copy as it lies on the disk, whatever way things came: a repository that the
script did not make goes. A failure of any program ends the copy; it is bounded in
memory and has one end in time (`SANDBOX_COPIES_MINUTES`). Around it stands a second
wall, `copy-wall.sh`: `sandbox-exec` on a Mac, a container with the host's folders
read-only on Linux. What runs inside can change nothing outside the copy and has no
network, even if the first wall has a hole. `SANDBOX_COPIES_WALL` is `on`, `must` or
`off`; `on` goes on without it only for a lasting reason that nobody inside can bring
about. What comes out of the wall is looked at once from outside before it counts as a
copy. Closing the usual places of keys for reading is a help, not a promise.

**No message leads round it.** Whoever is inside can bring a failure about, so no
message of a failed launch names a way to go on without copies; the page does, where
nobody inside can speak along. Text and names that an agent can have written stand in
quotes, cut, with a `?` for every character that could make a sentence or a command.

**Names are bytes** (amended 2026-12-28). bash 5.1 and 5.2 lose the record behind a name
that ends in half a letter, in a UTF-8 language. Every list of names is read in the
locale C, and the tests run in several languages.

## The working directory's name in the container

Set 3 sees the project as `/workspace/bookstore-3`, not as `/workspace/bookstore`.
Claude Code and the other agents keep their conversations by that path, in the
group's shared home: with one path for every set, `claude --continue` in one
container could go on with the conversation of another. The price is the other
side of the same coin: each set has its own conversations and its own project
memory, and Claude Code asks once per set whether to trust the folder. A Python
`.venv` that was made under the old path has to be made again. Copies made by
hand under different names behave so today. `/workspace/specs` keeps its name in
every set, since `SPECS_PATH` names it and no agent is started there. A launch
with no working directory starts in `/workspace`, as today.

## Approaches considered

| | What it trades off |
|---|---|
| **Folders on the host, made by the launcher** (chosen) | Visible in an editor, no registration, today's speed on a Mac |
| Docker volumes for everything | Fast on a Mac; invisible on the host, every repository has to be registered first, and Docker's disk has a fixed size |
| Linked git worktrees | Little disk; every container would need the original's `.git` writable, only one could have the default branch, and git 2.43 in the image refuses relative worktree paths |

## How it fits in

**One launch, one set.**

- Taking a set is recorded before anything is made, so that two launches at one
  moment get two sets. The record is this home's, not a docker daemon's: the
  copies are folders, and a launch through another docker context sees neither
  the container nor its label. It holds until `sandbox.sh` ends, which still
  works on the repositories after the container is gone (`_ro_files_restore`,
  `_git_after_session`). A record whose launcher is gone counts for nothing,
  unless a container that carries the set's label still runs.
- "Being made" is recorded for each copy, outside the folders a container sees.
  A launch that finds such a record of one that was stopped removes that copy,
  and nothing else in the set.
- A launch that asks for more than a set holds adds what is missing.

**Mounts.**

- Each original's way is judged first, as today's mounts are (`_host_way_add()`):
  an agent that turned a link on the way in an earlier session could otherwise
  have the launch copy any repository it names, its `.env` included. Only then is
  the copy made and put in the original's place.
- One original has one copy in a set, whichever setting names it. Where the specs
  repository is also the working directory, or `DOCS_PATH` names the working
  directory, both point at the same copy, as they point at the same mount today.
  A pointer to a copy is never pointed at a repo volume of the same remote.
- An original that `REPOS` attaches as well stays shared, with a line that says
  so: it was attached on purpose.
- An original that is still visible through another writable mount, a parent
  folder in `EXTRA_MOUNTS` or the vault, is named in a `WARNING:`.
- A writable mount of any kind that shows the copies' folder would give a
  container every other set. With copies on, the launch is refused; with copies
  off, it says so in a `WARNING:` and goes on.
- On a copy itself, the protections of a host bind apply as they are: launcher
  folders and git internals read-only (`launcher_ro_overlay()`) and the mount
  verification. The copy's own `.ai-containers` alone has the twin over it (amended
  2026-12-28).

**Judging a set** reads repositories an agent has written, so the host's git
never does it, for the reasons in `repo-git-reset.sh`'s header. It runs in a
short-lived container of the seed helper image, which exists without a project's:
the copies mounted read-only at the paths they have in the set's own container
(a linked worktree names its place by an absolute path), with the user's global
ignore file, no network, as the user, with a time limit, and a FIFO or a device
refused first. That is new code: `repo-git-reset.sh inspect` compares with a
fresh clone from the network and never opens the `.git` at hand.

**What was judged is remembered, as long as nothing has changed** (amended after
measuring, 2026-12-26: `docs/superpowers/2026-12-26-container-copies-measurements.md`).
On a Mac the first look at a copy after Docker's VM has started takes 15 to 70
seconds, and one while its files are in the cache about one. So a set is judged
when its container ends, before the launcher gives it up. A later launch believes
the answer where no file or folder of the set has changed since the moment before
it was asked, which `find -cnewer` tells on the host in a quarter of a second,
without git: it goes by a time nobody can set back. Anything else, a launcher that
was killed and a copy edited on the host among it, is judged anew. The answer says of
which moment it is, and counts only while its file has that date: a tool that copies the
sets and keeps no dates gives it a later one (amended 2026-12-28). On a Windows
drive, where that time means something else, nothing is remembered.

**Making a copy** runs the host's git, never with the original's own settings
(*Making a copy is walled in twice*), and with `GIT_OPTIONAL_LOCKS=0`, without which even
`git status` rewrites the original's index. The folder that is copied is the one that was
judged, by its number, not by its path a second time.

**Volumes, as a second step.** `@name` with a bind backend is a host folder and
copied as one. A repo volume gets a volume for each set, named and labelled with
the set. Its seeding copies the base as it stands, other branches and uncommitted
edits included, so the copy is then brought to what *What a copy is* describes.
`repo.sh gc`, `reset` and `rm` remove working copies without looking into them:
they have to leave a set's alone. `project.sh mv` names a moved copy without a
set number and has to learn it. Until this step is in, `@name` with copies on
stays shared, with a line that says so. An explicit `REPOS=name:rwcopy` keeps
today's meaning and name throughout.

**`project.sh`:** `rm` lists a project's sets with what each would lose, and
removes them with the project; `mv` takes them along; `gc` offers those of
projects that are gone. Before `rm` and `mv` act they look for running
containers by the set's label too: `prj_running()` finds a container by its
mounts under the project's `.ai-containers`, and one that works in a copy in
`open` mode has none. `:copy` joins the mount options it knows.

**New shared files:** `copies.sh`, its library, and the script that brings a set
up to date in the container, all in `AI_CONTAINERS_SHARED_FILES`.

**Arguments:** `--copy` and `--no-copies` are read by `sandbox.sh`, before or
after the mode. `runme.sh` hands its arguments on since launcher template 2; for
an older one the launch prints the `sandbox.sh` line to use.

**The sibling repository** gets the same change, as the contribution rules ask.

## What it means for Shipwright

No code has to change there. `/workflows-core:after-merge` cleans up a set's own
checkouts and so frees the set. One limit it documents already applies to the
specs, which have one path in every set: records of pushed branches are shared
through the group's home, and once a merge has reached every copy, the first run
uses the record up. In the other set the command is then run from its own specs
folder, where it finds the merged branches by itself. Shipwright's
getting-started page describes this setup in place of copies made by hand, and
says that; it is a change of its own, after this one.

## Documentation

The user asked for this by name: "make sure this is well documented". It ships
with the feature, in the same pull request, and is written for somebody who runs
several containers and has never read this design.

- **A page of its own, `docs/container-copies.md`,** linked from the index, from
  `README.md` and from every page below. In this order: what it solves, with a
  drawing of today's shared folder and of three containers with a set each;
  switching it on in three lines; a day with three containers, from the first
  `./runme.sh` over a pull request to the set being free again, with the output a
  user sees at each step; what counts as unfinished, as a table with what to do
  about each; going back to a set; looking and tidying; what a copy holds and what
  it does not; where the copies are and how to open them; speed and disk space,
  with the measured numbers for a Mac and for Linux; **moving over from copies
  made by hand**; questions and answers; limits.
- **`docs/getting-started.md`:** a short section on running a second container.
- **`docs/repos-and-mounts.md`:** which of the ways to attach a repository to
  take, with this one beside a mount, `:rw` and `:rwcopy`; the `:copy` mark.
- **`docs/multiple-projects.md`:** what `project.sh rm`, `mv` and `gc` do with sets.
- **`docs/configuration.md`:** the three variables and the two arguments.
- **`docs/security.md`:** what a container can and cannot reach of the original
  and of other sets, and why judging runs without network and read-only.
- **`docs/troubleshooting.md`:** a set that never becomes free, an update that
  failed, a disk that fills up, a `.venv` that names the old path.
- **`sandbox.sh --help`, `copies.sh --help`, `AGENTS.md`, `CHANGELOG.md`,** and the
  commented lines `project-init.sh` writes into `sandbox.local.env`.

A reader who knows nothing of the feature follows the page on a scratch project
before it ships, and what they stumble over is mended.

## Testing

- **Hermetic**, against real git repositories and the fake docker: what a copy
  holds and what it does not; that `git pull` and `git push` work on its default
  branch; that nothing in the original changes, compared file by file; one case
  for each kind of unfinished work, in the main checkout, in a linked worktree
  and in a nested repository, and for each way in which reading one fails; that
  a set just made is free; two launches at one moment; a launch stopped while it
  makes a set and while it adds to one; a link on the way to an original; `rm`
  and `gc`; every combination of the pointers; that a launch with copies off
  composes the `docker run` it composes today, byte for byte.
- **Integration:** two containers of one project at once, each on its own branch;
  a commit and push from each; a set taken again and brought up to date; a fetch
  that hangs; in the second step, volumes.
- **Mutants** for the choice of a set and for what counts as unfinished: a wrong
  answer there costs the user work.
- **By hand:** macOS with Colima, Linux, WSL. On the machine where the user runs
  many containers, a day of real work before it is called done.
- **Measured early, not guessed:** what judging a set adds to a launch, on a Mac
  above all. Done on 2026-12-26, before the rest was built; the numbers changed
  the design (*What was judged is remembered*).

## Left to the builder

How a copy is made fastest on each system, by a plain clone or by copying the
object folder and then fetching the refs (on an M-series Mac, a repository of
422 MB: 1.6 s and 6.8 s; one 4 GB file copies in 0.13 s without being written);
the names of functions and labels; the exact words of the messages, by the
repository's own rules.
