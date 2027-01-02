# Container groups

A container group is a named directory under `~/.ai-containers/<name>/` that holds all per-purpose agent dotfile state: auth credentials, skills, MCP config, SSH keys, and per-tool session data. Because each group is self-contained, you can keep completely separate agent profiles for different purposes — for example a `docs` group with Obsidian skills and wiki credentials, a `java-backend` group with infra creds and Dynatrace auth, and a `ui` group with Figma MCP config — and switch between them per invocation.

```bash
AI_CONTAINER_GROUP=docs ./sandbox.sh restricted /path/to/workspace
```

The default group is named `default`. Its directory is `~/.ai-containers/default/`. If `AI_CONTAINER_GROUP` is not set, `default` is used.

## Group layout

```text
~/.ai-containers/
├── default/
│   ├── .ssh/
│   ├── .agents/
│   ├── .claude/           ← all of it shared but sessions/, which each container has for itself
│   ├── .claude.json
│   ├── .copilot/
│   ├── .config/gh/
│   ├── .kiro/
│   ├── .local/share/kiro-cli/
│   ├── .codex/
│   ├── .gemini/
│   ├── .aws/              ← cloud credentials (only when aws-cli= is ON)
│   ├── .azure/            ← ditto, when azure-cli= is ON
│   ├── .kube/             ← kubeconfig, when kubectl= is ON
│   ├── .yarn/             ← yarn home, when yarn= is ON (mounted, never copied)
│   ├── .gradle/           ← Gradle user home, when any JVM key is set (mounted, never copied)
│   ├── .m2/               ← Maven repository, ditto
│   ├── .cache/            ← only in a group older than its cache volume: copied into it once, then left alone
│   ├── .local/state/      ← mounted at ~/.local/state, always
│   ├── .config/dtctl/    ← tools.d config dir, seeded once from $HOME if present
│   ├── .config/dtmgd/    ← ditto
│   ├── .netrc             ← Heroku login, when heroku-cli= is on (never copied from $HOME)
│   └── .local/share/heroku/ ← its plugins, ditto (mounted, never copied)
├── docs/               ← custom group, same shape
└── java-backend/       ← another custom group
```

