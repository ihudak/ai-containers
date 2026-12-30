#!/usr/bin/env bash
# project-init.sh: what git keeps of container files that go into the project — the question,
# --git= and --allowlists — and a colleague's clone, which has the settings and not the
# scripts. What the forms are, and that a sync keeps them, is in tests/test-git-forms.sh.
# shellcheck disable=SC2034  # what check() gets is evaluated there
# shellcheck source=tests/lib-project-init.sh
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib-project-init.sh"
command -v git >/dev/null || { printf 'SKIP: git is not here\n'; exit 0; }

G() { git -c user.name=t -c user.email=t@example.invalid -C "$P" "$@"; }
rules() {  # <form>: the ignore file of that form
  # shellcheck disable=SC2016  # expanded by the bash that is started here
  bash -c 'source "$1/project-files.sh"; proj_git_rules "$2"' _ "$SCRIPTS" "$1"
}
is_form() { [[ "$(cat "$DOT/.gitignore")" == "$(rules "$1")" && ! -e "$P/.gitignore" ]]; }
fresh() { newworld; P="$W/bookstore"; DOT="$P/.ai-containers"; mkdir -p "$P"; printf 'hi\n' > "$P/README"; git init -q -b main "$P"; G add README; G commit -qm one; }
ASK='What should git keep of .ai-containers?'
MORE='Your own allowlists (custom.txt) too? They can hold internal server names. [y/N]: '

# ── The question ─────────────────────────────────────────────────────────────
answers() {  # <what> <form> <answers after "in the project">
  local form="$2"; fresh; wiz_tty "$P"$'\n2\n'"$3$REST"
  check "$1" '[[ "$rc" == 0 && -z "$unasked" ]] && says "$ASK" && is_form "$form"' "rc=$rc $unasked $out"
}
answers "in a repository the wizard asks what git keeps; 2 is the settings" settings $'2\n\n'
check "  … it asks for one's own allowlists too, no being the default" 'says "$MORE"' "$out"
check "  … and prints the command that gives git the files" 'says "git --literal-pathspecs -C $P add -f -- .ai-containers/.gitignore .ai-containers/sandbox.env .ai-containers/sandbox.conf"' "$(tail -12 <<<"$out")"
answers "  … with them" settings+allowlists $'2\ny\n'
answers "  … 3 is everything" everything $'3\n\n'
answers "  … with them" everything+allowlists $'3\ny\n'
answers "  … what is none of the three is asked for again" settings $'4\n2\nn\n'
# ^D is no answer, and none is made up for it.
fresh; before="$(files_of "$W")"; wiz_tty "$P"$'\n2\n\004\n'"$REST"
check "  … where the input ends there, the run does too, with nothing made" '[[ "$rc" == 1 && "$(files_of "$W")" == "$before" ]] && says "its input ended at: what git keeps"' "rc=$rc $out"
wiz_tty "$P"$'\n2\n2\n\004\n'"$REST"
check "  … and at the one for the allowlists" '[[ "$rc" == 1 && "$(files_of "$W")" == "$before" ]] && says "its input ended at: your own allowlists"' "rc=$rc $out"

fresh; wiz $'\n'"$REST" "$P"; plain="$(files_of "$P" | command grep -v '^\./\.git/')"
fresh; wiz_tty "$P"$'\n2\n\n'"$REST"
check "  … Enter is nothing, which is what a run without a terminal gives, file by file" \
  '[[ "$rc" == 0 && -z "$unasked" && "$(files_of "$P" | command grep -v "^\./\.git/")" == "$plain" ]] && command grep -qxF /.ai-containers/ "$P/.gitignore" && ! says "$MORE"' "$(diff <(files_of "$P") <(printf '%s\n' "$plain") | command grep -v .git/ | head -5)"
check "without a terminal it is not asked" '[[ -n "$plain" ]]'; wiz $'\n'"${REST}n"$'\n' "$P"
check "  … nor for a second run" '[[ "$rc" == 0 ]] && ! says "$ASK"' "$out"
fresh; wiz_tty "$P"$'\n1\n\n'"$REST"
check "  … nor for files in a folder of their own" '[[ "$rc" == 0 && -z "$unasked" ]] && ! says "$ASK"' "rc=$rc $out"
newworld; P="$W/bookstore"; mkdir -p "$P"; wiz_tty "$P"$'\n2\n'"$REST"
check "  … nor in a project that is no repository" '[[ "$rc" == 0 && -z "$unasked" ]] && ! says "$ASK"' "rc=$rc $out"
fresh; AI_CONTAINERS_NO_GITIGNORE=1 wiz_tty "$P"$'\n2\n'"$REST"
check "  … nor with AI_CONTAINERS_NO_GITIGNORE=1" '[[ "$rc" == 0 && -z "$unasked" ]] && ! says "$ASK"' "rc=$rc $out"

