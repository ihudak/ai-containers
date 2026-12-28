#!/usr/bin/env bash
# check-sandbox-version.sh — CI gate against a SILENT semantic sandbox.conf change.
#
#   ./check-sandbox-version.sh --check
#
# Compares the working-tree sandbox.conf key SET against a base ref's
# (default HEAD; override with BASE_REF). If a key was removed or renamed WITHOUT
# both a schema-version bump and a matching migrations/<NNN>-*.sh hook, it fails.
# Ordinary key ADDITIONS pass silently. Expected to fire ~twice in the whole
# history of the file — near-zero day-to-day friction.
set -euo pipefail
unset CDPATH  # a relative cd follows it and prints the directory (bugs review GIT-17, GIT-20)
# shellcheck source=bash-floor.sh
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/bash-floor.sh"
script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
conf="${script_dir}/sandbox.conf"
migrations_dir="${script_dir}/migrations"
base_ref="${BASE_REF:-HEAD}"

case "${1:-}" in
  --check) : ;;
  -h|--help) grep '^#' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
  *) echo "Usage: $0 --check" >&2; exit 2 ;;
esac

# Read key names (text before the first '=') from stdin, sorted-unique.
# `|| true` guards the zero-match case (e.g. a conf with no key=value lines)
# from tripping `set -e`/`pipefail` before the result is even assigned.
_keys() { LC_ALL=C grep -E '^[A-Za-z0-9_-]+=' | LC_ALL=C sed -E 's/^([A-Za-z0-9_-]+)=.*/\1/' | sort -u || true; }
# Read the schema-version integer from stdin (empty → caller defaults to 0).
_ver()  { grep -E '^# schema-version:[[:space:]]*[0-9]+' | head -1 \
            | sed -E 's/^# schema-version:[[:space:]]*([0-9]+).*/\1/' || true; }

cur_keys="$(_keys < "$conf")"
cur_ver="$(_ver < "$conf")"; cur_ver=$(( 10#${cur_ver:-0} ))  # base 10: `08` is no octal number (bugs review PRJ-29)

# Git must be usable at all before "no sandbox.conf at base_ref" can be told
# apart from "git could not check". `git show <ref>:<path>` fails identically
# either way (nonzero exit, no output), and this is a CI GATE — silently
# treating "git is broken" the same as "nothing to compare" would let a real
# key removal through unflagged. Checked with a call that does not depend on
# base_ref at all, so a genuinely absent/first-commit ref (the case the next
# check below exists for) is never misclassified as a git failure.
if ! own_git -C "$script_dir" rev-parse --git-dir >/dev/null 2>&1; then
  echo "ERROR: git is unusable against ${script_dir} (ownership mismatch, unreadable, or not a repository) — nothing was verified." >&2
  exit 1
fi

# Previous committed sandbox.conf. If the base ref has none (first commit), skip.
if ! prev_conf="$(own_git -C "$script_dir" show "${base_ref}:sandbox.conf" 2>/dev/null)"; then
  # own_git fetches nothing, so in a partial clone the file, or the list of files that names it,
  # can be missing here alone. Nothing to compare is only where the commit is here and has none,
  # or is not here at all.
  if own_git -C "$script_dir" rev-parse --verify -q "${base_ref}^{commit}" >/dev/null 2>&1 \
     && { ! listed="$(own_git -C "$script_dir" ls-tree --full-tree --name-only "$base_ref" -- sandbox.conf 2>/dev/null)" || [[ -n "$listed" ]]; }; then
    echo "ERROR: sandbox.conf at ${base_ref} is not in this clone — nothing was verified. Run this in a full clone." >&2
    exit 1
  fi
  echo "check-sandbox-version: no sandbox.conf at ${base_ref} — nothing to compare."
  exit 0
fi
prev_keys="$(printf '%s\n' "$prev_conf" | _keys)"
prev_ver="$(printf '%s\n' "$prev_conf" | _ver)"; prev_ver=$(( 10#${prev_ver:-0} ))

# Keys present in the base ref but gone now (removed or renamed away).
removed="$(comm -23 <(printf '%s\n' "$prev_keys") <(printf '%s\n' "$cur_keys") || true)"

if [[ -z "$removed" ]]; then
  echo "check-sandbox-version: OK (no key removed/renamed; additions are always allowed)."
  exit 0
fi

# A key disappeared → require BOTH a schema-version bump AND a matching hook.
if (( cur_ver <= prev_ver )); then
  echo "ERROR: sandbox.conf key(s) removed/renamed but schema-version was not bumped:" >&2
  printf '  %s\n' $removed >&2
  echo "       Author the change with ./bump-sandbox-version.sh <slug>, implement the hook, and bump." >&2
  exit 1
fi

printf -v nnn '%03d' "$cur_ver"
if ! ls "${migrations_dir}/${nnn}-"*.sh >/dev/null 2>&1; then
  echo "ERROR: schema-version bumped to ${cur_ver} but no migrations/${nnn}-*.sh hook exists to cover:" >&2
  printf '  %s\n' $removed >&2
  exit 1
fi

echo "check-sandbox-version: OK (removed/renamed key(s) covered by schema-version ${cur_ver} + hook)."
