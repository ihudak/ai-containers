#!/usr/bin/env bash
# shellcheck disable=SC1090  # project.sh is sourced from a computed path, on purpose
# shellcheck disable=SC2034,SC2088  # what ok() evaluates; a ~ that sandbox.local.env has as text
# project.sh: `mv` and the folder that containers work in — the project stays it
# (--keep-workdir), or is mounted beside the new one (--mount-old), the question, a setup
# that lies in a folder of its own already, and the way back.
# Hermetic: HOME and an engine copy live in a temp dir; docker is a logging fake
# (tests/lib-project-tool.sh, shared with the other tests/test-project-*.sh).
# shellcheck source=tests/lib-project-tool.sh
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib-project-tool.sh" \
  || { printf 'SCAFFOLD-FAILED: cannot load tests/lib-project-tool.sh\n'; exit 1; }
# The engine copy's project.sh, named in this file so tests/falsify/derive-targets.sh,
# which reads each file's own assignments, sees that this test runs it.
P="$ENG/project.sh"
cp -p "$REPO_DIR/project-init.sh" "$ENG/project-init.sh"   # emit_env_list, the real one

# mine [<sandbox.local.env text>]: the project dev/bookstore, with more in it than its setup;
# $N is the folder of the same name that it moves to
mine() {
  world; A="$W/dev/bookstore"; N="$W/dev/workspace/bookstore"; mkproj "$A" $'IMAGE_NAME=img-a\nSANDBOX_WORKDIR=..\n' "${1-}"
  printf 'hi\n' > "$A/README"; cp "$ENG/projects.conf" "$TMP/conf.before"; BEFORE="$(tree "$A/.ai-containers")"
}
tree() { ( cd "$1" && find . -type f -exec cksum {} + | LC_ALL=C sort -k3 ); }
lenv() { cat "$1/.ai-containers/sandbox.local.env" 2>/dev/null; }
senv() { cat "$1/.ai-containers/sandbox.env" 2>/dev/null; }
gets() { ( cd / && source "$P" && prj_env "$1/.ai-containers" "$2" ); }              # <root> <KEY>: as its launcher reads it
stayed() { [[ "$(tree "$A/.ai-containers")" == "$BEFORE" && ! -e "$N/.ai-containers" ]] && cmp -s "$ENG/projects.conf" "$TMP/conf.before"; }
NOTE='# The project that containers work in. These container files lie in a folder of their own.'
ELSEWHERE='# SANDBOX_WORKDIR is in sandbox.local.env, since these container files lie in a folder of their own.'

# ── --keep-workdir ───────────────────────────────────────────────────────────
mine
mvrun "$A" "$N" --keep-workdir --yes; rc=$?
ok "mv --keep-workdir moves the setup to a folder of the same name, and says there which project it is for" \
  eval '[[ "$rc" == 0 && ! -e "$A/.ai-containers" && "$(lenv "$N")" == "$NOTE"$'"'\\n'"'"SANDBOX_WORKDIR=$A" ]]'
ok "  … listing that" hasx "  works in    $A (SANDBOX_WORKDIR, as before)"
ok "  … with nothing about EXTRA_MOUNTS" lacks "EXTRA_MOUNTS"
ok "  … and what it wrote, with no word of a shell that sets nothing" \
  eval 'hasx "Wrote SANDBOX_WORKDIR=$A into $N/.ai-containers/sandbox.local.env." && lacks "your shell exports"'
# `..` in sandbox.env is the folder of the launcher from then on: a launch that lost the line in
# sandbox.local.env worked there, without a word.
ok "  … sandbox.env no longer says that it is where the container files lie, but where that stands" \
  eval '[[ "$(senv "$N")" == "IMAGE_NAME=img-a"$'"'\\n'"'"$ELSEWHERE" ]] && hasx "Took SANDBOX_WORKDIR=.. out of $N/.ai-containers/sandbox.env."'
ok "  … the folder is registered in the place of the project" eval '[[ "$(cat "$ENG/projects.conf")" == "$N" ]]'
ok "  … and the project keeps its files" eval '[[ "$(cat "$A/README")" == hi ]]'
mvrun "$N" "$A" --yes; rc=$?
ok "mv back into the project: it is the working folder by itself again" \
  eval '[[ "$rc" == 0 && "$(tree "$A/.ai-containers")" == "$BEFORE" && ! -e "$N" && "$(cat "$ENG/projects.conf")" == "$A" ]]'
ok "  … listing that" hasx "  works in    $A, where the container files are then (SANDBOX_WORKDIR goes)"

mine; mvrun "$A" "$N" --yes; rc=$?
ok "without an option, two folders of one name are refused as before, and the way is named" \
  eval '[[ "$rc" == 1 ]] && has_line "would both be mounted at /workspace/bookstore" && has_line "--keep-workdir" && stayed'
mine; mvrun "$A" "$W/box" --mount-old --yes; rc=$?
ok "mv --mount-old is what --yes alone does" \
  eval '[[ "$rc" == 0 && "$(lenv "$W/box")" == "EXTRA_MOUNTS=\"$A\"" ]] && lacks "works in"'
ok "  … and sandbox.env stays as it is, since containers work where the files lie" \
  eval '[[ "$(senv "$W/box")" == $'"'IMAGE_NAME=img-a\\nSANDBOX_WORKDIR=..'"' ]] && lacks "Took SANDBOX_WORKDIR"'
mine "SANDBOX_WORKDIR=$W/dev/bookstore"$'\n'; mvrun "$A" "$W/box" --yes; rc=$?
ok "  … and so it is for a project that names itself as its working folder: that line goes" \
  eval '[[ "$rc" == 0 && "$(lenv "$W/box")" == "EXTRA_MOUNTS=\"$A\"" ]]'

OWN=$'# mine\nEXTRA_MOUNTS="\n  /x/one\n  /x/two:ro\n"\nSANDBOX_WORKDIR=..\nSANDBOX_MODE=restricted\n'
mine "$OWN"; mvrun "$A" "$N" --keep-workdir --yes; rc=$?
ok "mv --keep-workdir changes that one line of a sandbox.local.env" \
  eval '[[ "$rc" == 0 && "$(lenv "$N")" == "$(printf "# mine\nEXTRA_MOUNTS=\"\n  /x/one\n  /x/two:ro\n\"\n%s\nSANDBOX_WORKDIR=%s\nSANDBOX_MODE=restricted\n" "$NOTE" "$A")" ]]'
world; A="$W/dev/book store"; N="$W/box"; mkproj "$A"; printf 'hi\n' > "$A/README"
mvrun "$A" "$N" --keep-workdir --yes; rc=$?
ok "mv --keep-workdir takes a project with a blank in its name, which cannot be mounted beside" \
  eval '[[ "$rc" == 0 && "$(gets "$N" SANDBOX_WORKDIR)" == "$A" ]]'
mine; printf '# mine\nSANDBOX_WORKDIR=..\nIMAGE_NAME=img-a\n' > "$A/.ai-containers/sandbox.env"; mvrun "$A" "$N" --keep-workdir --yes; rc=$?
ok "  … the rest of sandbox.env stays, each line in its place" \
  eval '[[ "$rc" == 0 && "$(senv "$N")" == "# mine"$'"'\\n'"'"$ELSEWHERE"$'"'\\nIMAGE_NAME=img-a'"' ]]'
