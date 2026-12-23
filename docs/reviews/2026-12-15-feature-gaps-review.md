# Feature-gaps review — 2026-12-15

- **Review date:** 2026-12-15
- **Last reviewed commit:** `949705a` (`949705abec6643b661eba9bc497295f79472162c`, main, 2026-12-15)
- **Scope:** the window `104fcc8..949705a` (since the [2026-11-17 review](2026-11-17-feature-gaps-review.md)): every design, plan and backlog written or changed in it (the persistent agent scratch, the `/var/tmp` and cache volumes and their follow-up backlog, the Mac re-check, the PHP, Android SDK and Expo, Figma and media-tools components), the docs' promises, and the tests the window's code needs. Found by the same eight reviewers as the companion bugs review; GAP-1 to GAP-32 are known and not repeated.
- **Companion:** [2026-12-15-bugs-review.md](2026-12-15-bugs-review.md), which holds the method, the numbering and each reviewer's coverage.
- **A gap** is something promised, or needed to keep a promise, that is not there at the reviewed commit: a design or doc claim the code lacks, a test that cannot fail, a behaviour that matters with no test.
- **Who picks up what:** assigned 2026-12-15 in the "Who picks up what" table of [2026-10-26-platform-issues.md](2026-10-26-platform-issues.md): every gap to the Linux agent, but GAP-38's run on Colima, which is the Mac agent's.

## Summary

6 gaps, and GAP-39, found later (2026-12-23). Every design and plan of the window was checked against the code: the PHP (D1 to D14), Android SDK and Expo (D1 to D15), media-tools (D1 to D6) and Figma designs are implemented as decided, and so are the `/var/tmp` follow-up backlog's DONE items; what is missing is mostly tests, one of them for a whole feature never seen working (GAP-37), and two behaviours: an in-use check before a group's directory is removed (GAP-35), and a listing of the working copies `reset` removes (GAP-36).

| ID | Area | Priority | Gap |
|---|---|---|---|
| GAP-33 | GIT | LOW | G330's and G323's checks that nothing is named pass when the launch is refused |
| GAP-34 | LNCH | LOW | nothing tests that the cache copy's `docker run` passes the SELinux option |
| GAP-35 | PRJ | LOW | `group.sh rm` never checks whether a running container uses the group's directory |
| GAP-36 | REPO | MEDIUM | `reset` removes every `:rwcopy` working copy of the repo, another home's included, without naming one or counting its work at risk |
| GAP-37 | RT | MEDIUM | the trusted-nameserver self-healing of #464 has never run against a real `tshark` |
| GAP-38 | RT | LOW | case 530 has no copy-as-root mutation, and the cache volume has no recorded Mac run |
| GAP-39 | PRJ | LOW | a sync does not say which files it brought that a project tracking `.ai-containers/` lacks in git |

## 1. Host-side launcher: git internals