Up to four things a group owns are **not** in this directory: they are Docker
volumes, on every platform — the temp and cache volumes always, the Ruby one
with `ruby=`, the Android SDK one with `android-sdk=ON`. Its containers' `/var/tmp` is the volume
`ai-containers-vartmp-<group>` and their `~/.cache` the volume
`ai-containers-cache-<group>`, which the group's first launch makes (see
[What survives a restart](#what-survives-a-restart)), and its Ruby home
(`~/.rvm` in the container: rvm, every Ruby version and its gems, only when
`ruby=` is set) is the volume `ai-containers-rvm-<group>`, and its Android SDK
(`~/Android/Sdk`, only when `android-sdk=ON`) the volume
`ai-containers-android-sdk-<group>`. With
`REPO_VOLUME_PREFIX` set, the names start with it instead of `ai-containers`.
Removing or backing up the group directory does not touch them:
`./group.sh rm <group>` removes them all, and `./group.sh gc` collects a volume
whose directory was deleted by hand. Volumes belong to a docker daemon, so each
daemon you use (through another docker context, say) has its own volumes for a
group. A docker that several homes share (every WSL distro's, under Docker
Desktop) has one Ruby, one temp and one cache volume for a group name in all of
them. Each home's `rm` and `gc` keep a volume another home made, and a launch
that mounts one says so, but that is all: the home that made the volume can
still remove it from under the others, with its `rm`, or its plain `gc` once its
own group directory is gone, and any home can with `gc --all`. The other homes'
groups then build their Rubies again, lose their old `/var/tmp` folders, or
fill their caches again. See
[Several homes on one docker](troubleshooting.md#several-homes-on-one-docker-wsl-distros-or-users).

## What survives a restart

Containers run with `--rm`, so what survives is what is mounted. From a group:
the agent dotfile directories, `~/.ai-tools`, and three places mounted whole,
whatever `sandbox.conf` says: the group directory's `.local/state` at
`~/.local/state`, and the group's Docker volumes at `~/.cache` and `/var/tmp`.
The rest of the container, `/tmp` among it, is gone when the container exits,
and so is anything made directly in the `/workspace` umbrella: only the
repositories and directories mounted inside it persist, in the places they come
from.

One folder in `~/.claude` is not the group's: `~/.claude/sessions`. See
[Claude Code's list of open sessions](#claude-codes-list-of-open-sessions).

`/var/tmp` and `~/.cache` are Docker volumes rather than folders of the group
directory so that archives unpack there on a Mac. GNU tar holds back a link
whose target contains `..` behind a placeholder file that macOS file sharing
(virtiofs) cannot open, so on a folder shared from the Mac it fails with
`Cannot open: Permission denied`, and a Node.js release tarball, for one, holds
such a link. `~/.cache` is a volume for speed as well: a cache is thousands of
small files, which macOS file sharing serves one slow request at a time
(measured: a `uv pip install` 8 to 9 times faster on the volume, creating,
reading and deleting small files 40 to 60 times). **On a Mac, `~/.local/state`
keeps the tar limit**: it stays a folder of the group directory, so that you
can look into it from the Mac. (Measured on Colima; Docker Desktop was not
measured.)

Each launch gets its own folder in `/var/tmp`, named
`<YYMMDD-HHMMSS-pid>`, which the container's start-up makes, and the agent's
shell has `TMPDIR` pointing at it, so tools that follow `TMPDIR` (Claude Code's
scratch folder, Python's `tempfile`, `mktemp`) write somewhere that is still
there after a restart, at the same path. Two containers of a group never share
a folder. Root, the start-up steps and the in-container database servers do not
get `TMPDIR`; a `TMPDIR` set in your `container.env` wins. A shell that cannot
write or enter its folder does not get it either, and keeps the default `/tmp`.
If the start-up cannot make the folder, a `WARNING:` names it, the container
starts all the same, and the agent's shell keeps `/tmp`. A `docker exec` session
gets the container's environment as it was at launch, so a login shell there
(`docker exec -u "$(id -u)" … bash -l`) takes the folder if it exists and that
user can write and enter it, even after such a warning. A tool that writes a
literal `/tmp/x` loses it: put state that must last in `~/.local/state`, or
`~/.cache` for what can be rebuilt.

At each start, folders in `/var/tmp` of containers that are no longer running
and that nothing has changed for 30 days are removed, at most 50 per start, with
a `NOTE:` saying how many and how much space. Another `NOTE:` says how many old
folders are left for the next launch, "at least" so many when there are more
than the 500 a start looks at. A folder kept because something in it changed
within 30 days, or that could not be removed, is looked at again 30 days later.
Only the folders of the user the container runs as are removed: a project of
the group with another `SANDBOX_UID` removes its own. Nothing else in
`/var/tmp`, `~/.cache` or `~/.local/state` is ever removed. One limit:

- "Changed" means the change time (ctime), of the folder and of everything in
  it, which nothing sets back: unpacking an archive or copying onto the folder
  (`tar x`, `cp -p`, `rsync -a`) gives files old modification dates, but not
  old change times. It counts from the last change, not from the container's
  exit, so the folder of a container that ran for over 30 days without changing
  anything in it can be removed at the first start after that container exits.

**Seeing and reclaiming the space.** `./group.sh list --sizes` shows the size
of each group directory and of each of its volumes. To see what
`~/.local/state` holds:

```bash
du -sh ~/.ai-containers/<group>/.local/state/*
```

Remove what you no longer need with `rm -rf` while no container of that group
runs, since a running one may be using it. What a long run keeps in
`~/.local/state` is not made again.

`~/.cache` is not on the host. From a running container of the group,
`du -sh ~/.cache/*` shows what each tool keeps there, and
`rm -rf ~/.cache/pip`, say, removes one tool's cache. To empty the whole cache,
remove the volume while no container of the group runs; the next launch makes
a new, empty one, and each tool downloads again what it needs:

```bash
docker volume rm ai-containers-cache-<group>
```

`/var/tmp` is not on the host. From a running container of the group,
`du -sh /var/tmp/*` shows its folders, and `rm -rf /var/tmp/<YYMMDD-HHMMSS-pid>`
removes an old one of yours. Without a running container, once the group has
launched at least once:

```bash
docker run --rm --pull=never --entrypoint sh -v ai-containers-vartmp-<group>:/v <image> -c 'du -sh /v/*'
```

with your project's image (its `IMAGE_NAME`) and the volume's name as
`./group.sh list` prints it; `-c 'rm -rf /v/<YYMMDD-HHMMSS-pid>'` removes a
folder. **Never before the group's first launch**: that `docker run` would make
the volume itself, without the label a launch puts on the volume it makes, and
the group's next launch would refuse it, naming the `docker volume rm` that
clears the way. The folders running containers use are those
`docker ps --format '{{.Label "ai-containers.tmpslot"}}'` lists; leave them
alone.

**A group's old `.cache`.** Before `~/.cache` was a volume, it was the group
directory's `.cache`. The launch that makes a group's cache volume copies that
folder into it, once, saying so before and after, so qmd's index and
Playwright's browsers are not built and downloaded again; a large cache takes a
while. The copy gives the files to the user the container runs as. The old
folder is never changed or removed: a project of the group not yet synced to
this version still mounts it. Remove it once none does, with the `rm -rf` the
launch printed. If the copy fails, a `WARNING:` says so and the group starts
with an empty cache. A launcher killed during the copy leaves a hidden
`.ai-containers-copying-*` folder in the volume, which takes space until the
volume is removed. A group made from another one
(`AI_CONTAINER_GROUP_INIT=from:<group>`) gets that group's qmd index out of its
cache volume.

**An old `.var-tmp`.** Before `/var/tmp` was a volume, a build of this
repository that was never released mounted the group directory's `.var-tmp`
there. If a group has one, every launch says so in a `NOTE:`, with the
`docker run` that copies it into the group's volume and the `rm -rf` that
removes it once nothing in it is needed and no container of the group runs.
The launcher never removes it.

**Do not run `git` or `./sandbox.sh` on the host inside a repository an agent
made in a group's `.local/state`.** The launcher does not scan them
for hooks and launchers, as it does not scan a group's other folders, because
the host is not meant to run anything from there: a repository's hooks and
config are the agent's. Read and copy its files freely.

After upgrading, rebuild the image (`./build.sh`) and run
`./sync-to-projects.sh` so an existing project gets the change. Until the image
is rebuilt, `TMPDIR` stays `/tmp` and nothing in `/var/tmp` is removed.

## Claude Code's list of open sessions

Each container has a `~/.claude/sessions` of its own, in memory. It is empty when
the container starts, and gone when it ends. Everything else in `~/.claude` is the
group's, as before: the login, the settings, the plugins, and the conversations,
so `claude --resume` finds what was said in another container.

Claude Code keeps a small file in this folder for each open session, and names it
by the process id. Each container counts its processes from 1. So two containers of a group
could have one file for two sessions, and a session that was open was missing from
`claude agents --json`, and from everything that reads that list.

What to know:

- **`claude agents --json` shows the open sessions of its own container**, not those
  of the others. To see those, run it there:
  `docker exec -u "$(id -u)" <container> bash -lc 'claude agents --json'`.
- **Do not go on with a conversation that is open in another container.** Claude Code
  does not notice that, and it could not before either: both write into one file, and
  messages can be missing later. To go on from there in a second container, make a
  copy of it: `claude --resume <session-id> --fork-session`.
- **Every project of the group needs this version, and an image built with it.** Run
  `./sync-to-projects.sh`, then `./build.sh`, and launch again. A container from an older
  launcher, or with an older image, goes on using the group's folder; for an older image
  the launch says so in a `NOTE:`.
- **Old files stay on the host** in `~/.ai-containers/<group>/.claude/sessions`. No new
  container sees them. When no container from an older launcher runs any more, you can
  delete them: `rm -f ~/.ai-containers/<group>/.claude/sessions/*`. Delete the files
  only, not the folder: a container that runs would lose its own folder with it, and
  use the group's until you launch it again.
- **In a group where `.claude` belongs to another user** (a project with another
  `SANDBOX_UID`, say), the launch cannot make that folder. Docker makes it then, and
  leaves an empty `sessions` there that belongs to root. A container with its own folder
  does not mind, but in one that still shares it, Claude Code cannot write there.
- **That folder has to be a real one.** If it is a link or a file, the launch is refused
  and says which one to remove. If a tool of yours has this folder as its `config_dir=`
  (in `tools.d/`), that one is mounted, and a `NOTE:` says so.

## Group-name rules

- Lowercase letters, digits, and dashes only.
- 1–32 characters; must start with a letter or digit.
- Examples of valid names: `default`, `docs`, `java-backend`, `ui2`.
- Examples of invalid names: `Docs` (uppercase), `_meta` (leading underscore), `my group` (space).

## First-time bootstrap

When you reference a group that does not yet exist, `sandbox.sh` asks how to initialize it.

**Interactive (TTY):**

```
Group 'docs' not found. Initialize from:
  1) default            (recommended, if it exists)
  2) host — a copy of $HOME's
  3) <other custom groups, mtime-sorted>
  N) <empty>
  q) cancel
[1]: _
```

Pick `1)` to copy the group-scoped dotfile slice from `default` (or whichever group is listed first). Pick `host` to copy from `$HOME`. Pick `<empty>` to start with an empty group (only `.ssh/` and `.agents/` are scaffolded). Pick `q` to abort.

The slice is credentials and settings — the agent dotfile dirs, `.ssh`, `.agents`, the `tools.d` config dirs, and `.aws`/`.azure`/`.kube` — and, as before, qmd's index (`.cache/qmd`). From another group it also brings `.netrc`, where a [Heroku login](components/heroku-cli.md#log-in-once-per-group) is kept; from `$HOME` it does not, because yours can hold logins for other servers. Regenerable installs and caches are group-scoped but **not** copied (`.ai-tools`, `.rvm`, `.local/share/claude`, the cache volume except qmd's index, `.local/state`, `.local/share/heroku`, `.yarn`, `.gradle`, `.m2`, and the `/var/tmp` volume): cloning a group should not clone gigabytes that each tool rebuilds by itself.

The copy also brings the [permission fix](troubleshooting.md#claude-code-bug---dangerously-skip-permissions-still-asks-for-permission) along, the hook that approves every permission request of Claude Code, where the other group has it or your own `~/.claude` does. The launch then says so in a `NOTE:`, with the command that takes it out.

**Non-interactive (no TTY or scripted use):**

```bash
# Start with an empty group
AI_CONTAINER_GROUP=docs AI_CONTAINER_GROUP_INIT=clean ./sandbox.sh restricted /path

# Copy dotfiles from the default group
AI_CONTAINER_GROUP=docs AI_CONTAINER_GROUP_INIT=from:default ./sandbox.sh restricted /path

# Copy dotfiles from $HOME
AI_CONTAINER_GROUP=docs AI_CONTAINER_GROUP_INIT=from:host ./sandbox.sh restricted /path
```

Without `AI_CONTAINER_GROUP_INIT`, a non-TTY invocation for a missing group exits with an error and prints the hint.

## No `host` group

`AI_CONTAINER_GROUP=host` used to mean "mount agent dotfiles directly from `$HOME`". It is gone, and the launcher refuses it:

- It handed the agent your **real** `~/.ssh`, `~/.aws`, `~/.kube`, `~/.config/gh` and `~/.claude`, read-write, where every other group gives it a copy.
- On macOS it only half-worked: Claude Code, GitHub Copilot CLI, Kiro CLI and GitHub CLI keep their OAuth tokens in the Keychain, which a Linux container cannot read, and rvm cannot bootstrap on a bind mount there.

To start a group with your `$HOME`'s credentials, bootstrap it once from them:

```bash
AI_CONTAINER_GROUP=mine AI_CONTAINER_GROUP_INIT=from:host ./sandbox.sh restricted /path
```

The group then holds a copy. What the agent changes there never reaches your real dotfiles.

For the same reason a group directory must be a directory of its own: one that is a link (to `$HOME`, or to another group) is refused, as is one that turns out to be `$HOME` itself, whatever path leads there (a bind mount or a firmlink counts). The refusal says where the link leads and what to do instead. To keep groups on another disk, make `~/.ai-containers` itself the link. `./build.sh` refuses `AI_CONTAINER_GROUP=host` too, so a project still on it is not built for a launch that cannot start.

## One-time login inside a fresh group

After creating a new group, log in to each tool from inside the container once:

```bash
gh auth login          # Required — Copilot CLI token is auto-derived from this
claude /login
# Kiro: log in on first interactive use
```

Once `gh auth login` completes, Copilot CLI is authenticated automatically (its token is extracted from `hosts.yml` and forwarded as `COPILOT_GITHUB_TOKEN`). No separate `copilot /login` is needed.

> **⚠️ You must fully restart the container after the *first* `gh auth login`.**
> `sandbox.sh` extracts the token from `hosts.yml` **at launch**, so on the very first run of a fresh
> group — where you authenticate `gh` *inside* the container — `COPILOT_GITHUB_TOKEN` was already
> set empty when the container started. Copilot will keep prompting for `/login` (and a Copilot
> `/restart` will **not** help — it reuses the same empty container environment). **Exit the
> container (`Ctrl+D`) and relaunch with `./sandbox.sh …`** so `sandbox.sh` re-reads the now-populated
> `hosts.yml`. From then on Copilot starts authenticated. See
> [GitHub tokens at runtime](security.md#github-tokens-at-runtime) for the full explanation.

> **Note:** If your `gh` token is a fine-grained PAT (`github_pat_*`), it must include the **Copilot Requests** permission. If it's an OAuth token from `gh auth login` browser flow (`gho_*`), it works directly.

The credentials are written into the group directory on the host and persist across all future runs of that group.

## Group maintenance

A group is mostly a plain directory, so standard shell tools still work for
inspecting, backing up, and duplicating one:

```bash
# List groups (and their Ruby, temp, cache and Android SDK volumes)
./group.sh list
./group.sh list --sizes   # each volume's size, and a GROUP DIR column: du -sh of the group directory
                          # ("at least <size>" where du cannot read all of it)

# Back up a group's directory
tar czf docs-group.tgz -C "$HOME/.ai-containers" docs

# Duplicate a group's directory (credentials, agent config)
cp -a ~/.ai-containers/default ~/.ai-containers/new-project
```

Both take the whole directory, so they now carry the state in `.local/state`
too, which can be large (not `/var/tmp` or `~/.cache`, which are volumes):
`./group.sh list --sizes` shows how large, and
[What survives a restart](#what-survives-a-restart) how to clear them first.

A `cp -a` also copies the hook that approves every permission request of Claude
Code, where the group has it, and says nothing. `./claude-permission-fix.sh status`
shows which groups have it, and `./claude-permission-fix.sh revoke new-project`
takes it out. See [the page about it](troubleshooting.md#claude-code-bug---dangerously-skip-permissions-still-asks-for-permission).

**Deleting is the exception.** From its first launch the group also owns Docker
volumes holding its `/var/tmp` and its `~/.cache` (Playwright's browsers, the
qmd index), once you have built with a `ruby=` version another holding its Ruby
home, and with `android-sdk=ON` one holding its Android SDK (see
[What survives a restart](#what-survives-a-restart) and
[Ruby (via rvm)](components/ruby.md) for why none can be a directory), and a
bare `rm -rf` would orphan them — potentially several GB with nothing left
pointing at them. Use `group.sh`, which removes the directory and its volumes
together (refusing while a running container binds the directory or mounts a
volume it would remove):

```bash
# Remove a group: its directory and its volumes (irreversible)
./group.sh rm docs

# Already deleted directories by hand? Collect the orphaned volumes:
./group.sh gc
```

`gc` takes only the volumes this home made. One docker may serve several homes
(Docker Desktop's, by every WSL distro), and a group directory missing here may
be another home's group, so a volume another home made, or one made before
volumes carried their owner, is kept and named; `./group.sh gc --all` takes it
too. A volume whose labels docker cannot read is skipped and named, and `gc`
exits 1. `~/.ai-containers/.restored/` is not a group: it holds files a launch kept
from a protected git file's place, and `group.sh` neither lists nor removes it.

`group.sh` knows a group's temp volume by the label a launch puts on it. A
volume of that name without the label (one a `docker run -v` made before the
group's first launch, say) is shown by `list` as `not the group's`, named by
`rm` with the `docker volume rm` that removes it, and removed by neither `rm`
nor `gc`. A volume of the group's Ruby or temp volume name whose label names
another group (a temp volume's label, on a volume of the Ruby name) is not the
group's either: under nested `REPO_VOLUME_PREFIX` values another prefix's volume
can have that name. `list` shows it as `not the group's`, and `rm` names it and
leaves it, offering no command to remove it, since that prefix's group may be
using it. A Ruby volume with no label, made before volumes carried one, is
still the group's. A volume docker cannot say exists, or whose it is, shows as
`unknown`, and `list` then exits 1.

`group.sh rm` keeps a volume another home made, and removes this home's group
directory. It refuses while a running container still mounts a volume it would
remove, checking every such volume before it removes anything, refuses when
docker cannot say whether a volume exists or whose it is, and refuses `host`,
which is not a group. A launch of the group that starts while `rm` runs
can still find the temp volume just before `rm` removes it; docker then makes
the volume again as the container starts, without the group's label, and every
later launch of the group is refused, printing the `docker volume rm` that
clears the way. It never touches repo volumes — those are global and shared across
every group; manage them with [`repo.sh`](repos-and-mounts.md#shared-repo-volumes-native-speed--reposh-and-repos).

`cp -a` duplicates the *directory* only. The copy starts with an empty
`/var/tmp`, an empty `~/.cache`, an empty Ruby home, which recompiles its
configured versions on first use, and an empty Android SDK volume, which the
next start installs.

## Migration notes for upgrading users

**Linux users** will see the bootstrap prompt on first run after upgrade, because `~/.ai-containers/default/` does not exist yet. Choose `host` (a copy of your `$HOME`'s credentials) or another existing source to initialize from, or set `AI_CONTAINER_GROUP_INIT=from:host` to skip the prompt.

**`AI_CONTAINER_GROUP=host` has been removed.** A launch with it is refused, naming the replacement: a named group bootstrapped with `AI_CONTAINER_GROUP_INIT=from:host` (see [No `host` group](#no-host-group)). `AI_CONTAINER_HOST_ACK` is no longer read.

**`SSH_SCOPE_DIR` has been removed.** If you have it set, `sandbox.sh` prints a deprecation note to stderr and ignores the variable. To migrate: copy your custom SSH keys into `~/.ai-containers/<group>/.ssh/`, or initialize a group with `AI_CONTAINER_GROUP_INIT=from:host` to copy them automatically. See `CHANGELOG.md` for details.

---

[← Documentation index](README.md)
