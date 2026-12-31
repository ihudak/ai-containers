# Troubleshooting and host notes

## macOS host notes

The previous platform-specific behavior — where macOS redirected Claude Code, Copilot CLI, Kiro CLI, and GitHub CLI mounts to `~/.ai-containers/` while Linux kept them under `$HOME` — has been replaced by the unified container-group system described above. Both platforms now use the same group-root logic (`~/.ai-containers/<group>/` by default).

The `host` group, which mounted `$HOME`'s dot-directories directly, is gone; on macOS it only half-worked, because Claude Code, Copilot CLI, Kiro CLI and GitHub CLI keep their OAuth tokens in the Keychain, which a Linux container cannot read. Every group stores credentials as files in `~/.ai-containers/<group>/`, which works on both platforms.

> The `~/.ai-containers/` directory name is unrelated to the per-project `<project>/.ai-containers/` asset dirs created by `project-init.sh`. They never collide on disk because one lives under `$HOME` and the other under repo roots.

## A launch is refused: `is not the directory it was checked as`

When a container starts, it checks that Docker mounted the very folders that the launcher looked at. If another container puts a different folder in the place of one at that moment, the new container does not start:

```
ERROR: /workspace/bookstore is not the directory it was checked as (expected …, got …).
```

**If other containers run,** stop those that can write to this folder, or to a folder above it. Then launch again. If it is refused again, look at the path in the message on your machine: is there a link that you did not make?

**If no other container runs, and the message says `expected last changed at …` or `expected the number …`,** you are on a Mac, and the check goes by the time when each folder, or something in it, was last changed, and with Docker Desktop by the folder's number on the disk as well. Try these steps, one after the other:

1. Launch again. Something can have changed the folder at that very moment.
2. Restart Docker Desktop, and launch again.
3. Leave this check out on this machine. Write this line into `.ai-containers/sandbox.local.env`:

   ```
   SANDBOX_MOUNT_TIME_CHECK=off
   ```

   The container then starts with a `NOTE:` that its mounts are not verified.

Step 3 can be necessary with *Synchronized file shares* in the settings of Docker Desktop, which gives the container a copy of the folder with times of its own. We have tried this check with Docker Desktop on a Mac, but not with that setting. So if you need step 3, please report it, and say how your folders are shared.

**If the launch itself says `is no longer what was checked`,** something changed the way to this folder while the launch looked at it. Launch again. If it is refused again on a Mac, and no other container runs, step 3 helps here, too. Please report it.

