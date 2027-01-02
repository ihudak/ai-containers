# Environment variables

These configure `sandbox.sh` at launch time. Set any of them **inline** for a single run
(`VAULT_PATH=/path ./sandbox.sh restricted`) or **export them in your host shell profile**
(`~/.bash_profile`, `~/.zshrc`) so they become the default for every container you start.
`VAULT_PATH`, `SPECS_PATH`, `DOCS_PATH`, and `ARCHITECTURE_REPO_PATH` are designed for the profile-export pattern: point them once at
host directories and every container mounts them and sees the variable re-exported to its
in-container path. Their effective default is therefore whatever the host environment exports;
override either inline to point at a different directory for a single run. If the variable is
unset the mount is simply skipped, and if it points at a directory that does not exist `sandbox.sh`
warns and skips it.

The **In container** column says whether the variable is visible to the agents *inside* the
container:

- **forwarded** — passed through unchanged (`-e VAR=$VAR`).
- **→ `/path`** — re-exported pointing at the in-container mount path (a host-directory pointer).
- **mount** — attaches a filesystem mount; not exposed as an environment variable inside.
- **—** — configures the launcher / `docker run` only; not visible inside the container.

| Variable | Purpose | Default | In container |
|---|---|---|---|
| `IMAGE_NAME` | Image tag to run. Persisted per project in `.ai-containers/sandbox.env`. | `ai-sandbox` | forwarded |
| `AI_CONTAINER_GROUP` | Which dotfile tree (group) to mount: `default` or a custom `~/.ai-containers/<name>/`. `host`, which mounted your real `$HOME` dot-directories, is refused; bootstrap a group `from:host` instead. | `default` | — |
| `AI_CONTAINER_GROUP_INIT` | Non-interactive first-time group bootstrap: `clean` \| `from:host` (a one-time copy of your `$HOME`'s credentials) \| `from:<name>`. | interactive prompt | — |
| `SANDBOX_MODE` | Default network mode for a bare `./sandbox.sh` (`open` \| `discovery` \| `restricted`). Set in `sandbox.env`; a positional arg or inline env wins. | `open` (via `sandbox.env`) | — |
| `SANDBOX_WORKDIR` | Default primary working dir for a bare `./sandbox.sh` (`..`, a host path, or `@repo`). Set in `sandbox.env`; override per-machine in `sandbox.local.env`. If nothing sets it, the container works in `/workspace` itself, without a project, and the launch says so. `SANDBOX_WORKDIR=` with nothing behind it in `sandbox.local.env` means that on purpose. | `..` (via `sandbox.env`), or the project's path (via `sandbox.local.env`) where the container files lie [in a folder of their own](multiple-projects.md#where-the-container-files-go) | — |
| `SANDBOX_COPIES` | Gives each container a copy of its own to work in: `specs` copies the specs repository, `on` that and the working directory, `off` (or an empty value) nothing. A folder is copied to a folder, a [repo volume](container-copies.md#repositories-in-docker-volumes) to a Docker volume. Any other value stops the launch. For folders it needs git 2.32 on your machine. See [Container copies](container-copies.md). | `off` | — |
| `SANDBOX_COPIES_DIR` | The folder on this machine where the copies are, as a full path. Machine-only: set it in `sandbox.local.env` or the shell; `sandbox.env` cannot. | `~/ai-containers-copies` | — |
| `SANDBOX_COPIES_IGNORED` | `off` leaves the files that git ignores (`.env`, `node_modules`) out of new copies. | `on` | — |
| `SANDBOX_COPIES_WALL` | Whether what makes a copy runs behind a second wall: it can write to the new copy alone, and has no network. If this machine can never build the wall, `on` goes on without it, with a `WARNING:`, and `must` stops the launch. `off` never builds it. Machine-only: set it in `sandbox.local.env` or the shell; `sandbox.env` cannot. See [The second wall](container-copies-more.md#the-second-wall). | `on` | — |
| `SANDBOX_COPIES_MINUTES` | How many minutes the making of one copy may take, from 1 to 1440. When they are over, there is no copy and no launch. Any other value stops the launch. Machine-only: set it in `sandbox.local.env` or the shell; `sandbox.env` cannot. | `60` | — |
| `SANDBOX_MOUNT_TIME_CHECK` | On a Mac with Docker Desktop, a container checks at its start whether Docker mounted the folders that the launcher looked at. It goes by the time when each folder, or something in it, was last changed. `off` leaves this check out. Use it only if launches are refused although no other container runs: see [Troubleshooting](troubleshooting.md#a-launch-is-refused-is-not-the-directory-it-was-checked-as). Any other value than `on` or `off` stops the launch. Machine-only: set it in `sandbox.local.env` or the shell; `sandbox.env` cannot. | `on` | — |
| `SANDBOX_GIT_LOCK` | On a Mac, an agent could get at `.git/config` in a folder that its container has, although the file is read-only there. So a launch locks this file on the disk while the container runs, and with it the other small files that tell git what to do. Then no container can change them, and you cannot either: `git config` fails on your computer until the container has ended. `off` leaves the files unlocked. See [Git on your machine, while a container runs](security.md#git-on-your-machine-while-a-container-runs), and [Troubleshooting](troubleshooting.md#git-cannot-write-gitconfig-operation-not-permitted) if a file stays locked. Linux has no such lock: `on` does nothing there, and a `NOTE:` says so. Any other value than `on` or `off` stops the launch. Machine-only: set it in `sandbox.local.env` or the shell; `sandbox.env` cannot. | `on` on a Mac | — |
| `SANDBOX_UID` / `SANDBOX_GID` / `SANDBOX_USER` / `SANDBOX_GROUP` | Override the container user identity. | detected from host (`id`) | forwarded |
| `REPOS` | Space-separated **registered** repo volumes to attach under `/workspace/<name>`; append `:ro` (default), `:rw`, `:copy` (a copy of its own for each container, with [container copies](container-copies.md#repositories-in-docker-volumes) on), or `:rwcopy`. Register first with `./repo.sh add`. | none | mount |
| `REPO_BACKEND` | How a repo is backed: `auto` \| `volume` \| `bind` (chosen at `repo.sh add` time). | `auto` | — |
| `EXTRA_MOUNTS` | Space-separated extra host directories bind-mounted under `/workspace/<basename>`; append `:ro`/`:rw` (or another option list `-v` takes, such as `:ro,z`), or `:copy` to give each container [a copy of its own](container-copies.md#switching-it-on). Any other `:` is part of the path, and a path holding one takes only `:ro`, `:rw` or `:copy`. A folder whose own name ends in one of these is given with its mode behind it (`/src/x:copy:rw`). | none | mount |
| `VAULT_PATH` | Host directory mounted read-write at `/workspace/vault` — your **personal** knowledge base (an Obsidian vault is typical, but any markdown corpus works, e.g. imported Jira tickets under `$VAULT_PATH/jira-products`, read heavily by several workflows). Pair with `qmd=ON` for in-container search. Unless the vault is the working directory, its `.obsidian` is read-only and a `.obsidian` that is a link refuses the launch; on a Windows drive (WSL's `/mnt/<drive>`) the whole vault is read-only: see [repos-and-mounts.md](repos-and-mounts.md#mounting-an-obsidian-vault). | host `$VAULT_PATH` export | → `/workspace/vault` |
| `SPECS_PATH` | Host repo of AI-ready specifications, design documents, and development plans — the **team/shared** knowledge base — mounted read-write at `/workspace/specs`. Consumed by spec-driven workflows (e.g. the dev-workflows plugin). Accepts `@<name>` for a registered repo volume (mounted at `/workspace/<name>`; fast on macOS). A host path on a Windows drive (WSL's `/mnt/<drive>`) is mounted read-only. | host `$SPECS_PATH` export | → `/workspace/specs` |
| `DOCS_PATH` | Host **product-documentation** repo mounted **read-only** by default at `/workspace/docs`, re-exported as `DOCS_PATH=/workspace/docs`. Grounding for plugin workflows (idea / VI / release-notes). Accepts `@<name>` (→ `/workspace/<name>`) and a `:ro`/`:rw` suffix (default `:ro`). When the docs repo is the working dir, `DOCS_PATH` re-points to that writable mount; to edit docs otherwise use `:rw`. | host `$DOCS_PATH` export | → `/workspace/docs` |
| `ARCHITECTURE_REPO_PATH` | Host **architecture** repo — standards, technology radar, ADRs — mounted **read-only** by default at `/workspace/architecture`, re-exported as `ARCHITECTURE_REPO_PATH=/workspace/architecture`. Grounding for architecture-aware workflows; the name is the one product-architecture's own MCP server and slash commands read, so they work inside the container unchanged. Same grammar and re-point rules as `DOCS_PATH`: `@<name>` (→ `/workspace/<name>`), a `:ro`/`:rw` suffix (default `:ro`), and the existing mount when that directory is already the working dir or a repo in `REPOS`. | host `$ARCHITECTURE_REPO_PATH` export | → `/workspace/architecture` |
| `REPOS_PATH` | Where code repositories live **inside** the container, for tools that need to find them (e.g. Claude Code plugins). Everything the launcher attaches — the positional `[primary]`, every `REPOS` entry, every `EXTRA_MOUNTS` path — lands under the `/workspace` umbrella, so that is the default. `/workspace` also holds `vault`/`specs`/`docs`/`architecture` and the `.agent-*` output dirs, so a consumer should filter (e.g. for a `.git` dir) rather than treat every entry as a repo. Distinct from `REPOS`, which selects **which** repo volumes to attach. A **host** path — the same variable exported in a host profile for host-side tools, as `VAULT_PATH` and the rest are — is never forwarded as is: a value under `/workspace` is kept, and any other is translated to where that host directory appears in the container (inside a bind mount: the same place under its mount point), or `/workspace` when no mount holds it, e.g. a directory that holds the mounted checkouts (`sandbox.sh`: `repos_path_in_container()`; hermetic `tests/test-repos-path.sh`). | `/workspace` | → in-container path |
| `PREVIEW_PORTS` | Space-separated ports (or `host:container` pairs) to publish for dev servers. A port alone (`3000`) gets a free port of your machine, which `docker port <container>` shows. A pair (`3000:3000`) can be used by one container at a time: a second launch stops with `port is already allocated`. | none | — |
| `CONTAINER_CPUS` | CPU limit: a time quota, not a CPU count. `nproc` still reports every CPU the Docker engine has, so give parallel test runners a worker count ([Resource limits](resources.md)). | `1.0` | — |
| `CONTAINER_MEMORY` | Hard memory limit. | `4g` | — |
| `CONTAINER_MEMORY_RESERVATION` | Soft memory limit (must be ≤ `CONTAINER_MEMORY`). | `2g` | — |
| `CONTAINER_MEMORY_SWAP` | Memory + swap total (≥ `CONTAINER_MEMORY`; set equal to disable swap, `-1` for unlimited). | `4g` | — |
| `CONTAINER_NOFILE` | Open-file-descriptor limit, `soft[:hard]`. | `1048576:1048576` | — |
| `CONTAINER_SHM_SIZE` | Size of `/dev/shm` (`--shm-size`). Its size is not governed by `CONTAINER_MEMORY` (whose 4g default leaves a 64m `/dev/shm` that crashes headless Chromium), though its pages are charged to that cgroup. Passed automatically as `1g` when `playwright` is active. | Docker's `64m`; `1g` with `playwright` | — |
| `CONTAINER_NAME` | Container name (`--name`), printed at launch. Default: `<project-folder>-<PID>` — the parent of the launch dir, sanitised to Docker's `[a-zA-Z0-9][a-zA-Z0-9_.-]*` (`workspace` if nothing usable is left) — so concurrent containers, even several against the very same workspace, get distinct, legible names instead of Docker's random `adjective_surname`. With [container copies](container-copies.md) on, the number of the set stands in it: `<project-folder>-<set>-<PID>`. A name that you set yourself stays as it is. Set it **inline, for one run**: persisted in `sandbox.env`/`sandbox.local.env` it applies to every launch, and the second concurrent container fails on the name conflict. | derived (see left) | — |
| `SELF_HEALING_ENABLED` | Set `0` to disable reactive IP auto-allowing (logging only). | `1` | forwarded |
| `ALLOW_IPV6_BYPASS` | Set `1` to suppress the `ip6tables`-unavailable warning (WSL2/nf_tables). | `0` | forwarded |
| `COPILOT_GITHUB_TOKEN` | Copilot CLI auth token; bypasses device-flow OAuth. Auto-extracted from the group's `gh` `hosts.yml` when unset. | auto from `gh` | forwarded |
| `GITHUB_PERSONAL_ACCESS_TOKEN` | Forwarded as-is for tools expecting this exact name (github MCP servers, Claude Code github plugin). | none | forwarded |
| `GITLAB_TOKEN` | A GitLab token for [`glab`](components/gitlab-cli.md#pass-a-token-in-gitlab_token-and-gitlab_host). Passed only while `gitlab-cli` is on. Set it in your shell or `sandbox.local.env`; `sandbox.env` cannot. It wins over a login stored in the group. Everything in the container can read it, so pass one only to a project you trust. | none | forwarded with `gitlab-cli` |
| `GITLAB_HOST` | The GitLab that `GITLAB_TOKEN` is for. Same places, same condition. | `gitlab.com` with a token, else none | forwarded with `gitlab-cli` |
| `HEROKU_API_KEY` | A key for [Heroku's CLI](components/heroku-cli.md#pass-a-key-in-heroku_api_key) and for deploying with `git push`. Passed only while `heroku-cli` is on. Set it in your shell or `sandbox.local.env`; `sandbox.env` cannot. The group's stored login is left out of a container that gets a key. Everything in the container can read it, so pass one only to a project you trust, with the narrowest scope that will do. | none | forwarded with `heroku-cli` |
| `GIT_USER_INITIALS` | Your branch identifier for the AI workflow plugins (e.g. `iv-gu`), which put it in the names of the branches they create. Forwarded as-is when set on the host (your shell profile, or `sandbox.local.env`); then a project's `container.env` cannot override it. | none | forwarded |
| `WORKFLOWS_ANSWER_RECOMMENDED` | Whether sessions with the AI workflow plugins take the recommended answer to a question by themselves: `on`, or `threats` for what becomes of a threat too. Such sessions also push their branches without asking. Forwarded as-is when set on the host (your shell, or `sandbox.local.env`), and it then wins over a project's `container.env`; a launch says so if the two differ. A `sandbox.env` cannot set it. | none | forwarded |
| `WORKFLOWS_FABLE_ESCALATION` | Whether sessions with the AI workflow plugins write the code of a high-risk change on Claude Fable, which costs more than Opus: `ask`, `always` or `never`. Without it they ask. Forwarded as-is when set on the host (your shell, or `sandbox.local.env`), and it then wins over a project's `container.env`; a launch says so if the two differ. A `sandbox.env` cannot set it. | none | forwarded |
| `AI_MACHINE_NAME` | This machine's name, shown by the AI workflow plugins' status line inside the container. Machine-only: from `sandbox.local.env` or the shell, never `sandbox.env`. | the host's short hostname | forwarded |
| `COLORTERM` | That your terminal draws 24-bit colour (`truecolor` or `24bit`). Your terminal sets it; the launcher passes it on, so Claude Code and other programs draw the same colours in the container as on the host. Any other value is not passed. Machine-only: where your terminal does not set it, as over ssh, `sandbox.local.env` can; `sandbox.env` cannot. | your terminal's | forwarded |
| `TERM` | Your terminal's type, passed on only where it is `xterm-256color`. Otherwise docker's own `xterm` stands, which programs read as 16 colours unless `COLORTERM` says more. Machine-only, as `COLORTERM` is. | your terminal's, else `xterm` | forwarded |
| `SKILL_CHAR_BUDGET` | How many characters Copilot CLI may spend listing installed skills to the model. It fills the budget plugin by plugin, in load order, and lists a skill past it by name only, without its description, so the model cannot tell when to use that skill. Each entry costs about 93 characters plus its name and description, so Copilot's own default of 15,000 runs out after a few plugins. Your exported value is passed instead of the default. Set it on the host (inline, profile, `sandbox.env`), not in `container.env`, which refuses it because the launcher sets it. | `25000` | forwarded |
| `SLASH_COMMAND_TOOL_CHAR_BUDGET` | How many characters Claude Code may spend listing installed skills to the model. Without it, Claude Code's budget is 3 characters per token of the context window times `skillListingBudgetFraction` (0.01 by default): 30,000 characters at a 1M window and 6,000 at 200K. Over budget it cuts skill descriptions, or leaves them out, so the model picks a skill by its name alone; `claude --debug` logs `Skill listing over budget`. The default here, 80,000, holds a list of about 200 skills. You pay only for what is listed, never for the budget. **It overrides `skillListingBudgetFraction` in your Claude Code settings**: inside the container that setting has no effect, so to choose a different budget, export this variable on the host instead. Your exported value is passed instead of the default. Set it on the host (inline, profile, `sandbox.env`), not in `container.env`, which refuses it because the launcher sets it. | `80000` | forwarded |
| `SELINUX_LABEL` | Whether containers that mount host directories run without an SELinux label (`--security-opt label=disable`): `auto` asks the Docker daemon and does it only when the daemon reports SELinux (openSUSE Tumbleweed, Fedora), `disable` always does, `keep` never does. Any other value stops the launch. Read by `sandbox.sh`, `repo.sh`, `extract-discovery.sh` and `verify-on-host.sh`. See [Linux hosts with SELinux](troubleshooting.md#linux-hosts-with-selinux-opensuse-fedora). | `auto` | — |
| `SANDBOX_LAUNCHER_MAX` | How many launcher directories (a project's `.ai-containers`, an `ai-containers` checkout) and directories you cannot list a launch makes read-only before it refuses. Each adds a little to every container start; raise it for a tree that legitimately holds more projects. | `50` | — |
| `SANDBOX_ENV_PASSTHROUGH` | Names a `container.env` may list on their own (`NAME`, no `=`) to pass this machine's value of them into the container. Any other bare name is refused with a warning, so a committed `container.env` cannot copy your tokens into the agent's shell. Set it in `sandbox.local.env` or your shell. | none | — |
| `REPO_HELPER_MEMORY` | Memory, and the swap cap, of the container in which `repo.sh` runs git for `reset` and `sync`. An exit 137 there is reported as running out of memory: raise it for a very large repository. Machine-only: set it in `sandbox.local.env` or the shell. | `4g` | — |
| `SANDBOX_GIT_MAX` | How many git repositories (and submodule or worktree git directories) a launch protects before it refuses. Each adds a little to every container start; raise it for a tree that legitimately holds more. | `200` | — |
| `SANDBOX_ENV_FILE` | Path to a `KEY=VALUE` env-file with your **application's** variables in the container (e.g. `DB_HOST`, `REDIS_URL`). It is read instead of `container.env` and `container.local.env`, the two files that a launch looks for by itself: see [below](#variables-for-your-application). Its variables reach your shell and the tools you run in it, never the container's root setup; read as `docker run --env-file` reads a file (values are literal: quotes and `#` are kept), except that a line which acts on the container's start (`PATH`, any `LD_*`, `BASH_ENV`, …), names a variable the launcher sets itself (`SANDBOX_UID`, `IMAGE_NAME`, …), one bash sets itself (`PWD`, `SHLVL`, `RANDOM`, …) or `HOME`/`USER`/`LOGNAME`, or which docker would refuse (`export NAME=…`, a space in the name) is skipped with a `WARNING:` naming its line, and the rest still apply. `SELF_HEALING_ENABLED` and `ALLOW_IPV6_BYPASS` configure the container's root setup, so they belong in `sandbox.env`, not here. It is also where [`POSTGRES_ROLES` / `POSTGRES_DATABASES`](components/postgres.md#roles-and-databases) and [`MYSQL_USERS` / `MYSQL_DATABASES`](components/mysql.md#users-and-databases) go (MariaDB reads the MySQL ones). | `container.env` and `container.local.env` in `<project>/.ai-containers/`, as far as they are there | — |

### Variables for your application

Two files in the project's `.ai-containers` hold variables that your application and the
agent see in the container. Each line is `NAME=value`:

| File | For | In git |
|---|---|---|
| `container.env` | what is the same for everybody: `DB_HOST=db`, `POSTGRES_DATABASES=shop` | only if you [add it yourself](multiple-projects.md#what-git-keeps-of-them) |
| `container.local.env` | what is yours: a token, a password, another value on this machine | never |

A launch reads both. If a name is in both, `container.local.env` wins.

**To move a token out of `container.env`,** write the line into `container.local.env`:

```
MY_API_TOKEN=<your token>
```

In `container.env` you can leave the name alone on its line, without `=`. Your team then sees
that everybody has to bring a value:

```
MY_API_TOKEN
```

Somebody who has no value gets a `WARNING:` at the launch, and the container starts without it.

If git has your `container.env`, `./sync-to-projects.sh` names each variable in it whose value
looks like a token. It never prints the value. It looks at the file as it is now, not at older
commits. If the token was ever committed, replace it where you got it: git's history keeps it.

**If git has your `container.local.env`,** a sync says so. Somebody gave it to git with `-f`, or a
branch brought it. This takes it out of git and leaves the file where it is. If an agent works
in that repository, look at its `.git/config` and `.git/hooks` first, since git runs what they
name:

```bash
cd ~/dev/bookstore
git rm --cached -- .ai-containers/container.local.env
```

Do that in the folder of the repository that has the file. If git answers `did not match any
files`, it is another one: a folder further up, or `.ai-containers` itself.

- **Both files are for the application, not a safe.** Everything in the container can read
  these variables, the agent too. So take a token that can do no more than the agent should.
- **A token for `glab` and a key for Heroku's CLI go into `sandbox.local.env`**, as
  [`GITLAB_TOKEN`](components/gitlab-cli.md#pass-a-token-in-gitlab_token-and-gitlab_host) and
  [`HEROKU_API_KEY`](components/heroku-cli.md#pass-a-key-in-heroku_api_key). From there,
  `GITLAB_HOST` always goes with the first, and the second keeps the group's own Heroku login
  out of the container. While the tool is on, a launch does not take them from
  `container.local.env`, and says so.
- **Both have to be files in that folder,** and no larger than 1 MiB. A link is named and not
  read. For a file elsewhere there is `SANDBOX_ENV_FILE`, which is read instead of both, up to
  the same size.
- **The rules in the table above hold for both files**, for example that `PATH` is not passed.

### `GITHUB_TOKEN` — build time, strongly recommended

Not in the table above: it is read by `build.sh`, never forwarded into the
container. Set it anyway.

Two build layers run vendor installers that `git clone` from github.com — nvm's
install.sh, and pyenv's installer (four clones: pyenv, pyenv-doctor,
pyenv-update, pyenv-virtualenv). Anonymous git traffic sits in GitHub's
low-budget tier, and when that tier throttles your host those clones fail with:

```
fatal: could not read Username for 'https://github.com': No such device or address
```

That is a 401 on a **public** repo — what GitHub returns to an unauthenticated
caller it is throttling. It reads like a network fault or a broken Dockerfile,
which is what makes it worth pre-empting. Measured 2026-09-02, it failed a whole
build cycle, recurred in bursts over about half an hour, and was not cured by
retrying (5 attempts over ~150s all failed); in the same container at the same
moment an authenticated clone succeeded where the anonymous one got 401.

With a token set, `build.sh` passes it as a BuildKit secret, both clone layers
mount it, and git presents it **when challenged** — so the anonymous path is
unchanged and the token is pure headroom. It is never written into an image
layer, and it is presented through a credential helper rather than a URL, so it
cannot leak into the build log via a git error message.

```bash
export GITHUB_TOKEN="$(gh auth token)"     # or a PAT; put it in ~/.bashrc / ~/.zshrc
```

`build.sh` falls back to `GITHUB_PERSONAL_ACCESS_TOKEN` when `GITHUB_TOKEN` is
unset. It reads both from the environment of the shell you launch the build
from — so a token rotated in `gh` but stale in your profile quietly puts you back
on the anonymous path.

**Still optional.** With no token the clones are anonymous exactly as before and
the build proceeds; nothing in this repo *requires* one (both `tools.d/` tools,
`dtctl` and `dtmgd`, are public). Without it you are simply exposed to GitHub's
anonymous throttling.

See [Mounting an Obsidian vault](repos-and-mounts.md#mounting-an-obsidian-vault),
[Mounting a specs repository](repos-and-mounts.md#mounting-a-specs-repository),
[Mounting additional repositories](repos-and-mounts.md#mounting-additional-repositories), and
[Resource limits](resources.md) for the longer treatments.

## Arguments of a launch

```bash
./runme.sh [--copy <n|new>] [--no-copies] [mode] [primary]
```

`mode` and `primary` win over `SANDBOX_MODE` and `SANDBOX_WORKDIR`. The other two choose the [set of copies](container-copies.md#going-back-to-a-set) for this launch, and may stand anywhere among the arguments:

| Argument | Effect |
|---|---|
| `--copy <n>` | Takes set `<n>` as it is, also where `SANDBOX_COPIES` is `off`. |
| `--copy new` | Makes a new set. Where `SANDBOX_COPIES` is `off`, this launch works as with `on`. |
| `--no-copies` | Shares your own folders for this launch, whatever `SANDBOX_COPIES` says. |

Nothing is read behind `primary`. A word there that begins with a dash stops the launch as an `unknown option`, so that a mistyped `--copy` does not pass unseen. Any other word there is named in a `WARNING:` and ignored, or stops the launch if it is to work in copies.

## Reporting versions

```bash
./runme.sh --version      # in a project (also -V, or `version`)
./sandbox.sh --version    # anywhere, including this repo
```

```
ai-containers   v0.7.0-11-gefce881e96c7
sandbox.conf    schema 4
nvm             v0.40.7
```

Three numbers from three places, and they answer different questions:

| Field | Where it comes from | Why it is worth reporting |
|---|---|---|
| `ai-containers` | `git describe --tags` in this repo (never `-dirty`, which would need git to read the checkout's index and config); the `engine-version` file in a project copy | A project's `.ai-containers/` is a working **copy**, not a git repo, so it cannot derive this — it is told at `project-init.sh`/`sync-to-projects.sh` time. A copy taken five commits after a release reports `v0.7.0-5-g<sha>`, not `v0.7.0`, because it is not that release. The commit's id is 12 characters long, so two checkouts of one commit with the same tags and history report the same; in a version that an older engine recorded it can be shorter or longer. A value that is not 1 to 128 of `[A-Za-z0-9._+-]`, and an `engine-version` that is a link or not a regular file, are not used: the field says `unknown`, with a `NOTE:` on stderr. |
| `sandbox.conf` | the `# schema-version:` marker | Says which migrations a project has already had applied. |
| `nvm` | `nvm-version=` in `sandbox.conf` | Pinned rather than detected: nvm's latest cannot be resolved at build time behind a rate limit, so [`update-nvm-version.yml`](../.github/workflows/update-nvm-version.yml) keeps the `Dockerfile`'s `ARG NVM_VERSION` current. The key is empty by default, and an empty key reports that `Dockerfile` default, labelled, so the field normally reports that job's output — the question is what the **image** gets, not what the file happens to say. A key set in `sandbox.conf` is the project's own pin, and the job never changes it. |

`--version` is pure output: it builds nothing and starts no container. The generated `runme.sh` short-circuits to `sandbox.sh --version` **before** its own `./build.sh`, so asking the version never triggers a build.

A project copy that predates this feature reports `unknown` for the engine release until its next sync, and says so rather than guessing.

**Older projects.** `sync-to-projects.sh` regenerates a project's `runme.sh` while it is exactly a launcher `project-init.sh` generated, so an unedited launcher from an older release gets `./runme.sh --version` at the next sync. An edited one is left alone — people edit it (uncommenting `./build.sh --no-cache` is right there in the template) — and the sync prints the `diff` that shows what the current template would change; `./sandbox.sh --version` works there either way.


---

[← Documentation index](README.md)