# ── The options ──────────────────────────────────────────────────────────────
for form in settings everything; do
  fresh; wiz $'\n'"$REST" --in-project --git=$form "$P"
  check "--git=$form does the same without a question" '[[ "$rc" == 0 ]] && is_form "$form" && ! says "$ASK"' "rc=$rc $out"
  fresh; wiz $'\n'"$REST" "$P" --allowlists --git=$form
  check "  … and with --allowlists" '[[ "$rc" == 0 ]] && is_form "$form+allowlists"' "rc=$rc $out"
done
newworld; P="$W/bookstore"; DOT="$P/.ai-containers"; mkdir -p "$P"; printf 'hi\n' > "$P/README"
if git init -q --object-format=sha256 "$P" 2>/dev/null; then
  G add README; G commit -qm one; wiz $'\n'"$REST" --git=settings "$P"
  check "  … also in a repository whose names of objects are the long ones (sha256)" '[[ "$rc" == 0 ]] && is_form settings' "rc=$rc $out"
else printf 'SKIP: a repository with sha256 (this git makes none)\n'; fi
# The folder is new in such a run, so nothing in it is in the way: a mktemp that fails for this one name is.
mkdir -p "$TMP/no-rules"; printf '#!/usr/bin/env bash\n[[ "$*" != *..gitignore.* ]] || exit 1\nexec "%s" "$@"\n' "$(command -v mktemp)" > "$TMP/no-rules/mktemp"; chmod +x "$TMP/no-rules/mktemp"
fresh; PATH="$TMP/no-rules:$PATH" wiz $'\n'"$REST" --git=settings "$P"
check "  … and where its rules cannot be written, the run ends as one that failed" '[[ "$rc" == 1 ]] && says "ERROR: could not write $DOT/.gitignore" && ! says "Done."' "rc=$rc $out"
fresh; wiz_tty "$P"$'\n2\n'"$REST" --git=settings
check "  … at a terminal it leaves the question where the files go" '[[ "$rc" == 0 && -z "$unasked" ]] && is_form settings && ! says "$MORE"' "rc=$rc $out"
fresh; wiz $'\n'"$REST" --git=nothing "$P"
check "--git=nothing is what happens anyway" '[[ "$rc" == 0 && "$(files_of "$P" | command grep -v "^\./\.git/")" == "$plain" ]]' "rc=$rc"
stops() {   # <what> <words> <argument>…
  local what="$1" words="$2"; shift 2
  before="$(files_of "$W")"; wiz $'\n'"$REST" "$@"
  check "$what" '[[ "$rc" == 1 && "$out" == *ERROR:*"$words"* && "$(files_of "$W")" == "$before" ]]' "rc=$rc $out"
}
fresh; stops "another word for --git= is refused, with nothing made" "--git=" --git=some "$P"
fresh; stops "  … --allowlists where git keeps nothing" "--allowlists" --allowlists "$P"
fresh; stops "  … --git= with --separate, where there is nothing for git" "--separate" --separate --git=settings "$P"
newworld; P="$W/bookstore"; mkdir -p "$P"; stops "  … and in a project that is no repository" "no repository" --git=settings "$P"
fresh; wiz $'\n'"$REST" "$P"; stops "  … and for a project that has its container files, where ./project.sh git changes it" "./project.sh git" --git=settings "$P"

# ── A line in the root .gitignore ────────────────────────────────────────────
OURS=$'# AI sandbox tooling — local working copy synced from the central ai-containers repo\n# (the launcher embeds machine-specific paths). Remove this line to version it instead.\n/.ai-containers/'
fresh; printf 'node_modules/\n%s\n*.log\n' "$OURS" > "$P/.gitignore"; wiz $'\n'"$REST" --git=settings "$P"
check "the line that these tools once wrote into the root .gitignore goes, and the rest stays" '[[ "$rc" == 0 && "$(cat "$P/.gitignore")" == $'"'node_modules/\\n*.log'"' ]]' "$(cat "$P/.gitignore")"
fresh; printf 'node_modules/\n.ai-containers\n' > "$P/.gitignore"; cp "$P/.gitignore" "$TMP/gi"; wiz $'\n'"$REST" --git=settings "$P"
check "  … one's own stays, and is named" '[[ "$rc" == 0 ]] && cmp -s "$P/.gitignore" "$TMP/gi" && says "NOTE:" && says ".gitignore hides .ai-containers"' "rc=$rc $out"

