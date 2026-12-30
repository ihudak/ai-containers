# GitLab CLI (glab)

`gitlab-cli=ON` installs [glab](https://docs.gitlab.com/cli/), which is to GitLab what `gh` is to GitHub: merge requests, issues, pipelines, releases and the API from the terminal, for you and for the agent. It is off by default.

```bash
gitlab-cli=ON        # the newest release at build time
gitlab-cli=1.141.0   # that release
```

Rebuild with `./build.sh` after changing it. The key also allowlists GitLab.com for restricted mode, exactly as [`gitlab=ON`](bitbucket-gitlab.md) does, so you do not need both; what that opens is described [there](bitbucket-gitlab.md#what-they-open).

## Logging in

Without a login, glab only reads public projects. There are two ways to give it one. Use one of them per container, because a token passed in from outside always wins over a stored login.

| | [Log in once per group](#log-in-once-per-group) | [Pass a token in](#pass-a-token-in-gitlab_token-and-gitlab_host) |
|---|---|---|
| Where the token is | in the [container group](../groups.md), shared by its projects | on your machine: your shell profile, or one project's `sandbox.local.env` |
| Good for | everyday work | a token you already export; another token for one project |
| Lasts | until you log out or the token expires | while the variable is set |

Either way, create the token in GitLab under **Preferences → Access tokens**. glab asks for the scopes `api` and `write_repository`. A project access token, or one with a short life, limits what can be done with it: everything that runs in the container, your project's own scripts included, can read a token in either place.

### Log in once per group

In the container:

```bash
read -rs T && printf %s "$T" | glab auth login --hostname gitlab.com --stdin; unset T   # paste the token, press Enter
glab auth status --hostname gitlab.com
```

Or with no token to create: `glab auth login --hostname gitlab.com --device` prints a code and an address to open in your browser. `--web` does not work in a container: GitLab sends the answer to `localhost` there, which your browser cannot reach.

The container has no system keyring, so glab warns that it stores the token as plain text. It goes into the group's folder (`~/.ai-containers/<group>/.config/glab-cli/config.yml` on the host, readable by you only), so every container of the group is logged in from then on.

- **Do not let glab set up git.** Leave out `--setup-git-credential-helper`, and answer no if it asks. `~/.gitconfig` is read-only in the container, so glab ends with `Could not sign in!`, although the login itself was stored. [Pushing over HTTPS](#pushing-over-https) has another way.
- **If you already use glab on the host**, a group gets a copy of `~/.config/glab-cli` the first time it needs one (on a Mac, newer versions of glab keep their settings elsewhere, and nothing is copied). A token your computer keeps in its keyring is not in that file, and glab then fails with `failed to read … from the operating system keyring`, even with `GITLAB_TOKEN` set. Log in once in the container, or run `glab config set -g --host gitlab.com use_keyring false` there.

### Pass a token in: `GITLAB_TOKEN` and `GITLAB_HOST`

While `gitlab-cli` is on, the launcher passes these two variables from your machine into the container. With the key off they stay on the host.

| Variable | What it is |
|---|---|
| `GITLAB_TOKEN` | the token |
| `GITLAB_HOST` | the GitLab it is for. Unset, the launcher passes `gitlab.com` with the token |

Set them in one of these places. The first that sets one wins, even to nothing:

| Where | Applies to |
|---|---|
| on the command line: `GITLAB_TOKEN=glpat-… ./runme.sh` | that launch |
| your shell profile: `export GITLAB_TOKEN=glpat-…` | every project with `gitlab-cli` on |
| `<project>/.ai-containers/sandbox.local.env`: `GITLAB_TOKEN=glpat-…` | that project, on this machine; the file is gitignored |

So a token in your shell profile hides the one in a project's `sandbox.local.env`: for a token per project, export none.

Not in these three:

- **`container.local.env`**, though it is for your own values and never in git: with `gitlab-cli` on, a launch does not take the token from there, and says so, because no `GITLAB_HOST` would go with it.
- **`sandbox.env`**, which is meant to be committed: a line for either variable is ignored with a `WARNING:`.
- **`container.env`**: never put a token there. It may hold `GITLAB_HOST` for a team on its own GitLab whose members log in once per group. While your own `GITLAB_TOKEN` is being passed in, a line there that names another server for glab is refused with a `WARNING:` or has no effect. `GITLAB_API_HOST` and `GLAB_ENABLE_CI_AUTOLOGIN` are always refused, because they can redirect a stored login too; give a separate API host to `glab auth login --api-host`.

What to know about a token passed in:

- **Pass one only to a project you trust.** The key that lets it in, `gitlab-cli=ON`, is in the project's own `sandbox.conf`, and refusing those lines guards against a wrong or changed setting, not against the project: its code runs in the container and can read the token.
- **The values are fixed when the container starts.** After changing one, exit and start the container again.
- **It wins over a stored login.** `env -u GITLAB_TOKEN -u GITLAB_HOST glab …` runs one command with the stored one.
- **It is for one GitLab.** In a clone from another one, glab stops with `none of the git remotes configured for this repository correspond to the GITLAB_HOST environment variable`. If your shell profile exports a token and one project lives elsewhere, start that project without it: `GITLAB_TOKEN= GITLAB_HOST= ./runme.sh`.
- **Projects of one group share glab's settings**, and an agent in any of them can change where glab connects. Give a project whose token must stay apart a [group of its own](../groups.md).
- glab's other names for a token (`GITLAB_ACCESS_TOKEN`, `OAUTH_TOKEN`) are not passed; use `GITLAB_TOKEN`.

glab settings that are no secret, such as `GLAB_SEND_TELEMETRY=false`, go in `container.env` like any other variable. To pass some other variable of your machine into the container, list its name in [`SANDBOX_ENV_PASSTHROUGH`](../configuration.md) in `sandbox.local.env`, and put the bare name on a line of `container.env`.

### A self-managed GitLab

Add its host name to `allowlist-domains.d/custom.txt` and rebuild. Then log in with `--hostname gitlab.example.com`, or set `GITLAB_HOST=gitlab.example.com` beside `GITLAB_TOKEN`. With only the variables, `glab auth status` says the host "has not been authenticated" although commands work; check with `glab api user`.

## Using it

### First, once per repository, on the host

The first time glab runs in a repository, it notes in `.git/config` which remote is the GitLab project. In the container that file is read-only, for every repository that exists when the container starts, and glab stops there with `could not write config file .git/config: Device or resource busy`. So write the note yourself, on the host, while no container has this folder open ([why](../security.md#git-on-your-machine-while-a-container-runs)):

```bash
git config remote.origin.glab-resolved-base base
git config remote.origin.glab-resolved-head head
```

In a fork, the first line names the remote of the project your merge requests go to, for example `remote.upstream.glab-resolved-base`. A repository you clone inside the container needs this only from the next start on.

### Everyday commands

In a clone, glab finds the project by itself. Elsewhere, add `-R <group>/<project>`.

```bash
glab mr list                          # open merge requests
glab mr create --fill --yes           # one from the current branch's commits; pushes the branch
glab mr view 123 --comments
glab ci status                        # the current branch's pipeline
glab ci trace <job>                   # a job's log
glab issue list
glab api projects/:id/pipelines       # any API call; :id is the current project
```

`glab mr checkout` writes `.git/config` every time, so it fails in the container. Use git instead:

```bash
git fetch origin merge-requests/123/head && git switch -c mr-123 FETCH_HEAD
```

### Pushing over HTTPS

git does not use glab's login by itself. With SSH there is nothing to do beyond a key in the group's `~/.ssh` ([SSH](bitbucket-gitlab.md#ssh)). For HTTPS remotes, let git ask glab, with these lines in the project's `.ai-containers/container.env`. They hold no secret, so they can be committed:

```bash
GIT_CONFIG_COUNT=2
GIT_CONFIG_KEY_0=credential.https://gitlab.com.helper
GIT_CONFIG_VALUE_0=
GIT_CONFIG_KEY_1=credential.https://gitlab.com.helper
GIT_CONFIG_VALUE_1=!glab auth git-credential
```

The empty first value keeps git from trying your host's own helper, which is not in the container. Both kinds of login work, the stored one and `GITLAB_TOKEN`. glab itself fetches over SSH unless told otherwise: `glab config set -g --host gitlab.com git_protocol https`.

## Good to know

- **Updates.** glab is part of the image, and Docker caches it. When glab says a newer version is out, run `./build.sh --no-cache`, or change the pinned version and rebuild.
- **If the build could not find or download it**, the image is built without glab, and the build log has a `WARNING:` that says why.
- **Usage data.** glab reports which commands you use to the GitLab you are connected to. `GLAB_SEND_TELEMETRY=false` in `container.env` turns that off.
- **Agent skill.** `glab skills install --global` writes a skill that teaches agents glab into the group's `~/.agents/skills`. GitLab calls it an experiment that may be removed, so the container does not install it for you.

---

[← Components](README.md) · [Documentation index](../README.md)
