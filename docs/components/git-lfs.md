# Git LFS — large files in git repositories

```bash
git-lfs=ON    # Ubuntu 24.04's git-lfs (3.4), its filter in /etc/gitconfig
```

Turn it on when a repository the agent works in stores files with [Git LFS](https://git-lfs.com) — design exports, images, models, datasets: a `.gitattributes` line with `filter=lfs`. Without it, git in the container has no LFS filter, so a checkout there writes each file's **pointer** (three lines of text: `version https://git-lfs.github.com/spec/v1`, `oid sha256:…`, `size …`) instead of the file, and the agent reads text where it expected an image. That is the case even when the files are already downloaded in the repository's `.git/lfs`, as they are after a clone on your host.

## What it changes

git-lfs is installed when the image is built, with its filter in the image's `/etc/gitconfig`, as `git lfs install --system` writes it. So git in the container, in every repository:

- **writes the file** on checkout (`git checkout`, `git switch`, `git pull`, `git reset`), from `.git/lfs` or, when the object is not there yet, from the LFS server;
- **stores a pointer** on commit, and the file itself in `.git/lfs`;
- has `git lfs` itself: `git lfs pull`, `git lfs ls-files`, `git lfs checkout`.

It is a build-time key because nothing in a running container is root, and the filter has to be in `/etc/gitconfig`: the group's `~/.gitconfig` is copied from your host at every start.

## Pointers already in a working tree

A checkout made without the filter left pointers behind. `git lfs checkout` turns them into the files, from `.git/lfs`, without downloading anything (`git lfs pull` fetches what is missing first). It works on your host or, with this key on, in the container; a mounted folder shows the files to the other side at once. `git status` stays clean: the pointer is what git stores either way.

## Downloads, and restricted mode

An object that is not in `.git/lfs` comes from the repository's LFS server.

- **GitHub** — the batch API is on `github.com`, the objects on `github-cloud.githubusercontent.com`; both are always allowlisted.
- **GitLab.com** — both are on `gitlab.com` (measured 2026-12-15): allowlisted by `gitlab=ON`.
- **A self-hosted server** — usually the same host as its git; put it in `allowlist-domains.d/custom.txt` and rebuild.
- **Bitbucket Cloud** — its LFS objects are on a shared S3 bucket, which `bitbucket=ON` deliberately does not allowlist ([why](bitbucket-gitlab.md)).

A checkout that needs an object it cannot download **fails** (`smudge filter lfs failed`) rather than write the pointer: the filter is `required`. Allowlist the server, or check the files out on your host, where they land in the mounted folder.

**How long that takes.** The firewall drops a blocked connection without answering, so every attempt waits out its timeout. With git-lfs's own limits, a checkout whose server was blocked was still waiting after 12 minutes. The image therefore sets two limits in `/etc/gitconfig`:

```ini
[lfs]
	dialtimeout = 5         # seconds to open a connection
[lfs "transfer"]
	maxretries = 2
```

With them, the same blocked checkout fails in MEASURED_S seconds. git-lfs dials about four times per try, so the total is roughly (retries + 1) × 4 × the dial timeout: 10 s took about 3 minutes. They lose nothing to self-healing: a server whose address the allowlist admits by name or wildcard but not yet by address connects within a single attempt, in about 2 seconds (the first packet is dropped, the address is added, and the kernel's resend gets through), and the address stays admitted for any later dial (measured 2026-12-16). Fewer retries only matter for a server that is reachable but flaky. To raise them, set them in the repository (`git config lfs.transfer.maxretries 8`, on the host for a repository the launcher protects), in your host's `~/.gitconfig` (copied into the container group at every start), or for one command (`git -c lfs.transfer.maxretries=8 pull`).

## In a repository the launcher protects

The launcher mounts each repository's `.git/config` and `.git/hooks` read-only (see the AGENTS.md section on git internals). git-lfs needs neither, measured with a non-root user: checkout, status, commit and `git lfs checkout` work, and nothing is written to the config or the hooks. Two things follow from it:

- **`git lfs install` inside the repository fails** (`open .git/hooks/pre-push: read-only file system`). It is not needed: the filter is already set for the whole container.
- **A server that asks for credentials.** git-lfs records how it logged in to a server (`lfs.<url>.access`) in `.git/config`; where that is read-only it keeps it for the run and goes on, so it works out the login again on the next one (git-lfs 3.4.1's source; not run against a private repository here).
- **Pushing.** git-lfs uploads the objects of the commits being pushed from its `pre-push` hook. A repository the host's git-lfs has worked in usually has the hook already (git-lfs installs it there), and `git push` in the container runs it. One without it sends the commits but not their objects: GitHub and GitLab refuse such a push (GitHub's error is GH008; GitLab's pre-receive check says the LFS objects are missing), and a server that does not check keeps pointers to files it does not have. There, run `git lfs push origin <branch>` before `git push`, or push from the host.

## Not covered

- **Repositories attached with `repo.sh`** — the seed image that clones them has no git-lfs, so their volumes hold pointers. A host folder (`SPECS_PATH`, `EXTRA_MOUNTS`, the working directory) is not affected.
- **A pinned or newer git-lfs** — the key installs Ubuntu 24.04's (3.4.1).

## Changing it

A build-time key: a change does nothing until `./build.sh`. A project that never sets it builds exactly as before; no build argument is added for it.

Your host's `~/.gitconfig` is copied into the container group at every start. If it sets the LFS filter (`git lfs install` writes it there), git in a container built **without** this key looks for `git-lfs`, does not find it, and fails to check out or add any LFS file (`git-lfs: not found`). Turn the key on, or move the filter to your host's `/etc/gitconfig` (`git lfs install --system`). The other way round, the copy wins over the image: a host `~/.gitconfig` written by `git lfs install --skip-smudge` makes git in the container write pointers again, even with the key on.

## Cost

About **11 MB** of image (the `git-lfs` binary; measured 2026-12-15); nothing runs in the background.

---

[← Components](README.md) · [Documentation index](../README.md)
