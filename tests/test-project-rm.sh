#!/usr/bin/env bash
# shellcheck disable=SC1090  # project.sh is sourced from a computed path, on purpose
# project.sh: `rm` — what it lists, removes and keeps, and what stops it.
# Hermetic: HOME and an engine copy live in a temp dir; docker is a logging fake
# (tests/lib-project-tool.sh, shared with the other tests/test-project-*.sh).
# shellcheck source=tests/lib-project-tool.sh
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib-project-tool.sh" \
  || { printf 'SCAFFOLD-FAILED: cannot load tests/lib-project-tool.sh\n'; exit 1; }
# The engine copy's project.sh, named in this file so tests/falsify/derive-targets.sh,
# which reads each file's own assignments, sees that this test runs it.
P="$ENG/project.sh"

# ── rm ──

# the whole of it, by --yes
world
A="$W/alpha"; mkproj "$A" $'IMAGE_NAME=img-alpha\n'
mkdir -p "$W/beta/.ai-containers"; printf '%s\n' "$W/beta" >> "$ENG/projects.conf"
printf 'sha256:keep-me|/elsewhere\n' >> "$IP"; built "$A" img-alpha; mkbase app
mkwc app 1 "$A/.ai-containers" "$CLEAN"
ida="$(tid "$A/.ai-containers")"; pa="$(cd "$A/.ai-containers" && pwd -P)"
rmrun "$A" --yes; rc=$?
ok "rm removes .ai-containers, its projects.conf line and its image-projects.conf line" \
  bash -c '[ "$1" = 0 ] && [ ! -e "$2/.ai-containers" ] && ! grep -qxF "$2" "$3" && grep -qxF "$4" "$3" \
           && ! grep -qF "$5" "$6" && grep -qxF "sha256:keep-me|/elsewhere" "$6"' \
  _ "$rc" "$A" "$ENG/projects.conf" "$W/beta" "$ida" "$IP"
ok "rm removes the image whose label is this project's id, without --force" \
  bash -c '[ ! -e "$1" ] && grep -qxF "docker rmi img-alpha" "$2" && ! grep -q -- "-f" < <(grep "^docker rmi" "$2")' \
  _ "$IMGS/img-alpha" "$DOCKER_LOG"
listing() {
  hasx "  directory   $A/.ai-containers" && hasx "  registry    $A (projects.conf)" && hasx "  image       img-alpha" \
    && hasx "  working copy ai-containers-repo-app--wc-1 (app, launched from $A/.ai-containers) — nothing at risk: every branch pushed, no stash, the checkout clean"
}
ok "rm --yes still prints the listing" listing
ok "  … naming the image-projects.conf line it drops" hasx "  registry    $pa (image-projects.conf, once no image carries its id)"

# the image: only the one this project's id is on
world
A="$W/alpha"; mkproj "$A" $'IMAGE_NAME=img-shared\n'
printf 'ai-containers.project=sha256:%064d\n' 7 > "$IMGS/img-shared"
rmrun "$A" --yes; rc=$?
ok "rm keeps an IMAGE_NAME whose label is another project's id" \
  bash -c '[ "$1" = 0 ] && [ -e "$2" ] && ! grep -q "^docker rmi" "$3" && grep -qF "  image       img-shared — kept: " "$4"' \
  _ "$rc" "$IMGS/img-shared" "$DOCKER_LOG" "$TMP/out"
world
A="$W/alpha"; mkproj "$A" $'IMAGE_NAME=ubuntu:24.04\n'
printf 'org.opencontainers.image.title=Ubuntu\n' > "$IMGS/ubuntu:24.04"
rmrun "$A" --yes; rc=$?
ok "rm keeps an IMAGE_NAME with no ai-containers labels" \
  bash -c '[ "$1" = 0 ] && [ -e "$2" ] && ! grep -q "^docker rmi" "$3" && grep -qF "  image       ubuntu:24.04 — kept: " "$4"' \
  _ "$rc" "$IMGS/ubuntu:24.04" "$DOCKER_LOG" "$TMP/out"

# the working copies launched from it, in either spelling of its path
world
mkdir -p "$W/real/alpha" "$W/real/alphax"; ln -s "$W/real" "$W/lnk"
A="$W/lnk/alpha"; mkproj "$A"; mkproj "$W/beta"; mkbase app; mkbase lib
mkwc app 1 "$A/.ai-containers" "$CLEAN"
mkwc app 2 "$W/real/alpha/.ai-containers" "$CLEAN"
mkwc lib 3 "$W/real/alpha/sub" "$CLEAN"
mkwc app 4 "$W/beta/.ai-containers" "$CLEAN"
mkwc app 5 "$W/real/alphax/.ai-containers" "$CLEAN"
mkvol ai-containers-repo-app--wc-6 "ai-containers.workcopy=1" "ai-containers.repo=app"
rmrun "$A" --yes; rc=$?
printf '%s\n' ai-containers-repo-app--wc-1 ai-containers-repo-app--wc-2 ai-containers-repo-lib--wc-3 > "$TMP/expect"
ok "rm removes exactly the working copies launched from this project" \
  bash -c '[ "$1" = 0 ] && [ "$(sed -n "s/^docker volume rm //p" "$2" | LC_ALL=C sort)" = "$(cat "$3")" ]' _ "$rc" "$DOCKER_LOG" "$TMP/expect"

world
O="$W/outer"; mkproj "$O"; mkproj "$O/inner"; mkbase app
mkwc app 1 "$O/.ai-containers" "$CLEAN"; mkwc app 2 "$O/inner/.ai-containers" "$CLEAN"
rmrun "$O" --yes; rc=$?
ok "rm leaves a working copy launched from a nested registered project" \
  bash -c '[ "$1" = 0 ] && [ "$(sed -n "s/^docker volume rm //p" "$2")" = ai-containers-repo-app--wc-1 ] \
           && [ -d "$3/ai-containers-repo-app--wc-2" ] && [ -d "$4/inner/.ai-containers" ] && grep -qxF "$4/inner" "$5"' \
  _ "$rc" "$DOCKER_LOG" "$VOLS" "$O" "$ENG/projects.conf"

# what a working copy would lose, listed before the question
risk() {  # <base type> <records>: one copy of app, listed; the answer is no
  world; A="$W/alpha"; mkproj "$A"; mkbase app "$1"
  mkwc app 1 "$A/.ai-containers" "$2"
  rmrun "$A"
}
copy_line() { grep -F "  working copy ai-containers-repo-app--wc-$1 (app, launched from $A/.ai-containers) — " "$TMP/out"; }
world; A="$W/alpha"; mkproj "$A"; mkbase app
mkwc app 1 "$A/.ai-containers" $'PRIMARY|main\nBRANCH|main|0|current\nBRANCH|feature|2|\nWORKTREE|clean\nEND|inspect\n'
mkwc app 2 "$A/.ai-containers" "$CLEAN"
rmrun "$A"
ok "rm lists a copy with 2 unpushed commits as at risk" \
  bash -c '[[ "$1" == *"AT RISK"*"feature"*"2 unpushed"* ]] && [[ "$2" != *"AT RISK"* ]] \
           && grep -qxF "1 working cop(y/ies) at risk or not checked." "$3"' _ "$(copy_line 1)" "$(copy_line 2)" "$TMP/out"
risk git $'PRIMARY|main\nBRANCH|main|0|current\nWORKTREE|changed\nEND|inspect\n'
ok "rm lists a copy with WORKTREE|changed as holding uncommitted work" \
  bash -c '[[ "$1" == *"AT RISK"*"uncommitted work"* ]] && grep -qxF "1 working cop(y/ies) at risk or not checked." "$2"' _ "$(copy_line 1)" "$TMP/out"
risk path ""
ok "rm lists a copy of a path repo as not checked" \
  bash -c '[[ "$1" == *"NOT CHECKED"*"path repo"* ]] && grep -qxF "1 working cop(y/ies) at risk or not checked." "$2"' _ "$(copy_line 1)" "$TMP/out"
risk git $'STALE|could not clone\nBRANCH|main|?|current\nWORKTREE|?\nEND|inspect\n'
ok "rm lists a copy whose remote is STALE as not checked" \
  bash -c '[[ "$1" == *"NOT CHECKED"*"could not clone"* ]] && grep -qxF "1 working cop(y/ies) at risk or not checked." "$2"' _ "$(copy_line 1)" "$TMP/out"
risk git $'NESTED|vendor/lib\nPRIMARY|main\nBRANCH|main|0|current\nSTASH|2\nTAG|v5|no|no\nTAG|v6|moved|?\nTAG|v7|yes|yes\nWORKTREE|?\nEND|inspect\n'
ok "rm lists a stash, tags whose commit may be on no remote, a nested repository and an unknown checkout as at risk" \
  bash -c '[[ "$1" == *"AT RISK"* && "$1" == *"a stash (2"* && "$1" == *"tag v5"* && "$1" == *"tag v6"* && "$1" != *"tag v7"* \
            && "$1" == *"vendor/lib"* && "$1" == *"uncommitted work unknown"* ]]' _ "$(copy_line 1)"
# kept by the remote as repo.sh reset counts it: the tag itself, another on its
# commit, or the commit on a remote branch or tag
risk git $'PRIMARY|main\nBRANCH|main|0|current\nTAG|v1|yes|yes\nTAG|v2|same|no\nTAG|v3|moved|yes\nTAG|v4|no|yes\nWORKTREE|clean\nEND|inspect\n'
ok "rm lists a copy whose tags the remote keeps as nothing at risk" \
  bash -c '[[ "$1" == *"nothing at risk"* ]] && ! grep -q "at risk or not checked" "$2"' _ "$(copy_line 1)" "$TMP/out"
# REPO-21, REPO-20: commits on a detached HEAD, and a submodule's repository in
# .git/modules, go with the copy as with a reset
risk git $'PRIMARY|main\nBRANCH|main|0|current\nDETACHED|2\nMODULE|sub\nWORKTREE|?\nEND|inspect\n'
ok "rm lists a detached HEAD's unpushed commits and a submodule's repository as at risk" \
  bash -c '[[ "$1" == *"AT RISK"* && "$1" == *"a detached HEAD: 2 unpushed"* && "$1" == *".git/modules/sub: a submodule"* ]]' _ "$(copy_line 1)"
risk git $'PRIMARY|main\nBRANCH|main|0|current\nDETACHED|0\nWORKTREE|clean\nEND|inspect\n'
ok "rm lists a detached HEAD whose commits are all on the remote as nothing at risk" \
  bash -c '[[ "$1" == *"nothing at risk"* ]]' _ "$(copy_line 1)"
