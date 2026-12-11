# Android SDK in a group volume (`android-sdk=`), and Expo's hosts (`expo=`)

**Status:** approved 2026-12-10
**Scope of this spec:** the second of three follow-ups agreed on 2026-12-10, after
PHP (`2026-12-10-php-component-design.md`) and before ffmpeg/tesseract. One PR.

## The problem

A React Native / Expo app can be edited and unit-tested in an ai-container today
(Node, npm, Jest, Stryker and `tsc` all work), but its Android build cannot run:
there is no Android SDK, NDK or CMake, and Google's download hosts are not
allowlisted. `expo start` and `eas build` also reach Expo's servers, which are not
allowlisted either. So the agent cannot check that a change to native code, a
native dependency or the Expo/React Native version still builds.

The case that prompted this: an Expo SDK 54 app (React Native 0.81, new
architecture on, `minSdkVersion` 26, Gradle 8.14 wrapper) that has to keep
building for Android while its JavaScript is refactored and its dependencies are
upgraded.

## Goals

- `android-sdk=ON` plus a JDK gives every container an Android SDK at
  `ANDROID_HOME`, with `sdkmanager` and `adb` on `PATH`, so `./gradlew
  assembleDebug` can build an APK in `restricted` mode. *(Builder-check call:
  `npx expo run:android` is not a build path here, because it stops when no
  device or emulator is connected.)*
- The SDK lives in a **per-group Docker volume**, like `~/.rvm`: the first start
  downloads it, later starts find it, and it survives container restarts, image
  rebuilds and `sync-to-projects.sh`. Every project in the group shares it.
- Gradle can install whatever exact platform, build-tools, NDK and CMake a
  project pins, at build time, without a rebuild, because the agent owns the SDK.
- `expo=ON` allowlists what `expo start`, `npx expo install`, `expo prebuild`
  and `expo doctor` need, with or without `android-sdk`.
- A failure to install never blocks the shell.

## Non-goals

