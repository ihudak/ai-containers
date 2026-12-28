# Bitbucket and GitLab — git hosting other than GitHub, in restricted mode

```bash
bitbucket=ON    # allowlist Bitbucket Cloud: git over HTTPS and SSH, the API
gitlab=ON       # allowlist GitLab.com: git over HTTPS and SSH, the API, its package registries
```

Two allowlist-only keys: nothing is installed. (GitLab's own command-line tool is a key of its own, [`gitlab-cli`](gitlab-cli.md), and brings `gitlab=ON`'s allowlist with it.) GitHub is allowed in every image (`allowlist-domains.d/base.txt`); a project whose code is on Bitbucket Cloud or GitLab.com turns on the matching key, or both. Without it, restricted mode blocks `git clone`, `fetch` and `push` to that service. Rebuild (`./build.sh`) after turning a key on, and after turning it off: the allowlist is part of the image, so until the rebuild the image keeps its old list. A launch in between warns that the image was not built from the build-time settings in `sandbox.conf`.

Both keys are for the hosted services. A self-managed GitLab or a Bitbucket Data Center server is your own host: add its name to `allowlist-domains.d/custom.txt`.

## What they allow

`allowlist-domains.d/bitbucket.txt`:

| Host | For |
|---|---|
| `bitbucket.org` | git over HTTPS, the web pages, repository archives |
| `api.bitbucket.org` | the REST API |
| `ssh.bitbucket.org` | git over SSH, port 22 |
| `altssh.bitbucket.org` | git over SSH on port 443, for a network that blocks 22 |

`allowlist-domains.d/gitlab.txt`:

| Host | For |
|---|---|
| `gitlab.com` | git over HTTPS and SSH (port 22), the REST API (`/api/v4`), repository archives, release downloads, Git LFS objects (with [`git-lfs=ON`](git-lfs.md)), and the npm, PyPI, Maven, Conan and generic package registries |
| `altssh.gitlab.com` | git over SSH on port 443, for a network that blocks 22 |

An allowlisted name is open on every port, which is how the SSH hosts admit port 22. Measured on 2026-12-13 from a restricted container: `git ls-remote` over HTTPS, the API, and SSH on both ports for both services. Integration case `095-bitbucket-gitlab-reachable` checks the same from the fragments as they are, in the nightly run.

## SSH

Keys live in the group's `~/.ssh` (`~/.ai-containers/<group>/.ssh` on the host), never in your own `~/.ssh`. Put a key there, and the services' host keys in its `known_hosts`, as each vendor publishes them:

- Bitbucket: `https://bitbucket.org/site/ssh` lists its keys for `ssh.bitbucket.org` (ED25519 `SHA256:ybgmFkzwOSotHTHLJgHO0QN8L0xErw6vd0VhFA9m3SM`).
- GitLab: `https://gitlab.com/help/instance_configuration` lists its fingerprints (ED25519 `SHA256:eUXGGm1YGsMAS7vkcx6JOJdOGHPem5gQp4taiCfCLB8`).

**Bitbucket moved git over SSH from `bitbucket.org` to `ssh.bitbucket.org` on 2026-12-10**, with the same host keys. A remote written `git@bitbucket.org:<workspace>/<repo>.git` must become `git@ssh.bitbucket.org:<workspace>/<repo>.git` (`git remote set-url origin …`, on the host, while no container has the folder open: [why](../security.md#git-on-your-machine-while-a-container-runs)). `bitbucket.org` still answers on port 22, since every allowlisted name is open on every port, but only to say that SSH has moved.

To use port 443, add to the group's `~/.ssh/config`. `HostKeyAlias` makes ssh check the key under the name the vendor published it for; without it ssh looks for `[altssh.bitbucket.org]:443` in `known_hosts`. The 443 hosts present the same keys (measured).

```
Host ssh.bitbucket.org
  HostName altssh.bitbucket.org
  Port 443
  HostKeyAlias ssh.bitbucket.org
Host gitlab.com
  HostName altssh.gitlab.com
  Port 443
  HostKeyAlias gitlab.com
```

## What they do not allow

| Not listed | Why | To use it |
|---|---|---|
| Bitbucket Downloads files (`bbuseruploads.s3.amazonaws.com`) and Git LFS objects (Bitbucket's `…git-lfs-files.s3…amazonaws.com` buckets) | served from Amazon S3, whose names resolve to S3's shared front ends: allowing one reaches every bucket behind them, anyone's included | add the name to `allowlist-domains.d/custom.txt`, knowing what it opens |
| Bitbucket Packages (`*.apkg.io`) | where its downloads go could not be measured without a token, and its names resolve to shared CloudFront addresses | add the names you use to `custom.txt` |
| GitLab's container registry (`registry.gitlab.com`, its layers on `cdn.registry.gitlab-static.net`) | the sandbox has no Docker to pull with | — |
| GitLab CI job artifacts (`cdn.artifacts.gitlab-static.net`) | not needed to work on the code | add it to `custom.txt` |
| GitLab Pages sites (`*.gitlab.io`) | anyone's content | add the site you need to `custom.txt` |

A release whose links point at another host (a project's own S3 bucket, say) needs that host too.

## What they open

With a key on, the agent can reach every account on that service, not only yours: it can push to a repository of its own there, as it can to GitHub in every image. A key admits the service, not your repositories on it.

The firewall admits addresses, and these addresses serve more than the names listed (measured 2026-12-13):

- `api.bitbucket.org` shares its one address with `bitbucket.io`, and `bitbucket.org`'s addresses serve `*.bitbucket.io` too, so `bitbucket=ON` also reaches anyone's Bitbucket static site.
- `gitlab.com`'s address is Cloudflare's, which completes TLS for other Cloudflare sites too (`discord.com`, which answers 403 there), so `gitlab=ON` reaches more of Cloudflare than GitLab.

---

[← Components](README.md) · [Documentation index](../README.md)
