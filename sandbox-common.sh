#!/usr/bin/env bash
# sandbox-common.sh — shared library for the entry-point scripts beside it
# (build.sh, sandbox.sh, repo.sh, group.sh, project.sh and the rest).
#
# This file is meant to be SOURCED, not executed. It provides:
#   - configuration parsing for sandbox.conf (get_versions / is_enabled / ...)
#   - container-group helpers (validate/bootstrap ~/.ai-containers/<group>/)
#   - path + docker-volume name helpers
#   - the global repo-volume registry (~/.ai-containers/repos.conf)
#
# Every entry-point script that sources it lives in the same directory as this file.

# Guard against double-sourcing.
if [[ -n "${_SANDBOX_COMMON_SOURCED:-}" ]]; then
  return 0 2>/dev/null || exit 0
fi
_SANDBOX_COMMON_SOURCED=1

# The bash floor is declared once, in bash-floor.sh, and sourced here so the
# entry points that source this library inherit it.
# shellcheck source=SCRIPTDIR/bash-floor.sh
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/bash-floor.sh"

# ── Shared constants ────────────────────────────────────────────────────────────

# Directory containing this library (and the entry-point scripts beside it).
script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# SANDBOX_CONF overrides the component-config path (build.sh/sandbox.sh/repo.sh);
# used mainly as a test/override hook — normally unset so sandbox.conf is read.
config_file="${SANDBOX_CONF:-${script_dir}/sandbox.conf}"

# Descriptor library + host-side descriptor directory (container scripts default
# to /etc/ai-containers/tools.d; on the host we read the repo tree).
export TOOLS_D_DIR="${TOOLS_D_DIR:-${script_dir}/tools.d}"
# shellcheck source=/dev/null
source "${script_dir}/tools-lib.sh"

# Persisted per-project launcher config in two layers (both written by project-init.sh;
# KEY=value per line):
#   sandbox.env        — PORTABLE, tracked defaults (IMAGE_NAME, AI_CONTAINER_GROUP,
#                        CONTAINER_*, SANDBOX_MODE, SANDBOX_WORKDIR).
#   sandbox.local.env  — THIS MACHINE, gitignored (EXTRA_MOUNTS, REPOS, any override).
# Every entry point (build.sh / sandbox.sh / repo.sh) loads these, so all resolve the
# same config even when run directly instead of via the launcher.
#
# load_env_defaults sets each KEY only if it is not already SET (even to empty) → an
# inline/exported env var always wins. It PARSES (does not source): only KEY=value
# assignments are honoured, tolerating a leading `export` and stripping one layer of
# surrounding double quotes; no arbitrary code from the file runs. Precedence
# inline > local > portable is achieved by loading local BEFORE portable (first writer
# wins). File-format constraints (machine-generated files always satisfy these; noted for
# hand-editors): values are LITERAL — `$VAR`/`$(...)` are NOT expanded; comments must be on
# their own line (a `#` after a value is part of the value); use LF line endings. A
# double-quoted value may span lines (one list entry per line; blank and `#` lines
# inside are skipped) — see the comment in load_env_defaults.
#
# Keys that would hand control of the SHELL to the file are refused (env_key_denied).
# Parsing alone is not enough for that: `sandbox.env` is designed to be COMMITTED and
# shared with a team, and a perfectly well-formed `BASH_ENV=./x.sh` line would be
# exported and then executed by every child `bash` that build.sh / sandbox.sh / repo.sh
# spawn — arbitrary code from a "data" file, which is exactly what parsing is meant to
# prevent. These files configure the launcher, never the shell, so refusing the whole
# class costs nothing.
#
# sandbox.sh refuses the same keys in container.env, where they would reach the
# container's ROOT entrypoint before its first line runs
# (sandbox.sh: container_env_filter()), so the list is everything that acts at a
# process's start: bash's own start-up, the loader (every LD_*/DYLD_*,
# GLIBC_TUNABLES), and what glibc loads code or data from by path (GCONV_PATH,
# LOCPATH).
env_key_denied() {
  case "$1" in
    BASH_ENV|ENV|SHELLOPTS|BASHOPTS|CDPATH|IFS|PS4|PATH|\
    POSIXLY_CORRECT|BASH_COMPAT|BASH_XTRACEFD|GLOBIGNORE|\
    GCONV_PATH|LOCPATH|GLIBC_TUNABLES) return 0 ;;
    LD_*|DYLD_*) return 0 ;;   # the dynamic loader, Linux and macOS
    BASH_FUNC_*) return 0 ;;   # exported-function smuggling
  esac
  return 1
}

# The committed sandbox.env may set only what the launcher itself reads. Every key
# it sets is exported into the environment of docker, git and every tool
# build.sh / sandbox.sh / repo.sh run, and those read their own keys from it:
# DOCKER_CONFIG made the docker CLI load a "plugin" committed beside it, and
# `docker build` ran it as you (bugs review ENV-1). A deny-list cannot name every
# such key in every tool; an allow-list of the launcher's own can. Of those, the
# ones that expose THIS machine are not the shared file's to choose either
# (env_key_machine_only). tests/test-sandbox-env.sh holds the two lists to
# AGENTS.md's variable table: every variable there is in exactly one.
env_key_portable() {
  case "$1" in
    IMAGE_NAME|AI_CONTAINER_GROUP|SANDBOX_MODE|SANDBOX_WORKDIR|\
    SANDBOX_GIT_MAX|SANDBOX_LAUNCHER_MAX|SANDBOX_COPIES|SANDBOX_COPIES_IGNORED|\
    CONTAINER_CPUS|CONTAINER_MEMORY|CONTAINER_MEMORY_RESERVATION|CONTAINER_MEMORY_SWAP|\
    CONTAINER_NOFILE|CONTAINER_SHM_SIZE|CONTAINER_NAME|\
    REPO_BACKEND|REPOS_PATH|PREVIEW_PORTS|\
    SELF_HEALING_ENABLED|ALLOW_IPV6_BYPASS|SELINUX_LABEL|\
    SKILL_CHAR_BUDGET|SLASH_COMMAND_TOOL_CHAR_BUDGET) return 0 ;;
  esac
  return 1
}

# Launcher variables that only sandbox.local.env or your shell may set: a host
# path to mount (EXTRA_MOUNTS, the *_PATH pointers), the agent's identity
# (SANDBOX_UID=0 is a root shell), the file container.env is read from, a
# group's bootstrap (from:host copies your $HOME's), the tokens (the committer's
# identity for the agent; HEROKU_API_KEY is one) and GITLAB_HOST (where glab sends yours),
# GIT_USER_INITIALS (yours, in every branch the workflow
# plugins create), WORKFLOWS_ANSWER_RECOMMENDED (whether their sessions answer questions by
# themselves), WORKFLOWS_FABLE_ESCALATION (whether they write high-risk code on a model
# that costs you more), AI_MACHINE_NAME (this machine's name, shown in the container's
# status line), COLORTERM and TERM (what your terminal draws), and REPO_SEED_IMAGE (repo.sh runs it with ~/.ssh mounted). And REPOS (on Linux a registered repo is a live bind of a host
# checkout), REPO_VOLUME_PREFIX (which volumes repo.sh deletes), SANDBOX_COPIES_DIR
# (where the copies of your repositories are made, and removed), SANDBOX_COPIES_WALL
# (whether what makes them is confined), SANDBOX_COPIES_MINUTES (how long that may take on
# this machine), SANDBOX_MOUNT_TIME_CHECK (whether a container on this machine checks its mounts by
# their times), SANDBOX_GIT_LOCK (whether git's settings in your own folders are locked meanwhile),
# SANDBOX_CONF (a per-invocation override: it is read before these files load).
env_key_machine_only() {
  case "$1" in
    EXTRA_MOUNTS|VAULT_PATH|SPECS_PATH|DOCS_PATH|ARCHITECTURE_REPO_PATH|\
    SANDBOX_UID|SANDBOX_GID|SANDBOX_USER|SANDBOX_GROUP|SANDBOX_ENV_FILE|SANDBOX_ENV_PASSTHROUGH|\
    AI_CONTAINER_GROUP_INIT|\
    COPILOT_GITHUB_TOKEN|GITHUB_PERSONAL_ACCESS_TOKEN|GITHUB_TOKEN|REPO_SEED_IMAGE|\
    GITLAB_TOKEN|GITLAB_HOST|HEROKU_API_KEY|\
    GIT_USER_INITIALS|WORKFLOWS_ANSWER_RECOMMENDED|WORKFLOWS_FABLE_ESCALATION|AI_MACHINE_NAME|COLORTERM|TERM|\
    REPOS|REPO_VOLUME_PREFIX|REPO_HELPER_MEMORY|SANDBOX_COPIES_DIR|SANDBOX_COPIES_WALL|\
    SANDBOX_COPIES_MINUTES|SANDBOX_MOUNT_TIME_CHECK|SANDBOX_GIT_LOCK|SANDBOX_CONF) return 0 ;;
  esac
  return 1
}

# _image_repo <reference>: the repository a docker image reference names, as
# docker resolves it — lowercased, without a digest or tag, and without the
# default registry and its library/ namespace — so `ai-containers-seed:latest`
# and `docker.io/library/ai-containers-seed` compare equal to the seed image
# (security review of 0b40d6c).
_image_repo() {
  local r="${1,,}" last
  r="${r%%@*}"
  last="${r##*/}"
  [[ "$last" == *:* ]] && r="${r%:*}"
  r="${r#docker.io/}"; r="${r#index.docker.io/}"; r="${r#library/}"
  printf '%s' "$r"
}