- **An emulator.** No KVM and no display in the container.
- **Installing onto a device** (USB, or `adb` over Wi-Fi to a LAN address).
- **iOS.** Needs macOS, or Expo's cloud builds run by a person from the host.
- **Expo account credentials in the container** (user's decision, 2026-12-10).
  Whoever holds an Expo login can push over-the-air updates to production users
  and submit to the stores, and the allowlist cannot tell that apart from a
  build. So `eas build`/`eas update`/`eas submit` are run from the host.
  Forwarding a host `EXPO_TOKEN` (as `GITHUB_PERSONAL_ACCESS_TOKEN` is) is a
  possible later, separate change.
- **A phone connecting to the container's Metro** (Expo Go or a dev build).
  Postponed (user's decision, 2026-12-10): it needs port publishing, a host LAN
  address advertised in place of the container's, and measurement through WSL2's
  NAT and Colima. The docs describe the host-side workflow instead (see
  Documentation).
- **ARM hosts** (Apple silicon, ARM Linux, Windows on ARM): see D15.
- **Baking any of the SDK into the image.** That was approach 1 below, rejected.
- **Expo's tunnel mode** (ngrok).
- **Pruning old SDK packages.** Like Ruby versions, packages accumulate in the
  volume; removing them is `sdkmanager --uninstall` by hand, or deleting the
  volume.

## Approaches considered

1. **Baked into the image at build time.** Ready at start, but about 3 GB more
   image, versions fixed at build time, and Gradle cannot add the exact NDK or
   build-tools a project pins (the SDK would be root's), so each React Native or
   Expo upgrade means a config edit and a rebuild.
2. **Installed at container start into a per-group volume — chosen.** The rvm
   pattern the repository already has: one download per group, instant later
   starts, and Gradle installs what each project pins. Costs a slower first
   start and first build, and Google's hosts on the allowlist, which Gradle needs
   for its dependencies anyway.
3. **No SDK; Expo cloud builds only.** No image cost and the only route to iOS,
   but it needs the client's Expo account, each build waits in Expo's queue, and
   the agent cannot iterate on a native build error. Rejected; cloud builds stay
   a host-side activity (see Non-goals).

## Decisions

| # | Decision | Why |
|---|---|---|
| D1 | `android-sdk=ON \| OFF`. `build.sh` refuses `ON` unless a JDK is configured (`openjdk`, `graalvm-ce` or `graalvm-oracle` has a version), and the message suggests `openjdk=17.0.<n>`. | The Android Gradle Plugin needs a JDK; Expo SDK 54 / RN 0.81 document 17. |
| D2 | A Docker named volume per group, named as the rvm one is (`ai-containers-android-sdk-<group>`, or `$REPO_VOLUME_PREFIX-android-sdk-<group>`), labelled the same way, created on first use, mounted only while the key is on. Mount point `~/Android/Sdk` (Android Studio's Linux default, which React Native's and Expo's docs assume). `group.sh gc` treats an orphaned one as it treats an orphaned rvm volume. | Same lifecycle the user already knows from Ruby; a volume, not a bind mount, for macOS speed. |
| D3 | `ANDROID_HOME=~/Android/Sdk` in the container's environment; `cmdline-tools/latest/bin` and `platform-tools` resolve in login **and** non-login shells (the way `link-default-ruby.sh` makes `ruby` resolve). `ANDROID_SDK_ROOT` is not set. | `docker exec … bash -c "./gradlew …"` must work too; `ANDROID_SDK_ROOT` is deprecated and a mismatch with `ANDROID_HOME` makes AGP fail. |
| D4 | A reconcile script, `android-sdk-reconcile.sh`, runs as the sandbox user at start, after the firewall, modelled on `rvm-reconcile.sh`: a bounded `flock` in the volume, a lock path that is a link or not a regular file is refused, fd closed for children, a `FAILED:` line and a normal shell on any failure. | The rvm reconcile's hardening (bugs review RT-17 and others) applies as is. |
| D5 | **Bootstrap**, only when the volume has no `cmdline-tools/latest`: download Google's command-line tools zip for Linux at a revision pinned in this repository, verify it against a SHA-256 pinned beside it, unpack to `cmdline-tools/latest`. The pin lives where the nvm pin does (a Dockerfile `ARG` passed into the container, or a file the image carries). Bumping it is a one-line PR; an update workflow like `update-nvm-version.yml` is a later nicety, not in scope. *(Builder-check call:)* a bump reaches existing volumes too: when the installed revision is older than the pin, the reconcile replaces `cmdline-tools/latest` in place under the lock, after the same checksum check; it never moves a newer one back. | A download verified against a value in the repository, not one fetched beside it. |
| D6 | **Licences:** the reconcile runs `sdkmanager --licenses` non-interactively, accepting all. Turning the key on is the user's acceptance of Google's Android SDK licence terms; `sandbox.conf` and `docs/components/android-sdk.md` say so in those words. | Nothing else can accept them in the container, and AGP's on-demand installs need them accepted. |
| D7 | **Installed at first start:** command-line tools and `platform-tools` only (about 200 MB). Everything else (platform, build-tools, NDK, CMake) is installed by the Android Gradle Plugin on the first build, at the versions the project pins. | Keeps the first start short and nothing in this repo has to track Android API levels. |
| D8 | `android-sdk-packages=<pkg>[,<pkg>…]`: optional, `sdkmanager` package paths (`ndk;27.1.12297006`, `platforms;android-36`, `cmake;3.22.1`) that the reconcile installs additively at start. Validated by `build.sh` against `sdkmanager`'s path syntax (`[A-Za-z0-9._;-]+`); a package `sdkmanager` does not know fails that package with a `FAILED:` line, not the start. Set without `android-sdk=ON`: refused. | For a team that would rather pay the NDK download at start than in the first build, or for a package AGP does not fetch on its own (see To measure). |
| D9 | New allowlist fragment `allowlist-domains.d/android-sdk.txt`, included when `android-sdk` is on: Google's SDK repository and Maven hosts (`dl.google.com`, `maven.google.com`, and the redirect/CDN hosts measured in discovery mode). `openjdk.txt` already covers Maven Central and the Gradle hosts. | Bootstrap, AGP's on-demand installs and Google's Maven artifacts, in `restricted` mode. |
| D10 | `expo=ON \| OFF`: an allowlist-only key, fragment `allowlist-domains.d/expo.txt`, with the hosts `expo start`, `npx expo install`, `expo prebuild` and `expo doctor` reach without a login, measured in discovery mode. EAS hosts are not added (no credentials in the container). Nothing is installed: `npx expo` comes from the project. | Useful without Android (web, `expo start`, dependency upgrades). |
| D11 | *(Revised after the builder check.)* A measured Expo destination that is a shared cloud-storage domain (for example `storage.googleapis.com`) **is** listed in `expo.txt`, and `docs/components/expo.md` names it as broad and says what it opens up. | The original rule protected nothing: `claude-code.txt` (on by default) and `gemini.txt` already list `storage.googleapis.com`, and `go.txt` lists `dl.google.com`. Revisiting those fragments is out of scope. |
| D12 | Gradle's caches need nothing new: `sandbox.sh` already mounts the group's `~/.gradle` and `~/.m2` whenever a JDK key is set, which D1 makes true. | Existing behaviour. |
| D13 | Docs recommend `CONTAINER_MEMORY` of at least 6–8 GB for Android builds and a Gradle heap set in the project's `gradle.properties`; `sandbox.sh` prints a `NOTE:` at launch when `android-sdk=ON` and the memory limit is under 6 GB. | Gradle plus the Kotlin daemon plus the NDK toolchain fail on the default limit with an out-of-memory kill that names nothing useful. |
| D14 | New keys only, no schema bump. | AGENTS.md "Schema changes to sandbox.conf". |
| D15 | **x86-64 only, and ARM warns instead of failing.** Google ships the Linux SDK's native tools (`platform-tools`/`adb`, build-tools, CMake, NDK 27, AGP's `aapt2`, React Native's `hermesc`) for x86-64 only, so on any arm64 image (Apple silicon, ARM Linux, Windows on ARM) a build cannot work. There, `android-sdk=ON` (and `android-sdk-packages`) neither fails the build nor the start: `build.sh` prints a `WARNING:` naming the architecture, and each launch prints one `WARNING:` line and neither mounts the volume nor runs the reconcile. Everything else in the container works. The `sandbox.conf` block says "x86-64 hosts only" and what ARM gets; `docs/components/android-sdk.md` has a Platforms section saying the same and pointing ARM users at building on the host. *(The user asked for this to be documented properly and doubted that failing was right; warn-and-skip is my call.)* | A team shares one `sandbox.conf`; refusing would force per-machine configs on a mixed team, while a warning lets the same file serve everyone. |

**Correction to D6 (2026-12-11, measured):** from command-line tools 24.0,
`sdkmanager` is a wrapper of the new "Android CLI": `--licenses` is a no-op,
and the licence is written by the first install run with `yes` on its stdin.
The reconcile installs first and checks the licence file, keeping `--licenses`
only as the fallback for older tools. The same change makes `sdkmanager
--version` print the CLI's version, so the integration case checks the
installed revision from `source.properties` and runs `sdkmanager
--list_installed` instead (the Testing section's `--version`); and run through a
symlink, sdkmanager cannot find the SDK, so the entrypoint writes exec
launchers rather than links (D3).

**Correction to D13 (2026-12-11, measured):** "at least 6–8 GB" is too little
for a React Native app with native code. A cold `./gradlew assembleDebug` of an
Expo SDK 54 app (React Native 0.81, new architecture) on 4 CPUs was OOM-killed
in the container's memory cgroup at 8 GB after 48 minutes (clang++ triggered
it, the Gradle daemon died), and built at 16 GB in 34 minutes. The launch NOTE
now fires under 16 GB and the docs recommend 16 GB.

## To measure while building (results go in the docs)

- **What AGP installs on its own.** With only D7's packages present and
  licences accepted, whether `./gradlew assembleDebug` of the motivating app
  installs its platform, build-tools, NDK and CMake by itself. If the NDK or
  CMake is not fetched, the docs say to list it in `android-sdk-packages=`.
- **The exact host lists** for D9 and D10: one discovery-mode session doing a
  cold bootstrap, a cold `assembleDebug`, `expo start`, `npx expo install`,
  `expo prebuild` and `expo doctor`, then `extract-discovery.sh`. The nightly
  DNS check then covers both fragments.
- **Disk:** the volume after bootstrap, and after the first build; the image
  cost, which should be nothing.
- **First-start time** for the bootstrap on this machine.

## Testing (and when the long suites run)

Same cadence as the PHP spec: per step, only the hermetic tests the step touches
plus the demonstration that the new assertion fails when its line is broken;
once at the end, the integration cases and one real build; then the PR, where CI
runs the rest. A full local `verify-on-host.sh` only if CI fails in a way that
needs reproducing.

- **Hermetic:** `build.sh` refuses `android-sdk=ON` without a JDK, refuses
  `android-sdk-packages` without `android-sdk`, refuses a malformed package path;
  each fragment is in the generated allowlist if and only if its key is on;
  `sandbox.sh` mounts the volume at `~/Android/Sdk` and sets `ANDROID_HOME` only
  when the key is on (against the fake docker of `tests/lib-fake-docker-volume.sh`);
  on a faked arm64 architecture, `build.sh` and `sandbox.sh` warn, exit 0, and
  neither mount the volume nor run the reconcile;
  `android-sdk-reconcile.sh` against stubbed `curl`/`sdkmanager`: bootstraps once,
  is a no-op on a bootstrapped volume, refuses a checksum mismatch, installs
  `android-sdk-packages` additively, logs `FAILED:` and exits 0 on failure,
  honours the lock rules (mirroring `tests/test-rvm-reconcile.sh`).
- **Integration** (tagged as needing external network, so it runs nightly, not
  in the PR fast tier; it requires an x86-64 host and skips elsewhere): a container with `android-sdk=ON` and `openjdk=17.x`
  bootstraps; `sdkmanager --version` and `adb version` run in a non-login shell;
  a second start does not download again. Seen failing via a mutation patch
  (for example, a wrong pinned checksum).
- **End to end, once, by hand:** `./gradlew assembleDebug` of the motivating
  app in `restricted` mode produces an APK; recorded in the PR.

## Documentation

- `docs/components/android-sdk.md` and `docs/components/expo.md` (new): keys,
  volume lifecycle (first start, survival, removal), licence acceptance, what
  installs when, memory, the Platforms section (D15), the out-of-scope list, the
  broad-host note.
- **"Running the app on a phone"** in `expo.md`: the host-side workflow. The
  project directory is the same files on the host and in the container, so the
  agent edits and tests in the container while a person runs `npx expo start`
  on the host, where the phone connects and Metro reloads on the agent's edits.
  An APK built in the container (`android/app/build/outputs/apk/...`) is
  installed from the host with `adb install`. Notes: run `npm ci` on one side at
  a time; on a Linux host, including WSL2, the container's `node_modules` work
  unchanged, but on a macOS host native modules differ, so reinstall there; on
  WSL2 a phone on the LAN reaches Metro only with WSL's mirrored networking or
  `expo start --tunnel`. EAS commands run from the host too.
- `sandbox.conf` blocks; `AGENTS.md` list and paragraph; `docs/components/README.md`;
  `docs/overview.md`; `docs/repos-and-mounts.md` mount table (the new volume);
  `docs/groups.md` "What survives a restart"; `CHANGELOG.md` Unreleased.

## Left to the builder

- Whether the volume code shares `rvm_volume_ensure`'s implementation or the
  generic group-volume helper, and how `group.sh gc` learns the new name.
- Where the pinned revision and checksum live (D5 names the two acceptable places).
- Case numbers, fixture contents, error wording in the existing style.
