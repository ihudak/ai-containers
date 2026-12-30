#!/usr/bin/env bash
# bump-sandbox-version.sh — author a SEMANTIC sandbox.conf schema change.
#
# Use ONLY for a rename / split / removal / in-place-meaning change. Adding a
# plain new key (e.g. `newtool=OFF`) needs NEITHER this script NOR a bump —
# sync-to-projects.sh backfills it automatically.
#
# In one step it (1) scaffolds the next migrations/<NNN>-<slug>.sh idempotent
# key-only hook and (2) bumps the '# schema-version:' marker in sandbox.conf.
#
# Usage: ./bump-sandbox-version.sh <slug>      (e.g. graalvm-split)
set -euo pipefail
unset CDPATH  # a relative cd follows it and prints the directory (bugs review GIT-17, GIT-20)
# shellcheck source=bash-floor.sh
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/bash-floor.sh"
script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
conf="${script_dir}/sandbox.conf"
migrations_dir="${script_dir}/migrations"

slug="${1:-}"
if [[ -z "$slug" ]]; then
  echo "Usage: $0 <slug>   (e.g. graalvm-split)" >&2
  exit 2
fi
[[ "$slug" == [a-z0-9]* && "$slug" != *[!a-z0-9-]* ]] || {
  echo "ERROR: slug must be lowercase letters, digits, and dashes; start alphanumeric." >&2
  exit 2
}
[[ -f "$conf" ]] || { echo "ERROR: sandbox.conf not found at $conf" >&2; exit 1; }

cur="$(grep -E '^# schema-version:[[:space:]]*[0-9]+' "$conf" 2>/dev/null | head -1 \
        | sed -E 's/^# schema-version:[[:space:]]*([0-9]+).*/\1/' || true)"
# Base 10: a marker written `08` or `010` is a number with a leading zero,
# which bash arithmetic reads as octal (bugs review PRJ-29).
cur=$(( 10#${cur:-0} ))
next=$(( cur + 1 ))
printf -v nnn '%03d' "$next"

# Refuse while a hook is numbered past the marker: one whose bump did not
# finish, or one written by hand. A sync runs every hook numbered past a
# project's marker and then moves the marker to this one, so such a hook runs
# at every sync, and a second hook of the number this run would write runs
# beside it. Checked before the slug, whose message advised a new slug and so
# made that second hook (bugs review PRJ-27).
past=() top=0
for f in "$migrations_dir"/[0-9][0-9][0-9]-*.sh; do
  [[ -e "$f" ]] || continue
  n="${f##*/}"; n=$(( 10#${n%%-*} ))
  if (( n >= next )); then past+=("migrations/${f##*/}"); (( n > top )) && top=$n; fi
done
if (( ${#past[@]} > 0 )); then
  printf 'ERROR: sandbox.conf is at schema-version %s, but migrations/ holds a hook numbered past it: %s.\n' "$cur" "${past[*]}" >&2
  printf '       Each is a hook whose bump did not finish, or one written by hand. Remove it and run this again;\n' >&2
  printf '       or, if it is a finished hook of yours, set "# schema-version: %s" in sandbox.conf by hand.\n' "$top" >&2
  exit 1
fi

hook="${migrations_dir}/${nnn}-${slug}.sh"
# Refuse to create a duplicate migration with the same slug, even at a different version.
# Use [0-9][0-9][0-9]- to anchor the match, preventing false positives like foo-bar vs bar.
if [[ -e "$hook" ]] || [[ -n "$(find "$migrations_dir" -maxdepth 1 -name "[0-9][0-9][0-9]-${slug}.sh" 2>/dev/null)" ]]; then
  echo "ERROR: a migration with slug '$slug' already exists — pick a different slug." >&2
  exit 1
fi

# From here on a failure removes the hook again, so a bump that fails leaves
# no hook behind its marker; `bumped` is set as soon as the marker is written,
# before anything else can fail (bugs review PRJ-27). The one exception is a
# write of sandbox.conf that fails part way, as on a full disk: the file is
# then neither the old one nor the new one, and the new text in $tmp is the
# only whole copy, so it is kept, the hook with it, and what to do is printed.
mkdir -p "$migrations_dir"
tmp="" bumped=0 writing=0
_bump_undo() {
  [[ $bumped == 1 ]] && return 0
  if [[ $writing == 1 ]]; then
    printf 'ERROR: writing %s failed part way. Its new text is in %s, and the hook %s is kept.\n' "$conf" "$tmp" "$hook" >&2
    printf '       cp %q %q finishes the bump. To undo it instead, run the same cp, set the\n' "$tmp" "$conf" >&2
    printf '       "# schema-version:" line back to %s and remove the hook (git checkout would lose edits not committed).\n' "$cur" >&2
    return 0
  fi
  rm -f -- "$hook"
  [[ -z $tmp ]] || rm -f -- "$tmp"
}
trap _bump_undo EXIT
{
printf '#!/usr/bin/env bash\n# Migration %s: <describe the semantic change — rename / split / removal>.\n' "$nnn"
cat <<'SKEL'
#
# Rules (see docs/multiple-projects.md "sandbox.conf schema versioning"):
#   - Idempotent: check your own precondition and `exit 0` if already applied.
#   - Exit non-zero on any failure: the sync moves the project's marker past a
#     hook that exits 0 and never runs it again.
#   - Touch ONLY key=value lines, never comment text.
#   - The target project's sandbox.conf path arrives as $1.
set -euo pipefail
file="$1"

# Precondition guard — no-op if this migration was already applied. Example:
#   grep -qE '^oldkey=' "$file" 2>/dev/null || exit 0

# TODO: implement the key-only translation via a temp file, e.g.:
#   tmp="$(mktemp)" || { printf 'ERROR: mktemp failed — refusing to rewrite %s\n' "$file" >&2; exit 1; }
#   while IFS= read -r line || [[ -n "$line" ]]; do
#     if [[ "$line" =~ ^oldkey= ]]; then
#       printf 'newkey=%s\n' "${line#*=}" >> "$tmp"; continue
#     fi
#     printf '%s\n' "$line" >> "$tmp"
#   done < "$file"
#   cat "$tmp" > "$file"
#   rm -f "$tmp"
SKEL
} > "$hook"
chmod +x "$hook"

# Bump the marker (update in place, or append if somehow missing).
if grep -qE '^# schema-version:' "$conf"; then
  # With its place: without, a Mac's mktemp goes past TMPDIR (TST-78).
  tmp="$(mktemp "${TMPDIR:-/tmp}/bump-sandbox-version.XXXXXX")" || { printf 'ERROR: mktemp failed — refusing to rewrite %s. The `cat > "$conf"` below truncates its target before it reads anything, so an empty $tmp would empty the file.\n' "$conf" >&2; exit 1; }
  sed -E "s/^# schema-version:.*/# schema-version: ${next}/" "$conf" > "$tmp"
  # Opened first for appending, which changes nothing: a sandbox.conf that
  # cannot be written at all fails here, whole, and the hook is removed.
  : >> "$conf"
  writing=1
  cat "$tmp" > "$conf"
  bumped=1
  rm -f "$tmp"
else
  printf '# schema-version: %s\n' "$next" >> "$conf"
  bumped=1
fi

printf 'Scaffolded %s and bumped sandbox.conf to schema-version %s.\n' "$hook" "$next"
printf 'Now implement the key-only translation in the hook, then commit both files.\n'
