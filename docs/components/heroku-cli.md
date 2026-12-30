# Heroku CLI

`heroku-cli=ON` installs [Heroku's CLI](https://devcenter.heroku.com/articles/heroku-cli): apps, logs, config, databases and deploys from the terminal, for you and for the agent. It is off by default.

```bash
heroku-cli=ON        # the newest release at build time
heroku-cli=11.15.0   # that release
```

Rebuild with `./build.sh` after changing it. It adds about 380 MB to the image. The key also allowlists Heroku's own hosts for restricted mode ([what that opens](#restricted-mode)).

## Logging in

There are two ways, and both let you deploy with `git push` too. A container gets one or the other: while a key is passed in from your machine, the group's stored login is left out of it.

| | [Log in once per group](#log-in-once-per-group) | [Pass a key in](#pass-a-key-in-heroku_api_key) |
|---|---|---|
| Where it is kept | in the [container group](../groups.md), shared by its projects | on your machine: your shell profile, or one project's `sandbox.local.env` |
| What it can do | everything your account can | what you allow it |
| Good for | everyday work of your own | an agent that should not change your apps; CI; one key per project |
| Lasts | until it expires or you run `heroku logout` | while the variable is set |

**Either one is your account in the agent's hands.** Everything that runs in the container, your project's own scripts included, can use it. A login can deploy, delete apps and databases, and read every app's config vars, which hold passwords. A key with a narrower scope limits that.

### Log in once per group

In the container:

```bash
heroku login          # press a key, then open the address it prints in your own browser
heroku auth:whoami
```

It says `Cannot open browser`, which is right: the container has none. Once you have logged in on that page, the CLI goes on by itself.

The container has no system keyring, so the login is stored as plain text in the group's folder (`~/.ai-containers/<group>/.netrc` on the host, readable by you only), and every container of the group that has `heroku-cli` on, and gets no key, is logged in from then on. `heroku logout` ends it for all of them.

Your own `~/.netrc` is never copied or changed, not even for a group made `from:host`, because it can hold logins for other servers. A group made from another group does get its Heroku login.

With several Heroku accounts, give each a [group of its own](../groups.md). The logins `heroku accounts` saves are not kept with the group and are gone when the container ends.

### Pass a key in: `HEROKU_API_KEY`

While `heroku-cli` is on, the launcher passes `HEROKU_API_KEY` from your machine into the container. With the key off it stays on the host.

Create one where you are already logged in, on your machine or in a container:

```bash
heroku authorizations:create --description "agent, read only" --scope identity,read --short
```

| `--scope` | What it allows |
|---|---|
| `identity,read` | look at apps, without their config vars |
| `identity,read,write` | change apps too, still without their config vars |
| `identity,read-protected,write-protected` | the same, config vars included |
| `global` (the default) | everything, your account settings included |

Whoever can deploy can also read the config vars in the end: the code they deploy runs with them. So `write` keeps an agent from reading them by accident, not on purpose.

`identity` is there because the CLI asks who you are, in `heroku apps` for one. A command that needs more than the key allows is refused by Heroku; [what each scope covers](https://devcenter.heroku.com/articles/oauth#scopes) is Heroku's to say. `--expires-in 86400` makes it last one day. `heroku authorizations` lists your keys, and `heroku authorizations:revoke <id>` ends one.

Set it in one of these places. The first that sets it wins, even to nothing:

| Where | Applies to |
|---|---|
| on the command line: `HEROKU_API_KEY=… ./runme.sh` | that launch |
| your shell profile: `export HEROKU_API_KEY=…` | every project with `heroku-cli` on |
| `<project>/.ai-containers/sandbox.local.env`: `HEROKU_API_KEY=…` | that project, on this machine; the file is gitignored |

Not in the two files meant to be committed: `sandbox.env` ignores it with a `WARNING:`, and `container.env` is no place for a secret. A key there does not keep the group's login out either. Nor does one in `container.local.env`, so with `heroku-cli` on a launch does not take it from there, and says so.

- **A key that is meant to limit an agent needs a [group of its own](../groups.md)**, one where nobody has logged in to Heroku. Containers of one group share folders, for plugins and tools among others, so an agent in one can leave code there that runs in the next, which may have the login.
- **Pass one only to a project you trust.** Its own `sandbox.conf` turns `heroku-cli` on, and its code can read the key.
- **The value is fixed when the container starts.** After changing it, exit and start the container again.
- **To use the group's login instead**, or to log in, start the container without the key: `HEROKU_API_KEY= ./runme.sh`. `heroku login` refuses to run while a key is set.

## Using it

In a clone with a Heroku remote, the CLI finds the app by itself. Elsewhere, or with more than one remote, add `-a <app>`.

```bash
heroku apps
heroku logs --tail
heroku releases
heroku config
heroku run rails console
git push heroku main              # deploy
```

### Deploying

`git push` works over HTTPS (`https://git.heroku.com/<app>.git`) with either kind of login; there is nothing to set up in git.

A new remote has to be added **on the host**, because a repository's `.git/config` is read-only in the container. Do it while no container has this folder open ([why](../security.md#git-on-your-machine-while-a-container-runs)):

```bash
git remote add heroku https://git.heroku.com/<app>.git
```

For the same reason `heroku git:remote` fails in the container. `heroku create --no-remote` makes an app without trying to add one.

### Databases

`heroku pg:psql` runs `psql`, so set `db-clients=pg` as well. In restricted mode the database itself also has to be allowed: see below.

## Restricted mode

The key allowlists the hosts the CLI uses: the API, login, git, Postgres and Redis management, build and release output, logs, pipelines and `heroku ps:exec`. Any other `*.heroku.com` or `*.logplex.io` host, such as the one behind a `heroku run` session, is let in the first time a command needs it.

Some of these addresses belong to CloudFront and answer for other sites too, so the key opens more than Heroku.

Not opened:

- **Your apps** (`<app>.herokuapp.com`). Their addresses are every Heroku app's, anyone's included. If the agent should call your app, add its host name to `allowlist-domains.d/custom.txt`, knowing that this opens the others as well.
- **`heroku ci:run` for a commit that is not on GitHub.** It uploads the source to an address Heroku picks for each run.
- **Your databases**, which are on AWS under a name of their own. Take the host from `heroku config:get DATABASE_URL`, add it to `custom.txt` and rebuild. The name changes when Heroku moves the database.

Without a Heroku account to test with, only the API, the login and git's credentials were tried from a container. If another command is blocked, its host is in `.agent-blocked/blocked-domains.txt`.

## Good to know

- **Updates.** The CLI is part of the image, and Docker caches it. Run `./build.sh --no-cache`, or change the pinned version and rebuild. Its own updater is off: it cannot replace what is in the image.
- **Plugins** (`heroku plugins:install …`) are kept in the group.
- **Usage data.** The CLI reports which commands you run, and errors, to Heroku and Sentry. `DISABLE_TELEMETRY=true` in `container.env` turns that off. Other tools read that name too, Claude Code among them.
- **Other servers.** While `heroku-cli` is on, a `container.env` line that would send your login to another server (`HEROKU_HOST`, `HEROKU_DATA_HOST` and nine more) is refused with a `WARNING:`. Your app's own `HEROKU_…` variables pass.

---

[← Components](README.md) · [Documentation index](../README.md)
