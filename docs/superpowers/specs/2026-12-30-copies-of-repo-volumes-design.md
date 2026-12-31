# Container copies for repositories in Docker volumes

**Status:** the user has decided the questions below (2026-12-30). Read by the lead and the Linux
session, and changed after both. Built on 2026-12-30; what became different while building is in here.

The second step of `2026-12-26-container-copies-design.md`, which says what a set is, when it is free
and what a copy holds. All of that stays.

## What the user decided (2026-12-30)

| | Question | Decided |
|---|---|---|
| 1 | With `SANDBOX_COPIES=on`, is `@bookstore` as working directory copied, also where `REPOS` says `bookstore:rw`? | **Yes.** A working directory has to be writable, so `:rw` there does not mean "share it". To share it: `--no-copies`, or `SANDBOX_COPIES=specs`. |
| 2 | Another repository of `REPOS` gets a copy by a mark, `REPOS="ui:copy"`? | **Yes**, the same word as in `EXTRA_MOUNTS`. `:ro`, `:rw` and `:rwcopy` keep their meaning. |
| 3 | A full copy for each set, or a layer over one shared copy? | **A full copy.** The layer costs almost nothing, but breaks when what lies under it changes ([Disk](#disk)). |
| 4 | May the agent change git's settings and hooks in such a copy? | **No: read-only, as in copies of folders.** First decided the other way, and turned round after a talk about both. Committing, branching, pulling and pushing work; `git config`, new submodules and hook managers do not, and `git push -u` does not remember the branch. |
| 5 | Does `./repo.sh reset bookstore` remove the copies in sets, as it does with `:rwcopy`? | **No.** It names them and leaves them. |
| 6 | The user's own addition | **All of this is documented, and deleting above all** ([Documentation](#documentation)). |

And on 2026-12-26: a repository in a volume is copied to a volume, not to a folder. So no editor can
open such a copy. One looks at it in a container: `./runme.sh --copy 3`.

## Why

With copies on, a repository attached as `@name` stays shared, and the launch says so. `:rwcopy`
gives one copy to each launch directory, so two containers of one project still share it. People on
a Mac use repo volumes because host folders are slow there. They need what others have: a copy for
each container, made and used inside Docker, with no way round by the Mac's disk.

**Not a goal:** seeing such a copy on the host; copying between a volume and a folder; changing
what `:rwcopy` does.

**What must never happen**, in this order: work is lost without a question; a container gets the
original where a copy was wanted; one container's agent has something run in another's.

## What you see

```
$ ./runme.sh                         # SANDBOX_WORKDIR=@bookstore, SANDBOX_COPIES=on
COPIES: set 1 is in use by bookstore-1-48211
COPIES: set 2, new: specs, bookstore in a Docker volume (11 s)

$ ./copies.sh list
SET  CONTAINER          REPOSITORY  BRANCH         STATE
1    bookstore-1-48211  specs       main           in use
                        bookstore   feat/PRD-12-4  in use, in a Docker volume
```

In the container it is `/workspace/bookstore-2`, as for a folder: agents keep their conversations
by that path.

| | `off` | `specs` | `on` |
|---|---|---|---|
| `SPECS_PATH=@specs` | shared | copied | copied |
| `SANDBOX_WORKDIR=@bookstore` | shared | shared | copied |
| `REPOS="ui:copy"` | as `:rw`, and said | copied | copied |
| `:ro`, `:rw` of any other, `DOCS_PATH=@docs` | shared | shared | shared |
| `:rwcopy` | as today | as today | as today, also for the working directory |

One repository has one copy in a set, whichever setting names it. So `SPECS_PATH=<a folder>` is
`@specs` where `REPOS` attaches the repository that was added from that very folder.

**Where a copy cannot be made, the launch ends.** For a folder, "this is no git repository" can mean
that it never was one, and then it is shared with a line. A registered repository was one. If
`copy-make.sh` finds none, or no remote named `origin`, then `repo.sh sync` is at work, or an agent
has damaged it, and the container would get the original itself. One that was added from a folder
without a remote ends the launch as well; the page says how to share it on purpose.

**Linux with the `bind` backend**, where a "repo volume" is a folder of yours: it is copied as the
folder it is, by what is there today. The same `REPOS` line works on both systems.

## A copy, and its records

The volume is called `<prefix>-copy-<repository>-<12 random characters>`. Random, since another home
on the same Docker can have a project and a set of the same name. Not `<prefix>-repo-…`: older
versions of `repo.sh` take that for a working copy, and `gc` removes it without looking. Its labels:
`ai-containers.repo` (by it `group.sh`, older ones too, leaves a volume alone), `ai-containers.copy=1`,
`ai-containers.owner`, `ai-containers.launch-dir`, and `ai-containers.copies-dir`, the folder that has
the records.

What counts is the set's record on the host, beside those of the folders: `original.<name>` says
`@bookstore`, and `volume.<name>` has the volume's name and the id of the Docker it is in. So a set is
one thing, and free only when every copy in it is finished, wherever it lies.

| What a launch finds | What it means |
|---|---|
| `volume.<name>` without `original.<name>`, and `making.<name>` with a process that is gone | half a copy: it is removed |
| `volume.<name>` without `making.<name>`, and `original.<name>` lost or not to be read | the set is in use: there can be work in it, and only `rm`, after its question, removes it. A launch that takes the set by its number gets a new copy, and says where that one is |
| `volume.<name>` lost or not to be read, also with `original.<name>` (then `path.<name>` or `made.<name>` tells of the copy) | the set is in use. `rm`, after a question that says so, removes what is on record; the volume stays, and `copies.sh gc` names it |
| the volume is not there, in the same Docker | somebody removed it. The launch says that its work is lost, and makes the copy anew |
| the record names another Docker (Colima and Docker Desktop, a context, `DOCKER_HOST`) | nobody can tell from here: the set is left alone |
| Docker gives no clear answer | the set is in use |

- **A set that holds only volumes must not look empty,** because empty means free. So the one
  function that lists the copies of a set (`_copies_list`) gives the volumes too. Whatever does not
  know what to do with one has to end in "not looked at", never in "free" or "unchanged". A test
  holds each caller to that.
- **An older launcher** would take such a set for free (tried). A file in the set's folder,
  `@in-docker-volumes`, prevents that: it does not know the file, and leaves the set alone (tried).
- **Before each `docker run`** the volume is asked for once more, since `-v` makes a missing one
  anew, empty and without a label.

## Making one

By `copy-make.sh`, as it is, in the helper image, from the base volume (read-only) to the new one.
It needs no change (tried). So a copy is the same thing in both worlds.

- **The container is the wall.** No program of the host's runs in there, and nothing of the host is
  mounted but the script, read-only, and one folder for the settings. It gets every bound that
  `copy-wall.sh` gives its own: no network, no capabilities, no new privileges, its list of forbidden
  system calls, a read-only root, no log, limits for memory and processes, and somebody outside who
  ends it after `SANDBOX_COPIES_MINUTES` and after a Ctrl-C.
- **Afterwards somebody looks,** before `original.<name>` is written: over the host's folder with the
  settings, from outside, as for a folder (`_copies_as_it_should`), since the containers of this set
  get their hooks from it; and over the volume, in a second, fresh container.
- **The script** is taken out of the launcher's folder first (`_ac_take()`), never used by its path.
  **What a container prints** can be an agent's words. It reaches the terminal through `_ac_term()`
  alone, and never becomes a command, a path or a volume's name.
- **The moment of making** is taken in the container, on the volume. It is compared with the change
  times there, and Docker's machine has a clock of its own, which can be behind after a sleep. By the
  host's clock a changed `.env` could count as older than the copy.
- **Never while `repo.sh sync` or `reset` works on the base,** nor the other way round. Each says what
  it is about to do before it looks for the other. Their containers have no name and no label today,
  and get both.
- **Two launches at once** get two sets, by the record that a launch makes today before anything else.
- **Stopped half way.** First it is written who is at it, then `volume.<name>`, then the volume is made;
  `original.<name>` comes last, and it alone says that a copy is good. While the process lives, nobody
  else touches the volume, also where its container is gone, after a restart of Docker say. Once it is
  gone, a container with the label still keeps others away until it has ended.

## Judging, and bringing up to date

`copy-judge.sh` looks at the volume in the container that looks at the folders. The lists that the
host's `find` makes for folders are there because a Mac's file sharing is slow. Without them it looks
by itself, 0.4 s for 38,000 files. So nothing is remembered for a volume: a launch looks each time,
while it holds the set. For the folders of the same set the kept answer stays.

Between the list that `rm` shows and the "yes", the set is held. Before it is removed, it is looked
at once more, and has to give the same list, as today on disks without change times.

`copies-refresh.sh` goes by paths in the container, and needs no change. The base only decides how
much there is to fetch. Commits, branches and edits that somebody left in the base stay there.

What compares a copy with its original (`_copies_lack`, `_copies_describe`) looks at a path on the
host today. For a volume those lines are left out in the first version, or every set would say that
its original is gone. So `rm` lists ignored files that are new or changed since the copy was made,
and not those that the base does not have.

## Settings and hooks

Your computer runs nothing from a volume. But the next container's git would run what the last one
left in the settings or the hooks, perhaps with another group's logins. So `config`, `hooks/`,
`commondir` and `config.worktree` of the repository, and of each submodule that it was made with, are
files on the host (`.sets/<n>/container/<name>`), mounted read-only over the volume's own in every
container of the set.

- **An agent can still put another `.git` in the place of the first** and give that settings, for as
  long as its container runs: a folder in a volume cannot be held in place as one of the host's is.
  The next container has nothing of it, since the files on the host are mounted over the same names
  again (tried). Docker 26 and later could hold it (tried); the first version does without.
- **Where `.git` is a file or a link by then,** Docker cannot start the container (tried). So the look
  before each launch says so, and nobody gets the set.
- **Said, and not changed:** a stopped rebase with commands in its list, which `--copy 3` hands on;
  other repositories inside the copy, and linked worktrees that name another repository.
- **Not covered:** files that git ignores, `node_modules` or `.venv`. A container that works there
  runs what is in them. The same holds for copies of folders.

## Who removes them

- `copies.sh rm` and `gc`, `project.sh rm` and `gc` remove a set with its volumes. Before anything
  goes, Docker is asked for containers that have one of them, stopped ones too, since those make
  `docker volume rm` fail. The volumes go first, then the folders. A volume with another home's
  label, or none, stays.
- `project.sh mv` moves the records, and no volume.
- A Docker that does not exist any more, as after `colima delete`, would hold a set for ever. So
  `copies.sh rm` and `project.sh rm` take away what is on record of such a volume, after they have said
  so and asked. `gc` never does.
- `repo.sh rm`, `reset` and `gc` name the sets that have a copy, and leave them. To go on in one after
  `repo.sh rm`, the repository has to be added again first, which the launch says.
- **A volume that no record names** is only named, with the command that removes it, and never removed.
  It is asked in this order: the volumes first, then the records in the folder that its label names,
  since a launch writes its record before it makes the volume. Where that folder cannot be reached,
  nothing is said.

**When settings change while there are sets:** `SPECS_PATH` was a folder and is `@specs` now, or
`REPOS` has lost its `:copy`. As for folders today: the old copy stays in its set, is listed, is not
mounted, and counts. With unfinished work in it the set is not free, and the launch says what brings
it back. The new one is made beside it. A repository that was added anew under the same name is told
by the address of `origin`: another address gets a copy of its own.

## Disk

Each set takes the whole repository, and Docker's disk has a fixed size on a Mac. From the fourth set
on, a launch that makes one says what they take, as today. The cheaper way is an *overlay* volume: one
shared copy below, a layer for each set. It works here (tried): 0.6 s, and 0.5 MB instead of 421. But
when a file in the copy below changed, the change appeared in the set as an edit; and when the volume
below was removed, which Docker allows, the set could not be mounted any more. It would need a frozen
copy that no command may touch while a set stands on it: a design of its own, for the day that disk
space hurts.

## What was measured

Docker Desktop 29.10.2 in WSL 2, volumes on ext4, the helper image of today, three runs each, on
invented repositories: 5,800 files, 274 MB of history, 2,000 branches; the second has 30,000 ignored
files more. The start of a container, 0.5 to 0.6 s here, is in the first three rows. Each copy needs
two short containers more, one before and one after, which are in none.

| | 7,800 files, 302 MB | 37,800 files, 429 MB |
|---|---|---|
| `copy-make.sh`, volume to volume | 4.3 to 4.5 s | 10.1 to 11.0 s |
| for comparison, `cp -a` as `:rwcopy` does it, once | 1.1 s | 2.5 s |
| judging a copy | 0.8 to 0.9 s | 0.9 s |
| judging, without the container's start | | 0.4 s |

**A trap:** without `--hostname` the same copies took 14 and 20 s. The helper image's git found no mail
address, asked a name server for the machine's full name, twice, and waited 5 s each time for a
network that is not there. With a full name (`--hostname copy.localdomain`) it does not ask. Copies
of folders on Linux do not have this wait (measured once: 5.4 s without a mail address, 5.7 s with).

**Not tried:** a Mac; the first look after Docker's machine has started; rootless Docker; SELinux; two
copies made at the same moment; a really large repository.

## Documentation

The user asked for it by name: all of this feature, and what deletes a copy. It ships with the
feature, in the same pull request, and is written for somebody who has never read this design.
Before that, a reader who knows nothing of it follows the page on a scratch project, and what they
stumble over is mended.

**`docs/container-copies.md`** stays the one page for copies, and says all of it for both kinds:
switching it on for `@bookstore`, for `@specs` and with `REPOS="ui:copy"`; a day with two containers,
with what one sees; going back to a set; how a copy in a volume differs from one in a folder; which
git commands do not work in a copy, and what to do instead; a copy that cannot be made; limits, and
questions and answers.

**Deleting a copy that is in a Docker volume** gets a section of its own. It begins with the one rule
that covers all cases, that what is pushed cannot be lost, and has this table:

| What you do | What happens to the copies |
|---|---|
| `./copies.sh rm 3` | removes set 3 with its volumes. It first shows what is unfinished, and asks |
| `./copies.sh gc` | removes the free sets with their volumes, and asks. It names volumes that belong to no set any more |
| `./project.sh rm bookstore`, `./project.sh gc` | the same, for all sets of a project that you remove, or that is gone |
| `./repo.sh rm`, `reset`, `gc` | nothing: they name the copies and leave them |
| `rm -rf ~/ai-containers-copies/bookstore` | the records are gone, the volumes stay, and take their room |
| `docker volume prune --all`, `docker volume rm`, the same in Docker Desktop | **Docker deletes copies that no container uses at the moment, with unfinished work, and does not warn of that** |
| Docker's own reset ("Purge data", "Reset to factory defaults"), `colima delete` | **every volume is gone: all copies in volumes, and all repo volumes** |

| Other pages | |
|---|---|
| `docs/repos-and-mounts.md` | which way to take, with this one beside `:rw` and `:rwcopy`; `:copy` in `REPOS` |
| `docs/multiple-projects.md` | what `project.sh rm`, `mv` and `gc` do with volumes of sets |
| `docs/configuration.md` | `REPOS`, `SANDBOX_COPIES` |
| `docs/security.md` | what outlives a container in a copy, and what does not |
| `docs/troubleshooting.md` | Docker's disk is full; a set that is never free; a volume that is gone; one that belongs to no set; a set of another Docker |
| `--help` of `sandbox.sh`, `copies.sh`, `repo.sh`, `project.sh`; `AGENTS.md`; `CHANGELOG.md` | |

## Left out of the first version

- The overlay (decision 3), and holding `.git` in place.
- Files that git-lfs keeps. The helper image has no git-lfs, so in the copy they are pointers, and a
  note says so; with `git-lfs=ON`, `git lfs pull` in the container brings them. It would take 14 MB
  more in the image, but one that is already there is never built anew today.
- Removing a volume that no record names, and a table of the copies in `repo.sh list`.
- Going on in a copy without its repository being registered.
- A hint that the base is old. `repo.sh list` shows when it was last synced.

## Building it in two parts

No file is in both, so two sessions can work at once. The numbers are guesses. Part A waits for
`fix/copies-file-names`, which changes `copies-lib.sh` now.

| Part A, the sets: the Linux session | Part B, the launch: the WSL session |
|---|---|
| `copies-volumes.sh` (new), `copies-lib.sh`, `copies.sh`, `project.sh`, `shared-files.sh`, with the `--help` of the two commands | `sandbox.sh`, `sandbox-common.sh`, `repo.sh`, and their `--help` |
| 800 to 1,000 lines: 33 lines of `copies-lib.sh` build a path below the project's folder, and each has to be judged | some 350 lines |
| tests: `test-copies-volumes.sh` (new), and those of the files above; some 900 lines | tests of the launch and of `repo.sh`, one integration case with real volumes; some 500 lines |
| | the docs, `AGENTS.md`, `CHANGELOG.md`; some 400 lines |

### Where the parts meet

Both parts are built and tested against these lines. A change to one needs a word to the other
session first. All functions but the last are in `copies-volumes.sh`, which `copies-lib.sh` sources.
Each part builds against a stand-in for what the other one makes. Unless a line says otherwise, they
print nothing on stdout, and say on stderr, by the rules of `copies-lib.sh`, what the user is to know.
They need `COPIES_PROJECT`, but for `copies_volumes_of` and `repo_base_claim`. Each clears first what
it sets.

**`copies_ensure_repo <n> <repository> <base volume> <place>`** — the copy of a registered repository
in set `n`, which this launch holds; `place` is where the container has it. Makes it, or finds it.
Sets `COPIES_VOLUME` (its volume), `COPIES_NAME` (the copy's name in the set, by which the two functions
below ask) and `COPIES_ADDED` (1 where it was made now, else empty). Each time it looks whether
everything that a file is mounted over is there and of the right kind, and puts a missing one back:
Docker makes one itself, but empty and root's, and git does not start with an empty `commondir`.

| Status | Meaning, and what the launch does |
|---|---|
| 0 | it is there, looked at, and may be mounted |
| 1 | it could not be made, or may not be handed on; said. The launch ends |
| 2 | it cannot be told: the record names another Docker, or Docker gives no clear answer; said. The launch ends |
| above 128 | stopped by a signal. The launch ends with that status |

There is no status for "nothing to copy": that is 1. The caller has checked before that the base is
there and is this repository's (`_repo_volume_foreign`).

**`copies_volume <n> <name>`** — where a copy of a set lies. Sets `COPIES_VOLUME`. Says nothing.

| Status | Meaning |
|---|---|
| 0 | in that volume, which is there, in this Docker, with this home's label |
| 1 | in a folder; `COPIES_VOLUME` is empty |
| 2 | it cannot be told: another Docker, no clear answer, another home's label. `COPIES_VOLUME` has the name on record |
| 3 | there is no such copy in the set |
| 4 | in a volume that is gone from this Docker. `COPIES_VOLUME` has the name on record |

**`copies_settings <n> <name>`** — after `copies_ensure_repo` for that copy, in the same process, whose look
says which submodules are still there. What goes read-only over the copy's own. Sets the array
`COPIES_SETTINGS`: a path on the host and the place below the copy's `.git`, one after the other
(`…/container/bookstore/config`, `config`, `…/hooks`, `hooks`, …, `modules/x/config`). Each is there,
is a plain file or folder, and was looked at. For each git directory all four are there: `config`,
`hooks`, `commondir`, `config.worktree`; the launch refuses a list that lacks one.

| Status | Meaning |
|---|---|
| 0 | all of them |
| 1 | they are missing or not as they were made; said. The launch ends |

**`copies_volumes_of <repository>`** — every copy of it in a volume of this home, in any project. Sets
the array `COPIES_VOLUMES`, five entries for each: volume, set, the project's launcher directory, id of
its Docker, and `known`, or `lost` where no record names it (set and directory are empty then). With `""`
for the repository, those of all.

| Status | Meaning |
|---|---|
| 0 | all that there are, also where that is none |
| 2 | the list may lack some: Docker did not answer, or a folder with records could not be read. What is known is in it |

**`repo_base_claim <base volume> copying|writing`** — in `sandbox-common.sh`, so part B builds it and
part A calls it: nobody copies from a base while somebody writes to it. It first puts on record, in
this home and for this Docker, that this process does the one or the other, and only then looks for
others: records whose process lives, and running containers with the label
`ai-containers.base-copying=<volume>` or `ai-containers.base-writing=<volume>`, which each container that
does such a thing carries. So of two that begin at one moment at least one sees the other. Any number
may copy at once; whoever writes is alone. Nothing is started before it says 0.

| Status | Meaning |
|---|---|
| 0 | go on. It holds until `repo_base_release <base volume>`, or until the process is gone |
| 1 | somebody is at it; the claim is withdrawn, and `BASE_HOLDER` says who, for the message |
| 2 | it cannot be told, since Docker gives no answer or nothing can be recorded; withdrawn, treat it as 1 |

`copies_ensure_repo` calls it with `copying`, right before it makes a volume, and `repo.sh` with `writing`
for `sync`, `reset`, where it seeds a base anew, and for `rm`: Docker would make an empty volume of the
name for a copy that begins just then. `repo_base_release` is always 0; the launch's EXIT trap calls it
with `--all`. Two homes on one Docker do not see each other's records: a limit, and the page says so.

**What part B passes on:** `COPIES_OF` holds `@<repository>` for each one that the launch names, beside
the folders. `copies_repos` gives `@bookstore` as the original of such a copy. The container gets the
labels, and `AI_CONTAINER_COPIES` the places, that it gets today.

**Tests that matter most**, because a wrong answer costs work:

- each kind of unfinished work in a volume; a set that holds only a volume; one of a folder and a
  volume, with work in only one of them; each caller of `_copies_list`;
- a launch stopped at each step of making one; `repo.sh sync` during the copying; a base whose `.git`
  is gone, which must end the launch;
- a volume that Docker's own commands deleted; another Docker; another home's label; a stopped
  container that still has the volume; a clock in Docker's machine that is behind;
- settings, hooks, a `config.worktree` and another `.git` that one container planted and the next one
  must not have; a `.git` that is a file;
- a set that an older launcher meets; and that a launch with copies off runs the same `docker run` as
  before, byte for byte.

On a Mac by hand: how long the first launch of the morning takes.
