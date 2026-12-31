# Repositories, volumes and mounts

## Which way to take

There are several ways to give a container a repository. They differ in who can write to it at the same time, and in where the work is afterwards:

| Way | Take it when | Where the work is |
|---|---|---|
| A host folder: the working directory, `SPECS_PATH`, `EXTRA_MOUNTS` | One container at a time writes in it, and you want to see each change at once. | In your own folder. |
| The same with `:ro` | The agent only reads it. Any number of containers can do that at the same time. | There is none: nothing is changed. |
| [Container copies](container-copies.md): `SANDBOX_COPIES`, or `:copy` on an `EXTRA_MOUNTS` or a `REPOS` entry | Several containers write in the same repository at the same time, also containers of one project. | In a copy of its own for each container: a folder on your machine for a host folder, a Docker volume for a repo volume. It reaches your own folder by commit, push and pull. |
| A repo volume, `REPOS="app:rw"` or `@app` | The repository is large, you are on macOS, and one container at a time writes in it. | Inside Docker, where your editor cannot open it. It gets out by commit and push. |
| A repo volume with `:rwcopy` | The same, but containers of **different** projects write in it at the same time. Two containers of one project get the same copy. | Inside Docker, one copy for each launch directory. |

On Linux, a host folder is as fast as a volume, so the first three ways are normally all you need. A repo volume that several containers write to gets container copies too: [Repositories in Docker volumes](container-copies.md#repositories-in-docker-volumes).

## Mounting additional repositories

Set `EXTRA_MOUNTS` to a space-separated list of host paths. Append `:ro` or `:rw` to control per-directory access. The default is read-write. **Paths with spaces are not supported** (the variable is split on whitespace). A path may hold a `:`: only a trailing `:ro` or `:rw` (or another option list docker's `-v` takes, such as `:ro,z`) is read as the mode, and a path holding a `:` takes only `:ro` or `:rw`. A path whose name is not valid UTF-8 refuses the launch, naming it, because docker would mount a directory of another name.

```bash
# backend is the primary workspace; ui is read-write, reference-docs is read-only
EXTRA_MOUNTS="/path/to/myproject-ui /path/to/reference-docs:ro" \
bash ./sandbox.sh restricted /path/to/myproject-backend
```

Each path is mounted at `/workspace/<basename>` inside the container.

With [container copies](container-copies.md) switched on, these folders stay shared between all containers. `:copy` after a path (`~/dev/myproject-ui:copy`) gives each container a copy of its own of that one. It cannot be combined with another option. While copies are off, the folder is mounted read-write, and the launch says that the mark has no effect. A folder whose own name ends in `:copy` needs its mode behind it: `~/dev/x:copy:rw`.

A long list is easier to read one entry per line. In `sandbox.local.env`, where the lists belong, a double-quoted value may span lines; blank lines and `#` comment lines inside it are skipped, and the entries are joined with single spaces, so the result is exactly the one-line form. The same works for `REPOS` and every other list.

```bash
EXTRA_MOUNTS="
  # reference code, read-only
  ~/dev/reference-docs:ro
  ~/dev/shared-lib:ro
  # edited here
  ~/dev/myproject-ui
"
```

The value opens only when the opening quote stands alone (`EXTRA_MOUNTS="` and nothing after it), and it ends at the first line that ends with `"`. A line inside that looks like an assignment (`REPOS=...`) is read as part of the value, with a warning: it usually means the closing quote is missing. A value that is never closed is ignored with a warning, and so is everything after it in the file.

`project-init.sh` writes `EXTRA_MOUNTS` this way whenever you give it two or more mounts. To convert the projects you already have, run `./multiline-env.sh` from this repository (`--dry-run` shows the change first). It rewrites the one-line `EXTRA_MOUNTS`, `REPOS` and `PREVIEW_PORTS` in each registered project's `sandbox.local.env`, keeps every other line, and backs the old file up as `sandbox.local.env.pre-multiline`. It skips a project whose `.ai-containers/` copy of the engine is too old to read the new layout, so run `./sync-to-projects.sh` first. It never touches `sandbox.env`: that file is shared, and a teammate on an older engine would read a multi-line list as a bare `"`.

**Not the whole `/tmp`.** A launch refuses to give a container `/tmp`, or the folder that `TMPDIR` names, to write to, and also a folder that holds one of them: programs on your computer keep files there that they use again. Name the folder in it that the container needs, or use `/tmp:ro`.

> **macOS performance note.** `EXTRA_MOUNTS` (and a host-path positional argument) are host **bind mounts**. On macOS, Docker runs inside a Linux VM and host directories are shared over a virtualized filesystem (virtiofs), which adds a large per-syscall penalty — metadata operations can be ~30–50× slower than native in-VM storage. For small or occasionally-read directories this is fine. For **large repositories that agents scan heavily** (reading thousands of files), use **repo volumes** instead — see the next section. On Linux the bind-mount penalty does not apply.

## Shared repo volumes (native speed) — `repo.sh` and `REPOS`

For big repositories that AI agents inspect repeatedly, host bind mounts are slow on macOS (see the note above). A **repo volume** is a Docker named volume living *inside* the Docker/Colima VM, so containers read it at native in-VM speed. You seed it **once** and then attach it to any number of containers — there is no re-clone or re-copy on each start.

Repo volumes are **global**: there is **one volume per repo name**, shared by containers in *any* project/image and *any* container group (they hold code, not credentials), and tracked in a registry at `~/.ai-containers/repos.conf`. The volume name is image-independent (`ai-containers-repo-<name>`), so you register a repo **once** and attach it to as many containers as you like — across different projects too — with no `IMAGE_NAME` juggling. The physical bytes live in the VM at `/var/lib/docker/volumes/ai-containers-repo-<name>/`, not on the host filesystem. (Set `REPO_VOLUME_PREFIX` to restore the legacy per-image scoping if you ever need it.)

## `repo.sh` — manage repo volumes

```bash
# Seed a repo volume ONCE, from an existing local checkout (fast, no network):
./repo.sh add cluster ~/dev/docs/cluster
# …or by cloning from the remote (authenticates with your host ~/.ssh):
./repo.sh add cluster ssh://git@example.org/team/cluster.git

./repo.sh sync cluster        # refresh ONE repo from its source (git pull, or re-copy a path source)
./repo.sh sync --all          # refresh EVERY registered repo — the usual start-of-day refresh
./repo.sh reset cluster       # clean slate: primary branch at the remote tip, other branches dropped
./repo.sh list                # show repos (add --sizes for on-disk size; --copies for :rwcopy working copies)
./repo.sh rm cluster          # remove the volume + any working copies + registry entry
./repo.sh gc                  # prune :rwcopy working copies (--repo <name>, --unused, --all, --yes)
./repo.sh reindex             # rebuild the registry from volume labels (recover a lost/stale repos.conf)
```

> **Docker volumes are the source of truth; the registry is a cache.** Each base volume is labeled with its repo name, type, and source, and each `:rwcopy` working copy with its parent repo and originating launch directory. `list`, `list --copies`, and `gc` read those labels directly from Docker, so what you see reflects the volumes that actually exist (a registry entry whose volume is gone shows as `MISSING`). The registry at `~/.ai-containers/repos.conf` remains authoritative only for two things labels can't cover: **Linux `bind`-backend repos** (which have no volume to label) and the **mutable last-synced timestamp** (Docker labels are immutable after creation). If the registry is ever lost or out of sync, `./repo.sh reindex` rebuilds it from the volume labels.

> **Managing `:rwcopy` working copies.** `./repo.sh list --copies` shows every working-copy volume with its parent repo, the home that made it (this one, another home sharing the docker daemon, such as another WSL distro or user, or unlabelled for a copy made before the label), the launch directory it was seeded for, whether a running container currently has it mounted, and (with `--sizes`) its on-disk size. `./repo.sh gc` removes them: all of this home's by default (another home's, and an unlabelled one made before copies were labelled, which may be another's, only with `--all`), or `--repo <name>` to scope to one repo, `--unused` to keep any currently mounted by a running container, and `--yes` to skip the confirmation. Working copies can hold uncommitted work, so `gc` confirms before deleting. A copy docker will not remove, because a container uses it, a stopped one too, is named, the rest are removed, and `gc` exits non-zero.

**`sync --all` is the one to remember.** A repo volume does not track its source — it holds whatever was there when you seeded or last synced it (see *Repo volumes shadow the host* below). `./repo.sh sync --all` brings every registered repo up to date in one command: `git pull` for git sources, an `rsync -a --delete` mirror for path sources. Run it when you sit down to work, or after pulling on the host, rather than syncing repos one at a time. It leaves existing `:rwcopy` working copies alone, because they may hold uncommitted work — see the note below on refreshing those. A repo it cannot sync (it refuses rather than lose work, below) is named and skipped, the rest are still synced, and the run ends with the list of those it skipped and a non-zero exit; `reset --all` does the same.

`reset` is the "start clean" button, and it is a *full* reset rather than a tidy-up of wherever you happen to be standing. For a git source it clones the source afresh, takes the remote's **primary branch**, makes the volume a checkout of that branch at the remote's tip, discards uncommitted changes and untracked/ignored files (`clean -ffdx`, so build output and `node_modules` go too), and **deletes every other local branch**. For a path source it re-mirrors from the host source, rewriting every file. Either way it removes this home's `:rwcopy` working copies, each listed before the question; another home's, and one made before owner labels, are kept. Reset every registered repo at once with `./repo.sh reset --all`. (The Linux `bind` backend is left untouched — its "volume" is your live host checkout — and `reset` just prints how to clean it yourself.)

**The primary branch is asked for, never assumed.** It comes from the remote's own `HEAD`, read from a fresh clone of the recorded URL (so a default branch renamed since you cloned is picked up), falling back to `origin/main`, then `origin/master`. A remote that names none of these leaves the repo untouched, its working copies included, with the reason in the summary, and the run exits non-zero: guessing would invent the target of a destructive command. Nothing hardcodes `main`: a repo whose default is `master`, `trunk`, or `develop` lands on its own default.

**It tells you what it will delete before it deletes it.** Every run — including `--yes` — prints the branch it will switch to — with any commits of its own that are on no remote, since it is moved to the remote's tip — and each local branch it will drop, marking those carrying commits that are on **no remote**, and the stash and any tag the remote does not have — a tag can hold the only reference to a commit — and every other ref (git notes, `refs/wip/*`, `refs/original/*`, a linked worktree's own `refs/worktree/*`) and each linked worktree's detached HEAD, with their commits on no remote (a ref that names no commit counts as unknown). Not listed, by `reset` and `sync` alike: remote-tracking refs (`refs/remotes/*`), since the fresh clone brings origin's as origin has them now, so another remote's, and a branch origin deleted since the volume was last synced, go, with any commit only they held; and commits only the reflog or `ORIG_HEAD` holds (one a `git reset --hard` undid, a deleted branch's). It also lists each `:rwcopy` working copy: this home's are removed, and counted at risk, since `reset` does not look inside them; another home's, and one made before owner labels, are kept, as `gc` keeps them (`./repo.sh gc --repo <name> --all` removes them):

