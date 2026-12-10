# PHP Component Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** `php=ON | <X.Y> | OFF` and `php-extensions=` give the image PHP, a Laravel set of extensions and Composer, working in `restricted` mode.

**Architecture:** Two new `sandbox.conf` keys, validated in `build.sh` and turned into `PHP_SERIES` / `PHP_EXTENSIONS` build args; one Dockerfile layer (Ubuntu's PHP for `ON`, `packages.sury.org` for a pin, Composer from getcomposer.org); one allowlist fragment; `sandbox.sh` sets `COMPOSER_CACHE_DIR` into the group's cache volume. The MariaDB key is the pattern throughout.

**Tech Stack:** bash (host scripts at the repo's bash floor, 5.1), Dockerfile on `ubuntu:24.04`, apt, the repo's hermetic test style (`tests/test-*.sh`, `pass`/`fail`, `N failure(s)`), the integration harness (`tests/integration/`).

**Spec:** `docs/superpowers/specs/2026-12-10-php-component-design.md` (approved 2026-12-10). Read it with this plan.

## Global Constraints

- Grammar: `php=ON | <X.Y> | OFF`, single value; `ON`/`OFF` in capitals (existing `check_config`). `php-extensions=<name>[,<name>…]`, names `^[a-z0-9_]+$`.
- `php=ON` → `PHP_SERIES=ubuntu`; a pin → `PHP_SERIES=<X.Y>`; OFF/empty → **no** `PHP_SERIES` arg at all (the config digest of a project that never enables the key must not move). Same for `PHP_EXTENSIONS`.
- Surý repository: `https://packages.sury.org/php`, suite = the image's codename (`noble`), component `main`, key `https://packages.sury.org/php/apt.gpg`, fingerprint **`15058500A0235D97F5D10063B188E2B695BD4743`** (verified 2026-12-10; expires 2028-02-04). Never the Launchpad PPA.
- Baseline extensions (spec D5): `mbstring xml curl zip intl bcmath gd mysql pgsql sqlite3 readline opcache redis pcov`; `opcache` skipped for 8.5 and later (spec D14).
- Install `php<ver>-cli`, never `php<ver>`; `--no-install-recommends`.
- Composer: `https://getcomposer.org/download/latest-stable/composer.phar`, checked with `sha256sum -c` against `…/composer.phar.sha256sum`, installed as `/usr/local/bin/composer`.
- Allowlist fragment `allowlist-domains.d/php.txt`: `packagist.org`, `repo.packagist.org`, `getcomposer.org`.
- `COMPOSER_CACHE_DIR=<sandbox home>/.cache/composer`, set by `sandbox.sh` with `-e` only when `php` is active.
- Error style: `ERROR: <key>…` on stderr, exit 1, as the MariaDB checks in `build.sh: validate_config()`.
- Testing cadence (spec "Testing"): after each task run **only** the test files named in it; integration cases (and the only image builds) once, in Task 5; everything else on the PR in CI. Do not run `verify-on-host.sh` or the falsify tier locally unless CI fails in a way that needs reproducing.
- Every new integration case is seen failing through a patch in `tests/integration/mutations/` (AGENTS.md "Every case must have been seen failing").

## Review Focus

1. `php=8.3` (a pin equal to Ubuntu's series) must come from Surý, not quietly from Ubuntu. Expected: `PHP_SERIES=8.3`, and the layer's final series check plus Surý's 990 priority make it Surý's. Pinned in Task 1 (build arg) and Task 3 (layer shape).
2. Messy `php-extensions` values: `http, xdebug` (spaces), `http,` (trailing comma), `HTTP` (capitals), `OFF`. Expected: spaces and empty entries ignored, capitals refused by name, `OFF` = none. Pinned in Task 1.
3. An extension the source does not carry (`php-extensions=swoole` on the Ubuntu path). Expected: the build fails naming `swoole` and the source, before apt's own error. Pinned in Task 3 (layer shape: the `apt-cache` check precedes the install and names both).
4. A project's own `COMPOSER_CACHE_DIR` in `container.env`. Expected: skipped with the launcher's existing "the launcher sets COMPOSER_CACHE_DIR itself" warning, because `sandbox.sh` derives that list from its own `-e` flags. Documented in Task 7; no new code.
5. `php=ON` beside `mariadb=` / `db-clients=mysql` / `mysql=`. Expected: no package conflict (PHP's `mysql` extension uses mysqlnd). Exercised by Task 6's `mariadb` variant, which carries `db-clients=mysql` and `mariadb=11.4`.

---

### Task 1: Keys, validation and build args

**Files:**
- Modify: `build.sh` — `validate_config()` (after the MariaDB block, before the `mysql`/`mariadb` conflict check), `build_args_from_config()` (after the `MONGO_SERIES` lines)
- Modify: `sandbox.conf` — a block after `mongo=OFF`, in the style of the database keys (grammar, the two sources, baseline, extras, Xdebug, Composer, "Cost:" line written in Task 8 from Task 6's measurement; until then it reads `Cost: measured before release.`)
- Modify: `docs/components/README.md` — two table rows (`php`, `php-extensions`) linking `php.md` (the page itself comes in Task 7; `tests/test-docs.sh` needs the rows now)
- Modify: `tests/falsify/targets.conf` — add `test-php.sh` to `build.sh`'s oracle list
- Create: `tests/test-php.sh` — header comment in `tests/test-mariadb.sh`'s style, its scaffolding (`pass`/`fail`, `TMP_ROOT`, trap ownership, `build_guard_check`)

**Interfaces:**
- Produces: build args `PHP_SERIES=ubuntu|<X.Y>` and `PHP_EXTENSIONS=<space-separated names>`, each emitted only when meaningful. Task 3's Dockerfile consumes both.

- [ ] **Step 1: Write the failing tests in `tests/test-php.sh`**

Part A (build args, a `php_build_args` helper copied from `md_build_args`):
- `php=ON` → line `PHP_SERIES=ubuntu`
- `php=8.4` → `PHP_SERIES=8.4`; `php=8.3` → `PHP_SERIES=8.3` (Review Focus 1)
- `php=OFF`, `php=`, `copilot=ON` → no `PHP_SERIES=` line (and the output is non-empty, as Part A of test-mariadb guards)
- `php=ON` + `php-extensions=http, xdebug,` → `PHP_EXTENSIONS=http xdebug`
- `php=ON` + `php-extensions=OFF` and `php=ON` + `php-extensions=` → no `PHP_EXTENSIONS=` line

Part B (`vc` helper copied from test-mariadb's Part B; assert exit status and the message):
- `php=8.4.1` → rc 1, output contains `php=8.4.1 pins a release; pin the series instead: php=8.4`
- `php=8.3,8.4` → rc 1, contains `php only supports a single value`
- `php=8` and `php=latest` → rc 1, contains `is not ON, OFF or a PHP series (e.g. 8.4)`
- `php=on` → rc 1 (existing `check_config` refusal)
- `php=OFF` + `php-extensions=http` → rc 1, contains `php-extensions is set but php is off`
- `php=ON` + `php-extensions=HTTP` → rc 1, contains `php-extensions entry "HTTP" is not an extension name`
- `php=ON` + `php-extensions=pecl-http` → rc 1 (hyphen refused)
- `php=ON` + `php-extensions=http, xdebug,` → rc 0
- `php=8.4` → rc 0

Part F: `sandbox.conf` ships `php=OFF` and `php-extensions=`.

- [ ] **Step 2: Run, expect failures**

Run: `bash tests/run-all.sh test-php`
Expected: FAIL lines for every Part A/B/F assertion (no such keys yet).

- [ ] **Step 3: Implement**

In `validate_config()`: a `php` block shaped like the `mariadb` one (single value; `^([1-9][0-9]*\.[0-9]+)\.[0-9]+$` → release message with the series; otherwise `^[1-9][0-9]*\.[0-9]+$` required). Then a `php-extensions` block: `version_list php-extensions`; if non-empty and `! is_active php` → the "set but php is off" error, with a second line `Turn php on (php=ON or a series) or leave php-extensions empty.`; each comma entry with spaces stripped, empty entries skipped, must match `^[a-z0-9_]+$`, else `ERROR: php-extensions entry "<e>" is not an extension name (lowercase letters, digits and _, e.g. http).`
In `build_args_from_config()`: `PHP_SERIES` exactly as `MARIADB_SERIES` (`ubuntu` for `ON`); `PHP_EXTENSIONS="$(versions_to_space "$(version_list php-extensions)")"` only when that is non-empty and `is_active php`, with empty entries dropped.
`sandbox.conf` block and the two README rows (`| \`php\` | ON / series / OFF | [PHP and Composer](php.md) … |`, `| \`php-extensions\` | list | Extra PHP extensions … |`).
`targets.conf`: append `,test-php.sh` to the `build.sh|EXECUTED-WHOLE|…` oracle list.

- [ ] **Step 4: Run, expect PASS**

Run: `bash tests/run-all.sh test-php test-docs test-minimal-conf test-build-args`
Expected: `0 failure(s)` for each. `test-minimal-conf` proves `minimal-conf.sh` turns the new keys off without an edit (its key list is derived).

- [ ] **Step 5: Demonstrate**

Comment out the release-pin branch in `validate_config`'s php block; rerun `bash tests/run-all.sh test-php`; the `php=8.4.1` assertion must FAIL. Restore.

- [ ] **Step 6: Commit**

`git add build.sh sandbox.conf docs/components/README.md tests/test-php.sh tests/falsify/targets.conf` — message `feat(php): php= and php-extensions= keys, validation and build args`.

---

### Task 2: Allowlist fragment

**Files:**
- Create: `allowlist-domains.d/php.txt` — header comment in the style of `playwright.txt`, then the three hosts (Global Constraints)
- Modify: `build.sh: generate_allowlists()` — `if is_active php; then include_fragment "$domains_d/php.txt"; fi`, after the `playwright` line, with a one-line comment that a pinned series is as active as `ON`
- Modify: `tests/test-allowlists.sh` — fixture fragment and cases beside the `angular-cli` ones

**Interfaces:**
- Consumes: the `php` key from Task 1.

- [ ] **Step 1: Write the failing tests** — in `tests/test-allowlists.sh`, write `php-fragment.example` into the fixture's `allowlist-domains.d/php.txt` (as line 122 does for angular), then three cases: excluded for `php=OFF`; included for `php=ON`; included for `php=8.4`.
- [ ] **Step 2: Run** `bash tests/run-all.sh test-allowlists` — expect FAIL for the two "included" cases.
- [ ] **Step 3: Implement** the fragment and the one `generate_allowlists` line.
- [ ] **Step 4: Run** `bash tests/run-all.sh test-allowlists test-php` — expect `0 failure(s)`.
- [ ] **Step 5: Demonstrate** — change the gate to `is_enabled php`; the `php=8.4` case must FAIL. Restore.
- [ ] **Step 6: Commit** — `feat(php): allowlist Packagist and getcomposer.org when php is on`.

---

### Task 3: The Dockerfile layer

**Files:**
- Modify: `Dockerfile` — new section `# ── Optional: PHP and Composer ──` directly after the MongoDB server layer (after the cleanup purge, spec D11), `ARG PHP_SERIES=` and `ARG PHP_EXTENSIONS=` and `ARG SURY_PHP_KEY_FPR=15058500A0235D97F5D10063B188E2B695BD4743`
- Modify: `tests/test-php.sh` — Part E, the layer's shape, extracted with the same `awk` range as test-mariadb's Part E (`/^ARG PHP_SERIES=$/` to the first blank line)

**Interfaces:**
- Consumes: `PHP_SERIES`, `PHP_EXTENSIONS` (Task 1).
- Produces: `/usr/bin/php` reporting the requested series, `/usr/local/bin/composer`; for Tasks 5 and 6.

- [ ] **Step 1: Write the failing Part E assertions** (each a `grep -qF` on the extracted layer, or an order check by line number as test-mariadb does):
  - skip guard `if [ -n "$PHP_SERIES" ]`
  - Ubuntu path: no `packages.sury.org` reached when `PHP_SERIES` is `ubuntu`; the series is read from Ubuntu's `php-cli` metapackage (`apt-cache depends php-cli`), not hardcoded
  - pinned path: `"$repo/dists/${codename}/Release"` fetched **before** `apt-get update --error-on=any`; the error text `php=${PHP_SERIES} in sandbox.conf: packages.sury.org publishes no PHP ${PHP_SERIES} for Ubuntu ${codename}` (checked against `php${PHP_SERIES}-cli` in the suite's `Packages`, since the suite is per release, not per series)
  - the key is fetched from `https://packages.sury.org/php/apt.gpg` and its fingerprint compared with `$SURY_PHP_KEY_FPR` before it is written to `/usr/share/keyrings/`
  - apt preferences: `Pin: origin packages.sury.org` with `Pin-Priority: 100` for `Package: *`, and `Pin-Priority: 990` for `Package: php*`
  - `rm -f` of Surý's `sources.list.d` file **and** its preferences file at the end of the layer (spec D13)
  - `php${ver}-cli` installed; the string `"php${ver}"` never installed alone
  - each baseline name appears; `opcache` is guarded by a series comparison that skips it at 8.5 and later
  - each `PHP_EXTENSIONS` name is checked with `apt-cache show "php${ver}-${ext}"` before the install, failing with `php-extensions=${ext}: no php${ver}-${ext} package in` and the source name
  - when `xdebug` is among them, an ini file under `/etc/php/${ver}/cli/conf.d/` containing `xdebug.mode=off`
  - Composer: `latest-stable/composer.phar` and `composer.phar.sha256sum`, `sha256sum -c`, installed to `/usr/local/bin/composer`
  - the layer ends by failing unless `php -r 'echo PHP_MAJOR_VERSION.".".PHP_MINOR_VERSION;'` equals `$ver` and `composer --version` runs (as root here, so `COMPOSER_ALLOW_SUPERUSER=1` on that one call)
- [ ] **Step 2: Run** `bash tests/run-all.sh test-php` — Part E FAILs.
- [ ] **Step 3: Implement the layer** to satisfy Part E. Model the pinned path on the MariaDB layer (Release check, keyring, `--error-on=any`); keep `rm -rf /var/lib/apt/lists/*` at the end.
- [ ] **Step 4: Run** `bash tests/run-all.sh test-php test-build-fetch-retry` — expect `0 failure(s)` (`test-build-fetch-retry` checks every `curl` in the Dockerfile retries; use `curl -fsSL --retry 5 --retry-delay 2 --retry-all-errors` as the MariaDB layer does).
- [ ] **Step 5: Commit** — `feat(php): Dockerfile layer for Ubuntu's PHP or a Surý series, and Composer`.

---

### Task 4: Composer's cache in the group's cache volume

**Files:**
- Modify: `sandbox.sh` — the `docker run` argument list near `-e AI_SERVICES=` (around line 9696): a `php_env` array, filled before the list when `is_active php` with `-e "COMPOSER_CACHE_DIR=$dev_home/.cache/composer"` (the `dev_home` the `.gradle` mount uses), expanded as `${php_env[@]+"${php_env[@]}"}`
- Modify: `tests/test-php.sh` — Part C, using `sb_run` copied from test-mariadb's Part C

**Interfaces:**
- Consumes: `is_active php`.
- Produces: the container env `COMPOSER_CACHE_DIR`, asserted at runtime in Task 5.

- [ ] **Step 1: Failing tests** — `php=ON` → argv has `COMPOSER_CACHE_DIR=/home/dev/.cache/composer` (the fixture sets `SANDBOX_USER=dev`; take the exact home from the argv's other home-based mounts if it differs); `php=8.4` → same; `php=OFF` → no `COMPOSER_CACHE_DIR=` line; and in every case "sandbox.sh never reached docker run" fails loudly as test-mariadb does.
- [ ] **Step 2: Run** `bash tests/run-all.sh test-php` — Part C FAILs.
- [ ] **Step 3: Implement** the array and its expansion.
- [ ] **Step 4: Run** `bash tests/run-all.sh test-php test-env-file` — `0 failure(s)` (`test-env-file` covers the derived "the launcher sets X itself" list).
- [ ] **Step 5: Demonstrate** — gate on `is_enabled php`; the `php=8.4` case must FAIL. Restore.
- [ ] **Step 6: Commit** — `feat(php): Composer's cache goes to the group's cache volume`.

---

### Task 5: Integration variants, fixture, cases and mutations

**Files:**
- Modify: `tests/integration/run.sh: variant_overrides()` — `services`: append ` php=ON`; `mariadb`: append ` php=8.4 php-extensions=http,xdebug`
- Modify: `tests/test-integration-runner.sh` — the two `variant_overrides` case patterns (lines ~528-537) to expect the additions
- Create: `tests/integration/fixtures/php-app/` — `composer.json` requiring `ai-containers/fixture-lib` from a `path` repository at `./lib` (`"options": {"symlink": false}`), `lib/composer.json` + `lib/src/Hello.php`, and `check.php` that autoloads, calls `Hello`, opens `new PDO('mysql:host=127.0.0.1;port=3306', 'root', '')`, runs `SELECT 1` and prints `ok 1`
- Create: `tests/integration/cases/820-php-runs.sh` (header: `image: services`, `tags: packages slow`, `requires: docker launcher netadmin`, `timeout: 900`) and `tests/integration/cases/825-php-pinned-runs.sh` (`image: mariadb`, same tags)
- Create: `tests/integration/mutations/820-php-no-pdo-mysql.patch`, `821-php-composer-cache-unset.patch`, `825-php-pin-from-ubuntu.patch`, `826-php-xdebug-mode-on.patch`, each with the `# case:` / `# what:` / `Expected:` header the existing patches carry

**Interfaces:**
- Consumes: everything from Tasks 1-4. Uses `launcher_up restricted`, `agent_exec` (non-login, as the agent), `pass`/`fail`/`it_finish` from `tests/integration/lib.sh`.

Assertions, all through `agent_exec` in `restricted` mode:
1. the series: `8.3` in 820, `8.4` in 825
2. `php -m` lists: `bcmath curl dom exif fileinfo gd intl mbstring mysqli pcntl pcov pdo_mysql pdo_pgsql pdo_sqlite pgsql readline redis SimpleXML sqlite3 tokenizer zip` and `Zend OPcache`; 825 also `http` and `xdebug`
3. `composer --version` runs; `printf %s "$COMPOSER_CACHE_DIR"` equals `$HOME/.cache/composer`
4. the fixture, copied into the agent's scratch: `COMPOSER_DISABLE_NETWORK=1 composer install --no-interaction` succeeds and `php check.php` prints `ok 1` (MySQL in 820, MariaDB in 825)
5. 825 only: `php -r 'echo ini_get("xdebug.mode");'` prints `off`; with `XDEBUG_MODE=coverage` it prints `coverage`

Mutations (each must make its case FAIL at the named assertion):
- 820: drop `mysql` from the baseline list in the Dockerfile → assertions 2 and 4
- 821: remove the `php_env` expansion from `sandbox.sh` → assertion 3
- 825: make the pinned path install from Ubuntu (skip adding Surý's source and the final series check) → assertion 1
- 826: write `xdebug.mode=debug` → assertion 5

- [ ] **Step 1:** Update `variant_overrides` and `tests/test-integration-runner.sh`; run `bash tests/run-all.sh test-integration-runner test-minimal-conf` — `0 failure(s)`.
- [ ] **Step 2:** Write the fixture, the two cases and the four patches.
- [ ] **Step 3: Run the cases (the once-only image builds)** — `./tests/integration/run.sh --cases 820-php-runs,825-php-pinned-runs`. Expected: both PASS, every assertion.
- [ ] **Step 4: Demonstrate** — `./tests/integration/mutate.sh` for each of the four patches, as `docs/testing.md` describes. Expected: each case FAILs at its named assertion.
- [ ] **Step 5: Commit** — `test(php): integration cases 820/825 on the services and mariadb variants, with mutations`.

---

### Task 6: Measure on the real app

No repository change except what the measurements decide. Done by hand, recorded for Task 7 and the PR.

- [ ] **Step 1:** Image size: `docker image inspect` of the default image with `php=ON` against the same without; same for `php=8.4` + `php-extensions=http`. Record both figures.
- [ ] **Step 2:** Rate limit: `git clone` a local Laravel 10 app's repository into a scratch directory (tracked files only, so no `.env`), make it a scratch project with `./project.sh init` (`php=ON mysql=ON redis=ON` in its `sandbox.conf`), and launch it `restricted` **with no `GITHUB_PERSONAL_ACCESS_TOKEN` exported and an emptied `~/.cache/composer`**; there, `composer install --no-interaction`. Remove the scratch project with `./project.sh rm` when Task 6 is done. Record: succeeded, or throttled (`api.github.com` 403/429, or Composer asking for a token).
- [ ] **Step 3:** With it installed: `php artisan --version` and `php artisan test` (or `vendor/bin/phpunit`) against `mysql=ON` with `MYSQL_DATABASES=laravel` in `container.env`. Record the result. A failing app test is the app's, not this change's; note it for the user.
- [ ] **Step 4:** If Step 2 was throttled, do Task 7. If not, skip Task 7.

---

### Task 7 (only if Task 6 measured throttling): hand the forwarded token to Composer

**Files:**
- Modify: `sandbox.sh` — in the `php_env` block of Task 4: when `GITHUB_PERSONAL_ACCESS_TOKEN` is set and matches `^[A-Za-z0-9_]+$`, also `-e "COMPOSER_AUTH={\"github-oauth\":{\"github.com\":\"$GITHUB_PERSONAL_ACCESS_TOKEN\"}}"`; when set but not matching, one `NOTE:` that the token was not handed to Composer, **without the token's value**
- Modify: `tests/test-php.sh` — Part C cases; `docs/security.md` — a row in the token table (Task 8 does the wording)

- [ ] **Step 1: Failing tests** — `php=ON` + token `ghp_abc123` → argv has exactly `COMPOSER_AUTH={"github-oauth":{"github.com":"ghp_abc123"}}`; `php=OFF` + token → no `COMPOSER_AUTH`; `php=ON` without token → none; `php=ON` + token `bad"value` → no `COMPOSER_AUTH`, and the launcher's combined output contains `NOTE:` and does **not** contain `bad"value`.
- [ ] **Step 2: Run** `bash tests/run-all.sh test-php` — FAIL.
- [ ] **Step 3: Implement.** (The `sb_run` helper unsets the token; add it per case.)
- [ ] **Step 4: Run** `bash tests/run-all.sh test-php test-env-file` — `0 failure(s)`.
- [ ] **Step 5: Demonstrate** — drop the pattern check; the `bad"value` case must FAIL. Restore.
- [ ] **Step 6:** Repeat Task 6 Step 2 with the token exported: succeeds.
- [ ] **Step 7: Commit** — `feat(php): give Composer the forwarded GitHub token`.

---

### Task 8: Documentation, changelog, PR

**Files:**
- Create: `docs/components/php.md` — the keys and grammar; Ubuntu's 8.3 vs a Surý series (and why not the PPA); the baseline; `php-extensions`; Xdebug off by default and `XDEBUG_MODE`; Composer (latest at build, `--no-cache` to refresh, cache in the group volume, `COMPOSER_CACHE_DIR` set by the launcher so `container.env` cannot move it); the rate-limit result from Task 6 and, if Task 7 ran, the token; the Laravel recipe (spec "Documentation"); cost from Task 6
- Modify: `sandbox.conf` (fill in the Cost line), `AGENTS.md` (optional-components list; a paragraph after `mongo=`'s), `docs/components/README.md` (row text final), `docs/overview.md` (PHP in the component sentence), `CHANGELOG.md` (`## Unreleased` → `### Added`, one entry), `docs/security.md` (only if Task 7 ran)

- [ ] **Step 1:** Write the docs.
- [ ] **Step 2: Run** `bash tests/run-all.sh test-docs test-php` and `PHASES=7 bash verify-on-host.sh` (lint only, seconds). Expected: `0 failure(s)`; lint clean.
- [ ] **Step 3: Commit** — `docs(php): component page, AGENTS.md, overview and changelog`.
- [ ] **Step 4: Push and open the PR** (after asking the user), body: what it adds, the Task 6 measurements, the mutation demonstrations, and "CI runs the hermetic suite, falsify and lint". Watch CI. If the `buildsh` falsify shard reports survivors in the new `validate_config` code, add the killing assertion to `tests/test-php.sh` and push again.
