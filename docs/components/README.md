# Components

Everything optional in the image is switched on or off in one file: **`sandbox.conf`**, in your project's `.ai-containers/` directory. Nothing here is installed unless you ask for it.

After changing the file, rebuild:

```bash
./.ai-containers/build.sh
```

## Two kinds of key

**Boolean components** are `ON` or `OFF`. Commenting the line out means the same as `OFF`.

```bash
copilot=ON
kubectl=ON
azure-cli=OFF
```

**Version-list components** take a comma-separated list of versions to install:

```bash
node=20,22          # in addition to the always-on latest LTS
python=3.12,3.11
openjdk=25.0.5.1+2,27.0.1.1+4
```

Leaving the key empty (`key=`) skips the component. Because the same file holds boolean keys, an explicit **`key=OFF` is accepted on a version-list key too, and means exactly the same as empty** — so `ruby=OFF` skips Ruby rather than being read as a version named "OFF".

Two runtimes have an always-on baseline that you get whether you ask or not, because the AI agents need them: **latest LTS Node** and **latest stable Python**. A version list adds versions *alongside* that baseline; it does not replace it. On the day a Node release becomes LTS, nodejs.org can list it before its checksums are published; a build then gets the LTS release before it, with a `WARNING:` in the build log, and `./build.sh --no-cache` later picks up the newest.

JVM versions must be **SDKMAN identifiers**, which are full patch versions — `25.0.5.1+2`, not `25`. Run `sdk list java` inside a container to see what is available: SDKMAN drops an older patch when a newer one is out, and its list can differ by architecture: on 2026-12-29 it had `21.0.13.1+2-tem` and `17.0.21.1+2-tem` for x86-64 only, and `21.0.13.0+9-tem` and `17.0.20.1+1-tem` for ARM (a Mac with Apple Silicon).

## The complete key reference

Every key in `sandbox.conf`. Keys with more to say than a line link to their own page.

### AI agents

| Key | Values | What it does |
|---|---|---|
| `copilot` | ON / OFF | GitHub Copilot CLI |
| `claude-code` | ON / OFF | Claude Code CLI |
| `codex` | ON / OFF | OpenAI Codex CLI |
| `gemini` | ON / OFF | Google Gemini CLI |
| `kiro` | ON / OFF | Kiro CLI |
| `graphify` | ON / OFF | [Code-to-knowledge-graph tool](graphify.md) |

No agent CLI here is baked into the image except Kiro. The rest install at container start into the group's tool homes (`~/.ai-tools`, and `~/.local/share/claude` for Claude Code). See [Agent-tier tools](../agent-tools.md). **Kiro is baked** at build time, and Docker caches its layer: neither a restart nor a plain `./build.sh` picks up a newer Kiro; `./build.sh --no-cache` does.

### Java / JVM (via SDKMAN)

SDKMAN is installed automatically as soon as any JVM key has a version. SDKMAN itself is always the latest release — it cannot be pinned — so use `./build.sh --no-cache` to pick up SDKMAN updates.

| Key | Values | What it does |
|---|---|---|
| `openjdk` | versions | Adoptium Temurin JDK (`25.0.5.1+2` → `25.0.5.1+2-tem`) |
| `graalvm-ce` | versions | GraalVM Community Edition (`25.6.5.1` → `25.6.5.1-graalce`, which is JDK 25.0.5.1) |
| `graalvm-oracle` | versions | GraalVM Oracle, free for production since 2023 (`25.0.5.1` → `25.0.5.1-graal`) |
| `kotlin` | version | Kotlin compiler |
| `scala` | version | Scala compiler |
| `maven` | version | Apache Maven, e.g. `maven=3.9.9` |
| `gradle` | version | Gradle build tool |

Both GraalVM variants also install the `native-image` toolchain.

### Node.js (via nvm)

| Key | Values | What it does |
|---|---|---|
| `node` | versions | Extra Node versions **alongside** the always-on latest LTS |
| `nvm-version` | tag | Pins the nvm release itself (e.g. `v0.40.6`); empty uses the Dockerfile default |
| `yarn` | ON / OFF | Yarn package manager |
| `pnpm` | ON / OFF | pnpm package manager |
| `bun` | ON / OFF | Bun runtime and package manager |
| `angular-cli` | ON / version / OFF | Angular CLI, **single version only**. Adds ~300–500 MB |
| `npm` | ON / version / OFF | npm for the **default** Node, replaced at build time (e.g. `npm=12.2.2`); `OFF` keeps the npm Node ships with. Versions from `node=` keep their own |

