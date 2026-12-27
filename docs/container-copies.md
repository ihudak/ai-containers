# Container copies: each container works in a copy of its own

You can run several containers of one project at the same time. With container copies switched on, each container gets its own copy of your project folder, and of your specs repository if you use one. No container changes the files under another one.

Copies are off until you switch them on. You need one line in one file.

On this page: [what it solves](#what-it-solves) · [switching it on](#switching-it-on) · [a day with three containers](#a-day-with-three-containers) · [what counts as unfinished](#what-counts-as-unfinished) · [going back to a set](#going-back-to-a-set) · [looking and tidying](#looking-and-tidying) · [what a copy holds](#what-a-copy-holds) · [where the copies are](#where-the-copies-are-and-how-to-open-them) · [speed and disk space](#speed-and-disk-space) · [moving over from copies made by hand](#moving-over-from-copies-made-by-hand) · [questions and answers](#questions-and-answers) · [limits](#limits)

## What it solves

Without copies, all containers work in the same folders on your machine:

```
  container 1 ──┐
  container 2 ──┼──▶  ~/dev/specs        one folder, one branch at a time
  container 3 ──┘     ~/dev/bookstore    one folder, one branch at a time
```

A folder can have only one branch checked out. When the agent in container 1 switches to another branch, the files change for containers 2 and 3 as well, in the middle of their work. And when two containers use git at the same moment, git can stop one of them because the other one holds a lock.

With copies, each container has folders of its own:

```
  container bookstore-1 ──▶  set 1:  specs (main)   bookstore (feat/PRD-12-3)
  container bookstore-2 ──▶  set 2:  specs (main)   bookstore (fix/readme)
  container bookstore-3 ──▶  set 3:  specs (main)   bookstore (main)
                               │ ▲
                      git push │ │ git pull
                               ▼ │
                       your git server (GitHub, GitLab, ...)
                               ▲ │
                      git push │ │ git pull
                               │ ▼
  you, on your machine ───▶  ~/dev/specs   ~/dev/bookstore
```

This page uses three words:

- The **original** is your own folder, for example `~/dev/bookstore`. The launcher (`runme.sh` and the scripts beside it) only reads it. It never changes anything there.
- A **copy** is a complete git repository of its own, made from the original. It shares nothing with the original.
- A **set** is all the copies that one container works in. Sets belong to a project and have numbers: 1, 2, 3 and so on. A running container has one set, and no other container can have that set at the same time.

Work gets from one set to another, and to your own folders, in the way it gets from one person to another: commit, push, pull.

## Switching it on

On your machine:

```bash
cd ~/dev/bookstore/.ai-containers
$EDITOR sandbox.local.env
./runme.sh
```

In the editor, add this line to the file, and save it:

```
SANDBOX_COPIES=on
```

That is all. From now on, each `./runme.sh` in this project gives its container a set.

**What you need first:**

- A project that is set up for ai-containers ([Getting started](getting-started.md)). If you set it up some time ago, bring it up to date first: run `./sync-to-projects.sh` in your ai-containers folder.
- Your project folder, and your specs folder if you have one, must each be a git repository with a remote named `origin`. The command `git remote -v` shows the remotes. A folder without this is not copied. It stays shared, and the launch says so.
- git 2.32 or newer on your machine. `git --version` shows yours.

**The three values:**

| `SANDBOX_COPIES` | What each container gets its own copy of |
|---|---|
| `off`, or not set | Nothing. All containers share your folders. |
| `specs` | The specs repository (`SPECS_PATH`). The project folder stays shared. Take this one when your project is very big. |
| `on` | The specs repository and the project folder (`SANDBOX_WORKDIR`). |

Any other value stops the launch with a message.

**Where you can set it:**

- In `sandbox.local.env`: for you, in this project, on this machine.
- In `sandbox.env`: for everybody who uses this project, if your team keeps that file in git.
- Before the command, for one launch only: `SANDBOX_COPIES=on ./runme.sh`.

**One more folder.** Folders that you mount with `EXTRA_MOUNTS` stay shared. If you want each container to have its own copy of one of them too, write `:copy` after it:

```
EXTRA_MOUNTS="~/dev/ui:copy ~/dev/lib:ro"
```

In the container, this copy is at `/workspace/ui`, the usual place. Only the project folder gets a number.

The mark works with `specs` and with `on`. If copies are off, the folder is mounted as usual, and an agent can write to it. The launch then says that the mark has no effect.

## A day with three containers

This is a real day, recorded on a Linux machine. The project is `~/dev/bookstore`, the specs are in `~/dev/specs`, and the default branch of both is `main`. Copies are on. The user is called `dev`. Some lines are left out: those that every launch prints (`READ-ONLY:` and hints), and most of what git says.

**Start the first container.** Open a terminal on your machine, go to `~/dev/bookstore/.ai-containers`, and start:

```
$ ./runme.sh
COPIES: set 1, new: specs, bookstore (3 s)
Container name: bookstore-1-2097188
dev@7d6657f37e24:/workspace/bookstore-1$ git switch -c feat/PRD-12-3
```

The launch made set 1. It says which repositories are in it, and how long it took to make the copies. (The very first launch with copies also builds a small helper image. That happens once, and took about 10 seconds on this machine.)

In the container, your project is at `/workspace/bookstore-1`. The number is the number of the set, so the prompt always shows you which set you are in. The specs are at `/workspace/specs`, as always.

The agent makes a branch, works, and commits. Then you or the agent push it:

```bash
git push origin feat/PRD-12-3
```

(Do not write `git push -u`. The settings of a repository are read-only in a container, so git cannot remember what `-u` asks for.)

Now you can open the pull request on the web page of your git server, as you always do.

**Start the second container.** The first one still runs. Open a second terminal, and type the same command:

```
$ ./runme.sh
COPIES: set 1 is in use by bookstore-1-2097188
COPIES: set 2, new: specs, bookstore (2 s)
Container name: bookstore-2-2104485
dev@cd4bd9960ea2:/workspace/bookstore-2$ git switch -c fix/readme
```

The first line says why you do not get set 1: the container `bookstore-1-2097188` has it. So you get a new set.

You did not have to prepare anything. The agent in each container can now switch branches, commit and run tests, and the other one sees nothing of it.

**Leave the containers.** The agent in the second container pushes its branch `fix/readme`. The agent in the first one makes one more commit, and does not push it. Then you end both agents, and leave both containers with `exit`.

When a container ends, the launcher looks whether anything is unfinished in its set. If there is, the last line says so:

```
COPIES: set 1 holds unfinished work (bookstore: feat/PRD-12-3, 1 commit not pushed). To go on there: ./runme.sh --copy 1
```

<!-- CHECK(copies): this line comes from sandbox.sh with a stand-in for docker; it is younger than the recorded day. Waits for a run with real Docker (part 11) -->

**Start the next piece of work.** The same command again:

```
$ ./runme.sh
COPIES: set 1 holds unfinished work (bookstore: feat/PRD-12-3, 1 commit not pushed) and is left alone. To go on there: ./runme.sh --copy 1
COPIES: set 2 holds unfinished work (bookstore: fix/readme) and is left alone. To go on there: ./runme.sh --copy 2
COPIES: set 3, new: specs, bookstore (2 s)
Container name: bookstore-3-2111564
```

Nobody uses sets 1 and 2 at this moment. But there is work in them, so they are not given to anybody else. In brackets you see what is unfinished: in set 1 the branch `feat/PRD-12-3` with a commit that is not pushed, in set 2 the branch `fix/readme`. That one is pushed, but it is not merged yet, and you will probably come back to it.

**Go back to set 1,** and push the commit that was forgotten:

```
$ ./runme.sh --copy 1
COPIES: set 1: specs, bookstore
Container name: bookstore-1-2119663
COPIES: bookstore-1 was left as it is: it is on feat/PRD-12-3, not on main
dev@60bc933613cd:/workspace/bookstore-1$ git push origin feat/PRD-12-3
```

The third line is about the update. At each start, the launcher brings a repository up to date if it stands on its default branch. Your branch is your work, so nothing is changed there.

**Both pull requests are merged,** and the branches are deleted on the server. Go back once more, and clean up:

```
$ ./runme.sh --copy 1
COPIES: set 1: specs, bookstore
Container name: bookstore-1-2125975
COPIES: bookstore-1 was left as it is: it is on feat/PRD-12-3, not on main
dev@a183c1b47496:/workspace/bookstore-1$ git switch main; git pull --prune; git branch -d feat/PRD-12-3
Switched to branch 'main'
...
Fast-forward
...
Deleted branch feat/PRD-12-3 (was dece0ad).
```

These three commands go back to the default branch, get what was merged, and delete your branch. (The dots stand for more lines of git.) Git may also say `could not write config file`. That is no problem: the settings are read-only in a container, and the branch is deleted all the same.

Do the same in set 2. If an agent made a branch in `/workspace/specs`, do it there too.

If git says that the branch is `not fully merged`, look at the pull request. If your server made one new commit out of all your commits ("squash and merge"), git cannot see that your work is in `main`. When the page of the pull request says that it is merged, delete the branch with `git branch -D feat/PRD-12-3`. If it is not merged, keep the branch.

If you use the Shipwright plugins for Claude Code, `/workflows-core:after-merge` does this cleaning for you.

**All sets are free again,** because nothing was left in set 3 when its container ended. Start three containers, in three terminals. The third one shows this:

```
$ ./runme.sh
COPIES: set 1 is in use by bookstore-1-2137960
COPIES: set 2 is in use by bookstore-2-2141407
COPIES: set 3: specs, bookstore
Container name: bookstore-3-2144727
COPIES: bookstore-3 was brought up to date: 5 new commits on main
```

The sets are not made anew, so this is quick. And set 3 has what was merged in the meantime. If there is nothing new, nothing is said.

**In short:**

- `./runme.sh` gives you the free set with the lowest number. If no set is free, it makes a new one.
- A set with unfinished work is never given to another container, and it is never removed without a question.
- A set does not become free just because a pull request was merged on the server. Somebody has to delete the branch in the set. If the container has already ended, start it again with `./runme.sh --copy` and the number of the set, delete the branch, and leave.

## What counts as unfinished

A set is free when no launch has it, and **every** repository in it is finished. If one repository is not, the launch names it, and says why. This table explains the words. To do something about it, start a container with this set (`./runme.sh --copy 1`), and type the commands there, in the folder of that repository:

| The launch says | What it means | What you can do |
|---|---|---|
| `2 files changed` | Files have changes that are not committed. | Commit and push them. Or, if you do not want them, take them back: `git restore <file>`. |
| `1 new file` | There is a file that git does not know. | Commit it, delete it, or add its name to `.gitignore`. |
| `1 stash` | Somebody used `git stash`. | `git stash pop`, then commit. Or, if you do not need it: `git stash drop`. |
| `rebase half done`, `merge half done` and the like | A command of git was begun and not finished. | `git status` gives you the command to finish it, and the command to stop it. |
| `1 commit not pushed` | A commit is not on the server. | `git push origin HEAD` |
| `fix/readme`, or another name of a branch | There is a branch besides the default one. It can be pushed already. | When it is merged: `git switch main`, `git pull`, `git branch -d <branch>`. |
| `stands on no branch` | No branch is checked out. Git calls this "detached HEAD". | If you made commits there: `git switch -c <new branch>`, then push. If not: `git switch main`. |
| `1 commit of (left behind) not pushed` | Somebody made a commit while no branch was checked out, and then went to a branch. No branch has this commit. | See [Troubleshooting](troubleshooting.md#a-set-never-becomes-free). |
| `index.lock left by a git that was stopped` | A git was killed while it wrote. | Make sure that no git runs in this set any more. Then delete the file: `rm .git/index.lock`. |
| any of these, and then `in .claude/worktrees/review` or another folder | The work is in a second checkout, or in another repository inside the copy. | Go into that folder, and finish the work there. For a second checkout, see below. |
| `not checked:` and a reason | The launcher could not look at everything. | See [Troubleshooting](troubleshooting.md#a-set-never-becomes-free). |

<!-- CHECK(copies): once feat/copies-fixes is merged, the line names the commit: "1 commit of (left behind) 1a2b3c4d5e6f not pushed" -->

**Why does a pushed branch count?** Nothing would be lost. But you will probably come back to it, for example when somebody comments on the pull request. So the set waits for you.

**Second checkouts.** Agents like to make a second checkout with `git worktree`, for example in `.claude/worktrees/`. That folder is often ignored by git, so `git status` does not show the work in it. The launcher looks there too.

When the work is finished, the way depends on the container:

- In the same container that made the checkout: `git worktree remove .claude/worktrees/review`, and then `git branch -d review/x`.
- In a container that you started later: git cannot remove the folder there. Do not try, because it can leave half of the folder behind. Type these two commands instead. The first one takes the second checkout off its branch, the second one deletes the branch:

```bash
git -C .claude/worktrees/review checkout --detach origin/main
git branch -D review/x
```

`git branch -D` does not ask whether the branch is merged, so look at the pull request first. After this, a folder with the files of `main` stays behind. It does no harm, and it does not keep the set from being free.

A second checkout must lie **inside** the copy. The launcher cannot look at one that lies somewhere else in the container, for example in `/workspace` itself. A set with such a checkout never becomes free. Push what you need, and remove the set with `./copies.sh rm`.

**Files that git ignores do not count.** A changed `.env`, a local database or `node_modules` do not keep a set from being free. They stay in the set, and the next container that gets this set finds them there. They are only lost when the set is removed, and you see a list of them before that.

<!-- CHECK(copies): .claude/settings.local.json, which Claude Code writes in a container, counts as an ignored file too, once feat/copies-fixes is merged (ruling 43); at 8cd5502 it is still "1 new file" where no ignore file names it -->

**What nobody can see.** If you delete a branch that was never pushed, or throw commits away with `git reset`, the launcher takes it that you wanted this. It does not warn you about these commits.

## Going back to a set

```bash
./runme.sh --copy 3
```

This starts a container with set 3 as it is: your branch, your changes, your ignored files. A repository that stands on another branch than the default one is not updated. To get the newest `main` into your branch, do it yourself in the container: `git fetch origin`, then `git merge origin/main`.

Claude Code keeps its conversations for each folder. Your project is at `/workspace/bookstore-3` again, so `claude --continue` goes on with the conversation of this set.

| Command | What it does |
|---|---|
| `./runme.sh` | Takes the free set with the lowest number, or makes a new one. |
| `./runme.sh --copy 3` | Takes set 3, with everything that is in it. It also works when copies are off for the project. |
| `./runme.sh --copy new` | Always makes a new set. When copies are off for the project, it works as with `SANDBOX_COPIES=on` for this launch. |
| `./runme.sh --no-copies` | Works in your own folders this time, as if copies were off. |

You can add the network mode as usual, for example `./runme.sh --copy 3 restricted`.

If another container has the set, or if there is no such set, the launch stops:

```
ERROR: set 1 is in use by bookstore-1-48211. End that first, or take another set: ./runme.sh --copy new
```

```
ERROR: there is no set 9. There are: 1 2. To make one: ./runme.sh --copy new
```

**An old `runme.sh` does not pass these arguments on.** Look at the last line of yours. In a new one it is `./sandbox.sh "$@"`. If the `"$@"` is missing, `./runme.sh --copy 3` starts without `--copy 3`: when copies are on, a `NOTE:` tells you so and gives you the line to use, but when copies are off, it works in your own folders and says nothing. Use `sandbox.sh` in the same folder, with the network mode and the folder: `./sandbox.sh --copy 3 restricted ..`

## Looking and tidying

`copies.sh` lies beside `runme.sh`, in the `.ai-containers` folder of your project. Run it there, on your machine. It shows the sets of that project only.

| Command | What it does |
|---|---|
| `./copies.sh list` | Shows every set: who has it, the branches, and what is unfinished. |
| `./copies.sh list --sizes` | The same, with the size of each set. |
| `./copies.sh rm 3` | Removes set 3. You can give several numbers: `./copies.sh rm 3 5`. |
| `./copies.sh gc` | Offers to remove all free sets. It never offers a set with unfinished work. |

```
$ ./copies.sh list
SET  CONTAINER          REPOSITORY  BRANCH         STATE
1    bookstore-1-48211  specs       main           in use
                        bookstore   feat/PRD-12-4  in use
2    -                  specs       main           free
                        bookstore   main           free
3    -                  specs       main           free
                        bookstore   feat/PRD-12-3  2 commits not pushed
```

<!-- CHECK(copies): this table is the design's; paste the real output of ./copies.sh list, with the folder of each set. Waits for part 8 -->

**Before a set is removed, you see what you would lose.** `rm` lists everything that is unfinished in the set, and the ignored files that are new or have changed since the set was made. Then it asks. If you say no, nothing happens. A set that a container has is never removed.

<!-- CHECK(copies): paste ./copies.sh rm 3 with two commits not pushed and a changed .env, answered with no. Waits for part 8 -->
<!-- CHECK(copies): paste ./copies.sh gc with one free set and one unfinished set; it lists the changed ignored files too, also with --yes (ruling 30). Waits for part 8 -->
<!-- CHECK(copies): paste ./copies.sh list --sizes, and what it says about shared blocks. Waits for part 8 -->

You do not have to tidy up every day. There is no limit on the number of sets, and a free set is used again by the next launch. From the fourth set on, a launch that makes a new one tells you how many there are:

```
COPIES: this project has 4 sets now, which take up to 2 MB. ./copies.sh list shows them, and ./copies.sh gc offers to remove the free ones
```

It says "up to" because some disks store the same data only once for several copies: see [Speed and disk space](#speed-and-disk-space).

Please do not delete the folder of a set by hand. `./copies.sh rm` looks first; the Finder and `rm -rf` do not.

If you remove, move or rename the whole project, use `project.sh`. It takes care of the sets as well: see [Managing projects](multiple-projects.md#a-project-with-container-copies).

## What a copy holds

A new copy looks like a fresh clone of your repository that is ready to work with.

**In the copy:**

- The complete history, with all branches and tags of the server, as your own folder knew them. The default branch is checked out, and is brought up to date when the container starts.
- `origin`, which is the same server address as in your own folder. `git pull` and `git push` work on the default branch at once.
- The settings and hooks of the repository (`.git/config`, `.git/hooks`), and your private ignore list (`.git/info/exclude`).
- The files that git ignores, such as `.env`, `node_modules` and `.venv`. So the project runs at once, without a new `npm install`.
- Submodules, the content of Git LFS files, and the key of git-crypt, as far as your own folder has them.

**Not in the copy, because it is yours:**

- Your changes that are not committed, new files that git does not know, and your stashes.
- Your own branches. If you want a container to go on with your branch, push it first. Then, in the container: `git fetch origin`, and `git switch <branch>`.

All this stays in your own folder, unchanged.

**Not in the copy, for other reasons:**

- Other repositories and second checkouts (`git worktree`) that lie in a folder that git ignores. A `NOTE:` names the first of the repositories.
- The content of `.ai-containers`. The folder is there, but it is empty and read-only. (If your team keeps `.ai-containers` in git, its files are there, read-only as well.) So always start containers from your own project folder, never from a copy.
- The branches of other remotes than `origin`, and git notes.
- The dates of folders and of the files that git knows: they are new. The access lists of macOS and Linux do not come along either. A folder that has such a list is open to its owner alone in the copy. An ignored file keeps its date and its permissions.

When a copy has to do without something else, the launch says so in a line that starts with `NOTE:` or `WARNING:`. Read these lines.

**A copy without the ignored files.** If they are very many, or if you do not want them in a container, set this in `sandbox.local.env`:

```
SANDBOX_COPIES_IGNORED=off
```

It counts for copies that are made from now on. An agent then has to install the packages of the project itself.

**What stays shared.** Some folders are not copied, and the launch says why in one line for each of them. For example:

```
COPIES: /home/you/dev/vault is shared, not copied: it is not a git repository
COPIES: /home/you/dev/alone is shared, not copied: it has no remote named origin, so nothing would bring the work back
COPIES: /home/you/dev/docs/sub is shared, not copied: it is a folder in a git repository, not the whole of it
COPIES: /home/you/dev/app is shared, not copied: it is attached as the repository app as well
COPIES: @lib is shared, not copied: it is a registered repository (@name), and those are not copied
```

`DOCS_PATH`, `VAULT_PATH`, `ARCHITECTURE_REPO_PATH` and `EXTRA_MOUNTS` without `:copy` stay shared as well, and nothing is said about them. There is one exception: if one of them names a folder that is copied, your project or your specs for example, it leads to the copy.

What a container can and cannot see of your own folders and of other sets is on the [security page](security.md#container-copies).

## Where the copies are, and how to open them

The copies are ordinary folders on your machine:

| On your machine | In the container of set 3 |
|---|---|
| `~/ai-containers-copies/bookstore/3/bookstore` | `/workspace/bookstore-3` |
| `~/ai-containers-copies/bookstore/3/specs` | `/workspace/specs` |

So the path is always: the folder for the copies, the project, the number of the set, the repository. If you have two projects with the same name, the folder of the second one gets an addition to its name.

You can open a copy in your editor, in the Finder or in Obsidian, also while its container runs. You see at once what the agent changes.

Three things to know:

- **A set that you only look at can still be free.** The next `./runme.sh` can take it, even if it is open in your editor.
- **What you change there counts.** If you change or add a file, the set is no longer free. Some programs add files by themselves: the Finder makes `.DS_Store`, and Obsidian makes a folder `.obsidian`. Put such names into the `.gitignore` of the repository, or into your own ignore file for git (usually `~/.config/git/ignore`). The launcher reads both.
- **Be careful with programs that run code from the folder.** An agent wrote there. [The security page](security.md#container-copies) says more.

**Another place.** Set it in `sandbox.local.env`, as a full path that begins with `/`:

```
SANDBOX_COPIES_DIR=/Users/me/work/copies
```

The folder must not lie in one of your repositories, and not in a folder that a container can write to. On a Mac with Colima, it must be in your home directory, because Colima shows nothing else to the containers unless you set that up. On Windows, keep it in the Linux file system of WSL, where the usual place already is. Do not let two users, or two WSL distributions, share one such folder: when one of them tidies up, the sets of the other are not protected.

Sets in the old place do not move with this setting. Finish them and remove them before you change it.

## Speed and disk space

You wait for three things: for the copies when a set is new, for the update when a container starts, and for the look at the set when it ends.

**On Linux,** measured on a machine with 12 processor threads that had other work to do as well, Docker 29.9.2, and a disk with btrfs. The project has 10,000 files, and 20,000 ignored files in 6,000 folders:

| | The set is ready | The prompt is there |
|---|---|---|
| First launch, the set is made | 13.4 s | 18.7 s |
| The set is taken again | 1.0 s | 4.9 s |
| The same, after something in it was changed from outside | 2.0 s | 5.8 s |

Leaving this container took 2.1 to 2.3 s. With a small project, the prompt was there after 2.5 s, and leaving took 1.0 s. Without copies, the same project took 2.6 to 2.8 s, and 0.3 s.

The update at the start was not yet part of this. In another run, with the update and in restricted mode, the prompt of a set that was taken again was there after 4.6 s when nothing was new, and after 5.6 s with 5 new commits.

<!-- CHECK(copies): Linux with ext4, where each copy is a full one: no number yet. Waits for part 11 -->

**On a Mac,** measured on an M1 Max with macOS 27.2.1 and a disk with APFS (the usual one). The repository takes 422 MB: 5,806 files and a long history. Making a new copy took:

| Repository | Time |
|---|---|
| The repository alone | 2.3 to 2.4 s |
| With a `node_modules` of 11,152 files | 5.1 to 5.3 s |
| With 3,000 small `__pycache__` folders | 10.9 to 11.1 s |
| The last one, with `SANDBOX_COPIES_IGNORED=off` | 2.9 to 3.1 s |

**What takes time is the number of ignored files and folders,** not the size of the history. A project with 7,800 ignored folders took 17 to 21 s for each new copy on the Linux machine, and 5 s with `SANDBOX_COPIES_IGNORED=off`.

**Looking whether a set is free.** The launcher looks at a set when its container ends, and remembers the answer. At the next launch it only checks that nothing in the set has changed since. If something has changed, for example because you edited a file there, it looks at the whole copy again. On a Mac, all files have to pass from macOS to Docker's virtual machine for this, and the first time after that machine has started is slow:

| Repository, on the Mac above | Nothing has changed | A new look | A new look, the first one after Docker's virtual machine has started |
|---|---|---|---|
| 5,806 files | 0.17 s | 0.5 to 0.7 s | 18 s |
| The same, with 30,000 ignored files | 0.28 s | 1.7 to 1.8 s | 15 s |
| 50,000 files | 0.25 s | 1.9 to 2.2 s | 70 s |

(Colima 0.10.3 with 8 processors and 16 GiB, Docker 29.5.2.) A look that takes more than 30 seconds is stopped, and the set then counts as not checked.

<!-- CHECK(copies): the look at a set was measured on the Mac before copy-judge.sh compared change times; measure it again through Colima. Waits for part 11 -->

**Getting the newest state** when a container starts takes as long as a `git fetch`. After 30 seconds without an answer it is stopped, and the container starts anyway. Ctrl-C stops it at once.

**Disk space:** one copy of the repository on the Mac takes 120 MB, not 422 MB. APFS stores the history only once, until somebody changes it. Btrfs and XFS on Linux can do this too. The usual disk format of Ubuntu, ext4, cannot: there, each copy takes its full size.

## Moving over from copies made by hand

Perhaps you already have copies that you made yourself: `~/dev/bookstore`, `~/dev/bookstore2`, `~/dev/bookstore3`, and the same for the specs. In the end you keep one folder of each repository, and the launcher makes the copies.

**You can do this machine by machine.** Your machines do not depend on each other. Each has its own sets, and they meet only on your git server. A machine that you have not switched works as before.

**You can take as long as you want.** The copies that you made by hand can stay beside the new sets. Nothing uses them, and nothing removes them.

### What one machine needs

1. **The new ai-containers.** In your ai-containers folder: `git pull`.
2. **The project brought up to date.** In the same folder: `./sync-to-projects.sh`.
3. **git 2.32 or newer.** `git --version` shows yours.
4. **The setting.** Add `SANDBOX_COPIES=on` to the `sandbox.local.env` of the project. Do not use `sandbox.env` for this: if your team keeps it in git, the setting would come to all machines at once.
5. **A new image.** You do not have to do anything for this: the next `./runme.sh` builds it before it starts the container. If you start with `./sandbox.sh`, run `./build.sh` first. With an old image everything works, but the copies are not brought up to date when the container starts.

Before you do steps 4 and 5, read the next part. Your unfinished work should be on the server first.

### Step by step, without losing work

You delete no folder before step 6.

**1. End the containers that work in your copies.** `docker ps` shows which ones run.

**2. Push what is unfinished, in every copy.** Commit what you want to keep, and push each branch: `git push origin <branch>`. Do this in the folder that you will keep, too. A container will not see your own branches there, only what is on the server.

**3. Choose the folder of each repository that you keep.** From now on this is your original. Point the settings at it:

- `SPECS_PATH` names the specs folder that you keep. Look in your shell profile (`~/.zshrc` or `~/.bashrc`) and in the project's `sandbox.local.env`. If both set it, the one in the profile counts.
- `SANDBOX_WORKDIR` names the project folder that you keep. If the `.ai-containers` folder that you start from lies in that folder, there is nothing to do: the usual value `..` is right.

**4. Switch copies on, and start a container.** This is described in [Switching it on](#switching-it-on). Work with it for as long as you want. Go on with the next step only when you are happy with it.

**5. Look into every old copy that you want to delete.** Go into the folder, for example with `cd ~/dev/bookstore2`, and run these commands:

```bash
git fetch --prune
git status --short --ignored
git --no-pager log --oneline HEAD --branches --tags --not --remotes
git --no-pager stash list
git worktree list
find . -name .git
git remote -v
```

You may delete the folder when all of this is true:

| Command | What you must see |
|---|---|
| `git fetch --prune` | No error. It asks the server what it has now. A line with `[deleted]` names a branch that the server no longer has. If you do not know that this branch was merged, find out first. |
| `git status --short --ignored` | No line that you still need. ` M` is a changed file, `??` is a new file, and `!!` is a file or folder that git ignores. An ignored file is on no server: look at each `.env`, database or note here. |
| `git log ...` | Nothing. Each line is a commit that is only in this folder. After a "squash and merge" you see commits here that are merged in another form. Check the pull request before you believe that. |
| `git stash list` | Nothing. Each line is a stash that is only in this folder. |
| `git worktree list` | One line: this folder. If there are more lines, they are checkouts of the same repository. Go to each of them, and run all these commands there too. The folder in the first line holds the history for all of them, so delete that one last. |
| `find . -name .git` | One line: `./.git`. Every other line is another repository or checkout inside this folder. Go there, and run all these commands there too. |
| `git remote -v` | The address of your git server. If you see a folder on your machine, then "pushed" only means "copied into that folder". Push from there to the server first. |

If one of these is not true, push or save what you find, and run the commands again.

**6. Delete the old copy.**

- If it has its own `.ai-containers` folder, it is a project of its own. First run `./project.sh rm ~/dev/bookstore2` in your ai-containers folder. It shows what it will remove, and asks: the setup, the image, and working copies in Docker volumes if there are any. Read that list. Your files in the folder stay. Before you do that, compare its `sandbox.local.env` and `sandbox.conf` with those of the project that you keep.
- If `.git` in the old copy is a file and not a folder, the copy is a checkout of another repository. Go to that repository (it is in the first line of `git worktree list`), and run `git worktree remove ~/dev/bookstore2` there. Git refuses if there are changed or new files. It does not warn you about ignored files.
- In all other cases, delete the folder.

If you made the folder that you keep with `git clone --shared` or `--reference`, it needs the files of another folder. Look at this before you delete that other folder: `cat .git/objects/info/alternates`. If there is no such file, all is well. If it names one of your old copies, run `git repack -a -d` in the folder that you keep, and then delete the file `.git/objects/info/alternates`.

You are not sure about one of your copies? Keep it. Nothing uses it any more, and you can delete it later.

## Questions and answers

**I changed something in my own folder. Why does the container not see it?**
With copies on, containers do not work in your folder. Commit and push your change, and then run `git pull` in the container.

**How do I get the work of a container into my own folder?**
The agent pushes its branch. Then, in your own folder: `git fetch`, and `git switch <branch>`. Or wait until it is merged, and run `git pull`.

**Can I have two containers in the same set?**
No. That is the situation this feature is there to avoid.

**I changed `.env` in my own folder. Do the sets get the new one?**
No. A copy gets the ignored files once, when it is made. Copy the new file into the sets that need it, for example:
`cp ~/dev/bookstore/.env ~/ai-containers-copies/bookstore/2/bookstore/.env`

**Two containers change the same specification. What happens?**
The same as with two people. Each works on a branch of its own, and git shows the conflict when the second one is merged.

**Why does Claude Code ask again whether I trust the folder?**
Each set has a path of its own, so Claude Code sees a new folder. It asks once for each set. For the same reason, each set has its own conversations and its own project memory. What Claude noted about the project in set 1, it does not know in set 2.

**What happens if I close the terminal, or restart my machine?**
Your files stay in the set. If the container has ended, the next launch sees that nobody has the set any more, and looks whether anything is unfinished in it. If the container still runs without its terminal, the set stays in use: `docker ps` shows the container, and `docker stop <name>` ends it.

**What happens if I press Ctrl-C?**
While a copy is being made: nothing is launched, and the next launch removes the half copy. Your own folder is not affected. During the update at the start: you get your prompt. A copy that is still waiting for the server stays as it was, and one line says so. A copy that is just being changed is finished first. While the launcher looks at the set at the end: the next launch looks again.

**Do I have to use a pull request?**
No. A set is free when everything is on the server and no branch besides the default one is left. How you get there is up to you.

**Can one project use copies and another one not?**
Yes. Each project has its own setting and its own sets.

**My tests need a git repository, and it is in git as a folder of the project. Why is no set ever free?**
A repository that is kept in git as ordinary files (a "bare" one, usually for tests) looks like one with work in it. The launcher cannot tell the two apart, so a set of such a project is never free. Go back to a set with `--copy`, or remove it with `./copies.sh rm` when you have finished.

**Can I switch it off again?**
Yes: `SANDBOX_COPIES=off`. Your sets stay where they are. You can still go back to one with `./runme.sh --copy 3`, and `./copies.sh list` still shows them.

## Limits

- **Only git brings work back.** Nothing is synchronised between the sets and your own folders by itself.
- **Repo volumes are not copied yet.** A repository that you attach as `@name`, for example `SANDBOX_WORKDIR=@app` or `SPECS_PATH=@specs`, stays shared, and the launch says so. `:rwcopy` works as before: [Repositories, volumes and mounts](repos-and-mounts.md#which-way-to-take).
- **If your team keeps `.ai-containers` in git,** a copy cannot be brought up to date once somebody changes a file there, because the folder is read-only in the container. [Troubleshooting](troubleshooting.md#a-copy-was-left-as-it-is-or-not-brought-up-to-date) says how to get a new copy.
- **A Python `.venv` holds the path where it was made.** In a set the project has another path, so make the `.venv` again there. See [Troubleshooting](troubleshooting.md#python-venv-names-the-old-path).
- **A copy shows the ignored files as they are at that moment.** Do not start a new set while `npm install` or a build runs in your own folder. Files can be missing then.
- **File names that differ only in upper and lower case,** such as `Readme.md` and `README.md` in one folder, are one file for the usual disk of a Mac. A set with such a repository works, but it never becomes free. The launch says so.
- **On a Windows drive (`/mnt/c`), the launcher does not remember its answers.** Keep the copies in the Linux file system of WSL.
- **The clock of your machine must be right.** If it is behind while you edit a file in a set that nobody has, and is put right later, the launcher can miss this change.
- **The containers still share other things:** the home folder of their [container group](groups.md) with its logins and caches, and your git server.

---

[← Documentation index](README.md)