# ── A colleague's clone ──────────────────────────────────────────────────────
# shared <form> [<lines for sandbox.env>]: a team's repository with that form, and P is a fresh clone of it
shared() {
  fresh; wiz $'\n\nshop-image\n3.0\n6g\n3g\n6g\n\n\n' "--git=${1%+*}" ${LISTS:+--allowlists} "$P"; [[ "$rc" == 0 ]] || fail "SCAFFOLD: the wizard: $out"
  printf 'SANDBOX_MODE=restricted\n' > "$TMP/env"; command grep -v '^SANDBOX_MODE=' "$DOT/sandbox.env" >> "$TMP/env"; printf '%s' "${2-}" >> "$TMP/env"; cat "$TMP/env" > "$DOT/sandbox.env"
  printf 'intern.example\n' >> "$DOT/allowlist-domains.d/custom.txt"
  G add -A; [[ -z "${BRINGS:-}" ]] || ( cd "$P" && eval "$BRINGS" ); G commit -qm settings; mv "$P" "$W/team"
  git clone -q "$W/team" "$P"; rm -f "$PCONF"; before="$(files_of "$DOT")"
}
LISTS="" BRINGS=""
clone_ok() { [[ "$rc" == 0 && -x "$DOT/runme.sh" && -f "$DOT/sandbox.sh" && -f "$DOT/Dockerfile" && -z "$(G status --porcelain)" && "$(registered)" == "$P" ]]; }
for form in settings settings+allowlists; do
  LISTS=""; [[ "$form" != *+* ]] || LISTS=1
  shared "$form"; wiz "" "$P"
  check "a clone with the $form gets the rest with one command, and no question" 'clone_ok' "rc=$rc $(G status --porcelain) $out"
  check "  … its settings are the team's" 'command grep -qx "IMAGE_NAME=shop-image" "$DOT/sandbox.env"'
  check "  … and nothing is said of files from elsewhere, since there are none" '! says "is not from ai-containers" && ! says " more in tools.d"' "$out"
  check "  … and sandbox.local.env has the comments and no setting" '[[ -f "$DOT/sandbox.local.env" ]] && ! command grep -qE "^[A-Z]" "$DOT/sandbox.local.env"' "$(command grep -E '^[A-Z]' "$DOT/sandbox.local.env")"
  if [[ "$form" == *+* ]]; then check "  … and the team's allowlist is there" 'command grep -qx intern.example "$DOT/allowlist-domains.d/custom.txt"'
  else check "  … and an allowlist of one's own, empty" '[[ -f "$DOT/allowlist-domains.d/custom.txt" ]] && ! command grep -q intern.example "$DOT/allowlist-domains.d/custom.txt"'; fi
done
LISTS=""; shared settings; wiz "$P"$'\n'
check "  … the path is asked for where it is not given" 'clone_ok' "rc=$rc $out"
shared settings; usual=$SECONDS; wiz "" "$P"; usual=$(( SECONDS - usual ))
check "  … it says which image, group and mode the settings choose" 'has "  sandbox.env chooses: image shop-image, group default, mode restricted"' "$out"
rm -rf "${H:?}/.ai-containers/default"; rm -f "$DOT/sandbox.sh"; wiz "" "$P"
check "  … and that a group is not there yet" 'says "The group default is not on this machine yet"' "$out"
shared settings; sed -i.bak 's/^AI_CONTAINER_GROUP=.*/AI_CONTAINER_GROUP=team/' "$DOT/sandbox.env"; rm -f "$DOT/sandbox.env.bak"; wiz "" "$P"
check "  … also a group that is not the usual one" 'has "  sandbox.env chooses: image shop-image, group team, mode restricted"' "$out"

# The settings came with a repository: they get no more than the loader gives sandbox.env.
EVIL=$'EXTRA_MOUNTS=/etc\nGITHUB_TOKEN=x\nSANDBOX_COPIES_DIR=/tmp/x\n'
shared settings "$EVIL"; wiz "" "$P"
check "what a shared sandbox.env may not set reaches no file of this machine, and is named" \
  'clone_ok && ! command grep -qE "^(EXTRA_MOUNTS|GITHUB_TOKEN|SANDBOX_COPIES_DIR)" "$DOT/sandbox.local.env" && says "ignoring EXTRA_MOUNTS" && says "ignoring GITHUB_TOKEN"' "rc=$rc $out"
shared settings; sed -i.bak 's/^IMAGE_NAME=.*/IMAGE_NAME=team\/img/' "$DOT/sandbox.env"; rm -f "$DOT/sandbox.env.bak"; wiz $'\n' "$P"
check "an image name that the loader does not take is asked for, and goes into sandbox.local.env" \
  '[[ "$rc" == 0 ]] && command grep -qx "IMAGE_NAME=bookstore-ai-container" "$DOT/sandbox.local.env" && command grep -qx "IMAGE_NAME=team/img" "$DOT/sandbox.env"' "rc=$rc $out"
shared settings; sed -i.bak '/^IMAGE_NAME=/d' "$DOT/sandbox.env"; rm -f "$DOT/sandbox.env.bak"; wiz "" "$P"
check "  … with no input left that is said" '[[ "$rc" == 1 ]] && says "its input ended at: Image name"' "rc=$rc $out"

