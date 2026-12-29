#!/usr/bin/env bash
# migrate-runme.sh — non-interactively migrate old-style, fat project launchers
# (a runme.sh with export VAR=value lines baked in) to the current split:
# sandbox.env (portable) / sandbox.local.env (this machine) + a thin runme.sh.
#
# Exists because project-init.sh is interactive-only (read -r -p prompts), which
# makes re-running it across many already-configured projects, just to pick up a
# format change, expensive: you'd have to open each old runme.sh, copy its values
# by hand, and retype them into the wizard. This script parses those values
# straight out of the old runme.sh instead, and reuses project-init.sh's own
# emit_launcher() (sourced, not invoked — it returns early when sourced, see its
# own BASH_SOURCE guard) so the thin runme.sh it writes never drifts from what the
# wizard would produce.
#
# Usage:
#   ./migrate-runme.sh [--dry-run] [--projects-conf <path>] [<project-path> ...]
#
# With no positional paths, reads project paths from --projects-conf (default:
# this repo's own projects.conf). Pass --projects-conf to run it a second time
# against another repo's registry (e.g. a personal fork with its own
# project-init.sh/projects.conf) — emit_launcher()'s output doesn't depend on
# which repo a target project came from.
#
# A project is skipped (idempotent) if its runme.sh already matches the thin
# template. Before writing, existing sandbox.env / sandbox.local.env / runme.sh
# are copied to *.pre-migrate — the per-project .ai-containers/ tree is
# gitignored in its own repo, so these backups are the only safety net.
set -euo pipefail
unset CDPATH  # a relative cd follows it and prints the directory (bugs review GIT-17, GIT-20)
# shellcheck source=bash-floor.sh
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/bash-floor.sh"

own_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

# Sourcing (not executing) project-init.sh pulls in its helpers — emit_launcher,
# valid_group_name — and its own `script_dir`/`projects_conf` globals, without
# running the interactive wizard: project-init.sh returns early when sourced via
# a BASH_SOURCE guard. That guard and emit_launcher() are BOTH real now; this
# comment previously described both as existing when neither did, and every run
# of this script died at the source line with no output at all.
# shellcheck disable=SC1091
source "${own_dir}/project-init.sh"
default_projects_conf="$projects_conf"

dry_run=0
projects_conf_arg=""
paths=()

while [[ $# -gt 0 ]]; do
  case "$1" in
    --dry-run) dry_run=1; shift ;;
    --projects-conf) projects_conf_arg="${2:-}"; shift 2 ;;
    --projects-conf=*) projects_conf_arg="${1#*=}"; shift ;;
    -h|--help)
      printf 'Usage: %s [--dry-run] [--projects-conf <path>] [<project-path> ...]\n' "$(basename "$0")"
      exit 0 ;;
    -*) printf 'ERROR: unknown argument: %s\n' "$1" >&2; exit 1 ;;
    *) paths+=("$1"); shift ;;
  esac
done

target_conf="${projects_conf_arg:-$default_projects_conf}"

