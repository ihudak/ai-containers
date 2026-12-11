# Android SDK and Expo Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** `android-sdk=ON` gives every container of a group an Android SDK, installed at first start into a per-group volume, so `./gradlew assembleDebug` builds an APK in `restricted` mode; `expo=ON` allowlists what the Expo CLI reaches without a login.

**Architecture:** The Ruby/rvm pattern: a group-scoped Docker volume mounted at `~/Android/Sdk`, a reconcile script run as the sandbox user by the entrypoint (pinned, checksum-verified command-line tools; licences; `platform-tools`; optional packages), root-made links so `sdkmanager`/`adb` resolve in non-login shells, two allowlist fragments, and `build.sh` validation. No image layer beyond copying the script; no build args.

**Tech Stack:** bash (host scripts at the repo's floor, 5.1; in-container scripts run by the image's bash), Docker named volumes, the hermetic test style (`tests/test-*.sh`, `pass`/`fail`, `N failure(s)`), the integration harness.

**Spec:** `docs/superpowers/specs/2026-12-10-android-sdk-expo-design.md` (approved 2026-12-10). Read it with this plan.

## Global Constraints

- Keys: `android-sdk=ON | OFF`, `expo=ON | OFF` (any other value refused by name; lowercase refused by `check_config`); `android-sdk-packages=<pkg>[,<pkg>…]`, each entry trimmed, split with `read` (never an unquoted expansion — the PHP lesson), matching `^[A-Za-z0-9._;-]+$`; refused when set without `android-sdk=ON`.
- `android-sdk=ON` is refused unless `any_has_versions openjdk graalvm-ce graalvm-oracle`; the message suggests `openjdk=17.0.<n>` (spec D1). This check is the same on every architecture.
- Volume `<repo_volume_prefix>-android-sdk-<group>` (default prefix `ai-containers`), label `ai-containers.android-sdk-group=<group>` plus the usual `ai-containers.owner`, mounted at `$dev_home/Android/Sdk` only while the key is on and the host is x86-64.
- Container env: `ANDROID_HOME=$dev_home/Android/Sdk` and `AI_ANDROID_SDK_PACKAGES=<space-separated>`, set by `sandbox.sh` with `-e` under the same condition. Never `ANDROID_SDK_ROOT`.
- Pin (verified 2026-12-11: size 172115615 and SHA-1 `004febf4fc1c08a429c3a8bb9811ce5b48c69652` match `cmdline-tools;latest` in `https://dl.google.com/android/repository/repository2-3.xml`): revision **24.0**, `https://dl.google.com/android/repository/commandlinetools-linux-17093898_latest.zip`, SHA-256 **`c71a5ad028f8cd0ed744b0876beb0007f93d082a7ba3e215685bb2b6420da9d3`**. The pin lives in `android-sdk-reconcile.sh` itself (spec D5's "a file the image carries"); tests run a copy with the pin line rewritten — no environment override of the checksum.
- The zip unpacks to `cmdline-tools/`; installed revision = `Pkg.Revision` in `$ANDROID_HOME/cmdline-tools/latest/source.properties`. Older than the pin → replaced in place under the lock; newer → kept (spec D5).
- First start installs cmdline-tools and `platform-tools` only (spec D7); licences accepted non-interactively (D6). `sandbox.conf` and `android-sdk.md` say: "Turning android-sdk on accepts Google's Android SDK licence terms."
- Architecture: supported iff `${AI_CONTAINERS_ARCH:-$(uname -m)}` is `x86_64` or `amd64`. Elsewhere `build.sh` prints one `WARNING:` and builds; each launch prints one `WARNING:` and neither mounts, sets env, nor runs the reconcile (D15).
- `sandbox.sh` prints a `NOTE:` when the key is on (x86-64) and the memory limit parses to under 6 GB (`mem_to_bytes`; `-1`/unparseable → no note) (D13).
- Reconcile: lock, `FAILED:` lines and exit codes exactly as `rvm-reconcile.sh` (every exit 0; body `{ … } 9>&-`); log prefix `[android-sdk-reconcile]`; downloads with `curl -fsSL --retry 5 --retry-delay 2 --retry-all-errors`, into a temp dir inside `$ANDROID_HOME`, swapped in by rename.
- New keys only, no schema bump (D14). Error style `ERROR: <key>…`, exit 1, as `validate_config`'s others.
- Testing cadence: per task only the hermetic files it names, plus the demonstration; image builds, the integration case and the real `assembleDebug` once, in Tasks 7–8; CI on the PR. No local `verify-on-host.sh`/falsify unless CI fails.
- The repository is public: no client or project names in any committed file or commit message ("an Expo SDK 54 app").

## Review Focus

1. Two containers of one group starting together on an empty volume. Expected: the second waits on the lock, then finds the tools; nothing is downloaded twice and no half-unpacked tree is ever at `cmdline-tools/latest`. Pinned in Task 5 (lock cases; an unzip failure leaves the previous `latest` intact).
2. A volume holding a newer command-line tools than the pin (a later bump rolled back, or Android Studio's). Expected: kept, not downgraded. Pinned in Task 5.
3. A failed or truncated download, or a checksum mismatch. Expected: one `FAILED:` line, the shell opens, nothing replaced, the next start retries. Pinned in Task 5.
4. `android-sdk` turned OFF after use. Expected: no mount, no `ANDROID_HOME`, the volume kept for the group (only `group.sh rm`/`gc` remove it). Pinned in Tasks 3–4.
5. A project on the default 4 GB (or `CONTAINER_MEMORY=-1`, or an unparseable value) with the key on. Expected: the NOTE at 4 GB; none at `-1`; no crash on garbage. Pinned in Task 4.

---

### Task 1: Keys, validation, architecture helper

**Files:**
- Modify: `sandbox-common.sh` — `android_sdk_package_names` (one entry per line, trimmed, empty dropped, `read`-split; OFF → none) and `host_supports_android_sdk` (return 0 iff the arch rule above)
- Modify: `build.sh` — `validate_config()`: after the php blocks, the `android-sdk`, `android-sdk-packages` and `expo` checks; in `build_image` (after `validate_config`), the arm64 `WARNING:` when `is_enabled android-sdk && ! host_supports_android_sdk`
- Modify: `sandbox.conf` — a `# ── Android and Expo ──` section after the PHP block: `android-sdk=OFF`, `android-sdk-packages=`, `expo=OFF`, comments covering: x86-64 hosts only and what ARM gets, the licence sentence, JDK needed (`openjdk=17.0.<n>`), first start downloads ~200 MB into the group's volume, memory ≥ 6–8 GB, `Cost:` line written in Task 9
- Modify: `docs/components/README.md` — rows for the three keys (no links until Task 9's pages exist)
- Modify: `tests/falsify/targets.conf` — `test-android-sdk.sh` into the `build.sh` and `sandbox-common.sh` oracle lists
- Create: `tests/test-android-sdk.sh` — scaffolding as `tests/test-php.sh` (trap ownership, `build_guard_check`, `vc`)

**Interfaces — Produces:** `android_sdk_package_names` (stdout, one per line), `host_supports_android_sdk` (rc), honouring `AI_CONTAINERS_ARCH`. Tasks 2–4 consume both.

- [ ] **Step 1: Failing tests (Part B, validation; Part F, shipped defaults)**
  - accepted: `android-sdk=OFF`; `openjdk=17.0.21.1+2` + `android-sdk=ON`; `graalvm-ce=21.0.2` + `android-sdk=ON`; that plus `android-sdk-packages=ndk;27.1.12297006, platforms;android-36,`; `expo=ON` alone; `expo=OFF`
  - refused, message holds: `android-sdk=ON` alone → `android-sdk=ON needs a JDK` and `openjdk=17.0.<n>`; `android-sdk=1` → `android-sdk takes ON or OFF`; `expo=yes` → `expo takes ON or OFF`; `android-sdk-packages=platform-tools` without the key → `android-sdk-packages is set but android-sdk is off`; with the key, `android-sdk-packages=ndk 27` → `android-sdk-packages entry "ndk 27" is not an sdkmanager package path`; `ndk*` (with a file `ndkx` in the cwd, as test-php does) → refused naming `ndk*`; `$(id)` → refused
  - `AI_CONTAINERS_ARCH=aarch64` + `openjdk=17.0.21.1+2` + `android-sdk=ON`: `build_image`'s arm64 check (call the function the step adds, not a real build) prints `WARNING:` naming `aarch64`, rc 0; with `x86_64` and `amd64`: no warning
  - Part F: `sandbox.conf` ships `android-sdk=OFF`, `android-sdk-packages=`, `expo=OFF`, and holds `accepts Google's Android SDK licence terms` and `x86-64`
- [ ] **Step 2: Run** `bash tests/run-all.sh test-android-sdk` — FAIL for each.
- [ ] **Step 3: Implement.** The arm64 check is a small function `warn_android_sdk_arch` in build.sh called from `build_image`, so the test can call it.
- [ ] **Step 4: Run** `bash tests/run-all.sh test-android-sdk test-docs test-minimal-conf test-validate-config test-php` — `0 failure(s)`.
- [ ] **Step 5: Demonstrate** — drop the JDK check; the `android-sdk=ON alone` case FAILs. Restore.
- [ ] **Step 6: Commit** `feat(android): android-sdk=, android-sdk-packages= and expo= keys and validation`.

### Task 2: Allowlist fragments

**Files:**
- Create: `allowlist-domains.d/android-sdk.txt` (header in the style of `php.txt`; initial hosts `dl.google.com`, `maven.google.com` — Task 8 completes the list) and `allowlist-domains.d/expo.txt` (header names it allowlist-only, no EAS; initial hosts `exp.host`, `expo.dev`, `api.expo.dev` — Task 8 completes it)
- Modify: `build.sh: generate_allowlists()` — `if is_enabled android-sdk; then include_fragment …/android-sdk.txt; fi` and the same for `expo`, after the php line
- Modify: `tests/test-allowlists.sh` — fixture fragments and cases as for php

- [ ] **Step 1: Failing tests** — each fragment excluded when its key is OFF, included when ON; android-sdk.txt is included on an aarch64 host too (the fragment is network policy, not the SDK); the real fragments hold `dl.google.com`, `maven.google.com` / `exp.host`.
- [ ] **Step 2: Run** `bash tests/run-all.sh test-allowlists` — FAIL.
- [ ] **Step 3: Implement.**
- [ ] **Step 4: Run** `bash tests/run-all.sh test-allowlists test-android-sdk` — `0 failure(s)`.
- [ ] **Step 5: Commit** `feat(android): allowlist fragments for the Android SDK and Expo`.

### Task 3: The group volume and `group.sh`

**Files:**
- Modify: `sandbox-common.sh` — `android_sdk_volume_name <group>`, `android_sdk_volumes`, a new kind `android` in `_group_volume_ensure` (label `ai-containers.android-sdk-group`), wrapper `android_sdk_volume_ensure <group> <name-var>`; `rvm_volume_ensure` and the generic helper refuse a volume carrying another kind's label, the new one included
- Modify: `group.sh` — kind `android` in `_group_vol`, `_group_volumes`, `_vol_group` (label only, round-trips to the name, as temp/cache), `cmd_rm`'s kind loop, `list` output
- Modify: `tests/test-group-lifecycle.sh` and `tests/test-rvm-volume.sh` (cross-kind refusal)

**Interfaces — Produces:** `android_sdk_volume_ensure <group> <name-var>` → rc 0 and the volume name in `<name-var>`; Task 4 consumes it.

- [ ] **Step 1: Failing tests** — name `ai-containers-android-sdk-g1` and with `REPO_VOLUME_PREFIX=it-x` `it-x-android-sdk-g1`; created with both labels; idempotent; refuses an existing volume labelled for another group, for `rvm`/`vartmp`/`cache`, or unlabelled; `rvm_volume_ensure` refuses an `android-sdk`-labelled volume; `group.sh rm g1` removes it with the others; `group.sh gc` removes an orphan (group dir gone) and keeps one whose group exists; `list` shows it.
- [ ] **Step 2: Run** `bash tests/run-all.sh test-group-lifecycle test-rvm-volume` — FAIL.
- [ ] **Step 3: Implement.**
- [ ] **Step 4: Run** `bash tests/run-all.sh test-group-lifecycle test-rvm-volume test-android-sdk test-tool-config-mounts` — `0 failure(s)`.
- [ ] **Step 5: Commit** `feat(android): a per-group Android SDK volume, known to group.sh`.

### Task 4: Launch wiring in `sandbox.sh`

**Files:**
- Modify: `sandbox.sh` — in `run_container`, beside the rvm mount: when `is_enabled android-sdk`, either (x86-64) ensure the volume and add `-v "$vol:$dev_home/Android/Sdk"`, or (other) one `WARNING: android-sdk=ON: the Android SDK's Linux tools are x86-64 only and this host is <arch>; starting without it.`; an `android_env` array (`-e "ANDROID_HOME=$dev_home/Android/Sdk"`, `-e "AI_ANDROID_SDK_PACKAGES=<space-separated>"`) expanded inside `launcher_env` (so `container_env_filter` refuses both from `container.env`); the memory `NOTE:` after `validate_memory_limits`
- Modify: `tests/test-android-sdk.sh` — Part C with `sb_run` (copy test-php's; the fake docker sends `volume` calls to `tests/lib-fake-docker-volume.sh`)

- [ ] **Step 1: Failing tests** — key ON + JDK: argv has `ai-containers-android-sdk-default:/home/dev/Android/Sdk`, `ANDROID_HOME=/home/dev/Android/Sdk`, `AI_ANDROID_SDK_PACKAGES=` (empty) and with packages `AI_ANDROID_SDK_PACKAGES=ndk;27.1.12297006 platforms;android-36`; no `ANDROID_SDK_ROOT` ever; key OFF: none of them; `AI_CONTAINERS_ARCH=aarch64`: none of them, the run still reaches `docker run`, output has the WARNING naming `aarch64`; NOTE present at the default memory and at `CONTAINER_MEMORY=4g`, absent at `8g` and at `-1`, and `CONTAINER_MEMORY=lots` still reaches `docker run`; a `container.env` with `ANDROID_HOME=/x` is refused with `the launcher sets ANDROID_HOME itself`; every case fails loudly if `docker run` was never reached.
- [ ] **Step 2: Run** `bash tests/run-all.sh test-android-sdk` — Part C FAILs.
- [ ] **Step 3: Implement.**
- [ ] **Step 4: Run** `bash tests/run-all.sh test-android-sdk test-env-file test-tool-config-mounts` — `0 failure(s)`.
- [ ] **Step 5: Demonstrate** — remove the arch check; the aarch64 case FAILs. Restore.
- [ ] **Step 6: Commit** `feat(android): mount the SDK volume and set ANDROID_HOME at launch`.

### Task 5: `android-sdk-reconcile.sh`

**Files:**
- Create: `android-sdk-reconcile.sh` (in-container; no bash floor, like `rvm-reconcile.sh`), executable
- Modify: `shared-files.sh` (beside `rvm-reconcile.sh`), `tests/test-sync-project.sh` (`expected_shared_files`), `tests/test-bash-floor.sh` (`in_container` list), `Dockerfile` (COPY + chmod next to `rvm-reconcile.sh`)
- Create: `tests/test-android-sdk-reconcile.sh` — modelled on `tests/test-rvm-reconcile.sh` (PATH isolation, a `nonet/curl`, a stub `flock` with `FLOCK_BUSY`/`FLOCK_HELD`), plus the real-flock cases of `tests/test-agent-tools-reconcile.sh:600-665`

**Interfaces:** Consumes env `HOME`, `ANDROID_HOME`, `AI_ANDROID_SDK_PACKAGES`, `AI_CONTAINERS_RECONCILE_LOCK_WAIT`. Produces `$ANDROID_HOME/cmdline-tools/latest/bin/sdkmanager`, `$ANDROID_HOME/platform-tools/adb`, `$ANDROID_HOME/licenses/android-sdk-license`, log lines `[android-sdk-reconcile] …` ending `done.`; Task 6 consumes the paths.

Order: lock → tools (bootstrap or upgrade) → licences (`sdkmanager --licenses < <(yes)`; success = the licence file exists) → each of `platform-tools` and the packages (present when `<path with ; as />/package.xml` exists; else `sdkmanager --install "<pkg>"`; a failure is `FAILED: <pkg> …` and the rest continue) → `done.`

- [ ] **Step 1: Failing tests.** The fake zip holds `cmdline-tools/bin/sdkmanager` (a stub that logs its argv, writes `licenses/android-sdk-license` on `--licenses`, creates `<path>/package.xml` on `--install`, fails for names in `STUB_FAIL_PKGS`) and `cmdline-tools/source.properties` (`Pkg.Revision=24.0`); the fake curl copies it to `-o` and logs the URL; the script copy under test has its SHA-256 line rewritten to the fake zip's.
  - empty volume: one download from the pinned URL, `latest/bin/sdkmanager` exists, licences file exists, `platform-tools/package.xml` exists, last line `done.`, rc 0
  - second run: no download, no `--install`, `done.`
  - `AI_ANDROID_SDK_PACKAGES="ndk;27.1.12297006 cmake;3.22.1"`: both installed; with `STUB_FAIL_PKGS=cmake;3.22.1`: `FAILED: cmake;3.22.1`, the ndk still installed, rc 0
  - installed `Pkg.Revision=23.0`: replaced (download happens, revision now 24.0); installed `25.0`: kept, no download (Review Focus 2)
  - checksum mismatch (the shipped pin, untouched): `FAILED:` naming the checksum, no `latest`, rc 0; curl failing (rc 22): `FAILED:` naming the download, rc 0; a zip without `cmdline-tools/bin/sdkmanager`: `FAILED:`; in each, a pre-existing `latest` at 23.0 is still there afterwards and no `.cmdline-tools.*` temp dir is left (Review Focus 1, 3)
  - lock: busy → the waiting message then proceeds; held → `still held`, no download, rc 0; `AI_CONTAINERS_RECONCILE_LOCK_WAIT=7; x` → falls back; lock path a symlink, a FIFO, a directory → refused with a NOTE, rc 0; real flock: a held lock with wait 1 → no download; fd 9 not inherited (a stub that leaves `sleep 30 &` behind, then `flock -n` succeeds)
  - `ANDROID_HOME` unset → exit 0, nothing done
  - static: the shipped script's URL and SHA-256 equal Global Constraints' values; `curl -fsSL --retry 5 --retry-delay 2 --retry-all-errors`; no `| grep -q`
- [ ] **Step 2: Run** `bash tests/run-all.sh test-android-sdk-reconcile` — FAIL (no script).
- [ ] **Step 3: Implement** the script and the shared-file, floor and Dockerfile wiring.
- [ ] **Step 4: Run** `bash tests/run-all.sh test-android-sdk-reconcile test-sync-project test-bash-floor test-shared-files-parity test-exec-bits test-grep-q-pipelines test-build-fetch-retry` — `0 failure(s)`.
- [ ] **Step 5: Demonstrate** — make the swap `rm -rf latest` before verifying the new tree; the "failed download leaves 23.0 intact" case FAILs. Restore.
- [ ] **Step 6: Commit** `feat(android): android-sdk-reconcile.sh installs the SDK into the group volume`.

### Task 6: Entrypoint wiring

**Files:**
- Modify: `entrypoint.sh` — `chown_android_sdk_root` (root, non-recursive chown of `$ANDROID_HOME`, as `chown_rvm_root`), `run_android_sdk_reconcile` (as `run_ruby_reconcile`: only when `ANDROID_HOME` is set and the script is executable; `env HOME=… ANDROID_HOME=… AI_ANDROID_SDK_PACKAGES=…`; `|| true`), `link_android_sdk` (root: `ln -sfn` into `/usr/local/bin` for `sdkmanager`, `avdmanager` from `cmdline-tools/latest/bin` and `adb` from `platform-tools`, each only when its target is executable and the destination is not a directory). Called in all three modes right after `link_default_ruby`: `chown_android_sdk_root; run_android_sdk_reconcile; link_android_sdk`.
- Modify: `tests/test-entrypoint-wiring.sh` — order assertions in all three modes; `link_android_sdk` follows `run_android_sdk_reconcile`; both precede `run_agent_tools_reconcile`

- [ ] **Step 1: Failing tests** (the order checks, and a function-level test of `link_android_sdk` against a temp `ANDROID_HOME` and a temp bin dir, if `test-entrypoint-wiring.sh` already sources functions that way; otherwise grep shape as `test-rvm-volume.sh` does for `chown_rvm_root`).
- [ ] **Step 2: Run** `bash tests/run-all.sh test-entrypoint-wiring` — FAIL.
- [ ] **Step 3: Implement.**
- [ ] **Step 4: Run** `bash tests/run-all.sh test-entrypoint-wiring test-android-sdk test-android-sdk-reconcile` — `0 failure(s)`.
- [ ] **Step 5: Commit** `feat(android): the entrypoint installs and links the SDK at start`.

### Task 7: Integration variant, case and mutations

**Files:**
- Modify: `tests/integration/run.sh` — `KNOWN_VARIANTS` gains `android`; `variant_overrides android` → `openjdk=${IT_JDK17_VERSION} android-sdk=ON expo=ON`, `IT_JDK17_VERSION="${IT_JDK17_VERSION:-17.0.21.1+2}"` (SDKMAN's only Temurin 17 on 2026-12-11); `tests/test-integration-runner.sh` pattern
- Create: `tests/integration/cases/830-android-sdk-bootstraps.sh` — `tags: packages slow needs-external`, `requires: docker launcher netadmin external`, `image: android`, `timeout: 1800`; `skip` unless `uname -m` is `x86_64`
- Create: `tests/integration/mutations/830-android-sdk-bad-checksum.patch` (one hex digit of the pinned SHA-256 changed) and `831-android-sdk-not-linked.patch` (`link_android_sdk` call removed from the restricted branch)

Assertions (restricted, `agent_exec` = non-login): 1. `docker logs` holds `[android-sdk-reconcile] done.` and no `FAILED:`; 2. `printf %s "$ANDROID_HOME"` is `$HOME/Android/Sdk`, and `ANDROID_SDK_ROOT` is unset; 3. `sdkmanager --version` prints `24.0` and `adb version` runs, in a non-login shell; 4. the licence file exists; 5. a second container in the same group logs no download (`downloading` absent) and still has `sdkmanager`.

- [ ] **Step 1:** variants + runner test; `bash tests/run-all.sh test-integration-runner test-mutations` — `0 failure(s)` (after Step 2's files exist).
- [ ] **Step 2:** the case and patches; commit them before demonstrating (the demonstrator needs a clean tree — PHP plan's ruling).
- [ ] **Step 3: Run** `./tests/integration/run.sh --cases 830-android-sdk-bootstraps` — PASS, every assertion.
- [ ] **Step 4: Demonstrate** `bash tests/integration/demonstrate-needs-rebuild.sh 830 831` — both DEMONSTRATED.
- [ ] **Step 5: Commit** `test(android): integration case 830 on an android variant, with mutations`.

### Task 8: Measure on a real Expo app; complete the fragments

No code beyond the two fragments. A temporary, uncommitted harness case (as the PHP plan's Task 6) on the `android` image, `launcher_up discovery`, with the app copied in by `git archive HEAD` (tracked files only):

- [ ] **Step 1:** in discovery mode: the start's bootstrap (time it from `docker logs`), `npm ci`, `npx expo prebuild --platform android --no-install`, `cd android && ./gradlew assembleDebug --no-daemon`, `npx expo install --check`, `npx expo-doctor`, `CI=1 timeout 60 npx expo start`; then `extract-discovery.sh` on the capture. Record every host, `du -sh` of the volume after bootstrap and after the build, and whether AGP fetched the platform, build-tools, NDK and CMake itself.
- [ ] **Step 2:** put the measured hosts in `android-sdk.txt` (SDK and Gradle/AGP) and `expo.txt` (Expo CLI) with one comment each; a shared host such as `storage.googleapis.com` is listed and called broad (D11). Update Task 2's assertions for any host the tests name.
- [ ] **Step 3:** rebuild the variant, then the same app in `restricted` mode: `./gradlew assembleDebug` produces `android/app/build/outputs/apk/debug/app-debug.apk`. If it does not, add the missing host and repeat.
- [ ] **Step 4:** delete the temporary case; `bash tests/run-all.sh test-allowlists` — `0 failure(s)`; commit `feat(android): measured hosts for the Android SDK and Expo fragments`.

### Task 9: Documentation, changelog, PR

**Files:** Create `docs/components/android-sdk.md` (keys; volume lifecycle — first start, survival, `group.sh rm`/`gc`; the licence sentence; what installs when, and Task 8's AGP finding; `android-sdk-packages`; memory; Platforms (D15); out of scope; disk and first-start time from Task 8) and `docs/components/expo.md` (allowlist-only; the measured hosts and the broad one; no EAS and why; "Running the app on a phone", the host-side workflow of the spec's Documentation section). Modify `sandbox.conf` (Cost lines), `docs/components/README.md` (links), `AGENTS.md` (component list; a paragraph after php's), `docs/overview.md`, `docs/repos-and-mounts.md` (a mount-table row after the rvm row), `docs/groups.md` (the Group layout paragraph where the rvm volume is described — "What survives a restart" has no rvm lines), `CHANGELOG.md` (`## Unreleased` → `### Added`).

- [ ] **Step 1:** write them.
- [ ] **Step 2: Run** `bash tests/run-all.sh test-docs test-android-sdk` and `PHASES=7 bash verify-on-host.sh` — `0 failure(s)`, lint PASSED. Then the full `bash tests/run-all.sh` once (the PHP run found two lint failures only the full suite saw).
- [ ] **Step 3:** `git diff main..HEAD | grep -iE '<client names>'` and the same on `git log main..HEAD --format=%B` — nothing.
- [ ] **Step 4: Commit** `docs(android): component pages, AGENTS.md, overview, mounts, groups and changelog`.
- [ ] **Step 5:** push and open the PR (after asking), body with Task 8's measurements and the APK evidence; any deferred finding goes in the body as a checklist with a decision point.
