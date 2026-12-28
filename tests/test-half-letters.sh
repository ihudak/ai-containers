#!/usr/bin/env bash
# tests/test-half-letters.sh: names that end in half a letter.
#
# Names are bytes. The é of a Latin-1 disk is \xe9, in UTF-8 the first byte of a letter of
# three. `read` of bash 5.1 and 5.2 then reads on for the rest, in a UTF-8 language, and takes
# the end of the record with it: the next one is lost without a word. So each `read` that
# takes a list of names does it in the C language. And =~ matches no text with such a byte in
# it where a dot or a [^…] has to pass it, on any bash.
#
# Here: that no script has a list of names, by NUL, read in the user's language; and the
# functions that have no test of their own for it. The launcher's, the copies' and
# project-init.sh's cases are in their own tests.
set -uo pipefail
REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
ENGINE="$REPO_DIR"; [[ -f "$ENGINE/sandbox.sh" ]] || ENGINE="$REPO_DIR/base"
# shellcheck source=portability.sh
source "$REPO_DIR/tests/portability.sh"
fails=0
pass() { printf 'PASS: %s\n' "$1"; }
fail() { printf 'FAIL: %s\n' "$1"; fails=$((fails + 1)); }
TMP="$(mktemp -d)" || { printf 'SCAFFOLD-FAILED: mktemp -d\n'; exit 1; }; TMP_OWNER="$BASHPID"
trap '[[ "$BASHPID" == "$TMP_OWNER" ]] && rm -rf "${TMP:?}"' EXIT

# reads <script>: each `read` by NUL in the user's language, with its line. Not where the script
# or the function around it is in the C language altogether.
reads() {
  LC_ALL=C grep -q '^export LC_ALL=C$' "$1" || LC_ALL=C awk '
    /^[A-Za-z_][A-Za-z0-9_]*\(\)/ { in_c = 0 }
    /^ *local .*LC_ALL=C/ { in_c = 1 }
    /^ *#/ { next }
    /read [^|;&]*-d '"''"'/ && !/LC_ALL=C [^|;&]*read/ && !in_c { print FNR ": " $0 }' "$1"
}
# What is left, and why nothing can be lost there.
known='
copies-lib.sh|_copies_text|the text of one record, to its end
entrypoint.sh|read -r -d '"''"' dev|mount points, which docker takes in UTF-8 alone
project-files.sh|_pp_out|a text without a NUL, to its end
project.sh|-a |lists of the user'"'"'s settings, split at blanks, to their end
sandbox-common.sh|-d '"''"' dir;|group folders: the last part of the path is taken, and no group has such a name
sandbox-common.sh|_arb_l|a text, to its end
sandbox.sh|_gs_s|a text, to its end
sandbox.sh|_old|folders of the launcher'"'"'s own names
sandbox.sh|_vgot|a path with a newline after it
verify-on-host.sh|_phase_words|words of this repository
'
left=""
for f in "$ENGINE"/*.sh; do
  # Their own tests have it.
  case "${f##*/}" in copy-make.sh|copy-wall.sh) continue ;; esac
  while IFS= read -r line; do
    [[ -n "$line" ]] || continue
    while IFS='|' read -r script what _; do
      [[ "$script" != "${f##*/}" || "$line" != *"$what"* ]] || continue 2
    done <<< "$known"
    left+="${f##*/}:$line"$'\n'
  done < <(reads "$f")
done
[[ -z "$left" ]] && pass "no list of names is read by NUL in the user's language" || fail "read in the user's language, where a name that ends in half a letter hides the next (LC_ALL=C IFS= read …): $left"
# The search itself finds one.
printf 'a() {\n  while IFS= read -r -d '"''"' f; do :; done\n}\nb() {\n  local LC_ALL=C f\n  while IFS= read -r -d '"''"' f; do :; done\n}\n' > "$TMP/x.sh"
[[ "$(reads "$TMP/x.sh")" == "2: "* && "$(reads "$TMP/x.sh" | wc -l)" -eq 1 ]] && pass "and one would be found" || fail "and one would be found: $(reads "$TMP/x.sh")"

u8="$(p_utf8)"
if [[ -z "$u8" ]]; then printf 'SKIP: the functions: no UTF-8 language here\n'
else
  # of <script> <function>…: their text
  of() { local f="$ENGINE/$1" n; shift; for n; do awk -v f="$n() {" 'index($0, f) == 1 { p = 1 } p { print } p && /^}/ { exit }' "$f"; done; }
  in_u8() { LC_ALL="$u8" bash -c "set -uo pipefail; $1" _ "$TMP" 2>&1 | LC_ALL=C cat -v; }
  is() { if [[ "$2" == "$3" ]]; then pass "$1"; else fail "$1: expected [$2], got [$3]"; fi; }

  printf '/old/caf\351\n/new/app\n' > "$TMP/projects.conf"
  is "project.sh: a registered project behind such a name" yes \
    "$(in_u8 "$(of project.sh _prj_key prj_roots _prj_registered); prj_conf=\$1/projects.conf; if _prj_registered /new/app; then echo yes; fi")"
  printf '1111 refs/heads/caf\351\n2222 refs/heads/main\n' > "$TMP/packed-refs"
  is "sandbox-common.sh: a ref in packed-refs behind one" 2222 \
    "$(in_u8 "$(of sandbox-common.sh _ac_packed_ref); _ac_read_secs=5; o=''; _ac_packed_ref o \"\$1/packed-refs\" refs/heads/main; printf '%s' \"\$o\"")"
  printf 'export A="caf\351"\nexport B=caf\351\nexport C=c\n' > "$TMP/runme.sh"
  is "migrate-runme.sh: a value in Latin-1, and the next" "[cafM-i][cafM-i][c]" \
    "$(in_u8 "$(of migrate-runme.sh parse_exports); declare -A vals; parse_exports \"\$1/runme.sh\"; printf '[%s]' \"\${vals[A]-}\" \"\${vals[B]-}\" \"\${vals[C]-}\"")"
  if ! p_half_names "$TMP"; then printf 'SKIP: project.sh: what a move compares: this disk takes no such name\n'
  else
  mkdir -p "$TMP/tree/caf"$'\xe9'; : > "$TMP/tree/caf"$'\xe9'"/a"; : > "$TMP/tree/b"
  is "project.sh: what a move compares" 4 "$(in_u8 "$(sed -n '/^_prj_tree() (/,/^)/p' "$ENGINE/project.sh"); _prj_tree \"\$1/tree\"" | wc -l | tr -d ' ')"
  fi
fi

printf '\n%d failure(s)\n' "$fails"
exit "$fails"
