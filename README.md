# AI Sandbox Container Assets

A CLI-only, Docker-based workspace for running AI coding agents — GitHub Copilot CLI, Claude Code, Codex, Gemini, Kiro — inside an isolated container with **deny-by-default outbound networking** and a non-root agent shell.

The agent gets your code and the network you explicitly allowed. Nothing else.

## Quick start

You do not run this repository directly. You point it at a project once, and from then on the project has its own launcher.

### First, three decisions

`project-init.sh` asks about two of these, and the third is painful to retrofit — so make them before you start. Details in [Getting started](docs/getting-started.md).

1. **Which [container group](docs/groups.md)?** A named home for the agent's credentials and config, so two projects need not share logins. `default` is a fine answer; init will ask.
2. **What should the container see besides your code?** Your personal knowledge base (`VAULT_PATH`), the shared specs/designs/plans you exchange with other people and agents (`SPECS_PATH`), product docs (`DOCS_PATH`), architecture standards and ADRs (`ARCHITECTURE_REPO_PATH`), anything else (`EXTRA_MOUNTS`). Export the first four from `~/.bashrc` or `~/.zshrc` **once** and every project picks them up — they are usually one per person, not per project. Init asks about extra mounts separately. A host export is reused by every project and beats the per-project files — see [Environment variables](docs/configuration.md) for the full list and the precedence rules. `GITHUB_TOKEN` belongs here too, and is **strongly recommended**: two build layers `git clone` from github.com (nvm's and pyenv's installers), and an unauthenticated clone that GitHub decides to throttle fails the build with `could not read Username for 'https://github.com'` — a 401 on a *public* repo, which reads like a network fault rather than a missing credential. `runme.sh` picks one up from `gh` automatically if you have it; see [Environment variables](docs/configuration.md#github_token--build-time-strongly-recommended).
3. **On macOS with a large repository — seed a [repo volume](docs/repos-and-mounts.md) first.** Host directories reach Docker's Linux VM over a network filesystem, which is slow enough for a big repo to sour the whole experience. Seed it *before* init: a repo attached as a volume must **not** also appear in `EXTRA_MOUNTS`, or the container refuses to start. On Linux, bind mounts are already native speed — nothing to do.

```bash
./repo.sh add app ~/dev/app     # macOS, big repo — do this before init
```

### Then

```bash
# 1. once per project, from here — it prompts for the project path
#    (project.sh also has rm, mv and gc, for removing or moving a project's setup)
./project.sh init

# 2. configure it, in the project
cd /path/to/myproject/.ai-containers
$EDITOR sandbox.conf         # languages, CLIs, tools — see docs/components/
$EDITOR sandbox.local.env    # VAULT_PATH / DOCS_PATH / SPECS_PATH / ARCHITECTURE_REPO_PATH, REPOS

# 3. launch it, every time after that
./runme.sh
```

`runme.sh` builds the image when it needs to and starts the container. It is the only command you need day to day; after changing `sandbox.conf`, run it again.

**Several containers at once?** With `SANDBOX_COPIES=on`, each container works in a copy of its own of your specs and your project, so that no agent switches the branch under another one: [Container copies](docs/container-copies.md).

**Later, to pick up changes to this repository:**

```bash
./sync-to-projects.sh          # from here — updates every registered project
```

> `build.sh` and `sandbox.sh` are what `runme.sh` calls. Run them by hand only when you are working on this repository itself, or debugging a build.

## Documentation

**New here? → [Getting started](docs/getting-started.md).**

| | |
|---|---|
| [What is in the box](docs/overview.md) | Which file does what |
| [Components](docs/components/README.md) | Every `sandbox.conf` key, and how to switch things on |
| [Environment variables](docs/configuration.md) | What you can change without rebuilding |
| [Container copies](docs/container-copies.md) | Several containers of one project at once, each in a copy of its own |
| [Container groups](docs/groups.md) | Keeping one project's credentials apart from another's |
| [Repositories, volumes and mounts](docs/repos-and-mounts.md) | Getting code, vaults, docs and specs into the container |
| [Agent-tier tools](docs/agent-tools.md) | Where the agent CLIs live, and how to update them |
| [Resource limits](docs/resources.md) | CPU and memory per agent |
| [Security model, allowlists and tokens](docs/security.md) | What is blocked, how to allow it, where tokens go |
| [Managing projects](docs/multiple-projects.md) | What `project-init.sh` generates, and keeping projects in sync |
| [Troubleshooting and host notes](docs/troubleshooting.md) | When it does not work, and macOS specifics |

The full index is [docs/README.md](docs/README.md).

## Requirements at a glance

- **Docker ≥ 23** with BuildKit and `docker buildx`
- **Bash ≥ 5.1** on the host — macOS ships 3.2, so `brew install bash`

Full details, including Colima and Rancher Desktop setup on macOS, are in [Getting started](docs/getting-started.md).

## Three network modes

| Mode | Outbound network | Used for |
|---|---|---|
| `restricted` | Deny-by-default, allowlist only | Normal work |
| `discovery` | Open, but every destination is captured | Finding out what a new tool needs |
| `open` | Unrestricted, nothing captured | Escape hatch |

Restricted mode is the point of this project. [Security model](docs/security.md) explains what it does and does not protect against.

## Contributing

`AGENTS.md` is the working agreement for changing this repository — the test suite, the mutation and falsify tiers, and what a change has to satisfy before it lands.