if [[ ${#paths[@]} -eq 0 ]]; then
  [[ -f "$target_conf" ]] || { printf 'ERROR: no projects.conf at %s and no paths given\n' "$target_conf" >&2; exit 1; }
  while LC_ALL=C IFS= read -r line; do
    [[ -z "$line" || "$line" == \#* ]] && continue
    paths+=("$line")
  done < "$target_conf"
fi

count_migrated=0
count_skipped=0

# Extract every `export VAR=value` line from an old runme.sh into the global
# associative array `vals`. A bare `export GITHUB_TOKEN` (no `=`, from the
# gh-token bootstrap block every generation of runme.sh carries) never matches.
parse_exports() {
  local LC_ALL=C file="$1" line key val             # =~ matches no half letter elsewhere
  vals=()
  while IFS= read -r line; do
    [[ "$line" =~ ^export\ ([A-Za-z_][A-Za-z0-9_]*)=(.*)$ ]] || continue
    key="${BASH_REMATCH[1]}"
    val="${BASH_REMATCH[2]}"
    if [[ "$val" =~ ^\"(.*)\"$ ]]; then
      val="${BASH_REMATCH[1]}"
    elif [[ "$val" =~ ^\'(.*)\'$ ]]; then
      val="${BASH_REMATCH[1]}"
    else
      # Unquoted value: bash treats a whitespace-preceded '#' as a comment
      # start, not part of the value (e.g. "export FOO=bar # note").
      val="${val%% #*}"
    fi
    [[ -z "$val" ]] && continue
    vals["$key"]="$val"
  done < "$file"
}

# Extract the active (uncommented) ./build.sh and ./sandbox.sh invocation from
# an old runme.sh into the globals `build_nocache`, `mode`, `workdir`. A
# commented-out alternative (e.g. "#./sandbox.sh restricted @app") is ignored —
# regex anchors on '.' at line start, which a leading '#' never satisfies.
parse_invocation() {
  local LC_ALL=C file="$1" line
  build_nocache=0
  mode=""
  workdir=""
  while IFS= read -r line; do
    if [[ "$line" =~ ^\./build\.sh(\ +--no-cache)?\ *$ ]]; then
      [[ -n "${BASH_REMATCH[1]:-}" ]] && build_nocache=1
    elif [[ "$line" =~ ^\./sandbox\.sh(\ +([^\ ]+))?(\ +([^\ ]+))?\ *$ ]]; then
      mode="${BASH_REMATCH[2]:-}"
      workdir="${BASH_REMATCH[4]:-}"
    fi
  done < "$file"
}

# _mig_backup_name VAR FILE — VAR = a free backup name for FILE, or the ERROR
# and status 1. The name is project-files.sh: `proj_backup_name()`'s (PRJ-20).
_mig_backup_name() {
  proj_backup_name "$1" "$2.pre-migrate" && return 0
  printf 'ERROR: no free backup name for %s (%s.pre-migrate.<time>.99 is taken); remove old backups and re-run.\n' \
    "$2" "$(basename "$2")" >&2
  return 1
}

process_project() {
  local project_path="$1"
  local dest="${project_path}/.ai-containers"
  local old_runme="${dest}/runme.sh"

  # Nothing in a project is read or written by path, or through a link the
  # agent planted (bugs review PRJ-11): the old launcher and sandbox.env are
  # read once into a private copy, every write goes through project-files.sh.
  proj_dest_ok "$dest" || return 1
  if [[ -L "$old_runme" ]]; then
    printf '  SKIP  %s — runme.sh is a link; not read\n' "$project_path"
    ((++count_skipped))
    return 0
  fi
  if [[ ! -f "$old_runme" ]]; then
    printf '  SKIP  %s — no .ai-containers/runme.sh\n' "$project_path"
    ((++count_skipped))
    return 0
  fi
  local mtmp runme_perms env_perms="" local_perms=""
  mtmp="$(mktemp -d)" && [[ -n "$mtmp" ]] || { printf 'ERROR: cannot make a temporary directory\n' >&2; return 1; }
  if ! _proj_read "$old_runme" "$mtmp/runme.sh" 16777216; then
    rm -rf "$mtmp"
    printf '  SKIP  %s — runme.sh could not be read as a regular file\n' "$project_path"
    ((++count_skipped))
    return 0
  fi
  runme_perms="$_proj_perms"
  if grep -q 'Thin wrapper generated by' "$mtmp/runme.sh"; then
    rm -rf "$mtmp"
    printf '  SKIP  %s — runme.sh already thin\n' "$project_path"
    ((++count_skipped))
    return 0
  fi

  printf '\n=== %s ===\n' "$project_path"

  : > "$mtmp/sandbox.env"
  if [[ -f "${dest}/sandbox.env" && ! -L "${dest}/sandbox.env" ]]; then
    # A regular file that cannot be read is not replaced with no backup: that
    # project stops here, as a re-init does (only a link or non-file is replaced).
    if ! _proj_read "${dest}/sandbox.env" "$mtmp/sandbox.env" 16777216; then
      rm -rf "$mtmp"
      printf 'ERROR: cannot read %s/sandbox.env to back it up; fix its permissions and re-run.\n' "$dest" >&2
      return 1
    fi
    env_perms="$_proj_perms"
  fi

  local -A vals
  local build_nocache mode workdir
  parse_exports "$mtmp/runme.sh"
  parse_invocation "$mtmp/runme.sh"

  local project_name image_name group_name container_cpus container_memory
  local container_memory_reservation container_memory_swap preview_ports
  local group_init extra_mounts repos

  project_name="$(basename "$project_path")"

  image_name="${vals[IMAGE_NAME]:-}"
  if [[ -z "$image_name" ]]; then
    image_name="$(grep -m1 '^IMAGE_NAME=' "$mtmp/sandbox.env" 2>/dev/null | cut -d= -f2-)"
  fi
  # The wizard's default, in the form docker accepts (project-init.sh).
  [[ -n "$image_name" ]] || image_name="$(default_image_name "$project_name")"

  group_name="${vals[AI_CONTAINER_GROUP]:-default}"
  # The host group, which mounted the real $HOME dot-directories, is gone: the
  # project moves to the default group, which can start as a copy of them.
  if [[ "$group_name" == host ]]; then
    printf '  NOTE: the old launcher used AI_CONTAINER_GROUP=host, which is no longer supported;\n'
    printf '        this project moves to the default group. For a group that starts as a copy of\n'
    printf '        your $HOME'\''s credentials, set in sandbox.local.env a NEW group name with\n'
    printf '        AI_CONTAINER_GROUP_INIT=from:host (it applies only when the group is first made).\n'
    group_name=default
  fi
  if ! valid_group_name "$group_name"; then
    printf '  WARN: parsed AI_CONTAINER_GROUP=%s looks invalid — check sandbox.env after migration.\n' "$group_name"
  fi

  container_cpus="${vals[CONTAINER_CPUS]:-4.0}"
  container_memory="${vals[CONTAINER_MEMORY]:-8g}"
  container_memory_reservation="${vals[CONTAINER_MEMORY_RESERVATION]:-4g}"
  container_memory_swap="${vals[CONTAINER_MEMORY_SWAP]:-$container_memory}"
  preview_ports="${vals[PREVIEW_PORTS]:-}"

  group_init="${vals[AI_CONTAINER_GROUP_INIT]:-}"
  extra_mounts="${vals[EXTRA_MOUNTS]:-}"
  repos="${vals[REPOS]:-}"

  if [[ -z "$mode" ]]; then
    printf '  WARN: no active ./sandbox.sh call found — defaulting SANDBOX_MODE=open, SANDBOX_WORKDIR=%s. Verify after migration.\n' "$workdir"
    mode="open"
  fi

  printf '  IMAGE_NAME=%s  AI_CONTAINER_GROUP=%s\n' "$image_name" "$group_name"
  printf '  CPUS=%s  MEMORY=%s  RESERVATION=%s  SWAP=%s\n' "$container_cpus" "$container_memory" "$container_memory_reservation" "$container_memory_swap"
  printf '  SANDBOX_MODE=%s  SANDBOX_WORKDIR=%s  PREVIEW_PORTS=%s\n' "$mode" "$workdir" "$preview_ports"
  printf '  EXTRA_MOUNTS=%s\n  REPOS=%s\n  AI_CONTAINER_GROUP_INIT=%s\n' "$extra_mounts" "$repos" "$group_init"
  if (( build_nocache )); then
    printf '  NOTE: old runme.sh had --no-cache active on ./build.sh — not persisted (one-off flag, not launcher state). Run it manually once more if you still need a fresh pull: ./build.sh --no-cache\n'
  fi

  if (( dry_run )); then
    printf '  [dry-run] would write sandbox.env, sandbox.local.env (if applicable), and a thin runme.sh.\n'
    rm -rf "$mtmp"
    ((++count_migrated))
    return 0
  fi

  # Held open from here: every write below is refused once the path no longer
  # names this directory (project-files.sh: `proj_dest_pin()`).
  proj_dest_pin "$dest" || { rm -rf "$mtmp"; printf 'ERROR: cannot hold %s open\n' "$dest" >&2; return 1; }
  # Each file is backed up from the copy read of it, so a backup is what was
  # read, and each keeps its mode, as does its replacement. sandbox.local.env,
  # never parsed, is read here: once, like the others, so one that appears
  # meanwhile is not met half way through (PRJ-24). Every name is chosen before
  # the first backup is written, so a refusal changes nothing (PRJ-20).
  local f="${dest}/sandbox.local.env" bk_env="" bk_runme="" bk_local="" local_read=""
  if [[ ! -L "$f" && -f "$f" ]]; then
    _proj_read "$f" "$mtmp/sandbox.local.env" 16777216 || {
      rm -rf "$mtmp"; proj_dest_unpin
      printf 'ERROR: cannot read %s to back it up; fix its permissions and re-run.\n' "$f" >&2
      return 1
    }
    local_perms="$_proj_perms" local_read=1
  fi
  if { [[ -n "$env_perms" ]] && ! _mig_backup_name bk_env "${dest}/sandbox.env"; } \
     || ! _mig_backup_name bk_runme "$old_runme" \
     || { [[ -n "$local_read" ]] && ! _mig_backup_name bk_local "$f"; }; then
    rm -rf "$mtmp"; proj_dest_unpin; return 1
  fi
  if [[ -n "$env_perms" ]]; then
    _proj_write "$mtmp/sandbox.env" "$bk_env" "$env_perms" || { rm -rf "$mtmp"; proj_dest_unpin; printf 'ERROR: could not back up %s/sandbox.env\n' "$dest" >&2; return 1; }
  elif [[ -e "${dest}/sandbox.env" || -L "${dest}/sandbox.env" ]]; then
    printf '  NOTE: %s/sandbox.env is a link or not a regular file; it is not backed up, and is replaced\n' "$dest"
  fi
  _proj_write "$mtmp/runme.sh" "$bk_runme" "$runme_perms" || { rm -rf "$mtmp"; proj_dest_unpin; printf 'ERROR: could not back up %s\n' "$old_runme" >&2; return 1; }
  # Same no-clobber rule as project-init.sh's .pre-init backup: a second
  # migration of the same project must not overwrite the first backup, which
  # is the only copy of the original. A link is not followed: it is named, and
  # replaced by what is written below.
  if [[ -n "$local_read" ]]; then
    _proj_write "$mtmp/sandbox.local.env" "$bk_local" "$local_perms" || { rm -rf "$mtmp"; proj_dest_unpin; printf 'ERROR: could not back up %s\n' "$f" >&2; return 1; }
  elif [[ -L "$f" ]]; then
    printf '  NOTE: %s is a link; it is not backed up, and is replaced\n' "$f"
  fi

  {
    printf '# sandbox.env — PORTABLE launcher config for %s'"'"'s AI sandbox.\n' "$project_name"
    printf 'IMAGE_NAME=%s\n' "$image_name"
    printf 'AI_CONTAINER_GROUP=%s\n' "$group_name"
    printf 'CONTAINER_CPUS=%s\n' "$container_cpus"
    printf 'CONTAINER_MEMORY=%s\n' "$container_memory"
    printf 'CONTAINER_MEMORY_RESERVATION=%s\n' "$container_memory_reservation"
    printf 'CONTAINER_MEMORY_SWAP=%s\n' "$container_memory_swap"
    printf 'SANDBOX_MODE=%s\n' "$mode"
    # Only the project itself is portable; any other working dir (@repo, a
    # subdirectory, a host path) is this machine's and goes to sandbox.local.env.
    printf 'SANDBOX_WORKDIR=..\n'
    [[ -n "$preview_ports" ]] && printf 'PREVIEW_PORTS="%s"\n' "$preview_ports"
    cat <<'EOF'
# Machine-specific settings belong in sandbox.local.env (gitignored), NOT here:
#   EXTRA_MOUNTS="/abs/path /another:ro"   # host bind mounts (Linux-native; absolute paths)
#   REPOS="app:rw lib:ro"                  # named-volume repos (./repo.sh add; macOS perf)
#   SANDBOX_WORKDIR=@app                   # named-volume working dir (macOS)
EOF
  } > "$mtmp/new.env"
  _proj_write "$mtmp/new.env" "${dest}/sandbox.env" "${env_perms:-$(_perms_new)}" \
    || { rm -rf "$mtmp"; proj_dest_unpin; printf 'ERROR: could not write %s/sandbox.env\n' "$dest" >&2; return 1; }

  if [[ -n "$extra_mounts" || -n "$group_init" || -n "$repos" || "$workdir" != .. ]]; then
    {
      cat <<'EOF'
# sandbox.local.env — THIS MACHINE's launcher config (gitignored, not shared).
# Overrides sandbox.env (loaded at higher precedence). Machine/platform-specific:
# absolute bind paths, named-volume repos, the group bootstrap, workdir/resource overrides.
EOF
      [[ "$workdir" != .. ]] && printf 'SANDBOX_WORKDIR=%s\n' "$workdir"
      [[ -n "$group_init"   ]] && printf 'AI_CONTAINER_GROUP_INIT=%s\n' "$group_init"
      [[ -n "$extra_mounts" ]] && printf 'EXTRA_MOUNTS="%s"\n' "$extra_mounts"
      [[ -n "$repos"        ]] && printf 'REPOS="%s"\n' "$repos"
    } > "$mtmp/new.local.env"
    _proj_write "$mtmp/new.local.env" "${dest}/sandbox.local.env" "${local_perms:-$(_perms_new)}" \
      || { rm -rf "$mtmp"; proj_dest_unpin; printf 'ERROR: could not write %s/sandbox.local.env\n' "$dest" >&2; return 1; }
  else
    rm -f "${dest}/sandbox.local.env"
  fi

  # emit_launcher <dest-path> <project-name>. This previously passed a single
  # argument to a function that did not exist at all — see the header note.
  proj_emit_launcher "${dest}/runme.sh" "$project_name" \
    || { rm -rf "$mtmp"; proj_dest_unpin; printf 'ERROR: could not write %s/runme.sh\n' "$dest" >&2; return 1; }
  rm -rf "$mtmp"
  proj_dest_unpin

  printf '  Wrote sandbox.env, %s, and a thin runme.sh (old files backed up as *.pre-migrate).\n' \
    "$([[ -f "${dest}/sandbox.local.env" ]] && echo sandbox.local.env || echo '(no sandbox.local.env needed)')"
  ((++count_migrated))
}

# A project that could not be migrated is counted, and the run exits 1: it
# printed its ERROR and then exited 0 (PRJ-23), as multiline-env.sh does not.
count_failed=0
for p in "${paths[@]}"; do
  if ! process_project "$p"; then
    ((++count_failed))
    printf '  ERROR processing %s — see message above.\n' "$p" >&2
  fi
done

printf '\nDone. Migrated: %d  Skipped: %d  Failed: %d\n' "$count_migrated" "$count_skipped" "$count_failed"
if (( dry_run )); then
  printf '(dry-run: nothing was written)\n'
fi
(( count_failed == 0 ))