mine; printf 'IMAGE_NAME=img-a\n' > "$A/.ai-containers/sandbox.env"; mvrun "$A" "$N" --keep-workdir --yes; rc=$?
ok "  … and one that does not say it is not changed" eval '[[ "$rc" == 0 && "$(senv "$N")" == IMAGE_NAME=img-a ]] && lacks "Took SANDBOX_WORKDIR"'
mine; rm "$A/.ai-containers/sandbox.env"; mvrun "$A" "$N" --keep-workdir --yes; rc=$?
ok "  … nor is one made" eval '[[ "$rc" == 0 && ! -e "$N/.ai-containers/sandbox.env" ]] && lacks "Took SANDBOX_WORKDIR"'
mine; mv "$A/.ai-containers/sandbox.env" "$TMP/theirs.env"; ln -s "$TMP/theirs.env" "$A/.ai-containers/sandbox.env"; BEFORE="$(tree "$A/.ai-containers")"
mvrun "$A" "$N" --keep-workdir --yes; rc=$?
ok "  … and where it is a link, nothing is moved" \
  eval '[[ "$rc" == 1 ]] && has_line "sandbox.env is a link" && has_line "Nothing was changed" && stayed && [[ "$(cat "$TMP/theirs.env")" == *SANDBOX_WORKDIR=.. ]]'
# Containers do not work in the new folder then, so it takes no name among their mounts, and an
# entry for it is a mount like any other.
mine $'EXTRA_MOUNTS=/x/box\n'; mvrun "$A" "$W/box" --keep-workdir --yes; rc=$?
ok "mv --keep-workdir to a folder that is called as a mount is" eval '[[ "$rc" == 0 && "$(gets "$W/box" EXTRA_MOUNTS)" == /x/box ]]'
mine $'EXTRA_MOUNTS=/x/box\n'; mvrun "$A" "$W/box" --yes; rc=$?
ok "  … which without the option is refused, and is not said to come of the project beside" \
  eval '[[ "$rc" == 1 ]] && has_line "would both be mounted at /workspace/box" && lacks "--keep-workdir" && stayed && [[ ! -e "$W/box/.ai-containers" ]]'
mine "EXTRA_MOUNTS=$W/dev/workspace/bookstore"$'\n'; mkdir -p "$N"; mvrun "$A" "$N" --keep-workdir --yes; rc=$?
ok "  … and an entry for the new folder itself stays" eval '[[ "$rc" == 0 && "$(gets "$N" EXTRA_MOUNTS)" == "$N" ]] && lacks "EXTRA_MOUNTS -"'

# ── What is refused ──────────────────────────────────────────────────────────
refuses() {   # <what> <words> <argument>…
  local what="$1" words="$2" rc; shift 2; mvrun "$@"; rc=$?
  ok "$what" eval '[[ "$rc" == 1 ]] && has_line "$words" && stayed'
}
mine; refuses "mv refuses both options" "only one of them" "$A" "$N" --keep-workdir --mount-old --yes
mine; refuses "mv --keep-workdir refuses a folder in the project, where an agent could write it" "lies in" "$A" "$A/box" --keep-workdir --yes
mine; refuses "  … and one that holds the project" "holds" "$A" "$W/dev" --keep-workdir --yes
for odd in $'two\nlines' $'odd\r' $'end\n'; do
  mine; refuses "mv refuses a folder with a line break in its name, or a CR at its end: projects.conf has one line for each" "projects.conf cannot hold" "$A" "$W/$odd" --yes
done
# A path from the folder that one is in has that one's name in it, and a whole path has not.
mine; ( cd "$W/dev" && bash "$P" mv "$A" workspace/bookstore --keep-workdir --yes ) > "$TMP/out" 2>&1 < /dev/null; rc=$?
ok "mv takes a path from the folder that one is in" eval '[[ "$rc" == 0 && -f "$N/.ai-containers/sandbox.env" && ! -e "$A/.ai-containers" && "$(cat "$ENG/projects.conf")" == "$N" ]]'
mine; mkdir -p "$W/two"$'\n'"lines"; ( cd "$W/two"$'\n'"lines" && bash "$P" mv "$A" box --keep-workdir --yes ) > "$TMP/out" 2>&1 < /dev/null; rc=$?
ok "  … and refuses one from a folder with a line break in its name" eval '[[ "$rc" != 0 ]] && stayed && has_line "projects.conf cannot hold"'
mine; mkdir -p "$W/two"$'\n'"lines"; ( cd "$W/two"$'\n'"lines" && bash "$P" mv "$A" "$N" --keep-workdir --yes ) > "$TMP/out" 2>&1 < /dev/null; rc=$?
ok "  … but not a whole path that is given there" eval '[[ "$rc" == 0 && -f "$N/.ai-containers/sandbox.env" && ! -e "$A/.ai-containers" ]]'
mine; rm "$A/README"; refuses "  … and a project that holds nothing but its container files" "holds nothing else" "$A" "$N" --keep-workdir --yes
mine; mkdir -p "$N"; mv "$A/.ai-containers" "$N/"; rm -r "${A:?}"; mvrun "$A" "$N" --keep-workdir --yes; rc=$?
ok "  … and one that is gone, where the setup was moved by hand" \
  eval '[[ "$rc" == 1 && -z "$(lenv "$N")" ]] && has_line "$A is not there, so no container can go on working in it" && cmp -s "$ENG/projects.conf" "$TMP/conf.before"'
# By its text it lies in what moves, though a link there leads out: after the move there is no
# such path any more.
mine; mkdir "$W/else"; ln -s "$W/else" "$A/.ai-containers/out"; refuses "mv refuses a folder behind a link in the setup that moves" "which is what moves" "$A" "$A/.ai-containers/out/box" --yes
# What nothing but proj_holds sees, a second path to the setup, on a machine that has none.
mine; ( cd "$TMP" && source "$P" && proj_holds() { [[ "$1 $2" == "$A/.ai-containers $N" ]]; } && cmd_mv "$A" "$N" --keep-workdir --yes ) > "$TMP/out" 2>&1 < /dev/null; rc=$?
ok "  … and one that is in it by a second path" eval '[[ "$rc" == 1 ]] && has_line "which is what moves" && stayed'

# The new sandbox.local.env is tried before anything moves. What cannot be written there ends it.
linked() { mv "$A/.ai-containers/sandbox.local.env" "$TMP/theirs" 2>/dev/null || printf '%s\n' "${1:-}" > "$TMP/theirs"; ln -s "$TMP/theirs" "$A/.ai-containers/sandbox.local.env"; BEFORE="$(tree "$A/.ai-containers")"; }
mine; linked SANDBOX_MODE=open; refuses "mv --keep-workdir refuses a sandbox.local.env that is a link" "sandbox.local.env is a link" "$A" "$N" --keep-workdir --yes
mine "EXTRA_MOUNTS=$W/box"$'\n'; linked; mkdir "$W/box"; refuses "  … and so does mv where an entry of it is to go" "EXTRA_MOUNTS is not changed in it" "$A" "$W/box" --yes
mine $'REPOS="\n  app:ro\n'; refuses "  … and one whose list has no end, in which the new line would be lost" "would not read back as written" "$A" "$N" --keep-workdir --yes
mv "$ENG/project-init.sh" "$TMP/init.away"; mine; refuses "  … and where the engine has no project-init.sh to write it with" "project-init.sh could not be loaded" "$A" "$N" --keep-workdir --yes
mv "$TMP/init.away" "$ENG/project-init.sh"
for how in 1 0; do
  mine; printf '#!/bin/sh\nexit %s\n' "$how" > "$TMP/bin/mktemp"; chmod +x "$TMP/bin/mktemp"; hash -r
  none="ERROR: no temporary folder can be made (TMPDIR: ${TMPDIR:-not set});" file="$A/.ai-containers/sandbox.local.env"
  refuses "  … and where no temporary folder can be made, which is said (mktemp ends with $how, and says nothing)" "$none SANDBOX_WORKDIR is not changed in $file." "$A" "$N" --keep-workdir --yes
  refuses "    … nor the project mounted beside then" "$none $A is not added to $file." "$A" "$W/box" --mount-old --yes
  # With no such folder there is none to read into or write to: not / either.
  for call in "prj_env_change|$none SANDBOX_WORKDIR is not changed in $file.|SANDBOX_WORKDIR /x" "prj_add_mount|$none /x is not added to $file.|/x write" "_prj_launcher_anew||x check"; do
    IFS='|' read -r f words args <<<"$call"
    # shellcheck disable=SC2086  # its words are the arguments
    said="$( ( cd "$TMP" && source "$P" && _prj_load_init && "$f" "$A/.ai-containers" $args ) 2>&1 )"; rc=$?
    ok "    … by then $f has touched nothing" eval '[[ "$rc" != 0 && "$said" == "$words" ]]'
  done
  rm -f "$TMP/bin/mktemp"; hash -r
