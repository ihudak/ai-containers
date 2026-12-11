# ffmpeg and tesseract Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** `ffmpeg=ON`, `tesseract=ON` and `tesseract-languages=` bake Ubuntu's ffmpeg and tesseract (with chosen language packs) into the image.

**Architecture:** As `imagemagick=`: build-time apt layers after the cleanup purge, driven by build args `build.sh` emits only when a key is on; the language list validated in `build.sh` and checked by name in the layer, as `php-extensions=` is.

**Tech Stack:** bash, Dockerfile on `ubuntu:24.04`, apt; the hermetic tests and the integration harness.

**Spec:** `docs/superpowers/specs/2026-12-11-media-tools-design.md` (approved 2026-12-11).

## Global Constraints

- Keys: `ffmpeg=ON|OFF`, `tesseract=ON|OFF` (anything else refused by name: `<key> takes ON or OFF`); `tesseract-languages=<code>[,…]`, entries trimmed, split with `read` (no glob), each `^[a-z][a-z0-9_-]*$`, refused without `tesseract=ON` (`tesseract-languages is set but tesseract is off`).
- Build args only when on: `INSTALL_FFMPEG=1`, `INSTALL_TESSERACT=1`, `TESSERACT_LANGUAGES=<space-separated>` (only with tesseract on and a non-empty list). Never `=0`; not in `bool_mappings`.
- Layers: `apt-get install -y --no-install-recommends ffmpeg`; `tesseract-ocr` plus `tesseract-ocr-<code>` per language, each checked with `apt-cache show` first, failing `ERROR: tesseract-languages=<code>: no tesseract-ocr-<code> package in Ubuntu's archive (sandbox.conf).`; both after the cleanup purge, ending `rm -rf /var/lib/apt/lists/*` and a check that the binary runs.
- Rename `ARG SURY_PHP_KEY_FPR` → `SURY_PHP_FINGERPRINT` everywhere (spec D6).
- Testing cadence: per task the files named; integration once in Task 3; CI on the PR. Public repo: no client names.

## Review Focus

1. `tesseract-languages=deu, lat,` (blanks, trailing comma) and `DEU`. Expected: `deu lat`; capitals refused. Task 1.
2. A project that never sets the keys. Expected: its build args are byte-identical to before (no new `=0` args). Task 1.
3. A code Ubuntu has no pack for (`klingon`). Expected: the build fails naming it, before apt's own error. Task 2 (layer shape).
4. `tesseract-languages=eng`. Expected: accepted, installs (the pack exists, already present). Task 1/3.
5. `ffmpeg=ON` beside `imagemagick=ON`. Expected: both install (no conflict). Not exercised; reviewer checks the layers are independent.

---

### Task 1: Keys, validation, build args, the rename

