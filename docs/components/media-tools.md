# ffmpeg, tesseract and poppler — audio/video conversion, OCR and PDFs

```bash
ffmpeg=ON                          # Ubuntu 24.04's ffmpeg (6.1): ffmpeg and ffprobe
tesseract=ON                       # Ubuntu 24.04's tesseract OCR (5.3), with English
tesseract-languages=deu,fra,lat    # more language packs, by tesseract's codes
poppler-utils=ON                   # Ubuntu 24.04's poppler tools (24.02), which read PDFs
```

Bakes the command-line tools that Python and Node libraries shell out to — pydub and fluent-ffmpeg call `ffmpeg`; pytesseract and node-tesseract-ocr call `tesseract`; pdf2image calls `pdftoppm` and `pdfinfo` — so a project that uses them can run its tests in the sandbox. Agents use them too: [Shipwright](https://github.com/ihudak/shipwright)'s `/brd-build` reads a customer's PDFs with poppler's tools, and nothing in a running container can install them. All are Ubuntu's own packages, installed when the image is built; none downloads anything at run time, so restricted mode needs nothing.

The Python or Node bindings are the project's own dependencies (`pip install pydub pytesseract pdf2image`), not part of these keys.

## Values

- **`ffmpeg=ON`** — `ffmpeg` and `ffprobe`, Ubuntu's build (6.1), with its codecs — among them x264, x265, AV1 (aom), VP8/VP9, MP3 (lame), Opus and Vorbis — and the `lavfi` filters (`ffmpeg -encoders` lists them all).
- **`tesseract=ON`** — `tesseract` with `eng` (English) and `osd` (orientation and script detection).
- **`tesseract-languages=`** — more packs, comma-separated, by **tesseract's codes**: `deu` German, `fra` French, `spa` Spanish, `ita` Italian, `por` Portuguese, `pol` Polish, `rus` Russian, `lav` Latvian, `lat` **Latin**, `chi_sim` Simplified Chinese; whole scripts as `script-latn`, `script-cyrl`. Each becomes the package `tesseract-ocr-<code>`, with any `_` as `-`, since Debian package names have none: `chi_sim` is `tesseract-ocr-chi-sim` (write either spelling). Script packs go by their package suffix — `script-latn`, which tesseract itself calls `script/Latin`. The full list is `apt-cache search tesseract-ocr-` on an Ubuntu 24.04 host, or [packages.ubuntu.com](https://packages.ubuntu.com/search?keywords=tesseract-ocr-&searchon=names&suite=noble). `all` installs every one of the 162 packs, several hundred megabytes: list the ones you need instead.
  - A code Ubuntu has no pack for (or only a virtual name, such as `language`) fails the build, naming it: `ERROR: tesseract-languages=klingon: no tesseract-ocr-klingon package in Ubuntu's archive (sandbox.conf).`
  - Codes are lowercase letters, digits, `_` and `-`; anything else is refused by `./build.sh` before anything is built. `tesseract-languages=` without `tesseract=ON` is refused.
  - Note the codes are ISO 639-2 and easy to mix up: `lat` is Latin, Latvian is `lav`.
- **`poppler-utils=ON`** — `pdftotext`, `pdfinfo`, `pdftoppm`, `pdfimages` and the rest of Ubuntu's package, with `poppler-data`, so that Chinese, Japanese and Korean text is read also where the PDF does not embed its font. They read the text a PDF holds; for a scanned page, make a picture of it with `pdftoppm` and read that with `tesseract`.
- **`ON` and `OFF` must be capitals.**

## Changing them

They are build-time keys: a change does nothing until `./build.sh`. A project that never sets them builds exactly as before — no build argument is added for them.

## Cost

ffmpeg is the heavy one: about **410 MB** of image, Ubuntu's codec libraries mostly. tesseract is about 25 MB, and a language pack adds 1–3 MB (measured: `deu` 1.5, `fra` 1.1, `lat` 3.1, `lav` 2.7, `chi_sim` 2.4) — but the script packs are large (`script-latn` 87 MB, `script-cyrl` 29 MB). Measured with `docker history`, 2026-12-11. poppler is at most about 40 MB, of which `poppler-data` is 13: added up from Ubuntu's package index on 2026-12-28, less where other components brought some of its libraries already. None of them runs anything in the background, so there is no idle RAM and nothing is added to container start.

---

[← Components](README.md) · [Documentation index](../README.md)