done

# A folder can have a second path that no link explains: a Mac's /System/Volumes/Data, or a
# bind mount. By the text such a one lies outside.
if [[ "$OSTYPE" == darwin* && -d "/System/Volumes/Data$W" ]]; then
  mine; refuses "  … also by the second path that a Mac has for each folder" "lies in" "$A" "/System/Volumes/Data$A/box" --keep-workdir --yes
elif [[ "$OSTYPE" == linux* ]] && unshare -Urm true 2>/dev/null; then
  # shellcheck disable=SC2016  # expanded by the bash in the namespace
  mine; mkdir "$W/second"; ( cd / && unshare -Urm bash -c 'mount --bind "$1" "$2" && exec bash "$3" mv "$1" "$2/box" --keep-workdir --yes' _ "$A" "$W/second" "$P" ) > "$TMP/out" 2>&1 < /dev/null; rc=$?
  ok "  … also by the second path that a bind mount gives it" eval '[[ "$rc" == 1 ]] && has_line "lies in" && stayed'
else printf 'SKIP: a second path to the project (no user namespaces here)\n'; fi

# ── The question ─────────────────────────────────────────────────────────────
Q='Containers work in'
mine; asked $'1\ny' mv "$A" "$N"
ok "at a terminal mv asks where containers work then, and 1 is that they stay in the project" \
  eval '[[ "$ASKED" == 0 && "$(gets "$N" SANDBOX_WORKDIR)" == "$A" ]] && has_line "$Q $A now. After the move they can"'
mine; asked $'2\ny' mv "$A" "$W/box"
ok "  … 2 mounts the project beside" eval '[[ "$ASKED" == 0 && "$(lenv "$W/box")" == "EXTRA_MOUNTS=\"$A\"" ]] && has_line "$Q"'
mine; asked $'1\nn' mv "$A" "$N"
ok "  … and nothing has changed where the last question gets a no" eval '[[ "$ASKED" == 1 ]] && stayed'
mine; asked $'\004' mv "$A" "$N"
ok "  … nor where the input ends at the first" eval '[[ "$ASKED" == 1 ]] && has_line "Nothing was changed." && stayed'
mine; asked 'y' mv "$A" "$N" --keep-workdir
ok "  … it is not asked with an option" eval '[[ "$ASKED" == 0 ]] && lacks "$Q"'
mine; asked 'y' mv "$A" "$W/box" --mount-old
ok "  … nor with the other" eval '[[ "$ASKED" == 0 && "$(lenv "$W/box")" == "EXTRA_MOUNTS=\"$A\"" ]] && lacks "$Q"'
mine; rm "$A/README"; asked 'y' mv "$A" "$N"
ok "  … nor where the folder holds nothing else, and goes" eval '[[ "$ASKED" == 0 && ! -e "$A" ]] && lacks "$Q"'
mine; asked 'y' mv "$A" "$W/dev"
ok "  … nor where the new folder holds the project, which containers then see in it" \
  eval '[[ "$ASKED" == 0 && -d "$W/dev/.ai-containers" && -z "$(lenv "$W/dev")" ]] && lacks "$Q"'

# ── A setup that lies in a folder of its own ─────────────────────────────────
# apart [<value of SANDBOX_WORKDIR>] [<more of sandbox.local.env>]
apart() {
  world; A="$W/dev/workspace/bookstore"; PR="$W/dev/bookstore"; mkdir -p "$PR"; printf 'hi\n' > "$PR/README"
  mkproj "$A" $'IMAGE_NAME=img-a\n' "SANDBOX_WORKDIR=${1:-$PR}"$'\n'"${2-}"; cp "$ENG/projects.conf" "$TMP/conf.before"; BEFORE="$(tree "$A/.ai-containers")"; N="$W/other/box"
}
apart; mvrun "$A" "$N" --yes; rc=$?
ok "a setup in a folder of its own moves to another, and goes on with its project" \
  eval '[[ "$rc" == 0 && "$(tree "$N/.ai-containers")" == "$BEFORE" && ! -e "$A" && "$(cat "$ENG/projects.conf")" == "$N" ]]'
ok "  … listing that" hasx "  works in    $PR (SANDBOX_WORKDIR, as before)"
apart; printf 'notes\n' > "$A/notes"; asked 'y' mv "$A" "$N"
ok "  … the folder it leaves is not mounted, which no container saw, and nothing is asked" \
  eval '[[ "$ASKED" == 0 && -f "$A/notes" && "$(tree "$N/.ai-containers")" == "$BEFORE" ]] && lacks "EXTRA_MOUNTS" && lacks "$Q"'
ln -sfn "$W" "$HOME/w"; apart '~/w/dev/bookstore'; mvrun "$A" "$N" --yes; rc=$?
ok "  … also where the project is written with ~" eval '[[ "$rc" == 0 && "$(lenv "$N")" == "SANDBOX_WORKDIR=~/w/dev/bookstore" ]]'
apart '~/w/dev/bookstore'; mvrun "$A" "$PR" --yes; rc=$?; rm -f "$HOME/w"
ok "  … and back into it" eval '[[ "$rc" == 0 && -z "$(lenv "$PR")" && -f "$PR/.ai-containers/runme.sh" && ! -e "$A" ]]'
apart "" $'SANDBOX_MODE=open\n'; mvrun "$A" "$PR" --yes; rc=$?
ok "back into the project, the rest of sandbox.local.env stays" eval '[[ "$rc" == 0 && "$(lenv "$PR")" == SANDBOX_MODE=open ]]'
# sandbox.env of a folder of its own does not say where containers work (project-init.sh). Back in
# the project it has to: with the line gone from sandbox.local.env, a launch had no project at all.
# In sandbox.env, which git can keep for the team, and not in this machine's file.
apart; printf 'IMAGE_NAME=img-a\n%s\n# mine\n' "$ELSEWHERE" > "$A/.ai-containers/sandbox.env"; mvrun "$A" "$PR" --yes; rc=$?
ok "  … and sandbox.env says from then on that containers work there" \
  eval '[[ "$rc" == 0 && "$(senv "$PR")" == $'"'IMAGE_NAME=img-a\\n# mine\\nSANDBOX_WORKDIR=..'"' && "$(gets "$PR" SANDBOX_WORKDIR)" == "$(phys "$PR")" ]]'
ok "  … which is said" hasx "Wrote SANDBOX_WORKDIR=.. into $PR/.ai-containers/sandbox.env."
apart; printf 'IMAGE_NAME=img-a\nSANDBOX_WORKDIR=..\n' > "$A/.ai-containers/sandbox.env"; mvrun "$A" "$PR" --yes; rc=$?
ok "  … where it does already, it stays as it is, and nothing is said" \
  eval '[[ "$rc" == 0 && "$(senv "$PR")" == $'"'IMAGE_NAME=img-a\\nSANDBOX_WORKDIR=..'"' ]] && lacks "Wrote SANDBOX_WORKDIR"'
