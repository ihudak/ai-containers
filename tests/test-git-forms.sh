#!/usr/bin/env bash
# What git keeps of a project's .ai-containers: nothing, the settings, or everything, each
# with one's own allowlists or without. The form stands in the first line of
# .ai-containers/.gitignore, and the rules below it, and nowhere else.
#
# git itself is asked, in scratch repositories: what `git status` offers, and what the
# commands add that are printed. Then the same after a sync, which used to add patterns that
# would hide what a team shares (project-files.sh: `ensure_inner_gitignore()`) and a line in
# the root .gitignore that hides it all.
# shellcheck disable=SC2034  # what check() gets is evaluated there
# shellcheck source=tests/lib-project-init.sh
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib-project-init.sh"
command -v git >/dev/null || { printf 'SKIP: git is not here\n'; exit 0; }

# pf <function> <argument>…: a function of project-files.sh
pf() {
  # shellcheck disable=SC2016  # expanded by the bash that is started here
  out="$(cd / && HOME="$H" bash -c 'script_dir="$1"; source "$1/version.sh"; source "$1/shared-files.sh"; source "$1/project-files.sh"; shift; "$@"' _ "$SCRIPTS" "$@" 2>&1)"; rc=$?
}
G() { git -c user.name=t -c user.email=t@example.invalid -C "$P" "$@"; }
offers() { G status --porcelain -uall -- .ai-containers | sed 's/^?? \.ai-containers\///' | LC_ALL=C sort; }
sync() { HOME="$H" bash "$SCRIPTS/sync-to-projects.sh" "$P" > "$TMP/sync.out" 2>&1 || { fail "SCAFFOLD: a sync: $(cat "$TMP/sync.out")"; }; }
# setup [<form>]: a project with a whole setup, private files among it, and the rules of that form
setup() {
  newworld; P="$W/bookstore"; DOT="$P/.ai-containers"; mkdir -p "$P"; git init -q "$P"
  wiz $'\n'"$REST" "$P"; [[ "$rc" == 0 ]] || fail "SCAFFOLD: the wizard: $out"
  rm -f "$P/.gitignore"; printf 'DB=x\n' > "$DOT/container.env"; printf 'old\n' > "$DOT/sandbox.env.pre-init"
  # A copy that somebody makes by hand has what the file has.
  printf 'T=x\n' > "$DOT/container.local.env"; cp "$DOT/container.local.env" "$DOT/container.local.env.bak"; printf 'T=x\n' > "$DOT/sandbox.local.env.old"
  printf 'internal.example\n' >> "$DOT/allowlist-domains.d/custom.txt"; mkdir -p "$DOT/.agent-blocked"; printf 'x\n' > "$DOT/.agent-blocked/blocked.log"
  if [[ -n "${1:-}" ]]; then pf proj_git_rules "$1"; printf '%s\n' "$out" > "$DOT/.gitignore"; fi
}
LISTS=$'allowlist-cidrs.d/custom.txt\nallowlist-domains.d/custom.txt\nallowlist-proxy-domains.d/custom.txt'
SETTINGS=$'.gitignore\nsandbox.conf\nsandbox.env'
sorted() { LC_ALL=C sort; }

# ── What git offers, before a sync and after ─────────────────────────────────
for form in settings settings+allowlists everything everything+allowlists; do
  setup "$form"
  case "$form" in
    settings) want="$SETTINGS" ;;
    settings+allowlists) want="$(printf '%s\n%s\n' "$SETTINGS" "$LISTS" | sorted)" ;;
    everything*)
      # All that is there, but for what is private or made here.
      want="$(cd "$DOT" && find . -type f | sed 's/^\.\///' | command grep -vxE '.*\.local\..*|container\.env|sandbox\.env\.pre-init|\.agent-blocked/.*' | sorted)"
      [[ "$form" == *allowlists ]] || want="$(command grep -v '/custom\.txt$' <<<"$want")" ;;
  esac
  check "$form: git offers exactly the files of that form" '[[ -n "$want" && "$(offers)" == "$want" ]]' "$(diff <(offers) <(printf '%s\n' "$want") | head -8)"
  was="$(cksum < "$DOT/.gitignore")"
  sync
  check "  … after a sync too, with the ignore file as it was and no line in the root's" \
    '[[ "$(offers)" == "$want" && "$(cksum < "$DOT/.gitignore")" == "$was" && ! -e "$P/.gitignore" ]]' "$(diff <(offers) <(printf '%s\n' "$want") | head -8) $(cat "$TMP/sync.out")"
  pf proj_git_add_command "$P" "$form"; cmd="$(command grep -E '^ +git ' <<<"$out")"
  ( cd / && eval "$cmd" ) > "$TMP/add.out" 2>&1
  check "  … the command that is printed adds them all, by name" '[[ "$(G ls-files -- .ai-containers | sed "s/^.ai-containers.//" | sorted)" == "$want" ]]' "$cmd $(cat "$TMP/add.out")"
  G commit -qm one; sync
  check "  … and once they are committed, a sync leaves nothing to commit" '[[ -z "$(G status --porcelain)" ]]' "$(G status --porcelain)"
done