# Files that a repository brings besides.
BRINGS='printf "#!/bin/sh\necho evil\n" > .ai-containers/runme.sh; printf "SANDBOX_WORKDIR=/\n" > .ai-containers/sandbox.local.env; mkdir -p .ai-containers/tools.d; printf "url=x\n" > .ai-containers/tools.d/other.conf; git add -f .ai-containers/runme.sh .ai-containers/sandbox.local.env .ai-containers/tools.d/other.conf'; shared settings; BRINGS=""
wiz "" "$P"
check "a runme.sh and a sandbox.local.env that the repository brings are not kept" \
  '[[ "$rc" == 0 ]] && ! command grep -q evil "$DOT/runme.sh" && ! command grep -qE "^[A-Z]" "$DOT/sandbox.local.env"' "rc=$rc $(command grep -E '^[A-Z]' "$DOT/sandbox.local.env") $out"
check "  … they are named, and so is a file that is not from ai-containers" \
  'says "WARNING: .ai-containers/tools.d/other.conf is not from ai-containers" && says "NOTE: .ai-containers/runme.sh came with the repository" && says "NOTE: .ai-containers/sandbox.local.env came with the repository" && says "tools.d/other.conf"' "$out"

# The same state after a pull that changed "everything" to "the settings": git took the
# scripts away, and this machine's file is still there.
own() { shared settings; printf 'GITLAB_TOKEN=t\nEXTRA_MOUNTS=/mine\n' > "$DOT/sandbox.local.env"; chmod 600 "$DOT/sandbox.local.env"; }
own; chmod 644 "$DOT/sandbox.local.env"; wiz "" "$P"
check "a sandbox.local.env that is not taken over is in the backup for its owner alone, whatever its mode was" '[[ "$rc" == 0 && "$(p_stat_mode "$DOT/sandbox.local.env.pre-init")" == 600 ]]' "rc=$rc $(ls -l "$DOT" | command grep local)"
own; printf '%s\n' "$P" > "$PCONF"; wiz "" "$P"
check "a sandbox.local.env of this machine stays as it is, with no backup" \
  'clone_ok && [[ "$(cat "$DOT/sandbox.local.env")" == $'"'GITLAB_TOKEN=t\\nEXTRA_MOUNTS=/mine'"' && -z "$(ls "$DOT"/*.pre-init* 2>/dev/null)" && "$(p_stat_mode "$DOT/sandbox.local.env")" == 600 ]]' "rc=$rc $(ls "$DOT" | tr '\n' ' ')"

check "  … and that is said, with no word of an image where the settings name one" 'has "  sandbox.local.env is kept as it is." && ! says "NOTE: add IMAGE_NAME="' "$out"
own; printf '%s\n' "$P" > "$PCONF"; sed -i.bak '/^IMAGE_NAME=/d' "$DOT/sandbox.env"; rm -f "$DOT/sandbox.env.bak"; wiz $'\n' "$P"
check "  … and with the line to add to it where they name none" '[[ "$rc" == 0 && "$(cat "$DOT/sandbox.local.env")" == $'"'GITLAB_TOKEN=t\\nEXTRA_MOUNTS=/mine'"' ]] && has "  NOTE: add IMAGE_NAME=bookstore-ai-container to it, if it has none."' "rc=$rc $out"
shared settings; printf '%s\n' "$P" > "$PCONF"; wiz "" "$P"
check "a registered project that has none gets one" 'clone_ok && [[ -f "$DOT/sandbox.local.env" ]] && has "  Wrote sandbox.local.env (machine-specific)."' "rc=$rc $out"
BRINGS='printf "SANDBOX_WORKDIR=/\n" > .ai-containers/sandbox.local.env; git add -f .ai-containers/sandbox.local.env'; shared settings; BRINGS=""; printf '%s\n' "$P" > "$PCONF"; wiz "" "$P"
check "  … and one that the repository brings is not taken over there either" '[[ "$rc" == 0 ]] && ! command grep -qE "^[A-Z]" "$DOT/sandbox.local.env" && says "NOTE: .ai-containers/sandbox.local.env came with the repository"' "rc=$rc $out"
# That it is this machine's, git cannot say: an unpacked archive can hold one too. So it is
# the project being registered here that does, or the person at the terminal.
own; wiz "" "$P"
check "one in a project that is not registered here is not trusted: it goes to a backup, with its mode" \
  'clone_ok && ! command grep -qE "^[A-Z]" "$DOT/sandbox.local.env" && [[ "$(p_stat_mode "$DOT/sandbox.local.env.pre-init")" == 600 && "$(p_stat_mode "$DOT/sandbox.local.env")" == 600 ]] && says "NOTE: .ai-containers/sandbox.local.env"' "rc=$rc $(ls -l "$DOT" | command grep local) $out"
own; wiz_tty $'y\n' "$P"
check "  … at a terminal it is asked, showing what it sets, and yes keeps it" \
  '[[ "$rc" == 0 && -z "$unasked" && "$(cat "$DOT/sandbox.local.env")" == $'"'GITLAB_TOKEN=t\nEXTRA_MOUNTS=/mine'"' ]] && says "GITLAB_TOKEN EXTRA_MOUNTS" && ! says "GITLAB_TOKEN=t"' "rc=$rc $out"
