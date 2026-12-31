# A lock on git's settings in your own folder, on a Mac

**Status:** built, 2026-12-31 (`sandbox.sh`: `_git_lock()`). What the user has decided is named below.

## Why

While a container runs, `.git/config` and the other settings files of a repository are mounted
read-only over themselves. On a Mac that does not hold for a single file: the container reaches it
under another spelling (`.git/CONFIG`), and under its own name once git on the host has put a new
file in its place. The launcher puts the file back when the container ends, but until then git on
the host goes by what an agent wrote, and settings can start programs. In a container copy the files
are locked on the disk as well (`chflags uchg`, `sandbox.sh`: `_copy_lock()`), so there the gap is
closed. This does the same for the folders that a launch mounts themselves.

## What was decided

- A setting, `SANDBOX_GIT_LOCK=on|off`, **`on` by default on a Mac** (the user, 2026-12-31). It came in as `off`,
  until it had been tried with Docker Desktop as well (4.103.0, case 467). Off changes nothing.
- Machine-only, like `SANDBOX_MOUNT_TIME_CHECK`: a file that git can bring may not switch it.
- Any other value refuses the launch. On Linux `on` does nothing, and one `NOTE:` says so.

## What it costs

Measured with git 2.54.0 and a locked `.git/config`: commit, fetch, push, switch, switch -c, merge and
stash work. `git config` fails (`could not write config file .git/config: Operation not permitted`).
`git push -u` pushes, but does not remember the branch. `git branch -d` deletes the branch and warns
that its settings stay. No lock file of git's is left behind.

## How it works

1. **What is locked:** the files of `launcher_ro_files` that lie in no copy of this launch, are plain
   files of the user's, and have no lock yet. A lock that somebody else has put there is none of ours,
   and is never taken off.
2. **Several containers can have one folder.** So a file has a record of who needs its lock, in
   `~/.ai-containers/.git-locks/` (with a dot, since `git-locks` could be the name of a container
   group), one folder for each file. The first launch locks the file, each one
   adds itself, and the last one that leaves takes the lock off. A file that is locked and on record
   is ours; one that is locked and not on record is the user's.
3. **One at a time.** Each change of the records, with the locking or unlocking that belongs to it, runs under
   `/usr/bin/lockf` on one file there. The kernel gives that back when a process ends, however it ends
   (tried with SIGKILL).
4. **The record comes first,** then the lock, as with the copies. So whatever is locked by us is on
   record, also where the launcher is killed in between.
5. **A holder** is the launch's process, with the time it began (`_seed_proc`), and the name of its container.
   It counts for as long as that process lives, or docker says that the container runs. Where docker does not
   answer it counts: the lock stays, and nothing is lost by that.
6. **After a crash** the next launch on this machine, of any project, with the setting on or off, takes off the
   locks whose holders are all gone. The line that a launch prints has the command for doing it by hand.
7. **Before the lock** comes all that the launch writes or reads there itself, and after it the times of the
   mount check are taken anew (`_launcher_changed()`, `_launcher_times_put()`), since a lock changes
   a file's ctime. At the end the lock goes off before `_ro_files_restore`, which writes the files.
8. **What is said:** one line at the launch for all folders together: that git's settings are locked while the container
   runs, what does not work until then, and how to switch it off. A `NOTE:` where a file could not be locked.

## What it does not do

It locks files, not `.git/hooks`: a folder's read-only mount holds under every spelling. It does not keep git on
the host from following a link that an agent has put into `.git`. An agent cannot take the lock off from a container
(13 ways tried through Colima, for the copies).
