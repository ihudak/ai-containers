# Expo — the Expo CLI in restricted mode

```bash
expo=ON    # allowlist what the Expo CLI reaches without a login
```

An allowlist-only key: nothing is installed (`npx expo` comes from the project's `node_modules`). With it on, `npx expo prebuild`, `npx expo start`, `npx expo install` and `npx expo-doctor` work in restricted mode, and so does the Gradle build of the `android/` directory `prebuild` generates (measured on an Expo SDK 58 app from a cold group, 2026-12-12). It is useful with or without [`android-sdk`](android-sdk.md) — dependency upgrades and `expo start` need no SDK.

## What it allows

`allowlist-domains.d/expo.txt`, measured in discovery mode on an Expo SDK 54 app with `expo start`, `expo install --check` and `expo-doctor` (2026-12-11), and on an Expo SDK 58 app with `expo prebuild` and its Gradle build too (2026-12-12):

| Host | For |
|---|---|
| `exp.host`, `api.expo.dev`, `expo.dev` | Expo's API: SDK versions, the dependency map `npx expo install` uses, `expo start`'s manifests |
| `reactnative.directory` | React Native Directory, which `expo-doctor` checks the project's packages against |
| `www.jitpack.io` | JitPack, a Maven repository: the `android/build.gradle` that `npx expo prebuild` generates lists it after Google's and Maven Central, and the measured Gradle build reached it |

npm's registry, GitHub and Google's hosts come from other fragments. No shared cloud-storage host was needed.

**Expo's telemetry gets out in restricted mode too.** The Expo CLI reports each command it runs to `cdp.expo.dev`. That host is not listed, but it shares its addresses with `expo.dev` and `api.expo.dev`, and the firewall allows by address, so the reports go through (measured: nothing was blocked for it). To stop them, set `EXPO_NO_TELEMETRY=1` in the project's `container.env`.

**No EAS host is listed, on purpose.** Whoever holds an Expo login can push over-the-air updates to production users and submit to the stores, and an allowlist cannot tell that apart from a build. So `eas build`, `eas update` and `eas submit` run from the host, and no Expo credentials go into the container.

## Running the app on a phone

The container builds and tests; a phone talks to the host. The project directory is the same files on the host and in the container, so:

1. The agent edits and runs the tests (`npm test`, `npx tsc`, `./gradlew assembleDebug`) in the container.
2. A person runs `npx expo start` **on the host**; the phone (Expo Go or a development build) connects to it, and Metro reloads on the agent's edits, since they are the same files.
3. An APK built in the container (`android/app/build/outputs/apk/debug/app-debug.apk`) is installed from the host: `adb install …`.

Notes:

- Run `npm ci` on one side at a time: both write the same `node_modules`. On a Linux host, WSL2 included, the container's `node_modules` work on the host unchanged; on a macOS host native modules differ, so reinstall there.
- On WSL2 a phone on the LAN reaches the host's Metro only with WSL's mirrored networking mode, or with `npx expo start --tunnel`.
- A phone connecting to Metro **in** the container is not supported: it needs ports published and the host's LAN address advertised in place of the container's.

## Cost

Nothing: five allowlist lines and no image change beyond the allowlist itself, which a `./build.sh` bakes in. Rebuild after turning the key on or off; a launch in between warns that the image was not built from the build-time settings in `sandbox.conf`.

---

[← Components](README.md) · [Documentation index](../README.md)