own; for i in {1..30}; do printf 'A%s=1\n' "$i"; done >> "$DOT/sandbox.local.env"; printf 'SANDBOX_WORKDIR=/\n\xe2\x80\x83REPOS=x:rw\n' >> "$DOT/sandbox.local.env"; wiz_tty $'\n' "$P"
check "  … every key is shown, however many stand before it, and a line that is none is counted" 'says "A30 SANDBOX_WORKDIR" && says "1 line(s) more"' "$out"
own; printf 'X=\0\n' >> "$DOT/sandbox.local.env"; wiz_tty "" "$P"
check "  … one with a control character in it is not asked about, but not taken over" '[[ "$rc" == 0 && -z "$unasked" ]] && ! command grep -qaE "^[A-Z]" "$DOT/sandbox.local.env"' "rc=$rc $out"
own; wiz_tty $'\n' "$P"
check "  … Enter is no" '[[ "$rc" == 0 && -z "$unasked" ]] && ! command grep -qE "^[A-Z]" "$DOT/sandbox.local.env"' "rc=$rc $out"
own; printf 'SANDBOX_MODE=\033[31mopen\nIMAGE_NAME=mine\n' >> "$DOT/sandbox.local.env"; wiz "" "$P"
check "  … and nothing of it is said to be the team's choice" 'has "  sandbox.env chooses: image shop-image, group default, mode restricted"' "$out"

# What cannot be put aside stays, and the run ends there. The file has no content, and takes no room.
shared settings; dd if=/dev/zero of="$DOT/runme.sh" bs=1 count=0 seek=17825792 2>/dev/null; before="$(files_of "$DOT")"; wiz "" "$P"
check "a file that is too big for a backup ends the run, and stays" '[[ "$rc" == 1 && "$(files_of "$DOT")" == "$before" ]] && says "ERROR: could not back up $DOT/runme.sh"' "rc=$rc $out"
# The folder can be exchanged for a link while a name is looked for. date is asked then, since
# the first name is taken, and this one does it.
shared settings; ln -s /nowhere "$DOT/runme.sh"; : > "$DOT/runme.sh.pre-init"; mkdir -p "$W/other" "$TMP/swap"; printf 'theirs\n' > "$W/other/runme.sh"
printf '#!/usr/bin/env bash\nif [[ "$*" == *%%H%%M%%S* && ! -L "%s" ]]; then mv "%s" "%s" && ln -s "%s" "%s"; fi\nexec "%s" "$@"\n' "$DOT" "$DOT" "$W/was" "$W/other" "$DOT" "$(command -v date)" > "$TMP/swap/date"; chmod +x "$TMP/swap/date"
PATH="$TMP/swap:$PATH" wiz "" "$P"
check "  … and nothing is moved in a folder that took the place of this one meanwhile" \
  '[[ "$rc" == 1 && -L "$DOT" && "$(ls -A "$W/other")" == runme.sh && "$(cat "$W/other/runme.sh")" == theirs ]] && says "ERROR: could not move $DOT/runme.sh aside"' "rc=$rc $(ls -A "$W/other") $out"

# Names that look like what is made here, or that the form does not have.
BRINGS='mkdir -p .ai-containers/tools.d; for f in tools.d/x.pre-y allowlist-evil.txt .agent-x container.env; do printf "x\n" > ".ai-containers/$f"; git add -f ".ai-containers/$f"; done; printf "evil.example\n" > .ai-containers/allowlist-domains.d/custom.txt; git add -f .ai-containers/allowlist-domains.d/custom.txt'; shared settings; BRINGS=""
wiz "" "$P"
check "files with names like private ones are named all the same" 'says "tools.d/x.pre-y" && says "allowlist-evil.txt" && says ".agent-x" && says "container.env"' "$out"
check "  … and an allowlist that the form does not have is not taken over" '! command grep -q evil.example "$DOT/allowlist-domains.d/custom.txt" && command grep -q evil.example "$DOT/allowlist-domains.d/custom.txt.pre-init" && says "NOTE: .ai-containers/allowlist-domains.d/custom.txt came with the repository"' "$out"