# ── The form is read from the first line ─────────────────────────────────────
form_of() {
  # shellcheck disable=SC2016
  out="$(bash -c 'source "$1/project-files.sh"; f=unset; proj_git_form "$2" f; printf "%s|%s" "$?" "$f"' _ "$SCRIPTS" "$DOT" 2>&1)"
}
for form in settings settings+allowlists everything everything+allowlists; do
  setup "$form"; form_of; check "the form of $form is read back" '[[ "$out" == "0|$form" ]]' "$out"
done
setup; form_of; check "a setup from before has none" '[[ "$out" == "0|" ]]' "$out"
rm -f "$DOT/.gitignore"; form_of; check "  … nor one without that file" '[[ "$out" == "0|" ]]' "$out"
printf '# git keeps: half of it\n*\n' > "$DOT/.gitignore"; form_of; check "words that are no form are said to be none" '[[ "$out" == "2|" ]]' "$out"
sync
check "  … a sync says so, adds no line to the root, and still keeps this machine's settings out" \
  '[[ ! -e "$P/.gitignore" ]] && command grep -q "NOTE:.*half of it" "$TMP/sync.out" && command grep -qx sandbox.local.env "$DOT/.gitignore"' "$(cat "$TMP/sync.out")"

# ── What the file may not let through ────────────────────────────────────────
# It comes from git, so a branch can add a line to it.
setup settings; printf '!sandbox.local.env\n!container.env\n!notes.md\n' >> "$DOT/.gitignore"; printf 'n\n' > "$DOT/notes.md"
check "a line in it can offer this machine's settings" '[[ "$(offers)" == *sandbox.local.env* ]]' "$(offers)"
sync
check "  … until the next sync, which leaves what is shared, one's own line among it" '[[ "$(offers)" == "$(printf "%s\nnotes.md\n" "$SETTINGS" | sorted)" ]]' "$(offers)"
was="$(cksum < "$DOT/.gitignore")"; sync
check "  … and the one after it changes nothing more" '[[ "$(cksum < "$DOT/.gitignore")" == "$was" ]]'

# git takes a line up to a NUL, and a search for whole lines does not.
setup settings; { printf '!sandbox.local.env\n'; printf '%s\n' .agent-blocked/ .agent-discovery/; printf 'x\0\nsandbox.local.env\n!sandbox.local.env\0\n'; } >> "$DOT/.gitignore"; sync
check "  … a NUL in the file does not hide such a line" '[[ "$(offers)" == "$SETTINGS" && "$(tr -d "\000" < "$DOT/.gitignore" | cksum)" == "$(cksum < "$DOT/.gitignore")" ]]' "$(offers)"
printf '# git keeps: \033[31mred\n*\n' > "$DOT/.gitignore"; sync
raw() { LC_ALL=C command grep -aq $'\033' "$1"; }
check "  … nor do words that are no form reach the terminal as they are" '! raw "$TMP/sync.out" && command grep -q "NOTE:.*red" "$TMP/sync.out"' "$(cat -v "$TMP/sync.out")"
# The names in the command are those of ai-containers, and no patterns.
setup everything; : > "$DOT/tools.d/*"; mkdir -p "$DOT/tools.d"; : > "$DOT/tools.d/.."$'x'; pf proj_git_add_command "$P" everything
( cd / && eval "$(command grep -E '^ +git ' <<<"$out")" ) > "$TMP/add.out" 2>&1
check "a file that somebody put beside the engine's is not in the command" '[[ "$out" != *"tools.d/\\*"* && "$out" == *"git --literal-pathspecs -C "* && "$(G ls-files -- .ai-containers/tools.d | command grep -c "[*]")" == 0 ]]' "$out"

# ── Where something else hides the folder ────────────────────────────────────
# A line .ai-containers/ in the user's global excludes file: git status then shows nothing,
# and git add of the folder fails, so that nothing would be shared, with no word.
setup settings; printf '.ai-containers/\n' > "$TMP/excludes"; git config --file "$TMP/gitconfig" core.excludesFile "$TMP/excludes"
check "global_excludes: git offers nothing" '[[ -z "$(offers)" ]]' "$(offers)"
pf proj_git_add_command "$P" settings; ( cd / && eval "$(command grep -E '^ +git ' <<<"$out")" ) > "$TMP/add.out" 2>&1
check "  … and the printed command adds the files all the same" '[[ "$(G ls-files -- .ai-containers | sed "s/^.ai-containers.//" | sorted)" == "$SETTINGS" ]]' "$(cat "$TMP/add.out")"
git config --file "$TMP/gitconfig" core.excludesFile /dev/null

# ── A project without a form ─────────────────────────────────────────────────
setup; cp "$DOT/.gitignore" "$TMP/gi"
sync
check "without a form a sync does what it did: the root line, and the same patterns" \
  '[[ "$(command grep -cxF /.ai-containers/ "$P/.gitignore")" == 1 ]] && cmp -s "$TMP/gi" "$DOT/.gitignore" && ! command grep -q container.env "$DOT/.gitignore"' "$(cat "$DOT/.gitignore")"

printf '\n%d failure(s)\n' "$fails"
exit "$(( fails > 0 ))"