`npm` is a build-time key because npm cannot update itself inside the container: Node belongs to root and the agent shell never is root, so `npm install -g npm@…` fails with `EACCES`. The image turns off npm's "new major version available" notice, which asks for exactly that. For one command with another npm, `npx -y npm@12.2.2 …` needs no root. Only the default Node gets the configured npm, because a newer npm may refuse an older Node: npm 12 needs Node 22 or later.

`pnpm=ON` installs pnpm globally via npm at build time rather than through corepack: Node 24 and earlier bundle corepack and Node 26 does not, and the sandbox user could not enable it at runtime anyway because the nvm directory is root-owned.

The image does not install corepack. A project that uses it has three routes, none of which needs root:

- `npx corepack …` works anywhere. It is downloaded again in each new container, because npm's cache (`~/.npm`) is not group-mounted.
- `npm install --save-dev corepack` keeps it in the project's `node_modules`, so it persists with the project; run it as `npx corepack` or `./node_modules/.bin/corepack`.
- `node=24` in `sandbox.conf` installs Node 24 beside the default, with its bundled corepack, after `nvm use 24` in an interactive shell.

`corepack enable --install-directory ~/bin` works too, as the sandbox user. The shims live in the container layer and are gone when it exits. The package managers corepack downloads (`~/.cache/node/corepack`) persist: `~/.cache` is the group's cache volume, shared by every project of the group, so a package manager one project's agent left there is what another project's corepack runs ("A group is one trust domain" in [security.md](../security.md)). The npm registry is in the base allowlist; Yarn 2 and later fetched through corepack may also need Yarn's own host, which is allowlisted only with `yarn=ON`.

These tools, and `qmd`, are installed into the default (latest LTS) Node, and their commands are linked onto `/usr/local/bin`. So they run in a non-interactive shell (`docker exec … bash -c`) and after `nvm use` to another `node` version. `yarn` and `ng` then run under whichever Node is active, so native modules they build match it. `qmd` always runs under the default Node: it requires Node 22 or later, so a project's `nvm use 20` must not take it along.

### Other language runtimes