# REPO-33: a ref outside branches and tags, and a linked worktree's detached
# HEAD, go with the copy too: at risk where they hold commits on no remote, or an
# unknown count; nothing at risk where every commit is on a remote.
risk git $'PRIMARY|main\nBRANCH|main|0|current\nREF|refs/notes/commits|1\nREF|refs/wip/x|?\nREF-MORE|2\nWTHEAD|wt|3\nWTHEAD-MORE|1\nWORKTREE|clean\nEND|inspect\n'
ok "rm lists refs outside branches and tags, and a linked worktree's detached HEAD, as at risk (REPO-33)" \
  bash -c '[[ "$1" == *"AT RISK"* && "$1" == *"refs/notes/commits: 1 unpushed"* && "$1" == *"refs/wip/x: unpushed count unknown"* \
            && "$1" == *"2 more refs outside branches, tags and remote-tracking refs"* && "$1" == *"linked worktree wt'"'"'s detached HEAD: 3 unpushed"* \
            && "$1" == *"1 more linked worktrees"* ]]' _ "$(copy_line 1)"
risk git $'PRIMARY|main\nBRANCH|main|0|current\nREF|refs/original/refs/heads/main|0\nWTHEAD|wt|0\nWORKTREE|clean\nEND|inspect\n'
ok "  … and such refs whose commits are all on the remote as nothing at risk" \
  bash -c '[[ "$1" == *"nothing at risk"* ]]' _ "$(copy_line 1)"
risk git $'PRIMARY|main\nBRANCH|main|0|current\n'
ok "rm lists a copy whose inspection was cut short as not checked" \
  bash -c '[[ "$1" == *"NOT CHECKED"*"cut short"* ]] && grep -qxF "1 working cop(y/ies) at risk or not checked." "$2"' _ "$(copy_line 1)" "$TMP/out"
risk git $'STALE|could not clone\nBRANCH|main|?|current\nSTASH|1\nWORKTREE|?\nEND|inspect\n'
ok "rm lists what a STALE inspection had already seen (a stash) on its not-checked line" \
  bash -c '[[ "$1" == *"NOT CHECKED"*"could not clone"*"a stash (1"* ]]' _ "$(copy_line 1)"