### GAP-33: G330's and G323's checks that nothing is named pass when the launch is refused
- Status: DONE (2026-12-15, Linux agent). The six G330 checks (inside the loop over git's own strategies) and G323's require `LAUNCH_RC` 0, and so do two more the plan's review found, G320's "does not take it for a new repository" and G332's "once: the launch after says nothing of it". Each was seen to pass on a launch that refuses before and to fail after: under a launcher copy that refuses every launch ("no rebase"), one that refuses where a stopped rebase has no `exec` line (three), one that refuses where `apply-opt` holds only harmless options (two), and, for G323, a refused launch forced in a copy of the test.
- **Area:** tests / git internals
- **Source:** the 2026-11-17 feature-gaps review, GAP-26: a check of an absence must also require the launch to have run (`LAUNCH_RC` 0); AGENTS.md: "Every case must have been seen failing".
- **Current state:** seven negative checks of the window have no `LAUNCH_RC` test: in `tests/test-git-internals-ro-reports.sh`, six of G330's ("no rebase, nothing said", "with no exec line is not named", "git's own strategies", "cherry-pick with git's own strategy", "options that only match a patch", and the one with none), and in `tests/test-git-internals-ro-index.sh`, "G323 a record that can be written says nothing". G334 has one. Shown: a launcher copy damaged to refuse whenever a stopped rebase has no `exec` line gives `LAUNCH_RC=1`, and G330's condition still passes.
- **Value / priority:** LOW. The checks guard against noise, and each would pass a launcher that refuses outright.
- **Suggested approach:** add `[[ "$LAUNCH_RC" == 0 ]] &&` to each, and see each fail under the refusing copy.

## 2. Host-side launcher: mounts and group volumes

### GAP-34: nothing tests that the cache copy's `docker run` passes the SELinux option
- Status: DONE (2026-12-17, Linux agent). `tests/test-selinux-label.sh` launches with an old `.cache` and no cache volume, and asserts label=disable on the copy's run on an SELinux daemon and none on an AppArmor one; with the option taken out of `cache_volume_copy_old()` the first fails.
- **Area:** tests / launcher (`sandbox-common.sh`: `cache_volume_copy_old()`)
- **Source:** AGENTS.md, "SELinux daemons": "A new `docker run` with a host bind mount must pass the option too". `cache_volume_copy_old()` (`2e42fb6f`) is such a run; AGENTS.md's list of callers leaves it out (DOC-23).
- **Current state:** with `${selinux_opt:+"$selinux_opt"}` removed from that `docker run`, `tests/test-cache-volume.sh` and `tests/test-selinux-label.sh` both stay green (rc 0, no `FAIL:`; re-run by the coordinator). Case 530 runs on CI's Ubuntu, which has no SELinux, so it cannot see the loss either. On openSUSE or Fedora the copy would then fail with "Permission denied", and the group's cache would start empty, with a `WARNING:`.
- **Value / priority:** LOW. The option is there today; nothing would notice its loss.
- **Suggested approach:** in `tests/test-selinux-label.sh`, assert `--security-opt=label=disable` on the copy's run for an old `.cache` and `SELINUX_LABEL=disable`, and see it fail without the option.

## 3. Host lifecycle scripts

### GAP-35: `group.sh rm` never checks whether a running container uses the group's directory
- Status: DONE (2026-12-15, Linux agent). `cmd_rm()` refuses while a running container has a mount whose source, as `docker inspect` reports it, is the group's directory or lies in it, spelled as given or resolved (`_dir_busy()`), and while docker cannot list or inspect a container still running; one gone before its inspect is passed over, and so is one labelled with another home's `ai-containers.owner` (an id of the form `ai_containers_owner_id()` writes, so docker's `<no value>` is no other home's), which a launch now puts on its container (the review of the fix: on Docker Desktop shared by WSL distros a bind's source reads alike for two homes with one user name); with no owner key in this home every labelled container counts; a stated limit: a home whose `project-id.key` was deleted and made again (by its next build or launch) while its container runs takes that container for another home's; the container is named, and `rm` asks again after its question. Matched by the source path docker reports, spelled as given or resolved, so where Docker Desktop reports another spelling of a host path it is not matched. WSL's Docker Desktop reports the path given (measured for PRJ-17 of the 2026-11-17 review); Docker Desktop for Mac is not measured, since no agent has one (PLAT-3), and waits with PRJ-17's measurement among the Mac agent's deferred items in the platform issues' pickup table (DOC-25). `tests/test-group-lifecycle.sh` and `tests/test-agent-tmp.sh` (the label); seen failing first. Was: OPEN (filed 2026-12-15).
- **Area:** `group.sh`
- **Source:** `group.sh`'s own comment, "Never yank a volume out from under a running container", and AGENTS.md says that `rm` "refuses while a running container mounts a volume it would remove". The only check in use is per volume, and only for the volumes `rm` would remove.
- **Current state:** when another home made the group's volumes (usual for `default` on a Docker Desktop shared by WSL distros) all of them are kept, no in-use check runs, and `rm` deletes `~/.ai-containers/<group>`, its credentials and agent state, under this home's own running container. A group with no volumes was never covered either. Shown with the test's fake `docker`: a running container mounting the group's temp volume, both volumes another home's, `group.sh rm default --yes` → rc 0, the directory gone. The test "PRJ-16 rm of a group whose volume another home made and uses removes the directory" pins this on purpose, taking the container for the other home's.
- **Value / priority:** LOW
- **Suggested approach:** before removing the directory, refuse while any running container binds a path under it (`docker ps` with `--filter volume=` on the group's bind sources, or the mounts `docker inspect` reports).

### GAP-39: a sync does not say which files it brought that a project tracking `.ai-containers/` lacks in git
- Status: DONE (2026-12-23, Linux agent; the user's choice). Where a project's index records `.ai-containers/Dockerfile`, `sync-to-projects.sh` prints a `NOTE:` with the number of files the index does not record, and the `git add -f` that adds each by name (`project-files.sh`: `proj_untracked_note()`). It looks for each file a sync copies, `sandbox.conf` and the inner `.gitignore` (`sync-to-projects.sh`: `sync_engine_files()`), not for `sandbox.env` or `runme.sh`, which a project may keep to itself. The index is read as `ensure_ai_containers_ignored()` reads it, with nothing of the project's repository run (GIT-29); one that can be read only in part (a sparse index) gives no note. `tests/test-project-files.sh`, and in `tests/test-sync-project.sh` a sync whose printed command, run, leaves a clone nothing short; seen failing without it.
- **Area:** `sync-to-projects.sh`, `project-files.sh`
- **Source:** AGENTS.md lets a project version its copy ("Remove the line to version the portable config … with a team"), and PRJ-4 keeps an ignore line from hiding newly synced files there.
- **Current state:** a `.ai-containers/` line in the user's global excludes file hides them all the same. Found on this machine: one project tracked 64 files of its copy, and 25 that later syncs brought were in no commit and not in `git status`; its Dockerfile, once committed, would have named files a clone does not have.
- **Value / priority:** LOW. Only for a project that keeps the engine in git.

## 4. Repo volumes

### GAP-36: `reset` removes every `:rwcopy` working copy of the repo, another home's included, without naming one or counting its work at risk
- Status: DONE (2026-12-15, Linux agent). The summary before the question lists each working copy with where it was launched from (`_reset_copies_summary()`): this home's are removed, counted at risk since `reset` does not look inside them; another home's and one made before owner labels are kept, as `gc` keeps them, with the `gc --all` that removes them, and `reset_one()` removes only this home's that the summary listed (a copy made while the question waited is kept), naming why it keeps each other one. `tests/test-repo-destructive.sh`, seen failing first.
- **Area:** `repo.sh`
- **Source:** AGENTS.md says that `repo.sh gc` "removes only this home's unless given `--all`", and `project.sh rm` lists "each `:rwcopy` working copy with what it would lose" and keeps another home's; `reset_one()`'s own comment calls working copies "where active edits live".
- **Current state:** `reset`'s question says only that it "removes any :rwcopy working copies". It lists none and inspects none, so its `WARNING:` count leaves them out, and `reset_one()` then removes every copy `repo_workcopy_volumes` returns, whatever its `ai-containers.owner`. Shown with the fake `docker` of `tests/test-repo-destructive.sh`: of three copies (this home's, another home's, one with no owner label) `gc --repo docs` keeps two, while `reset docs --yes` removes all three, with no line about them before the question, and exits 0.
- **Value / priority:** MEDIUM. A copy is where a session's uncommitted work lives, and another home's may be in use from another WSL distro.
- **Suggested approach:** list each copy with its owner in the summary, inspected as `project.sh` inspects them (at risk when that cannot be done); keep another home's copies unless asked, or at least count them at risk.

## 5. Container-start runtime and the capture daemons

### GAP-37: the trusted-nameserver self-healing of #464 has never run against a real `tshark`
- Status: DONE (2026-12-20, Linux agent). Case `086-trusted-nameserver-answer-heals` mounts a `resolv.conf` that names the harness resolver, so its answers reach the container over `eth0` as a nameserver's do: a lookup's answer is recorded in the trusted map, the resolver is removed, the refresh drops the address and the case deletes it from the recent set, and the dropped connection is healed from the trusted answer alone. It passed at its first run, so the feature works: the image's `tshark` (4.2.2) prints `sll.pkttype` 0 and `sll.hatype` 1 for the answer, as the parser expects. With the image rebuilt under each, mutation `086-trusted-answer-pkttype-wrong` (only a response seen leaving, pkttype 4, is trusted) fails the trusted-map assertion, and `086-trusted-map-not-consulted` (a drop never looks in the trusted map) the heal's. Was: OPEN (filed 2026-12-15).
- **Area:** tests / firewall (`capture-blocked-traffic.sh`: `start_dns_map_builder()`, `trusted_answers()`)
- **Source:** AGENTS.md and docs/security.md item 5: a blocked address is healed after the container's own nameserver gave it for an allowlisted name within the last hour; `75229545` (#464) and its cases 087 and 088.
- **Current state:** no integration case reaches this path. Every harness network lists `127.0.0.11`, which is never trusted (the script's own comment says so); case 087 tests only the refresh's `_recent` set; and the hermetic test feeds a fake `tshark`. Whether a real `tshark` prints `sll.pkttype`, `sll.hatype` and `dns.resp.type` as numbers, with exactly the separators the parser expects, for an answer arriving on `eth0`, has not been seen. If any of it differs, the feature does nothing and nothing says so; the tab-separator bug that only case 040 found is the precedent.
- **Value / priority:** MEDIUM. The feature exists to stop rotating CDN addresses from breaking an allowlisted host; untested end to end, it may never have worked.
- **Suggested approach:** a case on a network whose `resolv.conf` names the harness resolver directly (`--dns`, without Docker's embedded DNS): a program resolves an allowlisted name, the refresh is made to forget the address, and a dropped connection must be healed ("answers trusted from nameserver(s): …"); and a mutation that breaks the `pkttype` test.

### GAP-38: case 530 has no copy-as-root mutation, and the cache volume has no recorded Mac run
- Status: DONE (2026-12-21, at `eb67fbb`): the mutation on 2026-12-20 by the Linux agent, the Colima run by the Mac agent. `tests/integration/mutations/530-cache-copy-as-root.patch` runs the copy as root with `cp -a`; on a rootful Linux Engine case 530 passes under it, as the patch says (root reads the host uid there, the agent's), so a second, `530-cache-copied-by-root` (a root copy that keeps no owner), fails it on Linux too: what was copied is root's. On Colima (macOS 27.2.1, Colima 0.10.3, virtiofs) cases 520 and 530 pass plain, and under `530-cache-copy-as-root` case 530 fails at the four assertions the patch names: what was copied is `0 644 0 700`, root's, where the agent's `502 644 502 700` is wanted. So the half that only a Mac can show has been seen failing. Under `520-cache-bind` the `~/.cache` tar check fails there too, beside the docker-inspect check that fails on Linux. The row is in docs/testing.md's "Platforms exercised". Was: the mutation DONE, the Mac run OPEN (2026-12-20); OPEN (filed 2026-12-15).
- **Area:** tests / integration (cases 520 and 530)
- **Source:** docs/superpowers/specs/2026-11-27-cache-volume-design.md, Testing: mutations "no copy" and "a copy as root with `cp -a` (seen failing only on a Mac)"; docs/superpowers/plans/2026-11-27-cache-volume.md, Task 6: case 530's mutations are "no copy, a root `cp -a`", and "Run them on Colima; note which halves can be seen failing only on a Mac."
- **Current state:** `tests/integration/mutations/` holds `tests/integration/mutations/530-old-cache-not-copied.patch` only; case 525 got its copy-as-root mutation, 530 did not. docs/testing.md's "Platforms exercised" has no Mac row that runs cases 520 or 530, or any docker case, since the cache volume landed (the 2026-12-05 macOS row, PLAT-13's, ran no docker), so 530's ownership check and 520's `~/.cache` tar half have never been seen to pass or fail where they can bite (root reads a bind's files as `0:0` only on Colima).
- **Value / priority:** LOW
- **Suggested approach:** add `tests/integration/mutations/530-cache-copy-as-root.patch`; the Mac agent runs 520 and 530, plain and under it, on Colima, and records the row.