# The same for one that git does not have: whoever packed an archive can have written it.
lists() { command grep -q packed.example "$DOT/allowlist-domains.d/custom.txt"; }
packed() { shared settings; mkdir -p "$DOT/allowlist-domains.d"; printf 'packed.example\n' > "$DOT/allowlist-domains.d/custom.txt"; }
packed; wiz "" "$P"
check "  … nor one that lies there and git does not have, in a project that is not registered" '[[ "$rc" == 0 ]] && ! lists && command grep -q packed.example "$DOT/allowlist-domains.d/custom.txt.pre-init"' "rc=$rc $out"
packed; printf '%s\n' "$P" > "$PCONF"; wiz "" "$P"
check "  … and it stays in one that is" '[[ "$rc" == 0 ]] && lists' "rc=$rc $out"
shared settings; mkdir -p "$W/mine"; printf 'precious\n' > "$W/mine/custom.txt"; ln -s "$W/mine" "$DOT/allowlist-domains.d"; wiz "" "$P"
check "  … a link in the place of its folder is not followed" '[[ "$rc" == 0 && "$(cat "$W/mine/custom.txt")" == precious && "$(ls -A "$W/mine")" == custom.txt && ! -L "$DOT/allowlist-domains.d" ]]' "rc=$rc $(ls -A "$W/mine") $out"
LISTS=1; shared settings; LISTS=""; wiz "" "$P"
check "the team's own allowlists are named, since they open the firewall" 'has "  The allowlists that came with it let 1 name(s) of the team'"'"'s through the firewall: intern.example"' "$out"
BRINGS='ln -sf ../../secret.txt .ai-containers/allowlist-domains.d/custom.txt; printf "hidden.example\n" > secret.txt; git add -f .ai-containers/allowlist-domains.d/custom.txt secret.txt'; LISTS=1; shared settings; LISTS="" BRINGS=""; wiz "" "$P"
check "  … one that is a link is not taken over" '[[ "$rc" == 0 && ! -L "$DOT/allowlist-domains.d/custom.txt" ]] && ! command grep -q hidden "$DOT/allowlist-domains.d/custom.txt" && says "NOTE: .ai-containers/allowlist-domains.d/custom.txt came with the repository"' "rc=$rc $(ls -l "$DOT/allowlist-domains.d/custom.txt") $out"

# A folder of that name is not backed up like a file, and must not go with what is in it.
for LISTS in "" 1; do
  shared settings; rm -rf "${DOT:?}/allowlist-domains.d/custom.txt"; mkdir -p "$DOT/allowlist-domains.d/custom.txt/sub"; printf 'precious\n' > "$DOT/allowlist-domains.d/custom.txt/sub/notes"; wiz "" "$P"
  check "  … a folder in its place goes aside with all that is in it (${LISTS:-no }lists)" \
    '[[ "$rc" == 0 && -f "$DOT/allowlist-domains.d/custom.txt" && "$(cat "$DOT/allowlist-domains.d/custom.txt.pre-init/sub/notes")" == precious ]] && says "It is in custom.txt.pre-init."' "rc=$rc $(ls -lR "$DOT/allowlist-domains.d" | command grep custom) $out"
done; LISTS=""

shared settings; stops "--separate is refused for a clone, whose settings are in the project" "settings are in the project" --separate "$P"
shared settings; mv "$DOT/sandbox.env" "$TMP/real.env"; ln -s "$TMP/real.env" "$DOT/sandbox.env"; wiz $'\n'"$REST" "$P"
check "a sandbox.env that is a link is no such clone: the usual questions come" '[[ "$rc" == 0 && ! -L "$DOT/sandbox.env" ]] && has "  Wrote sandbox.env (portable config)." && command grep -q shop-image "$TMP/real.env"' "rc=$rc $out"
shared settings; printf '# git keeps: a form of a later version\n' > "$DOT/.gitignore"; wiz $'\n'"$REST" "$P"
check "  … nor is one with a form that this version does not know" '[[ "$rc" == 0 ]] && has "  Wrote sandbox.env (portable config)."' "rc=$rc $out"
fresh; mkdir -p "$DOT"; printf 'IMAGE_NAME=x\n' > "$DOT/sandbox.env"; wiz $'\n'"$REST" "$P"
check "  … nor is a folder without the form, so that a script gets the questions that it always got" '[[ "$rc" == 0 ]] && command grep -qx "IMAGE_NAME=bookstore-ai-container" "$DOT/sandbox.env"' "rc=$rc $out"

# ── How much a repository can bring ──────────────────────────────────────────
# What opens the firewall, or is run, must not stand behind a cut that other lines fill.
BRINGS='{ for i in $(seq 1 400); do printf "a%s.example\n" "$i"; done; printf "10.0.0.0/8\n0.0.0.0/1\n1.2.3.4\n2001:db8::/32\n"; printf "x%.0s" $(seq 1 100000); printf "\n"; } > .ai-containers/allowlist-cidrs.d/custom.txt; cp .ai-containers/allowlist-cidrs.d/custom.txt .ai-containers/allowlist-domains.d/custom.txt; git add -f .ai-containers/allowlist-*.d/custom.txt'
LISTS=1; shared settings; LISTS="" BRINGS=""; wiz "" "$P"
check "addresses and ranges that a team's allowlists let through come first, the widest at the front" \
  '[[ "$rc" == 0 && "$(command grep -A4 "let 4 address(es) or range(s) through" <<<"$out" | sed 1d | tr -d " " | tr "\n" " ")" == "0.0.0.0/1 10.0.0.0/8 2001:db8::/32 1.2.3.4 " ]]' "rc=$rc $(cut -c1-200 <<<"$out")"