# the copies that cannot be checked at all, each counted
unchecked() {  # <copy line pattern> <assertion name>
  ok "$2" bash -c '[[ "$1" == *"NOT CHECKED"*$3* ]] && grep -qxF "1 working cop(y/ies) at risk or not checked." "$2"' \
    _ "$(grep -F "  working copy ai-containers-repo-app--wc-1 (" "$TMP/out")" "$TMP/out" "$1"
}
world; A="$W/alpha"; mkproj "$A"; mkbase app
mkvol ai-containers-repo-app--wc-1 "ai-containers.workcopy=1" "ai-containers.launch-dir=$A/.ai-containers"
rmrun "$A"; unchecked "no ai-containers.repo label" "rm lists a copy with no repo label as not checked"
world; A="$W/alpha"; mkproj "$A"; mkwc app 1 "$A/.ai-containers" "$CLEAN"
rmrun "$A"; unchecked "is gone" "rm lists a copy whose base volume is gone as not checked"
world; A="$W/alpha"; mkproj "$A"; mkwc app 1 "$A/.ai-containers" "$CLEAN"
mkvol ai-containers-repo-app "ai-containers.repo=other" "ai-containers.type=git" "ai-containers.source=https://example.invalid/other.git"
rmrun "$A"; unchecked "not labelled as repo app" "rm lists a copy whose base volume is labelled for another repo as not checked (REPO-11)"
world; A="$W/alpha"; mkproj "$A"; mkbase app svn; mkwc app 1 "$A/.ai-containers" "$CLEAN"
rmrun "$A"; unchecked "records no repo type" "rm lists a copy whose base volume is neither git nor path as not checked"
# a seed image that cannot be had makes the copies not checked, never stops rm
world; A="$W/alpha"; mkproj "$A"; mkbase app; mkwc app 1 "$A/.ai-containers" "$CLEAN"; mkwc app 2 "$A/.ai-containers" "$CLEAN"
export FAKE_NO_SEED=1
rmrun "$A" --yes; rc=$?
unset FAKE_NO_SEED
ok "rm lists copies as not checked when the seed image cannot be had, and finishes" \
  bash -c '[ "$1" = 0 ] && grep -qF "(app, launched from $4/.ai-containers) — NOT CHECKED: the seed helper image" "$2" && [ ! -d "$3/ai-containers-repo-app--wc-1" ]' \
  _ "$rc" "$TMP/out" "$VOLS" "$A"
ok "  … resolving the seed image once, not per copy" \
  bash -c '[ "$(grep -c "^docker image inspect ai-containers-seed" "$1")" = 1 ]' _ "$DOCKER_LOG"

# the question, and what stops it
unchanged() {  # <root> <id>: nothing of the project was removed
  [[ -d "$1/.ai-containers" ]] && grep -qxF -- "$1" "$ENG/projects.conf" && grep -qF -- "$2" "$IP" \
    && ! logged '^docker (volume rm|rmi)'
}
world; A="$W/alpha"; mkproj "$A" $'IMAGE_NAME=img-alpha\n'; built "$A" img-alpha; mkbase app
mkwc app 1 "$A/.ai-containers" "$CLEAN"; ida="$(tid "$A/.ai-containers")"
rmrun "$A"; rc=$?
ok "rm refuses on a non-TTY without --yes and changes nothing" \
  bash -c '[ "$1" = 1 ] && grep -q "ERROR" "$2" && [ -d "$3/ai-containers-repo-app--wc-1" ] && [ -e "$4" ]' \
  _ "$rc" "$TMP/out" "$VOLS" "$IMGS/img-alpha"
ok "  … and the directory and both lines are intact" unchanged "$A" "$ida"

printf 'ctr-one|other-image|/somewhere|%s/.ai-containers/.agent-blocked\n' "$A" > "$FAKE_RUNNING"; : > "$DOCKER_LOG"
rmrun "$A" --yes; rc=$?
ok "rm refuses while a container mounts the project's .ai-containers" \
  bash -c '[ "$1" = 1 ] && grep -q "ERROR.*ctr-one" "$2"' _ "$rc" "$TMP/out"
ok "  … and changes nothing" unchanged "$A" "$ida"
printf 'ctr-two|img-alpha|/somewhere\n' > "$FAKE_RUNNING"; : > "$DOCKER_LOG"
rmrun "$A" --yes; rc=$?
ok "rm refuses while a container runs its image" \
  bash -c '[ "$1" = 1 ] && grep -q "ERROR.*ctr-two" "$2"' _ "$rc" "$TMP/out"
ok "  … and changes nothing" unchanged "$A" "$ida"
world
mkdir -p "$W/real"; ln -s "$W/real" "$W/lnk"; L="$W/lnk/alpha"; mkproj "$L"
printf 'ctr-three|other-image|%s/.ai-containers\n' "$(cd "$W/real/alpha" && pwd -P)" > "$FAKE_RUNNING"
rmrun "$L" --yes; rc=$?
ok "rm refuses while a container mounts the project's .ai-containers by its physical path" \
  bash -c '[ "$1" = 1 ] && grep -q "ERROR.*ctr-three" "$2" && [ -d "$3/.ai-containers" ]' _ "$rc" "$TMP/out" "$L"
# A setup in a folder of its own, whose containers work in another one: in open mode such a
# container mounts nothing of .ai-containers, and once the image was built again, no filter by
# the image's name finds it. rm took the setup away under it (bugs review PRJ-36). The label
# of the image it was made from is still there.
world; A="$W/boxes/alpha"; mkdir -p "$W/alpha"; mkproj "$A" $'IMAGE_NAME=img-alpha\n' "SANDBOX_WORKDIR=$W/alpha"$'\n'; built "$A" img-alpha
ida="$(tid "$A/.ai-containers")"
printf 'alpha-4711|sha256:replaced|%s\n' "$W/alpha" > "$FAKE_RUNNING"; printf '%s|alpha-4711\n' "$ida" > "$FAKE_BUILT_FOR"
rmrun "$A" --yes; rc=$?
ok "PRJ-36 rm refuses while a container made from an image of the project runs, which has lost its name since" \
  bash -c '[ "$1" = 1 ] && grep -qxF "ERROR: a container of this project is running: alpha-4711. Stop it first; nothing was removed." "$2"' _ "$rc" "$TMP/out"
ok "  … and changes nothing" unchanged "$A" "$ida"
printf '%s|beta-4712\n' "$(tid "$W/alpha")" > "$FAKE_BUILT_FOR"
export FAKE_PS_FAIL=project
rmrun "$A" --yes; rc=$?
unset FAKE_PS_FAIL
ok "  … and when docker cannot say whether one does" \
  bash -c '[ "$1" = 1 ] && grep -q "ERROR: docker could not list the running containers" "$2"' _ "$rc" "$TMP/out"
ok "  … changing nothing either" unchanged "$A" "$ida"
rmrun "$A" --yes; rc=$?
ok "  … but not for a container of another project's image" bash -c '[ "$1" = 0 ] && [ ! -e "$2" ]' _ "$rc" "$A"
# The project of such a setup is not what is registered. It is not taken for it, since a
# mv that runs again after a failure goes by the old place being unknown; but it is said.
world; A="$W/boxes/alpha"; mkdir -p "$W/alpha"; mkproj "$A" $'IMAGE_NAME=img-alpha\n' "SANDBOX_WORKDIR=$W/alpha"$'\n'
rmrun "$W/alpha" --yes; rc=$?
ok "rm of the project of a setup in a folder of its own removes nothing, and says where the files are" \
  bash -c '[ "$1" = 1 ] && [ -d "$2/.ai-containers" ] && grep -qxF "ERROR: \"$3\" is not a registered project (see $4)." "$5" && grep -qxF "       Its container files are in $2: give that path." "$5"' \
  _ "$rc" "$A" "$W/alpha" "$ENG/projects.conf" "$TMP/out"
mkdir -p "$W/other"; rmrun "$W/other" --yes
ok "  … and nothing of the kind for a folder that no setup is for" lacks "container files are in"
# What a launch noted of its settings goes with the project.
world; A="$W/alpha"; mkproj "$A" $'IMAGE_NAME=img-alpha\n'; ida="$(tid "$A/.ai-containers")"
mkdir -p "$HOME/.ai-containers/.settings"; : > "$HOME/.ai-containers/.settings/${ida#sha256:}"; : > "$HOME/.ai-containers/.settings/another"
rmrun "$A" --yes; rc=$?
ok "rm removes what a launch noted of the project's settings, and no other's" \
  bash -c '[ "$1" = 0 ] && [ "$(ls "$2")" = another ]' _ "$rc" "$HOME/.ai-containers/.settings"
rm -rf "${HOME:?}/.ai-containers/.settings"
# docker that cannot list containers is no evidence that none runs
world; A="$W/alpha"; mkproj "$A" $'IMAGE_NAME=img-alpha\n'; built "$A" img-alpha; ida="$(tid "$A/.ai-containers")"
export FAKE_PS_FAIL=ancestor
rmrun "$A" --yes; rc=$?
unset FAKE_PS_FAIL
ok "rm refuses when docker cannot list the containers running its image" \
  bash -c '[ "$1" = 1 ] && grep -q "ERROR: docker could not list the running containers" "$2"' _ "$rc" "$TMP/out"
ok "  … and changes nothing" unchanged "$A" "$ida"
world; A="$W/alpha"; mkdir -p "$A/.ai-containers"; printf '%s\n' "$A" > "$ENG/projects.conf"
export FAKE_PS_FAIL=1
rmrun "$A" --yes; rc=$?
unset FAKE_PS_FAIL
ok "rm refuses when docker cannot list the running containers, for a project with no settings too" \
  bash -c '[ "$1" = 1 ] && grep -q "ERROR: docker could not list the running containers" "$2" && [ -d "$3/.ai-containers" ]' \
  _ "$rc" "$TMP/out" "$A"
# a container launched while the question was asked: the first check makes two
# `ps` calls (mounts, then the image), the one after the question sees it
world; A="$W/alpha"; mkproj "$A" $'IMAGE_NAME=img-alpha\n'; built "$A" img-alpha; ida="$(tid "$A/.ai-containers")"
mkbase app; mkwc app 1 "$A/.ai-containers" "$CLEAN"
printf 'ctr-late|img-alpha|%s/.ai-containers/.agent-blocked\n' "$A" > "$FAKE_RUNNING.later"
export FAKE_RUNNING_AFTER=2
rmrun "$A" --yes; rc=$?
unset FAKE_RUNNING_AFTER
ok "rm checks again after the question, and refuses a container started meanwhile" \
  bash -c '[ "$1" = 1 ] && grep -q "About to remove" "$2" && grep -q "ERROR.*started after the listing.*ctr-late" "$2"' _ "$rc" "$TMP/out"
ok "  … and changes nothing" unchanged "$A" "$ida"
world; A="$W/alpha"; mkproj "$A" $'IMAGE_NAME=img-alpha\n'
export FAKE_DOCKER_DOWN=1
rmrun "$A" --yes; rc=$?
unset FAKE_DOCKER_DOWN
ok "rm refuses when docker cannot be reached, and changes nothing" \
  bash -c '[ "$1" = 1 ] && grep -q "ERROR" "$2" && [ -d "$3/.ai-containers" ] && grep -qxF "$3" "$4"' \
  _ "$rc" "$TMP/out" "$A" "$ENG/projects.conf"

# groups and repos no other registered project uses are named, never removed
world
mkproj "$W/a1" $'AI_CONTAINER_GROUP=lonely\n' $'REPOS="solo:ro shared:rw"\nSPECS_PATH=@specsolo\n'
mkproj "$W/a2" $'AI_CONTAINER_GROUP=team\n' $'SPECS_PATH=@specshared\n'
mkproj "$W/a3" ''
mkproj "$W/b" $'AI_CONTAINER_GROUP=team\n' $'REPOS=shared:rwcopy\nDOCS_PATH=@specshared:ro\n'
mkdir -p "$W/gone"; printf '%s\n' "$W/gone" >> "$ENG/projects.conf"   # its .ai-containers deleted by hand
rmrun "$W/a1" --yes; cp "$TMP/out" "$TMP/out1"
ok "rm names an unused group with ./group.sh rm, as unused by this checkout's projects.conf" \
  hasx "NOTE: group lonely is used by no other project in this checkout's projects.conf; remove it with ./group.sh rm lonely"
ok "rm names an unused REPOS repo with ./repo.sh rm" \
  hasx "NOTE: repo solo is used by no other project in this checkout's projects.conf; remove it with ./repo.sh rm solo"
ok "rm does not name a REPOS repo another project uses" lacks "NOTE: repo shared "
ok "rm names an unused SPECS_PATH=@name repo with ./repo.sh rm" \
  hasx "NOTE: repo specsolo is used by no other project in this checkout's projects.conf; remove it with ./repo.sh rm specsolo"
rmrun "$W/a2" --yes
ok "rm does not name a group another project uses" lacks "NOTE: group team "
ok "rm does not name a SPECS_PATH=@name repo another project uses" lacks "NOTE: repo specshared "
rmrun "$W/a3" --yes
ok "rm does not count a registered project whose .ai-containers is gone as using a group" \
  hasx "NOTE: group default is used by no other project in this checkout's projects.conf; it is the"
ok "  … and never suggests removing the default group, which every launch naming none uses" \
  bash -c 'grep -qxF "      group of every launch that names none, so keep it." "$1" && ! grep -qF "group.sh rm default" "$1"' _ "$TMP/out"
ok "rm names nothing shared for a project that set nothing but the group" \
  bash -c '[ "$(grep -c "^NOTE: " "$1")" = 1 ]' _ "$TMP/out"

# the root it leaves
world
mkproj "$W/empty-after"; mkproj "$W/with-files"; printf 'hi\n' > "$W/with-files/README"
rmrun "$W/empty-after" --yes; rc1=$?
ok "rm removes the project root when it is left empty" bash -c '[ "$1" = 0 ] && [ ! -e "$2" ]' _ "$rc1" "$W/empty-after"
ok "  … and lists it first" hasx "  directory   $W/empty-after (it holds nothing else)"
rmrun "$W/with-files" --yes; rc2=$?
ok "rm keeps a root with other files" \
  bash -c '[ "$1" = 0 ] && [ "$(ls -A "$2")" = README ]' _ "$rc2" "$W/with-files"
ok "  … and does not list it" lacks "  directory   $W/with-files (it holds nothing else)"

# asking for an id makes no key
world
A="$W/alpha"; mkproj "$A" $'IMAGE_NAME=img-alpha\n'; built "$A" img-alpha
mv "$HOME/.ai-containers/project-id.key" "$TMP/key.saved"
rmrun "$A" --yes; rc=$?
ok "rm makes no project-id.key where there was none, and keeps the image it cannot tie to this project" \
  bash -c '[ "$1" = 0 ] && [ ! -e "$2" ] && [ -e "$3" ]' _ "$rc" "$HOME/.ai-containers/project-id.key" "$IMGS/img-alpha"
rm -f "$HOME/.ai-containers/project-id.key"; mv "$TMP/key.saved" "$HOME/.ai-containers/project-id.key"

# what it refuses to follow or touch
world
mkdir -p "$W/target-dir" "$W/linky"; printf 'keep\n' > "$W/target-dir/sandbox.env"
ln -s "$W/target-dir" "$W/linky/.ai-containers"; printf '%s\n' "$W/linky" >> "$ENG/projects.conf"
mkbase app; mkwc app 1 "$W/linky/.ai-containers" "$CLEAN"
rmrun "$W/linky" --yes; rc=$?
ok "rm refuses a .ai-containers that is a symlink, and the link's target is untouched" \
  bash -c '[ "$1" = 1 ] && grep -q ERROR "$2" && [ -L "$3/.ai-containers" ] && [ "$(cat "$4/sandbox.env")" = keep ] \
           && grep -qxF "$3" "$5" && ! grep -q "^docker volume rm" "$6"' \
  _ "$rc" "$TMP/out" "$W/linky" "$W/target-dir" "$ENG/projects.conf" "$DOCKER_LOG"
ok "  … before anything is listed or removed" lacks "About to remove"

# the same directory registered under another spelling is this project, not one inside it
world
A="$W/alpha"; mkproj "$A"; ln -s . "$A/self"; printf '%s\n' "$A/self" >> "$ENG/projects.conf"; mkbase app
mkwc app 1 "$A/.ai-containers" "$CLEAN"
rmrun "$A" --yes; rc=$?
ok "rm takes the same directory registered under another spelling as this project, not a nested one" \
  bash -c '[ "$1" = 0 ] && [ "$(sed -n "s/^docker volume rm //p" "$2")" = ai-containers-repo-app--wc-1 ]' _ "$rc" "$DOCKER_LOG"
ok "  … and does not count that spelling as another project using its group" \
  hasx "NOTE: group default is used by no other project in this checkout's projects.conf; it is the"

# an image that cannot be removed keeps the record that names it
world
A="$W/alpha"; mkproj "$A" $'IMAGE_NAME=img-alpha\n'; built "$A" img-alpha; ida="$(tid "$A/.ai-containers")"
export FAKE_FAIL_RMI=1
rmrun "$A" --yes; rc=$?
unset FAKE_FAIL_RMI
ok "rm keeps the image-projects.conf line while the image it could not remove carries the id, and finishes the rest" \
  bash -c '[ "$1" = 0 ] && [ -e "$2" ] && grep -qF "$3" "$4" && ! grep -qxF "$5" "$6" && [ ! -e "$5/.ai-containers" ]' \
  _ "$rc" "$IMGS/img-alpha" "$ida" "$IP" "$A" "$ENG/projects.conf"
ok "  … and says what docker said" has_line "NOTE: could not remove the image img-alpha (docker said: Error: conflict: the image is used by a stopped container)"

# the listing's decision on the image holds: one it said it keeps is not removed,
# though its label has become this project's by the time of removal
world
A="$W/alpha"; mkproj "$A" $'IMAGE_NAME=img-alpha\n'; built "$A" img-alpha
mv "$IMGS/img-alpha" "$IMGS/img-alpha.next"; printf 'org.opencontainers.image.title=Other\n' > "$IMGS/img-alpha"
rmrun "$A" --yes; rc=$?
ok "rm never removes an image the listing said it keeps" \
  bash -c '[ "$1" = 0 ] && grep -qF "  image       img-alpha — kept: " "$2" && ! grep -q "^docker rmi" "$3" && [ -e "$4" ]' \
  _ "$rc" "$TMP/out" "$DOCKER_LOG" "$IMGS/img-alpha"

world
printf '/\n' > "$ENG/projects.conf"
if [[ -e /.ai-containers ]]; then
  printf 'SKIP: a registered root of / (this machine has a /.ai-containers)\n'
else
  rmrun / --yes; rc=$?
  ok "rm refuses a registered root of / and changes nothing" \
    bash -c '[ "$1" = 1 ] && grep -q ERROR "$2" && [ "$(cat "$3")" = / ]' _ "$rc" "$TMP/out" "$ENG/projects.conf"
fi
world
mkdir -p "$W/cwd/relproj/.ai-containers"; printf 'relproj\n' > "$ENG/projects.conf"
( cd "$W/cwd" && bash "$P" rm relproj --yes ) > "$TMP/out" 2>&1 < /dev/null; rc=$?
ok "rm refuses a registered root that is not absolute and changes nothing" \
  bash -c '[ "$1" = 1 ] && grep -q ERROR "$2" && [ -d "$3/relproj/.ai-containers" ] && [ "$(cat "$4")" = relproj ]' \
  _ "$rc" "$TMP/out" "$W/cwd" "$ENG/projects.conf"

world
S="$W/my proj"; mkproj "$S" $'IMAGE_NAME=img-space\n'; built "$S" img-space; mkbase app
mkwc app 1 "$S/.ai-containers" "$CLEAN"
rmrun "$S" --yes; rc=$?
ok "rm works on a project whose path has a space" \
  bash -c '[ "$1" = 0 ] && [ ! -e "$2" ] && ! grep -qF "$2" "$3" && [ ! -e "$4" ] && [ ! -e "$5/ai-containers-repo-app--wc-1" ] && [ ! -s "$6" ]' \
  _ "$rc" "$S" "$ENG/projects.conf" "$IMGS/img-space" "$VOLS" "$IP"

# a failure part-way leaves what a re-run needs to finish
world
A="$W/alpha"; mkproj "$A" $'IMAGE_NAME=img-alpha\n'; built "$A" img-alpha; mkbase app
mkwc app 1 "$A/.ai-containers" "$CLEAN"; ida="$(tid "$A/.ai-containers")"
export FAKE_FAIL_VOLUME_RM='*'
rmrun "$A" --yes; rc=$?
unset FAKE_FAIL_VOLUME_RM
ok "rm keeps the projects.conf line when a working copy cannot be removed" \
  bash -c '[ "$1" = 1 ] && grep -q ERROR "$2" && grep -qxF "$3" "$4" && [ -d "$3/.ai-containers" ] && [ -e "$5" ] \
           && ! grep -q "^docker rmi" "$6"' _ "$rc" "$TMP/out" "$A" "$ENG/projects.conf" "$IMGS/img-alpha" "$DOCKER_LOG"
rmrun "$A" --yes; rc=$?
ok "  … and a re-run with the volume removable completes" \
  bash -c '[ "$1" = 0 ] && ! grep -qxF "$2" "$3" && [ ! -e "$2" ] && [ ! -d "$4/ai-containers-repo-app--wc-1" ] && ! grep -qF "$5" "$6"' \
  _ "$rc" "$A" "$ENG/projects.conf" "$VOLS" "$ida" "$IP"

if [[ "$(id -u)" == 0 ]]; then
  printf 'SKIP: an .ai-containers that cannot be removed (running as root)\n'
else
  world
  A="$W/alpha"; mkproj "$A" $'IMAGE_NAME=img-alpha\n'; built "$A" img-alpha; ida="$(tid "$A/.ai-containers")"
  mkdir -p "$A/.ai-containers/stuck"; printf 'x\n' > "$A/.ai-containers/stuck/file"; chmod 555 "$A/.ai-containers/stuck"
  rmrun "$A" --yes; rc=$?
  ok "rm keeps both registry lines when .ai-containers cannot be removed" \
    bash -c '[ "$1" = 1 ] && grep -q ERROR "$2" && grep -qxF "$3" "$4" && grep -qF "$5" "$6"' \
    _ "$rc" "$TMP/out" "$A" "$ENG/projects.conf" "$ida" "$IP"
  chmod 755 "$A/.ai-containers/stuck"
fi

world
A="$W/alpha"; mkdir -p "$A/.ai-containers"
printf '# comment\n\n%s\r\n/b/two words\n/c/three' "$A" > "$ENG/projects.conf"
rmrun "$A" --yes; rc=$?
printf '# comment\n\n/b/two words\n/c/three' > "$TMP/expect"
ok "rm keeps every other projects.conf byte" bash -c '[ "$1" = 0 ] && cmp -s "$2" "$3"' _ "$rc" "$ENG/projects.conf" "$TMP/expect"

# a project whose .ai-containers was already deleted by hand
world
A="$W/alpha"; mkproj "$A" $'IMAGE_NAME=img-alpha\n'; built "$A" img-alpha; mkbase app
mkwc app 1 "$A/.ai-containers" "$CLEAN"; ida="$(tid "$A/.ai-containers")"
rm -f "$IMGS/img-alpha"; rm -rf "$A/.ai-containers"; printf 'hi\n' > "$A/README"
rmrun "$A" --yes; rc=$?
ok "rm finishes a project whose .ai-containers is already gone" \
  bash -c '[ "$1" = 0 ] && ! grep -qxF "$2" "$3" && ! grep -qF "$4" "$5" && [ ! -d "$6/ai-containers-repo-app--wc-1" ] \
           && grep -qxF "  image       (unknown — no sandbox.env; ./project.sh gc removes the image image-projects.conf" "$7"' \
  _ "$rc" "$A" "$ENG/projects.conf" "$ida" "$IP" "$VOLS" "$TMP/out"

# what the agent can write reaches the terminal without its escapes
ESC=$'\e'
world
# From sandbox.local.env, which the loader takes as written: rm renders it.
mkproj "$W/a1" "" "AI_CONTAINER_GROUP=${ESC}[31mred"$'\n'
rmrun "$W/a1" --yes; rc=$?
ok "rm prints an AI_CONTAINER_GROUP holding an ESC byte without it" \
  bash -c '[ "$1" = 0 ] && grep -q "^NOTE: group ?\[31mred " "$2" && ! grep -q "$3" "$2"' _ "$rc" "$TMP/out" "$ESC"
world
# From the committed sandbox.env the loader drops it (LNCH-37's review), before
# anything can print it: the project's group is then the default one.
mkproj "$W/a1" "AI_CONTAINER_GROUP=${ESC}[31mred"$'\n'
rmrun "$W/a1" --yes; rc=$?
ok "… and from sandbox.env the loader drops it, and the group is default" \
  bash -c '[ "$1" = 0 ] && grep -q "^NOTE: group default " "$2" && ! grep -q "$3" "$2"' _ "$rc" "$TMP/out" "$ESC"
world
mkproj "$W/x/dup${ESC}[2Jn"; mkproj "$W/y/dup${ESC}[2Jn"
rmrun "dup${ESC}[2Jn" --yes; rc=$?
ok "rm names the projects sharing a basename without their ESC bytes" \
  bash -c '[ "$1" = 1 ] && grep -q "is the name of 2 registered projects" "$2" && ! grep -q "$3" "$2"' _ "$rc" "$TMP/out" "$ESC"
rmrun "$W/nope${ESC}[2Jx" --yes; rc=$?
ok "rm names an unregistered project and the registered ones without their ESC bytes" \
  bash -c '[ "$1" = 1 ] && grep -q "is not a registered project" "$2" && grep -q "dup?\[2Jn" "$2" && ! grep -q "$3" "$2"' \
  _ "$rc" "$TMP/out" "$ESC"
world
E="$W/esc${ESC}[2Jdir"; mkproj "$E"
rmrun "$E" --yes; rc=$?
ok "rm prints a registered root holding an ESC byte without it" \
  bash -c '[ "$1" = 0 ] && grep -q "About to remove" "$2" && ! grep -q "$3" "$2" && [ ! -e "$4" ]' _ "$rc" "$TMP/out" "$ESC" "$E"

# never ~/.ai-containers, which holds every group, the id key and the registries,
# nor the engine itself
world
mkdir -p "$HOME/.ai-containers/default/.claude"
printf '%s\n' "$HOME" > "$ENG/projects.conf"
rmrun "$HOME" --yes; rc=$?
ok "rm refuses a project registered at \$HOME, and ~/.ai-containers is untouched" \
  bash -c '[ "$1" = 1 ] && grep -q "ERROR.*where every group" "$2" && [ -f "$3/project-id.key" ] && [ -d "$3/default/.claude" ] \
           && [ "$(cat "$4")" = "$5" ]' _ "$rc" "$TMP/out" "$HOME/.ai-containers" "$ENG/projects.conf" "$HOME"
world
ln -s "$HOME" "$W/homelink"; printf '%s\n' "$W/homelink" > "$ENG/projects.conf"
rmrun "$W/homelink" --yes; rc=$?
ok "rm refuses a project whose root is a symlink to \$HOME" \
  bash -c '[ "$1" = 1 ] && grep -q "ERROR.*where every group" "$2" && [ -f "$3/project-id.key" ] && [ -d "$3/default/.claude" ]' \
  _ "$rc" "$TMP/out" "$HOME/.ai-containers"
world
mkdir -p "$W/eroot/.ai-containers"; cp -a "$ENG" "$W/eroot/.ai-containers/base"
printf '%s\n' "$W/eroot" > "$W/eroot/.ai-containers/base/projects.conf"
( cd "$TMP" && bash "$W/eroot/.ai-containers/base/project.sh" rm "$W/eroot" --yes ) > "$TMP/out" 2>&1 < /dev/null; rc=$?
ok "rm refuses a project whose .ai-containers holds the engine it runs from" \
  bash -c '[ "$1" = 1 ] && grep -q "ERROR.*holds this engine" "$2" && [ -f "$3/project.sh" ]' \
  _ "$rc" "$TMP/out" "$W/eroot/.ai-containers/base"
# compared per path component: ~/.ai-containers-old is not ~/.ai-containers
world
O="$HOME/.ai-containers-old/proj"; mkproj "$O"
rmrun "$O" --yes; rc=$?
ok "rm removes a project under ~/.ai-containers-old, which only starts like ~/.ai-containers" \
  bash -c '[ "$1" = 0 ] && [ ! -e "$2/.ai-containers" ] && [ -f "$3/project-id.key" ]' _ "$rc" "$O" "$HOME/.ai-containers"
rm -rf "$HOME/.ai-containers-old" "$HOME/.ai-containers/default"

# a copy another home made on a shared daemon — the same user name in another
# WSL distro gives the same paths — is not this project's to remove
world; A="$W/alpha"; mkproj "$A"; mkbase app
mkwc app 1 "$A/.ai-containers" "$CLEAN"
WC_OWNER="sha256:$(printf '%064d' 9)" mkwc app 2 "$A/.ai-containers" "$CLEAN"
WC_OWNER='' mkwc app 3 "$A/.ai-containers" "$CLEAN"
rmrun "$A" --yes; rc=$?
ok "rm keeps a working copy another home made, launched from the same path, and removes this home's and an unlabelled one" \
  bash -c '[ "$1" = 0 ] && [ -d "$2/ai-containers-repo-app--wc-2" ] && [ ! -d "$2/ai-containers-repo-app--wc-1" ] && [ ! -d "$2/ai-containers-repo-app--wc-3" ] \
           && ! grep -qxF "docker volume rm ai-containers-repo-app--wc-2" "$3"' _ "$rc" "$VOLS" "$DOCKER_LOG"
ok "  … naming it as kept" \
  hasx "  working copy ai-containers-repo-app--wc-2 (app, launched from $A/.ai-containers) — kept: made by another home or user on this docker"

# a copy launched from a directory in the project that holds a launcher of its
# own is that (unregistered) project's
world; A="$W/alpha"; mkproj "$A"; mkbase app
mkdir -p "$A/sub/.ai-containers"; : > "$A/sub/.ai-containers/sandbox.sh"; : > "$A/sub/.ai-containers/sandbox-common.sh"
mkwc app 1 "$A/.ai-containers" "$CLEAN"; mkwc app 2 "$A/sub/.ai-containers" "$CLEAN"; mkwc app 3 "$A/sub" "$CLEAN"
rmrun "$A" --yes; rc=$?
ok "rm keeps a working copy launched from a directory in the project that holds a launcher of its own" \
  bash -c '[ "$1" = 0 ] && [ -d "$2/ai-containers-repo-app--wc-2" ] && [ ! -d "$2/ai-containers-repo-app--wc-1" ] && [ ! -d "$2/ai-containers-repo-app--wc-3" ]' \
  _ "$rc" "$VOLS"
ok "  … naming it as kept, with where it was launched from" \
  hasx "  working copy ai-containers-repo-app--wc-2 (app, launched from $A/sub/.ai-containers) — kept: launched from $A/sub/.ai-containers, which holds a launcher of its own"

# a project whose own sandbox.local.env names its repo volumes under another
# REPO_VOLUME_PREFIX: rm would see other copies than its launcher makes
world; A="$W/alpha"; mkproj "$A" '' $'REPO_VOLUME_PREFIX=other\n'
mkvol other-repo-app "ai-containers.repo=app" "ai-containers.type=git" "ai-containers.source=https://example.invalid/app.git"
mkvol other-repo-app--wc-1 "ai-containers.workcopy=1" "ai-containers.repo=app" "ai-containers.launch-dir=$A/.ai-containers" "ai-containers.owner=$OWN"
printf '%s' "$CLEAN" > "$VOLS/other-repo-app--wc-1/inspect"
rmrun "$A" --yes; rc=$?
ok "rm refuses a project whose sandbox.local.env sets another REPO_VOLUME_PREFIX, saying how to run it" \
  bash -c '[ "$1" = 1 ] && grep -qF "names its repo volumes under REPO_VOLUME_PREFIX=other (from its sandbox.local.env)" "$2" \
           && grep -qxF "         REPO_VOLUME_PREFIX=other ./project.sh rm $3" "$2" \
           && [ -d "$3/.ai-containers" ] && grep -qxF "$3" "$4" && ! grep -q "^docker volume rm" "$5"' \
  _ "$rc" "$TMP/out" "$A" "$ENG/projects.conf" "$DOCKER_LOG"
( export REPO_VOLUME_PREFIX=other; rmrun "$A" --yes ); rc=$?
ok "  … and run so, removes the copies under that prefix" \
  bash -c '[ "$1" = 0 ] && [ ! -d "$2/other-repo-app--wc-1" ] && [ ! -e "$3/.ai-containers" ]' _ "$rc" "$VOLS" "$A"

# a project whose root may be on a drive that is not mounted: rm names why, and
# what to do if it was moved, and goes on when told to
world; mkdir -p "$W/other" "$W/drive"; D="$W/drive/proj"; printf '%s\n' "$D" > "$ENG/projects.conf"
rmrun "$D" --yes; rc=$?
ok "rm lists a project whose root may be on an unmounted drive with why, and the mv way out, then removes its line" \
  bash -c '[ "$1" = 0 ] && grep -qxF "  directory   $2/.ai-containers (not there: it may be on a drive that is not mounted: $3 is empty)" "$4" \
           && grep -qxF "              If $2 was moved rather than deleted, answer no and run ./project.sh mv $2 <new-dir>:" "$4" \
           && grep -qxF "              rm would remove its working copies, which mv carries to the new place." "$4" && ! grep -qxF "$2" "$5"' \
  _ "$rc" "$D" "$W/drive" "$TMP/out" "$ENG/projects.conf"
ok "  … and does not list the root, which is not there, as left empty" lacks "  directory   $D (it holds nothing else)"
# with no settings and no image-projects.conf line, the image is found by its id only
world; A="$W/alpha"; mkdir -p "$A/.ai-containers"; printf '%s\n' "$A" > "$ENG/projects.conf"; ida="$(tid "$A/.ai-containers")"
rmrun "$A" --yes; rc=$?
ok "rm says how to find the image of a project with no settings that no image-projects.conf line names" \
  bash -c '[ "$1" = 0 ] && grep -qxF "              is listed by docker images --filter label=ai-containers.project=$2)" "$3" \
           && ! grep -qF "./project.sh gc removes the image" "$3"' _ "$rc" "$ida" "$TMP/out"
ok "  … and lists no image-projects.conf line, nor says it removed one" \
  bash -c '! grep -qF "image-projects.conf, once" "$1" && ! grep -qF "from image-projects.conf." "$1"' _ "$TMP/out"


world; S="$W/my proj"; mkproj "$S" '' $'REPO_VOLUME_PREFIX=other\n'
rmrun "$S" --yes
ok "the REPO_VOLUME_PREFIX refusal's command keeps a project path with a space as one argument" \
  bash -c '[ "$1" = "$2" ]' _ "$(cmd_word "REPO_VOLUME_PREFIX=other ./project.sh rm" "" "" 4)" "$S"
world; S="$W/my proj"; mkproj "$S"; mkbase app; mkwc app 1 "$S/.ai-containers" "$CLEAN"
export FAKE_FAIL_VOLUME_RM='*'
rmrun "$S" --yes
unset FAKE_FAIL_VOLUME_RM
ok "rm's run-it-again command keeps a project path with a space as one argument" \
  bash -c '[ "$1" = "$2" ]' _ "$(cmd_word "again once it can be" "run " " again" 3)" "$S"
world; S="$W/my proj"; mkproj "$S"; rm -rf "$S/.ai-containers"
rmrun "$S"
ok "rm's mv hint keeps a project path with a space as one argument" \
  bash -c '[ "$1" = "$2" ]' _ "$(cmd_word "answer no and run ./project.sh mv" "and run " " <new-dir>" 3)" "$S"
world; mkproj "$W/a1" '' $'AI_CONTAINER_GROUP=my group\n'
rmrun "$W/a1" --yes
ok "rm's ./group.sh rm keeps a group name with a space as one argument" \
  bash -c '[ "$1" = "my group" ]' _ "$(cmd_word "remove it with ./group.sh rm" "remove it with " "" 3)"

# what it refuses on the command line, by its exit status
world; A="$W/alpha"; mkproj "$A"
rm_refused() {  # <what> <rm's arguments…>
  rmrun "${@:2}"; local rc=$?
  ok "rm $1 exits 1, saying why, and removes nothing" \
    bash -c '[ "$1" = 1 ] && grep -q "^ERROR: " "$2" && [ -d "$3/.ai-containers" ] && ! grep -q "About to remove" "$2"' _ "$rc" "$TMP/out" "$A"
}
rm_refused "with an unknown flag" "$A" --bogus
rm_refused "with a second project" "$A" "$W/other"
rm_refused "with no project"

# What only a change made while rm runs reaches: $TMP/hook holds a docker that,
# before a `volume rm`, runs HOOK_VOLRM (the change), then hands the call to the
# fake; and an rm that, asked to remove RM_KEEP, reports success and leaves a
# directory there (a launch that made it again).
mkdir -p "$TMP/hook"
cat > "$TMP/hook/docker" <<'HOOK'
#!/usr/bin/env bash
if [[ "$1 ${2-}" == "volume rm" && -n "${HOOK_VOLRM:-}" ]]; then bash -c "$HOOK_VOLRM"; fi
exec "$(dirname "$0")/../bin/docker" "$@"
HOOK
{ printf '#!/usr/bin/env bash\n'
  printf 'if [[ -n "${RM_KEEP:-}" && "$*" == "-rf -- $RM_KEEP" ]]; then %q "$@"; mkdir -p "$RM_KEEP"; exit 0; fi\n' "$(command -v rm)"
  printf 'exec %q "$@"\n' "$(command -v rm)"; } > "$TMP/hook/rm"
chmod +x "$TMP/hook/docker" "$TMP/hook/rm"
world; A="$W/alpha"; mkproj "$A" $'IMAGE_NAME=img-alpha\n'; built "$A" img-alpha; ida="$(tid "$A/.ai-containers")"
mkbase app; mkwc app 1 "$A/.ai-containers" "$CLEAN"
( export PATH="$TMP/hook:$PATH" HOOK_VOLRM="mv '$A/.ai-containers' '$A/moved' && ln -s '$A/moved' '$A/.ai-containers'"
  rmrun "$A" --yes ); rc=$?
ok "rm stops, exit 1, at an .ai-containers that became a link after the listing, keeping both registry lines" \
  bash -c '[ "$1" = 1 ] && grep -qF "has become a link since it was checked" "$2" && [ -L "$3/.ai-containers" ] && [ -f "$3/moved/sandbox.env" ] \
           && grep -qxF "$3" "$4" && grep -qF "$5" "$6"' _ "$rc" "$TMP/out" "$A" "$ENG/projects.conf" "$ida" "$IP"
world; A="$W/alpha"; mkproj "$A"; ida="$(tid "$A/.ai-containers")"; printf '%s|%s\n' "$ida" "$(cd "$A/.ai-containers" && pwd -P)" > "$IP"
( export PATH="$TMP/hook:$PATH" RM_KEEP="$A/.ai-containers"; rmrun "$A" --yes ); rc=$?
ok "rm stops, exit 1, when .ai-containers is still there after rm -rf said it removed it, keeping both registry lines" \
  bash -c '[ "$1" = 1 ] && grep -qF "ERROR: could not remove $3/.ai-containers" "$2" && grep -qxF "$3" "$4" && grep -qF "$5" "$6" \
           && ! grep -qF "Removed $3/.ai-containers." "$2"' _ "$rc" "$TMP/out" "$A" "$ENG/projects.conf" "$ida" "$IP"
# the root goes only if the listing said so: one emptied while rm ran stays
world; A="$W/alpha"; mkproj "$A"; printf 'hi\n' > "$A/README"; mkbase app; mkwc app 1 "$A/.ai-containers" "$CLEAN"
( export PATH="$TMP/hook:$PATH" HOOK_VOLRM="rm -f '$A/README'"; rmrun "$A" --yes ); rc=$?
ok "rm keeps a root it did not list as left empty, though it is empty by the end" \
  bash -c '[ "$1" = 0 ] && [ ! -e "$2/README" ] && [ -d "$2" ] && ! grep -qF "Removed the empty directory" "$3"' _ "$rc" "$A" "$TMP/out"

# a registry it cannot rewrite stops it, exit 1, before the lines a re-run needs
fake_mktemp
world; A="$W/alpha"; mkproj "$A"; ida="$(tid "$A/.ai-containers")"; printf '%s|%s\n' "$ida" "$(cd "$A/.ai-containers" && pwd -P)" > "$IP"
( export FAKE_MKTEMP_BAD='.image-projects.conf.new.*' FAKE_MKTEMP_HOW=dir; rmrun "$A" --yes ); rc=$?
rm -rf "$HOME/.ai-containers"/.image-projects.conf.new.*
ok "rm exits 1 when its image-projects.conf line cannot be dropped, keeping the projects.conf line" \
  bash -c '[ "$1" = 1 ] && grep -qxF "       The projects.conf line is kept; run ./project.sh rm $3 again." "$2" && grep -qxF "$3" "$4" \
           && grep -qF "$5" "$6" && ! grep -q "^OK:" "$2"' _ "$rc" "$TMP/out" "$A" "$ENG/projects.conf" "$ida" "$IP"
world; A="$W/alpha"; mkproj "$A"
( export FAKE_MKTEMP_BAD='.projects.conf.new.*' FAKE_MKTEMP_HOW=dir; rmrun "$A" --yes ); rc=$?
rm -rf "$ENG"/.projects.conf.new.*
ok "rm exits 1 when its projects.conf line cannot be dropped" \
  bash -c '[ "$1" = 1 ] && grep -qxF "$3" "$4" && ! grep -q "^OK:" "$2" && ! grep -qF "from projects.conf." "$2"' \
  _ "$rc" "$TMP/out" "$A" "$ENG/projects.conf"
rm -f "$TMP/bin/mktemp"

# ── rm: the project's sets of copies ──
# setproj: a registered project alpha, a repository beside it, and sets 1 and 3 with a copy
# of each; what a launch would never touch is there to be seen untouched.
setproj() {
  world; A="$W/alpha"; mkproj "$A" "${1-}" "${2-}"; printf 'mine\n' > "$A/README"; mkdir -p "$W/specs"; printf 'mine\n' > "$W/specs/README"
  PA="$(phys "$A")"; PS="$(phys "$W/specs")"; D="$COP/alpha"
  mkset "$A" 1 "$PA" "$PS"; mkset "$A" 3 "$PA" "$PS"
}
kept_all() {  # neither set lost anything, the project is as it was, and nobody has a set
  [[ -f "$D/1/alpha/file" && -f "$D/3/specs/file" && -f "$D/.sets/3/original.alpha" && -d "$A/.ai-containers" ]] \
    && grep -qxF -- "$A" "$ENG/projects.conf" && ! logged '^docker (volume rm|rmi)' && no_records "$D"
}
# work3: unfinished work in set 3; lists3: rm said all of it, as copies_describe tells it
lists3() {
  printf '%s\n' "  set 3       $D/3 (specs, alpha) — UNFINISHED WORK" \
    "              specs, on main:" "                1 new file in .claude/worktrees/a" "                3 files changed" "                1 stash" "                merge half done" \
    "              alpha, on feat/x:" "                2 commits not pushed" > "$TMP/expect"
  [[ "$(grep -A7 -F "  set 3 " "$TMP/out")" == "$(cat "$TMP/expect")" ]]
}
work3() {
  judged 3.alpha 'HEAD\t.\tfeat/x' 'WORK\t.\tbranch\tfeat/x' 'WORK\t.\tcommits\tfeat/x: 2' DONE
  judged 3.specs 'HEAD\t.\tmain' 'WORK\t.claude/worktrees/a\tuntracked\t1' 'WORK\t.\tchange\t3' 'WORK\t.\tstash\t1' 'WORK\t.\toperation\tmerge' DONE
}
for how in 1 0; do
  setproj; printf '#!/bin/sh\n[ $# != 0 ] || exit %s\nexec "$REAL_MKTEMP" "$@"\n' "$how" > "$TMP/bin/mktemp"; chmod +x "$TMP/bin/mktemp"; hash -r
  rmrun "$A" --yes; rc=$?; rm -f "$TMP/bin/mktemp"; hash -r
  ok "rm where there is no room to look at the sets says so, and removes nothing (mktemp ends with $how, and says nothing)" \
    eval '[[ "$rc" == 1 ]] && hasx "ERROR: no temporary file can be made (TMPDIR: ${TMPDIR:-not set}); the sets of copies cannot be looked at, and nothing was removed." && kept_all'
done

setproj; mkset "$W/specs" 1 "$PS"; : > "$D/.DS_Store"; mkdir -p "$TMP/empty"
TMPDIR="$TMP/empty" rmrun "$A" --yes; rc=$?
ok "rm leaves no temporary file" bash -c '[ -z "$(ls -A "$1")" ]' _ "$TMP/empty"
ok "rm --yes removes the project's sets, and its folder of copies" bash -c '[ "$1" = 0 ] && [ ! -e "$2" ]' _ "$rc" "$D"
ok "  … another project's sets and the originals are as they were" \
  bash -c '[ -f "$1/specs/1/specs/file" ] && [ "$(cat "$2/README" "$3/README")" = "$(printf "mine\nmine")" ]' _ "$COP" "$A" "$W/specs"
sets_listed() {
  hasx "  copies      $D (its sets of copies)" && hasx "  set 1       $D/1 (specs, alpha) — nothing unfinished" \
    && hasx "  set 3       $D/3 (specs, alpha) — nothing unfinished" && lacks "unfinished work or not checked"
}
ok "  … having listed each set with its folder and what is in it" sets_listed
ok "  … and says what it removed" bash -c 'grep -qxF "Removed set 1 of the copies." "$1" && grep -qxF "Removed set 3 of the copies." "$1" && grep -qxF "Removed $2." "$1"' _ "$TMP/out" "$D"

setproj; work3
rmrun "$A"; rc=$?
ok "rm lists all that a set with unfinished work holds" lists3
ok "  … and says which sets those are" hasx "1 set(s) of copies with unfinished work or not checked: 3."
ok "  … without a terminal and --yes, it removes nothing, and lets the sets go" bash -c '[ "$1" = 1 ] && grep -qxF "Nothing was removed." "$2"' _ "$rc" "$TMP/out"
ok "  … none of it" kept_all
rmrun "$A" --yes; rc=$?
ok "rm --yes refuses where a set holds unfinished work, and names it with what it holds" \
  bash -c '[ "$1" = 1 ] && grep -qxF "ERROR: --yes does not remove unfinished work, and set(s) 3 of the copies hold some, or could" "$2"' _ "$rc" "$TMP/out"
ok "  … with what it holds" lists3
ok "  … and says the two ways on" \
  bash -c 'grep -qxF "         ./project.sh rm $1" "$2" && grep -qxF "         cd $1/.ai-containers && ./copies.sh rm 3" "$2"' _ "$A" "$TMP/out"
ok "  … before it has removed anything" kept_all
asked n rm "$A"
ok "rm asks once, also about unfinished work, and no keeps everything" bash -c '[ "$1" = 1 ] && [ "$(grep -oF "[y/N]" "$2" | wc -l)" -eq 1 ]' _ "$ASKED" "$TMP/out"
ok "  … all of it" kept_all
asked y rm "$A"
ok "  … yes removes the sets with the project" bash -c '[ "$1" = 0 ] && [ ! -e "$2" ] && [ ! -e "$3/.ai-containers" ] && ! grep -qxF "$3" "$4"' _ "$ASKED" "$D" "$A" "$ENG/projects.conf"

setproj; judged 1.specs 'HEAD\t.\tmain' 'WORK\t.\tunread\tthe index'
rmrun "$A" --yes; rc=$?
ok "rm --yes refuses where a set could not be read to its end" \
  bash -c '[ "$1" = 1 ] && grep -qxF "$3" "$2" && grep -qxF "                not checked: the index" "$2" && grep -qF "set(s) 1 of the copies" "$2"' \
  _ "$rc" "$TMP/out" "  set 1       $D/1 (specs, alpha) — NOT CHECKED, so it can hold work that is not listed"
ok "  … nothing is removed" kept_all
setproj; export FAKE_NO_SEED=1
rmrun "$A" --yes; rc=$?
unset FAKE_NO_SEED
ok "rm --yes refuses where the image that looks at the sets cannot be had" \
  bash -c '[ "$1" = 1 ] && grep -qF "set(s) 1 3 of the copies" "$2" && grep -qxF "                not checked: the image ai-containers-seed is not there" "$2" \
           && [ "$(grep -c "^docker build" "$3")" = 1 ] && [ "$(grep -c "^COPIES: looking" "$2")" = 1 ]' _ "$rc" "$TMP/out" "$DOCKER_LOG"
ok "  … nothing is removed" kept_all
setproj; mkdir -p "$D/3/notes"
rmrun "$A" --yes; rc=$?
ok "rm --yes refuses where something is in a set that no launch made" \
  bash -c '[ "$1" = 1 ] && grep -qxF "  set 3       $3/3 (specs, alpha, notes) — NOT CHECKED, so it can hold work that is not listed" "$2"' _ "$rc" "$TMP/out" "$D"

# files that git ignores go with a set, and hold nothing back. The words are copies_describe's
# and its own test's; here it matters that the user is told of the file.
tells_of() { grep -qE -- "^ +$1( |\$)" "$TMP/out"; }              # <file, as a pattern>
setproj; judged 1.alpha 'HEAD\t.\tmain' 'IGNORED\t.env' DONE
judged 3.specs 'HEAD\t.\tmain' "$(printf 'IGNORED\\tbuild/%s.o\\n' {1..60})IGNORED\tnotes.txt" DONE
rmrun "$A" --yes; rc=$?
ok "rm lists the ignored files that are new or changed since a copy was made, and --yes goes on" \
  bash -c '[ "$1" = 0 ] && grep -qxF "  set 1       $3/1 (specs, alpha) — nothing unfinished" "$2" && [ ! -e "$3" ]' _ "$rc" "$TMP/out" "$D"
ok "  … by its name" tells_of '\.env'
ok "  … the user's own file, too, where a build has left many" tells_of 'notes\.txt'
setproj; rm -rf "$W/specs"
rmrun "$A" --yes; rc=$?
ok "rm says where the original of a copy is gone, so that the files that git ignores there may be the last" \
  bash -c '[ "$1" = 0 ] && [ "$(grep -c "^                made from $3, which is not there: " "$2")" = 2 ]' _ "$rc" "$TMP/out" "$PS"

# what the list says holds when it is answered
setproj; MEANWHILE='printf "new\n" > "$D/1/alpha/written-meanwhile"' asked y rm "$A"
ok "rm removes nothing where something was written into a set while the question stood" \
  bash -c '[ "$1" = 1 ] && grep -qF "ERROR: set 1 has changed since it was listed, so nothing is removed." "$2" && [ -f "$3/1/alpha/written-meanwhile" ]' _ "$ASKED" "$TMP/out" "$D"
ok "  … nothing at all" kept_all
# late: an rm that, once it has removed <set 1>, lets something be written into set 3
mkdir -p "$TMP/bin-late"
printf '#!/usr/bin/env bash\n%q "$@"; rc=$?\nif [[ "${!#}" == "$LATE/1" ]]; then echo new > "$LATE/3/alpha/written-late"; fi\nexit "$rc"\n' "$(command -v rm)" > "$TMP/bin-late/rm"; chmod +x "$TMP/bin-late/rm"
setproj
LATE="$D" PATH="$TMP/bin-late:$PATH" rmrun "$A" --yes; rc=$?
ok "rm stops at a set into which something was written while it removed another" \
  bash -c '[ "$1" = 1 ] && [ ! -e "$2/1" ] && [ -f "$2/3/alpha/written-late" ] && [ -f "$2/3/specs/file" ] && [ -d "$3/.ai-containers" ] && grep -qxF "$3" "$4"' \
  _ "$rc" "$D" "$A" "$ENG/projects.conf"
ok "  … and says what is gone and what is not, and nothing that is untrue" \
  bash -c 'grep -qE "^ERROR: set 3 has changed since it was listed, and stays\\. New or changed: .*/alpha/3/alpha(/written-late)?\\. Look at it, and run this again\\.$" "$1" \
           && grep -qxF "       Sets of copies removed: 1. Still there: 3." "$1" && ! grep -q "nothing is removed" "$1"' _ "$TMP/out"
setproj; mkbase app; mkwc app 1 "$A/.ai-containers" "$CLEAN"
( export PATH="$TMP/hook:$PATH" HOOK_VOLRM="echo new > '$D/1/alpha/written-late'"; rmrun "$A" --yes ); rc=$?
ok "  … also where that is the first of them" \
  bash -c '[ "$1" = 1 ] && [ -f "$2/1/alpha/written-late" ] && [ -f "$2/3/alpha/file" ] && grep -qxF "       Sets of copies removed: none. Still there: 1 3." "$3"' _ "$rc" "$D" "$TMP/out"
setproj; work3; MEANWHILE='printf "new\n" > "$D/3/alpha/written-meanwhile"' asked y rm "$A"
ok "  … also in one with unfinished work" bash -c '[ "$1" = 1 ] && [ -f "$2/3/alpha/written-meanwhile" ]' _ "$ASKED" "$D"

# a real copy, looked at by the real copy-judge.sh
if command -v git >/dev/null 2>&1; then
  setproj; G="$D/3/alpha"
  [[ "$G" == "$(phys "$TMP")"/?* && -d "$G" ]] || { printf 'SCAFFOLD-FAILED: no copy of this test: [%s]\n' "$G"; exit 1; }
  ( cd "$G" || exit 1
    export GIT_CONFIG_GLOBAL=/dev/null GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.invalid GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.invalid
    git init -q -b main . && printf '.env\n' > .gitignore && git add . && git commit -qm one \
      && git remote add origin https://example.invalid/alpha.git && git update-ref refs/remotes/origin/main HEAD \
      && git symbolic-ref refs/remotes/origin/HEAD refs/remotes/origin/main && git checkout -qb feat/PRD-12-3 \
      && git commit -q --allow-empty -m two && git commit -q --allow-empty -m three ) >"$TMP/git.out" 2>&1 || fail "SCAFFOLD: git: $(cat "$TMP/git.out")"
  touch -t 202001010000 "$D/.sets/3/made.alpha"; printf 'x\n' > "$G/.env"
  rmrun "$A"
  ok "rm says of a real repository which branch is unfinished" \
    bash -c 'grep -qxF "$1" "$2" && grep -qxF "              alpha, on feat/PRD-12-3:" "$2" && grep -q "^ *2 commits" "$2"' \
    _ "  set 3       $D/3 (specs, alpha) — UNFINISHED WORK" "$TMP/out"
  ok "  … and which ignored file is new" tells_of '\.env'
else printf 'SKIP: a real repository in a set (no git here)\n'; fi

# somebody has a set
setproj; printf 'alpha/3|%s|bookstore-3-4711\n' "$OWN" > "$FAKE_SETS"; printf 'bookstore-3-4711|some-image|%s/3/alpha\n' "$D" > "$FAKE_RUNNING"
rmrun "$A" --yes; rc=$?
ok "rm refuses while a container works in a set, which nothing but its label tells, naming both" \
  bash -c '[ "$1" = 1 ] && grep -qxF "ERROR: a container of this project is running: bookstore-3-4711 (set 3). Stop it first; nothing was removed." "$2"' _ "$rc" "$TMP/out"
ok "  … nothing is removed" kept_all
setproj; holds "$A" 3
rmrun "$A" --yes; rc=$?
ok "rm refuses while a launch has a set, naming it" \
  bash -c '[ "$1" = 1 ] && grep -qxF "ERROR: set 3 of this project'"'"'s copies is in use by a launch. End that first, or wait a moment; nothing was removed." "$2" && ! grep -q "About to remove" "$2"' _ "$rc" "$TMP/out"
let_go; rm -f "$D/.sets/3/launch"
ok "  … nothing is removed, and set 1 is let go again" kept_all
setproj; rm -f "$TMP/taken"
export FAKE_DURING="source '$ENG/copies-lib.sh'; copies_project '$A/.ai-containers'; copies_hold 1; echo \$? > '$TMP/taken'"
rmrun "$A" --yes; rc=$?
unset FAKE_DURING
ok "no launch can take a set while rm looks at it" bash -c '[ "$1" = 0 ] && [ "$(cat "$2")" = 1 ]' _ "$rc" "$TMP/taken"
[ "$(cat "$TMP/taken")" = 1 ] || printf 'the launch that wanted a set got %s\n' "$(cat "$TMP/taken" 2>&1)" | marked
setproj
export FAKE_DURING="source '$ENG/copies-lib.sh'; copies_project '$A/.ai-containers'; copies_pick new; mkdir -p '$D/2/alpha'; copies_release"
rmrun "$A" --yes; rc=$?
unset FAKE_DURING
ok "rm removes no set that a launch made after the listing: it stops there" \
  bash -c '[ "$1" = 1 ] && grep -qF "ERROR: a launch has made a set of copies since the listing" "$2" && [ -d "$3/2/alpha" ]' _ "$rc" "$TMP/out" "$D"
ok "  … nothing is removed" kept_all

# where they are found
world; A="$W/alpha"; mkproj "$A"; mkproj "$W/x/alpha"; mkset "$W/x/alpha" 1
T="$(bash -c 'source "$1/copies-lib.sh"; copies_names "$2"' _ "$ENG" "$(phys "$A")/.ai-containers" | tail -1)"
SETS_AS="$T" mkset "$A" 1 "$(phys "$A")"
rmrun "$A" --yes; rc=$?
ok "rm finds a folder of copies whose name has the tag, and leaves the plain one to the project it belongs to" \
  bash -c '[ "$1" = 0 ] && [[ "$2" == alpha_[0-9]* ]] && [ ! -e "$3/$2" ] && [ -d "$3/alpha/1" ]' _ "$rc" "$T" "$COP"
ok "  … and has nothing to say of that one" bash -c '! grep -qF "$1 " "$2"' _ "$COP/alpha" "$TMP/out"
setproj; rm -rf "$A/.ai-containers"
rmrun "$A" --yes; rc=$?
ok "rm removes the sets of a project whose .ai-containers is already gone" bash -c '[ "$1" = 0 ] && [ ! -e "$2" ]' _ "$rc" "$D"
ok "  … saying that mv would carry them" hasx "              The same goes for its sets of copies."
setproj; work3; rm -rf "$A/.ai-containers"
rmrun "$A" --yes; rc=$?
ok "  … but not unfinished ones, and names no copies.sh where there is none" \
  bash -c '[ "$1" = 1 ] && [ -f "$2/3/alpha/file" ] && grep -qF "run this without --yes:" "$3" && ! grep -qF "copies.sh" "$3"' _ "$rc" "$D" "$TMP/out"
world; A="$W/alpha"; mkproj "$A" '' "SANDBOX_COPIES_DIR=$W/elsewhere"$'\n'; PA="$(phys "$A")"
was="$COP" COP="$W/elsewhere"; mkset "$A" 1 "$PA"; COP="$was"
rmrun "$A" --yes; rc=$?
ok "rm looks where the project's sandbox.local.env puts the copies" bash -c '[ "$1" = 0 ] && [ -d "$2" ] && [ -z "$(ls -A "$2")" ]' _ "$rc" "$W/elsewhere"
setproj '' "SANDBOX_COPIES_DIR=$W/elsewhere"$'\n'; mv "$COP" "$W/shell"
SANDBOX_COPIES_DIR="$W/shell" rmrun "$A" --yes; rc=$?
ok "  … or where the shell does, which the launcher reads first" bash -c '[ "$1" = 0 ] && [ -d "$2" ] && [ ! -e "$2/alpha" ]' _ "$rc" "$W/shell"
setproj '' $'SANDBOX_COPIES_DIR=copies\n'
rmrun "$A" --yes; rc=$?
ok "rm refuses where the folder for the copies cannot be told, saying why" \
  bash -c '[ "$1" = 1 ] && grep -qF "ERROR: SANDBOX_COPIES_DIR has to be an absolute path" "$2" && grep -qF "whether this project has sets of copies cannot be told; refusing. Nothing was removed." "$2"' _ "$rc" "$TMP/out"
ok "  … nothing is removed" kept_all

# a link in the place of the default folder, where no launch would make a set
world; A="$W/alpha"; mkproj "$A"; mkdir "$W/disk"; ln -s "$W/disk" "$COP"
rmrun "$A" --yes; rc=$?
ok "rm of a project without copies does not mind that ~/ai-containers-copies is a link, and says nothing of it" \
  bash -c '[ "$1" = 0 ] && [ ! -e "$2/.ai-containers" ] && ! grep -qi "cop[iy]" "$3"' _ "$rc" "$A" "$TMP/out"
world; A="$W/alpha"; mkproj "$A"; ln -s "$W/not-there" "$COP"
rmrun "$A" --yes; rc=$?
ok "  … also when it leads nowhere" bash -c '[ "$1" = 0 ] && ! grep -qi "cop[iy]" "$2"' _ "$rc" "$TMP/out"
world; A="$W/alpha"; mkproj "$A" $'SANDBOX_COPIES=specs\n'; ln -s "$W/not-there" "$COP"
rmrun "$A" --yes; rc=$?
ok "  … but refuses where the project's settings ask for copies" \
  bash -c '[ "$1" = 1 ] && grep -qF "ERROR: the folder for the copies is a link" "$2" && [ -d "$3/.ai-containers" ]' _ "$rc" "$TMP/out" "$A"
world; A="$W/alpha"; mkproj "$A" '' $'SANDBOX_COPIES_DIR=copies\n'
rmrun "$A" --yes; rc=$?
ok "  … and does not mind one that a setting names either" bash -c '[ "$1" = 0 ] && [ ! -e "$2/.ai-containers" ]' _ "$rc" "$A"
setproj '' "SANDBOX_COPIES_DIR=$W/link"$'\n'; mv "$COP" "$W/disk"; ln -s "$W/disk" "$W/link"
rmrun "$A" --yes; rc=$?
ok "  … but refuses where the project has sets behind such a one" \
  bash -c '[ "$1" = 1 ] && grep -qF "ERROR: the folder for the copies is a link" "$2" && [ -f "$3/alpha/3/alpha/file" ]' _ "$rc" "$TMP/out" "$W/disk"
setproj; mv "$COP" "$W/disk"; ln -s "$W/disk" "$COP"
rmrun "$A" --yes; rc=$?
ok "  … or behind the link" \
  bash -c '[ "$1" = 1 ] && grep -qF "ERROR: the folder for the copies is a link" "$2" && [ -d "$3/.ai-containers" ]' _ "$rc" "$TMP/out" "$A"
ok "  … nothing is removed" kept_all
rm -f "$COP"

# a copy in a Docker volume goes with its set; one in another Docker only where somebody was asked
setproj; mksetvol "$A" 3 app
rmrun "$A" --yes; rc=$?
ok "rm removes the volume that a set has a copy in" bash -c '[ "$1" = 0 ] && [ ! -e "$2" ] && [ ! -e "$3" ]' _ "$rc" "$D" "$VOLS/$VOL"
ok "  … having named it" has_line "(app in the volume $VOL, specs, alpha) — nothing unfinished"
setproj; mksetvol "$A" 3 app another-docker
rmrun "$A" --yes; rc=$?
ok "rm --yes removes nothing where a volume is in another Docker" bash -c '[ "$1" = 1 ] && [ -d "$2" ]' _ "$rc" "$VOLS/$VOL"
ok "  … nothing at all" kept_all
stays="The volume $VOL is in the Docker another-docker, and stays there. Only what is on record here goes, and then nothing knows of it any more. If you have only switched to another Docker: with that one again, the set is as it was."
ok "  … and says so" has_line "$stays"
asked "y" rm "$A"; rc="$ASKED"
ok "rm with a yes to that removes what is on record, and leaves the volume" bash -c '[ "$1" = 0 ] && [ ! -e "$2" ] && [ -f "$3/data/file" ]' _ "$rc" "$D" "$VOLS/$VOL"
ok "  … said before the question" has_line "$stays"
# and so does one that is not on record
setproj; mksetvol "$A" 3 app; : > "$D/.sets/3/volume.app"
rmrun "$A" --yes; rc=$?
ok "rm --yes removes nothing where a volume is not on record" bash -c '[ "$1" = 1 ] && [ -d "$2" ]' _ "$rc" "$VOLS/$VOL"
ok "  … nothing at all" kept_all
stays="The volume of the copy app is not on record, so nobody can say which one it is. It stays, with what is in it. If it is in this Docker, ./copies.sh gc names it, with the command that removes it."
ok "  … and says so" has_line "$stays"
asked "y" rm "$A"; rc="$ASKED"
ok "rm with a yes to that removes the project, and leaves the volume" bash -c '[ "$1" = 0 ] && [ ! -e "$2" ] && [ -f "$3/data/file" ]' _ "$rc" "$D" "$VOLS/$VOL"
ok "  … said before the question" has_line "$stays"

# e. a folder that lost its owner
setproj; work3; : > "$D/.sets/project"
rmrun "$A" --yes; rc=$?
ok "rm names the folder with this project's name that does not say whose sets it holds, and leaves it" \
  bash -c '[ "$1" = 0 ] && [ -f "$2/3/alpha/file" ] && grep -qxF "  copies      $2 — kept: its file .sets/project does not say which project it belongs to" "$3"' _ "$rc" "$D" "$TMP/out"
world; A="$W/alpha"; mkproj "$A"; mkdir -p "$COP/alpha/mine"
rmrun "$A" --yes; rc=$?
ok "  … but not a folder of the user's own" bash -c '[ "$1" = 0 ] && ! grep -qF "$2" "$3"' _ "$rc" "$COP" "$TMP/out"

# what stops it, and what stays
setproj; printf 'mine\n' > "$D/notes.txt"; : > "$D/.DS_Store"
rmrun "$A" --yes; rc=$?
ok "rm keeps a folder of copies that holds something of the user's" \
  bash -c '[ "$1" = 0 ] && [ "$(ls "$2")" = notes.txt ] && grep -qxF "NOTE: $2 holds more than sets of copies, and is kept." "$3"' _ "$rc" "$D" "$TMP/out"
if [[ "$(id -u)" == 0 ]]; then printf 'SKIP: a set that cannot be removed, a folder for the copies that cannot be read (running as root)\n'
else
  setproj; chmod 000 "$COP"
  rmrun "$A" --yes; rc=$?
  chmod 700 "$COP"
  ok "rm refuses where the folder for the copies cannot be read" \
    bash -c '[ "$1" = 1 ] && grep -qxF "ERROR: the folder for the copies may not be read: $3" "$2"' _ "$rc" "$TMP/out" "$COP"
  ok "  … nothing is removed" kept_all
  setproj; chmod 555 "$D"
  rmrun "$A" --yes; rc=$?
  chmod 755 "$D"
  ok "rm stops where a set cannot be removed, keeps the project, and says how to go on" \
    bash -c '[ "$1" = 1 ] && grep -qF "ERROR: set 1 cannot be removed whole" "$2" && grep -qF "run ./project.sh rm $3 again" "$2" && [ -d "$3/.ai-containers" ] && grep -qxF "$3" "$4" && [ -f "$5/3/alpha/file" ]' \
    _ "$rc" "$TMP/out" "$A" "$ENG/projects.conf" "$D"
  rmrun "$A" --yes; rc=$?
  ok "  … and run again, finishes" bash -c '[ "$1" = 0 ] && [ ! -e "$2" ] && [ ! -e "$3/.ai-containers" ]' _ "$rc" "$D" "$A"
fi
setproj; export FAKE_FAIL_VOLUME_RM='*'; mkbase app; mkwc app 1 "$A/.ai-containers" "$CLEAN"
rmrun "$A" --yes; rc=$?
unset FAKE_FAIL_VOLUME_RM
ok "rm that cannot remove a working copy has removed no set" bash -c '[ "$1" = 1 ] && [ -f "$2/1/alpha/file" ] && [ -f "$2/3/alpha/file" ]' _ "$rc" "$D"
setproj; mkbase app; mkwc app 1 "$A/.ai-containers" "$CLEAN"
( export PATH="$TMP/hook:$PATH" HOOK_VOLRM="mkdir -p '$D/7/alpha'"; rmrun "$A" --yes ); rc=$?
ok "rm keeps the project where a launch made a set while the others were removed" \
  bash -c '[ "$1" = 1 ] && [ -d "$2/7/alpha" ] && [ -f "$2/.sets/project" ] && [ -d "$3/.ai-containers" ] && grep -qF "run ./project.sh rm $3 again" "$4"' _ "$rc" "$D" "$A" "$TMP/out"
# The child that asks which sets there are can die before it has said anything.
cp "$ENG/copies-lib.sh" "$TMP/copies-lib.sh"; children_die "$ENG/copies-lib.sh" copies_sets || { echo "SCAFFOLD: a library whose children die"; exit 1; }
setproj
rmrun "$A" --yes; rc=$?
ok "rm does not take a list that got lost for no sets" \
  bash -c '[ "$1" = 0 ] && [ ! -e "$2" ] && [ ! -e "$3/.ai-containers" ]' _ "$rc" "$D" "$A"
cat "$TMP/copies-lib.sh" > "$ENG/copies-lib.sh"
# Nor by a list alone: here it says that there is none, whatever there is.
printf 'copies_sets() { COPIES_SETS=(); }\n' >> "$ENG/copies-lib.sh"
setproj
rmrun "$A" --yes; rc=$?
ok "rm keeps the records of the sets where the folder has some after all" \
  bash -c '[ "$1" = 1 ] && [ -f "$2/1/alpha/file" ] && [ -f "$2/.sets/3/original.alpha" ] && [ -f "$2/.sets/project" ] && [ -d "$3/.ai-containers" ]' _ "$rc" "$D" "$A"
cat "$TMP/copies-lib.sh" > "$ENG/copies-lib.sh"
# Where the folder itself gives no answer, nobody knows.
mkdir -p "$TMP/bin-lost"; printf '#!/usr/bin/env bash\n[[ " $* " != *" -name [1-9]* "* ]] || kill -KILL "$$"\nexec %q "$@"\n' "$(command -v find)" > "$TMP/bin-lost/find"; chmod +x "$TMP/bin-lost/find"
setproj; PATH="$TMP/bin-lost:$PATH" rmrun "$A" --yes; rc=$?
ok "rm keeps the folder and the project where nobody can say whether a set is left" \
  bash -c '[ "$1" = 1 ] && [ -f "$2/.sets/project" ] && [ -d "$3/.ai-containers" ] && grep -qF "ERROR: whether a set is left in $2 cannot be told" "$4"' _ "$rc" "$D" "$A" "$TMP/out"
world; A="$W/alpha"; mkproj "$A"; mkset "$A" 1; rm -rf "$COP/alpha/1" "$COP/alpha/.sets/1"
rmrun "$A" --yes; rc=$?
ok "rm removes a folder of copies that has no set left" \
  bash -c '[ "$1" = 0 ] && [ ! -e "$2" ] && grep -qxF "  copies      $2 (no set of copies is left in it)" "$3"' _ "$rc" "$COP/alpha" "$TMP/out"
setproj; judged 3.alpha "HEAD\\t.\\tmain" "WORK\\t.\\tbranch\\tx${ESC}[31m\xe2\x80\xaey" DONE
mkdir -p "$D/3/o${ESC}dd"; judged 1.specs 'HEAD\t.\tmain' "IGNORED\t${ESC}[2Jy.env" DONE
mkset "$A" 1 "$W/r"$'\xe2\x80\xae'epo
rmrun "$A"
ok "rm prints the name of a branch, a folder or a file without its control characters" \
  bash -c 'grep -qF "branch x??31m?y" "$1" && grep -qF "o?dd" "$1" && grep -qF " ??2Jy.env" "$1" && grep -qF "r?epo" "$1" && ! LC_ALL=C grep -q "$2\|$3" "$1"' _ "$TMP/out" "$ESC" $'\xe2\x80\xae'

# without copies
world; mkproj "$W/beta"; mkset "$W/beta" 1; A="$W/alpha"; mkproj "$A"
rmrun "$A" --yes; rc=$?
ok "rm of a project without copies asks docker nothing about them, and says nothing" \
  bash -c '[ "$1" = 0 ] && ! grep -q "copyset\|copy-judge" "$2" && ! grep -qi "copies\|set " "$3" && [ -f "$4/beta/.sets/project" ]' _ "$rc" "$DOCKER_LOG" "$TMP/out" "$COP"

echo
# shellcheck disable=SC2154  # fails is the counter tests/lib-project-tool.sh defines
[[ "$fails" == 0 ]] && { echo "ALL PASSED"; exit 0; } || { echo "$fails FAILED"; exit 1; }