# env_value_portable <key> <value>: the portable keys whose VALUE can still reach
# past the project are held inside it. A working dir is bind-mounted writable,
# so it is checked as a PATH, not as text: a repository can commit a symlink, and
# `../link` would pass any check on the spelling (env_portable_workdir).
env_value_portable() {
  case "$1" in
    # The seed image is run as root with your ~/.ssh mounted (repo.sh); a build
    # tagged with its name would replace it.
    IMAGE_NAME)
      local mine seed
      # Docker takes 255 for the name and 128 for the tag, and what follows goes by letters.
      (( ${#2} <= 384 )) || return 1
      mine="$(_image_repo "$2")"; seed="$(_image_repo "${REPO_SEED_IMAGE:-ai-containers-seed}")"
      # A local name only: a registry host or a namespace names an image this
      # project does not own (ENV-7).
      [[ "$2" != */* && "$mine" != ai-containers-seed && "$mine" != "$seed" ]]; return ;;
  esac
  return 0
}

# env_portable_workdir <env-file> <value>: prints the physical path a portable
# SANDBOX_WORKDIR names — resolved from the env file's directory (a project's
# .ai-containers), every symlink followed — and succeeds only if it is the
# project itself (that directory's parent). Nothing else: `.` is the launcher's
# own directory, which would be mounted writable for the agent to edit what the
# host runs next, a subdirectory could be swapped for a link between this check
# and the mount, and `@<repo>` is this machine's registry (the review of batch
# 2). The caller exports what this prints, so sandbox.sh mounts exactly what was
# checked, wherever it is launched from (tests/test-sandbox-env.sh).
env_portable_workdir() {
  local base root real
  [[ -n "$2" && "$2" != /* && "$2" != '~'* && "$2" != @* ]] || return 1
  base="$(cd "$(dirname "$1")" 2>/dev/null && pwd -P)" || return 1
  root="$(cd "$base/.." 2>/dev/null && pwd -P)" || return 1
  real="$(cd "$base" 2>/dev/null && cd "$2" 2>/dev/null && pwd -P)" || return 1
  [[ "$real" == "$root" ]] || return 1
  printf '%s' "$real"
}

# The machine-local sandbox.local.env is written by you, not by whoever can commit
# to the project, so it may carry other keys (a token, a seed image). Not the
# families whose tools load code or credentials by path, though: no launcher
# setting needs them, and they are where the next planted plugin would come from.
# GIT_USER_INITIALS is the one name kept: git reads no such variable, it is the
# workflow plugins' branch prefix (env_key_machine_only).
env_key_tool_config() {
  case "$1" in
    GIT_USER_INITIALS) return 1 ;;
    DOCKER_*|BUILDX_*|BUILDKIT_*|GIT_*|SSH_*) return 0 ;;
  esac
  return 1
}

# _ac_plain <text>: whether _ac_term would leave it as it is, tested without a
# fork: no C0 control or DEL, no C1 control as UTF-8 encodes it, no bidi override
# or isolate. check_config asks it of every key, where a fork each would cost a
# launch tenths of a second (BLD-8).
_ac_plain() {
  local LC_ALL=C
  [[ "$1" != *[[:cntrl:]]* && "$1" != *$'\xc2'[$'\x80'-$'\x9f']* \
     && "$1" != *$'\xe2\x80'[$'\xaa'-$'\xae']* && "$1" != *$'\xe2\x81'[$'\xa6'-$'\xa9']* ]]
}

# load_env_defaults <file> [portable|local]: portable (the default, the strict
# one) accepts only env_key_portable keys; local refuses env_key_tool_config ones.
load_env_defaults() {
  local file="$1" mode="${2:-portable}" line key val part open joined
  [[ -f "$file" ]] || return 0
  while IFS= read -r line || [[ -n "$line" ]]; do
    line="${line%$'\r'}"                         # tolerate a CRLF-authored file
    line="${line#"${line%%[![:space:]]*}"}"      # strip leading whitespace
    [[ -z "$line" || "$line" == '#'* ]] && continue
    case "$line" in                              # drop an optional `export` + any following whitespace
      export[[:space:]]*) line="${line#export}"; line="${line#"${line%%[![:space:]]*}"}" ;;
    esac
    [[ "$line" == *=* ]] || continue
    key="${line%%=*}"; val="${line#*=}"
    # A glob, whose ranges are ASCII's: those of a regular expression go by the user's language,
    # and in Turkish A to Z has no I, so SANDBOX_COPIES and many others were passed over unsaid.
    [[ "$key" == [A-Za-z_]* && "$key" != *[!A-Za-z0-9_]* ]] || continue
    # A value that is a bare opening quote (`KEY="`, trailing blanks allowed) continues
    # on the following lines, up to the line that ends with the closing quote — so a
    # long list (EXTRA_MOUNTS, REPOS) can be written one entry per line. Every line is
    # trimmed, blank and `#` lines inside are skipped, and the rest are joined with
    # single spaces. It is read in full BEFORE the key is refused or found already set,
    # so its continuation lines are never parsed as assignments. Only a BARE quote
    # opens one: `KEY="text` with its closing quote lost to a typo stays one line, as
    # it always was, rather than running on to the next one-line `X="..."` and
    # swallowing every key on the way (review of PR #317). A line inside that looks
    # like an assignment is warned about, since a value left open swallows those.
    joined=0
    if [[ "$val" =~ ^\"[[:space:]]*$ ]]; then
      open=1; joined=1; val=""
      while IFS= read -r part || [[ -n "$part" ]]; do
        part="${part%$'\r'}"
        part="${part#"${part%%[![:space:]]*}"}"; part="${part%"${part##*[![:space:]]}"}"
        [[ -z "$part" || "$part" == '#'* ]] && continue
        if [[ "$part" =~ ^(export[[:space:]]+)?([[:alpha:]_][[:alnum:]_]*)= ]]; then
          printf 'WARNING: %s=" in %s holds a line that looks like an assignment (%s=...); it is read as\n' \
            "$key" "$file" "${BASH_REMATCH[2]}" >&2
          printf '         part of the value. If %s should have ended before it, close the quote.\n' "$key" >&2
        fi
        if [[ "$part" == *'"' ]]; then
          part="${part%\"}"; part="${part%"${part##*[![:space:]]}"}"; open=0
        fi
        [[ -n "$part" ]] && val="${val:+$val }$part"
        (( open )) || break
      done
      if (( open )); then
        printf 'WARNING: ignoring %s=" in %s — its closing quote never comes, so the rest of the file was read as its value.\n' \
          "$key" "$file" >&2
        return 0
      fi
    fi
    # Removed keys say so, from either file: moved to sandbox.local.env they would
    # do nothing (review of batch 11; CHANGELOG).
    case "$key" in
      SANDBOX_GIT_FIXTURES|AI_CONTAINER_HOST_ACK)
        printf 'WARNING: ignoring %s=... in %s — that key was removed and is no longer used.\n' "$key" "$file" >&2
        continue ;;
    esac
    if env_key_denied "$key"; then
      printf 'WARNING: ignoring %s=... in %s — that key controls the shell, not the launcher.\n' \
        "$key" "$file" >&2
      continue
    fi
    if [[ "$mode" == local ]] && env_key_tool_config "$key"; then
      printf 'WARNING: ignoring %s=... in %s — that key configures docker, git or ssh, not the launcher;\n' \
        "$key" "$file" >&2
      printf '         set it in your shell if you need it.\n' >&2
      continue
    fi
    if [[ "$mode" != local ]] && env_key_machine_only "$key"; then
      printf 'WARNING: ignoring %s=... in %s — a shared sandbox.env cannot set what exposes\n' \
        "$key" "$file" >&2
      printf '         this machine (a host path, an identity, a token); put it in sandbox.local.env or your shell.\n' >&2
      continue
    fi
    if [[ "$mode" != local ]] && ! env_key_portable "$key"; then
      printf 'WARNING: ignoring %s=... in %s — a shared sandbox.env sets only the launcher'\''s own\n' \
        "$key" "$file" >&2
      printf '         keys; put it in sandbox.local.env (this machine) or your shell.\n' >&2
      continue
    fi
    # Strip surrounding double quotes only as a MATCHED pair, so a value that legitimately
    # contains one quote is not silently mangled. A joined value already lost its
    # quotes; what its entries carry is kept, as the report's reader keeps it.
    if (( ! joined )) && [[ ${#val} -ge 2 && "$val" == '"'*'"' ]]; then val="${val:1:${#val}-2}"; fi
    if [[ "$mode" != local && "$key" == SANDBOX_WORKDIR ]]; then
      if ! val="$(env_portable_workdir "$file" "$val")"; then
        printf 'WARNING: ignoring SANDBOX_WORKDIR=... in %s — from a shared sandbox.env it can only be\n' "$file" >&2
        printf '         the project (..); set any other working dir in sandbox.local.env.\n' >&2
        continue
      fi
    fi
    # Whoever commits sandbox.env chooses its values, and a value is printed in
    # places no one can list for good (LNCH-37's review): one holding a control or
    # bidi character is refused here, by its key, before anything prints it.
    if [[ "$mode" != local ]] && ! _ac_plain "$val"; then
      printf 'WARNING: ignoring %s=... in %s — it holds a control or bidi character (not shown);\n' \
        "$key" "$file" >&2
      printf '         set it in sandbox.local.env.\n' >&2
      continue
    fi
    if [[ "$mode" != local ]] && ! env_value_portable "$key" "$val"; then
      printf 'WARNING: ignoring %s=... in %s — from a shared sandbox.env it must stay inside the\n' \
        "$key" "$file" >&2
      printf '         project (not the seed image, not a registry name, no longer than a name can be); set it in sandbox.local.env.\n' >&2
      continue
    fi
    [[ -n "${!key+x}" ]] && continue             # already SET (inline env or earlier file) wins — even if empty
    printf -v "$key" '%s' "$val"
    # shellcheck disable=SC2163  # intentional dynamic export by name: $key holds the identifier just set via printf -v above
    export "$key"
    # A committed IMAGE_NAME is the one build.sh checks before retagging (ENV-7).
    if [[ "$mode" != local && "$key" == IMAGE_NAME ]]; then ai_containers_image_portable=1; fi
    # The settings that this launch has from the shared file, and from nowhere else.
    if [[ "$mode" != local ]]; then ai_containers_shared_keys+=" $key "; fi
  done < "$file"
}
ai_containers_shared_keys=""
load_env_defaults "${script_dir}/sandbox.local.env" local     # this machine (higher precedence)
load_env_defaults "${script_dir}/sandbox.env" portable        # portable defaults

# docker build of today (buildx) starts git in the folder it builds from, which lies in the
# project's repository, to note its commit and address in the image: with all of that
# repository's settings, and before a launch has looked at any of them. Nothing here reads
# those notes, so buildx is told not to ask, whatever the shell says. After both files, which
# may not set these either (env_key_portable(), env_key_tool_config()).
export BUILDX_GIT_INFO=0 BUILDX_GIT_LABELS=0
# shellcheck disable=SC2034  # consumed by sandbox.sh/build.sh, which source this file
image_name="${IMAGE_NAME:-ai-sandbox}"

# Fixed, project-independent name for the small repo.sh seeding helper image
# (Alpine + git/openssh-client/rsync/bash). It is deliberately NOT derived from
# IMAGE_NAME: the helper is generic, so one shared image is built once and reused
# by every project instead of one near-identical copy per project image.
# Override with REPO_SEED_IMAGE to reuse an existing image.
# shellcheck disable=SC2034  # consumed by repo.sh, which sources this file
seed_image="${REPO_SEED_IMAGE:-ai-containers-seed}"

# Global (group-independent) repo registry. Repo volumes are code, not
# credentials, so they live OUTSIDE the per-group dotfile trees and are shared
# by containers in any group.
ai_containers_root="${HOME}/.ai-containers"
repo_registry_file="${ai_containers_root}/repos.conf"

# Drop the image a rebuild has just replaced, so a dangling layer set does not
# accumulate per rebuild, per project (an ordinary rebuild leaves a few hundred
# MB behind; a --no-cache rebuild leaves the whole multi-GB image dangling).
#
# Deliberately narrow: one explicit image ID, skipped entirely if the image still
# carries any tag, and `docker rmi` WITHOUT --force so an image a container still
# references is kept. Never a broad `docker image prune`: the daemon's store is
# shared with the ai-containers-seed image and every other project's image.
remove_replaced_image() {
  local old_id="$1" new_id="${2:-}"
  [[ -n "$old_id" && "$old_id" != "$new_id" ]] || return 0

  local short="${old_id#sha256:}"; short="${short:0:12}"

  # An inspect that FAILS means the image is already gone: Docker's containerd
  # image store, Docker Desktop's default, deletes an image when a build moves
  # its last tag away. The tag count is read only from an inspect that
  # succeeded. It was `$(inspect … || printf '0')`, and Docker 29's inspect
  # prints an empty line even when it fails, so that read "\n0", not "0", and
  # every rebuild there reported a tag on an image that no longer existed.
  local tag_count
  if tag_count="$(docker image inspect --format '{{len .RepoTags}}' "$old_id" 2>/dev/null)"; then
    if [[ "$tag_count" != "0" ]]; then
      printf 'NOTE: the replaced image %s still carries a tag — left in place.\n' "$short" >&2
      return 0
    fi
    if docker rmi "$old_id" >/dev/null 2>&1; then
      printf 'Removed the image this build replaced (%s).\n' "$short" >&2
    else
      printf 'NOTE: could not remove the replaced image %s (a container still references it). Reclaim later with: docker image prune\n' "$short" >&2
    fi
  fi
  printf 'Tip: old build-cache records can be reclaimed with: docker builder prune --filter unused-for=720h\n' >&2
}

# ── Config helpers ──────────────────────────────────────────────────────────────

check_config() {
  if [[ ! -f "$config_file" ]]; then
    printf 'ERROR: sandbox.conf not found in %s\n' "$script_dir" >&2
    exit 1
  fi
  # Readable too: every read below is `grep … 2>/dev/null`, so an unreadable file
  # passed as one with no keys set, and built or launched with nothing on
  # (bugs review BLD-8).
  if [[ ! -r "$config_file" ]]; then
    printf 'ERROR: %s cannot be read\n' "${config_shown:-$config_file}" >&2
    exit 1
  fi

  # One-time whole-file scan for a duplicated key=value line (e.g. from a bad
  # manual edit or an interrupted reconcile). Deliberately done here rather than
  # inside get_versions(): check_config is always invoked as a plain statement
  # (never via $(...) command substitution), so `exit` here actually terminates
  # the script — inside get_versions(), which every caller wraps in $(...),
  # `exit` would only kill that subshell and be silently swallowed, which is
  # exactly the bug this fix corrects.
  # Note: grep -oE exits 1 on zero matches; || true prevents that from being
  # swallowed by set -e when the file contains only comments/blanks.
  local dups
  dups="$(LC_ALL=C grep -oE '^[A-Za-z0-9_-]+=' "$config_file" 2>/dev/null | sed 's/=$//' | sort | uniq -d || true)"
  if [[ -n "$dups" ]]; then
    printf 'ERROR: duplicate key(s) in %s:\n%s\n' "${config_shown:-$config_file}" "$dups" >&2
    exit 1
  fi
  # ON and OFF are compared literally everywhere (is_enabled, is_active,
  # version_list), so a lowercase on/off is read as a version: `ruby=off` brought
  # back the ruby=OFF defect — `rvm install off` on every start — `dtctl=on` was a
  # download of tag "von", and `c-toolchain=on` was silently OFF (bugs review
  # BLD-6). Here and not in build.sh's validate_config alone: ruby installs at run
  # time, so sandbox.sh must refuse it too (review of batch 6).
  # Each value read from its own line in bash, as get_versions() reads it (the
  # text after the first `=`, an inline comment cut, whitespace trimmed): the
  # duplicate check above leaves one line per key, so it is that key's value.
  # Calling get_versions() per key cost three processes each, about 0.1 s per
  # launch and build on Linux (bugs review BLD-8).
  local _line _key _val
  while IFS= read -r _line; do
    _key="${_line%%=*}"; _val="${_line#*=}"
    _val="${_val%%#*}"
    _val="${_val#"${_val%%[![:space:]]*}"}"
    _val="${_val%"${_val##*[![:space:]]}"}"
    # sandbox.conf is committed, and build.sh's validate_config prints the value
    # it refuses: one holding an escape sequence reached the terminal as it was
    # (bugs review BLD-14). Refused here, before anything prints it, by its key.
    if ! _ac_plain "$_val"; then
      printf "ERROR: %s's value in %s holds a control or bidi character (not shown); write it as plain text.\n" \
        "$_key" "$(_ac_term "${config_shown:-$config_file}")" >&2
      exit 1
    fi
    if [[ "$_val" != ON && "$_val" != OFF ]] && [[ "${_val^^}" == ON || "${_val^^}" == OFF ]]; then
      printf 'ERROR: %s=%s must be written in capitals: %s=%s.\n' "$_key" "$_val" "$_key" "${_val^^}" >&2
      printf '       Lowercase is not the boolean: it is read as a version.\n' >&2
      exit 1
    fi
  done < <(LC_ALL=C grep -E '^[A-Za-z0-9_-]+=' "$config_file")
}

# Returns empty string if the key is absent or has no value. The first line that
# starts with `<key>=` decides, and its value is everything after that first `=`.
# One awk, where this was grep | head | cut: a launch reads sixty-odd keys, the
# config digest among them (issue #462), and each process costs a fork. The key
# is matched as text (index(), through ENVIRON so awk reads no escapes in it),
# not as grep's regex, and in the C locale, so every byte of the file is a byte.
get_versions() {
  local key="$1"
  local raw
  raw=$(_GV_KEY="${key}=" LC_ALL=C awk 'index($0, ENVIRON["_GV_KEY"]) == 1 { print substr($0, length(ENVIRON["_GV_KEY"]) + 1); exit }' "$config_file" 2>/dev/null)
  # Strip inline comments (e.g. "21 # LTS version" → "21")
  raw="${raw%%#*}"
  # Trim whitespace
  raw="${raw#"${raw%%[![:space:]]*}"}"
  raw="${raw%"${raw##*[![:space:]]}"}"
  printf '%s' "$raw"
}

# Returns 0 if the component is set to ON in sandbox.conf, 1 otherwise.
is_enabled() {
  [[ "$(get_versions "$1")" == "ON" ]]
}

# Returns 0 if at least one of the given components is ON.
any_enabled() {
  local c
  for c in "$@"; do
    if is_enabled "$c"; then return 0; fi
  done
  return 1
}

# Returns 0 if a key is ON or has a non-empty version value (i.e. the component is active).
is_active() {
  local val; val=$(get_versions "$1")
  [[ -n "$val" && "$val" != "OFF" ]]
}

# Returns 0 if the version-list key has at least one version set.
#
# An explicit `OFF` counts as NOT set. Version-list keys document "leave empty to skip",
# but `OFF` is the skip value for every boolean key in the same file, so writing
# `ruby=OFF` / `db-clients=OFF` is a natural mistake — and the Dockerfile already treats
# it as "skip" for angular-cli (`[ "$ANGULAR_CLI_VERSION" != "OFF" ]`). Without this,
# `ruby=OFF` would bake the whole Ruby build toolchain AND ship RUBY_VERSIONS="OFF" into
# the container, making rvm-reconcile.sh bootstrap rvm and fail `rvm install OFF` on
# every single container start. Keeps has_versions consistent with is_active.
has_versions() {
  local val
  val="$(get_versions "$1")"
  [[ -n "$val" && "$val" != "OFF" ]]
}

# Echo a version-list key's VALUE with an explicit `OFF` normalised to EMPTY, so
# `ruby=OFF` / `rust=OFF` / `db-clients=OFF` behave like the documented `key=` skip
# instead of being passed downstream as the literal string "OFF" — which would reach a
# build arg or the container env and be treated as a version (`rvm install OFF`,
# `rustup toolchain install OFF`, an unknown db-client). Use this — not get_versions —
# wherever a version-list value is EMITTED; get_versions must keep returning "OFF"
# verbatim because boolean keys legitimately hold it.
version_list() {
  local val; val="$(get_versions "$1")"
  [[ "$val" == "OFF" ]] && val=""
  printf '%s' "$val"
}

# Returns 0 if any of the given version-list keys have at least one version set.
any_has_versions() {
  local k
  for k in "$@"; do
    if has_versions "$k"; then return 0; fi
  done
  return 1
}

# enabled_agents_csv — comma-separated sandbox.conf agent keys that are ON.
# Consumed by sandbox.sh to tell the container which agents to install skills for.
enabled_agents_csv() {
  local a out=()
  for a in claude-code copilot codex gemini kiro; do
    is_enabled "$a" && out+=("$a")
  done
  local IFS=,; printf '%s' "${out[*]}"
}

# runtime_tools_csv — comma-separated sandbox.conf keys for the agent-tier tools
# installed at container start into the group-mounted ~/.ai-tools (NOT kiro, which
# stays baked). Consumed by sandbox.sh (-e AI_RUNTIME_TOOLS) and agent-tools-reconcile.sh.
runtime_tools_csv() {
  local a out=()
  for a in claude-code copilot codex gemini graphify vale mkdocs; do
    is_enabled "$a" && out+=("$a")
  done
  local IFS=,; printf '%s' "${out[*]}"
}

# services_csv — comma-separated name=value for every in-container server key that
# is ACTIVE (ON or a pinned version), e.g. "postgres=17". is_active, not
# is_enabled: a pinned major must start the server too, and the value travels
# with the name so start-services.sh can tell an image built for another major.
# Consumed by sandbox.sh (-e AI_SERVICES) and start-services.sh. Empty when none.
services_csv() {
  local s out=()
  for s in postgres redis mysql mariadb mongo; do
    is_active "$s" && out+=("$s=$(get_versions "$s")")
  done
  local IFS=,; printf '%s' "${out[*]}"
}

# Convert a comma-separated version list to a space-separated list for build args.
versions_to_space() {
  printf '%s' "$1" | tr ',' ' '
}

# android_sdk_package_names — android-sdk-packages, one entry per line: each
# comma entry trimmed of surrounding blanks, empty entries dropped, OFF meaning
# none. Split with read, never an unquoted expansion, which would glob-expand
# the user's text (`ndk*` becoming a file name that passes the check).
android_sdk_package_names() {
  local raw e parts=()
  raw="$(version_list android-sdk-packages)"
  IFS=, read -r -a parts <<<"$raw"
  for e in ${parts[@]+"${parts[@]}"}; do
    e="${e#"${e%%[![:space:]]*}"}"
    e="${e%"${e##*[![:space:]]}"}"
    [[ -n "$e" ]] && printf '%s\n' "$e"
  done
  return 0
}

# android_sdk_arch — the architecture the image runs on: the docker daemon's
# (`docker version`'s Server.Arch), not the launching shell's `uname -m`, which a
# bash under Rosetta answers x86_64 on Apple silicon, where Docker Desktop's VM
# and its images are arm64 (bugs review BLD-13). Where docker gives no name of an
# architecture, the shell's. AI_CONTAINERS_ARCH stands in for both in tests.
android_sdk_arch() {
  local a
  if [[ -n "${AI_CONTAINERS_ARCH:-}" ]]; then
    printf '%s' "$AI_CONTAINERS_ARCH"
  elif a="$(docker version --format '{{.Server.Arch}}' 2>/dev/null)" && [[ "$a" =~ ^[A-Za-z0-9_]+$ ]]; then
    printf '%s' "$a"
  else
    uname -m
  fi
}

# host_supports_android_sdk — 0 when the image can run the Android SDK's Linux
# tools, which Google ships for x86-64 only (adb, build-tools, the NDK, CMake,
# aapt2): spec D15. The architecture judged is left in ANDROID_SDK_ARCH, for the
# warning to name without asking docker again.
host_supports_android_sdk() {
  ANDROID_SDK_ARCH="$(android_sdk_arch)"
  case "$ANDROID_SDK_ARCH" in
    x86_64|amd64) return 0 ;;
    *) return 1 ;;
  esac
}

# Returns 0 if the db-clients list (comma-separated in sandbox.conf) contains
# the given client name (pg | mysql | mongo).
db_clients_has() {
  local want="$1" c
  local IFS=,
  for c in $(version_list db-clients); do
    [[ "${c// /}" == "$want" ]] && return 0
  done
  return 1
}

# ── Path + volume-name helpers ──────────────────────────────────────────────────

# Resolve a path to an ABSOLUTE path, following symlinks where possible.
# Portable across GNU and BSD/macOS. Critical for `docker run -v`: a RELATIVE
# source is treated by Docker as a named-volume reference.
resolve_path() {
  local p="$1"
  if command -v greadlink >/dev/null 2>&1; then
    greadlink -f -- "$p" 2>/dev/null && return 0
  elif readlink -f -- "$p" >/dev/null 2>&1; then
    readlink -f -- "$p"
    return 0
  fi
  if [[ -d "$p" ]]; then
    (cd -P -- "$p" 2>/dev/null && pwd -P) && return 0
  fi
  case "$p" in
    /*) printf '%s' "$p" ;;
    *)  printf '%s/%s' "$PWD" "${p#./}" ;;
  esac
}

# Sanitize an arbitrary string into a token safe for a Docker volume name
# (Docker allows [a-zA-Z0-9][a-zA-Z0-9_.-]*). Non-conforming chars collapse to
# underscores; leading separators are stripped.
sanitize_volume_token() {
  local s="$1"
  s="$(printf '%s' "$s" | tr -c 'a-zA-Z0-9_.-' '_')"
  s="${s#_}"
  printf '%s' "$s"
}

# Validate a user-supplied repo name (used as part of a volume name and as the
# registry key). Same character class as group names for consistency.
validate_repo_name() {
  local name="$1"
  [[ "$name" == [a-z0-9]* && "$name" != *[!a-z0-9-]* && ${#name} -le 64 ]] || {
    printf "Invalid repo name '%s'. Allowed: lowercase letters, digits, dashes; 1-64 chars; must start with alphanum.\n" "$name" >&2
    return 1
  }
}

# Prefix for repo-volume names. Fixed and project-independent so a repo volume is
# GLOBAL: one volume per repo name, shared across ALL projects/images and ALL
# container groups — mount it into any number of containers with no IMAGE_NAME
# juggling. This matches the repo registry, which has always been global (keyed by
# name only). It deliberately does NOT embed $image_name (the old scheme made one
# registry entry resolve to a different, usually missing, volume in every project).
# Override REPO_VOLUME_PREFIX only if you want the legacy per-image scoping back —
# e.g. REPO_VOLUME_PREFIX="$IMAGE_NAME".
repo_volume_prefix="$(sanitize_volume_token "${REPO_VOLUME_PREFIX:-ai-containers}")"

# Docker volume name backing a registered repo (the shared, read base copy).
repo_volume_name() {
  printf '%s-repo-%s' "$repo_volume_prefix" "$(sanitize_volume_token "$1")"
}

# Docker volume name for a per-workspace writable working copy of a repo.
#   $1 = repo name, $2 = working-copy tag — the LAUNCH directory's basename plus
#        a checksum of its full path (see workcopy_tag), not the primary
#        workspace: two launches from different directories must not share a copy.
repo_workcopy_volume_name() {
  printf '%s-repo-%s--wc-%s' "$repo_volume_prefix" "$(sanitize_volume_token "$1")" "$(sanitize_volume_token "$2")"
}

# workcopy_tag <launch_dir>: the tag a launch from that directory names its
# per-workspace working copies with — the sanitised basename, `_`, then the first
# eight digits of the full path's cksum. One function for sandbox.sh and for
# `project.sh mv`, which must name a moved copy exactly as the next launch will.
workcopy_tag() {
  printf '%s_%s' "$(sanitize_volume_token "$(basename "$1")")" \
    "$(printf '%s' "$1" | cksum | tr -cd '0-9' | cut -c1-8)"
}

# ── Repo volume labels (volumes as the source of truth) ──────────────────────────
#
# Docker volume labels make repo volumes SELF-DESCRIBING, so `docker volume ls` +
# `docker volume inspect` can act as the source of truth for which repos exist and
# their metadata. The registry (repos.conf) is then only authoritative for:
#   (a) Linux bind-backend repos, which have no volume to label, and
#   (b) the mutable last-synced timestamp (docker labels are immutable after
#       creation, so a value that changes on every sync cannot live in a label).
# `repo.sh reindex` rebuilds the registry from these labels.
#
# Label keys:
#   ai-containers.repo       repo name           (base volumes + working copies)
#   ai-containers.type       git | path          (base volumes)
#   ai-containers.source     git URL or host path (base volumes)
#   ai-containers.workcopy   1                    (working copies only)
#   ai-containers.launch-dir host launch dir      (working copies only)

# Create the labeled base volume backing a repo (idempotent — docker volume
# create is a no-op if the volume already exists, but does not update labels).
repo_base_volume_create() {
  local name="$1" type="$2" source="$3"
  docker volume create \
    --label "ai-containers.repo=${name}" \
    --label "ai-containers.type=${type}" \
    --label "ai-containers.source=${source}" \
    "$(repo_volume_name "$name")" >/dev/null
}

# Echo a single label value from a docker volume ('' if absent or volume gone).
# From docker_volume_labels_load()'s table when it covers that volume and key (a
# repo volume it does not list did not exist, and has none), else by an inspect.
docker_volume_label() {
  local vol="$1" key="$2"
  if _vl_covers "$vol" && [[ " ${_vl_keys[*]} " == *" $key "* ]]; then
    printf '%s' "${_vl_cache["$vol|$key"]-}"
    return 0
  fi
  docker volume inspect --format "{{if .Labels}}{{index .Labels \"${key}\"}}{{end}}" "$vol" 2>/dev/null || true
}

# docker_volume_present <vol>: the volume exists, by the table when it covers it.
docker_volume_present() {
  if _vl_covers "$1"; then [[ -n "${_vl_known[$1]+x}" ]]; return; fi
  docker volume inspect "$1" >/dev/null 2>&1
}

# _vl_covers <vol>: the table is loaded and lists every volume <vol> could be.
_vl_covers() { [[ -n "$_vl_loaded" && "$1" == "$_vl_loaded"* ]]; }

# docker_volume_labels_load: the labels of every repo volume, by one
# `docker volume ls`, into a table docker_volume_label(), docker_volume_present()
# and volumes_named() read. Discovery and the tables of `repo.sh list`, `gc` and
# `reindex` read one to three labels of each volume, an inspect each, about 28 ms
# apiece (REPO-12). Run it in the shell that then reads: the command
# substitutions those reads run in inherit the table, where one filled inside
# them would die with it. The table COVERS every volume under the repo prefix,
# so one it does not list did not exist when it was loaded (`_vl_covers`). A
# key it does not load, a name outside the prefix, a failed listing, and a
# `docker` whose `volume ls` ignores --format all go to docker, as before.
#
# Each value is printed as JSON, so none can hold a newline or the 0x1f between
# fields: a launch directory with a newline forged whole records otherwise (its
# review, M2). A value that needed any escaping drops the table altogether. The
# names keep docker's order (`_vl_names`), which sorts them naturally, `p_9`
# before `p_10`; a sort here differed by locale (its review, M1).
_vl_keys=(ai-containers.repo ai-containers.type ai-containers.workcopy ai-containers.source ai-containers.launch-dir
          ai-containers.owner)
declare -gA _vl_cache=() _vl_known=()
declare -ga _vl_names=()
_vl_loaded=""
docker_volume_labels_load() {
  local fmt k line i out v
  local -a f=()
  fmt='{{.Name}}'
  for k in "${_vl_keys[@]}"; do fmt+='{{"\x1f"}}{{json (.Label "'"$k"'")}}'; done
  _vl_cache=() _vl_known=() _vl_names=() _vl_loaded=""
  out="$(docker volume ls --filter "name=${repo_volume_prefix}-repo-" --format "$fmt" 2>/dev/null)" || return 0
  while IFS= read -r line; do
    [[ -n "$line" ]] || continue
    # A `docker volume ls` that printed names alone ignored --format: no table.
    if [[ "$line" != *$'\x1f'* ]]; then _vl_cache=() _vl_known=() _vl_names=(); return 0; fi
    IFS=$'\x1f' read -r -a f <<<"$line"
    [[ "${f[0]}" == "${repo_volume_prefix}-repo-"* ]] || continue
    for (( i = 0; i < ${#_vl_keys[@]}; i++ )); do
      v="${f[i+1]-}"
      # A JSON string with nothing escaped in it, or no table at all.
      if [[ "$v" != '"'*'"' || ${#v} -lt 2 || "${v:1:${#v}-2}" == *[\\\"]* ]]; then
        _vl_cache=() _vl_known=() _vl_names=(); return 0
      fi
      _vl_cache["${f[0]}|${_vl_keys[i]}"]="${v:1:${#v}-2}"
    done
    _vl_known["${f[0]}"]=1
    _vl_names+=("${f[0]}")
  done <<<"$out"
  _vl_loaded="${repo_volume_prefix}-repo-"
  return 0
}

# Echo each existing volume whose name STARTS WITH <prefix>, exactly. Docker's
# `name=` filter is an unanchored regex, so it is only a coarse pre-filter here:
# under REPO_VOLUME_PREFIX=prj it also returned myprj-repo-*, and a `.` in a prefix
# matched any character — and rm, reset and gc delete what discovery returns
# (bugs review PRJ-5).
volumes_named() {
  local v
  # From the label table when it lists every volume that could match, in the
  # order docker gave them.
  if _vl_covers "$1"; then
    for v in ${_vl_names[@]+"${_vl_names[@]}"}; do
      if [[ "$v" == "$1"* ]]; then printf '%s\n' "$v"; fi
    done
    return 0
  fi
  while IFS= read -r v; do
    [[ -n "$v" && "$v" == "$1"* ]] && printf '%s\n' "$v"
  done < <(docker volume ls --quiet --filter "name=$1" 2>/dev/null || true)
}

# repo_volume_kind <vol>: base | workcopy | other. Decided positively, by the repo
# its label names: its base volume is exactly repo_volume_name(<repo>), a working
# copy starts with that plus `--wc-`. A name alone cannot tell — repo `docs`'s
# working copy `ui` and a repo named `docs--wc-ui` share a volume name — and
# anything that is neither (a base volume under a nested prefix, say
# prjx-repo-team-repo-x labelled x) is `other` and left alone: taking whatever was
# not a base for a working copy let gc delete one (review of batch 4, finding 1).
# Unlabelled (before labels existed), a `--wc-` in the name decides, as it did,
# unless the registry says otherwise (unlabelled_owner() below).
repo_volume_kind() {
  local r; r="$(docker_volume_label "$1" 'ai-containers.repo')"
  if [[ -n "$r" ]]; then
    if [[ "$1" == "$(repo_volume_name "$r")" ]]; then printf 'base\n'
    elif [[ "$1" == "$(repo_volume_name "$r")--wc-"* ]]; then printf 'workcopy\n'
    else printf 'other\n'; fi
  elif [[ "$1" == *--wc-* ]]; then
    case "$(unlabelled_owner "$1")" in base\ *) printf 'base\n' ;; *) printf 'workcopy\n' ;; esac
  else printf 'base\n'; fi
}

# unlabelled_owner <vol>: for a volume with no ai-containers.repo label (made
# before labels), whose it is by the registry: `base <repo>` when it is exactly a
# registered repo's base volume, else `workcopy <repo>` for the registered repo
# whose base is its longest `<base>--wc-` prefix, or `workcopy` alone. A repo
# named docs--wc-ui, from before `--` was refused in names, has a base that reads
# as docs' working copy ui, and gc, rm and reset of docs deleted it (REPO-12).
# Names are compared as text: a registered name is [a-z0-9-]+, which
# repo_volume_name() leaves as it is, so no process per repo is needed.
unlabelled_owner() {
  local stem n best=""
  stem="${1#"${repo_volume_prefix}-repo-"}"
  [[ "$stem" != "$1" ]] || { printf 'workcopy\n'; return 0; }
  while IFS= read -r n; do
    [[ -n "$n" ]] || continue
    [[ "$stem" == "$n" ]] && { printf 'base %s\n' "$n"; return 0; }
    [[ "$stem" == "$n--wc-"* && ${#n} -gt ${#best} ]] && best="$n"
  done < <(repo_registry_names)
  printf 'workcopy%s\n' "${best:+ $best}"
}

# Echo each existing base repo volume name (EXCLUDING working copies), one/line.
repo_base_volumes() {
  local v
  while IFS= read -r v; do
    [[ "$(repo_volume_kind "$v")" == base ]] && printf '%s\n' "$v"
  done < <(volumes_named "${repo_volume_prefix}-repo-")
  return 0
}

# Echo existing working-copy volume names, one per line.
#   $1 (optional) = repo name → only that repo's working copies (named
#   <base>--wc-*, and labelled as that repo's when labelled); else all repos'.
repo_workcopy_volumes() {
  local name="${1:-}" v r o
  if [[ -n "$name" ]]; then
    while IFS= read -r v; do
      r="$(docker_volume_label "$v" 'ai-containers.repo')"
      if [[ -n "$r" ]]; then
        [[ "$r" == "$name" ]] && printf '%s\n' "$v"
        continue
      fi
      # Unlabelled: this repo's only when the registry gives it to no other, and
      # it is no registered repo's base (REPO-12, its review: rm, reset and gc
      # --repo of docs deleted the base of a legacy repo docs--wc-ui).
      o="$(unlabelled_owner "$v")"
      [[ "$o" == workcopy || "$o" == "workcopy $name" ]] && printf '%s\n' "$v"
    done < <(volumes_named "$(repo_volume_name "$name")--wc-")
  else
    while IFS= read -r v; do
      [[ "$(repo_volume_kind "$v")" == workcopy ]] && printf '%s\n' "$v"
    done < <(volumes_named "${repo_volume_prefix}-repo-")
  fi
  return 0
}

# Echo the repo name backing a base volume: prefer the label, fall back to
# stripping the "<prefix>-repo-" prefix from the volume name.
repo_name_from_volume() {
  local vol="$1" n
  n="$(docker_volume_label "$vol" 'ai-containers.repo')"
  [[ -z "$n" ]] && n="${vol#"${repo_volume_prefix}"-repo-}"
  # Emit a trailing newline so callers that iterate over multiple volumes
  # (e.g. cmd_list) get one name per line. Command-substitution callers
  # (name="$(repo_name_from_volume ...)") strip the trailing newline, so this
  # is safe for them too.
  printf '%s\n' "$n"
}

# ── SELinux daemons ─────────────────────────────────────────────────────────────
#
# A Docker daemon with "selinux-enabled": true (openSUSE Tumbleweed and Fedora ship
# it so) runs every container as container_t, which may read only files labelled
# for containers. Measured on openSUSE Tumbleweed, Docker 29.7.2: a bind mount of a
# host directory lists as `Permission denied` inside the container, and the
# restricted-mode firewall cannot start, because container_t may not make the
# kernel load ip_set_hash_net, nfnetlink_log or xt_NFLOG on first use (`ipset
# create` reports "set type not supported"). AppArmor on Ubuntu blocks neither.
#
# selinux_security_opt prints the `docker run` option that runs a container
# without an SELinux label, which fixes both, or prints nothing. Every docker run
# that bind-mounts a host path passes it; a volume-to-volume copy has no reason
# to. Not `:z`: that relabels the host directory itself — the user's real repos,
# vault and specs, on every launch — and leaves the module loading refused.
#
# SELINUX_LABEL chooses: auto (the default, and an empty value) asks the daemon,
# disable always passes the option, keep never does — for a host whose mounted
# directories carry a container label and whose modules load at boot. Anything
# else is refused, rc 1. A `docker info` that fails counts as no SELinux: the
# docker run after it reports an unreachable daemon better than this could.
selinux_security_opt() {
  local opts
  case "${SELINUX_LABEL:-auto}" in
    keep)    return 0 ;;
    disable) ;;
    auto)
      opts="$(docker info --format '{{json .SecurityOptions}}' 2>/dev/null)" || return 0
      [[ "$opts" == *'"name=selinux"'* ]] || return 0 ;;
    *)
      printf 'ERROR: SELINUX_LABEL=%s — expected auto, disable or keep.\n' "$(_ac_term "$SELINUX_LABEL")" >&2
      return 1 ;;
  esac
  printf '%s\n' '--security-opt=label=disable'
}

# ── The seed helper image ────────────────────────────────────────────────────────

# Built on demand from Dockerfile.seed, independent of the (large, slow) sandbox
# image, which typically does not exist yet when repos are first seeded.
seed_dockerfile="${script_dir}/Dockerfile.seed"

# Ensure the seed helper image exists, building it on demand from Dockerfile.seed.
# If REPO_SEED_IMAGE points at an image that is already present we use it as-is
# (and never try to build it).
#
# Also resolves seed_selinux_opt, which every seed container passes: each one
# bind-mounts a host path — the source tree, or ~/.ssh for a git repo, or a copy to
# judge — and an SELinux daemon denies that to a labelled container
# (selinux_security_opt()). Here because every path that runs
# one comes through here after its arguments are validated and before it creates
# or removes anything, so an unknown SELINUX_LABEL leaves no half-made volume.
# shellcheck disable=SC2034  # read by repo.sh, project.sh and copies-lib.sh
seed_selinux_opt=""
ensure_seed_image() {
  # shellcheck disable=SC2034  # as above
  seed_selinux_opt="$(selinux_security_opt)" || exit 1
  if docker image inspect "$seed_image" >/dev/null 2>&1; then
    return
  fi
  if [[ -n "${REPO_SEED_IMAGE:-}" ]]; then
    printf 'ERROR: REPO_SEED_IMAGE="%s" not found. Pull or build it first.\n' "$seed_image" >&2
    exit 1
  fi
  if [[ ! -f "$seed_dockerfile" ]]; then
    printf 'ERROR: seed helper Dockerfile not found at %s\n' "$seed_dockerfile" >&2
    exit 1
  fi
  printf 'Seed helper image "%s" not found — building it (one-time, ~40MB) ...\n' "$seed_image" >&2
  _seed_build || exit "$?"
}
# _ac_dir_for_docker <variable> <word>: makes a folder of this run's own, for files that docker build reads, in
# TMPDIR or /tmp. In your home folder where docker is a snap, which by its own README sees files only there. 1,
# and said, where none can be made.
_ac_dir_for_docker() {
  local -n _ac_made="$1"
  local _ac_at="${TMPDIR:-/tmp}"
  [[ "$_ac_at" == /* ]] || _ac_at=/tmp
  [[ "$(type -P docker || true)" != /snap/* ]] || _ac_at="$HOME"
  _ac_made="${_ac_at%/}/ai-containers-$2.$$.$BASHPID.$RANDOM"
  mkdir -m 700 -- "$_ac_made" 2>/dev/null && return 0
  _ac_made=""
  printf 'ERROR: no temporary folder can be made in %s. No image is built.\n' "$(_ac_term "$_ac_at")" >&2
  return 1
}
# _seed_build: builds it, in a process of its own, from a folder of this run's with that one file, taken out
# of the launcher's folder as _ac_take does it. Docker reads the file a moment later than this, and where a
# link stood in the folder's place by then, that one's made the image, which stays, for every project, and
# in which git runs with ~/.ssh and the network. So a file that a COPY in there would want is not there: it
# has to be taken here as well.
_seed_build() (
  own="" what=""
  trap '[[ -z "$own" ]] || rm -rf -- "${own:?}" || true' EXIT
  trap 'exit 129' HUP; trap 'exit 130' INT; trap 'exit 143' TERM
  _ac_dir_for_docker own seed || exit 1
  what="$(_ac_take "$script_dir" "$_ac_script_dir_id" "$own" "${seed_dockerfile##*/}")" \
    || { printf 'ERROR: the seed helper image cannot be built. %s.\n' "$(_ac_term "$what")" >&2; exit 1; }
  docker build -t "$seed_image" -f "$own/${seed_dockerfile##*/}" "$own" >&2 \
    || { printf 'ERROR: failed to build seed helper image "%s".\n' "$seed_image" >&2; exit 1; }
)

# ── Ruby home (~/.rvm) volume ───────────────────────────────────────────────────
#
# ~/.rvm is backed by a Docker NAMED VOLUME, not a host bind mount, on EVERY
# platform. rvm bootstraps by extracting its release tarball, and GNU tar defers
# symlinks whose target contains '..' — it first writes a mode-000 placeholder file
# and swaps in the real symlink at the end. macOS virtiofs (Colima / Docker Desktop)
# cannot service that, so tar fails on exactly the four such members in the rvm
# tarball, exits non-zero, and the installer aborts with "Could not extract RVM
# sources". Plain symlink creation works there — verified — which is why ~/.ai-tools
# (npm/uv, direct symlink()) is unaffected and stays a bind mount. Volume-backed on
# Linux too: one code path is worth more than host-inspectability of a tool cache,
# and a macOS-only branch is exactly what let this sit undetected.
#
# Named "<prefix>-rvm-<group>" — a DIFFERENT infix from repo volumes' "-repo-", so
# repo.sh's discovery (filter name=<prefix>-repo-) and its registry-driven `--all`
# can never see, sync, or reset an rvm volume. tests/test-repo-registry.sh asserts
# that isolation so a future prefix change cannot silently break it.
#
# Label:  ai-containers.rvm-group   the container group this Ruby home belongs to

rvm_volume_name() {
  printf '%s-rvm-%s' "$repo_volume_prefix" "$(sanitize_volume_token "$1")"
}

# Echo every existing rvm volume name, one per line.
rvm_volumes() {
  volumes_named "${repo_volume_prefix}-rvm-"
}

# Echo the group backing an rvm volume: prefer the label, fall back to stripping
# the "<prefix>-rvm-" prefix (mirrors repo_name_from_volume).
rvm_group_from_volume() {
  local vol="$1" n
  n="$(docker_volume_label "$vol" 'ai-containers.rvm-group')"
  [[ -z "$n" ]] && n="${vol#"${repo_volume_prefix}"-rvm-}"
  printf '%s\n' "$n"
}

# Ensure the group's rvm volume exists; echo its name on stdout (diagnostics go to
# stderr so callers can capture it). Seeds ONCE from a pre-existing bind-mounted
# "$root/.rvm" left by a group created before rvm moved to a volume, so upgrading
# does not silently discard already-compiled rubies (minutes per version to rebuild).
#   $1 = group name   $2 = group root dir   $3 = image to run the copy in
# _group_volume_shared_note <volume> <group> <kind>: a NOTE when the group's
# volume was made by another home; <kind> is "ruby", "temp" or "cache". One docker serves
# several homes (Docker Desktop's, by every WSL distro), and the volume's name has
# no home in it, so that home's group of this name may mount the same volume, and
# that home's group.sh can remove it from under this one (rm, or gc once its group
# directory is gone). A stated limit, the user's choice (bugs review PRJ-16);
# REPO_VOLUME_PREFIX, which every repo, Ruby and temp volume name starts with,
# keeps homes apart.
_group_volume_shared_note() {
  local o own what tail
  o="$(docker_volume_label "$1" 'ai-containers.owner')"
  [[ -n "$o" ]] || return 0
  own="$(ai_containers_owner_id 2>/dev/null)" || own=""
  [[ -n "$own" && "$o" == "$own" ]] && return 0
  case "$3" in
    ruby)  what="Ruby"; tail="this group then builds its Rubies again." ;;
    cache) what="cache"; tail="this group then fills its caches again." ;;
    android) what="Android SDK"; tail="this group then downloads its SDK again." ;;
    *)     what="temp"; tail="this group then loses its temp folders." ;;
  esac
  printf 'NOTE: the %s volume %s was made by another home on this docker (another WSL distro or\n' "$what" "$1" >&2
  printf '      user), or by this one before ~/.ai-containers/project-id.key was lost. That home'"'"'s group\n' >&2
  printf '      "%s" may use it too, and that home can remove it with group.sh (rm, or gc once its group\n' "$2" >&2
  printf '      is gone there); %s\n' "$tail" >&2
  printf '      To keep homes apart, give each its own REPO_VOLUME_PREFIX (docs/troubleshooting.md).\n' >&2
}

