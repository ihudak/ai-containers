#!/usr/bin/env bash
# Unit tests for the rvm-home-in-group build.sh changes (pure functions; no docker).
set -uo pipefail
REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
fails=0
pass() { printf 'PASS: %s\n' "$1"; }
fail() { printf 'FAIL: %s\n' "$1"; fails=$((fails+1)); }

# A multi-version ruby= must pass validate_config (no single-version error) and
# must NOT emit RUBY_VERSION/RAILS_VERSION build-args; KEEP_BUILD_TOOLCHAIN stays 1.
F1="$(mktemp -d)" || { printf 'SCAFFOLD-FAILED: mktemp -d\n'; exit 1; }

# build.sh's sourced guard, checked before anything here reaches build.sh;
# tests/lib-build-guard.sh says why (bugs review TST-56).
# shellcheck source=lib-build-guard.sh
source "$(dirname "${BASH_SOURCE[0]}")/lib-build-guard.sh"
build_guard_check "$REPO_DIR" || { printf '\n%d failure(s)\n' "$fails"; rm -rf "$F1"; exit 1; }

cat > "$F1/sandbox.conf" <<'EOF'
# schema-version: 4
ruby=3.3.6,3.4.5
EOF
(
  export SANDBOX_CONF="$F1/sandbox.conf"
  # shellcheck source=/dev/null
  source "$REPO_DIR/build.sh"
  if validate_config 2>/dev/null; then printf 'PASS: multi-version ruby passes validate_config\n'
  else printf 'FAIL: multi-version ruby passes validate_config\n'; fi
  declare -a args=(); build_args_from_config args
  joined=" ${args[*]} "
  case "$joined" in *" RUBY_VERSION="*) printf 'FAIL: RUBY_VERSION build-arg removed\n' ;; *) printf 'PASS: RUBY_VERSION build-arg removed\n' ;; esac
  case "$joined" in *" RAILS_VERSION="*) printf 'FAIL: RAILS_VERSION build-arg removed\n' ;; *) printf 'PASS: RAILS_VERSION build-arg removed\n' ;; esac
  has_arg() { local w="$1" a; for a in "${args[@]}"; do [[ "$a" == "$w" ]] && return 0; done; return 1; }
  has_arg "KEEP_BUILD_TOOLCHAIN=1" && printf 'PASS: KEEP_BUILD_TOOLCHAIN=1 with ruby set\n' || printf 'FAIL: KEEP_BUILD_TOOLCHAIN=1 with ruby set\n'
) | tee "$F1/out.txt"
grep -q '^FAIL:' "$F1/out.txt" && fails=$((fails+1))
rm -rf "$F1"

bash -n "$REPO_DIR/sandbox.sh" && pass "sandbox.sh bash -n" || fail "sandbox.sh bash -n"
# ~/.rvm is no longer a directory in the group: a named group gets a docker volume
# (a bind mount cannot host an rvm install on macOS — see tests/test-rvm-volume.sh,
# which owns the volume assertions). The host group, whose bind mount of the
# real ~/.rvm was the one exception, is gone.
grep -q 'install -d "\$group_root/.rvm"' "$REPO_DIR/sandbox.sh" \
  && fail "sandbox.sh must NOT create a bind-mount .rvm dir (it is a volume now)" \
  || pass "sandbox.sh no longer creates a bind-mount .rvm dir"
grep -q 'add_mount_if_exists config_mount_flags "\$group_root/.rvm"' "$REPO_DIR/sandbox.sh" \
  && fail "sandbox.sh must never bind-mount .rvm (the host group that did is gone)" \
  || pass "sandbox.sh never bind-mounts .rvm"
grep -q 'RUBY_VERSIONS=' "$REPO_DIR/sandbox.sh" \
  && pass "sandbox.sh passes RUBY_VERSIONS" || fail "sandbox.sh passes RUBY_VERSIONS"

# Hosts the runtime rvm bootstrap + Ruby compile actually reach. Not obvious from
# the URLs in rvm-reconcile.sh, and each one silently breaks Ruby when missing:
#   get.rvm.io          where the reconcile downloads the installer from (it redirects
#                       to raw.githubusercontent.com, in base.txt below).
#   ftp.ruby-lang.org   rvm's ruby_url_fallback_1 (config/db) when cache.ruby-lang.org
#                       fails to serve the source tarball.
for h in get.rvm.io cache.ruby-lang.org keyserver.ubuntu.com ftp.ruby-lang.org; do
  grep -qx "$h" "$REPO_DIR/allowlist-domains.d/rvm.txt" \
    && pass "rvm.txt allowlists $h" || fail "rvm.txt allowlists $h"
done
# Bitbucket is not: rvm left it, and bitbucket.org and api.bitbucket.org answer 410
# for rvm (issue #474). Listed for nothing, bitbucket.org, which hosts anyone's
# repositories, was a way out of restricted mode for every image with Ruby. Nor
# does any fragment an image with Ruby always gets: rvm.txt and the ones
# build.sh includes for every image (allowlist_fragments() lists them).
for f in rvm base nvm pyenv; do
  for h in bitbucket.org api.bitbucket.org; do
    grep -qx "$h" "$REPO_DIR/allowlist-domains.d/$f.txt" \
      && fail "$f.txt must not allowlist $h (#474)" || pass "$f.txt does not allowlist $h (#474)"
  done
done

# rvm decides whether /etc/profile.d/rvm.sh is the "deprecated" loader by grepping it
# for rvm_stored_umask — a pure heuristic that never measures a umask. Without the
# line, every bootstrap prints "…is deprecated and causes you to have umask g+w set
# in your shell", which is a false positive for a per-user install (the g+w loader was
# the old SYSTEM-WIDE multi-user one). Capturing the umask before sourcing is also what
# rvm expects of a loader, so this is the correct script, not just a silenced warning.
grep -q 'rvm_stored_umask' "$REPO_DIR/Dockerfile" \
  && pass "profile.d rvm loader stores the umask (no spurious deprecation warning)" \
  || fail "profile.d rvm loader stores the umask (no spurious deprecation warning)"

# The GitHub hosts the installer downloads rvm itself from live in base.txt (always
# included), not in rvm.txt — assert them where they actually are, so moving one out
# of base.txt cannot silently break the Ruby bootstrap.
#   raw.githubusercontent.com           where get.rvm.io redirects (the installer and,
#                                       for `rvm get`, its .asc), and rvm's stable VERSION
#   github.com                          /rvm/rvm/archive/<v>.tar.gz + the release .asc
#   codeload.github.com                 where the archive URL redirects
#   release-assets.githubusercontent.com where the .asc release-asset URL redirects
#   api.github.com                      the tag list `stable` resolves from, used only
#                                       when the VERSION file cannot be read (#474)
for h in raw.githubusercontent.com github.com codeload.github.com release-assets.githubusercontent.com api.github.com; do
  grep -qx "$h" "$REPO_DIR/allowlist-domains.d/base.txt" \
    && pass "base.txt allowlists $h (rvm bootstrap download path)" \
    || fail "base.txt allowlists $h (rvm bootstrap download path)"
done

printf '\n%d failure(s)\n' "$fails"
exit "$fails"
