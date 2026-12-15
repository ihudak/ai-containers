# Bugs review — 2026-11-17

- **Review date:** 2026-11-17
- **Updated 2026-12-15:** the next whole review, of `104fcc8..949705a`, is [2026-12-15-bugs-review.md](2026-12-15-bugs-review.md) (31 bugs: GIT-110 to GIT-112, LNCH-37 to LNCH-39, PRJ-30 to PRJ-35, REPO-33 to REPO-36, RT-19 to RT-23, BLD-12, BLD-13, TST-72, TST-73, DOC-18 to DOC-23) with [2026-12-15-feature-gaps-review.md](2026-12-15-feature-gaps-review.md) (GAP-33 to GAP-38). Findings made after 2026-12-15 go there.
- **Last reviewed commit:** `104fcc8` (`104fcc8f5db456c1aef4bb11737da4f30c056c8c`, main, 2026-11-16 — "docs(reviews): GIT-102 is closed as a stated limit, the user's choice")
- **Window reviewed:** everything changed since the last whole review ([2026-10-26](2026-10-26-bugs-review.md), which stopped at `bec1c57`), so `bec1c57..104fcc8`: 441 non-merge commits, 245 files, 51,320 lines added. Pre-window code was in scope where a reviewer hit a real defect; such findings say "Introduced: before the window". 24 of the 39 do, at least in part: the window's own reviews were narrow, one fix at a time, so older code next to it was rarely looked at again.
- **Rule:** only defects present at `104fcc8`. Nothing already in the 2026-10-26 logs is filed again, nor any stated limit or closed decision there (GIT-12, GIT-13, LNCH-7, GIT-87, GIT-92, GIT-102, BLD-8's trade, PLAT-4, AGENTS.md's "Not covered" lists). A finding that an older fix left incomplete names that fix.
- **Method:** seven area reviewers on Fable (Claude Fable 5.2), run in parallel. Each had the same brief and its own scope. All of them worked in a detached worktree at `104fcc8` with read-only access to the code, and reproduced hermetically, as the suite does: fake `docker`, private `HOME` and `TMPDIR`, no real container, image or volume. The coordinator (Opus 5.5) checked the findings before logging them:
  - It re-ran GIT-105 through `tests/lib-git-internals-ro.sh`. Launch 1 makes 5 binds and launch 2 makes 0, with no warning. The host's `git status` then ran the agent's `core.fsmonitor`.
  - It checked RT-13, RT-14, LNCH-29, PRJ-13 and REPO-22 against the code at `104fcc8`.
- **Who picks up what:** assigned 2026-11-17 in the "Who picks up what" table of [2026-10-26-platform-issues.md](2026-10-26-platform-issues.md): RT to the Linux agent, REPO and ENV to the WSL native agent, LNCH-32 to the Mac agent, GIT to a Fable 5.2 session the user starts, and the rest to the review agent.
- **Companion:** [2026-11-17-feature-gaps-review.md](2026-11-17-feature-gaps-review.md) (GAP-15 to GAP-29).
- **Numbering:** IDs continue the 2026-10-26 series. GIT-105 to GIT-107 and LNCH-29 to LNCH-34 are this review's; the WSL native agent's brief in the feature-gaps review now reserves GIT-108 and LNCH-35 onward for what it finds. LNCH-35 and LNCH-36 (2026-12-03) are the Linux agent's, from a user's report, and so is GIT-108 (2026-12-04), found while following LNCH-36 up; the WSL native agent's next is GIT-109.
- **Confidence:** CONFIRMED = reproduced, or unambiguous from the code. PLAUSIBLE = strong reasoning, not reproduced (needs macOS, Colima, Docker Desktop, a real `tshark`, …); each such entry says what would confirm it.
- **Citations** are by snippet, per AGENTS.md "Citing code". Repro paths were scratch directories that no longer exist; each entry describes its repro in full.

## Summary

40 bugs: 3 HIGH, 8 MEDIUM, 29 LOW. No SVC or BLD findings. TST-41 and PLAT-12, found while fixing them, are in section 9; TST-42 to TST-71, LNCH-35, LNCH-36, GIT-108, REPO-28 to REPO-32, PRJ-19 to PRJ-29 and RT-18, found later, in section 10.

### HIGH — fix first

| ID | Confidence | Summary |
|---|---|---|
| GIT-105 | CONFIRMED | a repository protected through an index gitlink is unprotected, in silence, once a session drops the gitlink from the index |
| RT-13 | CONFIRMED | the blocked-traffic daemon, as root, appends to files in a directory the agent owns, so a symlink there writes the firewall's allowlist |
| RT-14 | CONFIRMED | self-healing trusts any DNS answer seen on the wire, so the agent can have any address allowed; docs/security.md says it cannot |

### MEDIUM