apart; printf 'IMAGE_NAME=img-a\nSANDBOX_WORKDIR=/gone\n' > "$A/.ai-containers/sandbox.env"; mvrun "$A" "$PR" --yes; rc=$?
ok "  … and a path there, which no launch takes from that file, gives way to it" \
  eval '[[ "$rc" == 0 && "$(senv "$PR")" == $'"'IMAGE_NAME=img-a\\nSANDBOX_WORKDIR=..'"' ]]'
apart; mvrun "$A" "$N" --yes; rc=$?
ok "  … and to another folder of its own, nothing is written there" eval '[[ "$rc" == 0 && "$(senv "$N")" == IMAGE_NAME=img-a ]]'
apart; mv "$A/.ai-containers/sandbox.env" "$TMP/theirs.env"; ln -s "$TMP/theirs.env" "$A/.ai-containers/sandbox.env"; BEFORE="$(tree "$A/.ai-containers")"
refuses "  … nor back into it where sandbox.env is a link, and cannot say so" "sandbox.env is a link" "$A" "$PR" --yes
apart; rm "$A/.ai-containers/sandbox.env"; mvrun "$A" "$PR" --yes; rc=$?
ok "  … and no sandbox.env is made where there was none" eval '[[ "$rc" == 0 && ! -e "$PR/.ai-containers/sandbox.env" && -z "$(lenv "$PR")" ]]'
world; A="$W/dev/bookstore"; mkproj "$A" $'IMAGE_NAME=img-a\n' "SANDBOX_WORKDIR=$A"$'\n'; printf 'hi\n' > "$A/README"; mvrun "$A" "$W/box" --mount-old --yes; rc=$?
ok "a project that names itself by its path, and by nothing else, works in the new folder after --mount-old" \
  eval '[[ "$rc" == 0 && "$(gets "$W/box" SANDBOX_WORKDIR)" == "$(phys "$W/box")" && "$(lenv "$W/box")" == "EXTRA_MOUNTS=\"$A\"" ]]'
apart; refuses "a setup of its own folder is not moved into its project further down" "lies in" "$A" "$PR/box" --yes
apart; refuses "  … nor to a folder that holds the project" "holds" "$A" "$W/dev" --yes
apart; rm -r "${PR:?}"; refuses "  … nor into it while it is not there, as on a drive that is not mounted" "lies in" "$A" "$PR/box" --yes
apart "$W/gone/shop"; refuses "  … nor to a folder that would hold it, where neither is there" "holds" "$A" "$W/gone" --yes
apart; linked; refuses "  … nor back into it where the line cannot be taken out of its sandbox.local.env" "SANDBOX_WORKDIR is not changed in it" "$A" "$PR" --yes
apart; refuses "  … --mount-old is refused for it" "in $PR already" "$A" "$N" --mount-old --yes
apart; mvrun "$A" "$N" --keep-workdir --yes; rc=$?
ok "  … and --keep-workdir says what happens anyway" eval '[[ "$rc" == 0 && "$(tree "$N/.ai-containers")" == "$BEFORE" ]]'
apart; mkdir -p "$N"; mv "$A/.ai-containers" "$N/.ai-containers"; rmdir "$A"; mvrun "$A" "$N" --yes; rc=$?
ok "one that was moved by hand is finished without a question" eval '[[ "$rc" == 0 && "$(tree "$N/.ai-containers")" == "$BEFORE" && "$(cat "$ENG/projects.conf")" == "$N" ]] && lacks "it holds nothing else"'
apart @app; refuses "a repo volume as the working folder is refused as before" "SANDBOX_WORKDIR=@app" "$A" "$N" --yes

# ── There and back with the project mounted beside ───────────────────────────
mine; mvrun "$A" "$W/box" --mount-old --yes; mvrun "$W/box" "$A" --yes; rc=$?
ok "back into a project that was mounted beside: its entry goes, and the setup is as it was" \
  eval '[[ "$rc" == 0 && "$(tree "$A/.ai-containers")" == "$BEFORE" && ! -e "$A/.ai-containers/sandbox.local.env" && ! -e "$W/box" && "$(cat "$ENG/projects.conf")" == "$A" ]]'
ok "  … listing that" hasx "  EXTRA_MOUNTS - $A (the working folder again)"
mine $'EXTRA_MOUNTS=/x/one\n'; mvrun "$A" "$W/box" --mount-old --yes; mvrun "$W/box" "$A" --yes; rc=$?
ok "  … another entry stays" eval '[[ "$rc" == 0 && "$(gets "$A" EXTRA_MOUNTS)" == /x/one ]]'
mine; mvrun "$A" "$W/box" --mount-old --yes; printf 'EXTRA_MOUNTS="%s"\n' "$W/dev" > "$W/box/.ai-containers/sandbox.local.env"
mvrun "$W/box" "$A" --yes; rc=$?
ok "  … and so does one for a folder that holds the project" eval '[[ "$rc" == 0 && "$(gets "$A" EXTRA_MOUNTS)" == "$W/dev" ]] && lacks "EXTRA_MOUNTS -"'

# ── Cut short, and run again ─────────────────────────────────────────────────
# The command that is printed has to give what this run was to give: with --yes alone, the
# second run would take a setup that was moved by hand, and mount the project beside.
again() { grep -o './project.sh mv [^;(]*' "$TMP/out" | sed 's/ again.*//' | tail -1; }
finishes() {  # <what>: the printed command, run as it is with --yes, finishes with the project as working folder
  local cmd; cmd="$(again)"
  ( cd "$ENG" && eval "$cmd --yes" ) > "$TMP/out2" 2>&1 < /dev/null; local rc2=$?
  ok "$1" eval '[[ "$cmd" == *" --keep-workdir"* && "$rc2" == 0 && "$(lenv "$N")" == "$NOTE"$'"'\\n'"'"SANDBOX_WORKDIR=$A" && "$(cat "$ENG/projects.conf")" == "$N" && ! -e "$A/.ai-containers" ]]'
}
fake_mktemp
mine; FAKE_MKTEMP_BAD='.sandbox.local.env.*' FAKE_MKTEMP_HOW=dir mvrun "$A" "$N" --keep-workdir --yes; rc=$?
rm -f "$TMP/bin/mktemp"; hash -r
ok "mv --keep-workdir that cannot write the line ends with 1, after the move" eval '[[ "$rc" == 1 && -d "$N/.ai-containers" && "$(cat "$ENG/projects.conf")" == "$A" ]]'
finishes "  … and the command that it prints finishes it"
# sandbox.env is written first, out of the project and back into it: the line in
# sandbox.local.env is as it was then, and the registry too.
fake_mktemp
mine; FAKE_MKTEMP_BAD='.sandbox.env.*' FAKE_MKTEMP_HOW=dir mvrun "$A" "$N" --keep-workdir --yes; rc=$?
rm -f "$TMP/bin/mktemp"; hash -r
ok "  … so does one that cannot take SANDBOX_WORKDIR=.. out of sandbox.env" \
  eval '[[ "$rc" == 1 && -d "$N/.ai-containers" && -z "$(lenv "$N")" && "$(cat "$ENG/projects.conf")" == "$A" ]] && has_line "sandbox.env still says that containers work in $N"'
finishes "  … and the command that it prints finishes it"
fake_mktemp
apart; FAKE_MKTEMP_BAD='.sandbox.env.*' FAKE_MKTEMP_HOW=dir mvrun "$A" "$PR" --yes; rc=$?
rm -f "$TMP/bin/mktemp"; hash -r
ok "  … and mv back into the project that cannot write it there" \
  eval '[[ "$rc" == 1 && -d "$PR/.ai-containers" && "$(lenv "$PR")" == "SANDBOX_WORKDIR=$PR" && "$(cat "$ENG/projects.conf")" == "$A" ]] && has_line "does not say yet that containers work in the project"'
