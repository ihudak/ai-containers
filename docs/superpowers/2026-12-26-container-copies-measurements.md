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

# What making a copy costs

2026-12-27, Task 3. `copy-make.sh` after its third review, on the Mac itself (M1 Max,
macOS 27.2.1, git 2.54, APFS), no container. The repository takes 422 MB: 5,806 files,
173,000 objects in one pack of 293 MB, 2,136 refs.

| | Time |
|---|---|
| a copy | 2.3 to 2.4 s, seven times |
| the same with a `node_modules` of 11,152 files | 5.1 to 5.3 s, seven times |
| the same with 3,000 `__pycache__` of three files each, beside 3,000 tracked files | 10.9 to 11.1 s, seven times |
| that one with `--no-ignored` | 2.9 to 3.1 s, six times |
| for comparison, `git clone --no-hardlinks` of it | 1.2 to 1.3 s |

Up to one second of each is spent waiting: the copy's index has to be younger than
its files by the second, or every later look at the copy reads all of them.

APFS lets a copy share the blocks of the original, so the 293 MB of history are there
after 0.04 s and take no room. A copy takes 120 MB of the disk, which are the files
that git writes anew.

What takes time is the number of ignored files, and on a Mac each one a little: one
`cp` for 9,000 small files took 14 s, eight side by side 3 s. So the script goes folder
by folder, eight at a time. With a `mkdir` and a `cp` for one folder after the other, as
it was first, the 3,000 `__pycache__` took 59 s.

Each folder is asked for its change time before its files are copied and after, so that
nothing comes along that somebody put in a file's place for a moment. For the 6,000
folders of the `__pycache__` that costs 2 to 3 s. Without it the four rows took 1.9 to
2.5, 4.3 to 5.4, 8.1 to 9.2 and 1.9 to 2.8 s on the same day. One `stat` asks for 32
folders at once; one for each would cost far more.

GNU's `cp`, where it comes
first on the `PATH`, is some ten times slower here than macOS's own.

Two other ways were measured and not taken. A `git fetch` of the refs into copied
objects took 12 s, since git asks for each ref whether its history is whole; the
script writes the refs itself. A `git clone` is faster, and is no copy: the
original's own branches come as the remote's, and settings, hooks and ignored files
stay behind.

**Linux: not measured yet.** Docker was not running. Task 11 takes the same numbers
there, on a disk that can share blocks (btrfs, XFS) and on one that cannot (ext4),
where the first copy is a full one.