| Key | Values | What it does |
|---|---|---|
| `python` | versions | Extra Python versions alongside the always-on latest stable (via pyenv) |
| `ruby` | versions | [Ruby via rvm](ruby.md) — installed at container start, not baked |
| `rust` | `stable` / `beta` / `nightly` / version | Rust toolchain via rustup |
| `go` | version | Go, from the official go.dev tarball |
| `php` | ON / series / OFF | [PHP and Composer](php.md) — Ubuntu's 8.3, or a series from packages.sury.org; the extensions a Laravel app needs; Packagist allowlisted |
| `php-extensions` | list | [Extra PHP extensions](php.md#php-extensions) (`http`, `xdebug`, `imagick`, …), each installed as `php<series>-<name>`; needs `php` |
| `goreleaser` | ON / OFF | [Release automation](goreleaser.md); does not require `go` |

### Cloud and infrastructure

| Key | Values | What it does |
|---|---|---|
| `github-cli` | ON / OFF | GitHub CLI (`gh`) |
| `gitlab-cli` | ON / version / OFF | [GitLab CLI (`glab`)](gitlab-cli.md): merge requests, issues, pipelines; allowlists GitLab.com by itself; takes `GITLAB_TOKEN` and `GITLAB_HOST` from your machine |
| `heroku-cli` | ON / version / OFF | [Heroku CLI](heroku-cli.md): apps, logs, config, databases, deploys; allowlists Heroku's hosts by itself; a login per container group, or `HEROKU_API_KEY` from your machine |
| `kubectl` | ON / OFF | Kubernetes CLI |
| `aws-cli` | ON / OFF | AWS CLI |
| `azure-cli` | ON / OFF | Azure CLI |

### Vendor CLIs

| Key | Values | What it does |
|---|---|---|
| `dtctl` | ON / version / OFF | [Dynatrace CLI](dynatrace-clis.md) |
| `dtmgd` | ON / version / OFF | [Dynatrace managed CLI](dynatrace-clis.md) |
| `acli` | ON / OFF | [Atlassian CLI](acli.md) — **no version pinning** |

### Build and native tooling

| Key | Values | What it does |
|---|---|---|
| `db-clients` | `pg`, `mysql`, `mongo` | [Database client tools](db-clients.md) — clients only, never servers |
| `c-toolchain` | ON / OFF | [A C compiler and headers](c-toolchain.md), for cgo and native extensions |
| `shellcheck` | ON / OFF | The shell linter this repo gates on — Ubuntu's package, the **same version CI runs** |

### Database servers

| Key | Values | What it does |
|---|---|---|
| `postgres` | ON / major / OFF | [A PostgreSQL server inside the container](postgres.md), for test suites — loopback only, data thrown away on exit |
| `redis` | ON / OFF | [A Redis server inside the container](redis.md), for test suites and dev servers — loopback only, nothing written to disk |
| `mysql` | ON / OFF | [A MySQL server inside the container](mysql.md), for test suites — loopback only, root with no password, data thrown away on exit |
| `mariadb` | ON / series / OFF | [A MariaDB server inside the container](mariadb.md), for projects whose production runs MariaDB — loopback only, root with no password; not together with `mysql` |
| `mongo` | ON / series / OFF | [A MongoDB server inside the container](mongo.md), for test suites — loopback only, no authentication, cache capped, data thrown away on exit |

### Browser automation

| Key | Values | What it does |
|---|---|---|
| `playwright` | ON / version / OFF | [Playwright browser OS dependencies](playwright.md) — baked at build time; **raises `/dev/shm`** |

### Mobile

| Key | Values | What it does |
|---|---|---|
| `android-sdk` | ON / OFF | [An Android SDK](android-sdk.md) in the group's volume at `~/Android/Sdk`, installed at first start, so `./gradlew assembleDebug` builds an APK; needs a JDK and 16 GB; x86-64 hosts only |
| `android-sdk-packages` | list | [Extra `sdkmanager` packages](android-sdk.md#android-sdk-packages) (`ndk;27.1.12297006`, …) installed at start if missing; needs `android-sdk` |
| `expo` | ON / OFF | [Allowlists what the Expo CLI reaches](expo.md) without a login; installs nothing |

### Design

| Key | Values | What it does |
|---|---|---|
| `figma` | ON / OFF | [Allowlists Figma's remote MCP server](figma.md), its sign-in and its asset downloads (`www.figma.com`); the server writes to Figma too; installs nothing |

### Git hosting

| Key | Values | What it does |
|---|---|---|
| `bitbucket` | ON / OFF | [Allowlists Bitbucket Cloud](bitbucket-gitlab.md): git over HTTPS and SSH (`ssh.bitbucket.org`, and port 443), the API; not Downloads or LFS objects, which live on shared S3; installs nothing |
| `gitlab` | ON / OFF | [Allowlists GitLab.com](bitbucket-gitlab.md): git over HTTPS and SSH (and port 443), the API, its npm, PyPI, Maven and generic package registries; installs nothing |
| `git-lfs` | ON / OFF | [Ubuntu's git-lfs](git-lfs.md), its filter set for all of git, so a checkout in the container writes LFS files, not their pointers |

### Web builds

| Key | Values | What it does |
|---|---|---|
| `google-fonts` | ON / OFF | [Allowlists Google Fonts](google-fonts.md) for a build that downloads the fonts it uses, such as Next.js's `next/font/google`; its addresses also serve Cloud Storage; installs nothing |

### Media and documents

| Key | Values | What it does |
|---|---|---|
| `imagemagick` | ON / OFF | [ImageMagick](imagemagick.md) |
| `ffmpeg` | ON / OFF | [Ubuntu's ffmpeg and ffprobe](media-tools.md), for code that converts audio or video |
| `tesseract` | ON / OFF | [Ubuntu's tesseract OCR](media-tools.md), with English |
| `tesseract-languages` | list | [More tesseract language packs](media-tools.md#values) by code (`deu`, `chi_sim`, …); needs `tesseract` |
| `poppler-utils` | ON / OFF | [Ubuntu's PDF tools](media-tools.md): `pdftotext`, `pdfinfo`, `pdftoppm`, `pdfimages` |
| `wkhtmltopdf` | ON / OFF | [wkhtmltopdf](imagemagick.md) runtime libraries plus the standalone binary |
| `vale` | ON / OFF | [Prose and style linter](vale.md) |
| `mkdocs` | ON / OFF | [Documentation site generator, with the Material theme](mkdocs.md) |
| `qmd` | ON / OFF | On-device markdown search, for use with `VAULT_PATH` |

## Schema versioning

`sandbox.conf` carries a `# schema-version:` line. It is bumped **only** when a `migrations/` hook is added — a rename, split, or removal. Adding a plain new key needs no bump, and `sync-to-projects.sh` appends new upstream keys without touching values a project has already set.

---

[← Documentation index](../README.md)