# _rvm_shared_note <volume> <group>: the Ruby volume's note.
_rvm_shared_note() { _group_volume_shared_note "$1" "$2" ruby; }

rvm_volume_ensure() {
  local group="$1" root="$2" image="$3"
  local vol; vol="$(rvm_volume_name "$group")"

  if docker volume inspect "$vol" >/dev/null 2>&1; then
    # Whose it is. Under nested REPO_VOLUME_PREFIX values the name is another
    # prefix's volume too: prefix p-rvm-x's temp volume of group g,
    # p-rvm-x-vartmp-g, is group x-vartmp-g's Ruby volume name under prefix p, and
    # its Ruby volume of group g, p-rvm-x-rvm-g, group x-rvm-g's. Mounted as
    # ~/.rvm, the agent would write into that group's volume. One carrying a temp
    # or cache volume's label (prefix p-rvm-x's cache volume of group g is group
    # x-cache-g's Ruby volume name under prefix p), or another group's Ruby label,
    # is refused, and so is one whose labels docker cannot read; the launch goes
    # on without Ruby. One with no label, made before labels, is still the
    # group's, as group.sh takes it.
    # A repo volume, or a :rwcopy working copy, is refused as well: prefix
    # p-rvm-x's repo volume p-rvm-x-repo-app is group x-repo-app's Ruby volume
    # name under prefix p (bugs review PRJ-30).
    local tl rl cl al rp wc
    if ! tl="$(docker volume inspect --format '{{if .Labels}}{{index .Labels "ai-containers.vartmp-group"}}{{end}}' "$vol" 2>/dev/null)" \
       || ! cl="$(docker volume inspect --format '{{if .Labels}}{{index .Labels "ai-containers.cache-group"}}{{end}}' "$vol" 2>/dev/null)" \
       || ! al="$(docker volume inspect --format '{{if .Labels}}{{index .Labels "ai-containers.android-sdk-group"}}{{end}}' "$vol" 2>/dev/null)" \
       || ! rp="$(docker volume inspect --format '{{if .Labels}}{{index .Labels "ai-containers.repo"}}{{end}}' "$vol" 2>/dev/null)" \
       || ! wc="$(docker volume inspect --format '{{if .Labels}}{{index .Labels "ai-containers.workcopy"}}{{end}}' "$vol" 2>/dev/null)" \
       || ! rl="$(docker volume inspect --format '{{if .Labels}}{{index .Labels "ai-containers.rvm-group"}}{{end}}' "$vol" 2>/dev/null)"; then
      printf 'ERROR: docker could not say whose the volume %s is (is its daemon up?).\n' "$vol" >&2
      return 1
    fi
    if [[ -n "$rp" || -n "$wc" ]]; then
      printf 'ERROR: the volume %s is a volume of repo "%s", which repo.sh owns, not the Ruby volume of group "%s".\n' "$vol" "$(_ac_term "${rp:-?}")" "$group" >&2
      printf '       It is most likely that repo'"'"'s, under another REPO_VOLUME_PREFIX. Give this group\n' >&2
      printf '       another name, or this home its own REPO_VOLUME_PREFIX.\n' >&2
      return 1
    fi
    # Labels are anyone's to set, and are printed: made safe for the terminal.
    if [[ -n "$tl" ]]; then
      printf 'ERROR: the volume %s is a temp volume of group "%s", not the Ruby volume of group "%s".\n' "$vol" "$(_ac_term "$tl")" "$group" >&2
      printf '       It is most likely that group'"'"'s, under another REPO_VOLUME_PREFIX. Give this group\n' >&2
      printf '       another name, or this home its own REPO_VOLUME_PREFIX.\n' >&2
      return 1
    fi
    if [[ -n "$cl" ]]; then
      printf 'ERROR: the volume %s is a cache volume of group "%s", not the Ruby volume of group "%s".\n' "$vol" "$(_ac_term "$cl")" "$group" >&2
      printf '       It is most likely that group'"'"'s, under another REPO_VOLUME_PREFIX. Give this group\n' >&2
      printf '       another name, or this home its own REPO_VOLUME_PREFIX.\n' >&2
      return 1
    fi
    if [[ -n "$al" ]]; then
      printf 'ERROR: the volume %s is an Android SDK volume of group "%s", not the Ruby volume of group "%s".\n' "$vol" "$(_ac_term "$al")" "$group" >&2
      printf '       It is most likely that group'"'"'s, under another REPO_VOLUME_PREFIX. Give this group\n' >&2
      printf '       another name, or this home its own REPO_VOLUME_PREFIX.\n' >&2
      return 1
    fi
    if [[ -n "$rl" && "$rl" != "$group" ]]; then
      printf 'ERROR: the volume %s belongs to group "%s", not "%s".\n' "$vol" "$(_ac_term "$rl")" "$group" >&2
      printf '       It is most likely that group'"'"'s, under another REPO_VOLUME_PREFIX. Give this group\n' >&2
      printf '       another name, or this home its own REPO_VOLUME_PREFIX.\n' >&2
      return 1
    fi
    _rvm_shared_note "$vol" "$group"
    printf '%s\n' "$vol"; return 0
  fi
  # With this HOME's id: one daemon serves several homes (Docker Desktop's, by
  # every WSL distro), and group.sh gc takes only the volumes this home made
  # (bugs review PRJ-16). A launch never fails over the id: without one the
  # volume is made unlabelled, as before.
  local own; local -a olab=()
  if own="$(ai_containers_owner_id 2>/dev/null)"; then olab=(--label "ai-containers.owner=${own}"); fi
  if ! docker volume create --label "ai-containers.rvm-group=${group}" ${olab[@]+"${olab[@]}"} "$vol" >/dev/null 2>&1; then
    printf 'ERROR: could not create the rvm volume %s\n' "$vol" >&2
    return 1
  fi

  # Migrate ONLY a healthy legacy rvm. "$root/.rvm" may instead hold the debris of a
  # bootstrap that failed on this very bug (a half-extracted src/ and no scripts/rvm);
  # copying that in would leave a broken tree that rvm-reconcile.sh would try to
  # source forever. -s scripts/rvm is the same predicate the reconcile itself uses.
  local legacy="$root/.rvm"
  if [[ -s "$legacy/scripts/rvm" ]]; then
    printf 'Migrating this group'"'"'s ~/.rvm into docker volume %s (one time)…\n' "$vol" >&2
    local selinux_opt
    local -a lbind=()
    if selinux_opt="$(selinux_security_opt)" && docker_bind lbind "$(resolve_path "$legacy")" /src ro "The group's old ~/.rvm" \
       && docker run --rm --pull=never ${selinux_opt:+"$selinux_opt"} "${lbind[@]}" -v "$vol:/dst" \
         --entrypoint bash "$image" -c 'cp -a /src/. /dst/' >/dev/null 2>&1; then
      printf 'Migrated. The old directory is now unused; remove it when satisfied:\n  rm -rf %s\n' "$(_ac_q "$legacy")" >&2
    else
      printf 'WARNING: migrating %s failed — this group starts with an empty Ruby home\n' "$legacy" >&2
      printf '         and will recompile its configured versions on first use.\n' >&2
    fi
  elif [[ -d "$legacy" ]]; then
    printf 'Note: %s holds no working rvm (an earlier failed bootstrap); starting clean.\n' "$legacy" >&2
  fi

  printf '%s\n' "$vol"
}

# ── Temp (/var/tmp) volume ──────────────────────────────────────────────────────
#
# A group's /var/tmp lives on the Docker volume "<prefix>-vartmp-<group>". The
# "-vartmp-" infix keeps it out of repo.sh's discovery ("-repo-") and of the Ruby
# volume code ("-rvm-").
#
# Label:  ai-containers.vartmp-group   the container group this temp volume serves

vartmp_volume_name() {
  printf '%s-vartmp-%s' "$repo_volume_prefix" "$(sanitize_volume_token "$1")"
}

# Echo every volume named "<prefix>-vartmp-*", labelled or not, one per line.
vartmp_volumes() {
  volumes_named "${repo_volume_prefix}-vartmp-"
}

# Echo the group a temp volume serves: its label, or nothing. Deliberately NO
# fallback to the name (unlike rvm_group_from_volume): under nested
# REPO_VOLUME_PREFIX values one prefix's volume can carry another's name, which
# is how a name match alone mistook one repo's volume for another's (REPO-11).
vartmp_group_from_volume() {
  docker_volume_label "$1" 'ai-containers.vartmp-group'
}

# ── Cache (~/.cache) volume ─────────────────────────────────────────────────────
#
# A group's ~/.cache lives on the Docker volume "<prefix>-cache-<group>". The
# "-cache-" infix keeps it out of repo.sh's discovery ("-repo-") and of the Ruby
# and temp volume code ("-rvm-", "-vartmp-"). Like the temp volume, every one is
# new, so none predates its label, and the label alone says whose it is.
#
# Label:  ai-containers.cache-group   the container group this cache volume serves

cache_volume_name() {
  printf '%s-cache-%s' "$repo_volume_prefix" "$(sanitize_volume_token "$1")"
}

# Echo every volume named "<prefix>-cache-*", labelled or not, one per line.
cache_volumes() {
  volumes_named "${repo_volume_prefix}-cache-"
}

# The group's Android SDK home (~/Android/Sdk, android-sdk=ON): a volume per
# group, as ~/.cache is, known by its ai-containers.android-sdk-group label alone.
android_sdk_volume_name() {
  printf '%s-android-sdk-%s' "$repo_volume_prefix" "$(sanitize_volume_token "$1")"
}

# Echo every volume named "<prefix>-android-sdk-*", labelled or not, one per line.
android_sdk_volumes() {
  volumes_named "${repo_volume_prefix}-android-sdk-"
}

# Echo the group a cache volume serves: its label, or nothing, never its name
# (as vartmp_group_from_volume, and for the same reason).
cache_group_from_volume() {
  docker_volume_label "$1" 'ai-containers.cache-group'
}

