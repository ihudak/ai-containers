#!/usr/bin/env bash
# Migration 002: collapse the early per-version openjdk booleans
#   openjdk-21=ON / openjdk-25=OFF / ...
# into a single comma-list key
#   openjdk=<versions that were ON, in file order>
#
# Idempotent (no-op if no legacy openjdk-<N>= key exists). Key-only: comment
# lines and every other key pass through untouched. Receives the target
# sandbox.conf path as $1.
set -euo pipefail
file="$1"

# Precondition: at least one legacy per-version key present.
grep -qE '^openjdk-[0-9]+=' "$file" 2>/dev/null || exit 0

# Collect versions whose legacy key was ON, in file order.
versions=()
while IFS= read -r line; do
  key="${line%%=*}"                                  # openjdk-21
  # The inline comment cut, then every space, tab and CR (a CRLF file), as
  # sandbox-common.sh's get_versions() reads a value: `${val// /}` left the tab
  # before `# LTS` and a CRLF line's CR, and dropped that JDK (bugs review PRJ-26).
  val="${line#*=}"; val="${val%%#*}"; val="${val//[[:space:]]/}"
  ver="${key#openjdk-}"                              # 21
  [[ "$val" == "ON" ]] && versions+=("$ver")
done < <(grep -E '^openjdk-[0-9]+=' "$file")

merged=""
if (( ${#versions[@]} > 0 )); then
  IFS=,; merged="${versions[*]}"; unset IFS
fi

# Rewrite: drop every legacy key line; emit the single openjdk= key where the
# FIRST legacy key was (so it keeps its section position).
# The mktemp guard is not decoration. The write-back below is
# `cat "$tmp" > "$file"`, and the shell TRUNCATES the redirect target before it
# runs cat — so an empty $tmp does not fail harmlessly, it empties the very file
# the migration was rewriting. Every migration carries `set -euo pipefail`, which
# already aborts at the assignment, but that safety belongs to a shell option
# these files do not set at the point it matters and cannot see from here.
tmp="$(mktemp)" || { printf 'ERROR: mktemp failed — refusing to rewrite %s\n' "$file" >&2; exit 1; }
inserted=0
while IFS= read -r line || [[ -n "$line" ]]; do
  if [[ "$line" =~ ^openjdk-[0-9]+= ]]; then
    if (( inserted == 0 )); then
      # The legacy keys named majors, and SDKMAN needs full patch versions, so
      # build.sh refuses openjdk=21 by itself. The value is kept (a loud refusal
      # beats a JDK silently dropped) and what to complete is said, here and on the
      # console (bugs review PRJ-8).
      if [[ -n "$merged" ]]; then
        printf '# migrated from openjdk-<N>=ON: set full versions, as sdk list java has them, e.g. openjdk=25.0.5.1+2\n' >> "$tmp"
        printf 'NOTE: %s: migrated to openjdk=%s; set full versions (as sdk list java has them, e.g. 25.0.5.1+2) before the next build.\n' "$file" "$merged" >&2
      fi
      printf 'openjdk=%s\n' "$merged" >> "$tmp"
      inserted=1
    fi
    continue
  fi
  printf '%s\n' "$line" >> "$tmp"
done < "$file"
cat "$tmp" > "$file"
rm -f "$tmp"
