# Git LFS in the image (`git-lfs=`)

**Status:** approved 2026-12-15 (short design: a small change)
**Scope:** one PR.

## Intent

An agent in a project's container found the 361 design PNGs of a BRD in
`/workspace/specs` to be Git LFS pointers, not images, and could not read them.
The objects were on disk all along, in the repository's `.git/lfs`; the files
were pointers because a checkout had run without the LFS filter. The host's git
has it (`/etc/gitconfig`), the container's git has no git-lfs at all. Nothing in
a running container can install it (`entrypoint.sh` drops root for good), so it
has to be a build-time key.

## Goals, non-goals

- `git-lfs=ON` makes git in the container treat LFS files as the host's git
  does: a checkout writes the file, not its pointer, and a commit stores a
  pointer and the object.
- Restricted mode needs nothing new for GitHub and gitlab.com (measured, below);
  a self-hosted server goes in `allowlist-domains.d/custom.txt`, as for its git.
- Not: a pinned or newer git-lfs (Ubuntu 24.04's 3.4.1 does everything needed);
  git-lfs in the seed image, so `repo.sh` volumes still hold pointers;
  Bitbucket's LFS storage (S3, left out in #475).
- Anti-goal: anything that writes a repository's `.git/config` or `.git/hooks`.
  The launcher binds both read-only, and must keep doing so.

## Measured (2026-12-15)

- Ubuntu 24.04's `git-lfs` (3.4.1, depends only on git and libc6) writes
  `filter.lfs.{clean,smudge,process,required}` into `/etc/gitconfig` from its
  own install script; `git lfs install --system --skip-repo` writes the same.
- As a non-root user, with `.git/config` and `.git/hooks` bound read-only, as
  the launcher binds them: `git checkout` writes the object's content from the
  local store, `git status` is clean, a commit stores a pointer and the object,
  and git-lfs writes neither the config nor a hook. Only `git lfs install` in
  the repository fails (`open .git/hooks/pre-push: read-only file system`); it
  is not needed, since the filter is set system-wide.
- git-lfs uploads objects on `git push` from the `pre-push` hook. A protected
  repository that has no such hook cannot get one from inside the container:
  `git lfs push origin <branch>` before `git push`, or push from the host. One
  whose hooks the host's git-lfs installed runs them (read-only, executable).
- GitHub: the batch API is on `github.com`, downloads come from
  `github-cloud.githubusercontent.com`; both are in `base.txt`. gitlab.com: the
  batch API and the download are both `gitlab.com` (200, no redirect), in
  `gitlab.txt`.

## Approaches

1. **Ubuntu's package, `ON | OFF` — chosen.** As `ffmpeg=`: build-time apt,
   after the cleanup purge, its build arg emitted only when on.
2. GitHub's release, `ON | x.y.z | OFF` through a `tools.d` descriptor: the
   descriptor model has no step for the system filter config, and a newer
   release buys nothing this needs.
3. Installed at start into `~/.ai-tools`: the filter has to be in
   `/etc/gitconfig` (root, at build time) or `~/.gitconfig`, which the launcher
   copies from the host at every start. Neither works at run time.

## Design

- `sandbox.conf`: `git-lfs=OFF`, with a comment. `build.sh`: `validate_config`
  takes ON or OFF (the ffmpeg/tesseract loop), and `INSTALL_GIT_LFS=1` is
  emitted only when on (never `=0`, which would move every project's digest).
- `Dockerfile`: a layer after tesseract's: `apt-get install git-lfs`,
  `git lfs install --system --skip-repo`, then the build fails unless
  `git lfs version` runs and `git config --system filter.lfs.process` is set.
- Amended 2026-12-16 (the user's choice, after review): the layer also sets
  `lfs.dialtimeout 5` and `lfs.transfer.maxretries 2` in `/etc/gitconfig`
  (10 s, tried first, still took ~3 minutes: git-lfs dials ~4 times a try).
  With git-lfs's own limits a checkout whose LFS server the firewall blocked
  was still waiting after 12 minutes; a connection self-healing admits
  connects in ~2 s within one attempt, so fewer retries cost it nothing.
  Mutation 847 drops them.
- No allowlist fragment.
- Docs: `docs/components/git-lfs.md` (when to turn it on, the hosts, the push
  caveat, a missing object with its server blocked fails the checkout, repo
  volumes not covered), the components README row, AGENTS.md (list and a
  paragraph), `docs/overview.md`'s list, CHANGELOG.
- Tests: `tests/test-git-lfs.sh` (build arg only when on, ON/OFF validation,
  the shipped default, the layer's shape and place), added to `build.sh`'s
  falsify oracle; integration case `845-git-lfs-protected-repo` on the
  `services` variant (`git-lfs=ON` added to it), against a repository made on
  the host with its object in `.git/lfs` and a pointer in the working tree,
  launched restricted: `git lfs checkout` writes the file, a plain `git
  checkout` writes it again, `git status` stays clean, a new commit stores a
  pointer and the object. Mutations: the layer skipped; `--skip-smudge`, which
  is the bug the agent hit.