```
About to RESET the following repo(s) to a clean state:
  - app: switches to 'main'
      MOVE main to the remote's tip — 1 commit(s) not on any remote  <-- unpushed work
      DELETE feat/parser — 3 commit(s) not on any remote  <-- unpushed work
      DELETE fix/typo — pushed
      DROP the stash (1 entr(y/ies))  <-- not kept by reset
      DROP tag v0.9-rc — not on the remote (the commit it marks is kept by the remote, on a branch or tag)
      REPLACE tag v1.0 with the remote's, which marks another commit (this one's commit is kept by the remote)
      DROP refs/notes/commits — 1 commit(s) not on any remote  <-- unpushed work
      REMOVE working copy ai-containers-repo-app--wc-.ai-containers_32964426 (launched from /home/me/proj/.ai-containers) — not inspected  <-- may hold uncommitted work

WARNING: 5 item(s) above (branches, a stash, tags, refs, repositories, working copies) hold work that is on no remote.
         Resetting discards it. Push it first if you want it.
```

A summary whose inspection was cut short (the helper killed, out of memory say) says so in an `INSPECTION CUT SHORT` line, counted at risk: whatever it had not listed yet is unknown, not absent.

It is **destructive and cannot be undone**, so it prompts for confirmation unless you pass `--yes`. The counts are measured *after* the fetch, so "not on any remote" reflects what the remote has now, not what this volume last saw.