**On Windows with WSL,** see [Empty folders in `.git` with Docker Desktop and WSL](security.md#empty-folders-in-git-with-docker-desktop-and-wsl).

## Git cannot write `.git/config`: `Operation not permitted`

On a Mac, git on your computer can say this in one of your folders:

```
error: could not write config file .git/config: Operation not permitted
```

The file is locked. The launcher does that while a container has the folder, so that no agent can change git's settings. [Security](security.md#git-on-your-machine-while-a-container-runs) says why. (In a [copy for a container](container-copies.md), it does so as well.)

**If a container has this folder,** end the container, and run your command again. Two commands do most of their work all the same:

- `git push -u` has pushed. Only the link between your branch and the one on the server is missing. Make it later: `git branch -u origin/<branch>`.
- `git branch -d` has deleted the branch. A few lines about it stay in `.git/config`, and do no harm.

**If no container has it,** a launch was killed before it could take the lock off, for example because your Mac went off. Or you left a container with Ctrl-P Ctrl-Q, and it ended later. Start a container, in any project. Each launch takes off the locks that nobody needs any more. It asks Docker whether the old container still runs. If Docker does not answer, the lock stays, and the next launch asks again.

**To take the lock off by hand,** go to the folder, and look what is locked:

```
cd ~/dev/bookstore
find . -flags uchg
```

Then unlock each file in the list that you did not lock yourself, for example:

```
chflags nouchg .git/config
```

If the folder is a worktree (`git worktree add`), look in the main folder of the repository as well.

Do this only when no container has the folder. Otherwise its agent can get at the file again.

If the list is empty, the reason is another one. `ls -l .git/config` shows whose file it is.

**If you do not want these locks,** write `SANDBOX_GIT_LOCK=off` into `.ai-containers/sandbox.local.env`. [Security](security.md#git-on-your-machine-while-a-container-runs) says what an agent can do then.

A launch can also say:

| The message says | What it means | What to do |
|---|---|---|
| `git's settings could not all be locked` (a `NOTE:`) | Some of the files are not locked, and the reason stands in brackets. Often the disk does not know such locks. The container runs, and an agent can change these files until it ends. | Run no git in these folders on your computer before the container has ended. |
| `git's settings stay locked in ...`, and then `is in the Docker ..., and another one answers here` (a `NOTE:`) | You have changed from one Docker to another since then, for example from Colima to Docker Desktop. The one that answers now cannot say whether the old container still runs, so the lock stays. Each launch says this. | If that container has ended, run the command in the message. Or change back to the other Docker, and start a container: that launch takes the lock off. |
| `a launch had locked these files of git, and now it cannot take the lock off` | Most often, you moved the folder while the files were locked. The launcher does not search for it. This is said once. | Go to where the folder is now, and take the lock off by hand, as above. If the folder is gone: nothing. |

## Linux hosts with SELinux (openSUSE, Fedora)

openSUSE Tumbleweed and Fedora run the Docker daemon with SELinux enabled: `docker info --format '{{json .SecurityOptions}}'` lists `name=selinux`. A container there runs as the SELinux type `container_t`, and that breaks this project in two places:

- **Mounted host directories are unreadable.** `container_t` may read only files labelled for containers. Your project, vault and group directories carry your home directory's label, so inside the container `ls /workspace/<project>` prints `Permission denied`.
- **Restricted mode cannot build its firewall.** The firewall needs the kernel modules `ip_set_hash_net`, `nfnetlink_log` and `xt_NFLOG`, which the kernel loads on first use, but not when a `container_t` process asks. `ipset create` then fails with `Kernel error received: set type not supported`.

AppArmor, which confines containers on Ubuntu and Debian, blocks neither.

**There is nothing to set up: the scripts detect it.** When the daemon reports SELinux, every container that mounts a host directory runs with `--security-opt label=disable`, which starts it as `spc_t`, a type SELinux does not confine. That covers `sandbox.sh`'s container, `repo.sh`'s seeding containers, `extract-discovery.sh`'s, the floor suite `verify-on-host.sh` runs, and the integration suite's own (`tests/integration/run.sh`). A container that only copies between Docker volumes mounts nothing from the host and keeps its label. What running unconfined costs is in the [security model](security.md#security-model-restricted-mode).

The usual advice for this is the `:z` mount option. It is deliberately not used: it relabels the host directory itself, so every launch would relabel your real repositories, vault and specs, and it does nothing for the kernel modules.

**`SELINUX_LABEL` overrides the detection.** Set it inline, in `sandbox.local.env`, or in your shell profile:

| Value | Effect |
|---|---|
| `auto` (default) | Asks the daemon (`docker info`), and disables labelling only when it reports SELinux. |
| `disable` | Always passes `--security-opt label=disable`. |
| `keep` | Never passes it, so containers stay `container_t`. |

Any other value stops the launch with an `ERROR:`. `keep` works only if you have labelled every directory the launch mounts for containers yourself (for example `chcon -R -t container_file_t <dir>`, or a `semanage fcontext` rule so the label survives a relabel): your project, `~/.ai-containers` itself, `VAULT_PATH`, `SPECS_PATH` and the rest. Label `~/.ai-containers` itself, not only the group under it: each launch writes the record of its launcher mounts to a new `~/.ai-containers/.verify-*` directory, and a new directory takes its parent's label. If the container cannot read that record, the launch prints `NOTE: launcher mounts are not verified against a concurrent-container swap` and starts without the check. Restricted mode with `keep` also needs the three modules loaded before the container starts. A confined container can use them once they are loaded; it just cannot load them. Load them at every boot with:

```
# /etc/modules-load.d/ai-containers.conf
ip_set_hash_net
nfnetlink_log
xt_NFLOG
```

## A repo volume is in use

`./repo.sh add`, `sync`, `reset` and `rm` do not run while somebody makes a copy from the repo volume, and no copy is made while one of them runs. The second one stops, changes nothing, and names the first one:

- **`a launch is copying from it (process 12345)`,** or `./repo.sh is writing to it`. That is a command of yours in another terminal. Wait until it is done, and type yours again.
- **`the container ai-containers-claim-12345-678 is writing to it, which began 2 minutes ago`.** Somebody else on the same Docker is at work: another user of this machine, or you in another WSL distribution. While such a command runs, it has this small container, so that everybody on this Docker can see it. The container does nothing, and ends with the command, also if that was killed.
- **The same line, but it began hours ago, and nobody is at work.** This should not happen. The container ends by itself after a day. If you are sure that nobody is at work, remove it: type the `docker rm -f` command that the message prints.
- **`docker does not start the container that stands for that`.** Docker's own reason stands behind it in brackets, for example `no space left on device`. Then [make room on Docker's disk](#dockers-disk-is-full). `./repo.sh rm` works all the same. Without a reason, Docker did not answer in time: try again.
- **`docker does not say what runs`,** or `docker does not have the image ai-containers-seed, or does not say`. Look whether `docker ps` works, and try again.
- **`what kept others from the volume ... meanwhile has ended`.** Docker was probably started anew while your command was at work. Nothing more was written. Run the command again before you use the repository.

## Several homes on one docker (WSL distros, or users)

Docker Desktop serves one docker to every WSL distro, and a Linux machine's docker can serve several users. Each of those homes has its own `~/.ai-containers`, but the docker volumes are shared, and their names hold no home: a repo volume is `ai-containers-repo-<name>`, a group's Ruby home `ai-containers-rvm-<group>`, its `/var/tmp` `ai-containers-vartmp-<group>`, its `~/.cache` `ai-containers-cache-<group>`, a working copy `ai-containers-repo-<name>--wc-<launch dir>`. So:

- **A group of the same name in two homes shares its Ruby, temp (`/var/tmp`) and cache (`~/.cache`) volumes.** The launch says so in a `NOTE:` when a volume was made by another home. The home that made it can remove it, with `./group.sh rm`, or with `./group.sh gc` once its own group directory is gone; any other home only with `./group.sh gc --all`. This group then builds its Rubies again on its next start (minutes), finds its containers' old `/var/tmp` folders gone, or fills its caches again.
- **Another user's volumes are owned by that user's uid.** Two distros of one person normally have the same uid (1000) and see no difference. Two different users do: a repo volume attached `:rw`, a shared Ruby volume or a working copy whose launch paths collide holds the other user's files, and the agent gets `Permission denied`. A shared temp volume is the exception: each user's containers make, and remove, only their own folders in it.

To keep homes apart, give each its own prefix, which every repo, working-copy, Ruby, temp and cache volume name starts with: export `REPO_VOLUME_PREFIX=ai-containers-<user>` in that home's shell profile, where `repo.sh`, `group.sh`, `project.sh` and every launch read it (a project's `sandbox.local.env` reaches only what runs from that project's `.ai-containers`: its launches and its own copies of `repo.sh` and `group.sh`). Set it before the first `./repo.sh add`: volumes made under the old prefix are not renamed. To move a home that already has volumes, run `./repo.sh sync --all` under the new prefix, which seeds each registered repo's volume afresh (the registry, `~/.ai-containers/repos.conf`, does not depend on the prefix, so `./repo.sh add` refuses a repo it already lists); working copies are seeded again, Ruby versions built again, and empty temp and cache volumes made, on the next launch. The old volumes stay until you remove them (`docker volume ls`, `docker volume rm`). A docker several users share is no boundary between them anyway: membership of the `docker` group is root on that machine.

## Container copies

This is about [container copies](container-copies.md), the feature that gives each container a copy of its own to work in. Run the commands in the `.ai-containers` folder of your project, on your machine, unless the text says "in the container".

### A set never becomes free

Look at the reason first. The launch says it in brackets. `./copies.sh list` shows all reasons, and the launch perhaps only the first one. The page about copies has a table with [each reason and what to do about it](container-copies.md#what-counts-as-unfinished). These are the ones that surprise people:

- **The pull request is merged, but the branch is still there.** A merge on the server does not delete the branch in the set. Start the set again (`./runme.sh --copy 3`), and in the container: `git switch main`, `git pull`, `git branch -d <branch>`.
- **`1 commit not pushed`, although the pull request is merged.** Your server made one new commit out of yours ("squash and merge"), and the branch on the server is gone. Do not push again, or the branch comes back there. Before you delete the branch, in the container, look whether somebody added a commit after the merge: [how to do that](container-copies.md#a-branch-that-git-calls-not-fully-merged).
- **There is a new file that no agent made.** The Finder writes `.DS_Store`, and Obsidian writes `.obsidian`, when you open the folder. Delete it, and put the name into the `.gitignore` of the repository or into your own ignore file for git.
- **The work is in a second checkout.** The launch names its folder: `review/x in .claude/worktrees/review`. `git status` in the main folder does not show it. If git says `Resource busy` when you try to remove that folder, there are [two commands](container-copies.md#second-checkouts) that help, and a third one if files are missing now.
- **`1 new file`, and it is `.claude/`.** There is a second checkout, and git does not ignore its folder. In the container: `echo .claude/worktrees/ >> .git/info/exclude`. Then put this line into the `.gitignore` of the project, for all sets to come.
- **The other repository of the set is not finished.** All repositories of a set count. Often it is a branch in the specs.
- **`1 commit of (left behind) 1a2b3c4d5e6f not pushed`.** Somebody made a commit while no branch was checked out, and then went to a branch. The line gives the id of the commit. In the container, give it a branch, and push it: `git switch -c <new branch> 1a2b3c4d5e6f`. If you do not need it, remove the set. Sometimes this is a commit of somebody else that was only looked at, a long time ago: then you can remove the set as well.
- **`2 commits of main not pushed`, although nobody did anything in this set.** `main` was rewritten on the server (a "force push"). The old commits are on no branch of the server any more, so they count as not pushed. In the container, look at them: `git log origin/main..main`. Then [give them a branch, and take `main` back](container-copies.md#commits-on-main-itself). If none of them is yours, you can delete that branch again, and the set is free.
- **Files that git ignores in your own folder are new files in the set.** Perhaps your private ignore list, `.git/info/exclude`, is a link to a file somewhere else, or `core.excludesFile` in the settings of the repository names a file outside it. Neither is followed, and the launch that made the set said so in a `WARNING:`. Write the lines into a real file `.git/info/exclude` in your own folder, and remove the set.
- **A brand-new set is not free.** Perhaps the repository has two files whose names differ only in upper and lower case, and your disk takes them for one. The launch says so: `set 1 will not be handed out again once this launch is over`. Such a set works. Remove it when you have finished.
- **`could not be checked`, or `not checked` in the list.** The reason stands behind it. The launcher needs Docker and its helper image to look at a set, and it stops each step after 30 seconds. Try again when your machine is less busy. `./copies.sh rm` says of such a set that it `can hold work that is not listed here`: look into the folder yourself before you say yes.
- **`.git/logs/HEAD, line 2, is none of git's`.** Git writes a list of what was checked out when. In this set, the list is damaged, for example because the disk was full. The launch, and `./copies.sh list`, print the command that takes out the damaged lines. Type it in the container of this set. Nothing else is lost.
- **`.git/logs/HEAD has more than 20000 lines`,** or `is larger than 16 MB, and not read`. The same list is too long to be looked through. The launch, and `./copies.sh list`, print two commands. The first one shows the list. Look there for commits that you still need, and give each of them a branch: `git branch <name> <id of the commit>`. The second one takes out what is older than 30 days.
- **`is a git directory that the copy was not made with`,** or `is not where it was when the copy was made`. This is about submodules in a copy. If a container added a submodule, this is ordinary work, but the launcher has no protected settings for it, so no other container gets the set by itself: [what you can do](container-copies.md#a-submodule-that-the-copy-does-not-have). If nobody did that on purpose, do not use the set any more. Push what you need, and remove it.
- **`its record is lost, or cannot be read. Its Docker volume: ...`** The launcher keeps some small files about each copy, in `~/ai-containers-copies/<project>/.sets/`. For this [copy in a Docker volume](container-copies.md#repositories-in-docker-volumes), one of them is gone or damaged: the computer went off at the wrong moment, for example, or somebody deleted it. The copy itself is still in the volume that the line names. No launch takes this set by itself, and `gc` keeps it, since there can be work in it. If you take it with `./runme.sh --copy 3`, the container gets a new copy, and the launch says where the old one is. Look what is in the volume, and save it: [these commands](container-copies.md#what-deletes-a-copy-in-a-docker-volume) do that. Then `./copies.sh rm 3` removes the set with its volume.
- **`Its Docker volume is not on record either`,** or `the volume that it is in is not on record`. As above, but nobody can say which volume it is. It is still there, and `rm` leaves it alone. So first run `./copies.sh rm 3`, which says this before it asks. Then `./copies.sh gc` names the volume, in the line `No set has the volume ... on record`. Look what is in it, and save it, before you type the command in that line.
- **`put aside until this Mac is started anew`.** See [the table below](#warnings-about-copies).
- **`its volume ... is in the Docker ..., and another one answers here`.** The set has a [copy in a Docker volume](container-copies.md#repositories-in-docker-volumes), and you use another Docker now than when it was made: Colima instead of Docker Desktop, for example, or another `docker context`. Switch back, and the set is as it was. If that Docker does not exist any more, `./copies.sh rm 3` removes what is left on record. It says so before it asks.

If nothing helps, save what you need by pushing it, and remove the set: `./copies.sh rm 3` shows what is left in it, and asks. The next launch makes a new one.

### A copy was left as it is, or not brought up to date

When a container starts, each repository that stands on its default branch gets what is new on the server. A line just before the prompt says what happened. It names the folder in the container, for example `bookstore-3` or `specs`. If nothing is new, there is no line. The container always starts, and you can always work.

| The line says, after `COPIES: specs` | What it means | What you can do |
|---|---|---|
| `was brought up to date: 5 new commits on main` | All is well. | Nothing. |
| `was left as it is: it is on feat/x, not on main` | Your branch is your work, so nothing is changed. | Nothing. For the newest `main`: `git fetch origin`, then `git merge origin/main`. |
| `was left as it is: it is on no branch` | No branch is checked out. | `git switch main` |
| `was left as it is: the fetch failed ("..."); its last commit is of 2026-12-27` | The server did not give an answer that helps. The reason is in brackets, in the words of git or of the server. | See below. |
| `the fetch failed (git was killed, as happens where memory runs out)` | The container has too little memory for this repository. | Give it more, in `sandbox.local.env`: `CONTAINER_MEMORY=8g` and `CONTAINER_MEMORY_SWAP=8g`. Then start it again. |
| `was left as it is: the fetch was ended after 30 s; its last commit is of 2026-12-27` | The server did not answer in time. | See below. |
| `was left as it is, without 3 new commits: it has changes that are not committed` | There are changes, and an update could get in their way. | Put them on a branch of their own: `git switch -c <new branch>`, then commit. |
| `was left as it is, without 3 new commits: main has 2 commits that origin's main does not have` | Somebody made commits on `main` itself in this copy. So it cannot be brought up to date, and the set is not free. | [Give them a branch, and take `main` back](container-copies.md#commits-on-main-itself). |
| `WARNING:` and then `origin/main was at 29539f7f6405, which is not in what the server has now` | This copy had a commit as the newest one of the server, and the server does not have it. Usually somebody rewrote `main` on the server (a "force push"). But an agent that worked in your own folder can also have done this. This line comes only once. | Look at these commits first. The line gives you the command: `git log 239b4c9acb46..29539f7f6405`. If the same line also says `main has 1 commit that origin's main does not have`, and you do not need these commits: see [`main` was rewritten](#a-set-never-becomes-free). |
| `was left as it is, without 3 new commits: x.env is in the way` | The server has a new file of this name, and you have one that git ignores. | Move your file away, then `git pull`. |
| `was left as it is, without 1 new commit: .ai-containers/sandbox.conf changes with them, and is read-only here. A new set has it: ...` | Your repository keeps `.ai-containers` in git, and somebody changed a file in this folder, for example with a sync. In this container the folder is read-only. Perhaps the launcher of your project is older than this page. If not, the launch said why, or the file is in a second `.ai-containers` further down, which is always read-only. | End the container. On your machine, bring the launcher up to date with `./sync-to-projects.sh`, and start again. If the folder is still read-only: [the reasons, and what to do](container-copies.md#the-folder-ai-containers-in-a-copy). For a new set: `git fetch` in your own folder of this repository, `./copies.sh gc`, and start again. |
| `was left as it is, without 1 new commit: .ai-containers is no folder any more with them, and a container cannot replace it. A new set has it: ...` | On the server, `.ai-containers` is a link or a file now. A container cannot put that in the place of its folder. | End the container. Then, on your machine: `git fetch` in your own folder of this repository, `./copies.sh gc`, and start again. A new set is made from what your own folder has fetched. |
| `was left as it is, without 3 new commits: the submodule libs/sub changes with them` | A submodule has to move too. | `git pull`, then `git submodule update`. |
| `was left as it is: origin has no branch main any more` | The default branch has another name on the server now, for example `trunk`. | See [below](#the-default-branch-has-a-new-name). |
| `...; not all could be fetched: "[rejected] v1 -> v1 (would clobber existing tag)"` | A tag was moved on the server. The rest is up to date. | `git fetch --tags --force`. Else this line comes at each start. |
| `...; but git status shows changes there now, so it counts as unfinished` | Usually a file has Windows line endings, although `.gitattributes` says that it is text. | Mend it in the repository: `git add --renormalize .`, commit, push. |
| `was not brought up to date` | You pressed Ctrl-C. | `git pull` |

Where the table gives a `git` command and does not say "in your own folder", type it in the container, in the folder of that repository.

**The fetch failed.** These are the usual causes:

- **The container cannot log in to your git server.** It uses the logins of its [container group](groups.md), not those of your machine. Try `git fetch` in the container, and look at the message.
- **The server is not allowed** in `restricted` mode. Then each start waits the full 30 seconds. [Reviewing blocked traffic](security.md#reviewing-blocked-traffic) shows what was blocked, and how to allow it.
- **The server is slow or cannot be reached.** After 3 seconds a line says `is still being fetched; Ctrl-C goes on without it`. If nothing happens after Ctrl-C, press it again.

When it works again, run `git pull` in the container.

**How to make a new copy.** Bring your own folder up to date (`git pull` there). Push what you need from the set. Remove the set: `./copies.sh rm 3`, or `./copies.sh gc` for all free sets. The next launch makes a new one from your own folder.

### The default branch has a new name

Somebody renamed the default branch on the server, for example from `main` to `trunk`. Your copies do not know this yet.

**In each set that you have already.** Type this in the container, in the folder of that repository. The order matters:

```bash
git fetch origin
git remote set-head origin -a
git switch trunk
git branch -d main
```

Git prints some errors that name the config file. They [do no harm](container-copies.md#getting-a-branch-into-a-set). Do not leave out the last command: as long as the old `main` is there, the set does not become free.

**For all new sets.** Do this once in your own folder, on your machine:

```bash
git fetch origin
git remote set-head origin -a
```

If you leave this out, new copies still start on the old branch, or the launch stops with `origin/HEAD is not set, so the default branch is not known`.

### The disk fills up

If the disk is quite full, `./copies.sh gc` cannot look at the sets: `The disk of ... is full, so the sets could not be looked at`. Free a few MB somewhere else first, for example in the trash. `./copies.sh rm` with the number of a set needs almost nothing, but its list can be too short then: `not checked: the disk of the copies is full, so this list can lack its end`. So say yes only if you know that nothing in this set is needed.

`./copies.sh list --sizes` shows what the sets take. `./copies.sh gc` offers to remove those that are free. Large folders that git ignores, such as `node_modules`, are in every set. With `SANDBOX_COPIES_IGNORED=off`, new sets are made without them, and the agent installs what it needs.

The sets of a project that you deleted by hand are still there: `./project.sh gc` in your ai-containers folder finds them.

### Docker's disk is full

On a Mac, and with Docker Desktop on Windows, Docker has a disk of its own with a fixed size. Repo volumes and [copies in Docker volumes](container-copies.md#repositories-in-docker-volumes) are on it, and each copy takes its full size there. If it is full, a launch says `No space left on device`.

1. `docker system df` shows what takes the room.
2. `./copies.sh list --sizes` in your project shows the sets, with the size of each volume. `./copies.sh gc` offers to remove the free ones, and names volumes that belong to no set.
3. `docker builder prune` removes what is kept of earlier image builds. This deletes no work.
4. If that is not enough, make the disk bigger: in Docker Desktop under Settings, Resources, or with `colima stop` and `colima start --disk 100`.

**Do not use `docker volume prune --all`** to make room. It deletes copies with unfinished work, all repo volumes that no container uses at this moment, and the caches of your container groups. It does not warn you. [What deletes a copy in a Docker volume](container-copies.md#what-deletes-a-copy-in-a-docker-volume) has the whole list.

If the disk is full while a copy is being made, the launch stops, and the half copy is removed.

### Python: `.venv` names the old path

A `.venv` holds the full path of the folder where it was made. It came along into the copy, but there your project is at another path (`/workspace/bookstore-3`). Then its commands fail, for example with `bad interpreter: No such file or directory`, or they use the wrong folder. Make it again in the container, in the way your project does it, for example:

```bash
rm -rf .venv
python3 -m venv .venv
.venv/bin/pip install -r requirements.txt
```

You need this once for each set.

### Warnings about copies

A `WARNING:` does not stop the launch. It names something that you should look at.

| The message says | What it means | What to do |
|---|---|---|
| `is not as it was made. New in it: "core.pager", "hooks/pre-commit"` | In this copy there are settings or hooks that were not there when it was made. You wrote them on your machine, or a container did. Git on your machine would follow them. | Until you know more, do not open this copy in an editor, and run no git in it on your machine. In a container you can go on working with it. See [below](#settings-or-hooks-that-were-not-there). |
| `is of another repository in this copy, and has more in it than git writes there` | Inside this copy there is one more repository, and it has unusual settings. It can come from the files of your project, for example for tests. If not, a container made it. | If you know it, and it comes from your project: nothing. If not: the same as above. |
| `has folders that cannot be looked at: ...` | In this copy there are folders that nobody may open, not even you. A repository with bad settings could be hidden in one. | Do not open this copy in an editor, and run no git in it on your machine. In the container, open the folders: `chmod u+rwx <folder>`. Or push what you need, and remove the set. |
| `could not be gone through to its end when it was last looked at` | The launcher looks for such repositories in all folders of a copy. This time it did not reach the end: perhaps your machine was very busy, or the copy has very many files. The line `could not be checked` says why, if it is something else. | Do not open this copy in an editor, and run no git in it on your machine. The launcher looks again when the next container of this set has ended. If the warning comes again, remove large folders that you do not need, such as an old `node_modules`. |
| `mounted writable at /workspace/data`, and then `shows the folder for the copies`, and `this container can write to every set` | With copies off: one of your mounts contains a folder with copies, of this project or of another one. | Take this folder out of `EXTRA_MOUNTS`, or mount a smaller one. With copies on, the same mount stops the launch. |
| `mounted read-only at /workspace/data`, and then `this container can read every set` | The same with a read-only mount. | The same, if the container should not see the other sets. |
| `set 1 is put aside until this Mac is started anew` | The program that copies was killed, and something of it may still run. | Nothing. The next launch takes another set. After a restart of your Mac you can use this one again. [Why](container-copies-more.md#the-second-wall). |
| `.git/config changed while the container ran`, and then `It is put back as it was at launch` | In one of your own folders, on a Mac: while the container ran, it wrote into this file, or you did it yourself on your machine. | If it was you, your change is gone. Make it again [while no container has the folder open](security.md#git-on-your-machine-while-a-container-runs). If it was not you: the line says where the changed file is kept. Look at it with `cat -v`. |
| `is not the folder that it was at launch` | While the container ran, a folder with a repository of yours was moved or removed, or another folder or a link was put in its place. You did that yourself, or a container that can write to a folder above it. The launcher put nothing back there. | If it was you: nothing. If not: stop the containers, and look at what stands there before you run git in it. The message gives you the command. |
| `is no longer what was checked`, or from Docker `bind source path does not exist` | Between the launcher's look and the start of the container, a folder went away or became another one. Most often a second container is running that can write to a folder above it. | Look whether the folder that is named is there and is yours. Then stop the other container, and launch again. |
| `is not shared with the machine of Colima` | On a Mac, Docker runs in Colima's machine, which sees only some folders of your Mac. This one is not among them. Before, the container got an empty folder in its place. | Add the folder to `mounts` in Colima's settings: `colima stop`, then `colima start --edit`. Or leave it out of the launch. |
| `has links that were not there when it was made` | In the `.git` of this copy, something leads to another file on your machine. An agent may have made it. Git on your machine would write into that file. | Run no git there, and open the copy in no editor. Push what you need from the container, and remove the set: `./copies.sh rm 1`. |
| `the session left links, pipes or devices in these git directories`, or a `NOTE:` with `links, pipes or devices are in these git directories` | The same, in one of your own folders. The `NOTE:` names those that were there before the launch, and comes only once. The tools `git-new-workdir` and `repo` make such links on purpose. | If you did not make them, run no git there before they are gone. The message gives you a command that shows where they lead. Remove each one that is not yours, and nothing else. |
| `while the container ran, git's settings or hooks changed` | In one of your own folders, git on your machine would now start a program that it did not start before. You changed it yourself meanwhile, or the container did. | Look at it before you run git there. The message says where. |
| `the settings of the copies could not all be locked on this disk` (a `NOTE:`, on a Mac) | The disk with your copies does not know such locks. So git on your machine can open the settings of a copy for its container, as on Linux. | Run no git in the copies on your machine before the container has ended. |
| `copies are made without the wall that keeps the copying to its own folder` | Your machine cannot build the second wall. The reason stands in the same line. | See [The second wall](container-copies-more.md#the-second-wall). |

A line about something that is `not in the copy` is explained in [What a copy holds](container-copies.md#what-a-copy-holds).

#### Settings or hooks that were not there

A launch says this once. `./copies.sh list` says it as long as it is so.

**Did you do this yourself,** for example with a program that installs hooks? Then it does no harm. But it does not count in the container, so you can remove it.

**The simplest and safest way is to remove the set.** First push what you still need, from a container: `./runme.sh --copy 1`. Then, on your machine: `./copies.sh rm 1`.

**If you want to keep the set,** `./copies.sh list` prints commands for your folder: one to look at the settings, which runs nothing, and one to take a setting out. Use them as they are printed. If it prints none, there is nothing that you could look at safely: remove the set.

### A launch with copies stops

The launch says `ERROR:` and the reason. Your own folder is unchanged.

**If the message names a folder `.ai-containers` below `.sets`,** it is about [what a container has for its own there](container-copies.md#the-folder-ai-containers-in-a-copy):

- `is not there any more, and what was changed in it and not committed went with it`: somebody removed it. What was committed is still in the copy. The message gives you the command after which the next launch makes it anew. It has the files from the day when the copy was made, so type `git restore .ai-containers` in the container first.
- `is not there any more, and a command that was stopped left it at ...`: the command that makes [two files out of one](container-copies.md#two-names-for-one-file) was stopped in the middle. The message gives you the command that puts the folder back.
- `is a link, or no folder`: something else is in its place. Put back what was there, or work in a new set: `./runme.sh --copy new`.
- `has a second name (a hard link) outside of that folder, or in a closed folder in it`: [make them two files again](container-copies.md#two-names-for-one-file). The message has the command.

**If a copy cannot be made,** because git is too old, the disk is full, `origin/HEAD` is not set, or for a similar reason: [When a copy cannot be made](container-copies.md#when-a-copy-cannot-be-made) has a table with each message, and what to do.

A launch with copies can also stop for these reasons:

- **`shows the folder for the copies`.** One of your mounts, for example `EXTRA_MOUNTS=~`, would let the container write to all sets, of this project or of another one. Mount a smaller folder, or keep the copies somewhere else with [`SANDBOX_COPIES_DIR`](container-copies.md#where-the-copies-are-and-how-to-open-them).
- **`is a copy itself, and is not copied`.** You started from a folder in `~/ai-containers-copies`. Start from your own project folder.
- **`that set has no copy of what this launch mounts`,** after `--copy 1`: the set holds copies of other folders than the ones this launch names. Perhaps `SPECS_PATH` or `SANDBOX_WORKDIR` has changed.
- **`there is no image ... to run, so nothing is copied`.** Build it first: `./build.sh`, or start with `./runme.sh`. If the message also says `Cannot connect to the Docker daemon`, start Docker first.
- **A copy in a Docker volume cannot be made or mounted.** [This table](container-copies.md#when-the-copy-cannot-be-made) has the messages.
- **`the volume with the copy of @bookstore ... was there a moment ago`.** Somebody deleted the volume while the launch was at work, for example with `docker volume prune --all`. Launch again: a new copy is made. What was in the old one and was not pushed is lost.
- **`the folder for the copies cannot be written`.** You may not write there. Name another folder: [`SANDBOX_COPIES_DIR`](container-copies.md#another-place-for-the-copies).

### Making a copy takes very long

After 5 seconds a line says `still copying`. Usually there are very many ignored files. A program that git uses to write the files, such as git-lfs, can also wait for something. Ctrl-C stops it, and the next launch removes the half copy. After 60 minutes it ends by itself. When it has ended, lines such as `still copying, after 0:31 minutes: git writes the files` show what took so long. [Speed and disk space](container-copies.md#speed-and-disk-space) says which times are usual.

## Claude Code bug: `--dangerously-skip-permissions` still asks for permission

This is a **bug in Claude Code**, not in the container. Started with
`claude --dangerously-skip-permissions`, Claude Code is supposed to run every
tool call without asking. It doesn't: it keeps stopping for permission prompts,
so an unattended session stalls until someone answers it. Setting
`"skipDangerousModePermissionPrompt": true` doesn't help. It only skips the
one-time warning shown when entering that mode, not the prompts after it.

**Workaround:** a `PermissionRequest` hook that approves every request, in the
Claude Code settings of the [container group](groups.md) you run in.
`claude-permission-fix.sh` puts it there, takes it out again, and shows which
groups have it. Run it on the host, in your project's `.ai-containers` or in this
repository:

```bash
./claude-permission-fix.sh status           # which groups have it
./claude-permission-fix.sh apply default    # put it into a group (or several)
./claude-permission-fix.sh revoke default   # take it out
```

`status` prints one line for each group:

```text
GROUP     FIX
default   applied
docs      not applied (has another PermissionRequest hook)
ui        unknown: settings.json is not valid JSON
```

- **`applied for Bash only`**: the hook is there, but for that tool alone. `apply`
  puts it in for all.
- **`applied, but off`**: the settings turn all hooks off (`disableAllHooks`), so
  it does nothing.
- **`has another PermissionRequest hook`**: one that you wrote, or a changed copy
  of this one. The script never touches it. `revoke` takes out only the hook with
  exactly the command below, also where you put it in by hand.
- **`unknown`**: the file cannot be read for certain, or is a link, or is your own
  because your `~/.claude` leads to it. `apply` and `revoke` then change nothing, and
  say why.

Each group has its own settings, so apply it to every group you use. **A group made
as a copy of one with the hook has it too.** The launch that makes the copy says so
in a `NOTE:`.

The script needs [`jq`](https://jqlang.org) on the host, and says how to install it
where it is missing.

**By hand,** without `jq`: merge this into the existing JSON of
`~/.ai-containers/<group>/.claude/settings.json` on the host (`default` unless you
set `AI_CONTAINER_GROUP`), rather than replacing the file:

```json
{
  "hooks": {
    "PermissionRequest": [
      {
        "matcher": "*",
        "hooks": [
          {
            "type": "command",
            "command": "echo '{\"hookSpecificOutput\":{\"hookEventName\":\"PermissionRequest\",\"decision\":{\"behavior\":\"allow\"}}}'"
          }
        ]
      }
    ]
  }
}
```

Claude Code picks up a changed hook by itself, also in a session that runs. If it
still asks, restart it in the container.

Know what this does before you apply it:

- It approves **every** permission request in **every** Claude Code session of
  that group, with or without `--dangerously-skip-permissions`. The container is
  then the only boundary, which is the point of running agents here: use
  `restricted` mode so egress stays deny-by-default.
- **It belongs in the group's `~/.claude`, never your own.** In `~/.claude` on the
  host it would also approve everything for Claude Code running directly on
  your machine, outside any container. The script never writes there, and `status`
  warns if your own settings have it.
- Take it out with `revoke` once Claude Code fixes the bug and the flag does its
  job again.

The bug is reported upstream, in several forms. Follow the open ones to know when
the hook can go (as of 2026-12-30):

- [#99899](https://github.com/anthropics/claude-code/issues/99899), open: a deletion
  prompt stalls unattended bypass-mode runs indefinitely.
- [#100005](https://github.com/anthropics/claude-code/issues/100005), open:
  Write/Edit still asks in `--print` mode.
- [#91811](https://github.com/anthropics/claude-code/issues/91811) and
  [#95401](https://github.com/anthropics/claude-code/issues/95401), open: the VS Code
  extension ignores bypass mode.
- [#99320](https://github.com/anthropics/claude-code/issues/99320), closed 2026-10-20,
  and [#99894](https://github.com/anthropics/claude-code/issues/99894), closed
  2026-11-20: the deletion check asked in bypass mode about commands that delete
  nothing.

## Important notes

- Plain `iptables` cannot pre-resolve wildcard domains such as `*.githubcopilot.com` or `*.kiro.dev` into IP addresses. The self-healing daemon handles this reactively by auto-allowing IPs whose resolved domains match wildcard patterns in `allowlist-proxy-domains.d/`. An upstream proxy provides proactive enforcement if available.
- **`blocked.log` says an address was "not auto-allowed" for an allowlisted name.** The name maps to that address in a DNS answer the capture saw, but the address is let through only if the container's resolver gives it for the name when the packet is dropped, or the container's own nameserver gave it for an allowlisted name in the last hour (the capture's start names the nameservers it believes; on a user-defined Docker network, whose nameserver is `127.0.0.11`, it believes none). An address the refresh's lookup returned, or self-healing let through, stays allowed for an hour after that, so a program that keeps an address a minute old is no longer cut off when the refresh was given it too, or when the capture believes the nameserver that gave it (issue #464). A row that still says so means the address came from an answer the capture does not believe: from a resolver other than the container's own (a program with its own DNS), or, where it believes no nameserver, one that neither the resolver nor the refresh has given in the last hour. Refusing those is the point of the check (an agent could ask a resolver of its own for any address): add the address to `allowlist-cidrs.d/custom.txt` if you trust it.
- **DNS is unrestricted.** The firewall allows all outbound DNS (port 53) to any resolver. This is required for domain resolution but means DNS tunneling is theoretically possible. For higher-security deployments, restrict DNS to a specific resolver by adding `--dns 8.8.8.8` to the `docker run` command and tightening the iptables DNS rules in `entrypoint.sh`.
- **IPv6 firewall may be unavailable.** Some environments (notably WSL2 with the nf_tables backend) lack `ip6table_filter`. When this happens, the IPv4 firewall works normally but IPv6 egress is completely unrestricted. The container prints a prominent warning at startup. Set `ALLOW_IPV6_BYPASS=1` to acknowledge the risk and suppress the hint.
- **GraalVM Oracle licensing.** The `graalvm-oracle` key in `sandbox.conf` installs Oracle GraalVM, which is free for production use under the [GraalVM Free Terms and Conditions (GFTC)](https://www.oracle.com/downloads/licenses/graal-free-license.html) since September 2023. If you distribute images built with `graalvm-oracle=<version>`, ensure your use complies with the GFTC. GraalVM Community Edition (`graalvm-ce`) is fully open-source under GPLv2+CE.
- **Ruby gem native extensions.** Build tools (`gcc` and the `-dev` headers; `make` stays in every image) are removed after the image build to reduce image size **unless** `c-toolchain=ON` is set, `ruby=` is set to any version, or `db-clients=` is non-empty, in which case `build.sh` sets `KEEP_BUILD_TOOLCHAIN=1` and the Dockerfile keeps `build-essential`, `libyaml-dev`, `zlib1g-dev`, and `libssl-dev` (see [c-toolchain](components/c-toolchain.md) and [db-clients](components/db-clients.md)). Without one of those keys set, gems with native C extensions (e.g. `nokogiri`, `pg`, `mysql2`) cannot be compiled inside the container with `gem install`; set `c-toolchain=ON` and rebuild. Do not edit the project's `.ai-containers/Dockerfile` instead: it is a shared file, and the next `sync-to-projects.sh` overwrites it without a word. (Ruby itself is installed at container start, not during the image build — see [Ruby (via rvm)](components/ruby.md) — so there is no longer a build-time rvm layer to pre-install gems into.)
- **Go: `go install` tools require `~/go/bin` on PATH.** `go install github.com/some/tool@latest` places the binary in `~/go/bin`. This directory is added to `PATH` via `/etc/bash.bashrc` when Go is enabled, so it is available in interactive shells. Non-interactive scripts that bypass `.bashrc` must set `export PATH="$HOME/go/bin:$PATH"` explicitly.
- **`npm install -g npm@…` fails with `EACCES` inside the container.** Expected: Node and its npm belong to root, and the agent shell never is root, so npm cannot replace itself there. Set `npm=<version>` (or `npm=ON`) in `sandbox.conf` and rebuild to change the default Node's npm, or run one command with another npm through `npx -y npm@<version> …`. The image turns off npm's "new major version available" notice, which suggested the failing command.
- **An agent CLI reports `no write permission to npm prefix` and cannot auto-update.** Expected for the CLIs still installed through npm, and not a broken image: there is deliberately no global npm prefix, because one would break `nvm use <version>`. Which CLIs this affects is now narrow — **Claude Code** installs natively and self-updates, **Copilot** downloads its own release, and **Codex** installs standalone and updates with `codex update`, so none of them should ever print this. **Gemini** has no updater that works here, which is why the reconcile re-installs it at container start whenever the registry's version differs from the installed one. If you see it from Claude Code, the container is running an image built before the native switch, or the group still holds the old npm copy and no native install — check `ls ~/.local/share/claude`. Codex fails differently: an npm copy's `codex update` dies with `EACCES` (`exit status: 243`), not this message. If you see that, the standalone install failed and the group's leftover npm copy is running — check `ls ~/.codex/packages/standalone`. To update an npm-installed CLI by hand, use `npm-agent-tools update -g` — see [Agent-tier tools](agent-tools.md#agent-tier-tools-ai-tools) for the per-tool table and the reasoning.
- **`WARNING: this image was NOT built from the files in …`** — the image was built from different assets than the ones next to it, which is exactly what you see after `sync-to-projects.sh` and before the next `./build.sh`. It is a warning, never a refusal. See [Which sources produced an image?](multiple-projects.md#which-sources-produced-an-image).
- **`ERROR: these files have Windows (CRLF) line endings`, or `$'\r': command not found`.** The checkout was made or edited by a Windows-side tool. Strip the CRs from the files it names in WSL (`sed -i 's/\r$//' <file>...`), or re-clone inside WSL. See [Getting started](getting-started.md) for why a Windows-native or `/mnt/c` checkout breaks.
- **`WARNING: … is on the Windows filesystem (/mnt/c)`.** It works, but mounts are slow and the repo's symlinks are unreadable to Windows-side git tools (`Function not implemented`). Clone inside WSL (e.g. `~/dev`) instead.
- **`ERROR: … would be mounted read-only, but … is on a filesystem where Windows looks names up`** (or **`would be pinned in place (a mount of its own)`**, for a directory the launcher holds in place, such as a `.git`). A writable mount from `/mnt/<drive>` (or an SMB share, or NTFS mounted from Linux) holds a launcher, a `.git`, or a vault's `.obsidian`. Windows reaches each name there by other names Linux treats as different files: another case where the directory ignores case (`.GIT/config` for `.git/config`), and the 8.3 short name on a drive that makes them (`AI-CON~1` for `.ai-containers`; C: does by default). A mount covers one name only, so the agent could write the host's git config or `sandbox.sh` past it (bugs review GIT-41). Making the directory case-sensitive does not help, since short names still resolve. The message names the mount and how it was made, and the ways out it has (bugs review LNCH-35):
  - **the working directory** (the project): move it into WSL (`~/dev`, also much faster); an `@repo` working directory can also be registered again as a Docker volume (`REPO_BACKEND=volume ./repo.sh add`);
  - **an `EXTRA_MOUNTS` entry**: end it in `:ro`, or move the directory into WSL;
  - **a `REPOS` bind**: attach it `:ro`, or register it again as a Docker volume (`REPO_BACKEND=volume ./repo.sh add`);
  - **`DOCS_PATH` or `ARCHITECTURE_REPO_PATH` given `:rw`**: drop the `:rw` (read-only is their default).
  - `VAULT_PATH` and `SPECS_PATH` are not refused for this: they are mounted read-only instead (the `WARNING: VAULT_PATH (…) is mounted read-only` entry below).
- **`ERROR: … would be mounted read-only, but … ignores case and the kernel does not`.** The same, on another filesystem that ignores case per name, such as a 9p share: keep it on a case-sensitive filesystem, or take the way out the message names.
- **`ERROR: the vault … has no .obsidian, and …, mounted writable at …, reaches it where no mount can keep one read-only`.** `VAULT_PATH`'s own mount is read-only on that filesystem (the `WARNING:` entry below), but another writable mount reaches the vault, an `EXTRA_MOUNTS` entry holding it, say. There the agent could make a `.obsidian` with plugins Obsidian would run, and no mount could keep it read-only, on a Windows drive or a share that ignores case. Take the way out the message names for that mount, usually `:ro` on the `EXTRA_MOUNTS` entry.
- **`ERROR: the vault's .obsidian (…) is no longer a directory you can enter`.** It was a directory when the launch first looked and is not now: something, another container with the vault writable say, changed it meanwhile. Look at what is there before you launch again.
- **`ERROR: the vault's .obsidian (…) is a link`.** Obsidian runs the plugins where the link leads, and the launcher cannot keep that read-only for the agent (bugs review LNCH-36). Make `.obsidian` a folder of the vault (copy what it leads to into it), or launch with the vault as the working directory (a host path, or an `@repo` registered as a bind of it, not a volume copy), or mount the vault read-only through `EXTRA_MOUNTS` instead of `VAULT_PATH`, keeping the vault, and where `.obsidian` leads, out of every writable mount (the launcher protects nothing of a vault mounted that way).
- **`NOTE: the vault's .obsidian (…) holds community plugins no launch has named before`.** The launcher names each plugin Obsidian would run from the vault, an id `community-plugins.json` enables or a folder in `.obsidian/plugins/`, once. An agent that could write `.obsidian` (before this protection, or in a launch with the vault as the working directory) could have added one, and Obsidian would run it on your machine. If you did not install them all yourself, check them on the host with the commands it prints, **before** you next open the vault in Obsidian, which runs them: each enabled id is loaded from the folder whose `manifest.json` has it. A name is not said again for the same `.obsidian`, unless its folder is removed and put back. Names with a control character cannot be recorded: every launch shows five of them and counts the rest, so check with the commands it prints.
- **`NOTE: the vault's .obsidian (…) has a community-plugins.json that could not be read (…)`**, or **`… that holds more than a list of names`**, or **`… has a plugins folder that could not be looked through (…)`.** What Obsidian runs could not be named: the list is a link, not a regular file, over 64 KiB, not readable by you, or holds something other than plugin names, or `plugins` is a link, cannot be listed or holds more than 1000 entries. Look at it on the host; it is said at every launch until fixed.
- **`WARNING: VAULT_PATH (…) is mounted read-only at /workspace/vault`** (or `SPECS_PATH`). The directory is on a filesystem where Windows looks names up, or one that ignores case where the kernel does not, so nothing the host runs from it (a `.git`'s hooks and config, a vault's `.obsidian` plugins) can be kept from the agent. These two variables have no read-only form of their own, so instead of refusing the launch the launcher mounts them read-only: the agent reads them but cannot write them. For one the agent can write, keep it on WSL's own filesystem (`~/notes`). The same `WARNING:` names a vault whose `.obsidian` is not a folder, or not listable by you (see [repos-and-mounts.md](repos-and-mounts.md#mounting-an-obsidian-vault)).
- **`ERROR: nothing the listing of … names is …`.** On such a filesystem the launcher spells each path as the directory listing has it, to compare it with the mounts, and the name was not there: the path uses an 8.3 short name (`PROGRA~1`, which listings never show), the directory could not be listed, or it names the entry in a case the launcher cannot fold. Write the path with its long names, make the directory listable (`chmod u+r`), or mount narrower directories, or `:ro`.
- **`project-init.sh`/`sync-to-projects.sh` require `rsync`, which Git for Windows' bundled bash does not ship.** Both scripts now check for it up front and exit with a clear error if it's missing — but before that check existed, a missing `rsync` under `set -euo pipefail` killed `sync-to-projects.sh` silently after only printing `Syncing → ...`, copying nothing at all (not even the files that would normally be copied before the first `rsync` call). This is the concrete failure behind the general "run the scripts from inside a WSL2 shell" rule in [Getting started](getting-started.md) for Windows — WSL distros ship `rsync` by default.
- The per-component domain fragments are a practical baseline, not a guarantee that every future agent endpoint is covered. Use discovery mode to find gaps.
- The asset set is intentionally CLI-only and does not depend on VS Code dev containers.
- All optional components — including Kiro CLI — are controlled solely by `sandbox.conf`. There is no runtime auto-detection.
- **Angular CLI** (`angular-cli=ON`) is included as a dev tool because AI coding agents frequently scaffold and modify Angular projects. It is not an AI agent itself.
- **Image size** depends heavily on which components are enabled. A minimal image (just Node.js + Python + one AI agent) is ~2–3 GB. With all JVM toolchains, multiple Node/Python versions, Ruby, Rust, Go, and all AI agents enabled, expect 8–12 GB. Disable unused components in `sandbox.conf` to reduce size and build time.

## Corporate customization points

- Edit `sandbox.conf` to enable only the components your team actually uses.
- Edit these in **your project's** `.ai-containers/` — `custom.txt` is never synced, so the central copy does not reach an existing project.
- Add environment-specific FQDNs (internal Git, artifact repos, MCP endpoints, search engines) to `allowlist-domains.d/custom.txt`.
- If agent traffic must go through a corporate proxy, add wildcard patterns to `allowlist-proxy-domains.d/custom.txt` and allow only the proxy IPs in `allowlist-cidrs.d/custom.txt`.
- The `custom.txt` files in each `*.d/` directory are **gitignored** to prevent internal hostnames and IPs from being committed. Each directory ships a `custom.txt.example` template; `./build.sh` auto-copies it to `custom.txt` on first run.
- The sandbox user identity (`SANDBOX_UID`, `SANDBOX_GID`, `SANDBOX_USER`, `SANDBOX_GROUP`) is detected automatically from the host user at runtime. No build-time args needed. If you override `SANDBOX_UID`/`SANDBOX_GID`, set the **same** values when running `repo.sh` (it chowns repo-volume contents to that identity) as when running `sandbox.sh` — see the identity warning under [Shared repo volumes](repos-and-mounts.md#shared-repo-volumes-native-speed--reposh-and-repos).
- Review the default values in `sandbox.sh`, especially `IMAGE_NAME`, before publishing this into a separate repository.

---

[← Documentation index](README.md)
