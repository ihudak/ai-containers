# Bugs review — 2026-12-15

- **Review date:** 2026-12-15
- **Last reviewed commit:** `949705a` (`949705abec6643b661eba9bc497295f79472162c`, main, 2026-12-15 — "Merge pull request #480 from ihudak/fix/tst69-git-config")
- **Window reviewed:** everything changed since the last whole review ([2026-11-17](2026-11-17-bugs-review.md), which stopped at `104fcc8`), so `104fcc8..949705a`: 298 non-merge commits, 297 files, 35,912 lines added and 3,708 removed. In the window: the fixes of the 2026-11-17 findings; the group's persistent `~/.cache`, `~/.local/state` and `/var/tmp`; the vault's `.obsidian` protection; the `php=`, `android-sdk=`, `expo=`, `figma=`, `google-fonts=`, `bitbucket=`, `gitlab=`, `ffmpeg=` and `tesseract=` components; the firewall's hour-long address retention (#464) and IPv6 neighbour discovery (#472); GAP-2's activation of the falsify targets; and TST-69. Pre-window code was in scope where a reviewer hit a real defect next to the window's; such findings say "Introduced: before the window".
- **Rule:** only defects present at `949705a`. A bug the window introduced and a later commit fixed is not filed. Nothing already in the 2026-10-26 or 2026-11-17 logs is filed again, nor any stated limit or closed decision there or in AGENTS.md's "Not covered" and "A limit, not mended" passages. A finding that an earlier fix left incomplete names that fix.
- **Method:** eight area reviewers on Opus 5.5, run in parallel, each with the same brief and its own scope. Each worked in a clone of its own at `949705a`, and reproduced hermetically, as the suite does: a fake `docker`, a private `HOME` and `TMPDIR`, no real container, image, volume or network. Stubs of `docker`, `curl` and `wget` that record a call and fail sat first on `PATH` throughout; they recorded only what a repro was about: the downloads RT-19's repro makes the reconciles attempt, and the `docker` calls TST-72 is about. The coordinator (Opus 5.5) then re-ran every repro in a clone of its own at `949705a`, behind the same stubs, before logging it. Two parts were checked by reading rather than re-run: BLD-12's 13.5-minute stall (the reviewer's run, in a private user and network namespace with no route out, is quoted; the coordinator checked the flags at `949705a`), and the parts each entry marks so.
- **Who picks up what:** assigned 2026-12-15 in the "Who picks up what" table of [2026-10-26-platform-issues.md](2026-10-26-platform-issues.md): every finding to the Linux agent, which can reproduce each one, except GAP-38's run on Colima, which is the Mac agent's.
- **Companion:** [2026-12-15-feature-gaps-review.md](2026-12-15-feature-gaps-review.md) (GAP-33 to GAP-38).
- **Numbering:** IDs continue the earlier series. GIT-109 stays reserved for the WSL native agent (2026-11-17 bugs review, Numbering), so this review's git findings start at GIT-110.
- **Confidence:** CONFIRMED = reproduced, or unambiguous from the code. PLAUSIBLE = strong reasoning, not reproduced (it needs a real `tcpdump`, macOS, Colima or a platform not available here); verify before fixing.
- **Citations** are by snippet, per AGENTS.md "Citing code". The repros ran in scratch directories that no longer exist; each entry describes its repro in full.

## Summary

31 bugs: 1 HIGH, 4 MEDIUM, 26 LOW. Twenty-five more are in section 9: GIT-113 (MEDIUM), found while fixing GIT-111; GIT-114 and GIT-115 (LOW), found by the second re-review of GIT-110's fix; TST-74 (MEDIUM, tests only), found running batch 3's and batch 4's full suites inside Claude Code on 2026-12-17; BLD-14 (LOW), found while fixing LNCH-37; TST-75 (MEDIUM, tests and CI), batch 4's own, found when its Tests run came back red on 2026-12-18; TST-76 (LOW, tests only), found by the review of TST-75's fix; TST-77 (LOW, tests only), found by the review of TST-76's fix; and DOC-24 and DOC-25 (LOW, review logs only), found on 2026-12-20 checking what was left open once batch 7 was merged; TST-78 and TST-79 (LOW, tests only), found by PLAT-14's Phase 6 run on a Mac on 2026-12-22; TST-80 (MEDIUM, CI) and BLD-15 (MEDIUM), found the same day in the Nightly; TST-81 (LOW, tests only), found that day in main's Tests run; TST-82 (LOW, tests only), found on 2026-12-23 running the suite for TST-81's fix; BLD-16 (LOW), found that day checking what was left open; DOC-26 (LOW), LNCH-40 (MEDIUM) and RT-24 (LOW), found that day adding the `gitlab-cli` key; DOC-27 (LOW), found on 2026-12-24 adding the `heroku-cli` key; ENV-12 (MEDIUM), found that day syncing projects on a Mac; TST-83 and TST-84 (LOW, tests only), found running the suite for its fix; and PRJ-36 (MEDIUM), found on 2026-12-29 planning the container files' own folder. With them, 56: 1 HIGH, 12 MEDIUM, 43 LOW. Twenty of the 31 were introduced before the window, at least in part: GIT-110 to GIT-112, LNCH-37, LNCH-38, PRJ-30, PRJ-31, PRJ-33, PRJ-34, REPO-33 to REPO-36, RT-19, RT-22 (in a milder form), RT-23, TST-72 (the test's calls of the host's `docker`), DOC-19, DOC-22 and DOC-23. Eight leave an earlier fix incomplete: GIT-112 (GIT-105's and GIT-108's), PRJ-32 (LNCH-31's), REPO-33 (REPO-8's and REPO-21's), RT-19 (RT-17's and RT-9's), RT-20 (RT-13's and RT-15's), RT-21 (RT-16's), TST-72 (TST-70's) and DOC-19 (DOC-3's).

### HIGH — fix first

| ID | Confidence | Summary |
|---|---|---|
| GIT-110 | CONFIRMED | a hook link, include, program or `core.hooksPath` written through `/proc/self/cwd` is judged in the launcher's own process: a repository the session makes with such a hook is named by nothing, and the host's `git commit` runs the agent's file |

### MEDIUM

| ID | Confidence | Summary |
|---|---|---|
| GIT-111 | CONFIRMED | a repository's `diff.tool` or `merge.tool` naming a path makes the host's `git difftool` or `git mergetool` source a file the agent wrote, and no launch names the key |
| REPO-33 | CONFIRMED | `reset` drops commits held only by git notes, by a ref outside branches and tags, or by a linked worktree's detached HEAD, and lists none of them |
| REPO-34 | CONFIRMED | `sync` of a path repo overwrites a volume a running container has attached `:rw`, with no in-use check, then says `:rw` copies are not updated by sync |
| REPO-35 | CONFIRMED | `reset` and `sync` of a path repo keep an edit that has the source file's length and mtime, and report the repo "reset to a clean state" |

### LOW

| ID | Confidence | Summary |
|---|---|---|
| GIT-112 | CONFIRMED | after a reboot that renumbers the device, every repository is named again as "protected by an earlier launch that did not report it", and the record grows a second copy of its lines |
| LNCH-37 | CONFIRMED | values from a committed `sandbox.env` reach the host terminal with their escape sequences |
| LNCH-38 | CONFIRMED | the `rm -rf` printed for the group's old `.cache` (and for an old `~/.rvm`) is not quoted for the shell |
| LNCH-39 | CONFIRMED | the temp, cache and Android SDK volume refusal offers `docker volume rm` for a volume labelled as another kind's or another group's |
| PRJ-30 | CONFIRMED | `group.sh` takes another prefix's repo volume and `:rwcopy` working copy for Ruby volumes, and `gc` removes them |
| PRJ-31 | CONFIRMED | `group.sh gc` exits 0 when docker refuses to remove a volume |
| PRJ-32 | CONFIRMED | `project.sh mv` carries a half-seeded working copy to its new name, and the next launch from the new place mounts it as seeded |
| PRJ-33 | CONFIRMED | `project-init.sh` accepts `$HOME` as the project path and writes the engine into `~/.ai-containers` |
| PRJ-34 | CONFIRMED | `project-init.sh` glues its registration onto a `projects.conf` whose last line has no newline |
| PRJ-35 | CONFIRMED | the image-name check of #456 accepts the seed image's name, which the loader then ignores in `sandbox.env` |
| REPO-36 | CONFIRMED | `repo.sh reindex` replaces a bind-backend registry entry with a volume of the same name, then says bind entries were left as-is |
| RT-19 | CONFIRMED | a second container of a group can make later starts of the group hang for ever by swapping a lock file for a FIFO |
| RT-20 | CONFIRMED | the RT-13 and RT-15 fixes remove a name and then open it by name, so a link a second container puts there in between is followed by root |
| RT-21 | CONFIRMED | `extract-discovery.sh` checks the hostname lists, then reads them by name after two more `docker run`s, so a swap meanwhile is followed on the host |
| RT-22 | CONFIRMED | a huge sparse list left in `.agent-blocked` holds off blocked-traffic logging and self-healing in later sessions |
| RT-23 | CONFIRMED | `ALLOW_IPV6_BYPASS=1` does not suppress the IPv6 warning box; it hides only the hint under it |
| BLD-12 | CONFIRMED | with Google's download host dropped by the firewall, each start of an `android-sdk=ON` container waits about 13.5 minutes before the shell |
| BLD-13 | CONFIRMED | the Android SDK's architecture check asks the launching shell's `uname -m`, not the docker daemon the image runs on |
| TST-72 | CONFIRMED | `tests/test-integration-lib.sh` runs the host's `docker`, and under a mutant of its target sends `docker logs`, `inspect` and `exec` to the host's daemon |
| TST-73 | CONFIRMED | a falsify ledger entry excuses a survivor no run can produce any more, and nothing can flag it as obsolete |
| DOC-18 | CONFIRMED | AGENTS.md, docs/testing.md, `verify-on-host.sh` and the workflow give oracle sizes the targets no longer have |
| DOC-19 | CONFIRMED | docs/getting-started.md and docs/multiple-projects.md say `project-init.sh` ignores its arguments; they prefill the path and the name |
| DOC-20 | CONFIRMED | docs/components/README.md says corepack's downloads in `~/.cache` are lost at exit; they persist in the group's cache volume |
| DOC-21 | CONFIRMED | AGENTS.md and docs/groups.md still count a group's Docker volumes as two or three; there can be four |
| DOC-22 | CONFIRMED | docs/repos-and-mounts.md promises a primary-branch fallback "to whatever is checked out" that the code removed |
| DOC-23 | CONFIRMED | four smaller statements no longer match the code: `make` after the build, the proxy fragment list, "every push", and AGENTS.md's SELinux callers |

## 1. Host-side launcher: git internals

### GIT-110: a hook link, include, program or `core.hooksPath` written through `/proc/self/cwd` is judged in the launcher's own process: a repository the session makes with such a hook is named by nothing, and the host's `git commit` runs the agent's file
- **Status:** FIXED (2026-12-15, Linux agent). `sandbox.sh`: `_path_walk()` ends a walk that enters `/proc` or `/dev/fd` (on Linux a link into `/proc/self`; on macOS a filesystem of its own), from any base, `/` included, as not followed (`?`); every message for such a walk says the way goes through `/proc`, which each process sees as its own (`_walk_perproc_step()`), and the host-path refusal says the same. A hook counts as one git runs when it is a regular file the launcher can execute, or a link whose way it cannot follow as git does (`_hook_runs()`), so the check after the session and the first protection name it; a dangling link is no hook (G27), nor is one to `/dev/null`, while a link that loops is counted, as one the launcher cannot follow. The plan's review found the class wider: a `.git` file's `gitdir: /proc/self/cwd/.x` (or through a link to `/proc`, or past `/` with `..`) left the git directory git uses unprotected, and the host's `git status` ran its fsmonitor. So `_git_ptr_read()` refuses a `gitdir:`, `commondir` or linked worktree's `gitdir` whose way goes through `/proc` or `/dev/fd`, or cannot be followed to its end (the review of the fix padded one past the walk's 256 steps with slashes, and the host's `git status` ran the fsmonitor; the full suite then found a gitdir padded with 300 `./` and one through a link loop refused, both ways git takes or cannot use, so `.` and empty steps have a budget of their own, 1024, and a way past 40 links that the kernel cannot follow either is let be, G290; the second re-review found that budget let forty padded links cost 44 s a walk and end at a 41st link the exemption let through, so what is left to walk is cut at 8192 bytes after each link, at the directory, G344), and `_git_wt_perproc()` a `core.worktree` so written; git writes no such path. `tests/test-git-internals-ro-reports.sh` G337 to G339 and `tests/test-git-internals-ro-reads.sh` G342, each seen failing against the unfixed launcher. Was: OPEN (filed 2026-12-15).
- **Severity:** HIGH. The reviewer filed it MEDIUM, beside GIT-39 and GIT-42. The coordinator raised it: for a repository the session makes, the `WARNING:` after the session is the only protection there is, and this passes it, the first protection and every later launch in silence, while an everyday `git commit` runs the agent's file.
- **Confidence:** CONFIRMED
- **Location:** `sandbox.sh`: `_path_walk()`, `_readlink_exact t "$cur/$c" || return 0`; `sandbox.sh`: `_link_walk()`; `sandbox.sh`: `_git_runs()`, whose hook test read `-f` and `-x` from the launcher's own directory (the fix moved it to `_hook_runs()`)
- **Introduced:** before the window (`62f80a8a`, the walk; `71217415`, `_git_runs()`), next to the window's GIT-106 and GAP-15 work.
- **What happens:** git resolves `/proc/self/cwd` in its own process, where it is the checkout the agent writes. The launcher resolves the same path in its helpers: `/proc/self` is then the pid of a `readlink` child that has already exited, so the walk ends at a `/proc/<pid>/cwd/…` that does not exist, which `_walk_exposed()` finds in no mount; and `_git_runs()` tests the hook's `-x` from the launcher's own working directory. Three shapes, each run:
  - **A hook.** The session makes a repository `h` whose `.git/hooks/pre-commit` is a link to `/proc/self/cwd/evil.sh`. It is not named after the session, at its first protection, or at any later launch: one line names it, its `READ-ONLY:` line. The control, h2, whose hook links to ../../evil.sh, is named after the session (its `WARNING:`) and in five lines of the next launch (the first protection's hooks `NOTE:`, its `READ-ONLY:` line, the link `NOTE:`). The host's `git commit` in `h` ran the agent's evil.sh.
  - **An include.** `include.path=/proc/self/cwd/.gitx` is named once, among the keys at the first protection; no later launch gives the "includes …, which the agent can redirect" `WARNING:` that the control `../.gitx` gets at every launch. A later session wrote `.gitx` with a `core.fsmonitor`, nothing was said, and the host's `git status` ran it.
  - **A program or hooks path.** `core.fsmonitor=/proc/self/cwd/evil.sh`, `/proc/self/root<path>/evil.sh` and `core.hooksPath=/proc/self/cwd/.hooks` get no `NOTE:` at any launch; a relative ./evil.sh gets one at each.
- **Repro:** (script kept nowhere; rebuild from this)
  ```
  source tests/lib-git-internals-ro.sh      # TMPDIR set to a scratch directory
  launch ..; export P="$PROJ" T="$TMP"
  FAKE_SESSION='mkdir -p "$P/h" && cd "$P/h" && git init -q . && printf "#!/bin/sh\necho RAN > %s/ran\n" "$T" > evil.sh && chmod +x evil.sh && ln -s /proc/self/cwd/evil.sh .git/hooks/pre-commit' launch ..
  grep -c '/proj/h/' "$ERR"                 # 0: the check after the session says nothing
  launch ..; grep -c '/proj/h/' "$ERR"      # 1: its READ-ONLY line only
  ( cd "$PROJ/h" && echo x > f && git add f && git -c user.name=u -c user.email=u@x commit -qm x ); cat "$TMP/ran"   # RAN
  ```
- **Expected:** AGENTS.md: the check after the session names "each git directory new since launch … whose config or hooks make git run something"; an include that leads somewhere the agent can write "gets a `WARNING:`: git reads the included file as part of the config"; a program or a hook link the agent can change, or the way to it, gets a `NOTE:`. docs/security.md promises the same.
- **Suggested fix:** in `_path_walk()` and `_link_walk()`, end a walk that enters `/proc` or `/dev/fd` (which also covers `/dev/stdin` and the like) as not followed, judged as a way the agent can change; in `_git_runs()`, count a hook that is a link as one git may run, whatever `-x` says from the launcher's directory.

### GIT-111: a repository's `diff.tool` or `merge.tool` naming a path makes the host's `git difftool` or `git mergetool` source a file the agent wrote, and no launch names the key
- **Status:** FIXED (2026-12-15, Linux agent). `diff.tool`, `merge.tool`, `diff.guitool` and `merge.guitool` are among the keys a launch names (`_git_prog_keys`), as is `mergetool.<tool>.layout` (GIT-113, found by the plan's review). A value with no `/`, a tool git ships, is not named (`_git_exec_keys()`); one with a `/` is named after the session and at the first protection, and at each launch as not judged: git resolves it under its own `mergetools` directory, never the checkout (`_git_prog()`). `svn.authorsProg` (judged as a path only where it is an absolute one of characters the shell takes as they are: git-svn hands any other to the shell, and `/usr/bin/true;./evil.sh` ran the evil.sh beside it, found by the review of the fix) and `instaweb.modulePath` (an absolute path, else not judged) are named too. `tests/test-git-internals-ro-reports.sh` G340, seen failing against the unfixed launcher; a plain tool name and layout are named nowhere. Was: OPEN (filed 2026-12-15).
- **Severity:** MEDIUM. GIT-34 was the same class: a key that runs a program, missing from the list.
- **Confidence:** CONFIRMED
- **Location:** `sandbox.sh`: `_git_prog_keys='core\.(fsmonitor|sshcommand`; `sandbox.sh`: `_git_exec_keys()`; `sandbox.sh`: `_git_runs()`
- **Introduced:** before the window (`809ee06e`, the key list, GIT-42). The window extended it for git-lfs (`49c4f0c1`, GAP-16) without these keys.
- **What happens:** git's `git-mergetool--lib` sources `$MERGE_TOOLS_DIR/$tool` whenever that file exists, before any prompt, with `-y` or without. The tool's name comes from `diff.tool`, `merge.tool`, `diff.guitool` or `merge.guitool`, and the repository's value wins over the user's own; `../../../../../../../../../../../..<absolute path>/evil.sh` reaches any file. None of the four keys is in the lists the launcher reads, so a repository the session makes holding only them is not named after the session, and its first protection prints its `READ-ONLY:` line and nothing else. The host's `git difftool -y` after an edit sourced the agent's file; the reviewer saw `git mergetool` after a real conflict do the same.
- **Repro:** through `tests/lib-git-internals-ro.sh`: a session runs, in a new repository `$P/sub` holding a committed evil.sh that writes `$T/ran`, `git config diff.tool "../../../../../../../../../../../..$P/sub/evil.sh"` and the same for `merge.tool`. The check after the session prints nothing about `sub`, and the next launch only its `READ-ONLY:` line. On the host: `echo b > "$PROJ/sub/f"; ( cd "$PROJ/sub" && git difftool -y )`, then `$TMP/ran` holds `SOURCED`.
- **Expected:** AGENTS.md: the first protection names "the keys its config already sets that make git run a program", and the check after the session names a new repository "whose config or hooks make git run something".
- **Suggested fix:** add `(diff|merge)\.(gui)?tool` to `_git_prog_keys`, and judge such a value where git resolves it: under git's own `mergetools` directory (`$(git --exec-path)/mergetools`), not the checkout. No tool git ships has a `/` in its name, so the simplest sound rule names any such value holding `/`, at the first protection and after the session, as one that can run a file of the agent's. The reviewer also names `instaweb.modulePath` and `svn.authorsProg`, read in git's source but not run here, as worth the same look.

### GIT-112: after a reboot that renumbers the device, every repository is named again as "protected by an earlier launch that did not report it", and the record grows a second copy of its lines
- **Status:** FIXED (2026-12-15, Linux agent). `_git_id_split()` gives the inode alone as an identity's head, so `_git_id_same()`, `_git_rec_index()` and `_git_rec_has()` compare the inode and birth time, never the device; the check after the session still compares the whole identity (`_git_launch_seen`), which must tell two directories of one boot apart. G336's vectors that pinned the device now say the opposite. `tests/test-git-internals-ro-index.sh` G341, seen failing against the unfixed launcher. Was: OPEN (filed 2026-12-15).
- **Severity:** LOW. The message is false and repeated, which teaches a user to skip the first-protection `NOTE:`.
- **Confidence:** CONFIRMED, with the reboot simulated by rewriting the device in the record.
- **Location:** `sandbox.sh`: `_git_id_same()`, `[[ "$_gim_ha" == "$_gim_hb" && "$_gim_sa" == "$_gim_sb" ]] || return 1`; `sandbox.sh`: `_git_reported()`, `_git_rec_has "${3:-$(_git_ident "$1")}" "${2:+$2:}$p"`
- **Introduced:** before the window: the record's lookups compared the whole identity `_git_ident()` gives, device included, from the start. GIT-105's fix (`49c4f0c1`) left the device out of the scan's own comparison and GIT-108's (`d0eadf69`) kept it in these lookups, so both left this open; LNCH-36's `obs` lines leave it out because, as `sandbox.sh` says, every plugin would be named again after a reboot.
- **What happens:** every "named once" lookup (keys and hooks, `al:`, `wt:`, `push:`) compares the head of the identity, which holds the device. On the hosts GIT-105 names (a WSL disk, LVM, btrfs, APFS) a reboot renumbers it, so after one every repository whose config sets a key is named again, with a reason that is not true, and a second set of lines is written beside the first.
- **Repro:** through `tests/lib-git-internals-ro.sh`, with `git -C "$PROJ" config core.hooksPath .husky/_` set on the host: launch twice (the second prints the per-launch `core.hooksPath` `NOTE:` and no "protected by an earlier launch" one); rewrite the first field of each git line of `~/.ai-containers/git-reported.conf` (`awk '$1 ~ /^[0-9]+$/ { $1 = $1 + 1000 } { print }'`); launch 3 prints `NOTE: /workspace/proj/.git was protected by an earlier launch that did not report it, and its config sets … core.hookspath`, and the record goes from 2 lines to 4.
- **Expected:** by analogy with AGENTS.md's read of the record by path (`_git_rec_add()`), which knows a git directory "by its inode and birth time, not its device, which is another number after a reboot on some hosts": what has been named once stays named across a reboot.
- **Suggested fix:** compare without the device in `_git_rec_has()` and `_git_rec_index()`, as the scan's comparison does.

## 2. Host-side launcher: mounts, group volumes and messages

### LNCH-37: values from a committed `sandbox.env` reach the host terminal with their escape sequences
- **Status:** FIXED (2026-12-17, Linux agent). `CONTAINER_NAME`, `SELINUX_LABEL`, the three `CONTAINER_MEMORY` values and the group name are rendered for the terminal (`_term()`, `_ac_term()`). `tests/test-container-name.sh` launches once per portable key, read from `env_key_portable()`, with ESC and BEL in its value, and no byte of either may reach stderr; it named exactly these six before the fix. `CONTAINER_NAME` is not checked against docker's name pattern: docker refuses such a name before anything runs, so the print was the only harm. The review of the fix found more: `SANDBOX_GIT_MAX` and `SANDBOX_LAUNCHER_MAX` were printed by `%q`, which passes a bidi override in a UTF-8 locale (now `_q()`), and `IMAGE_NAME` raw in `seed_workcopy_volume()` and `extract-discovery.sh` (now rendered); and since no list of prints stays whole, `load_env_defaults()` now refuses a `sandbox.env` value holding a control or bidi character by its key, before anything prints it (`tests/test-sandbox-env.sh`). The sweep's value carries U+202E too.
- **Severity:** LOW. The launcher's twin of PRJ-15.
- **Confidence:** CONFIRMED for `CONTAINER_NAME` and `SELINUX_LABEL`; PLAUSIBLE (read) for the `CONTAINER_MEMORY` warnings and the group-name error.
- **Location:** `sandbox.sh`: `printf 'Container name: %s\n' "$container_name" >&2`; `sandbox-common.sh`: `printf 'ERROR: SELINUX_LABEL=%s — expected auto, disable or keep.\n' "$SELINUX_LABEL" >&2`; read only: `sandbox.sh`: `WARNING: CONTAINER_MEMORY="%s" is not a recognised memory value; skipping memory validation.` and `sandbox-common.sh`: `Invalid AI_CONTAINER_GROUP='$name'`
- **Introduced:** before the window (`d139e5bf`, the container name). The window's `e4b1366d` passes the same value into the container as `AI_CONTAINER_NAME`.
- **What happens:** these keys are portable, so whoever can commit to the project chooses them, and the launcher prints them as they are. With `CONTAINER_NAME=x<ESC>]0;PWNED<BEL><ESC>[2Ky` in `sandbox.env`, `od -c` of the launcher's stderr shows `Container name: x 033 ] 0 ; P W N E D \a 033 [ 2 K y`, before docker runs (a real docker then refuses the name). A `SELINUX_LABEL` holding `<ESC>[31m` comes out raw in the refusal, before anything else runs.
- **Repro:** a project copy of the engine under a private `HOME`, a fake `docker` that records `run`; `printf 'CONTAINER_NAME=x\033]0;PWNED\007\033[2Ky\n' > sandbox.env`; `./sandbox.sh restricted .. 2>err`; `grep -a 'Container name' err | od -c`.
- **Expected:** a value read from a committed file is rendered for the terminal, as `_term()` does for paths (LNCH-3, PRJ-15).
- **Suggested fix:** print these through `_term()` or `_ac_term()`; and check `CONTAINER_NAME` against docker's name pattern in `env_value_portable()`.

### LNCH-38: the `rm -rf` printed for the group's old `.cache` (and for an old `~/.rvm`) is not quoted for the shell
- **Status:** FIXED (2026-12-17, Linux agent). Both are quoted by `_ac_q()` in `sandbox-common.sh`, which runs `printf %q` in the C locale, which writes every control and non-ASCII byte as `$'\NNN'` (bash 5.1 to 5.3, measured), so the line pastes as one operand. Tests: `tests/test-cache-volume.sh` (a HOME with a space) and `tests/test-rvm-volume.sh` (a group root with a space) read the printed line back as words.
- **Severity:** LOW
- **Confidence:** CONFIRMED
- **Location:** `sandbox-common.sh`: `printf 'engine still use it. Once none does, remove it:\n  rm -rf %s\n' "$(_ac_term "$old")" >&2`; `sandbox-common.sh`: `printf 'Migrated. The old directory is now unused; remove it when satisfied:\n  rm -rf %s\n' "$legacy" >&2`
- **Introduced:** `2e42fb6f` (the cache line); before the window (the rvm line).
- **What happens:** with `HOME=".../my home"`, the launch that copies the old `.cache` prints `rm -rf .../my home/.ai-containers/default/.cache`. Pasted, that hands `rm` two operands, `.../my` and the relative `home/.ai-containers/default/.cache`. `_ac_term` also turns a control character into `?`, a glob character in a pasted command. The `.var-tmp` `NOTE:` printed beside it is quoted (`my\ home`). `tests/test-cache-volume.sh` pins the unquoted line (`rm -rf $G/.cache`).
- **Repro:** a launch under `HOME="$W/my home"` with `$HOME/.ai-containers/default/.cache/qmd/index` present and a fake `docker`; the printed line, read back with `eval "set -- ${line#  rm -rf }"`, is two words.
- **Expected:** a destructive command the user is told to paste names exactly the folder meant, as the launcher's `_q()` makes sure of everywhere else.
- **Suggested fix:** quote both with `printf %q` (or move `_q()` into `sandbox-common.sh`), and update the test's expected line.

### LNCH-39: the temp, cache and Android SDK volume refusal offers `docker volume rm` for a volume labelled as another kind's or another group's
- **Status:** FIXED (2026-12-15, Linux agent). `_group_volume_ensure()` reads the other kinds' labels (`_group_volume_other_kind()`, a repo volume's too) and offers `docker volume rm` only for a volume with no label at all; a labelled one gets `rvm_volume_ensure()`'s advice. `group.sh`'s `_vol_not_ours()` names another kind's label too, so `_foreign_say()` offers no `rm` for it. `tests/test-cache-volume.sh` (another group's label, and a temp, Android SDK, Ruby and repo volume's at the cache name), `tests/test-vartmp-volume.sh` and `tests/test-group-lifecycle.sh` (`rm` and a cache or Ruby label at the temp name); seen failing first. Was: OPEN (filed 2026-12-15).
- **Severity:** LOW. It needs nested `REPO_VOLUME_PREFIX` values (REPO-11's shape); the launch is refused, so nothing is mounted, but the advice, followed, removes another prefix's live volume.
- **Confidence:** CONFIRMED
- **Location:** `sandbox-common.sh`: `_group_volume_ensure()`, `printf '       it is needed, clear the way with:\n         docker volume rm %s\n' "$_gve_vol" >&2`
- **Introduced:** `16b5f869` (the temp volume), widened by `2e42fb6f` (cache) and `a9aaf4ad` (Android SDK).
- **What happens:** the refusal reads only the label of the kind it wants. (a) Prefix `ai-containers-cache-x` made group `g`'s temp volume, `ai-containers-cache-x-vartmp-g` (label `ai-containers.vartmp-group=g`); group `x-vartmp-g` launches on the default prefix and is told the volume "has no cache volume label", was "made some other way: by a container started with -v", and to run `docker volume rm ai-containers-cache-x-vartmp-g`. (b) A volume `ai-containers-vartmp-x-vartmp-g` labelled `vartmp-group=g`: the refusal says it belongs to group "g", "under another REPO_VOLUME_PREFIX or by hand", and still offers `docker volume rm`. `rvm_volume_ensure()` reads all four labels and advises another group name or `REPO_VOLUME_PREFIX`; `group.sh`'s `_foreign_say()` offers no `rm` for a labelled volume. `group.sh`'s `_vol_not_ours()` has the blind spot of (a) for temp and cache too.
- **Repro:** a fake `docker` with the tests' `tests/lib-fake-docker-volume.sh`; `volume create --label ai-containers.vartmp-group=g ai-containers-cache-x-vartmp-g`; `AI_CONTAINER_GROUP=x-vartmp-g ./sandbox.sh restricted ..` → the refusal above, rc 1.
- **Expected:** AGENTS.md, for `group.sh rm`: such a volume is named and left, "with no `docker volume rm` to offer, since it is most likely that group's under its own prefix, in use there".
- **Suggested fix:** read the other kinds' labels as `rvm_volume_ensure()` does, and offer `docker volume rm` only for a volume that carries none of them; otherwise give `rvm_volume_ensure()`'s advice.

## 3. Host lifecycle scripts (group.sh, project.sh, init)

### PRJ-30: `group.sh` takes another prefix's repo volume and `:rwcopy` working copy for Ruby volumes, and `gc` removes them
- **Status:** FIXED (2026-12-15, Linux agent). A volume carrying `ai-containers.repo` or `ai-containers.workcopy` is no Ruby volume: `group.sh`'s `_vol_group()` and `_vol_not_ours()` ask `_vol_kind_said()`, which names any other kind's label (temp, cache, Android SDK, Ruby, repo), and `sandbox-common.sh`'s `rvm_volume_ensure()` refuses it. `tests/test-group-lifecycle.sh` (`list`, `gc`, `gc --all`, `rm`) and `tests/test-rvm-volume.sh`; seen failing first. Was: OPEN (filed 2026-12-15).
- **Severity:** LOW. It needs a nested `REPO_VOLUME_PREFIX` of the form `<prefix>-rvm-<x>`, but what it removes can be a working copy holding unpushed commits, with no risk listing.
- **Confidence:** CONFIRMED for `list` and `gc`; PLAUSIBLE (read) for `group.sh rm` and the launch.
- **Location:** `group.sh`: `_vol_group()`, `[[ -n "$g" ]] || g="${2#"${repo_volume_prefix}"-rvm-}"`; `group.sh`: `_vol_not_ours()`; read only: `sandbox-common.sh`: `rvm_volume_ensure()`
- **Introduced:** the name fallback, before the window. The window's guards against nested prefixes (`69485d7a`, `544b1244`, `4d253caf`, `a9aaf4ad`) exclude a volume with a temp, cache or Android SDK label, but not one with `ai-containers.repo` or `ai-containers.workcopy`.
- **What happens:** under the default prefix the Ruby volumes are every `ai-containers-rvm-*`. Prefix `ai-containers-rvm-x`'s base volume `ai-containers-rvm-x-repo-app` and its working copy `ai-containers-rvm-x-repo-app--wc-proj_1` carry none of the excluded labels, so each is read as an unlabelled Ruby volume of a group (`x-repo-app…`) that has no directory: an orphan. `list` names both as orphaned Ruby volumes; `gc --yes` removed the working copy, which carries this home's `ai-containers.owner`; `gc --all --yes` removed the base volume. From the code: `group.sh rm x-repo-app` would remove the base volume, and a launch of group `x-repo-app` would mount it as `~/.rvm`.
- **Repro:** `tests/test-group-lifecycle.sh`'s own fake `docker`; a base volume labelled `ai-containers.repo=app` and a working copy labelled `ai-containers.workcopy=1`, `ai-containers.repo=app` and this home's owner, named as above; `group.sh gc --yes` → `Removed ai-containers-rvm-x-repo-app--wc-proj_1`, rc 0; `gc --all --yes` → `Removed ai-containers-rvm-x-repo-app`, rc 0.
- **Expected:** AGENTS.md says that `group.sh` "never touches repo volumes (global, `repo.sh` owns them)".
- **Suggested fix:** treat a volume carrying `ai-containers.repo` or `ai-containers.workcopy` as no Ruby volume in `_vol_group()`, `_vol_not_ours()` and `rvm_volume_ensure()`, as the temp, cache and Android SDK labels already are.

### PRJ-31: `group.sh gc` exits 0 when docker refuses to remove a volume
- **Status:** FIXED (2026-12-15, Linux agent). `cmd_gc()` counts each volume docker would not remove, names it with the `docker ps -a --filter volume=` that shows what holds it, and exits 1. `tests/test-group-lifecycle.sh` checks the status; seen failing first. Was: OPEN (filed 2026-12-15).
- **Severity:** LOW
- **Confidence:** CONFIRMED
- **Location:** `group.sh`: `cmd_gc()`, whose removal loop only warned when `docker volume rm` failed (the fix counts each and exits 1)
- **Introduced:** before the window (`08ea7991`, Ruby volumes); the window copied it to the temp, cache and Android SDK volumes (`1b78ebd4`, `4d253caf`, `a9aaf4ad`).
- **What happens:** `gc` looks for users with `docker ps` without `-a`, so a stopped container that references the volume is not seen; `docker volume rm` then fails, and `gc` prints `WARNING: could not remove <volume>`, with no reason and nothing to do, and exits 0. Its status is non-zero only when a volume's labels could not be read. The test `gc warns about a volume it could not remove` checks the message and not the status.
- **Repro:** the test's fake `docker`; an orphaned Ruby volume of this home's with a `.rmfail` marker; `group.sh gc --yes` → the `WARNING:`, rc 0, the volume still there.
- **Expected:** REPO-31 fixed this class in `repo.sh gc`, and `group.sh rm` already ends `(( failed == 0 )) || exit 1`.
- **Suggested fix:** count the failures, name each kept volume with `docker ps -a --filter volume=<volume>` as the way to see what holds it, and exit 1; check the status in the test.

### PRJ-32: `project.sh mv` carries a half-seeded working copy to its new name, and the next launch from the new place mounts it as seeded
- **Status:** FIXED (2026-12-15, Linux agent). The seeding record's helpers (`_seed_proc()`, `_seed_rec_state()`, and `seed_record_path()`, new) moved from `sandbox.sh` to `sandbox-common.sh`; `cmd_mv()` judges each copy it would carry as a launch does: one still being seeded refuses the move, and one whose seeding was cut short stays where it is, with why, so the next launch from the new place seeds a fresh one. `tests/test-project-mv.sh`, and `tests/test-project-tool.sh`, which reads a record computed in the test on its own, so a damaged helper is not its own oracle (the review of the fix); seen failing first. Was: OPEN (filed 2026-12-15).
- **Severity:** LOW. LNCH-31's fix left incomplete.
- **Confidence:** CONFIRMED for `mv`; the launch's half is read from `seed_workcopy_volume()`.
- **Location:** `project.sh`: `cmd_mv()`, which reads nothing under `~/.ai-containers/.seeding/`; `sandbox.sh`: `seed_workcopy_volume()`
- **Introduced:** `dbe100f7` and `8180e8f6` (LNCH-31's fix).
- **What happens:** LNCH-31 marks a working copy whose seeding never finished (a host reboot, a stopped VM, a `kill -9`) with a record named after the volume. `mv` copies such a volume to the name the new launch directory gives it, checks the copy against the old one (they match), removes the old volume and leaves the record under the old name. The new name has no record, so `seed_workcopy_volume()` takes the volume as seeded and the next launch from the new place mounts the partial checkout, where git shows the missing files as deletions.
- **Repro:** `tests/lib-project-tool.sh`'s world: a project `alpha` with a working copy `ai-containers-repo-app--wc-1` holding partial data and the record `~/.ai-containers/.seeding/unknown/ai-containers-repo-app--wc-1` (`999999 12345`); `project.sh mv alpha new --yes` → `OK: moved project …`; the new volume exists with the partial data, and the record is still under the old name.
- **Expected:** AGENTS.md, LNCH-31: while a seeding record is left, "no launch mounts the volume".
- **Suggested fix:** in `cmd_mv()`, refuse, or drop and seed again, a working copy that has a seeding record whose launcher is gone (or carry the record to the new name); let `rm` and `gc` drop a stale record.

### PRJ-33: `project-init.sh` accepts `$HOME` as the project path and writes the engine into `~/.ai-containers`
- **Status:** FIXED (2026-12-15, Linux agent). `init_dest_refused()` refuses, at the path prompt and before anything is written, a project whose `.ai-containers` is, holds or lies in `~/.ai-containers` or holds the engine, by physical paths, as `project.sh: _prj_guard()` does. `tests/test-project-init.sh` (`$HOME`, a directory inside `~/.ai-containers`, a HOME with no `~/.ai-containers` yet, a HOME inside the project's `.ai-containers`, and an engine that is the project's `.ai-containers`); seen failing first. Was: OPEN (filed 2026-12-15).
- **Severity:** LOW
- **Confidence:** CONFIRMED
- **Location:** `project-init.sh`: `dest="${project_path}/.ai-containers"`, with no guard; compare `project.sh`: `_prj_guard()`
- **Introduced:** before the window. `project.sh`'s guard came with `4bb77a42`; `project-init.sh` never got one.
- **What happens:** `~` as the project path makes the project's `.ai-containers` the groups root. The engine's files, `sandbox.env`, `sandbox.local.env`, `runme.sh` and the `allowlist-*.d`, `tools.d` and `services.d` directories are written into it. `group.sh list` then shows `allowlist-cidrs.d`, `allowlist-domains.d`, `allowlist-proxy-domains.d`, `services.d` and `tools.d` as groups, and `project.sh rm ~` refuses, since the setup "is, holds or lies in" `~/.ai-containers`, and says to remove the line from `projects.conf` by hand. The engine's files have to be picked out of the groups root by hand.
- **Repro:** an engine copy under a private `HOME`; `printf '%s\n\n\n\n\n\n\n\n\n\n' "$HOME" | bash project-init.sh` → rc 0; `ls ~/.ai-containers` lists the engine; `group.sh list` as above.
- **Expected:** `project-init.sh` refuses what `project.sh rm` and `mv` refuse: a project at `$HOME`, or one whose `.ai-containers` is, holds or lies in `~/.ai-containers`.
- **Suggested fix:** run the same check as `_prj_guard()` before the first write.

### PRJ-34: `project-init.sh` glues its registration onto a `projects.conf` whose last line has no newline
- **Status:** FIXED (2026-12-15, Linux agent). A newline is written first when `projects.conf` is not empty and does not end in one. `tests/test-project-init.sh`; seen failing first. Was: OPEN (filed 2026-12-15).
- **Severity:** LOW
- **Confidence:** CONFIRMED
- **Location:** `project-init.sh`: `printf '%s\n' "$project_path" >> "$projects_conf"`
- **Introduced:** before the window (`e979b0df`).
- **What happens:** a `projects.conf` edited by hand and saved without a final newline ends `/…/old`; init then writes `/…/old/…/newproj`, one line. Both projects stop being registered: sync skips the line as "directory not found", the report shows "path does not exist", `project.sh rm` and `mv` say "not a registered project", and `project.sh gc` offers to drop the line. `project.sh`'s own add handles a missing final newline.
- **Repro:** `printf '%s' "$W/old" > projects.conf`; init a project at `$W/newproj` → rc 0, `Registered …/newproj`; `cat -A projects.conf` is one line, the two paths glued.
- **Suggested fix:** add a newline first when the file is not empty and does not end in one, or register through `project.sh`'s helper.

### PRJ-35: the image-name check of #456 accepts the seed image's name, which the loader then ignores in `sandbox.env`
- **Status:** FIXED (2026-12-15, Linux agent). `valid_image_name()` refuses the seed image's repository (`ai-containers-seed`, or `REPO_SEED_IMAGE`'s, normalised as `_image_repo()` normalises it); `project-init.sh` does not source `sandbox-common.sh`, so `tests/test-project-init.sh` checks that the two agree on a set of names, with and without `REPO_SEED_IMAGE`; seen failing first. Was: OPEN (filed 2026-12-15).
- **Severity:** LOW
- **Confidence:** CONFIRMED
- **Location:** `project-init.sh`: `valid_image_name()`; `sandbox-common.sh`: `env_value_portable()`
- **Introduced:** `aaac2840` (#456).
- **What happens:** the wizard accepts `ai-containers-seed` and `ai-containers-seed:latest` and writes them to `sandbox.env`. Every load then prints `WARNING: ignoring IMAGE_NAME=… — from a shared sandbox.env it must stay inside the project (not the seed image, not a registry name)`, and the project falls back to the default `ai-sandbox`, which other projects may share. The function's own comment says it takes only the kind of name `env_value_portable IMAGE_NAME` takes. A `REPO_SEED_IMAGE`'s name is accepted the same way.
- **Repro:** `source project-init.sh; valid_image_name ai-containers-seed && echo accepted` → `accepted`; `load_env_defaults` of a `sandbox.env` holding it → the `WARNING:`, `IMAGE_NAME` unset.
- **Suggested fix:** have `valid_image_name()` call `env_value_portable IMAGE_NAME` too.

## 4. Repo volumes

### REPO-33: `reset` drops commits held only by git notes, by a ref outside branches and tags, or by a linked worktree's detached HEAD, and lists none of them
- **Status:** FIXED (2026-12-15, Linux agent). `repo-git-reset.sh`'s `inspect` emits `REF|<name>|<unpushed>` for every ref outside `refs/heads`, `refs/tags`, `refs/remotes` and the stash (`volume_other_refs()`), a linked worktree's own refs under `worktrees/<id>/refs` included, and `?` for one that names no commit (the review of the fix found both passed over or called safe; remote-tracking refs, which it also asked about, are not listed, the fresh clone bringing origin's back and another remote's going: listed, every branch squash- or rebase-merged and deleted (or deleted unmerged) read as unpushed work, and counting them made `inspect` slow, so `docs/repos-and-mounts.md` names them as not listed instead), and `WTHEAD|<worktree>|<unpushed>` for each linked worktree's detached HEAD, fifty of each and then a count; `repo.sh`'s summary lists them and counts at risk each with commits on no remote, or an unknown count, and `project.sh` counts them as it counts branches. `tests/test-repo-git-reset.sh` (real git: a note, a `refs/wip/save`, packed and loose, a keep ref on a pushed commit, a worktree's detached commit and its `refs/worktree/save`, a blob ref, no remote-tracking ref; the stash never a `REF`; both caps), `tests/test-repo-destructive.sh` and `tests/test-project-rm.sh`; each seen failing first. Was: OPEN (filed 2026-12-15).
- **Severity:** MEDIUM
- **Confidence:** CONFIRMED
- **Location:** `repo-git-reset.sh`: `cmd_inspect()`; `repo.sh`: `collect_inspections()`; `project.sh`: `nothing at risk: every branch pushed, no stash`
- **Introduced:** before the window. REPO-8 named notes among the losses, and its fix added the stash and tags only; REPO-21's fix covers the main HEAD only. Both are left incomplete.
- **What happens:** a volume holds a note (`git notes add`), a commit held only by `refs/wip/save`, and a commit on a linked worktree's detached HEAD (`.git/worktrees/wt/HEAD`, its checkout outside the volume). `inspect` prints `PRIMARY|main`, `BRANCH|main|0|current`, `WORKTREE|clean` and `END|inspect`, nothing else, so the summary before the question names nothing at risk and `reset` exits 0 with the three commits gone. `project.sh`, reading the same records, calls such a working copy "nothing at risk" and removes it. The helper knows these refs hold work: `pull` already refuses them (`other_ref()`, and `.git/worktrees`).
- **Repro:** (rebuild from this; under an empty global git configuration, give the commits an identity) a bare remote with `main` pushed; `git clone remote.git vol`; `git -C vol notes add -m x HEAD`; commit, `git -C vol update-ref refs/wip/save HEAD`, `git -C vol reset -q --hard HEAD~1`; `git -C vol worktree add -q --detach "$T/wt" HEAD`, commit there, remove `$T/wt`; `AI_REPO_URL=remote.git bash repo-git-reset.sh inspect vol` prints the four records above; `AI_REPO_URL=remote.git bash repo-git-reset.sh reset vol main` → rc 0 (without `AI_REPO_URL` the helper refuses: no recorded URL); `git -C vol cat-file -e <oid>` fails for all three.
- **Expected:** docs/repos-and-mounts.md: "git notes and the repo's own config go with the branches", and "The summary before the question lists each of them that holds work on no remote"; AGENTS.md lists "the commits of a detached HEAD".
- **Suggested fix:** have `inspect` emit a record for notes and for other refs, as `other_ref()` finds them, counted like branches, and one for each detached `.git/worktrees/*/HEAD`; render them at risk in `collect_inspections()` and `project.sh`; test it in `tests/test-repo-git-reset.sh`.

### REPO-34: `sync` of a path repo overwrites a volume a running container has attached `:rw`, with no in-use check, then says `:rw` copies are not updated by sync
- **Status:** FIXED (2026-12-15, Linux agent). `sync_from_path()`, which `sync` and `reset` of a path repo both run, refuses while a running container mounts the volume read-write, as the git helper does, and where docker cannot say (`docker_volume_mounted_rw()` answers 2, which both callers, this and `git_helper_run()`, refuse on: the review of the fix found a failed listing read as "none"); the NOTE after `sync` says a `:rw` attachment is the base volume itself, which `sync` updates, and is printed only after a volume-backed repo was synced. The mirror itself stays, as docs/repos-and-mounts.md describes it. `tests/test-repo-destructive.sh` 1b, seen failing first. Was: OPEN (filed 2026-12-15).
- **Severity:** MEDIUM
- **Confidence:** CONFIRMED (the program run on the host with a real `rsync`; the messages from `repo.sh sync` against the tests' fake `docker`)
- **Location:** `repo.sh`: `sync_from_path()`, and `_sync_path_prog`'s mirror; `repo.sh`: `cmd_sync()`, whose NOTE said `:rw` copies are not updated by sync (the fix rewrote it); compare `repo.sh`: `git_helper_run()`, which refused a volume a running container mounts read-write
- **Introduced:** before the window (`c0944113`). The window reworked `cmd_sync()` (REPO-24) and kept the `NOTE:`.
- **What happens:** the mirror itself is documented: docs/repos-and-mounts.md calls a path repo's sync "an `rsync -a --delete` mirror" and says `:rw` on a volume-backed repo "writes to the shared base". Two things around it are wrong. `:rw` attaches the base volume itself, not a working copy (path repos are volumes by default on macOS), yet after `OK: app synced.` `sync` prints the `NOTE:` that `:rw` copies are not updated, so a user who just lost the agent's edits, new files, uncommitted work and the commits it made in the volume's `.git` is told they were left alone. And the git branch refuses while a running container mounts the volume read-write (`git_helper_run()`), while the path branch makes no such check, so `sync --all`, the documented start-of-day command, rewrites the files under a session in progress.
- **Repro:** a path source with one commit; a volume seeded from it (`cp -a`) in which, at least a second later (rsync's quick check otherwise skips a same-size, same-second ref and leaves it naming deleted objects), the "agent" commits, adds `agent-new-file` and leaves `notes.txt`; `repo.sh`'s own `_sync_path_prog` with its paths replaced by the fixture's → the volume holds the source's commit and file only, the agent's commit is gone; `repo.sh sync app` with the fake `docker` prints `OK: app synced.` and the `NOTE:`.
- **Expected:** a message that says what was overwritten, and the same in-use refusal the git branch has.
- **Suggested fix:** in the path branch, refuse while a running container mounts the volume read-write, as `git_helper_run()` does; and make the `NOTE:` say that a `:rw` attachment is the base volume, which `sync` overwrites.

### REPO-35: `reset` and `sync` of a path repo keep an edit that has the source file's length and mtime, and report the repo "reset to a clean state"
- **Status:** FIXED (2026-12-15, Linux agent). `reset` of a path repo runs the mirror with `--ignore-times`, rewriting every file, which trusts no hash; `sync`, a refresh, keeps the quick check (the review of the fix found `--checksum` read every byte at each sync, through a hash that is not cryptographic). `tests/test-repo-registry.sh` runs `repo.sh`'s own program with a real rsync over a same-length edit whose time was set back; seen failing first. Was: OPEN (filed 2026-12-15).
- **Severity:** MEDIUM. `reset` is the documented way to undo what an agent did, and an agent can make its edit survive it.
- **Confidence:** CONFIRMED
- **Location:** `repo.sh`: `_sync_path_prog`, whose mirror was `rsync -a --delete` (the fix added `--checksum`); `repo.sh`: `printf '  OK: %s reset to a clean state.\n' "$name"`
- **Introduced:** before the window.
- **What happens:** rsync's quick check skips a file whose size and mtime match the source's. An agent with `:rw` changes a file keeping its length and runs `touch -r` (it can read the seed's mtime); the edit survives the "start clean" mirror, is seen by every project that attaches the repo `:ro`, and can be committed and pushed later. The git path rewrites every file.
- **Repro:** source `README.md` = `Build with: make all`; the volume's copy rewritten to `Build with: make pwn` (same length) and `touch -r` to the source's; `repo.sh`'s `_sync_path_prog` → the volume still says `make pwn`.
- **Expected:** docs/repos-and-mounts.md: `reset` "is the "start clean" button" and "For a path source it re-mirrors from the host source."; `reset_one()` prints `OK: … reset to a clean state.`
- **Suggested fix:** `rsync -a --delete --checksum` (or `--ignore-times`), at least for `reset`.

### REPO-36: `repo.sh reindex` replaces a bind-backend registry entry with a volume of the same name, then says bind entries were left as-is
- **Status:** FIXED (2026-12-15, Linux agent). `cmd_reindex()` skips a volume whose name has a bind-backend entry, keeping the entry and naming the volume, with a warning that it may be another home's before the `docker volume rm` that clears it. `tests/test-repo-destructive.sh`, seen failing first. Was: OPEN (filed 2026-12-15).
- **Severity:** LOW
- **Confidence:** CONFIRMED
- **Location:** `repo.sh`: `cmd_reindex()`, `repo_registry_upsert "$name" "$type" "$source" "$added" "$synced" "volume"`; `repo.sh`: `Bind-backend entries left as-is.`
- **Introduced:** before the window.
- **What happens:** a labelled volume `ai-containers-repo-app` can exist beside a bind entry `app|path|<host dir>|…|bind`: another home made it on a shared daemon (Docker Desktop's WSL distros), or a re-`add` after a lost registry, or a change of `REPO_BACKEND`; `add`'s bind branch never checks for one. `reindex` then rewrites the entry's type, source and backend from the volume's labels and prints `OK: reindex complete (1 volume-backed repo(s)). Bind-backend entries left as-is.` From then on `REPOS=app:rw` mounts that volume, possibly another repo of the same name, in place of the user's checkout. The function's own comment says it does not touch bind-backend entries.
- **Repro:** the fake `docker` of `tests/test-repo-destructive.sh`; a volume labelled `ai-containers.repo=app`, `type=git`, `source=git@elsewhere:other/app.git`; registry `app|path|<dir>|…|bind`; `repo.sh reindex` → the registry reads `app|git|git@elsewhere:other/app.git|…|volume`.
- **Suggested fix:** skip, and name, a volume whose name has a bind-backend registry entry.

## 5. Container-start runtime and the capture daemons

### RT-19: a second container of a group can make later starts of the group hang for ever by swapping a lock file for a FIFO
- **Status:** FIXED (2026-12-15, Linux agent). The four locks (`agent-tools-reconcile.sh`, `rvm-reconcile.sh`, `android-sdk-reconcile.sh`, `install-agent-skills.sh`: `take_lock()`) are opened read-write (`9<>`), which does not block on a FIFO, and used only if the descriptor is a regular file. `tests/test-agent-tools-reconcile.sh`, `tests/test-rvm-reconcile.sh`, `tests/test-android-sdk-reconcile.sh` and `tests/test-agent-skills.sh` each run a copy of the script with the path test taken out against a FIFO at the lock, as a swap between the test and the open leaves it, and require the start to end with the NOTE; the old write-only open hung there every time (ten starts against a swapping loop never met the window, and passed the old code). Was: OPEN (filed 2026-12-15).
- **Severity:** LOW. RT-17's fix (and RT-9's, for the skills) left incomplete.
- **Confidence:** CONFIRMED
- **Location:** `agent-tools-reconcile.sh`, `rvm-reconcile.sh` and `android-sdk-reconcile.sh`, each at its lock's open, which was `exec 9>>"$lock"` (the fix made it read-write); `install-agent-skills.sh`: `take_lock()`
- **Introduced:** `cd34614c` (RT-17's fix: the tools and Ruby reconciles); `84368358` (the Android SDK reconcile); before the window (`0056d522`, RT-9's fix: the skills lock).
- **What happens:** each script checks that the lock path is a regular file and then opens it with `>>`, which is `O_WRONLY`. A FIFO swapped in between blocks that open until a reader comes, and none does; the entrypoint runs these steps with no bound, so the start never reaches the shell. `install-agent-skills.sh` runs at every start in every mode, and its lock lies in the always-mounted `~/.agents`, so any running container of a group can hold off the group's other starts by swapping the lock in a loop.
- **Repro:** a swapper renames a FIFO and a regular file over the lock in turn; each script started 20 times under a private `HOME`, a start counted as stuck when its `/proc/<pid>/wchan` is `wait_for_partner` after 1 s. Coordinator's run: `agent-tools-reconcile.sh` 3 of 20, `rvm-reconcile.sh` 4, `android-sdk-reconcile.sh` 5, `install-agent-skills.sh` 2 (the reviewer's: 7, 4, 4, 7). Without the swapper each exits at once.
- **Expected:** AGENTS.md: for the reconciles (RT-17), "a lock path that is no regular file is not used" and the wait is bounded; for the skills lock (RT-9), it is bounded "so it can never hold up a start".
- **Suggested fix:** open with `9<>` (`O_RDWR` does not block on a FIFO), then check the descriptor rather than the path (a regular file, one link, the same file as the name), and close and go on without the lock otherwise.

### RT-20: the RT-13 and RT-15 fixes remove a name and then open it by name, so a link a second container puts there in between is followed by root
- **Status:** FIXED (a) and CLOSED (b) as a stated limit, the user's choice (2026-12-18), Linux agent. (a) `tcpdump` writes the pcap to a descriptor opened and checked as the log's is (`-w -`), so a link swapped in at the pcap refuses the start and nothing is written through it; `tests/test-capture-destinations.sh` C13, seen failing first. (b) a stated limit: `open_output()`, the log's open and now the pcap's (`exec {pfd}<>`) create the file by name with `<>`, so a dangling link swapped in between the removal and the open has root create an empty file at its target before the check refuses. Nothing is written into it and an existing file is left as it is; on the host it can land only in a mount the agent already writes (a read-only overlay refuses it), and it takes a second container on the same launch directory winning a race of tens of milliseconds. A fix (an exclusive create under a random name renamed into place, and a reopen through `/proc/self/fd` for a file already there) was weighed against its cost and left (2026-12-18). Was: OPEN (filed 2026-12-15).
- **Severity:** LOW. It needs a second container on the same launch directory and a race of tens of milliseconds.
- **Confidence:** CONFIRMED that the link is followed (with fakes); PLAUSIBLE that Ubuntu 24.04's real `tcpdump` still has the rights to write the target at its open (not run).
- **Location:** `capture-agent-destinations.sh`: `start_capture()`, which removed the log and the pcap and then had `tcpdump` open the pcap by name (`-w` with the path; the fix gives it a checked descriptor); `capture-blocked-traffic.sh`: `open_output()`, `exec {fd}<>"$path"`
- **Introduced:** `cd34614c` (the RT-13 to RT-17 fixes).
- **What happens:** (a) `tcpdump` opens the pcap by name some tens of milliseconds after the `rm`; a link another container on the same launch directory puts there is followed, and `tcpdump`, as root or with the `CAP_DAC_OVERRIDE` it keeps for `-w`, truncates and writes the link's target, any file of the starting container's, root's scripts among them. The fix checks the log for exactly this swap, not the pcap. (b) `open_output()` opens with `O_CREAT` through links, so a link swapped in has its target created, empty and root's, before the identity check refuses the descriptor.
- **Repro:** (a) a fake `rm` that puts a link at the pcap's name after removing it, and a fake `tcpdump` that writes `PCAP-BYTES` to its `-w` → the link's target holds `PCAP-BYTES`. (b) `tests/test-blocked-capture.sh`'s fakes with its `FAKE_RM_RELINK` → `made-through-the-link` exists beside the "not a regular file of its own" `WARNING:`.
- **Expected:** RT-13's status: "a link swapped in between the removal and the open … is refused"; RT-15's status removes whatever is at the pcap's name and checks only the log's descriptor, which is the swap this leaves open.
- **Suggested fix:** have `tcpdump` write `-w -` to the descriptor already checked (or into the root-only directory, moved into place afterwards); in `open_output()`, never create through the name: create the file in the root-only directory and rename it over the name.

### RT-21: `extract-discovery.sh` checks the hostname lists, then reads them by name after two more `docker run`s, so a swap meanwhile is followed on the host
- **Status:** FIXED (2026-12-15, Linux agent). Each list is read once, right after its check, through a descriptor checked to be the regular file of one link at its name, within 10 s (where `timeout` or `gtimeout` exists), into a private copy of at most 16 MiB (a list past that is not read), the copy run in the capture directory by the list's own name, so `timeout` is handed no path; only the copies are counted and compared. `tests/test-extract-discovery.sh` swaps the list for a link and for a FIFO during the allowlist read, and, with the path test taken out of its engine copy, puts a link and a FIFO at the open (the review of the fix found that deleting the identity check or the bound passed every test), and a sparse list of 1 GB (which filled TMPDIR at gigabytes a second) under a 64 MiB file-size limit, so an uncapped copy dies; sparse files made with `dd`, which macOS has, not `truncate`; seen failing first. Was: OPEN (filed 2026-12-15).
- **Severity:** LOW. RT-16's fix left incomplete.
- **Confidence:** CONFIRMED
- **Location:** `extract-discovery.sh`: `count_lines()`, and the check of the two lists before it, whose comment said each list read was a copy made there (the fix made the copies: `_ed_copy()`)
- **Introduced:** `cd34614c` (RT-16's fix).
- **What happens:** between the regular-file check and the reads, two `read_from_image()` calls run `docker`. Another container on the same launch directory can swap `agent-dns.txt` then. A link: the host reads the file it names and prints its lines under "Not covered by this image" (a link to `/dev/urandom` would make `awk` and `sort -u` read for ever, spilling into the host's `TMPDIR`; reasoned, not run). A FIFO: the host's script hangs. The comment says each list read is a copy made there; no copy is made.
- **Repro:** a fake `docker` that, on the allowlist `cat`, replaces `agent-dns.txt` with a link to a file holding `secret-line-from-a-host-file.example` → that line printed under "Not covered", rc 0; with a FIFO in its place, still running after 10 s (rc 124 from `timeout`).
- **Expected:** RT-16's status and AGENTS.md: the lists are read "only as regular files after" the extract.
- **Suggested fix:** make the copy the comment describes: open each list once right after the check, compare the descriptor's identity with the name's, copy it into a private temporary file, and read only the copies.

### RT-22: a huge sparse list left in `.agent-blocked` holds off blocked-traffic logging and self-healing in later sessions
- **Status:** FIXED (2026-12-15, Linux agent). A kept list (`blocked-domains.txt`, `blocked-ips.txt`) is read for deduplication no further than its first 1 MiB, its NUL bytes dropped and its comments, empty lines and repeats dropped by awk, which passes at most 20,000 names, before bash reads them, so a start reads at most that, in well under a second (`read_listed()`), with a `WARNING:` past that, and `blocked.log` is not read at all: `tail -c 1` moves each descriptor to its file's end (`_cbt_to_end()`). Every write to an output goes through `_cbt_out()`: one that fails (a file the agent extended to the largest the filesystem holds) turns that output to `/dev/null` with a `WARNING:`, where `set -e` had ended the start or the watcher (the review of the second fix). Nothing is removed: the first fix started such a file afresh, which the review found deleted a log a noisy endpoint had legitimately grown, the user's history. `tests/test-blocked-capture.sh`, with a list and a log of 2 GiB, each beginning with a real line: kept, this session's lines after it, a name placed past the first MiB listed again (so an uncapped read fails); and a list and a log at a file-size limit, SIGXFSZ ignored, for a file at its largest; seen failing first. Was: OPEN (filed 2026-12-15).
- **Severity:** LOW
- **Confidence:** CONFIRMED
- **Location:** `capture-blocked-traffic.sh`: `read_listed()`; `capture-blocked-traffic.sh`: `init_output_files()`, which read `blocked.log` whole to reach its end (the fix reads none of it)
- **Introduced:** `cd34614c` (RT-13's fix read the old lists at start-up). Before the window, a `grep` per unhealed block was a milder form.
- **What happens:** the root daemon reads the lists kept from earlier sessions with bash's `read` before it starts either `tshark` loop. `truncate -s 16T blocked-domains.txt` costs the agent no disk; every later launch from that directory then spends a root CPU reading zeros at about 50 MB/s, days for 16 TiB, and for all that time nothing is logged or self-healed, and nothing says why.
- **Repro:** `tests/test-blocked-capture.sh`'s fakes; `truncate -s 256M cap/blocked-domains.txt` (0 KiB on disk) → the loops start 4 s late; 64 MiB took 2 s; it grows linearly.
- **Expected:** logging and self-healing start at once, whatever the agent left in its directory.
- **Suggested fix:** start the loops before the read, or read a bounded amount (the last MiB); position the log by seeking to its end rather than reading it through.

### RT-23: `ALLOW_IPV6_BYPASS=1` does not suppress the IPv6 warning box; it hides only the hint under it
- **Status:** FIXED (2026-12-15, Linux agent). The box and the hint are printed only when the variable is not `1`. `tests/test-entrypoint-wiring.sh`, which runs the firewall with an `ip6tables` that fails; seen failing first. Was: OPEN (filed 2026-12-15).
- **Severity:** LOW
- **Confidence:** CONFIRMED (read: the box's `printf` lines run before the test of the variable, whatever it holds)
- **Location:** `entrypoint.sh`: `if [[ "${ALLOW_IPV6_BYPASS:-0}" != "1" ]]; then`
- **Introduced:** before the window (`8c4bd081`). Found by the REPO reviewer, out of area.
- **What happens:** where `ip6tables` is unavailable, the start prints the "IPv6 egress is UNRESTRICTED" box, which itself says "To suppress: set ALLOW_IPV6_BYPASS=1". Set, the variable removes only the `Hint:` line after the box.
- **Expected:** AGENTS.md's table: `ALLOW_IPV6_BYPASS`, "Set `1` to suppress the `ip6tables`-unavailable warning".
- **Suggested fix:** print the box only when the variable is not `1`, or say in the box and the table that it hides only the hint.

## 6. Build and components

### BLD-12: with Google's download host dropped by the firewall, each start of an `android-sdk=ON` container waits about 13.5 minutes before the shell
- **Status:** FIXED (2026-12-15, Linux agent). The SDK's download has `--connect-timeout 10`, a speed floor (1 KiB/s for 60 s) and `--retry-max-time 120`; get.rvm.io and Vale's tarball the same floor, the Claude Code installer and Vale's version lookup a total time; the Claude Code installer is fetched whole and then run with `/dev/null` on its stdin, as the pipe gave it, since piped into `bash` a fetch the bound cut off ran the part that had arrived (`tests/test-agent-tools-reconcile.sh`). What an installer downloads itself comes from hosts the allowlist names and is not bounded here. `tests/test-android-sdk-reconcile.sh` pins the flags and fails on any download of the three reconciles with neither a total time nor a connect timeout and a speed floor. Was: OPEN (filed 2026-12-15).
- **Severity:** LOW
- **Confidence:** CONFIRMED (the reviewer's run, in a private user and network namespace with no route out; the coordinator checked the flags at `949705a`)
- **Location:** `android-sdk-reconcile.sh`: the download of `$CMDLINE_TOOLS_URL`, which had `--retry 5 --retry-delay 2 --retry-all-errors` and no bound (the fix bounded it)
- **Introduced:** `84368358`.
- **What happens:** the download has no `--connect-timeout`, `--max-time` or `--speed-limit`. Restricted mode drops what the baked allowlist lacks, so a SYN is never answered: each attempt waits out the kernel's SYN timeout, about 133 s with the default `tcp_syn_retries=6`, and `--retry-all-errors` makes six attempts. The reconcile holds the group's lock all that time, so a second container of the group waits too, and since nothing is installed, every later start waits again. The usual way in: `android-sdk=ON` set and `./sandbox.sh restricted` run before `./build.sh`, which the launch warns about as stale settings without saying the start is about to stall. A peer that stops sending mid-transfer has no bound at all.
- **Repro:** the real script, `ANDROID_HOME` in a scratch directory, `dl.google.com` pinned through a `curl --resolve` shim to an address on a dummy interface that drops everything, in `unshare -rn` → six `curl: (28) Failed to connect to dl.google.com:443 after 133157 ms`, then `FAILED: command-line tools`, `rc=0 elapsed=810s`.
- **Expected:** `entrypoint.sh`'s comment on `run_android_sdk_reconcile()`: "Offline-tolerant, non-fatal — never blocks container start"; the design (docs/superpowers/specs/2026-12-10-android-sdk-expo-design.md): "A failure to install never blocks the shell". Two other downloads are bounded, `rvm-reconcile.sh`'s release lookup (`--max-time 10`) and `agent-tools-reconcile.sh`'s Codex installer (`--connect-timeout 10 --max-time 60`), but not all: `rvm-reconcile.sh`'s fetch of get.rvm.io and `agent-tools-reconcile.sh`'s Claude Code installer and Vale downloads have no bound either, and, with no `--retry`, wait about 133 s once each when their host is dropped.
- **Suggested fix:** add `--connect-timeout 10` and a `--speed-limit`/`--speed-time` pair (or a `--retry-max-time`); `tests/test-android-sdk-reconcile.sh` pins the flags and changes with the fix. Bound the unbounded downloads of the other reconciles named above the same way.

### BLD-13: the Android SDK's architecture check asks the launching shell's `uname -m`, not the docker daemon the image runs on
- **Status:** FIXED (2026-12-17, Linux agent). `android_sdk_arch()` asks the daemon (`docker version --format '{{.Server.Arch}}'`), and the shell's `uname -m` only where docker gives no architecture name; `AI_CONTAINERS_ARCH` stays the seam. `host_supports_android_sdk()` keeps what it judged in `ANDROID_SDK_ARCH`, which both warnings name. `tests/test-android-sdk.sh`: a daemon saying arm64 under a shell saying x86_64 warns at build and launch, and the reverse is quiet.
- **Severity:** LOW
- **Confidence:** CONFIRMED that only the shell is asked; the triggers below are reasoned, not run.
- **Location:** `sandbox-common.sh`: `host_supports_android_sdk()`, `case "${AI_CONTAINERS_ARCH:-$(uname -m)}" in`; `build.sh`: `warn_android_sdk_arch()`
- **Introduced:** `f2395f33`.
- **What happens:** the design's D15 is about the image: on an arm64 image the build warns and each launch neither mounts the volume nor runs the reconcile. The code decides from the client's `uname -m`, in `build.sh` and at launch alike. On Apple silicon a bash under Rosetta (an Intel Homebrew bash in `/usr/local`, carried over by Migration Assistant) says `x86_64` while Docker Desktop's VM and images are arm64: no warning, the volume is mounted, x86-64 platform-tools are installed, and the build later fails in `aapt2` or `adb` with an error that names nothing useful, the failure D15 exists to replace. The reverse: Colima started with `--arch x86_64` on Apple silicon builds amd64 images, the shell says arm64, and the SDK is skipped.
- **Repro:** a fake `docker` whose `info` reports `aarch64` and a `uname` shim that says `x86_64`; `source sandbox-common.sh; host_supports_android_sdk && echo yes` → `yes`, with no `docker` call made.
- **Expected:** docs/components/android-sdk.md: "On an ARM host (Apple silicon, ARM Linux, Windows on ARM) a build cannot work", and there the build and each launch print a `WARNING:` and start without the SDK.
- **Suggested fix:** decide from the daemon (`docker version --format '{{.Server.Arch}}'`, or `docker info`'s architecture), keeping `AI_CONTAINERS_ARCH` as the test seam.

## 7. Test harness and CI

### TST-72: `tests/test-integration-lib.sh` runs the host's `docker`, and under a mutant of its target sends `docker logs`, `inspect` and `exec` to the host's daemon
- **Status:** FIXED (2026-12-17, Linux agent). A recording `docker` and `curl` that fail sit first on `tests/test-integration-lib.sh`'s `PATH`, as in `tests/test-integration-runner.sh` (TST-70); `IT_DOCKER_HOST` is set empty, what `tests/integration/lib.sh` leaves when resolution finds nothing, so a source asks nothing; and the last check asserts that nothing reached them. Without the export it records `docker context inspect`, and an outer tripwire records nothing from the fixed test.
- **Severity:** LOW (tests only). TST-70's fix left incomplete: it closed the class for `tests/test-integration-runner.sh` and left this oracle out.
- **Confidence:** CONFIRMED
- **Location:** `tests/integration/lib.sh`: `IT_DOCKER_HOST="$(docker context inspect --format '{{.Endpoints.docker.Host}}' 2>/dev/null)"`; `tests/integration/lib.sh`: `trap 'it_cleanup' EXIT`; `tests/test-integration-lib.sh` puts no stub `docker` first on `PATH`.
- **Introduced:** the test's reach is older; the falsify exposure dates from `dff7e42c`, which made `tests/integration/lib.sh` an active target with this test as its only oracle, `it_cleanup` among its functions.
- **What happens:** the test sources `tests/integration/lib.sh` about nine times with the real `PATH` and `HOME`, and each source runs the host's `docker context inspect`. `it_cleanup` calls `it_diagnose`, which runs `docker logs`, `exec` and `inspect` through whatever `docker` is on `PATH`. Under the generated mutant that negates `if [[ "$it_fails" -gt 0 && -n "$IT_CID" ]]; then it_diagnose "$IT_CID"; fi`, every shell the test starts diagnoses an empty container id against the real daemon: in CI's `rest` shards, and in Phase 6 on a developer's host.
- **Repro:** stubs of `docker`, `curl` and `wget` first on `PATH` that record and fail; `bash tests/test-integration-lib.sh` → 9 calls of `docker context inspect`; with the mutant applied the oracle exits 38 (killed) and the stubs record 27 calls each of `docker logs`, `docker inspect -f {{.State.Running}}` and three `docker exec` calls, all with an empty container name.
- **Expected:** TST-70's status: "A docker that is no daemon and a curl that reaches nothing sit first on the test's `PATH`".
- **Suggested fix:** put TST-70's guard (a recording `docker` and `curl` that fail) first on `PATH` at the top of the test, export `IT_DOCKER_HOST=` before the first source so `context inspect` is skipped, and assert the guard's log holds nothing unexpected.

### TST-73: a falsify ledger entry excuses a survivor no run can produce any more, and nothing can flag it as obsolete
- **Status:** FIXED (2026-12-17, Linux agent). The entry is removed. `tests/falsify/check-ledger.sh` (`cl_check_classification()`) refuses an `ENV-DEPENDENT:` entry for a target that `tests/falsify/container-only.conf` lists, matched as `verify-on-host.sh` matches its rows; `tests/test-falsify-ledger.sh` demonstration 2a. Run over the ledger before the removal, it names this entry and no other.
- **Severity:** LOW (tests only)
- **Confidence:** CONFIRMED
- **Location:** `tests/falsify/survivors.txt`: `install-agent-skills.sh:logic-flip:77eae5cd67f2b6d4e7ae5c6fc0a034f665a18a6b`; `tests/falsify/container-only.conf`: `install-agent-skills.sh|the image, run by entrypoint.sh at start`
- **Introduced:** `25e91abd` added the entry, justified by both mutants surviving on a stock Mac; `cd5ab84f` (GAP-32), the same day, made macOS's Phase 6 skip every target in `tests/falsify/container-only.conf`, this one among them.
- **What happens:** Linux always has `flock(1)`, and CI kills both mutants; macOS no longer runs the target. No environment can produce the survivor the entry excuses, and `ENV-DEPENDENT:` entries are exempt from the obsolete-entry check even under `--strict`. The entry also excuses in advance a real Linux regression: if RT-9's `flock` checks in `tests/test-agent-skills.sh` ever skip in CI, both mutants survive and the ratchet stays green.
- **Repro:** the entry's group cut from `tests/falsify/survivors.txt` into a ledger of its own; two synthetic runs of the target, one with both mutants KILLED, one with both SURVIVED; `tests/falsify/check-ledger.sh --strict` → rc 0 for both. Without the entry the SURVIVED run gives rc 1.
- **Expected:** an `ENV-DEPENDENT:` entry names an environment that still measures its target; an entry that has outlived the mutant it excused fails the gate.
- **Suggested fix:** remove the entry, and have `tests/falsify/check-ledger.sh` (or `tests/test-falsify-shards.sh`, which already reads `tests/falsify/container-only.conf`) refuse an `ENV-DEPENDENT:` entry whose target is container-only and whose varying environment is macOS.

## 8. Documentation vs code

### DOC-18: AGENTS.md, docs/testing.md, `verify-on-host.sh` and the workflow give oracle sizes the targets no longer have
- **Status:** FIXED (2026-12-17, Linux agent). The oracle sizes in AGENTS.md, docs/testing.md, `verify-on-host.sh` and `.github/workflows/hermetic-checks.yml` point at the target's row in `tests/falsify/targets.conf`, or are dated with the measurement they came from. `build.sh`'s oracle was already 21 when this was fixed, one more than when it was filed: a count in prose drifts.
- **Severity:** LOW
- **Confidence:** CONFIRMED
- **Location:** `AGENTS.md`: `the 29 of them a measurement kept`; `AGENTS.md`: `the 16 of the 65 tests`; `docs/testing.md`: `its oracle is 29 measured files`; `docs/testing.md`: `its oracle is 17 measured files`; `verify-on-host.sh`: `four, 29, seven, 17, nine and eight`; `.github/workflows/hermetic-checks.yml`: `its oracle is 29 test files`; `.github/workflows/hermetic-checks.yml`: `its oracle is 17 test files`
- **Introduced:** `f2395f33` added `tests/test-android-sdk.sh` to the rows of `sandbox-common.sh` and `build.sh`; `ec6eae42` and `685f6ba8` added `tests/test-php.sh` and `tests/test-media-tools.sh` to `build.sh`'s; `5dda8ef4` made `sync-to-projects.sh`'s oracle nine. None changed the prose.
- **What happens:** `tests/falsify/targets.conf` now gives `sandbox-common.sh` 30 oracle tests and `build.sh` 20; the four texts still say 29 and 17 (AGENTS.md's "16 … and `tests/test-build-args.sh`"). `verify-on-host.sh` also says "eight" for `sync-to-projects.sh`, which has nine.
- **Expected:** the counts match the rows, or are given as a dated measurement's.
- **Suggested fix:** update the four places, or drop the present-tense counts and point at the `tests/falsify/targets.conf` row.

### DOC-19: docs/getting-started.md and docs/multiple-projects.md say `project-init.sh` ignores its arguments; they prefill the path and the name
- **Status:** FIXED (2026-12-17, Linux agent). Both files show `./project-init.sh [path] [name]` and say the arguments prefill the path and name prompts.
- **Severity:** LOW
- **Confidence:** CONFIRMED
- **Location:** `docs/getting-started.md`: `**It takes no arguments** — anything you pass is ignored.`; `docs/multiple-projects.md`: `takes no arguments — it prompts for the path and the name`
- **Introduced:** before the window. DOC-3's fix (`09fe510f`, 2026-10-26 review) made the arguments prefill the prompts and changed AGENTS.md only; the window's image-name change edited the same getting-started.md sentence and kept the clause.
- **What happens:** `project-init.sh` takes its first argument as the default answer to "Project path" and its second as the default name, and its own error says `./project-init.sh <path> [name] prefills the first two answers.`; AGENTS.md documents `./project.sh init /path/to/myproject [optional-name]`. Run with a directory and a name and two empty answers, it got past both prompts and stopped at "Image name" when its input ended.
- **Suggested fix:** "`./project-init.sh [path] [name]` — the arguments prefill the first two prompts", in both files.

### DOC-20: docs/components/README.md says corepack's downloads in `~/.cache` are lost at exit; they persist in the group's cache volume
- **Status:** FIXED (2026-12-17, Linux agent). docs/components/README.md says the shims are lost at exit and the package managers persist in the group's cache volume, shared by the group's projects, linking docs/security.md.
- **Severity:** LOW
- **Confidence:** CONFIRMED
- **Location:** `docs/components/README.md`: `live in the container layer and are gone when it exits`
- **Introduced:** `6c5e14ae` and `2e42fb6f` (`~/.cache` kept, then made the group's volume); the sentence is from `b3fe1eba`, before the window.
- **What happens:** `sandbox.sh` mounts the group's cache volume at `~/.cache` at every launch, so the package managers corepack downloads into `~/.cache/node/corepack` persist and are shared by every project of the group; only the `~/bin` shims are lost. The text understates a sharing that docs/security.md warns of: a package manager one project's agent left there is run by another project's corepack.
- **Suggested fix:** say they persist in the group's cache volume and are shared by the group's projects, and link docs/security.md.

### DOC-21: AGENTS.md and docs/groups.md still count a group's Docker volumes as two or three; there can be four
- **Status:** FIXED (2026-12-15, Linux agent). AGENTS.md and `docs/groups.md` count the volumes as up to four everywhere: temp and cache always, Ruby with `ruby=`, the Android SDK with `android-sdk=ON`. Was: OPEN (filed 2026-12-15).
- **Severity:** LOW. Found by the DOC and PRJ reviewers alike.
- **Confidence:** CONFIRMED
- **Location:** AGENTS.md, Host directory mounts: its `group.sh rm` sentence said it removes the directory and both volumes; `docs/groups.md`: the paragraph that counted three things a group owns outside its directory, the two command comments that named the Ruby and temp volumes, and the sentence that said `group.sh` removes all three (the fix rewrote each)
- **Introduced:** `2e42fb6f` (the cache volume) and `a9aaf4ad` (the Android SDK volume), each of which changed other lines of these pages.
- **What happens:** `group.sh` handles four kinds (`group.sh`: `for k in ruby temp cache android; do`), and AGENTS.md's Commands section says "up to four Docker volumes"; its Host directory mounts section, and docs/groups.md in several places (the paragraph that lists four after saying three, the `cp -a` note that names only an empty `/var/tmp` and Ruby home), still say two or three. A user deciding whether a bare `rm -rf` of a group is safe is told it orphans the Ruby and temp volumes, not the cache volume (Playwright's browsers, the qmd index) or the Android SDK volume.
- **Suggested fix:** one count everywhere: temp and cache always, Ruby with `ruby=`, the Android SDK with `android-sdk=ON`; or "its volumes".

### DOC-22: docs/repos-and-mounts.md promises a primary-branch fallback "to whatever is checked out" that the code removed
- **Status:** FIXED (2026-12-15, Linux agent). The paragraph says what the helper does: the remote's `HEAD` from a fresh clone, then `main`, then `master`, else the repo is left untouched; `Dockerfile.seed` names `ai-containers-seed`. Was: OPEN (filed 2026-12-15).
- **Severity:** LOW. Found by the REPO reviewer.
- **Confidence:** CONFIRMED
- **Location:** `docs/repos-and-mounts.md`: `The primary branch is asked for, never assumed.`, whose paragraph promised a fall back "to whatever is checked out" and a `git remote set-head origin -a` (the fix rewrote it); `Dockerfile.seed`: `caches it as "ai-containers-seed"` (it named `<IMAGE_NAME>-seed`)
- **Introduced:** before the window: `2a8d666b` (2026-10-26) removed `detect_primary()`, with its fall back to the checked-out branch and its `git remote set-head origin -a`, and rewrote the paragraphs around this one but not this one. The `main` and `master` fallbacks remain (`repo-git-reset.sh`: `remote_primary()`).
- **What happens:** for a remote whose `HEAD` names an unborn branch, with only `develop` pushed and the volume on `develop`, `inspect` names no primary branch and `reset` leaves the repo untouched with a non-zero exit, as AGENTS.md says (the remote's `HEAD`, then `main`, then `master`, else untouched). The doc promises a reset onto `develop`, and says `git remote set-head origin -a` is run; the helper clones afresh instead. In the same class, `Dockerfile.seed`'s header says the seed image is cached as `"<IMAGE_NAME>-seed"`; it is the fixed `ai-containers-seed`.
- **Suggested fix:** rewrite the paragraph to match AGENTS.md, and the header to name `ai-containers-seed` (or `REPO_SEED_IMAGE`).

### DOC-23: four smaller statements no longer match the code
- **Status:** FIXED (2026-12-17, Linux agent). All four corrected: `make` stays in every image; the proxy-domains row says one file per component, as the domains row does, so it names no subset to go stale; the workflows run on pushes to `main` and on PRs; AGENTS.md lists `cache_volume_copy_old()` among the SELinux callers.
- **Severity:** LOW. Noted by the DOC reviewer, left unfiled; confirmed and filed by the coordinator.
- **Confidence:** CONFIRMED
- **Location:** `docs/troubleshooting.md`: `are removed after the image build to reduce image size`; `docs/security.md`: `Wildcard patterns used by the self-healing daemon`; `docs/contributing.md`: `every push and PR`; `AGENTS.md`: `The callers are`
- **Introduced:** before the window, but for the last, which `2e42fb6f` made stale.
- **What happens:**
  - docs/troubleshooting.md lists `make` among the build tools removed after the build; the Dockerfile installs `make` on its own in the unconditional utilities layer (`Dockerfile`: `ripgrep fd-find tree file bsdextrautils bc make`), and AGENTS.md says it stays.
  - docs/security.md's table lists the proxy-domain fragments by name and leaves out `allowlist-proxy-domains.d/atlassian.txt` and `allowlist-proxy-domains.d/graphify.txt`.
  - docs/contributing.md says `.github/workflows/tests.yml` and `.github/workflows/integration.yml` run on "every push and PR"; they run on pushes to `main` and on pull requests.
  - AGENTS.md's "SELinux daemons" list of the `docker run`s that pass the option leaves out `cache_volume_copy_old()`, which passes it (its missing test is GAP-34).
- **Suggested fix:** correct each.

## 9. Found while fixing this review's findings

### GIT-113: a repository's `mergetool.<tool>.layout` is handed to eval by git's vimdiff tool, and no launch names the key
- **Status:** FIXED (2026-12-15, Linux agent), with GIT-111. `mergetool\..+\.layout` is among the keys a launch names; a layout of the characters a layout is written with (`_git_layout_plain()`) is not named, any other is named after the session, at the first protection, and at each launch as not judged. `tests/test-git-internals-ro-reports.sh` G343 (with G340), seen failing against the unfixed launcher. Was: OPEN (filed 2026-12-15).
- **Severity:** MEDIUM, as GIT-111: git's vimdiff tool is the fallback `git mergetool` picks in a terminal.
- **Confidence:** CONFIRMED (by the review of the plan for GIT-110 to GIT-112)
- **Location:** `sandbox.sh`: `_git_prog_keys='core\.(fsmonitor|sshcommand`
- **Introduced:** before the window, as GIT-111.
- **What happens:** git's `mergetools/vimdiff` copies a layout it does not know into the command it runs with `eval`, inside double quotes. A repository config with ``mergetool.vimdiff.layout='`sh<e`'`` and `git -c mergetool.vimdiff.path=true mergetool --no-prompt --tool=vimdiff` on the host ran `e`.
- **Expected:** as GIT-111.
- **Suggested fix:** as done.

### GIT-114: a pointer's way through a link behind a directory the walk cannot search is taken for a plain directory
- **Status:** FIXED (2026-12-18, Linux agent). The user's choice: refuse. `_path_walk()` ends a walk `?` at a directory it cannot search, where `-L` is false for every name; `_walk_perproc()` takes it for a step not judged, unless it is another user's the agent cannot reach (`_agent_reaches()`), and keeps it in `_wpp_dir`; a `.git` file's `gitdir:`, a linked worktree's `gitdir`, a `commondir` or a `core.worktree` through it refuses the launch (`_rd_fail` `blocked`), naming the directory and the `chmod` that restores it and saying to launch again before running git there, never to remove the pointer. A checkout only an index records is still bound read-only whole (GIT-60). G346 to G349 (red before); G153, G249, G290, G292 and G295 now expect the refusal.
- **Severity:** LOW
- **Confidence:** PLAUSIBLE (read)
- **Location:** `sandbox.sh`: `_path_walk()`, whose `[[ -L "$cur/$c" ]]` is false for a name in a directory it cannot search
- **Introduced:** before the window.
- **What happens:** a `gitdir:`, `commondir` or `core.worktree` whose way runs through a directory the agent made unsearchable, and on through a link there to `/proc/self/cwd`, is walked as if the link were a directory, so `_walk_perproc()` finds no `/proc` step. `_gdi_blocked()` binds that directory read-only and names it with the `chmod` that restores it; once it is restored, the next launch refuses, but between the `chmod` and that launch the host's git follows the link from wherever it runs.
- **Expected:** a step the walk cannot judge is not taken for a safe one.
- **Suggested fix:** end the walk `?` at a name whose directory cannot be searched, and let `_gdi_blocked()`'s refusal or binding say why.

### GIT-115: a second procfs, mounted elsewhere than /proc, is not seen as per-process
- **Status:** FIXED (2026-12-18, Linux agent). `_win_mounts()` keeps the mount points of every procfs but one at `/` (`_wm_proc`), read from `/proc/self/mountinfo` by `launcher_ro_overlay` before any walk, and `_walk_perproc_step()` matches them as it matches `/proc`. G345 tests it at function level on a given mountinfo (red before).
- **Severity:** LOW
- **Confidence:** PLAUSIBLE (read)
- **Location:** `sandbox.sh`: `_walk_perproc_step()`, which matches `/proc` and `/dev/fd` by path
- **Introduced:** with GIT-110's fix.
- **What happens:** a host whose toolbox or distrobox setup mounts the host's procfs at another path (`/run/host/proc`) has a `self` there that, like `/proc/self`, names the process that follows it; a pointer through it is judged from the launcher's own directory, as GIT-110's were.
- **Expected:** every procfs mount is per-process to the walk.
- **Suggested fix:** take the procfs mount points from `/proc/self/mountinfo` (filesystem type `proc`) once a launch, and match them as `/proc` is matched.

### TST-74: under Claude Code's `rm` stand-in, `tests/test-capture-destinations.sh`'s fake `rm` forks without end
- **Status:** FIXED (2026-12-17, Linux agent, batch 3). Found running batch 3's and batch 4's full suites inside Claude Code.
- **Severity:** MEDIUM (tests only): the loop used up the process limit of the terminal Claude Code ran in (its cgroup's `pids.max`, 76,657), and every command started from that terminal, Claude Code's own included, failed until the loop was stopped.
- **Confidence:** CONFIRMED
- **Location:** `tests/test-capture-destinations.sh`: `"$(command -v rm)" "\$@"; for a in "\$@"; do [[ "\$a" == */tcpdump.log ]] && ln -s "$STATE/sent/target" "\$a"; done; exit 0`, and the two fakes like it (C11 to C13)
- **Introduced:** the fakes are older; the loop needs Claude Code's `rm` stand-in, a `#!/bin/sh` `rm` it puts first on `PATH` for its commands, which runs the next `rm` on `PATH` and, past its own entry, wraps round to the entries before it.
- **What happens:** the test links `rm` into its `SYS` directory by `command -v rm`, which under Claude Code names the stand-in, and C11 to C13 put a fake `rm` first on the capture script's `PATH` that calls that same path. The stand-in finds itself at `SYS`, the last entry, so its next `rm` is the fake, which calls the stand-in again: each round leaves one more process waiting. A suite run inside Claude Code never got past this file.
- **Repro:** a fake `rm` first on `PATH` that counts its calls, stops at six and calls `"$(command -v rm)" "$@"`, with the stand-in reached only through a link in the last entry; `rm -f x` through that `PATH` enters the fake six times and removes nothing. Calling `rm` with the fake's directory out of `PATH`, it enters once and removes `x`.
- **Expected:** a test's fake hands the real work on to something that cannot hand it back.
- **Fix:** each fake calls `rm` with `PATH` set to the capture script's own, less the fake's directory. The stand-in is still what runs, and it finds no fake to go back to.

### BLD-14: `build.sh` prints `sandbox.conf` values with their escape sequences
- **Status:** FIXED (2026-12-17, Linux agent). `check_config`, which `build.sh` and `sandbox.sh` both run first, refuses a value holding a C0 control, DEL, a C1 control as UTF-8 encodes it, or a bidi override or isolate, naming the key and never the value (`_ac_plain()`, which tests what `_ac_term()` would change without a fork: check_config reads every key, BLD-8). `tests/test-validate-config.sh`: six such values refused, and other non-ASCII text and a lone 0x9B byte not called a control.
- **Severity:** LOW. The build's twin of LNCH-37, found while fixing it (batch 5).
- **Confidence:** CONFIRMED
- **Location:** `build.sh`: `validate_config()`, whose errors print the value they refuse (`printf 'ERROR: angular-cli only supports a single version (got: "%s").\n' "$angular_val" >&2` and about thirty more)
- **Introduced:** before the window.
- **What happens:** `sandbox.conf` is committed, so whoever can commit to the project chooses its values. With `angular-cli=1,2<ESC>[31mRED`, `./build.sh` prints the ESC to the terminal in its refusal; `postgres=1<ESC>]0;PW<BEL>7` sets the terminal's title.
- **Expected:** a value read from a committed file reaches the terminal rendered, or not at all.

### TST-75: batch 4's fix left fourteen mutants of `sandbox-common.sh` and `project-init.sh` surviving with no ledger entry, and main's Tests run red
- **Status:** FIXED (2026-12-18, Linux agent, with batch 5). Each is killed by a new assertion, but for one: the `/proc` read's `|| return 0` in `_seed_proc()`, whose `return 1` only a failing read of the launcher's own `/proc` entry could show. That line now clears what it read instead, with no `return` to flip. Three mutants of that branch survive on a host with no `/proc` (macOS), where it never runs, and are in the falsify ledger as ENV-DEPENDENT.
- **Severity:** MEDIUM (tests and CI): seven falsify shards (`common-1`, `common-4` to `common-8`, `projinit`) fail their survivor-ledger ratchet, on main and on every pull request based on it, until this lands. The code itself was right.
- **Confidence:** CONFIRMED (CI run 50250424475, on #488's head; a local run of `sandbox-common.sh`'s whole oracle found the same nine identities there).
- **Location:** `sandbox-common.sh`: `seed_record_path()`, `_seed_proc()`, `_seed_rec_state()`, `_group_volume_other_kind()` and `_group_volume_ensure()`; `project-init.sh`: `valid_image_name()`, `init_dest_refused()` and the line that ends `projects.conf` before a path is added (`if [[ -s "$projects_conf" && -n "$(tail -c 1 "$projects_conf")" ]]; then printf '\n' >> "$projects_conf"; fi`).
- **Introduced:** batch 4's fix (PRJ-30 to PRJ-35, LNCH-39; #488, merged 2026-12-18). Its tests were run before the push, the falsify tier of these two files was not, and the pull request was merged before its Tests run had finished.
- **What happens:** each survivor is a change to these lines that no test notices: a record path that names the daemon `unknown` whatever `docker info` says; a record that vanishes as it is read taken for a running launcher's; the start time `ps` gives where there is no `/proc`; a repo's base volume, which carries `ai-containers.repo` alone, at a temp volume's name taken for an unlabelled one, whose refusal offers the `docker volume rm` that removes it; a label docker cannot read met with that same command; a refusal of that volume that returns success, leaving the caller's volume name unset, which `sandbox.sh` would then mount; a `REPO_SEED_IMAGE` with a tag no longer refused as the image name; a blank line before the path added to a `projects.conf` that ends in a newline; `init_dest_refused()` refusing in silence.
- **Expected:** every change to what these lines do fails a test, as it does for the rest of both files.
- **Fix:** `tests/test-project-tool.sh` (a fake `docker` that gives a daemon ID, a fake `head` that removes the record it reads, a fake `ps`), `tests/test-vartmp-volume.sh` (a fake `docker` that cannot read one label, `FAKE_INSPECT_FAIL_KEY`) and `tests/test-project-init.sh` (`REPO_SEED_IMAGE` with a tag, a digest, docker.io's prefixes and a registry port, checked against the loader; a `projects.conf` that ends in a newline; `init_dest_refused()` on a path it cannot enter) assert each. `_seed_proc()` always returns 0, since `sandbox.sh` reads it in an assignment under `set -e`; its two reads clear what they read when the read fails, rather than return.

### TST-76: the falsify tier makes no mutant of what follows `${#` on a line
- **Status:** FIXED (2026-12-18, Linux agent, batch 6). Found by the review of TST-75's fix. A `#` just after a `{` no longer ends the scan (`tests/test-falsify-generate.sh`, section 5b, red against the old generator). The fix only adds mutants, none of the old ones goes: 139 in 24 targets under the default operators, and 3 more in `version.sh`'s deep pass. The tests as they were kill 129; the other 13 are killed by new assertions in `tests/test-image-retag.sh`, `tests/test-provenance.sh`, `tests/test-version.sh`, `tests/test-project-gc.sh`, `tests/test-blocked-capture.sh`, `tests/test-changelog-coverage.sh` and `tests/test-mutations.sh`, but for one: `previous_lts()`'s early `return 0` in `install-node-lts.sh`, whose status its caller reads as no answer, which an empty output already is (ledgered EQUIVALENT).
- **Severity:** LOW (tests only): 100 lines of 27 active targets hold `${#`; where it is outside double quotes the scan ends there, and 73 lines of 24 targets lose at least one mutant (project.sh 14, sandbox-common.sh 12, repo.sh 7, project-init.sh 5, verify-on-host.sh and capture-blocked-traffic.sh 4 each), among them `(( ${#_sp_w[@]} )) || return 0` in `_seed_proc()`. A test that stopped covering what follows would not be noticed.
- **Confidence:** CONFIRMED: `falsify_scan_line` finds no mutation site in `  (( ${#a[@]} )) || return 0`, and two in `  (( n )) || return 0`.
- **Location:** `tests/falsify/generate.sh`: `_falsify_word_before()`, which counts `{` as the start of a word, so the scan takes the `#` of `${#` for a comment and ends the line there (`if _falsify_word_before "$line" "$i"; then code_end=$i; break; fi`).
- **Introduced:** before the window.
- **Expected:** the `#` of `${#name}` is part of the expansion; the operators after it are mutated like any other.

### TST-77: the falsify tier also ended a line at `!#` and at a regex's `(#`
- **Status:** FIXED (2026-12-18, Linux agent, batch 6). Found by the review of TST-76's fix. A `#` after a `!`, or after a `(` of a regex group or an extglob, no longer ends the scan (`tests/test-falsify-generate.sh`, section 5b, red against TST-76's fix alone). It adds one mutant to the targets, the logic-flip of a line of `verify-on-host.sh`, which `tests/test-verify-exit-code.sh`'s GAP-32 checks already kill.
- **Severity:** LOW (tests only): that one line, `[[ "$fl_t" =~ ^[[:space:]]*(#|$) ]] && continue`, was never damaged past its `(#`.
- **Confidence:** CONFIRMED (bash takes neither `!#` nor a regex's `(#` for a comment: `echo !#x` prints `!#x`).
- **Location:** `tests/falsify/generate.sh`: `_falsify_word_before()`, which counts `!` and `(` as the start of a word before a `#`.
- **Introduced:** before the window.
- **Expected:** a `#` opens a comment only after a blank or an operator. A `(` after a blank, an operator, `$`, `=`, `<` or `>` opens a subshell, a command or process substitution, an array or a function body, and a `#` after it is a comment; after anything else it is a regex group in `[[ … =~ ]]` or an extglob, and the `#` belongs to the pattern.
- **Left as it is:** a `#` after a `|`, which a pipe may have before a comment; no target has a regex `|#`.

### DOC-24: the platform issues' summary table still marks PLAT-10 open, which its entry closed on 2026-12-06
- **Status:** FIXED (2026-12-20, Linux agent). The row says done, and how each of its three halves ended. Was: OPEN (filed 2026-12-20).
- **Severity:** LOW. Found by the Linux agent, checking what was left open once batch 7 was merged.
- **Confidence:** CONFIRMED
- **Location:** `docs/reviews/2026-10-26-platform-issues.md`: `| PLAT-10 | macOS, WSL2 (Docker Desktop and a native Engine) |`, the summary table's row, against the entry's `- **Status: DONE** (2026-12-06).`
- **Introduced:** `a14544ca` (2026-12-06), which recorded the last of PLAT-10's three halves, WSL with Docker Desktop, in the entry and the WSL agent's pickup row but left the summary row at `— **open**`.
- **What happens:** an agent reading the summary table, which is where the file says what each item is, takes PLAT-10 for open work and may run the hermetic suite on macOS or WSL again for nothing. The entry says done (2026-12-06), and the Mac, WSL and WSL native agents' rows each record their half.
- **Suggested fix:** mark the row done.

### DOC-25: GAP-35's fix leaves a measurement "for the Mac agent", which the pickup table does not give it, and the Mac agent has no Docker Desktop
- **Status:** FIXED (2026-12-20, Linux agent). GAP-35's status says what is measured and what is not; the Mac agent's row lists the Docker Desktop for Mac measurement among its deferred items, beside PLAT-3 and GIT-41 there. Was: OPEN (filed 2026-12-20).
- **Severity:** LOW. Found by the Linux agent, checking what was left open once batch 7 was merged.
- **Confidence:** CONFIRMED
- **Location:** `docs/reviews/2026-12-15-feature-gaps-review.md`: `spelling of a host path it is not matched`, which ended `for the Mac agent to measure.`; `docs/reviews/2026-10-26-platform-issues.md`: `Deferred, no platform to test on`, in the Mac agent's row.
- **Introduced:** batch 4's GAP-35 fix (#488, merged 2026-12-18).
- **What happens:** `group.sh rm` matches a running container's mounts by the source path `docker inspect` reports (`group.sh`: `_dir_busy()`), as `project.sh`'s check does (PRJ-17). GAP-35's status hands the question of how Docker Desktop spells that source to the Mac agent, but no agent's row in the pickup table names it, so nobody picks it up. Nor could the Mac agent measure it: its row says its Mac has no Docker Desktop. WSL's Docker Desktop was measured for PRJ-17 on 2026-11-17 and reports the path given, so only Docker Desktop for Mac is unmeasured, which PRJ-17 left unmeasured too.
- **Suggested fix:** say in GAP-35's status what PRJ-17 measured, and list the Docker Desktop for Mac half with the Mac agent's deferred items.

### TST-78: on macOS, `tests/test-multiline-env.sh` cannot make `multiline-env.sh` fail where it means to, so three of its checks fail and Phase 6 skips the target
- **Status: FIXED** (2026-12-22, Mac agent). PRJ-21's check fails the run's bare `mktemp -d` with a `mktemp` shim, which passes any other call through (`p_timeout`'s own names a template), and the `cat` shim that fails the write of `sandbox.local.env` compares inodes alone where the descriptor's `/dev/fd` node is no link, as `project-files.sh: _proj_fd_is()` does. 0 failures on macOS. Each repaired check was seen red on macOS against the defect it guards: `multiline-env.sh` going on when `mktemp -d` fails, and ignoring a failed write of `sandbox.local.env`.
- **Severity:** LOW (tests only; on a Mac the target went unmeasured: Phase 6's corpus pass found its oracle red on the pristine tree and skipped it). Found by PLAT-14's Phase 6 run on a Mac, 2026-12-22.
- **Confidence:** CONFIRMED (PLAT-14's run, at `eb67fbb`, and the file alone: 4 failures)
- **Location:** `tests/test-multiline-env.sh`: `CONVERT_TMPDIR="$TMP/no-such-dir" convert "$P21"`, and the shim's `[[ /dev/stdout -ef "$F25" ]] && exit 1`
- **Introduced:** `82cb9d9` (2026-12-08), PRJ-21's check with `TMPDIR` naming no directory, and `b959079` (2026-12-09), which renamed it `CONVERT_TMPDIR` and added the `cat` shim; both run on Linux only. PRJ-21's own Tests line, a dated record, still names the `TMPDIR` way.
- **What happens:** macOS's `mktemp -d` makes its directory in the user's temporary directory (`getconf DARWIN_USER_TEMP_DIR`) whatever `TMPDIR` says, so a `TMPDIR` that is not there failed nothing: the run converted the project and exited 0. The next check, a probe that cannot be written (`ulimit -f 0`), then found nothing left to convert and skipped, never reaching the probe. And `/dev/stdout` there is a node of fdescfs, which carries fdescfs's device and only the inode of the open file, so `-ef` never matched `sandbox.local.env`, the shim never failed the write, and the conversion succeeded.
- **Expected:** each check makes the failure it describes on every platform the suite runs on.
- **Found by:** PLAT-14's Phase 6 run on macOS (`ERROR: oracle 'test-multiline-env.sh' is not green on the PRISTINE tree`).

### TST-79: on macOS, `tests/test-git-config-isolation.sh` compares BSD `wc`'s padded count, so it fails and Phase 6 skips `tests/lib-git-config.sh`
- **Status: FIXED** (2026-12-22, Mac agent). The count goes through `tr -d ' '`, as the suite does elsewhere. 0 failures on macOS. The check was seen red there with one call recorded (`expected [0], got [1]`).
- **Severity:** LOW (tests only; on a Mac `tests/lib-git-config.sh` went unmeasured, as with TST-78). Found with TST-78.
- **Confidence:** CONFIRMED (PLAT-14's run, at `eb67fbb`, and the file alone: `expected [0], got [       0]`)
- **Location:** `tests/test-git-config-isolation.sh`: `check "neither gpg, the editor nor a hook from your configuration or template ran" "0"`
- **Introduced:** `60cb10e` (2026-12-14), with TST-69's fix, run on Linux only.
- **What happens:** BSD `wc -l` pads its count with spaces, so the check compared `       0` with `0` and failed with nothing having run.
- **Expected:** the count compared as a number, on every platform.
- **Found by:** PLAT-14's Phase 6 run on macOS (`ERROR: oracle 'test-git-config-isolation.sh' is not green on the PRISTINE tree`).

### TST-80: the `group` mutation job reaches its 90-minute limit
- **Status:** FIXED (2026-12-22, Linux agent). `group.sh` runs as two slices, `group-1` and `group-2` (`.github/workflows/hermetic-checks.yml`: `FALSIFY_GROUP_SLICES: 2`), and `tests/test-falsify-shards.sh` catches a slice missing from the matrix, a count that does not match it, an arm that does not slice and a rest arm that runs it too. A slice took 30 to 52 minutes in its first three runs (two on #496, one on main, 2026-12-22 and 23).
- **Severity:** MEDIUM. CI only, but it cancels the job at random, which leaves main without a green Tests run.
- **Confidence:** CONFIRMED
- **Location:** `.github/workflows/hermetic-checks.yml`: `FALSIFY_GROUP_TARGET: group.sh`
- **Introduced:** by growth of `group.sh` and its test since its shard was made (2026-11-26, at 219 mutants).
- **What happens:** the job, which ran the target whole, was cancelled at the limit on main (Tests run 50754796832, on 526853b3) and in the Nightly of 2026-12-22 (run 51029305783, the same commit). It took 87 minutes on the next pull request (#494), and 60 to 85 in the runs before.
- **Suggested fix:** split it by slices, as TST-43 did `repo-git-reset.sh`, rather than raise the limit.

### BLD-15: an image with `qmd=ON` no longer builds, because of a broken release of a dependency
- **Status:** FIXED upstream: `stdout-update` 4.1.2, out on 2026-12-22 at 22:02 UTC, holds the module its `package.json` names, and on 2026-12-23 the plain install in a `node:26` container gave a working qmd 2.9.0 with it. #496 (2026-12-22) had the qmd layer run a script that put 4.0.1 in where the plain install failed on that file. It was merged two hours after the mended release and never ran in a build of main, so it was removed on 2026-12-23, the user's choice: it knew this one release and no other.
- **Severity:** MEDIUM. Every new build with `qmd=ON` fails, unless docker still has the layer cached.
- **Confidence:** CONFIRMED
- **Location:** `Dockerfile`: `ARG INSTALL_QMD=0`
- **Introduced:** upstream, on 2026-12-22: `stdout-update` 4.1.1 holds its code in `dist/` while its `package.json` names `lib/` (its issue #1161).
- **What happens:** qmd 2.9.0 pins `node-llama-cpp` 3.22.3, which takes `stdout-update@^4.0.1` and imports it as it loads, so its install script dies with `ERR_MODULE_NOT_FOUND` and npm removes qmd again. The Nightly's `agents` image did not build, and cases 700, 710, 720 and 725 failed with it (run 51029305783). `ipull` 3.9.6, out the same day, pins 4.0.1 for itself only.
- **If it happens again:** npm ignores `overrides` for a global install, so put the older version in after an install without scripts, only where the plain one fails for this reason, as 46c3b4de did.

### TST-81: the historical gate failed once in the floor job; two calls in the test it runs could share a scratch directory
- **Status:** FIXED (2026-12-23, Linux agent). `mb_run()` in `tests/test-integration-lib.sh` makes its directory with `mktemp -d`. That this is what failed on 2026-12-22 is inferred, not shown: that run's log does not name the assertion, which the gate's message has done since #496.
- **Severity:** LOW. Tests only, seen once, but it turned main red.
- **Confidence:** CONFIRMED for the defect (forced, below); LIKELY as the cause of that run.
- **Location:** `tests/test-integration-lib.sh`: `mb_run()`
- **Introduced:** 3cb0955d (2026-08-11), with one pair of calls that could fail; dff7e42c (2026-12-12) added three calls, and with them the other three pairs.
- **What happens:** in main's Tests run 51105079648 (on 5983c7a9) the bash-floor job failed on `#3 SURVIVED: the DEFECTIVE test does not notice the mutant`, "expected SURVIVED, got KILLED (signal=exit+failline)": the inner test, green on the undamaged library a moment before, printed a `FAIL:` on the damaged one. The same job passed on #494, whose tree is the same. `mb_run()` named its scratch directory `mb-scratch-` and `$RANDOM`, and took the first `case-*` directory in it for its own. Where two of its five calls drew the same number, the later one could read the earlier one's directory, and the test failed on a library with nothing wrong.
- **Evidence:** made to share a number, calls 1 and 2, 1 and 4, 2 and 4, and 3 and 4 each fail the test in 3 or 4 runs of 4, and the other six pairs never. Four pairs of 32,768 numbers make that about one run in 8,000, on a runner of any speed; the gate was not slow in the run that failed (117 s, where it took 111 to 128 in the 24 runs around it), and that is its only failure in the 95 red Tests and Nightly runs since 2026-11-16. The gate's own step, run 1,249 times in `ubuntu:22.04` with 5983c7a9's tree, did not fail, which leaves no room for a common cause and is expected of this one.

### TST-82: three tests' signal checks fail wherever the suite starts with SIGINT or SIGHUP ignored
- **Status:** FIXED (2026-12-23, Linux agent), as TST-63 fixed two other tests: `tests/test-falsify-run.sh`, `tests/test-run-all.sh` and `tests/test-version.sh` start what they signal through GNU env's `--default-signal` where `env` has the option, and where the signal is still ignored print a `NOTE:` that the check is not applicable.
- **Severity:** LOW. Tests only; CI and `verify-on-host.sh` start the suite with both signals at their defaults.
- **Confidence:** CONFIRMED
- **Location:** `tests/test-falsify-run.sh`: `a run interrupted in its coverage pass exits on the signal (128+INT)`; `tests/test-run-all.sh`: `for sig in TERM:143 INT:130; do`; `tests/test-version.sh`: `sent to the subshell that asks git alone`
- **Introduced:** with each check: fcb4a499 (2026-11-03), 2020147d (2026-11-04) and 3e75c507 (2026-11-05). TST-63's fix (2026-12-10) missed the first two; the third guarded SIGINT only.
- **What happens:** each starts a program under `set -m` and sends it a signal. `set -m` cannot undo an ignore the test itself inherited, and bash cannot trap a signal it started with ignored. In a suite a script starts with `&`, SIGINT is ignored: the interrupted falsify run went on, was killed after 10 s, and three checks failed; so did `INT to the driver` in the second. Under `nohup`, SIGHUP is: the third's check of the subshell alone failed.
- **Suggested fix:** TST-63's.

### BLD-16: the release check counts the changelog's headings, not its entries
- **Status:** FIXED (2026-12-23, Linux agent). `changelog-coverage.sh` counts each top-level bullet under Unreleased, and prose that comes before a heading's first bullet. `tests/test-changelog-coverage.sh`: headings alone raise the alarm and fail `--check`; bullets and prose are counted; each seen failing on the old count.
- **Severity:** LOW. A release tool, run by hand; no release was cut from an empty section.
- **Confidence:** CONFIRMED
- **Location:** `changelog-coverage.sh`: `entries="$(printf`
- **Introduced:** 8a3af57d (2026-08-31), with the script, for the blind `--check`. The count was right while each entry had a heading of its own, and wrong since they stand under Added, Changed and Fixed.
- **What happens:** it counted the lines that start with three hashes. Unreleased is written as Added, Changed and Fixed with a bullet an entry, so on 4ad950e3 it reported 3 entries where there were 111, and `--check`, whose one job is to stop a release whose notes describe nothing, exited 0 on a section with those headings and nothing under them.
- **Expected:** the number of entries, and exit 1 when there is none.

### DOC-26: the Bitbucket and GitLab allowlist notes say the image has no `git-lfs`, which `git-lfs=ON` installs
- **Status:** FIXED (2026-12-23, Linux agent), with the `gitlab-cli` key. The two fragments and `docs/components/bitbucket-gitlab.md` no longer say it; the GitLab ones name the `git-lfs` key. Corrected with it: `docs/components/dynatrace-clis.md` called `dtctl` and `dtmgd` "the two tools" of `tools.d/`, untrue since `acli`.
- **Severity:** LOW (documentation only).
- **Confidence:** CONFIRMED
- **Location:** `allowlist-domains.d/gitlab.txt`, `allowlist-domains.d/bitbucket.txt` and the two tables of `docs/components/bitbucket-gitlab.md`.
- **Introduced:** the `git-lfs` key (v0.12.0), which left the notes of the `bitbucket` and `gitlab` keys, written days before it, as they were.
- **What happens:** a reader on GitLab.com learns that Git LFS objects are allowed but that nothing in the image can use them, and does not look for the key.
- **Expected:** the notes name the key.

### LNCH-40: the launcher puts your GitHub tokens on docker's command line, where every user of the machine can read them
- **Status:** FIXED (2026-12-23, Linux agent), with the `gitlab-cli` key, whose `GITLAB_TOKEN` was first passed the same way. All three go as `-e NAME`, and docker takes the value from the launcher's environment; `COPILOT_GITHUB_TOKEN`, which may come from the group's `gh` login, is exported for it. `tests/test-env-file.sh` and `tests/test-tool-config-mounts.sh` check that the container is given each token and that no argument of `docker run` holds its value; each was seen failing on the old form.
- **Severity:** MEDIUM. Another account on the machine is needed, and most of these machines have one user. Found by an automated review of the `gitlab-cli` commit.
- **Confidence:** CONFIRMED. `ps` showed the variable, value included, in the command line of a container running on the Linux agent's machine.
- **Location:** `sandbox.sh`: the `GITHUB_PERSONAL_ACCESS_TOKEN` and `COPILOT_GITHUB_TOKEN` lines of `launcher_env`.
- **Introduced:** before 2026-07-24 (8bcaa0ef, which renamed the launcher, already has both).
- **What happens:** `docker run -it` stays in the process list for as long as the container runs, with its arguments, which Linux and macOS show to every user. A token given as `-e NAME=value` is one of them.
- **Expected:** no token in any argument.

### RT-24: during the container's start-up, the values of `container.env` stand in the arguments of a process every user of a Linux host can see
- **Status:** FIXED (2026-12-24, Linux agent), as suggested. `entrypoint.sh`: `as_sandbox_user()` sends the values through a pipe, which a bash on the user's side reads, closes, and leaves by `exec`; `run_services()` uses it too, so no other hand-over is left, and `env -u` drops the runner's path overrides there. `tests/test-env-file.sh` (E11) and `tests/test-entrypoint-wiring.sh` check that every value arrives, that none is in an argument of `runuser`'s, and that the command keeps its status, its stdin and no descriptor of the pipe's; each was seen failing on the old form.
- **Severity:** LOW. `container.env` is documented as holding no secret; the exception is a variable this machine passes through `SANDBOX_ENV_PASSTHROUGH`, which may be one. Found by the review of LNCH-40's fix.
- **Confidence:** CONFIRMED for the wrapper alone: `runuser -u nobody -- env MY_SECRET=… sleep 4` in a container showed `runuser` with the value in the host's `ps` for the whole four seconds. Not caught in a real launch, whose steps were over too soon with nothing to install.
- **Location:** `entrypoint.sh`: `as_sandbox_user()`, and `run_services()`, which builds its own `env` list for `start`. The final shell's `exec env "$@" /bin/bash -l` replaces its own arguments at once.
- **Introduced:** with `container.env`'s hand-back to the sandbox user, before this review's window.
- **What happens:** `runuser` waits for its command, and its arguments hold every `NAME=value` it was given. On a Linux host the container's processes are the host's, so any user reads them with `ps` while a step runs: minutes, for a first Ruby or Android SDK install. On Docker Desktop and Colima they are in the VM.
- **Expected:** no value in an argument of a process that stays.
- **Suggested fix:** hand the list to the user's side on a descriptor, and let a shell there read it and `exec env` the command, whose own arguments are gone at the exec, with the descriptor closed first so that nothing a step leaves running keeps it. Not through `runuser`'s environment: it runs as root, and a key of `container.env` must reach no root process.

### DOC-27: the GitLab page says the first place with a value for `GITLAB_TOKEN` wins, but an empty one wins too
- **Status:** FIXED (2026-12-24, Linux agent), with the `heroku-cli` key, whose page was first written with the same sentence. Both say that the first place that sets it wins, even to nothing.
- **Severity:** LOW (documentation only). Found by the review of the `heroku-cli` change.
- **Confidence:** CONFIRMED. With `HEROKU_API_KEY=fromfile` in `sandbox.local.env` and an empty one in the shell, `load_env_defaults()` left it empty; `GITLAB_TOKEN` goes the same way.
- **Location:** `docs/components/gitlab-cli.md`, above its table of places.
- **Introduced:** the `gitlab-cli` key (v0.13.0).
- **What happens:** a reader whose shell exports an empty `GITLAB_TOKEN` expects the one in the project's `sandbox.local.env` to be used, and glab runs without a token. The page's own advice, to start a project with `GITLAB_TOKEN= GITLAB_HOST= ./runme.sh`, relies on the opposite.
- **Expected:** the page says that an empty value counts.

Looked into and not filed: `android_sdk_arch()` (BLD-13's fix) asks the daemon with `docker version`, so under 8 mutants of `sandbox-common.sh` a test of its oracle reached a `docker version` behind a tripwire (2026-12-17); run as they are, the tests that name the Android SDK reach none (measured). It is a read-only query, as `docker context inspect` is for TST-72. Also: `submodule.<name>.gitdir`, which git 2.56 reads under `extensions.submodulePathConfig` and the launcher does not. Pointed at a bare repository planted in the checkout, with a `post-checkout` hook, `git submodule update --init` refused it ("refusing to create/use … in another submodule's git dir"), and the hook did not run (git 2.56.1).

### ENV-12: `_ver_run()`'s time limit does not cover the open of its FIFO, so on macOS a sync or `--version` can hang for good
- **Status:** FIXED (2026-12-24, Mac agent), as suggested. `version.sh`: `_ver_run()` opens both ends before it starts the command, which inherits the end it writes and no other. `tests/test-version.sh` kills the command as soon as it is started, which hung the old form everywhere, not only on macOS; checks that the command holds the FIFO as its output alone; and runs it with 10 to 18 descriptors. With the fix, four loops at once made 4,128 calls in 45 s with none stuck.
- **Severity:** MEDIUM. Nothing is lost and a sync can be run again, but it stops without a word, in the middle of a project whose files are part new and part old.
- **Confidence:** CONFIRMED. Found on 2026-12-24, when one of eight syncs on a Mac sat for five minutes: `sample` showed the shell in `open()`, called from a redirection, with no child left. Then five of six loops got stuck within 40 s on macOS 27 with bash 5.3.20, three of them a FIFO, a `printf` and an open with no `version.sh` in it, after 15 to 62 calls.
- **Location:** `version.sh`: `_ver_run()`.
- **Introduced:** with GIT-50's fix (`012240c`), which put the FIFO in the place of a process substitution.
- **What happens:** the command was started in the background with its output sent to the FIFO by name, and the shell then opened the FIFO by name to read. That open waits until a writer has it open, and only the read after it has a limit. A command killed before then leaves it waiting on any system. On macOS so does one that only finishes quickly: it can open the FIFO, write and close it before the waiting open is woken, which then finds no writer and waits again.
- **Expected:** the limit covers every wait, as the comment above the function says.
- **Suggested fix:** hold the FIFO open for reading and writing, which waits for no one, while each end is opened; then start the command on the end it writes. Not that first descriptor as its output: it reads too, so a command writing on after the read has stopped would wait for itself, not die of SIGPIPE.

### TST-83: on a Mac, `tests/test-version.sh`'s "off macOS" check fails, because nothing in it says it is off macOS
- **Status:** FIXED (2026-12-24, Mac agent). The check puts a `uname` that prints `Linux` first on `PATH`, as the checks before it put one that prints `Darwin`. Seen red with `_ver_git_runs()`'s test for macOS inverted.
- **Severity:** LOW (tests only). Found on 2026-12-24 running the suite for ENV-12's fix.
- **Confidence:** CONFIRMED
- **Location:** `tests/test-version.sh`: `off macOS, xcode-select's answer does not stop git`
- **Introduced:** with GIT-28's fix.
- **What happens:** the check fakes an `xcode-select` that names no developer directory and expects git to run all the same. On a Mac whose `git` is `/usr/bin/git` the real `uname` says `Darwin`, so `_ver_git_runs()` rightly refuses to run it and the version is `unknown`. On a Mac with Homebrew's git first the check passes without testing anything.
- **Expected:** the check makes the platform it is about.

### TST-84: under Claude Code's `rm` stand-in on a Mac, `tests/test-version.sh`'s descriptor check takes the stand-in's complaint for `version.sh`'s
- **Status:** FIXED (2026-12-24, Mac agent). `rm_fd10_28()` finds `rm` fit for the check only when it removes the directory and says nothing. Otherwise the check is a `NOTE:`, as it is on Ubuntu (issue #484). In a terminal and in CI it runs whole.
- **Severity:** LOW (tests only, inside Claude Code). Found with TST-83.
- **Confidence:** CONFIRMED
- **Location:** `tests/test-version.sh`: `rm_fd10_28()`
- **Introduced:** with issue #484's fix, which looked only at whether the directory was gone.
- **What happens:** macOS's `/bin/sh` starts the stand-in with ten descriptors, where Ubuntu's cannot. It removes the directory but prints `redirection error: cannot duplicate fd`, so the check ran, and failed on output that is not `version.sh`'s.
- **Expected:** as on Ubuntu, the check is named as not applicable there.

### PRJ-36: `project.sh rm --yes` removes a setup while its container runs, where the setup lies in a folder of its own
- **Status:** FIXED (2026-12-29, Linux agent). `project.sh`: `prj_running()` also asks docker for running containers with the label `ai-containers.project` of this setup, which a container has from the image it was made from, whatever name that image has now. `tests/test-project-rm.sh`, seen failing first; on a real docker a container of an image that was built again since was found by the label and not by the name.
- **Severity:** MEDIUM. The sandbox stays what it was, but the promise "it refuses while a container of the project runs" did not hold, and `rm` took the settings and scripts away under a session.
- **Confidence:** CONFIRMED, with the suite's fake docker for `rm`.
- **Location:** `project.sh`: `prj_running()`
- **Introduced:** with `rm` in `project.sh` (2026-11-14). Reached by a setup whose `sandbox.local.env` names the project with an absolute `SANDBOX_WORKDIR`, which one had to write by hand.
- **What happens:** `rm`, `mv` and `gc` took a container for the project's by what it mounts of `.ai-containers`, by the image's name, or by its set of copies. A container that works in another folder than the setup's mounts nothing of `.ai-containers` in `open` mode; and docker's `ancestor=<name>` filter finds the containers of the image that has the name now, so after the next `./build.sh` it missed those made before.
- **Repro:** a setup `boxes/alpha` with `SANDBOX_WORKDIR=<…>/alpha` and `SANDBOX_MODE=open`; `./runme.sh`, change `sandbox.conf`, `./build.sh` in a second terminal; `./project.sh rm boxes/alpha --yes` → removed, exit 0, the container still running.
- **Expected:** `ERROR: a container of this project is running: …; nothing was removed.`

## 10. What each reviewer covered

Each reviewer's account of what it checked and found sound, and what it could not cover. A "not filed" here is a lead, not a finding.

### GIT

Checked and found sound: GAP-15's `_git_seq_exec()` (the `exec` line test matches git's `is_command`; the strategy read from `rebase-merge/strategy` and from `sequencer/opts` as git reads it; the `apply-opt` allow-list; no other `am` or rebase state file runs a program, checked against git's source; a stopped rebase in a linked worktree is named, run); the GIT-105 and GIT-108 record (paths with a newline `%q`'d and read back with no eval, no link identity written, `obs` and `?` lines never taken for git lines, `want:` growth per launch bounded by `SANDBOX_GIT_MAX`); GIT-106's `_git_prog()` (word splitting, quoting, `~`, every wrapper's and interpreter's options, how git runs credential, askpass, gitproxy, gpg and `remote.*.vcs` values; no silent pass found apart from GIT-110's `/proc` names); GAP-31's legacy-remote listing; every new `WARNING:` and `NOTE:` renders the agent's bytes; `init.templateDir` is not honoured from a repository's own config on a re-init (run), so not a gap. `tests/test-git-internals-ro-reports.sh` green at `949705a` (123 PASS).

Not covered: macOS and APFS (firmlink spellings, BSD `stat` birth times); the full index, scan and config test files (only targeted repros and the reports file ran). Not filed: `http.cookieFile` with `http.saveCookies`, which can make git overwrite a host file, needs an HTTP server to confirm.

### LNCH

Checked and found sound: the vault's `.obsidian` (LNCH-36: the overlay in every writable mount that shows the vault, made where there is none, the link refusal, a vault root of mode 000 refused, an unlistable folder under `.obsidian` refused by the FIFO search, `_obs_plugins_name()`'s parsing in the C locale and its record lines, `_obs_read_prog`'s descriptor check); LNCH-35's `_pointer_ro_why()`, `_bind_who()` and `_bind_way_out()`; `_group_volume_ensure()`'s race loop and label checks never mount a foreign volume; `rvm_volume_ensure()`'s four-label check; the cache copy (`cp -dR` as the agent from a read-only `/src`, `--network none`, `--pull=never`), `cache_volume_copy_qmd()` copying only from a volume labelled for the source group; the `tmpslot` label and the filter on `AI_AGENT_TMP_RUNNING`; `_group_scratch_mount()`'s skip of `.local/state` (T93, G335); LNCH-29, LNCH-31, LNCH-32, LNCH-33 and LNCH-34's fixes; `container_env_filter()` refuses every launcher `-e` name, the Android, PHP and identity variables and `GIT_USER_INITIALS` among them; `GIT_USER_INITIALS` and `AI_MACHINE_NAME` ignored from `sandbox.env` and taken from `sandbox.local.env` (run). Hermetic tests green at `949705a`: `tests/test-identity-env.sh`, `tests/test-env-file.sh`, `tests/test-vartmp-volume.sh`, `tests/test-agent-tmp.sh`, `tests/test-cache-volume.sh`, `tests/test-launcher-dir-ro.sh` (314 PASS, 2 SKIP).

Not covered: macOS, Colima, a real drvfs or casefold filesystem and an SELinux daemon (LNCH-32 and the Colima and Windows branches read only); the git half of `launcher_ro_overlay()` beyond where the vault and scratch code touch it.

### PRJ

Checked and found sound: `group.sh`'s `_vol_label()`, `_vol_group()` and `_vol_not_ours()` never take a failed label read for "no label", and temp, cache and Android SDK volumes are judged by label and exact name; `rm` refuses before acting when docker cannot be reached; `list` and `gc` with docker down show `unknown` and exit 1; `project.sh`'s window changes (PRJ-12 to PRJ-14, `prj_resolve()`, the DETACHED and MODULE records); `sync-to-projects.sh`'s `sync_one` under `set -e`; `project-files.sh`'s checked reads and writes; `migrate-runme.sh`'s and `multiline-env.sh`'s exit statuses; `bump-sandbox-version.sh`'s undo trap and base-10 marker; CI passes `BASE_REF`; `shared-files.sh` against the Dockerfile's `COPY` sources; `ai-containers-report.sh` renders every field. Hermetic tests green at `949705a`: `tests/test-group-lifecycle.sh`, `tests/test-project-{tool,rm,mv,gc}.sh`, `tests/test-project-init.sh`, `tests/test-project-init-wizard.sh`, `tests/test-project-files.sh`, `tests/test-sync-run.sh`, `tests/test-sync-project.sh`, `tests/test-sync-no-follow.sh`, `tests/test-sandbox-schema.sh`, `tests/test-report.sh`, `tests/test-multiline-env.sh`, `tests/test-migrate-runme.sh`, `tests/test-check-sandbox-version.sh`.

Not covered: `project.sh mv` and `gc` beyond the window's diff; real docker's `system df -v` for `list --sizes`; the launch half of PRJ-30 (read only).

### REPO

Checked and found sound: `repo-git-reset.sh` runs no git on the volume's `.git` (a private clone with hooks, fsmonitor, replace refs and grafts off; alternates added only when the volume names none; no gitlink followed while a nested `.git` exists; `.gitmodules` not read); REPO-19 to REPO-23's fixes (`clean` before `checkout`, the DETACHED, MODULE and END records rendered and counted by both readers, STALE or no primary leaving the repo and its working copies untouched with a non-zero exit); `pull`'s refusals as AGENTS.md lists them, the 512 MiB bound and the REPO-6 undo; REPO-24, 25, 27, 28 and 31 (every `--all` step checked, failures named, exit 1); the registry (REPO-26, 29, 30, #430: names compared as strings in the C locale, an unreadable registry refused before any change); `docker_volume_labels_load()`; `ai_containers_owner_id()` and `ai_containers_owner_known()`; `version.sh`'s ENV-10 and ENV-11 fixes; the env layers against AGENTS.md. Hermetic tests green at `949705a`: `tests/test-repo-git-reset.sh` (214), `tests/test-repo-destructive.sh` (404), `tests/test-repo-registry.sh` (129), `tests/test-version.sh` (118), `tests/test-version-list-off.sh` (31), `tests/test-sandbox-env.sh` (60).

Not covered: the macOS, BSD and uutils paths of `_ver_cat_own()`; `project.sh` beyond its reading of the inspect records.

### RT

Checked and found sound: #472's ICMPv6 rules (an unprivileged ICMPv6 socket here sends only echo requests, so only the kernel sends neighbour discovery, and the foreign-source drop now covers every protocol, closing the echo-reflection path); #464's `_recent` sets (only the refresh's lookups of baked names and self-heals add to them; the trusted map is keyed on an allowlisted question name and kept root-only; loopback, link-local and the container's own nameservers excluded; a forged IPv6 source dropped); `agent-tmp.sh`'s pruning (its own uid's folders only, links skipped, the running list honoured, nothing pruned for `?`, ctime, `--now` never from the environment; 200,000 matching folders cost 0.9 s); `setup_agent_tmp()`; the Android root steps (`chown_android_sdk_root()`'s `-h` and link guards, `_link_android_sdk_bins`); the cache copy's root steps; RT-18's watchdog fix; no `container.env` key reaches a root step. Hermetic tests green at `949705a`: `tests/test-refresh-ipset.sh`, `tests/test-blocked-capture.sh`, `tests/test-agent-tmp.sh`, `tests/test-entrypoint-wiring.sh`, `tests/test-agent-tools-reconcile.sh`, `tests/test-extract-discovery.sh`, `tests/test-capture-destinations.sh`, `tests/test-start-services.sh`, `tests/test-profile-scripts.sh`, `tests/test-cache-volume.sh`, `tests/test-vartmp-volume.sh`.

Not covered: a real `tshark`, `tcpdump`, `ipset` or root (which decides how far RT-20's first half reaches); the inside of `android-sdk-reconcile.sh` beyond its lock; the PHP and media Dockerfile layers.

### BLD

Checked and found sound: `validate_config`'s patterns for `php-extensions`, `tesseract-languages` and `android-sdk-packages` admit no shell metacharacter, lists are split with `read`, and the Dockerfile's loops see validated words only; the new build args are emitted only when their key is on (driven through `build.sh` with a fake `docker`); the PHP layer (Surý's key compared with the pinned fingerprint, `Release` checked before apt sees the repository, `--error-on=any`, the series checked by name and the installed `php<ver>-cli` checked to be Surý's, the source and key removed in the same layer, `libpcre2` breaking no later layer, xdebug installed off, `php -r ''` required silent); every allowlist fragment against its design; provenance (#467: one fragment list behind `generate_allowlists` and `ai_containers_config_digest()`, runtime-only keys left out of the digest); the Android root steps; rvm by version number (#477). Every PHP, Android SDK, media and Figma design decision is implemented, and every component has its page, index row and AGENTS.md paragraph. Hermetic tests green at `949705a`: `tests/test-php.sh`, `tests/test-android-sdk.sh`, `tests/test-android-sdk-reconcile.sh`, `tests/test-media-tools.sh`, `tests/test-build-args.sh`, `tests/test-validate-config.sh`, `tests/test-allowlists.sh`, `tests/test-dockerfile-layers.sh`, `tests/test-provenance.sh`, `tests/test-rvm-reconcile.sh`.

Not covered: no image was built and no integration case run; the Dockerfile's `RUN` lines were read, not executed; real-network behaviour of `sdkmanager`, Composer, the rvm installer and Surý's apt resolution was not measured.

### TST

Checked and found sound: `tests/run-all.sh`'s `RA_ORDER`, its bookkeeping of tests not run, `RA_STOP_AT_FAIL` (decided only on a log read to its end), `TEST-TIMEOUT:`, per-test clocks and process groups, TST-40 and TST-45; `tests/falsify/run.sh`'s `--slice` (identities dealt whole and deterministically, an empty slice refused, every identity dealt elsewhere recorded), the `ELSEWHERE|` skip in `tests/falsify/check-ledger.sh` (an identity in neither set is still stale), the mutant list on a descriptor of its own; CI's matrix and `FALSIFY_*_SLICES` cover the 58 targets exactly once, and Phase 6 runs the same targets with the same flags; `.github/workflows/update-nvm-version.yml` (TST-39); `.github/workflows/nightly.yml`'s Android step and every case run nightly; `git_config_isolate` and the floor canary (every test that commits or tags isolates its git configuration or uses a stub git); `tests/test-code-references.sh`'s three spellings; the build-guard sweep; `p_timeout` (TST-62); the integration harness (cases 087, 088, 090 and 520 each with a positive control and a patch that removes the protection). Green at `949705a`, several under `LC_ALL=de_DE.UTF-8` with the editor disabled: `tests/test-falsify-shards.sh`, `tests/test-layer-containment.sh`, `tests/test-integration-shim.sh`, `tests/test-integration-runner.sh`, `tests/test-verify-exit-code.sh`, `tests/test-lib-verify-repo.sh`, `tests/test-mutations.sh`, `tests/test-run-all.sh`, `tests/test-portability.sh`, `tests/test-code-references.sh`, `tests/test-git-config-isolation.sh`, `tests/test-build-guard.sh`, `tests/test-hermetic-env.sh`.

Not covered: `tests/test-falsify-targets.sh` hit the reviewer's 900 s bound on the loaded host (6 PASS, 0 FAIL by then); `tests/test-falsify-run.sh`, the falsify runner and the integration runner were not run (the brief ruled them out); the new integration cases were read, not run; `fr_run_mutant`'s order rerun was read, not exercised.

### DOC

Checked and found sound: `tests/test-code-references.sh`, `tests/test-docs.sh`, `tests/test-sandbox-env.sh`, `tests/test-falsify-shards.sh` and `tests/test-cache-volume.sh` pass; every backticked `name()` in AGENTS.md, README.md and the docs is defined; every cited test, `services.d`, `tools.d` and workflow path exists; every integration case and mutation cited exists; every markdown link and anchor resolves; the CI shard list in AGENTS.md, docs/testing.md and docs/contributing.md matches `.github/workflows/hermetic-checks.yml`, and so does Phase 6's target list; `AI_CONTAINERS_SHARED_FILES`; every variable docs/configuration.md calls forwarded is passed with `-e`, defaults included; the portable and machine-only lists; every `sandbox.conf` key in AGENTS.md and the component index, each documented example value passing or failing `validate_config` as documented; docs/repos-and-mounts.md's mount table; the groups and troubleshooting texts against the code; self-healing and the hour-long sets in docs/security.md item 5; all 109 status lines of the 2026-11-17 logs name what exists, and the fixes spot-checked are in the code (DOC-14 to DOC-17, GIT-107, LNCH-30, LNCH-31, LNCH-35, RT-15, RT-17, REPO-29, PRJ-21, PRJ-23, PRJ-26, PRJ-29, GAP-16, GAP-27, GAP-29, GAP-2's `sandbox.sh` row); the project-tool design's amendment; the Mac re-check plan, report-only, its outcome recorded in the `/var/tmp` follow-up backlog.

Not covered: the v0.11.0 CHANGELOG body beyond the window's edits; the component pages other reviewers owned; review-log fixes checked for presence in the code, not run.
