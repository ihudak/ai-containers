# ffmpeg and tesseract in the image (`ffmpeg=`, `tesseract=`, `tesseract-languages=`)

**Status:** approved 2026-12-11 (short design: a small change)
**Scope:** the third of the follow-ups agreed on 2026-12-10, after PHP and the
Android SDK. One PR.

## Intent

A Python service that shells out to `ffmpeg` (through pydub, for speech audio)
and to `tesseract` (through pytesseract, for OCR in several languages) cannot
run its tests in an ai-container today: neither binary is in the image, and
nothing in a running container can install them (`entrypoint.sh` drops root for
good). Its production image installs Ubuntu's `ffmpeg`, `tesseract-ocr` and one
extra language pack; the sandbox should be able to match that.

## Goals, non-goals

- `ffmpeg=ON` gives `ffmpeg` and `ffprobe`; `tesseract=ON` gives `tesseract`
  with English and orientation detection; `tesseract-languages=` adds language
  packs by tesseract's own codes. Restricted mode needs nothing: neither tool
  downloads at run time.
- Not: pinned or self-compiled versions (Ubuntu 24.04's ffmpeg 6.1 and
  tesseract 5.3 are what production uses), GPU acceleration, other OCR engines,
  or the Python bindings (pytesseract, pydub are the project's own packages).

## Approaches

1. **Named keys, with a language list — chosen.** As `imagemagick=`: build-time
   apt, after the cleanup purge. The list follows `php-extensions=`: names
   validated by `build.sh`, each checked for by name in the layer before the
   install, so a wrong code fails the build saying which.
2. A generic `apt-packages=` key. Covers anything, but drops the named, checked
   components this repository is built on, and a typo surfaces as apt's error.
   Rejected.
3. Both tools always in the image. About 300 MB for every project. Rejected.

## Decisions

| # | Decision |
|---|---|
| D1 | `ffmpeg=ON \| OFF`: Ubuntu's `ffmpeg`, `--no-install-recommends`. |
| D2 | `tesseract=ON \| OFF`: Ubuntu's `tesseract-ocr`, which brings `eng` and `osd`. |
| D3 | `tesseract-languages=<code>[,<code>…]`: each installs `tesseract-ocr-<code>`. Codes match `^[a-z][a-z0-9_-]*$` (`deu`, `chi_sim`, `script-latn`), split without glob expansion; refused without `tesseract=ON`; checked with `apt-cache show` before the install, failing with the code. `eng`/`osd` in the list are harmless. |
| D4 | Build args are emitted **only when ON** (`INSTALL_FFMPEG=1`, `INSTALL_TESSERACT=1`, `TESSERACT_LANGUAGES=<space-separated>`), never `=0`: adding them to the always-emitted boolean list would change every existing project's config digest. |
| D5 | One layer each, after the cleanup purge, like `imagemagick=`; no allowlist change; no schema bump. |
| D6 | Folded in (recorded follow-up): rename the Dockerfile's `ARG SURY_PHP_KEY_FPR` to `SURY_PHP_FINGERPRINT`. BuildKit's `SecretsUsedInArgOrEnv` check reads `KEY` in the name and warns on every pinned-PHP build, though the value is a public fingerprint. |

## Testing

Per step, the hermetic tests the step touches (`tests/test-media-tools.sh`:
validation, build args, layer shape; `tests/test-php.sh` for D6). Once at the
end: the `services` integration variant gains `ffmpeg=ON tesseract=ON
tesseract-languages=deu,lat`, and a case proves `ffmpeg` encodes and `ffprobe`
reads back a generated tone, `tesseract --list-langs` lists eng, osd, deu and lat,
and `tesseract` reads the words of a fixture image — each seen failing through a
mutation patch. CI runs the rest.

## Documentation

`docs/components/media-tools.md` (keys, languages and where to find codes, the
image cost), `sandbox.conf` blocks, `docs/components/README.md` rows, `AGENTS.md`,
`docs/overview.md`, `CHANGELOG.md`; `php.md` and `AGENTS.md` for D6's rename.

## Left to the builder

Case number, fixture image, error wording in the existing style.
