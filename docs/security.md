# Security model, allowlists and tokens

## Security model (restricted mode)

1. **iptables** sets a deny-by-default OUTPUT policy and allows only the allowlisted destinations.
2. **Capability drop**: after iptables is configured, the agent shell is started via `capsh --drop=cap_net_admin,cap_net_raw`, so it cannot modify firewall rules or create raw sockets regardless of file permissions. It also starts with `no_new_privs`, and the container is started with `--security-opt=no-new-privileges`, so no setuid-root or file-capability binary — from the agent shell or from a `docker exec` session — can give it root or a capability back.
3. **Non-root user**: the agent runs as a sandbox user whose username, UID, and GID match the host user that started the container (detected automatically by `sandbox.sh` via `id -u`, `id -g`, `id -un`, `id -gn`). Override by setting `SANDBOX_UID`, `SANDBOX_GID`, `SANDBOX_USER`, `SANDBOX_GROUP` before running.
4. **Background daemons**: the ipset refresh loop and the blocked-traffic capture daemon are forked before the capability drop and retain their root capabilities to do their jobs.
5. **Self-healing allowlist**: when a blocked IP maps to a domain that is already in `allowlist-domains.txt` or matches a wildcard pattern from `allowlist-proxy-domains.txt`, the daemon adds the IP to the active ipset on the fly — but only after asking the container's own resolver for that domain and finding the IP among its answers, or after finding that the container's own nameserver (one listed in its `/etc/resolv.conf`) gave that IP for an allowlisted name to some program in the container within the last hour. The second covers names that get a different answer on each lookup, where a program keeps using the address it was given. It trusts a little more than the first: the agent can send that query itself, so someone outside who can send this host packets that look as if they came from the nameserver needs only one such packet. Only an answer that came in from the network counts, and only the addresses it gives for the name asked, never the extra ones a resolver may add. A nameserver on loopback, at an IPv6 link-local address or at an address of the container itself is never believed, since the agent could answer from there; and in restricted mode the agent cannot send IPv6 from an address that is not the container's, which a process with no privilege otherwise can. The daemon learns which domain an IP belongs to by watching DNS responses, and those prove nothing: DNS (port 53) is open to every resolver, so the agent can ask one of its own choosing for an allowlisted name and get any address back, without needing a raw socket. Earlier versions trusted that answer, and this page said `CAP_NET_RAW` being dropped prevented it; it did not. The daemon's lookup tables are kept in a root-only directory (`/run/agent-blocked-internal`, mode 700). The three files it writes for you in `.agent-blocked/` live in a directory the agent can write, so the daemon, which runs as root, opens each one once at start, removes a link or anything else that is not a regular file there first, and never writes by name: a link the agent planted there once made it append to the firewall's own allowlist. Set `SELF_HEALING_ENABLED=0` to disable self-healing entirely and use logging-only mode.
6. **Launcher files are read-only**: a project's `.ai-containers/` holds what the host runs or reads at the next launch — `sandbox.sh`, `build.sh`, the `Dockerfile` and `entrypoint.sh` it builds, `sandbox.env`, `sandbox.conf`, `container.env`, `container.local.env`. The usual launch mounts the whole project read-write (`SANDBOX_WORKDIR=..`), so `sandbox.sh` mounts that directory a second time, read-only, inside every writable mount that exposes it; the rest of the mount stays writable. The same applies to **any other launcher** a writable mount exposes — a directory holding both `sandbox.sh` and `sandbox-common.sh`, up to six levels down (so an `ai-containers` checkout counts, not only a directory named `.ai-containers`) — for example a parent directory in `EXTRA_MOUNTS`, or a project attached as a `:rw` repo. When the mount is rooted above the launcher, every directory in between is also bound onto itself, read-write, so it cannot be renamed out from under the read-only copy. Without this an agent could switch the next launch to open mode, add mounts, or change code the host runs — in a directory that is gitignored, so `git status` would never show the edit. The launch prints a `READ-ONLY:` line for each one. Edit these files on the host. If you reach your project through a **symlink** that itself sits inside a writable mount (for example `~/dev/proj` linking elsewhere, with `~/dev` in `EXTRA_MOUNTS`), the agent could replace that link, and a later `./runme.sh` through it would run whatever it now points at; a link cannot be pinned, so the launch prints a `WARNING:` with the real path to use instead. A directory inside a writable mount that you cannot list, but the agent could still reach into (it is the agent's, so it can be `chmod`ed back, or its mode lets the agent search it), cannot be searched, so it is mounted read-only with a `WARNING:`; a writable mount *root* you cannot list refuses the launch. A symlink inside a launcher — say `sandbox.conf` pointing at a shared copy elsewhere in the project — is read-only with the launcher, but the file it leads to is not: when that file, a link on the way to it, or a directory the way steps out of with `..` can be changed from inside the container, the launch prints a `WARNING:` naming it. Replace such a link with the file itself, or mount that directory `:ro`. Mounting a directory *inside* a launcher writable on its own (for example its `tools.d` via `EXTRA_MOUNTS`) keeps those files writable, and the launch names it with a `NOTE:`. If you run **several containers on the same workspace at once** (supported — each gets its own name), a launcher mount could in principle be swapped between the host scan and the mount; `sandbox.sh` records each one's identity and the container refuses to start, as root before the agent shell, if what was mounted is not what it checked — by the numbers that tell folders on a disk apart (`device:inode`). The file sharing of a Mac gives a container other numbers. With Colima, the launcher takes them from Colima's VM. With Docker Desktop on a Mac, the container goes by the time when each folder, or something in it, was last changed. Nobody can set that time. Where it does not arrive either, or on a disk that does not keep it exactly (exFAT, for example), it prints a one-line `NOTE:` and proceeds. It prints a `NOTE:` too when it cannot read that record, which happens on an SELinux host with `SELINUX_LABEL=keep` if `~/.ai-containers` is not labelled for containers. A launcher under a name docker cannot be handed intact (not valid UTF-8, or a `:` together with trailing whitespace or a carriage return) is not mounted and gets a `WARNING:` — rename it. The search stops six levels below each mount root and skips `node_modules`, `.git`, `vendor`, `.venv` and `target`; a launcher deeper than that, or inside one of those, is not protected. On WSL, a mount under `/mnt/<drive>` is searched at drvfs speed, which makes a large one add seconds to every launch. If your team versions `.ai-containers/` in git, a branch switch **inside** the container cannot update those files: git prints `unable to unlink … Read-only file system`, still exits 0, and leaves them as they were — switch branches on the host, or run `git checkout -- .ai-containers` there afterwards. A mount that **is** a launcher directory — one rooted at the engine itself (a checkout as the working directory, when its root holds the engine), or one rooted at a project's `.ai-containers` — cannot be made read-only; it stays writable and says so with a `NOTE:`. An engine checkout inside a larger writable mount (its parent directory mounted, say) is overlaid read-only like any other launcher.
7. **`container.env` never reaches root**, nor does `container.local.env`, for which the same holds: it is your project's application environment, and anyone who can commit to the project can write it — yet `docker run --env-file` alone would hand it to the root process that builds the firewall, where a variable such as `XTABLES_LIBDIR` chooses the plugins `iptables` loads. The container's root setup therefore sets every variable from the file aside before it reads anything, and gives them back only to processes running as you: your shell, and the tools and servers it starts. Variables that act before even that first step — `PATH`, any `LD_*`, `BASH_ENV` and the rest of the list under [multiple projects](multiple-projects.md) — and variables the launcher sets itself are not passed at all; the launch prints a `WARNING:` naming the line, never its value, and goes on. A `docker exec` into a running container gets the container's configured environment, `container.env` included, so run one as yourself (`docker exec -u "$(id -u)" …`) rather than as root.
8. **A repository's git hooks and config are read-only** (with [limits](#git-on-your-machine-while-a-container-runs)): your project's `.git` is mounted with the rest of the project, and the git on your **host** runs what it holds — its `hooks/` when you commit, and settings in `.git/config` that start programs (`core.hooksPath`, `core.fsmonitor`, `core.sshCommand`, filters) when you commit or merely run `git status`. Nothing in `.git/` shows in `git status` or `git diff`, so a change there would go unnoticed. `sandbox.sh` therefore mounts each repository's `.git/hooks/` and `.git/config` read-only — and `.git/commondir`, `config.worktree`, a linked worktree's `commondir` and a worktree's or submodule's `.git` file — in every writable mount, and pins `.git` so it cannot be renamed away. Git would also honour a `.git/commondir` the agent created, so one is made in each repository, holding `./` (this directory, which git, libgit2, dulwich and gitoxide all treat as none; the only visible difference is that `git rev-parse --git-common-dir` prints an absolute path — so a script that compares it with `git rev-parse --git-dir` as text to tell a linked worktree from the main one gets it wrong in a protected repository), and it stays. A `commondir` already there that holds anything else stops the launch with an `ERROR:` naming it — git never writes one there; look at it and remove it. The launch prints a `READ-ONLY:` line for each repository. Every repository a writable mount exposes is protected, and each adds a little to every container start: past 30 the launch says so, and past 200 it refuses, naming some of them — mount narrower directories, mount them `:ro`, or raise `SANDBOX_GIT_MAX` for a tree that legitimately holds more. **Committing, branching, pushing and rebasing still work in the container.** What changes `.git/config` does not: `git config`, `git remote add`, `git submodule update --init`, and the upstream that `git push -u` or a tracking `git checkout -b` would record — git says tracking was set up, but it was not — so inside the container push and pull with the branch named (`git push origin HEAD`, `git pull origin <branch>`), and set up remotes, tracking and submodules on the host, while no container has this folder open ([why](#git-on-your-machine-while-a-container-runs)). One thing a container can still write is a remote kept in a file, `.git/remotes/<name>` or `.git/branches/<name>`, which git reads where the config sets no url for a remote of that name: a launch that finds one says so in a `WARNING:`, and so does the exit of a session that made a new one. Remove any you did not make, or move it into the config with the `git remote rename` the warning prints. A repository that existed at launch cannot be deleted from inside the container. If your project runs hooks from a directory set in `core.hooksPath` (husky's `.husky/_`), or a hook in `.git/hooks/` is a link to a script in the project, those are project files the agent can change, and hook managers keep them gitignored, so a change may not show in `git status`; the launch says so in a `NOTE:` — check them before you commit on the host. A `.git/config` that includes a file the agent can write (`include.path`, `includeIf`) gets a `WARNING:`: that file can set anything the config can, so move what it sets into `.git/config` on the host. A `.git` the agent creates in a subdirectory is not covered until the next launch protects it: when the container exits, the launcher names each new one whose config or hooks would make git run something (and each new `.git` file or link) in a `WARNING:`; read them before you run git there on the host. While a container runs, do not run git on the host in a folder that it can write to. A rebase the agent left stopped is such a moment too: `git rebase --continue` runs every `exec` line of the rebase's todo list, a file in `.git` the agent can write, of which `git status` shows only the next two lines, and it runs the rebase's merge strategy as a program when that is not one of git's own; a stopped `git am` hands `git apply` its saved options, one of which writes a file it names. At a launch, and when the container exits if the session stopped one or changed it, a `WARNING:` names each repository with a stopped rebase, cherry-pick or `git am` that would do any of these; read the todo (`git rebase --edit-todo`) before you continue, or abort it (`git rebase --abort`). A submodule the launcher protected stays protected if the agent removes it from the superproject's index: the launcher finds it again from its own record of what it protected, `~/.ai-containers/git-reported.conf`, which is this home's, so removing that file or `~/.ai-containers` loses it. And this prevents changes from now on: a `.git/config` already altered before you upgraded is frozen as it is. The first launch that protects a repository therefore lists, once, the settings its config already has that make git run programs (a repository an earlier version protected gets the list once, on its next launch; every alias is in it, since one that is not a shell command can still end in a program, as `rebase --exec ./x` does, and a repository listed before aliases were gets one more note naming them) — names only, never values — with the command that shows them, and the hooks in its `.git/hooks/` that git would run; if you did not set them yourself, read them before your next git command on the host.
9. **The vault's Obsidian plugins are read-only**: Obsidian runs the community plugins in `<vault>/.obsidian/plugins/`, with your rights and outside any sandbox, and reads their settings beside them. So `sandbox.sh` mounts the `VAULT_PATH` vault's `.obsidian` again read-only in every writable mount that shows it, and refuses a launch where a hard link would still let the agent write a file there; a link there that leads somewhere the agent can write is named in a `WARNING:`, and a `.obsidian` that is itself a link refuses the launch. The exception is a launch whose working directory is the vault, which is how you let an agent write Obsidian plugins on purpose. Read-only keeps whatever a session put there before, so a launch names, once each, the plugins `community-plugins.json` enables and the folders in `.obsidian/plugins/`, for you to check on the host before Obsidian runs them. Plugins that run code written in notes (Dataview's `dataviewjs`, Templater) are not covered. On a Windows drive (WSL's `/mnt/<drive>`), where no mount can keep a name read-only, the vault, and `SPECS_PATH`, are mounted read-only whole instead (bugs review LNCH-35, LNCH-36). See [repos-and-mounts.md](repos-and-mounts.md#mounting-an-obsidian-vault).
10. **A group is one trust domain**: every project that uses a group shares what the agent keeps in it. `~/.ai-tools`, `~/.gradle` and `~/.m2` were already shared, and `~/.cache` and `/var/tmp` now are too, along with `~/.local/state`, none of them mounted read-only. A file one project's agent leaves in a group's `~/.cache` or `/var/tmp` is read by the next project's agent, so do not share a group between projects that should not trust each other. `~/.cache` and `/var/tmp` are Docker volumes, not on the host. The launcher does not scan `~/.local/state`, a folder of the group directory, for hooks or launchers, so do not run `git` or `./sandbox.sh` on the host inside a repository an agent made there. `/var/tmp` in the container is kept between containers, on the group's Docker volume. Its top folder has the sticky bit, as any `/var/tmp` does, but each container's folder in it is the agent's own, without one, so inside such a folder the kernel's guards for shared temp folders (`protected_symlinks`, `protected_regular`) do not stop a root process that opens a fixed name from following a link the agent left: a `docker exec` runs as root unless told otherwise, so run it as yourself (`docker exec -u "$(id -u)" …`), as item 7 says. See [What survives a restart](groups.md#what-survives-a-restart).

**On SELinux hosts** — a Docker daemon that reports `name=selinux`, as openSUSE Tumbleweed's and Fedora's do — containers run without SELinux confinement (`--security-opt label=disable`, type `spc_t`), because a confined container can read none of the host directories the launcher mounts and cannot load the firewall's kernel modules. The sandbox then relies on its own layers — the firewall, the capability drop and the non-root shell — and on Docker's namespaces and seccomp filter, without the mandatory access control SELinux would otherwise add around the container. To keep that confinement, see [Linux hosts with SELinux](troubleshooting.md#linux-hosts-with-selinux-opensuse-fedora).

Discovery mode runs as the sandbox user with unrestricted egress, for supervised traffic observation only.

> **The agent shell has no capabilities in any mode**, discovery included, and the documentation used to say otherwise. Restricted and open modes drop `cap_net_admin,cap_net_raw` explicitly; discovery names only `cap_net_admin` — but `capsh --user=` setuids away from root, and the kernel clears the permitted and effective sets on that transition unless `PR_SET_KEEPCAPS` is set, which it is not. So the two spellings are **equivalent in effect**, and the claim that discovery "keeps `NET_RAW` so the sandbox user can run tcpdump" was never true. Packet capture works because the pcap daemon is forked **as root, before** the `exec` that drops to the agent — see `entrypoint.sh`, whose own comment records this correction.

### What a branch can change

The scripts and settings in `.ai-containers` run on your machine, or decide how a container starts. A container cannot write them. But an agent can commit files to a branch, and git on your machine writes what a branch has when you check it out or merge it.

- **The container files lie in a [folder of their own](multiple-projects.md#where-the-container-files-go):** no branch reaches them. This is the only layout that rules it out.
- **They lie in the project, and git ignores them:** a branch can still have a file there, because `git add -f` adds an ignored file. When you switch to such a branch, or merge it, git puts that file in the place of yours without a warning, because yours is ignored. Two files matter most:
  - `sandbox.local.env`. A launch trusts it more than any other file. It can mount any folder of yours into the container, writable (`EXTRA_MOUNTS`), choose the folder that containers work in, and open the network (`SANDBOX_MODE`). The next launch does what it says.
  - `runme.sh`. The next `./runme.sh` runs what the branch has there, on your machine.
- **They lie in the project, and git keeps the settings:** the same, and a branch can change the settings too, for example `SANDBOX_MODE=restricted` to `open`. No script belongs there in this case. So a script in `.ai-containers` in a branch is a clear sign that something is wrong.
- **They lie in the project, and git keeps everything:** a branch can change each of them, as any other file.

In all cases but the first, [look at `.ai-containers` before you check out or merge a branch of an agent](multiple-projects.md#container-copies-and-ai-containers-in-git). `git diff origin/main...origin/<branch> -- .ai-containers` shows what it would bring.

**Settings that come from git are read as data, with less trust than yours.** `sandbox.env` can set the image name, the container group, the mode and the limits. It cannot mount a folder of yours, name a token, or choose the working folder: a launch ignores such a line and says so. The file for these is `sandbox.local.env`. It is meant to be yours alone, and git does not have it in any of these layouts, unless a branch brings one as described above. If a repository brings one, `project-init.sh` puts it into a backup, and `mv` stops. But a launch cannot see who wrote it: it takes the file that is there.

**A launch tells you once when these settings changed.** It notes what `sandbox.env`, `sandbox.conf` and your own allowlists said at the last start, in `~/.ai-containers/.settings`, and compares. Of `sandbox.local.env` and `container.local.env` it notes only a checksum, because each can hold a token. So it says that the file is another, and not what is in it:

```
SETTINGS: sandbox.local.env is another than at your last start
SETTINGS: SANDBOX_MODE was restricted at your last start, and is open now (sandbox.env)
SETTINGS: 1 name(s) are new in allowlist-domains.d/custom.txt: files.example.org
```

If you did not change that yourself, look at where it came from (`git log -p -- .ai-containers`) before you go on. Five things to know:

- It is a message and not a question. The launch goes on.
- `./runme.sh` builds the image first, so the line comes after a build that has used the changed `sandbox.conf`.
- It cannot tell your own changes from others, so it names yours too. What a sync adds to `sandbox.conf`, switched off, is not named. A setting that your `sandbox.local.env`, your shell or an argument decides is not named either, as long as that is so.
- It also names files that are new in `tools.d`, `services.d` and the allowlist folders, and a new `container.env`, because a launch or a build uses them. A sync brings such files too. It does not look into them, nor into the scripts: if git keeps everything, a branch can change these without a line here.
- It looks at the first 64 KiB and 2000 lines of `sandbox.conf` and of each allowlist. If a file is longer, a `NOTE:` says so at each start.

### Git on your machine, while a container runs

**One rule: look and edit on your machine, and run git in the container.** It holds for every folder that a container can write to, as long as the container runs. Item 8 protects the settings and hooks of a repository, but that has limits:

- **Git writes through links.** An agent can write to most of `.git`. It can put a link in the place of a file that git writes: `FETCH_HEAD` at a `git fetch` or `git pull`, `COMMIT_EDITMSG` and the files in `logs` at a commit. Git on your machine would then write into the file that the link leads to, and that can be a file of yours. On Linux, an agent cannot put a link in the place of `FETCH_HEAD` while the container runs, because the launcher holds this file. The other files cannot be held like this. When the container has ended, a `WARNING:` names the links that it left, and gives you a command that shows where they lead. Links that were there before are named once, at a launch, in a `NOTE:`.
- **When you change the settings, their protection is gone.** Git on your machine does not write into `.git/config`. It puts a new file in its place, and the container can write to this new file until it ends. This happens when you delete or rename a branch (`git branch -d`, `-D`, `-m`), also from the menu of an editor, and when git notes which branch of the server belongs to yours (`git push -u`, `git branch -u`, "Publish Branch" in an editor, or `git switch` to a branch that was only on the server until then). It also happens with `git config`, `git remote add` and `git submodule update --init`. The same happens to `.git/hooks`, if a program on your machine puts a new folder in its place. So do all this while no container has the folder open, or delete and rename branches in the container. When the container has ended, a `WARNING:` names each setting and each hook that starts a program and was not there at the launch.
- **On a Mac, git's settings are locked while a container has the folder.** There, read-only in the container is not enough: an agent can reach `.git/config` by another way of writing its name. So the launcher locks these files on the disk, and no container can change them. This has a price: git on your computer cannot change them either. Until the container has ended, `git config`, `git remote add` and `git branch -m` fail there, `git push -u` pushes but does not remember the branch, and `git branch -d` deletes the branch but leaves its settings behind. Commit, fetch, push, switch, merge and stash work as always. If two containers have the same folder, the files stay locked until both have ended. A file that you have locked yourself stays locked. The lock is for the settings alone: an agent can still put a link into `.git`, as the first point says. If a file stays locked, see [Troubleshooting](troubleshooting.md#git-cannot-write-gitconfig-operation-not-permitted). If you do not want the lock, write `SANDBOX_GIT_LOCK=off` into `.ai-containers/sandbox.local.env`. Then an agent can change these files while its container runs. The launcher puts them back when the container ends, and says so. Until then, git on your machine follows what stands there, also when an editor runs `git status` by itself. The same holds where the disk does not know such locks: a `NOTE:` at the launch says so.
- **A container can move what lies in a folder that it can write to.** Say one container has `~/dev`, and another one works in `~/dev/app`. The agent in the first one can move `app` away and put a link to another repository in its place. The launcher writes nothing through such a link, neither at a launch nor at the end of a session, and it hands Docker each folder in the form in which Docker makes none that is missing. The second container then does not start, or its settings are not put back, and a message says so. Some things stay open. With Docker Desktop on a Mac, a container notices this if your folder is on the same disk as your home folder. If it is on another disk, the container still notices when it gets a folder in which the first container cannot write, for example your `~/.ssh`. But it may not notice another folder in which the first one can write, so it can start and work in that repository. If it prints `launcher mounts are not verified` at its start, it could not check at all, or, with a number before these words, not that many of its folders. Docker Desktop with WSL makes a missing folder all the same: see [below](#empty-folders-in-git-with-docker-desktop-and-wsl). Docker itself can still make an empty file in the other repository, if the link comes and goes several times while a container starts. And for an `EXTRA_MOUNTS` entry with `:z` or `:Z`, Docker still makes a missing folder. `./repo.sh sync` compares the folder that Docker shows it with yours before it copies anything: by its number, or by when it was made. Where Docker passes on neither, it can only compare before and after the copying, and does not notice a link that comes and goes in between. On Linux, with Colima and with Docker Desktop, it can compare. Such a container can also leave a whole folder of its own in the place of a project that was made or moved there after the container had started: with an `.ai-containers` in it, and a `runme.sh` of its own. If you launch there, that runs on your computer, and no protection of the launcher helps against it. So give no container a folder above repositories that other containers use, if you do not trust its agent.

If your editor can fetch by itself, leave that off for such a folder. In VS Code this is `git.autofetch`, which is off unless you switched it on.

A folder of yours that is [copied for each container](#container-copies) is not open to any of them, so you can use git there as always. For the copies themselves, the launcher does more: see below.

#### Empty folders in .git with Docker Desktop and WSL

This is about Docker Desktop on Windows with WSL, and only about the situation above: a container that can write to a folder above your repositories has put a link in the place of one of them, at the moment in which another container starts. The second container does not start. But Docker may have made up to three empty folders in the repository to which the link leads: `.git/commondir`, `.git/config.worktree` and `.git/FETCH_HEAD`. They belong to the user root. Git does not run there then, or cannot fetch: `failed to read .git/commondir: Is a directory`.

When the second launch ends, a `WARNING:` names these folders and gives the command that removes them. If the link is gone again by then, the launcher cannot find them, and nothing is said. Then remove them yourself, in the repository where git complains, when no container uses it. `rmdir` removes only what is empty:

```bash
rmdir .git/commondir .git/config.worktree .git/FETCH_HEAD
```

**If the link is gone and a launch is still refused.** Docker Desktop remembers where a path led when it first saw it, until Docker Desktop is restarted. So every launch from that folder ends with `is not the directory it was checked as`, although nothing is wrong with the folder any more. No container gets the wrong folder. But each of these launches can make the empty folders again, and nothing is said about them. Restart Docker Desktop from its own menu. Then look for the empty folders: the message ends with `got`, and two numbers. The second one belongs to the folder that Docker showed. With `698852`, for example, this finds it, if it lies in your home folder and on the same disk. For another place, put that in the place of `~`:

```bash
find ~ -xdev -inum 698852 -type d
```

If there is a `.git` with the empty folders in it, or an empty `.ai-containers` of the user root, remove them there with `rmdir`.

Nothing of your work is lost. To avoid all this, give no container a folder above repositories that other containers use. Whether Docker Desktop on a Mac makes such folders too has not been tried.

## Container copies

With [container copies](container-copies.md) switched on, each container works in a set of copies of its own. This section says what that keeps apart, and what it does not.

**What an agent cannot do,** in short. The exceptions that are known are in [a list of their own](#what-stays-open) at the end of this section.

- It cannot change your own folders, and it cannot see the sets of other containers.
- It cannot have a program of its choice run on your machine while a copy is made. This also holds for a repository whose settings it wrote itself.
- It cannot bring files of your machine into a copy that it does not already see: not by a link, not by a `.git` that leads to another repository, and not by borrowed commits.
- It cannot change the settings and hooks of a copy so that git runs a program on your machine when you open this copy in an editor.
- It cannot run anything while the launcher looks whether a set is free.

Behind these rules there is [a second wall](container-copies-more.md#the-second-wall): what makes a copy can change nothing on your machine outside the new copy, and it has no network.

### What a container can reach

- **Its own set, and it can write there.** A copy shares nothing with your own folder: no file, no link, no git object. Whatever an agent does in its copy, your folder stays as it is.
- **Not your own folders**, as long as nothing else shows them. If another writable mount shows one of them, such as a parent folder in `EXTRA_MOUNTS` or the vault, the launch goes on and names it in a `WARNING:`. The agent can then write to your own folder through that mount.
- **Not the other sets, of this project or of any other,** and not the launcher's records of who has which set. If a writable mount of any kind shows a folder with copies, the launch is refused. If a read-only mount shows it, the launch goes on with a `WARNING:`, because the container can then read every set. With copies off, a writable mount that shows such a folder gets a `WARNING:` too, and it is refused if it lies in a set that another container has at this moment.

The launcher knows the folders of other projects from a file on your machine, `~/.ai-containers/copies-dirs.conf`. Each launch with copies writes its own folder there. If a mount lets a container write to this file, the launch says so. A line whose folder is gone does no harm.

**In a copy, the same protections hold as in your own folder:** the container has `.git/config` and `.git/hooks` read-only (item 8 above). It cannot write into the `.ai-containers` of the copy either. Without that, an agent could put a `runme.sh` there, in a folder that you open on your machine.

**But the container has another folder in the place of `.ai-containers`, and it can write there.** Git needs this if your team keeps the folder in git: [how it works](container-copies.md#the-folder-ai-containers-in-a-copy). This other folder lies beside the launcher's records, not in the copy. Nothing on your machine starts or opens a file in it. The launcher only asks for names and dates there, and it follows no link. In the container, nothing that has more rights than the agent reads it: the firewall takes its lists from the image.

So an agent can change the files of your launcher and commit them, as it can change any other file of the project. **They reach your machine by git, and then they run there:** as soon as you switch your own folder to the branch, or once it is merged and you run `git pull`. Look at them [before you do that](multiple-projects.md#container-copies-and-ai-containers-in-git). When a container ends, a `NOTE:` names the branches that change these files. That is a help and not a protection: it does not see every branch, nor what the agent pushed to `main` itself.

**A copy in a Docker volume** ([when you work in `@bookstore`](container-copies.md#repositories-in-docker-volumes)) is kept apart in the same way. Your machine never runs or opens anything in it, since it is no folder there. What is left is what one container could hand on to the next one that gets the same set:

- **Settings and hooks of git are not handed on.** They lie on your machine, in files that no container can write, and each container gets them read-only over those in the volume, of the repository and of each submodule that the copy was made with. If an agent adds one more git directory to the copy, no other container gets the set by itself. If you ask for this set with `--copy`, you get it as it is, and the launch names what was added. Read that line: git in the container can go by the settings there.
- **An agent can put another folder `.git` in the place of the first one,** with settings and hooks of its own. In a folder on your machine this is not possible, in a volume it is. It works only as long as this container runs. The next container has the settings and hooks from your machine again. If `.git` is no folder at all by then, no container gets the set, and the launch says so.
- **Files that git ignores are handed on,** such as `node_modules` or `.venv`, as in every copy. A container that builds or tests in the set runs what is in them. If you do not trust what an agent did in a set, remove the set, and take a new one.
- **A stopped rebase** can have a list of commands that `git rebase --continue` runs. If there is one, the launch names it before the container starts.
- **The repo volume that copies are made from** can be written by every container that has it with `:rw`. Its settings and hooks, and its ignored files, come along in every new copy. When a new copy is made, a `NOTE:` names what in its settings makes git run programs. An agent that has it `:rw` can so reach every set that is made later. If you do not want that, attach it with `:copy` or `:ro` everywhere, and not with `:rw`.

### What comes along in a copy

A copy is not a cleaned version of your repository. A container sees all this in your own folder today, so nothing new is shown, but do not take a copy for something that keeps a secret:

- **Files that git ignores**, such as `.env`. `SANDBOX_COPIES_IGNORED=off` leaves them out.
- **A password or token in the address of a remote** (`https://user:token@example.org/...`). It is part of the settings, which the container gets as they are. The same is true for paths of your machine in them. If you change a token, the sets that are there keep the old one: remove them, or make new ones.
- **The key of git-crypt**, if the repository is unlocked. Without it the files would be useless.
- **Commits that you never pushed.** Your own branches and stashes are not in the copy by name. But git keeps many commits in one file, and that file is copied whole. A program in the container can find them, until git tidies the copy up.

### What runs on your machine when a copy is made

The launcher makes a copy with the git of your machine. Git only reads in your folder. It runs no hook there, and it does not use the network.

To write the files of the copy, git sometimes needs a **filter**: a program that changes a file on its way out of git, as Git LFS and git-crypt do. Which program that is stands in the settings of git. An agent may have written the settings of a repository. So this is the rule:

- **No program runs that the repository's own settings name,** whatever file they stand in. `.git/config` is one of them: it is read-only only in a container that found the repository there. An agent can also make a new repository in a shared folder, and write its settings.
- **Git LFS and git-crypt work all the same.** If the settings hold exactly what `git lfs install` or git-crypt writes there, the launcher runs its own form of that command, with the program from your `PATH`.
- **A filter in your own git settings runs** (`git config --global`), unless its command names something inside the repository. It starts in an empty folder, not in the copy.
- **Every other filter does not run.** A `NOTE:` names it and its command, and the files are in the copy as git stores them. If you know the command and want it, set it in your own git settings: `git config --global`. It then runs for every repository that asks for a filter of this name.

Before it makes the first copy, the launch also lists what in the repository's settings can make git start programs, so that you can look at it.

**A second wall around all this.** The rules above are the first protection. The second one is there in case a rule has a gap: the script that makes the copy, and every program that it starts, run closed in. They can change nothing outside the new copy, and they have no network. When they have ended, the launcher looks at the copy from outside, before anything uses it: whether its `.git` has only the few settings that a copy may have, no hooks, and nothing that leads elsewhere. [The second wall](container-copies-more.md#the-second-wall) says how it works, what `SANDBOX_COPIES_WALL` does, and what happens on a machine that cannot build it.

The wall has been tried on macOS 27 (Apple silicon), on Ubuntu 24.04 (arm64), on openSUSE Tumbleweed with SELinux (x86_64), and on Windows with WSL 2 and Docker Desktop (Ubuntu 26.04, x86_64). [You can try it on your own machine](container-copies-more.md#the-second-wall). If your team must have the wall, set `SANDBOX_COPIES_WALL=must`: then no copy is made without it.

### What an agent can prepare in your own folder

This is about a container that works in your own folder: before you switched copies on, with `--no-copies`, or in another project. It can write to most of `.git` there, and the next copy is made from what it left.

- **A link that leads out of the repository** could name a file that the container cannot see but the launcher can. So links in `.git` are not followed, nor are links among the hooks. They are left out of the copy, with a `WARNING:`. The same is true for your own links, for example if `.git/info/exclude` is a link to a file in your home directory, and for `core.excludesFile` in the settings of the repository if it names a file outside.
- **A `.git` that leads to another repository.** `.git` can be a small file that names a git directory somewhere else, as in a second checkout or a submodule. So there is a copy only if that other place names this folder in turn. If not, the launch stops. Its message says what to do in both cases: if you set this up yourself, and if you did not.
- **Borrowed commits.** A repository can take commits from another repository on the same machine (`git clone --shared` does this). A copy could then show commits of a repository that the container must not see. So such a repository is not copied. The message of the launch shows where the commits come from, and says what to do in both cases: if you set this up yourself, and if you did not.
- **A folder in the project that git takes for a repository,** with its files kept in git like all others. Git on your machine would use the settings in there, as in any clone. A `WARNING:` names such folders. If you do not know them, do not run git in them. Everything else that git would take for a repository, and that the launcher did not make itself, stays out of the copy.
- **Files in `.git` with a false name.** Git names everything that it stores after its content. The launcher does not believe these names. Git works all of them out again when a copy is made. So changed content gets another name, and does not pass for a file of yours. If the default branch needs a file that is missing then, there is no copy. If only older commits need it, a `WARNING:` says so.

If a message names something that you do not know, look at it in your own folder before you go on. Do not remove more than the message says.

### A copy that you open on your machine

**Look and edit on your machine, and run git in the container.** An editor can run git by itself in a folder that you open. But an agent wrote to this folder. So the launcher makes the copy on your machine as harmless as it can:

- **Few settings.** The copy has only the few settings that git needs to show it. The only programs in them are Git LFS and git-crypt, if you use them, in the launcher's own form. It has no hooks. The full settings and hooks, as your own folder had them on the day when the copy was made, lie outside the copy. Only the container gets them, read-only, in the place of the others.
- **No fetch, no push.** The copy on your machine has no address of a server, and `git fetch` and `git pull` are switched off there. So git, or an editor that fetches by itself, cannot write into a file of yours through a link that an agent made.
- **Settings that stay as they are.** On a Mac, the launcher locks the settings of the copy while the container runs. Nobody can change them then, not even you. (If the launcher was killed, or you left the container with Ctrl-P Ctrl-Q, the lock stays until the next launch of this set.) On Linux there is no such lock: [see below](#what-stays-open).
- **A look at every launch.** Each launch looks at all sets of the project, and so does `./copies.sh list`. A `WARNING:` names settings and hooks that were not there when the copy was made, and links in `.git`. A set with such a link is not given to another container. [Troubleshooting](troubleshooting.md#settings-or-hooks-that-were-not-there) says what to do.

What is left is in [What stays open](#what-stays-open). For VS Code there is one more thing that helps: [Restricted Mode](container-copies.md#in-an-editor).

**Obsidian** runs plugins that lie in the folder `.obsidian`. The launcher keeps this folder read-only for the vault in `VAULT_PATH` alone (item 9 above), also when the vault is copied. In a copy of your specs, an agent can write to `.obsidian`, as it can in your own specs folder today. If you open such a copy as a vault, do not switch community plugins on in it.

Other programs of an editor can start things from the folder too, for example tasks and extensions. If your editor asks whether you trust the folder, remember that an agent wrote there.

### What runs in the container before you get the prompt

When a container starts, it fetches what is new in its copies. Git then runs what `git pull` would run, as the same user as the agent and with the same rights: the ssh command, the helpers for logins, and filters. The settings of the repository are those of your own folder, and no agent can change them. But how to log in comes from the shared home of the group, for example from `~/.ssh`, and an earlier agent of the same group can have changed that. No hook runs, and nothing runs as root. A repository can bring such programs to run before you have looked at it, so do not share a group between projects that should not trust each other (item 10 above).

### How the launcher looks into a set

To find out whether a set is free, somebody has to run git in it. But an agent wrote these folders. So the launcher never runs the git of your machine in a copy after it has been made. The look happens in a small container of its own: it has no network, it sees the copies read-only, it runs as you and not as root, and it is stopped after 30 seconds. If it cannot read everything, the set counts as not checked, and is left alone.

### What stays open

- **The second wall does not promise anything about reading.** Programs behind it cannot read the usual places of keys by the usual ways, such as `~/.ssh`. Do not count on it. Everything else that you can read, they can read as well. The rules above are what keeps your other files out of a copy.
- **Whether `main` is really what your server has.** A copy is made without the network, from what your own folder says. If an agent worked in your own folder before, your folder may hold a commit that does not come from the server, although it looks so. The update at the start of the container asks the server, and says it once, in a `WARNING:`: `origin/main was at 29539f7f6405, which is not in what the server has now`. The other possible reason is that somebody rewrote `main` on the server. Look at these commits before you build on them. The line gives you the command.
- **Sets keep folders apart, and nothing else.** All containers of a group still share its home, with its logins, settings, caches and the conversations of the agents (item 10 above), and they reach your git server with the same rights. An agent in set 1 can push to the branch of set 2.
- **A new repository that an agent makes inside a copy.** It can make one in any folder, with settings of its own. An editor that finds this folder runs git there. When the container ends, and at every later launch, the launcher looks for such repositories. If one has unusual settings, a `WARNING:` names it: `is of another repository in this copy`. Another `WARNING:` says when it could not look everywhere: `has folders that cannot be looked at`, or `could not be gone through to its end`. Read it before you open the copy. While the container still runs, nobody has looked yet. The same is true for your own folder without copies.
- **Git that you run yourself in a copy.** `git commit`, for example, still writes on your machine, and it would write through a link. While the container runs, nobody has looked for such links yet. So commit in the container.
- **A submodule that a container adds to a copy.** Its settings and hooks, in `.git/modules/<name>`, are what this container left there, and git in the next container would go by them. So no other container gets the set by itself any more. If you ask for it with `--copy`, you get it as it is, and the launch names the git directory that was added. Read that line: [more about this](container-copies.md#a-submodule-that-the-copy-does-not-have).
- **On Linux: settings of a copy that you change on your machine.** If you delete or rename a branch in a copy on your machine while its container runs, the container can write to `.git/config` too, until it ends. This holds for the menu of an editor as well, and for `git config`, `git branch -u` and `--track`. So delete and rename branches in the container. When the container has ended, the launcher names what is new in the settings, and new hooks.
- **On Linux: the folder `.ai-containers` of a copy, if it is removed on your machine while the container runs.** You can do that, or a git there that changes to a branch without this folder. The mount goes with the folder, and from then on the container can write into the copy itself. When it has ended, the launcher names the folder. So run git in the container, and start nothing from a copy.
- **The branch on which a free set starts.** Which branch is the default one stands in the copy, and an agent can change that. The next container of this set can then start on another branch than `main`. `git status` shows you the branch, and so does `./copies.sh list`.
- **How the update at the start logs in.** It uses the shared home of the group: see [above](#what-runs-in-the-container-before-you-get-the-prompt). An agent of the same group can have changed something there. What it changed runs in the container, with the rights of the agent, and not on your machine.
- **A launcher that was killed** (`kill -9`, or the machine goes off). Then nobody has looked at the settings of your own folders after that session, and the next launch does not name what is new in them. Look yourself before you run git there on your machine: `cat -v .git/config`, `ls -l .git/hooks` and `find .git -type l`.
- **Everybody who may use Docker on your machine** can read and change every volume, also those with copies. This is how Docker works, and it holds for repo volumes too.
- **A filter of your own that decrypts files** does its work on every file for which the repository asks for it. The copy, and so the container, has all these files in plain text, also one that does not belong into this repository.
- **Old records of second checkouts.** A repository of yours can still have a record of a second checkout whose folder is gone. A new folder at that place could be taken for this checkout again. Remove such records: `git worktree prune`, in each repository in which you used `git worktree`, while no container has it open.
- **The files themselves.** An agent wrote them. Do not run a script, a build or a test from a copy on your machine that you would not run from the internet.

## Allowlist structure

Three `*.d/` directories hold the source-of-truth fragment files. `build.sh` assembles them into the `allowlist-*.txt` files that get baked into the image.

| Directory | Controls | Always included | Per-component |
|-----------|----------|-----------------|---------------|
| `allowlist-domains.d/` | Concrete FQDNs resolved to IPs at startup and every 60 s; an address stays allowed for an hour after the refresh's lookup last returned it | `base.txt`, `custom.txt` | one file per component |
| `allowlist-proxy-domains.d/` | Wildcard patterns used by the self-healing daemon (e.g. `*.githubcopilot.com`) | `custom.txt` | one file per component that needs one |
| `allowlist-cidrs.d/` | Literal IP addresses and CIDR ranges added directly to ipset | `base.txt`, `custom.txt` | `github-copilot.txt` |

**Where to put your additions:**

> **Edit the copy in YOUR PROJECT**, at `<project>/.ai-containers/allowlist-*.d/`, on the host — inside the container that directory is read-only (see item 6 above). This matters most for `custom.txt`, which `sync-to-projects.sh` **never touches** — that is deliberate, so a sync cannot wipe your internal hostnames, but it also means editing `custom.txt` in the central repository has no effect on any project that already exists. A change to a **component** fragment (`<component>.txt`) does sync, so make those centrally when they belong to everyone.

| What you want to add | File to edit (in your project's `.ai-containers/`) |
|----------------------|-------------|
| A domain needed by an enabled component (e.g. a missing Copilot endpoint) | `allowlist-domains.d/<component>.txt` |
| A domain not tied to any component (search engine, internal registry, MCP server) | `allowlist-domains.d/custom.txt` |
| A wildcard pattern for the self-healing daemon | `allowlist-proxy-domains.d/custom.txt` |
| A corporate proxy IP or narrow CIDR | `allowlist-cidrs.d/custom.txt` |

After editing any fragment file, rebuild — `./runme.sh` from the same directory does it, or `./build.sh` if you only want the image.

## Reviewing blocked traffic

When running in restricted mode, blocked outbound destinations are logged automatically to `/workspace/.agent-blocked/`. These files persist on the host in the `.agent-blocked` directory of the launch directory (where you ran `sandbox.sh`).

| File | Purpose |
|------|---------|
| `blocked.log` | Timestamped log of every blocked connection attempt |
| `blocked-domains.txt` | Deduplicated domain list — copy-paste into `allowlist-domains.d/custom.txt` |
| `blocked-ips.txt` | Deduplicated IPs with no known domain — copy-paste into `allowlist-cidrs.d/custom.txt` |

To update the allowlist after a session:

```bash
cat /workspace/.agent-blocked/blocked-domains.txt
# copy the domain lines → paste into allowlist-domains.d/custom.txt
#   (or into the relevant component fragment if you know which component needs them)

cat /workspace/.agent-blocked/blocked-ips.txt
# copy the IP lines → paste into allowlist-cidrs.d/custom.txt
```

Then rebuild the image with `./build.sh` and restart the container.

## GitHub tokens at runtime

`sandbox.sh` deliberately does **not** forward `GITHUB_TOKEN` or `GH_TOKEN` into the running container, even if set on the host. Only `GITHUB_PERSONAL_ACCESS_TOKEN` is forwarded.

> Auth files for Copilot CLI and `gh` CLI are sourced from the active container group (`~/.ai-containers/<group>/.copilot/`, `~/.ai-containers/<group>/.config/gh/`, etc. by default). See [Container groups](groups.md) for details. The container path inside the table is unchanged.

| Tool inside the container | Auth source |
|---|---|
| Copilot CLI | `COPILOT_GITHUB_TOKEN` env var (auto-extracted from group's `gh` hosts.yml; or set explicitly) |
| `gh` CLI | `~/.config/gh/hosts.yml` (mounted from host) |
| Copilot CLI's built-in GitHub MCP server (`api.business.githubcopilot.com/mcp/*`) | Copilot's OAuth token — no PAT needed |
| `github/github-mcp-server` / `@modelcontextprotocol/server-github` (stdio) | `GITHUB_PERSONAL_ACCESS_TOKEN` |
| Claude Code's official `github` plugin (`api.githubcopilot.com/mcp/`) | `GITHUB_PERSONAL_ACCESS_TOKEN` — PAT must include the **Copilot Requests** fine-grained permission |
| `git` over HTTPS, `curl api.github.com`, skills/scripts | `GITHUB_PERSONAL_ACCESS_TOKEN` |

**Copilot CLI authentication:** `sandbox.sh` automatically extracts the OAuth token from the active group's `~/.config/gh/hosts.yml` and forwards it as `COPILOT_GITHUB_TOKEN`. This means:
- No `/login` is needed inside the container (if `gh auth` is configured in the group)
- Multiple containers can run simultaneously without revoking each other's sessions (device-flow OAuth is single-session per user; env-var token auth is not)
- You can override by setting `COPILOT_GITHUB_TOKEN` explicitly on the host
- That `hosts.yml` lies in a directory the agent can write, so it is read only when it is a regular file and not a link. A link (to your own `~/.config/gh/hosts.yml`, say), a FIFO or a file that cannot be read gets a `WARNING:` instead, and the launch goes on with no token

> **⚠️ The token is extracted once, at container launch — not while the container runs.**
> `sandbox.sh` reads `hosts.yml` and sets `COPILOT_GITHUB_TOKEN` **before** `docker run` starts the
> container. If the group is **not yet authenticated** when you launch (no `oauth_token` in
> `hosts.yml`), the env var is **empty for the entire life of that container**, and Copilot CLI
> falls back to interactive device-flow `/login` every time it starts. Running `gh auth login`
> **inside** the running container writes the token to `hosts.yml` for *next* time, but it does
> **not** retroactively inject `COPILOT_GITHUB_TOKEN` into the already-running container's
> environment.
>
> **A Copilot `/restart` does NOT fix this.** `/restart` relaunches only the Copilot process; it
> inherits the same (empty) container environment, so Copilot still has no token and prompts for
> `/login` again. Container env vars are fixed at `docker run` time and cannot be changed by an
> in-container `/restart`.
>
> **The fix:** authenticate **first**, then start (or fully restart) the container so `sandbox.sh`
> can pick up the freshly written token:
> 1. `gh auth login` (on the host, or once inside any container of that group — it persists to
>    `~/.ai-containers/<group>/.config/gh/hosts.yml`).
> 2. **Exit the container completely** (`Ctrl+D`) and relaunch with `./sandbox.sh …` — *not* a
>    Copilot `/restart`. Only a full container relaunch re-runs `sandbox.sh` and re-extracts the token.
> 3. Copilot is now authenticated from `COPILOT_GITHUB_TOKEN` with no `/login` prompt.

**Token requirements:** The `gh` token must be compatible with Copilot CLI. Supported types:
- `gho_*` — OAuth token from `gh auth login` (browser flow) — works directly
- `github_pat_*` — fine-grained PAT — must include the **Copilot Requests** permission

**Why `GITHUB_TOKEN` / `GH_TOKEN` are still blocked at runtime:** forwarding these generic env vars would affect all tools inside the container, not just Copilot CLI. `COPILOT_GITHUB_TOKEN` is scoped specifically to Copilot CLI and does not interfere with `gh` CLI or other tools.

Recommended host setup — export only the one name nothing auto-picks-up implicitly:

```bash
# ~/.bashrc
export GITHUB_PERSONAL_ACCESS_TOKEN=github_pat_...
# do NOT export GITHUB_TOKEN or GH_TOKEN globally
```

**Optional — keep `GITHUB_TOKEN`/`GH_TOKEN` exported for third-party tools.** Some tools (e.g. `act`, `pre-commit`, `terraform` module fetches, `brew`) prefer `GITHUB_TOKEN` over `GITHUB_PERSONAL_ACCESS_TOKEN`. If you want the convenience of all three being set globally, add a shell function that shields Copilot CLI from the env-var Copilot-API fallback path:

```bash
# ~/.bashrc
export GITHUB_PERSONAL_ACCESS_TOKEN=github_pat_...
export GITHUB_TOKEN="$GITHUB_PERSONAL_ACCESS_TOKEN"
export GH_TOKEN="$GITHUB_TOKEN"

# Shield host Copilot CLI from env-var PAT auth (see 'GitHub tokens at runtime' above).
# The subshell '( ... )' unsets only for the copilot process; parent shell keeps the vars.
copilot() {
    ( unset GITHUB_TOKEN GH_TOKEN COPILOT_GITHUB_TOKEN
      command copilot "$@"
    )
}
```

This keeps every other CLI tool authenticated automatically while preventing Copilot CLI from treating your PAT as a Copilot-API bearer. The container Copilot CLI is already protected because `sandbox.sh` does not forward `GITHUB_TOKEN`/`GH_TOKEN`.

Build-time rate-limit avoidance: `./build.sh` automatically uses `GITHUB_PERSONAL_ACCESS_TOKEN` as the GitHub API token when `GITHUB_TOKEN` is unset, so the recommended setup above is already sufficient for authenticated API calls (5000 req/h). No extra export is needed. If you explicitly want to use a *different* token for the build than the one in your shell profile, set `GITHUB_TOKEN` for that one invocation: `GITHUB_TOKEN=ghp_build_specific ./build.sh`. Either way, the value is consumed only by BuildKit and never lands in the image or the running container.

## GitLab tokens at runtime

`GITLAB_TOKEN` and `GITLAB_HOST` are passed into the container only for a project that has `gitlab-cli` on, so a GitLab token you export for other tools stays on the host everywhere else. The token always goes in with the server it is for. `sandbox.env` may set neither variable, and a `container.env` line that names another server for glab is refused or has no effect.

That guards against a wrong or changed setting, not against the project. Its own `sandbox.conf` is what turns `gitlab-cli` on, its `container.env` can still make git run a command, and its code runs in the container, where it can read the token as it can `GITHUB_PERSONAL_ACCESS_TOKEN` or a login stored in the group. In restricted mode a token can only be sent to allowlisted addresses, but those include all of GitLab.com. Pass a token only to a project you trust, with no more access than the work needs. The other way in, a login stored in the container group, and how to set each up: [GitLab CLI](components/gitlab-cli.md#logging-in).

## Heroku keys at runtime

`HEROKU_API_KEY` is passed into the container only for a project that has `heroku-cli` on, on the same terms: `sandbox.env` may not set it, a `container.env` line that would send a key or a stored login to another server is refused, and none of that is a guard against the project itself. An ordinary Heroku login is worth more to an attacker than most tokens here: it can delete apps and databases and read every app's config vars. Prefer a key with a narrow scope for an agent, in a container group with no Heroku login: [Heroku CLI](components/heroku-cli.md#pass-a-key-in-heroku_api_key).

## Extracting discovery results

After running in discovery mode, reproduce the AI agent interaction you want to observe, then exit the container (`Ctrl+D`). The pcap capture file persists on the host in the `.agent-discovery` directory of the **launch directory** — where you ran `sandbox.sh`, which is normally your project's `.ai-containers/`.

From that directory:

```bash
./extract-discovery.sh
```

It resolves the image name exactly as `build.sh` and `sandbox.sh` do (`sandbox.local.env`, then `sandbox.env`, with an inline `IMAGE_NAME` still winning), finds the capture directory, and reports three things:

> **Where it looks:** `.agent-discovery/` in the current directory, in `./.ai-containers/`, then in those same two places beside the script. The `.ai-containers/` entries matter in **this** repository, where the engine sits at the repository root while the container is launched from the synced `.ai-containers/` working copy — so the capture is one level down from both. You can also pass the launch directory, or the capture directory, explicitly as an argument.

- **DNS queries** — hostnames the container attempted to resolve, written to `agent-dns.txt`.
- **TLS SNI hostnames** — HTTPS endpoints presented during TLS handshakes, written to `agent-sni.txt`.
- **What this image does not already cover** — the subset of those hostnames restricted mode would block. That verdict is read out of the image's own baked allowlists rather than re-derived from the fragments, and it applies the same two rules the runtime daemon applies: exact, full-line match against `allowlist-domains.txt`, and leading-`*`-stripped suffix match against `allowlist-proxy-domains.txt`. So `sub.example.com` counts as covered by `*.example.com` and the bare `example.com` does not — which is what `capture-blocked-traffic.sh` does at runtime, and a report that disagreed with the daemon would not be worth reading.

Add the ones you want to `allowlist-domains.d/custom.txt` (or a wildcard pattern to `allowlist-proxy-domains.d/custom.txt`), rebuild with `./build.sh`, and switch to restricted mode.

### Cleaning up the capture

The pcap is the only file here that reaches gigabytes and the only raw evidence — re-extracting is possible exactly as long as it exists — so nothing is deleted unless you ask:

| Command | What it removes |
|---|---|
| `./extract-discovery.sh` | nothing; reports the pcap's size and how to drop it |
| `./extract-discovery.sh --clean` | after a successful extract: the pcap and tcpdump's log/pid, keeping both hostname lists |
| `./extract-discovery.sh --discard` | the whole capture, without extracting it — for a session you have decided not to analyse. Prompts unless you add `--yes`. |

Both removal paths delete only those specific filenames, inside that one directory.

### Without the script

`extract-discovery.sh` ships beside `sandbox.sh`, so it is in every project's `.ai-containers/`. If you launched from somewhere it is not, the equivalent is:

```bash
docker run --rm --entrypoint capture-agent-destinations.sh \
  -v "/path/to/launch-dir:/workspace" "${IMAGE_NAME:-ai-sandbox}" extract /workspace/.agent-discovery
```

That writes the same two hostname lists and nothing else — the coverage report and the cleanup are the script's own.

---

[← Documentation index](README.md)