Afterwards it says what it did, one line per branch:

```
Resetting volume "ai-containers-repo-app" to a clean checkout on "master" ...
  removed branch throwaway
  now on master at 3500160
  OK: app reset to a clean state.
```

**Reset needs the remote.** No network, no credentials, or a remote that has gone away leaves the repo **untouched**, its working copies included, with the reason in the summary (`STALE`), and the run exits non-zero. Each run clones the source afresh rather than trusting the volume's own `.git`, which an agent with the repo mounted `:rw` could have rigged; so it takes as long as a clone, and it refuses while a running container mounts the volume read-write. It replaces the volume's whole `.git`, so stashes, tags that are on no remote, commits made on a detached HEAD, the submodule repositories in `.git/modules`, git notes and the repo's own config go with the branches, and there is no reflog to undo it from. The summary before the question lists each of them that holds work on no remote.

`reset` differs from `sync` in what it protects: `sync` fast-forwards the checked-out branch and keeps your untracked files and your other branches, and **refuses** rather than pull around anything it could lose — uncommitted or staged changes, a branch with commits on no remote branch or tag, a branch that has diverged, an untracked or ignored file in anything the fast-forward would replace — where the remote now tracks a path, or inside a directory or submodule the remote turns into a file (`git pull` overwrites an ignored one and deletes what a submodule's directory holds; `sync` refuses) — a submodule's path that is a link or a file, an unfinished merge's unmerged entries, a stash, git notes, a linked worktree, a submodule's repository left in `.git/modules` (after `git submodule deinit`), or a tag that is on no remote; `reset` keeps nothing.

`add` refuses to overwrite an existing repo — use `sync` to refresh or `rm` first — and a source holding `|` or a line break, which the registry cannot hold. A first clone that fails (no network, a wrong key) removes the volume it was made for, so running `add` again simply tries again. `rm` names any volume docker would not remove (a container, a stopped one too, still uses it) and keeps the registry entry while the base volume is there. Authentication for `git-url` sources uses your **host `~/.ssh`** (mounted read-only into a short-lived seeding container); local-path sources need no credentials.

> **Seeding does not require the sandbox image.** `repo.sh` does the copy/clone/rsync work in a small dedicated helper image (`ai-containers-seed`, ~40 MB: Alpine + `git`, `openssh-client`, `rsync`, `bash`), built automatically from `Dockerfile.seed` the first time you run `repo.sh add`/`sync`. This means you can seed repo volumes **before** ever running `./build.sh` — you don't need the (large, slow) sandbox image just to populate a volume. The seed image name is **fixed and project-independent**: it is deliberately not derived from `IMAGE_NAME`, so it is built once and reused by every project rather than producing one near-identical copy per project image. Set `REPO_SEED_IMAGE` to reuse a different existing image that already has these tools (for example `REPO_SEED_IMAGE="$IMAGE_NAME"` once the sandbox image is built); if `REPO_SEED_IMAGE` names an image that is not present, `repo.sh` errors instead of building. The seed helper runs as a plain `docker run` (not through `entrypoint.sh`), so the deny-by-default firewall does not apply to it — the `git clone`/`pull` has normal network access.

> **⚠️ Seed and run as the same user identity.** Repo-volume contents are `chown`ed to a numeric **UID/GID** when seeded/synced, and Linux permissions are enforced by those numbers. `repo.sh` and `sandbox.sh` resolve the identity the **same** way: `SANDBOX_UID`/`SANDBOX_GID` if set, otherwise your host `id -u`/`id -g`. So:
> - Using the **defaults** (no overrides), seeding and running both use your host identity — ownership always matches, nothing to do.
> - If you **override** `SANDBOX_UID`/`SANDBOX_GID`, you must export the **same** values for **both** `repo.sh` (at `add`/`sync` time) and `sandbox.sh` (at run time). Overriding one but not the other — or seeding as one user and running the container as another — leaves the mounted repo owned by the wrong UID, and the in-container agent gets permission errors.
> - This applies to the **named-volume** backend (notably macOS). The Linux `bind` backend mounts your host path directly with no `chown`, so it is unaffected.

## `REPOS` — attach repo volumes at run time

Set `REPOS` to a space-separated list of **registered** repo names, each mounted at `/workspace/<name>`. Append `:ro` (default), `:rw`, `:copy`, or `:rwcopy`:

```bash
# cluster + two libs read-only (shared), app writable
REPOS="cluster:ro lib-a:ro lib-b:ro app:rw" ./sandbox.sh restricted /path/to/primary
```

- **`:ro`** — shared, read-only. Many containers can mount the *same* volume simultaneously from a single on-disk copy. `GIT_OPTIONAL_LOCKS=0` is set so read-only git operations (`log`/`blame`/`status`) don't try to write to `.git`. This is the right choice for reference repos you only inspect.
- **`:rw`** — the shared base volume, mounted **writable directly** (no copy, no extra disk). Intended for a **single writer** at a time — the repo you're actively editing in one container. Two containers writing the *same* repo `:rw` concurrently can wedge git state (lock-file contention, lost edits); the underlying volume/filesystem is not damaged and the state is recoverable (`git reset`, or `repo.sh sync`/`rm`+`add`), but for genuine concurrent writers use `:copy` or `:rwcopy`.
- **`:copy`** — with [container copies](container-copies.md#repositories-in-docker-volumes) switched on, a copy of its own for **each container**, in a Docker volume, which the next container gets only when nothing in it is unfinished. While copies are off it is attached `:rw`, and the launch says so. On Linux, where `auto` binds a host folder, the copy is a folder.
- **`:rwcopy`** — an **isolated** per-workspace writable working copy, seeded once by a fast local copy from the shared base (no re-clone), keyed by the launch directory so the same project reuses its copy across runs. Each `:rwcopy` is a full copy (~repo size), so it costs disk; use it only when you need two containers writing the *same* repo at once. Two containers of one project share the launch directory, so they share this copy too; for them, use `:copy`. Volume backend only.

If a `REPOS` entry is not registered (or its volume is missing), `sandbox.sh` aborts **before** starting the container with a clear hint. A name appearing in **both** `EXTRA_MOUNTS` and `REPOS` is an error, since both mount under `/workspace/<name>`.

> **Repo volumes shadow the host.** A repo volume is *not* synced with any host directory — its contents live only in the VM volume (and persist across runs until you `repo.sh rm` it). Commit and push from inside the container to get work out. This is the intended trade-off for native speed: you give up live host-side editing for the repos you put in volumes.

> **`sync` and `:rwcopy` working copies.** `repo.sh sync` refreshes the shared base volume but does **not** touch existing `:rwcopy` working copies (they may contain uncommitted work). List them with `./repo.sh list --copies` and remove the ones you no longer need with `./repo.sh gc` (e.g. `./repo.sh gc --repo <name>`) so they re-seed from the refreshed base on the next run. For path-sourced repos, `sync` uses `rsync -a --delete` (an exact mirror, by size and time) when `rsync` is in the image, falling back to `cp -a` (adds/updates only) otherwise, and `reset` rewrites every file (`--ignore-times`), so an edit that kept a file's size and time is undone too; git-sourced repos use `git pull`. The copies that sets of [container copies](container-copies.md#repositories-in-docker-volumes) hold are no concern of `repo.sh` either: `rm`, `reset` and `gc` name them, with their set and their project, and leave them; `./copies.sh rm` removes them. While a launch makes such a copy, `sync`, `reset` and `rm` of that repo stop with a message, and so does a launch while one of these writes to the volume. A `:rw` attachment of a volume-backed repo is the base volume itself, which `sync` updates: `sync` and `reset` refuse a volume a running container mounts read-write, and one docker cannot say about.

## Cross-platform backend (`REPO_BACKEND`)

The bind-mount penalty only exists on macOS — on Linux, host bind mounts are already native speed. So `REPOS` picks a backend per platform, controlled by `REPO_BACKEND` (default `auto`). **The backend is decided when you run `repo.sh add` and stored in the registry** — changing `REPO_BACKEND` later does not affect already-added repos (remove and re-add to change):

| `REPO_BACKEND` | `path` source | `git` source |
|----------------|---------------|--------------|
| `auto` (default) | **macOS:** named volume. **Linux:** direct host bind mount (no volume, no copy). | named volume (both platforms) |
| `volume` | named volume (both platforms) | named volume |
| `bind` | direct host bind mount | falls back to named volume (no local path to bind) |

This means **one `REPOS="cluster:ro app:rw"` line works on both platforms** — you get native-speed volumes on macOS and zero-copy bind mounts on Linux without maintaining separate launch scripts. On Linux, `repo.sh add <name> <path>` simply records the name→path mapping in the registry (no volume is seeded); `repo.sh sync` is a no-op for those (the bind mount is always live).

> **One behavioural difference with `auto`/`bind`:** `:rw` on a bind-mounted repo writes **live** to the host source (changes are visible on the host immediately), whereas `:rw` on a volume-backed repo writes to the shared base **inside the VM** (not visible on the host). `:ro` behaves identically either way, and `:rwcopy` (volume backend) is always an isolated in-VM copy. Set `REPO_BACKEND=volume` if you want byte-identical behaviour on every platform.

## Mounting an Obsidian vault

Set `VAULT_PATH` to a host directory — your **personal** knowledge base — to mount it at `/workspace/vault` (read-write). It is also re-exported as `VAULT_PATH=/workspace/vault` inside the container so agent skills/workflows that consume the variable resolve to the in-container mount point. When the vault is the working directory, it is not mounted a second time: `VAULT_PATH` points at the working directory (`/workspace/<folder>`), as `SPECS_PATH` and `DOCS_PATH` do.

An Obsidian vault is the typical source, but `VAULT_PATH` is useful even without Obsidian — it works as a vault for any markdown corpus. A common pattern is imported Jira documents under `$VAULT_PATH/jira-products`: Jira tickets exported as markdown together with their images, attachments, comments, and linked tickets. Several in-container workflows read this tree heavily, so pointing `VAULT_PATH` at such a directory is valuable on its own.

```bash
VAULT_PATH=/path/to/obsidian-vault \
./sandbox.sh restricted /path/to/repo
```

**Its `.obsidian` folder is read-only in the container.** Obsidian runs the community plugins in `.obsidian/plugins/` that `.obsidian/community-plugins.json` lists, with your rights and outside any sandbox, and reads their settings beside them. An agent that could write there could make Obsidian run its code on your machine the next time it opens the vault. So the launcher mounts `.obsidian` again read-only, wherever a writable mount shows the vault, and makes an empty one first if the vault has none. Notes, attachments and every other folder stay writable.

- **To let the agent write plugins or scripts for Obsidian**, launch with the vault as the working directory (`./sandbox.sh restricted /path/to/obsidian-vault`, or `@<repo>` for a repo registered as a bind of that folder, not a volume copy). Then `.obsidian` stays writable, and `VAULT_PATH` points at the working directory instead of a second mount.
- **A `.obsidian` that is a link** refuses the launch, unless the vault is the working directory: Obsidian runs what it leads to, and the launcher cannot keep that read-only. Make it a folder of the vault (copy what it leads to into it), or mount the vault read-only through `EXTRA_MOUNTS` instead of `VAULT_PATH`, keeping the vault, and where the link leads, out of every writable mount. A link that shares settings between vaults is the usual case.
- **A `.obsidian` that is not a folder, or one you cannot list,** cannot be kept read-only, so the whole vault is mounted read-only, with a `WARNING:`. The launch is refused if another writable mount still shows the vault.
- **A link inside `.obsidian`** that leads somewhere the agent can write is named in a `WARNING:` at launch, not blocked: replace it with what it names.
- **Each plugin is named once.** Read-only keeps what is there, and an agent that could write `.obsidian` (before this protection, or in a launch with the vault as the working directory) could have added a plugin. So a launch names, in a `NOTE:`, each folder in `.obsidian/plugins/` and each plugin `community-plugins.json` turns on that no launch has named before, fifty of each at a time. A folder removed and put back counts as new. If you did not install them all yourself, check them on the host with the commands it prints **before** you next open the vault in Obsidian: opening it runs them. Obsidian loads each enabled plugin from whichever folder's `manifest.json` has its id, so a folder you do not recognise matters even if its name looks familiar. A name that is not plain letters, digits, `.`, `_` or `-` is printed as the bytes it is. A `community-plugins.json` that cannot be read (a link, or over 64 KiB), one that holds more than a list of names, and a `plugins` folder that is a link are said at every launch until fixed.
- **Not covered:** plugins that run code written in your notes (Dataview's `dataviewjs` blocks, Templater's templates and user scripts, CustomJS), some of it when Obsidian starts; a config folder renamed in Obsidian's settings; an Obsidian vault mounted without `VAULT_PATH` set; what a folder link inside `.obsidian` leads to, such as a plugin's development checkout linked into `plugins/`; a plugin whose code or settings an agent changed in place, which keeps its id and folder; an id turned on again after a launch named it, with its folder left in place.
- **`git pull` inside the container** fails part-way when it changes files under `.obsidian`: a checkout leaves `.obsidian/workspace.json` stale, a fast-forward writes the other files first. Pull on the host, while no container has the vault open ([why](security.md#git-on-your-machine-while-a-container-runs)), and keep `.obsidian/workspace*.json` out of git (`.gitignore`), since Obsidian rewrites it all the time.

**On a Windows drive the vault is read-only.** From WSL, a vault under `/mnt/<drive>` (or on an SMB share) is mounted read-only, with a `WARNING:`. There Windows reaches every name by other names too (`.GIT` for `.git`, and an 8.3 short name, such as `AI-CON~1` for `.ai-containers`), so nothing the launcher mounts over `.git` or `.obsidian` keeps them from the agent. For a vault the agent can write, keep it on WSL's own filesystem (`~/notes`). `SPECS_PATH` behaves the same. A launch whose other writable mounts reach such a vault (an `EXTRA_MOUNTS` entry holding it, say) is refused, naming that mount: no `.obsidian` there could be kept read-only.

When any markdown corpus (`VAULT_PATH`, `SPECS_PATH`, `DOCS_PATH`, or `ARCHITECTURE_REPO_PATH`) is mounted, set `qmd=ON` in `sandbox.conf` and rebuild — `sandbox.sh` prints one startup warning naming the mounted corpora if qmd was not baked into the image. `qmd` is the on-device markdown search engine [@tobilu/qmd](https://github.com/tobi/qmd), installed globally via npm.

## Mounting a docs repository (read-only by default)

Set `DOCS_PATH` to a host product-documentation repo (e.g. `dynatrace-docs`) to mount it **read-only** at `/workspace/docs`. It is re-exported as `DOCS_PATH=/workspace/docs` inside the container, so grounding workflows — creating an idea, creating or updating a Value Increment, writing Release Notes — resolve existing documentation at a stable path without being able to modify it.

```bash
DOCS_PATH=/path/to/docs \
./sandbox.sh restricted /path/to/repo
```

Export `DOCS_PATH` in your host shell profile to make it the default for every container, exactly as with `VAULT_PATH` / `SPECS_PATH`.

`DOCS_PATH` accepts a small grammar: `@<name>` mounts a registered repo volume at `/workspace/<name>` (fast on macOS; see [Shared repo volumes](#shared-repo-volumes-native-speed--reposh-and-repos)), and a trailing `:ro`/`:rw` sets the mount mode (default `:ro`). To **edit** the docs, either mount the docs repo as the working directory or pass `DOCS_PATH=/path:rw`.

> **A path through a symlink the agent can change is refused.** `DOCS_PATH`, `VAULT_PATH`, `SPECS_PATH`, `ARCHITECTURE_REPO_PATH`, an `EXTRA_MOUNTS` entry, the working directory and a repo's bind source are host paths read afresh at every launch. If such a path passes through a symlink that lies inside a directory this launch mounts writable (pnpm's `node_modules/<pkg>` is one), the agent could replace the link, and the next launch would mount whatever it then leads to. The launch stops and names the link. Look at where it leads (`ls -l`) and give the path without it.

> **A pointer never fights a mount that is already there.** If the directory `DOCS_PATH` names is already attached to the container — as the working directory, or as a repo listed in `REPOS` — the pointer **re-points at that mount** instead of mounting it a second time, and inherits that mount's mode. So exporting `DOCS_PATH` once on your host stays safe even for the project that *is* the docs repository: attached `:rw`, the docs are writable, which is correct when that repo is what you are working in. The `:ro` default applies to a docs repo mounted *by the pointer*, not to one you deliberately attached for editing. `VAULT_PATH`, `SPECS_PATH` and `ARCHITECTURE_REPO_PATH` behave the same way.
>
> Identity is proven, not guessed: only a **path-sourced** repo has a host directory to compare, and both sides are resolved first. A genuinely different directory colliding on the same name is still refused, and the error now says the two are different so you can rename the repo or re-point the variable.

## Mounting an architecture repository (read-only by default)

Set `ARCHITECTURE_REPO_PATH` to a host clone of your architecture repository — standards, the technology radar, ADRs — to mount it **read-only** at `/workspace/architecture`. It is re-exported as `ARCHITECTURE_REPO_PATH=/workspace/architecture` inside the container, so architecture-aware workflows ground against it at a stable path.

```bash
ARCHITECTURE_REPO_PATH=/path/to/product-architecture \
./sandbox.sh restricted /path/to/repo
```

The variable name is not this project's invention: product-architecture's own MCP server and its `/check-radar`, `/create-adr` and `/validate-service` commands read `ARCHITECTURE_REPO_PATH` as the repository root, so they work inside the container with no further setup.

It takes exactly the `DOCS_PATH` grammar — `@<name>` for a registered repo volume at `/workspace/<name>`, a trailing `:ro`/`:rw` (default `:ro`) — and re-points at an existing mount in the same way. To author an ADR, make the architecture repo the working directory, which is writable, or pass `ARCHITECTURE_REPO_PATH=/path:rw`.

## Mounting a specs repository

Set `SPECS_PATH` to a host repository of AI-ready specifications, design documents, and development plans to mount it at `/workspace/specs` (read-write). It is also re-exported as `SPECS_PATH=/workspace/specs` inside the container so agent skills/workflows that consume the variable — for example the dev-workflows plugin, which reads specs to implement features and writes design docs and plans back — resolve to the in-container mount point.

```bash
SPECS_PATH=/path/to/specs \
./sandbox.sh restricted /path/to/repo
```

Export `SPECS_PATH` in your host shell profile to make it the default for every container, exactly as with `VAULT_PATH`. `SPECS_PATH` also accepts `@<name>` to mount a registered repo volume at `/workspace/<name>` instead of a host path — useful on macOS for a large, team-shared specs repo. A host path on a Windows drive (WSL's `/mnt/<drive>`) is mounted read-only, as `VAULT_PATH` is; a registered repo volume (`@<name>`) stays writable.

When several containers write specs at the same time, give each one a copy of its own: `SANDBOX_COPIES=specs`, or `on` for the project as well. See [Container copies](container-copies.md).

## Host configuration mounts

The container automatically mounts the following directories from the host (if they exist) into the sandbox user's home:

Each directory is only mounted when its corresponding component is enabled in `sandbox.conf`. Missing directories are silently skipped.

Agent dotfile directories are sourced from the active container group (`~/.ai-containers/<group>/` by default). The group is selected by `AI_CONTAINER_GROUP` — see [Container groups](groups.md) for details.

| Host source (within group root) | Container path | Mode | Component |
|---|---|---|---|
| `<group>/.ssh/` | `~/.ssh` | read-write | always |
| `<group>/.agents/` | `~/.agents` | read-write | always |
| `<group>/.gitconfig` ¹ | `~/.gitconfig` | read-only | always (if file exists) |
| `<group>/.gitignore_global` ¹ | `~/.gitignore_global` | read-only | always (if file exists) |
| `<group>/.config/gh/` | `~/.config/gh` | read-write | `github-cli` or `copilot` |
| `<group>/.copilot/` | `~/.copilot` | read-write | `copilot` |
| `<group>/.kiro/` | `~/.kiro` | read-write | `kiro` |
| `<group>/.local/share/kiro-cli/` | `~/.local/share/kiro-cli` | read-write | `kiro` |
| `<group>/.claude/` | `~/.claude` | read-write | `claude-code` |
| `<group>/.claude.json` | `~/.claude.json` | read-write | `claude-code` |
| `<group>/.local/share/claude/` | `~/.local/share/claude` | read-write | `claude-code` (its native install) |
| `<group>/.codex/` | `~/.codex` | read-write | `codex` |
| `<group>/.gemini/` | `~/.gemini` | read-write | `gemini` |
| Docker volume `ai-containers-rvm-<group>` | `~/.rvm` | read-write | `ruby` |
| Docker volume `ai-containers-android-sdk-<group>` | `~/Android/Sdk` | read-write | `android-sdk` (x86-64 hosts) |
| `<group>/.ai-tools/` | `~/.ai-tools` | read-write | any of `claude-code`/`copilot`/`codex`/`gemini`/`graphify`/`vale`/`mkdocs` |
| `<group>/.config/dtctl/` ² | `~/.config/dtctl` | read-write | `dtctl` |
| `<group>/.config/dtmgd/` ² | `~/.config/dtmgd` | read-write | `dtmgd` |
| `<group>/.config/acli/` ² | `~/.config/acli` | read-write | `acli` (its profiles and credentials) |
| `<group>/.config/glab-cli/` ² | `~/.config/glab-cli` | read-write | `gitlab-cli` (its settings and login) |
| `<group>/.netrc` ⁶ | `~/.netrc` | read-write | `heroku-cli` (its login), unless a `HEROKU_API_KEY` is passed |
| `<group>/.local/share/heroku/` | `~/.local/share/heroku` | read-write | `heroku-cli` (its plugins) |
| Docker volume `ai-containers-cache-<group>` ⁵ | `~/.cache` | read-write | always (`qmd`'s index, `playwright`'s browsers, every other tool's cache) |
| `<group>/.local/state/` ⁵ | `~/.local/state` | read-write | always (`claude-code`'s updater state, anything else kept there) |
| Docker volume `ai-containers-vartmp-<group>` ⁵ | `/var/tmp` | read-write | always |
| `<group>/.aws/` | `~/.aws` | read-write | `aws-cli` |
| `<group>/.azure/` | `~/.azure` | read-write | `azure-cli` |
| `<group>/.kube/` | `~/.kube` | read-write | `kubectl` |
| `<group>/.yarn/` ³ | `~/.yarn` | read-write | `yarn` |
| `<group>/.gradle/` ⁴ | `~/.gradle` | read-write | any JVM key (`openjdk`, `graalvm-ce`, `graalvm-oracle`, `kotlin`, `scala`, `maven`, `gradle`) |
| `<group>/.m2/` ⁴ | `~/.m2` | read-write | any JVM key |

¹ `sandbox.sh` copies these files from `$HOME` into the group directory on every container start and mounts from the copy. This avoids a macOS VirtioFS issue where atomically replacing a file on the host (as git and most editors do) causes the bind-mounted view inside the container to become unreadable. If you edit either file while a container is running, restart the container to pick up the changes.

² Tool config dirs declared via `tools.d/` (`config_dir=` in the tool's descriptor — currently `dtctl`, `dtmgd`, `acli`, `gitlab-cli`) are group-scoped like agent dotfiles. The first time a group needs one, it is seeded once from the host's copy at `$HOME` if one exists (otherwise created empty); every later run mounts the group's copy instead, so a sandboxed agent never writes to your real host config. A descriptor may list several space-separated paths in `config_dir=`, for a tool that splits its config and its credentials across two directories; each path is group-scoped and mounted.

³ `.aws`, `.azure`, `.kube` and `.yarn` were mounted straight from `$HOME` until they joined the group — they predate the group system. The first three are part of the slice a new group inherits when you bootstrap it `from:host` or `from:<group>`; `.yarn` is mounted but deliberately **not** copied, because it is a regenerable package cache (berry's reaches gigabytes) rather than a credential, the same call made for `.ai-tools`, `.rvm` and `.cache/ms-playwright`. A group that **already existed** before this change inherits nothing — it gets an empty directory, and the container starts with no AWS credentials and no kubeconfig until you copy them across once: `cp -a ~/.aws ~/.azure ~/.kube ~/.ai-containers/<group>/`.

⁴ Containers run with `--rm`, so before these two were mounted every start downloaded the Gradle wrapper's distribution and every dependency again. Any JVM key turns them on, because `./gradlew` and `./mvnw` need only a JDK, not the `gradle`/`maven` keys. They are caches, so a bootstrapped group does not copy them; a `gradle.properties` or `settings.xml` holding repository credentials goes in the group's copy (`~/.ai-containers/<group>/.gradle/`, `.m2/`). Two containers of one group building at the same moment share Gradle's file locks, but Gradle asks a lock's holder to release it over loopback, which does not reach another container, so the second build can fail after Gradle's 60-second lock timeout. Restarts are unaffected.

⁵ Mounted whole, whatever `sandbox.conf` says, so that what an agent or a tool leaves there survives the container. `/var/tmp` and `~/.cache` are the group's Docker volumes (`$REPO_VOLUME_PREFIX-vartmp-<group>` and `-cache-<group>` with that variable set), not folders of the group directory, on every platform: on a macOS file share GNU tar cannot unpack a link whose target holds `..`, and a cache's many small files are slow there; `~/.local/state`, which stays a folder, keeps the tar limit on a Mac. The group's first launch makes each volume, with a label; a volume of that name without it refuses the launch. The launch that makes the cache volume copies the group's old `.cache` folder into it once. Each launch works in a folder of its own, `/var/tmp/<YYMMDD-HHMMSS-pid>`, which the container's start-up makes and `TMPDIR` names for the agent's shell, and at each start folders of stopped containers that nothing has changed for 30 days are removed. A bootstrapped group copies none of the three, except qmd's index (`~/.cache/qmd`), as before. See [What survives a restart](groups.md#what-survives-a-restart).

⁶ Made empty, never filled from your own `~/.netrc`, which can hold logins for any server: a group made `from:host` does not get it either. A group made `from:<group>` gets that group's.

Nothing above is mounted from `$HOME` itself: the `host` group that did is gone, and a group bootstrapped `from:host` starts as a copy instead.

---

[← Documentation index](README.md)
