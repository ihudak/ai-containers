#!/usr/bin/env bash
# sync-to-projects.sh — push shared ai-containers files to all registered projects.
#
# Usage:
#   ./sync-to-projects.sh          # sync all projects in projects.conf
#   ./sync-to-projects.sh <path>   # sync a single project (not required to be registered)
#
# What is synced (shared infrastructure):
#   Dockerfile, Dockerfile.seed, .dockerignore, *.sh scripts,
#   allowlist-*.d/ component fragments and base.txt (custom.txt is never touched).
#
# What is NOT synced (project-specific):
#   sandbox.conf, sandbox.env, allowlist-*.d/custom.txt, projects.conf
#   (sandbox.env is created/backfilled if missing, but never overwritten.)
#   runme.sh is regenerated only while it is a launcher project-init.sh wrote,
#   unedited (launcher-templates/, reconcile_launcher()); an edited one is kept.
#
# It writes INTO a project's .ai-containers, and never puts another folder in its place: a
# container that runs has that folder mounted read-only, and the mount would go with the old
# one, so that the agent could write what your machine runs next. By the way rsync and the
# renames here work, the mount holds (measured on Linux and on a Mac).
#
# sandbox.conf reconcile:
#   A project's sandbox.conf is reconciled against this repo's on every sync:
#   pending migrations/ hooks run, any new upstream keys are appended (a key the
#   project already set is never touched), and the '# schema-version:' marker is
#   ensured. See docs/multiple-projects.md "sandbox.conf schema versioning".
set -euo pipefail
unset CDPATH  # a relative cd follows it and prints the directory (bugs review GIT-17, GIT-20)
# shellcheck source=bash-floor.sh
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/bash-floor.sh"
# shellcheck source=host-preflight.sh
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/host-preflight.sh"
# shellcheck source=project-files.sh
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/project-files.sh"

script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
projects_conf="${script_dir}/projects.conf"

# shellcheck source=shared-files.sh
source "${script_dir}/shared-files.sh"
# shellcheck source=version.sh
# Sourced HERE and not from sandbox-common.sh: several test fixtures copy a
# hand-picked set of engine files into an isolated tree, and a new hard
# dependency in sandbox-common.sh breaks every one of them. Only the entry
# points that call version_record() need it — the same reason six entry points
# source bash-floor.sh directly.
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/version.sh"

# ── Helpers ────────────────────────────────────────────────────────────────────

# Backfill sandbox.env (persisted IMAGE_NAME) for projects initialised before
# sandbox.env existed. Never overwrites an existing file. The image name is read
# from the project's generated launcher (export IMAGE_NAME=...).
backfill_sandbox_env() {
  local dest="$1" tmpd f val
  # A dangling link there is replaced by the file (_proj_write renames), never written through.
  [[ -f "${dest}/sandbox.env" ]] && return 0

  local img=""
  # Find a launcher's literal IMAGE_NAME. We scan all *.sh (launcher names are
  # not always "<name>-container.sh") and keep the first `export IMAGE_NAME=`
  # whose value is a literal — skipping templates like the `${project_name}-...`
  # line in a copied project-init.sh. Only regular files, each read through
  # _proj_read: a FIFO among them hung the sync, and a link was read through.
  # Named, as a write that fails is: it returned 0 and said nothing (PRJ-25).
  tmpd="$(mktemp -d)" && [[ -n "$tmpd" ]] || { printf '  NOTE: cannot make a temporary directory; %s/sandbox.env is not backfilled.\n' "$dest"; return 0; }
  for f in "$dest"/*.sh; do
    [[ -f "$f" && ! -L "$f" ]] || continue
    _proj_read "$f" "$tmpd/sh" 8388608 || continue
    while IFS= read -r val; do
      [[ -z "$val" || "$val" == *'$'* ]] && continue
      img="$val"; break
    done < <(grep -hE '^[[:space:]]*export[[:space:]]+IMAGE_NAME=' "$tmpd/sh" 2>/dev/null \
              | sed -E 's/^[^=]*=//; s/^["'\'']//; s/["'\'']$//')
    [[ -n "$img" ]] && break
  done

  if [[ -z "$img" ]]; then
    rm -rf "$tmpd"
    printf '  WARN  could not determine IMAGE_NAME — sandbox.env not written.\n'
    printf '        Create %s/sandbox.env manually with: IMAGE_NAME=<your-image>\n' "$dest"
    return 0
  fi

  cat > "$tmpd/env" <<EOF
# sandbox.env — persisted environment for this project's AI sandbox.
# Read by sandbox-common.sh so build.sh / sandbox.sh / repo.sh agree on the image
# name (hence the repo-volume names) even when run outside the launcher. An
# exported IMAGE_NAME (e.g. from the generated launcher) takes precedence.
# Not overwritten by sync-to-projects.sh.
IMAGE_NAME=${img}
EOF
  if _proj_write "$tmpd/env" "${dest}/sandbox.env" "$(_perms_new)"; then
    printf '  Wrote sandbox.env (IMAGE_NAME=%s).\n' "$img"
  else
    printf '  NOTE: could not write %s/sandbox.env (IMAGE_NAME=%s).\n' "$dest" "$img"
  fi
  rm -rf "$tmpd"
}

# Echo the schema-version integer recorded in a sandbox.conf ($1); 0 if absent.
conf_schema_version() {
  local f="$1" v
  v="$(grep -E '^# schema-version:[[:space:]]*[0-9]+' "$f" 2>/dev/null | head -1 \
        | sed -E 's/^# schema-version:[[:space:]]*([0-9]+).*/\1/')"
  # Base 10: reconcile compares it in arithmetic, where `08` is a bad octal
  # number and the failed test skipped every pending hook (bugs review PRJ-29).
  printf '%s' "$(( 10#${v:-0} ))"
}

