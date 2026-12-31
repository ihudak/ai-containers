# Container copies: each container works in a copy of its own

You can run several containers of one project at the same time. With container copies switched on, each container gets its own copy of your project folder, and of your specs repository if you use one. No container changes the files under another one.

Copies are off until you switch them on. You need one line in one file.

On this page: [what it solves](#what-it-solves) · [one rule](#one-rule-run-git-in-the-container) · [switching it on](#switching-it-on) · [a project with several repositories](#a-project-with-several-repositories) · [a day with three containers](#a-day-with-three-containers) · [what counts as unfinished](#what-counts-as-unfinished) · [going back to a set](#going-back-to-a-set) · [looking and tidying](#looking-and-tidying) · [what a copy holds](#what-a-copy-holds) · [where the copies are](#where-the-copies-are-and-how-to-open-them) · [repositories in Docker volumes](#repositories-in-docker-volumes), and [what deletes their copies](#what-deletes-a-copy-in-a-docker-volume) · [when a copy cannot be made](#when-a-copy-cannot-be-made) · [speed and disk space](#speed-and-disk-space) · [moving over from copies made by hand](#moving-over-from-copies-made-by-hand) · [questions and answers](#questions-and-answers) · [limits](#limits) · and on a page of their own: [a damaged .git, and the second wall](container-copies-more.md)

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
- A **set** is all the copies that one container works in. Sets belong to a project and have numbers: 1, 2, 3 and so on. A running container has one set, and no other container can have that set at the same time. In `./runme.sh --copy 3`, the 3 is the number of the set.

Work gets from one set to another, and to your own folders, in the way it gets from one person to another: commit, push, pull.

## One rule: run git in the container

**Look and edit on your machine. Run git in the container.** This holds for every copy. It also holds for your own folder as long as a container can write to it, for example when copies are off.

Why? Git writes into files in the folder `.git`: at a `git fetch` or a `git pull`, and at each commit. An agent can put a link there that leads to a file of yours, and git on your machine would then write into that file.

This means:

- **In a copy,** commit, pull and push in its container. To look with `git status`, `git log` or `git diff` is no problem. [More about this](#git-in-a-copy-on-your-machine).
- **Delete and rename branches in the container too,** also when your editor has a menu for it. Git then writes into the settings of the copy (`.git/config`). If this happens on your machine while the container runs, the container can change these settings as well, until it ends. This holds on Linux. A Mac does not let git write there. The same is true for `git config` and `git branch -u`.
- **In a folder of yours that is copied,** nothing changes. No container can write there, so use git there as always.
- **If a container works in your own folder,** because copies are off or the launch says `is shared, not copied`, wait until it has ended. The launcher then names links that are left in `.git`. If it names none, you can use git there again.

## Switching it on

**Before the first time,** look at these things once for each machine and project. All commands are typed on your machine:

1. Your project is set up for ai-containers: it has a folder `.ai-containers` ([Getting started](getting-started.md) says how to make it).
2. That folder is up to date. In your ai-containers folder, the one that you cloned from GitHub: `git pull`, and then `./sync-to-projects.sh`.
3. You have git 2.32 or newer: `git --version`.
4. Your project is a git repository with a remote named `origin`. The same is true for your specs, if you use a specs repository. `git -C ~/dev/bookstore remote -v` must show a line that begins with `origin`. A folder without this is not copied. It stays shared, and the launch says so. If your remote has another name, for example `upstream`, rename it while no container works in this folder: `git remote rename upstream origin`.
5. The address in this line must lead to a server. If you see a folder on your machine instead, such as `/home/you/git/bookstore.git`, no container can fetch from it or push to it. Give the repository an `origin` on a server first.
6. A container can log in to your git server, because work leaves a container only by `git push`. All containers of a project use the logins of its [group](groups.md), a home folder that they share. If you never pushed from a container, log in there once: [One-time login inside a fresh group](groups.md#one-time-login-inside-a-fresh-group). If the address of your `origin` begins with `git@` or `ssh://`, the container uses the SSH keys of the group, on your machine usually in `~/.ai-containers/default/.ssh`. This shows whether it works: start a container as you do today, and type `git ls-remote origin` in your project. It must list the branches of the server.
7. If agents make second checkouts in your project (`git worktree`), put the line `.claude/worktrees/` into its `.gitignore`, commit it, and push it. [Why](#second-checkouts).
8. What you are working on is committed on a branch, and pushed. Of your work, a copy has only what is on the server. Changes that are not committed, and branches that are not pushed, stay in your own folder.
9. On Linux, the agent has your own user number. This is always so, unless you set `SANDBOX_UID` to another one. A copy belongs to you, and an agent with another number may not be able to write in it, so such a launch is refused.

**Then switch it on.** First write one line into your own settings for this project. They are in the file `sandbox.local.env`, which is not in git. Open it, for example with `nano`:

```bash
cd ~/dev/bookstore/.ai-containers
nano sandbox.local.env
```

Add this line at the end of the file, and save it:

```
SANDBOX_COPIES=on
```

Then start a container:

```bash
./runme.sh
```

That is all. After an update of ai-containers, the first launch builds a new image, which takes some minutes. Then the launch says `COPIES: set 1, new:` and the names of your repositories. From now on, each `./runme.sh` in this project gives its container a set.

If your specs are in a repository of their own, `SPECS_PATH` must name it, as without copies. Set it in your shell profile, or in the same file, for example `SPECS_PATH=~/dev/specs`. If both set it, the one in the profile counts. `echo $SPECS_PATH` shows what the profile says.

**The three values:**

| `SANDBOX_COPIES` | What each container gets its own copy of |
|---|---|
| `off`, or not set | Nothing. All containers share your folders. |
| `specs` | The specs repository (`SPECS_PATH`), and what has the mark `:copy`. The project folder stays shared. Take this one when your project is very big. |
| `on` | The same, and the project folder (`SANDBOX_WORKDIR`). |

Any other value stops the launch with a message.

With `on`, the project folder has the number of the set in its name: `/workspace/bookstore-1`. With `specs` it does not, since it is no copy. Then only the name of the container has the number.

**Where you can set it:**

- In `sandbox.local.env`: for you, in this project, on this machine.
- In `sandbox.env`: for everybody who uses this project, if your team keeps that file in git.
- Before the command, for one launch only: `SANDBOX_COPIES=on ./runme.sh`.

**One more folder.** Folders that you mount with `EXTRA_MOUNTS` stay shared. If you want each container to have its own copy of one of them too, write `:copy` after it:

```
EXTRA_MOUNTS="~/dev/ui:copy ~/dev/lib:ro"
```

In the container, this copy is at `/workspace/ui`, the usual place. Only the project folder gets a number.

Before you take the mark away again, finish the work in that copy. Without the mark, a container does not get this copy any more, also not with `--copy`. If there is still work in it, the launch says so, and how to get it back: `set 2 has a copy of /home/you/dev/ui as well, which this launch does not name. To have it too, add /home/you/dev/ui:copy to EXTRA_MOUNTS`. The same can happen with your specs, if a launch does not know `SPECS_PATH`.

The mark works with `specs` and with `on`. If copies are off, the folder is mounted as usual, and an agent can write to it. The launch then says that the mark has no effect.

### A project with several repositories

Perhaps your project has several repositories side by side, and `.ai-containers` lies in a folder of its own. For example:

```
~/dev/shop/workspace/shop-admin/.ai-containers    you start containers here
~/dev/shop/shop-admin                             the main repository
~/dev/shop/shop-backend                           agents commit here too
~/dev/shop/shop-api                               and here
~/dev/shop/shop-docs                              agents only read here
```

Then this is the `sandbox.local.env`:

```
SANDBOX_COPIES=on
SANDBOX_WORKDIR=~/dev/shop/shop-admin
SPECS_PATH=~/dev/specs
EXTRA_MOUNTS="
  # agents commit here: each container gets its own copy
  ~/dev/shop/shop-backend:copy
  ~/dev/shop/shop-api:copy
  # these are only read
  ~/dev/shop/shop-docs:ro
"
```

(In such a list, a comment needs a line of its own.)

- `SANDBOX_COPIES=on` copies the main repository and the specs.
- Write `:copy` after every other repository in which agents commit.
- Write `:ro` after a repository that they only read.
- Without a mark, a repository stays shared, and all containers write in the same folder.

The launch says `COPIES: set 1, new: specs, shop-admin, shop-backend, shop-api`. This is what the container of set 1 has:

| In the container | What it is |
|---|---|
| `/workspace/shop-admin-1` | A copy of the main repository. Only this one has the number of the set. |
| `/workspace/shop-backend`, `/workspace/shop-api`, `/workspace/specs` | Copies, at the usual places. |
| `/workspace/shop-docs` | Your own folder, read-only. |

On your machine, the copies of this set are together in `~/ai-containers-copies/shop-admin/1/`.

**All copies of a set belong together.** The set is free only when every repository in it is finished. A branch in `shop-backend` holds the whole set, also when nobody touched the others.

**Every set has all of these copies.** For folders on a Mac, and on Linux with btrfs or XFS, this takes little space. (For [repositories in Docker volumes](#repositories-in-docker-volumes) it never does.) With ext4, which Ubuntu and WSL use, each copy takes its full size: see [Disk space](#speed-and-disk-space).

**Several folders `.ai-containers`.** Perhaps you start containers from more than one of them, for example one for `shop-admin` and one for `shop-backend`. Two things to know:

- Each has its own sets, with copies of all its repositories. Four of them, with five repositories each and two sets, make 40 copies. On a Mac, and with btrfs or XFS, this costs little. With ext4, each of the 40 takes its full size. `./copies.sh list --sizes` shows only the sets of the `.ai-containers` folder in which you run it, so run it in each. `./copies.sh gc` in each removes free sets, and `SANDBOX_COPIES_IGNORED=off` helps if you have large ignored folders.
- Use only one of them for each main repository. Two would both have a folder `/workspace/shop-admin-1`, and in one [group](groups.md) they share a home. Then `claude --continue` in one container can go on with the conversation of the other one.

If you made numbered clones for this until now, such as `shop-backend0` to `shop-backend5`, you do not need them any more: [Moving over](#moving-over-from-copies-made-by-hand).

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

The agent makes the branch, works, commits, and pushes. If you do it yourself, these are the commands, in the container:

```bash
git add <files>
git commit -m "Search by author"
git push origin feat/PRD-12-3
```

(Name the branch each time, and leave out `-u`: [why](#getting-a-branch-into-a-set).)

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

The agent in this container works, commits, and pushes its branch too: `git push origin fix/readme`.

**Leave the containers.** The agent in the first container makes one more commit, and forgets to push it. You end both agents, and leave both containers: type `exit`.

When a container ends, the launcher looks whether anything is unfinished in its set. If there is, the last line says so:

```
COPIES: set 1 holds unfinished work (bookstore: feat/PRD-12-3, 1 commit not pushed). To go on there: ./runme.sh --copy 1
```

**Start the next piece of work.** The same command again:

```
$ ./runme.sh
COPIES: set 1 holds unfinished work (bookstore: feat/PRD-12-3, 1 commit not pushed) and is left alone. To go on there: ./runme.sh --copy 1
COPIES: set 2 holds unfinished work (bookstore: fix/readme, all pushed, branch remains) and is left alone. To go on there: ./runme.sh --copy 2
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

The line with `was left as it is` is about the update. At each start, the launcher brings a repository up to date if it stands on its default branch. Your branch is your work, so nothing is changed there.

When you have pushed, leave this container with `exit`.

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

These three commands go back to the default branch, get what was merged, and delete your branch. (The dots stand for more lines of git. If git also prints `error: could not`, and names the config file: [that does no harm](#getting-a-branch-into-a-set).)

If an agent made a branch in `/workspace/specs`, do the same there: `cd /workspace/specs` first. Then leave the container with `exit`. This time nothing unfinished is named at the end, because set 1 is free.

Do the same in set 2: `./runme.sh --copy 2` on your machine, then in the container `git switch main; git pull --prune; git branch -d fix/readme`, and `exit`.

If git says that the branch is `not fully merged`, read [this](#a-branch-that-git-calls-not-fully-merged) before you delete it.

If you use the Shipwright plugins for Claude Code, `/workflows-core:after-merge` does this cleaning for you.

**All sets are free again.** You have left the third container with `exit` too, and there was nothing in set 3. Now start three containers, in three terminals, with `./runme.sh` in each. The third one shows this:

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

A set is free when no launch has it, and **every** repository in it is finished. If one repository is not, the launch names it in brackets, and says why. `./copies.sh list` uses nearly the same words. **The line of a launch can be short.** Then it ends with `and perhaps more: ./copies.sh list`. That command always shows everything. Look there before you delete a branch. If more than four sets have unfinished work, the launch names three of them, and says how many more there are.

This table explains the words. To do something about it, start a container with this set (`./runme.sh --copy 1`), and type the commands there, in the folder of that repository:

| The launch says | What it means | What you can do |
|---|---|---|
| `2 files changed` | Files have changes that are not committed. | Commit and push them. Or, if you do not want them, take them back: `git restore <file>`. |
| `1 new file` | There is a file that git does not know. | Commit it, delete it, or add its name to `.gitignore`. If it is `.claude/` with a second checkout in it, do not delete it: [see below](#second-checkouts). |
| `1 stash` | Somebody used `git stash`. | `git stash pop`, then commit. Or, if you do not need it: `git stash drop`. |
| `rebase half done`, `merge half done` and the like | A command of git was begun and not finished. | `git status` gives you the command to finish it, and the command to stop it. |
| `1 commit not pushed`, or `1 commit of feat/isbn not pushed` | A commit of this branch is not on the server. | First look whether there was a pull request for this branch, and whether it is merged. If not: `git push origin <branch>`. If it is, do not push: [read this first](#a-branch-that-git-calls-not-fully-merged). |
| `fix/readme, all pushed, branch remains`, or another name of a branch | There is a branch besides the default one, and its commits are on the server. | When it is merged: `git switch main`, `git pull`, `git branch -d <branch>`. |
| `main has 1 commit that is not on origin's main`, or `1 commit of main not pushed` | Somebody made a commit on `main` itself, and not on a branch. With the first words, it is on another branch of the server. With the second ones, it is on no server yet. | [Give it a branch, and take `main` back](#commits-on-main-itself). |
| `a link in its .git: FETCH_HEAD`, or another name | Something in `.git` leads to another file on your machine. An agent may have made it. | Run no git in this copy on your machine. [Troubleshooting](troubleshooting.md#warnings-about-copies) says what to do. |
| `stands on no branch` | No branch is checked out. Git calls this "detached HEAD". | If you made commits there: `git switch -c <new branch>`, then push. If not: `git switch main`. |
| `1 commit of (left behind) 1a2b3c4d5e6f not pushed` | Somebody made a commit while no branch was checked out, and then went to a branch. No branch has this commit. The line gives its id. | See [Troubleshooting](troubleshooting.md#a-set-never-becomes-free). |
| `index.lock left by a git that was stopped` | A git was killed while it wrote. | Make sure that no git runs in this set any more. Then delete the file: `rm .git/index.lock`. |
| any of these, and then `in .claude/worktrees/review` or another folder | The work is in a second checkout, or in another repository inside the copy. | Go into that folder, and finish the work there. For a second checkout, [see below](#second-checkouts). |
| `.ai-containers/sandbox.conf changed on this computer, where no container sees it` | Somebody changed a file in the copy's own `.ai-containers`, on your machine. The containers have [another folder](#the-folder-ai-containers-in-a-copy) there. | If you need the change, make it in your own project folder. Then remove this set when nothing else is in it: `./copies.sh rm 1`. |
| `.ai-containers/sandbox.sh has a second name (a hard link) outside of this set, or in a closed folder` | A program has tied two equal files together. | [Make them two files again](#two-names-for-one-file). |
| `not checked:` and a reason | The launcher could not look at everything. | See [Troubleshooting](troubleshooting.md#a-set-never-becomes-free). |

**Why does a pushed branch count?** Nothing would be lost. But you will probably come back to it, for example when somebody comments on the pull request. So the set waits for you.

### Commits on main itself

In a copy, `main` should be the same as `main` on the server. If somebody commits on `main` itself, the copy cannot be brought up to date any more. The set is not free then, because the next container would start on these commits. This is also so when they are on another branch of the server.

Give the commits a branch of their own, and take `main` back to what the server has. Type this in the container, in the folder of that repository:

```bash
git switch -c <new branch> main
git branch -f --no-track main origin/main
```

Nothing gets lost: the commits are on the new branch, and changes that are not committed stay as they are. `./copies.sh list` prints the same two commands if the commits are on the server already.

Then the new branch is like every other one: push it with `git push origin <new branch>`, and make a pull request. If you do not need it, go back and delete it. This is right if the commits are on another branch of the server, or if they are only the old form of a `main` that somebody rewrote there (a "force push"): `git switch main`, `git branch -D <new branch>`.

If your team works on `main` directly, do this instead: `git pull --no-rebase origin main`, then `git push origin main`. But not if `main` was rewritten on the server: this would bring the old commits back.

### A branch that git calls not fully merged

Some servers make one new commit out of all your commits when they merge a pull request ("squash and merge"). Then your work is in `main`, but git does not know it. `git branch -d` says `not fully merged`, and the launch says `1 commit not pushed`.

Before you delete such a branch, make sure that nobody added something after the merge. Type all commands in the container of this set:

1. Look at the page of the pull request. It must say that it is merged.
2. Look at the last commit of your branch: `git log -1 feat/PRD-12-3`. Is it in the list of commits on that page?

If it is in the list, delete the branch: `git switch main`, then `git branch -D feat/PRD-12-3`. Do not push it, or the deleted branch comes back on the server.

If it is **not** in the list, somebody made it after the merge, and it is only here. Put it on a new branch, push that, and make a new pull request:

```bash
git switch -c <new branch> feat/PRD-12-3
git push origin <new branch>
```

**Deleted too early?** Git printed the last commit when it deleted the branch, for example `(was dece0ad)`. As long as the set is there, `git branch rescue dece0ad` brings it back, as a branch with the name `rescue`.

### Second checkouts

Agents like to make a second checkout with `git worktree`, for example in `.claude/worktrees/`. The launcher looks for work there too, also when git ignores that folder and `git status` says nothing about it.

**Let git ignore the folder.** Put `.claude/worktrees/` into the `.gitignore` of your project, once, best before you switch copies on. If git does not ignore it, the second checkout itself counts as `1 new file`, and the set is never free while it is there. In a set that you have already, this line helps. Type it in the container, in the folder of the repository:

```bash
echo .claude/worktrees/ >> .git/info/exclude
```

**When the work in a second checkout is finished,** and committed and pushed, the way depends on the container:

- In the same container that made the checkout: `git worktree remove .claude/worktrees/review`, and then `git branch -d review/x`.
- In a container that you started later, git cannot remove the folder. Do not try, and do not delete it by hand: half of it stays behind, and then the set is held by `files changed`. Type these two commands instead, in the folder of the repository:

```bash
git -C .claude/worktrees/review checkout --detach origin/HEAD
git -C .claude/worktrees/review branch -D review/x
```

The first one takes the second checkout off its branch, the second one deletes the branch. You do not have to know the names: `./copies.sh list` prints both commands for you, ready to copy, and the `echo` line from above where the set has files that git does not know.

Perhaps an agent has tried `git worktree remove` already. Then files are missing, and the set is held by `files changed`. This brings them back: `git -C .claude/worktrees/review restore .`

`branch -D` does not ask whether the branch is merged, so look at the pull request first. After this, a folder with the files of the default branch stays behind. If git ignores it, it does no harm, and it does not keep the set from being free.

A second checkout must lie **inside** the copy. The launcher cannot look at one that lies somewhere else in the container, for example in `/workspace` itself. A set with such a checkout never becomes free. Push what you need, and remove the set with `./copies.sh rm`.

When you leave a container in which a second checkout was made, you can see `WARNING: the session made .git files or links in a writable mount`. A second checkout has such a file. The warning is there because git on your machine would follow it: see item 8 on the [security page](security.md#security-model-restricted-mode).

### A submodule that the copy does not have

A copy has the submodules that were checked out in the original when it was made. In all copies, `git submodule update --init` cannot add another one: it says `could not write config file .git/config`, since the settings are read-only in a container. With the address in the command it works. Type this in the container, in the folder of the repository. Here the submodule is called `parts`, and its address stands in the file `.gitmodules`:

```bash
git -c submodule.parts.url=<address> submodule update parts
```

**After that, no other container gets this set by itself.** The settings and hooks of the submodule, in `.git/modules/parts`, are what this container left there, and git would go by them in the next container too. The launcher has none of its own for this submodule. This is the same for copies in folders and in Docker volumes. `./copies.sh list` says `not checked: ".git/modules/parts" is a git directory that the copy was not made with`. You can do one of these:

- **Go on in this set:** `./runme.sh --copy 3`. You have the submodule as it was left, and the launch names its git directory. If you did not expect a submodule there, look at its settings and hooks first: `cat -v .git/modules/parts/config` and `ls -l .git/modules/parts/hooks`, in the container.
- **Take the submodule away again, before you leave the container that added it.** When everything in it is pushed, type these two commands there: `git submodule deinit -f parts` and `rm -rf .git/modules/parts`. Then the set is free. In a later container this works only for a copy in a Docker volume. For a copy in a folder it ends with `Read-only file system`, because the launch protects the settings and hooks of every repository that it finds in a folder.
- **Remove the set,** when everything in it is pushed: `./copies.sh rm 3`. The next launch makes a new one.

If you need the submodule in every set, check it out in the original. New sets then have it.

### What does not count

**Files that git ignores do not count.** A changed `.env`, a local database or `node_modules` do not keep a set from being free. The same is true for `.claude/settings.local.json`, where Claude Code writes down what you allowed it. These files stay in the set, and the next container that gets this set finds them there. They are only lost when the set is removed, and you see a list of them before that.

**What nobody can see.** If you delete a branch that was never pushed, or throw commits away with `git reset`, the launcher takes it that you wanted this. It does not warn you about these commits. It also does not see a new tag, if the commit under it is on the server already. If you need the tag, push it from the container: `git push origin <tag>`.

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

Sometimes the first message says `in use by a launch` and names no container. Then a container of this set is just starting, or it has just ended and the launcher still looks at the set. Wait a moment, and try again.

**An old `runme.sh` does not pass these arguments on.** Look at the last line of yours. In a new one it is `./sandbox.sh "$@"`. If the `"$@"` is missing, `./runme.sh --copy 3` starts without `--copy 3`. When copies are on, a `NOTE:` tells you so. When copies are off, it works in your own folders and says nothing.

`./sync-to-projects.sh` replaces an old `runme.sh` by itself, but not one that somebody has edited. Mend that one once: open it in an editor, and write `./sandbox.sh "$@"` in the place of the line that starts `sandbox.sh`. If that line had a network mode or a folder in it, for example `./sandbox.sh restricted ..`, write them into `sandbox.local.env`: `SANDBOX_MODE=restricted` and `SANDBOX_WORKDIR=..`. The `NOTE:` gives you these lines. Until then you can start without `runme.sh`, in the `.ai-containers` folder of your project:

```bash
./sandbox.sh --copy 3
```

All lines of a launch, and of `./copies.sh`, name the command that works in your project.

### Getting a branch into a set

This is the way to go on with a branch that you pushed from somewhere else, and also to look at a branch of a colleague. In the container, in the folder of the repository:

```bash
git fetch origin
git switch feat/search
```

Git prints two lines with `error: could not`, which name the config file, and then `set up to track`. You can ignore all three. The errors do no harm: the settings of a repository are read-only in a container. The last line is not true, for the same reason: git cannot remember which branch of the server belongs to yours. `git push -u` prints the same lines, and when you delete a branch, git can print such an error too: the branch is deleted all the same. So leave out `-u`, and name the branch when you pull and push:

```bash
git pull origin feat/search
git push origin feat/search
```

The branch then belongs to this set, and keeps it from being free. If you only wanted to look, go back and delete it: `git switch main`, `git branch -D feat/search`. The branch on the server stays.

## Looking and tidying

`copies.sh` lies beside `runme.sh`, in the `.ai-containers` folder of your project. Run it there, on your machine, in a terminal of its own. Docker must run. It shows the sets of that project only.

| Command | What it does |
|---|---|
| `./copies.sh list` | Shows every set: who has it, the branches, what is unfinished, and its folder. It changes nothing. |
| `./copies.sh list --sizes` | The same, with the size of each set. |
| `./copies.sh rm 1` | Removes set 1, also when something in it is unfinished. You can give several numbers: `./copies.sh rm 1 3`. It always shows what you would lose, and asks. |
| `./copies.sh gc` | Removes all free sets. It shows them, and asks. It never removes a set with unfinished work. |

**Look.** This is the state in the day above, just after the third container has started:

```
$ ./copies.sh list
SET  CONTAINER            REPOSITORY  BRANCH         STATE
1    -                    specs       main           free
                          bookstore   feat/PRD-12-3  1 commit not pushed
     /home/you/ai-containers-copies/bookstore/1
2    -                    specs       main           free
                          bookstore   fix/readme     all pushed, branch remains
     /home/you/ai-containers-copies/bookstore/2
3    bookstore-3-2111564  specs       main           in use
                          bookstore   main           in use
     /home/you/ai-containers-copies/bookstore/3
```

A set is free when **all** its lines say `free`. So here no set is free: set 1 has a commit that is not pushed, set 2 has a branch that was not deleted yet, and set 3 is in use.

You can also see these words:

| `STATE` | What it means |
|---|---|
| `not checked: ...` | The set could not be looked at, and the reason follows. Nobody knows what is in it, so it counts as unfinished. |
| `half made` | A launch was stopped while it made the copies. Nothing is lost: no container ever had them. The next launch clears them away. If some copies of the set were ready already, the list shows these as `free`, and below them a line such as `making webshop was stopped`. |
| `half removed` | Somebody stopped `rm` or `gc` in the middle. What was there is gone in part. The next launch clears the rest away. |
| `a launch` under `CONTAINER` | A container of this set is just starting, or has just ended. Wait a moment, and look again. |
| `?` under `CONTAINER` | Docker does not answer, so nobody can tell who has the set. Start Docker, and try again. |
| `put aside until this Mac is started anew` under `CONTAINER` | Nobody can use this set until you restart your Mac. The next launch takes another one. [Why](container-copies-more.md#the-second-wall). |

**Remove one set.** `rm` first lists everything that you would lose, and then asks. Only the word `yes` removes the set. With every other answer, nothing happens:

```
$ ./copies.sh rm 1
COPIES: looking for unfinished work; this can take up to 120 s for each set
Set 1, /home/you/ai-containers-copies/bookstore/1 (specs, bookstore): unfinished work
  bookstore, on feat/PRD-12-3:
    1 commit not pushed
    ignored files that are new or changed since the copy was made, or not in the original:
      .env
      local.db (not in the original)
      node_modules/: 214 new or changed
Remove set 1 with all that is in it? Type 'yes' to confirm: no
Aborted. Nothing was removed.
```

The 120 seconds in the first line are a limit. Usually it takes a second or two, and [longer on a Mac](#speed-and-disk-space).

How to read this list:

- First comes the unfinished work, for each repository. In the example it is one commit that is on no server.
- Then come files that git ignores. They never keep a set from being free, but they are gone with the set. Single files come first: `.env` was changed in this set.
- `(not in the original)` means that your own folder does not have this file. This may be the only one there is. Look at it before you say yes.
- A folder that git ignores as a whole, such as `node_modules/`, gets one line. The number says how many files and folders in it are new or changed.
- A repository with nothing to lose is not in the list. If the list is empty, the line of the set ends in `nothing unfinished`.

A set that a container has is not removed: `ERROR: set 3 is in use by bookstore-3-2111564, and stays`.

**Remove all free sets.** `gc` says of every other set why it is kept. In this example, the third container has ended, and left nothing behind:

```
$ ./copies.sh gc
COPIES: looking for unfinished work; this can take up to 120 s for each set
Kept:
  set 1: bookstore, on feat/PRD-12-3: 1 commit not pushed
  set 2: bookstore, on fix/readme: all pushed, branch remains
About to remove:
Set 3, /home/you/ai-containers-copies/bookstore/3 (specs, bookstore): nothing unfinished
Remove set 3 with all that is in it? Type 'yes' to confirm: no
Aborted. Nothing was removed.
```

If a set that it offers has changed ignored files, they are listed here too. With `./copies.sh gc --yes` nobody asks you. It still prints the list, but then the sets are gone, and the ignored files with them.

**While a question stands, you can still change your mind.** After your `yes`, and again before each set goes, the script looks whether something was written into the set since it made the list. If so, it stops: `ERROR: set 1 has changed since it was listed, so nothing is removed. Look at it and run this again`.

**How much space.** `./copies.sh list --sizes` writes the size behind each folder, for example `/home/you/ai-containers-copies/bookstore/1  (1.4M)`. On a Mac, and on Linux with btrfs or XFS, a set shares data with your own folder until somebody changes it. The size counts this data too, so removing a set can free less than it says.

**Warnings.** Below the list there can be a `WARNING:`, for example about settings that were not there when a copy was made. [Troubleshooting](troubleshooting.md#warnings-about-copies) says what each one means, and what to do.

You do not have to tidy up every day. There is no limit on the number of sets, and a free set is used again by the next launch. From the fourth set on, a launch that makes a new one tells you how many there are:

```
COPIES: this project has 4 sets now, which take up to 2 MB. ./copies.sh list shows them, and ./copies.sh gc offers to remove the free ones
```

Please do not delete the folder of a set by hand. `./copies.sh rm` looks first; the Finder and `rm -rf` do not. On a Mac, some files in it can also be locked, if a launch was killed. Then `rm` says `Operation not permitted`, and `./copies.sh rm` still works.

If you remove, move or rename the whole project, use `project.sh`. It takes care of the sets as well: see [Managing projects](multiple-projects.md#a-project-with-container-copies).

## What a copy holds

A new copy looks like a fresh clone of your repository that is ready to work with.

**In the copy:**

- The history, with all branches and tags of the server, as your own folder knew them. The default branch is checked out, and is brought up to date when the container starts. (If your own folder has only a part of the history, from `git clone --depth`, the copy has the same part. In the container, `git fetch --unshallow` gets the rest.)
- `origin`. In the container it has the same server address as in your own folder, and `git pull` and `git push` work on the default branch at once.
- The settings and hooks of the repository (`.git/config`, `.git/hooks`), and your private ignore list (`.git/info/exclude`). The container has all of them. If you open the copy on your machine, git finds only a few of the settings there: see [below](#git-in-a-copy-on-your-machine).
- The files that git ignores, such as `.env`, `node_modules` and `.venv`. So the project runs at once, without a new `npm install`. They are the ones of your own folder, just as they are at that moment. Nobody checks them or cleans them up.
- Submodules, the content of Git LFS files, and the key of git-crypt, as far as your own folder has them.

**Not in the copy, because it is yours:**

- Your changes that are not committed, new files that git does not know, and your stashes.
- Your own branches. If you want a container to go on with your branch, push it first. Then [get it in the container](#getting-a-branch-into-a-set).

All this stays in your own folder, unchanged.

**Not in the copy, for other reasons.** Most projects have nothing of this. If yours has, the launch says so in a line with `NOTE:` or `WARNING:`. Read these lines.

| Left out | What you can do about it |
|---|---|
| Other repositories, and second checkouts (`git worktree`), in a folder that git ignores | Clone them again in the container, or mount them with `EXTRA_MOUNTS`. |
| The folders of other version control programs (`.hg`, `.svn`, `.jj` and the like) in a folder that git ignores | Get them again in the container, if you need them there. |
| Hooks that are links | They do not run in a container of this set. Put a file in the place of the link in your own folder, and make a new set. |
| Submodules inside submodules, submodules with an unusual name or place, and submodules whose commit your own folder does not have | The line gives you the command that gets them. Type it in the container. |
| Links inside `.git`, and ignored links that lead into your own folder or to a folder above it | If you made the link yourself, put what it leads to in its place. If not, remove the link, and nothing else. An agent may have made it. |
| Files that only your own ignore list names (`core.excludesFile` in your git settings), if that list lies in a folder that is closed while a copy is made, or on a Windows drive where it cannot be shown. (Nothing is said about a list that one of your settings files names through an include.) | Keep the list in your home folder. Or write the same lines into `.git/info/exclude` of your own folder. Then make a new set. |
| An ignored file that the default branch does not ignore, or where it has a file of its own | Copy it into the set if you need it, [in this way](#questions-and-answers). |
| Anything else that git on your machine would take for a repository, or that does not belong into `.git` | Look at it in your own folder. If you do not know it, a container may have made it. |
| What a filter makes of files, if the filter does not run or does not work | The files are there as git stores them. [The security page](security.md#what-runs-on-your-machine-when-a-copy-is-made) says which filters run. If the line says `the filter lfs did not run, since its program does not work`, the Git LFS on your machine is broken: mend it, and make a new set. |
| Files of Git LFS that your own folder does not have | `git lfs pull` in the container gets them. |
| Files in `.git` that are broken, if the files of the default branch do not need them | Only older commits, other branches or tags need them. [Make a fresh clone](container-copies-more.md#a-damaged-git) when you have time. |
| A part of the history: `the history does not go back to its start from each branch and tag` | A commit is missing or broken in your own folder. The files are all there. The same: [make a fresh clone](container-copies-more.md#a-damaged-git). |
| A folder that git ignores, if another disk is mounted there | Mount it with `EXTRA_MOUNTS`. |

These are left out as well, and nothing is said:

- The content of `.ai-containers`, unless your team keeps this folder in git: see [below](#the-folder-ai-containers-in-a-copy). Always start containers from your own project folder, never from a copy.
- The branches of other remotes than `origin`, and git notes.
- The dates of folders and of the files that git knows: they are new. The access lists of macOS and Linux do not come along either. A folder that has such a list is open to its owner alone in the copy. An ignored file keeps its date and its permissions.

**Folders that hide themselves come along.** Some tools make a folder and put a small `.gitignore` into it that hides everything there. Python and `uv` do this with a `.venv`, and Husky with `.husky/_`. `git status` does not show such a folder, so perhaps you do not know that you have it. One `NOTE:` names the first one, and says how many more there are: `in the copy, though no clone has them, since only a list of their own hides them: .husky/_`.

**There are limits.** You will probably never reach one. If you do, the launch says so.

| What | Limit | What happens |
|---|---|---|
| Single files that git ignores, in folders that it does not ignore as a whole | 100,000 | There is no copy. The message names the folder where most of them are. Ignore this whole folder with a line in `.gitignore`, on the default branch: then it counts as one. |
| Files in one folder that git ignores | 200,000 | This folder is not in the copy, with everything in it. |
| Ignored folders, one inside the other | 250 | What lies deeper is not in the copy. |
| Time for one copy | 60 minutes | There is no copy. `SANDBOX_COPIES_MINUTES` [gives it more time](#speed-and-disk-space). |

**When there is no copy at all:** a repository that borrows commits from another one on the same machine (`git clone --shared` or `--reference`) is not copied. The launch stops. A fresh clone solves this. All other reasons are in [When a copy cannot be made](#when-a-copy-cannot-be-made).

**A copy without the ignored files.** If they are very many, or if you do not want them in a container, set this in `sandbox.local.env`:

```
SANDBOX_COPIES_IGNORED=off
```

It counts for copies that are made from now on. An agent then has to install the packages of the project itself.

**A copy keeps the settings and hooks of the day when it was made.** If you change `.git/config` or a hook in your own folder, or the address of `origin`, the sets that are there do not get the change. A new set does: `./runme.sh --copy new`. Or remove the old one with `./copies.sh rm`, and launch again. If the address of `origin` has changed, the launch tells you: `has the origin that it was made with`.

**If you put another repository in the same place,** it gets a copy of its own. The launcher sees it by the address of `origin`, and a `NOTE:` says `is another repository than when set 1 was made`. The old copy stays on your disk, but no container gets it.

**What stays shared.** Some folders are not copied, and the launch says why in one line for each of them. For example:

```
NOTE: /home/you/dev/specs is shared, not copied: it is not a git repository. So every container works in the folder itself
NOTE: /home/you/dev/alone is shared, not copied: it has no remote named origin, so nothing would bring the work back. So every container works in the folder itself
NOTE: /home/you/dev/docs/sub is shared, not copied: it is a folder in a git repository, not the whole of it. So every container works in the folder itself
NOTE: @lib is shared, not copied: REPOS has it read-only. So every container works in the repository itself
```

If there is no folder that could be copied, for example with `SANDBOX_COPIES=specs` and no `SPECS_PATH`, the launch says `nothing is copied`, and why.

**In two cases the launch stops instead,** because you expect a copy: if the folder has the mark `:copy`, or if the launch needs a new copy of it, and another set has one already. A set that has its copy already still works.

`DOCS_PATH`, `VAULT_PATH`, `ARCHITECTURE_REPO_PATH` and `EXTRA_MOUNTS` without `:copy` stay shared as well, and nothing is said about them. There is one exception: if one of them names a folder that is copied, your project or your specs for example, it leads to the copy.

What a container can and cannot see of your own folders and of other sets is on the [security page](security.md#container-copies).

### The folder .ai-containers in a copy

In your own project, `.ai-containers` holds what you start on your machine. No container can write there. In a copy it is different, because git must be able to replace these files. So each set has a folder `.ai-containers` of its own for its containers:

- **If your team keeps `.ai-containers` in git,** the files are in it, and git works there as everywhere else: an agent can merge a change from the server, and it can change and commit these files itself. If not, the folder is empty at first.
- **It belongs to the set.** The next container of this set finds it as the last one left it. If something in it is not committed, the set is not free. `./copies.sh rm` lists it before it removes anything, and removes it with the set.
- **On your machine you do not see it.** If you open the copy, its `.ai-containers` is the one from the day when the copy was made. Nothing that a container writes gets there. The launch says so: `WRITABLE:  /workspace/bookstore-1/.ai-containers  (for this set alone, and nothing on your computer runs it; launch from your own folder)`.

What to know about it:

- **Git on your machine shows old files.** After a change came from the server, `git status` in the copy on your machine shows the files of `.ai-containers` as changed, although nobody changed them there. Do not commit in the copy on your machine: `git commit -a` would bring the old files back. [Run git in the container](#one-rule-run-git-in-the-container).
- **Do not edit this folder in the copy on your machine.** No container sees what you write there. The set is not free then, and the launch names the file: `.ai-containers/sandbox.conf changed on this computer, where no container sees it`. Make the change in your own project folder, or let the agent make it.
- **`git mv` cannot move a file into this folder or out of it:** `Invalid cross-device link`. Use `mv` and then `git add -A`.
- **`git stash -u` can stop halfway:** `failed to remove .ai-containers/: Device or resource busy`. This happens where git neither has this folder nor ignores it, for example on a branch from before your team took it into git. Everything is in the stash then, but your edits are still in the files too. Type `git reset --hard`, and go on. `git stash pop` brings back what is yours.
- **A second checkout (`git worktree`) in the copy has an `.ai-containers` of its own,** and that one is read-only in every container that starts later. If git stops there with `Read-only file system`, merge in the main folder of the repository instead.
- **Look at these files before you check out or merge a branch of an agent.** They run on your machine as soon as you switch your own folder to that branch. After a merge they run once you have done `git pull`. [This command](multiple-projects.md#container-copies-and-ai-containers-in-git) shows the changes. When a container ends, a `NOTE:` names the branches in its set that change this folder.

**Sometimes the folder stays read-only.** Then the launch says `is read-only in this container, since it could get none of its own`, and the reason:

| The reason | What it means |
|---|---|
| `it has a .git in it` | The folder is a submodule, or a repository is inside it. |
| `.ai-containers/logo.png goes through a filter, as git-lfs and git-crypt have one` | Git would need this program for each `git status`, and the container may not have it. |
| `it has a pipe or a device in it`, `its .gitattributes is no plain file`, or `its .git is not in order` | Git writes nothing of this kind. Look at the folder in the copy on your machine. |
| anything else, for example `No space left on device` | The files could not be copied. The next launch tries again. |

Such a container works as usual, but git cannot change these files in it. So a set does not take over a new version of them. Push what you need. Then, on your machine, type `git fetch` in your own folder, remove the set (`./copies.sh rm 1`), and launch again. The new set is made from what your own folder has fetched, so it has the new files. A branch can take them over in your own folder: switch to it, merge `main`, and push it. But [look at the branch first](multiple-projects.md#container-copies-and-ai-containers-in-git): while your own folder is on it, you start the launcher of this branch.

#### Two names for one file

Some programs save space: they look for equal files, and make one file with two names of them (a "hard link"). Your own `sandbox.sh` and the one in a set are equal. If such a program ties these two together, a container that changes its file changes yours too. The launcher looks for this. The set is not free then, and a launch with this set stops: `has a second name (a hard link) outside of that folder, or in a closed folder in it`.

Make them two files again. The launch gives you the command for this, in the line that begins with `To undo it:`. Copy that line without these words, and type it on your machine. It copies the whole folder, puts the copy in the place of the old one, and then removes the old one. So it works for all files at once, and what is in them stays the same.

Then tell that program to leave out the folder with the copies, `~/ai-containers-copies`.

## Where the copies are, and how to open them

The copies are ordinary folders on your machine. (Only copies of [repositories in Docker volumes](#repositories-in-docker-volumes) are not. You cannot open those here.)

| On your machine | In the container of set 3 |
|---|---|
| `~/ai-containers-copies/bookstore/3/bookstore` | `/workspace/bookstore-3` |
| `~/ai-containers-copies/bookstore/3/specs` | `/workspace/specs` |

So the path is always: the folder for the copies, the project, the number of the set, the repository. If you have two projects with the same name, the folder of the second one gets an addition to its name.

Beside the copies of a set there is a small file, `@needs-a-newer-ai-containers`. Leave it there. If you start an older version of ai-containers in your project, for example after you checked out an old branch, that version does not know [the set's own `.ai-containers`](#the-folder-ai-containers-in-a-copy). Because of this file it says that the set could not be checked, and leaves it alone.

You can open a copy in your editor, in the Finder or in Obsidian, also while its container runs. You see at once what the agent changes.

Three things to know:

- **A set that you only look at can still be free.** The next `./runme.sh` can take it, even if it is open in your editor.
- **What you change there counts.** If you change or add a file, the set is no longer free. Some programs add files by themselves: the Finder makes `.DS_Store`, and Obsidian makes a folder `.obsidian`. Put such names into the `.gitignore` of the repository, or into your own ignore file for git (usually `~/.config/git/ignore`). The launcher reads both.
- **Be careful with programs that run code from the folder.** An agent wrote there. The security page says [what stays open](security.md#what-stays-open).

### In an editor

**VS Code: leave the folder in Restricted Mode.** VS Code opens a new folder in this mode by itself, and a banner at the top says so ([Workspace Trust](https://code.visualstudio.com/docs/editing/workspaces/workspace-trust)). If it asks you instead, choose "No, I don't trust the authors". You can read and edit all files. VS Code then starts no tasks, no terminal and no debugging in this folder, and its [Git extension](https://github.com/microsoft/vscode/blob/main/extensions/git/package.json) is off. To see what changed, type `git diff` in the container.

Do not trust a folder above the copies either, such as `~/ai-containers-copies` or your home directory. What lies in a trusted folder is trusted as well.

Why not trust the copy? In a trusted folder, VS Code also looks for repositories in the subfolders (`git.autoRepositoryDetection`, which is on by default), and uses git in each of them. An agent can make a new repository in a subfolder at any time, with settings of its own. Such settings can start programs on your machine. The launcher looks for such repositories only when the container ends, and at each launch.

**Other editors:** look for a mode like this one, or switch their git support off for this folder.

### Git in a copy on your machine

Remember the rule: [run git in the container](#one-rule-run-git-in-the-container). A copy on your machine is only for looking and editing. So it has only a few settings: names and mail addresses, line endings, and Git LFS and git-crypt if you use them. It has no hooks, and no address of a server. The container has the full settings and all hooks, as they were in your own folder.

What you see when you try it on your machine:

| Command | What happens |
|---|---|
| `git status`, `git log`, `git diff` | They work, and change nothing. How many commits you are ahead or behind is shown as of the last fetch in the container. |
| `git fetch`, `git pull`, or an editor that fetches by itself | They are switched off, and the message has the words `only-from-the-container`. With a git older than 2.41 it is `fetch.parallel cannot be negative`. This is on purpose, and no fault of your machine. |
| `git push`, or "Publish Branch" in an editor | It does not work, because there is no address. The message names `/nonexistent/fetch-and-push-from-the-container`. |
| Deleting or renaming a branch (`git branch -d`, `-D`, `-m`), `git config`, `git branch -u`, `--track` | On a Mac, while the container runs: `error: could not write config file .git/config: Operation not permitted`. The launcher has locked the file. On Linux it works, but please do not do it while the container runs: see [the rule](#one-rule-run-git-in-the-container). |
| `git commit` | Git does it. But please do it in the container: see [the rule](#one-rule-run-git-in-the-container). There, your hooks check the commit too. |

If your own folder is a partial clone (`git clone --filter`), git in the copy on your machine cannot show older versions of files. The container can.

### Another place for the copies

Set it in `sandbox.local.env`, as a full path that begins with `/`:

```
SANDBOX_COPIES_DIR=/Users/me/work/copies
```

The folder must not lie in one of your repositories, and not in a folder that a container can write to. On a Mac with Colima, it must be in your home directory, because Colima shows nothing else to the containers unless you set that up. On Windows, keep it in the Linux file system of WSL, where the usual place already is. Do not let two users, or two WSL distributions, share one such folder: when one of them tidies up, the sets of the other are not protected.

Sets in the old place do not move with this setting. Finish them and remove them before you change it.

## Repositories in Docker volumes

Perhaps you added a repository with `./repo.sh add`, and you work in `@bookstore` instead of `~/dev/bookstore`. People on a Mac do this because it is much faster there. The repository is then in a *Docker volume*: a place that belongs to Docker, and that you do not see as a folder on your machine. ([More about repo volumes](repos-and-mounts.md#shared-repo-volumes-native-speed--reposh-and-repos).)

Container copies work for these repositories too. Each set gets a Docker volume of its own for each of them. The rule for git, what counts as unfinished, `--copy 3` and `./copies.sh` are the same as on the rest of this page. Three things are not: you cannot open such a copy on your machine, it always takes its full size, and [Docker can delete it](#what-deletes-a-copy-in-a-docker-volume). This section says what is different.

**On Linux, look first whether this section is for you.** `./repo.sh list` has a column `STATE`. If it says `bind`, the repository is a folder of yours that only has a short name. Its copy is a folder too, like all others on this page.

### Which repositories get a copy

| You want a copy of | Write into `sandbox.local.env` | It is copied with |
|---|---|---|
| the project that you work in | `SANDBOX_WORKDIR=@bookstore` | `SANDBOX_COPIES=on` |
| the specs | `SPECS_PATH=@specs` | `SANDBOX_COPIES=specs` or `on` |
| one more repository in which agents commit | `REPOS="ui:copy"` | `SANDBOX_COPIES=specs` or `on` |

`:copy` is the same word as in `EXTRA_MOUNTS`. All other entries of `REPOS` stay shared, with `:ro` and with `:rw`, and so does `DOCS_PATH=@docs`.

Write the lines into the `sandbox.local.env` in the folder `.ai-containers` from which you start your containers today. If `REPOS` is there already, change the entry in it: `ui:rw` becomes `ui:copy`. In the container, the copy of `ui` is at `/workspace/ui`, and only the working directory has the number of the set.

**Every repository needs a remote named `origin`.** `./repo.sh list` shows for each one where it comes from (`SOURCE`). If that is an address, it has one. If it is a folder, look there: `git -C ~/dev/bookstore remote -v`.

**Before the first launch, save what is only in the repo volume.** A copy has only what is on the server. If containers worked in `@bookstore` directly until now, there can be commits, changed files and stashes in it that are nowhere else. They are not deleted, but the copies do not have them: [how to save them](#saving-what-is-only-in-the-repo-volume).

Three things to know:

- **A working directory is copied also with `REPOS="bookstore:rw"`.** It has to be writable anyway, so `:rw` does not mean that you want to share it. To share it, use `--no-copies` for one launch, or `SANDBOX_COPIES=specs`.
- **`:rwcopy` works as before:** one copy for each project, and not for each container. Two containers of one project share it. The launch says so.
- **A repository has one copy in a set,** also when several settings name it. If `~/dev/specs` and `@specs` are the same repository, and you use both names, you get one copy, made from `@specs`.

### What a launch says

The first launch, with `SANDBOX_COPIES=on` and `SANDBOX_WORKDIR=@bookstore`, and with the specs in a folder:

```
$ ./runme.sh
COPIES: set 1, new: specs, bookstore in a Docker volume (12 s)
REPO: /workspace/bookstore-1  (copy of volume ai-containers-repo-bookstore, in set 1: volume ai-containers-copy-bookstore-x7k2m9q4w1zc)
Container name: bookstore-1-2097188
dev@7d6657f37e24:/workspace/bookstore-1$
```

One set can have copies of both kinds, as here: the specs in a folder, the project in a volume. The set is free when both are finished.

`./copies.sh list` shows them together:

```
$ ./copies.sh list
SET  CONTAINER  REPOSITORY  BRANCH         STATE
1    -          bookstore   feat/PRD-12-3  1 commit not pushed, in a Docker volume
                specs       main           free
     /home/you/ai-containers-copies/bookstore/1
     bookstore is in the volume ai-containers-copy-bookstore-x7k2m9q4w1zc
```

You need the long name of the volume only if you want to look at it with Docker's own commands. The folder of the set, `~/ai-containers-copies/bookstore/1`, is there also if all its copies are in volumes. It then has only a small file, `@in-docker-volumes`. Leave it there. Older versions of ai-containers do not know such copies, and because of this file they do not use the set.

### What is different from a copy in a folder

- **You cannot open it on your machine,** with an editor or in the Finder. To look at it, start a container with this set: `./runme.sh --copy 3`. If a container has the set already, open a second shell in it: `docker exec -it -u "$(id -u)" bookstore-3-2111564 bash`. Here `bookstore-3-2111564` is the name of the container.
- **To get a single file in or out,** use these commands on your machine while the container runs. The first one brings a new `.env` in, the second one saves the `.env` of the copy as `saved.env`:

  ```bash
  docker exec -i -u "$(id -u)" bookstore-3-2111564 sh -c 'cat > /workspace/bookstore-3/.env' < ~/dev/bookstore/.env
  docker exec bookstore-3-2111564 cat /workspace/bookstore-3/.env > saved.env
  ```

- **It takes its full size,** also on a Mac. Folders on a Mac share data with the original, volumes do not. Docker's disk on a Mac has a fixed size, and all volumes are on it. If it is full: [Troubleshooting](troubleshooting.md#dockers-disk-is-full).
- **`./repo.sh sync` does not change a copy.** It brings the repo volume up to date, and new sets are made from that. The container brings its own copy up to date when it starts, as always.
- **`./repo.sh` and the making of a copy do not run at the same time.** The one that comes second stops, and says who is at work: `volume ai-containers-repo-bookstore stays as it is, since a launch is copying from it`. Wait a moment, and type the command again. If nobody is at work: [Troubleshooting](troubleshooting.md#a-repo-volume-is-in-use).
- **Files of Git LFS** are small text files in the copy, which only name the real file. In the container, `git lfs pull` gets the real ones. This needs `git-lfs=ON` in `sandbox.conf`.
- **Ignored files that the repo volume does not have** are not marked in the list of `./copies.sh rm`. New and changed ones are listed.
- **It belongs to one Docker.** If you use Colima and Docker Desktop on one machine, each has its own volumes. A set whose volume is in the other one is left alone until you switch back: `its volume ... is in the Docker ..., and another one answers here`.

- **A submodule that a container adds** keeps the set from being free: [a submodule that the copy does not have](#a-submodule-that-the-copy-does-not-have).

**Git commands that do not work in the container** are the same as in every copy, because the settings and the hooks are read-only: `git config`, [`git submodule update --init` for a new submodule](#a-submodule-that-the-copy-does-not-have), and programs that install git hooks, such as husky. `git push -u` pushes, but does not remember the branch: [name it each time](#getting-a-branch-into-a-set).

### When the copy cannot be made

Then the launch ends. This is different from a folder: a folder without git or without `origin` is shared, and the launch goes on. A repository that you added with `./repo.sh` is never shared instead. It was a git repository then, so if it cannot be copied now, something is wrong with it.

| The message says | What to do |
|---|---|
| `@bookstore has no remote named origin, and only what has one can be copied` | You added it from a folder that has no `origin`. In this order: [save what is only in the repo volume](#saving-what-is-only-in-the-repo-volume). [Give the folder an `origin`](#a-repository-without-a-remote-called-origin). Make the repo volume anew from it: `./repo.sh reset bookstore`. Or do not copy it: [Sharing one of them on purpose](#sharing-one-of-them-on-purpose). |
| `there is no whole repository in the volume of @bookstore` | A container that worked in the repository itself can have damaged it. First [save what is only there](#saving-what-is-only-in-the-repo-volume), then make it anew with `./repo.sh reset bookstore`. |
| `@bookstore cannot be copied now: ./repo.sh is writing to it` | A `./repo.sh sync` or `reset` is at work. Wait until it has finished, and launch again. |
| `repo 'bookstore' is registered but its docker volume (...) is missing` | Somebody deleted the repo volume. `./repo.sh sync bookstore` makes it again. |
| `the copy of @bookstore in set 1 cannot be mounted: .git is no folder` | An agent has damaged `.git` in this copy. Take another set: `./runme.sh --copy new`. What was pushed is on the server. |
| `.git/modules/parts is not where it was when the copy was made` | Something moved or removed the git directory of a submodule in this copy. Git would then go by settings that a container has written, so no container gets this set, neither by itself nor with `--copy`. Take another set: `./runme.sh --copy new`. If there is unfinished work in the old one, [save it with a bundle](#saving-what-is-only-in-the-repo-volume), with the name of its volume. `./copies.sh list` shows that name. |
| `primary repo 'bookstore' (selected with @) is not registered` | It was removed with `./repo.sh rm`. Add it again under the same name. Its copies are still there. |
| a line that begins with a vertical bar | It comes from the program that makes the copy. The table [below](#when-a-copy-cannot-be-made) has these messages. |

#### Saving what is only in the repo volume

This is about the repo volume itself, the original, and not about a copy. `./repo.sh reset` makes it anew. If you added the repository from a folder, `./repo.sh sync` overwrites it too, and does not ask. (If you added it from an address, `sync` stops where something would get lost.) **What a container made there and nobody pushed is gone then:** commits, changed files, stashes and ignored files.

So look first. Start a container that works in the repository itself, with `./runme.sh --no-copies`, go to the folder of this repository, and type:

```bash
git status --ignored                          # changed, new and ignored files
git stash list                                # stashes
git worktree list                             # second checkouts
git log --oneline --branches --not --remotes  # commits that are on no server
```

Commit what you need, also from the stashes (`git stash pop`), and push each branch: `git push origin <branch>`. Save ignored files that you need, such as `.env`, [on your machine](#what-is-different-from-a-copy-in-a-folder).

If the repository has no `origin`, give it one first: `git remote add origin <address>`. In a copy this would not work, but in the repo volume itself it does.

**If git does not work there any more,** or if you want a safety copy first, this command on your machine writes all commits, branches and stashes into one file:

```bash
docker run --rm --network none -v ai-containers-repo-bookstore:/copy:ro --entrypoint git \
  ai-containers-seed -c safe.directory=/copy -C /copy bundle create - --all > bookstore.bundle
```

In your own folder, `git fetch ~/bookstore.bundle 'refs/heads/*:refs/heads/saved/*'` then gets the branches out of it (with the path where you have the file), as `saved/<branch>`. Such a file holds commits only: no settings, no hooks, and no files that are not committed.

#### Sharing one of them on purpose

- The working directory: `SANDBOX_COPIES=specs`, or `--no-copies` for one launch.
- One more repository: `REPOS="ui:rw"` instead of `ui:copy`.
- The specs, if agents only read them: `REPOS="specs:ro"`, and `SPECS_PATH=@specs` as before.

Copies that are in older sets stay there. `./copies.sh list` shows them, and `./runme.sh --copy 3` still gives you such a set.

### What deletes a copy in a Docker volume

**What is pushed to your git server cannot get lost.** Everything else in a copy is only in this one volume: commits that are not pushed, changed files, stashes, and ignored files such as `.env` or a local database. So before you use one of the commands below, look at `./copies.sh list`, and push.

| What you do | What happens to the copies |
|---|---|
| `./copies.sh rm 3` | Removes set 3 with its volumes. It first shows what you would lose, and asks. |
| `./copies.sh gc` | Removes the free sets with their volumes, and asks. It keeps every set with unfinished work. But [ignored files do not count as unfinished](#what-does-not-count): a changed `.env` goes with its set. The list shows it before you say yes. |
| `./project.sh rm bookstore` | Removes the project from ai-containers, with all its sets and their volumes. It first shows what you would lose, and asks. |
| `./project.sh gc` | The same for projects that are not there any more. |
| `./repo.sh rm`, `./repo.sh reset`, `./repo.sh gc` | The copies in sets stay. These commands name them. **But they delete other things,** and ask before: `rm` the repo volume itself, `reset` everything that is only in the repo volume, and all three your `:rwcopy` copies. |
| `./repo.sh sync` | The copies stay. The repo volume itself is [overwritten without a question](#saving-what-is-only-in-the-repo-volume) if you added it from a folder. |
| `rm -rf ~/ai-containers-copies/bookstore`, or the same in the Finder | **Do not do this.** It deletes the copies in folders without a question. The volumes stay, and take their room, but no launch finds them any more. `./copies.sh gc` names them, also if you deleted the whole folder `~/ai-containers-copies`. |
| `docker volume prune --all`, `docker volume rm`, or the bin in the volume list of Docker Desktop | **Docker deletes every copy that no container uses at this moment.** It asks only whether you are sure. It does not know what a copy is, and says nothing about unfinished work. |
| `docker volume prune` or `docker system prune --volumes`, **without** `--all` for volumes | Nothing with Docker 23 or newer. Docker 22 and older deletes them, as above. `docker version` shows which one you have. |
| "Purge data" or "Reset to factory defaults" in Docker Desktop, `colima delete` | **Every volume is gone: all copies in volumes, and all repo volumes.** |

Stopping Docker, restarting your machine, updating Docker, `docker system prune` without `--volumes`, and building a new image delete no copy.

**When a volume was deleted this way,** the next launch notices it, says so, and makes a new copy:

```
COPIES: the volume of set 1's copy of @bookstore is gone from this Docker, and what was in it is lost. A new copy is made
```

**A volume that belongs to no set.** If the records of a set are gone, but its volume is there, `./copies.sh gc` names it, and does not remove it:

```
No set has the volume ai-containers-copy-bookstore-x7k2m9q4w1zc on record. Once nothing in it is needed: docker volume rm ai-containers-copy-bookstore-x7k2m9q4w1zc
```

Before you delete it, look what is in it, and save it. The [command that writes a bundle](#saving-what-is-only-in-the-repo-volume) works for this volume too, with its name in the place of `ai-containers-repo-bookstore`. This one shows the files that are not committed:

```bash
docker run --rm --network none -v ai-containers-copy-bookstore-x7k2m9q4w1zc:/copy:ro --entrypoint git \
  ai-containers-seed -c safe.directory=/copy -C /copy status --short --ignored
```

And this one prints a single file, here `.env`. Write `> .env` behind it to keep it:

```bash
docker run --rm --network none -v ai-containers-copy-bookstore-x7k2m9q4w1zc:/copy:ro --entrypoint cat \
  ai-containers-seed /copy/.env
```

**When you do not want to use repo volumes any more,** go in this order:

1. In each project: `./copies.sh list`. Push what is unfinished, and save the ignored files that you need. Then `./copies.sh rm` with the numbers of the sets.
2. For each repository: [save what is only in the repo volume](#saving-what-is-only-in-the-repo-volume), and in your `:rwcopy` copies (`./repo.sh list --copies` shows them).
3. Look whether another project uses the repository: `grep -r @bookstore ~/dev/*/.ai-containers/sandbox*.env` finds the usual places. Then `./repo.sh rm bookstore`.
4. Take `@bookstore`, `@specs` and `REPOS` out of `sandbox.local.env`, and write the paths of your folders there instead.

## When a copy cannot be made

Then nothing is launched, and your own folder is as it was. The launch says `ERROR:` and the reason. Often it also gives you a command that helps. Its last line usually names this section. (A line that begins with `|` comes from the program that makes the copy. It works behind [a second wall](container-copies-more.md#the-second-wall), and this mark shows you what comes from there.)

**First, launch again.** Some reasons go away by themselves. What was copied so far is removed, now or by the next launch. You do not have to clean up.

**If it stays so,** look for the words of your message here:

| The message says | What it means | What to do |
|---|---|---|
| `git 2.32 or newer is needed, and this is 2.25.1` | The git of your machine is too old for this. | Install a newer one. `git --version` shows which one you have. Ubuntu 22.04 and newer have one that is new enough. |
| `copies are made with git, and it does not run on this machine` | There is no git on your machine. | Install it. On a Mac: `xcode-select --install`. |
| `there is no room on the disk of`, or `No space left on device` | The disk is full. | `./copies.sh list --sizes` shows what your sets take, and `./copies.sh gc` offers to remove the free ones. You can also [keep the copies on another disk](#another-place-for-the-copies). |
| `docker does not answer`, or `Cannot connect to the Docker daemon` | Docker does not run, or it is very busy. | Start Docker, and launch again. If the message also says `Build it first: ./build.sh`, start Docker first. Then the image is usually there. |
| `somebody keeps changing`, and a file or folder | Something writes into your own folder all the time: a git command, an editor, or an agent in a container that works without copies. | Wait until it has finished, and launch again. `docker ps` shows the containers that run. |
| `origin/HEAD is not set, so the default branch is not known` | Your folder does not know which branch is the default one. | Look at the page of the repository on your git server, which says it. If the message gives you a command, it writes that down. If it names a branch, check first that it is the right one. If it has the word `BRANCH`, put the name of the right one there. If it gives no command, your folder does not have all branches of the server: [make a fresh clone](container-copies-more.md#a-damaged-git). |
| `has a .git, but what was to copy it says that there is nothing to copy` | The word in brackets says why. `no-origin`: there is no remote called `origin`, and something in the settings is unusual. `not-git`: something in `.git` is missing or damaged; or a `NOTE:` above it says that the repository of this folder is not shown to what makes the copy (a folder made with `git worktree`, whose repository lies in `/run` or in a folder such as `~/.claude`). `not-top`: the files of this repository lie in another folder. | `no-origin`: [give it a remote called `origin`](#a-repository-without-a-remote-called-origin). `not-git`: [make a fresh clone](container-copies-more.md#a-damaged-git). `not-top`: launch from the folder in which the files are. |
| `was a git repository when set 1 was made, and is none now`, `had a remote named origin when set 1 was made, and has none now`, or `has the mark :copy, and cannot be copied` | You expect a copy of this folder. But there is no `.git` in it now, or no remote called `origin`. | If you did not do this yourself, [make a fresh clone](container-copies-more.md#a-damaged-git). If only `origin` is missing: [give it one](#a-repository-without-a-remote-called-origin). If you want all containers to work in the folder itself: remove the sets that have a copy of it, with `./copies.sh rm`, and take away the mark `:copy`. |
| `is not what it should be`, and the name of a thing | The launcher looks at every new copy before it is used. This one has something that no copy has. Something in your own folder can have taken over the program that made the copy. The copy is removed. | [Make a fresh clone](container-copies-more.md#a-damaged-git). If the message comes with a fresh clone too, it is a fault of the launcher: please report it. |
| `the settings in ... cannot be read` | The file `.git/config` is damaged. | [Make a fresh clone](container-copies-more.md#a-damaged-git). |
| `with nonexistent object`, `An object that one of them needs can be missing`, or `has no object that is what its name says` | A file in `.git` is gone or broken, or something else was written in its place. | [Make a fresh clone](container-copies-more.md#a-damaged-git). |
| `borrows objects from another repository` | Your folder was made with `git clone --shared` or `--reference`, and needs the files of another folder. | If you know this other folder, [make a fresh clone](container-copies-more.md#a-damaged-git), which needs no other folder. Keep both until you have everything. If you do not know it, do what the message says for that case. |
| `.git is a link to`, `names a git directory that does not name this folder`, or `has its branches and objects in another repository` | Your `.git` leads to another folder. That folder does not say that it belongs to yours. | [Make a fresh clone](container-copies-more.md#a-damaged-git). Do not just remove `.git` and launch again: without it, your folder is no repository. If you set this up yourself, and the two belong together, the message says how to connect them. |
| `there are more than 100000 ignored files beside others` | There are very many single files that git ignores. | The message names the folder with most of them. Put that folder into `.gitignore`, on the default branch. Or [leave the ignored files out](#what-a-copy-holds). |
| `a copy has 60 minutes, and they are over`, or `making this copy took longer than 60 minutes` | The copying was too slow, or something in it never ended. | Mostly there are very many ignored files: [leave them out](#what-a-copy-holds). If your project is very big and you want to wait, `SANDBOX_COPIES_MINUTES=120` in `sandbox.local.env` gives it 120 minutes. |
| `your git configuration includes`, and a file (on a Mac) | Your own git settings include a file in a folder that is closed while a copy is made, for example in `~/.ssh`. | Keep this file in another folder. [Why](container-copies-more.md#the-second-wall). |
| `set 1 is put aside until this Mac is started anew` | See [The second wall](container-copies-more.md#the-second-wall). | Launch again. You get another set. |

**Be careful with a command that a message gives you.** Some of these reasons can also come from an agent that worked in your own folder. So read the whole message first. It says what you should look at before you run the command. If you are not sure, a fresh clone is always a way out.

### A repository without a remote called origin

It is not copied. In most cases the launch goes on, and a `NOTE:` says that your folder `is shared, not copied`. Do not overlook this line: the agent then works in your own folder. Without `origin` there would be no way to bring the work back from a copy.

Do the following on your machine, while no container works in this folder.

If your remote has another name, rename it: `git remote rename upstream origin`. If there is no remote at all, make an empty repository on your git server first. Then:

```bash
git remote add origin <address of the repository>
git push origin main
git remote set-head origin -a
```

### A damaged .git

Do not repair it by hand. Make a fresh clone, put it in the place of the old folder, and bring over what is only there: your commits that are not pushed, and your stashes. [These are the steps](container-copies-more.md#a-damaged-git).

### Working without copies

If you need a container now, and you cannot solve the problem yet, you can work without copies. Do this **only if you know the reason,** for example when your git is too old. If you do not know it, look for it first. An agent may have changed something in your folder.

- For one launch: `./runme.sh --no-copies`
- For this project, until you change it again: `SANDBOX_COPIES=off` in `sandbox.local.env`

This is what it means:

- **Every container works in the folder itself,** in your own project folder and in your own specs. The agent can change every file there, also what you have not committed yet.
- **All containers share one branch.** When one agent switches to another branch, the files change for all the others, and for you.
- Your sets stay where they are. You can go back to them later.

## Speed and disk space

You wait for three things: for the copies when a set is new, for the update when a container starts, and for the look at the set when it ends.

**A new copy.** We measured this on an M1 Max with macOS 27, and on Ubuntu 24.04 in a virtual machine on the same Mac. The machine had nothing else to do:

| What is copied | Ubuntu | The Mac itself |
|---|---|---|
| 45,000 files in 12,000 folders, most of them in `node_modules` | about 16 s | 45 to 55 s |
| 200,000 files that are in git | about 16 s | about 55 s |
| A very long history: 426,000 objects, the repository of git itself | about 15 s | about 18 s |

At the end, the launcher looks at each new copy once from outside, and goes through all its folders for that. This is not in the table yet. On Linux it took less than a second. On a Mac that was very busy it took 11 to 14 s, for 45,000 files in 4,900 folders.

A small project takes a few seconds, or 20 to 40 seconds on a Mac that is very busy. Large projects took three to four times as long on a busy machine.

**With several repositories,** a new set takes as long as all its copies together. On Ubuntu, a launch that made a new set of five small repositories needed 17 to 22 s before the container started. That is about 3 s for each repository. The next launch with this set needed about 5 s, as long as a launch without copies. (This was measured without the second wall.)

**In a Docker volume** ([when you work in `@bookstore`](#repositories-in-docker-volumes)), a new copy of 7,800 files took about 4.5 s, and one of 37,800 files, most of them ignored, about 11 s. Around each copy, some seconds more are needed, for the containers that make and check it: with three very small repositories, two of them in volumes, a first launch took 21 s, while another one did the same. This was measured with Docker Desktop on Windows (WSL 2). On a Mac with Colima, a new set with one copy took 6 to 7 s with 7,800 files, and 10 to 11 s with 37,800 files, with all containers around it. A look at such a copy takes about a second, and it is made at each launch: for a volume, nothing is remembered.

**What takes time** is above all the number of ignored folders. With 60,000 of them, a copy took 2 and a half minutes. [Without the ignored files](#what-a-copy-holds) it goes faster.

A long history takes time too, but only once for each new copy. Git gives everything that it stores a name, and works the name out from the content. For a new copy, the launcher works out all these names again, as a fresh clone does. So nothing false can hide behind a right name.

**While you wait,** a line says `COPIES: still copying`, after 5 seconds. It comes again after 30 seconds, and after 1, 2, 4, 8 minutes and so on, and says how long the copy has taken. A copy has 60 minutes. If that is not enough, set more in `sandbox.local.env`, up to 1440 (one day):

```
SANDBOX_COPIES_MINUTES=120
```

**A set that is there already** takes some seconds. This was measured on a Linux machine with other work to do. The project had 10,000 files, and 20,000 ignored files. The prompt was there after about 5 s, with everything that was new on the server. Leaving the container took about 2 s. Without copies, the same project took about 3 s, and 0.3 s.

**Looking whether a set is free.** The launcher looks at a set when its container ends, and remembers the answer. If that takes more than 3 seconds, a line says `looking for unfinished work in set 1, for the next launch; Ctrl-C skips that`. That is all right. At the next launch it only checks that nothing in the set has changed since. That took 0.2 to 0.3 s on the Mac, with 5,800 to 50,000 files.

If something has changed, for example because you edited a file there, it looks at the whole copy again. A line says `looking for unfinished work; this can take up to 120 s for each set`. Usually it takes much less. On a Mac, all files have to pass from macOS to Docker's virtual machine for this, and this takes time:

| In the set, on a Mac with Colima | A new look takes |
|---|---|
| 11,000 files that are in git | about 10 s on a Mac that is at work |
| A `node_modules` with 20,000 files | 20 to 30 s on a very busy Mac |

The first look after Docker's virtual machine has started is slower. Each step of a look is stopped after 30 seconds. The set then counts as not checked, and the next launch looks again. If this happens often, `SANDBOX_COPIES=specs` copies only the specs, or `SANDBOX_COPIES_IGNORED=off` leaves out large ignored folders.

**Getting the newest state** when a container starts takes as long as a `git fetch`. After 30 seconds without an answer it is stopped, and the container starts anyway. Ctrl-C stops it at once. If nothing happens after Ctrl-C, press it again.

**Disk space:** in a Docker volume, each copy takes its full size, also on a Mac. The following is about folders. A repository of 422 MB took only 120 MB for one copy on the Mac. The usual disk format there, APFS, stores the history only once, until somebody changes it. Btrfs and XFS on Linux can do this too. The usual disk format of Ubuntu, ext4, cannot: there, each copy takes its full size, and making it takes longer. We have not measured how much longer.

## Moving over from copies made by hand

Perhaps you already have copies that you made yourself: `~/dev/bookstore`, `~/dev/bookstore2`, `~/dev/bookstore3`, and the same for the specs. In the end you keep one folder of each repository, and the launcher makes the copies.

Or you have numbered clones in `EXTRA_MOUNTS`, for example `~/dev/shop/shop-backend0` to `~/dev/shop/shop-backend5`, so that several agents can work in the same repository. These steps are for them too: you keep one clone, with the mark `:copy`.

**You can do this machine by machine.** Your machines do not depend on each other. Each has its own sets, and they meet only on your git server. A machine that you have not switched works as before.

**You can take as long as you want.** The copies that you made by hand can stay beside the new sets. Nothing removes them. Containers go on using those that are listed in `EXTRA_MOUNTS`, until you take their lines out.

### What one machine needs

First save your unfinished work: step 1 below. Then a machine needs these five things, and the steps give you the commands:

- the new version of ai-containers;
- your project brought up to date with it;
- git 2.32 or newer;
- a new image, which the first launch builds by itself;
- the setting `SANDBOX_COPIES=on`.

### Step by step, without losing work

You delete no folder before step 7.

**1. Save your unfinished work.** End the containers that work in your copies: `docker ps` shows them, and `exit` in the container ends it. Then go into **every** copy, also into the one that you will keep. In each of them:

First look whether you can use git there on your machine. Agents have worked in this folder:

```bash
find .git -type l
```

If this prints nothing, go on. If it prints only links in `.git/hooks` that you made yourself, go on as well. If it prints anything else, an agent may have put it there, and git could [write through it](#one-rule-run-git-in-the-container). Then type the commands of this step in the container of this copy, not on your machine. (If the folder is a second checkout, made with `git worktree`, look in the repository that it belongs to.)

Look which branch you are on, and what is not committed. The first line gives the branch:

```bash
git status
```

If it says `On branch main`, **make a branch first.** Else your unfinished work goes straight to `main` on the server. This is also right if you have already committed on `main`:

```bash
git switch -c <new branch>
```

Now commit what you want to keep, and push the branch:

```bash
git add <files>
git commit -m "Work in progress"
git push origin <branch>
```

Look whether you have put changes aside at some time:

```bash
git stash list
```

If this prints nothing, there are none. If it prints a line, `git stash pop` brings the newest changes back. Commit and push them in the same way.

If the copy has more branches of your own, push each of them: `git push origin <branch>`. A container will not see your own branches in your folder, only what is on the server.

**2. Bring this machine up to date.** In your ai-containers folder:

```bash
git pull
./sync-to-projects.sh
git --version
```

The last line must show 2.32 or more.

**3. Choose the folder of each repository that you keep.** From now on this is your original. Point the settings at it:

- `SPECS_PATH` names the specs folder that you keep. Look in your shell profile (`~/.zshrc` or `~/.bashrc`) and in the project's `sandbox.local.env`. If both set it, the one in the profile counts.
- `SANDBOX_WORKDIR` names the project folder that you keep. If the `.ai-containers` folder that you start from lies in that folder, there is nothing to do: the usual value `..` is right.
- `EXTRA_MOUNTS` names one clone of each other repository, with `:copy` after it. Take the lines of the numbered clones out. For example, this:

  ```
  EXTRA_MOUNTS="
    ~/dev/shop/shop-backend0
    ~/dev/shop/shop-backend1
    ~/dev/shop/shop-backend2
  "
  ```

  becomes this:

  ```
  EXTRA_MOUNTS="
    ~/dev/shop/shop-backend0:copy
  "
  ```

  Each container now has a copy of its own, at `/workspace/shop-backend0`. If you want a nicer name there, rename the folder first.

**4. Switch copies on, and start a container.** This is described in [Switching it on](#switching-it-on). Set it in `sandbox.local.env`, not in `sandbox.env`: if your team keeps that file in git, the setting would come to all machines at once. The first `./runme.sh` also builds the new image. (If you start with `./sandbox.sh`, run `./build.sh` first. With an old image everything works, but the copies are not brought up to date when the container starts.)

**5. Go on with your work in a set.** In the container, get the branch that you pushed in step 1: `git fetch origin`, then `git switch <branch>`. Git prints two error lines that do no harm: [Getting a branch into a set](#getting-a-branch-into-a-set) explains them. Work like this for as long as you want. Go on with the next step only when you are happy with it.

**6. Look into every old copy that you want to delete.** No container may work in it any more. Go into the folder, for example with `cd ~/dev/bookstore2`. If a container has worked there since step 1, look with `find .git -type l` again. Then run these commands:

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

**7. Delete the old copy.**

- If it has its own `.ai-containers` folder, it is a project of its own. First run `./project.sh rm ~/dev/bookstore2` in your ai-containers folder. It shows what it will remove, and asks: the setup, the image, and working copies in Docker volumes if there are any. Read that list. Your files in the folder stay. Before you do that, compare its `sandbox.local.env` and `sandbox.conf` with those of the project that you keep.
- If `.git` in the old copy is a file and not a folder, the copy is a checkout of another repository. Go to that repository (it is in the first line of `git worktree list`), and run `git worktree remove ~/dev/bookstore2` there, while no container works in that repository. Git refuses if there are changed or new files. It does not warn you about ignored files.
- In all other cases, delete the folder.

If you made the folder that you keep with `git clone --shared` or `--reference`, it needs the files of another folder. Look at this before you delete that other folder: `cat .git/objects/info/alternates`. If there is no such file, all is well. If it names one of your old copies, your folder borrows from that one. It is not copied then, and it breaks when you delete the old copy. Make [a fresh clone](container-copies-more.md#a-damaged-git) in its place first.

You are not sure about one of your copies? Keep it. Nothing uses it any more, and you can delete it later.

## Questions and answers

**I changed something in my own folder. Why does the container not see it?**
With copies on, containers do not work in your folder. Commit and push your change. Then, in the container: `git pull` on the default branch, or `git pull origin <branch>` on another one.

**Where is my work if this machine breaks or is stolen?**
On your git server, as far as it was pushed. Everything else is only on this machine: commits that are not pushed, changes, and ignored files such as `.env`. `./copies.sh list` shows what is not pushed.

**Can the agent in one container see the copy of another one?**
No. Each container gets only its own set. But all containers of a [group](groups.md) share a home folder. The logins, the caches and the conversations of the agents are there. So an agent in one set can read what was said in another one.

**How do I get the work of a container into my own folder?**
The agent pushes its branch. Then, in your own folder: `git fetch`, and `git switch <branch>`. Or wait until it is merged, and run `git pull`. If your team keeps `.ai-containers` in git, [look at what the branch changes there](multiple-projects.md#container-copies-and-ai-containers-in-git) before you switch: from then on `./runme.sh` in your folder is the one of the branch.

**My development server runs in both containers. How do I open each one?**
Write only the port of the container into `sandbox.local.env`: `PREVIEW_PORTS=3000`. Docker then gives each container a port of its own on your machine. `docker port <container>` shows it, for example `docker port bookstore-2-2104485`. Do not write `PREVIEW_PORTS=3000:3000`. A fixed port of your machine can belong to one container only, so the second launch stops with `port is already allocated`.

**Can I look at the branch of a colleague?**
Yes: [Getting a branch into a set](#getting-a-branch-into-a-set).

**Do I have to log in again in each set?**
No. The logins belong to the [group](groups.md), and all sets use them.

**Can I have two containers in the same set?**
No. That is the situation this feature is there to avoid.

**I changed `.env` in my own folder. Do the sets get the new one?**
No. A copy gets the ignored files once, when it is made. Copy the new file into the sets that need it, while no container has the set. For example into set 2:

```bash
rm -f ~/ai-containers-copies/bookstore/2/bookstore/.env
cp ~/dev/bookstore/.env ~/ai-containers-copies/bookstore/2/bookstore/.env
```

(For a copy in a Docker volume there is [another command](#what-is-different-from-a-copy-in-a-folder).) Do not leave out the first line. An agent can have put a link in the place of the file, and `cp` would write into the file that the link leads to. If the file lies in a subfolder, make a new set instead: the subfolder can be a link too.

**Two containers change the same specification. What happens?**
The same as with two people. Each works on a branch of its own, and git shows the conflict when the second one is merged.

**Why does Claude Code ask again whether I trust the folder?**
Each set has a path of its own, so Claude Code sees a new folder. It asks once for each set. For the same reason, each set has its own conversations and its own project memory. What Claude noted about the project in set 1, it does not know in set 2.

**What happens if I close the terminal, or restart my machine?**
Your files stay in the set. If the container has ended, the next launch sees that nobody has the set any more, and looks whether anything is unfinished in it. If the container still runs without its terminal, the set stays in use: `docker ps` shows the container, and `docker stop <name>` ends it.

**What happens if I press Ctrl-C?**
While a copy is being made: `stopped. Nothing was launched, and the next launch removes the half copy`. Your own folder is not affected. During the update at the start: you get your prompt. If nothing happens after Ctrl-C, press it again. A copy that is still waiting for the server stays as it was, and one line says so. A copy that is just being changed is finished first. While the launcher looks at the set at the end: the next launch looks again.

**I closed my laptop while a copy was being made. What now?**
A copy has 60 minutes, and the time in which the laptop sleeps counts too. So the launch can say that they are over. Nothing is lost: launch again.

**Do I have to use a pull request?**
No. A set is free when everything is on the server and no branch besides the default one is left. How you get there is up to you.

**Can one project use copies and another one not?**
Yes. Each project has its own setting and its own sets.

**My tests need a git repository, and it is in git as a folder of the project. Why is no set ever free?**
A repository that is kept in git as ordinary files (a "bare" one, usually for tests) looks like one with work in it. The launcher cannot tell the two apart, so a set of such a project is never free. The launch names such folders in a `WARNING:`. Go back to a set with `--copy`, or remove it with `./copies.sh rm` when you have finished.

**Is my copy safe when I delete the repo volume it was made from?**
Yes. A copy is complete, and needs nothing of the original. But to start a container in it, the repository has to be known: add it again under the same name with `./repo.sh add`, and then `./runme.sh --copy 3`.

**How does merged work get into the repo volume `@bookstore`?**
With `./repo.sh sync bookstore`. Containers with copies do not need it: they get what is new from the server. It only makes the first start of a new set shorter, since less has to be fetched.

**Can I switch it off again?**
Yes: `SANDBOX_COPIES=off`. Your sets stay where they are. You can still go back to one with `./runme.sh --copy 3`, and `./copies.sh list` still shows them.

## Limits

- **Only git brings work back.** Nothing is synchronised between the sets and your own folders by itself.
- **A folder that is only a part of a repository is not copied.** If your project is one directory of a big repository, it stays shared, and the launch says so in one line: `is shared, not copied: it is a folder in a git repository, not the whole of it`. All containers then work in your own folder.
- **Docker can delete a copy that lies in a Docker volume,** without a word about unfinished work: [what deletes a copy in a Docker volume](#what-deletes-a-copy-in-a-docker-volume).
- **Two users, or two WSL distributions, on one Docker** see each other's work on a repo volume only if both have this version of ai-containers, or a newer one. Then `./repo.sh sync` of the one does not run while the other makes a copy, and the second one stops with a message. If one of them has an older version, and both begin in the very same second, the copy can be a mixture of old and new files. So run `git pull` and `./sync-to-projects.sh` in both homes, or give each its own volumes with [`REPO_VOLUME_PREFIX`](troubleshooting.md#several-homes-on-one-docker-wsl-distros-or-users).
- **If your team keeps `.ai-containers` in git,** the copy on your machine shows old files in this folder. In rare cases it is read-only in the container, and a set cannot be brought up to date once somebody changes a file there: [The folder .ai-containers in a copy](#the-folder-ai-containers-in-a-copy).
- **A Python `.venv` holds the path where it was made.** In a set the project has another path, so make the `.venv` again there. See [Troubleshooting](troubleshooting.md#python-venv-names-the-old-path).
- **A copy shows the ignored files as they are at that moment.** Do not start a new set while `npm install` or a build runs in your own folder. Files can be missing then.
- **File names that differ only in upper and lower case,** such as `Readme.md` and `README.md` in one folder, are one file for the usual disk of a Mac. A set with such a repository works, but it never becomes free. The launch says so.
- **A repository that borrows commits from another one** (`git clone --shared` or `--reference`) is not copied. A fresh clone is. This and all other reasons are in [When a copy cannot be made](#when-a-copy-cannot-be-made).
- **Very many ignored files:** see [the limits](#what-a-copy-holds).
- **A very large Git LFS store on a Mac.** With more than about 12,000 LFS files in your own folder, the look at a set can take longer than the 30 seconds that it has. The set then says `not checked`, and it does not become free by itself.
- **On a Windows drive (`/mnt/c`), the launcher does not remember its answers.** Keep the copies in the Linux file system of WSL.
- **The clock of your machine must be right.** If it is behind while you edit a file in a set that nobody has, and is put right later, the launcher can miss this change.
- **The containers still share other things:** the home folder of their [container group](groups.md) with its logins, its caches and the conversations of the agents, and your git server.

---

[← Documentation index](README.md)
