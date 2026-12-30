# Getting started

## Requirements

- **Docker ≥ 23** with BuildKit (default since Docker 23) and `docker buildx`. Verify with `docker --version` and `docker buildx version`.

  | Platform | Recommended runtime | Notes |
  |----------|---------------------|-------|
  | **Linux** | [Docker Engine](https://docs.docker.com/engine/install/) | Socket at `/var/run/docker.sock` by default. |
  | **macOS** | [Docker Desktop](https://www.docker.com/products/docker-desktop/), [Colima](https://github.com/abiosoft/colima) or [Rancher Desktop](https://rancherdesktop.io/) | See the macOS notes below. |
  | **Windows** | [Docker Desktop](https://www.docker.com/products/docker-desktop/) + WSL2 backend, [Rancher Desktop](https://rancherdesktop.io/), or [Docker Engine](https://docs.docker.com/engine/install/ubuntu/) installed inside the WSL2 distro | Run the scripts from inside a WSL2 shell. See the Rancher Desktop notes and the Docker Engine in WSL2 note below. |

  **macOS with Colima:** Colima is a lightweight, open-source alternative to Docker Desktop. Install it with Homebrew, then follow these one-time setup steps:

  ```bash
  brew install colima docker docker-buildx
  ```

  1. **Start Colima before building or running containers.** Size the VM to fit the image you intend to build and the container resources you plan to use (see [Resource limits](resources.md)):
     ```bash
     colima start --cpu 4 --memory 8 --disk 100
     ```
     Check status at any time with `colima status`.

  2. **Set `DOCKER_HOST` to point to Colima's socket.** Colima places its socket at `~/.colima/default/docker.sock`, not `/var/run/docker.sock`. Without this, every `docker` command fails with `dial unix /var/run/docker.sock: connect: no such file or directory`. Add to your shell profile (`~/.zshrc` or `~/.bashrc`) and reload:
     ```bash
     export DOCKER_HOST="unix://${HOME}/.colima/default/docker.sock"
     ```

  3. **Register buildx as the default builder** (suppresses the legacy-builder deprecation warning and is required for BuildKit secrets used by `./build.sh`):
     ```bash
     docker buildx install
     ```

  **Rancher Desktop (macOS or Windows):** Rancher Desktop is another open-source alternative, configured through a GUI, and it ships both the `docker` CLI and `buildx` — so there is nothing to install separately. One setting matters on either platform:

  - **Set the container engine to `dockerd (moby)`** (Preferences → Container Engine). The other choice, `containerd`, serves `nerdctl` rather than the `docker` CLI these scripts call.

  On **macOS**, also **size the VM** (Preferences → Virtual Machine → Hardware): it defaults to 2 CPUs and 2 GB of memory, which is not enough to build this image — size it for the build and the container resources you plan to use (see [Resource limits](resources.md)). `DOCKER_HOST` normally needs nothing there: granted administrative access, Rancher Desktop points `/var/run/docker.sock` at its own socket; without it, it creates a `rancher-desktop` docker context and makes that current instead. If you exported `DOCKER_HOST` for Colima earlier, unset it — or point it at `unix://${HOME}/.rd/docker.sock`.

  On **Windows**, also enable **WSL integration** for the distribution you run the scripts in (Preferences → WSL → Integrations); without it the `docker` CLI is not on that distribution's `PATH`. There is no VM pane to size — a WSL2 backend takes its CPU and memory limits from `%UserProfile%\.wslconfig`, the same as Docker Desktop's.

  **Docker Engine in WSL2, without Docker Desktop:** install it in the distro from Docker's apt repository, as on Linux, with systemd turned on in `/etc/wsl.conf` (`[boot]` `systemd=true`) so `dockerd` starts with the distro. Add yourself to the `docker` group, then open a **new** WSL terminal: the group only reaches sessions started after it. `docker context ls` should show only `default`, on `/var/run/docker.sock`. The VM's CPUs and memory come from `%UserProfile%\.wslconfig`. This setup has passed the whole test suite, firewall and IPv6 included ([Platforms exercised](testing.md#platforms-exercised)).

- **On Windows: clone and run everything inside WSL, on WSL's own filesystem.** Put the clone in your WSL home (e.g. `~/dev/ai-containers`), use WSL's `git`, and run the scripts from a WSL shell. Do **not** clone with native Windows git (Git Bash, IntelliJ, GitHub Desktop), and do not clone under `/mnt/c/...`. Either one breaks the checkout in ways that look fine:

  | Checkout | What goes wrong |
  |---|---|
  | Native Windows git | `core.autocrlf=true` (a common Git for Windows default) writes the scripts with CRLF line endings, and bash fails with `$'\r': command not found`. Without Developer Mode, the repo's symlinks (`.github/copilot-instructions.md`, `.kiro/steering/AGENTS.md`) check out as small text files holding the path to `AGENTS.md`, and `git status` still reports clean. |
  | WSL git under `/mnt/c` | The symlinks become WSL reparse points that Windows-side git tools cannot read (`error: open(".github/copilot-instructions.md"): Function not implemented`). Bind mounts from `/mnt/c` also go through WSL's 9p bridge, which is slow, the same penalty as virtio-fs on macOS. And Windows reaches a name there by names Linux treats as other files (another case, the 8.3 short name), which a read-only bind does not cover, so `sandbox.sh` refuses to mount such a project writable (see [Troubleshooting](troubleshooting.md)). |

  Enabling Developer Mode fixes the symlinks for native git, but not the line endings. The repo's `.gitattributes` now pins LF, and the entry points check the checkout on every run: `build.sh`, `sandbox.sh`, `project-init.sh` and `sync-to-projects.sh` **refuse** to run with a CRLF script, Dockerfile, `tools.d` descriptor or allowlist fragment (a CRLF allowlist line silently allows nothing), and **warn** when the checkout is under `/mnt/<drive>`. The same applies to your projects: keep them on WSL's filesystem too, or every mount pays the 9p cost.

- **Bash ≥ 5.1** on the host (for `sandbox.sh`). Linux distributions from Ubuntu 22.04 / Debian 11 / RHEL 9 onward ship this. macOS ships bash 3.2 — install a newer one via `brew install bash`.

- **git 2.18 or later** on the host; 2.32 or later if you want to use [container copies](container-copies.md). On macOS that is the Command Line Tools' (`xcode-select --install`; Homebrew's installer adds them anyway) or Homebrew's (`brew install git`). Without a git that runs, launches still work, but each prints a `WARNING:` and leaves unchecked what only git can read: includes in a repository's config, the keys that make git run a program, a `core.hooksPath` leading into a writable mount, and submodules the scan does not reach. `--version` reports the engine release as `unknown`, and `project-init.sh` and `sync-to-projects.sh` add no `/.ai-containers/` line to your `.gitignore`. On a Mac without the Command Line Tools, `/usr/bin/git` only offers to install them; the scripts check for that and never run it.

- **`jq`, only for `claude-permission-fix.sh`.** Nothing else on the host needs it. That script puts in or takes out the hook for [a Claude Code that keeps asking for permission](troubleshooting.md#claude-code-bug---dangerously-skip-permissions-still-asks-for-permission).

## Before you initialise

`project-init.sh` asks questions, and three of them are much easier to answer if you have already decided. Ten minutes here saves you from tearing a working setup apart later.

### Decide where the container files go

Each project gets about 90 files of its own: the scripts that start its container, and its settings. `project-init.sh` asks where they go, right after the path of the project:

```
Where should the container files go?
  1) in a folder of their own: ~/dev/workspace/bookstore   (containers of this project never see it; nothing gets into your repository)
  2) in the project:           ~/dev/bookstore/.ai-containers
[1]:
```

**Take 1 (press Enter) if you are not sure.** Your repository stays as it is, and no branch that you check out can change what starts on your machine. The next question lets you name another folder.

**Take 2** if you want everything of a project in one place, or if your team shares these files through git. The next question is then [what git keeps of them](multiple-projects.md#what-git-keeps-of-them): nothing, the settings, or everything.

**Did you clone a project that has the settings in git already?** Run `./project-init.sh <clone>`. It asks nothing and adds the rest.

Containers work in `~/dev/bookstore` either way. You start them where the files are, with `./runme.sh`. [Managing projects](multiple-projects.md#where-the-container-files-go) compares the two, and says how to move the files later.

### Decide which container group to use

A **container group** is a named directory under `~/.ai-containers/<name>/` holding the agent's credentials, skills, MCP config and SSH keys. Everything a project uses is scoped to its group, so two projects in different groups cannot see each other's logins.

`project-init.sh` will ask you for one, listing the groups you already have by number. **`default` is a fine answer** (row 1 — just press Enter) — you can move a project to another group later by editing `AI_CONTAINER_GROUP` in `sandbox.env`. Pick another row, or type a new name, when you want a project's credentials kept separate: a `docs` group with wiki access, a `work` group with corporate logins. A typed name that does not exist yet is confirmed before it becomes a new group, so a typo cannot create one by accident.

The first container start in a new group is empty — you log the agents in once, and that group keeps them. [Container groups](groups.md) covers bootstrapping a group from an existing one or from your `$HOME`.

### Decide what the container should see besides your code

Your project directory is mounted for you. Anything **else** the agent should reach is named by a path variable:

| Variable | What it holds |
|---|---|
| `VAULT_PATH` | **Your personal knowledge base** — markdown notes, mounted read-write at `/workspace/vault`. Obsidian is a common way to edit it, but that is your choice; the container only sees files. Its `.obsidian` folder, which holds the plugins Obsidian runs, is read-only (and a `.obsidian` that is a link refuses the launch) unless the vault is your working directory, and a vault on a Windows drive (WSL's `/mnt/<drive>`) is read-only whole: see [repos-and-mounts.md](repos-and-mounts.md#mounting-an-obsidian-vault). |
| `SPECS_PATH` | **The shared bridge between people and agents** — specs, designs, ARDs and plans, mounted read-write at `/workspace/specs`. This is what a product manager, an architect, an engineer and a dev team hand back and forth, and what spec-driven agent workflows read. |
| `DOCS_PATH` | A product documentation repository, mounted read-only by default |
| `ARCHITECTURE_REPO_PATH` | An architecture repository — standards, radar, ADRs — mounted read-only by default at `/workspace/architecture` |
| `EXTRA_MOUNTS` | Any other host paths, space-separated, `:ro` for read-only |

The first four are markdown corpora. Set `qmd=ON` in `sandbox.conf` if you want the agent to search them — `sandbox.sh` warns at startup when a corpus is mounted and `qmd` was not built in.

**Set them once in your shell profile.** A vault, a docs repo, a specs repo and an architecture repo are usually one per *person*, not one per project — so exporting them from `~/.bashrc`, `~/.zshrc` or `~/.profile` means every project you ever initialise picks them up with nothing further to do:

```bash
# ~/.zshrc or ~/.bashrc
export VAULT_PATH="$HOME/notes"                 # your personal knowledge base
export DOCS_PATH="$HOME/dev/product-docs"      # product documentation
export SPECS_PATH="$HOME/dev/specs"            # shared specs, designs, plans
export ARCHITECTURE_REPO_PATH="$HOME/dev/product-architecture"  # standards, radar, ADRs
```

Do this **before** you initialise, and the first container start already has them.

**Or per project**, in `sandbox.local.env` inside the project's `.ai-containers/` — machine-specific and gitignored — when one project needs a different path from the rest.

> **If you use both, the exported one wins.** `sandbox.env` and `sandbox.local.env` set a variable only when it is not already set, so a value exported from your profile beats both files. That is what makes the profile approach reliable — and it means a per-project override in `sandbox.local.env` will *not* take effect while your profile exports the same name. Unset it for that shell, or pass the value inline: `VAULT_PATH=/other ./runme.sh`.

### Set `GITHUB_TOKEN` on the host

Every build clones from github.com, whatever you enable: nvm's installer clones nvm, and pyenv's installer clones four repositories. When GitHub throttles anonymous traffic from your host, those clones fail with `fatal: could not read Username for 'https://github.com'` — a 401 on a public repository, which looks like a network fault rather than a missing token. The `tools.d` tools (`dtctl`, `dtmgd`) also resolve "latest" through the GitHub API, which allows 60 unauthenticated calls an hour; a pinned version (`dtctl=0.25.0`) makes no API call at all. The token is optional, but it is the headroom that keeps both working.

If you have `gh` installed and authenticated, there is nothing to do: `runme.sh` resolves a token with `gh auth token` automatically. Otherwise export one:

```bash
# ~/.zshrc or ~/.bashrc
export GITHUB_TOKEN="ghp_…"
```

It is **build-time only** — `build.sh` passes it to `docker build` as a BuildKit secret, and `sandbox.sh` deliberately does not forward it into the container. A private tool repository needs it too; `build.sh` warns by name when one is enabled without a token.

`project-init.sh` prompts for **extra mounts** directly, so have those paths ready. It does *not* ask about the vault, docs or specs paths — those come from your profile or `sandbox.local.env`. See [Environment variables](configuration.md) and [Repositories, volumes and mounts](repos-and-mounts.md).

### On macOS, seed repo volumes now — not after the first run

**Skip this on Linux**, where host bind mounts are already native speed.

On macOS, Docker runs inside a Linux VM and host directories reach it over a network filesystem. For a large repository an agent scans repeatedly — greps, builds, test runs — that is slow enough to change how the product feels, and it is the most common reason a first macOS experience is a bad one.

Do it **before** you initialise, for two reasons: repo volumes are global and need neither the project nor the sandbox image to exist, and — the one that bites people — **a repository you attach as a volume must not also be listed in `EXTRA_MOUNTS`.** Both mount at `/workspace/<name>`, and `sandbox.sh` refuses to start when a name appears in both. Deciding after you have already answered the extra-mounts prompt means going back and undoing that answer.

Seed each repo once, from a checkout you already have:

```bash
./repo.sh add app ~/dev/app                            # from a local checkout — fast, no network
./repo.sh add lib ssh://git@example.org/team/lib.git   # or clone from the remote
```

You will attach them after init, in `sandbox.local.env`:

```bash
REPOS=app:rw lib:ro
SANDBOX_WORKDIR=@app
```

`:rw` for the repo you are editing, `:ro` for reference repos, `@app` to make that volume the working directory. Refresh them whenever you like — `./repo.sh sync --all` updates every registered repo in one command.

**The trade-off, stated plainly:** a repo volume is not synced with your host checkout. It holds what you seeded, and you commit and push from inside the container to get work out. That is what buys the speed. [Repositories, volumes and mounts](repos-and-mounts.md) covers `:rwcopy`, `repo.sh list`/`gc`, and the per-platform backend.

## Setting up your first project

You do not work in this repository. You initialise a project once, and the project gets its own launcher.

### 1. Initialise the project — from this repository

```bash
./project-init.sh [path] [name]
```

The two arguments only prefill their prompts. It asks for the project path first (and re-asks until the path exists), then where the container files go, then the project name, defaulting to the directory's basename. After that it prompts for the image name (offered as `<project>-ai-container` in the form docker accepts, lowercased, so a folder named `AI` gets `ai-ai-container`; a name docker would refuse is asked for again), the container group, CPU and memory limits, and extra mounts — the decisions from the previous section. Then it copies the infrastructure into the folder `.ai-containers` in the place you chose, registers that place in `projects.conf`, and writes the launcher. Its last lines say what to run. [Managing projects](multiple-projects.md) covers everything it generates, and why the config is split into a portable `sandbox.env` and a machine-local `sandbox.local.env`.

### 2. Finish the configuration

```bash
cd ~/dev/workspace/bookstore/.ai-containers   # or ~/dev/bookstore/.ai-containers
$EDITOR sandbox.conf        # which languages, CLIs and tools go in the image
$EDITOR sandbox.local.env   # VAULT_PATH / DOCS_PATH / SPECS_PATH / ARCHITECTURE_REPO_PATH, and REPOS if you seeded volumes
```

Every `sandbox.conf` key is documented in [Components](components/README.md). Both files are optional on a first run — the defaults give you Node, Python, git and the agent CLIs, which is enough to start.

### 3. Launch

```bash
./runme.sh
```

`runme.sh` is the only command you need day to day. It resolves a build-time `GITHUB_TOKEN` from `gh` if you have one, builds the image when it needs to, and starts the container in the mode recorded in `sandbox.env`. **After changing `sandbox.conf`, run it again** — it rebuilds.

### 4. Start a second container beside the first

You can run `./runme.sh` again in a second terminal while the first container runs. But both containers then work in the same folders: when one agent switches the branch, the files change under the other one.

To give each container a copy of its own of your specs and your project, add this line to `sandbox.local.env`:

```bash
SANDBOX_COPIES=on
```

Then start as many containers as you like, each with `./runme.sh`. Your work leaves a container by commit and push. [Container copies](container-copies.md) goes through a day with three containers, and shows how to move over if you make such copies by hand today.

### Keeping projects up to date

When this repository changes, push the update into every registered project:

```bash
./sync-to-projects.sh              # all registered projects
./sync-to-projects.sh /path/to/p   # just one: the folder that holds .ai-containers
```

## Running the scripts directly

`runme.sh` calls `build.sh` and then `sandbox.sh`. You normally never call them yourself — but they are ordinary scripts, and when you are working on this repository, or debugging a build, they are the ones to reach for.

```bash
./build.sh                 # read sandbox.conf, assemble the allowlists, build the image
./sandbox.sh restricted    # run the container with the firewall on
```

`build.sh` assembles the three `allowlist-*.txt` files from the matching fragments in `allowlist-*.d/` and passes a `--build-arg` for each component to `docker build`. The generated `allowlist-*.txt` files are gitignored; the `*.d/` fragment directories are the source of truth.

Docker cannot detect that a remote file fetched with `curl` has changed, so to pick up newer CLI tool versions force a full rebuild:

```bash
./build.sh --no-cache
NO_CACHE=1 ./build.sh
```


---

[← Documentation index](README.md)