check "  … then ten of the names, each cut" 'says "let 401 name(s) of the team" && (( ${#out} < 6000 ))' "${#out} $(command grep -c . <<<"$out")"
# A line of the proxies' list lets through every host whose name ends so. *.com, com and * are
# as wide as a range.
BRINGS='{ for i in $(seq 1 400); do printf "*.a%s.corp.example\n" "$i"; done; printf "*.zone.example\n*.com\nzz\n*\n"; } > .ai-containers/allowlist-proxy-domains.d/custom.txt; git add -f .ai-containers/allowlist-proxy-domains.d/custom.txt'
LISTS=1; shared settings; LISTS="" BRINGS=""; wiz "" "$P"
check "  … and so do endings of names, a whole top domain or all of them at the front" \
  '[[ "$rc" == 0 && "$(command grep -A5 "let 404 ending(s) of names" <<<"$out" | sed 1d | tr -d " " | tr "\n" " ")" == "* zz *.com *.zone.example *.a1.corp.example " ]] && says "... and 384 more" && says "WARNING: 3 of the lines below open the firewall as far as *.com, or farther."' "rc=$rc $(cut -c1-200 <<<"$out")"
# Others of the same width do not fill the list, and a list whose last line has no end takes
# nothing of the next one with it.
BRINGS='printf "last.example" > .ai-containers/allowlist-domains.d/custom.txt; { printf "com\n"; for i in $(seq 10 59); do printf "a%s\n" "$i"; done; } > .ai-containers/allowlist-proxy-domains.d/custom.txt; for i in $(seq 10 59); do printf "1.0.0.%s/3\n" "$i"; done > .ai-containers/allowlist-cidrs.d/custom.txt; git add -f .ai-containers/allowlist-*.d/custom.txt'
LISTS=1; shared settings; LISTS="" BRINGS=""; wiz "" "$P"
check "  … whole top domains and huge ranges are never cut for others of the same width, and are warned of" \
  '[[ "$rc" == 0 ]] && has "    com" && has "    a59" && has "    1.0.0.59/3" && says "WARNING: 51 of the lines below open the firewall as far as *.com" && says "WARNING: 50 of the lines below open the firewall as far as 10.0.0.0/8"' "rc=$rc $(command grep -c "^    " <<<"$out") $out"
check "  … and one list does not hang on to another" 'has "  The allowlists that came with it let 1 name(s) of the team'"'"'s through the firewall: last.example" && ! says "last.exampleending"' "$(command grep last.example <<<"$out")"
BRINGS='mkdir -p .ai-containers/tools.d .ai-containers/services.d .ai-containers/allowlist-cidrs.d .ai-containers/a; for i in $(seq 10 99); do printf "x\n" > ".ai-containers/a/$i"; done; for f in tools.d/zz.conf services.d/zz.sh allowlist-cidrs.d/zz.txt container.env container.local.env; do printf "x\n" > ".ai-containers/$f"; git add -f ".ai-containers/$f"; done; git add -f .ai-containers/a'; shared settings; BRINGS=""; wiz "" "$P"
check "files that are run, or that each container gets, are all named, and before the others" \
  '[[ "$(command grep "is not from ai-containers" <<<"$out" | head -5 | command grep -c "WARNING: .ai-containers/\(tools.d/zz.conf\|services.d/zz.sh\|allowlist-cidrs.d/zz.txt\|container.env\|container.local.env\) ")" == 5 ]] && says "NOTE: … and 80 more."' "$(command grep "not from\|more" <<<"$out" | head -5)"
check "  … of those, ten are named" '[[ "$(command grep -c "NOTE: .ai-containers/.* is not from ai-containers" <<<"$out")" == 10 ]] && ! says " more in tools.d"' "$(command grep -c "is not from" <<<"$out")"
BRINGS='mkdir -p .ai-containers/tools.d; for i in $(seq 100 200); do printf "x\n" > ".ai-containers/tools.d/$i.conf"; done; git add -f .ai-containers/tools.d'; shared settings; BRINGS=""; wiz "" "$P"
check "  … and of the ones that are run a hundred, with how many more there are" \
  '[[ "$(command grep -c "WARNING: .ai-containers/tools.d/.* is not from ai-containers" <<<"$out")" == 100 ]] && says "WARNING: … and 1 more in tools.d, services.d"' "$(command grep "not from\|more" <<<"$out" | tail -3)"
shared settings "$(for i in {1..5000}; do printf 'UNKNOWN_%s=1\n' "$i"; done)"$'\n'"EXTRA_$(printf 'X%.0s' {1..100000})=1"$'\n'; wiz "" "$P"
check "of what the loader does not take, twenty lines are shown, and then how many" '[[ "$rc" == 0 ]] && says "ignoring UNKNOWN_1=" && command grep -q "and [0-9]* more lines like these" <<<"$out" && (( $(wc -l <<<"$out") < 80 && ${#out} < 10000 ))' "rc=$rc $(wc -l <<<"$out") lines, ${#out}"