**Files:** `build.sh` (`validate_config` after the android-free php blocks; `build_args_from_config` after the PHP args; a `tesseract_language_names` helper beside `php_extension_names`), `sandbox.conf` (blocks under `# ── Image + PDF tooling ──`, renamed `# ── Image, media, OCR and PDF tooling ──`, `Cost: measured before release.`), `docs/components/README.md` (rows in "Media and documents"), `tests/falsify/targets.conf` (`test-media-tools.sh` in build.sh's oracle list), `Dockerfile` + `tests/test-php.sh` + `docs/components/php.md` + `AGENTS.md` (the rename); create `tests/test-media-tools.sh` (scaffolding as `tests/test-php.sh`).

- [ ] **Step 1: Failing tests** — Part A: `ffmpeg=ON` → `INSTALL_FFMPEG=1`; `tesseract=ON` → `INSTALL_TESSERACT=1`; `tesseract=ON`+`tesseract-languages=deu, lat,` → `TESSERACT_LANGUAGES=deu lat`; `ffmpeg=OFF`, `tesseract=OFF`, `copilot=ON` → no `INSTALL_FFMPEG=`/`INSTALL_TESSERACT=`/`TESSERACT_LANGUAGES=` line at all (output non-empty); `tesseract-languages=deu*` → passed verbatim, never a file name. Part B: accepts `ffmpeg=ON`, `tesseract=OFF`, `tesseract=ON`+`tesseract-languages=chi_sim,script-latn,eng`; refuses `ffmpeg=yes` (`ffmpeg takes ON or OFF`), `tesseract=1`, `tesseract-languages=deu` alone, `DEU`, `deu fra`, `de*u`, `$(id)` (`tesseract-languages entry "<x>" is not a tesseract language code`). Part F: ships `ffmpeg=OFF`, `tesseract=OFF`, `tesseract-languages=`. test-php: `ARG SURY_PHP_FINGERPRINT=15058500A0235D97F5D10063B188E2B695BD4743` and `!= "$SURY_PHP_FINGERPRINT"`; no `SURY_PHP_KEY_FPR` anywhere in the repo.
- [ ] **Step 2: Run** `bash tests/run-all.sh test-media-tools test-php` — FAIL.
- [ ] **Step 3: Implement.**
- [ ] **Step 4: Run** `bash tests/run-all.sh test-media-tools test-php test-docs test-minimal-conf test-build-args test-validate-config` — `0 failure(s)`.
- [ ] **Step 5: Demonstrate** — emit `INSTALL_FFMPEG=0` when off; the `copilot=ON` case FAILs. Restore.
- [ ] **Step 6: Commit** `feat(media): ffmpeg=, tesseract= and tesseract-languages= keys; SURY_PHP_FINGERPRINT`.

### Task 2: The Dockerfile layers

**Files:** `Dockerfile` (`# ── Optional: ffmpeg ──` and `# ── Optional: tesseract OCR ──` directly after the ImageMagick layer, `ARG INSTALL_FFMPEG=0`, `ARG INSTALL_TESSERACT=0`, `ARG TESSERACT_LANGUAGES=`); `tests/test-media-tools.sh` Part E (layer shape, extracted as test-php does).

- [ ] **Step 1: Failing Part E** — ffmpeg: skip guard `if [ "$INSTALL_FFMPEG" = "1" ]`, `--no-install-recommends ffmpeg`, `ffmpeg -version` and `ffprobe -version` checked, lists dropped. tesseract: skip guard; `pkgs=(tesseract-ocr)`; `for code in $TESSERACT_LANGUAGES` with `apt-cache show "tesseract-ocr-${code}"` before the install and the error text of Global Constraints; `tesseract --list-langs` checked; lists dropped. Both layers after the cleanup purge (line order).
- [ ] **Step 2: Run** `bash tests/run-all.sh test-media-tools` — FAIL. **Step 3: Implement.** **Step 4: Run** `bash tests/run-all.sh test-media-tools test-build-fetch-retry test-grep-q-pipelines` — `0 failure(s)`. **Step 5: Commit** `feat(media): Dockerfile layers for ffmpeg and tesseract`.

### Task 3: Integration, docs, PR

**Files:** `tests/integration/run.sh` (`services` += ` ffmpeg=ON tesseract=ON tesseract-languages=deu,lat`) and `tests/test-integration-runner.sh`; fixture `tests/integration/fixtures/ocr-hello.png` (black "HELLO SANDBOX" on white, DejaVu Sans 48 pt, made once with ImageMagick in a throwaway `ubuntu:24.04` container); case `tests/integration/cases/840-media-tools-run.sh` (`image: services`, `tags: packages slow`, `requires: docker launcher netadmin`); mutations `840-media-no-ffmpeg.patch` (ffmpeg layer skipped), `841-media-languages-dropped.patch` (the language loop adds nothing); `docs/components/media-tools.md`, `sandbox.conf` Cost lines, `AGENTS.md`, `docs/overview.md`, `CHANGELOG.md`.

Case assertions (restricted, non-login): 1. `ffmpeg -f lavfi -i sine=frequency=440:duration=1 -y <tmp>/t.wav` succeeds and `ffprobe -v error -show_entries format=duration -of csv=p=0` reads `1.0…`; 2. `tesseract --list-langs` lists `eng`, `osd`, `deu`, `lat`; 3. `tesseract <fixture> stdout` contains `HELLO` and `SANDBOX`.

- [ ] **Step 1:** variant + runner test; `bash tests/run-all.sh test-integration-runner test-minimal-conf`.
- [ ] **Step 2:** fixture, case, patches; commit before demonstrating.
- [ ] **Step 3:** `./tests/integration/run.sh --cases 820-php-runs,828-php-packagist-reachable,840-media-tools-run` (820/828 share the variant) — PASS; `bash tests/integration/demonstrate-needs-rebuild.sh 840 841` — both DEMONSTRATED. Image cost from `docker history`.
- [ ] **Step 4:** docs; `bash tests/run-all.sh test-docs test-media-tools`, `PHASES=7 bash verify-on-host.sh`; commit `docs(media): …`.
- [ ] **Step 5:** push and PR after asking; deferred findings as a checklist in the PR body.
