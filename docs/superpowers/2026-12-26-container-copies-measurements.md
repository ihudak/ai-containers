# Container copies: what judging a set costs

2026-12-26, Task 2 of `docs/superpowers/plans/2026-12-26-container-copies.md`.
`copy-judge.sh` at `38b2e58`, in the seed helper image (git 2.56.1), read-only,
no network, as the user. Mac: M1 Max, macOS 27.2.1, Colima 0.10.3 (8 CPUs,
16 GiB), Docker 29.5.2, the copies in `$HOME` on APFS. Linux: the same image and
VM, the copies on the VM's own disk. An empty container takes 0.11 s.

| Repository | Mac, read before | Mac, first time after the VM started | Linux |
|---|---|---|---|
| 5,806 files | 0.5 to 0.7 s | 18 s | 0.05 s |
| the same and 30,000 ignored files | 1.7 to 1.8 s | 15 s | 0.13 s |
| 50,000 files | 1.9 to 2.2 s | 70 s | 0.19 s |

The first time costs what it does because every file name passes the file sharing
between macOS and the VM once: `git status` in a container alone took 17 s then.
The VM's file cache was emptied by hand for it; it empties by itself when the VM
starts, and when other work needs the memory. Once a container has worked in a
copy, judging it takes the time of the first column (0.6 s measured).

On the Mac itself, without git and without a container, `find <copy> -cnewer <file>
-print -quit` tells whether anything at all in a copy has changed since a moment:
0.17 s for 5,806 files, 0.28 s with the 30,000 ignored ones, 0.25 s for 50,000. It
goes by the time a file's entry was changed, which nobody can set back: an edit
that kept the file's size and its date was seen.

## Decision

The limit of two seconds holds for the common case, and not for the first launch
after the VM started, which a user meets every morning. So a set is judged when
its container ends, while its files are in the cache, and the answer is kept with
the moment it was asked. A launch believes it as long as nothing in the set has
changed since, by the look above, and judges anew otherwise. And a launch that
only wants to know whether a set is free stops at the first thing it finds, the
branches first, since most sets that are not free stand on one.
