# PHP in the image (`php=` and `php-extensions=`)

**Status:** approved 2026-12-10
**Scope of this spec:** PHP and Composer as build-time components. The Android SDK
(with an Expo allowlist) and ffmpeg/tesseract are separate follow-ups, one PR each;
see [Follow-ups](#follow-ups).

## The problem

A PHP project cannot be developed in an ai-container today: the image has no
`php` and no `composer`, and nothing in a running container can add them, because
`entrypoint.sh` drops root for good before the agent shell exists (the same reason
`postgres=`, `mysql=` and `playwright=` are build-time keys). The agent can edit a
Laravel app but cannot install its dependencies, run `php artisan`, run PHPUnit or
Pint, or build it.

The case that prompted this: two Laravel 10 apps (`composer.json` requires
`php: ^8.1`; production runs the official `php:8.3` image) whose tests need MySQL
8 and Redis, both of which the image can already serve (`mysql=ON`, `redis=ON`).
A planned framework upgrade (Laravel 10 is past end of life) will need the same
PHP to run Laravel 11 to 13.

## Goals

- `php=ON` plus a rebuild gives every container `php` and `composer` on `PATH`,
  in login and non-login shells, with the extensions a Laravel app needs.
- `php=<X.Y>` gives that PHP series instead, for a project that needs a version
  Ubuntu does not ship.
- `composer install` of a typical Laravel app works in `restricted` mode with no
  hand-edited allowlist.
- A Laravel suite runs against the existing in-container `mysql=` / `redis=`
  servers with at most a `container.env` line or two (documented recipe).
- No new runtime privileges, nothing new published to the host, nothing
  installed at container start.

## Non-goals

- **Several PHP versions side by side in one image.** One series per image.
  PHP 8.3 runs every Laravel from 10 to 13, which covers the case at hand.
- **A web server or PHP-FPM.** `php artisan serve` (with `PREVIEW_PORTS`) is the
  dev server. No Apache, no nginx, no FPM pool.
- **Framework keys** (`laravel=`, `symfony=`). Frameworks are per-project
  Composer packages, as Rails is a per-project gem (the `rails` key was removed in
  schema v4 for exactly this reason). The same goes for PHPUnit, Pint, PHPStan.
- **Composer global tools that survive restarts.** `composer global require` works
  for the life of a container; persisting it is not in scope.
- **Composer self-update in the container.** Like npm's: the binary is root's.

## Approaches considered

1. **Ubuntu's own PHP only** (`php=ON`, always 8.3 on 24.04). No third-party
   repository. Cannot serve another series when one is needed.
2. **Ondřej Surý's packages only** (`php=8.3`, any series from 8.1 up). The
   standard source for several PHP series on Ubuntu, but every PHP build then
   depends on a third-party repository.
3. **Both, the way `mariadb=` works — chosen.** `php=ON` installs Ubuntu's 8.3
   with no third-party repository; a pinned series installs from Surý's
   repository. The default stays first-party, a pin is there when needed, and
   the grammar and the build layer follow a pattern the repository already has
   (`mariadb=ON | <series> | OFF`, `MARIADB_SERIES=ubuntu|<series>`).

**The source for a pin is `packages.sury.org`, not the Launchpad PPA.** On
2026-11-20 `ppa:ondrej/php` was relabelled "PPA for PHP (deprecated)" and frozen;
new builds for Ubuntu are published at `packages.sury.org`. The builder confirms
the current Ubuntu repository URL, suite name and signing-key location from Surý's
own pages (deb.sury.org / the Codeberg project) at build time of this change,
not from third-party tutorials, which still mostly show the PPA.

## Decisions

| # | Decision | Why |
|---|---|---|
| D1 | `php=ON \| <X.Y> \| OFF`, a single value. `ON` = Ubuntu 24.04's PHP (8.3). `<X.Y>` = that series from Surý's repository. A release (`8.3.6`) is refused with the series to write instead (`php=8.3`); a list is refused; lowercase `on`/`off` is refused by `check_config` as for every key. | Same grammar and refusals as `mariadb=`. |
| D2 | `build.sh` passes `--build-arg PHP_SERIES=ubuntu` for `ON` and `PHP_SERIES=<X.Y>` for a pin, empty otherwise. | Mirrors `MARIADB_SERIES`. |
| D3 | The pinned path checks the repository publishes that series for the image's Ubuntu codename **before** apt sees it, and fails the build naming the series, as the `mariadb=` and `mongo=` layers do. It then runs `apt-get update --error-on=any`, so a transient fetch failure cannot fall back to Ubuntu's 8.3 silently (the `postgres=` rule). The signing key is pinned by fingerprint, not trusted on first use. | Fail closed, by name. |
| D4 | Install `php<ver>-cli`, never the `php<ver>` metapackage, with `--no-install-recommends`. | The metapackage pulls Apache. |
| D5 | **Baseline extensions, always installed:** mbstring, xml, curl, zip, intl, bcmath, gd, mysql (pdo_mysql, mysqli), pgsql, sqlite3, readline, opcache, redis, pcov. `php8.3-common`/`-cli` already bring ctype, exif, fileinfo, pcntl, pdo, posix, sockets, tokenizer. | Covers Laravel's documented requirements plus what the motivating apps' production Dockerfile builds (bcmath, zip, intl, exif, pcntl, gd, redis, pdo_mysql); pgsql/sqlite3 so a suite can use `postgres=` or an in-memory SQLite; pcov so PHPUnit can report coverage at low cost. |
| D6 | `php-extensions=<name>[,<name>…]` installs extras, each resolved to `php<ver>-<name>`. Names are `[a-z0-9_]+`; anything else is refused by `build.sh`. A name the active source does not carry fails the **build** naming the extension and the source (checked with `apt-cache` before the install). `OFF` or empty = none. Set without `php=` active: `build.sh` refuses it. | The motivating apps need one extra (`http`, pecl_http, which also pulls `raphf`); others will need `imagick`, `xdebug`, `mongodb`, `memcached`. A closed list would rot; apt is the source of truth, as Playwright's own list is for `playwright=`. |
| D7 | When `xdebug` is among the extensions, the image sets `xdebug.mode=off` in an ini file; it is enabled per command with `XDEBUG_MODE=coverage` / `debug`. | Xdebug in any active mode slows every PHP process several times over, Composer included. |
| D8 | Composer 2: the latest stable at build time, from getcomposer.org, verified against the SHA-256 getcomposer.org publishes for that file, installed at `/usr/local/bin/composer`. No separate key. Docker caches the layer, so a newer Composer needs `./build.sh --no-cache` (documented, as for other unpinned tools). | Ubuntu's `composer` package is older and drags in its own PHP dependency tree; Surý does not ship Composer. |
| D9 | New allowlist fragment `allowlist-domains.d/php.txt`, included when `php` is active: `packagist.org`, `repo.packagist.org`, `getcomposer.org`. GitHub hosts (dist downloads) are already in `base.txt`. Surý's repository is **not** needed at run time (build only). | Composer in `restricted` mode with no manual edits. |
| D10 | Composer's cache is `~/.cache/composer`, inside the group's cache volume, so dependencies download once per group, not once per container. The launcher (`sandbox.sh`) sets `COMPOSER_CACHE_DIR` to that path explicitly, with `-e`, as it sets the container's other environment *(builder-check call; the launcher rather than the image, because only the launcher knows the sandbox user's home — changed while planning)*: Composer falls back to `~/.composer/cache`, outside the volume, when it decides the system is not XDG. No `COMPOSER_HOME` override. | The cache volume already exists for this (cache-volume design, 2026-11-27). |
| D11 | The layer sits after the cleanup purge, like the server layers, so nothing PHP needs is purged. No C toolchain is kept for PHP: every extension comes as a package, nothing is compiled with `pecl`. | Keeps `c-toolchain` independent. |
| D12 | New keys only, no schema bump: `sync-to-projects.sh` appends `php=OFF` and `php-extensions=` to existing projects. | AGENTS.md "Schema changes to sandbox.conf". |
| D13 | **Surý's repository is trusted for PHP only, and only during the PHP layer** *(builder-check call)*. An apt preference gives Surý's origin priority 100 (below Ubuntu's 500) and its `php*` packages priority 990, so Ubuntu's libraries win wherever both satisfy and Surý's newer `libgd3`/`libpcre2` are taken only when a PHP package demands them. The layer removes Surý's source list and preference file at its end, so no later apt layer can draw from it. | The pin brings in a third party for PHP, not for system libraries, and not for the rest of the image. Priorities, not a hard exclusion, so a Surý PHP that needs Surý's own library build still installs. |
| D14 | On 8.5 and later, `opcache` is part of the core and has no package; the baseline skips it there. | Measured by the builder check: no `php8.5-opcache` exists. |

**Correction to D13 (2026-12-11, from PR #451's review):** "so a Surý PHP that
needs Surý's own library build still installs" is wrong. apt 2.7, Ubuntu 24.04's,
satisfies dependencies only with the versions it prefers, so a Surý package that
needs a newer library than Ubuntu's is refused, not installed from Surý at 100.
The decision stands (the failure is the safe one), and the layer now names it:
`apt refused Surý's packages`, with the likely cause. Surý's 8.4 installs
cleanly (measured 2026-12-10).

## To measure while building (results go in the docs)

- **GitHub rate limit on a fresh install.** Packagist's dist URLs point at
  `api.github.com/.../zipball/...`. Measure whether a cold-cache `composer install`
  of a Laravel 10 skeleton in `restricted` mode, with no token, is throttled.
  **If it is** (user's decision, 2026-12-10): when `php` is active and the
  launcher forwards `GITHUB_PERSONAL_ACCESS_TOKEN`, the container also gives it
  to Composer as `COMPOSER_AUTH` (`{"github-oauth":{"github.com":…}}`), set where
  the image sets its other per-tool environment, never written to a file. It is
  the same token, already visible to every process in the container. Hermetic
  tests: set only when both hold, absent otherwise, and the token never appears
  in launcher output. `docs/security.md`'s token table gains the row. **If it is
  not throttled**, none of this is built, and `php.md` records the measurement.
- ~~Package names on the Ubuntu path~~ — settled by the builder check: Ubuntu
  noble publishes `php8.3-redis`, `php8.3-pcov` and `php8.3-http` under those
  names, and Surý's `noble` suite (amd64 and arm64) carries PHP 5.6 to 8.6 with
  redis, pcov, http/raphf and xdebug. D6 resolves every name to `php<ver>-<name>`
  on both paths.
- **Image size** for `php=ON` and for a pin, recorded in the `sandbox.conf`
  comment as the database keys record theirs.

## Testing (and when the long suites run)

The user asked that long suites not run after every edit. This repository's own
rule already says the same ("Per slice: demonstrate. Per batch: score, on
Linux"), and CI runs the whole hermetic suite, the falsify tier, lint and the
integration fast tier on every pull request. So:

- **While building, after each step:** only the hermetic test files the step
  touches (seconds to a few minutes), plus the demonstration that the new
  assertion goes red when the line it covers is broken.
- **Once, at the end, locally:** `./build.sh` for the two integration variants
  that carry PHP, the new integration cases (`run.sh --cases …`), and their
  mutation demonstrations. Then the PR.
- **On the PR, in CI:** everything else (hermetic suite in three arms, falsify
  shards and ratchet, lint, integration fast tier). A full local
  `verify-on-host.sh` (several hours on this machine) is run only if CI fails in
  a way that needs reproducing.

What is tested:

- **Hermetic** (`tests/test-build-args.sh` and the config-validation tests):
  `php=ON` → `PHP_SERIES=ubuntu`; `php=8.4` → `PHP_SERIES=8.4`; `php=8.4.1`
  refused with `php=8.4` suggested; a list refused; `php-extensions` with a bad
  name refused; `php-extensions` without `php` refused; `php.txt` in the
  generated allowlist if and only if `php` is active.
- **Integration**: `php=ON` joins the `services` variant (which already has
  MySQL and Redis); a pin (`php=8.4` plus `php-extensions=http`) joins the
  `mariadb` variant (which already exercises a pinned third-party series). One
  case each: the expected series runs, `php -m` lists every baseline extension
  (and `http` where configured), `composer --version` runs, both resolve in a
  non-login shell, and a fixture project with a path repository (no network)
  installs with `composer install`; a short PHP script then connects to the
  variant's MySQL through `pdo_mysql` and reads one row. Each case gets a mutation patch under
  `tests/integration/mutations/` (for example, drop `mysql` from the baseline)
  and is seen failing, per AGENTS.md.

## Documentation

- `docs/components/php.md` (new): the keys, the two sources, the baseline, extras,
  Xdebug, Composer cache and token, and a Laravel recipe: `php=ON`, `mysql=ON`,
  `redis=ON`, `MYSQL_DATABASES=<app>_test` in `container.env`, `.env.testing`
  with `DB_USERNAME=root` and an empty password, `PREVIEW_PORTS=8000` for
  `php artisan serve --host=0.0.0.0`.
- `sandbox.conf`: a commented block in the style of the database keys, with cost.
- `AGENTS.md`: the optional-components list and a paragraph like `mariadb=`'s.
- `docs/components/README.md`, `docs/overview.md`: list PHP.
- `CHANGELOG.md`: an Unreleased entry.

## Left to the builder

- Where exactly the layer sits after the purge, and how it shares code with the
  MariaDB layer, if at all.
- Integration case numbers and file names; the fixture project's contents.
- Wording of errors, following the existing `ERROR: <key>=<value> in sandbox.conf: …`
  style.

## Follow-ups

Separate specs, one PR each, in this order:

1. **Mobile:** an Android SDK component (approach still to be chosen) and an Expo
   allowlist fragment, so `expo start`, `expo run:android` and `eas build` work in
   `restricted` mode.
2. **Media tools:** `ffmpeg=` and `tesseract=` boolean keys (build-time apt, like
   `imagemagick=`), for Python services that shell out to them.
