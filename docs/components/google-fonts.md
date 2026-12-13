# Google Fonts — fonts a build downloads, in restricted mode

```bash
google-fonts=ON    # allowlist fonts.googleapis.com and fonts.gstatic.com
```

An allowlist-only key: nothing is installed. Some web builds download the Google Fonts a site uses, to serve the font files from the site itself or to put the font's stylesheet into each page. In restricted mode those downloads are blocked unless the key is on. Rebuild (`./build.sh`) after turning it on, and after turning it off: the allowlist is part of the image, so until the rebuild the image keeps its old list. A launch in between warns that the image was not built from the build-time settings in `sandbox.conf`.

## Which builds need it

| Build | What it downloads | In restricted mode without the key |
|---|---|---|
| Next.js with `next/font/google` | the stylesheet from `fonts.googleapis.com`, then the font files from `fonts.gstatic.com`, which it serves from `.next/static/media` | **the build fails**: ``Failed to fetch `Inter` from Google Fonts``, after three retries that each wait for the connection to time out (nine minutes in the measurement) |
| Next.js 12.3 with a `<link href="https://fonts.googleapis.com/…">` in `pages/_document` | the stylesheet, which it puts into each page | the build passes after waiting for the connection to time out (162 seconds against 32 with the key), warns `Failed to download the stylesheet … Skipped optimizing this font`, and puts no font stylesheet into the pages |

Measured on 2026-12-13 with Next.js 15.5 and 12.3 (Node 20 for 12.3, which fails on Node 26 for reasons of its own). With the key on, both built in restricted mode (21 and 32 seconds), with nothing blocked but Next.js's telemetry (below).

A page that only links to Google Fonts, and is not built by such a step, needs no key for its build: the browser that opens the page downloads the fonts, and while you develop that is the browser on your host, outside the firewall. A browser inside the container, such as [Playwright](playwright.md)'s, is behind the firewall, so in restricted mode it loads the fonts only with the key on.

## What it allows

`allowlist-domains.d/google-fonts.txt`:

| Host | For |
|---|---|
| `fonts.googleapis.com` | the font stylesheets (`/css`, `/css2`) |
| `fonts.gstatic.com` | the font files those stylesheets point at |

Discovery mode saw both from the two builds above, and no other font host.

## What it opens

Both names resolve to Google front ends, and the firewall admits by address. Those front ends serve Google's other hosts too: a public Cloud Storage object downloaded through the address each name resolved to (measured from the host, 2026-12-13). Anyone can create a Cloud Storage bucket that accepts uploads, so with the key on, restricted mode no longer stops data leaving through Google. `claude-code=ON` (the default) and `gemini=ON` allow `storage.googleapis.com` already, so a project whose image was built with either one reaches Cloud Storage without this key.

## Next.js telemetry

`next build` reports to `telemetry.nextjs.org`. That host is not listed, and restricted mode blocks it, with or without this key: the build does not fail, and the host shows up in `.agent-blocked/blocked-domains.txt`. To stop the reports, set `NEXT_TELEMETRY_DISABLED=1` in the project's `container.env`, which is Next.js's own opt-out.

---

[← Components](README.md) · [Documentation index](../README.md)
