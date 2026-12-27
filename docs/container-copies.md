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
  container bookstore-1 ──▶  set 1:  specs (main)   bookstore (feat/PRD-12-4)
  container bookstore-2 ──▶  set 2:  specs (main)   bookstore (main)
  container bookstore-3 ──▶  set 3:  specs (main)   bookstore (feat/PRD-12-3)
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
- git on your machine. The oldest version that this was tested with is 2.34, the one of Ubuntu 22.04. `git --version` shows yours.

**The three values:**

| `SANDBOX_COPIES` | What each container gets its own copy of |
|---|---|
| `off`, or not set | Nothing. All containers share your folders. |
| `specs` | The specs repository (`SPECS_PATH`). The project folder stays shared. Take this one when your project is very big. |
| `on` | The specs repository and the project folder (`SANDBOX_WORKDIR`). |

Any other value stops the launch with a message.

**Where you can set it:**

- In `sandbox.local.env`: for you, in this project.
- In `sandbox.env`: for everybody who uses this project, if your team keeps that file in git.
- Before the command, for one launch only: `SANDBOX_COPIES=on ./runme.sh`.

**One more folder.** Folders that you mount with `EXTRA_MOUNTS` stay shared. If you want each container to have its own copy of one of them too, write `:copy` after it:

```
EXTRA_MOUNTS="~/dev/ui:copy ~/dev/lib:ro"
```

The mark works with `specs` and with `on`. If copies are off, the folder is mounted as usual, and an agent can write to it. The launch then says that the mark had no effect.

<!-- CHECK(copies): the path of a marked folder in the container (/workspace/ui, without a number?), from docker inspect of a launch with SANDBOX_COPIES=on and this EXTRA_MOUNTS -->

## A day with three containers

The project in this example is `~/dev/bookstore`, and the specs are in `~/dev/specs`. The default branch of both is `main`. Copies are on.

**Morning: start the first container.** Open a terminal on your machine:

```bash
cd ~/dev/bookstore/.ai-containers
./runme.sh
```

The launch makes set 1, says so in a line that starts with `COPIES:`, and starts the container.

<!-- CHECK(copies): paste the output of the very first ./runme.sh of a project with SANDBOX_COPIES=on, from COPIES: to the prompt -->

In the container, your project is at `/workspace/bookstore-1`. The number is the number of the set. The prompt shows `bookstore-1` too, so you always see which set you are in. The specs are at `/workspace/specs`, as always.

**Start the second container.** Open a second terminal, and type the same command:

```
$ ./runme.sh
COPIES: set 1 is in use by bookstore-1-48211
COPIES: set 2, new: specs, bookstore (6 s)
```

<!-- CHECK(copies): paste the real output of the second ./runme.sh while the first container runs -->

The first line says why you do not get set 1: the container `bookstore-1-48211` has it. The second line says that set 2 is new, which repositories are in it, and how long it took to make them. You can start the third container in the same way.

You did not have to prepare anything. The agent in each container can now switch branches, commit and run tests, and the other two see nothing of it.

**Work, and open a pull request.** In container 1, the agent makes a branch and commits. Then you or the agent push it:

```bash
git switch -c feat/PRD-12-4
git commit -am "Search by author"
git push origin HEAD
```

Then open the pull request on the web page of your git server, as you always do.

(Write `git push origin HEAD`, not `git push -u`. The settings of a repository are read-only in a container, so git cannot remember what `-u` asks for.)

**See what each set is doing.** On your machine, in the `.ai-containers` folder of the project:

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

<!-- CHECK(copies): paste the real output of ./copies.sh list in this state; the design also promises the folder of each set, which its table does not show -->

At this moment, container 1 still runs. Container 2 has ended, and nothing is left in set 2, so set 2 is free. Container 3 has ended too, but two commits in set 3 are not pushed.

**The pull request is merged.** In container 1, go back to the default branch, get the merged state, and delete your branch:

```bash
git switch main
git pull
git branch -d feat/PRD-12-4
```

<!-- CHECK(copies): paste the output of these three commands in a real container; .git/config is read-only there, so git branch -d may also say that it cannot write it -->

If git says that the branch is `not fully merged`, look at the pull request. If your server made one new commit out of all your commits ("squash and merge"), git cannot see that your work is in `main`. When the page of the pull request says that it is merged, delete the branch with `git branch -D feat/PRD-12-4`. If it is not merged, keep the branch.

If the agent made a branch in `/workspace/specs` too, do the same there.

If you use the Shipwright plugins for Claude Code, `/workflows-core:after-merge` does this cleaning for you.

Now end the agent, and leave the container with `exit`. Nothing unfinished is left in set 1, so set 1 is **free**.

**Start the next piece of work.** The same command again:

```
$ ./runme.sh
COPIES: set 3 holds unfinished work (bookstore: feat/PRD-12-3, 2 commits not
        pushed) and is left alone. To go on there: ./runme.sh --copy 3
COPIES: set 1: specs, bookstore
```

<!-- CHECK(copies): paste the real output of ./runme.sh with set 1 free and set 3 unfinished -->

You get set 1 again. It is not made anew, so this is quick. Before the prompt appears, each repository that stands on its default branch gets what is new on the server. (If that fails, one line says so: see [Troubleshooting](troubleshooting.md#the-newest-state-could-not-be-fetched).)

Set 3 is left alone, because there is unfinished work in it. The launch tells you how to go on there.

**In short:**

- `./runme.sh` gives you the free set with the lowest number. If no set is free, it makes a new one.
- A set with unfinished work is never given to another container, and it is never removed without a question.
- A set does not become free just because a pull request was merged on the server. Somebody has to delete the branch in the set. If the container has already ended, start it again with `./runme.sh --copy` and the number of the set, delete the branch, and leave.

## What counts as unfinished

A set is free when no launch has it, and **every** repository in it is finished. If one of these is true for one of its repositories, the set is not free. To do something about it, start a container with this set (`./runme.sh --copy 3`), and type the commands there, in the folder of that repository:

| What is in the set | What you can do about it |
|---|---|
| A changed file that is not committed | Commit and push it. Or, if you do not want it, take it back: `git restore <file>`. |
| A new file that git does not know | Commit it, delete it, or add its name to `.gitignore`. |
| A stash | `git stash pop`, then commit. Or, if you do not need it: `git stash drop`. |
| A merge, a rebase, a cherry-pick or something like it that is half done | `git status` says which one, and gives you the command to finish it and the command to stop it. |
| A commit that is not on the server | `git push origin HEAD`. (A push to a remote that is only a folder in the container does not count: that folder is gone when the container ends.) |
| A branch besides the default one, pushed or not | When it is merged: `git switch main`, `git pull`, `git branch -d <branch>`. |
| No branch is checked out (git calls this "detached HEAD") | If you made commits there: `git switch -c <new branch>`, then push. If not: `git switch main`. |
| A file `index.lock` or `HEAD.lock` in `.git`, left by a git that was killed | Make sure that no git runs in this set any more. Then delete the file. |
| Any of these in a second checkout (`git worktree`) or in another repository inside the copy | Go into that folder, and finish the work there. Then remove the folder, as described below. |
| Something that could not be checked | See [Troubleshooting](troubleshooting.md#container-copies). |

<!-- CHECK(copies): "No branch is checked out" is a ruling of the controller for copies-lib.sh and is not in the design's list; prove it with ./copies.sh list on such a set -->

**Why does a pushed branch count?** Nothing would be lost. But you will probably come back to it, for example when somebody comments on the pull request. So the set waits for you.

**Second checkouts.** Agents like to make a second checkout with `git worktree`, for example in `.claude/worktrees/`. That folder is often ignored by git, so `git status` does not show the work in it. The launcher looks there too. When the work is finished and pushed, remove the checkout in the container that made it: `git worktree remove .claude/worktrees/<name>`, and then delete its branch.

After that container has ended, this is no longer possible from inside a container: git says `Resource busy`. Then push everything that you need from this set, and remove the whole set with `./copies.sh rm`. The next launch makes a new one.

<!-- CHECK(copies): git worktree remove in a container of the same session, and in one started later with --copy (AGENTS.md says Resource busy); whether the set can be freed then in a way other than removing it: the design does not say -->

**Files that git ignores do not count.** A changed `.env`, a local database or `node_modules` do not keep a set from being free. They stay in the set, and the next container that gets this set finds them there. They are only lost when the set is removed, and you see a list of them before that.

**What nobody can see.** If you delete a branch that was never pushed, or throw commits away with `git reset`, the launcher takes it that you wanted this. It does not warn you about these commits.

## Going back to a set

```bash
./runme.sh --copy 3
```

This starts a container with set 3 as it is: your branch, your changes, your ignored files. Nothing is updated in a repository that stands on another branch than the default one. To get the newest `main` into your branch, do it yourself in the container: `git fetch origin`, then `git merge origin/main`.

Claude Code keeps its conversations for each folder. Your project is at `/workspace/bookstore-3` again, so `claude --continue` goes on with the conversation of this set.

| Command | What it does |
|---|---|
| `./runme.sh` | Takes the free set with the lowest number, or makes a new one. |
| `./runme.sh --copy 3` | Takes set 3, with everything that is in it. It also works when copies are off for the project. If another container has set 3, the launch stops and says so. |
| `./runme.sh --copy new` | Always makes a new set. |
| `./runme.sh --no-copies` | Works in your own folders this time, as if copies were off. |

You can add the network mode as usual, for example `./runme.sh --copy 3 restricted`.

An old `runme.sh` does not pass these arguments on. In a new one, the last line is `./sandbox.sh "$@"`. If yours ends in another way, use `sandbox.sh` in the same folder: `./sandbox.sh --copy 3`.

<!-- CHECK(copies): paste what an old runme.sh (launcher template 1) leads to with --copy 3 -->
<!-- CHECK(copies): paste the refusal of ./runme.sh --copy 3 while a container has set 3 -->

## Looking and tidying

`copies.sh` lies beside `runme.sh`, in the `.ai-containers` folder of your project. Run it there, on your machine. It shows the sets of that project only.

| Command | What it does |
|---|---|
| `./copies.sh list` | Shows every set: who has it, the branches, and what is unfinished. |
| `./copies.sh list --sizes` | The same, with the size of each set. |
| `./copies.sh rm 3` | Removes set 3. You can give several numbers: `./copies.sh rm 3 5`. |
| `./copies.sh gc` | Offers to remove all free sets. It never offers a set with unfinished work. |

**Before a set is removed, you see what you would lose.** `rm` lists everything that is unfinished in the set, and the ignored files that are new or have changed since the set was made. Then it asks. If you say no, nothing happens. A set that a container has is never removed.

<!-- CHECK(copies): paste ./copies.sh rm 3 with two commits not pushed and a changed .env, answered with no -->
<!-- CHECK(copies): paste ./copies.sh gc with one free set and one unfinished set; does it list the changed ignored files of a free set before it asks? -->
<!-- CHECK(copies): paste ./copies.sh list --sizes; does the size on a Mac count blocks that a copy shares with the original? -->

You do not have to tidy up every day. There is no limit on the number of sets, and a free set is used again by the next launch. From the fourth set on, a launch that makes a new one tells you how many sets there are and how much space they take.

<!-- CHECK(copies): paste the line about the number and the size of the sets that a launch prints when it makes set 4 -->

Please do not delete the folder of a set by hand. `./copies.sh rm` looks first; the Finder and `rm -rf` do not.

If you remove, move or rename the whole project, use `project.sh`. It takes care of the sets as well: see [Managing projects](multiple-projects.md#a-project-with-container-copies).

## What a copy holds

A new copy looks like a fresh clone of your repository that is ready to work with.

**In the copy:**

- The complete history, with all branches and tags of the server, as your own folder knew them. The default branch is checked out.
- `origin`, which is the same server address as in your own folder. `git pull` and `git push` work on the default branch at once.
- The settings and hooks of the repository (`.git/config`, `.git/hooks`), and your private ignore list (`.git/info/exclude`).
- The files that git ignores, such as `.env`, `node_modules` and `.venv`. So the project runs at once, without a new `npm install`.
- Submodules, the content of Git LFS files, and the key of git-crypt, as far as your own folder has them.

**Not in the copy, because it is yours:**

- Your changes that are not committed, new files that git does not know, and your stashes.
- Your own branches. If you want a container to go on with your branch, push it first. Then, in the container: `git fetch origin`, and `git switch <branch>`.

All this stays in your own folder, unchanged.

**Not in the copy, for other reasons:**

- Other repositories and second checkouts (`git worktree`) that lie in a folder that git ignores. A `NOTE:` names the first one.
- The content of `.ai-containers`. The folder is there, but it is empty and read-only. So always start containers from your own project folder, never from a copy.
- The branches of other remotes than `origin`, and git notes.
- The dates of folders and of the files that git knows: they are new. The access lists of macOS do not come along either. An ignored file keeps its date and its permissions.

When a copy has to do without something else, the launch says so in a line that starts with `NOTE:` or `WARNING:`. Read these lines.

**A copy without the ignored files.** If they are very many, or if you do not want them in a container, set this in `sandbox.local.env`:

```
SANDBOX_COPIES_IGNORED=off
```

It counts for copies that are made from now on. An agent then has to install the packages of the project itself.

**What stays shared.** Nothing is copied in these cases, and the launch says so in one line for each folder:

- The folder is not a git repository, or it has no remote named `origin`. Nothing could bring the work back to you.
- The folder is only a part of a repository, for example one directory of a big one.
- You also attached this repository with `REPOS`, or it is a repo volume (`@name`).

`DOCS_PATH`, `VAULT_PATH`, `ARCHITECTURE_REPO_PATH` and `EXTRA_MOUNTS` without `:copy` stay shared as well. There is one exception: if one of them names your project folder, it leads to the copy.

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

The folder must not lie in one of your repositories, and not in a folder that a container can write to. On a Mac with Colima, it must be in your home directory, because Colima shows nothing else to the containers unless you set that up. On Windows, keep it in the Linux file system of WSL, where the usual place already is.

Sets in the old place do not move with this setting. Finish them and remove them before you change it.

## Speed and disk space

All numbers were measured on one Mac: M1 Max, macOS 27.2.1, disk with APFS (the usual one). The repository takes 422 MB: 5,806 files and a long history.

**Making a new copy:**

| Repository | Time |
|---|---|
| The repository alone | 2.3 to 2.4 s |
| With a `node_modules` of 11,152 files | 5.1 to 5.3 s |
| With 3,000 small `__pycache__` folders | 10.9 to 11.1 s |
| The last one, with `SANDBOX_COPIES_IGNORED=off` | 2.9 to 3.1 s |

What takes time is the number of ignored files, not the size of the history. You wait for this only when a set is new.

**Disk space:** one copy of this repository takes 120 MB on that Mac, not 422 MB. APFS stores the history only once, until somebody changes it. Btrfs and XFS on Linux can do this too. The usual disk format of Ubuntu, ext4, cannot: there, each copy takes its full size.

**Looking whether a set is free:** the launcher looks at a set when its container ends, and remembers the answer. At the next launch it only checks that nothing in the set has changed since. That took 0.17 to 0.28 s for each copy. If something has changed, for example because you edited a file there, it has to look at the whole copy again:

| Repository | Usually | The first time after Docker's virtual machine has started |
|---|---|---|
| 5,806 files | 0.5 to 0.7 s | 18 s |
| The same, with 30,000 ignored files | 1.7 to 1.8 s | 15 s |
| 50,000 files | 1.9 to 2.2 s | 70 s |

(Colima 0.10.3 with 8 CPUs and 16 GiB, Docker 29.5.2.)

**Linux** has no virtual machine between Docker and your files, so looking at a copy is much faster there.

<!-- CHECK(copies): numbers for Linux on a real Linux machine: making a copy on a disk that shares blocks (btrfs, XFS) and on ext4, and judging one. The measurements file has judging only in the Linux VM of the same Mac, on the VM's own disk: 0.05, 0.13 and 0.19 s -->

**Getting the newest state** at the start of a container takes as long as a `git fetch`. It stops after 30 seconds if the server does not answer, and the container starts anyway.

## Moving over from copies made by hand

Perhaps you already have copies that you made yourself: `~/dev/bookstore`, `~/dev/bookstore2`, `~/dev/bookstore3`, and the same for the specs. In the end you keep one folder of each repository, and the launcher makes the copies.

Take your time with this. You delete no folder before step 6, and the old folders do no harm if you leave them where they are.

**1. End the containers that work in your copies.** `docker ps` shows which ones run.

**2. Push what is unfinished, in every copy.** Commit what you want to keep, and push each branch: `git push origin <branch>`. Do this in the folder that you will keep, too. A container will not see your own branches there, only what is on the server.

**3. Choose the folder of each repository that you keep.** From now on this is your original. Point the settings at it:

- `SPECS_PATH` names the specs folder that you keep. Look in your shell profile (`~/.zshrc` or `~/.bashrc`) and in the project's `sandbox.local.env`. If both set it, the one in the profile counts.
- `SANDBOX_WORKDIR` names the project folder that you keep. If the `.ai-containers` folder that you start from lies in that folder, there is nothing to do: the usual value `..` is right.

**4. Switch copies on, and start a container.** This is described in [Switching it on](#switching-it-on). Work with it for a day or two. Go on with the next step only when you are happy with it.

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

**What happens if I press Ctrl-C while a copy is being made?**
The next launch removes the half copy and makes it again. Your own folder is not affected.

**Do I have to use a pull request?**
No. A set is free when everything is on the server and no branch besides the default one is left. How you get there is up to you.

**Can one project use copies and another one not?**
Yes. Each project has its own setting and its own sets.

**Can I switch it off again?**
Yes: `SANDBOX_COPIES=off`. Your sets stay where they are. You can still go back to one with `./runme.sh --copy 3`, and `./copies.sh list` still shows them.

## Limits

- **Only git brings work back.** Nothing is synchronised between the sets and your own folders by itself.
- **Repo volumes are not copied yet.** A repository that you attach as `@name`, for example `SANDBOX_WORKDIR=@app` or `SPECS_PATH=@specs`, stays shared, and the launch says so. `:rwcopy` works as before: [Repositories, volumes and mounts](repos-and-mounts.md#which-way-to-take).
- **A Python `.venv` holds the path where it was made.** In a set the project has another path, so make the `.venv` again there. See [Troubleshooting](troubleshooting.md#container-copies).
- **A copy shows the ignored files as they are at that moment.** Do not start a new set while `npm install` or a build runs in your own folder. Files can be missing then.
- **File names that differ only in upper and lower case,** such as `Readme.md` and `README.md` in one folder, are one file for the usual disk of a Mac. A set with such a repository works, but it never becomes free. The launch says so.
- **On a Windows drive (`/mnt/c`), the launcher does not remember its answers.** Keep the copies in the Linux file system of WSL.
- **The containers still share other things:** the home folder of their [container group](groups.md) with its logins and caches, and your git server.

---

[← Documentation index](README.md)
