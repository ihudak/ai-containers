# Container copies: a damaged .git, and the second wall

This page has two parts that you do not need on the first day. Everything else is on the page about [container copies](container-copies.md).

- [A damaged .git](#a-damaged-git): how to replace a folder of yours that cannot be copied, without losing work.
- [The second wall](#the-second-wall): what the launcher does so that making a copy cannot harm your machine, and the setting `SANDBOX_COPIES_WALL`.

## A damaged .git

If something in `.git` is missing or damaged, the launch stops. This is also so when only the settings in `.git/config` are damaged. The container does not get your own folder instead.

Do not repair it by hand. Make a fresh clone, and put it in the place of the old folder. This also helps if your folder borrows from another one, or does not have all branches of the server. In this example the project is `~/dev/bookstore`. End the containers that use it first.

```bash
cd ~/dev
mv bookstore bookstore-old
git clone <address of the repository> bookstore
mkdir -p bookstore/.ai-containers
cp -Rp bookstore-old/.ai-containers/. bookstore/.ai-containers/
```

The last two lines bring your settings for the containers. Copy other files that git ignores as well, if you need them, for example `.env`. The sets that you have already stay as they are, and still belong to this project.

**Commits that you did not push, and stashes.** If the old folder has some, bring them over too. First look whether its `.git` is really its own:

```bash
cd bookstore
ls -ld ../bookstore-old/.git ../bookstore-old/.git/commondir
```

Go on only if both of these are true:

- The line that ends in `.git` begins with `d`. So it is a folder, and no link and no file.
- For `commondir`, `ls` says `No such file or directory`.

If one of them is not true, **stop here.** This `.git` leads to another folder on your machine, or it is gone, and there is nothing to bring over from it. The commands below would then read that other folder, or write there. An agent may have put the link or the file there. (If you made the old folder yourself as a second checkout, with `git worktree`, nothing is lost: your commits are in the repository that it belongs to.)

If both are true, bring over the branches and the newest stash:

```bash
git fetch ../bookstore-old 'refs/heads/*:refs/heads/old/*'
git fetch ../bookstore-old refs/stash:refs/heads/old-stash
git branch
```

Each branch of the old folder now has a name with `old/` in front. The newest stash is the branch `old-stash`. Older ones stay in the old folder. (If there is no stash, the command for it says `couldn't find remote ref refs/stash`. That is no problem.) Now push each branch that you know and still need, for example `feat/search`. Then containers can get it too:

```bash
git push origin old/feat/search:feat/search
```

`git stash apply old-stash` puts the changes of the stash into your files, on the branch where you are.

The two `git fetch` commands only read the old folder, and run nothing that its settings name.

**If `git fetch` fails,** look for the words of its message here. The first two repairs write into the `.git` of the old folder, so do them only after the look above:

- `bad config line`: the settings of the old folder are damaged. Put them aside, and write new ones that are nearly empty. Then try again:

  ```bash
  mv ../bookstore-old/.git/config ../bookstore-old/config-damaged
  printf '[core]\n\trepositoryformatversion = 0\n' > ../bookstore-old/.git/config
  ```

- `does not appear to be a git repository`: often only the file `.git/HEAD` is missing. If `ls ../bookstore-old/.git/HEAD` does not find it, write a new one, and try again:

  ```bash
  echo 'ref: refs/heads/main' > ../bookstore-old/.git/HEAD
  ```

- Something is missing or cannot be read: take the branches one by one, with their names in the place of the `*`. So you get at least those that are whole.

This is only for getting your work out. Do not go on working in the old folder.

Keep `bookstore-old` until you are sure that nothing is in it that you still need: changes that you did not commit, commits that you did not push, and stashes are only there.

## The second wall

An agent may have written files in the folder that is copied. So the launcher follows strict rules when it makes a copy: it runs no program that the repository names, and it follows no link out of it. The [security page](security.md#what-runs-on-your-machine-when-a-copy-is-made) describes these rules. They are the first wall.

The second wall is there in case one of these rules has a gap. Everything that works on the copy runs closed in: the script, git, and the filters that git starts. On a Mac this is a part of macOS, `sandbox-exec`. On Linux it is a container that lives as long as the copying takes, and `docker ps` can show it as `ai-containers-copying-...`.

The wall has been tried on macOS 27 (Apple silicon), on Ubuntu 24.04 (arm64), on openSUSE Tumbleweed with SELinux (x86_64), and on Windows with WSL 2 and Docker Desktop (Ubuntu 26.04, x86_64).

If you have another machine, for example one with Docker Engine in WSL, this is what it means for you until somebody has tried it: the first wall is there in any case. With `SANDBOX_COPIES_WALL=on`, the launcher uses the second one if it can, and says so if your machine can never build it. Before you switch copies on there, you can try the wall yourself. In your ai-containers folder:

```bash
bash tests/wall-on-this-machine.sh
```

It takes five to ten minutes, and works only in a temporary folder of its own. Look at the last line:

| The last line | What it means |
|---|---|
| `ALL WELL` | The wall holds on this machine. |
| `NOT ALL ASKED: 2`, or another number | Nothing failed, but some things could not be tried. The lines above it name them. |
| `NOT WELL` | Something did not hold. Do not switch copies on here yet, and please report it, with the lines that begin with `FAIL`. |

**What it promises.** What makes the copy

- can change nothing on your machine outside the new copy (and a temporary folder of its own),
- and has no network.

It also ends the copying if that does not end by itself: five minutes after [the time that a copy has](container-copies.md#speed-and-disk-space).

**What it does not promise: reading.** Programs inside cannot read the usual places of keys by the usual ways. Do not count on it. The usual places are, for example, `~/.ssh`, `~/.aws`, the login of Docker, the data of your browsers, the history of your shell, and your other sets. Everything else that you can read, they can read too. Of the variables in your shell, only a few harmless ones go in, such as `PATH` and `LANG`.

**With WSL,** programs inside see of your Windows drives (`/mnt/c`) only what the copy needs, if it lies there: the folder that is copied, the repository that it belongs to (if you made the folder with `git worktree`), the `.ai-containers` folder from which you launch, and the files of your own git settings. Two things to know:

- If you mounted a Windows drive inside your home directory yourself (`mount -t drvfs`), programs inside see it with your home directory, and the logins of your Windows programs on it.
- Your Windows home directory itself (`C:\Users\<name>`) cannot be copied, because keys and logins lie in it. The launch says so, and stops. Put the project in a folder of its own.

**The setting** is `SANDBOX_COPIES_WALL`, in `sandbox.local.env`. It counts only there or in your shell, not in `sandbox.env`.

| Value | What happens |
|---|---|
| `on` (also if it is not set) | Copies are made behind the wall. If your machine can never build it, the launch says so, and makes the copy without it: `WARNING: copies are made without the wall that keeps the copying to its own folder`. |
| `must` | As `on`, but if your machine can never build the wall, the launch stops. |
| `off` | Copies are made without the wall, and nothing is said. |

**When your machine can never build it,** the `WARNING:` gives the reason:

| The reason in the message | What you can do |
|---|---|
| `docker is too old`, or `this Linux is too old` | The wall needs Docker 25 and Linux 5.12, or newer. |
| `docker runs on another machine` | Use a Docker on this machine. |
| `docker runs in a machine of its own, Docker Desktop's` (on Linux) | Use Docker Engine instead of Docker Desktop. |
| `this docker gives a container other user numbers than yours` | Your Docker runs without the rights of the administrator ("rootless"), or changes user numbers. It works with a Docker that does not. |
| `this runs inside another sandbox` (on a Mac) | You started the launch from inside another protected program, for example from the shell of an agent. Launch from a terminal of your own. |

**When it cannot be built just now,** for example because Docker does not answer, the launch stops: `there is no wall around the copying now`. It does not go on without the wall, also not with `on`. The message says why. Launch again when that is solved.

**A filter of your own does not work.** This is about a program that you set up yourself in your own git settings (`git config --global filter...`). Git LFS works behind the wall. We expect the same of git-crypt, but nobody has tried it yet. Your own filter does not work there if it needs

- the network,
- a key agent (`ssh-agent`, `gpg-agent`), or one of the usual places of keys,
- a variable of your shell that does not go in, such as a token,
- a program or a file on a Windows drive, with WSL,
- or a file outside the copy that it can write to.

The launch then says `a filter did not work`, or it stops with an `ERROR:`. If you know this filter and trust it, you can make the copy without the wall, for this one launch:

```bash
SANDBOX_COPIES_WALL=off ./runme.sh
```

This means: while this copy is made, only the first wall protects you, and your filter, like everything else that works on the copy, can write wherever you can and use the network.

Never do this because a line that begins with `|` tells you to. The launch puts this mark in front of everything that comes from behind the wall. What a filter prints is among it, and an agent can have a say in that.

**On a Mac, a set can be put aside until you restart.** If the copying is killed, nobody can say for sure that everything behind the wall has ended. So this set rests: `set 1 is put aside until this Mac is started anew`. No work is lost: no container ever had this half copy, and other copies in the set stay as they are. The next launch takes another set. After a restart, a launch clears the half copy away, and you can use the set again.

---

[← Container copies](container-copies.md) · [Documentation index](README.md)
