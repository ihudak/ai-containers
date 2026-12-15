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

## In a repository the launcher protects

The launcher mounts each repository's `.git/config` and `.git/hooks` read-only (see the AGENTS.md section on git internals). git-lfs needs neither, measured with a non-root user: checkout, status, commit and `git lfs checkout` work, and nothing is written to the config or the hooks. Two things follow from it:

- **`git lfs install` inside the repository fails** (`open .git/hooks/pre-push: read-only file system`). It is not needed: the filter is already set for the whole container.
- **Pushing.** git-lfs uploads the objects of the commits being pushed from its `pre-push` hook. A repository the host's git-lfs has worked in usually has the hook already (git-lfs installs it there), and `git push` in the container runs it. One without it pushes the commits but not their objects, and the server is left with pointers to files it does not have. There, run `git lfs push origin <branch>` before `git push`, or push from the host.

## Not covered

- **Repositories attached with `repo.sh`** — the seed image that clones them has no git-lfs, so their volumes hold pointers. A host folder (`SPECS_PATH`, `EXTRA_MOUNTS`, the working directory) is not affected.
- **A pinned or newer git-lfs** — the key installs Ubuntu 24.04's (3.4.1).

## Changing it

A build-time key: a change does nothing until `./build.sh`. A project that never sets it builds exactly as before; no build argument is added for it.

Your host's `~/.gitconfig` is copied into the container group at every start. If it sets the LFS filter (`git lfs install` writes it there), git in a container built **without** this key looks for `git-lfs`, does not find it, and fails to check out or add any LFS file (`git-lfs: not found`). Turn the key on, or move the filter to your host's `/etc/gitconfig` (`git lfs install --system`).

## Cost

About **11 MB** of image (the `git-lfs` binary; measured 2026-12-15); nothing runs in the background.

---

[← Components](README.md) · [Documentation index](../README.md)
