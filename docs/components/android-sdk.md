# Android SDK — build Android apps in the container

```bash
android-sdk=ON                 # an Android SDK for every container of the group
openjdk=17.0.21.1+2            # a JDK is required (any openjdk/graalvm version)
android-sdk-packages=          # optional: extra sdkmanager packages at start
```

Gives every container of a group an Android SDK, so the agent can check that a change to native code, a native dependency or the Expo / React Native version still builds: `cd android && ./gradlew assembleDebug` produces an APK, in restricted mode too. It is the build half of Android development; running the app on a phone stays on the host (see [Expo](expo.md#running-the-app-on-a-phone)).

## How it is installed

Nothing of the SDK is baked into the image. It lives in a Docker volume per group, `ai-containers-android-sdk-<group>` (with `REPO_VOLUME_PREFIX` set, its name starts with that), mounted at `~/Android/Sdk`, the path Android Studio, React Native's and Expo's docs assume, and `ANDROID_HOME` points there. (`ANDROID_SDK_ROOT` is deprecated and is not set.)

- **The first start** of a group downloads Google's command-line tools (a revision pinned in `android-sdk-reconcile.sh` and checked against the SHA-256 pinned beside it) and `platform-tools`, about 190 MB, in about 20 seconds. The shell opens after it; if the download fails, the start prints a `FAILED:` line and opens the shell anyway, and the next start tries again.
- **Later starts** find it in the volume and download nothing. Every project of the group shares it; it survives container restarts, image rebuilds and `sync-to-projects.sh`.
- **The first build** installs the rest — the platform, build-tools, NDK and CMake the project pins — through the Android Gradle Plugin, because the agent owns the SDK. Measured on a cold build of an Expo SDK 58 app (React Native 0.88, Gradle 9.4.1) on 2026-12-12: AGP fetched build-tools 36 and 37, `platforms;android-37.0`, NDK 27.1 and CMake 3.22.1 by itself, and the volume grew to 2.7 GB. Gradle's own caches go to the group's `~/.gradle` (4.9 GB after that build). An Expo SDK 54 app (React Native 0.81) fetched build-tools 35 and 36 and `platforms;android-36` instead, to the same sizes.
- **Upgrading Expo or React Native** needs nothing here: the next build fetches whatever the new version pins, as the SDK 58 build above did.
- **A newer pin** of the command-line tools (a later version of this repository) replaces the volume's older copy in place on the next start; a newer copy is never moved back.

`sdkmanager`, `avdmanager`, `adb` and `android` resolve in any shell, login or not (`docker exec … bash -c "./gradlew …"` included). From command-line tools 24.0, Google ships `sdkmanager` as a deprecated wrapper of the new **Android CLI**, `android` (`android sdk` replaces `sdkmanager`); both work. `sdkmanager --version` prints the CLI's version, not the tools'.

**Turning android-sdk on accepts Google's Android SDK licence terms** ([developer.android.com/studio/terms](https://developer.android.com/studio/terms)): the first start accepts them for the group's SDK, because nothing else in the container can, and the Android Gradle Plugin's own installs need them. With command-line tools 24.0 the licences are written by the first install (`sdkmanager --licenses` is a no-op there), so the ones accepted are those of what the start installs — `android-sdk-license`, which covers the platform, build-tools, NDK and CMake. A package under another licence (a preview platform, say) that the Android Gradle Plugin then cannot install: list it in `android-sdk-packages`, and the start accepts its licence.

## `android-sdk-packages=`

Extra `sdkmanager` package paths, comma-separated, installed at every start if missing: `android-sdk-packages=ndk;27.1.12297006,cmake;3.22.1`. You rarely need it — the Android Gradle Plugin fetched the NDK and CMake on its own in the build measured above — but it moves a download from the first build to the start, or installs a package AGP does not fetch. A package `sdkmanager` does not know is a `FAILED:` line at start; the others still install. Entries are `sdkmanager` paths (letters, digits, `.`, `_`, `;`, `-`); anything else is refused by `./build.sh`.

## Requirements

- **A JDK.** `./build.sh` refuses `android-sdk=ON` without one: set `openjdk=17.0.<n>` (React Native documents JDK 17 or newer; SDKMAN's Temurin 17 was `17.0.21.1+2` on 2026-12-11, and it built the Expo SDK 58 app above with Gradle 9.4.1).
- **Memory: 16 GB.** A React Native build compiles C++ with a compiler per CPU beside the Gradle and Kotlin daemons. Measured on 4 CPUs: at 8 GB the kernel killed the Gradle daemon of an Expo SDK 54 app's build after 48 minutes ("Gradle build daemon disappeared unexpectedly"); at 16 GB the same build finished in 34 minutes, and a cold build of an Expo SDK 58 app (four ABIs, a 300 MB debug APK) in 35 to 37 minutes, with no OOM kill. A launch under 16 GB says so. Set `CONTAINER_MEMORY=16g` (and `CONTAINER_MEMORY_SWAP=16g`) in `sandbox.env`. The Gradle heap is the project's own setting, `org.gradle.jvmargs=-Xmx…` in `android/gradle.properties` (the app measured used `-Xmx2048m`); with less memory to spare, fewer parallel workers (`org.gradle.workers.max=2`) also lower the peak.
- **Restricted mode** works once the image is rebuilt with the key on: `allowlist-domains.d/android-sdk.txt` allows Google's SDK and Maven host and React Native's Maven repository; Gradle, Maven Central and npm are already allowed; with [`expo=ON`](expo.md), JitPack (`www.jitpack.io`), which the `android/build.gradle` that `npx expo prebuild` generates lists. A repository your own project adds beyond those goes in `allowlist-domains.d/custom.txt`. Measured on 2026-12-12: from a cold group, `npm ci`, `npx expo prebuild` and `./gradlew assembleDebug` of an Expo SDK 58 app all passed in restricted mode. Two kinds of blocked connection needed nothing: `play.google.com`, which the SDK's first start reaches, and, during the build, `dl.google.com` on addresses the resolver no longer gave ([#464](https://github.com/ihudak/ai-containers/issues/464)). A launch after the key was flipped, before the rebuild, warns that the image was not built from the build-time settings in `sandbox.conf`.

## Platforms: x86-64 hosts only

Google ships the SDK's Linux tools — `adb`, build-tools, the NDK, CMake, `aapt2`, React Native's `hermesc` — for x86-64 alone. Where docker runs ARM images (Apple silicon, ARM Linux, Windows on ARM; it is the docker engine's architecture that counts, not the terminal's, so a shell running under Rosetta changes nothing) a build cannot work, so there `android-sdk=ON` neither fails the build nor the start: `./build.sh` prints a `WARNING:`, each launch prints one `WARNING:` line and starts without the SDK, and everything else in the container works. A team can share one `sandbox.conf`; build Android apps natively on an ARM machine. The JDK in `openjdk=` has to exist for ARM as well, or the build fails there: on 2026-12-31, SDKMAN had `17.0.21.1+2` for x86-64 alone, and `17.0.20.1+1` for ARM.

## Not included

- **An emulator** (no KVM, no display), and **installing onto a device** from the container.
- **iOS** (needs macOS).
- **Expo accounts** — `eas build`, `eas update`, `eas submit` — run them from the host, where the credentials are.

## Removing it

`./group.sh rm <group>` removes the group's Android SDK volume with its other volumes; `./group.sh gc` collects one whose group directory is gone; `./group.sh list` shows it in a table of its own. To start over, `docker volume rm ai-containers-android-sdk-<group>`: the next start bootstraps it again. Packages accumulate; `sdkmanager --uninstall <package>` removes one.

## Cost

Nothing in the image (one script). The group's volume: about 190 MB after the first start, about 2.7 GB after a first React Native build; plus Gradle's caches in the group's `~/.gradle`.

---

[← Components](README.md) · [Documentation index](../README.md)