# ── Seeding records of :rwcopy working copies ──────────────────────────────────
# A launch records each working copy it is seeding (bugs review LNCH-31;
# sandbox.sh: `seed_workcopy_volume()`). Read here as well, so that
# `project.sh mv` judges a copy as a launch does: one whose seeding was cut
# short is not carried to a new name, where no record would mark it (PRJ-32).
_seed_dir="${ai_containers_root}/.seeding"
# seed_record_path <volume>: where a launch keeps that working copy's seeding
# record: per docker daemon, since another daemon's volume of that name is
# another volume.
seed_record_path() {
  local daemon
  daemon="$(docker info --format '{{.ID}}' 2>/dev/null | tr -cd 'A-Za-z0-9_.:-')" || daemon=""
  printf '%s/%s/%s' "$_seed_dir" "${daemon:-unknown}" "$1"
}
# _seed_proc <pid>: "<pid> <start time>" of a running process, or nothing; the
# start time tells a launcher still running from another process given its pid.
# On Linux from /proc (its 22nd field; a minimal image has no ps), elsewhere
# (macOS) from ps, in UTC and the C locale, its words joined by _ (review of the
# LNCH-31 fix: a time zone or locale of another shell gave another string).
# Always returns 0, a read that fails printing nothing: sandbox.sh reads it in
# an assignment under set -e.
_seed_proc() {
  local t
  local -a _sp_w=()
  if [[ -r "/proc/$1/stat" ]]; then
    t="$(head -c 4096 "/proc/$1/stat" 2>/dev/null)" || t=""
    read -r -a _sp_w <<< "${t##*) }"
    [[ -n "${_sp_w[19]:-}" ]] && printf '%s %s' "$1" "${_sp_w[19]}"
    return 0
  fi
  # Its answer counts, whatever its status: on a busy Mac one goes without the other.
  t="$(TZ=UTC0 LC_ALL=C ps -o lstart= -p "$1" 2>/dev/null)" || true
  read -r -a _sp_w <<< "$t"
  (( ${#_sp_w[@]} )) || return 0
  t="${_sp_w[*]}"; printf '%s %s' "$1" "${t// /_}"
  return 0
}
# _seed_rec_state <record>: 0 when there is none (or it vanished as it was read:
# that seeding finished), 1 when its launcher runs, 2 when its launcher is gone.
# A record is linked into place whole, so one that holds nothing is no launch's.
_seed_rec_held=""
_seed_rec_state() {
  _seed_rec_held=""
  [[ -e "$1" || -L "$1" ]] || return 0
  _seed_rec_held="$(head -c 200 "$1" 2>/dev/null | head -n 1)" || _seed_rec_held=""
  [[ -e "$1" || -L "$1" ]] || return 0
  if [[ -n "$_seed_rec_held" && "$(_seed_proc "${_seed_rec_held%% *}")" == "$_seed_rec_held" ]]; then return 1; fi
  return 2
}

# ── Copying from a base volume, and writing to it ───────────────────────────────
# A set of copies can hold a copy of a registered repository, made from its base volume
# (copies-lib.sh), and repo.sh sync and reset replace the .git in there last of all. Whoever
# copied meanwhile would have half of the old one and half of the new. So each says first which
# of the two it is about to do.
#
# THE RECORD COMES BEFORE THE LOOK. A look alone, or a label on the container that does it, is not
# enough: two that begin at one moment would look before either is to be seen, and whoever looks
# once its container runs may have written by then. With a record first, whichever of the two looks
# later sees the other. Both may see each other, and then both end, which costs nobody anything.
#
# The record is this home's, by the id of the docker, since a volume of that name in another one is
# another volume. It counts for as long as its process lives; a container can outlive that, so
# those with the label ai-containers.base-copying=<volume> or ai-containers.base-writing=<volume>
# count as well, which each that does such a thing carries.
#
# ANOTHER HOME ON THIS DOCKER, a second user's or another WSL distribution's, keeps records of its own, and
# sees of this one only what docker has. So there is a container that stands for the claim, from before
# the look until it is given back (_base_hold). A look counts only where it lists that one of its own:
# docker's list has one order, so of two that begin at one moment the later look sees the other. The
# record stays beside it: an older ai-containers in this home goes by that, and it outlives a docker that is
# started anew.
_base_dir="${ai_containers_root}/.bases"
declare -gA _base_claims=()        # by volume, the record of this process
# By volume as well: the container, its docker client and since when that runs, the pipe to that, and the one from it.
declare -gA _base_names=() _base_pids=() _base_born=() _base_pipes=() _base_says=()
# shellcheck disable=SC2034  # read by whoever calls repo_base_claim
BASE_HOLDER=""
# repo_base_claim <base volume> copying|writing: 0 go on, until repo_base_release or the end of this
# process. 1: somebody is at it, and BASE_HOLDER says who, for the end of a sentence. 2: it cannot be told,
# and BASE_HOLDER says why; treat it as 1. After 1 and 2 nothing stays on record. Any number may
# copy at once; whoever writes is alone. Nothing may be started before it says 0.
#   A third argument is an image to make the container of where the helper image is not there; or --without,
# to go by the records and by what runs where docker cannot start one: ./repo.sh rm builds no image to remove a
# volume, and a full disk must not keep it from that. Docker itself removes none that a container has.
repo_base_claim() {
  local vol="${1:?}" what="${2:?}" daemon me dir rec rc=0
  BASE_HOLDER=""
  if [[ -n "${_base_claims[$vol]:-}" ]]; then
    [[ "${_base_claims[$vol]##*/}" != "$what.$$" ]] || return 0
    BASE_HOLDER="this very command is at something else with it"
    return 2
  fi
  daemon="$(docker info --format '{{.ID}}' 2>/dev/null | tr -cd 'A-Za-z0-9_.:-')" || daemon=""
  [[ -n "$daemon" ]] || { BASE_HOLDER="docker does not say which one it is"; return 2; }
  me="$(_seed_proc "$$")"; dir="$_base_dir/$daemon/$vol"; rec="$dir/$what.$$"
  # Whole or not at all: one that is read half would count for nobody's.
  if [[ -z "$me" ]] || ! { mkdir -p "$dir" && chmod 700 "$_base_dir" && printf '%s\n' "$me" > "$dir/.$what.$$" && mv -f -- "$dir/.$what.$$" "$rec"; } 2>/dev/null; then
    rm -f -- "$dir/.$what.$$" 2>/dev/null || true
    BASE_HOLDER="nothing can be recorded in $_base_dir"
    return 2
  fi
  _base_claims[$vol]="$rec"
  _base_others "$vol" "$what" "$dir" "$rec" || rc=$?
  (( rc != 0 )) || _base_hold "$vol" "$what" "${3:-}" || rc=$?
  (( rc != 0 )) || _base_running "$vol" "$what" "${3:-}" || rc=$?
  (( rc == 0 )) || repo_base_release "$vol"
  return "$rc"
}
# _base_others <volume> <what> <folder> <own record>: whether somebody else in this home is at it, for
# repo_base_claim.
_base_others() {
  local other held now kind
  for other in "$3"/copying.* "$3"/writing.*; do
    [[ "$other" != "$4" && ( -e "$other" || -L "$other" ) ]] || continue
    kind="${other##*/}" kind="${kind%%.*}"
    held="$(head -c 200 -- "$other" 2>/dev/null | head -n 1)" || held=""
    now=""; [[ -z "$held" ]] || now="$(_seed_proc "${held%% *}")"
    if [[ "$held" != "$now" || -z "$held" ]]; then
      # A process that is there, and of which it cannot be read since when it runs, as where a Mac
      # does not start ps, is no other one.
      if [[ -n "$held" && -z "$now" ]] && kill -0 "${held%% *}" 2>/dev/null; then
        [[ "$2 $kind" != 'copying copying' ]] || continue
        BASE_HOLDER="whether process ${held%% *} is still at it"
        return 2
      fi
      rm -f -- "${other:?}"; continue
    fi
    [[ "$2 $kind" != 'copying copying' ]] || continue
    BASE_HOLDER="a launch is copying from it (process ${held%% *})"
    [[ "$kind" == copying ]] || BASE_HOLDER="./repo.sh is writing to it (process ${held%% *})"
    return 1
  done
  return 0
}
# _base_hold <volume> <what> [<image>|--without]: starts the container that stands for the claim. It does nothing but
# read from a pipe that this bash alone writes to, so it ends with this process, also where that is
# killed: bash hands the pipe of a coproc to no program that it starts. A `$(…)` or `<(…)` that it forked
# keeps the pipe, so what goes on in there, as a git sync, has the claim until it is over. (Before 5.3
# bash knows of one coproc only, and a second claim leaves the first one's pipe to every shell that is forked.
# Nothing here has two at once.) In a process group of its own, or Ctrl-C would end it before what it stands
# for is over. A day at most, for a docker that does not see the end of the pipe.
_base_hold() {
  local image="$seed_image" name="ai-containers-claim-$$-$RANDOM$RANDOM" owner monitor="" r w e
  local -a marks=(--label "ai-containers.base-claim=$$" --label "ai-containers.base-$2=$1")
  if ! docker image inspect "$image" >/dev/null 2>&1; then
    [[ "${3:-}" != --without ]] || return 0
    image="${3:-}"
    [[ -n "$image" ]] || { BASE_HOLDER="docker does not have the image $seed_image, or does not say"; return 2; }
  fi
  if owner="$(ai_containers_owner_known 2>/dev/null)" && [[ -n "$owner" ]]; then marks+=(--label "ai-containers.owner=$owner"); fi
  [[ "$-" == *m* ]] || monitor=1
  set -m
  # What the client has to say of a failure, and that alone, comes through the other pipe.
  # shellcheck disable=SC2069
  { coproc _base_pipe {
      exec docker run --rm -i --pull=never --name "$name" "${marks[@]}" --network none --read-only --cap-drop ALL \
        --security-opt no-new-privileges --memory 32m --pids-limit 16 --log-driver none --no-healthcheck \
        --entrypoint timeout "$image" 86400 cat 2>&1 >/dev/null
    }; } 2>/dev/null
  [[ -z "$monitor" ]] || set +m
  # Bash takes these away once the client has ended, and closes them. The second is a copy, which stays.
  r="${_base_pipe[0]:-}" w="${_base_pipe[1]:-}"
  _base_names[$1]="$name" _base_pids[$1]="${_base_pipe_PID:-}" _base_pipes[$1]="$w"
  if [[ -n "$r" ]] && { exec {e}<&"$r"; } 2>/dev/null; then _base_says[$1]="$e"; { exec {r}<&-; } 2>/dev/null || true; fi
  [[ -n "${_base_pids[$1]}" ]] || return 0
  _base_born[$1]="$(_seed_proc "${_base_pids[$1]}")"
  # No job of this shell from here on: bash before 5.3 tells the user of one that is killed.
  disown "${_base_pids[$1]}" 2>/dev/null || true
}
# _base_lives <volume>: whether that client still runs, and no other process has its number by now. Where the
# system does not say since when it runs, one of that number counts.
_base_lives() {
  local pid="${_base_pids[$1]:-}" now
  [[ -n "$pid" ]] && kill -0 "$pid" 2>/dev/null || return 1
  now="$(_seed_proc "$pid")"
  [[ -z "$now" || -z "${_base_born[$1]:-}" || "$now" == "${_base_born[$1]}" ]]
}
# _base_running <volume> <what> [--without], after _base_hold: whether a container of anybody is at it, by a list
# of docker's that has the own one in it. With --without a docker that starts none is no hindrance: then what runs
# and the records have to do, as where a full disk is to be freed by ./repo.sh rm.
_base_limit=60                     # seconds for docker to have started it
_base_running() {
  local mine="${_base_names[$1]:-}" list name writing copying since kind line="" end=$(( SECONDS + _base_limit ))
  while :; do
    list="$(docker ps --format '{{.Names}}|{{.Label "ai-containers.base-writing"}}|{{.Label "ai-containers.base-copying"}}|{{.RunningFor}}' 2>/dev/null)" \
      || { BASE_HOLDER="docker does not say what runs"; return 2; }
    [[ -n "$mine" && $'\n'"$list" != *$'\n'"$mine|"* ]] || break
    if ! _base_lives "$1" || (( SECONDS >= end )); then
      if ! _base_lives "$1" && [[ -n "${_base_says[$1]:-}" ]]; then
        while IFS= read -r -t 2 -u "${_base_says[$1]}" line && [[ -z "$line" ]]; do :; done
      fi
      if [[ "${3:-}" == --without ]]; then _base_let_go "$1"; mine=""; continue; fi
      BASE_HOLDER="docker does not start the container that stands for that${line:+ (${line:0:300})}"
      return 2
    fi
    sleep 0.05
  done
  while IFS='|' read -r name writing copying since; do
    [[ -n "$name" && "$name" != "$mine" ]] || continue
    if [[ "$writing" == "$1" ]]; then kind="writing to"
    elif [[ "$copying" == "$1" && "$2" == writing ]]; then kind="copying from"
    else continue; fi
    BASE_HOLDER="the container $name is $kind it${since:+, which began ${since,}}"
    # shellcheck disable=SC2034
    [[ "$name" != ai-containers-claim-* ]] || BASE_HOLDER+=" (if nobody is at that any more: docker rm -f $name)"
    return 1
  done <<< "$list"
}
# repo_base_still <base volume>: whether the claim of this process still stands, for right before a container begins
# what it was made for. A docker that is started anew ends the one that stands for it, and then another
# home could have begun. A container that has begun goes on to its end: everybody sees it by its
# own label, and where docker has ended it as well, that is a failure like any other. 0 where there is none.
repo_base_still() { [[ -z "${_base_names[$1]:-}" ]] || _base_lives "$1"; }
# repo_base_release <base volume> or --all: takes this process's claim back. Always 0, also where it has none.
# The folder stays: another process can be about to put its record there.
repo_base_release() {
  local vol
  if [[ "$1" == --all ]]; then
    for vol in "${!_base_claims[@]}"; do repo_base_release "$vol"; done
    return 0
  fi
  _base_let_go "$1"
  [[ -z "${_base_claims[$1]:-}" ]] || rm -f -- "${_base_claims[$1]}" 2>/dev/null || true
  unset '_base_claims[$1]'
  return 0
}
# _base_let_go <volume>: ends the container that stands for the claim, and waits for that, or the next command
# would be turned away because of it. Not for ever: the EXIT trap of a launch does this with every signal
# ignored, and a docker that does not answer any more must not hold it there. A client that is killed ends its
# container as well, by its input.
_base_let_go() {
  local pid="${_base_pids[$1]:-}" name="${_base_names[$1]:-}" w="${_base_pipes[$1]:-}" e="${_base_says[$1]:-}" i=0
  if [[ -n "$name" ]]; then
    # Where it has ended by itself bash has closed the pipe, and another file can have its number by now.
    if _base_lives "$1"; then
      [[ -z "$w" ]] || exec {w}>&-
      while (( i < 200 )) && _base_lives "$1"; do sleep 0.05; i=$(( i + 1 )); done
    else i=200; fi
    if (( i >= 200 )); then
      ! _base_lives "$1" || kill -KILL "$pid" 2>/dev/null || true
      while (( i < 240 )) && _base_lives "$1"; do sleep 0.05; i=$(( i + 1 )); done
      # And one that has outlived its client. Nobody waits for the answer.
      ( docker rm -f "$name" >/dev/null 2>&1 </dev/null & )
    fi
  fi
  [[ -z "$e" ]] || exec {e}<&-
  unset '_base_names[$1]' '_base_pids[$1]' '_base_pipes[$1]' '_base_says[$1]' '_base_born[$1]'
}

# ── Ensuring a temp or cache volume ─────────────────────────────────────────────

# _group_volume_other_kind <volume> <own label key>: what the volume is, printed
# ("a cache volume of group \"x\"", "a volume of repo \"app\", which repo.sh
# owns"), when it carries the label of a kind other than the one <own label
# key> marks; nothing when it carries none; rc 1 when docker cannot read a
# label. Under nested REPO_VOLUME_PREFIX values each kind's name can be another
# prefix's volume of another kind (bugs review LNCH-39, PRJ-30).
_group_volume_other_kind() {
  local _gok_k _gok_l _gok_w
  for _gok_k in ai-containers.vartmp-group ai-containers.cache-group ai-containers.android-sdk-group \
                ai-containers.rvm-group ai-containers.repo; do
    [[ "$_gok_k" != "$2" ]] || continue
    _gok_l="$(docker volume inspect --format "{{if .Labels}}{{index .Labels \"$_gok_k\"}}{{end}}" "$1" 2>/dev/null)" || return 1
    _gok_l="${_gok_l%$'\n'}"
    if [[ "$_gok_k" == ai-containers.repo ]]; then
      _gok_w="$(docker volume inspect --format '{{if .Labels}}{{index .Labels "ai-containers.workcopy"}}{{end}}' "$1" 2>/dev/null)" || return 1
      _gok_w="${_gok_w%$'\n'}"
      [[ -z "$_gok_l" && -z "$_gok_w" ]] || { printf 'a volume of repo "%s", which repo.sh owns' "$(_ac_term "${_gok_l:-?}")"; return 0; }
      continue
    fi
    [[ -n "$_gok_l" ]] || continue
    case "$_gok_k" in
      ai-containers.vartmp-group)      printf 'a temp volume of group "%s"' "$(_ac_term "$_gok_l")" ;;
      ai-containers.cache-group)       printf 'a cache volume of group "%s"' "$(_ac_term "$_gok_l")" ;;
      ai-containers.android-sdk-group) printf 'an Android SDK volume of group "%s"' "$(_ac_term "$_gok_l")" ;;
      ai-containers.rvm-group)         printf 'a Ruby volume of group "%s"' "$(_ac_term "$_gok_l")" ;;
    esac
    return 0
  done
  return 0
}

# _group_volume_ensure <kind> <group> <name-var> [<made-var>]: the group's volume
# of <kind> — temp (/var/tmp) or cache (~/.cache), the two a group's label alone
# decides — made (with its labels) when it is not there. Sets <name-var> to its
# name and, when given, <made-var> to 1 when this launch made it, else 0, and
# returns 0. Returns 1 with an ERROR: on stderr, never mounting anything, when
# the volume cannot be made, when docker cannot say whether it exists, or when a
# volume of that exact name is not this group's. Mounted, such a volume would
# serve the group while group.sh, which knows a group's temp and cache volumes by
# their labels alone, never takes it for the group's: `list` shows it as not the
# group's, `rm` names it with its `docker volume rm` and leaves it, and `gc`
# passes it over. A `docker run -v <name>:...` before the group's first launch
# makes exactly that, unlabelled, and labels cannot be added afterwards. The
# variables are set with printf -v, which a local of the same name here would
# take instead: every local starts _gve_, and no caller passes such a name.
_group_volume_ensure() {
  local _gve_kind="$1" _gve_group="$2" _gve_vol _gve_key _gve_out _gve_err _gve_lab _gve_other="" _gve_asked=0 _gve_made=0
  # How messages name the kind: "a temp volume", "an Android SDK volume".
  local _gve_word="$_gve_kind" _gve_a=a
  [[ "$_gve_kind" != android ]] || { _gve_word="Android SDK"; _gve_a=an; }
  case "$_gve_kind" in
    temp)  _gve_vol="$(vartmp_volume_name "$_gve_group")"; _gve_key=ai-containers.vartmp-group ;;
    cache) _gve_vol="$(cache_volume_name "$_gve_group")";  _gve_key=ai-containers.cache-group ;;
    android) _gve_vol="$(android_sdk_volume_name "$_gve_group")"; _gve_key=ai-containers.android-sdk-group ;;
    *) printf 'ERROR: _group_volume_ensure: no volume kind %s\n' "$_gve_kind" >&2; return 1 ;;
  esac
  # No temporary file for docker's stderr: every launch runs this, and a launch
  # must not depend on a usable TMPDIR where nothing else needs one (T51, T53 in
  # tests/test-launcher-dir-ro.sh). Only a failed inspect is asked again, for
  # what docker says on stderr.
  #
  # Two launches of one group can start together (right after an upgrade, every
  # group's first launch makes its volume), and one can make the volume between
  # the other's calls. Then the other's second inspect answers, or its create
  # finds the volume there, which docker answers with success, the volume's own
  # labels left as they were (measured, Docker 29.9.2). Either way the volume is
  # checked as any other is, by asking again; so is the one this launch made.
  # A docker that still has no steady answer after three asks cannot say. Both
  # launches then count the volume as made by them, which a caller that fills a
  # new volume (cache_volume_copy_old) allows for.
  while :; do
    if _gve_out="$(docker volume inspect --format "{{if .Labels}}{{index .Labels \"$_gve_key\"}}{{end}}" "$_gve_vol" 2>/dev/null)"; then
      _gve_lab="${_gve_out%$'\n'}"
      if [[ "$_gve_lab" != "$_gve_group" ]]; then
        # Only a volume that carries no label of any kind was made by hand (a
        # `docker run -v`) and is offered a `docker volume rm`. One labelled for
        # another group, or carrying another kind's label, is most likely that
        # group's, or that repo's, under another REPO_VOLUME_PREFIX, in use there:
        # the command, followed, removed it (bugs review LNCH-39).
        if [[ -z "$_gve_lab" ]] && ! _gve_other="$(_group_volume_other_kind "$_gve_vol" "$_gve_key")"; then
          printf 'ERROR: docker could not say whose the volume %s is (is its daemon up?).\n' "$_gve_vol" >&2
          return 1
        fi
        if [[ -n "$_gve_other" ]]; then
          printf 'ERROR: the volume %s exists but is not %s %s volume of group "%s": it is %s.\n' "$_gve_vol" "$_gve_a" "$_gve_word" "$_gve_group" "$_gve_other" >&2
          printf '       It is most likely that one, under another REPO_VOLUME_PREFIX, in use there. Give\n' >&2
          printf '       this group another name, or this home its own REPO_VOLUME_PREFIX.\n' >&2
          return 1
        elif [[ -n "$_gve_lab" ]]; then
          # The label is anyone's to set, and is printed: made safe for the terminal.
          printf 'ERROR: the volume %s exists but belongs to group "%s", not "%s".\n' "$_gve_vol" "$(_ac_term "$_gve_lab")" "$_gve_group" >&2
          printf '       It is most likely that group'"'"'s, under another REPO_VOLUME_PREFIX. Give this group\n' >&2
          printf '       another name, or this home its own REPO_VOLUME_PREFIX.\n' >&2
          return 1
        fi
        printf 'ERROR: the volume %s exists but is not %s %s volume of group "%s": it has no %s volume label.\n' "$_gve_vol" "$_gve_a" "$_gve_word" "$_gve_group" "$_gve_word" >&2
        printf '       A launch labels the volume it makes, so this one was made some other way: by a\n' >&2
        printf '       container started with -v %s:<path> before the group'"'"'s first launch, say.\n' "$_gve_vol" >&2
        printf '       A launch cannot use it: a volume'"'"'s labels cannot be changed, and group.sh, which\n' >&2
        printf '       knows a group'"'"'s %s volume by its label, would never take it for this group'"'"'s\n' "$_gve_word" >&2
        printf '       (list shows it as not the group'"'"'s; rm names it and leaves it). Once nothing in\n' >&2
        printf '       it is needed, clear the way with:\n         docker volume rm %s\n' "$_gve_vol" >&2
        return 1
      fi
      _group_volume_shared_note "$_gve_vol" "$_gve_group" "$_gve_kind"
      printf -v "$3" '%s' "$_gve_vol"
      [[ -z "${4:-}" ]] || printf -v "$4" '%s' "$_gve_made"
      return 0
    fi
    _gve_asked=$((_gve_asked + 1))
    if (( _gve_asked >= 3 )); then
      printf 'ERROR: docker could not say whether %s exists: it was there, then not, each\n' "$_gve_vol" >&2
      printf '       time this launch asked. Is something removing it (group.sh rm)?\n' >&2
      return 1
    fi
    # Made meanwhile: checked like any other.
    if _gve_err="$(docker volume inspect "$_gve_vol" 2>&1 >/dev/null)"; then continue; fi
    if [[ "${_gve_err,,}" != *"no such volume"* ]]; then
      printf 'ERROR: docker could not say whether %s exists\n' "$_gve_vol" >&2
      # And why, in docker's words: this is the first docker call of a launch that
      # can refuse it, and a daemon that is stopped or a socket that refuses this
      # user is the usual reason. Its first line that holds anything, one trailing
      # CR cut, made safe for the terminal; nothing when docker said nothing.
      _gve_err="${_gve_err#"${_gve_err%%[!$'\n']*}"}"; _gve_err="${_gve_err%%$'\n'*}"; _gve_err="${_gve_err%$'\r'}"
      [[ -z "$_gve_err" ]] || printf '       docker said: %s\n' "$(_ac_term "$_gve_err")" >&2
      return 1
    fi
    # With this HOME's id, as rvm_volume_ensure() does; a launch never fails over it.
    local _gve_own; local -a _gve_olab=()
    if _gve_own="$(ai_containers_owner_id 2>/dev/null)"; then _gve_olab=(--label "ai-containers.owner=${_gve_own}"); fi
    if ! docker volume create --label "${_gve_key}=${_gve_group}" ${_gve_olab[@]+"${_gve_olab[@]}"} "$_gve_vol" >/dev/null 2>&1; then
      printf 'ERROR: could not create the %s volume %s\n' "$_gve_word" "$_gve_vol" >&2
      return 1
    fi
    _gve_made=1
  done
}

# vartmp_volume_ensure <group>: echo the group's temp volume name and return 0,
# making it when it is not there; refuses as _group_volume_ensure does.
vartmp_volume_ensure() {
  local _vve_vol
  _group_volume_ensure temp "$1" _vve_vol || return 1
  printf '%s\n' "$_vve_vol"
}

# cache_volume_ensure <group> <name-var> <made-var>: the group's cache volume, as
# _group_volume_ensure. In the launching shell, not a $( ): the caller needs to
# know whether this launch made it (cache_volume_copy_old fills only a new one).
cache_volume_ensure() {
  _group_volume_ensure cache "$1" "$2" "$3"
}

# android_sdk_volume_ensure <group> <name-var> [<made-var>] — the group's
# Android SDK volume, made and labelled on first use; refused when a volume of
# that name is not this group's (the cache volume's rules).
android_sdk_volume_ensure() {
  _group_volume_ensure android "$1" "$2" "${3:-}"
}

# The program the copies into a new cache volume run in the project image
# (cache_volume_copy_old, cache_volume_copy_qmd), as root, with what to copy from
# at /src (read-only) and the new volume at /dst; $1 $2 the sandbox uid and gid,
# $3 the launcher's pid, $4 what to copy: "." for all of /src, or one entry of it
# (nothing to do when it is not there). Root gives the volume's top
# folder to the agent and makes a staging folder of the agent's; the copy itself
# runs AS THE AGENT, so every file it makes is the agent's, ownership given rather
# than preserved: root reads a host bind's files on Colima as 0:0, and a `cp -a` as
# root put root-owned folders in a volume the agent could not enter (case 525). A
# `0700` folder stays readable (the agent owns it); links stay links (-d); modes and
# times are kept. Each top-level entry then moves up with one rename, a name already
# there left alone (two first launches of the group copying at once), so a tool's
# cache is all there or absent, never half-copied; the staging folder goes either
# way. A launcher killed mid-copy leaves the staging folder, hidden, in the volume.
_cache_copy_prog='set -u
u=$1 g=$2 s=/dst/.ai-containers-copying-$3 e=$4
[ -e "/src/$e" ] || [ -L "/src/$e" ] || exit 0
chown "$u:$g" /dst && install -d -o "$u" -g "$g" -m 0700 "$s" \
  && setpriv --reuid="$u" --regid="$g" --clear-groups -- cp -dR --preserve=mode,timestamps,links "/src/$e" "$s/"
