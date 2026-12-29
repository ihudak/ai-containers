#!/usr/bin/env bash
# shellcheck disable=SC2034  # what check() gets is evaluated there
# ./project.sh git: what git keeps of a project's container files, shown and changed. It
# writes two ignore files and prints commands; no git runs in the project.
#
# Each change is made and its commands are run, in a scratch repository, and then git is
# asked what it has. A colleague's clone pulls the change and gets its scripts back.
# shellcheck source=tests/lib-project-init.sh
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib-project-init.sh"
command -v git >/dev/null || { printf 'SKIP: git is not here\n'; exit 0; }

G() { git -c user.name=t -c user.email=t@example.invalid -C "$P" "$@"; }
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.invalid GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.invalid
mkdir -p "$TMP/bin"; printf '#!/bin/sh\nexit 0\n' > "$TMP/bin/docker"
# git, which writes down where it is asked to work: neither from a folder of the project, nor
# with its git directory, may this command run it.
REAL_GIT="$(command -v git)"; export REAL_GIT GITLOG="$TMP/git.log"
cat > "$TMP/bin/git" <<'FAKE'
#!/usr/bin/env bash
printf '%s|%s|%s\n' "$PWD" "${GIT_DIR:-}" "$*" >> "$GITLOG"
exec "$REAL_GIT" "$@"
FAKE
chmod +x "$TMP/bin/docker" "$TMP/bin/git"
pg() { : > "$GITLOG"; out="$(cd "$W" && HOME="$H" PATH="$TMP/bin:$PATH" bash "$SCRIPTS/project.sh" git "$@" 2>&1 < /dev/null)"; rc=$?; }
# project [<form>] [<allowlists>]: P with a whole setup, committed as that form has it
project() {
  newworld; P="$W/bookstore"; DOT="$P/.ai-containers"; mkdir -p "$P"; printf 'hi\n' > "$P/README"; git init -q -b main "$P"; G add README; G commit -qm one
  wiz $'\n'"$REST" ${1:+--git="$1"} ${2:+--allowlists} "$P"; [[ "$rc" == 0 ]] || fail "SCAFFOLD: the wizard: $out"
  printf 'DB=x\n' > "$DOT/container.env"; run_cmds; G add -A; G commit -qm two; disk="$(on_disk)"
}
on_disk() { (cd "$DOT" && find . -type f ! -name .gitignore | LC_ALL=C sort); }
run_cmds() { ( cd / && eval "$(command grep -E '^ +git ' <<<"$out")" ) > "$TMP/cmds.out" 2>&1; }
has_now() { G ls-files -- .ai-containers | sed 's/^\.ai-containers\///' | LC_ALL=C sort; }
SETTINGS=$'.gitignore\nsandbox.conf\nsandbox.env'
wants() {  # <form>: what git has in it
  case "$1" in
    nothing) ;;
    settings) printf '%s\n' "$SETTINGS" ;;
    settings+allowlists) printf '%s\nallowlist-cidrs.d/custom.txt\nallowlist-domains.d/custom.txt\nallowlist-proxy-domains.d/custom.txt\n' "$SETTINGS" | LC_ALL=C sort ;;
    everything) { on_disk | sed 's/^\.\///' | command grep -vE '^(sandbox\.local\.env|container\.env|.*/custom\.txt)$'; printf '.gitignore\n'; } | LC_ALL=C sort ;;
  esac
}

# ── Shown ────────────────────────────────────────────────────────────────────
project; pg bookstore
check "git shows that it keeps nothing" '[[ "$rc" == 0 ]] && has "git keeps nothing of $DOT."' "rc=$rc $out"
project settings; pg "$P"
check "  … the settings" 'has "git keeps the settings of $DOT."' "$out"
project settings lists; pg "$P"
check "  … with one's own allowlists" 'has "git keeps the settings of $DOT, with your own allowlists."' "$out"
G rm -q --cached .ai-containers/sandbox.conf; printf 'x\n' > "$DOT/notes"; G add -f .ai-containers/notes; pg "$P"
check "  … and where git does not have what the form says" 'has "  git does not have: sandbox.conf" && has "  git has besides: notes"' "$out"
project; G add -f .ai-containers/Dockerfile .ai-containers/sandbox.sh; rm "$P/.gitignore"; pg "$P"
check "  … and files that git was given by hand" 'has "git has files of $DOT, and no form says which: it was given them by hand."' "$out"
newworld; mkdir -p "$W/bookstore"; P="$W/bookstore"; wiz $'\n'"$REST" --separate "$P"; pg "$W/workspace/bookstore"
check "  … and of files that lie outside, that there is nothing to keep" '[[ "$rc" == 0 ]] && has "git keeps nothing: the container files of $P are in a folder of their own, $W/workspace/bookstore."' "rc=$rc $out"
pg "$W/workspace/bookstore" settings
check "  … where no form can be chosen" '[[ "$rc" == 1 && ! -e "$W/workspace/bookstore/.gitignore" ]] && says "./project.sh mv"' "rc=$rc $out"