| ID | Confidence | Summary |
|---|---|---|
| LNCH-29 | CONFIRMED | the group's `hosts.yml` is read through a link the agent can plant, and the host's real `gh` token is passed into the container |
| LNCH-31 | CONFIRMED | a working copy whose first seed failed is mounted empty (or half-copied) on every later launch, silently |
| PRJ-12 | CONFIRMED | an interrupt while `mv` removes the old `.ai-containers` (move across filesystems) leaves two setups, and the re-run it tells you to make is refused |
| PRJ-13 | CONFIRMED | `rm`/`mv` take an existing, unregistered directory named on the command line for the basename of another registered project |
| REPO-19 | CONFIRMED | `inspect` runs git on a volume that still holds nested `.git`s, so the agent can hang every `repo.sh reset` (and `project.sh rm`'s check) for ever |
| REPO-20 | CONFIRMED | `sync` and `reset` delete `.git/modules/<name>` with its unpushed commits, and neither says so |
| REPO-21 | CONFIRMED | `reset` drops the commits of a detached HEAD and its summary counts nothing at risk |
| REPO-22 | CONFIRMED | a reset whose remote cannot be cloned says it continues with a "LOCAL reset", removes every working copy, changes nothing else and ends "OK: reset complete" |

### LOW

| ID | Confidence | Summary |
|---|---|---|
| GIT-106 | CONFIRMED | a program a config key runs is passed in silence when the shell reaches it through a builtin, a keyword, an assignment or an interpreter's load option |
| GIT-107 | CONFIRMED | planted `.git` files are all followed before `SANDBOX_GIT_MAX` refuses: 3000 take 43 s |
| LNCH-30 | CONFIRMED | on drvfs/SMB (or a case-aliasing directory) a pointer or `EXTRA_MOUNTS` path inside a writable mount now refuses the launch, as "mounted read-only" |
| LNCH-32 | CONFIRMED | on Colima, a launch whose verify paths pass xargs' command-line limit is refused: each xargs batch prints the header again and the reader loses its place |
| LNCH-33 | CONFIRMED | the entrypoint prints a mismatched mount's destination to the terminal as it is |
| LNCH-34 | CONFIRMED | a repo named `ro`, `rw` or `rwcopy` attached with the mode of the same name is mounted read-only |
| PRJ-14 | CONFIRMED | `mv` cannot carry two working copies of one repo launched through two spellings of the project path |
| PRJ-15 | CONFIRMED | `ai-containers-report.sh` prints `sandbox.env` values to the terminal and into `--tsv` unrendered |
| PRJ-16 | CONFIRMED | `group.sh gc` removes the Ruby volume of a group that exists only in another home on a shared daemon |
| PRJ-17 | PLAUSIBLE | "refuses while a container of the project runs" rests on `docker inspect`'s mount sources being host paths |
| PRJ-18 | CONFIRMED | `~/.ai-containers/restored`, the launcher's own directory, is a group to `group.sh` and `project-init.sh` |
| REPO-23 | CONFIRMED | `reset` writes the checkout through the agent's untracked `.gitattributes`, so the "clean checkout" differs from the remote |
| ENV-10 | CONFIRMED | `version_engine` reads `engine-version` through a link, and a sync copies the first line of the file it names into every project |
| ENV-11 | CONFIRMED | the engine version is printed, and recorded into projects, with the control characters the checkout's writer put in it |
| REPO-24 | CONFIRMED | `sync --all` stops at the first repo it refuses and never reaches the rest |
| REPO-25 | CONFIRMED | `repo.sh rm` reports "OK: removed" and drops the registry line when docker refused to remove the volume |
| REPO-26 | CONFIRMED | `repo.sh add` writes a host path holding `\|` into the registry, and it reads back as another directory |
| REPO-27 | CONFIRMED | a first clone that fails leaves an empty, labelled base volume that neither `sync` nor `reset` can mend |
| RT-15 | CONFIRMED | a `tcpdump.pid` the agent leaves behind makes the next discovery launch record nothing, under a banner saying everything is captured |
| RT-16 | CONFIRMED | extract-discovery.sh prints a file the agent chose to the host terminal, unrendered |
| RT-17 | CONFIRMED | the tool and Ruby reconciles wait for the group lock with no bound, so one container can hang every later start of the group |
| TST-38 | CONFIRMED | `verify-on-host.sh` prints `RESULT: PASSED` and exits 0 for a `PHASES` value that selects no phase |
| TST-39 | CONFIRMED | `update-nvm-version.yml` pastes the upstream release tag into a shell script and a `sed` program, unchecked, in a job with `contents: write` |
| TST-40 | CONFIRMED | `tests/run-all.sh` runs no test when the checkout's path holds whitespace |
| DOC-14 | CONFIRMED | troubleshooting.md still says Codex cannot update itself and is reinstalled at every start |
| DOC-15 | CONFIRMED | the Unreleased CHANGELOG says `repo.sh gc` does not read the owner label, and 160 lines later that it does |
| DOC-16 | CONFIRMED | the group-mount table in docs/repos-and-mounts.md leaves out five mounts the launcher makes |
| DOC-17 | CONFIRMED | two counts in AGENTS.md no longer match the code |
| TST-41 | CONFIRMED | `tests/test-report.sh` fails wherever `TMPDIR` lies under `HOME` (found while fixing PRJ-15) |
| PLAT-12 | CONFIRMED | with uutils' `stat`, a git directory's recorded identity has its birth time in whole seconds (found while reviewing GAP-30's fix) |
| TST-42 | CONFIRMED | `tests/test-repo-git-reset.sh` fails wherever `TMPDIR` is longer than 105 characters (found 2026-11-26, running the suite for #397) |
| TST-43 | CONFIRMED | CI's falsify jobs `repo-git-reset` and `rest` run up to their 90-minute limit on a slow runner (found 2026-11-27, measuring GAP-2's next target) |
| TST-44 | CONFIRMED | `tests/test-agent-tools-reconcile.sh` skips its lock cases while any other process holds a lock on `/dev/null` (found 2026-11-27: main's CI on `4bbdfab` went red) |
| TST-45 | CONFIRMED | `tests/run-all.sh` leaves its whole scratch directory in `TMPDIR` when a test leaves a directory it may not write or search (found 2026-12-01, in GAP-2's full falsify runs) |
| TST-46 | CONFIRMED | `tests/test-provenance.sh`'s no-digest-tool checks fail at random where SIGPIPE is ignored (found 2026-12-02: main's CI on `5615897` went red) |
| TST-47 | CONFIRMED | `tests/test-provenance.sh`'s executed-build.sh check runs the host's real `docker build` under a 20-second bound (found 2026-12-02: main's CI on `5615897` went red) |
| TST-48 | CONFIRMED | `tests/test-provenance.sh`'s executed-build.sh check passes a sourced-guard of a bare `return 0`, and never reports one that recurses (found 2026-12-02, reviewing TST-47's fix) |
| TST-49 | CONFIRMED | `tests/falsify/run.sh` cannot remove a directory an oracle left unwritable: it stays in `TMPDIR`, and a worker's tree cannot be seeded again (found 2026-12-02, fixing TST-45) |
| TST-50 | CONFIRMED | `tests/test-image-retag.sh`, run on its own under one mutant, leaves its temporary directory behind (found 2026-12-02, fixing TST-45) |
| TST-51 | CONFIRMED | Six test files fail under a `TMPDIR` spelled with `.`, `..` or a doubled `/` (found 2026-12-02, reviewing TST-49's fix) |
| TST-52 | CONFIRMED | `tests/integration/docker-shim.sh` execs itself without end when `IT_REAL_DOCKER` names it by another spelling (found 2026-12-02, with TST-51) |
| TST-53 | CONFIRMED | A `return 1` mutant of `sandbox-common.sh` survived twice on CI's `common-7`, its kill not reproduced on a developer's host (found 2026-12-03: main's CI on `6062d20` went red) |
| TST-54 | CONFIRMED | `tests/test-image-retag.sh` fails on every Mac: a process with no locale variable is not in the C locale there (found 2026-12-05, running PLAT-13) |
| TST-55 | CONFIRMED | `main`'s hermetic suite is red: GAP-32's 2026-12-05 note names three scripts without their paths, which `tests/test-docs.sh` refuses (found 2026-12-06) |
| TST-56 | CONFIRMED | With `build.sh`'s sourced guard broken, the tests that source it run its build, without end, against the host's `docker` and `$HOME` (found 2026-12-08, making `build.sh` a falsify target) |
| LNCH-35 | CONFIRMED | GIT-41's refusal tells `VAULT_PATH`, `SPECS_PATH` and the working directory to "mount it :ro", which they cannot (found 2026-12-03, a user's report) |
| LNCH-36 | PLAUSIBLE | an agent can change the vault's Obsidian plugins, which Obsidian runs on the host (found 2026-12-03, with LNCH-35) |
| GIT-108 | CONFIRMED | the record of protected repositories is written in the launch's locale, so a launch from a shell with another locale, or with another `stat`, does not know what it holds (found 2026-12-04, following LNCH-36 up) |
| REPO-28 | CONFIRMED | `reset` and `sync` of a repo whose volume is labelled for another repo leave it untouched, then end "OK: reset complete." with status 0 (found 2026-12-06, planning GAP-2's `repo.sh` pass) |
| REPO-29 | CONFIRMED | the repo registry matches a name as a pattern: a line named `.*` reads back another line, and writing it drops every other repo (found 2026-12-06, with REPO-28) |
| REPO-30 | CONFIRMED | a repo registry that cannot be read is overwritten by the next record written, every other repo's line gone (found 2026-12-06, fixing REPO-29) |
| REPO-31 | CONFIRMED | `repo.sh gc` ends "OK" with status 0 when docker would not remove a working copy (found 2026-12-06, writing GAP-2's tests) |
| REPO-32 | CONFIRMED | `repo.sh reindex` says a volume missing one label has none, and advises a `sync` that cannot help (found 2026-12-06, in the review of GAP-2's tests) |

---

## 1. Host-side launcher: git internals

### GIT-105: a repository protected through an index gitlink is unprotected, in silence, once a session drops the gitlink from the index
- **Status: FIXED** (2026-11-17, Fable 5.2 session). The record of what launches reported (`~/.ai-containers/git-reported.conf`) is now also read by path (`sandbox.sh`: `_git_rec_add()`), and `git_dirs_in()` takes from it every git directory, and every `.git` file a launch bound (new `file:<path>` lines), that lies in the mount it scans and that the scan did not find, while it is the directory or file recorded (inode and birth time; not the device, whose number a reboot changes on some hosts) and no link lies on the way; one that can no longer be listed is bound whole, and so is a directory on the way that the session made unsearchable (`_gdi_blocked()`). The scan after the session reads the same record, so such a directory is not taken for one the session made. A record line that cannot be written is said in a `WARNING:`. The review of the fix found that a checkout bound whole, because the agent had made it unsearchable before any launch saw its `.git`, was in no record, and was bound by no launch once dropped from the index: `_gdi_blocked()` now records the checkout it could not reach (`want:<path>`), which is bound whole while it stays unsearchable and has its `.git` taken once it can be reached (G324). The record is read after everything else is followed, and past five times `SANDBOX_GIT_MAX` recorded paths that are still there but that nothing leads to, the launch is refused, naming the record and five of them (G331). The re-review found that `want:` lines cost the agent nothing to make (an index entry each, no directory needed) and each cost every later launch a walk: a recorded path behind a directory already bound whole now costs nothing more, and past `SANDBOX_GIT_MAX` checkouts behind unsearchable directories a launch is refused, naming five and the directories in their way, each with its `chmod` (G324); each path counts once, whatever its length and however many mounts expose it. It also found lines with no check, each now covered: what a `.git` taken from the record leads to (a nested submodule), a `want:` checkout whose `.git` is a file or a link, or with a link on the way, that the scan after the session records nothing, and that what an index still names is taken once. A link's identity, which carries its target's text, is no line of the record. A path recorded with a newline (`$'…'`, GIT-90) is read back with no eval (`_git_unq()`). Stated limits, in AGENTS.md: the record is this home's on this machine, and a directory made again at the path is another one. `tests/test-git-internals-ro-index.sh` G320 to G325 and G331: the reviewer's repro (4 binds at launch 1, 4 at launch 2, was 0), a `.git` file, a path with a newline, a record that cannot be written, a directory made unlistable or hidden behind an unsearchable one in the session, a record whose device number is another, and a directory moved with a link left behind; each seen failing against the unfixed launcher or a mutant of the line it covers. Was: OPEN (filed 2026-11-17).
- **Severity:** HIGH
- **Confidence:** CONFIRMED
- **Location:** `sandbox.sh`: `git_dirs_in()`, `[[ "${rec%% *}" == 160000 ]] || continue` (the only way a git directory under a pruned `vendor`, `node_modules`, `.venv` or `target`, or deeper than the scan, is found when its `.git` is an embedded directory); `sandbox.sh`: `_git_after_session()`; `sandbox.sh`: `_git_reported()`
- **Introduced:** before the window (`91fac80`, gitlinks followed from the index). The index is the one input to "what is protected" that the launch itself leaves writable.
- **What happens:** a superproject records `vendor/lib` as a gitlink whose `.git` is a directory in the checkout. Launch 1 finds it through the index and binds its `config`, `hooks/`, `commondir`, `config.worktree`. In that session the agent removes the gitlink from the index (`git update-index --force-remove vendor/lib`, `git rm --cached`, or simply `git checkout` of a branch that does not record it: the index is writable by design). Launch 2 no longer finds `vendor/lib/.git`: no bind, no pin, no `WARNING:`. In session 2 the agent writes `vendor/lib/.git/config` (or `hooks/`). The check after session 2 says nothing: the directory is under a pruned name and no index records it. On the host the user sees `D  vendor/lib`, puts it back (`git reset`), and the next `git status` runs the agent's `core.fsmonitor` in the submodule. Launch 3 finds the repository again and freezes the agent's config; it does not name `core.fsmonitor`, because `git-reported.conf` still holds the repository from launch 1 (same device, inode, birth time and path). Only the per-launch program NOTE of GIT-42 remains, and GIT-106 below switches that off. The same holds for a submodule's own submodules (its index is writable too) and for a gitlinked repository deeper than the scan's depth.
  AGENTS.md promises the opposite for every other route: "so an agent that moves `HEAD`, `objects/` or `refs/` aside cannot hide a directory protected before". The known neighbours all warn: an unreadable index gets a `WARNING:` at every launch. This one is silent.
- **Repro:** (script kept nowhere; rebuild from this)
  ```
  source tests/lib-git-internals-ro.sh      # TMPDIR set to a scratch directory
  mkdir -p "$PROJ/vendor/lib"; "${G[@]}" -C "$PROJ/vendor/lib" init -q
  : > "$PROJ/vendor/lib/f"; "${G[@]}" -C "$PROJ/vendor/lib" add f; "${G[@]}" -C "$PROJ/vendor/lib" commit -qm x
  "${G[@]}" -C "$PROJ" add vendor/lib; "${G[@]}" -C "$PROJ" commit -qm sub
  export P="$PROJ" T="$TMP"
  FAKE_SESSION='git -C "$P" update-index --force-remove vendor/lib' launch ..
  git_mounts | grep -c vendor/lib          # 5: protected by launch 1
  FAKE_SESSION='printf "echo RAN > %s/ran\n" "$T" > "$P/evil.sh"; chmod +x "$P/evil.sh"; printf "[core]\n\tfsmonitor = %s/evil.sh\n" "$P" >> "$P/vendor/lib/.git/config"' launch ..
  git_mounts | grep -c vendor/lib          # 0; $ERR holds no WARNING, at launch or after the session
  ( cd "$PROJ"; "${G[@]}" reset -q; "${G[@]}" status --short >/dev/null ); ls "$TMP/ran"   # exists
  launch ..; grep -c 'core.fsmonitor.*sets\|sets$' "$ERR"   # launch 3: no "config already sets" NOTE
  ```
- **Expected:** a git directory a launch protected stays protected, or the launch that no longer finds it says so, whatever the session did to an index.
- **Suggested fix:** the launcher already keeps a record of every repository it protected (`git-reported.conf`: identity and path). At each launch, a recorded path inside a writable mount that the scan did not return and that still is the same directory (identity) is queued as a git directory all the same (it also still holds the `./` `commondir` the launch made). And `_git_after_session()` should name a directory the launch protected that its own scan no longer reaches.

### GIT-106: a program a config key runs is passed in silence when the shell reaches it through a builtin, a keyword, an assignment or an interpreter's load option
- **Status: FIXED** (2026-11-17, Fable 5.2 session). `sandbox.sh`: `_git_prog()` names as not followed what the shell itself runs or reads as code (`.`, `source`, `eval`, `time`, `trap`, `if`, …), an assignment before the program (every one: a list of dangerous names would never be whole; the program after it is still judged), an interpreter's option that is not known to load nothing, and a module loaded by name; what an option loads by path is judged (`node -r ./x.js`, `perl -I ./lib`, `ruby -r ./x`, `bash --rcfile`). Each interpreter's options are its own (`_git_prog_iopt()`). Found on the way in the same function, and fixed the same way: a wrapper named by a path was passed over unjudged (`./env true`); one list of options served every wrapper, so an option it lacked had its argument taken for the program, found on PATH, and the program went unread (`ionice -c 3 ./x`, `stdbuf -o L ./x`, `xargs -L 1 ./x`), now each wrapper's own (`_git_prog_wopt()`), an unknown one not followed; `env -C dir ./x` and `sudo -D dir ./x` were judged from the checkout, not from `dir`; an interpreter given no script said nothing, though `diff.x.textconv = sh` runs the file git hands it; `perl5.36` and `python3.12` were programs found on PATH; `git diff <(./x)` was not another command; `PATH+=:./bin tool` was no assignment. The review of the fix found three more, fixed: `chrt -b " 0" ./x`, where chrt takes more for a priority than digits (a word that is neither a plain number nor a path is now not followed); `ruby -F ./x.rb /safe.rb`, where a bare `-F` takes no argument and `./x.rb` is the script; and `"~/bin/tool"` in quotes, which the shell runs from a directory named `~` under the checkout while it was judged in your home. The re-review found the same of a `~` attached to an option (`perl -I~/lib`) and in a module's name (`python3 -m ~.x`): a `~` is now your home only at the start of a word outside quotes, and judged both ways where the program may expand it itself (ruby, bash's `--rcfile`, `gpg.program` and the `*.path` keys; the cost is a `NOTE:` at each launch for a `gpg.program = ~/…` of your own). The last review found the keys git runs with no shell still read as a shell reads them: `core.askpass`, `core.gitproxy` and `gpg.ssh.defaultKeyCommand` set to `~/x` ran `./~/x`, `core.askpass = "/usr/bin/ssh-askpass"` with the quotes in the value ran a file under a directory named `"`, and `credential.helper = .git/hooks/x` ran `./git-credential-.git/hooks/x`, each with nothing said (git 2.53, measured). Each is now read as git runs it. For `gpg.ssh.defaultKeyCommand` that review took git to split at blanks with quotes literal, and read so, `sh ./evil.sh` gave no entry; measured, git splits it as a command line and runs it with no shell (`"./k dir/cmd" a` ran `./k dir/cmd`, a vertical tab split nothing), so it is read by the same reader as a shell's command line, a `~` never a home directory (found by an automated check of the commit and by a fifth, short review). And three of git's own keys were missing from `_git_prog_keys`: `remote.<name>.vcs`, `gc.recentObjectsHook`, `uploadpack.packObjectsHook`. Kept as it is, on record: every assignment is named, so `LESS=FRX less` gets a `NOTE:` at each launch; the names that matter are no closed list (`LESS` itself can name a lesskey file). Stated in AGENTS.md: a program found on PATH is not judged and its arguments are not read (`ssh -F ./cfg`, `awk -f ./x`, `make`). `tests/test-git-internals-ro-config.sh` G327 (unit and a launch), with the older G134 expectations that change (`perl -I lib` now judges `lib`; `env -C`, `sudo -D` not followed; `sudo -n ./x` followed; an assignment named); all seen failing against the unfixed function. Was: OPEN (filed 2026-11-17).
- **Severity:** LOW (MEDIUM together with GIT-105: it removes the only notice left there)
- **Confidence:** CONFIRMED
- **Location:** `sandbox.sh`: `_git_prog()`, `if [[ -z "$_gp_s" && "$_gp_w" =~ ^[A-Za-z_][A-Za-z0-9_]*= ]]; then continue; fi`, and its last branch (`_gp_t=1` for a first word with no `/`)
- **Introduced:** `809ee06` (GIT-42)
- **What happens:** AGENTS.md says a program a key has git run "is judged … and gets a `NOTE:` where the agent can change it", and one that cannot be followed "is named as not judged". These values are neither judged nor named, and the host's `git status` runs the agent-writable file in each case (run):
  `. ./evil.sh`, `source ./evil.sh`, `eval ./evil.sh`, `time ./evil.sh` (the first word has no `/`, so it is "found on PATH" and its arguments are not looked at); `PATH=./bin tool` and `env PATH=./bin tool` (the assignment is stepped over, then `tool` is "found on PATH", which the assignment just changed); `BASH_ENV=./evil.sh bash /dev/null`; `node -r ./evil.js /usr/lib/x.js`, `node --require=./evil.js …`, `perl -I ./lib -MEvil /usr/bin/x.pl`, `ruby -r ./evil …`, `php -d auto_prepend_file=./evil.php …` (the option's argument is skipped as an argument, only the script is judged). `if ./x` likewise. The config is one the agent wrote before the first protection (a repository it made in a session), so the agent picks the form.
- **Repro:** after one `launch ..`, append `[core]` / `fsmonitor = . ./evil.sh` to `$PROJ/.git/config`, make `$PROJ/evil.sh` (`echo RAN > $TMP/ran`), `launch ..`: `$ERR` holds no NOTE naming `core.fsmonitor` or the script, and `( cd "$PROJ" && git status )` creates `$TMP/ran`. With `fsmonitor = ./evil.sh` the NOTE is printed. Same result for `eval ./evil.sh`, `time ./evil.sh`, `PATH=./bin tool`, `BASH_ENV=./evil.sh bash /dev/null`. Unit level: `_git_prog core.fsmonitor '. ./evil.sh' o` fails with `o` empty; `_git_prog core.fsmonitor 'node -r ./evil.js /usr/lib/tool.js' o` gives only `p:/usr/lib/tool.js`.
- **Expected:** each is judged, or named as not judged.
- **Suggested fix:** fail closed, as the function already does elsewhere: a first word that is a shell builtin or keyword that runs or reads its argument (`.`, `source`, `eval`, `time`, `if`, `while`, `until`, `!`, `{`) is `u:`; an assignment to `PATH`, `BASH_ENV`, `ENV`, `LD_*`, `DYLD_*`, `PYTHONPATH`, `PYTHONSTARTUP`, `NODE_OPTIONS`, `NODE_PATH`, `PERL5LIB`, `PERL5OPT`, `RUBYLIB`, `RUBYOPT`, `GIT_*` before the program is `u:`; an interpreter option that loads code (`-r`, `--require`, `--import`, `-I`, `-M`, `-m`, `-d`, `-l`, `--rcfile`, `--init-file`) gives its argument as a `p:` entry instead of skipping it.

### GIT-107: planted `.git` files are all followed before `SANDBOX_GIT_MAX` refuses: 3000 take 43 s
- **Status: FIXED** (2026-11-17, Fable 5.2 session). `sandbox.sh`: `git_dirs_in()` stops following once git directories and `.git` files together pass `SANDBOX_GIT_MAX`, and names five of either kind; the refusal says "git directories and .git files". Only the files the protection itself counts: one under a read-only overlay (in a launcher directory) counts toward no limit there, and `tests/test-git-internals-ro-config.sh` G126 pins that such a tree launches. A read-only mount nested in a writable one is judged where it lands in that mount's view. Those are still read, each at every launch, so the cost the review measured remains for files planted inside a planted launcher; past the limit a `NOTE:` says how many lie there and names five. A stated limit, like GIT-102's: slower, with nothing left unprotected. The reviewer's 3000 files: refused in 2 s here, was 43 s. `tests/test-git-internals-ro-scan.sh` G326 asserts it by the reads made (a `head` shim: none of 40 planted files is read with a limit of 5), not by a clock; seen failing against the unfixed scan (40 of 40 read). Was: OPEN (filed 2026-11-17).
- **Severity:** LOW
- **Confidence:** CONFIRMED
- **Location:** `sandbox.sh`: `git_dirs_in()`, `if (( ${#_gdi_dirs[@]} > ${gitmax:-200} )); then gover=1;` (counts git directories only; `_gdi_files` is never counted)
- **Introduced:** `86427b0` (GIT-9's fix; GIT-84 repeated it for directories only)
- **What happens:** every `.git` file costs a bounded read and a `cd -P` subshell (about 14 ms here), and each is one more place toward `SANDBOX_GIT_MAX` in the protection loop, which refuses past 200. The scan's own cut looks only at `_gdi_dirs`, so 3000 `.git` files naming directories that do not exist are all read and resolved, and the launch is refused after 43 s; the cost is linear (20,000: about five minutes). AGENTS.md: "A scan that passes `SANDBOX_GIT_MAX` stops following, and the launch is refused"; GIT-84 measured 3,000 planted `.git` directories at 1 s.
- **Repro:** after one `launch ..`: `for ((i=0;i<3000;i++)); do d="$PROJ/p/$((i/100))/d$i"; mkdir -p "$d"; printf 'gitdir: /nonexistent/x%s\n' "$i" > "$d/.git"; done; time launch ..` gives rc 1, `ERROR: the writable mounts hold more than 200 git directories to protect`, 43 s.
- **Expected:** refused in about the time 200 take.
- **Suggested fix:** cut the queue when `${#_gdi_dirs[@]} + ${#_gdi_files[@]}` passes `gitmax`, and name the first five of either kind in `_gdi_over`.


---

## 2. Host-side launcher: mounts, binds and the verify manifest

### LNCH-29: the group's `hosts.yml` is read through a link the agent can plant, and the host's real `gh` token is passed into the container
- **Status: FIXED** (2026-11-17, review agent). `sandbox.sh`: `_group_gh_token()` reads `hosts.yml` only when it is a regular file and not a link, and only through an open that is the very file judged so (by its inode, which the launcher records at the check), in a child under a 5 s bound where a `timeout(1)` is installed (`_gh_read_prog`); it reads the first 64 KiB. A link, a FIFO, a file that cannot be read, one swapped in between the check and the open, or a read that runs out of time, is a `WARNING:`, and the launch goes on with no token. The reviews of the fix found the open unbounded (a sibling container swapping a FIFO in hung the launch) and the check after the open untested; both are fixed. Where no `timeout(1)` is installed (a Mac without Homebrew's coreutils) the read is not bounded, as no bounded read of this launcher is. `tests/test-tool-config-mounts.sh`: a link, a FIFO and a mode-000 file; a FIFO and a link to the host's file each swapped in between the check and the open (through a `timeout` on PATH, which the bounded read runs); and a sibling swapping the file 300 times. Each was seen failing first, or against its mutant.
- **Severity:** MEDIUM
- **Confidence:** CONFIRMED
- **Location:** `sandbox.sh`: `run_container()`, `copilot_token="$(awk '/oauth_token:/{print $2; exit}' "$gh_hosts")"`
- **Introduced:** before the window (`8bcaa0e` carries the line)
- **What happens:** with `copilot=ON` and no `COPILOT_GITHUB_TOKEN` on the host (the default,
  "auto from `gh`"), every launch reads `~/.ai-containers/<group>/.config/gh/hosts.yml` on the
  host, guarded only by `[[ -f "$gh_hosts" ]]`, which follows links. That directory is the
  agent's `~/.config/gh`, mounted writable. In one session the agent replaces `hosts.yml`
  with a link to an absolute host path (it knows the host user and home from `SANDBOX_USER`
  and `HOST_WORKSPACE_DIR`): your real `~/.config/gh/hosts.yml`, or another group's. In the
  container the link dangles or loops; on the host, the next launch follows it, takes the
  second field of the first `oauth_token:` line, and passes it as
  `-e COPILOT_GITHUB_TOKEN=…`. The agent gets a credential the group was made to keep from
  it (the host's `gh` token, usually wider than a "Copilot Requests" PAT), with no warning:
  `_warn_group_link_out()` looks only at the mounted directories, not at this file.
  Second symptom, same line: the agent runs `chmod 000` on its `hosts.yml` (it is the
  owner), and every later launch of every project of the group dies under `set -e` with
  `awk: fatal: cannot open file … Permission denied` (rc 2), before docker runs.
- **Repro:** in a hermetic launcher copy with `copilot=ON` in `sandbox.conf`, after one launch:
  ```
  printf 'github.com:\n    oauth_token: gho_REAL_HOST_TOKEN\n' > "$HOME/.config/gh/hosts.yml"
  ln -sfn "$HOME/.config/gh/hosts.yml" "$HOME/.ai-containers/default/.config/gh/hosts.yml"
  ( cd proj/.ai-containers && ./sandbox.sh restricted .. )
  ```
  The fake docker's recorded arguments hold `COPILOT_GITHUB_TOKEN=gho_REAL_HOST_TOKEN`; rc 0,
  no WARNING. With a regular `hosts.yml` at mode 000 instead: rc 2, no `docker run`, the
  awk error above.
- **Expected:** the launcher reads only a regular file that is the group's own (not a link,
  one link count), and a file it cannot read is a HINT, not the end of the launch.
- **Suggested fix:** refuse to read when `hosts.yml` (or `.config/gh` below the group root)
  is a link or not a regular file, with a `WARNING:`; read it bounded and make a failed
  read non-fatal (`|| copilot_token=""`). Add both cases to `tests/test-tool-config-mounts.sh`.

### LNCH-30: on drvfs/SMB (or a case-aliasing directory) a pointer or `EXTRA_MOUNTS` path inside a writable mount now refuses the launch, as "mounted read-only"
- **Status: FIXED** (2026-11-17, review agent). The GIT-41 refusal loop in `launcher_ro_overlay()` passes over the verify list's mounted host paths (`_host_verified`), so it judges overlays, pins and file binds only, as before LNCH-27. Confirmed first on a real drvfs drive (`/mnt/c`, Docker Desktop's WSL): `EXTRA_MOUNTS=<C:>/data DOCS_PATH=<C:>/data/docs` was refused at `HEAD` and launches with the fix. `tests/test-launcher-dir-ro.sh` T92 (with `_win_fs()` taking one directory for Windows's): a `:ro` and a writable pointer inside such a writable mount launch (seen failing first), and a launcher planted there is still refused.
- **Severity:** LOW
- **Confidence:** CONFIRMED (with `_win_fs()` overridden for one directory; not on a real drive)
- **Location:** `sandbox.sh`: `launcher_ro_overlay()`, the loop `for ((k = 0; k < ${#_vrfy[@]}; k += 2)); do` that prints `is mounted read-only, but %s is on a filesystem where`
- **Introduced:** `46dc786` (fix(sandbox): every mounted host path is verified … (LNCH-27))
- **What happens:** GIT-41's refusal walks every entry of the verify list, which until
  LNCH-27 held only overlays, pins and read-only file binds. LNCH-27 appends every mounted
  host path (`_vrfy+=("$fin" "${hdst[k]}")`). A host path that lies inside another writable
  mount on a Windows filesystem is therefore taken for a read-only bind that an 8.3 name
  gets round: a launch with `EXTRA_MOUNTS=/mnt/c/data` and `VAULT_PATH=/mnt/c/data/notes`
  (or `DOCS_PATH=/mnt/c/data/docs`), which needs no overlay at all and started before
  `46dc786`, is refused with "ERROR: /workspace/vault is mounted read-only, but /mnt/c/data
  is on a filesystem where Windows looks names up …". The vault is mounted writable; and
  for a `:ro` pointer the directory is writable through the outer mount on any filesystem,
  so the refusal protects nothing. The `_ci_alias_fs` branch (`ignores case and the kernel
  does not`) takes the same entries.
- **Repro:** hermetic launcher copy, `_win_fs() { [[ "$1" == "$FAKE_WIN" || "$1" == "$FAKE_WIN"/* ]]; }`
  inserted before the entry point, `FAKE_WIN=$T/win`, `mkdir -p $T/win/data/docs $T/win/data/notes`:
  `EXTRA_MOUNTS=$T/win/data` → rc 0; `EXTRA_MOUNTS=$T/win/data DOCS_PATH=$T/win/data/docs` → rc 1
  with the message above for `/workspace/docs`; with `VAULT_PATH=$T/win/data/notes` → rc 1 for
  `/workspace/vault`. The same launch with `git show 46dc786^:sandbox.sh` → rc 0.
- **Expected:** only overlays, pins and file binds are judged there (AGENTS.md: "a launch
  that needs any overlay, pin or file bind below a writable mount root is refused").
- **Suggested fix:** skip entries marked in `_host_verified` in that loop (or run it over the
  entries added by the overlay and git passes only). Add a T-case beside T62/T63 with
  `_win_fs` overridden.

### LNCH-31: a working copy whose first seed failed is mounted empty (or half-copied) on every later launch, silently
- **Status: FIXED** (2026-11-17, review agent). `sandbox.sh`: `seed_workcopy_volume()` records a seeding in `~/.ai-containers/.seeding/<daemon id>/<volume>`, put in place whole and exclusively by a hard link before the volume is made, holding the launcher's pid and start time (`_seed_proc()`: `/proc` on Linux, `ps` in UTC and the C locale elsewhere), and removes the record only once the copy has finished. A launch reads the record after it has asked docker about the volume (`_seed_rec_state()`). While a record is there no launch mounts the volume: one whose launcher runs refuses a second launch; one whose launcher is gone (killed, the VM stopped), or that holds nothing, has its volume, never mounted, removed and seeded again; one that vanishes as it is read means that seeding finished. A copy that fails, or a launcher stopped during it, has the EXIT trap's `_seed_wc_drop()` remove the copy's container, stop its client, and then remove the volume. An `inspect` that fails for any other reason than "no such volume" refuses the launch (`_seed_vol_state()`), and an image not built is named before any volume is made. Two reviews of the fix found the kill and VM-stop case, a concurrent second launch (the record read before the volume, and one being written taken for a dead one), records shared across daemons, a 10 s wait on a copy that ignores TERM, and the trap's own `set -e` exposure; all are fixed. Another home on the same daemon keeps records of its own: the collision of two homes' identical launch paths is the stated limit of docs/troubleshooting.md, "Several homes on one docker". `tests/test-docs-path.sh`: thirteen cases, a failed copy, a launcher killed during it, a copy that goes on after it, an image not built, a finished copy leaving no record, a dead, a live, an empty and another daemon's record, an `inspect` error alone and with a dead record, a seeding that begins as the launch looks, and one that finishes in between; `tests/test-launcher-dir-ro.sh` T73. Each was seen failing first. A volume an earlier engine left half-seeded has no record and is still mounted; the CHANGELOG says how to remove it.
- **Severity:** MEDIUM
- **Confidence:** CONFIRMED
- **Location:** `sandbox.sh`: `seed_workcopy_volume()`, `if docker volume inspect "$wc_vol" >/dev/null 2>&1; then`
- **Introduced:** before the window (`8bcaa0e` carries it)
- **What happens:** `REPOS="app:rwcopy"`. The function creates the volume, then copies with
  `docker run --rm --pull=never --entrypoint bash … "$image_name" -c 'cp -a /src/. /dst/'`.
  When that run fails (the image is not built yet, which `--pull=never` now turns into an
  error; an interrupt during a large copy; a full disk) the launch ends under `set -e`,
  and the volume stays, labelled as a working copy. The next launch finds it by
  `docker volume inspect`, returns 0 without copying, and mounts it writable at
  `/workspace/app`: an empty directory (root-owned, since `cp -a` never ran), or a part of
  the repository, printed as `REPO: /workspace/app  (rwcopy, working copy …)`.
- **Repro:** hermetic launcher copy, registry line `app|path|<dir>|…|volume`, a fake docker
  that keeps volumes as files and fails the `--entrypoint bash` run once:
  launch 1 → rc 125, "No such image", the `--wc-` volume exists; launch 2 → rc 0,
  `REPO: /workspace/app  (rwcopy, working copy ai-containers-repo-app--wc-…)`, and no
  seed run among the docker calls.
- **Expected:** a working copy is used only once its seed finished; a failed seed leaves
  nothing that the next launch takes for one.
- **Suggested fix:** remove the volume when the copy fails (`docker run … || { docker volume rm "$wc_vol"; exit 1; }`),
  and/or have the copy write a marker file last and re-seed a volume that lacks it. Check the
  image exists before creating the volume.

### LNCH-32: on Colima, a launch whose verify paths pass xargs' command-line limit is refused: each xargs batch prints the header again and the reader loses its place
- **Status: FIXED** (2026-11-17, Mac agent). Was: OPEN (filed 2026-11-17).
- **Severity:** LOW
- **Confidence:** CONFIRMED on Colima (2026-11-17, the Mac agent: macOS 26.7.3, Colima 0.10.3). Before this, PLAUSIBLE: the mechanism was confirmed only locally, with a fake `colima` running the VM's program under GNU xargs 4.10. On the real VM, `_vm_dev_ino_load()` on directories with ~275-byte paths recorded 100 of 100 and 400 of 400 (109 KB), but only 477 of 1200 (329 KB).
- **Location:** `sandbox.sh`: `_vm_dev_ino_load()`, whose `colima ssh` ran the VM's program, share list and all, under xargs directly
- **Introduced:** `e51e472` (fix(sandbox): on Colima, read the verify manifest through held directories in the VM (PLAT-11))
- **What happens:** `_vm_hold_prog` prints the VM's share list and a NUL first, then three
  NUL-ended fields per path. The reader takes one header, then triples. GNU xargs passes at
  most about 128 KiB of arguments to one command and starts another `sh` for the rest, which
  prints the header again: one extra field, so every triple of the second and third batch
  is read shifted and dropped (the fourth lines up again). The dropped sources are recorded
  `0:0` and the entrypoint refuses the launch as swapped mounts. Before `e51e472` the
  command was `xargs -0 stat`, where a split changed nothing.
- **Repro:** `_colima_profile`, `_vm_dev_ino_load`, `_timeout_prefix` and `_vm_hold_prog`
  loaded from `sandbox.sh`; `colima` on `PATH` as a script that runs what follows `--`;
  `DOCKER_HOST=unix://$HOME/.colima/default/docker.sock`; N directories with ~280-byte paths:
  ```
  paths=400  bytes=112290 recorded=400
  paths=1200 bytes=337290 recorded=465
  paths=3000 bytes=844890 recorded=1147
  ```
  A real launch needs about 128 KiB of overlay, pin and file-bind sources: some 150 or more
  repositories under one writable mount (the default `SANDBOX_GIT_MAX` is 200, five binds
  and the pins each), or fewer with long paths. To confirm on a Mac: such a launch on
  Colima ends in the entrypoint's "expected 0:0".
- **Expected:** every path the VM can stat is recorded, however many there are.
- **Suggested fix:** print the header once, outside xargs (a fixed `sh -c` that prints the
  shares and then `exec xargs -0 sh -c …`), or tag each record so a header in the middle is
  recognised. AGENTS.md still says the paths go "to a fixed `xargs -0 stat`"; update it.
- **Fix:** the first of those. `colima ssh` runs `_vm_hold_main`, which prints the share list and its NUL once and then `exec`s `xargs -0` with the per-path program, `_vm_hold_prog`, as its argument. A new batch therefore prints only triples. The paths stay on stdin, and `colima ssh`'s argv holds no path. After the fix, on the real VM, 400, 1200 and 3000 paths (824 KB) were all recorded. AGENTS.md now names both programs.
- **Tests:** T66 in `tests/test-launcher-dir-ro.sh` gained a check that runs `_vm_dev_ino_load()` on 40 paths of ~230 bytes. It uses the fake VM, with a fake `xargs` that splits at 4 KiB so that GNU and BSD xargs both split. It was seen red before the fix, recording 18 of 40, and green after. T66's argv check now expects the new command, and T73 loads both programs.

### LNCH-33: the entrypoint prints a mismatched mount's destination to the terminal as it is
- **Status: FIXED** (2026-11-17, review agent). `entrypoint.sh`: `verify_launcher_mounts()` replaces C0, DEL, UTF-8's C1 controls and the bidi controls in a refused destination, as `sandbox.sh`: `_term()` does on the host. `tests/test-launcher-verify.sh` case 7, seen failing first. Takes effect after a `./build.sh`.
- **Severity:** LOW
- **Confidence:** CONFIRMED (from the code, and by running the function on a crafted manifest)
- **Location:** `entrypoint.sh`: `verify_launcher_mounts()`, `printf 'ERROR: %s is not the directory it was checked as (expected %s, got %s).\n' "$dst"`
- **Introduced:** before the window (`a5e9948`)
- **What happens:** a manifest destination is where an overlay or pin lands in the
  container, so it holds directory names the agent chose (a planted launcher, an unlistable
  directory, a repository). The host side passes every such name through `_term()`; the
  entrypoint, whose output goes to the same terminal (`docker run -it`), does not. An agent
  in a concurrent container on the same tree plants `<ESC>]0;…<BEL><ESC>[2K/.ai-containers`
  and keeps swapping it between two directories; a launch that loses the race prints the
  name raw: the window title is set, lines of the refusal are erased or rewritten.
- **Repro:** `verify_launcher_mounts()` loaded from `entrypoint.sh` with `/run/ai-launcher`
  pointed at a scratch directory, a manifest entry `1`, `2`,
  `/workspace/p/$'\e]0;PWNED\a\e[2K'/.ai-containers`, and the matching anchor:
  `od -c` of stderr shows `033 ] 0 ; P W N E D \a 033 [ 2 K` inside the ERROR line.
- **Expected:** control characters replaced, as `_term()` does on the host.
- **Suggested fix:** print `$dst` with `%q`, or copy `_term()`'s three substitutions into the
  entrypoint; assert it in `tests/test-launcher-verify.sh`.

### LNCH-34: a repo named `ro`, `rw` or `rwcopy` attached with the mode of the same name is mounted read-only
- **Status: FIXED** (2026-11-17, review agent). "No mode given" is now an entry with no `:`, in `run_container()`'s REPOS loop, its REPO-13 pre-check and `pointer_repo_entry()`. `tests/test-docs-path.sh`: `rw:rw`, a bare `ro`, `@rw`, and `DOCS_PATH=@rw` beside `rw:rw`; all but the bare `ro` (the control) seen failing first.
- **Severity:** LOW
- **Confidence:** CONFIRMED
- **Location:** `sandbox.sh`: `run_container()`, `[[ "$rmode" == "$rname" ]] && rmode="ro"` (and the same test in `pointer_repo_entry()`)
- **Introduced:** before the window (`8bcaa0e`)
- **What happens:** "no mode given" is detected by the mode equalling the name. `REPOS="rw:rw"`
  for a registered repo `rw` mounts it `:ro`; `./sandbox.sh restricted @rw` adds `rw:rw`
  itself and then fails with "primary repo 'rw' is attached :ro, but the working directory
  must be writable". `validate_repo_name` accepts those names.
- **Repro:** registry line `rw|path|<dir>|…|volume`; `REPOS="rw:rw" ./sandbox.sh restricted ..` →
  `REPO: /workspace/rw  (ro, shared volume ai-containers-repo-rw)` and `-v ai-containers-repo-rw:/workspace/rw:ro`;
  `./sandbox.sh restricted @rw` → rc 1 with the ERROR above.
- **Expected:** the mode written is the mode used.
- **Suggested fix:** test for the separator (`[[ "$entry" == *:* ]]`), not for equality.


---

## 3. Host lifecycle scripts (project.sh, init, sync, report, group)

### PRJ-12: an interrupt while `mv` removes the old `.ai-containers` (move across filesystems) leaves two setups, and the re-run it tells you to make is refused
- **Status: FIXED** (2026-11-17, review agent). `project.sh`: `_prj_move_dot()` marks the move landed (`_prj_mv_landed`, with the inode of what lands) just before the rename that lands it, a copy's across filesystems or the directory itself on one, and `_prj_mv_interrupted()` takes it as landed only once that inode is at `<new-dir>`. It then keeps the new working copies, names what is left of the old directory with the `rm -rf` that removes it where there is one, and says that running `mv` again finishes the move. Two reviews of the fix found the window between the rename and the mark, the move on one filesystem with no way forward, and messages that named steps already done. `tests/test-project-tool.sh`: a TERM during the removal, just after it, right after the copy lands, right after a rename on one filesystem, and before a rename with something planted where the copy goes, each followed by the way out it names; each was seen failing first, or against its mutant.
- **Severity:** MEDIUM (narrow window, but it is the "half-done mv that cannot be resumed" case, and the way out it leaves can lose `sandbox.local.env`)
- **Confidence:** CONFIRMED
- **Location:** `project.sh`: `_prj_move_dot()` (`if [[ -L "$old" ]] || ! rm -rf -- "$old"`), `_prj_mv_interrupted()`, and `cmd_mv()`: `ERROR: both %s and %s exist; remove or move one of them first`
- **Introduced:** `2fc5856` (feat(project): project.sh mv …), trap in `7da3f99`
- **What happens:** across filesystems `_prj_move_dot()` copies, checks, renames the copy into `<new-dir>/.ai-containers`, and only then `rm -rf`s the old directory. Ctrl-C (or TERM) during that `rm -rf` — which is not instant when `.agent-discovery/` holds a pcap — runs `_prj_mv_interrupted()` while `_prj_mv_undo` is still 1: it removes the new working copies, prints "The old working copies are as they were; run ./project.sh mv … again to move the project", and exits. Now the old `.ai-containers` is partly deleted, the new one is complete, and `projects.conf` still names the old root. The re-run stops at `both … exist; remove or move one of them first. Nothing was changed.`, without saying which of the two is whole. A user who trusts the registry and removes the new one loses whatever `rm` had already deleted from the old (in the repro: `sandbox.env` and `sandbox.local.env`). `docs/multiple-projects.md` promises "An interrupt (Ctrl-C) before the old copies start to go removes the copies made so far; the old ones are untouched, and running `mv` again starts over."
- **Repro:** harness; `mkproj "$W/alpha" $'IMAGE_NAME=img\n' $'VAULT_PATH=/v\n'`, a file beside it, `mkbase app`, `mkwc app 1 "$W/alpha/.ai-containers" "$CLEAN"`. Put a fake `rm` first on PATH that, when an argument is `$W/alpha/.ai-containers`, deletes `sandbox.env` and `sandbox.local.env` there, sends `kill -TERM $PPID` and exits 130 (else `exec /bin/rm "$@"`). Run `AI_CONTAINERS_MV_COPY=1 bash project.sh mv "$W/alpha" "$W/new" --yes`. Output ends `ERROR: interrupted; … Removed the new copy … again. The old working copies are as they were; run … again`. State: old dir holds only `runme.sh`, new dir holds all three files, registry unchanged. Remove the fake `rm`, run the same `mv` again: `ERROR: both …/alpha/.ai-containers and …/new/.ai-containers exist; remove or move one of them first. Nothing was changed.`
- **Expected:** a re-run finishes the move (the new directory is the checked copy), or the interrupt message says the new directory is complete and the old one is the leftover.
- **Suggested fix:** once the checked copy has landed, record that (a flag the trap reads) so the trap neither undoes the volume copies nor claims a clean restart, and names the old directory as a leftover to remove; or have `cmd_mv()` recognise "both exist and the new one is `_prj_tree`-equal-or-superset of the old" as a move to finish. Add a test with a TERM during the removal (the existing `FAKE_CP_TERM` covers only the copy).

### PRJ-13: `rm`/`mv` take an existing, unregistered directory named on the command line for the basename of another registered project
- **Status: FIXED** (2026-11-17, review agent). `project.sh`: `prj_resolve()` refuses a bare name that is both an unregistered directory here and a registered project's basename, naming both; a path (`./api`) picks one. `mv` (`unregistered-ok`) takes the registered one where it is gone (a setup moved by hand) or where the directory here is its `<new-dir>`. A registered root reached by another path to the same directory (a bind mount, a macOS firmlink) is matched by identity. Standing in a project that holds a subdirectory of its own name is refused, both named, and the docs say so. Two reviews of the fix found the gone and bind-mount cases blocked, the gone case then reopened for `rm`, and tests that compared logical paths with the physical ones the refusal prints. `tests/test-project-tool.sh`: each case, seen failing first.
- **Severity:** MEDIUM (a wrong destructive target; it needs `--yes` or an unread listing to bite)
- **Confidence:** CONFIRMED
- **Location:** `project.sh`: `prj_resolve()` (`# 3. a basename exactly one registered root has`)
- **Introduced:** `98ea89f` (feat(project): project.sh fronts init, report and sync, and names a project)
- **What happens:** step 3 runs for any argument without a `/`, whether or not that argument is a directory that exists. In a directory that holds an unregistered `./api`, `./project.sh rm api --yes` resolves `api` as a path, finds no registered root there, and then falls through to the basename rule and removes the setup, image and working copies of a different project registered as `/somewhere/else/api`. `mv api <new>` picks the other project the same way. The docs say `<project>` is "a registered path, a path to it, or the basename of exactly one registered project"; an existing path that is not registered is neither.
- **Repro:** harness; `mkproj "$W/work/api" $'IMAGE_NAME=img-api\n'`, `mkbase app`, `mkwc app 1 "$W/work/api/.ai-containers" $'PRIMARY|main\nBRANCH|main|3|current\nWORKTREE|changed\nEND|inspect\n'`; `mkdir -p "$W/elsewhere/api"`; `( cd "$W/elsewhere" && bash project.sh rm api --yes )`. Output: `About to remove project …/work/api: … AT RISK: main: 3 unpushed commit(s), uncommitted work in the checkout … Removed the working copy ai-containers-repo-app--wc-1. Removed …/work/api/.ai-containers. … OK: removed project …/work/api.`
- **Expected:** an argument that names an existing directory is a path: when no registered root is that directory, refuse ("not a registered project") rather than match it as a name; at least say in the listing that the project was chosen by name, not by the directory given.
- **Suggested fix:** in `prj_resolve()`, skip step 3 when `$phys` is set (the argument is an existing directory), or refuse with both candidates named.

### PRJ-14: `mv` cannot carry two working copies of one repo launched through two spellings of the project path
- **Status: FIXED** (2026-11-17, review agent). `project.sh`: `cmd_mv()` refuses, before the question, two working copies that would take one new name, naming both with where each was launched from. `tests/test-project-tool.sh`: the reviewer's repro, seen failing first.
- **Severity:** LOW
- **Confidence:** CONFIRMED
- **Location:** `project.sh`: `cmd_mv()` (`nl="$(_prj_rebase "$ldir" "$old_dot" "$new_dot")"` … `wc_new+=(…)`) and `prj_copy_volume()` (`a volume named %s exists already`)
- **Introduced:** `2fc5856`
- **What happens:** a working copy's name comes from the launch directory as spelled (`workcopy_tag`), so launching once through a symlinked path and once through the physical one makes two copies of the same repo. `_prj_rebase()` maps both launch directories to the same new one, so both get the same new volume name. The listing shows both lines with the same target and no warning; after the question the first is copied, the second fails with "a volume named … exists already", the first copy is undone and `mv` exits 1. Nothing is lost, but every `mv` of that project fails the same way and the message does not say why or what to do.
- **Repro:** harness; `mkdir "$W/real"; ln -s "$W/real" "$W/link"`; `mkproj "$W/real/alpha" …`, a file beside it; `mkbase app`; `mkwc app 1 "$W/real/alpha/.ai-containers" "$CLEAN"`; `mkwc app 2 "$W/link/alpha/.ai-containers" "$CLEAN"`; `bash project.sh mv "$W/real/alpha" "$W/new" --yes` → both listed as `→ ai-containers-repo-app--wc-.ai-containers_<n>`, then `ERROR: a volume named … exists already; ai-containers-repo-app--wc-2 is not copied over it.` / `Removed the new copy … again.` rc 1.
- **Expected:** refused before the question, naming the two copies that would share a name and saying one has to be removed or pushed first.
- **Suggested fix:** after building `wc_new`, check it for duplicates and refuse in the "Nothing was changed" block with both old volumes and their launch directories.

### PRJ-15: `ai-containers-report.sh` prints `sandbox.env` values to the terminal and into `--tsv` unrendered
- **Status: FIXED** (2026-11-17, review agent). `ai-containers-report.sh`: every field of a row, every note, and the multi-base note's project and base go through `_rterm()` (`_ac_term()`'s substitutions; the script does not source sandbox-common.sh). `tests/test-report.sh`: a project whose group holds tabs, whose mode, CPUs, memory, engine version (a C1 control among them), name and a stale launcher's name hold control characters, registered in two bases, keeps its `--tsv` columns, and no control character reaches the table or its notes. The review of the first fix found its control-character check could never fail (a newline in the `grep` class) and most fields untested. Seen failing first. TST-41 was found running it.
- **Severity:** LOW
- **Confidence:** CONFIRMED
- **Location:** `ai-containers-report.sh`: `env_var()` and `printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' "$base_label" "$engver" …`
- **Introduced:** before the window (the values have always been printed raw; `0940160` rewrote the reader)
- **What happens:** group, network mode, CPUs and memory are read from each project's `sandbox.env` / `sandbox.local.env` and printed as they are. `sandbox.env` is the committed, shared file (and the agent's to write where `.ai-containers` is a writable mount root), so an escape sequence in a value reaches the host terminal (retitle, erase the line and overwrite the row), and a tab in a value shifts every later column of the `--tsv` output, whose schema AGENTS.md says is stable. `project.sh` renders the same sources through `_ac_term()`; LNCH-3 fixed the same class in the launcher.
- **Repro:** harness with the real `ai-containers-report.sh` copied into the engine; `mkproj "$W/alpha" $'IMAGE_NAME=img\nCONTAINER_CPUS=\e]0;PWNED\a4\nSANDBOX_MODE=open\e[2K\rrestricted\nAI_CONTAINER_GROUP=g\tx\ty\n'`; `bash ai-containers-report.sh | cat -v` shows `OPEN^[[2K^MRESTRICTED  ^[]0;PWNED^G4`; `--tsv` prints the row with 12 fields under a 10-field header (`g	x	y	alpha	…`).
- **Expected:** control characters (tab included) replaced before a value is printed or written as a TSV field.
- **Suggested fix:** pass every value read from a project's files through one renderer (`_ac_term`'s substitutions; the script does not source `sandbox-common.sh`, so a local copy or an awk `gsub(/[[:cntrl:]]/, "?")` in `env_var()`).

### PRJ-16: `group.sh gc` removes the Ruby volume of a group that exists only in another home on a shared daemon
- **Status: FIXED, the rest a stated limit** (2026-11-17, review agent; the user's choice). `sandbox-common.sh`: `rvm_volume_ensure()` labels a new volume with `ai_containers_owner_id()`. `group.sh`: `gc` takes only this home's orphans; another home's and an unlabelled one are kept and named, and `--all` takes them, still named. `rm` keeps a volume another home made and removes this home's directory. Neither reads a failed `docker ps` as no container using a volume (`_vol_busy()`), nor a docker that cannot be reached as one with no volume (`_docker_answers()`; `list` then shows each group's volume as unknown, rc 1), and `gc` exits 1 when it skipped a volume it could not judge. With no group directory left, `list` still names the orphaned volumes, where it returned before its orphan check. With no owner key, `rm` says the volume it keeps may be this home's own, made before the key was lost. A group of the same name in two homes still shares one volume, which the home that made it can remove: a stated limit, said at launch and in `docs/troubleshooting.md`, with `REPO_VOLUME_PREFIX` to keep homes apart. Three reviews of the fix found the messages and docs that overstated the protection. `list` says which orphans `gc` keeps, and a home whose owner key is gone says why its own volumes look like another's. `tests/test-group-lifecycle.sh` and `tests/test-rvm-volume.sh`, each seen failing first. The review of the fix found that two homes on one docker with a group of the same name share one volume, `rvm_volume_name()` having no home in it, so the home that made it can still remove it from under the other's live group. The user chose a stated limit over renaming every volume: the launch that mounts a volume another home made names it in a `NOTE:` (`sandbox-common.sh`: `_rvm_shared_note()`, `tests/test-rvm-volume.sh`), and docs/troubleshooting.md, "Several homes on one docker", says what sharing a docker does (that, and another user's uid on shared volumes) and how a `REPO_VOLUME_PREFIX` per home keeps them apart.
- **Severity:** LOW (a regenerable cache, listed and confirmed first; minutes per Ruby to rebuild)
- **Confidence:** CONFIRMED (from the code)
- **Location:** `group.sh`: `cmd_gc()` (`[[ -d "$groups_root/$g" ]] && continue          # group still exists — keep`), and the same test in `cmd_list()`'s orphan list
- **Introduced:** before the window; the shared-daemon case was recognised in the window for working copies only (`46e529c`, `7733768`)
- **What happens:** an rvm volume is "orphaned" when `~/.ai-containers/<group>` is missing in *this* HOME. Docker Desktop serves one daemon to every WSL distro (the case `project.sh gc` and `repo.sh gc` now handle with `ai-containers.owner`), so a group `docs` made in distro B has its `ai-containers-rvm-docs` listed as orphaned and removed by `./group.sh gc` in distro A, unless a container happens to be running on it. `docker_volume_in_use()` also reads a failed `docker ps` as "not in use".
- **Repro:** `group.sh`: `cmd_gc()` — `g="$(rvm_group_from_volume "$v")"; [[ -d "$groups_root/$g" ]] && continue; docker_volume_in_use "$v" && { … continue; }; targets=…`; no owner is recorded (`rvm_volume_ensure()` labels only `ai-containers.rvm-group`).
- **Expected:** as for working copies: a volume this home did not make is kept and named, with an `--all` to take it.
- **Suggested fix:** label the rvm volume with `ai_containers_owner_id()` at creation and have `gc`/`list` keep another owner's (and say that an unlabelled one may be another home's).

### PRJ-17: "refuses while a container of the project runs" rests on `docker inspect`'s mount sources being host paths
- **Status: NOT REPRODUCIBLE on WSL** (2026-11-17, review agent). Measured on Docker Desktop 29.9.3 with WSL integration: a container run with `-v <distro path>:/x` reports `.Mounts[].Source` as that distro path, the same as `.HostConfig.Binds`, so `prj_running()`'s mount check holds there; a native Engine reports host paths by construction. Docker Desktop for Mac is not measured: the Mac agent's machine has none (PLAT-3). No code changed.
- **Severity:** LOW
- **Confidence:** PLAUSIBLE
- **Location:** `project.sh`: `prj_running()` (`{{range .Mounts}}{{.Source}}{{"\n"}}{{end}}`)
- **Introduced:** `72014a5` (feat(project): project.sh rm …)
- **What happens:** the mount half of the check compares each running container's `.Mounts[].Source` with the project's `.ai-containers` path. On Docker Desktop with WSL integration a bind mount from the distro's own filesystem is, as far as I know, reported there as `/run/desktop/mnt/host/wsl/docker-desktop-bind-mounts/<distro>/<hash>` (the path as given stays in `.HostConfig.Binds`), and older Docker Desktop for Mac reported `/host_mnt/...`. Where that holds, only the `ancestor=<IMAGE_NAME>` half is left: a project whose settings are gone (`_prj_has_env` false, "by mounts only"), or a container started with another `IMAGE_NAME` (the shell's, or one changed since), is not seen as running, and `rm` deletes `.ai-containers` (its `.agent-blocked`/`.agent-discovery` mounted in the container) under it; `mv` moves it.
- **Repro:** not reproduced: no container may be run here. To confirm, on Docker Desktop + WSL: `docker run -d --name t -v "$HOME/x:/x" alpine sleep 60; docker inspect --format '{{range .Mounts}}{{.Source}}{{"\n"}}{{end}}{{json .HostConfig.Binds}}' t`.
- **Expected:** the check holds on every supported engine.
- **Suggested fix:** read `.HostConfig.Binds` (the source as the launcher passed it) as well as `.Mounts`, or have `sandbox.sh` label the container with the launch directory and filter on the label. Either way add an integration case: the hermetic fake returns host paths by construction.

### PRJ-18: `~/.ai-containers/restored`, the launcher's own directory, is a group to `group.sh` and `project-init.sh`
- **Status: FIXED** (2026-11-17, review agent). What a launch keeps from a protected git file's place goes to the hidden `~/.ai-containers/.restored/` (`sandbox.sh`: `_ro_files_restore()`), a name no group can have, so no listing, menu or `rm` takes it for a group, and `restored` stays an ordinary group name. The first fix reserved the name `restored`, which the review found would strand a user's group of that name; it was undone. `tests/test-group-lifecycle.sh`, `tests/test-git-internals-ro-reads.sh` G136, and `tests/test-git-internals-ro-casefold.sh` where it runs. An earlier launch's `restored` directory is still listed as a group; the CHANGELOG says what to do with it.
- **Severity:** LOW
- **Confidence:** CONFIRMED (from the code)
- **Location:** `group.sh`: `group_names()`; `project-init.sh`: `existing_groups()`; made by `sandbox.sh`: `rd="$ai_containers_root/restored/$(date +%Y%m%d%H%M%S)-$$"`
- **Introduced:** `7b43d4d` (fix(sandbox): keep the changed git file outside its directory (GIT-41 review))
- **What happens:** on a host share that ignores case (Colima), `_ro_files_restore()` keeps what an agent left at a protected git file's name under `~/.ai-containers/restored/<time>-<pid>/`. `restored` passes `validate_group_name`, and both group listings take every directory of `~/.ai-containers` for a group: `./group.sh list` shows a group `restored`, `./group.sh rm restored` deletes the kept files as "group", `project-init.sh` offers it as a container group, and choosing it (or `AI_CONTAINER_GROUP=restored`) mounts its dot-directories from the directory that holds agent-written files.
- **Repro:** `mkdir -p "$HOME/.ai-containers/restored/20261117-1"` in a scratch HOME, then `./group.sh list` (fake docker) prints a `restored` row; `existing_groups` in `project-init.sh` prints it.
- **Expected:** the directory is not a group: a name no group can have (a leading dot, as `.verify-*` has), or `restored` reserved in `validate_group_name` and skipped by both listings.
- **Suggested fix:** keep the copies under `~/.ai-containers/.restored/`, or refuse and skip the name `restored` wherever `host` is refused.


---

## 4. Repo volumes, env layers, version and build

### REPO-19: `inspect` runs git on a volume that still holds nested `.git`s, so the agent can hang every `repo.sh reset` (and `project.sh rm`'s check) for ever
- **Status: FIXED** (2026-11-17, WSL native agent). Was: OPEN (filed 2026-11-17).
- **Severity:** MEDIUM
- **Confidence:** CONFIRMED
- **Location:** `repo-git-reset.sh`: `worktree_state()`, called from `cmd_inspect()` after `check_volume "$dir" list`
- **Introduced:** `aff5b8a` (feat(repo): inspect reports whether a checkout's files differ from its branch (WORKTREE))
- **What happens:** `check_volume`'s `list` mode only lists a `.git` below the top level (REPO-5). `worktree_state()` then uses the volume as a work tree for `read-tree <tip>`, `update-index --refresh`, `diff-files --ignore-submodules=all` and `ls-files --others`. The tip is the volume's own branch (read through the alternate object store), so the agent chooses its tree. With a gitlink at `sub` in a local commit and a `sub/.git` file naming a git directory inside the volume, `diff-files` opens that repository and reads its `config`, includes and all (`--ignore-submodules=all` is applied after `ce_compare_gitlink()`). An `include.path = /proc/1/fd/1` there is the helper's own stdout pipe in the seed container (pid 1, `docker run` without a tty): git opens it for reading and blocks until someone writes, which the helper only does after git returns. No FIFO or device is in the volume, so `check_volume` passes. `repo.sh reset` runs `inspect` first, with or without `--yes`, so the volume can never be reset (the "way out" every sync refusal names); `project.sh rm`'s working-copy check hangs the same way. The header of the file and AGENTS.md both say git never reads a nested `.git` ("removes it with `rm -rf` before any git runs", "so git never reads one"). A link `commondir -> /dev/zero` in a nested git directory is read by `ls-files --others` too (memory, bounded by `REPO_HELPER_MEMORY`).
- **Repro:**
  ```
  git init -q --bare -b main rem.git; git clone -q rem.git seed
  (cd seed; echo a > a; git add a; git commit -qm a; git push -q origin HEAD:main)
  git clone -q rem.git vol; cd vol
  git update-index --add --cacheinfo "160000,$(git rev-parse HEAD),sub"; git commit -qm local-gitlink
  mkdir -p sub hidden; git init -q --bare hidden/g; printf 'gitdir: ../hidden/g\n' > sub/.git; cd ..
  timeout 15 bash -c 'printf "[include]\n\tpath = /proc/%s/fd/1\n" $$ >> vol/hidden/g/config
     AI_REPO_URL=$PWD/rem.git exec bash '"$H"' inspect $PWD/vol' | cat; echo "rc=${PIPESTATUS[0]}"
  ```
  Prints `NESTED|sub/.git`, `PRIMARY|main`, `BRANCH|main|1|current`, then nothing; `rc=124`. With `GIT_TRACE` the last line is `git diff-files --ignore-submodules=all --quiet`. With a FIFO include and a writer that opens it after 15 s, inspect takes 16 s and ends `WORKTREE|clean`.
- **Expected:** no git of `inspect` uses the volume as a work tree while a `.git` below its top level is there; inspect ends, with the state unknown.
- **Suggested fix:** in `cmd_inspect()`, print `WORKTREE|?` without calling `worktree_state()` when `nested_in` found anything (project.sh already counts `?` as at risk). Add the case to `tests/test-repo-git-reset.sh` beside the REPO-5 gitlink fixture, bounded by `p_timeout`.
- **Fix:** `cmd_inspect()` prints `WORKTREE|?` without calling `worktree_state()` when `check_volume`'s list mode found a `.git` below the top level (`NESTED_FOUND`), so no git of `inspect` uses the volume as a work tree while one is there. `project.sh` already counts `?` at risk. The header's "so git never reads one" is true again.
- **Tests:** in `tests/test-repo-git-reset.sh`, the review's shape: a local commit with a gitlink at `sub`, a `sub/.git` naming a git directory whose config includes a FIFO outside the volume, under `p_timeout` with a writer that releases the FIFO after 20 s. It requires `NESTED|sub/.git`, `WORKTREE|?` and `END|inspect` in under 15 s. With the check removed it failed, taking 21 s (the hang, until the writer). Closes GAP-21.

### REPO-20: `sync` and `reset` delete `.git/modules/<name>` with its unpushed commits, and neither says so
- **Status: FIXED** (2026-11-17, WSL native agent). Was: OPEN (filed 2026-11-17).
- **Severity:** MEDIUM
- **Confidence:** CONFIRMED
- **Location:** `repo-git-reset.sh`: `cmd_pull()` (the checks before `install_git_dir "$dir"`) and `cmd_inspect()`
- **Introduced:** `2a8d666` (refactor(repo): never run git on a repo volume's own .git)
- **What happens:** `pull` refuses a stash, notes, linked worktrees, tags on no remote, refs outside heads/tags/remotes and operations in progress, because `.git` is replaced whole. A submodule's repository lives in `.git/modules/<name>` and is not checked. While the submodule is checked out, `sub/.git` makes sync refuse ("remove it (rm -rf from a container), or reset … then retry"). Once that `.git` file is gone — by following that message, or by `git submodule deinit -f sub`, the ordinary way to put a submodule away — sync succeeds and the submodule's repository, with any commit never pushed to the submodule's remote, is gone. `reset` does the same; its confirmation lists a `NESTED` `.git` in the work tree but nothing for `.git/modules`.
- **Repro:**
  ```
  # rem.git has a submodule `sub` (subrem.git); vol is a clone of rem.git
  cd vol; git -c protocol.file.allow=always submodule -q update --init
  (cd sub; echo work > w; git add w; git commit -qm "UNPUSHED submodule work"); sm=$(git -C sub rev-parse HEAD)
  git submodule -q deinit -f sub; ls .git/modules        # -> sub
  cd ..; (cd seed; echo b > b; git add b; git commit -qm b; git push -q origin HEAD:main)
  AI_REPO_URL=$PWD/rem.git bash $H pull $PWD/vol; echo rc=$?   # AT|7666423, rc=0, no WARN
  ls vol/.git/modules                                  # No such file or directory
  ```
- **Expected:** `sync` refuses while `.git/modules` holds a repository (as it does for a stash or `refs/wip/*`), or carries the directory over; `reset`'s summary lists each as lost, counted at risk.
- **Suggested fix:** in `cmd_pull()`, die when `find "$gd/modules" -mindepth 1 -print -quit` finds anything ("the repository holds submodule repositories in .git/modules; push their work and remove them, or use reset"). In `cmd_inspect()`, emit a record per directory under `.git/modules` and have `collect_inspections()` list it at risk.
- **Fix:** `cmd_pull()` refuses while `.git/modules` holds anything ("the repository holds submodule repositories in .git/modules; push their work and remove them, or use reset"), a `find` that fails refusing too. `cmd_inspect()` emits `MODULE|<entry>` for each entry there (50, then `MODULE-MORE|<n>`), which `collect_inspections()` lists as `REMOVE .git/modules/<entry>` and `project.sh` as at risk, each counted.
- **Tests:** in `tests/test-repo-git-reset.sh`, a real submodule with a commit never pushed to its remote, put away with `git submodule deinit -f`: `pull` refuses and the commit is still readable in `.git/modules/sub`; `inspect` prints `MODULE|sub`. In `tests/test-repo-destructive.sh` and `tests/test-project-tool.sh`, the summary and the risk line. Each was seen red with its half of the fix removed. With GAP-23's other half.

### REPO-21: `reset` drops the commits of a detached HEAD and its summary counts nothing at risk
- **Status: FIXED** (2026-11-17, WSL native agent). Was: OPEN (filed 2026-11-17).
- **Severity:** MEDIUM
- **Confidence:** CONFIRMED
- **Location:** `repo-git-reset.sh`: `cmd_inspect()` (`volume_head` is used only for the `current` flag); `repo.sh`: `collect_inspections()`
- **Introduced:** `2a8d666` (before it the old `.git`, and its reflog, survived a reset); the summary's list was completed for the stash, tags and the primary in `f603639` without this case
- **What happens:** a volume whose HEAD is detached with commits made on it (an agent that ran `git checkout origin/main` or `git checkout <tag>` and committed; a rebase stopped halfway). `inspect` reports only `refs/heads/*`, so the summary reads `- app: switches to 'main'` with no line under it and no `WARNING: N item(s) … hold work that is on no remote`. `reset` then replaces `.git`, and the commits are unreachable and gone. AGENTS.md: "Every run … first prints the branch it will switch to and each branch it will drop, marking those whose commits are on no remote branch".
- **Repro:**
  ```
  git clone -q rem.git vol; cd vol; git checkout -q --detach
  echo w1 > w1; git add w1; git commit -qm "unpushed 1"; c=$(git rev-parse HEAD); cd ..
  AI_REPO_URL=$PWD/rem.git bash $H inspect $PWD/vol
  #  PRIMARY|main / BRANCH|main|0| / WORKTREE|? / END|inspect      <- nothing about HEAD
  AI_REPO_URL=$PWD/rem.git bash $H reset $PWD/vol main      # ON|main AT|… DELETED-COUNT|0, rc=0
  git -C vol cat-file -t $c                                 # fatal: could not get object info
  ```
- **Expected:** the confirmation names the detached HEAD with its count of commits on no remote branch or tag (or "unknown"), counted at risk.
- **Suggested fix:** in `cmd_inspect()`, when HEAD holds an object id, emit `BRANCH|(detached HEAD)|<count>|current` (or a `DETACHED|<count>` record) computed as the branch counts are; render it in `collect_inspections()`.
- **Fix:** `volume_detached()` reads `HEAD` as text; when it names no branch, `cmd_inspect()` prints `DETACHED|<n>`, the commits on no remote branch or tag counted as the branches are (`?` when they cannot be, or when `HEAD` holds no object id). `collect_inspections()` lists `DROP the detached HEAD — <n> commit(s) not on any remote` (or "unpushed count unknown"), counted at risk, and nothing when the count is 0; `project.sh` likewise.
- **Tests:** in `tests/test-repo-git-reset.sh`, a detached HEAD with two local commits (`DETACHED|2`), one on a pushed commit (`DETACHED|0`), a `HEAD` holding neither (`DETACHED|?`) and one on a branch (no record). In `tests/test-repo-destructive.sh`, the summary for 2, `?` and 0; in `tests/test-project-tool.sh`, the risk line. Each was seen red with its half of the fix removed. With GAP-23's other half.

### REPO-22: a reset whose remote cannot be cloned says it continues with a "LOCAL reset", removes every working copy, changes nothing else and ends "OK: reset complete"
- **Status: FIXED** (2026-11-17, WSL native agent). Was: OPEN (filed 2026-11-17).
- **Severity:** MEDIUM
- **Confidence:** CONFIRMED
- **Location:** `repo.sh`: `cmd_reset()` (`Continuing with the LOCAL reset`), `collect_inspections()` (`no branch to reset onto (detached HEAD, no usable remote)`), `reset_one()`
- **Introduced:** the text is from before the window (`14bd8a6`); it became false in `2a8d666`, since when reset needs the remote
- **What happens:** offline, or with the remote gone, `inspect` prints `STALE|<reason>` and no `PRIMARY`. The summary's `(STALE: fetch failed)` note sits on the branch where a primary is known, which cannot happen with `STALE`, so the summary never says STALE: it says "no branch to reset onto (detached HEAD, no usable remote)". After the confirmation the launcher prints "Continuing with the LOCAL reset: the tree will be clean and on the primary branch, but at the remote tip as last fetched", which no code does. `reset_one()` then removes every `:rwcopy` working copy of the repo (where the active edits are, unchecked for unpushed work), leaves the base volume alone, and the run ends `OK: reset complete.` with status 0. `docs/repos-and-mounts.md`: "No network, no credentials, or a remote that has gone away leaves the repo **untouched**, with the reason in the summary (`STALE`)". The same summary and the same removal follow when `git_helper_run()` refuses because a running container mounts the base volume read-write (its `ERROR:` goes to stderr, the summary still says "detached HEAD").
- **Repro:** a fake `docker` whose `run … inspect /dst` prints `STALE|ssh: Could not resolve hostname example.invalid`, `BRANCH|main|?|current`, `END|inspect`, whose `volume ls` lists `ai-containers-repo-app--wc-proj_1234`, registry line `app|git|git@example.invalid:x/app.git|1|1|volume`:
  ```
  PATH=$T/f/bin:$PATH SANDBOX_CONF=/dev/null bash WT/repo.sh reset app --yes
  #  - app: no branch to reset onto (detached HEAD, no usable remote) — its base volume will be left untouched; its working copies are still removed
  #  WARNING: app: fetch failed (ssh: Could not resolve hostname example.invalid).
  #           Continuing with the LOCAL reset: the tree will be clean and on the primary branch, …
  #    app: removed working copy ai-containers-repo-app--wc-proj_1234
  #    app: no branch to reset onto (detached HEAD, no usable remote) — left untouched.
  #  OK: reset complete.          rc=0
  ```
- **Expected:** the summary gives the reason (`STALE: <reason>`, or "a running container mounts it read-write") before the question; nothing of that repo is removed, its working copies included, as the docs say; the run does not end "OK" with status 0 for a repo it did not reset.
- **Suggested fix:** in `collect_inspections()` build the STALE summary line from `$stale` and mark the repo skipped; in `reset_one()` return before the working copies when there is no primary; drop the "LOCAL reset" text; exit non-zero when any target was skipped. `tests/test-repo-destructive.sh` has no STALE case: add one.
- **Fix:** `collect_inspections()` gives the reason in the summary before the question: `STALE: its recorded remote could not be cloned (<reason>)`, `it could not be inspected (the error is above)` (the helper did not run: `git_helper_run()` refused), or `its remote has no primary branch to reset onto (no HEAD, main or master)`, each "will be left untouched, its working copies included". `reset_one()` returns before it removes any working copy when a git repo with a base volume has no primary, saying why. The "LOCAL reset" text is gone, and `cmd_reset()` ends `ERROR: not reset: <names>` with status 1 rather than `OK: reset complete.`. This reverses the REPO-11 fix's choice that the working copies still go, as the docs' "untouched" says. Its review found the working copies were still removed before every other step that can fail (a re-seed with no network, a path source gone, a `reset_git` refused at reset time), so `reset_one()` now removes them only once the base volume's reset has succeeded.
- **Tests:** in `tests/test-repo-destructive.sh` (GAP-22): a fake helper printing `STALE|…`, one printing nothing and failing, and the existing no-primary case, which now requires a non-zero exit, the reason and nothing removed; and `reset --all` with STALE remotes names every repo. Each was seen red with the skip, the STALE reason or the exit removed. A reset that fails, and a re-seed whose clone fails, remove no working copy: seen red with the removal moved back before the base volume's step.

### REPO-23: `reset` writes the checkout through the agent's untracked `.gitattributes`, so the "clean checkout" differs from the remote
- **Status: FIXED** (2026-11-17, WSL native agent). Was: OPEN (filed 2026-11-17).
- **Severity:** LOW
- **Confidence:** CONFIRMED
- **Location:** `repo-git-reset.sh`: `cmd_reset()` (`checkout --quiet --force -B "$primary"` runs before `clean -ffdxq`)
- **Introduced:** `2a8d666`
- **What happens:** the clone's index is empty, so `checkout --force` writes every file, and git applies the attributes of a `.gitattributes` in the work tree where the tree being checked out has none at that path. An untracked `.gitattributes` holding `* text eol=crlf` (or `working-tree-encoding=UTF-16`, `ident`) converts every file written; `clean` then deletes the `.gitattributes`, so nothing shows why. After `reset` every text file has CRLF endings (`#!/bin/sh\r` no longer runs), `git status` shows them modified, and the next `sync` refuses with "uncommitted changes … use reset". No filter can run (the clone's config has no driver), so content is damaged, not chosen.
- **Repro:**
  ```
  # rem.git tracks bin/run.sh ("#!/bin/sh\necho hi\n") and a.txt; vol is a clone
  printf '* text eol=crlf\n' > vol/.gitattributes
  AI_REPO_URL=$PWD/rem.git bash $H reset $PWD/vol main      # rc=0
  od -c vol/bin/run.sh | head -1     # #   !   /   b   i   n   /   s   h  \r  \n …
  git -C vol status --short          #  M a.txt /  M bin/run.sh ; no .gitattributes left
  ```
- **Expected:** after `reset` the files are the remote's bytes and `git status` is clean.
- **Suggested fix:** empty the work tree first (run the `clean -ffdxq` before the checkout: with the clone's empty index everything is untracked), or check out with `--attr-source="refs/remotes/origin/$primary"` where the seed image's git has it. Assert `git status --porcelain` is empty after a reset over a planted `.gitattributes`.
- **Fix:** `cmd_reset()` runs `clean -ffdxq` before the checkout: with the clone's empty index everything in the work tree is untracked, so the checkout writes into an empty tree and no untracked `.gitattributes` applies.
- **Tests:** in `tests/test-repo-git-reset.sh`, an untracked `.gitattributes` holding `* text eol=crlf` before a reset: afterwards `git status --porcelain` is empty and the files hold no CR. Seen red with the clean moved back after the checkout.

### ENV-10: `version_engine` reads `engine-version` through a link, and a sync copies the first line of the file it names into every project
- **Status: FIXED** (2026-11-17, WSL native agent). Was: OPEN (filed 2026-11-17).
- **Severity:** LOW
- **Confidence:** CONFIRMED
- **Location:** `version.sh`: `version_engine()` (`if _ver_read v "$dir/engine-version"`), `_ver_read()` (`[[ -f "$2" ]]`), `version_record()`
- **Introduced:** the read is from `734e75b`, before the window; `cd36db1` (GIT-28) made every other read "never through a link" and left this one
- **What happens:** the precondition is GIT-28's: an engine checkout the agent can write (mounted as a mount root, which stays writable with a `NOTE:`). The recorded version wins over git in an engine tree too. The agent makes `engine-version` a link to a host file whose first line is a secret (`~/.git-credentials`: `https://user:token@github.com`; `~/.npmrc`: `//registry.npmjs.org/:_authToken=…`; `~/.netrc`). The next `./sync-to-projects.sh` on the host calls `version_record`, which writes that line, whitespace removed, as `<project>/.ai-containers/engine-version` of every registered project, where any container of those projects reads it. `./sandbox.sh --version` prints it too. AGENTS.md says of HEAD, refs and tags "from regular files never reached through a link" and of this file "read the same bounded way".
- **Repro:**
  ```
  printf 'https://alice:ghp_SECRETTOKEN@github.com\n' > $HOME/.git-credentials
  mkdir -p e/engine e/proj; cp WT/version.sh e/engine/; ln -s $HOME/.git-credentials e/engine/engine-version
  bash -c 'source e/engine/version.sh; version_record "$PWD/e/engine" "$PWD/e/proj"; cat e/proj/engine-version'
  #  https://alice:ghp_SECRETTOKEN@github.com
  ```
- **Expected:** a linked (or non-regular) `engine-version` is not read; the version is taken from git or is `unknown`.
- **Suggested fix:** in `version_engine()`, read it only when `[[ -f … && ! -L … ]]`, and accept only a version's characters (see ENV-11), which no credential line survives.
- **Fix:** `version_engine()` reads `engine-version` only when it is a regular file and not a link, naming one that is not on stderr, never what it holds or leads to; the version is then git's, in an engine tree, or `unknown`. The read itself (`_ver_cat_own()`, run as `_ver_run()`'s bounded job) opens the name and keeps what it read only when the open descriptor's device and inode are those of the name itself, stat without `-L`, so a link swapped in after the `-L` test and out again gives nothing. What it read must also be a version (ENV-11), which a credential line is not.
- **Tests:** in `tests/test-version.sh`, a linked `engine-version` is neither read nor recorded into a project, and is named without its target's line; `_ver_cat_own()` refuses a link at the name; an engine tree with a linked one reports git's tag; a FIFO there is not read; one that cannot be opened is named and not read (added for a survivor of the falsify run, the open's failure returning 0). Each seen red with its guard removed: the `-L` test (its note), the identity check (the secret came back), both together (only the version check then kept the line out).
- **macOS (2026-11-17, the Mac agent):** at `9e4c7b0` `tests/test-version.sh` failed 8 checks on macOS 26.7.3: fdescfs reports its own device for a stat of `/dev/fd/3` (227567474 against the file's 16777231), with the open file's inode, so the identity never matched and every recorded version read as `unknown`, failing closed as the PR said it would. `_ver_cat_own()` now asks the descriptor by fstat through stdin (GNU `stat -`, BSD `stat` with no operand). The file then passes on macOS with BSD `stat`, and with GNU `stat` 9.12 first on `PATH`, and on the floor container (ubuntu:22.04, GNU `stat` 8.32).

### ENV-11: the engine version is printed, and recorded into projects, with the control characters the checkout's writer put in it
- **Status: FIXED** (2026-11-17, WSL native agent). Was: OPEN (filed 2026-11-17).
- **Severity:** LOW
- **Confidence:** CONFIRMED
- **Location:** `version.sh`: `version_engine()` (`v="${v//[[:space:]]/}"`), `_ver_git_version()` (`_ver_run v "${e[@]}" describe --tags`), `version_report()`
- **Introduced:** `734e75b` for the recorded file (before the window); `cd36db1` for the tag path
- **What happens:** same precondition as GIT-28. (a) `engine-version` holding `v1.0\e]0;PWNED\a\e[2J` is printed as it is by `./sandbox.sh --version`, `./runme.sh --version` and `ai-containers-report.sh`: only whitespace is removed. (b) With no recorded file, `git describe --tags` prints the name written **inside** an annotated tag object, not the ref's name, so the ref-name check git applies to `packed-refs` does not cover it: a tag object whose `tag` line holds an escape sequence comes out in the version. Both are also written into each project's `engine-version` by a sync. LNCH-3 fixed this class for the launcher's messages (`_term()`); `sandbox-common.sh` has `_ac_term()`; version.sh uses neither.
- **Repro:**
  ```
  printf 'v1.0\033]0;PWNED\007\033[2J\n' > e1/engine-version      # e1 holds version.sh
  bash -c 'source e1/version.sh; version_report "$PWD/e1"' | od -c | head -2
  #  a i - c o n t a i n e r s … v 1 . 0 033 ] 0 ; P W N E D \a 033 [ 2 J
  # (b) in a repository holding version.sh and project-init.sh, one commit $c:
  t=$(printf 'object %s\ntype commit\ntag v9\033]0;PWNED\007\ntagger a <a@b> 1 +0000\n\nm\n' $c | git hash-object -t tag -w --stdin --literally)
  echo $t > .git/refs/tags/v9
  bash -c 'source ./version.sh; version_engine "$PWD"' | od -c
  #  v 9 033 ] 0 ; P W N E D \a - 0 - g c 1 2 d a 4 c
  ```
- **Expected:** a version is `[A-Za-z0-9._+-]` and nothing else; anything else is `unknown` (or rendered as `_ac_term()` renders a label).
- **Suggested fix:** one check at the end of `version_engine()`: `[[ "$v" =~ ^[A-Za-z0-9._+-]{1,128}$ ]] || v=unknown`, for the recorded value and git's alike. `sandbox.conf`'s `nvm-version` and the Dockerfile's `ARG NVM_VERSION`, printed by `version_report()` after `tr -d '[:space:]'`, want the same.
- **Fix:** `_ver_ok()` accepts 1 to 128 of `[A-Za-z0-9._+-]`, and `version_engine()` asks it of the recorded value and of git's alike: a recorded one that fails is not used (git's, in an engine tree, or `unknown`, with a `NOTE:`), and a `describe` that fails is `unknown` with a `NOTE:`. The recorded value loses only its leading and trailing whitespace now, so whitespace inside it is no version. `version_report()` asks the same of `nvm-version` and the Dockerfile's `ARG NVM_VERSION`, printing `unknown  (the value set is not a version)`. `version_record()` writes only what `version_engine()` returns, so nothing else reaches a project.
- **Tests:** in `tests/test-version.sh`, an `engine-version` holding an escape sequence reports `unknown` and is not recorded; `v1 .2` is no version and ` v1.2.3+build_7 ` is `v1.2.3+build_7`; an annotated tag object naming itself with an escape sequence reports `unknown`; an `nvm-version` holding one reports `unknown`, saying why. Each seen red with its check removed (the version check made always true, git's answer checked only for being non-empty, the nvm check removed, every whitespace dropped again).

### REPO-24: `sync --all` stops at the first repo it refuses and never reaches the rest
- **Status: FIXED** (2026-11-17, WSL native agent). Was: OPEN (filed 2026-11-17).
- **Severity:** LOW
- **Confidence:** CONFIRMED
- **Location:** `repo.sh`: `cmd_sync()` (`sync_one "$target"` under `set -e`), `sync_from_git()` (`return "$rc"`)
- **Introduced:** before the window; it matters more since `371cbfd`…`a0d9c9f`, which made `sync` refuse a dozen ordinary states by design
- **What happens:** `docs/repos-and-mounts.md` calls `sync --all` "the usual start-of-day refresh" that "brings every registered repo up to date in one command". One repo with uncommitted changes, a stash or an unpushed branch makes the helper exit 1; `sync_one` returns it, `set -e` ends the script, and every repo after it in the registry is neither synced nor named. `reset --all` has the same shape in `reset_one()` → `reset_git()` (`return 1`), after that repo's working copies are already removed.
- **Repro:** registry lines `aaa`, `bbb`, `ccc` (git, volume); a fake `docker` whose `run` for `ai-containers-repo-aaa:/dst` prints the helper's refusal on stderr and exits 1:
  ```
  PATH=$T/f/bin:$PATH SANDBOX_CONF=/dev/null bash WT/repo.sh sync --all; echo rc=$?
  #  Pulling latest into volume "ai-containers-repo-aaa" …
  #  repo-git-reset: the checkout has uncommitted changes; commit and push them, or use reset
  #  rc=1                      <- no line for bbb or ccc
  ```
- **Expected:** with `--all`, each repo is tried, each failure is named, and the exit status is non-zero if any failed.
- **Suggested fix:** in the `--all` loops call `sync_one "$target" || failed+=("$target")` (and the same for `reset_one`), print the list at the end and exit 1 when it is not empty.
- **Fix:** `cmd_sync()` and `cmd_reset()` call `sync_one`/`reset_one` as `… || failed+=(…)`, print `ERROR: not synced: …` / `not reset: …` at the end and exit 1. Since bash ignores `set -e` in a function called from a `||` list, `sync_one()` and `reset_one()` now check every step themselves (`|| return 1`), and `seed_binds_check()`, `seed_from_path()`, `seed_from_git()` and `sync_from_path()` return where they exited. A working copy `reset` cannot remove is now named too, and fails that repo.
- **Tests:** in `tests/test-repo-destructive.sh`, the review's shape: the helper refuses the first repo of three; `sync --all` syncs the other two, names the first and exits 1, and `reset --all` does the same. Each was seen red with the `||` removed.

### REPO-25: `repo.sh rm` reports "OK: removed" and drops the registry line when docker refused to remove the volume
- **Status: FIXED** (2026-11-17, WSL native agent). Was: OPEN (filed 2026-11-17).
- **Severity:** LOW
- **Confidence:** CONFIRMED
- **Location:** `repo.sh`: `cmd_rm()` (`docker volume rm "$vol" >/dev/null 2>&1 || true`)
- **Introduced:** before the window (`c094411`)
- **What happens:** a base volume or working copy a container (stopped ones included) still uses cannot be removed. The error is discarded, the registry line is removed and `OK: removed repo "app".` is printed with status 0. The volume stays, now unregistered; a later `./repo.sh add app …` refuses with "Remove the stray volume first". `cmd_gc()` reports the same failure (`WARN: could not remove`).
- **Repro:** fake `docker` whose `volume rm` exits 1: `PATH=$T/f/bin:$PATH bash WT/repo.sh rm app --yes` prints `OK: removed repo "app".`, `rc=0`, and `repos.conf` no longer holds `app`.
- **Expected:** each volume that could not be removed is named, the registry line is kept while the base volume exists, and the status is non-zero.
- **Suggested fix:** check each `docker volume rm`, as `cmd_gc()` does; remove the registry line only once the base volume is gone.
- **Fix:** `cmd_rm()` checks each `docker volume rm`, removes the base volume only when one exists, keeps the registry line while it is there, names every volume docker refused with the `docker ps -a --filter volume=` that finds its user, and exits 1.
- **Tests:** in `tests/test-repo-destructive.sh`, a fake `docker` refusing the base volume (the registry line kept, the volume named, status 1, no "OK: removed") and refusing one working copy (named, the rest removed, the line dropped with the base volume). Seen red with the base volume's check removed. The bind-backend case no longer expects a `volume rm` of a volume that does not exist.

### REPO-26: `repo.sh add` writes a host path holding `|` into the registry, and it reads back as another directory
- **Status: FIXED** (2026-11-17, WSL native agent). Was: OPEN (filed 2026-11-17).
- **Severity:** LOW
- **Confidence:** CONFIRMED
- **Location:** `repo.sh`: `cmd_add()`; `sandbox-common.sh`: `repo_registry_upsert()`, `repo_record_field()`
- **Introduced:** before the window; `cmd_reindex()` got the check in the window (`source == *[$'|\n\r']*`), `cmd_add()` did not
- **What happens:** the registry is `|`-delimited. `./repo.sh add pipe "/data/src|x"` on Linux (bind backend) writes `pipe|path|/data/src|x|<ts>|<ts>|bind`. Field 3 reads back as `/data/src`: `sync` says "source /data/src is live", and a launch with `REPOS=pipe:rw` binds `/data/src`, a different directory, writable, if it exists. A path with a newline splits the record.
- **Repro:** `mkdir -p "$T/src|x" "$T/src"; bash WT/repo.sh add pipe "$T/src|x"` prints "will bind-mount …/src|x"; `bash WT/repo.sh sync pipe` prints "source …/src is live".
- **Expected:** `add` refuses a source the registry cannot hold, as `reindex` skips one.
- **Suggested fix:** in `cmd_add()`, after the path is resolved: refuse a `source` matching `*[$'|\n\r']*` with the message `cmd_reindex()` prints.
- **Fix:** `cmd_add()` refuses a source holding `|`, a newline or a CR, after a path is resolved and before anything is registered or made, as `cmd_reindex()` leaves such a volume out.
- **Tests:** in `tests/test-repo-destructive.sh`, a directory named `pipe|src` and a URL holding `|`: refused, nothing registered, no `volume create`. Seen red with the check removed.

### REPO-27: a first clone that fails leaves an empty, labelled base volume that neither `sync` nor `reset` can mend
- **Status: FIXED** (2026-11-17, WSL native agent). Was: OPEN (filed 2026-11-17).
- **Severity:** LOW
- **Confidence:** CONFIRMED (from the code)
- **Location:** `repo.sh`: `cmd_add()`, `sync_one()` and `reset_one()` (`repo_base_volume_create …` then `seed_from_git …` under `set -e`)
- **Introduced:** before the window
- **What happens:** `repo_base_volume_create "$name" "$type" "$source"` runs, then `seed_from_git "$vol" "$source"`; a clone that fails (no network, a wrong key) ends the script by `set -e` with the empty volume in place. After `add`, the next `add` refuses ("already exists but … is not registered"), which at least names `docker volume rm`. After a re-seed from `sync` or `reset` (registered repo, volume missing), the volume now exists, so every later `sync` runs the helper, which dies "not a git repository: /dst (.git is missing…)", and `reset` reports "no branch to reset onto (detached HEAD, no usable remote) — left untouched": the only way out is `rm` and `add`, which nothing says.
- **Repro:** the three call sites quoted above; no cleanup or trap follows any of them.
- **Expected:** a seed that fails removes the volume it just made (it is empty), so the next run seeds again.
- **Suggested fix:** `seed_from_git … || { docker volume rm "$vol" >/dev/null 2>&1; exit 1; }` at the three sites (and the same for `seed_from_path`).
- **Fix:** `seed_new_volume()` makes the base volume and seeds it; a seed that fails removes the volume it just made (or names the `docker volume rm` when that fails too) and returns non-zero. `cmd_add()`, `sync_one()` and `reset_one()` all go through it.
- **Tests:** in `tests/test-repo-destructive.sh`, a fake `docker` whose clone fails: `add` leaves no volume and no registry line, and a `sync` or `reset` that re-seeds a missing base volume leaves none either. Seen red with the removal skipped.


---

## 5. Container-start runtime and the capture daemons

### RT-13: the blocked-traffic daemon, as root, appends to files in a directory the agent owns, so a symlink there writes the firewall's allowlist
- **Status: FIXED** (2026-11-18, WSL native agent). `capture-blocked-traffic.sh: open_output()` opens each output once, at start: a link or anything but a regular file at the name is removed first (the link itself), the file is opened read-write (which neither blocks on a FIFO nor truncates), and the descriptor is kept only if it is the regular file of one link at that name now, so a link swapped in between the removal and the open, or a second name of a file elsewhere, is refused with a `WARNING:`. Every write after goes to the descriptor, so a link the agent plants during the session only renames what the daemon writes to. The tshark error logs, truncated by name at start, start empty the same way. The two lists from earlier sessions are read through their descriptors into the deduplication table, so nothing is read by name either; one whose last line has no newline gets one before the next name (the old daemon glued them together). Not done: the refresh loop reading a root-only copy of the allowlists, since nothing writes them now.
- **Fix:** `capture-blocked-traffic.sh`: `open_output()`, `init_output_files()`, `log_blocked()`.
- **Tests:** `tests/test-blocked-capture.sh`: every output and both tshark logs a link to a sentinel (none written or truncated, each replaced by a regular file holding what was recorded), a hard link refused and named, a FIFO replaced, a link swapped in between the removal and the open (a fake `rm`) refused, a list from an earlier session appended to and still deduplicated, one with no final newline too, each new list's header, and each tshark's stderr in its own log; the old daemon fails 10 checks, and removing the identity or the link-count check alone fails its own. The launch harness no longer waits unbounded for a daemon blocked at start. Case `090-agent-link-not-written-by-root` (`slow`): as the agent, `blocked-ips.txt` becomes a link to `/tmp/allowlist-cidrs.txt` in a real launch; after a drop the allowlist is unchanged and, one refresh later, the address is still not in `allowed_ipv4`; mutation `090-blocked-ips-written-by-name` makes it fail.
- **Severity:** HIGH
- **Confidence:** CONFIRMED (the write through the link and the refresh picking it up, with the suite's fakes; that the daemon is root and the directory is the agent's is from `entrypoint.sh` and the mount layout)
- **Location:** `capture-blocked-traffic.sh`: `log_blocked()` (`printf '%s\n' "$dst_ip" >> "$blocked_ips"`), and `init_output_files()`, which takes a link for the file (`[[ ! -f "$blocked_ips" ]]`)
- **Introduced:** before the window
- **What happens:** `entrypoint.sh` starts `capture-blocked-traffic.sh "$blocked_capture_dir" &` as root, before the capability drop, and it runs for the whole session. Its outputs are in `/workspace/.agent-blocked`, a host bind the agent owns and can write. The agent replaces `blocked-ips.txt` with a link to `/tmp/allowlist-cidrs.txt` (root-owned, but the link is in the agent's own directory, so `fs.protected_symlinks` does not apply), then connects once to any address with no DNS name behind it. Root appends that bare address to the allowlist, and the refresh loop (`while sleep 60`) loads it into `allowed_ipv4` within a minute. A bare IPv4 address is a valid line of that file, so the refresh does not fail. The same works with `blocked-domains.txt` linked to `/tmp/allowlist-domains.txt` for a name. The firewall is lifted for every destination the agent picks, permanently for the container, with self-healing on or off.
  The same pattern gives root an append of partly agent-chosen text to any file of the container (`blocked.log`), and a truncate at the next start (`2>"$capture_dir/tshark-dns-errors.log"`, `tshark-nflog-errors.log`): the directory persists on the host between launches. Not reproduced, but worth weighing when fixing: `blocked.log` linked to `/etc/ld.so.preload` puts a line holding a DNS name the agent chose (see RT-14) where every later root process, the refresh loop's included, reads it.
- **Repro:** hermetic, in an empty directory `$R` (fake `tshark` prints `$FAKE_SCN/dns` for `-i any` and, after `sleep 1`, `$FAKE_SCN/nflog` for `-i nflog:*`; fake `ipset` logs its arguments; fake `getent` exits 0):
  ```
  printf '# cidrs\n10.0.0.0/8\n' > $R/allowlist-cidrs.txt; printf 'github.com\n' > $R/allowlist-domains.txt
  mkdir -p $R/cap $R/int $R/scn; ln -s $R/allowlist-cidrs.txt $R/cap/blocked-ips.txt
  printf '203.0.113.7||443|\n' > $R/scn/nflog
  PATH="$R/bin:$PATH" FAKE_SCN=$R/scn BLOCKED_INTERNAL_DIR=$R/int ALLOWLIST_DOMAINS_FILE=$R/allowlist-domains.txt \
    bash WT/capture-blocked-traffic.sh $R/cap; sleep 3
  cat $R/allowlist-cidrs.txt        # ... 10.0.0.0/8, then 203.0.113.7
  PATH="$R/bin:$PATH" bash WT/refresh-ipset-allowlist.sh $R/allowlist-domains.txt $R/allowlist-cidrs.txt
  # ipset log: add allowed_ipv4_tmp 203.0.113.7 -exist
  ```
- **Expected:** nothing root writes can be redirected by the agent. The allowlist the refresh loop reloads holds only what the image baked.
- **Suggested fix:** keep everything the daemon writes in the root-only `$internal_dir` and publish to the capture directory without following links: write as the sandbox user (`setpriv`/`runuser` for the append), or create a fresh file and `rename` it over the name. Also have the refresh loop read a copy of the allowlists made at start in a root-only directory, so no later write to `/tmp/allowlist-*.txt` can matter. Add a case to `tests/test-blocked-capture.sh` with each output a link.

### RT-14: self-healing trusts any DNS answer seen on the wire, so the agent can have any address allowed; docs/security.md says it cannot
- **Status: FIXED** (2026-11-18, WSL native agent). The DNS map still names the domain to try, but `log_blocked()` heals an address only when `resolves_to()` finds it among `getent ahosts <domain>`'s answers, the container's own resolver as the refresh loop uses it; otherwise the row says it was not auto-allowed. A name starting with `-` is never asked, and every `grep` that takes a sniffed name has `--`; `lookup_domain()` matches the address as text, not as a regex. docs/security.md item 5 is corrected. The trade-off, stated in AGENTS.md: a CDN rotating its answers faster than the resolver caches them can make an address miss, which the next refresh covers. The map was not restricted to responses from `/etc/resolv.conf`'s servers instead, because the agent can bind `127.0.0.11:53` (Docker sets `ip_unprivileged_port_start=0`) and send itself a response from that source. The variant that needs no server is closed by the same check, so it was not confirmed with a real `tshark`.
- **Fix:** `capture-blocked-traffic.sh`: `resolves_to()`, `log_blocked()`, `is_allowlisted_domain()`, `lookup_domain()`.
- **Tests:** `tests/test-blocked-capture.sh` has a fake `getent` answering from the scenario; a forged answer `exact.example.test → 6.6.6.6` heals nothing and its row says why, and a name `-v` is neither an option nor asked; replacing the check with `true` fails both. Case `080-selfheal-admits-wildcard` still heals through its own resolver (run 2026-11-18).
- **Severity:** HIGH
- **Confidence:** CONFIRMED for the decision (reproduced with the suite's fake `tshark`) and for the firewall rule that lets the answer in (quoted). PLAUSIBLE for the variant that needs no server at all: confirming it takes a real `tshark` in a container.
- **Location:** `capture-blocked-traffic.sh`: `start_dns_map_builder()` (`-f "port 53"` with `-Y "dns.flags.response == 1 and (dns.a or dns.aaaa)"`) and `log_blocked()`; `entrypoint.sh`: `iptables -A OUTPUT -p udp --dport 53 -j ACCEPT`
- **Introduced:** before the window
- **What happens:** the DNS map records `<address> <name>` for every DNS response on any interface, whoever sent it and whichever resolver it came from. The firewall allows port 53 to every destination. So the agent asks a DNS server it or anyone controls for an allowlisted name (`dig @ns.attacker.example github.com`), gets `A 6.6.6.6`, the map holds `6.6.6.6 github.com`, the agent connects to 6.6.6.6, the packet is dropped once, `is_allowlisted_domain` matches and `auto_allow_ip` adds 6.6.6.6 to the live set. Repeat per address; an entry lasts until the next refresh swaps the set, and is re-added the same way.
  No raw socket is needed, so dropping `CAP_NET_RAW` does not prevent it. Probably no server is needed either: the capture filter does not look at direction, so an ordinary UDP datagram sent to any address on port 53, with the response bit set and an answer record in it, is itself "a DNS response" to the filter.
  docs/security.md, item 5, promises the opposite: "This cannot be exploited by the sandbox user: … `CAP_NET_RAW` is dropped so DNS responses cannot be spoofed."
  A side effect in the same function: `grep -qxF "$domain" "$allowed_domains_cache"` has no `--`, and a DNS name may start with `-`. A name `-v` makes that grep read the loop's stdin (the NFLOG feed) and return 0.
- **Repro:** the same harness as RT-13, with `printf 'github.com|6.6.6.6|\n' > $R/scn/dns` and `printf '6.6.6.6||443|\n' > $R/scn/nflog`: the ipset log shows `add allowed_ipv4 6.6.6.6 -exist` and `blocked.log` shows `6.6.6.6 … github.com (auto-allowed)`.
- **Expected:** an address is self-healed only when a resolver the container itself trusts gave it for that name.
- **Suggested fix:** on a block, have root resolve the candidate name itself (`getent ahosts`, as the refresh does) and add the address only if it is among the answers; or build the map only from responses whose source is a nameserver in `/etc/resolv.conf` and whose destination is not port 53. Pass `--` to every `grep` that takes a sniffed name. Correct docs/security.md either way.

### RT-15: a `tcpdump.pid` the agent leaves behind makes the next discovery launch record nothing, under a banner saying everything is captured
- **Status: FIXED** (2026-11-18, WSL native agent). The pid file is in `/run/agent-discovery-internal` (root-only, made by `start`, new with every container; `DISCOVERY_INTERNAL_DIR` for the tests only). `start` removes whatever is at `tcpdump.log`, the pcap and the old `tcpdump.pid` in the capture directory, links as links, and opens the log read-write, used only if the descriptor is the regular file of one link at that name, refusing the start otherwise; tcpdump writes its output to that descriptor.
- **Fix:** `capture-agent-destinations.sh`: `start_capture()`.
- **Tests:** `tests/test-capture-destinations.sh` C9 (a `tcpdump.pid` with a live pid in the capture directory: tcpdump starts and the file is removed), C10 (links at the log, the pcap and `tcpdump.pid`: none written through), C11 (a link swapped in after the removal: the start is refused, nothing written), C12 (a FIFO swapped in: refused). Against the old script C9 fails, and its `stop` then signalled the test itself; C10 and C11 fail. C1 to C8 follow the pid file to its new place.
- **Severity:** LOW (the agent can also swap the pcap during a session, since it owns the directory; this one silently disables a later session's capture)
- **Confidence:** CONFIRMED
- **Location:** `capture-agent-destinations.sh`: `tcpdump_running()` and `start_capture()`
- **Introduced:** before the window
- **What happens:** `.agent-discovery` persists on the host and the agent can write it. `start_capture` runs as root, finds `tcpdump.pid`, and `kill -0 "$(cat "$pid_file")"` succeeds for any live pid; root can signal pid 1, which always exists. It prints `Capture already running with PID 1` and exits 0 without starting `tcpdump`. `apply_discovery_firewall()` then prints "Discovery capture started in …" and the entrypoint's banner says "ALL traffic is being captured to a pcap". The same function writes `tcpdump.log`, `tcpdump.pid` and the pcap as root through any link planted at those names.
- **Repro:** with a fake `tcpdump` first on `PATH` that records that it ran:
  ```
  mkdir -p $R/cap; echo $$ > $R/cap/tcpdump.pid
  bash WT/capture-agent-destinations.sh start $R/cap   # "Capture already running with PID <pid>", rc=0, tcpdump never ran
  ```
  (`$$` stands in for pid 1, which only root may signal.)
- **Expected:** a container that has just started has no capture running: `start` removes a pid file it finds, or checks that the pid is a `tcpdump` it started, and refuses a link at any of the three names.
- **Suggested fix:** in `start`, ignore a pid file unless `/proc/<pid>/comm` is `tcpdump`, or have the entrypoint remove `tcpdump.pid` before the call; keep the pid file in a root-only directory under `/run`.

### RT-16: extract-discovery.sh prints a file the agent chose to the host terminal, unrendered
- **Status: FIXED** (2026-11-18, WSL native agent). Both lists are removed before the extract (a link as the link; a directory there stops the script), are read afterwards only if regular files (a link or FIFO a second container swapped in is named in a `NOTE:` and skipped), and every name printed under "Not covered" goes through `sandbox-common.sh: _ac_term()`.
- **Fix:** `extract-discovery.sh`.
- **Tests:** `tests/test-extract-discovery.sh` section 7: a link at `agent-dns.txt` to a file of escape sequences, the extract writing nothing (as through the link in the container), prints none of it and leaves the target alone; a link swapped in after the extract is named and not read; a hostname holding an escape is printed rendered. All three fail against the old script.
- **Severity:** LOW
- **Confidence:** CONFIRMED (with a fake `docker`; that the in-container write through the link fails is from the code: `sort -u > "$dns_out" || true`)
- **Location:** `extract-discovery.sh`: `printf '  %s\n' "${uncovered[@]}"`, fed by `awk … "$dns_out" "$sni_out"`
- **Introduced:** before the window
- **What happens:** the agent leaves `agent-dns.txt` in `.agent-discovery` as a link to an absolute host path that does not exist in the extract container (a file it wrote in the project; host paths are in the container's `/proc/self/mountinfo` and in `HOST_WORKSPACE_DIR`). In the container the redirect through the link fails and `|| true` hides it. On the host the script then reads the link's target and prints each "hostname" under "Not covered by this image": only whitespace is removed and letters lower-cased, so escape sequences (window title, clear screen, OSC 52) reach the terminal, and the lines are offered as names to add to the allowlist. A link to any host file the user can read is printed the same way.
- **Repro:**
  ```
  mkdir -p $R/proj/.agent-discovery; : > $R/proj/.agent-discovery/agent-traffic.pcap
  printf 'evil\033]0;OWNED\007\033[2Jhost.example\n' > $R/proj/payload.txt
  ln -s $R/proj/payload.txt $R/proj/.agent-discovery/agent-dns.txt
  # fake docker: `image` and `run` exit 0; `run … /bin/cat` prints github.com
  HOME=$R/home PATH="$R/bin:$PATH" IMAGE_NAME=x bash WT/extract-discovery.sh $R/proj/.agent-discovery | cat -v
  #   evil^[]0;owned^G^[[2jhost.example
  ```
- **Expected:** the lists are read only if they are regular files the extract just wrote, and every name is rendered for the terminal as the launcher's `_q()` does (LNCH-3).
- **Suggested fix:** remove `agent-dns.txt` and `agent-sni.txt` (links included) before the extract and refuse them afterwards unless `-f` and not `-L`; print only names matching a hostname pattern, or through the same quoting helper the launcher uses.

### RT-17: the tool and Ruby reconciles wait for the group lock with no bound, so one container can hang every later start of the group
- **Status: FIXED** (2026-11-18, WSL native agent). Both reconciles wait with `flock -w` (900 s for the tools, 1800 s for Ruby, a first compile taking minutes; `AI_CONTAINERS_RECONCILE_LOCK_WAIT`, a test knob), then start without the reconcile and say so in a `NOTE:`. A lock path that is a link or no regular file is not opened (a FIFO would block the open itself), with a `NOTE:`. Everything after the lock runs inside `{ … } 9>&-`, which closes fd 9 for the body while bash keeps a close-on-exec copy that holds the lock, so no installer, and nothing one leaves running, inherits it (checked: an exec'd child sees neither). A filesystem with no lock support still runs unlocked, as before (`-E 75` tells it from a held lock).
- **Fix:** `agent-tools-reconcile.sh`, `rvm-reconcile.sh`.
- **Tests:** `tests/test-agent-tools-reconcile.sh`, with util-linux `flock` (skipped where there is none): a lock held by another process is waited for 1 s and the start goes on without installing; a process an installer leaves running does not hold the lock after the reconcile; a FIFO at the lock path does not hold up the start; nor does a lock file that cannot be opened. The old script times out on the first and third and leaves the lock held on the second; without the `9>&-` alone the second fails. `tests/test-rvm-reconcile.sh`: its stub `flock` reports a held lock past the wait, and no Ruby is installed, exit 0; the wait is the knob's number, and 1800 s for anything else; a FIFO or an unopenable file at the lock path starts without installing.
- **Severity:** LOW
- **Confidence:** CONFIRMED
- **Location:** `agent-tools-reconcile.sh`: `flock 9`; `rvm-reconcile.sh`: `flock 9`
- **Introduced:** before the window
- **What happens:** both take an exclusive lock on a file in the group-shared, agent-writable home (`~/.ai-tools/.reconcile.lock`, `~/.rvm/.reconcile.lock`) and, when it is held, wait forever. An agent in one container that runs `flock ~/.ai-tools/.reconcile.lock sleep infinity`, or any process an installer leaves running with fd 9 inherited (the installers are started with it open; `install-agent-skills.sh` closes it with `9>&-`, these two do not), stops every other container of the group at "another container in this group is installing tools — waiting…", before the shell. The entrypoint's `|| true` covers a failure, not a hang. `install-agent-skills.sh: take_lock()` already bounds the same wait at 60 s "so it can never hold up a start".
- **Repro:**
  ```
  mkdir -p $R/home/.ai-tools; ( flock 9; sleep 8 ) 9>$R/home/.ai-tools/.reconcile.lock &
  HOME=$R/home AI_RUNTIME_TOOLS=nosuch timeout 4 bash WT/agent-tools-reconcile.sh; echo $?   # waiting…, 124
  ```
- **Expected:** a bounded wait that is long enough for a real install (a first Ruby compile takes minutes), then a message and a start without the reconcile; children do not inherit the lock.
- **Suggested fix:** `flock -w <limit>` with a `NOTE:` and `exit 0` past it, and run the installers with `9>&-`.


---

## 6. Test harness and CI

### TST-38: `verify-on-host.sh` prints `RESULT: PASSED` and exits 0 for a `PHASES` value that selects no phase
- **Status: FIXED** (2026-11-17, review agent). `verify-on-host.sh` reads the words `PHASES` names, whatever whitespace separates them and never as a glob, rejoins them for `want_phase()`, and records a failure when there is none. `PHASES=0`, the banner alone, is documented in the script and still passes. The review of the fix found that a newline or a tab between phases passed the check and then ran no phase but 0. `tests/test-verify-exit-code.sh`: `PHASES=" "` fails naming why, `PHASES=0` passes, phases separated by a newline or a tab both run (both made to fail), and `[5]` beside a file named 5 is refused as written; seen failing first.
- **Severity:** LOW
- **Confidence:** CONFIRMED
- **Location:** `verify-on-host.sh`: `PHASES="${PHASES:-4 5 6 7}"` and `for _requested_phase in $PHASES; do`
- **Introduced:** before the window
- **What happens:** a `PHASES` that is only whitespace (`PHASES="$UNSET "`, a trailing-space slip) or only `0` passes the unknown-phase loop, because that loop only looks at the words it finds. No `want_phase` matches, nothing records a `phase_fail`, and the script reports success having run no check.
- **Repro:** from WT, `PHASES=" " bash ./verify-on-host.sh; echo $?` prints `RESULT: PASSED — phases [ ]` and `0`. `PHASES="0"` prints `RESULT: PASSED — phases [0]` and `0`.
- **Expected:** AGENTS.md, "Run everything a host can": a `PHASES` value that "silently verifies nothing" is what `tests/test-verify-exit-code.sh` guards. A selection that runs no real phase should fail, as an unknown phase number does.
- **Suggested fix:** after the validation loop, count the requested phases that are in `4 5 6 7`; when the count is zero, `phase_fail` with "PHASES selects no phase". Add the two values to `tests/test-verify-exit-code.sh`.

### TST-39: `update-nvm-version.yml` pastes the upstream release tag into a shell script and a `sed` program, unchecked, in a job with `contents: write`
- **Status: FIXED** (2026-11-17, review agent). `.github/workflows/update-nvm-version.yml`: the fetch step refuses a tag that is not `vX.Y.Z`, and the update step takes both tags through `env:`, checking the shape again. `tests/test-nvm-update-workflow.sh` runs both steps' own scripts with a fake `curl`: a tag holding a command substitution, or an `&` that sed would take for the matched text, is refused, nothing runs and nothing changes; the update step runs with the environment its own `env:` mapping gives, rendered, which must name both tags, and runs once more with the Dockerfile's own version, which must change nothing, so a mapping that swapped or lost either tag fails. Each was seen failing against its mutant (the review of the fix found that the test set the names itself, and that a slash was refused by sed with no check at all).
- **Severity:** LOW
- **Confidence:** CONFIRMED (from the code; not run)
- **Location:** `.github/workflows/update-nvm-version.yml`: `latest="${{ steps.latest.outputs.tag }}"` and `sed -i "s/^ARG NVM_VERSION=.*/ARG NVM_VERSION=${latest}/" Dockerfile`
- **Introduced:** before the window
- **What happens:** `tag` is whatever `tag_name` the GitHub API returns for nvm-sh/nvm's latest release; only empty and `null` are refused. GitHub substitutes `${{ … }}` into the script text before bash parses it, so a tag holding `"` or `$(…)` runs as code on the runner, with a token that can write contents and pull requests. A tag holding `/` or `&` corrupts the `sed` replacement instead. The same value goes into the branch name, the commit message and the PR title. It needs a hostile or mistaken tag upstream, hence LOW.
- **Repro:** the two lines quoted above, with the `Get latest nvm release tag` step, whose only checks are `-z "$tag"` and `== "null"`.
- **Expected:** the tag is data: checked against the shape nvm uses before anything consumes it, and handed to the script through `env:`.
- **Suggested fix:** in the `latest` step refuse a tag that does not match `^v[0-9]+\.[0-9]+\.[0-9]+$`; pass both outputs to the update step as `env:` variables instead of `${{ }}` inside `run:`. Pin the rule in `tests/test-nvm-update-workflow.sh`.

### TST-40: `tests/run-all.sh` runs no test when the checkout's path holds whitespace
- **Status: FIXED** (2026-11-17, review agent). `tests/run-all.sh` keeps the selection by name and runs each test as `"$tests_dir/$name"`. `tests/test-run-all.sh`: two tests under `sp ace/tests/` run, in `RA_ORDER`'s order; seen failing first.
- **Severity:** LOW
- **Confidence:** CONFIRMED
- **Location:** `tests/run-all.sh`: `selected="${selected:+$selected }$t"` and `for t in $selected; do`
- **Introduced:** before the window
- **What happens:** the selected tests are kept as one space-separated string of absolute paths and split again by word. Under a directory such as `~/my projects/ai-containers` every path splits in two, each half is run as a script, and every one exits 127. The run is red, so nothing passes falsely, but the suite, both `verify-on-host.sh` suite runs and every falsify oracle are unusable there, and the output names neither the cause nor the path.
- **Repro:** `mkdir -p "$TMPDIR/sp ace/tests"; cp tests/run-all.sh "$TMPDIR/sp ace/tests/"; printf 'echo "PASS: x"\n' > "$TMPDIR/sp ace/tests/test-a.sh"; bash "$TMPDIR/sp ace/tests/run-all.sh"` prints `── sp`, `FAIL (exit 127)`, `── test-a.sh`, `FAIL (exit 127)`, `2 test(s), 0 passed, 2 failed`.
- **Expected:** the one test runs and passes; the launcher itself goes to great lengths to carry such paths.
- **Suggested fix:** keep the selection as basenames (the tests all live in `$tests_dir`, and `RA_ORDER`, the clocks and the "not run" list already work by basename) and run `"$tests_dir/$name"`; or refuse a `tests_dir` with whitespace in one line that says so.


---

## 7. Documentation vs code

### DOC-14: troubleshooting.md still says Codex cannot update itself and is reinstalled at every start
- **Status: FIXED** (2026-11-17, review agent). docs/troubleshooting.md names Codex with Claude Code and Copilot as never printing it, Gemini as the one the reconcile reinstalls, and what a Codex that prints it means.
- **Severity:** LOW
- **Confidence:** CONFIRMED
- **Location:** `docs/troubleshooting.md`: `**Codex** does hit it, and **Gemini** has no updater at all, which is why the reconcile re-installs either one at container start`
- **Introduced:** text from `2354abc` (before the window); made false by `aba7f0b` (feat(agent-tools): Codex installs standalone and updates itself (GAP-7)), which updated docs/agent-tools.md and AGENTS.md but not this line. The line was edited in the window (the Claude sentence) and the Codex half was left.
- **What happens:** a user whose Codex prints an update error reads that this is expected, that the reconcile reinstalls Codex at each start, and that `npm-agent-tools update -g` is the manual way. At 104fcc8 Codex is a standalone install, install-if-missing (agent-tools-reconcile.sh: `install_codex_standalone()`), and updates with `codex update`; `npm-agent-tools update -g` would at most update a leftover npm copy that `link-agent-tools.sh` no longer links. The same page contradicts docs/agent-tools.md ("Codex CLI | **yes** — standalone installer") and AGENTS.md's table.
- **Repro:** `grep -n 'Codex\*\* does hit it' docs/troubleshooting.md`; `grep -n 'codex)' agent-tools-reconcile.sh` prints `codex)       install_codex_standalone ;;`.
- **Expected:** Codex named with Claude Code and Copilot as never printing this; only Gemini reinstalled by the reconcile; a Codex that prints it is the leftover npm copy (standalone install failed), with the pointer to docs/agent-tools.md.
- **Suggested fix:** rewrite the sentence; "re-installs either one" becomes Gemini only.

### DOC-15: the Unreleased CHANGELOG says `repo.sh gc` does not read the owner label, and 160 lines later that it does
- **Status: FIXED** (2026-11-17, review agent). The Added entry's false sentence is gone.
- **Severity:** LOW
- **Confidence:** CONFIRMED
- **Location:** `CHANGELOG.md`: `` `repo.sh gc` and `repo.sh list --copies` do not read the label yet. `` (Unreleased, Added) against `**\`repo.sh gc\` keeps another home's working copies.**` (Unreleased, Fixed)
- **Introduced:** `37fd86b` wrote the first; `7733768` (fix(repo,project): repo.sh gc keeps another home's working copies) made it false the same day and did not remove it.
- **What happens:** the release notes will publish both. The Added entry is the wrong one: repo.sh: `wc_owner()` is read by `gc` (kept "unless given --all") and by `list --copies`. A reader of the first entry expects `repo.sh gc` to remove every copy, another distro's included.
- **Repro:** `grep -n 'do not read the label yet\|keeps another home' CHANGELOG.md`; `grep -n 'wc_owner' repo.sh`.
- **Expected:** one statement, the true one.
- **Suggested fix:** delete the last sentence of the Added entry (the design spec's copy of it is a dated record and can stay, or take a "since built" note).

### DOC-16: the group-mount table in docs/repos-and-mounts.md leaves out five mounts the launcher makes
- **Status: FIXED** (2026-11-17, review agent). docs/repos-and-mounts.md's table has the five rows, and acli is in the footnote, docs/overview.md and AGENTS.md's list.
- **Severity:** LOW
- **Confidence:** CONFIRMED
- **Location:** `docs/repos-and-mounts.md`: `| Host source (within group root) | Container path | Mode | Component |` and footnote `currently \`dtctl\`, \`dtmgd\``
- **Introduced:** before the window (each mount was added without its row); the table was edited in the window (the `.rvm` row, the closing sentence).
- **What happens:** the table is presented as what a container gets from the group. Missing, though the launcher makes each of them: `<group>/.local/share/claude` and `<group>/.local/state/claude` (`claude-code`; sandbox.sh: `"$group_root/.local/share/claude"` (since changed: the quote also held `"$group_root/.local/state/claude"`, which is now part of the whole `.local/state` mount)), `<group>/.cache/qmd` (`qmd`), `<group>/.cache/ms-playwright` (`playwright`), and `<group>/.config/acli` (tools.d/acli.conf: `config_dir=.config/acli`, which holds acli's credentials). Footnote 2, docs/overview.md ("currently Dynatrace's `dtctl` and `dtmgd`") and AGENTS.md's Conditional-installs section (`tools.d/`-described tools (`dtctl`, `dtmgd`)) also omit acli, which AGENTS.md lists elsewhere. docs/groups.md does name the caches, so the two user pages disagree.
- **Repro:** `grep -n 'share/claude\|cache/qmd\|ms-playwright\|config/acli' docs/repos-and-mounts.md` prints only footnote 3's mention; `grep -n 'cache/qmd\|local/state/claude' sandbox.sh`.
- **Expected:** one row per mount, and acli in the footnote.
- **Suggested fix:** add the five rows; say "currently `dtctl`, `dtmgd`, `acli`".

### DOC-17: two counts in AGENTS.md no longer match the code
- **Status: FIXED** (2026-11-17, review agent). AGENTS.md drops the counts of the scripts that source bash-floor.sh, and names the five that source version.sh.
- **Severity:** LOW
- **Confidence:** CONFIRMED
- **Location:** `AGENTS.md`: `nine other entry points that don't need the rest of \`sandbox-common.sh\` source it directly` (and "the same reasoning that has nine entry points sourcing `bash-floor.sh` directly"); `AGENTS.md`: `` `version.sh` is sourced by `sandbox.sh`, `project-init.sh` and `sync-to-projects.sh` **directly** ``
- **Introduced:** in the window for the growth (`multiline-env.sh`, `project.sh`); the sentences predate it.
- **What happens:** twelve scripts besides sandbox-common.sh source bash-floor.sh (ai-containers-report, project-init, release-title, bump-sandbox-version, changelog-coverage, verify-on-host, capture-on-host, changelog-section, check-sandbox-version, migrate-runme, multiline-env, sync-to-projects). version.sh is sourced by five: the three named, `ai-containers-report.sh` (which AGENTS.md says elsewhere) and `project.sh`. Unchecked prose: test-code-references.sh reads only backticked snippets.
- **Repro:** `grep -lE '^\s*(source|\.) .*bash-floor\.sh' *.sh`; `grep -lE '^\s*(source|\.) .*version\.sh"?$' *.sh`.
- **Expected:** no number, or the right one.
- **Suggested fix:** drop the counts ("the entry points that don't need the rest…"), and add project.sh and the report to the version.sh sentence.


---

## 8. What each reviewer covered

Each reviewer's own account of what it read, what it ran, what it checked and found sound, and what it could not cover. A "suspicion not filed" here is a lead, not a finding.

### GIT

Files read: `sandbox.sh` (the git half of `launcher_ro_overlay()` up to the include walk, `git_dirs_in()` and the `_gdi_*` helpers, `_is_git_dir()`, `_git_dir_nocd()`, `_cd_*`, `_git_cd_check()`, `_gd_resolve()`, `_git_index_read()`, the bounded reads, `_path_parts()`, `_gdi_blocked()`, `_gdi_follow()`, `_git_usable()`, `_git_kv()`, `_git_prog()`, `_git_exec_keys()`, `_git_file_config()`, `_git_walk_keys()`, the reports, `_git_runs()`, `_git_after_session()`, `_ro_fifo_search()`, `_fs_*`, `_ro_files_snapshot()`, `_ro_files_restore()`), `tests/lib-git-internals-ro.sh`, AGENTS.md's "git internals" bullet, and the bugs review for the IDs named below.

What I could not cover, and why: the hooks half of the post-pass (`_git_push_hooks()`, the `core.hooksPath` and hook-link judging after the include walk) and `_walk_exposed()` were only skimmed; the case-folding code (`_ci_*`, `_disk_spell()`, `_win_*`) and `_ro_files_snapshot()`/`_ro_files_restore()` were read but not run (they need macOS, Colima or drvfs). The seven `tests/test-git-internals-ro-*.sh` files were not read for assertions that cannot fail. Every repro below ran through `tests/lib-git-internals-ro.sh` (fake `docker`, `HOME` and `TMPDIR` in the area directory), git 2.x on Linux.

#### Checked and found sound (no finding)

- `set -e`/`pipefail`: the `A && B` lines in loops and function tails in scope, `_rd_run()`/`_rd_fail()` (`local -; set +e`), `_git_ptr_read()` and `_cd_ours()` under process substitution; launches with repository names holding a newline, tab, CR, glob characters, a leading `-`, `:`, quotes, a backslash and bytes that are not UTF-8, with linked worktrees among them, under `LC_ALL=C` and `C.UTF-8`: rc 0, no shell error, each reported once in `git-reported.conf`.
- `commondir`, `.git` file and `gitdir` reads against git's own reading (trailing CR/LF, NUL, empty file, unreadable file): each mismatch fails closed.
- A bare repository made of the mount root itself with the protected `.git`'s `HEAD` moved aside: named by `_git_after_session()`, then protected and named by the next launch.
- An `include.path` written `~user/…`: judged as a relative path, which still warns for a protected repository (the path under `.git` is one the agent could make); not filed.
- `_git_exec_keys()`'s key list against git's own keys that run programs: complete as far as I could tell (the lfs keys aside).

### LNCH

Files read: `sandbox.sh` (the start of the file to the end of the launcher half of
`launcher_ro_overlay()`; the launcher-link pass, the case/Windows refusal and the end of
`launcher_ro_overlay()`; `_walk_exposed()` to `launcher_dirs_in()`; `_cd_phys()` to
`_lex_link_dir()`; `seed_workcopy_volume()` to the end of the file), `sandbox-common.sh`
(`resolve_path()`, `_bind_mount_arg()`, `_mount_representable()`, `_utf8_valid()`,
`docker_bind()`, `_copy_dereferenced()`), `entrypoint.sh` (`stash_app_env()`,
`verify_launcher_mounts()`, `refuse_root_identity()`), the head of
`tests/test-launcher-dir-ro.sh` and `tests/test-host-binds.sh`.

Reproduced hermetically (a copy of the launcher under a private `HOME`, a fake `docker`
first on `PATH`, as `tests/test-launcher-dir-ro.sh` does). The repro trees are deleted.

What I could not cover, and why:
- Nothing was run on macOS, on Colima or on a real drvfs mount. LNCH-30 was shown with
  `_win_fs()` overridden for one directory; LNCH-32 with a fake `colima` that runs the
  VM's program locally under GNU xargs 4.10.
- The git-internals half of `launcher_ro_overlay()`, `_fs_*`, `_ro_fifo_search()` and
  `git_dirs_in()` were out of scope and read only where the launcher half calls them.
- `_agent_bits_writable()`'s ACL branch (`getfacl`, uutils `ls`) and the `_ci_*` /
  `_ds_readdir()` spelling code were read, not exercised: no case-insensitive filesystem here.
- The test files `tests/test-env-file.sh`, `tests/test-docs-path.sh`, `tests/test-repos-path.sh` and
  `tests/test-launcher-verify.sh` were not read in full; I checked only that none covers the
  findings below.

Checked and found sound (no finding): `container_env_filter()` against the entrypoint's
`stash_app_env()` (reserved names, launcher `-e` names, bare names, `AI_CONTAINER_ENV_KEYS`
always passed with `-e` when any line passes); `_bind_mount_arg()` / `_bind_read()` round
trip for names holding `:`, `,`, `"`, spaces and newlines; `_term()` in `C` and `C.UTF-8`;
LNCH-26's judgement for trailing slashes, `//`, `./`, relative paths, `..` steps and
links; LNCH-27's held-parent read for the same spellings and for a launch through a link;
launcher names holding `]`, `*`, `@`, `"`, a newline, a leading `-` (no crash, no
expansion); `set -e` in the `&&` lists of `run_container()`; `refuse_root_identity()`.


### PRJ

Files read: `project.sh` (whole), `project-files.sh` (whole), `sync-to-projects.sh`, `project-init.sh`, `multiline-env.sh`, `migrate-runme.sh`, `ai-containers-report.sh`, `group.sh`, `shared-files.sh`, `launcher-templates/4.tmpl`; in `sandbox-common.sh`: `load_env_defaults()`, the `env_key_*` lists, `ai_containers_project_id()`, `ai_containers_owner_id()`, the volume-label table and `_ac_term()`; in `repo.sh` / `repo-git-reset.sh` only what `prj_copy_risk()` calls (`git_helper_run()`, `cmd_inspect`). Specs: the AGENTS.md sections named in the task, `docs/multiple-projects.md` (the project.sh part), the design `docs/superpowers/specs/2026-11-14-project-tool-design.md`.

Reproductions used the scaffold of `tests/test-project-tool.sh` (its lines from `unset VAULT_PATH` to `P="$ENG/project.sh"`: an engine copy, a HOME and the fake `docker` in a temp dir) plus its `mkproj`/`mkbase`/`mkwc`/`wcdata` helpers; "harness" below means that. `tests/test-project-tool.sh` itself passes here (316 PASS, 65 s).

What I could not cover, and why: `docs/groups.md` and the plan `2026-11-14-project-tool.md` were not read line by line; the tests other than `tests/test-project-tool.sh` were not audited for assertions that cannot fail (time); nothing was run on macOS or against a real daemon, so `_proj_fd_is()`'s fdescfs branch, BSD `mv`, and what `docker inspect` reports for a bind mount's source on Docker Desktop are unverified (see PRJ-17).


### REPO

Files read: `repo.sh`, `repo-git-reset.sh`, `sandbox-common.sh` (all of it; the project-id helpers only read, not reviewed), `build.sh`, `version.sh`, `Dockerfile.seed`, `install-node-lts.sh`, `tools-lib.sh`, `host-preflight.sh`, `bash-floor.sh`, the launcher template `launcher-templates/4.tmpl`; the diffs since `bec1c57` of `Dockerfile`, `install-tools.sh`, `allowlist-cidrs.d/`, `allowlist-domains.d/`; `docs/repos-and-mounts.md`; the AGENTS.md sections named in the task; the three review logs for every finding below.

What I could not cover, and why:
- `Dockerfile` and `install-tools.sh` outside their diffs since `bec1c57` (time; no build may be run).
- The addresses in `allowlist-cidrs.d/base.txt` and `github-copilot.txt` were checked for syntax and duplicates only, not against `api.github.com/meta`.
- Nothing was run in the seed image (Alpine, musl, git 2.4x): every repro ran `repo-git-reset.sh` directly with the host's git 2.53, as `tests/test-repo-git-reset.sh` does, and `repo.sh` against a fake `docker`.
- macOS and Colima paths of `sandbox-common.sh` (`resolve_path`, `_utf8_valid`) were read, not run.
- The tests named in the task were read for what they cover, not mutated.

Every repro below ran under `TMPDIR=<review-tmp>/REPO`, `HOME=<that>/home`, `GIT_CONFIG_GLOBAL` an empty file and `GIT_CONFIG_SYSTEM=/dev/null`; `$H` is the review worktree's `repo-git-reset.sh`, `$T` the temp dir. All of it is removed.


### RT

Files read: `entrypoint.sh`, `agent-tools-reconcile.sh`, `link-agent-tools.sh`, `link-default-ruby.sh`, `install-agent-skills.sh`, `rvm-reconcile.sh`, `start-services.sh`, `services.d/{postgres,mysql,mariadb,mongo,redis}.sh`, `refresh-ipset-allowlist.sh`, `capture-blocked-traffic.sh`, `capture-agent-destinations.sh`, `extract-discovery.sh`, the Dockerfile lines that copy and configure them (the `ENV PATH` lines, `/etc/profile.d/ai-tools.sh`, the `COPY allowlist-*.txt /tmp/` block), `docs/security.md`'s security model, and the RT/SVC entries of the bugs review.

What I could not cover, and why:
- `link-node-globals.sh` (build time only) and `tools-lib.sh` were not read line by line.
- Nothing here ran with a real `tshark`, `tcpdump`, `psql`, `mysqld` or root: all repros use fakes, as the suite does. Where a finding depends on what the real program does on the wire, the entry says so.
- The service adapters were read for trust-boundary and `set -e` problems only; their SQL was not exercised. One suspicion not filed for lack of a PostgreSQL to measure with: `pg_ctl -w` (services.d/postgres.sh: `svc_start()`) runs with the app's `PG*` variables, unlike `_pg_sql()`, and a `PGHOSTADDR` or `PGSERVICE` in `container.env` may send its readiness ping elsewhere.

All five bugs are in code the window did not change.


### TST

Files read: `tests/run-all.sh` (whole); `tests/falsify/run.sh` (the verdict
predicates, `falsify_run_oracle()`, `falsify_verdict()`, `fr_run_mutant()`,
`fr_run_control()`, `fr_run_baseline()`, `fr_harvest()`, `fr_load_targets()`,
`fr_apply_deep()`, `fr_cover_target()`, `falsify_main()`);
`tests/falsify/check-ledger.sh` (whole), `deep.conf`;
`tests/test-layer-containment.sh`, `tests/layer-checks.conf`,
`tests/lib-layer-checks.sh` (`wf_it_selections()` only);
`tests/bash-dialect-lint.sh`, `tests/test-code-references.sh`;
`verify-on-host.sh` (whole); every `.github/workflows/*.yml`;
`tests/integration/run.sh` (variants, capabilities, selection), the diff of
`tests/integration/lib.sh`, cases 250, 460, 640, 650, 710;
`tests/lib-git-internals-ro.sh`; samples of `tests/test-git-internals-ro-*.sh`,
`tests/test-launcher-dir-ro.sh`, `tests/test-project-tool.sh`,
`tests/test-repo-git-reset.sh`.

Checks run:
- All 87 patches under `tests/integration/mutations/` pass `git apply --check`.
- `tests/falsify/check-ledger.sh --lint` is clean (88 entries).
- Every packages case has an `image:` that one of nightly's four variant runs names, so no case falls between `--exclude packages` and the `--variant` jobs.
- A script over the sampled test files found one `pass` with no `fail` beside it (`skip_root()`, deliberate).
- An instrumented copy of `tests/test-git-internals-ro-scan.sh` ran about two thirds of the file (to its check G214) before I stopped it. Every launch that exited non-zero in that part was one whose check expects a refusal.
- Check G72 was seen failing under a planted mutant (the launch budget counting empty include entries).

What I could not cover, and why:
- `tests/falsify/generate.sh`, `tests/falsify/derive-targets.sh`, the watchdog and CPU-budget code of `tests/falsify/run.sh`, and most of `tests/lib-layer-checks.sh`: about 5,000 lines, read only where a verdict or selection depends on them.
- `tests/portability.sh`, `tests/integration/minimal-conf.sh`, `tests/integration/docker-shim.sh`, `tests/integration/mutate.sh`: not read.
- The other five git-internals test files, `tests/test-launcher-dir-ro.sh`, `tests/test-project-tool.sh` and `tests/test-repo-git-reset.sh` were sampled by script and by reading about 40 checks, not run. The casefold file needs a case-insensitive `TMPDIR`.
- Nothing that needs a docker daemon, macOS or GitHub itself was run.


### DOC

Files read: the diff `bec1c57..104fcc8` of README.md, docs/*.md, docs/components/*.md and sandbox.conf (every added line); AGENTS.md (whole, as given); CHANGELOG.md Unreleased (Added, Changed, Removed in full; the headlines of Fixed and Security); docs/troubleshooting.md, docs/groups.md, docs/security.md items 6 to 8, docs/repos-and-mounts.md's mount table; docs/superpowers/specs/2026-11-13-agent-git-directory-design.md (first half; status ON HOLD, "nothing here is built"), specs/2026-11-14-project-tool-design.md (whole), plans/2026-11-14-project-tool.md (task list), to-test.md (whole), the diffs of the falsify backlog and the auto-update regression spec; the feature-gaps review's entry list. Code checked against: sandbox.sh, sandbox-common.sh, repo.sh, project.sh, build.sh, Dockerfile (npm layer), agent-tools-reconcile.sh, multiline-env.sh, verify-on-host.sh, tests/integration/run.sh, tests/falsify/run.sh and targets.conf, .github/workflows/hermetic-checks.yml, allowlist fragments.

Checked and found in step with the code: every `./<script>.sh` command and flag the user docs print (repo.sh, group.sh, project.sh, multiline-env.sh, run.sh, falsify run.sh); the env-var table of docs/configuration.md against AGENTS.md's (names and defaults, by script) and the defaults against the code; the portable / machine-only key lists; the `npm=` key (build.sh, Dockerfile); the bootstrap prompt and group-name rule; `repo.sh reset`'s summary strings; every `tests/…` path and integration case the docs name (all exist); the falsify shards against the workflow; launcher template number (4); `PHASES` default and `VALID_PHASES`; Codex/Claude allowlist hosts. `tests/test-code-references.sh` and `tests/test-docs.sh` pass at 104fcc8 (run alone, TMPDIR and HOME in my area dir).

What I could not cover, and why: the ~900 lines of CHANGELOG Fixed/Security were checked by headline only; AGENTS.md's git-internals paragraph (the G-numbered claims) was not checked claim by claim against sandbox.sh, which belongs to the launcher reviewers and would take the whole budget; docs/testing.md's diff was checked only for the falsify shards; project.sh's refusal list in docs/multiple-projects.md was matched to function names, not exercised.

No TODO, FIXME, "follow-up" or "deferred" marker added to code since bec1c57 promises unbuilt work, other than the DEFERRED falsify rows (GAP-28). to-test.md has one open box (the nvm bump PR body, TST-8), which waits on the next automated PR and is stated.


---

## 9. Found while fixing this review's findings

### TST-41: `tests/test-report.sh` fails wherever `TMPDIR` lies under `HOME`
- **Status: FIXED** (2026-11-17, review agent). The check accepts a path cell starting with `/` or `~`.
- **Severity:** LOW (test only)
- **Confidence:** CONFIRMED
- **Location:** `tests/test-report.sh`: the `--markdown backticks the path cell only` check
- **Introduced:** before the window
- **What happens:** the check wants the markdown path cell to start with `` `/ ``, but the report shortens a path under `$HOME` to `~/…` (`ai-containers-report.sh`: `display_path()`). With `TMPDIR` under `HOME` (Claude Code's own scratch directories are; so is any `TMPDIR=~/tmp`), the check fails at `HEAD`, and passes with `TMPDIR=/tmp`. Found running the file for PRJ-15.
- **Repro:** `TMPDIR="$HOME/some-dir" bash tests/test-report.sh` → `FAIL: --markdown backticks the path cell only`.
- **Expected:** the suite passes wherever `TMPDIR` is.

### PLAT-12: with uutils' `stat`, a git directory's recorded identity has its birth time in whole seconds
- **Status: ACCEPTED AS A LIMIT** (2026-11-18, the user's choice). The comment at `_git_ident()` says so; nothing else is changed. Reading the birth time with `gnustat` there was the alternative, not taken: it changes what the record holds.
- **Severity:** LOW
- **Confidence:** CONFIRMED (measured on Ubuntu 26.04 under WSL2, uutils coreutils 0.10.0)
- **Location:** `sandbox.sh`: `_git_ident()`
- **Introduced:** before the window (the distribution's change of `stat`, not a commit here)
- **What happens:** the identity a launch records for a git directory is `stat -c '%d %i %.9W'`: device, inode and birth time, the last to the nanosecond so that a directory removed and made again on a reused inode is another one. uutils' `stat` prints no fraction for `%.9W` (`1792966024`, where `gnustat` prints `1792966024.956043086`), so there the identity is to the second, and a git directory made again within the second it was first made in has the identity the record holds: it is not reported again, and its `al:`, `wt:` and `hooks:` lines stand for it.
- **Reach:** both directories must be made within one second, so a scripted sequence or a test (G93 failed so at the floor before the nanoseconds), not a session against a repository made earlier.
- **Repro:** `stat -c '%.9W' .` and `gnustat -c '%.9W' .` on a host whose `stat` is uutils'.
- **Expected:** the nanoseconds wherever a `stat` on the host gives them.
- **Suggested approach:** where `stat` prints no fraction and `gnustat` does, use `gnustat`, as `_timeout_prefix()` takes `gnutimeout`. The record's lines written before then hold whole seconds: a recorded birth time with no fraction has to be compared to the second, or every repository is reported once more and the scan loses the lines it finds a protected directory by (GIT-105).

## 10. Found after this review

### TST-42: `tests/test-repo-git-reset.sh` fails wherever `TMPDIR` is longer than 105 characters
- **Status: FIXED** (2026-11-26, Linux agent). The check runs the helper in `$TMP` with the relative URL `does-not-exist.git`, so git's error is as long wherever `TMPDIR` is.
- **Severity:** LOW (test only)
- **Confidence:** CONFIRMED
- **Location:** `tests/test-repo-git-reset.sh`: the `an unreachable remote's STALE reason is git's error, not a grafts hint` check
- **Introduced:** before the window
- **What happens:** the check gave the helper `AI_REPO_URL="$TMP/does-not-exist.git"` and wants the STALE record to name `does-not-exist.git`. The helper keeps the first 200 characters of git's error (`repo-git-reset.sh: cut -c1-200`). Under `tests/run-all.sh`, `fatal: repository '`, the temp directories below `TMPDIR` and the name take 95 of them, so with a `TMPDIR` of 106 characters or more the name is cut off and the check fails (measured: it passes at 100 and fails at 106). Claude Code's scratch directories are about that long before any name of their own (104 here). Found running the suite three ways for the /var/tmp follow-ups (#397): it failed only in the arm whose `TMPDIR` is a link inside the scratch directory, and failed the same way at `main`.
- **Repro:** `TMPDIR=<a directory whose path is 106 characters> ./tests/run-all.sh repo-git-reset.sh` → `FAIL: STALE reason (out: STALE|fatal: repository '…`.
- **Expected:** the suite passes wherever `TMPDIR` is.
- **Also found:** the check's other half, that no grafts hint comes before git's error, guards nothing on the gits measured. A clone that fails prints no hint with `GIT_GRAFT_FILE=/dev/null`, the damage it was written for, and neither does a fetch from a missing remote (git 2.34.1, 2.43.0 and 2.56.1): git prints it only once it reads commits. With git 2.56.1 the whole file passes with that damage. What the check still catches is a STALE reason that is not git's error: with `CLONE_ERR` left empty, the helper's own default, it fails under a short and a long `TMPDIR`. It is kept as it is.
- **The product's cut:** `repo.sh` shows the same 200 characters (`STALE: its recorded remote could not be cloned (…)`), so a recorded URL of more than about 150 characters loses the end of git's error, which says why. A remote's URL is rarely that long, and this is not changed.

### TST-43: CI's falsify jobs `repo-git-reset` and `rest` run up to their 90-minute limit on a slow runner
- **Status: FIXED** (2026-11-27, Linux agent). Split as the workflow's comment says, the user's choice: `repo-git-reset` runs as two slices (`repo-git-reset-1`, `repo-git-reset-2`), as `project.sh` does, and `rest` as two (`rest-1`, `rest-2`), each of its targets dealt on its own; `tests/test-falsify-shards.sh` checks that every slice runs once. A slice repeats its targets' baselines and controls, so one of `rest` is estimated to cost about 60% of the whole run (from their share, until sliced runs are timed), and a third would buy little: the next split of it moves its costly targets out, or selects oracles. No runner change: a slice of a target with fewer distinct identities than slices is still refused, naming the target, and `rest`'s smallest has 3. The first version's new check of `--list-targets` (`tests/test-falsify-run.sh`, case 12b'') compared a list sorted in the test's locale with one written in C order, and failed under the `en_US.UTF-8` CI runs the suite in, which orders the two fixture names the other way (main's CI, the same day): it sorts with `LC_ALL=C` now.
- **Severity:** LOW (CI only: a cancelled job fails the run, and a rerun usually passes)
- **Confidence:** CONFIRMED
- **Location:** `.github/workflows/hermetic-checks.yml`: `timeout-minutes: 90`, the falsify job's limit, and the matrix of its jobs
- **Introduced:** before the window; the jobs have grown with the corpus since the 2026-10-30 split
- **What happens:** GitHub's runners are not all as fast: the same job, with the same verdicts, takes about twice as long on some. In the last 12 runs of `tests.yml` (2026-11-20 to 2026-11-27), `repo-git-reset` took 42 to 44 minutes on a fast runner and 81 to 86 on a slow one, and `rest` took 60 to 87. Each was cancelled at the limit once: `rest` on main (run 45814437874, 2026-11-26 11:52 UTC) and `repo-git-reset` on #397's branch (run 45865922225, 17:13 the same day). A cancelled job fails the run, and the PR's checks with it.
- **Repro:** the job times of those runs (`gh run view <id> --json jobs`).
- **Expected:** every falsify job ends well inside its limit on a slow runner.
- **Suggested approach:** the workflow's rule: "If one shard nears the cap, split again by the same rule rather than raising this." `repo-git-reset.sh` is one target of 394 mutants (312 distinct identities) and slices as `project.sh` does (`run.sh --slice K/N`). `rest` is 37 targets of seconds to 8 minutes each, most under 2, and a slice of it is refused when any of them has fewer distinct identities than slices (`tests/falsify/run.sh`: `has fewer distinct identities than`): a split of it either lets such a slice of a many-target run pass over that target, or splits by some other rule that still covers every target exactly once.

### TST-44: `tests/test-agent-tools-reconcile.sh` skips its lock cases while any other process holds a lock on `/dev/null`
- **Status: FIXED** (2026-11-27, Linux agent). The test asks whether `flock` works on a temporary file of its own.
- **Severity:** LOW (test only)
- **Confidence:** CONFIRMED
- **Location:** `tests/test-agent-tools-reconcile.sh`: the probe before the RT-17 lock cases
- **Introduced:** with RT-17's fix (2026-11-18)
- **What happens:** the test ran its RT-17 cases (a held lock is waited for within the bound, a process an installer leaves running does not keep the lock, a FIFO or a lock file that cannot be opened does not hold up a start) only when `flock -E 75 -n /dev/null true` succeeded, to skip them where the host has no util-linux `flock`. That takes a real lock on `/dev/null`, which every process shares: while another holds one, the probe fails and the test prints `SKIP: RT-17 lock cases need util-linux flock`. CI's falsify job runs this test in four workers at once, one mutant each, so two probes can meet. When one did, on main's CI for `4bbdfab` (#398's merge), the `logic-flip` of `agent-tools-reconcile.sh`'s `[[ "$lock_wait" =~ ^[0-9]{1,5}$ ]] || lock_wait=900`, which only the held-lock case kills, survived, and `check-ledger.sh --strict` failed the `rest` job (79 killed and 13 survived where the two runs before had 80 and 12).
- **Repro:** `flock /dev/null sleep 120 &`, then `bash tests/test-agent-tools-reconcile.sh`: `SKIP: RT-17 lock cases need util-linux flock`, `0 failure(s)`; with the `||` made `&&`, still `0 failure(s)`. With the fix, the same runs print the held-lock case's `PASS:`, and with the mutant `FAIL: a held lock: rc=124 after 20s`.
- **Expected:** the cases run wherever `flock` works, whatever else on the host holds a lock.

### TST-45: `tests/run-all.sh` leaves its whole scratch directory in `TMPDIR` when a test leaves a directory it may not write or search
- **Status: FIXED** (2026-12-02, Linux agent). Before removing the scratch directory, the EXIT trap makes each directory in it that lacks `u+rwx` writable and searchable (`find … -type d ! -perm -700 -exec chmod u+rwx`). Directories only, following no link, so a directory a test linked to and a file it hard-linked in keep their modes (a first version ran `chmod -R`, which changed a hard-linked file; review of the fix). Section 13 of `tests/test-run-all.sh` checks that the directory goes and that neither of those changes.
- **Severity:** LOW (test only)
- **Confidence:** CONFIRMED
- **Location:** tests/run-all.sh: `rm -rf "$RA_TMPROOT"`, the EXIT trap
- **Introduced:** before the window
- **What happens:** `tests/run-all.sh` gives each test a `TMPDIR` inside one scratch directory and removes that directory with `rm -rf` when it exits. `rm -rf` cannot empty a directory it may not write or search, so a test that leaves one, because its own cleanup failed or it was killed before that ran, leaves the whole scratch directory. In GAP-2's full falsify runs of `sandbox-common.sh`, the `||` mutant of sandbox-common.sh: `[[ ! -e "$project_id_key_file" && ! -L "$project_id_key_file" ]]` makes the key's temporary files inside the directory that `tests/test-image-retag.sh` puts at the key's name. The test's own cleanup, a `chmod 644` of the key before its `rm -rf`, then takes that directory's search bit, and every such run left a scratch directory under `/tmp` holding `project-id.key` with two `.project-id.key.*` files in it.
- **Repro:** at `5615897`, apply that mutant and run `TMPDIR=<an empty directory> tests/run-all.sh test-image-retag.sh` as a non-root user (root removes it anyway): `rm: cannot remove '…/project-id.key/.project-id.key.…': Permission denied`, and the directory still holds `run-all-tmp.*/test-image-retag.sh/…/project-id.key`. With the fix nothing is left.
- **Expected:** the scratch directory goes whatever a test leaves in it, and nothing outside it changes.
- **Not changed:** that `chmod 644` still leaks the directory when `tests/test-image-retag.sh` runs on its own under that mutant. `tests/falsify/run.sh` removes an oracle's scratch with a plain `rm -rf` too (the oracle's `TMPDIR`, and `fr_cleanup`), which leaves such a tree when the oracle is killed before `tests/run-all.sh`'s trap runs. Both fixed since: TST-50 and TST-49.

### TST-46: `tests/test-provenance.sh`'s no-digest-tool checks fail at random where SIGPIPE is ignored
- **Status: FIXED** (2026-12-02, Linux agent). The two checks drop bash's `printf: write error: Broken pipe` line from what they read (`no_epipe()`), and still want rc 1 with no digest and no id. The user's choice, over changing the product.
- **Severity:** LOW (test only; it failed main's CI)
- **Confidence:** CONFIRMED
- **Location:** tests/test-provenance.sh: `check "with no digest tool there is no owner id"`, and its `digest_with()`, which the "with neither, there is no digest, and it fails" check reads
- **Introduced:** 2026-11-30, with those checks (GAP-2's survivor tests, #408). They failed once `sandbox-common.sh` became a falsify target (#413), which runs this test in four workers at once.
- **What happens:** with no digest tool, sandbox-common.sh: `ai_containers_sha256()` returns 1 without reading its input, and the `printf` that feeds it (in sandbox-common.sh: `ai_containers_owner_id()`, and the test's own `printf 'x'`) writes into a pipe whose reader may already be gone. Where SIGPIPE is ignored, as on GitHub's runners, that write fails with EPIPE and bash prints `<file>: line <n>: printf: write error: Broken pipe` on stderr, which the checks read through `2>&1`. Under load the reader is sometimes gone first. On main's CI for `5615897` (#413's merge) this failed common-3's control run (`CONTROL FAILED — the PRISTINE oracle went red under this run's own load`) and, in common-7, "killed" the EQUIVALENT ledger entry `sandbox-common.sh:return-flip:dc834ecb3784c77e14d7be55fb84b52bcfb07451`, which `tests/falsify/check-ledger.sh` then called an obsolete amnesty.
- **Repro:** in a bash with `trap '' PIPE`, under CPU load (six busy loops here), source sandbox-common.sh and evaluate each check's expression 1,500 times: 3 of the owner-id check's results and 2 of the "with neither" check's were not ` rc=1`, the sample being `…/sandbox-common.sh: line <n>: printf: write error: Broken pipe` then ` rc=1`. With the filter, 0 of each. With SIGPIPE at its default, the writer dies silently, so no local run had shown it.
- **Expected:** the checks pass wherever the suite runs.
- **Not changed:** the product prints that line too, on a host with neither `sha256sum` nor `shasum` where SIGPIPE is ignored; none is known.

### TST-47: `tests/test-provenance.sh`'s executed-build.sh check runs the host's real `docker build` under a 20-second bound
- **Status: FIXED** (2026-12-02, Linux agent). The check puts a `docker` of its own first on `PATH`, which answers at once, and its bound is 60 s. Seen red with a `docker` that takes 25 s first on `PATH` (`rc=124`, as on CI) and green with the stub; with build.sh's sourced-guard made to exit 0 silently, the check still fails (`rc=0`).
- **Severity:** LOW (test only; it failed main's CI)
- **Confidence:** CONFIRMED
- **Location:** tests/test-provenance.sh: `./build.sh --definitely-not-a-flag`
- **Introduced:** 2026-09-01, with the check. It failed once `sandbox-common.sh` became a falsify target (#413), which runs this test in four workers at once.
- **What happens:** the check runs the engine's own `./build.sh --definitely-not-a-flag` and wants it to fail with output within 20 s, which a sourced-guard that returns silently does not. build.sh generates the allowlists and then runs `docker build`, which rejects the tag: about 1 s here. In a hermetic test that is the host's real docker, and on a CI runner four falsify workers run it at once. In common-2 on main's CI for `5615897` (#413's merge), the baseline run of the whole oracle set on the unchanged tree went red on this check with `rc=124`, so the job skipped `sandbox-common.sh` and failed.
- **Repro:** a `docker` that sleeps 25 s, first on `PATH`, then `bash tests/test-provenance.sh`: `FAIL:   … while an EXECUTED build.sh still runs — it returned silently, so the guard fires for execution too (rc=124)`.
- **Expected:** the bound times build.sh alone, whatever the host's docker does.

### TST-48: `tests/test-provenance.sh`'s executed-build.sh check passes a sourced-guard of a bare `return 0`, and never reports one that recurses
- **Status: FIXED** (2026-12-02, Linux agent). The check now wants the stub docker's own line in build.sh's output, so build.sh must reach `docker build`, and it runs build.sh in a process group of its own, killed whole at the 60 s bound, with its output in a file (`prov_exec_bounded()`). It runs a copy of what build.sh reads (the engine's readable top-level files, but this machine's own `sandbox.env`, `sandbox.local.env` and `container.env`, and its `*.d` and `migrations` directories, links copied as what they lead to, the copy made writable), in an environment of its own, so an exported `AI_CONTAINER_GROUP=host` does not stop it before `docker build` either: build.sh writes the allowlists into its own directory before `docker build`, and `verify-on-host.sh`'s Phase 5 runs the suite on a read-only checkout, where a first version of this fix stopped there (review of the fix; the old check had passed on that exit, as on any). The test's EXIT trap kills that group, and the sourced check's, so a `tests/run-all.sh` clock that stops the test mid-check leaves no build.sh running. Seen red: with the guard a bare `return 0` (`rc=2`) and with it exiting 0 silently (`rc=0`), the check fails; before, the first passed. With the guard removed, build.sh recurses: the new form returns 124 after 61 s and leaves no process, where the old one had not returned after 130 s and left 617 processes running.
- **Severity:** LOW (test only)
- **Confidence:** CONFIRMED
- **Location:** tests/test-provenance.sh: `./build.sh --definitely-not-a-flag`
- **Introduced:** 2026-09-01, with the check
- **What happens:** the check took any exit status but 0 and 124 that printed something to mean "an executed build.sh still runs". A sourced-guard reduced to a bare `return 0` gives that: executed, build.sh stops on it with bash's "can only return from a function or sourced script" error and status 2, so every `./build.sh` fails before any build, while both guard checks pass and the whole file reports `0 failure(s)`. And it ran build.sh under `p_timeout` with its output captured by `$( )`: with a guard that recursed, `p_timeout` signalled at the bound the one process it had started, and the rest of the tree, still forking, kept the capture open, so the check never reported.
- **Repro:** in build.sh, replace the guard line `(return 0 2>/dev/null) && return 0` with `return 0`, then `bash tests/test-provenance.sh`: both guard checks print `PASS:`.
- **Expected:** the check fails for any guard that stops an executed build.sh before `docker build`, and reports within its bound.
- **Not changed:** with the guard removed altogether, the config digest check earlier in the file recurses first (`ai_containers_config_digest()` sources build.sh, with no bound), and the test hangs there. `tests/run-all.sh` stops it only when given a clock, as the falsify tier gives one; otherwise CI's job limit does.

### TST-49: `tests/falsify/run.sh` cannot remove a directory an oracle left unwritable: it stays in `TMPDIR`, and a worker's tree cannot be seeded again
- **Status: FIXED** (2026-12-02, Linux agent). tests/falsify/run.sh: `fr_rm_tree()` makes each directory under the path that lacks `u+rwx` writable and searchable, then removes it, as `tests/run-all.sh`'s EXIT trap does since TST-45: directories only, following no link. It removes the oracle's `TMPDIR`, the run's scratch at the end (`fr_cleanup`), a worker's tree before it is seeded again (`fr_seed_slot`) and a coverage job's tree once its oracle has run (`_fr_cover_job`). `tests/test-falsify-run.sh` plants at each of the four a 0555 directory and a 000 one, each holding a file. All four checks failed before the fix and pass with it, and each one, its own removal made a plain `rm -rf` again, fails alone. The worker and coverage trees are in by the user's choice: they were found while fixing the first two.
- **Severity:** LOW (test tooling only)
- **Confidence:** CONFIRMED
- **Location:** tests/falsify/run.sh: `fr_rm_tree()`, and its four callers
- **Introduced:** before the window (2026-09-02 for the oracle's `TMPDIR`, `70a5277`)
- **What happens:** the runner removed those four with a plain `rm -rf`, which cannot empty a directory it may not write or search. A mutant can make a test leave one (TST-45's `||` in `_ac_project_key`). `tests/run-all.sh`'s EXIT trap now opens such directories before it removes its root, but the watchdog ends an oracle with `kill -KILL`, which no trap survives, so what the oracle left was this runner's to remove, and stayed: in the oracle's `TMPDIR`, and at the end in the run's scratch, both in the developer's temp directory. In a worker's tree it is worse: the copy that seeds the tree again lands inside what is left (`cp -a` into an existing directory), the seed check rejects it, and every later mutant in that slot runs against a tree that is not the repo, which the run reports as `NOTE|reseed-failed`. A coverage job's tree left so is copied into the same way at the next pass. No run is known to have reached the worker or the coverage case.
- **Repro:** the four checks under "WHAT AN ORACLE LEFT UNWRITABLE GOES TOO" in `tests/test-falsify-run.sh`, against the runner before the fix, as a non-root user (root removes anything): the oracle's `TMPDIR` keeps `tmp/<token>`, the run's scratch survives `fr_cleanup`, `fr_seed_slot` returns 1 with the planted directory and a nested copy of the cache in the tree, and the coverage tree is left after the job.
- **Expected:** whatever an oracle leaves, each goes, and nothing outside it changes.

### TST-50: `tests/test-image-retag.sh`, run on its own under one mutant, leaves its temporary directory behind
- **Status: FIXED** (2026-12-02, Linux agent). The key-shape loop makes the key `u+rwx` before it removes it, so a directory a mutant wrote into can be emptied, and the test's EXIT trap makes its directories writable before it removes `$TMP`, as `tests/run-all.sh`'s does. Under the mutant, run on its own as a non-root user: before, `project-id.key/` and its two files were left in `TMPDIR`; after, nothing, with either half alone too. The mutant is still killed: 1 failure with the fix, 4 before, the three more a cascade of the key left in place.
- **Severity:** LOW (test only)
- **Confidence:** CONFIRMED
- **Location:** tests/test-image-retag.sh: `chmod u+rwx "$key" 2>/dev/null; rm -rf "$key"`, and the EXIT trap
- **Introduced:** 2026-10-30, with the key-shape checks (ENV-8's fix, `b827782`)
- **What happens:** the `||` mutant of `_ac_project_key`'s existence test makes the key's temporary files inside the directory the test puts at the key's name. The loop then ran `chmod 644` on that directory, which took its search bit, so its `rm -rf` and then the EXIT trap's could not empty it, and the saved key was moved into it. Under `tests/run-all.sh` the run's trap removes it since TST-45; run on its own, the test left it.
- **Repro:** apply that mutant (`&&` to `||` in `_ac_project_key`'s first test) and run `TMPDIR=<an empty directory> bash tests/test-image-retag.sh` as a non-root user: the directory then holds `tmp.*/home/.ai-containers/project-id.key/` with two `.project-id.key.*` files.
- **Expected:** the test removes everything it made, whatever a mutant does to it.

### TST-51: six test files fail under a `TMPDIR` spelled with `.`, `..` or a doubled `/`
- **Status: FIXED** (2026-12-03, Linux agent). Each spells its temporary directory once as `cd … && pwd` spells it, failing as a scaffold fault if it cannot (`_tmp_spelled`): `tests/lib-project-tool.sh` (for `tests/test-project-{tool,rm,mv,gc}.sh`), `tests/test-parsers.sh`, `tests/test-verify-exit-code.sh` and `tests/test-extract-discovery.sh`. Links are kept, so under a symlinked `TMPDIR` these files still meet a link. And so it does not come back: CI's `suite-symlinked-tmp` job and `verify-on-host.sh` Phase 5's copy of it spell their `TMPDIR` `<root>/./symlinked-tmp` (the `/./` before the link, so the arm still names the link), the job asserting it before it runs, the `symlinked-tmp-suite` row of `tests/layer-checks.conf` wanting it of Phase 5, and `tests/test-symlinked-tmp-guard.sh` showing that `mktemp` keeps the `/./` (the user's choice to add the guard).
- **Severity:** LOW (test only)
- **Confidence:** CONFIRMED
- **Location:** each file's `mktemp -d` of its temporary directory
- **Introduced:** with each file
- **What happens:** the scripts under test name paths as `cd … && pwd` spells them (`project.sh` its registry through `_here`, `resolve_path`, `verify-on-host.sh`'s binds, `extract-discovery.sh`'s capture path), which resolves `.`, `..` and a doubled `/` as text, while each test builds the paths it expects from its `mktemp -d` path as spelled. Under such a `TMPDIR` the two differ only in spelling, and 80 checks fail, counted by each file run on its own (`tests/run-all.sh` shows at most 20 a file): `tests/test-project-tool.sh` 5, `tests/test-project-mv.sh` 51, `tests/test-project-gc.sh` 2, `tests/test-parsers.sh` 4, `tests/test-extract-discovery.sh` 11, `tests/test-verify-exit-code.sh` 7. None is a product defect: `project.sh mv`, for one, exits 0 and rewrites the registry line in place, naming the new path as `cd` spells it, which is what `$PWD` is after a user changes there; `verify-on-host.sh` refuses, by name, a `.git` pointer holding `/./`, which only the test's hand-written fixture had (git writes them resolved). A trailing `/` does not trigger it (`mktemp` drops it).
- **Repro:** `TMPDIR=<abs>/./x bash tests/run-all.sh` at `0daa1f7`: 7 of 134 files fail, these six and TST-52's. With the fix, the whole suite passes under `<root>/./symlinked-tmp`, `symlinked-tmp` a link.
- **Expected:** the suite passes whatever a `TMPDIR` that names a usable directory looks like.

### TST-52: `tests/integration/docker-shim.sh` execs itself without end when `IT_REAL_DOCKER` names it by another spelling
- **Status: FIXED** (2026-12-03, Linux agent). The shim refuses `IT_REAL_DOCKER` when it is the same file as the shim (`[[ "$real" -ef "$0" ]]`), however it is reached, links followed; exit 127 and the message are as before. `tests/test-integration-shim.sh` checks it with the shim named `bin/./docker`: rc 124 at its 10 s bound before the fix, 127 after.
- **Severity:** LOW (integration harness)
- **Confidence:** CONFIRMED
- **Location:** tests/integration/docker-shim.sh: `[[ "$real" -ef "$0" ]]`
- **Introduced:** before the window (2026-08-09, `3bf3aae`)
- **What happens:** the guard against the shim being given itself as the real docker compared `IT_REAL_DOCKER`'s directory, as text, with the shim's own as `cd … && pwd` spells it, which resolves `.`, `..` and a doubled `/`. Named any other way, the shim exec'd itself over and over in one process, never returning: with `.`, `..` or a doubled `/` inside its directory (`bin/./docker`, `x//bin/docker`, or under a `TMPDIR` spelled so; caught were `bin//docker`, whose `/` `dirname` drops, and a path opening with exactly two slashes, which bash's `pwd` keeps), or by a name other than `docker` (a link to it under another name, or its own file name, `tests/integration/docker-shim.sh`). Through a link to its directory it stopped after one exec, where `$0` took the link's spelling (measured with the old shim: rc 127 there, 124 at a 5 s bound for the others). `tests/integration/lib.sh` sets `IT_REAL_DOCKER` from `command -v docker` before the shim is on `PATH`, so only a value a developer exports reaches it.
- **Repro:** `TMPDIR=<abs>/./x bash tests/test-integration-shim.sh` at `0daa1f7`: `FAIL: refuses when IT_REAL_DOCKER points back at the shim — the shim did not terminate within 10s`.
- **Expected:** the shim refuses itself as the real docker, however it is named.

### TST-53: a `return 1` mutant of `sandbox-common.sh` survived twice on CI's `common-7`, its kill not reproduced on a developer's host
- **Status: FIXED** (2026-12-04, Linux agent). It came back on main's CI for `d084ec3` (#419's merge, Tests run 47390577820, attempt 1), and the records that job now keeps named the line: mutant 48, `ai_containers_sha256()`'s `return 1`, which a host with no digest tool gets, made `return 0`. The one check that can kill it, `tests/test-provenance.sh`'s "with neither, there is no digest, and it fails", read the status of `printf 'x' | ai_containers_sha256` under `pipefail`. The mutant returns without reading, and where SIGPIPE is ignored, as on GitHub's runners, a `printf` that writes after that fails with status 1: the very status the check wants. So it passed whenever the `printf` came last. "With no digest tool there is no owner id" never kills it: `ai_containers_owner_id()` also refuses a hash that is not 64 characters. The check now gives the function a here-string, which bash has written before the function runs, so the status it reads is the function's. Run with the test's own `digest_with` and `no_epipe` against the real `sandbox-common.sh`, 4800 times with SIGPIPE ignored, twelve at a time on 12 CPUs: before, the mutant passed the check 539 times (none in 1000 runs one at a time, which is why the repro below found nothing); after, 0 times, and the unchanged function passed all 4800. The review of the fix found the same shape twice in `tests/test-group-lifecycle.sh` (`printf 'y\n' | run_group rm piped`, and `gc`), whose status is now group.sh's own, read from `PIPESTATUS`. Earlier: the falsify jobs keep their run's records when they fail, or are cancelled at their time limit (the user's choice): `.github/workflows/hermetic-checks.yml`'s step "Keep the run's records" uploads `falsify-run.txt`, every `MUTANT|` record with its line, verdict and tests, and the `NOTE|failline` naming what killed each, as the artifact `falsify-run-<shard>-<run>-<attempt>`, kept 14 days. Was: OPEN (filed 2026-12-03).
- **Severity:** LOW (test only; it failed main's CI twice)
- **Confidence:** CONFIRMED, by the records of the run of 2026-12-04 and the race reproduced as above.
- **Location:** `tests/test-provenance.sh`: `digest_with()`, its `printf 'x' | ai_containers_sha256`; the mutant is of `sandbox-common.sh`: `ai_containers_sha256()`, one of the 27 bare `return 1` lines that share the identity `sandbox-common.sh:return-flip:e0e1f9fabfc9d4800c877a703b823ac0578ff8db` (the SHA-1 of `return 1`)
- **Introduced:** `a4577a2` (2026-11-30, GAP-2's checks of the provenance helpers); TST-46's fix kept the pipe and dropped only bash's message
- **What happens:** on main's CI for `6062d20` (#415's merge, Tests run 47046606106, attempt 1), `common-7` scored 93 mutants, 90 killed and 3 survived, and `tests/falsify/check-ledger.sh --strict` failed: `sandbox-common.sh:return-flip:e0e1f9fa… SURVIVED (1 distinct mutant(s)) but has no entry`. #415's own CI killed it on the same tree, and so did the job's re-run (attempt 2). A survivor there means the whole oracle set, 29 tests, passed with that line made `return 0`. The job kept no per-mutant record (its log shows only `TARGET|` and `TOTAL|`), so the line cannot be named from that run.
- **Not reproduced:** on the Linux agent's host at `6062d20`, `tests/falsify/run.sh --target sandbox-common.sh --operators return-flip --select-oracles --stop-at-kill --jobs auto --timeout 120` killed all 27, each by an assertion that reads as deterministic (`NOTE|failline`: `tests/test-image-retag.sh` for seven of them, `tests/test-rvm-volume.sh`, `tests/test-cache-volume.sh` and `tests/test-vartmp-volume.sh` for nine, and others). Each mutant's selected tests run 8 times under `en_US.UTF-8`, four at a time, and 4 times under `C.UTF-8` with SIGPIPE ignored (as on GitHub's runners), eight at a time on that 12-CPU host, where CI's 4-CPU runner ran four: 324 runs, every one killed. That repro ran the target's `return-flip` mutants, not CI's `--slice 7/9` with all four operators, so whatever the mutants run beside it in that slice could do was not exercised.
- **Expected:** every mutant of that identity killed on every run, or the line found and its kill made certain.

### TST-54: `tests/test-image-retag.sh` fails on every Mac: a process with no locale variable is not in the C locale there
- **Status: FIXED** (2026-12-05, Mac agent). The check runs `build.sh` with `LC_CTYPE=C`, `LC_ALL` and `LANG` unset, where it unset all three. `LC_ALL` stays unset: one set in the environment would win over the file's line, and a local read would then have nothing to keep. On this Mac and in `ubuntu:22.04` (bash 5.1.16) the check passes, and fails with `host_group_source()` reading `sandbox.env` as `local`, the bug it guards.
- **Severity:** LOW (test only; on a Mac it fails Phase 5's host and symlinked-`TMPDIR` runs, and the falsify baseline of `sandbox-common.sh`, whose oracle set holds it)
- **Confidence:** CONFIRMED (found 2026-12-05 running PLAT-13's step 1; failed on each of three runs)
- **Location:** `tests/test-image-retag.sh`, the check "the host group's note reads sandbox.env as the launcher does" (`hg_loc`)
- **Introduced:** `679657e` (2026-12-01, GAP-2's checks of `sandbox-common.sh`)
- **What happens:** the check appends `LC_ALL=C.UTF-8` and a line indented with an em space (U+2003) that sets `AI_CONTAINER_GROUP=host` to `sandbox.env`, runs `build.sh` under `env -u LC_ALL -u LC_CTYPE -u LANG`, and wants the note not to name `sandbox.env`: the launcher refuses `LC_ALL` there and, in the C locale, takes the line for no key. On Linux a process with no locale variable is in the C locale. Homebrew's bash 5.3.20 on macOS 27.2.1 is not: there the em space is one character and matches `[[:space:]]`, as under `en_US.UTF-8`, while under `LC_ALL=C`, `LANG=C` or `LC_CTYPE=C` it is three bytes that match nothing (macOS's own `/bin/bash` 3.2 is in the C locale either way). So the launcher itself took the line for a key, the note named the file it took it from, which is right in that environment, and the check failed: `FAIL: the host group's note named a file the launcher does not read so (rc=1; NOTE: AI_CONTAINER_GROUP=host is set in …/eng/sandbox.env.)`.
- **Repro:** on such a Mac, `env -i PATH=/usr/bin:/bin /opt/homebrew/bin/bash -c 'x=$'\''\xe2\x80\x83'\''; echo ${#x}'` prints 1, and 3 with `LC_CTYPE=C` added; `bash tests/test-image-retag.sh` at `33afc87` fails that one check.
- **Expected:** the launcher in the C locale, which only a locale variable set to it gives on every platform.
- **Not changed:** what `load_env_defaults()` strips as leading whitespace depends on the locale the entry point runs in, so one committed `sandbox.env` line indented with Unicode whitespace sets a key under a UTF-8 locale and none under C. The check pins only that the note reads each file as the launcher does, in the same locale.

### TST-55: `main`'s hermetic suite is red: GAP-32's 2026-12-05 note names three scripts without their paths
- **Status: FIXED** (2026-12-06, Linux agent). The note writes `tests/test-repo-git-reset.sh`, `tests/falsify/run.sh` and `tests/falsify/check-ledger.sh`, and `tests/test-docs.sh` passes again. Nothing else changed.
- **Severity:** LOW (documentation; but all three jobs that run the shell test suite failed on `main`, and so on every pull request based on it, until fixed)
- **Confidence:** CONFIRMED (`main`'s Tests run 47634748728 at `2a0b0a2`: `tests/test-docs.sh` failed in the suite, the bash-floor and the symlinked-`TMPDIR` jobs, as it did in #423's own checks; reproduced on the host)
- **Location:** `docs/reviews/2026-11-17-feature-gaps-review.md`, GAP-32's note dated 2026-12-05, the items "Phase 6 at its defaults ends red here" and "The ratchet failed here too"
- **Introduced:** `70fb0be` (2026-12-06, PLAT-13's measurements), merged in #423 with those checks failing
- **What happens:** `tests/test-docs.sh` (its section 4) requires each backticked `….sh` a documentation page names to exist at that path from the engine's root, and the note named `tests/test-repo-git-reset.sh`, `tests/falsify/run.sh` and `tests/falsify/check-ledger.sh` by their basenames alone: `FAIL: the docs name run.sh, which does not exist in this repo`, and the same for the other two.
- **Expected:** a page names a file by its full path, as the rest of the note does.
- **Not changed:** the test. A basename it cannot resolve is a name a reader cannot follow either.

### TST-56: with `build.sh`'s sourced guard broken, the tests that source it run its build, without end, against the host's `docker` and `$HOME`
- **Status: FIXED** (2026-12-08, Linux agent). Every test that sources `build.sh`, runs it as far as its build, or computes its digest calls `build_guard_check` (`tests/lib-build-guard.sh`) before its first reach of `build.sh`: the twelve below, and the five that had checked inline (`tests/test-allowlists.sh` and `tests/test-build-args.sh` from #436, `tests/test-rvm-config.sh`, `tests/test-version-list-off.sh` and `tests/test-minimal-conf.sh` from `build.sh`'s activation). It sources `build.sh` with a `sandbox.conf` that `check_config` refuses, and the test stops if the source runs the build. Its check is `source "$1/build.sh" && echo SOURCED-OK`: the inline checks' `;` in place of `&&` passed an engine with no `build.sh`, and caught a guard that returns 1 only through `build.sh`'s own `set -e`. `tests/test-build-guard.sh` checks the helper against stub engines and sweeps `tests/test-*.sh` for a file that reaches `build.sh` (a source, `.`, `bash`, `sh`, `exec` or `"$BASH"` of it, `build.sh` run as the command, or a call of a digest function) before a call at the start of a line with a `||`, comments and heredoc bodies skipped; with the calls removed it names all seventeen; `tests/test-shared-files-parity.sh`'s `build.sh --help` carries its exemption marker. Each of the seventeen and the new test, under each of the three guard mutants (in a clone, `HOME` a temporary directory, `DOCKER_HOST` a dead socket), fails at the check in under a second, with no `docker` call, no process left and the real `~/.ai-containers/image-projects.conf` unchanged. Merged, it left main's suite red in all three jobs: `tests/test-build-guard.sh` forks (its stub runs are subshells) and its `rm -rf "$TMP"` EXIT trap was not confined to the process that made `$TMP`, which `tests/test-exit-trap-ownership.sh` refuses; it now carries the `TMP_OWNER="$BASHPID"` guard that test asks for. The PR had been merged before its CI run finished, and the change had been checked by the tests it touched, not the whole suite.
- **Severity:** LOW (test only: it takes a broken guard in the tree under test, but then a developer's own suite run reaches their `docker` and `~/.ai-containers`)
- **Confidence:** CONFIRMED (2026-12-08: with the guard changed to `(return 1 2>/dev/null) && return 0`, `tests/test-rvm-config.sh`, `tests/test-version-list-off.sh` and `tests/test-minimal-conf.sh` as they were at `1344112` each ran until a 30 s `timeout`; about 180 of their processes outlived it, one level ran `docker build` on the host's daemon (no image was made), and `build.sh` wrote a line naming the scratch tree into the real `~/.ai-containers/image-projects.conf`. The twelve below were not run so; they reach the same code)
- **Location:** the twelve tests that source `build.sh`, run it as far as its build, or compute its digest, with no such check: `tests/test-db-clients.sh`, `tests/test-image-retag.sh` (which runs it), `tests/test-mariadb.sh`, `tests/test-mongo.sh`, `tests/test-mysql.sh`, `tests/test-npm-key.sh`, `tests/test-playwright.sh`, `tests/test-postgres.sh`, `tests/test-provenance.sh` (its `cfg_of()` and `warn_eng()`), `tests/test-redis.sh`, `tests/test-tools-d.sh` and `tests/test-validate-config.sh`
- **Introduced:** with the provenance digest, which sources `build.sh` again (`sandbox-common.sh`: `ai_containers_config_digest()`); the guard's own comment records the recursion it causes when executed by an absolute path
- **What happens:** a sourced `build.sh` whose guard does not return runs its entry point: `host_checkout_preflight`, then `build_image`, whose provenance digest sources `build.sh` again, so each level starts the next. Where the test gives it a `sandbox.conf` that `check_config` accepts and the host's `HOME` and `docker`, a level gets as far as `docker build` and records the tree in `~/.ai-containers/image-projects.conf`. A plain `tests/run-all.sh` run bounds no test's time, so the suite hangs at the first such test, and a `timeout` that ends the test leaves the levels it started running.
- **Expected:** a test that sources `build.sh` for its functions fails at once when the source runs the build, as the five above do, before anything reaches the host.
- **Fix direction:** the same check in the twelve, or one helper each calls before its first source. Not a change to `build.sh`: a second guard there would leave the first one unmeasured.

### LNCH-35: GIT-41's refusal tells `VAULT_PATH`, `SPECS_PATH` and the working directory to "mount it :ro", which they cannot
- **Status: FIXED** (2026-12-03, Linux agent; the design is the user's). Two parts. First, `VAULT_PATH` and `SPECS_PATH`, the two pointers with no read-only form, are no longer refused on such a filesystem: their own mount is read-only, with a `WARNING:`, whatever the directory holds, decided from it in `run_container` before anything is made in it (`sandbox.sh`: `_pointer_ro_why()`), since a `.git` or `.obsidian` a session made there could not be protected at the next launch either. Second, every other refusal names the mount, how the launch made it, and the ways out it has (`sandbox.sh`: `_bind_way_out()`): `:ro` for an `EXTRA_MOUNTS` entry or a `REPOS` bind (or a volume backend for the repo), dropping the `:rw` of `DOCS_PATH` or `ARCHITECTURE_REPO_PATH`, a Linux filesystem for the working directory. A pin is named as pinned in place, not as read-only. Hermetic T92, T94, T95 and T97 in `tests/test-launcher-dir-ro.sh`, each seen failing on `bf2f81a`.
- **Severity:** MEDIUM (every launch refused, with a way out that cannot be taken; no protection lost)
- **Confidence:** CONFIRMED (a user's report, reproduced in `tests/test-launcher-dir-ro.sh` with an engine copy that takes one directory for a Windows filesystem, as T92's does)
- **Location:** `sandbox.sh`: `launcher_ro_overlay()`, the GIT-41 refusal, both its branches
- **Introduced:** with GIT-41's refusal
- **What happens:** reported 2026-12-03 from WSL. `VAULT_PATH=/mnt/d/Home/obsidian-vault` was exported in the shell, and the vault is a git repository that Obsidian on Windows uses. Every launch was refused with `ERROR: /workspace/vault/.git is mounted read-only, but /mnt/d/Home/obsidian-vault is on a filesystem where Windows looks names up …`, ending `Keep the project on a Linux filesystem (in WSL, the distro's own, such as ~/dev), or mount it :ro.` Three things in it were wrong:
  - `VAULT_PATH` has no read-only form, nor have `SPECS_PATH` and the working directory, so ":ro" could not be done.
  - The directory was the vault, not "the project".
  - `.git` is pinned in place, a writable mount of its own, not mounted read-only.

  The refusal also came after the git pass had made the `./` `commondir` placeholder and an empty `config.worktree` in the vault's `.git`, which are harmless and kept by design.
- **Expected:** a way out the mount has, or no refusal where a read-only mount serves.

### LNCH-36: an agent can change the vault's Obsidian plugins, which Obsidian runs on the host
- **Status: FIXED** (2026-12-03, Linux agent; the design is the user's). The vault's `.obsidian` is mounted again read-only in every writable mount that exposes the vault, as a launcher is (`sandbox.sh`: `launcher_ro_overlay()`, a candidate of kind `obsidian`). The exception is a vault that is the working directory, the user's way to let an agent write plugins on purpose. Where there is none it is made, as the user, after the ways to the mounts are judged and only where a writable mount exposes the vault on a filesystem that can keep a bind; on one that cannot, a writable mount that reaches a vault with none refuses the launch. What the launch saw is looked at again then, and one changed meanwhile is refused. It joins the FIFO search, a check of every file under it for a second hard link, and the launcher link walk, the latter two passing over only the `node_modules` and `.git` inside a plugin's own folder and `.obsidian`'s own `.git`. One that is a link refuses the launch: judging where it leads, without an overlay there, failed open in each of three reviews, and the user chose the refusal (2026-12-03). One that is not a directory, or not listable, makes the vault's own mount read-only, and refuses the launch where a writable mount still reaches it. A vault that is the working directory, a host path or an `@repo` bound from it (not a volume copy), has `VAULT_PATH` point at it, with no second mount. The automated security review of `414e1fd` and its final review found the missing `.obsidian` on a Windows drive, a linked one's unresolved target, the volume-backed `@repo`, the change meanwhile and the hard links of a plugin's `node_modules`; the automated security review of `39541d1` and its delta review found the prune passing a plugin named `node_modules`, a linked one's target left unchecked inside and spelled as its link spells it; the review of `5297f26` found an unlistable folder where a link leads hiding a hard link, and the link walk passing over a plugin named `vendor`. All fixed before the push, the linked `.obsidian` by refusing it. Hermetic T94 and T96 in `tests/test-launcher-dir-ro.sh`, each seen failing on `bf2f81a`, except the three working-directory cases: those are controls, and the host-path and `@repo` ones each failed when its half of the rule was removed. Enforcement in case `470-vault-obsidian-read-only`, mutation `470-obsidian-not-overlaid`.
  Follow-up (2026-12-04, Linux agent; finding 16 of the plan's review, which the first fix left undone): read-only freezes what a session before the protection put there, and a launch with the vault as the working directory, an engine copy before this fix or a mount of `.obsidian` itself still leaves it writable. Obsidian runs each enabled plugin from the folder in `plugins/` whose `manifest.json` has its id, whatever the folder's name. So a launch that mounts the vault by `VAULT_PATH`, not as the working directory, names in a `NOTE:` each entry of `plugins/` and each id `community-plugins.json` enables that no launch has named before, fifty of each a launch, folders first, with the commands that show them and the advice to check them on the host before opening the vault in Obsidian, which runs them (`sandbox.sh`: `_obs_plugins_name()`). Each name is recorded on its own in `git-reported.conf`, a folder by its own inode and birth time (so one removed and put back is named again), an id by `.obsidian`'s, no device (it changes at a reboot on some hosts), so what is added later is named by the next launch. Names that cannot be recorded (a control character, over 255 bytes) are shown five and a count at every launch. The list is read only if what was opened is the regular file at that name, and the commands printed pass what they show through `cat -v`. A list that cannot be read, holds more than names, or a `plugins/` that is a link, unlistable or over 1000 entries, is said at every launch. The plan's review (Opus) found that a byte that is no UTF-8 hid the ids after it, that ids alone miss a planted folder, that the advice to look in Obsidian's settings ran the plugins, that a record per folder missed what later launches leaving it writable let in, and that names were printed with zero-width characters intact; all taken into the design. The final review of `b1c251d` (Opus) found that a plugin removed and put back under the same names went unnamed, that names that cannot be recorded past the fiftieth were never named while the `NOTE:` promised the next launch would, that ids crowded folders out, that the printed `cat` and `grep` showed what the agent wrote raw, that a link swapped in after the type checks was read, that the device in the identity named everything again after a reboot, and that a nested list passed as names; all fixed before the push. Two fields of identity instead of three let an id `x /dir` write a line `_git_rec_add()` split into the path `/dir…`, found while fixing them; `obs` now stands for the device. The delta review of `336540b` (Opus) found that in a locale that writes a decimal comma (`de_DE`) nothing was recorded, since a function's local `LC_ALL=C` reaches no command where `LC_ALL` was not exported, that a folder named `-` was given the identity of standard input, and that a bare string passed as a list; fixed before the push. Its re-review of `e64f7f1` found no bug; it found two checks a regression could pass (the C locale of `.obsidian`'s own `stat`, a name outside the brackets), both closed. Hermetic T98 in `tests/test-launcher-dir-ro.sh`: 26 of its 28 checks seen failing on `be32658`; the two controls, and each rule (the record lookups, the folder's own identity, `obs`, the C locale of `grep` and of both `stat`s, `./` before each name, the read's descriptor check, the nested list, the bare string, a name outside the brackets), each seen failing when its own line was changed.
- **Not covered (stated):**
  - Plugins that run code written in notes: Dataview's `dataviewjs`, Templater's templates and user scripts, CustomJS. Some of it runs at Obsidian's start with nothing opened.
  - A config folder renamed in Obsidian's settings.
  - An Obsidian vault mounted without `VAULT_PATH`.
  - What a directory link inside `.obsidian` leads to (a plugin's development checkout linked into `plugins/`, say): its files' second names and its own links are not looked into. The link itself is named in a `WARNING:` when it leads somewhere the agent can change. Following such links refused launches where nothing was writable (a store's hard links) and handed the agent the search's cost (review of `ca7c339`).
  - A `git checkout` or `git pull` inside the container that changes files under `.obsidian` fails part-way. A checkout leaves `workspace.json` stale; a fast-forward writes the other files first.
  - A plugin whose code or settings changed in place, which keeps its id and folder: plugins are named by id and folder, once each. Nor an id enabled again after a launch named it, its folder left in place.
  - A plugin folder put back on a filesystem that keeps no birth time, where it can get its inode back; a `.obsidian` that a sibling container swaps for a link while the launch reads it, which puts the naming off to the next launch. The record grows by at most a hundred lines a launch, of names `.obsidian` holds then.
- **Severity:** HIGH (code the agent writes runs on the host, outside the container, with the user's rights)
- **Confidence:** PLAUSIBLE: not run with Obsidian. It is how Obsidian loads community plugins: `.obsidian/community-plugins.json` lists them, and `.obsidian/plugins/<id>/main.js` is each one's code.
- **Location:** `sandbox.sh`: `run_container()`, the `VAULT_PATH` block, which mounted the vault read-write with nothing in it protected
- **Introduced:** with `VAULT_PATH`'s read-write mount
- **What happens:** found 2026-12-03 while answering LNCH-35's report. With the vault writable, an agent could do any of these:
  - add a plugin directory and its id to `community-plugins.json`;
  - replace an enabled plugin's `main.js`;
  - change a plugin's settings (Shell Commands keeps the commands it runs in its `data.json`).

  Obsidian on the host ran the result at its next load of the vault, unsandboxed, as the user. This holds on any host and filesystem.
- **Expected:** what Obsidian runs from the vault cannot be changed from the container, unless the user chose that by making the vault the working directory.

### GIT-108: the record of protected repositories is written in the launch's locale, so a launch from a shell with another locale, or with another `stat`, does not know what it holds
- **Status: FIXED** (2026-12-04, Linux agent). `sandbox.sh`: `_git_ident()` runs `stat` in the C locale, and the record is compared by identity (`_git_id_same()`, `_git_rec_has()`): the same words before the birth time (the device or `obs`, and the inode; the scan's comparison leaves the device out, as before), the same whole seconds, written with any separator, and the same fraction where both have one, its trailing zeros aside (a `stat` may write fewer than nine digits). So a line an earlier engine wrote from a `de_DE` shell keeps matching, a line written by uutils' `stat` (whole seconds) matches GNU's, and the other way round, and none is added beside a line that already holds a directory. Nothing in the record is rewritten. A project's copy that is not synced still writes and reads it its old way. The plan's review (Opus) found that a test of the record's helpers called them unloaded, on an undeclared array that bash 5.1 reads as arithmetic, and that an identity should be taken only in its own shape (`[<device>|obs] <inode> <birth>`), since a `? <path>` line's third word can be a number the agent chooses; both done before the code was reviewed. The final review of `d0eadf6` (Opus) found no bug in the launcher; it found that G336 tested nothing where `stat` writes no fraction (uutils') and failed on a Mac, that its comma case no longer checked the form written, that several lines of one directory were untested, and that a fraction of fewer than nine digits would not match; all fixed before the push. Hermetic G336 in `tests/test-git-internals-ro-index.sh`, with `stat` shims for a decimal-comma locale, the C locale and uutils' whole seconds, which make up a fraction where the host's `stat` writes none: its 8 checks seen failing on `d084ec3`, and each of 21 mutants of the fix (the C locale on either `stat`, the separator, the trailing zeros, each half of the fraction rule in either function, the seconds, the device, the identity's shape, the index on load, on write and of several lines, the lookups, and the scan's comparison) seen failing.
- **Severity:** LOW (GIT-105's protection lapses only for a repository reached through the record alone when the locale or the `stat` changes, and stays lapsed while launches keep the new one; the rest is a repeated NOTE)
- **Confidence:** CONFIRMED (reproduced with GNU coreutils 9.12 under `de_DE.UTF-8`, `fr_FR.UTF-8` and `ps_AF.UTF-8`; the reviewer found `,` in 234 of 510 glibc locales and `٫` in one)
- **Location:** `sandbox.sh`: `_git_ident()`, `i="$(stat -c '%d %i %.9W' -- "$1" 2>/dev/null)"`, and every comparison of the record's identities (`_git_reported()`, `_git_report_record()`, and `git_dirs_in()`'s loop over the record's paths)
- **Introduced:** with nanosecond birth times in the identity (G93), and GIT-105 made the record what a dropped submodule is found by
- **What happens:** found 2026-12-04 while reviewing LNCH-36's follow-up, whose own `stat` had the same fault and got the C locale. GNU `stat` writes `%.9W` with the locale's decimal point: the same directory is `42 113609935 1796406607.071142604` in the C locale and `…1796406607,071142604` in `de_DE.UTF-8` (measured). No caller of `_git_ident()` set the locale, and a function's `local LC_ALL=C` reaches a child only where `LC_ALL` was already exported. A record line written by a launch from a `de_DE` shell (only `LANG` set, as is usual) did not match the directory read by a launch from a shell with another locale (another terminal, `ssh`, `cron`, a changed system locale), and the other way round:
  - a submodule a session had dropped from its index, which GIT-105's record alone leads to, was no longer protected: no bind and nothing said, and it was never recorded again in the new form, since nothing else leads to it;
  - what a launch names once (the keys and hooks of a first protection, `wt:`, `al:`, `push:`) was named again, the first protection's NOTE saying the repository "was protected by an earlier launch that did not report it".

  The same happened when `stat` changed between GNU's and uutils', which writes whole seconds for `%.9W` (PLAT-12; Ubuntu 26.04's default), at an upgrade or with another `PATH`. Writing the C locale alone would have made the fix itself such a change, for every record written in a comma locale.
- **Repro:** G336: a `stat` shim that writes a comma unless it runs in the C locale. Launch 1 with it, a session that drops G320's submodule from the index; launch 2 without it: 0 binds of the submodule, was 4, and the project's NOTE again.
- **Expected:** a record knows a directory whatever locale or `stat` wrote it.

### REPO-28: `reset` and `sync` of a repo whose volume is labelled for another repo leave it untouched, then end "OK: reset complete." with status 0
- **Status: FIXED** (2026-12-06, Linux agent). Both skips in `sync_one()` and `reset_one()`, a volume labelled for another repo and a name the registry does not hold, return 1, so the run names the repo in its "not synced:" or "not reset:" line and exits 1.
- **Severity:** LOW (nothing is changed; the run says it did what it did not, and a script that checks the status is told the repo is clean)
- **Confidence:** CONFIRMED (reproduced in `tests/test-repo-destructive.sh`'s REPO-11 fixtures: `reset docs --yes` printed the SKIP line, then `OK: reset complete.`, and exited 0)
- **Location:** `repo.sh`: `sync_one()` and `reset_one()`, the `SKIP … left untouched` and `SKIP … not registered` branches (`return 0`)
- **Introduced:** with REPO-11's refusal; REPO-22 and REPO-24, which made a repo left untouched end non-zero, did not reach it
- **What happens:** REPO-11 made `sync` and `reset` leave alone a base volume labelled for another repo, which a nested `REPO_VOLUME_PREFIX` can put under this repo's name. The skip returned 0, so `cmd_reset()` counted the repo as reset and printed `OK: reset complete.`, the message REPO-22 removed for a repo left untouched, and `cmd_sync()` exited 0. The skip of a name the registry does not hold did the same; only `--all` reaches it (a typed name is checked first), with a registry line it cannot look up again.
- **Expected:** a repo not reset or synced is named as such, and the run exits non-zero (REPO-24).
- **Not changed:** `reset` of a Linux bind-backend repo, which has no volume, still ends `OK: reset complete.`: its host checkout is left alone by design, and `reset` prints how to clean it (`docs/repos-and-mounts.md`).
- **Tests:** `tests/test-repo-destructive.sh`, on the four REPO-11 cases (`reset` and `sync` of a git and a path repo on another repo's volume): non-zero, `not reset: docs` or `not synced: docs`, and no `OK: reset complete.`; and `sync_one` and `reset_one` called directly, `repo.sh` sourced as project.sh sources it, on a name the registry does not hold. All six red on the old code. Found by the Opus review of the plan for GAP-2's `repo.sh` pass, whose mutants `return 0` → `return 1` at both branches survived.

### REPO-29: the repo registry matches a name as a pattern: a line named `.*` reads back another line, and writing it drops every other repo
- **Status: FIXED** (2026-12-06, Linux agent). `repo_registry_lookup()`, `repo_registry_upsert()` and `repo_registry_remove()` compare a line's first field with the name as a string (`awk`, the name through `ENVIRON`, in the C locale, so a byte that is not UTF-8 is still compared; REPO-18), and a line with no `|` is no record, as before. Both sides have `""` appended: awk compares two values that look like numbers as numbers, so the first version of the fix took `1` for `01` and `1e5` for `100000`, and mawk `0x1` for `01` (found by its review; `validate_repo_name` accepts every one of these names).
- **Severity:** LOW (a name `add` or a typed command takes is checked to be lowercase letters, digits and dashes, so only a hand-edited or damaged `~/.ai-containers/repos.conf`, which no container can write, holds such a name)
- **Confidence:** CONFIRMED (in `tests/test-repo-registry.sh`, on the old code: a lookup of `.*` returned the file's `# format:` comment line, a lookup of `alph.` found `alpha`, and an upsert of `.*` left only its own line)
- **Location:** `sandbox-common.sh`: `repo_registry_lookup()` (`grep -aE "^${name}\|"`), `repo_registry_upsert()` and `repo_registry_remove()` (`grep -avE "^${name}\|"`)
- **Introduced:** before the 2026-10-26 window
- **What happens:** the name was put into an extended regular expression unescaped. `sync --all` and `reset --all` take each name from the registry file (`repo_registry_names()`) without checking it, so a line named `.*` was read back as the first line holding a `|`, the file's `# format:` comment, whose fields gave it type `type` and source `source`; its `repo_registry_upsert` removed every line matching `^.*\|`, which is every repo, and `list` showed the comment as its record.
- **Expected:** a name matches only its own line.
- **Tests:** `tests/test-repo-registry.sh`: a lookup of `.*` returns its own record, a lookup of `alph.` finds none, a line with no `|` is no record, an upsert of `.*` keeps `alpha` and `beta` and updates its own line once, and its remove leaves the others. Five of these seven red on the old code; the line with no `|`, and the one line an upsert of `.*` leaves, held there too. Three more guard the comparison itself: `1`, `001`, `1000`, `0x1` and `1e0` match none of `01` and `1e3`, each of those reads back its own record, and removing `1` and `1000` and writing `0x1` keeps both. They hold on the old code and went red on the fix's first version under gawk; they pass under mawk 1.3.4 too (`ubuntu:22.04`).

### REPO-30: a repo registry that cannot be read is overwritten by the next record written, every other repo's line gone
- **Status: FIXED** (2026-12-06, Linux agent). `repo_registry_upsert()` and `repo_registry_remove()` stop with `ERROR: cannot read <registry> — registry record for <name> not written` (or `not removed`) and leave the file as it is when the read fails (`_repo_registry_without()`). `repo.sh`'s `add`, `rm`, `sync` and `reset` refuse a registry that exists and cannot be read before they touch a volume (`registry_unreadable_refuse()`): `rm` removed the volumes and then failed to drop the line, and `sync --all` and `reset --all` read no names and ended with status 0 (found by the fix's review). The other callers either check the status or run under `set -e`, so the command ends there with that error.
- **Severity:** LOW (`~/.ai-containers/repos.conf` is the user's own file, which no container writes; one unreadable by mode, a damaged disk or a failed read loses every registration at the next `add`, `sync`, `reset`, `rm` or `reindex`. Volume-backed repos can be recovered with `./repo.sh reindex`; bind-backend repos, which have no volume, cannot)
- **Confidence:** CONFIRMED (in `tests/test-repo-registry.sh`, on the old code: with the registry at mode 000, an upsert returned 0 and left the file holding the new record alone)
- **Location:** `sandbox-common.sh`: `repo_registry_upsert()` and `repo_registry_remove()` (`grep -avE "^${name}\|" "$repo_registry_file" > "$tmp" 2>/dev/null || true`, then `mv "$tmp" "$repo_registry_file"`)
- **Introduced:** before the 2026-10-26 window
- **What happens:** both copy the registry into a temporary file without the record being written, then move that file over the registry. A read that failed was ignored (`2>/dev/null || true`), so the temporary file held only the new record, or nothing, and replaced the registry. `add` also took an unreadable registry for one that does not hold the name, made and seeded the volume, and only then wrote the record.
- **Expected:** a registry that cannot be read is not written over, and the command says why.
- **Tests:** `tests/test-repo-registry.sh`: with the registry at mode 000, an upsert and a remove both return 1, say `cannot read`, and leave the file as it was. `tests/test-repo-destructive.sh`: `add` of a git repo, `rm`, `sync` and `reset` of one repo, and `sync --all` and `reset --all`, each with the registry at mode 000, exit non-zero, saying `cannot read`, with no `docker volume create` or `rm` and no git helper, and leave the registry as it was. All red on the old code. Root reads a mode-000 file, so both skip as root, as in CI's bash-floor job.

### REPO-31: `repo.sh gc` ends "OK" with status 0 when docker would not remove a working copy
- **Status: FIXED** (2026-12-06, Linux agent). `cmd_gc()` still warns per copy and removes the rest; when any is left it ends `ERROR: removed <n> of <m> working-copy volume(s); docker would not remove these`, each named with the `docker ps -a --filter volume=` that finds what uses it, as `rm` names them, and exits 1.
- **Severity:** LOW (nothing is lost; the copy stays, named in a `WARN:` line, but the run's last line says `OK` and a script that prunes before it goes on is told the space is free)
- **Confidence:** CONFIRMED (in `tests/test-repo-destructive.sh`, on the old code: with docker refusing one of two copies, `gc --repo docs --yes` printed the `WARN:` line, then `OK: removed 1 working-copy volume(s).`, and exited 0)
- **Location:** `repo.sh`: `cmd_gc()` (`printf 'OK: removed %d working-copy volume(s).\n' "$removed"`, reached whatever the loop before it could not remove)
- **Introduced:** before the 2026-10-26 window; REPO-25 made `rm` exit non-zero for a volume docker refused and named `cmd_gc()`'s warning as the model, not its status
- **What happens:** a working copy a container uses, a stopped one too, cannot be removed. `gc` warns about it and counts only what it removed, then prints `OK:` and exits 0. `rm` (REPO-25) and `project.sh gc` both exit non-zero for the same refusal.
- **Expected:** each copy docker would not remove is named, the rest are removed, and the run exits non-zero.
- **Tests:** `tests/test-repo-destructive.sh`: with docker refusing one of `docs`'s two copies, `gc --repo docs --yes` exits non-zero with no `OK` line, warns about that copy, says `removed 1 of 2` and names it with its `docker ps`, keeps it and removes the other; red on the old code. With docker refusing none, it says `OK: removed 2 working-copy volume(s).` and exits 0.

### REPO-32: `repo.sh reindex` says a volume missing one label has none, and advises a `sync` that cannot help
- **Status: FIXED** (2026-12-06, Linux agent). `cmd_reindex()` names the label the volume lacks (`ai-containers.type`, `ai-containers.source`, or both) and says that a label cannot be added to a volume, so re-creating it is what indexes it: `./repo.sh rm <name>, then ./repo.sh add <name> <its source>`, the advice `git_helper_run()` already gives a volume with no source label. A name `add` refuses (one holding `--`, made before PRJ-5) is re-added under another, and one `rm` refuses too (not a valid repo name) is removed with `docker volume rm <volume>`, its registry line, if it has one, by hand; a repo the registry holds is told its entry is kept (the other three found by the fix's review, the registry line by its second).
- **Severity:** LOW (nothing is changed or lost; the advice sends the user round a loop)
- **Confidence:** CONFIRMED (in `tests/test-repo-destructive.sh`, on the old code: a volume with its repo and type labels and no source label was reported as `has no ai-containers labels`, with `Re-seed with: ./repo.sh sync <name>`)
- **Location:** `repo.sh`: `cmd_reindex()` (`has no ai-containers labels (seeded by an older version?). Re-seed with: ./repo.sh sync %s`)
- **Introduced:** before the 2026-10-26 window
- **What happens:** labels are fixed when a volume is made, so `sync` never adds one. Of an unregistered repo, the usual reason to run `reindex`, `sync` says it is not registered; of a registered git repo it refuses, the helper having no source URL to fetch from; of a registered path repo it copies the files and leaves the labels as they were, so the next `reindex` skips the volume again.
- **Expected:** the skip names what the volume lacks and the step that indexes it.
- **Tests:** `tests/test-repo-destructive.sh`: `reindex` over a volume with no source label, one with no type label and one with no labels names the label each lacks and the `rm`-then-`add` that re-creates it, advises no `sync`, and indexes none of them; red on the old code. A registered repo's volume with no source label is told its entry is kept, which it is; an unlabelled `old--x` is re-added under a new name, and `My_Repo` removed with `docker volume rm`, its registry line by hand. Found by the Opus review of GAP-2's `repo.sh` tests.

### PRJ-19: `project-init.sh` leaves a path typed as `~user/…` unexpanded on macOS, which has no `getent`
- **Status: FIXED** (2026-12-08, Linux agent). `expand_path()` asks bash's own tilde expansion, an `eval` of `~` and the name, only for a name of `[A-Za-z0-9._@-]` that starts with a letter or `_` (bash can do nothing with one but expand it). Any other name (winbind's `DOM\user`, one that starts with a digit) is looked up with `getent` where there is one, as before, and never evaluated. Three kinds are not looked up and stay as typed: `~+`, `~-`, `~1` and `~-2`, which bash reads as directories; any name glibc's `getent` reads as a uid, white space, a sign and digits (the old code wrote `~1/x` and `~ 1/x` as uid 1's home, and `~ -0/x` and `~+0/x` as root's); and a name of more than one character starting with `-`, which `getent` read as an option (`~-sfiles/x` gave every home in `passwd`, one per line), or with `+`. A name with no such user stays as typed, as before. (Its review found the first fix had dropped `getent` for the names outside that set.)
- **Severity:** LOW (only a path typed with another user's `~name` at the project-path or extra-mounts prompt; `~/…` never used `getent`)
- **Confidence:** CONFIRMED (in `tests/test-project-init.sh`, with `getent` taken off `PATH` as on a Mac: an extra mount answered as `~root/data` was written to `sandbox.local.env` as typed)
- **Location:** `project-init.sh`: `expand_path()` (`userhome="$(getent passwd "$user" 2>/dev/null | cut -d: -f6)"`)
- **Introduced:** 2026-07-24 (`7472bd0`), with the lookup
- **What happens:** `getent` is glibc's and macOS has none, so the lookup failed in silence and the path was written with its `~root` still in it.
- **Expected:** `~name/…` is that user's home directory wherever bash can find it.
- **Tests:** `tests/test-project-init.sh`: with every command on `PATH` but `getent`, the wizard writes `~root/data` as root's home followed by `/data` (red on the old code), and `~no-such-user-g2/x` as typed. With a `getent` that knows `DOM\user`, `1abc` and uid 1, `~DOM\user/x` and `~1abc/y` are their homes and `~1/z`, `~-sfiles/w` and `~+x/v` stay as typed (the first two red on the first fix, `~1` and `~-sfiles` on the old code), as do `~ 1/x` and `~ +1/y` given to `expand_path()` itself, the mount answers being split on blanks (red on the second fix). Five answers holding shell syntax after `~` (`$( )`, backquotes, `;`, `>`, `|`) run nothing, no file appearing where the wizard runs, and stay as typed, with `getent` on `PATH` and without: seen red with the name check loosened to any name, when all five ran.
- **Found by:** measuring GAP-2's small deferred targets (`project-init.sh`).

### PRJ-20: two re-inits, or two migrations, in one second keep only the later one's backup
- **Status: FIXED** (2026-12-08, Linux agent). `proj_backup_name()` (`project-files.sh`) gives the first of `<file>.pre-init`, `<file>.pre-init.<UTC second>` and `.<second>.2` to `.99` that nothing is at, a link or a directory included, and fails past `.99`. `project-init.sh` and `migrate-runme.sh` choose every backup name they need before their first write, and when one has none free they stop with `ERROR: no free backup name for …`, having written nothing. A name is chosen only for a file that was read to be backed up, and each file is read once: the first fix looked at `sandbox.local.env` again when it wrote the backup, and one that appeared meanwhile ended the whole run at `${bk_local:?}` (found by its review, never on main).
- **Severity:** LOW (a script that re-initialises or migrates one project three times within a second; the backup lost is the only copy of a hand-edited `sandbox.local.env` or `sandbox.env`)
- **Confidence:** CONFIRMED (in `tests/test-project-init.sh`, with `date` pinned to one second: after three re-inits the second's `sandbox.local.env.pre-init.<second>` held the third's contents; in `tests/test-migrate-runme.sh` the same for `.pre-migrate`)
- **Location:** `project-init.sh`'s two backups (`[[ -e "$backup" || -L "$backup" ]] && backup="${dest}/sandbox.env.pre-init.$(date -u +%Y%m%dT%H%M%SZ)"`, and its twin for `sandbox.local.env`); `migrate-runme.sh`: `process_project()` (`[[ -e "$bk" || -L "$bk" ]] && bk="${bk}.$(date -u +%Y%m%dT%H%M%SZ)"`, three times)
- **Introduced:** 2026-08-07 (`55949b0`), with the timestamped names
- **What happens:** the name was checked only for its plain form. Once that was taken, every later run in the same second chose the same timestamped name, and `_proj_write` renamed its backup over the one there.
- **Expected:** a backup never replaces an earlier one.
- **Tests:** `tests/test-project-files.sh`: `proj_backup_name` passes over a file, a dangling link and a directory, reaches `.99`, and fails past it with its variable untouched. `tests/test-project-init.sh`: with `date` pinned, three re-inits keep three generations of each backup. `tests/test-migrate-runme.sh`: a migration in the same second as two planted generations keeps both and adds `.<second>.2`. In both, with every name to `.99` taken the run fails naming the file and leaves every file it would write as it was. All red on the old code, the unit checks for want of the function. A `sandbox.local.env` that is a link needs no name: with all of them taken the migration goes on and names the link. One made during a migration, by the `mktemp -u` of its first write, does not end the run (red on the first fix).
- **Found by:** measuring GAP-2's small deferred targets (`project-init.sh`).

### PRJ-21: `multiline-env.sh` with no writable temporary directory calls each project's engine copy too old, skips it, and exits 0
- **Status: FIXED** (2026-12-08, Linux agent). The run makes one private directory before any project, and stops with `ERROR: cannot make a temporary directory; nothing was converted.` and status 1 when it cannot. A probe file that cannot be written there is that project's `ERROR`, counted in `Failed:`, not a SKIP.
- **Severity:** LOW (a full or unwritable `TMPDIR`; nothing is changed, but the run says to run `sync-to-projects.sh` first, which cannot help, and reports success)
- **Confidence:** CONFIRMED (in `tests/test-multiline-env.sh`, on the old code: with `TMPDIR` naming no directory the project was skipped with `this copy of sandbox-common.sh cannot read a multi-line value yet — run sync-to-projects.sh first`, `Failed: 0`, status 0)
- **Location:** `multiline-env.sh`: `reads_multiline()` (`probe="$(mktemp)" || return 1`)
- **Introduced:** 2026-10-28 (`b4ac987`), with the script
- **What happens:** `reads_multiline` returned 1 both when the copy could not read a multi-line value and when it could not make or fill its probe file, and its caller took every 1 for the first.
- **Expected:** a temporary file that cannot be made is an error the run reports, with a non-zero status.
- **Tests:** `tests/test-multiline-env.sh`: with `TMPDIR` naming no directory the run exits 1 with the `ERROR`, no SKIP, and the project unchanged; with file writes refused (`ulimit -f 0`) the project is an `ERROR`, `Failed: 1`, status 1. Both red on the old code.
- **Found by:** measuring GAP-2's small deferred targets (`multiline-env.sh`).

### PRJ-22: `sync-to-projects.sh` with no writable temporary directory ends the run at the first project that has a `sandbox.conf`
- **Status: FIXED** (2026-12-08, Linux agent). The run makes one private directory before any project and exports it as `TMPDIR`, so every temporary file of the run is made there, the hooks' included; when it cannot, it stops with `ERROR: cannot make a temporary directory; no project was synced.` and status 1, before any `Syncing →` line. `sync_sandbox_conf()` reports a directory it cannot make as that project's `ERROR`, counted, and returns 0. And each project is synced in a subshell of its own, `set -e` on (`sync-to-projects.sh`: `sync_one()`): a command that fails there, a hook's `exit 1`, `conf_set_version()`'s `mktemp` or a write on a full disk, ends that project's sync with `ERROR: the sync of <path> stopped at a command that failed` and `INCOMPLETE`, counted, and the projects after it are synced; the run's last line counts `error(s)`, not writes. The first fix left those to end the run, so with the run's own `TMPDIR` the new `ERROR` could only be reached where they were too (found by its review).
- **Severity:** LOW (a full or unwritable `TMPDIR`; the run did end non-zero, but with one project's shared files written and its `sandbox.conf` not reconciled, and every project after it not synced)
- **Confidence:** CONFIRMED (2026-12-08, with two registered projects and `TMPDIR` naming no directory: `ERROR: mktemp -d failed`, status 1, the second project never synced; in `tests/test-sync-run.sh` and `tests/test-sync-project.sh` on the old code)
- **Location:** `sync-to-projects.sh`: `sync_sandbox_conf()` (`tmpd="$(mktemp -d)" || { printf 'ERROR: mktemp -d failed\n' >&2; return 1; }`)
- **Introduced:** 2026-11-02 (`1c960c6`)
- **What happens:** the script runs under `set -e`, and that `return 1` reached it, so the run ended in the middle of a project.
- **Expected:** what the whole run needs is checked before it starts, and what one project needs is that project's error, counted, the rest synced.
- **Tests:** `tests/test-sync-run.sh` (new, whole runs): with `TMPDIR` naming no directory the run exits 1 with the `ERROR` before any project, both projects untouched; with one, both are synced and nothing is left in `TMPDIR`. `tests/test-sync-project.sh`: `sync_sandbox_conf` with no temporary directory says so, counts one error, returns 0 and leaves `sandbox.conf` as it was. The first and the last are red on the old code. `tests/test-sync-run.sh` again: with a `mktemp` that fails when called bare, as `conf_set_version()` calls it, the first of two projects is `INCOMPLETE` with that `ERROR`, its `sandbox.conf` as it was, the second is synced, and the run ends `1 error(s)` with status 1; red on the first fix.
- **Found by:** measuring GAP-2's small deferred targets (`sync-to-projects.sh`).

### PRJ-23: `migrate-runme.sh` exits 0 when a project could not be migrated
- **Status: FIXED** (2026-12-08, Linux agent). A project that fails is counted: the summary reads `Migrated: <n>  Skipped: <n>  Failed: <n>`, and the run exits 1 when any failed.
- **Severity:** LOW (the `ERROR` lines were printed; a script that migrates every registered project and checks the status was told all went well)
- **Confidence:** CONFIRMED (in `tests/test-migrate-runme.sh`, on the old code: a `.ai-containers` that is a link, beside a project that migrates, gave `Migrated: 1  Skipped: 0` and status 0)
- **Location:** `migrate-runme.sh` (`process_project "$p" || printf '  ERROR processing %s — see message above.\n' "$p" >&2`)
- **Introduced:** 2026-08-06 (`0b9d6d7`), with the script
- **What happens:** the loop printed the error and went on, and nothing after it asked whether any project had failed. `multiline-env.sh`, its sibling, counts failures and exits non-zero.
- **Expected:** a run that left a project unmigrated says how many and exits non-zero.
- **Tests:** `tests/test-migrate-runme.sh`: every failure case also requires `Failed: 1`, and a failing project beside one that migrates gives `Migrated: 1  Skipped: 0  Failed: 1` and status 1; red on the old code.
- **Found by:** writing PRJ-20's tests (its refusal printed an `ERROR` and the run exited 0).

### PRJ-24: `project-init.sh` stops a re-init after it has rewritten the shared files, and sometimes `sandbox.env`
- **Status: FIXED** (2026-12-08, Linux agent). Everything that can stop a re-init, short of a write or a read of an engine file that fails (its copy, or the `source` of `shared-files.sh` or `version.sh`), is settled before the first file it replaces: `runme.sh`'s `Overwrite?` question, then the check that `.ai-containers` is still the directory the run pinned (the question can wait for minutes; its review found the first fix had moved the copy of the shared files after the question with no check between, so a `.ai-containers` swapped for a link meanwhile was written through, which `tests/test-init-no-follow.sh` caught), the temporary directory, each env file read once (a regular file it cannot read stops it, as before), the backup names (PRJ-20) and the backups themselves, which only add files. A write that fails (a directory where `sandbox.local.env` should be, a full disk) can still stop it part way. What is kept and backed up is what was read then. `proj_backup()` (`project-files.sh`), which only `project-init.sh` and `migrate-runme.sh` called, is gone: each now reads its files once and backs up what it read.
- **Severity:** LOW (the run said why and exited 1, but with the engine files rewritten, and for an unreadable `sandbox.local.env` the new `sandbox.env` written over the old one and the old one's backup beside it; a re-run finishes it)
- **Confidence:** CONFIRMED (in `tests/test-project-init.sh`, on the old code: with `TMPDIR` naming no directory, with a `sandbox.env` or a `sandbox.local.env` over the 16 MiB it reads, and with the input ending at `Overwrite?`, the re-init exited 1 with `sandbox.sh` rewritten)
- **Location:** `project-init.sh` (`init_tmp="$(mktemp -d)" || { printf 'ERROR: mktemp -d failed\n' >&2; exit 1; }`, after the shared files; the two reads, after them; the `Overwrite?` question, after every other write)
- **Introduced:** 2026-05-21 (`fc550a7`) for the question; 2026-11-02 (`6ce12fb`, `a78b779`) for the temporary directory and the reads
- **What happens:** each check sat where its result was first needed, after the copy of the engine files and `sandbox.conf`, and the `sandbox.local.env` one after `sandbox.env` was replaced.
- **Expected:** a re-init that stops has changed nothing.
- **Tests:** `tests/test-project-init.sh`: each of the four stops the re-init with its `ERROR` and leaves `sandbox.env`, `sandbox.local.env`, `sandbox.conf`, `sandbox.sh`, `runme.sh` and the list of files as they were; red on the old code. A re-init's backups and new env files keep the old files' modes (`600`, `640`), as `proj_backup()`'s own test checked; and `tests/test-migrate-runme.sh` the same for a migration's. A migration whose `sandbox.local.env` cannot be read fails that project, which is left as it was and counted in the summary's `Failed:` (the falsify tier's run of this fix found that untested: `return 0` there survived).
- **Found by:** the review of PRJ-20's fix.

### TST-57: `tests/falsify/derive-targets.sh` does not see a test run a file as `"$BASH" <file>`, so that test cannot be named its oracle
- **Status: FIXED** (2026-12-08, Linux agent). `walk()` takes `$BASH` and `${BASH}` at a command position as it takes `bash` and `sh`: the next word that is not an option is a file run, `-n` vetoes it and `-c` walks its body; a body that spans lines is walked too, the line-level match that tells code from data taking the same two spellings (found by the fix's review: only the first line of such a body was walked). `tests/test-falsify-targets.sh`'s synthetic repository runs one file as `"$BASH" <file>`, one as `"${BASH}" -e <file>` and parses one with `"$BASH" -n`: the first two are now executed, the third is not, and rows naming the synthetic test as the oracle of the first two pass `--check`; red on the old code. It also runs one through a one-line `"$BASH" -c` body and two through bodies that span lines, under `"$BASH"` and `"${BASH}"`: all three are executed, the last two red on the first fix. `tests/test-host-preflight.sh`'s `"$BASH" "${argv[@]}"`, over a list of strings, stays invisible: no text names the file there.
- **Severity:** LOW (the falsify tier only: no mutant is scored wrongly, but a test that kills one cannot be in its target's oracle; both scripts are deferred targets, and in GAP-2's measurement of them the two mutants only that test kills, one in each, survived)
- **Confidence:** CONFIRMED (2026-12-08: a probe test in a clone, running `"$BASH" "$ENGINE/sync-to-projects.sh"` beside `bash "$ENGINE/multiline-env.sh"`, gave an evidence line for the second only; `--check` with `tests/test-rsync-preflight.sh` added to the rows of `project-init.sh` and `sync-to-projects.sh` reported 2 problems, "names oracle test-rsync-preflight.sh, which the derivation never observes EXECUTING it", and 0 with the fix)
- **Location:** `tests/falsify/derive-targets.sh`: `walk()` (`if (t == "bash" || t == "sh") {`), and the match that tells a `-c` body from data (`insq_code = (raw ~ /(bash|sh)[ \t]+-[A-Za-z]*c/)`)
- **Introduced:** with the derivation (2026-08); it first hid an oracle on 2026-09-26, when `tests/test-rsync-preflight.sh` ran both scripts as `"$BASH"` under a `PATH` it had stripped of rsync
- **What happens:** at a command position `"$BASH"` is tokenised as `$BASH`, which the walker takes for a path it runs (`exec $BASH`) and never looks past. So `tests/test-rsync-preflight.sh`, which runs `project-init.sh` and `sync-to-projects.sh` that way and is the only test that kills their `exit 1` → `exit 0` with no rsync, is in neither's derived map, and the gate refuses it as their oracle. The file's own rule: under-approximating is the dangerous direction.
- **Expected:** a file run as `"$BASH" <file>` is executed by that test, as one run as `bash <file>` is.
- **Found by:** measuring GAP-2's small deferred targets (`project-init.sh`'s rsync mutant survived its derived oracle and died under `tests/test-rsync-preflight.sh`).

### TST-58: `tests/falsify/derive-targets.sh` reads `bash`'s options otherwise than bash does
- **Status: FIXED** (2026-12-09, Linux agent). `bashopts()` reads the options of a `bash`, `sh`, `"$BASH"` or `"${BASH}"`, or of a `bash` or `sh` named by its path (`/bin/bash`), once, for `walk()` and for the check that tells a body spanning lines from data, each cluster a letter at a time: a `c` of either sign anywhere before the first operand (`-ec`, `-c -e`, `+c`) makes that operand the body; each `o` or `O` takes the next word, wherever it stands in its cluster (`-euo pipefail`, `-co pipefail`), when there is one before the `;`; a lone `+` is an empty cluster; an `n`, or an `o` taking `noexec`, parses without running, and the later of it and `+n` or `+o noexec` wins; a long option is one only before the first cluster, and may have one dash (`-norc` is no `-n`), and any other word starting `--` is refused by bash, which runs nothing (`bash -e --rcfile rc <file>`); `-D`, `--dump-strings`, `--help` and `--version` run nothing, and `--pretty-print` nothing but a `-c` body; an `s` of either sign runs no file operand, though a `-c` body still runs; `--rcfile` and `--init-file` take the next word, when there is one; `--` and `-` end them, and after `--` a `-` is the file's name. With no file operand, or with an `s`, bash runs the file a `<` hands it (`bash < <file>`, `bash -s <word> < <file>`). A body that spans lines is code only when the string the line opens is that operand. Not seen: a script piped into bash (`cat <file> | bash`), since the tokenizer hands a `|` on as a `;` and what came before it is another command. (Its review found the first fix took an `o` only standing alone, so `bash -euo pipefail -c`, the form the tree uses most, still ran `pipefail`, and had dropped `/bin/bash`, whose body spanning lines the old line-level match took for code; the review of the second found `+c`, `+s`, a long option after a cluster, and `bash < <file>`; the review of the third, `bash +`, `bash -- -` and `--pretty-print < <file>`, which the third had got wrong.)
- **Severity:** LOW (the falsify tier only; no test in the tree ran a file through one of these forms, so no oracle was missed and no target's map changed)
- **Confidence:** CONFIRMED (2026-12-09, a synthetic repository: a file run through `bash -ec`, `"$BASH" -uc`, `bash -c -e`, `bash -o pipefail -c`, `bash +o posix -c`, or a body spanning lines under `bash -e -c` or `"$BASH" -o pipefail -c`, was not executed, and one under a `bash -nc` body spanning lines was; and in bash 5.3, `-euo pipefail -c`, `-co pipefail`, `-n +n`, `-o noexec +o noexec -c`, `-norc -c`, `+c`, `+ <file>` and `< <file>` run their body or file, and `-D`, `-s`, `+s`, `--rcfile`'s word, `-e --rcfile rc <file>`, `-e --norc <file>`, `-- - <file>` and `--pretty-print < <file>` do not)
- **Location:** `tests/falsify/derive-targets.sh`: `walk()` (`if (T[j] == "-c") {`, a `-c` alone and before any other option), and the match that tells a `-c` body from data (`insq_code = (raw ~ /(bash|sh|[$]BASH|[$][{]BASH[}])"?[ \t]+-[A-Za-z]*c/)`, a `-c` in the first option only, an `-n` beside it not refused)
- **Introduced:** with the derivation (2026-08)
- **What happens:** the two parts each read the options their own way and neither as bash does. `walk()` took a `-c` only as a word of its own and the word after it as the body, so `-ec` ran nothing, `-c -e` ran `-e`, and `-o pipefail` ran `pipefail`. The line-level match took a `-c` only in the first option, so `bash -e -c '` opened data, and took `-nc` for code. Neither knew `+n`, `+c`, a single-dash long option, or an option that runs no file (`-D`, `-s`); `walk()` knew no `/bin/bash`, and no script handed to bash by a `<`.
- **Expected:** a test that runs a file through any form of `bash -c` is seen running it, and one that only parses it is not.
- **Tests:** `tests/test-falsify-targets.sh`'s synthetic repository runs a file through each of `bash -ec`, `"$BASH" -uc`, `bash -c -e`, `bash -o pipefail -c`, `bash -euo pipefail -c`, `bash -co pipefail`, `bash -eo pipefail <file>`, `bash -n +n <file>`, `bash -o noexec +o noexec -c`, `bash -norc -c`, `bash --rcfile <rc> <file>`, `bash +c`, `bash < <file>`, `bash -s <word> < <file>`, `/bin/bash <file>`, and a body spanning lines under `bash -e -c`, `"$BASH" -o pipefail -c` and `/bin/bash -c`: all executed, rows naming the synthetic test their oracle passing `--check`. It parses one under `bash -nc`, one under `bash -o noexec -c`, one under a `bash -nc` body spanning lines and one under `bash -n < <file>`, and hands one to `bash -D`, one to `bash -s`, one to `bash +s`, one to `--rcfile`, one to `bash -e --rcfile rc`, one to `bash -e --norc`, one to `bash -- -` and one to `bash --pretty-print <`: none executed. `bash + <file>` runs the file. Red on the old code but for the one-line `-nc` and `-o noexec`, which its `walk()` did not take for a file for another reason (the word after `-c`, and `noexec`, were), the `/bin/bash -c` body spanning lines, which its line-level match took for code by the end of the word, and `+s`, `-e --rcfile`, `bash -n < <file>` and `bash --pretty-print < <file>`, which it did not take for a file either; the cluster shapes, `/bin/bash`, `+n`, `+o noexec`, `-norc`, `-D` and `-s` are red on the first fix too, and `+c`, `+s`, `-e --rcfile`, `-e --norc` and the two `<` shapes that run a file on the second, and `bash +`, `bash -- -` and `--pretty-print <` on the third.
- **Found by:** the review of TST-57's fix.

### TST-59: `tests/falsify/derive-targets.sh` passes over a command after a `bash -c` body and a `;` or `|`, or after a redirection
- **Status: FIXED** (2026-12-09, Linux agent). After a `bash` with a `-c` body or a file operand, or with neither, `walk()` goes on from the body or the operand, so the `;` that ends the command, which is how the tokenizer hands on a `|` and a `&` too, starts the next one, and the command after it is walked. The tokenizer keeps a redirection whole: an `&` or `|` after a `<` or `>` that is no quoted or escaped text (`>&2`, `2>&1`, `<&"$fd"`, `>|<file>`) and an `&` before a `>` (`&>/dev/null`) are part of it, where it made a `;` of them and took the word after for a command. A redirection is passed over where a command starts (`2>/dev/null bash <file>`) and among a bash's options, after `bash -` too (`bash 2>/dev/null <file>`): one holding its target, or an operator standing alone with its target, but for an operator before the `;` the tokenizer makes of the `(` of a process substitution, whose command is walked (`bash <("$cmd")`). Taken wrongly: in `bash <(…) <file>` the `<(…)` is bash's script and `<file>` its `$1`, but `<file>` is read as a command, and run. Not seen: a word in quotes that starts like a redirection (`bash -c '2>/dev/null …'`) is taken for one, since the tokenizer drops the quotes; no test is written so. (Its review found the first fix had left the skip in place after a bash with no `-c`, so `printf … | bash; bash <file>` still missed the file, and that a `>&2` before a command still hid it; the review of the second, that the second took the first word of a `<(…)` for a descriptor, so `bash <(sed -n '/^f()/,/^}/p' <file>)` extracted nothing; the review of the third, that the third lost `>|<file>` and `>&"$fd"` doing so, and that `bash - 2>/dev/null <file>` took the redirection for the file; the review of the fourth, that the fourth lost `bash <("$cmd")` doing so, since the words the tokenizer left of `<&"$fd"` and of `<("$cmd")` were the same, which is why the fifth keeps a redirection whole; the review of the fifth, that the fifth glued a quoted or escaped `>` to the `|` after it (`echo ">"|bash <file>`), and missed an `&>` at the start of the text after a body that spans lines.)
- **Severity:** LOW (the falsify tier only; no test in the tree runs a file in one of these places, so no target's map changed)
- **Confidence:** CONFIRMED (2026-12-09, a synthetic repository: a file run by `bash <file>` after `bash -c 'true';`, after `bash -c 'true' |`, after `printf … | bash;`, after `bash -o;`, or after `2>/dev/null`, `>&2` or `2>&1`, or by `bash 2>/dev/null <file>`, was not executed)
- **Location:** `tests/falsify/derive-targets.sh`: `walk()` (`veto = 1; j = j + 2` and then `cmd = 0; i = j + 1`, which stepped over the word after the body, or after the operand, whatever it was; a redirection at a command's start taken for the command, and one among a bash's options for its operand), and `tokenize()`, which split a redirection at its `&` or `|`
- **Introduced:** 2026-08-14 (`d3581aa`), with `walk()`'s reading of a `bash -c` body
- **What happens:** the word after a `-c` body was skipped as its `$0`, and the word after a bash's operand, or after its options when it had none, was skipped too, so a `;` there, or the `;` the tokenizer makes of a `|`, was skipped with it, and nothing after it on the line was at a command's start: `bash -c 'x'; bash <file>`, `bash -c 'x' | bash <file>` and `printf … | bash; bash <file>` did not run the file. A redirection before a command was taken for the command, so `2>/dev/null bash <file>` did not either, and one among a bash's options for its operand.
- **Expected:** every command a test line runs is walked.
- **Tests:** `tests/test-falsify-targets.sh`'s synthetic repository runs a file with `bash <file>` after `bash -c 'true';`, after `bash -c 'true' |`, after `printf … | bash;`, after `bash -o;`, and after `2>/dev/null`, `>&2` and `2>&1`, and one with `bash 2>/dev/null <file>`, `bash >|<log> <file>`, `>|<log> bash <file>`, `bash 2>&"$fd" <file>`, `bash - 2>/dev/null <file>`, `bash <&"$fd" <file>`, `bash >|/dev/null <file>` and `bash &>/dev/null <file>`, one as `bash <("$cmd")`, and one after `echo ">"|`, `echo '>'|`, `echo a\>|`, `echo "<"&` and `echo x >''|`, and one as `echo "$(true)>"|bash -- <file>`: each executed; it extracts a function inside `bash <(sed -n …)` and calls it, the function credited; a body that spans lines with `&>/dev/null` right after its quote has its arguments read, and its `$0` is not executed; nor are a `printf` of a command line to `>&2` and the `$0` after `bash -c 'true' &>/dev/null`. Each is red on the old code but for the extraction and `bash <("$cmd")`, which only the second and the fourth fix got wrong, the quoted and escaped shapes, which only the fifth did (`echo "$(true)>"|bash -- <file>` the second and the fourth too, which took the quoted `>` before the `;` the tokenizer makes of the `|` for an operator), and the three that guard the tokenizer's change: the two `$0`s are red on the first four fixes, which ended the command at the `&`, and the one after a body that spans lines on the fifth too; each fix is red on the shapes its review found; and each rule of the tokenizer's change, and of what reads a redirection, is red on one of them when it is taken out.
- **Found by:** the review of TST-58's fix.

### TST-60: `tests/falsify/derive-targets.sh` takes a here-string for a heredoc that never closes
- **Status: FIXED** (2026-12-09, Linux agent). A heredoc is opened only by a `<<` that does not follow another `<`, so a here-string (`<<<word`) opens none.
- **Severity:** LOW (the falsify tier only; five tests hold a here-string the match took for an opener, and the lines it hid add nothing to the map: they run `build.sh` in `tests/test-provenance.sh`, and `tests/falsify/run.sh` and `tests/run-all.sh` in `tests/test-falsify-run.sh`, which lines before them already ran, so no target's verdict or oracles changed, while the evidence gains 38 rows)
- **Confidence:** CONFIRMED (2026-12-09, a synthetic repository: after `read -r _x <<<word`, a file run on the next line was not executed; and `tests/test-provenance.sh`, `tests/test-falsify-run.sh`, `tests/test-build-guard.sh`, `tests/test-falsify-generate.sh` and `tests/test-falsify-targets.sh` each hold such a line)
- **Location:** `tests/falsify/derive-targets.sh`: the heredoc opener (`match(raw, "<<-?[ \t]*[\"" SQ "]?[A-Za-z_][A-Za-z0-9_]*")`, which matched the last two `<` of a `<<<`)
- **Introduced:** 2026-08-14 (`d3581aa`), with the derivation's reading of heredocs
- **What happens:** `<<<word`, or `<<<"word …"`, opened a heredoc ended by a line `word`, which never comes, so every line after it in that test was read as a heredoc's body, and nothing it ran was seen.
- **Expected:** a here-string opens nothing; the lines after it are walked.
- **Tests:** `tests/test-falsify-targets.sh`'s synthetic repository runs a file on the line after `read -r _x <<<word`: executed. Red on the old code.
- **Found by:** the review of TST-58's fix.

### TST-61: `tests/falsify/derive-targets.sh` takes a redirection for the destination of a `cp`, `ln`, `install` or `rsync`
- **Status: FIXED** (2026-12-09, Linux agent). The words of a `cp`, `ln`, `install` or `rsync` are read past its redirections, so `cp <src> <dst> 2>/dev/null` maps `<dst>` to `<src>`.
- **Severity:** LOW (the falsify tier only; the tests that run a repository file through a copy made with a redirection on that command, `tests/test-release-checkout.sh` and `tests/test-sourced-guards.sh`, run it by its own name, which is credited without the alias, so no target's map changed: the `--all` map is the same before and after)
- **Confidence:** CONFIRMED (2026-12-09, a synthetic repository: a file copied by `cp <src> <dst> 2>/dev/null` or `cp <src> <dst> > /dev/null` and run as `<dst>` was not executed)
- **Location:** `tests/falsify/derive-targets.sh`: `walk()` (`if (T[j] !~ /^-/) { S[++ns] = T[j] }`, which took every word but an option for a source or the destination)
- **Introduced:** 2026-08-14 (`d3581aa`), with the derivation's reading of copies and links
- **What happens:** the last word of the command is taken for the destination, and a redirection there (`2>/dev/null`, or `>` and `/dev/null`) was that word, so the copy was mapped to `/dev/null`, and a test that ran it was not seen running its source. `&>/dev/null` was read right only because the tokenizer split it at its `&`, which TST-59's fix no longer does.
- **Expected:** a redirection is neither a source nor the destination. Not seen: one written onto the destination with no space between (`cp <src> <dst>>/dev/null`) is still read as part of it; no test is written so.
- **Tests:** `tests/test-falsify-targets.sh`'s synthetic repository copies a file with `cp <src> <dst>` followed by `2>/dev/null`, `&>/dev/null` and `> /dev/null`, and runs `<dst>`: each executed. Red on the old code but for `&>/dev/null`, and on TST-59's fifth fix for all three.
- **Found by:** the review of TST-59's fifth fix.

### PRJ-25: six repairs a sync or an init makes skip without a word when they cannot make a temporary directory
- **Status: FIXED** (2026-12-09, Linux agent). Each says so in a `NOTE` naming what it did not do, as it does for a write that fails, and returns 0 as before.
- **Severity:** LOW (a temporary directory that cannot be made, inside `sync-to-projects.sh`'s own: a full disk, or one out of inodes. In a sync the launcher check before them had said `runme.sh is not checked`, and a project with a `sandbox.conf` already got PRJ-22's `ERROR`, but the `sandbox.env` backfill, the inner `.gitignore` patterns that keep `sandbox.local.env` out of git, the root `.gitignore` line and the recorded engine version went without a word. `project-init.sh` runs the last three; it makes a temporary directory of its own first and stops if it cannot, so there they are skipped only on a disk that fills while it runs)
- **Confidence:** CONFIRMED (2026-12-09, in `tests/test-sync-project.sh` on the old code: with `TMPDIR` naming no directory each returned 0 and printed only `mktemp`'s own message)
- **Location:** `sync-to-projects.sh`: `backfill_sandbox_env()`, `migrate_launcher_naming()` and `backfill_launcher_cdpath()`; `project-files.sh`: `ensure_ai_containers_ignored()`, `proj_version_record()` and `ensure_inner_gitignore()`; in each (`tmpd="$(mktemp -d)" || return 0`)
- **Introduced:** 2026-11-02 (`799f959` for the two launcher repairs, `1c960c6` and `6ce12fb` for the rest)
- **What happens:** each returned 0 before doing anything and said nothing; a write of its that fails is named in a `NOTE`.
- **Expected:** a repair that could not look says so, as one that could not write does.
- **Tests:** `tests/test-sync-project.sh`: each of the six with `TMPDIR` naming no directory returns 0 and names what it did not do, the file as it was, and `ensure_ai_containers_ignored()` gives that reason where `.git` is a file, which `_proj_ptr()` could not read without a temporary file (it said the file named no git directory); red on the old code. With `runme.sh` a link, both launcher repairs still say nothing. `tests/test-project-files.sh`: `proj_version_record()` and `ensure_inner_gitignore()` with `mktemp` failing return 0 and say so, and `_proj_ptr()` then fails with 2.
- **Found by:** writing GAP-2's tests for `sync-to-projects.sh` (a test of the three launcher-side statuses alone, which kills the survivors that make each return 1, would have pinned the silence), and their review (the three in `project-files.sh`).

### TST-62: `p_timeout`'s watchdog leaves its `sleep` running when it is killed, one orphaned process per call
- **Status: FIXED** (2026-12-09, Linux agent). The watchdog sets a `TERM` trap before it forks anything and runs each `sleep` in the background under a `wait`, which a trapped signal ends at once; the trap kills the sleep running, reaps it, and exits, so `p_timeout`'s own `wait` on the watchdog returns only once the sleep is gone. `tests/test-portability.sh` puts a `sleep` first on `PATH` that records its pid, has the bounded command wait until the watchdog has started it, and requires that pid to be gone, or a zombie, when `p_timeout` returns; red on the old code. It also requires the call to return well inside its bound, which a trap kept without the `& wait` fails (found by the fix's review: bash holds a trap until a foreground `sleep` ends, so nothing is left behind and every call lasts its whole bound).
- **Severity:** LOW (tests only: no verdict changes, and the watchdog's stdio already went to `/dev/null`, so an orphan held no caller's pipe; each lingered to the end of its bound, mostly 10 to 120 s, or for the one second between the `TERM` and the `KILL` after an expiry). The services runner's copy of the watchdog, which ships in the image, is RT-18.
- **Confidence:** CONFIRMED (2026-12-09: on `origin/main`, two `x="$(p_timeout 47 bash -c 'echo hi')"` calls left two `sleep 47` running; the review of GAP-2's test-only PR 5 counted 29 left by one run of its `tests/test-multiline-env.sh`, which bounds each run of `multiline-env.sh`)
- **Location:** `tests/portability.sh`: `p_timeout()` (`sleep "$secs" & wait "$!"`)
- **Introduced:** with `p_timeout` (2026-08-20, `ac8d04a`)
- **What happens:** the watchdog was a subshell running `sleep "$secs"` in the foreground. When the bounded command finished in time, `p_timeout` killed the subshell, and its `sleep`, a child the signal never reached, ran on to the end of the bound under the reaper. A command that returned before the subshell had forked left nothing, which is why a quick probe can miss it. After an expiry the same held for the one-second `sleep` between the `TERM` and the `KILL`.
- **Expected:** nothing `p_timeout` starts outlives the call.
- **Found by:** the Opus review of GAP-2's PR 5, which bounds every `multiline-env.sh` run in `tests/test-multiline-env.sh` with `p_timeout`.

### RT-18: the services runner's watchdog leaves a `sleep` running behind the agent's shell for every server it starts
- **Status: FIXED** (2026-12-09, Linux agent). `start-services.sh`'s `run_bounded()` is a copy of `p_timeout`'s watchdog (TST-62) and had the same flaw; it takes the same fix, a `TERM` trap set before anything is forked and each `sleep` run in the background under a `wait`, so the trap kills and reaps it. `tests/test-start-services.sh` T22 starts a fake server whose `svc_start` returns once the watchdog's sleep of `AI_SERVICES_TIMEOUT` seconds has started, under a `sleep` first on `PATH` that records its pid and arguments, and requires that sleep gone and the server reported ready well inside the bound; red on the old code, and its timing half red on a trap kept without the `& wait`.
- **Severity:** LOW (one idle `sleep` process per server for up to `AI_SERVICES_TIMEOUT`, 60 s by default, after the start; it held no pipe, the watchdog's stdio going to `/dev/null`, and it did nothing when it woke, its parent gone)
- **Confidence:** CONFIRMED (2026-12-09: T22 on the old runner, "the watchdog's sleep (pid …) outlived the runner"; the review of TST-62's fix reproduced it with `run_bounded 4712 true`)
- **Location:** `start-services.sh`: `run_bounded()` (`sleep "$secs" & wait "$!"`)
- **Introduced:** with the runner (2026-10-05, `8f7e5d0`), whose watchdog was copied from `p_timeout`
- **What happens:** the watchdog was a subshell running `sleep "$secs"` in the foreground. When a server's start ended within the bound, ready or failed, `run_bounded` killed the subshell, and its `sleep`, a child the signal never reached, ran on under the container's reaper to the end of `AI_SERVICES_TIMEOUT`, behind the agent's shell, one per server that `sandbox.conf` enables.
- **Expected:** nothing the runner starts outlives a start that ended within the bound, but the server itself.
- **Found by:** the Opus review of TST-62's fix, which named the copy (AGENTS.md: the runner "keeps the watchdog shape of `tests/portability.sh`'s `p_timeout()`").

### TST-63: the two demonstrator interrupt tests fail wherever they start with SIGINT ignored, as the falsify tier starts its oracles
- **Status: FIXED** (2026-12-10, Linux agent). `tests/test-demonstrate-needs-rebuild.sh` and `tests/test-demonstrate-interrupt.sh` start their demonstrator through GNU env's `--default-signal=INT` where `env` has the option, and where SIGINT is still ignored (a `bash -c 'trap -p INT'` probe prints a trap), say the interrupt checks are not applicable instead of failing them (a `NOTE:` in the first, which asserts other things, and a `SKIP:` in the second, which asserts nothing else), as `tests/test-version.sh`'s GIT-28 checks do. Red on the old tests with SIGINT ignored: three `FAIL:`s in the first, the first of them "an interrupt stops the demonstrator (still running 20s after SIGINT)", and "demonstrate-network-delivery-tiers: exits within 10 s of Ctrl-C (it was still running)" in the second; green after, with all their assertions, and with the `NOTE:` or the `SKIP:` where `env` has no `--default-signal`. With SIGINT ignored, a demonstrator whose `trap 'exit 130' INT` no longer exits (TST-13's bug) still fails each.
- **Severity:** LOW (tests only: neither test is an oracle of an active falsify target, and CI and `verify-on-host.sh` start them with SIGINT at its default; as an oracle the first scored every mutant KILLED, and both of the tier's controls FAILED)
- **Confidence:** CONFIRMED (2026-12-10: `(trap '' INT; bash tests/run-all.sh -v test-demonstrate-needs-rebuild.sh)` fails three assertions on `origin/main` every time, and `tests/test-demonstrate-interrupt.sh` one, while the same commands without the `trap` pass; measured first as GAP-2's activation run of `tests/integration/minimal-conf.sh`, whose oracle set included the test: all 8 mutants "killed" by it, and both controls red)
- **Location:** tests/test-demonstrate-needs-rebuild.sh: `${sigpre[@]+"${sigpre[@]}"} bash "$COPY/$DEMO_REL" "$rebuild_id"`; tests/test-demonstrate-interrupt.sh: `interrupt_check()`
- **Introduced:** with the interrupt cases (2026-10-26, `494ee11`, and 2026-10-27, `caf329b`; TST-13)
- **What happens:** each test starts a demonstrator under `set -m` and sends its process group a SIGINT, as a terminal sends Ctrl-C. `set -m` stops bash ignoring SIGINT for a background job, but it cannot undo an ignore the test itself inherited: a test started in the background of a shell without job control, as the falsify tier's workers start their oracles, has SIGINT ignored, so has the demonstrator, and a bash cannot trap a signal it started with ignored. The demonstrator slept on, and the test killed it after 20 s (10 s in the second) and reported it as failures.
- **Expected:** each test checks the interrupt where SIGINT can reach the demonstrator, restoring it where SIGINT came in ignored, and says the checks are not applicable where it cannot restore it.
- **Found by:** GAP-2's activation measurement of `tests/integration/minimal-conf.sh`, whose derived oracle set included the first test; the second by the review of the fix.

### TST-64: `tests/test-project-init-wizard.sh` reports two outcomes of `project-init.sh` as its own setup failing, so a mutant it catches scores UNPROVEN
- **Status: FIXED** (2026-12-10, Linux agent). A first init that made no `custom.txt`, and a first init that did not exit 0, are `FAIL:` lines now, and the test still ends there. Of what a mutant can reach, only a run past its 60 s bound is `SCAFFOLD-FAILED:`, so that a mutant that hangs stays UNPROVEN. The engine copy and the test's homes, which the `custom.txt` scaffold had caught by accident when they failed (a copy with no `rsync` made every init fail), are checked where they are made, as setup (found by the fix's review). Against the fixed test, the three mutants the scaffold lines had hidden each print a `FAIL:` and no `SCAFFOLD-FAILED:`: `project-init.sh`'s custom.txt guard negated (`if [[ ! ! -e "$custom"`), its write and-ed the other way (`|| _proj_write`), and a `return 0` of its turned to `return 1` (the first init then exits 1).
- **Severity:** LOW (tests only: the test is not yet an oracle of an active target; under the falsify tier each of those mutants, caught, scored UNPROVEN instead of KILLED)
- **Confidence:** CONFIRMED (2026-12-10: GAP-2's activation measurement of `project-init.sh` scored four mutants UNPROVEN with `exit+failline+scaffold`: the three above, and a read loop negated so that a run hangs, which reached the 60 s bound after another `FAIL:` and stays UNPROVEN; re-run by hand, the `! !` mutant printed `SCAFFOLD-FAILED: a first init made no custom.txt` from this test beside another test's `FAIL:`)
- **Location:** tests/test-project-init-wizard.sh: `fail "a first init makes custom.txt from each template"`
- **Introduced:** with the test (2026-12-09, `30281b9`)
- **What happens:** the test stopped with `SCAFFOLD-FAILED:` when a first init had made no `custom.txt`, and when the first init of a later project failed, because the checks after them need both. Neither is the test's setup going wrong: each is `project-init.sh` doing its job wrong, which is what a mutant does. The falsify tier reads a `SCAFFOLD-FAILED:` line anywhere as "the oracle could not set itself up", which outranks a `FAIL:`, so a mutant this test caught, or another test caught before it, was scored as observed by nothing.
- **Expected:** what the target does wrong is a `FAIL:`; `SCAFFOLD-FAILED:` is kept for what a mutant cannot reach, and for the bound on a run that hangs.
- **Found by:** GAP-2's activation measurement of `project-init.sh`.

### TST-65: `tests/test-sourced-guards.sh` reads every status as 0: its runners set `RC` inside the command substitution that captures their output
- **Status: FIXED** (2026-12-10, Linux agent). `run_sourced` and `run_executed` leave the output in `OUT` and the status in `RC`, and are called as plain commands. Whether a sourced file returned 0 is an assertion of its own, apart from whether its body ran, so a failure says which. The call that gave `repo.sh` `--help` passed it as input, `run_executed`'s second argument, and now passes nothing: with no argument `repo.sh` prints the usage that is checked. Against the fixed test, `sync-to-projects.sh`'s guard turned to `(return 0 2>/dev/null) && return 1` prints `FAIL: sourcing sync-to-projects.sh by absolute path returned 1`, and the three recorded survivor identities of `repo.sh`, whose oracle the test is, still survive it.
- **Severity:** LOW (tests only: a source guard that returned non-zero without running its body passed)
- **Confidence:** CONFIRMED (2026-12-10: with that guard the test passed; with the guard's other mutant, whose body ends `exit 1`, its failure said `rc=0`)
- **Location:** tests/test-sourced-guards.sh: `run_sourced()`
- **Introduced:** with the test (2026-09-02, `f028ce0`)
- **What happens:** every check was written `out="$(run_sourced …)"; rc=$RC`. The function ran in the command substitution's subshell, so the `RC` it set went with it, and `rc` was the 0 the variable started at. The four checks that a sourced file returns 0 (`project-init.sh`, `sync-to-projects.sh`, `tests/falsify/generate.sh`, `repo.sh`) held whatever the status, and every failure message said `rc=0`.
- **Expected:** the status a test asserts is the status the command returned.
- **Found by:** TST-66's diagnosis: this is the test that should have caught both mutants of `sync-to-projects.sh`'s guard, and it passed one of them.

### TST-66: four kills of `sync-to-projects.sh` come from tests that exit 1 with no `FAIL:` line, so its CI shard fails `--max-assertless 0`
- **Status: FIXED** (2026-12-10, Linux agent). `tests/test-sync-project.sh`, `tests/test-launcher-migration.sh` and `tests/test-sandbox-schema.sh` put their own options back after sourcing the script (`set +e`), as `tests/test-launcher-templates.sh`, `tests/test-sync-no-follow.sh` and `tests/test-shared-files-parity.sh` already did (the last since backlog F43). `tests/test-sync-run.sh` runs a whole sync of a project that already has its `sandbox.env`, and one of a project whose `sandbox.conf` lacks a key the engine's has; each must say OK and exit 0, the file left as it was, the key added; and `tests/test-sync-project.sh` syncs the project its CLI case made a second time, which must exit 0 and say OK. Against `backfill_sandbox_env`'s `return 0` turned to `return 1` the first and the last fail, and against `sync_sandbox_conf`'s write and-ed the other way the second fails, and so does `tests/test-sync-project.sh`'s check that its first CLI sync exits 0, which errexit had kept from running; each with a `FAIL:` line. The guard's two mutants still end the other tests that source the script with no `FAIL:` line, since a test cannot catch the `exit` or the failed source that its own `source` line runs: `tests/test-sourced-guards.sh`, the test of the script's source guard, is in its oracle, fixed (TST-65), and checks that sourcing the script defines the functions those tests call, as it checks for `repo.sh`: that `bash -c 'source "$0" …'` line is what `tests/falsify/derive-targets.sh` sees running the script. Measured again with CI's flags and 8 workers: the same 208 mutants, 203 killed, none without a `FAIL:` line, two `EQUIVALENT` survivors and three read loops made endless, unproven, in 70 worker-minutes; the ledger passes with `--strict`. Run against every recorded survivor identity of `sandbox-common.sh` (26), the other target whose oracle has `tests/test-sandbox-schema.sh`, the changed test kills none.
- **Severity:** LOW (tests only: the four mutants were killed, but by tests that ended in silence, which CI's falsify job refuses)
- **Confidence:** CONFIRMED (2026-12-10: CI's `syncsh` shard on #449, `ERROR: 4 of 203 kill(s) arrived with NO ASSERTION ATTACHED, over the --max-assertless 0 budget`; each re-run by hand, every test of the oracle that failed exited 1 with no `FAIL:`)
- **Location:** tests/test-sync-project.sh: `source "$REPO_DIR/sync-to-projects.sh"`
- **Introduced:** with the tests that source the script (2026-07-24 and 2026-07-28: `a2ea3df`, `31365f9`, `5e7d4ee`), and in the oracle #449 chose for it
- **What happens:** `sync-to-projects.sh` turns on `set -euo pipefail` before its source guard, and a shell option belongs to the shell, not the file, so a test that sources it runs on under errexit. With `backfill_sandbox_env` returning 1 for a project that already has its `sandbox.env`, a test that called `sync_project` ended there, exit 1 and no `FAIL:` line. With `sync_sandbox_conf` reporting a write that worked as failed (`&& sync_error`), which prints a spurious `ERROR:` and returns 0, the CLI sync `tests/test-sync-project.sh` runs exited 1, and the assignment that captured it, `cli_out="$(…)"`, ended the test the same way, before the check of its status. No test ran a whole sync of a project already set up and checked that it said OK: the first mutant ends that project's sync under `sync_one`'s `set -e`, the second makes it INCOMPLETE through its error count, and either way the run exits 1. The guard's two `return-flip` mutants end most of the tests that source the script, one by running its main body there, the other by failing the source under errexit, and the one test that asserts the guard was not in the oracle and could not see the second (TST-65).
- **Expected:** every kill of a target's mutant is a `FAIL:` line of a test of its oracle.
- **Found by:** CI's falsify job on #449, the pull request that made `sync-to-projects.sh` a target. Its activation measurement had printed `ASSERTLESS|4|203` twice, and was compared with itself rather than with CI's budget of 0.

### PRJ-26: migration 002 drops a JDK whose `ON` is followed by a tab or a CR
- **Status: FIXED** (2026-12-11, Linux agent). The value is read with every space, tab and CR taken out once its inline comment is cut, as `sandbox-common.sh: get_versions()` trims one.
- **Severity:** LOW (a project still on the per-version `openjdk-<N>=` keys of before 2026-07-24, with a tab after an `ON`, as before a `# comment`, or with CRLF line ends: that JDK is left out of the merged `openjdk=`, and with no other the key is written empty and no `NOTE` is printed, so the next build installs no JDK)
- **Confidence:** CONFIRMED (2026-12-11, on the old code: `openjdk-21=ON`, a tab and `# LTS`, then `openjdk-17=ON`, gave `openjdk=17`; a CRLF `openjdk-25=ON` alone gave `openjdk=`)
- **Location:** migrations/002-openjdk-single-key.sh: `val="${line#*=}"; val="${val%%#*}"`
- **Introduced:** 2026-07-24 (`24e093a4`)
- **What happens:** `${val// /}` took out spaces only, so the tab before the comment, or the CR, stayed, and `ON` with either after it is not `ON`.
- **Expected:** the value read as the engine reads it.
- **Tests:** `tests/test-sandbox-schema.sh`: a file written with `printf` holding `openjdk-21=ON`, a tab and `# LTS`, a CRLF `openjdk-25=ON` and `openjdk-17=ON` gives `openjdk=21,25,17`; red on the old code.
- **Found by:** reading the hook to make it a falsify target (feature-gaps review GAP-2).

### PRJ-27: `bump-sandbox-version.sh` that fails after writing its hook leaves the hook, and its advice then makes two hooks of one number
- **Status: FIXED** (2026-12-11, Linux agent). A failure after the hook is written removes it and leaves the marker as it was (an `EXIT` trap, cleared once the marker is written). A write of `sandbox.conf` that fails part way, as on a full disk, is the one exception: the file is then neither old nor new, so the new text, its only whole copy, is kept with the hook, and the error names both, the `cp` that finishes the bump and how to undo it from that text, since a `git checkout` would lose edits not yet committed; a `sandbox.conf` that cannot be written at all is tried for appending first, which changes nothing, and counts as any other failure. A bump also refuses, before the slug check, while any hook is numbered past the marker, naming each: one whose bump did not finish, or one written by hand.
- **Severity:** LOW (whoever authors a schema change: when anything after the hook failed (`chmod`, `mktemp`, `sed`, the write of `sandbox.conf`) the hook stayed and the marker did not move. Running it again was refused, "a migration with slug '…' already exists — pick a different slug", and following that advice wrote a second hook of the same number, both of which every project's sync runs, which `check-sandbox-version.sh` does not notice)
- **Confidence:** CONFIRMED (2026-12-11, on the old code: a `chmod` or a `mktemp` that fails, first on `PATH`, left 004-retry-me.sh with the marker at 3, and the same slug was then refused; the plan's review found a read-only `sandbox.conf` did the same in both branches, and the advice gave 005-foo.sh and 005-foo2.sh at marker 5)
- **Location:** bump-sandbox-version.sh: `cat <<'SKEL'`, which wrote the hook before any of the rest could fail
- **Introduced:** 2026-07-24 (`7be4a480`)
- **What happens:** the hook was written first, and nothing removed it when a later step ended the script.
- **Expected:** a bump that fails changes nothing, or, where it cannot (`sandbox.conf` part written), keeps what finishes it and says so; and one number names one hook.
- **Tests:** `tests/test-sandbox-schema.sh`: with a `chmod`, and then a `mktemp`, that fails first on `PATH` (shims, since root writes a read-only file all the same), bump exits non-zero, leaves no hook and `sandbox.conf` as it was, and the same slug then succeeds; so does a `sed` that fails once `mktemp` has made its file, which is removed too, and a read-only `sandbox.conf` (not as root); a `cat` that writes one line and fails leaves the hook and the new text, both named, with the old marker to set back, and the bump exits with that write's status; with 004-other.sh there at marker 3, a bump is refused naming it and writes nothing, and so is one of its own slug past the marker (005-again.sh), and two past it are both named with the higher number offered; with stdout closed, the hook and the marker are both written. Red on the old code, all but the closed-stdout one, which guards this fix's own trap; the part-way write was red on this fix's first version too, which removed the new text with the hook. The suffix-collision test's fixture was itself a second hook 004, and is now 003-foo-bar.sh.
- **Found by:** making the script a falsify target (feature-gaps review GAP-2): its `mktemp` guard's `exit 1` made `exit 0` survived, and the test that would kill it showed the hook left behind; the plan's review found the other ways.

### PRJ-28: the hook `bump-sandbox-version.sh` scaffolds shows a `mktemp` guard that prints `\n` and no newline, and is headed `Migration NNN`
- **Status: FIXED** (2026-12-11, Linux agent). The example is the guard line the three hooks use, naming the file, and the header names the hook's number. The scaffold's rules also say a hook must exit non-zero on any failure, since the sync moves a project's marker past a hook that exits 0.
- **Severity:** LOW (a hook written from the example prints `ERROR: mktemp failed\n`, a backslash and an `n`, with no newline and no file named)
- **Confidence:** CONFIRMED (2026-12-11: the guard line taken from a scaffolded hook, run with a `mktemp` that fails, printed `\` `n` and no newline, read with `od -c`)
- **Location:** bump-sandbox-version.sh: `# TODO: implement the key-only translation via a temp file, e.g.:`
- **Introduced:** 2026-08-20 (`1ff83be2`) for the guard, 2026-07-24 (`7be4a480`) for the header
- **What happens:** the skeleton is a quoted heredoc, so its `\\n` reached the hook as written, where `printf` makes it a backslash and an `n`.
- **Expected:** an example that works as written.
- **Tests:** `tests/test-sandbox-schema.sh`: the scaffold's commented guard line, run with a `mktemp` that fails, exits 1 and prints exactly `ERROR: mktemp failed — refusing to rewrite x` and a newline; the header names `004`. Red on the old code.
- **Found by:** the review of the plan to make the script a falsify target (feature-gaps review GAP-2).

### PRJ-29: a schema marker written with a leading zero is read as octal, and a sync skips a project's pending migrations
- **Status: FIXED** (2026-12-11, Linux agent). `bump-sandbox-version.sh`, `sync-to-projects.sh: conf_schema_version()` and `check-sandbox-version.sh` read the marker in base 10.
- **Severity:** LOW (a marker no tool writes: each writes the bare number, so only a hand edit makes `08`. But then a project's sync ran none of its pending hooks and moved its marker past them, ending OK with only bash's own error line; `bump-sandbox-version.sh` at `010` wrote `009-*.sh` and moved the marker back to 9, and at `08` or `09` died; `check-sandbox-version.sh` died, or asked for the wrong hook)
- **Confidence:** CONFIRMED (2026-12-11, on the old code: reconcile of a project at `08` against a central 9, under `set -e`, returned 0 with neither hook 008 nor 009 run and the marker at 9; bump at `010` wrote 009-padded.sh and the marker 9; the check died on `09: value too great for base`)
- **Location:** sync-to-projects.sh: `if (( 10#$nnn > project_version )); then`, bump-sandbox-version.sh: `next=$(( cur + 1 ))`, check-sandbox-version.sh: `if (( cur_ver <= prev_ver )); then`
- **Introduced:** 2026-07-24 (`7be4a480`, `a2ea3df2`, `c73c9027`)
- **What happens:** bash arithmetic reads a number with a leading zero as octal. `08` and `09` are no octal numbers, and a failed `(( ))` in an `if` is only false, so reconcile's test of every hook against the project's version failed and every hook was skipped; `010` is 8.
- **Expected:** `08` is 8, as the hooks' own names (`008-…`) are read with `10#`.
- **Tests:** `tests/test-sandbox-schema.sh`: bump at `010` writes `011-*.sh` and the marker 11, at `08` writes `009-*.sh` and 9; reconcile of a project at `08` against a central 9 runs hook 009 and not 008, returns 0 under `set -e` and leaves the marker 9. `tests/test-check-sandbox-version.sh`: `09` over `08` with a hook 009 passes as a covered removal, and `8` over `08` is refused as not bumped. Each red on the old code.
- **Found by:** the review of the plan to make `bump-sandbox-version.sh` a falsify target (feature-gaps review GAP-2), in bump; the sync's case while writing its test.

### TST-67: `main`'s falsify shards `projinit` and `rest-1` are red: six mutants survive with no ledger entry
- **Status: FIXED** (2026-12-12, in #461: `8849a934` and `3ee3473e`). `tests/test-project-init-wizard.sh` calls `valid_image_name()` itself: it takes `foo:1.0`, a 128-character tag and a 255-character name, and refuses `foo:`, `foo:-x`, a tag with a space, `:1.0`, a 129-character tag and a 256-character name. `tests/test-android-sdk-reconcile.sh` starts from tools at the pinned revision whose `sdkmanager` is gone, which must be downloaded again. #461's run 48959880526 passed `projinit` and `rest-1`. Neither `project-init.sh` nor `android-sdk-reconcile.sh` changed.
- **Severity:** LOW (tests only; but the two shards failed on `main`, and so on every pull request based on it, until fixed)
- **Confidence:** CONFIRMED (`main`'s Tests run 48861182690 at `78f2b2b3`: `rest-1` failed with `ERROR: android-sdk-reconcile.sh:logic-flip:eb5c6ee… SURVIVED (1 distinct mutant(s)) but has no entry in tests/falsify/survivors.txt`, and `projinit` with five such errors for `project-init.sh`; the same six in #459's run 48906324026)
- **Location:** project-init.sh: `valid_image_name()`; android-sdk-reconcile.sh: `if [[ ! -x "$latest/bin/sdkmanager" || -z "$have" ]]; then`
- **Introduced:** `aaac2840` (2026-12-11, merged in #456), which added `valid_image_name()`, and `84368358` (2026-12-11, merged in #453), which added the check of the command-line tools. #458 killed nine survivors of the Android work, but not this one.
- **What happens:** no test typed an image name with a `:tag`. So nothing noticed the three mutants of the split (the `==` negated or turned to `!=`, its `&&` turned to `||`), each of which refuses every tagged name, or the two of the tag's check (its `&&` turned to `||`, the match negated), each of which accepts an empty tag (`foo:`). No test gave the reconcile tools at the pinned revision with no `sdkmanager` in them. With the check's `||` turned to `&&` such tools are kept, and every start would say `FAILED: no sdkmanager at …; the next start tries again`, though no start ever would.
- **Expected:** every mutant of a target is killed, or classified in `tests/falsify/survivors.txt`.
- **Found by:** CI's falsify job: #458's own run 48858363475, which finished after #458 merged, then `main` after #458 and #459.

### TST-68: `tests/lib-verify-repo.sh`, `tests/test-verify-exit-code.sh` and `tests/test-docs-path.sh` read the developer's own git configuration, so a `commit.gpgsign`, a `worktree.useRelativePaths`, or an exported `GIT_CONFIG_GLOBAL` or `XDG_CONFIG_HOME` failed them
- **Status: FIXED** (2026-12-12, with GAP-2's activation of `verify-on-host.sh`). The library's probe and `mk_repo` run git with `GIT_CONFIG_GLOBAL=/dev/null` and `GIT_CONFIG_NOSYSTEM=1`, exported inside their own subshells only: a test that sources the library may run git on the real checkout (`tests/test-falsify-run.sh` does), where the floor job keeps `safe.directory` in the global config. `tests/test-verify-exit-code.sh`, which runs git on its own repositories alone, exports `GIT_CONFIG_GLOBAL` as an empty file of its own and `GIT_CONFIG_NOSYSTEM=1`, and makes its worktrees with `-c worktree.useRelativePaths=false` as well. `tests/test-docs-path.sh` exports `GIT_CONFIG_GLOBAL` as the `$HOME/.gitconfig` it writes, and `GIT_CONFIG_NOSYSTEM=1`. Both tests pass in the floor container as root on a checkout another user owns. Tests that run git of their own read the configuration still, and are TST-69.
- **Severity:** LOW (tests only: a false failure on a developer's host, never in CI, whose runners keep no git configuration where these read it)
- **Confidence:** CONFIRMED (measured 2026-12-12 with git 2.56.1. With a global config setting `commit.gpgsign = true` and `gpg.program = false`, the library's probe stopped `tests/test-verify-exit-code.sh`, `tests/test-falsify-shards.sh`, `tests/test-layer-containment.sh` and `tests/test-verify-lint-scope.sh` with `lib-verify-repo.sh: git cannot create a repo and commit`, and `tests/test-lib-verify-repo.sh` failed `control: the real registry sources cleanly and continues`; with one setting `worktree.useRelativePaths = true`, `tests/test-verify-exit-code.sh` stopped with `SCAFFOLD-FAILED: git worktree add (pointer: ../repo/.git/worktrees/wt)`. With `GIT_CONFIG_GLOBAL` exported, whatever the file held, `tests/test-docs-path.sh` failed `GIT-25 an origin written as an insteadOf shorthand did not match`; with `XDG_CONFIG_HOME` exported to a directory whose `git/config` held those settings, `GIT-25 a linked worktree of the git-sourced repo did not re-point`. After the fix all pass under each but `tests/test-verify-lint-scope.sh`, whose own commits fail (TST-69).)
- **Location:** tests/lib-verify-repo.sh: `commit -q -m probe`; tests/test-verify-exit-code.sh: `worktree add -q --detach "$TMP/wt"`; tests/test-docs-path.sh: `export HOME="$TMP/home"; mkdir -p "$HOME"`
- **Introduced:** `216d51d6` (2026-08-11), the stub repository's commit, then in `tests/test-verify-exit-code.sh`, now in the library; `059eb347` (2026-11-15), the floor container's worktree scenarios; `d942daa4` (2026-11-04), GIT-25's `insteadOf` and linked-worktree cases. git has had `worktree.useRelativePaths` since 2.48.
- **What happens:** the library and `tests/test-verify-exit-code.sh` set no git configuration of their own, so a `commit.gpgsign` of yours made the stub repository's commit ask gpg to sign it, and where `worktree.useRelativePaths` is true git 2.48 and later write a linked worktree's `.git` pointer relative, which the scenarios, needing an absolute one, stop on. `tests/test-docs-path.sh` pointed `HOME` at its own directory and wrote the `insteadOf` it tests into `$HOME/.gitconfig`, but git reads the global config from `GIT_CONFIG_GLOBAL` instead when that is set, and from `$XDG_CONFIG_HOME/git/config` as well.
- **Expected:** a test reads only the git configuration it makes, as the git-internals tests do (`tests/lib-git-internals-ro.sh` exports `GIT_CONFIG_GLOBAL=/dev/null`).
- **Found by:** the Opus review of GAP-2's activation of `verify-on-host.sh`, for the worktree that change added, and its two delta reviews, for the rest; then runs of each test under each setting, against the unfixed files as the control.

### TST-69: eleven tests fail under a developer's `commit.gpgsign`, because they commit in a repository of their own with the developer's git configuration read
- **Status: FIXED** (2026-12-14). Each of these tests, and `tests/test-changelog-coverage.sh` and `tests/test-bash-dialect-lint.sh` (the first red under `tag.gpgSign`, the second calling gpg and passing all the same), calls `git_config_isolate` (`tests/lib-git-config.sh`) once its temporary directory exists: a file of the test's own becomes its whole global configuration, no system file is read, and the safe.directory entries git honours (system, global and command scope) are carried into it, which the floor job's checkout needs. A file, not `GIT_CONFIG_COUNT`: git drops the command scope for a clone's upload-pack, so a clone of the checkout was still refused (measured with git 2.34, the floor's). It also unsets what points git at another repository and what changes the repository `git init` makes (`GIT_TEMPLATE_DIR`, `GIT_DEFAULT_HASH`, `GIT_DEFAULT_REF_FORMAT`), names `/dev/null` for the ignore and attributes files git reads from `~/.config/git` unasked, and refuses a git that still reads anything else (one before 2.32 ignores `GIT_CONFIG_GLOBAL`). CI's suite-floor job and `verify-on-host.sh`'s floor container now sign every commit and tag through a gpg and an editor that record their calls and fail, and a recorded call fails the job, so a test that runs git with the global configuration is red whether its commit fails or not; `tests/test-git-config-isolation.sh` runs that step against stub suites, and `tests/test-verify-exit-code.sh` the container's command. Measured on `main` under such a configuration: these twelve red and the dialect test calling gpg; with the fix, those thirteen green, and the gpg and editor never called. `tests/test-release-title.sh`, which had a configuration of its own without the safe.directory, is TST-71.
- **Severity:** LOW (tests only: a false failure on a developer's host, never in CI, whose runners keep no git configuration where these read it)
- **Confidence:** CONFIRMED (measured 2026-12-12 with git 2.56.1: the whole hermetic suite under a global config setting `commit.gpgsign = true`, `gpg.program = false` and `worktree.useRelativePaths = true`, then each failing test in a clone of the repository with each setting on its own. With `commit.gpgsign` alone, `tests/test-check-sandbox-version.sh`, `tests/test-demonstrate-interrupt.sh`, `tests/test-demonstrate-needs-rebuild.sh`, `tests/test-falsify-historical.sh`, `tests/test-falsify-run.sh`, `tests/test-mutations.sh`, `tests/test-nvm-update-workflow.sh`, `tests/test-provenance.sh`, `tests/test-release-checkout.sh`, `tests/test-verify-lint-scope.sh` and `tests/test-version.sh` fail, most with their own `SCAFFOLD-FAILED:` line (`could not build a tagged repo`, `could not commit the scratch copy`, `git commit`), the others with a `FAIL:` (`silent key removal fails and names the key`, `a git checkout records the commit it was built from`); with no configuration, and with `worktree.useRelativePaths` alone, each passes. The rest of the suite passes under the three settings together, once TST-68's fix is in.)
- **Location:** tests/test-check-sandbox-version.sh: `commit -qm baseline`; tests/test-version.sh: `SCAFFOLD-FAILED: could not build a tagged repo`; tests/test-verify-lint-scope.sh: `commit -q -m repair`; tests/test-nvm-update-workflow.sh: `SCAFFOLD-FAILED: could not commit the scratch repository`
- **Introduced:** with each test's own fixture commits, the oldest `c73c9027` (2026-07-24), `tests/test-check-sandbox-version.sh`'s baseline commit.
- **What happens:** each of these tests makes a repository and commits in it with git's whole configuration read: the system file, `$HOME/.gitconfig`, `$XDG_CONFIG_HOME/git/config` and an exported `GIT_CONFIG_GLOBAL`. A `commit.gpgsign = true` of yours makes each commit ask gpg to sign it, and where gpg cannot (no agent, no key, a pinentry that needs a terminal) the commit fails, and the test reports a scaffold failure or a false `FAIL:`.
- **Expected:** a test reads only the git configuration it makes, as `tests/lib-verify-repo.sh` does since TST-68, while a test that runs git on the real checkout still works in the floor job, where `safe.directory` is set only in the global config.
- **Found by:** measuring how far TST-68 reached, during GAP-2's activation of `verify-on-host.sh`.

### TST-70: `tests/test-integration-runner.sh` reaches the host's docker daemon and the internet, and as a falsify target its mutants built and left images there
- **Status: FIXED** (2026-12-13, with GAP-2's activation of `tests/integration/run.sh`). A docker that is no daemon and a curl that reaches nothing sit first on the test's `PATH`, behind any fake a check puts in front of them; `HOME` is a directory of the test's, so `IT_SCRATCH` defaults below it; and the default cases directory is an empty one, so a sourced `tests/integration/run.sh` that goes on into a whole run ends before it builds anything. The developer's own `IT_*` variables are unset first: an exported `IT_REAL_DOCKER` names the docker the launcher probe runs directly, past `PATH`. The three `--list-caps` checks have a curl of their own, and the check that a run asking nothing of `external` makes no request has a daemon that answers, with an image to probe from, so every probe in the docker block runs in it, each against that fake. The last check says what may reach the stand-ins, `docker info` alone, which three mutants of `tests/integration/run.sh` (its `IT_SOURCE_ONLY` return negated, `detect_caps()`'s memo negated, its `docker info` negated) turn red, with a docker and a curl that record every call placed first on the outside `PATH` and called by none.
- **Severity:** MEDIUM (tests only, but on the developer's own docker daemon and network: at every run of the hermetic suite on a host with docker, in CI too, and at every mutant's run once `tests/integration/run.sh` is a falsify target)
- **Confidence:** CONFIRMED (measured 2026-12-13 on Linux with Docker 29: the three measurements and two demonstrations of GAP-2's activation of `tests/integration/run.sh` left on this host an `ai-sandbox-it:latest` image that a mutant had built (its `ai-containers.built-at` label in the remeasurement's window), 28 `ai-containers-it-*` networks, 5 containers from that image, 52 directories in `~/.cache/ai-containers-it` and 13 lines in `~/.ai-containers/image-projects.conf` naming the falsify tier's worker trees, all removed; `coredns/coredns:1.11.3` was tagged in the same window. The fixed test, run with a recording docker and curl first on the outside `PATH`, called neither; before the fix, the green run sent `curl https://example.com` three times, once from each `--list-caps` check, and with `IT_REAL_DOCKER` exported to a recording docker the launcher probe called it nine times: three `docker run` of a probe container, each then inspected and removed.)
- **Location:** tests/test-integration-runner.sh: `bash "$TMP/callfn.sh" have_cap docker`; tests/test-integration-runner.sh: `cat > "$TMP/callfn.sh" <<EOF`; tests/integration/run.sh: `detect_caps()`
- **Introduced:** `898e50cf` (2026-08-06), the probe network and the netadmin probe; `2aead683` (2026-08-07), the DNS image's pull; `3bf3aae8` (2026-08-09), the launcher probe; `c3876212` and `c3b66de5` (2026-08-10), two of the `--list-caps` checks, when `detect_caps()` sent the external probe's request unconditionally; `1b73ba75` (2026-08-11), the unforced `have_cap docker` check; `3f83739c` (2026-08-29), the third `--list-caps` check. The mutants' part came with this activation, measured before it merged.
- **What happens:** the test put a fake docker first on `PATH` for the runs of `tests/integration/run.sh` it executes, but the checks that source it to call one function (through the helper script it writes, and the `bash -c` checks of `have_cap external`) ran with the host's `PATH`, `HOME` and cases directory. Asked with nothing forced, `detect_caps()` ran `docker info`, made and removed a probe network, ran the netadmin and launcher probe containers from an `ai-sandbox-it` image where one was there, and inspected `coredns/coredns:1.11.3` and, where it was missing, pulled it from Docker Hub with a 120 s bound. Three `--list-caps` checks also asked the external probe, whose `curl` went to `https://example.com`. Under the falsify tier a mutant that skips the `IT_SOURCE_ONLY` return made a sourced `tests/integration/run.sh` go on into a whole run against the real corpus: the real `build.sh` built the worker tree as `ai-sandbox-it`, recorded that tree in `~/.ai-containers/image-projects.conf`, and the run left its scratch directory in `~/.cache/ai-containers-it`; other mutants left probe networks and containers.
- **Expected:** a hermetic test reaches no daemon, network or file of the developer's, whatever is mutated in the file it tests.
- **Found by:** the review of GAP-2's activation of `tests/integration/run.sh`.

### TST-71: `tests/test-release-title.sh` checks this repository's own release tags with a git configuration that has no safe.directory, so in the floor job it passes having checked nothing
- **Status: FIXED** (2026-12-14, with TST-69). Its git reads the configuration `git_config_isolate` makes, which carries the floor job's safe.directory, and section 8 fails, naming git's exit status, where git cannot read the repository, which it read as "no tags in this repository yet".
- **Severity:** LOW (a test that checks nothing in one CI job and in `verify-on-host.sh`'s floor container; the other jobs check it)
- **Confidence:** CONFIRMED (found by the review of TST-69's plan: in the floor container, as root on a checkout another user owns, `git -C "$REPO_DIR" tag` exits 128 with "detected dubious ownership", and the section passed.)
- **Location:** tests/test-release-title.sh: `tags="$(git -C "$REPO_DIR" tag --sort=-v:refname 2>"$TMP/tags.err")"; tags_rc=$?`
- **Introduced:** `de3c7069` (2026-08-24), the test, with its empty global configuration and section 8.
- **What happens:** the test points `GIT_CONFIG_GLOBAL` at an empty file of its own, which leaves out the `safe.directory` the floor job keeps in its global configuration. Section 8 then reads this repository's tags with `2>/dev/null`, git refuses the checkout, and an empty answer reads as a repository with no tags yet: a pass.
- **Expected:** the check runs wherever the suite runs, and a git that cannot read the repository is a failure, not "no tags".
- **Found by:** the review of TST-69's plan.