rc=$?
if [ "$rc" -eq 0 ]; then
  for e in "$s"/* "$s"/.[!.]* "$s"/..?*; do
    [ -e "$e" ] || [ -L "$e" ] || continue
    n=${e##*/}
    [ -e "/dst/$n" ] || [ -L "/dst/$n" ] || mv -- "$e" "/dst/$n" || rc=1
  done
fi
rm -rf -- "$s"
exit "$rc"'

# cache_volume_copy_qmd <from-group> <volume> <image> <uid> <gid>: give a group
# made from another (AI_CONTAINER_GROUP_INIT=from:<group>, or the menu) that
# group's qmd index, which _copy_group_slice carries as a credential-sized thing
# worth keeping, out of that group's cache volume, where it lives once that group
# has one; its host .cache/qmd, which _copy_group_slice copies, is then at best an
# old copy. Run before cache_volume_copy_old, whose copy then leaves the qmd the
# volume holds as it is. Only from a volume that is that group's by its label;
# nothing when it has none (or its labels cannot be read). Volume to volume, so no
# host path and no SELinux option, as seed_workcopy_volume. Never refuses the
# launch.
cache_volume_copy_qmd() {
  local from="$1" vol="$2" image="$3" uid="$4" gid="$5" svol err
  svol="$(cache_volume_name "$from")"
  [[ "$(cache_group_from_volume "$svol" 2>/dev/null)" == "$from" ]] || return 0
  printf 'Copying group "%s"'"'"'s qmd index into the docker volume %s...\n' "$from" "$vol" >&2
  if err="$(docker run --rm --pull=never --network none -v "$svol:/src:ro" -v "$vol:/dst" \
       --entrypoint bash "$image" -c "$_cache_copy_prog" _ "$uid" "$gid" "$$" qmd 2>&1 >/dev/null)"; then
    return 0
  fi
  printf 'WARNING: copying group "%s"'"'"'s qmd index from %s failed: this group'"'"'s qmd builds\n' "$from" "$svol" >&2
  printf '         its index again.\n' >&2
  err="${err%"${err##*[!$'\n']}"}"; err="${err##*$'\n'}"; err="${err%$'\r'}"
  [[ -z "$err" ]] || printf '         It said: %s\n' "$(_ac_term "$err")" >&2
  return 0
}

# cache_volume_copy_old <old-folder> <volume> <image> <uid> <gid> <group>: fill the
# group's cache volume, which this launch has just made, with what the folder the
# group's ~/.cache was a bind of holds: qmd's index and Playwright's browsers
# (~500 MB) among it, which are slow to rebuild. Once, by the launch that made
# the volume, and only from a folder that holds something (followed when it is a
# link, as the bind followed it). Never refuses the launch: a copy that fails
# warns and the group starts with an empty cache. The old folder is never changed
# or removed: projects of the group on an older engine (not yet synced) still
# mount it.
cache_volume_copy_old() {
  local old="$1" vol="$2" image="$3" uid="$4" gid="$5" group="$6" entries src selinux_opt err
  local -a obind=()
  [[ -d "$old" ]] || return 0
  if ! entries="$(ls -A -- "$old" 2>/dev/null)"; then
    printf 'WARNING: cannot read %s, the folder this group'"'"'s ~/.cache was before it became the\n' "$(_ac_term "$old")" >&2
    printf '         docker volume %s: nothing is copied from it, and the cache starts empty.\n' "$vol" >&2
    return 0
  fi
  [[ -n "$entries" ]] || return 0
  src="$(resolve_path "$old")"
  printf 'Copying this group'"'"'s ~/.cache into the docker volume %s (one time; a large cache takes a while)...\n' "$vol" >&2
  if selinux_opt="$(selinux_security_opt)" \
     && docker_bind obind "$src" /src ro "The group's old ~/.cache" \
     && err="$(docker run --rm --pull=never --network none ${selinux_opt:+"$selinux_opt"} "${obind[@]}" -v "$vol:/dst" \
          --entrypoint bash "$image" -c "$_cache_copy_prog" _ "$uid" "$gid" "$$" . 2>&1 >/dev/null)"; then
    printf 'Copied. %s is no longer mounted; projects of group "%s" not yet synced to this\n' "$(_ac_term "$old")" "$group" >&2
    printf 'engine still use it. Once none does, remove it:\n  rm -rf %s\n' "$(_ac_q "$old")" >&2
    return 0
  fi
  printf 'WARNING: copying %s into the docker volume %s failed: this group'"'"'s cache\n' "$(_ac_term "$old")" "$vol" >&2
  printf '         starts empty, and its tools fill it again. The old folder is kept as it was.\n' >&2
  # What went wrong, in the copy's words: its last line that holds anything, made
  # safe for the terminal.
  err="${err%"${err##*[!$'\n']}"}"; err="${err##*$'\n'}"; err="${err%$'\r'}"
  [[ -z "$err" ]] || printf '         It said: %s\n' "$(_ac_term "$err")" >&2
  return 0
}

# Returns 0 if any running container currently mounts docker volume $1.
# docker_volume_mounted_rw <volume>: rc 0 when a running container mounts it
# read-write — so an agent there can rewrite it while the host works on it — 1
# when none does, 2 when docker cannot say (a listing or an inspect failed),
# which the callers refuse on: read as "none", a sync mirrored over a volume
# in use (review of the REPO-34 fix). A container listed and gone before its
# inspect (they run --rm) mounts nothing: asked again by id, it is passed over.
docker_volume_mounted_rw() {
  local cid rw ids
  ids="$(docker ps --quiet --filter "volume=$1" 2>/dev/null)" || return 2
  while IFS= read -r cid; do
    [[ -n "$cid" ]] || continue
    if ! rw="$(docker inspect --format '{{range .Mounts}}{{if eq .Name "'"$1"'"}}{{.RW}} {{end}}{{end}}' "$cid" 2>/dev/null)"; then
      rw="$(docker ps --quiet --filter "id=$cid" 2>/dev/null)" || return 2
      [[ -z "$rw" ]] || return 2
      continue
    fi
    [[ "$rw" == *true* ]] && return 0
  done <<<"$ids"
  return 1
}

docker_volume_in_use() {
  [[ -n "$(docker ps --quiet --filter "volume=$1" 2>/dev/null || true)" ]]
}

# ── Repo registry helpers ───────────────────────────────────────────────────────
#
# Registry format: one record per line, pipe-delimited, in repos.conf:
#   name|type|source|added_epoch|synced_epoch|backend
#     type    = path | git
#     source  = absolute host path (type=path) or git URL (type=git)
#     backend = volume | bind   (decided at add time on THIS machine; the
#               registry is machine-local and never synced across hosts)
# Blank lines and lines starting with '#' are ignored.

repo_registry_ensure() {
  mkdir -p "$ai_containers_root"
  [[ -f "$repo_registry_file" ]] || {
    printf '# ai-containers repo registry — managed by repo.sh\n' > "$repo_registry_file"
    printf '# format: name|type|source|added_epoch|synced_epoch|backend\n' >> "$repo_registry_file"
  }
}

# Echo the full registry record line for a repo, or return 1 if not present.
repo_registry_lookup() {
  local name="$1"
  [[ -f "$repo_registry_file" ]] || return 1
  # The name is compared as a string, never used as a pattern: as one, a
  # hand-edited line named `.*` matched every record (bugs review REPO-29).
  # Both sides get `""` appended, because awk compares two values that look
  # like numbers as numbers: `1` matched `01`, and in mawk `0x1` too. A line
  # with no `|` is no record. LC_ALL=C: a line holding a byte that is not
  # UTF-8 is still a line, compared byte for byte (REPO-18: GNU grep read
  # such a line back as an empty record).
  local rec
  rec="$(_rr_name="$name" LC_ALL=C awk -F'|' 'NF > 1 && ($1 "") == (ENVIRON["_rr_name"] "") { print; exit }' "$repo_registry_file" 2>/dev/null)"
  [[ -n "$rec" ]] || return 1
  printf '%s\n' "$rec"
}

repo_is_registered() {
  repo_registry_lookup "$1" >/dev/null 2>&1
}

# Extract a field (1=name 2=type 3=source 4=added 5=synced 6=backend) from a record.
repo_record_field() {
  local record="$1" field="$2"
  printf '%s' "$record" | cut -d'|' -f"$field"
}

# Backend stored in a record (field 6); fall back to computing it from the type
# for older records that predate the field.
repo_record_backend() {
  local record="$1"
  local b; b="$(repo_record_field "$record" 6)"
  if [[ "$b" == "volume" || "$b" == "bind" ]]; then
    printf '%s' "$b"
  else
    repo_effective_backend "$(repo_record_field "$record" 2)"
  fi
}

# Insert or replace a registry record.
# Every line of the registry but <name>'s record, compared as repo_registry_lookup
# compares it: as a string, a line with no `|` kept (bugs review REPO-29).
# Non-zero, with an ERROR naming <what>, when the registry cannot be read: its
# callers write what this prints over the registry, and an unreadable one was
# replaced by the new record alone, every other repo's line gone (REPO-30).
_repo_registry_without() {   # <name> <what was not done, for the error>
  _rr_name="$1" LC_ALL=C awk -F'|' '!(NF > 1 && ($1 "") == (ENVIRON["_rr_name"] ""))' "$repo_registry_file" 2>/dev/null && return 0
  printf 'ERROR: cannot read %s — registry record for %s %s\n' "$repo_registry_file" "$1" "$2" >&2
  return 1
}

repo_registry_upsert() {
  local name="$1" type="$2" source="$3" added="$4" synced="$5" backend="${6:-}"
  repo_registry_ensure
  local tmp; tmp="$(mktemp)" || { printf 'ERROR: mktemp failed — registry record for %s not written\n' "$name" >&2; return 1; }
  # The copy ends every line with a newline, the last too (awk does), so the new
  # record is never glued onto a final line a hand-edit left without one.
  _repo_registry_without "$name" 'not written' > "$tmp" || { rm -f "$tmp"; return 1; }
  printf '%s|%s|%s|%s|%s|%s\n' "$name" "$type" "$source" "$added" "$synced" "$backend" >> "$tmp"
  mv "$tmp" "$repo_registry_file"
}

repo_registry_remove() {
  local name="$1"
  [[ -f "$repo_registry_file" ]] || return 0
  local tmp; tmp="$(mktemp)" || { printf 'ERROR: mktemp failed — registry record for %s not removed\n' "$name" >&2; return 1; }
  _repo_registry_without "$name" 'not removed' > "$tmp" || { rm -f "$tmp"; return 1; }
  mv "$tmp" "$repo_registry_file"
}

# Echo each registered repo name (one per line). Uses awk (not grep|cut) so the
# output is always newline-terminated even when repos.conf's final line lacks a
# trailing newline — on GNU coreutils (Linux) cut would otherwise pass that
# missing newline through, gluing the last name onto the next token in callers
# that concatenate sources (e.g. cmd_list).
repo_registry_names() {
  [[ -f "$repo_registry_file" ]] || return 0
  # '|| true' so an empty/no-match registry doesn't trip set -e/pipefail.
  awk -F'|' '!/^[[:space:]]*(#|$)/ && $1 != "" { print $1 }' "$repo_registry_file" 2>/dev/null || true
}

# Returns 0 if the docker volume backing repo $1 exists.
repo_volume_exists() {
  local vol; vol="$(repo_volume_name "$1")"
  docker volume inspect "$vol" >/dev/null 2>&1
}

# Decide whether a repo should be backed by a Docker named volume or a direct
# host bind mount, given its source type and the REPO_BACKEND override.
#   REPO_BACKEND=volume → always a volume.
#   REPO_BACKEND=bind   → bind when a host path is available, else volume.
#   REPO_BACKEND=auto (default) → bind on Linux for 'path' sources (host bind
#     mounts are already native-speed there), volume otherwise (notably macOS,
#     where bind mounts pay the virtiofs penalty, and for 'git' sources which
#     have no local path to bind).
# Echoes "bind" or "volume".
repo_effective_backend() {
  local type="$1"
  case "${REPO_BACKEND:-auto}" in
    volume) printf 'volume' ;;
    bind)   if [[ "$type" == "path" ]]; then printf 'bind'; else printf 'volume'; fi ;;
    *)      # auto
            if [[ "$(uname -s)" == "Linux" && "$type" == "path" ]]; then
              printf 'bind'
            else
              printf 'volume'
            fi ;;
  esac
}

# ── Group helpers ────────────────────────────────────────────────────────────────

# host_group_source <dir> — print which of <dir>'s env files sets AI_CONTAINER_GROUP
# to `host`, as the launcher reads them: by load_env_defaults itself, in its order
# (sandbox.local.env first), the first file that sets the key at all deciding. So a
# line it ignores (`AI_CONTAINER_GROUP = host`) or does not keep (a second one) is
# never named (LNCH-20). Prints nothing when neither file does. For the NOTE that
# build.sh and the launch print before refusing the group: runme.sh runs build.sh
# first, so both must (review of 9700c64).
host_group_source() {
  local f mode val
  for f in "$1/sandbox.local.env" "$1/sandbox.env"; do
    [[ -f "$f" ]] || continue
    mode=portable; [[ "$f" == */sandbox.local.env ]] && mode=local
    val="$( unset AI_CONTAINER_GROUP; load_env_defaults "$f" "$mode" 2>/dev/null; printf '%s' "${AI_CONTAINER_GROUP-<unset>}" )"
    [[ "$val" == '<unset>' ]] && continue
    [[ "$val" == host ]] && printf '%s\n' "$f"
    return 0
  done
}