# Ensure FILE ($1) carries '# schema-version: N' ($2): update in place if the
# marker exists, else append it. Unconditional — called every reconcile.
conf_set_version() {
  local f="$1" n="$2"
  if grep -qE '^# schema-version:' "$f" 2>/dev/null; then
    local tmp; tmp="$(mktemp)" && [[ -n "$tmp" ]] || { printf 'ERROR: mktemp failed — refusing to rewrite %s. The `cat > "$f"` below truncates its target before it reads anything, so an empty $tmp would empty the file.\n' "$f" >&2; return 1; }
    sed -E "s/^# schema-version:.*/# schema-version: ${n}/" "$f" > "$tmp"
    cat "$tmp" > "$f"
    rm -f "$tmp"
  else
    printf '# schema-version: %s\n' "$n" >> "$f"
  fi
}

# Print the comment block directly above KEY ($2) in FILE ($1), so an appended
# key tells the project what it does: the run of '#' lines ending at the key,
# starting at a '# ──' section header if the run reaches one, without the bare
# '#' separators that open a block. Prints nothing for a key with no comment.
conf_key_comment() {
  awk -v k="$2" '
    /^#/ { if ($0 ~ /^# ──/) n = 0; buf[++n] = $0; next }
    index($0, k "=") == 1 {
      i = 1
      if (n && buf[1] ~ /^# ──/) { print buf[1]; i = 2 }
      while (i <= n && buf[i] == "#") i++
      for (; i <= n; i++) print buf[i]
      exit
    }
    { n = 0 }
  ' "$1"
}

# Reconcile a project's sandbox.conf ($2) against central ($1) using the hooks in
# MIGRATIONS_DIR ($3):
#   1. run every NNN-*.sh whose NNN > the project's recorded version, ascending;
#   2. additively append any central key the project lacks, with its comment
#      block (conf_key_comment), under one dated banner
#      (a key the project already has is NEVER touched, whatever its value);
#   3. unconditionally ensure the project's marker matches central's version.
reconcile_sandbox_conf() {
  local central="$1" project="$2" migrations_dir="$3"
  local central_version project_version
  central_version="$(conf_schema_version "$central")"
  project_version="$(conf_schema_version "$project")"

  # 1. Pending migration hooks, ascending numeric order.
  if [[ -d "$migrations_dir" ]]; then
    local hook nnn
    for hook in "$migrations_dir"/[0-9][0-9][0-9]-*.sh; do
      [[ -e "$hook" ]] || continue          # no hooks → glob stays literal
      nnn="$(basename "$hook")"; nnn="${nnn%%-*}"
      # 10#$nnn forces base-10 (leading zeros must not be read as octal).
      if (( 10#$nnn > project_version )); then
        bash "$hook" "$project"
      fi
    done
  fi

  # 2. Additive backfill of central keys the project lacks.
  local added=() key
  while IFS= read -r key; do
    [[ -z "$key" ]] && continue
    # A commented-out key is the project's choice, not a missing key: sandbox.conf
    # says commenting a component out turns it off, and appending the upstream
    # default turned it back on (bugs review PRJ-2/DOC-1). `#key=` and `# key=`
    # only, so an indented example in a comment (`#   openjdk=21.0.11`) hides nothing.
    grep -qE "^(# ?)?${key}=" "$project" 2>/dev/null || added+=("$key")
  done < <(LC_ALL=C grep -E '^[A-Za-z0-9_-]+=' "$central" | LC_ALL=C sed -E 's/^([A-Za-z0-9_-]+)=.*/\1/')

  if (( ${#added[@]} > 0 )); then
    {
      printf '\n# New options synced from upstream (%s)\n' "$(date +%Y-%m-%d)"
      local block first=1
      for key in "${added[@]}"; do
        block="$(conf_key_comment "$central" "$key")"
        if [[ -n "$block" ]]; then
          (( first )) || printf '\n'
          printf '%s\n' "$block"
        fi
        first=0
        printf '%s=%s\n' "$key" "$(grep -E "^${key}=" "$central" | head -1 | cut -d= -f2-)"
      done
    } >> "$project"
    printf '  Reconciled sandbox.conf: appended %d new key(s): %s\n' \
      "${#added[@]}" "${added[*]}"
  fi

  # 3. Ensure the marker, unconditionally (backfills pre-marker/v0 files).
  conf_set_version "$project" "$central_version"
}

# sync_error MESSAGE — report a write that failed and carry on: one project an
# agent can write (a directory planted where a shared file goes) must not stop
# the projects after it from being synced. The run exits 1 at the end.
_sync_errors=0
sync_error() {
  printf 'ERROR: %s\n' "$1" >&2
  _sync_errors=$((_sync_errors + 1))
  # In sync_one's subshell, also counted where the run can read it.
  [[ -z "${_sync_err_file:-}" ]] || printf 'x\n' >> "$_sync_err_file"
}

# sync_sandbox_conf DEST — reconcile DEST/sandbox.conf through a private copy:
# read through _proj_read, reconciled (and its hooks run) there, renamed back in
# with its own mode if anything changed. A link or non-file is named and left.
sync_sandbox_conf() {
  local f="$1/sandbox.conf" tmpd perms
  [[ -e "$f" || -L "$f" ]] || return 0
  # That project's ERROR, not the end of the run: under set -e a return 1 here
  # ended the sync at the first project with a sandbox.conf (PRJ-22).
  tmpd="$(mktemp -d)" && [[ -n "$tmpd" ]] || { sync_error "cannot make a temporary directory; $f is not reconciled"; return 0; }
  if ! _proj_read "$f" "$tmpd/sandbox.conf" 4194304; then
    rm -rf "$tmpd"; _proj_note_skip "$f" "it is not reconciled"; return 0
  fi
  perms="$_proj_perms"
  cp "$tmpd/sandbox.conf" "$tmpd/orig"
  reconcile_sandbox_conf "${script_dir}/sandbox.conf" "$tmpd/sandbox.conf" "${script_dir}/migrations"
  if ! cmp -s "$tmpd/orig" "$tmpd/sandbox.conf"; then
    _proj_write "$tmpd/sandbox.conf" "$f" "$perms" || sync_error "could not write $f"
  fi
  rm -rf "$tmpd"
}


# Repoint a launcher's stale ./runme.sh self-call to ./sandbox.sh (idempotent, safe: only
# rewrites in place, never deletes or renames anything). An earlier revision of this
# function also auto-deleted any runme.sh lacking an `export IMAGE_NAME=` marker,
# treating that as proof of a stale pre-migration "engine" file — but the CURRENT thin
# runme.sh (see the launcher heredoc in project-init.sh) never carries that marker
# either; only the now-retired "fat launcher" era did. That discriminator could no
# longer tell "current, correct" apart from "genuinely stale" and was silently deleting
# every project's real launcher on the very next sync. Removed rather than patched — the
# migration window it served has long closed.
#
# Comment lines are left alone: until GAP-6 this rewrote every `./runme.sh`,
# so the template's own "SANDBOX_MODE=restricted ./runme.sh" hint became
# "./sandbox.sh". Read and written as above, never through a link.
migrate_launcher_naming() {
  local f="$1/runme.sh" tmpd
  [[ -f "$f" && ! -L "$f" ]] || return 0
  tmpd="$(mktemp -d)" && [[ -n "$tmpd" ]] || { printf '  NOTE: cannot make a temporary directory; runme.sh is not checked for a ./runme.sh self-call.\n'; return 0; }
  if _proj_read "$f" "$tmpd/orig"; then
    sed '/^[[:space:]]*#/!s#\./runme\.sh#./sandbox.sh#g' "$tmpd/orig" > "$tmpd/new" \
      && ! cmp -s "$tmpd/orig" "$tmpd/new" \
      && { _proj_write "$tmpd/new" "$f" "$_proj_perms" \
           || printf '  NOTE: could not repoint the ./runme.sh self-call in runme.sh.\n'; }
  fi
  rm -rf "$tmpd"
  return 0
}

# A thin runme.sh generated before GIT-20 cd's to its own directory with the
# user's CDPATH still set: run as `bash .ai-containers/runme.sh`, a CDPATH
# holding another project's `.ai-containers` sends it there, and it builds and
# starts THAT project, with no error. Insert the unset just before that cd —
# idempotent, and only in a launcher that has the cd line. Read and written as
# above: it once wrote a predictable runme.sh.tmp, which could be a planted link.
backfill_launcher_cdpath() {
  local f="$1/runme.sh" tmpd
  local cdline='cd "$(dirname "${BASH_SOURCE[0]}")"'
  [[ -f "$f" && ! -L "$f" ]] || return 0
  tmpd="$(mktemp -d)" && [[ -n "$tmpd" ]] || { printf '  NOTE: cannot make a temporary directory; runme.sh is not checked for `unset CDPATH`.\n'; return 0; }
  if _proj_read "$f" "$tmpd/orig" && grep -qF "$cdline" "$tmpd/orig" \
     && ! grep -q '^unset CDPATH' "$tmpd/orig"; then
    if awk -v cdline="$cdline" '
      !done && index($0, cdline) == 1 {
        print "# A CDPATH from your shell would send this cd to another project'"'"'s launcher."
        print "unset CDPATH"
        done = 1
      }
      { print }
    ' "$tmpd/orig" > "$tmpd/new" && _proj_write "$tmpd/new" "$f" "$_proj_perms"; then
      printf '  Added `unset CDPATH` to runme.sh (bugs review GIT-20).\n'
    else
      printf '  NOTE: could not add `unset CDPATH` to runme.sh; it is left as it was.\n'
    fi
  fi
  rm -rf "$tmpd"
  return 0
}

# reconcile_launcher DEST — bring DEST/runme.sh up to the launcher template
# project-init.sh writes now, if it is one it wrote before and nobody edited it
# (GAP-6). launcher-templates/<n>.tmpl holds every thin launcher there has been,
# the project name written @@PROJECT_NAME@@; the highest n is the current one.
# A launcher is recognised with its line 2 name put back to the placeholder,
# compared byte for byte, both sides first put through what earlier syncs did
# in place (_launcher_old_sync), so one those rewrote counts as unedited.
# Returns 0 when there is nothing more to do (no runme.sh, already current,
# regenerated) and 1 when the launcher is kept as it is, after saying why: the
# caller then runs the legacy in-place repairs on it, as before.
_launcher_old_sync() {  # stdin → stdout
  # shellcheck disable=SC2016  # the cd line is matched as text
  sed 's#\./runme\.sh#./sandbox.sh#g' | awk -v cdline='cd "$(dirname "${BASH_SOURCE[0]}")"' '
    /^unset CDPATH/ { seen = 1 }
    { lines[++n] = $0 }
    END {
      for (i = 1; i <= n; i++) {
        if (!seen && !done && index(lines[i], cdline) == 1) {
          print "# A CDPATH from your shell would send this cd to another project'"'"'s launcher."
          print "unset CDPATH"; done = 1
        }
        print lines[i]
      }
    }'
}

reconcile_launcher() {
  local dest="$1" f="$1/runme.sh" tpl_dir="${script_dir}/launcher-templates"
  local ph='@@PROJECT_NAME@@' pre='# runme.sh — launch the AI sandbox for ' suf='. Thin wrapper generated by'
  local line2 name n=0 i match="" tmpd rc
  [[ -e "$f" || -L "$f" ]] || return 0
  while [[ -f "${tpl_dir}/$((n + 1)).tmpl" ]]; do n=$((n + 1)); done
  (( n > 0 )) || { printf '  NOTE: no launcher-templates/ beside this script; runme.sh is not checked.\n'; return 1; }
  if [[ -L "$f" || ! -f "$f" ]]; then
    printf '  NOTE: runme.sh is a link or not a regular file, so it is not regenerated: %s\n' "$f"
    return 1
  fi
  tmpd="$(mktemp -d)" && [[ -n "$tmpd" ]] || { printf '  NOTE: cannot make a temporary directory; runme.sh is not checked.\n'; return 1; }
  _proj_read "$f" "$tmpd/orig"; rc=$?
  if (( rc == 1 )); then
    rm -rf "$tmpd"
    printf '  NOTE: runme.sh could not be read as a regular file, so it is not regenerated: %s\n' "$f"
    return 1
  fi
  # An agent can write this file: a huge one is not read, and is no launcher of ours.
  if (( rc == 2 )); then rm -rf "$tmpd"; _launcher_edited_note "$f" "$tpl_dir/$n.tmpl"; return 1; fi
  if grep -qE '^[[:space:]]*export[[:space:]]+IMAGE_NAME=' "$tmpd/orig"; then
    rm -rf "$tmpd"
    printf '  NOTE: runme.sh exports IMAGE_NAME, so it is a launcher from before the thin one\n'
    printf '        (./migrate-runme.sh %q replaces it) or an edited one; it is left as it is.\n' "$(dirname "$dest")"
    return 1
  fi
  line2="$(sed -n 2p "$tmpd/orig")" || line2=""
  if [[ "$line2" != "$pre"*"$suf" ]]; then
    rm -rf "$tmpd"; _launcher_edited_note "$f" "$tpl_dir/$n.tmpl"; return 1
  fi
  name="${line2#"$pre"}"; name="${name%"$suf"}"
  # The launcher with its name put back to the placeholder: line 1, line 2, the rest.
  if ! { head -n 1 "$tmpd/orig" && printf '%s%s%s\n' "$pre" "$ph" "$suf" && tail -n +3 "$tmpd/orig"; } > "$tmpd/canon"; then
    rm -rf "$tmpd"; _launcher_edited_note "$f" "$tpl_dir/$n.tmpl"; return 1
  fi
  if cmp -s "$tmpd/canon" "$tpl_dir/$n.tmpl"; then rm -rf "$tmpd"; return 0; fi
  for (( i = n - 1; i >= 1; i-- )); do
    cmp -s "$tmpd/canon" "$tpl_dir/$i.tmpl" && { match="$i"; break; }
  done
  # Then as earlier syncs left it. Two templates can end up the same this way
  # (2 with GIT-20's backfill is 3), so the number reported is the newer one.
  if [[ -z "$match" ]] && _launcher_old_sync < "$tmpd/canon" > "$tmpd/canon.old"; then
    for (( i = n; i >= 1; i-- )); do
      _launcher_old_sync < "$tpl_dir/$i.tmpl" > "$tmpd/tpl.old" || continue
      cmp -s "$tmpd/canon.old" "$tmpd/tpl.old" && { match="$i"; break; }
    done
  fi
  if [[ -z "$match" ]]; then rm -rf "$tmpd"; _launcher_edited_note "$f" "$tpl_dir/$n.tmpl"; return 1; fi
  # Built in the private directory (emit_launcher's own chmod +x lands there),
  # then written with the launcher's own mode.
  # shellcheck disable=SC1091  # project-init.sh sits beside this script
  if ( source "${script_dir}/project-init.sh" && emit_launcher "$tmpd/new" "$name" ) \
     && _proj_write "$tmpd/new" "$f" "$_proj_perms"; then
    rm -rf "$tmpd"
    if [[ "$match" == "$n" ]]; then
      printf '  Rewrote runme.sh as launcher template %s: it differed only in what earlier syncs\n' "$n"
      printf '        change (`unset CDPATH`, `./runme.sh` in comments, the final newline) (GAP-6).\n'
    else
      printf '  Regenerated runme.sh: launcher template %s → launcher template %s (GAP-6).\n' "$match" "$n"
    fi
    return 0
  fi
  rm -rf "$tmpd"
  printf '  NOTE: could not regenerate runme.sh (launcher template %s); it is left as it was.\n' "$match"
  return 1
}

_launcher_edited_note() {  # $1=runme.sh  $2=current template
  printf '  NOTE: runme.sh is not a launcher project-init.sh generated, or it was edited, so it is\n'
  printf '        left as it is. To see what the current one would change: diff %q %q\n' "$1" "$2"
  printf '        (the name on its line 2 is written @@PROJECT_NAME@@ there).\n'
}

# The host group is gone, and project-init.sh wrote it into sandbox.local.env:
# every launch of such a project is refused, so name the file (review of batch 11).
# The files are read by this engine's own load_env_defaults, in the launcher's order
# (sandbox.local.env first, the first file that sets the key decides), so a line
# the loader ignores or does not keep is never named (LNCH-20). Its functions are
# lifted out rather than the file sourced: sourcing loads the env files beside it.
warn_host_group() {
  local f mode val
  for f in "$1/sandbox.local.env" "$1/sandbox.env"; do
    [[ -f "$f" ]] || continue
    mode=portable; [[ "$f" == */sandbox.local.env ]] && mode=local
    val="$(env -u AI_CONTAINER_GROUP bash -c '
      eval "$(LC_ALL=C sed -n "/^[A-Za-z_][A-Za-z0-9_]*() *{/,/^}/p" "$1")"
      # A working check, not a name check: a helper the loader calls that was not
      # lifted out is "command not found" with stderr discarded, and the key would
      # read as unset. So the loader must first read a probe back (review of d6dd1e8).
      probe="$(mktemp)" || { printf "<error>"; exit 0; }
      printf "AI_CONTAINER_GROUP=probe\n" > "$probe"
      got="$( load_env_defaults "$probe" portable 2>/dev/null; printf "%s" "${AI_CONTAINER_GROUP-}" )"
      rm -f "$probe"
      [[ "$got" == probe ]] || { printf "<error>"; exit 0; }
      load_env_defaults "$2" "$3" 2>/dev/null
      printf "%s" "${AI_CONTAINER_GROUP-<unset>}"
    ' _ "${script_dir}/sandbox-common.sh" "$f" "$mode")" || val='<unset>'
    [[ "$val" == '<unset>' ]] && continue
    if [[ "$val" == '<error>' ]]; then
      printf '  NOTE: could not check AI_CONTAINER_GROUP in %s: this engine'\''s loader did not load.\n' "$f"
      break
    fi
    if [[ "$val" == host ]]; then
      printf '  WARNING: %s sets AI_CONTAINER_GROUP=host, which is no longer supported:\n' "$f"
      printf '           every launch is refused until that line names a group (AI_CONTAINER_GROUP=mine);\n'
      printf '           for a new group made as a copy of your $HOME'\''s credentials, also set\n'
      printf '           AI_CONTAINER_GROUP_INIT=from:host in sandbox.local.env.\n'
    fi
    break
  done
}

# sync_engine_files ENGINE-DIR OUTVAR — into OUTVAR, relative to .ai-containers/,
# each file a sync copies from ENGINE-DIR, and the two it keeps that a clone also
# needs: sandbox.conf, without which there is no build, and the .gitignore that
# keeps sandbox.local.env out. Not sandbox.env or runme.sh, which a project may
# keep to itself, and not custom.txt, which is never copied.
sync_engine_files() {
  local -n _sef_out=$2
  local _sef_f
  _sef_out=("${AI_CONTAINERS_SHARED_FILES[@]}" engine-version .gitignore sandbox.conf)
  for _sef_f in "$1"/{allowlist-domains.d,allowlist-proxy-domains.d,allowlist-cidrs.d,tools.d,services.d}/*; do
    if [[ -f "$_sef_f" && "${_sef_f##*/}" != custom.txt ]]; then _sef_out+=("${_sef_f#"$1/"}"); fi
  done
}

sync_project() {
  local project_path="$1"
  local dest="${project_path}/.ai-containers"
  local errors_before="$_sync_errors"

  if [[ ! -d "$project_path" ]]; then
    printf '  SKIP  %s — directory not found\n' "$project_path"
    return
  fi

  # A link there would carry every write below somewhere else (PRJ-11).
  if [[ -L "$dest" ]]; then
    sync_error "$dest is a link; not synced. Replace it with a directory."
    return 0
  fi
  if [[ ! -d "$dest" ]]; then
    printf '  SKIP  %s — .ai-containers not found (run project-init.sh first)\n' "$project_path"
    return
  fi

  printf 'Syncing → %s\n' "$dest"
  # Held open for this project: every _proj_write is refused once the path no
  # longer names this directory (project-files.sh: `proj_dest_pin()`).
  if ! proj_dest_pin "$dest"; then
    sync_error "cannot hold $dest open; not synced"
    return 0
  fi

  # Allowlist fragment directories (exclude custom.txt)
  # Each directory named WITHOUT a trailing slash on either side: rsync then
  # updates dest/<dir> itself, and replaces a link there with a real directory
  # instead of writing through it (with `dir/ → dest/dir/` it followed the
  # link; PRJ-10). rsync also replaces a link among the files, never follows it.
  # A failure (something planted rsync cannot replace) is that project's ERROR.
  rsync -a --exclude='custom.txt' "${script_dir}/allowlist-domains.d"       "${dest}" || sync_error "could not sync ${dest}/allowlist-domains.d"
  rsync -a --exclude='custom.txt' "${script_dir}/allowlist-proxy-domains.d" "${dest}" || sync_error "could not sync ${dest}/allowlist-proxy-domains.d"
  rsync -a --exclude='custom.txt' "${script_dir}/allowlist-cidrs.d"         "${dest}" || sync_error "could not sync ${dest}/allowlist-cidrs.d"
  rsync -a "${script_dir}/tools.d" "${dest}"    || sync_error "could not sync ${dest}/tools.d"
  rsync -a "${script_dir}/services.d" "${dest}" || sync_error "could not sync ${dest}/services.d"

  # Bring an unedited runme.sh to the current template (GAP-6); a launcher that
  # is not one gets the legacy in-place repairs it always got.
  if ! reconcile_launcher "$dest"; then
    migrate_launcher_naming "$dest"
    backfill_launcher_cdpath "$dest"
  fi

  # Shared scripts and build files — the list lives in shared-files.sh, the
  # single definition project-init.sh also sources (see there).
  # Written by rename with the engine copy's mode, never `cp` onto the old name,
  # which wrote through a link there (PRJ-10).
  for f in "${AI_CONTAINERS_SHARED_FILES[@]}"; do
    if [[ -f "${script_dir}/${f}" ]]; then
      _proj_write "${script_dir}/${f}" "${dest}/${f}" "$(_perms_of "${script_dir}/${f}")" \
        || sync_error "could not write ${dest}/${f}"
    fi
  done

  # Refresh the recorded engine version — a sync makes the copy a copy of THIS
  # tree, so the number it reports must move with it (see version_record()).
  # Recorded privately, then renamed in.
  proj_version_record "${script_dir}" "${dest}"

  # README documents central-repo orchestration (project-init/sync) that doesn't
  # exist in a child working copy. Children are leaves: runtime files only.
  [[ -f "${dest}/README.md" ]] && rm -f "${dest}/README.md"

  # sandbox.conf reconcile — migrate + additively backfill, never clobber a key
  # the project already set. Marker is ensured unconditionally (see spec §1, §3).
  # Reconciled on a private copy, which the hooks get, and renamed in (PRJ-10).
  sync_sandbox_conf "$dest"

  # sandbox.env — never overwritten; backfilled from the launcher if missing.
  backfill_sandbox_env "$dest"
  warn_host_group "$dest"

  # Keep sandbox.local.env (this machine's absolute paths) and the generated allowlists
  # out of git, including for a project that deliberately tracks .ai-containers/.
  ensure_inner_gitignore "$dest"

  # Keep the project's .ai-containers/ working copy out of the project's repo.
  ensure_ai_containers_ignored "$project_path"

  # And where the project keeps it in its repo, name what a clone would lack (GAP-39).
  local -a engine_files
  sync_engine_files "$script_dir" engine_files
  proj_untracked_note "$project_path" "${engine_files[@]}"

  proj_dest_unpin
  if (( _sync_errors > errors_before )); then printf '  INCOMPLETE (see ERROR above)\n'; else printf '  OK\n'; fi
}

# Allow tests to source this file for its reconcile helpers without running a sync.
# BY BEHAVIOUR, NOT BY STRING — see project-init.sh's guard and build.sh's (#218).
(return 0 2>/dev/null) && return 0

# ── Main ───────────────────────────────────────────────────────────────────────

# sync_one PATH — sync_project in a subshell of its own, with set -e on: a
# command that fails there (a hook's exit 1, a mktemp or a write on a full disk)
# ends that project's sync, not the run, and is that project's error (PRJ-22).
# It ended the run, and the projects after it were never synced. What the
# subshell counts reaches this shell through a file of the run's.
sync_one() {
  local rc n
  : > "$sync_tmp/errors"
  set +e
  ( set -e; _sync_err_file="$sync_tmp/errors"; sync_project "$1" )
  rc=$?
  set -e
  n="$(wc -l < "$sync_tmp/errors" | tr -d ' ')"
  _sync_errors=$(( _sync_errors + n ))
  if (( rc != 0 )); then
    sync_error "the sync of $1 stopped at a command that failed (status $rc); run it again once that is fixed"
    printf '  INCOMPLETE (see ERROR above)\n'
  fi
}

# sync_project's very first action is an rsync call, and this script runs under
# set -euo pipefail — so a missing rsync previously killed the sync silently
# after only printing "Syncing → ...", copying nothing at all (not even the
# files before that first call), with no hint at what went wrong. Git for
# Windows' bundled bash does not ship rsync, so this is the common case on
# Windows: run this script from WSL instead (rsync is preinstalled on most
# distros), or install rsync for your shell.
if ! command -v rsync >/dev/null 2>&1; then
  printf 'ERROR: rsync is required by this script but was not found on PATH.\n' >&2
  printf '       Git for Windows'"'"'s bash does not ship rsync by default — run this\n' >&2
  printf '       script from WSL instead, or install rsync for your shell.\n' >&2
  exit 1
fi
host_checkout_preflight "$script_dir" || exit 1

# One private directory for every temporary file of the run, made before any
# project and exported as TMPDIR, so the hooks, the sourced helpers and version.sh
# use it too. With no TMPDIR to be had, the run ended at the first project with a
# sandbox.conf, the rest never synced and nothing said so (PRJ-22). Made here, past
# the sourcing guard, so a test that sources this file gets neither it nor the trap.
sync_tmp="$(mktemp -d)" && [[ -n "$sync_tmp" ]] || { printf 'ERROR: cannot make a temporary directory; no project was synced.\n' >&2; exit 1; }
sync_tmp_owner="$BASHPID"
trap '[[ "$BASHPID" == "$sync_tmp_owner" ]] && rm -rf "$sync_tmp"' EXIT
export TMPDIR="$sync_tmp"

if [[ $# -ge 1 ]]; then
  # Single project passed on the command line
  project_path="$(cd "$1" 2>/dev/null && pwd)" || {
    printf 'ERROR: path does not exist: %s\n' "$1" >&2
    exit 1
  }
  sync_one "$project_path"
  (( _sync_errors == 0 )) || exit 1
  exit 0
fi

# Sync all registered projects
if [[ ! -f "$projects_conf" ]]; then
  printf 'ERROR: projects.conf not found. Run project-init.sh to register a project,\n' >&2
  printf '       or copy projects.conf.example to projects.conf and edit it.\n' >&2
  exit 1
fi

count=0
while LC_ALL=C IFS= read -r line || [[ -n "$line" ]]; do
  # Skip blank lines and comments
  [[ -z "$line" || "$line" == \#* ]] && continue
  sync_one "$line"
  (( count++ )) || true
done < "$projects_conf"

if [[ $count -eq 0 ]]; then
  printf 'No projects registered in projects.conf.\n'
  printf 'Run ./project-init.sh <project-path> to register one.\n'
fi

if (( _sync_errors > 0 )); then
  printf '%d error(s); see the ERROR lines above.\n' "$_sync_errors" >&2
  exit 1
fi