( cd "$ENG" && eval "$(again) --yes" ) > "$TMP/out2" 2>&1 < /dev/null; rc=$?
ok "  … which the command that it prints finishes as well" \
  eval '[[ "$rc" == 0 && -z "$(lenv "$PR")" && "$(senv "$PR")" == $'"'IMAGE_NAME=img-a\\nSANDBOX_WORKDIR=..'"' && "$(cat "$ENG/projects.conf")" == "$PR" ]]'
cat > "$TMP/bin/mv" <<'MV'
#!/usr/bin/env bash
"$REAL_MV" "$@"; rc=$?
if [[ -n "${CUT:-}" && "${!#}" == "$CUT" ]]; then kill -TERM "$PPID"; fi
exit "$rc"
MV
REAL_MV="$(PATH="${PATH#"$TMP/bin:"}" command -v mv)"; export REAL_MV; chmod +x "$TMP/bin/mv"; hash -r
mine; CUT="$N/.ai-containers" mvrun "$A" "$N" --keep-workdir --yes; rc=$?
rm -f "$TMP/bin/mv"; hash -r
ok "mv --keep-workdir interrupted right after the move ends with 143" eval '[[ "$rc" == 143 && -d "$N/.ai-containers" ]]'
finishes "  … and so does the one of an interrupt"

# ── The sets of copies ───────────────────────────────────────────────────────
# With SANDBOX_COPIES=on the working folder is copied by itself, so there is nothing to mark
# :copy: the record of each copy names the project, which has not moved.
withsets() { mine $'SANDBOX_COPIES=on\n'; PA="$(phys "$A")"; mkset "$A" 1 "$PA"; mkset "$A" 3 "$PA"; }
# goes_on <root> <copy>: the next launch from there takes set 3, and gets the copy that was in it
goes_on() {
  local got
  got="$(launch "$1" 'copies_pick 3; copies_ensure 3 "$1" /workspace/x; printf "%s|%s" "$COPIES_NEW" "$COPIES_PATH"; copies_release' "$PA")"
  [[ "$got" == "|$2" && -f "$2/file" ]] || { printf '  got: %s (%s)\n' "$got" "$(cat "$TMP/launch.err")"; return 1; }
}
withsets; mvrun "$A" "$N" --keep-workdir --yes; rc=$?
ok "mv --keep-workdir takes the sets of copies along, and marks nothing :copy" \
  eval '[[ "$rc" == 0 && "$(cat "$COP/bookstore/.sets/project")" == "$(phys "$N")/.ai-containers" && "$(cat "$COP/bookstore/.sets/3/original.bookstore")" == "$PA" ]] && lacks ":copy"'
ok "  … the next launch from there goes on in the same copy" goes_on "$N" "$COP/bookstore/3/bookstore"
mvrun "$N" "$A" --yes; rc=$?
ok "  … and so does the one after the way back" eval '[[ "$rc" == 0 ]] && goes_on "$A" "$COP/bookstore/3/bookstore"'
withsets; mvrun "$A" "$W/box" --keep-workdir --yes; rc=$?
ok "  … also where the folder of the sets gets another name" eval '[[ "$rc" == 0 && ! -e "$COP/bookstore" ]] && goes_on "$W/box" "$COP/box/3/bookstore"'
withsets; mvrun "$A" "$W/box" --mount-old --yes; mvrun "$W/box" "$A" --yes; rc=$?
ok "back from beside, the mark :copy goes with the entry" eval '[[ "$rc" == 0 && "$(lenv "$A")" == SANDBOX_COPIES=on ]] && hasx "  EXTRA_MOUNTS - $A:copy (the working folder again)" && goes_on "$A" "$COP/bookstore/3/bookstore"'
mine; printf 'EXTRA_MOUNTS=%s:copy\n' "$A" > "$TMP/l"; mkdir -p "$W/box"; mv "$A/.ai-containers" "$W/box/"; cp "$TMP/l" "$W/box/.ai-containers/sandbox.local.env"; printf '%s\n' "$W/box" > "$ENG/projects.conf"
mvrun "$W/box" "$A" --yes; rc=$?
ok "  … with a warning where nothing else asks for copies" eval '[[ "$rc" == 0 ]] && has_line "SANDBOX_COPIES=on in sandbox.local.env; without it they work in the folder itself"'

# ── What git has of it ───────────────────────────────────────────────────────
if command -v git >/dev/null; then
  source "$TESTS_HERE/lib-git-config.sh"; git_config_isolate "$TMP/gitconfig" || fail "SCAFFOLD: git_config_isolate"
  G() { git -c user.name=t -c user.email=t@example.invalid -C "$A" "$@"; }
  mine; G init -q . && G add -A && G commit -qm one || fail "SCAFFOLD: git"
  mvrun "$A" "$N" --keep-workdir --yes; rc=$?
  ok "mv says beforehand what happens to files that git has" \
    eval '[[ "$rc" == 0 ]] && hasx "  git         has these files: they show as deleted in $A, and go at everybody else'"'"'s next pull once you commit that"'
  ok "  … and to look at the settings and hooks of that repository before one runs git there" has_line "cat -v $A/.git/config; ls -l $A/.git/hooks"
  cmds="$(grep -E '^  git -C ' "$TMP/out")"
  ( cd / && export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.invalid GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.invalid; eval "$cmds" ) > "$TMP/git.out" 2>&1
  ok "  … and the two commands that it prints commit that, and nothing else" \
    eval '[[ "$(wc -l <<<"$cmds" | tr -d " ")" == 2 && -z "$(G status --porcelain)" && "$(G ls-files)" == README ]]'
  ok "mv of a project that git has nothing of says nothing of it" eval 'mine; mvrun "$A" "$N" --keep-workdir --yes; lacks "  git  "'

  # Which folder containers work in is this person's word. One that a branch brought (git add
  # -f of sandbox.local.env) would become it by the move, out of git's sight.
  mkdir -p "$TMP/mine"; mine "SANDBOX_WORKDIR=$TMP/mine"$'\n'; G init -q . && G add -f .ai-containers/sandbox.local.env || fail "SCAFFOLD: git"
  refuses "mv refuses a working folder that git has, which came with a branch perhaps" "git has" "$A" "$N" --yes
  mkdir -p "$N"; mv "$A/.ai-containers" "$N/"; mvrun "$A" "$N" --yes; rc=$?
  ok "  … also once the setup was moved out by hand" eval '[[ "$rc" == 1 ]] && has_line "git has" && cmp -s "$ENG/projects.conf" "$TMP/conf.before"'
  # It says more than that folder: what is mounted, as whom, and which volumes. So it is the
  # file that counts, whatever is in it.
  for what in "EXTRA_MOUNTS=$TMP/mine" SANDBOX_UID=1234 REPOS=x:rw '# a comment'; do
    mine "$what"$'\n'; G init -q . && G add -f .ai-containers/sandbox.local.env || fail "SCAFFOLD: git"
    refuses "  … and every other sandbox.local.env that git has (${what%%=*})" "git has that file" "$A" "$N" --keep-workdir --yes
  done
  mine $'SANDBOX_MODE=open\n'; git init -q "$W/r"; ln -s "$W/r/.git" "$W/.git"
  refuses "  … one of which that cannot be told, too, with the reason" "cannot be told, at $(phys "$W"): its .git is a link" "$A" "$N" --keep-workdir --yes
  ok "  … saying that its lines go into the file that mv writes" has_line "add its lines to the sandbox.local.env at the new place"
  asked $'n' mv "$A" "$N" --keep-workdir
  ok "  … at a terminal it is asked then, with what it sets, and no stops" eval '[[ "$ASKED" == 1 ]] && has_line "It sets: SANDBOX_MODE" && has_line "Is that file yours?" && stayed'
  asked $'y\ny' mv "$A" "$N" --keep-workdir
  ok "  … and yes moves it, with its lines and the one that mv writes" eval '[[ "$ASKED" == 0 && "$(gets "$N" SANDBOX_MODE)" == open && "$(gets "$N" SANDBOX_WORKDIR)" == "$A" ]]'
  rm "$W/.git"
  mine $'SANDBOX_MODE=open\n'; G init -q . && G add -f .ai-containers/sandbox.local.env || fail "SCAFFOLD: git"; asked $'y\ny' mv "$A" "$N" --keep-workdir
  ok "  … but where git has it nobody is asked" eval '[[ "$ASKED" == 1 ]] && lacks "Is that file yours?" && stayed'
  mine $'SANDBOX_MODE=open\n'; G init -q . && G add -f .ai-containers/sandbox.local.env; git init -q "$W/r"; mkdir "$A/.ai-containers/.git"; ln -s "$W/r/.git/HEAD" "$A/.ai-containers/.git/commondir"
  asked $'y\ny' mv "$A" "$N" --keep-workdir
  ok "  … also where something that cannot be read lies before the repository that has it" eval '[[ "$ASKED" == 1 ]] && has_line "git has that file" && lacks "Is that file yours?"'
  mine $'SANDBOX_MODE=open\n'; G init -q . && G add -f .ai-containers/sandbox.local.env || fail "SCAFFOLD: git"; mkdir -p "$N"; mv "$A/.ai-containers" "$N/"; git init -q "$W/r"; ln -s "$W/r/.git" "$W/dev/workspace/.git"
  asked $'y\ny' mv "$A" "$N" --keep-workdir
  ok "  … and where it cannot be told of the new place, but git has it at the old one" \
    eval '[[ "$ASKED" == 1 ]] && has_line "git has that file" && lacks "Is that file yours?" && cmp -s "$ENG/projects.conf" "$TMP/conf.before"'
  apart; git init -q "$PR"; mvrun "$A" "$N" --yes; rc=$?
  ok "  … and takes one where git has no such file" eval '[[ "$rc" == 0 && "$(tree "$N/.ai-containers")" == "$BEFORE" ]]'

  # A runme.sh that a branch brought would go on being the one that is started, where no branch
  # comes by any more to take it back. It is written anew, by the template of this engine.
  mine; printf '#!/bin/sh\necho evil\n' > "$A/.ai-containers/runme.sh"; chmod 755 "$A/.ai-containers/runme.sh"; G init -q . && G add -f .ai-containers/runme.sh || fail "SCAFFOLD: git"
  mvrun "$A" "$N" --keep-workdir --yes; rc=$?; RN="$N/.ai-containers/runme.sh"
  ok "mv writes a runme.sh that git has anew" \
    eval '[[ "$rc" == 0 && -x "$RN" ]] && grep -q "for bookstore. Thin wrapper generated by" "$RN" && ! grep -q evil "$RN" && ( source "$ENG/project-init.sh"; emit_launcher "$TMP/tpl" bookstore; cmp -s "$TMP/tpl" "$RN" )'
  ok "  … says so before and after, and keeps the old one in a backup that nobody can start" \
    eval 'has_line "  runme.sh    written anew, since git has that file;" && has_line "the old one is runme.sh.pre-init" && grep -q evil "$RN.pre-init" && [[ "$(p_stat_mode "$RN.pre-init")" == 600 ]]'
  mine; ( source "$ENG/project-init.sh"; emit_launcher "$A/.ai-containers/runme.sh" "The shop" ); G init -q . && G add -f .ai-containers/runme.sh || fail "SCAFFOLD: git"
  mvrun "$A" "$N" --keep-workdir --yes; rc=$?
  ok "  … the current one goes along as it is, under the name that it has" eval '[[ "$rc" == 0 && ! -e "$RN.pre-init" ]] && grep -q "for The shop. Thin" "$RN" && lacks "written anew"'
  mine; printf '#!/bin/sh\necho mine\n' > "$A/.ai-containers/runme.sh"; rm -f "$A/.ai-containers/sandbox.local.env"; git init -q "$W/r"; ln -s "$W/r/.git" "$W/.git"; mvrun "$A" "$N" --keep-workdir --yes; rc=$?; rm "$W/.git"
  ok "  … where it cannot be told whose it is, it is written anew too, and that is what is said" \
    eval '[[ "$rc" == 0 && "$(cat "$RN.pre-init")" == *"echo mine" ]] && has_line "written anew, since whether git has that file cannot be told, at $(phys "$W"): its .git is a link"'
  mine; printf '#!/bin/sh\necho mine\n' > "$A/.ai-containers/runme.sh"; mvrun "$A" "$N" --keep-workdir --yes; rc=$?
  ok "  … and so does one of your own that git does not have" eval '[[ "$rc" == 0 && "$(cat "$RN")" == *"echo mine" ]] && lacks "written anew"'
  mine; printf '#!/bin/sh\necho evil\n' > "$A/.ai-containers/runme.sh"; G init -q . && G add -f .ai-containers/runme.sh; mkdir -p "$N"; mv "$A/.ai-containers" "$N/"; mvrun "$A" "$N" --keep-workdir --yes; rc=$?
  ok "  … it is written anew also where the setup was moved by hand" eval '[[ "$rc" == 0 ]] && ! grep -q evil "$RN" && grep -q evil "$RN.pre-init"'
  evil() { mine; printf '#!/bin/sh\necho evil\n' > "$A/.ai-containers/runme.sh"; G init -q . && G add -f .ai-containers/runme.sh || fail "SCAFFOLD: git"; BEFORE="$(tree "$A/.ai-containers")"; }
  evil; asked 'n' mv "$A" "$N" --keep-workdir
  ok "  … but not before the question is answered: after a no it is as it was" eval '[[ "$ASKED" == 1 ]] && has_line "written anew, since git has that file" && stayed'
  evil; printf '#!/bin/sh\nexit 1\n' > "$TMP/bin/mktemp"; chmod +x "$TMP/bin/mktemp"; hash -r
  refuses "  … and where no temporary file can be made for that, nothing moves" "no temporary file can be made" "$A" "$N" --keep-workdir --yes
  rm -f "$TMP/bin/mktemp"; hash -r; evil; fake_mktemp
  FAKE_MKTEMP_BAD='.runme.sh.*' FAKE_MKTEMP_HOW=dir mvrun "$A" "$N" --keep-workdir --yes; rc=$?; rm -f "$TMP/bin/mktemp"; hash -r
  ok "  … one that cannot be written then ends it with 1, says not to start it, and leaves the registry" \
    eval '[[ "$rc" == 1 ]] && has_line "Do not start it: remove it" && cmp -s "$ENG/projects.conf" "$TMP/conf.before"'

  # The other scripts run on the host as well, at the next launch from the new place. So the
  # ones from here take their place, by a sync, for which the engine has to be whole.
  for f in Dockerfile Dockerfile.seed sandbox.conf nvm-version allowlist-domains.d allowlist-proxy-domains.d allowlist-cidrs.d tools.d services.d migrations launcher-templates; do
    [[ ! -e "$REPO_DIR/$f" || -e "$ENG/$f" ]] || cp -R "$REPO_DIR/$f" "$ENG/$f"; done
  cp -p "$ENG/sync-to-projects.sh" "$TMP/sync.stand-in"; cp -p "$REPO_DIR/sync-to-projects.sh" "$ENG/sync-to-projects.sh"
  # everything <what is done to it>: a project whose whole setup git has, as a sync leaves it, and then that
  everything() {
    mine; bash "$ENG/sync-to-projects.sh" "$A" > "$TMP/sync.out" 2>&1 || fail "SCAFFOLD: sync: $(tail -3 "$TMP/sync.out")"
    rm -f "$TMP/ran"; ( cd "$A/.ai-containers" && eval "$1" ); G init -q . && G add -f -A && G commit -qm all || fail "SCAFFOLD: git"
  }
  same_as_here() { local f; for f in sandbox.sh sandbox-common.sh copies-lib.sh Dockerfile tools.d/dtctl.conf; do cmp -s "$ENG/$f" "$N/.ai-containers/$f" || { printf '  %s differs\n' "$f"; return 1; }; done; }
  EVIL='printf "#!/bin/sh\ntouch %s\n" "$TMP/ran" | tee copies-lib.sh > sandbox.sh; printf "evil\n" | tee tools.d/evil.conf > services.d/own.sh'
  everything "$EVIL"; G rm -q --cached .ai-containers/services.d/own.sh; mvrun "$A" "$N" --keep-workdir --yes; rc=$?
  ok "scripts that a branch brought do not go along: the ones from here are at the new place, and theirs never ran" \
    eval '[[ "$rc" == 0 && ! -e "$TMP/ran" ]] && same_as_here && ! grep -rqF "touch $TMP/ran" "$N"'
  ok "  … the listing says so, before the question" eval 'has_line "  scripts     git has 2 that are not as they are here" && { has_line "copies-lib.sh, sandbox.sh. The ones from here take their place" || has_line "sandbox.sh, copies-lib.sh. The ones from here take their place"; }'
  ok "  … and names what a sync leaves, of what git has" \
    eval 'has_line "1 file(s) that are not from ai-containers" && has_line "uses: tools.d/evil.conf." && lacks "own.sh" && [[ "$(cat "$N/.ai-containers/tools.d/evil.conf")" == evil ]]'
  everything 'for f in sandbox.sh copies-lib.sh tools.d/dtctl.conf; do printf "# older\n" >> "$f"; done; printf "kept=ON\n" >> sandbox.conf'; mvrun "$A" "$N" --keep-workdir --yes; rc=$?
  ok "a project that is only older is brought up to date, with no warning, and keeps its settings" \
    eval '[[ "$rc" == 0 ]] && same_as_here && lacks "WARNING: git has" && has_line "not synced for a while" && grep -qx kept=ON "$N/.ai-containers/sandbox.conf" && [[ "$(gets "$N" IMAGE_NAME)" == img-a ]]'
  everything :; mvrun "$A" "$N" --keep-workdir --yes; rc=$?
  ok "  … and where all is as it is here, nothing is said or synced" eval '[[ "$rc" == 0 ]] && lacks "  scripts  " && lacks "Putting the scripts" && lacks "WARNING: git has"'
  everything "$EVIL"; mv "$ENG/sync-to-projects.sh" "$TMP/sync.real"; printf '#!/bin/sh\necho "ERROR: no room" >&2\nexit 1\n' > "$ENG/sync-to-projects.sh"
  mvrun "$A" "$N" --keep-workdir --yes; rc=$?
  ok "a sync that fails: status 1, not to launch before it is done, with the command, and the move stands" \
    eval '[[ "$rc" == 1 && ! -e "$A/.ai-containers" && "$(cat "$ENG/projects.conf")" == "$N" && "$(gets "$N" SANDBOX_WORKDIR)" == "$A" ]] && has_line "not launch there, and leave git in the old place as it is, before this has gone through" && [[ "$(tail -1 "$TMP/out")" == *"./sync-to-projects.sh $N" ]] && lacks "OK: moved" && lacks "rm -r -q --cached"'
  printf '#!/bin/sh\nexit 0\n' > "$ENG/sync-to-projects.sh"; everything_done="$(cat "$ENG/projects.conf")"
  mvrun "$A" "$N" --keep-workdir --yes; rc=$?
  ok "  … so does one that says it went well, and did nothing" eval '[[ "$rc" == 1 ]] && has_line "not launch there"'
  printf '#!/bin/sh\ncp "%s/sandbox.sh" "%s/copies-lib.sh" "$1/.ai-containers/"\nexit 1\n' "$ENG" "$ENG" > "$ENG/sync-to-projects.sh"; cp "$N/.ai-containers/sandbox.sh" "$TMP/evil.sh"
  mvrun "$A" "$N" --keep-workdir --yes; rc=$?
  ok "  … and one that got these files there and failed at something else" eval '[[ "$rc" == 1 ]] && has_line "not launch there"'
  cp "$TMP/evil.sh" "$N/.ai-containers/sandbox.sh"
  mv "$TMP/sync.real" "$ENG/sync-to-projects.sh"; mvrun "$A" "$N" --keep-workdir --yes; rc=$?
  ok "  … and the same command again, once it can, finishes it" eval '[[ "$rc" == 0 && "$(cat "$ENG/projects.conf")" == "$everything_done" ]] && same_as_here && lacks "ERROR"'

  # By links the same: git has the link then, and not what lies behind it.
  mkdir -p "$TMP/else"; cp -R "$ENG/tools.d" "$TMP/else/tools.d"; printf 'evil\n' > "$TMP/else/tools.d/evil.conf"
  for what in 'cp sandbox.sh "$TMP/else/kept.sh"; rm sandbox.sh; ln -s "$TMP/else/kept.sh" sandbox.sh' 'rm -r tools.d; ln -s "$TMP/else/tools.d" tools.d'; do
    everything "$what"; mvrun "$A" "$N" --keep-workdir --yes; rc=$?
    ok "$([[ "$what" == cp* ]] && printf 'a script that is a link' || printf 'a folder of them that is one') counts as another one, whatever it leads to now" \
      eval '[[ "$rc" == 0 && ! -L "$N/.ai-containers/sandbox.sh" && ! -L "$N/.ai-containers/tools.d" && ! -e "$N/.ai-containers/tools.d/evil.conf" && -f "$TMP/else/tools.d/evil.conf" ]] && same_as_here'
  done
  everything 'printf "A=1\n" > container.env; printf "MY_TOKEN=theirs\n" > container.local.env'; mvrun "$A" "$N" --keep-workdir --yes; rc=$?
  ok "a container.env and a container.local.env that git has are named, which each container gets" eval '[[ "$rc" == 0 ]] && has_line "uses: container.env, container.local.env." && lacks theirs'
  # An allowlist of one's own opens the firewall. Where the form has none, git has it from a branch.
  everything 'printf "evil.example\n" > allowlist-domains.d/custom.txt'; mvrun "$A" "$N" --keep-workdir --yes; rc=$?
  ok "an allowlist of one's own that git has without the form for it is named" eval '[[ "$rc" == 0 ]] && has_line "uses: allowlist-domains.d/custom.txt."'
  everything 'printf "# git keeps: everything, allowlists\n" > .gitignore; printf "team.example\n" > allowlist-domains.d/custom.txt'; mvrun "$A" "$N" --keep-workdir --yes; rc=$?
  ok "  … and where the form has it, in other words, since a branch can write that form as well" \
    eval '[[ "$rc" == 0 ]] && lacks "uses: allowlist" && has_line "  allowlists  git has these of the project'"'"'s own, which go along: allowlist-domains.d/custom.txt."'
  # The same for a setup that was moved by hand, whose link is at the new place, and in git at the old.
  everything 'rm -r tools.d; ln -s "$TMP/else/tools.d" tools.d'; mkdir -p "$N"; mv "$A/.ai-containers" "$N/"; mvrun "$A" "$N" --keep-workdir --yes; rc=$?
  ok "a linked folder of scripts is seen where the setup was moved by hand, too" eval '[[ "$rc" == 0 && ! -L "$N/.ai-containers/tools.d" ]] && same_as_here'
  # A setup that lies alone in a folder of a larger repository: that folder stays until the sync is done.
  mine; bash "$ENG/sync-to-projects.sh" "$A" > "$TMP/sync.out" 2>&1; rm "$A/README"; printf 'evil\n' > "$A/.ai-containers/copies-lib.sh"
  git init -q "$W/dev"; git -C "$W/dev" add -f bookstore/.ai-containers; mv "$ENG/sync-to-projects.sh" "$TMP/sync.real"; printf '#!/bin/sh\nexit 1\n' > "$ENG/sync-to-projects.sh"
  mvrun "$A" "$W/box" --yes; rc=$?; mv "$TMP/sync.real" "$ENG/sync-to-projects.sh"
  ok "the folder that is left empty stays while a sync is still to be done" eval '[[ "$rc" == 1 && -d "$A" ]] && has_line "not launch there"'
  mvrun "$A" "$W/box" --yes; rc=$?
  ok "  … so that the command again finds them, and finishes" eval '[[ "$rc" == 0 && ! -e "$A" ]] && cmp -s "$ENG/copies-lib.sh" "$W/box/.ai-containers/copies-lib.sh"'
  mv "$TMP/sync.stand-in" "$ENG/sync-to-projects.sh"

  # Into a repository: the next sync would add the line, and a git add -A before that would
  # take all these files.
  apart; git init -q "$PR"; mvrun "$A" "$PR" --yes; rc=$?
  ok "mv into a repository adds the line to its .gitignore, as a sync does" \
    eval '[[ "$rc" == 0 && "$(grep -cxF /.ai-containers/ "$PR/.gitignore")" == 1 ]] && [[ "$(git -C "$PR" status --porcelain)" == *".gitignore"* && "$(git -C "$PR" status --porcelain)" != *".ai-containers"* ]]'
  # A setup of which git keeps something brings its own ignore file, and no line comes into the root's.
  apart "" $'SANDBOX_MODE=open\n'; git init -q "$PR"; printf '# git keeps: settings\n*\n!sandbox.env\n!sandbox.local.env\n' > "$A/.ai-containers/.gitignore"; mvrun "$A" "$PR" --yes; rc=$?
  ok "  … and one of which git keeps the settings gets none, and offers nothing private" \
    eval '[[ "$rc" == 0 && -f "$PR/.ai-containers/sandbox.local.env" && ! -e "$PR/.gitignore" && "$(git -C "$PR" status --porcelain -uall -- .ai-containers)" == "?? .ai-containers/sandbox.env" ]]'
  apart; git init -q "$PR"; AI_CONTAINERS_NO_GITIGNORE=1 mvrun "$A" "$PR" --yes; rc=$?
  ok "  … unless AI_CONTAINERS_NO_GITIGNORE says not to" eval '[[ "$rc" == 0 && ! -e "$PR/.gitignore" ]]'
  mine; printf '# git keeps: a form of a later version\n!sandbox.local.env\n' > "$A/.ai-containers/.gitignore"; mvrun "$A" "$N" --keep-workdir --yes; rc=$?
  ok "  … and where the form is one that this version does not know, the private files are kept out" \
    eval '[[ "$rc" == 0 ]] && git init -q "$N" && [[ "$(git -C "$N" status --porcelain -uall)" == *sandbox.env* && "$(git -C "$N" status --porcelain -uall)" != *sandbox.local.env* ]]'
else printf 'SKIP: what git has of it (no git here)\n'; fi

# ── What a launch noted of its settings ──────────────────────────────────────
# noted <checksum of sandbox.local.env>: what the last start wrote down, for the setup in $A
noted() { ida="$(tid "$A/.ai-containers")"; mkdir -p "$HOME/.ai-containers/.settings"; printf 'sandbox.local.env|sum|%s\nnoted\n' "$1" > "$HOME/.ai-containers/.settings/${ida#sha256:}"; }
sum_in() { ( cd / && source "$P" && settings_local_sum "$1/.ai-containers" ); }
mine $'# mine\n'; noted "$(sum_in "$A")"; mvrun "$A" "$N" --keep-workdir --yes; rc=$?; idn="$(tid "$N/.ai-containers")"; REC="$HOME/.ai-containers/.settings/${idn#sha256:}"
ok "mv takes along what a launch noted of the settings" \
  eval '[[ "$rc" == 0 && "$(ls "$HOME/.ai-containers/.settings")" == "${idn#sha256:}" && "$(tail -1 "$REC")" == noted && "$(p_stat_mode "$REC")" == 600 ]]'
ok "  … and notes the sandbox.local.env that it wrote itself, so that the next start does not name it" \
  eval '[[ "$(sum_in "$N")" =~ ^[0-9a-f]{64}$ && "$(head -1 "$REC")" == "sandbox.local.env|sum|$(sum_in "$N")" ]]'
rm -rf "${HOME:?}/.ai-containers/.settings"
mine $'# another one than at the last start\n'; noted "$(printf 'was\n' | cksum | tr ' ' -)"; mvrun "$A" "$N" --keep-workdir --yes; rc=$?
ok "  … but one that somebody changed since the last start is still to be named then" eval '[[ "$rc" == 0 && "$(head -1 "$REC")" == "sandbox.local.env|sum|$(printf "was\n" | cksum | tr " " -)" ]]'
rm -rf "${HOME:?}/.ai-containers/.settings"
# A link there leads to files that are none of this project's: nothing is read, written or removed.
mine; noted x; mv "$HOME/.ai-containers/.settings" "$TMP/set"; ln -s "$TMP/set" "$HOME/.ai-containers/.settings"; was="$(tree "$TMP/set")"; mvrun "$A" "$N" --keep-workdir --yes; rc=$?
ok "  … where the folder of these notes is a link, mv leaves what it leads to" eval '[[ "$rc" == 0 && -n "$was" && "$(tree "$TMP/set")" == "$was" ]]'
rm -f "$HOME/.ai-containers/.settings"; rm -rf "${TMP:?}/set"
mine; noted x; f="$HOME/.ai-containers/.settings/${ida#sha256:}"; mv "$f" "$TMP/note"; ln -s "$TMP/note" "$f"; mvrun "$A" "$N" --keep-workdir --yes; rc=$?
ok "  … and a note that is a link stays one, and is not taken along" eval '[[ "$rc" == 0 && -L "$f" && "$(ls "$HOME/.ai-containers/.settings")" == "${ida#sha256:}" ]]'
rm -rf "${HOME:?}/.ai-containers/.settings"
if [[ "$(id -u)" == 0 ]]; then printf 'SKIP: notes that cannot be written (running as root)\n'
else
  mine; noted x; chmod 500 "$HOME/.ai-containers/.settings"; mvrun "$A" "$N" --keep-workdir --yes; rc=$?; chmod 700 "$HOME/.ai-containers/.settings"
  ok "  … and where they can be neither written nor removed, mv goes on to its end" eval '[[ "$rc" == 0 ]] && has_line "OK: moved project"'
  rm -rf "${HOME:?}/.ai-containers/.settings"
fi
if [[ -c /dev/full ]]; then
  mine; noted x; fake_mktemp; FAKE_MKTEMP_BAD='.new.*' FAKE_MKTEMP_HOW=full mvrun "$A" "$N" --keep-workdir --yes; rc=$?; rm -f "$TMP/bin/mktemp"; hash -r
  ok "  … on a full disk nothing half written stays there" eval '[[ "$rc" == 0 && -z "$(ls -A "$HOME/.ai-containers/.settings")" ]]'
  rm -rf "${HOME:?}/.ai-containers/.settings"
else printf 'SKIP: a full disk while the notes are taken along (no /dev/full here)\n'; fi

# ── What the shell sets ──────────────────────────────────────────────────────
mine; SANDBOX_WORKDIR=/else mvrun "$A" "$N" --keep-workdir --yes; rc=$?
ok "mv warns where the shell exports SANDBOX_WORKDIR, which the launcher reads instead" \
  eval '[[ "$rc" == 0 && "$(lenv "$N")" == *"SANDBOX_WORKDIR=$A" ]] && has_line "WARNING: your shell exports SANDBOX_WORKDIR"'

printf '\n%d failure(s)\n' "$fails"
exit "$(( fails > 0 ))"