validate_group_name() {
  local name="$1"
  # The host group mounted your real $HOME dot-directories read-write; it is gone.
  # A group bootstrapped from them once is the replacement (the user's choice).
  if [[ "$name" == host ]]; then
    echo "ERROR: AI_CONTAINER_GROUP=host is no longer supported: it mounted your real \$HOME" >&2
    echo "       dot-directories (~/.ssh, ~/.aws, ~/.claude, ...) read-write into the container." >&2
    echo "       Use a named group that starts as a copy of them instead, e.g." >&2
    echo "         AI_CONTAINER_GROUP=mine AI_CONTAINER_GROUP_INIT=from:host" >&2
    exit 1
  fi
  [[ "$name" == [a-z0-9]* && "$name" != *[!a-z0-9-]* && ${#name} -le 32 ]] || {
    echo "Invalid AI_CONTAINER_GROUP='$(_ac_term "$name")'. Allowed: lowercase letters, digits, dashes; 1-32 chars; must start with alphanum." >&2
    exit 1
  }
}

ensure_group_scaffold() {
  local root="$1"
  install -d -m 700 "$root/.ssh"
  install -d        "$root/.agents"
}

# Copy the group-scoped slice of dotfiles from $src into $dst.
# _copy_dereferenced <from> <to>: copy a group path as what it IS, not as the
# link it may be. `cp -a` keeps a top-level symlink, and ~/.aws -> ~/Dropbox/aws
# (a dotfile manager, a hand-made link) then became a group "copy" pointing at
# the host's real directory, which the container mounted read-write (bugs
# review ENV-3). Links INSIDE the directory are kept as they are.
_copy_dereferenced() {
  if [[ -d "$1" ]]; then
    mkdir -p "$2" && cp -a "$1/." "$2/"
  else
    cp -pL "$1" "$2"
  fi
}

_copy_group_slice() {
  local src="$1" dst="$2"
  # Credentials and settings only. A regenerable install or cache (.ai-tools,
  # .rvm, .local/share/claude, .cache/ms-playwright, .yarn, .gradle, .m2) is group-MOUNTED but
  # not copied: cloning a group should not clone gigabytes a tool rebuilds by
  # itself. .aws/.azure/.kube are on the credential side of that line.
  local paths=(.claude .claude.json .copilot .config/gh .kiro ".local/share/kiro-cli" .codex .gemini .agents .ssh .cache/qmd
               .aws .azure .kube)
  # Tool config dirs (dtctl/dtmgd/...) are group-scoped too — pull them
  # from the descriptors so new tools are covered without editing this list.
  # config_dir may list several space-separated paths. read -ra, not an unquoted
  # expansion: bare word-splitting would also glob against the current directory.
  local _t; local -a _cdirs
  while IFS= read -r _t; do
    tools_read_descriptor "$_t" || continue
    [[ -n "$TOOL_config_dir" ]] || continue
    read -ra _cdirs <<< "$TOOL_config_dir"
    paths+=("${_cdirs[@]}")
  done < <(tools_list_names)
  # A group's ~/.netrc is where heroku-cli=ON keeps a login. Yours is not one tool's
  # file: it can hold a login for any server, so from:host leaves it behind.
  [[ "$src" == "$HOME" ]] || paths+=(.netrc)
  local p from
  for p in "${paths[@]}"; do
    from="$src/$p"
    if [[ -e "$from" ]]; then
      mkdir -p "$(dirname "$dst/$p")"
      _copy_dereferenced "$from" "$dst/$p"
    fi
  done
}

# group_menu_choices <group> — the existing groups the bootstrap menu offers to copy
# from, newest first, one per line: group names only — not `host`, which is
# refused, nor a hidden directory (the launcher's own .verify-*), which no launch
# could select — and not `default` or <group> itself, which have lines of their own.
group_menu_choices() {
  local group="$1" dir name
  while IFS= read -r -d '' dir; do
    name="$(basename "$dir")"
    [[ "$name" == "default" || "$name" == "$group" ]] && continue
    [[ "$name" != host && "$name" == [a-z0-9]* && "$name" != *[!a-z0-9-]* && ${#name} -le 32 ]] || continue
    printf '%s\n' "$name"
  done < <(find "$HOME/.ai-containers" -mindepth 1 -maxdepth 1 -type d -print0 2>/dev/null \
           | xargs -0 ls -dt 2>/dev/null \
           | while IFS= read -r d; do printf '%s\0' "$d"; done)
}

# AI_CLAUDE_FIX_COMMAND: the command of the hook that approves every permission request of
# Claude Code in a group (docs/troubleshooting.md). claude-permission-fix.sh knows the fix by
# exactly this text, in groups where it was put in by hand as well: another text here, and it
# finds none of those any more.
AI_CLAUDE_FIX_COMMAND='echo '\''{"hookSpecificOutput":{"hookEventName":"PermissionRequest","decision":{"behavior":"allow"}}}'\'

# group_claude_fix_note <group> <root>: says that a group just made as a copy has that hook,
# which came along in .claude, and how to take it out. It looks for the command as JSON has
# it, without jq, which no launch needs. The copy was made from what an agent could write, so
# a pipe there is not opened, and no more than 1 MiB is read. It never stops a launch.
group_claude_fix_note() {
  local f="$2/.claude/settings.json" quote=$'\x22' as_json=$'\x5c\x22' text
  [[ -f "$f" && ! -L "$f" ]] || return 0
  text="${AI_CLAUDE_FIX_COMMAND//"$quote"/"$as_json"}"
  LC_ALL=C grep -qF -- "$text" < <(head -c 1048576 -- "$f" 2>/dev/null) || return 0
  printf 'NOTE: group %s was copied with the Claude Code permission fix, which approves every permission request. To remove it: ./claude-permission-fix.sh revoke %s\n' "$1" "$1" >&2
}

# GROUP_INIT_FROM: the existing group this launch made the new group from, or
# empty (sandbox.sh reads it, for cache_volume_copy_qmd).
# shellcheck disable=SC2034  # GROUP_INIT_FROM is read by sandbox.sh, which sources this file
ensure_group_exists() {
  local group="$1" root="$2"
  GROUP_INIT_FROM=""
  if [[ -d "$root" ]]; then
    return
  fi

  if [[ -n "${AI_CONTAINER_GROUP_INIT:-}" ]]; then
    case "$AI_CONTAINER_GROUP_INIT" in
      clean)
        mkdir -p "$root"
        ;;
      from:host)
        mkdir -p "$root"
        _copy_group_slice "$HOME" "$root"
        ;;
      from:*)
        local src_name="${AI_CONTAINER_GROUP_INIT#from:}"
        local src_root="$HOME/.ai-containers/$src_name"
        if [[ ! -d "$src_root" ]]; then
          echo "ERROR: AI_CONTAINER_GROUP_INIT=from:$src_name — source group '$src_name' not found at $src_root" >&2
          exit 1
        fi
        mkdir -p "$root"
        _copy_group_slice "$src_root" "$root"
        GROUP_INIT_FROM="$src_name"
        ;;
      *)
        echo "ERROR: unknown AI_CONTAINER_GROUP_INIT value '${AI_CONTAINER_GROUP_INIT}'. Expected: clean, from:host, or from:<group>." >&2
        exit 1
        ;;
    esac
    group_claude_fix_note "$group" "$root"
    return
  fi

  if [[ ! -t 0 ]]; then
    echo "ERROR: group '$group' not found at $root and stdin is not a TTY." >&2
    echo "       Set AI_CONTAINER_GROUP_INIT=clean (empty), AI_CONTAINER_GROUP_INIT=from:host, or AI_CONTAINER_GROUP_INIT=from:<existing-group> to bootstrap non-interactively." >&2
    exit 1
  fi

  # Interactive prompt: numbered options + 'q' as a non-numeric escape.
  local options=() option_labels=()
  local default_exists=0
  if [[ -d "$HOME/.ai-containers/default" ]]; then
    options+=("default")
    option_labels+=("default (recommended)")
    default_exists=1
  fi
  options+=("host")
  if (( default_exists == 0 )); then
    option_labels+=("host — a copy of \$HOME's (recommended)")
  else
    option_labels+=("host — a copy of \$HOME's")
  fi
  local name
  while IFS= read -r name; do
    options+=("$name")
    option_labels+=("$name")
  done < <(group_menu_choices "$group")
  options+=("<empty>")
  option_labels+=("<empty>")

  echo "Group '$group' not found. Initialize from:" >&2
  local i
  for i in "${!option_labels[@]}"; do
    printf '  %d) %s\n' "$((i+1))" "${option_labels[$i]}" >&2
  done
  echo "  q) cancel" >&2

  local default_idx=1
  local reply
  read -r -p "[${default_idx}]: " reply </dev/tty
  [[ -z "$reply" ]] && reply="$default_idx"

  if [[ "$reply" == "q" ]]; then
    echo "Aborted." >&2
    exit 1
  fi
  if [[ ! "$reply" =~ ^[0-9]+$ ]]; then
    echo "Invalid selection '$reply'." >&2
    exit 1
  fi

  local choice_idx=$(( reply - 1 ))
  if (( choice_idx < 0 || choice_idx >= ${#options[@]} )); then
    echo "Invalid selection '$reply'." >&2
    exit 1
  fi

  local chosen="${options[$choice_idx]}"

  case "$chosen" in
    "<empty>")
      mkdir -p "$root"
      ;;
    host)
      mkdir -p "$root"
      _copy_group_slice "$HOME" "$root"
      ;;
    *)
      local src_root="$HOME/.ai-containers/$chosen"
      if [[ ! -d "$src_root" ]]; then
        echo "ERROR: source group '$chosen' not found at $src_root" >&2
        exit 1
      fi
      mkdir -p "$root"
      _copy_group_slice "$src_root" "$root"
      GROUP_INIT_FROM="$chosen"
      ;;
  esac
  group_claude_fix_note "$group" "$root"
}

# ── PROVENANCE: which assets produced this image ─────────────────────────────
# On 2026-08-19 an image was rebuilt and still carried a file the 2026-08-06 fix
# had deleted, because the project's .ai-containers/ had not been synced since
# before that date. The build was faithful; the sources were stale. Nothing
# anywhere could say so — not `docker images`, not sandbox.sh, not the container
# itself — and the conclusion drawn was "I must have missed an image". Three
# days of a fixed bug were live in a container that looked rebuilt.
#
# SELF-DESCRIBING ON PURPOSE. shared-files.sh names the sync payload, but is
# ITSELF NOT IN IT: a project's .ai-containers/ has no copy, so nothing there
# can enumerate that list. Hand-copying it into this file would create the
# second hand-maintained list this repo already learned to avoid (the parity
# witness exists for exactly that reason). So the set is derived from the
# directory, and tests/test-shared-files-parity.sh asserts that every name
# shared-files.sh does list falls inside it — the two definitions are checked
# against each other rather than duplicated.
ai_containers_sha256() {   # stdin → 64 hex, or rc 1 when the host has no digest tool
  if command -v sha256sum >/dev/null 2>&1; then
    sha256sum | cut -d' ' -f1
  elif command -v shasum >/dev/null 2>&1; then
    shasum -a 256 | cut -d' ' -f1
  else
    return 1
  fi
}

# _ac_in_dir <folder>: goes into it, so that what is there is read by ./<name> from then on; for the most part
# in a process of its own. By the path another folder can stand there a moment later, put there by a container
# that can write above it, and its files would be read, or run, on this computer. The folder that this file was
# loaded from has to be the one that it was then: 2, and said, where it is not. Only where the system says of
# no folder which one it is, that is not compared: without the number of this one alone, it was away at the
# start. 1 where any other one cannot be entered.
_ac_in_dir() {
  if [[ "$1" != "$script_dir" ]]; then cd -P -- "$1/" 2>/dev/null || return 1; return 0; fi
  if cd -P -- "$1/" 2>/dev/null; then
    if [[ -n "$_ac_script_dir_id" ]]; then [[ "$(_ac_dev_ino .)" != "$_ac_script_dir_id" ]] || return 0
    else _ac_dev_ino / >/dev/null || return 0
    fi
  fi
  printf 'ERROR: %s is another folder than at the start. See what stands there.\n' "$(_ac_term "$1")" >&2
  return 2
}
# _ac_in_own: into the folder that this file was loaded from, by _ac_in_dir, and what the project says is read
# in there from then on: sandbox.conf and tools.d, where config_file and TOOLS_D_DIR name no other ones, which
# can go by the folder that this was called from.
_ac_in_own_folder=""
_ac_in_own() {
  if [[ -z "$_ac_in_own_folder" ]]; then
    [[ "$config_file" == /* ]] || config_file="$PWD/$config_file"
    [[ -z "${SANDBOX_CONF:-}" || "$SANDBOX_CONF" == /* ]] || SANDBOX_CONF="$PWD/$SANDBOX_CONF"
    [[ "$TOOLS_D_DIR" == /* ]] || TOOLS_D_DIR="$PWD/$TOOLS_D_DIR"
  fi
  _ac_in_dir "$script_dir" || return "$?"
  if [[ "$config_file" == "$script_dir/sandbox.conf" ]]; then config_shown="$config_file" config_file=./sandbox.conf; fi
  if [[ "$TOOLS_D_DIR" == "$script_dir/tools.d" ]]; then TOOLS_D_DIR=./tools.d; fi
  _ac_in_own_folder=1
}

# _ac_settings_hold: sandbox.conf and the descriptions in tools.d as they are now, read in the folder that this
# file was loaded from (_ac_in_dir), into a folder of this run's own, _ac_settings_dir, which the caller removes at its
# end. config_file and TOOLS_D_DIR go by that from then on, where they name no other ones. A launch reads them up to
# its docker run, and such a description names folders of the home folder that a container gets: by the path,
# another folder that is there for a moment could say which. It lies below ~/.ai-containers, where no container gets
# to, under the name of the launch's verify folder, so that a later launch removes one that was left behind
# (sandbox.sh: run_container()).
_ac_settings_dir=""
_ac_settings_hold() {
  local conf="" tools="" root=""
  [[ "$config_file" != "$script_dir/sandbox.conf" ]] || conf=1
  [[ "$TOOLS_D_DIR" != "$script_dir/tools.d" ]] || tools=1
  [[ -n "$conf$tools" ]] || return 0
  root="$(mkdir -p -- "$ai_containers_root" 2>/dev/null; cd -P -- "$ai_containers_root/" 2>/dev/null && pwd -P)" || root=""
  _ac_settings_dir="$root/.verify-$$-$RANDOM-settings"
  [[ -n "$root" ]] && mkdir -m 700 -- "$_ac_settings_dir" 2>/dev/null || {
    _ac_settings_dir=""; printf 'ERROR: nothing can be written to %s.\n' "$(_ac_term "$ai_containers_root")" >&2; return 1; }
  (
    not_there() { printf 'ERROR: %s cannot be copied to %s. Is the disk full?\n' "$(_ac_term "$1")" "$(_ac_term "$ai_containers_root")" >&2; exit 1; }
    _ac_in_dir "$script_dir" || exit 1
    # One that is not there is said by whoever reads it, as ever.
    if [[ -n "$conf" && -f ./sandbox.conf ]]; then
      [[ -r ./sandbox.conf ]] || { printf 'ERROR: %s cannot be read\n' "$(_ac_term "$config_file")" >&2; exit 1; }
      cat ./sandbox.conf > "$_ac_settings_dir/sandbox.conf" || not_there "$config_file"
    fi
    if [[ -n "$tools" && -d ./tools.d ]]; then
      mkdir "$_ac_settings_dir/tools.d" || exit 1
      for f in ./tools.d/*.conf; do
        [[ -f "$f" ]] || continue
        [[ -r "$f" ]] || { printf 'WARNING: %s cannot be read, so it is passed over.\n' "$(_ac_term "$script_dir/${f#./}")" >&2; continue; }
        # One that is cut short would be another description.
        cp -- "$f" "$_ac_settings_dir/tools.d/" || not_there "$script_dir/${f#./}"
      done
    fi
  ) || return 1
  if [[ -n "$conf" ]]; then config_shown="$config_file" config_file="$_ac_settings_dir/sandbox.conf"; fi
  if [[ -n "$tools" ]]; then TOOLS_D_DIR="$_ac_settings_dir/tools.d"; fi
}

# Everything whose content reaches the image, and nothing else. Sorted, so the
# digest does not depend on readdir order.
#
# EXCLUDED, each for a reason rather than by oversight:
#   runme.sh, *.pre-migrate  generated per project by project-init.sh and the
#                            launcher migration; they never reach the image, and
#                            including them would make every project's digest
#                            differ from every other's by construction.
#   sandbox.conf, sandbox*.env
#                            they mix build-time keys (ruby=, db-clients=,
#                            figma=) with runtime ones (mkdocs=, installed at
#                            container start and in no allowlist). Including
#                            them would demand a rebuild after changing
#                            `mkdocs=`, which rebuilds nothing. A changed `ruby=`
#                            or `figma=` is caught by the config digest below
#                            instead.
ai_containers_payload_files() {   # <dir> → one relative path per line, sorted
  local dir="$1"
  [[ -d "$dir" ]] || return 0
  ( cd "$dir" 2>/dev/null || exit 0
    {
      for f in Dockerfile Dockerfile.seed .dockerignore; do
        [[ -f "$f" ]] && printf '%s\n' "$f"
      done
      for f in *.sh; do
        [[ -f "$f" ]] || continue
        case "$f" in runme.sh|*.pre-migrate) continue ;; esac
        printf '%s\n' "$f"
      done
      for f in allowlist-*.txt; do [[ -f "$f" ]] && printf '%s\n' "$f"; done
      for f in allowlist-*.d/*.txt tools.d/* services.d/*; do [[ -f "$f" ]] && printf '%s\n' "$f"; done
    } 2>/dev/null | LC_ALL=C sort -u )
}

# The digest is over NAMES as well as content: a file that disappears has to
# change the answer, and content alone would not notice a deletion when another
# file happens to absorb the bytes.
ai_containers_payload_digest() (   # <dir> → 64 hex, or rc 1 if it cannot be computed; 2: _ac_in_dir
  _ac_in_dir "$1" || exit "$?"
  {
    while IFS= read -r f; do
      printf '%s\n' "$f"
      cat "./$f" 2>/dev/null
    done < <(ai_containers_payload_files .)
  } | ai_containers_sha256
)

# WHAT THE CONFIG ASKED FOR, as distinct from what the files contain.
#
# sandbox.conf is deliberately OUTSIDE the payload digest above, because it mixes
# build-time keys (ruby=, db-clients=, c-toolchain=) with runtime ones (mkdocs=,
# installed at container start). Digesting the file would demand a rebuild after
# changing `mkdocs=`, which rebuilds nothing — and a warning that fires when
# nothing is wrong is a warning people learn to dismiss, taking the true ones
# with it.
#
# So this digests what build.sh DERIVES from the config rather than the config
# itself: the --build-arg list, and the allowlist fragments the build bakes in
# (build.sh: `allowlist_fragments()`), which between them hold every build-time
# key by construction and no runtime-only key. A key that only adds a fragment
# is build-time too (figma=, expo=; issue #462), and so is an agent CLI's: the
# CLI installs at container start, but the hosts it needs are in the image.
# Measured on this repo's own sandbox.conf: changing `ruby=` or `figma=` moves
# the digest, changing `mkdocs=` between ON and OFF leaves it byte-identical.
#
# Self-maintaining, which is the point — a build-time key added later becomes a
# build arg or a fragment and enters this digest with no list to update anywhere.
ai_containers_config_digest() {   # <dir> → 64 hex, or rc 1 when it cannot be computed; 2: _ac_in_dir
  local dir="$1"
  [[ -f "$dir/build.sh" || "$dir" == "$script_dir" ]] || return 1
  # A SUBSHELL, because sourcing build.sh re-runs sandbox-common.sh and would
  # otherwise reset script_dir, config_file and image_name under the caller's
  # feet. build.sh returns early when sourced, so nothing is built.
  (
    # The re-entry guards are cleared FIRST. sandbox-common.sh returns early when
    # _SANDBOX_COMMON_SOURCED is set, so sourcing build.sh from an already
    # initialised shell — which is every real caller — would skip re-resolving
    # `config_file` and silently digest the CALLER's config instead of $dir's.
    # It gave the right answer for sandbox.sh, whose config is $dir's anyway,
    # and the wrong one for anybody else, which is the shape of a function that
    # only looks like it takes an argument.
    #
    # The folder that this file itself came from is every real caller's, and each launch asks for it, long
    # after its start. So there build.sh is loaded from inside, and its neighbours, which are there already,
    # not again (build.sh: `_SANDBOX_COMMON_SOURCED`): by their path another folder's could run here.
    # What a launch has put aside is for the launch: here it is the folder itself.
    [[ -z "$_ac_settings_dir" || "$TOOLS_D_DIR" != "$_ac_settings_dir/tools.d" ]] || TOOLS_D_DIR="$script_dir/tools.d"
    if [[ "$dir" == "$script_dir" ]]; then
      # By SANDBOX_CONF as it is by now, a line of sandbox.local.env too: so it has always been, and the label
      # of an image and the check of a launch have to agree. The build itself goes by config_file.
      config_file="${SANDBOX_CONF:-$dir/sandbox.conf}"
      _ac_in_own || exit "$?"
      dir=.
    else unset _SANDBOX_COMMON_SOURCED _AI_CONTAINERS_BASH_FLOOR_SOURCED
    fi
    # The same for the tools.d directory, whose fragments and versions the
    # digest counts: sandbox-common.sh exports its own default, so the caller's
    # would pass for an override and $dir's descriptors would never be read. A
    # value other than the caller's default is a real override, and is kept.
    if [[ "${TOOLS_D_DIR:-}" == "${script_dir:-}/tools.d" ]]; then unset TOOLS_D_DIR; fi
    # shellcheck source=/dev/null
    source "$dir/build.sh" >/dev/null 2>&1 || exit 1
    declare -a _cfg_args=()
    build_args_from_config _cfg_args 2>/dev/null || exit 1
    (( ${#_cfg_args[@]} )) || exit 1
    # And the allowlist fragments the build bakes in (issue #462): `figma=`
    # and `expo=` add no build argument, only a fragment, and an image built
    # before one was flipped lets through what the config no longer asks for,
    # or blocks what it now does. Their names, not their contents: what the
    # files hold is the payload digest's, so an edit of custom.txt is "the
    # files" and a flipped key "the build-time settings". A build.sh that
    # cannot list them leaves the digest uncomputed, never computed without.
    _cfg_frags="$(for _cfg_kind in domains proxy cidrs; do
                    allowlist_fragments "$_cfg_kind" 2>/dev/null || exit 1
                  done)" || exit 1
    { printf '%s\n' "${_cfg_args[@]}"; printf '%s\n' "$_cfg_frags"; } | LC_ALL=C sort | ai_containers_sha256
  )
}

# The project an image was built for. The ai-containers.project label names it
# by an id, never the engine copy's path: `docker push` publishes every label,
# and the path names the user and their directories (ENV-8). The id is a SHA-256
# of a random key of this user's and the physical path: unkeyed, anyone who
# guessed the path could confirm it (review of the fix, M1). build.sh records
# each id with its path in ~/.ai-containers/image-projects.conf, where
# ai_containers_retag_check() looks up another project's; an image built before
# carries the path itself.
#   AI_CONTAINERS_RECORDS stands in for the folder of these two in tests alone: tests/integration/run.sh
# builds with the real HOME, below which docker has its context, and leaves nothing of its own there.
_ac_records="${AI_CONTAINERS_RECORDS:-$ai_containers_root}"
image_projects_file="${_ac_records}/image-projects.conf"
project_id_key_file="${_ac_records}/project-id.key"

# Each folder that a launch of this home has kept container copies in, one a line
# (copies-lib.sh: `copies_project()`). SANDBOX_COPIES_DIR is each project's own setting, and a
# launch has to know the others' as well, so that it shows no container their sets.
# shellcheck disable=SC2034  # consumed by copies-lib.sh and sandbox.sh, which source this file
copies_dirs_file="${ai_containers_root}/copies-dirs.conf"

# _ac_project_key: the key, 64 hex, made on first use (0600). A complete file is
# linked into place, so a concurrent build reads all of it or none; where the
# filesystem has no hard links it is created exclusively instead, and a build
# that reads it before it is written has no id (review of the fix, L4).
_ac_project_key() {
  local k="" t
  if [[ ! -e "$project_id_key_file" && ! -L "$project_id_key_file" ]]; then
    mkdir -p "$_ac_records" 2>/dev/null || return 1
    k="$(od -An -tx1 -N32 /dev/urandom 2>/dev/null | tr -d ' \n')"
    [[ ${#k} == 64 ]] || return 1
    t="$(mktemp "$_ac_records/.project-id.key.XXXXXX" 2>/dev/null)" || return 1
    if ! { printf '%s\n' "$k" > "$t" && ln "$t" "$project_id_key_file"; } 2>/dev/null; then
      ( set -C; umask 077; printf '%s\n' "$k" > "$project_id_key_file" ) 2>/dev/null || true
    fi
    rm -f "$t"
  fi
  [[ -f "$project_id_key_file" ]] || return 1
  { IFS= read -r k < "$project_id_key_file"; } 2>/dev/null || return 1
  [[ ${#k} == 64 && "$k" != *[!0-9a-f]* ]] || return 1
  printf '%s' "$k"
}

ai_containers_project_id() {   # <physical dir> → sha256:<64 hex>, or rc 1
  local k h
  k="$(_ac_project_key)" || return 1
  h="$(printf '%s\n%s' "$k" "$1" | ai_containers_sha256)" || return 1
  [[ ${#h} == 64 ]] || return 1
  printf 'sha256:%s' "$h"
}

# ai_containers_owner_id: this HOME's id, sha256:<64 hex>, or rc 1 — the
# ai-containers.owner label of the :rwcopy working copies launched from here.
# One docker daemon can serve several homes (Docker Desktop shares one between
# WSL distros, and users can share one), and a working copy's launch-dir label
# is a path, which the same user name makes the same in each: this label tells
# this home's copies from another's (project.sh rm, mv, gc). The keyed hash of
# ai_containers_project_id(), with the same key, over a fixed string no project
# path (absolute) can be: one id for every launch from this HOME, another for
# another HOME's key, and it names neither.
ai_containers_owner_id() {
  local k h
  k="$(_ac_project_key)" || return 1
  h="$(printf '%s\n%s' "$k" 'ai-containers owner' | ai_containers_sha256)" || return 1
  [[ ${#h} == 64 ]] || return 1
  printf 'sha256:%s' "$h"
}

# ai_containers_owner_known: ai_containers_owner_id, or rc 1 where this HOME has
# no key yet — no working copy can carry its id then — without making one:
# asking whose a copy is must not write a key (project.sh, repo.sh gc and list).
ai_containers_owner_known() {
  [[ -e "$project_id_key_file" || -L "$project_id_key_file" ]] || return 1
  ai_containers_owner_id
}

# ai_containers_project_record <physical dir>: add its id|path line, once, on a
# line of its own. A path that a line cannot give back whole (a newline) is not
# recorded; nor is anything when the record cannot be written, which leaves
# another project's build unable to name this one, and so refused. Quiet, and
# never fails the build.
ai_containers_project_record() {
  local dir="$1" line last=""
  [[ "$dir" == /* && "$dir" != *$'\n'* ]] || return 0
  line="$(ai_containers_project_id "$dir")" || return 0
  line+="|$dir"
  # Not a FIFO, nor one it cannot read and write: under build.sh's set -e a
  # failed read ended the build in silence (second review of the fix, M1).
  [[ ! -e "$image_projects_file" || ( -f "$image_projects_file" && -r "$image_projects_file" \
     && -w "$image_projects_file" ) ]] || return 0
  grep -qxF -- "$line" "$image_projects_file" 2>/dev/null && return 0
  mkdir -p "$_ac_records" 2>/dev/null || return 0
  if [[ ! -e "$image_projects_file" ]]; then
    line="# ai-containers: the project each image id names (build.sh). id|path"$'\n'"$line"
  else
    { last="$(tail -c 1 "$image_projects_file")" || last=""; } 2>/dev/null
    if [[ -n "$last" ]]; then line=$'\n'"$line"; fi
  fi
  { printf '%s\n' "$line" >> "$image_projects_file"; } 2>/dev/null || true
  return 0
}

# ai_containers_project_path <id>: the path recorded for <id>, or rc 1. A line
# counts only if <id> is its path's id: one damaged, edited by hand, or made
# with a key since replaced names nothing, and the build is refused (review of
# the fix, M2).
ai_containers_project_path() {
  local line=""
  [[ -f "$image_projects_file" && -r "$image_projects_file" ]] || return 1
  while LC_ALL=C IFS= read -r line || [[ -n "$line" ]]; do
    [[ "${line%%|*}" == "$1" ]] || continue
    if [[ "$(ai_containers_project_id "${line#*|}")" == "$1" ]]; then printf '%s' "${line#*|}"; return 0; fi
  done < "$image_projects_file"
  return 1
}

# ai_containers_retag_check <image> <project dir>: whether ./build.sh may move this
# tag to an image built here. IMAGE_NAME is portable, so a committed sandbox.env
# can name another project's tag, or a base image such as ubuntu:24.04: the build
# then retagged it with this project's sandbox.conf and allowlist, and removed
# the old image (ENV-7). A tag no image carries is fine; so is an image this
# project built; one built before the project label existed passes with a NOTE.
# One with no ai-containers labels, or another project's, is refused, and so is
# one whose id no record names: built on another machine, or by another user
# of this docker, it cannot be judged (ENV-8).
ai_containers_retag_check() {
  local labels proj
  labels="$(docker image inspect --format '{{json .Config.Labels}}' "$1" 2>/dev/null)" || return 0
  # Keys, not text: JSON escapes the quotes inside a value, so a key is what
  # follows an unescaped { or , (review of the batch 10 merge).
  local ours=""
  [[ "$labels" == *'{"ai-containers.'* || "$labels" == *',"ai-containers.'* ]] && ours=1
  # One built before v0.6.0 added these labels carries only the Dockerfile's
  # image title (from the ENV-7 fix on main).
  if [[ -z "$ours" ]] && [[ "$labels" == *'{"org.opencontainers.image.title":"AI Sandbox Container"'* \
       || "$labels" == *',"org.opencontainers.image.title":"AI Sandbox Container"'* ]]; then
    printf 'NOTE: %s was built before images recorded their project; rebuilding it here.\n' "$(_ac_term "$1")" >&2
    return 0
  fi
  if [[ -z "$ours" ]]; then
    printf 'ERROR: IMAGE_NAME=%s names an image this tool did not build (it carries no ai-containers\n' "$(_ac_term "$1")" >&2
    printf '       labels); refusing to retag it. Set IMAGE_NAME in sandbox.local.env to a name of your own.\n' >&2
    return 1
  fi
  proj="$(docker image inspect --format '{{index .Config.Labels "ai-containers.project"}}' "$1" 2>/dev/null)" || proj=""
  proj="${proj%$'\n'}"
  if [[ -z "$proj" || "$proj" == "<no value>" ]]; then
    printf 'NOTE: %s was built before images recorded their project; rebuilding it here.\n' "$(_ac_term "$1")" >&2
    return 0
  fi
  # An id: this project's, or another's path from the record, judged below as a
  # path label is (ENV-8). One with no record has no path to judge.
  if [[ "$proj" == sha256:* && ${#proj} == 71 && "${proj#sha256:}" != *[!0-9a-f]* ]]; then
    [[ "$proj" == "$(ai_containers_project_id "$2")" ]] && return 0
    local recorded
    if ! recorded="$(ai_containers_project_path "$proj")"; then
      printf 'ERROR: IMAGE_NAME=%s was built for a project ~/.ai-containers/image-projects.conf does not name:\n' "$(_ac_term "$1")" >&2
      printf '       on another machine, by another user of this docker or under another HOME, or with a key\n' >&2
      printf '       (~/.ai-containers/project-id.key) since lost; refusing to retag it. Remove the image\n' >&2
      printf '       (docker rmi %s), set IMAGE_NAME in sandbox.local.env to a name of your own, or replace\n' "$(_ac_term "$1")" >&2
      printf '       it anyway: IMAGE_NAME=%s ./build.sh\n' "$(_ac_term "$1")" >&2
      return 1
    fi
    proj="$recorded"
  fi
  # A project that has moved leaves its old path behind: nothing is there to
  # overwrite (review of the batch 10 branch).
  # This tool writes an absolute path; anything else is not its label, and the
  # walk below spun on one with no / (automated security review of 818cb3e).
  if [[ "$proj" != /* ]]; then
    printf 'ERROR: IMAGE_NAME=%s carries a project label this tool did not write (%s); refusing to retag it.\n' "$(_ac_term "$1")" "$(_ac_term "$proj")" >&2
    return 1
  fi
  # Gone only if the nearest ancestor that does exist can be searched: one under
  # a directory you cannot enter (another user's home) only looks absent.
  local up="${proj%/*}"
  while [[ -n "$up" && ! -e "$up" ]]; do up="${up%/*}"; done
  # Nor one under a drive that may only be unmounted (ENV-9): where its mount point
  # stays, the nearest existing directory is that mount point, EMPTY; where it goes
  # with the drive (macOS /Volumes/<drive>, /media/<user>/<drive>), it is the
  # removable-media root. A parent you emptied by hand looks the same as the first;
  # the message says what to do then. Emptiness by a glob, which follows a link as
  # the path does and has no failure to mistake for "empty" (review of 837daef).
  local _why=""
  if [[ "$proj" != "$2" && ! -e "$proj" && -n "$up" && -d "$up" && -r "$up" ]]; then
    if _ac_removable_root "$up"; then _why="is where removable drives are mounted"
    elif ( shopt -s nullglob dotglob; _ac_ents=("$up"/*); (( ${#_ac_ents[@]} == 0 )) ); then _why="is empty"; fi
  fi
  if [[ -n "$_why" ]]; then
    printf 'ERROR: IMAGE_NAME=%s was built for %s, which is not there, and %s %s:\n' \
      "$(_ac_term "$1")" "$(_ac_term "$proj")" "$(_ac_term "$up")" "$_why" >&2
    printf '       a drive that is not mounted looks like that; refusing to retag it. Mount it and build\n' >&2
    printf '       that project, or, if it is gone, remove the image (docker rmi %s), or set IMAGE_NAME\n' "$(_ac_term "$1")" >&2
    printf '       in sandbox.local.env to a name of your own.\n' >&2
    return 1
  fi
  if [[ "$proj" != "$2" && ! -e "$proj" ]] && [[ -z "$up" || -x "$up" ]]; then
    printf 'NOTE: %s was built for %s, which no longer exists; rebuilding it for this project.\n' "$(_ac_term "$1")" "$(_ac_term "$proj")" >&2
    return 0
  fi
  if [[ "$proj" != "$2" ]]; then
    printf 'ERROR: IMAGE_NAME=%s is the image of another project, %s; refusing to retag it.\n' "$(_ac_term "$1")" "$(_ac_term "$proj")" >&2
    printf '       Set IMAGE_NAME in sandbox.local.env to a name of your own, or remove that image.\n' >&2
    return 1
  fi
  return 0
}

# _ac_removable_root <dir>: is <dir> where removable drives get their mount points,
# made on mount and removed on unmount — macOS /Volumes, udisks' /media/<user> and
# /run/media/<user> (and /media, /run/media themselves)? A missing project path
# whose nearest existing directory is one of them may be on a drive not mounted.
_ac_removable_root() {
  local d="${1%/}"
  case "$d" in
    /Volumes|/media|/run/media) return 0 ;;
    /media/*|/run/media/*) [[ "${d#/*media/}" != */* ]] ;;
    *) return 1 ;;
  esac
}

