# PHP and Composer

```bash
php=ON                        # Ubuntu 24.04's PHP (8.3)
php=8.4                       # pin a series, from packages.sury.org
php=OFF                       # default
php-extensions=http,xdebug    # extras, each installed as php<series>-<name>
```

Bakes PHP's command-line interpreter and [Composer](https://getcomposer.org/) into the image, with the extensions a Laravel app needs, so an agent can install a PHP project's dependencies and run `php artisan`, PHPUnit, Pint or PHPStan inside the sandbox, with the firewall on.

There is no web server and no PHP-FPM: `php artisan serve` (with [`PREVIEW_PORTS`](../configuration.md)) is the dev server. Frameworks, PHPUnit and the rest are per-project Composer packages, as Rails is a per-project gem, so there is no `laravel=` key.

## Values

- **`ON`** — Ubuntu's own PHP, 8.3 on 24.04, patched by Ubuntu, with no third-party repository. PHP 8.3 runs every Laravel from 10 to 13.
- **A series** (`8.4`) — that series from [packages.sury.org](https://deb.sury.org/), Ondřej Surý's repository, which builds every supported PHP series for Ubuntu. The build checks that the repository publishes for this Ubuntu and then that it publishes the series, and fails naming it if not. `php=8.3` is a pin too: Surý's 8.3, which is newer than Ubuntu's.
- **Not a release.** `php=8.4.1` is refused with `php=8.4` to pin instead: the repository publishes one package set per series, at its newest release.
- **One value.** One series per image.
- **`ON` and `OFF` must be capitals.**

### Why packages.sury.org, and how far it is trusted

Ubuntu ships one PHP per release. Surý's packages are the usual source of the others. The Launchpad PPA (`ppa:ondrej/php`) they used to come from was frozen as deprecated in November 2026, and new builds are published at packages.sury.org only.

A pin trusts that repository **for PHP, during the build, and nothing more**:

- its signing key is compared with a fingerprint pinned in the Dockerfile (`SURY_PHP_FINGERPRINT`) before apt is told about it, not trusted on first use;
- its `php*` packages win over Ubuntu's (apt priority 990), and so does one library, PCRE2 (`libpcre2-*`), which its PHP needs newer than Ubuntu's: since 2026-12-11, every series it builds for Ubuntu 24.04 depends on `libpcre2-8-0` 10.47 or later, and Ubuntu has 10.42. Its other packages lose to Ubuntu's (100), so Ubuntu's libraries are used wherever both would do;
- the build checks that the `php<series>-cli` it installed is Surý's;
- its source list, preferences and key are removed at the end of the PHP layer, so no later step of the build can install anything from it, and the running container has no trace of the repository (only the packages it installed).

The price of that preference: apt installs only the version of a package it prefers, so if a Surý PHP package ever needs a newer library than Ubuntu's, apt refuses the install rather than take Surý's library, and the build fails with `apt refused Surý's packages` and this explanation. That is the safer failure: the image never takes a system library from Surý that nobody named. PCRE2 is the one named so far: replacing Ubuntu's copy also serves `grep -P` and SELinux's library, which the pinned-PHP integration case checks. With it, Surý's 8.4 and 8.5 install on Ubuntu 24.04 and take nothing else of Surý's but PHP (measured 2026-12-11); a second library would be named here the same way.

`ON` uses none of this.

## Extensions

Always installed:

| | |
|---|---|
| Packages | `mbstring` `xml` `curl` `zip` `intl` `bcmath` `gd` `mysql` `pgsql` `sqlite3` `readline` `opcache` `redis` `pcov` |
| With them, from the CLI and common packages | `ctype` `dom` `exif` `fileinfo` `pcntl` `pdo` `posix` `simplexml` `sockets` `tokenizer` and the rest of `php -m` |

That covers Laravel's documented requirements. It also covers:

- the drivers for the database servers the image can run: [`mysql`](mysql.md) or [`mariadb`](mariadb.md) through `pdo_mysql`, [`postgres`](postgres.md) through `pdo_pgsql`, and SQLite in memory;
- `redis`, for [`redis=ON`](redis.md);
- `pcov`, so PHPUnit can measure coverage cheaply.

From PHP 8.5 on, `opcache` is part of PHP itself and has no package. The build fails, quoting PHP, if PHP does not start cleanly, so an extension that cannot load is never shipped.

### `php-extensions=`

Anything else, comma-separated, by the name in the package: `php-extensions=http` installs `php<series>-http`, pecl_http. With it comes `raphf`, which pecl_http needs and Ubuntu's `php8.3-http` fails to depend on (measured). Others Ubuntu's archive carries for 8.3 include `imagick`, `xdebug`, `mongodb`, `memcached`, `apcu`, `igbinary`, `msgpack`, `amqp`, `ldap`, `soap` and `gmp`. Surý uses the same names for its series. To see what exists, run `apt-cache search php8.3-` on an Ubuntu 24.04 host or look at [packages.ubuntu.com](https://packages.ubuntu.com/noble/php/); inside the container apt's lists are gone and the agent is not root.

- A name the source does not carry fails the build, naming it: `ERROR: php-extensions=swoole: no php8.3-swoole package in Ubuntu's archive (sandbox.conf).`
- Names are lowercase letters, digits and `_`. Anything else (`HTTP`, `pecl-http`, or `http xdebug` with the comma missing) is refused by `./build.sh` before anything is built.
- An extension `php -m` already lists needs no entry. Some, such as `ctype` or `pdo`, have a package that is already installed, so naming them does nothing. Others are built into PHP and have no package at all, such as `openssl`, `json`, `pcre`, `session` and `zlib`; naming one of those fails the build. So do not copy a `composer.json`'s `ext-*` list in wholesale.
- `php-extensions=` with `php` off is refused.
- Nothing is compiled: there is no `pecl install`, and [`c-toolchain`](c-toolchain.md) stays independent.

### Xdebug

`php-extensions=xdebug` installs it **off** (`xdebug.mode=off`): in any mode it slows every PHP process several times over, Composer's included. Turn it on for one command:

```bash
XDEBUG_MODE=debug php artisan …
XDEBUG_MODE=profile vendor/bin/phpunit
```

PHPUnit's coverage does not need it. With `pcov` loaded (always), PHPUnit uses pcov for `--coverage-*`, which is faster. For what only Xdebug measures, such as path and branch coverage, switch pcov off for that run: `XDEBUG_MODE=coverage php -d pcov.enabled=0 vendor/bin/phpunit --path-coverage`.

## Composer

Composer 2 is at `/usr/local/bin/composer`: the latest stable release when the image was built, checked against the SHA-256 getcomposer.org publishes for it. Docker caches the layer, so a plain `./build.sh` keeps the Composer it has; `./build.sh --no-cache` gets the newest. `composer self-update` cannot run in the container (the binary is root's).

**Its cache is the group's.** The launcher sets `COMPOSER_CACHE_DIR` to `~/.cache/composer`, inside the group's [cache volume](../groups.md#what-survives-a-restart), so a group downloads a package once, not once per container. Without it, Composer would put its cache in `~/.composer/cache`, outside the volume (measured), and every container would download everything again. Because the launcher sets it, `COMPOSER_CACHE_DIR` in `container.env` is ignored, with a warning.

**Restricted mode needs nothing.** When `php` is on, `allowlist-domains.d/php.txt` allows `packagist.org`, `repo.packagist.org` and `getcomposer.org`. The GitHub hosts Composer downloads most packages from are in the base allowlist already. A package from anywhere else (a private Satis, GitLab) needs that host in `custom.txt`.

**No GitHub token is needed.** Packagist points Composer at `api.github.com` for nearly every package. A cold `composer install` of a Laravel 10 app (158 packages, every one from `api.github.com`) in restricted mode, with no token and an empty cache, finished in 14 seconds with no throttling and left 36 MB in the cache (measured 2026-12-10). GitHub's limits for unauthenticated clients are per address, so a host that makes many cold installs an hour may still meet them. Then give Composer the GitHub token the launcher already forwards (`GITHUB_PERSONAL_ACCESS_TOKEN`, see [configuration](../configuration.md)), for that one command, so the token does not land in your shell history: `COMPOSER_AUTH="{\"github-oauth\":{\"github.com\":\"$GITHUB_PERSONAL_ACCESS_TOKEN\"}}" composer install`.

## A Laravel app's tests

```bash
# sandbox.conf
php=ON
mysql=ON
redis=ON
```

```bash
# .ai-containers/container.env — a database for the tests, created at every start
MYSQL_DATABASES=myapp_test
```

```bash
# .env.testing in the app
DB_CONNECTION=mysql
DB_HOST=127.0.0.1
DB_PORT=3306
DB_DATABASE=myapp_test
DB_USERNAME=root
DB_PASSWORD=
REDIS_HOST=127.0.0.1
```

Then `composer install` and `php artisan test`. Root with no password over `127.0.0.1` is what the in-container servers serve ([MySQL](mysql.md#connecting)), and the data is thrown away with the container. For the dev server, set `PREVIEW_PORTS=8000` on the host and run `php artisan serve --host=0.0.0.0` in the container.

## Changing it

`php=` and `php-extensions=` are build-time keys: a change does nothing until `./build.sh`.

## Cost

About 50 MB of image: the PHP layer is 48 MB with Ubuntu's 8.3 and `http`, and 54 MB with Surý's 8.4, `http` and `xdebug` (measured with `docker history`). Nothing runs until PHP does, so there is no idle RAM and nothing is added to container start.

---

[← Components](README.md) · [Documentation index](../README.md)
