# ffmpeg and tesseract — audio/video conversion and OCR

```bash
ffmpeg=ON                          # Ubuntu 24.04's ffmpeg (6.1): ffmpeg and ffprobe
tesseract=ON                       # Ubuntu 24.04's tesseract OCR (5.3), with English
tesseract-languages=deu,fra,lat    # more language packs, by tesseract's codes
```

Bakes the two command-line tools that Python and Node libraries shell out to — pydub, moviepy and fluent-ffmpeg call `ffmpeg`; pytesseract and node-tesseract-ocr call `tesseract` — so a project that uses them can run its tests in the sandbox. Both are Ubuntu's own packages, installed when the image is built; neither downloads anything at run time, so restricted mode needs nothing.

The Python or Node bindings are the project's own dependencies (`pip install pydub pytesseract`), not part of these keys.

## Values

- **`ffmpeg=ON`** — `ffmpeg` and `ffprobe`, Ubuntu's build (6.1), with its codecs — among them x264, x265, AV1 (aom), VP8/VP9, MP3 (lame), Opus and Vorbis — and the `lavfi` filters (`ffmpeg -encoders` lists them all).
- **`tesseract=ON`** — `tesseract` with `eng` (English) and `osd` (orientation and script detection).
- **`tesseract-languages=`** — more packs, comma-separated, by **tesseract's codes**: `deu` German, `fra` French, `spa` Spanish, `ita` Italian, `por` Portuguese, `pol` Polish, `rus` Russian, `lav` Latvian, `lat` **Latin**, `chi_sim` Simplified Chinese; whole scripts as `script-latn`, `script-cyrl`. Each becomes the package `tesseract-ocr-<code>`; the full list is `apt-cache search tesseract-ocr-` on an Ubuntu 24.04 host, or [packages.ubuntu.com](https://packages.ubuntu.com/search?keywords=tesseract-ocr-&searchon=names&suite=noble).
  - A code Ubuntu has no pack for fails the build, naming it: `ERROR: tesseract-languages=klingon: no tesseract-ocr-klingon package in Ubuntu's archive (sandbox.conf).`
  - Codes are lowercase letters, digits, `_` and `-`; anything else is refused by `./build.sh` before anything is built. `tesseract-languages=` without `tesseract=ON` is refused.
  - Note the codes are ISO 639-2 and easy to mix up: `lat` is Latin, Latvian is `lav`.
- **`ON` and `OFF` must be capitals.**

## Changing them

They are build-time keys: a change does nothing until `./build.sh`. A project that never sets them builds exactly as before — no build argument is added for them.

## Cost

ffmpeg is the heavy one: about **410 MB** of image, Ubuntu's codec libraries mostly. tesseract is about 30 MB with two extra language packs (each pack 2–15 MB). Measured with `docker history`, 2026-12-11. Neither runs anything in the background, so there is no idle RAM and nothing is added to container start.

---

[← Components](README.md) · [Documentation index](../README.md)