# _ac_q <name>: a name quoted for the shell, to print in a command the user is
# told to paste. In the C locale bash's %q writes every control and non-ASCII
# byte as $'\NNN' (bash 5.1 to 5.3, measured), so nothing reaches the terminal
# raw, and bash turns it back into exactly that name (LNCH-38).
_ac_q() {
  local LC_ALL=C
  printf '%q' "$1"
}

# _runme_drops_args <file>: whether it calls sandbox.sh, and never with the arguments it was
# given itself: "$@", $*, a second one ($2), or a variable that was given one of the first
# two. sandbox.sh can stand in a variable as well. It goes by the text and not by what bash
# would make of it, so it can be wrong; an array that is filled over several lines, or bit by
# bit, can hold them, so it counts as handed on. A line that goes on after a backslash is one; a #
# begins a comment at the start of a line or behind a blank, and not in $#.
_runme_drops_args() {
  LC_ALL=C awk '
    function used(name) { return "[$]([{]" name "[^A-Za-z0-9_]|" name "([^A-Za-z0-9_]|$))" }
    function behind_a_call(text,   name) {
      sub(/;.*/, "", text)
      name = text
      while (match(name, /[$][{][A-Za-z_][A-Za-z0-9_]*\[[@*]\]/)) {
        array[substr(name, RSTART + 2, RLENGTH - 5)] = 1
        name = substr(name, RSTART + RLENGTH)
      }
      if (text ~ /[$][{]?([@*]|2([^0-9]|$))/) hands = 1
      for (name in given) if (text ~ used(name)) hands = 1
    }
    line == "" && /^[[:space:]]*#/ { next }
    { line = line $0 }
    /\\$/ { sub(/\\$/, "", line); next }
    {
      sub(/(^|[[:space:]])#.*/, "", line)
      rest = line
      while (match(rest, /[A-Za-z_][A-Za-z0-9_]*[+]?=/)) {
        name = substr(rest, RSTART, RLENGTH); more = (name ~ /[+]=$/); sub(/[+]?=$/, "", name)
        rest = value = substr(rest, RSTART + RLENGTH)
        sub(/;.*/, "", value)
        if (value !~ /^["\047(]/) sub(/[[:space:]].*/, "", value)
        if (more || value !~ /^[(].*[)]/) part[name] = 1; else whole[name] = 1
        if (value ~ /sandbox\.sh/) path[name] = 1
        if (value ~ /[$][{]?[@*]/) given[name] = 1
      }
      rest = line
      while ((at = index(rest, "sandbox.sh")) > 0) { calls = 1; rest = substr(rest, at + 10); behind_a_call(rest) }
      for (name in path) if (match(line, used(name))) behind_a_call(substr(line, RSTART + RLENGTH - 1))
      line = ""
    }
    END {
      for (name in array) if (name in part || !(name in whole)) hands = 1
      exit !(calls && !hands)
    }' "$1" 2>/dev/null
}

# _ac_term <text>: an image's label or name rendered for the terminal, control
# and bidi characters replaced (labels are whoever built the image's to write).
_ac_term() {
  local LC_ALL=C s="$1"
  s="${s//[[:cntrl:]]/?}"; s="${s//$'\xc2'[$'\x80'-$'\x9f']/?}"
  s="${s//$'\xe2\x80'[$'\xaa'-$'\xae']/?}"; s="${s//$'\xe2\x81'[$'\xa6'-$'\xa9']/?}"
  printf '%s' "$s"
}

# ── Settings that changed since the last start ──
# sandbox.env, sandbox.conf and one's own allowlists can come from git, and then a branch
# changes them with no word. A launch keeps what they said, and says once what is another
# now. The record lies in ~/.ai-containers/.settings, by the project's id, and not in the
# project: a branch could bring one there that agrees already. .settings is no name a group
# can have. It asks nothing and stops nothing.
#   sandbox.local.env is to be this machine's alone, but git writes one over it as well where a
# branch has one (git add -f), and it can open more than all the others; and so it does with
# container.local.env, whose token is then gone. Of these two only a checksum is kept, and only
# that it is another is said: each can hold a token.
settings_dir="${ai_containers_root}/.settings"

# settings_local_sum <launcher dir> [<name>]: the checksum of its sandbox.local.env, or of that
# file, or none; nothing where this machine cannot make one.
settings_local_sum() {
  local f="$1/${2:-sandbox.local.env}"
  # All of it, as the loader reads it: a change behind a bound would be none.
  if [[ -f "$f" ]]; then ai_containers_sha256 2>/dev/null < "$f" || true
  elif [[ -e "$f" || -L "$f" ]]; then printf 'no file\n'
  else printf 'none\n'; fi
}

# settings_now <launcher dir>: one line each, `sandbox.env|KEY|value` as the loader takes it
# from that file alone, `sandbox.local.env|sum|its checksum, or none`, the same for
# container.local.env, `sandbox.conf|key|value`, `<list>/custom.txt|name|`, `files|name|` for what is in tools.d, services.d and the lists'
# folders, and for container.env; then END, so that a child that has died is not taken for no
# settings. Not SANDBOX_WORKDIR, which can only be .. there. Every key that a shared file may
# set is asked of the loader itself, in the language of the launch: a second reading of the
# file would pass over what that takes.
#   How much that is does not lie with whoever wrote a branch, or the record would grow past
# what is read of it, and nothing would ever be said again: of a long value the beginning and
# its checksum, and of a file 64 KiB and 2000 lines. `!|<file>|cut` says that there was more,
# and `!|<file>|kind` that it is no file, or sandbox.conf a link: nobody waits for a pipe here.
settings_now() (
  dir="$1"
  # The own folder is read inside, or another one that is there for a moment could hide what has changed.
  if [[ "$dir" == "$script_dir" ]]; then _ac_in_dir "$dir" || exit 1; dir=.; fi
  mapfile -t keys < <(declare -f env_key_portable | LC_ALL=C grep -oE '[A-Z][A-Z0-9_]+' | LC_ALL=C sort -u)
  for k in "${keys[@]}"; do unset "$k"; done
  load_env_defaults "$dir/sandbox.env" portable 2>/dev/null
  for k in "${keys[@]}"; do
    [[ "$k" != SANDBOX_WORKDIR && -n "${!k+x}" ]] || continue
    v="${!k}"
    if (( ${#v} > 500 )); then v="${v:0:100}… ($(printf '%s' "$v" | ai_containers_sha256 || printf '%s' "${#v}"))"; fi
    printf 'sandbox.env|%s|%s\n' "$k" "$v"
  done
  export LC_ALL=C
  # text <name>: what is read of that file, whole lines. Says first what is not.
  text() {
    local f="$dir/$1" cut=""
    [[ -e "$f" || -L "$f" ]] || return 0
    if [[ ! -f "$f" ]] || [[ "$1" == sandbox.conf && -L "$f" ]]; then printf '!|%s|kind\n' "$1"; return 0; fi
    [[ "$(head -c 65537 "$f" 2>/dev/null | wc -c)" -le 65536 ]] || cut=1
    if [[ -n "$cut" ]] || (( $(head -c 65536 "$f" 2>/dev/null | wc -l) > 2000 )); then printf '!|%s|cut\n' "$1"; fi
    head -c 65536 "$f" 2>/dev/null | { if [[ -n "$cut" ]]; then sed '$d'; else cat; fi; } | awk 'NR <= 2000' | sed 's/^/=/'
  }
  for v in sandbox.local.env container.local.env; do
    k="$(settings_local_sum "$dir" "$v")"
    if [[ -n "$k" ]]; then printf '%s|sum|%s\n' "$v" "$k"; fi
  done
  text sandbox.conf | sed -n '/^!/p; s/^=\([A-Za-z0-9_-]\{1,\}\)=\([^#]*\).*/sandbox.conf|\1|\2/p' | sed 's/[[:space:]]*$//; s/^\(sandbox.conf|[^|]*|\)[[:space:]]*/\1/' | sort -u
  for k in allowlist-domains.d allowlist-proxy-domains.d allowlist-cidrs.d; do
    text "$k/custom.txt" | awk -v l="$k/custom.txt" '/^!/ { print; next } { sub(/^=/, ""); sub(/#.*/, ""); gsub(/[[:space:]|]/, ""); if ($0 != "") print l "|" $0 "|" }' | sort -u
  done
  # By their names alone: a launch or a build takes a file by lying there.
  for k in "$dir/container.env" "$dir"/{tools.d,services.d,allowlist-domains.d,allowlist-proxy-domains.d,allowlist-cidrs.d}/*; do
    [[ -e "$k" || -L "$k" ]] || continue
    k="${k#"$dir"/}"; k="${k//[|$'\n']/?}"
    [[ "$k" == */custom.txt ]] || printf 'files|%s|\n' "${k:0:200}"
  done | awk 'NR <= 2000 { print } END { if (NR > 2000) print "!|the list of the files in tools.d, services.d and the folders of the allowlists|cut" }' | sort -u
  printf 'END\n'
)

# _settings_shown <text>: it as it is printed: no control characters, and no longer than 60.
_settings_shown() {
  local s; s="$(_ac_term "$1")"
  if (( ${#s} > 60 )); then s="${s:0:60}…"; fi
  printf '%s' "$s"
}

# settings_changed_say <launcher dir> [<KEY>…]: says what is another than at the last start,
# and notes what is now. First sandbox.local.env and container.local.env, sandbox.env and the allowlists, all of it,
# and then of sandbox.conf twenty lines at most: a branch can fill that one, and what opens the
# container would stand behind the cut. A key of sandbox.env counts where this launch has it
# from there: one that sandbox.local.env, the shell or an argument decides (the KEYs) keeps
# what was noted (held), and is said at the first start where it counts. Never fails.
settings_changed_say() {
  local id file now="" was="" line f k v old tmp when dir="$1"
  local -A sc_then=() sc_now=() sc_held=() sc_blind=() sc_cut=()
  local -a held_back=() sc_first=() sc_env=() sc_conf=() sc_new=() sc_gone=()
  shift
  local args=" $* "
  # elsewhere <KEY> <its value in sandbox.env, or nothing>: another one than that file decides it.
  elsewhere() {
    [[ "$args" == *" $1 "* ]] || { [[ -n "$2" && "${ai_containers_shared_keys:-}" != *" $1 "* ]]; } || { [[ -z "$2" && -n "${!1+x}" ]]; }
  }
  id="$(ai_containers_project_id "$(_ac_dir_real "$dir")" 2>/dev/null)" || return 0
  file="$settings_dir/${id#sha256:}"
  now="$(settings_now "$dir")" || true
  [[ "$now" == *END ]] || return 0
  if ! { mkdir -p "$ai_containers_root" && { [[ -d "$settings_dir" ]] || mkdir -m 700 "$settings_dir"; }; } 2>/dev/null \
     || [[ -L "$settings_dir" || -L "$file" || ( -e "$file" && ! -f "$file" ) || ! -w "$settings_dir" ]]; then
    printf 'NOTE: which settings changed since the last start is not known: %s is a link, or cannot be written.\n' "$(_ac_term "$settings_dir")" >&2
    return 0
  fi
  if [[ -e "$file" ]]; then
    was="$(head -c 4194304 "$file" 2>/dev/null | LC_ALL=C tr -d '\000')" || was=""
    if [[ "$was" != *END ]]; then
      printf 'SETTINGS: what was noted at your last start cannot be read, so what changed since then is not known.\n' >&2
      was=""
    fi
  fi
  while LC_ALL=C IFS= read -r line; do
    if [[ "$line" == *'|'*'|'* ]]; then
      f="${line%%|*}"; line="${line#*|}"
      if [[ "$f" == held ]]; then sc_held["${line%%|*}"]=1; elif [[ "$f" == cut ]]; then sc_cut["${line%%|*}"]=before; else sc_then["$f|${line%%|*}"]="=${line#*|}"; fi
    fi
  done <<<"$was"
  while LC_ALL=C IFS= read -r line; do
    [[ "$line" == *'|'*'|'* ]] || continue
    f="${line%%|*}"; line="${line#*|}"
    if [[ "$f" != '!' ]]; then sc_now["$f|${line%%|*}"]="=${line#*|}"
    elif [[ "$line" == *'|cut' ]]; then
      sc_cut["${line%%|*}"]=now
      printf 'NOTE: %s is longer than 64 KiB or 2000 lines; what stands behind that is not looked at for changes.\n' "${line%%|*}" >&2
    else
      sc_blind["${line%%|*}"]=1
      printf 'NOTE: %s is a link, or no file, so changes in it are not named.\n' "${line%%|*}" >&2
    fi
  done <<<"$now"
  # Noted as well: of a file that was cut then or is now, what is not there can lie behind it.
  for k in ${sc_cut[@]+"${!sc_cut[@]}"}; do [[ "${sc_cut["$k"]}" != now ]] || now="cut|$k|"$'\n'"$now"; done
  now="$(LC_ALL=C grep -va '^!|' <<<"$now")" || true

  if [[ "$was" == *END ]]; then
    for f in sandbox.local.env container.local.env; do
      old="${sc_then["$f|sum"]:-}" v="${sc_now["$f|sum"]:-}"
      if [[ -n "$old" && -n "$v" && "$old" != "$v" ]]; then
        if [[ "$v" == =none ]]; then sc_first+=("$f is gone since your last start")
        elif [[ "$old" == =none ]]; then sc_first+=("$f is there now, and was not at your last start")
        else sc_first+=("$f is another than at your last start"); fi
      fi
    done
    # In the order of now, and what is gone after its file's: all of it once, by one list.
    while LC_ALL=C IFS= read -r line; do
      [[ -n "$line" ]] || continue                          # nothing was set, then and now
      f="${line%%|*}" k="${line#*|}"; old="${sc_then["$line"]:-}" v="${sc_now["$line"]:-}"
      if [[ -n "${sc_blind["$f"]:-}" ]]; then held_back+=("$line"); continue; fi
      when="at your last start"
      case "$f" in
        sandbox.env)
          [[ "$k" =~ ^[A-Z][A-Z0-9_]*$ ]] || continue       # below it is taken for a name
          if elsewhere "$k" "$v"; then held_back+=("$line"); continue; fi
          [[ -z "${sc_held["$k"]:-}" ]] || when="when sandbox.env last decided it" ;;
        sandbox.conf)
          # What a sync adds, switched off, or takes away, is no news.
          if [[ -z "$v" && -n "${sc_cut["$f"]:-}" ]]; then continue; fi
          if [[ ( -z "$old" && ( "$v" == = || "$v" == =OFF ) ) || ( -z "$v" && ( "$old" == = || "$old" == =OFF ) ) ]]; then continue; fi ;;
        *) continue ;;
      esac
      [[ "$old" != "$v" ]] || continue
      if [[ -n "$old" ]]; then old="$(_settings_shown "${old#=}")"; else old="not set"; fi
      if [[ -n "$v" ]]; then v="$(_settings_shown "${v#=}")"; else v="not set"; fi
      old="$(_settings_shown "$k") was ${old:-empty} $when, and is ${v:-empty} now ($f)"
      if [[ "$f" == sandbox.env ]]; then sc_env+=("$old"); else sc_conf+=("$old"); fi
    done < <(printf '%s\n' "${!sc_then[@]}" "${!sc_now[@]}" | LC_ALL=C sort -u)
    for f in allowlist-domains.d allowlist-proxy-domains.d allowlist-cidrs.d; do
      f+=/custom.txt; sc_new=(); sc_gone=()
      [[ -z "${sc_blind["$f"]:-}" ]] || continue
      while LC_ALL=C IFS= read -r line; do
        [[ "$line" == "$f|"* ]] || continue
        if [[ -z "${sc_then["$line"]:-}" ]]; then sc_new+=("${line#*|}"); elif [[ -z "${sc_now["$line"]:-}" ]]; then sc_gone+=("${line#*|}"); fi
      done < <(printf '%s\n' "${!sc_then[@]}" "${!sc_now[@]}" | LC_ALL=C sort -u)
      if (( ${#sc_new[@]} )); then sc_env+=("${#sc_new[@]} name(s) are new in $f: $(_settings_names "${sc_new[@]}")"); fi
      if (( ${#sc_gone[@]} )) && [[ -z "${sc_cut["$f"]:-}" ]]; then sc_env+=("${#sc_gone[@]} name(s) are gone from $f: $(_settings_names "${sc_gone[@]}")"); fi
    done
    # A sync brings files as well, so they are named, and nothing is said of what that means.
    sc_new=(); old=""
    while LC_ALL=C IFS= read -r line; do
      [[ "$line" == 'files|'* ]] || continue
      if [[ -n "${sc_then["$line"]:-}" ]]; then old=1; else sc_new+=("${line#*|}"); fi
    done < <(printf '%s\n' "${!sc_then[@]}" "${!sc_now[@]}" | LC_ALL=C sort -u)
    if [[ -n "$old" ]] && (( ${#sc_new[@]} )); then
      sc_env+=("${#sc_new[@]} file(s) that a launch or a build uses are new since your last start, as after a sync: $(_settings_names -20 "${sc_new[@]}")")
    fi
    for k in ${sc_first[@]+"${sc_first[@]}"} ${sc_env[@]+"${sc_env[@]}"}; do printf 'SETTINGS: %s\n' "$k" >&2; done
    for (( k = 0; k < ${#sc_conf[@]} && k < 20; k++ )); do printf 'SETTINGS: %s\n' "${sc_conf[k]}" >&2; done
    if (( ${#sc_conf[@]} > 20 )); then printf 'SETTINGS: … and %d more in sandbox.conf\n' "$(( ${#sc_conf[@]} - 20 ))" >&2; fi
  else
    for line in ${sc_now[@]+"${!sc_now[@]}"}; do
      [[ "$line" == 'sandbox.env|'* ]] || continue
      if elsewhere "${line#*|}" "${sc_now["$line"]}"; then sc_then["$line"]="${sc_now["$line"]}"; held_back+=("$line"); fi
    done
  fi

  # What was kept back goes on as it was noted, in one go: it can be a whole file's.
  if (( ${#held_back[@]} )); then
    now="$( { for k in "${held_back[@]}"; do
                old="${sc_then["$k"]:-}"
                if [[ -n "$old" ]]; then printf '%s|%s\n' "$k" "${old#=}"; fi
                if [[ "$k" == 'sandbox.env|'* ]]; then printf 'held|%s|\n' "${k#*|}"; fi
              done
              LC_ALL=C awk 'NR == FNR { held[$0] = 1; next } { k = $0; i = index(k, "|"); if (i) { r = substr(k, i + 1); j = index(r, "|"); k = substr(k, 1, i + j - 1) } if (!(k in held)) print }' \
                <(printf '%s\n' "${held_back[@]}") <(printf '%s\n' "$now"); } )" || return 0
  fi
  [[ "$now" != "$was" ]] || return 0
  if ! { tmp="$(mktemp "$settings_dir/.new.XXXXXX")" && [[ -n "$tmp" ]] && printf '%s\n' "$now" > "$tmp" && mv -f -- "$tmp" "$file"; } 2>/dev/null; then
    [[ -z "${tmp:-}" ]] || rm -f -- "$tmp"
    printf 'NOTE: the settings of this start could not be noted in %s.\n' "$(_ac_term "$settings_dir")" >&2
  fi
  return 0
}
# _settings_names [-20] <name>…: the first five of them, or twenty.
_settings_names() {
  local out="" i most=5
  if [[ "$1" == -20 ]]; then most=20; shift; fi
  for (( i = 1; i <= $# && i <= most; i++ )); do out+="${out:+, }$(_settings_shown "${!i}")"; done
  if (( $# > most )); then out+=", …"; fi
  printf '%s' "$out"
}

# ai_containers_build_retag_guard <image> <project dir>: the ENV-7 check, for an
# IMAGE_NAME a committed sandbox.env chose. One you set in sandbox.local.env or
# your shell is yours, as is a second clone's or a test harness's (review of the
# batch 10 branch).
ai_containers_build_retag_guard() {
  [[ -n "${ai_containers_image_portable:-}" ]] || return 0
  ai_containers_retag_check "$1" "$(_ac_dir_real "$2")"
}

# The stamp itself, as a pure function of a directory and a clock, so it can be
# asserted without building an image — build_image only has to append what this
# returns.
ai_containers_provenance_labels() {   # <dir> [<iso-8601 utc>] → one --label arg per line
  local dir="$1" now="${2:-}" digest commit
  [[ -n "$now" ]] || now="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
  if digest="$(ai_containers_payload_digest "$dir")"; then
    printf '%s\n' "--label" "ai-containers.payload-digest=$digest"
  fi
  if digest="$(ai_containers_config_digest "$dir")"; then
    printf '%s\n' "--label" "ai-containers.config-digest=$digest"
  fi
  printf '%s\n' "--label" "ai-containers.built-at=$now"
  # The project this image is built for: a committed IMAGE_NAME can name another
  # project's tag, and ai_containers_retag_check refuses to overwrite it (ENV-7).
  # Its id, not its path (ENV-8). Without one the image records no project, which
  # any project may then replace: said, not silent (review of the fix, L1).
  local proj
  if proj="$(_ac_dir_real "$dir")" && proj="$(ai_containers_project_id "$proj")"; then
    printf '%s\n' "--label" "ai-containers.project=$proj"
  else
    printf 'WARNING: this image records no project, so another project whose sandbox.env names its tag can\n' >&2
    printf '         replace it: there is no sha256sum or shasum, or ~/.ai-containers/project-id.key cannot be\n' >&2
    printf '         made or read (if it is there, remove it, and the next build makes a new one).\n' >&2
  fi
  # Only when the assets are an engine tree in a git checkout. A project's
  # .ai-containers/ is a copy with no history, which is exactly the case this
  # exists for: no commit recorded there is the honest answer, not a missing
  # feature (_ac_source_commit).
  local rc=0
  commit="$(_ac_source_commit "$dir")" || rc=$?
  if [[ -n "$commit" ]]; then
    printf '%s\n' "--label" "ai-containers.source-commit=$commit"
  elif (( rc == 2 )); then
    printf 'NOTE: this image records no source commit: a file of the git checkout %s is in could not\n' "$(_ac_term "$dir")" >&2
    printf '      be read within %s s (it may have been swapped for a FIFO).\n' "$_ac_read_secs" >&2
  fi
  return 0
}

# _ac_read_bounded <out-var> <command>...: what <command> prints, trailing CR
# and LF removed as git removes them from a .git file or a commondir, into
# <out-var>. Fails when it prints nothing, and returns 2 when it has not
# finished within _ac_read_secs, killing it. For a
# small file another process can swap for a FIFO between a -f test and the open,
# which then blocks for ever (the launcher's GIT-10, here for build.sh; bugs
# review GIT-26). The command is exec'd in the process substitution, so the kill
# reaches the process blocked in open, not a shell above it.
_ac_read_secs=3
# What timeout(1) does, for perl -e: <seconds> <command>…, with its status, or 124 where it was
# ended. For a system without timeout(1), as a Mac before macOS 27 that has no coreutils of
# Homebrew's: perl is there on each. No blank in it, since callers split it into words.
#   The command has a process group of its own, so that what it has started ends with it. A
# Ctrl-C does not come to that group, so it is handed on; and perl then dies of it itself, or
# bash would take it as dealt with and go on.
# shellcheck disable=SC2016  # perl's variables
_ac_perl_timeout='$t=shift;$p=fork;exit(125)if(!defined($p));if(!$p){setpgrp(0,0);exec{$ARGV[0]}(@ARGV);exit(127)}setpgrp($p,0);$SIG{ALRM}=sub{kill(-9,$p);waitpid($p,0);exit(124)};$SIG{INT}=$SIG{TERM}=$SIG{HUP}=sub{kill(-9,$p);$SIG{$_[0]}=q(DEFAULT);kill($_[0],$$)};alarm($t);waitpid($p,0);exit($?&127?128+($?&127):$?>>8)'
_ac_read_bounded() {
  local -n _arb_out=$1
  local _arb_fd _arb_p _arb_l="" _arb_rc=0
  shift
  _arb_out=""
  exec {_arb_fd}< <(exec "$@" 2>/dev/null) || return 1
  _arb_p=$!
  IFS= read -r -d '' -t "$_ac_read_secs" -u "$_arb_fd" _arb_l || _arb_rc=$?
  exec {_arb_fd}<&-
  if (( _arb_rc > 128 )); then
    kill -KILL "$_arb_p" 2>/dev/null || true
    return 2
  fi
  while [[ "$_arb_l" == *[$'\r\n'] ]]; do _arb_l="${_arb_l%?}"; done
  [[ -n "$_arb_l" ]] || return 1
  _arb_out="$_arb_l"
}

# _ac_dev_ino <path>: device and inode, "<n> <n>", of a link its own: <folder>/. for what one leads to. By the form of what stat says, since GNU's
# takes -f for something else, and says that with status 0.
_ac_dev_ino() {
  local is
  is="$(LC_ALL=C stat -c '%d %i' -- "$1" 2>/dev/null)" || is="$(LC_ALL=C stat -f '%d %i' -- "$1" 2>/dev/null)" || is=""
  [[ "$is" =~ ^[0-9]+\ [0-9]+$ ]] && printf '%s' "$is"
}
# _ac_born <path>: when it was made, "<seconds>.<nanoseconds>", of a link its own; fails where the system
# does not say it that exactly.
_ac_born() {
  local at
  at="$(LC_ALL=C stat -c %.9W -- "$1" 2>/dev/null)" || at="$(LC_ALL=C stat -f %.9FB -- "$1" 2>/dev/null)" || at=""
  [[ "$at" =~ ^[1-9][0-9]*\.[0-9]{9}$ ]] && printf '%s' "$at"
}
# The folder that this file was sourced from, as it was then: see _ac_take.
_ac_script_dir_id="$(_ac_dev_ino "$script_dir/." || true)"
# _ac_dir_real <folder>: its path without links; of that folder as it was then too, since which project it is goes
# by it, and a link there meanwhile would make another one of it.
_ac_script_dir_was="$script_dir" _ac_script_dir_real="$(cd "$script_dir" && pwd -P)" || _ac_script_dir_real=""
_ac_dir_real() {
  if [[ -n "$_ac_script_dir_real" && "$1" == "$_ac_script_dir_was" ]]; then printf '%s\n' "$_ac_script_dir_real"
  else cd "$1" 2>/dev/null && pwd -P; fi
}
# _ac_held_id <folder, absolute, without links>: its device and inode, taken from the folder that has this
# very path. By the path alone it could be the one that a link leads to, which a container has put there
# meanwhile: so it is entered, and from there each name on the way up has to be no link, and that folder.
_ac_held_id() (
  rest="${1%/}"
  [[ "$rest" == /* ]] && cd -P -- "$rest/" 2>/dev/null && id="$(_ac_dev_ino .)" || exit 1
  while [[ -n "$rest" ]]; do
    name="${rest##*/}" rest="${rest%/*}"
    [[ ! -L "../$name" && "../$name" -ef . ]] && cd -P .. 2>/dev/null || exit 1
  done
  [[ . -ef / ]] && printf '%s\n' "$id"
)
# _ac_take <folder> <its device and inode> <to> <file>...: copies scripts of a launcher's folder to where a
# container gets them from. Never by their own path: docker looks at that later, when a link can stand there,
# and Docker Desktop shows what one led to until it is restarted. So whoever can put a folder there would say
# what runs. The folder is entered once, and has to be the one with these numbers; only regular files are
# taken, no links, of at most 1 MiB, whole, and what lies there in the end has to be what was read. For its
# owner too they are read-only; for others as well to read, since docker can run what is root inside as
# another user. Prints what it could not take, and why, and fails.
_ac_take() (
  LC_ALL=C _ac_read_secs=20 text="" n="" rest="" f=""
  not() { printf '%s: %s' "$1" "$2"; exit 1; }
  cd -P -- "$1/" 2>/dev/null || not "$1" "it cannot be entered"
  [[ -n "$2" && "$(_ac_dev_ino .)" == "$2" ]] || not "$1" "it is another folder than at the start, or the system does not say which it is"
  umask 077
  for f in "${@:4}"; do
    [[ "$f" != */* && -f "./$f" && ! -L "./$f" ]] || not "$1/$f" "it has to be a file of its own there, no link"
    _ac_read_bounded text head -c 1048577 -- "./$f" && _ac_read_bounded n wc -c -- "./$f" && read -r n _ <<< "$n" || not "$1/$f" "it is empty, or could not be read in $_ac_read_secs s"
    (( ${#text} <= 1048576 )) || not "$1/$f" "it has more than 1 MiB"
    # What bash has not read: ends of lines at the very end, or what comes after a NUL.
    rest="$(( n - ${#text} ))"
    (( rest >= 0 && rest <= 4096 )) || not "$1/$f" "it has a NUL in it, or was changed meanwhile"
    if (( rest > 0 )); then
      _ac_read_bounded rest od -An -v -tx1 -j "${#text}" -- "./$f" || not "$1/$f" "it could not be read to its end"
      rest="${rest//[$' \t\n']/}"
      while [[ "$rest" == 0a* || "$rest" == 0d* ]]; do rest="${rest:2}"; done
      [[ -z "$rest" ]] || not "$1/$f" "it has a NUL in it"
    fi
    { printf '%s\n' "$text" > "$3/$f" && chmod 444 "$3/$f" && [[ "$(cat -- "$3/$f")" == "$text" ]]; } 2>/dev/null || not "$1/$f" "nothing can be written to $3"
  done
)

# _ac_packed_ref <out-var> <packed-refs> <ref>: <ref>'s object in <packed-refs>,
# read a line at a time, each cut at 4200 bytes as repo-git-reset.sh cuts them,
# from a cat killed at _ac_read_secs. Not awk, which holds a line whole: a
# packed-refs that was one line took gigabytes within the bound, and checking
# its size first left the open after the check to race (reviews of the GIT-26
# fix). Fails when <ref> is not there; returns 2 when the bound was reached.
_ac_packed_ref() {
  local -n _apr_out=$1
  local LC_ALL=C _apr_fd _apr_p _apr_l _apr_rc=0 _apr_end=$(( SECONDS + _ac_read_secs ))
  _apr_out=""
  exec {_apr_fd}< <(exec cat -- "$2" 2>/dev/null) || return 1
  _apr_p=$!
  while (( SECONDS < _apr_end )); do
    _apr_rc=0
    IFS= read -r -n 4200 -t "$(( _apr_end - SECONDS ))" -u "$_apr_fd" _apr_l || _apr_rc=$?
    (( _apr_rc <= 128 )) || break
    if [[ "$_apr_l" == *" "* && "${_apr_l#* }" == "$3" ]]; then _apr_out="${_apr_l%% *}"; break; fi
    (( _apr_rc == 0 )) || break
  done
  exec {_apr_fd}<&-
  if [[ -z "$_apr_out" ]] && (( _apr_rc > 128 || SECONDS >= _apr_end )); then
    kill -KILL "$_apr_p" 2>/dev/null || true
    return 2
  fi
  [[ -n "$_apr_out" ]]
}

# _ac_source_commit <dir>: the commit HEAD names in the git checkout <dir> is
# in, read as files — `<dir>/.git` or the nearest above, a directory or a file
# naming one (a linked worktree, a submodule), its commondir followed, then
# refs/heads/<branch> or packed-refs, as repo-git-reset.sh reads branch tips.
# Never by running git: `git -C <dir> rev-parse HEAD` read the repository's
# config, includes and all, with no bound, so a FIFO an include names hung the
# build, and on a Mac without the Command Line Tools it ran the shim that opens
# their installer (bugs review GIT-26). Only for an engine tree, which holds
# project-init.sh (base-repo only, the mark version_engine goes by too): git
# found a project's .ai-containers/ inside the project's repository, and every
# project image recorded the project's commit as the engine's. Fails with
# nothing to say for no checkout, an unborn branch, a ref that is itself
# symbolic, or the reftable format (whose refs are not files); returns 2 when a
# read was cut off.
_ac_source_commit() {
  local d="$1" gd cdir t ref oid
  [[ -f "$d/project-init.sh" ]] || return 1
  # The directory the -f test above found: physically (-P), as the kernel
  # resolves `link/..`; "$d/" after --, as a bare `-` is cd's previous
  # directory and `-/` an option; and no CDPATH, which takes a relative name
  # elsewhere and prints where.
  d="$(unset CDPATH; cd -P -- "$d/" 2>/dev/null && pwd -P)" || return 1
  # The nearest .git at or above, as git finds it.
  while :; do
    if [[ -d "$d/.git" ]]; then gd="$d/.git"; break; fi
    if [[ -f "$d/.git" ]]; then
      _ac_read_bounded t head -c 4096 -- "$d/.git" || return
      [[ "$t" == "gitdir: "* ]] || return 1
      t="${t#gitdir: }"; [[ "$t" == /* ]] || t="$d/$t"
      gd="$t"; break
    fi
    [[ -n "$d" ]] || return 1
    d="${d%/*}"
  done
  cdir="$gd"
  # An empty commondir, or one holding only line ends, is the git directory
  # itself, as git 2.56 reads it; git 2.34 and 2.43 refuse such a checkout
  # instead (the maintainer's choice: the newer git, 2026-11-30). One that
  # cannot be read is no empty one: git refuses it ("failed to read").
  if [[ -f "$gd/commondir" ]]; then
    [[ -r "$gd/commondir" ]] || return 1
    local _cd_rc=0
    _ac_read_bounded t head -c 4096 -- "$gd/commondir" || _cd_rc=$?
    (( _cd_rc != 2 )) || return 2
    if (( _cd_rc == 0 )); then
      [[ "$t" == /* ]] || t="$gd/$t"
      cdir="$t"
    fi
  fi
  [[ -f "$gd/HEAD" ]] || return 1
  _ac_read_bounded t head -c 4096 -- "$gd/HEAD" || return
  # HEAD and a ref are read as git reads them: trailing whitespace dropped.
  t="${t%"${t##*[![:space:]]}"}"
  if [[ "$t" == ref:* ]]; then
    ref="${t#ref:}"; ref="${ref#"${ref%%[![:space:]]*}"}"
    # A branch, named as git allows: nothing that leads out of refs/heads, and
    # no component starting with a dot (reftable's refs/heads/.invalid).
    [[ "$ref" == refs/heads/?* && "$ref" != *..* && "$ref" != *//* \
       && "$ref" != */ && "$ref" != */.* ]] || return 1
    # The loose ref first, as git reads it, then packed-refs.
    if [[ -f "$cdir/$ref" ]]; then
      _ac_read_bounded oid head -c 4096 -- "$cdir/$ref" || return
      oid="${oid%"${oid##*[![:space:]]}"}"
    elif [[ -f "$cdir/packed-refs" ]]; then
      _ac_packed_ref oid "$cdir/packed-refs" "$ref" || return
    else
      return 1
    fi
  else
    oid="$t"
  fi
  [[ "$oid" =~ ^[0-9a-f]{40}([0-9a-f]{24})?$ ]] || return 1
  printf '%s' "$oid"
}

# A WARNING, never a refusal. Being wrong about this must not stop somebody
# working: the digest can go stale for legitimate reasons (an image built
# elsewhere, a deliberate local edit), and a launcher that refuses to run over a
# provenance mismatch would be turned off within a week.
ai_containers_provenance_warn() {   # <image> <asset-dir>; 2 where that is another folder by now, which is said
  local image="$1" dir="$2" what="" here
  # ONE `docker image inspect`, not one per label: this runs on every launch,
  # and the daemon round-trip is the expensive part.
  local labels
  labels="$(docker image inspect \
      --format '{{index .Config.Labels "ai-containers.payload-digest"}} {{index .Config.Labels "ai-containers.config-digest"}}' \
      "$image" 2>/dev/null || true)"
  local baked_payload="${labels%% *}" baked_config="${labels##* }"
  [[ "$baked_payload" == "<no" || "$baked_payload" == "value>" ]] && baked_payload=""
  [[ "$baked_config"  == "value>" ]] && baked_config=""

  # An image built before this existed carries no label. Silence is right there:
  # it is not evidence of drift, and a warning nobody can act on is noise.
  local detail=""
  local rc=0
  if [[ -n "$baked_payload" ]]; then here="$(ai_containers_payload_digest "$dir")" || rc=$?; fi
  (( rc != 2 )) || return 2
  if [[ -n "$baked_payload" ]] && (( rc == 0 )); then
    if [[ "$here" != "$baked_payload" ]]; then
      what="the files"
      # The digests, not just the claim: they are what lets somebody check this
      # against `docker image inspect` instead of taking its word for it.
      detail="${detail}         files:    built from ${baked_payload:0:12}, these assets are ${here:0:12}"$'\n'
    fi
  fi
  # The config is checked SEPARATELY and named separately, because the two mean
  # different things to the reader: "you synced and did not rebuild" versus "you
  # changed a build-time key and did not rebuild". Both end in ./build.sh, but
  # only one of them is something they just did on purpose.
  rc=0
  if [[ -n "$baked_config" ]]; then here="$(ai_containers_config_digest "$dir")" || rc=$?; fi
  (( rc != 2 )) || return 2
  if [[ -n "$baked_config" ]] && (( rc == 0 )); then
    if [[ "$here" != "$baked_config" ]]; then
      what="${what:+$what and }the build-time settings in sandbox.conf"
      detail="${detail}         settings: built from ${baked_config:0:12}, sandbox.conf now asks for ${here:0:12}"$'\n'
    fi
  fi
  [[ -n "$what" ]] || return 0

  printf 'WARNING: this image was NOT built from %s in %s.\n' "$what" "$dir" >&2
  printf '%s' "$detail" >&2
  printf '         Rebuild before trusting it:  ./build.sh    (or ./runme.sh, which builds first)\n' >&2
  printf '         Right after a sync from the central repo, that is exactly what this means.\n' >&2
  return 0
}

# ── Host binds handed to docker intact ──────────────────────────────────────
# Shared by sandbox.sh's launch and by every other entry point that binds a
# host path into a container (repo.sh's seed containers, extract-discovery.sh,
# the rvm migration, verify-on-host.sh's floor container): docker's `-v` splits
# at every ':', and the CLI rewrites a name that is not UTF-8 (bugs review
# LNCH-22, LNCH-23).

# _bind_mount_arg <flag-var> <value-var> <source> <destination> <mode>: how a
# launch keeps one bind while it looks at all of them (right before docker run
# each becomes what _bind_sure writes). `-v` carries any name docker accepts
# except one with a ':' (its separator) — trailing whitespace, tabs, newlines,
# commas and quotes included; a name with a ':' goes through `--mount` instead,
# whose value docker reads as a CSV record, so each field is quoted and any '"'
# doubled. <mode> is
# `-v`'s option list (ro, rw, or one such as ro,z), or empty, which gives `-v`
# no third field; through `--mount` only ro means anything (readonly), which is
# why _bind_add refuses a mode other than ro or rw for a name with a ':'.
_bind_mount_arg() {
  local s="source=$3" d="destination=$4" o=""
  if [[ "$3$4" != *:* ]]; then
    printf -v "$1" '%s' -v
    printf -v "$2" '%s:%s%s' "$3" "$4" "${5:+:$5}"
  else
    if [[ "$5" == ro ]]; then o=",readonly"; fi
    printf -v "$1" '%s' --mount
    printf -v "$2" 'type=bind,"%s","%s"%s' "${s//\"/\"\"}" "${d//\"/\"\"}" "$o"
  fi
}

# _bind_sure <value-var> <source> <destination> <mode>: the value of the `--mount`
# by which docker is asked, in the end, for each folder and file of this computer.
# With `-v` docker MAKES a source that is missing, as root, an empty folder. A
# container that can write a folder above a repository can put a link to another
# one in its place between the launcher's last look and docker's: docker made
# .git/commondir/ in that one, where git then ran no more. By --mount a missing
# source is an error, also one that goes after docker has looked for it. A mode
# of rw is written out. A folder whose name ends in white space, which docker's
# --mount refuses at the end of a value, goes with /. behind it, which docker
# takes off again; a CR before an LF goes twice, since the CSV reader drops one.
_bind_sure() {
  local LC_ALL=C s="$2" d="$3" o=""
  if [[ -d "$2" ]]; then
    [[ "$s" == *[[:graph:]] ]] || s+=/.
    [[ "$d" == *[[:graph:]] ]] || d+=/.
  fi
  case "$4" in ro) o=",readonly" ;; rw) o=",readonly=false" ;; esac
  s="source=${s//$'\r\n'/$'\r\r\n'}" d="destination=${d//$'\r\n'/$'\r\r\n'}"
  printf -v "$1" 'type=bind,"%s","%s"%s' "${s//\"/\"\"}" "${d//\"/\"\"}" "$o"
}

# _mount_representable <source> <destination>: can _bind_mount_arg hand docker
# this pair so that it arrives byte for byte? Not when a name is not valid UTF-8
# (_utf8_valid): the CLI rewrites it to U+FFFD, the bind then names a path that
# does not exist, and Docker Desktop CREATES that path, root-owned, inside the
# host directory. And not, through `--mount`, a value ending in whitespace
# (docker refuses it — Go's unicode.IsSpace, so NBSP and U+3000 too) or holding
# a CR (its CSV reader folds CRLF to LF).
_mount_representable() {
  local v w
  for v in "$1" "$2"; do
    if ! _utf8_valid "$v"; then return 1; fi
  done
  if [[ "$1$2" != *:* ]]; then return 0; fi
  for v in "$1" "$2"; do
    if [[ "$v" == *$'\r'* || "$v" == *[[:space:]] ]]; then return 1; fi
    for w in $'\xc2\x85' $'\xc2\xa0' $'\xe1\x9a\x80' $'\xe2\x80\x80' $'\xe2\x80\x81' $'\xe2\x80\x82' \
             $'\xe2\x80\x83' $'\xe2\x80\x84' $'\xe2\x80\x85' $'\xe2\x80\x86' $'\xe2\x80\x87' $'\xe2\x80\x88' \
             $'\xe2\x80\x89' $'\xe2\x80\x8a' $'\xe2\x80\xa8' $'\xe2\x80\xa9' $'\xe2\x80\xaf' $'\xe2\x81\x9f' \
             $'\xe3\x80\x80'; do
      if [[ "$v" == *"$w" ]]; then return 1; fi
    done
  done
  return 0
}

# _utf8_valid <string>: is it UTF-8 as RFC 3629 — and Go, whose JSON encoding of
# the request is what rewrites anything else — defines it? No overlongs, no
# surrogates, nothing above U+10FFFF. Not iconv: glibc's accepts both F4 90 80 80
# (above U+10FFFF) and five-byte forms, which Go rejects. Bytes are read as
# decimal numbers, so neither the locale nor the awk in use can change the answer.
_utf8_valid() {
  # ASCII is valid UTF-8, decided in bash: the pipeline below costs two processes,
  # and the launcher asks this of every launcher it counts (review of batch 9).
  local LC_ALL=C
  [[ "$1" != *[$'\x80'-$'\xff']* ]] && return 0
  printf '%s' "$1" | od -An -v -tu1 | awk '
    { for (i = 1; i <= NF; i++) b[n++] = $i + 0 }
    END {
      i = 0
      while (i < n) {
        c = b[i]
        if (c < 128) { i++; continue }
        if (c >= 194 && c <= 223)                              { k = 1; lo = 128; hi = 191 }
        else if (c == 224)                                     { k = 2; lo = 160; hi = 191 }
        else if (c >= 225 && c <= 236 || c == 238 || c == 239) { k = 2; lo = 128; hi = 191 }
        else if (c == 237)                                     { k = 2; lo = 128; hi = 159 }
        else if (c == 240)                                     { k = 3; lo = 144; hi = 191 }
        else if (c >= 241 && c <= 243)                         { k = 3; lo = 128; hi = 191 }
        else if (c == 244)                                     { k = 3; lo = 128; hi = 143 }
        else exit 1
        if (i + k >= n) exit 1
        if (b[i + 1] < lo || b[i + 1] > hi) exit 1
        for (j = 2; j <= k; j++) if (b[i + j] < 128 || b[i + j] > 191) exit 1
        i += k + 1
      }
      exit 0
    }'
}

# docker_bind <array> <source> <destination> <mode> <what>: append one host bind
# to <array>, as _bind_sure writes it. One that cannot be handed to
# docker intact (_mount_representable) is not appended: an ERROR names <what>
# and the name, and it returns 1, for the caller to stop (bugs review LNCH-23).
# <mode> is ro, rw or empty.
docker_bind() {
  local mv
  # shellcheck disable=SC2178  # nameref: shellcheck does not model `local -n`
  local -n _db_arr=$1
  # --mount, as _bind_sure writes it, carries ro and rw alone: an option list
  # would be dropped there, and the bind left writable.
  case "$4" in ''|ro|rw) ;; *) printf 'ERROR: docker_bind: mode %q is not ro, rw or empty.\n' "$4" >&2; return 1 ;; esac
  if ! _mount_representable "$2" "$3"; then
    printf 'ERROR: %s %q cannot be bound into the container: docker would not be handed\n' "$5" "$2" >&2
    printf '       that name intact (it is not valid UTF-8, or holds a ":" and ends in\n' >&2
    printf '       whitespace or holds a carriage return). Rename it.\n' >&2
    return 1
  fi
  # A folder of such a name goes with /. behind it; for a file there is nothing of the kind.
  if [[ ! -d "$2" && ( "$2" == *[[:space:]] || "$3" == *[[:space:]] ) ]]; then
    printf 'ERROR: %s %q cannot be bound into the container: docker takes no file whose name\n' "$5" "$2" >&2
    printf '       ends in whitespace. Rename it.\n' >&2
    return 1
  fi
  _bind_sure mv "$2" "$3" "$4"
  _db_arr+=(--mount "$mv")
}