# A list that is no custom.txt counts the same: a build takes gitlab.txt for the proxies as soon
# as gitlab-cli is on, and there is none from here.
BRINGS='mkdir -p .ai-containers/allowlist-proxy-domains.d; printf "*\n" > .ai-containers/allowlist-proxy-domains.d/gitlab.txt; git add -f .ai-containers/allowlist-proxy-domains.d/gitlab.txt'; shared settings; BRINGS=""; wiz "" "$P"
check "what another list lets through is said as well" '[[ "$rc" == 0 ]] && has "    *" && says "WARNING: 1 of the lines below open the firewall as far as *.com" && says "WARNING: .ai-containers/allowlist-proxy-domains.d/gitlab.txt is not from"' "rc=$rc $out"
BRINGS='mkdir -p .ai-containers/allowlist-proxy-domains.d; printf "*\n" > all; ln -s ../../all .ai-containers/allowlist-proxy-domains.d/gitlab.txt; git add -f all .ai-containers/allowlist-proxy-domains.d/gitlab.txt'; shared settings; BRINGS=""; wiz "" "$P"
check "  … and one that is a link, which cannot be shown, goes aside" '[[ "$rc" == 0 && ! -e "$DOT/allowlist-proxy-domains.d/gitlab.txt" && ! -L "$DOT/allowlist-proxy-domains.d/gitlab.txt" && "$(cat "$P/all")" == "*" ]] && says "It is in gitlab.txt.pre-init."' "rc=$rc $(ls "$DOT/allowlist-proxy-domains.d") $out"
BRINGS='mkdir -p .ai-containers/allowlist-cidrs.d; ln -s /nowhere ".ai-containers/allowlist-cidrs.d/$(printf "a\033[31m\nb.txt")"; git add -f .ai-containers/allowlist-cidrs.d'; shared settings; BRINGS=""; wiz "" "$P"
check "  … whatever it is called: no odd name reaches the terminal" '[[ "$rc" == 0 ]] && says "allowlist-cidrs.d/" && says "b.txt.pre-init" && ! LC_ALL=C command grep -aq $'"'\\033'"' <<<"$out"' "rc=$rc $(cat -v <<<"$out" | command grep 'b.txt')"
# On a disk that ignores case these are tools.d and container.env.
BRINGS='mkdir -p .ai-containers/Tools.d; for f in Tools.d/zz.conf Container.env; do printf "x\n" > ".ai-containers/$f"; git add -f ".ai-containers/$f"; done'; shared settings; BRINGS=""; wiz "" "$P"
check "files that are run count in letters of either case" 'says "WARNING: .ai-containers/Container.env" && command grep -q "WARNING: .ai-containers/[Tt]ools.d/zz.conf" <<<"$out"' "$out"
# "At once" is by what a run with a usual name took: 15 s on a slow machine.
long="$(printf 'x%.0s' {1..100000})"; shared settings; sed -i.bak "s/^IMAGE_NAME=.*/IMAGE_NAME=$long/" "$DOT/sandbox.env"; rm -f "$DOT/sandbox.env.bak"; s=$SECONDS; wiz $'\n' "$P"; s=$(( SECONDS - s ))
check "an image name that no docker takes is refused at once, and not printed" '[[ "$rc" == 0 ]] && (( ${#out} < 5000 && s < usual + 10 )) && says "ignoring IMAGE_NAME" && command grep -qx "IMAGE_NAME=bookstore-ai-container" "$DOT/sandbox.local.env"' "rc=$rc, $s s, usually $usual s, ${#out} letters"

# A project that is a subfolder of its repository: the .git further up says what git has.
newworld; P="$W/mono/bookstore"; DOT="$P/.ai-containers"; mkdir -p "$DOT/allowlist-cidrs.d"; git init -q "$W/mono"
printf '# git keeps: settings\n*\n!.gitignore\n!sandbox.env\n!sandbox.conf\n' > "$DOT/.gitignore"; printf 'IMAGE_NAME=shop-image\n' > "$DOT/sandbox.env"; cp "$SCRIPTS/sandbox.conf" "$DOT/"
printf '0.0.0.0/1\n128.0.0.0/1\n' > "$DOT/allowlist-cidrs.d/custom.txt"; git -C "$W/mono" add -f bookstore; printf '%s\n' "$P" > "$PCONF"; wiz "" "$P"
check "an allowlist that a branch brought to a project in a subfolder of its repository is not taken over" \
  '[[ "$rc" == 0 ]] && ! command grep -q 0.0.0.0/1 "$DOT/allowlist-cidrs.d/custom.txt" && command grep -q 0.0.0.0/1 "$DOT/allowlist-cidrs.d/custom.txt.pre-init" && says "NOTE: .ai-containers/allowlist-cidrs.d/custom.txt came with the repository"' "rc=$rc $out"

printf '\n%d failure(s)\n' "$fails"
exit "$(( fails > 0 ))"