# ── Changed ──────────────────────────────────────────────────────────────────
change() {  # <from> <to> [<allowlists>]
  local from="$1" to="$2" more="${3:-}" f; f="$to${more:++allowlists}"
  project "${from%nothing}"; pg "$P" "$to" ${more:+--allowlists}
  inside="$(command grep -E "^$P|\\|$P/\\.git\\||-C $P( |\$)" "$GITLOG")"
  run_cmds; now="$(has_now)"
  check "from $from to $f: after the commands git has that, and nothing on disk is gone" \
    '[[ "$rc" == 0 && "$now" == "$(wants "$f")" && "$(on_disk)" == "$disk" ]]' "rc=$rc $(diff <(printf '%s\n' "$now") <(wants "$f") | head -5) $(cat "$TMP/cmds.out") $out"
  check "  … no git ran in the project" '[[ -z "$inside" ]]' "$inside"
  G commit -qm three; HOME="$H" bash "$SCRIPTS/sync-to-projects.sh" "$P" > "$TMP/sync.out" 2>&1
  check "  … once that is committed there is nothing more to say, after a sync neither" '[[ -z "$(G status --porcelain)" ]]' "$(G status --porcelain) $(cat "$TMP/sync.out")"
}
change nothing settings
change nothing everything
change settings settings lists
change settings everything
change settings nothing
change everything settings
change everything nothing
project settings; before="$(files_of "$P")"; pg "$P" settings
check "to the form that there is: nothing changes, and that is said" '[[ "$rc" == 0 && "$(files_of "$P")" == "$before" ]] && says "already"' "rc=$rc $out"
project settings; printf '!notes.md\n# mine\n' >> "$DOT/.gitignore"; pg "$P" everything
check "a line of one's own in the ignore file stays" '[[ "$rc" == 0 ]] && command grep -qx "!notes.md" "$DOT/.gitignore" && command grep -qx "# mine" "$DOT/.gitignore" && [[ "$(command grep -c "^\*$" "$DOT/.gitignore")" == 0 ]]' "$(cat "$DOT/.gitignore")"
printf 'n\n' > "$DOT/notes.md"
check "  … in front of the private names" '[[ "$(tail -1 "$DOT/.gitignore")" == ".sandbox.local.env.*" ]]' "$(tail -3 "$DOT/.gitignore")"

# ── What a change does at others' ────────────────────────────────────────────
project everything; git clone -q "$P" "$W/colleague"; printf 'MINE=1\n' > "$W/colleague/.ai-containers/sandbox.local.env"
pg "$P" settings
check "where files leave git, it says that a pull removes them elsewhere, and how they come back" 'says "at the next pull" && says "./project-init.sh"' "$out"
run_cmds; G commit -qm three; git -C "$W/colleague" pull -q; printf '%s\n' "$W/colleague" >> "$PCONF"
check "  … and so it is" '[[ ! -e "$W/colleague/.ai-containers/runme.sh" && -f "$W/colleague/.ai-containers/sandbox.env" ]]'
wiz "" "$W/colleague"
check "  … the command brings them back, and leaves what was that person's" \
  '[[ "$rc" == 0 && -x "$W/colleague/.ai-containers/runme.sh" && "$(cat "$W/colleague/.ai-containers/sandbox.local.env")" == MINE=1 && -z "$(git -C "$W/colleague" status --porcelain)" ]]' "rc=$rc $out"
project settings; pg "$P" everything
check "  … it says nothing of that where files only come in" '! says "at the next pull"' "$out"

# ── What stops it ────────────────────────────────────────────────────────────
no() {  # <what> <words> <argument>…
  local what="$1" words="$2" before; shift 2; before="$(files_of "$W")"; pg "$@"
  check "$what" '[[ "$rc" == 1 && "$out" == *ERROR:*"$words"* && "$(files_of "$W")" == "$before" ]]' "rc=$rc $out"
}
project; no "a word that is no form" "nothing, settings or everything" "$P" some
no "--allowlists without a form" "--allowlists" "$P" --allowlists
no "  … or with nothing" "--allowlists" "$P" nothing --allowlists
no "no project" "usage" 
no "an option that there is not" "--bogus" "$P" settings --bogus
rm -rf "${P:?}/.git"; no "a project that is no repository" "no repository" "$P" settings
project everything; mv "$P/.git/index" "$TMP/index"; mkdir "$P/.git/index"; no "an index that cannot be read" "index" "$P" settings
rmdir "$P/.git/index"; mv "$DOT/.gitignore" "$TMP/gi"; ln -s "$TMP/gi" "$DOT/.gitignore"; was="$(cksum < "$TMP/gi")"; pg "$P" settings
check "an ignore file that is a link is replaced, and what it leads to is not written" '[[ "$(cksum < "$TMP/gi")" == "$was" && ! -L "$DOT/.gitignore" ]]' "rc=$rc $out"

printf '\n%d failure(s)\n' "$fails"
exit "$(( fails > 0 ))"
