#!/usr/bin/env bash
# tests/test-copies-volumes-make.sh — copies-volumes.sh makes a copy of a registered repository,
# or takes the one that is there; and what stays where a launch is stopped on the way.
# shellcheck source=tests/lib-copies-volumes.sh
source "$(dirname "${BASH_SOURCE[0]}")/lib-copies-volumes.sh" || { echo 'SCAFFOLD-FAILED: no lib-copies-volumes.sh'; exit 1; }

# ── Making a copy ────────────────────────────────────────────────────────────

world; in_base bookstore; ensure
name="${OUT##*|}"; V="$VOLS/$name/data"
[[ "$OUT" =~ ^0\|bookstore\|1\|ai-containers-copy-bookstore-[a-z0-9]{12}$ ]] && pass "ensure: a copy of a registered repository is made in a volume of its own" || fail "ensure: a copy of a registered repository is made in a volume of its own: $OUT ($(said))"
is "ensure: which is the one volume that was made" "$name" "$(volumes)"
is "ensure: with labels that say whose it is, and where its records are" \
  "ai-containers.copies-dir=$SANDBOX_COPIES_DIR ai-containers.copy=1 ai-containers.launch-dir=$LAUNCHER ai-containers.owner=$OWNER ai-containers.repo=bookstore" "$(LC_ALL=C sort "${V%/data}/labels" | paste -sd ' ' -)"
is "ensure: it is a copy" "a main secret" "$(cat "$V/a.txt") $(git -C "$V" symbolic-ref --short HEAD) $(cat "$V/local.env")"
silent_on "ensure: what makes it has all that it reads beside it" "No such file"; silent_on "ensure: and nothing in it is missing" "not found"
is "ensure: it is on record" "@bookstore|$name this-docker|$WS/bookstore-1|https://example.invalid/bookstore.git" \
  "$(cat "$P/.sets/1/original.bookstore")|$(cat "$P/.sets/1/volume.bookstore")|$(cat "$P/.sets/1/path.bookstore")|$(cat "$P/.sets/1/source.bookstore")"
[[ "$(cat "$P/.sets/1/made.bookstore")" =~ ^[0-9]+\.[0-9]{9}$ ]] && pass "ensure: with the moment it was made" || fail "ensure: with the moment it was made: $(cat "$P/.sets/1/made.bookstore")"
is "ensure: what a container mounts read-only over something is there, as it has to be" "./|0|f f d f" \
  "$(cat "$V/.git/commondir")|$(wc -c < "$V/.git/config.worktree" | tr -d ' ')|$(for f in commondir config hooks config.worktree; do [[ -L "$V/.git/$f" ]] && echo l; [[ -d "$V/.git/$f" ]] && echo d || echo f; done | paste -sd ' ' -)"
is "ensure: first the file for older launchers and the volume's name go on record, then who is at it, then there is a volume, and the original comes last" \
  "create:.sets .sets/1 .sets/1/container .sets/1/container/bookstore .sets/1/making.bookstore .sets/1/volume.bookstore 1 1/@in-docker-volumes copying:.sets .sets/1 .sets/1/container .sets/1/container/bookstore .sets/1/making.bookstore .sets/1/volume.bookstore 1 1/@in-docker-volumes" "$(paste -sd ' ' "$FAKE/seen")"
is "ensure: what copies can write to the copy and to the folder for its settings alone; what looks comes after it" \
  "copying writes /copy /side user $(id -u):$(id -g) look writes /copy user $(id -u):$(id -g)" "$(sed 1d "$FAKE/ran" | paste -sd ' ' -)"
is "ensure: the base is claimed before, and let go after" "claim ai-containers-repo-bookstore copying release ai-containers-repo-bookstore" "$(paste -sd ' ' "$FAKE/claims")"
[[ ! -e "$P/.sets/1/making.bookstore" ]] && pass "ensure: nobody is at it any more" || fail "ensure: nobody is at it any more"
grep -q 'older version' "$P/1/@in-docker-volumes" && pass "ensure: the file in the set's folder says what it is for" || fail "ensure: the file in the set's folder says what it is for: $(cat "$P/1/@in-docker-volumes" 2>&1)"
pick; is "ensure: the next launch gets the set, for nothing is unfinished in it" "1|" "$OUT"

: > "$FAKE/ran"; ensure
is "found: the copy that is there is taken, and nothing is copied" "0|bookstore||$name look" "$OUT $(cut -d' ' -f1 "$FAKE/ran" | paste -sd ' ' -)"

# The launch is killed at each thing that it does. The next one has to find its way.
steps_of() {   # runs it to its end, and counts what it puts on record
  world; in_base bookstore
  lib 'eval "$(declare -f _copies_put | sed "1s/_copies_put/_real_put/")"; PUTS=0; _copies_put() { _real_put "$@" || return; PUTS=$(( PUTS + 1 )); echo "PUT ${1##*/}" >> "$TMP/puts"; }; copies_hold 1; '"$ENSURE"
}
rm -f "$TMP/puts"; steps_of; puts="$(wc -l < "$TMP/puts")"
(( puts >= 6 )) && pass "killed: there are $puts records at which that is tried" || fail "killed: only $puts records: $(paste -sd ' ' "$TMP/puts")"
after_kill() {   # <what>: the next launch gets set 1, whole, and no other volume stays
  ensure 'copies_pick "" >/dev/null;'
  is "killed: $1: the next launch has a whole copy in set 1" "0|bookstore" "${OUT%|*|*}"
  is "killed: $1: and there is no volume but that" "${OUT##*|}" "$(volumes)"
  is "killed: $1: nobody is at it" "" "$(names "$P/.sets/1" | grep -E '^(making|launch)' | paste -sd ' ' -)"
}
for (( k = 1; k <= puts; k++ )); do
  world; in_base bookstore
  lib 'eval "$(declare -f _copies_put | sed "1s/_copies_put/_real_put/")"; PUTS=0; _copies_put() { _real_put "$@" || return; PUTS=$(( PUTS + 1 )); (( PUTS != '"$k"' )) || kill -KILL $$; }; copies_hold 1; '"$ENSURE"
  after_kill "after record $k ($(sed -n "${k}s/PUT //p" "$TMP/puts"))"
done
for word in 'volume create' '--name' '/engine/copy-make.sh'; do
  world; in_base bookstore; printf '%s\n' "$word" > "$FAKE/kill"; ensure; after_kill "at docker's [$word]"
done

# Ended by a signal it clears up itself.
world; in_base bookstore; : > "$FAKE/slow"
bash -c "$PRE"'export LAUNCH=$$; trap copies_release EXIT; trap "exit 130" INT; trap "exit 143" TERM; copies_hold 1; '"$ENSURE" launcher "$LAUNCHER" >/dev/null 2>"$TMP/err" & pid=$!
for (( i = 0; i < 300; i++ )); do [[ ! -e "$FAKE/slow.on" ]] || break; sleep 0.1; done
kill -TERM "$pid"; RC=0; wait "$pid" || RC=$?
is "stopped: a launch that is ended while it copies ends with the signal's status" 143 "$RC"
is "stopped: its container is gone, and so is the volume" "1 " "$(grep -c '^rm -f ai-containers-copying-' "$FAKE/log") $(volumes)"
is "stopped: and there is nothing on record of it" "" "$(ls "$P/.sets/1" 2>/dev/null | paste -sd ' ' -)"
is "stopped: the base is let go" "release ai-containers-repo-bookstore" "$(tail -1 "$FAKE/claims")"

# ── Where there can be no copy ───────────────────────────────────────────────

none() {   # <what> <status> <what is said>
  is "none: $1: the launch ends" "$2" "${OUT%%|*}"; says "none: $1: and it is said why" "$3"
  is "none: $1: no volume stays, nor anything on record" "|" "$(volumes)|$(names "$P/.sets/1" | grep -v launch | paste -sd ' ' -)"
  silent_on "none: $1: nobody says that it would be shared" shared
}
world; in_base bookstore; rm -rf "$B/.git"; ensure; none "a base without a repository" 1 "there is no whole repository in the volume of @bookstore"
says "none: and that what is in there has to be saved first" "Before you make it anew with ./repo.sh reset bookstore, save what containers have left in it and never pushed."
silent_on "none: with no word of sync, which can take it along" "sync"
world; in_base bookstore; git -C "$B" remote remove origin; ensure; none "a base without origin" 1 "@bookstore has no remote named origin"
says "none: that all else can be there, and is to be saved" "save what containers have left in it and never pushed"
world; in_base bookstore; printf 'rm -rf %q\n' "${B%/data}" > "$FAKE/at-claim"; ensure; none "a base that goes right before the claim" 1 "is not there any more, or docker does not say"
is "none: a base that goes: docker makes no other one of its name" "" "$(names "$VOLS")"
world; ensure; none "no base" 1 "the volume of @bookstore, ai-containers-repo-bookstore, is not there"
world; in_base bookstore; ensure 'repo_base_still() { return 1; };'; none "docker started anew before the copying begins, so that another home can be at the base" 1 "what kept others from the volume of @bookstore meanwhile has ended"
! grep -q '^copying' "$FAKE/ran" && pass "none: and nothing was copied" || fail "none: and nothing was copied: $(paste -sd ' ' "$FAKE/ran")"
world; in_base bookstore; echo 1 > "$FAKE/claimed"; ensure; none "somebody writes to the base" 1 "somebody else"
is "none: somebody writes to the base: so nothing was started" "" "$(cat "$FAKE/ran")"
world; in_base bookstore; ensure 'ai_containers_owner_id() { return 1; };'; none "a home without an id" 1 "the id of your home"
world; in_base bookstore; ensure 'SANDBOX_COPIES_MINUTES=x;'; none "minutes that are none" 1 "SANDBOX_COPIES_MINUTES"
for how in 'printf "[alias]\n\tst = !evil\n" >> "$COPY/.git/config"' 'ln -s /etc/passwd "$COPY/.git/FETCH_HEAD"' 'rm "$SIDE/config"; ln -s /etc/passwd "$SIDE/config"' 'mkfifo "$SIDE/hooks/x"; rm "$SIDE/mounts"'; do
  world; in_base bookstore; printf '%s\n' "$how" > "$FAKE/planted"; ensure; none "after the copying somebody looks: [$how]" 1 "removed, and nothing is launched"
done
world; in_base bookstore; ensure "" ': > "$FAKE/silent";'; is "none: docker does not answer" "2|" "${OUT%%|*}|$(names "$P/.sets/1" | grep -v launch | paste -sd ' ' -)"

# ── The copy that is there ───────────────────────────────────────────────────

made() { world; in_base bookstore; ensure; [[ "$OUT" == 0* ]] || scaffold "no copy: $OUT $(said)"; name="${OUT##*|}"; V="$VOLS/$name/data"; : > "$FAKE/ran"; }
made; rm -rf "$V/.git"; echo 'gitdir: /x' > "$V/.git"; ensure
is "found: with a .git that is no folder the launch ends" 1 "${OUT%%|*}"; says "found: which is said" ".git is no folder"
made; mv "$V/.git" "$V/x"; ln -s x "$V/.git"; ensure; is "found: with one that is a link, too" 1 "${OUT%%|*}"
for how in 'rm .git/commondir' ': > .git/commondir' 'rm .git/config.worktree' 'echo x > .git/config.worktree' 'rm -r .git/hooks; ln -s /tmp .git/hooks' 'rm .git/config; ln -s /etc/passwd .git/config' 'rm .git/commondir; mkdir .git/commondir'; do
  made; ( cd "$V" && eval "$how" ); ensure
  is "found: a place to mount at that is not as it was is put back [$how]" "0 ./ 0 dir file" \
    "${OUT%%|*} $(cat "$V/.git/commondir" 2>&1) $(wc -c < "$V/.git/config.worktree" | tr -d ' ') $([[ -d "$V/.git/hooks" && ! -L "$V/.git/hooks" ]] && echo dir) $([[ -f "$V/.git/config" && ! -L "$V/.git/config" ]] && echo file)"
done
made; rm -rf "${V%/data}"; ensure
is "gone: a copy whose volume somebody removed is made anew" "0|bookstore|1" "${OUT%|*}"; says "gone: and its work is said to be lost" "is gone from this Docker, and what was in it is lost"
made; echo another-docker > "$FAKE/id"; ensure; is "another_docker: it cannot be told" 2 "${OUT%%|*}"; says "another_docker: why" "is in the Docker this-docker, and another one answers here"
is "another_docker: and nothing of it is touched" "$name|this-docker" "$(volumes)|$(cut -d' ' -f2 "$P/.sets/1/volume.bookstore")"
made; in_base bookstore https://example.invalid/other.git; ensure
[[ "$OUT" == "0|bookstore"?*"|1|"* && "$(volumes)" == *"$name"* ]] && pass "source: another repository under the same name gets a copy of its own, and the old one stays" || fail "source: another repository under the same name gets a copy of its own, and the old one stays: $OUT, $(volumes) ($(said))"
other="${OUT#*|}"; other="${other%%|*}"
says "source: and it is said which of the two the launch gets" "set 1 also has a copy of another repository, which was called @bookstore before. That one stays, as bookstore; this launch works in $other"
ensure; is "source: the next launch gets that one again" "0|$other|" "${OUT%|*}"; says "source: and hears it again" "this launch works in $other"
silent_on "source: no address is told, which can have a password in it" "example.invalid"
# Whoever goes back to a set by its number wants the work that is in it.
for how in 'rm' ': >'; do
  made; eval "$how \"\$P/.sets/1/original.bookstore\""; ensure; other="${OUT#*|}"; other="${other%%|*}"
  [[ "$OUT" == "0|bookstore"?*"|1|"* && "$(volumes)" == *"$name"* ]] && pass "lost: a copy whose record is lost stays, and the launch gets another one [$how]" || fail "lost: a copy whose record is lost stays, and the launch gets another one [$how]: $OUT, $(volumes) ($(said))"
  is "lost: and it is said where the work is, and where the launch is not [$how]" "COPIES: set 1 has one more copy of @bookstore, but its record is lost, or cannot be read. It is in the Docker volume $name, and stays there with what is in it. This launch works in a new copy, $other. ./copies.sh list shows both " "$(said)"
  ensure; is "lost: the next launch gets that one again [$how]" "0|$other|" "${OUT%|*}"; says "lost: and hears it again [$how]" "This launch works in another copy, $other. ./copies.sh list shows both"
done
made; rm "$P/.sets/1/original.bookstore"; : > "$P/.sets/1/volume.bookstore"; ensure; says "lost: and where the volume is not on record either" "It is in a Docker volume that is not on record, and stays there with what is in it."
made; in_volume 1 lamps; rm "$P/.sets/1/original.lamps"; ensure; is "lost: nothing is said to a launch that works in another repository" "0|bookstore|" "${OUT%|*}"; silent_on "lost: nor of that one" "lamps"
# A record can go while the copy is looked at that a launch takes again. Then its volume is none of this launch's making.
made; printf 'b\n' >> "$V/a.txt"; g "$V" commit -qam x
lib 'eval "$(declare -f _copies_volume_look | sed "1s/_copies_volume_look/_real_look/")"; _copies_volume_look() { _real_look "$@" || return; rm "$COPIES_PROJECT/.sets/1/original.bookstore"; }; copies_hold 1; '"$ENSURE"'; copies_release'
is "taken_again: a copy whose record goes meanwhile keeps its volume, and what is on record of it" "$name $name this-docker" "$(volumes) $(cat "$P/.sets/1/volume.bookstore" 2>&1)"
is "taken_again: and that is said, with the volume, and of one copy" "COPIES: the record of the copy of @bookstore in set 1 went while this launch looked at it. The launch works in that copy. It is in the Docker volume $name, and no launch takes the set by itself any more " "$(said)"

# ── What is said of a copy that another container worked in, and not changed ──

heard() { ensure; is "said: $1: the copy is taken all the same" "0|bookstore|" "${OUT%|*}"; }        # <what>
made; heard "nothing odd"; is "said: and nothing is said of it" "" "$(said)"
made; mkdir -p "$V/.git/rebase-merge"; printf 'pick 1 one\nexec make test\n  x ./y\n# exec no\nexecute 2\n' > "$V/.git/rebase-merge/git-rebase-todo"; printf 'refs/heads/feat/x\n' > "$V/.git/rebase-merge/head-name"; heard "a stopped rebase"
says "said: that it runs commands, how many, and the way out" "a rebase of feat/x is stopped in the copy of @bookstore in set 1, and its list has 2 commands, which git rebase --continue in the container runs. Look at them first: .git/rebase-merge/git-rebase-todo. git rebase --abort there runs none, and puts feat/x back to where it was"
made; at="$V/.git/modules/libs/foo/rebase-merge"; mkdir -p "$at"; printf 'exec x\n' > "$at/git-rebase-todo"; heard "a rebase in a submodule"
says "said: a rebase that is stopped in a submodule, whose name can have a / in it" "its list has 1 command, which git rebase --continue in the container runs. Look at it first: .git/modules/libs/foo/rebase-merge/git-rebase-todo"
for x in a b c d; do mkdir -p "$V/.git/modules/$x/rebase-merge"; cp "$at/git-rebase-todo" "$V/.git/modules/$x/rebase-merge/"; done; heard "more of them than anybody reads"; says "said: how many more there are" "and 2 more of such a rebase"
made; at="$V/.git/worktrees/w"$'\n'"place x/rebase-merge"; mkdir -p "$at"; printf 'exec x\n' > "$at/git-rebase-todo"
lib "copies_hold 1; $ENSURE >/dev/null; copies_settings 1 bookstore; echo \"\${#COPIES_SETTINGS[@]}\"; copies_release"; is "said: no name of a folder adds a line to what the look says" "0 8" "$RC $OUT"; says "said: it is told with a ? for the line's end" ".git/worktrees/w?place"
made; mkdir -p "$V/.git/rebase-merge"; printf 'pick 1 one\n' > "$V/.git/rebase-merge/git-rebase-todo"; heard "a rebase without commands"; is "said: nothing of one without commands" "" "$(said)"
# As agents make them: that one belongs to the copy, also by the path that its container has.
made; mkdir -p "$V/wt/a" "$V/.git/worktrees/a" "$V/wt/b" "$V/.git/worktrees/b"; printf 'gitdir: %s/.git/worktrees/a\n' "$WS/bookstore-1" > "$V/wt/a/.git"; printf 'gitdir: ../../.git/worktrees/b\n' > "$V/wt/b/.git"
printf '../..\n' | tee "$V/.git/worktrees/a/commondir" > "$V/.git/worktrees/b/commondir"; heard "its own linked worktrees"; is "said: nothing of its own linked worktrees" "" "$(said)"
mkdir -p "$V/.git/worktrees/a/rebase-merge"; printf 'exec x\n' > "$V/.git/worktrees/a/rebase-merge/git-rebase-todo"; heard "a rebase in one of them"; says "said: a rebase that is stopped in one of them" "a rebase is stopped in the copy of @bookstore in set 1, and its list has 1 command, which git rebase --continue in the container runs. Look at it first: .git/worktrees/a/rebase-merge/git-rebase-todo. git rebase --abort there runs none, and puts the branch back to where it was"
printf '/workspace/evil\n' > "$V/.git/worktrees/b/commondir"; heard "one that goes by another repository's settings"
says "said: one that goes by the settings of another repository" "git goes by other settings than the copy's in: wt/b"
made; mkdir "$V/x"; printf 'gitdir: /workspace/evil\n' > "$V/x/.git"; mkdir -p "$V/y"; printf 'gitdir: ../.git/worktrees/../../z\n' > "$V/y/.git"; heard "a checkout of another one"
says "said: a checkout that leads out of the copy's .git" "git goes by other settings than the copy's in: x, y"
made; for x in a b c d e; do git init -q "$V/in/$x" || scaffold "git init"; done; mkdir -p "$V/in/$(printf 'od\033d')/.git"; heard "repositories inside"
says "said: other repositories in it, some by name" "git goes by other settings than the copy's in: in/a, in/b, in/c, and 3 more"
made; mkdir "$V/x"; mkfifo "$V/x/.git"; heard "a pipe for a .git"; says "said: what is neither file nor folder is not read" "git goes by other settings than the copy's in: x"

made; git init -q --bare "$V/.git/modules/new"; heard "a git directory more in its .git"
says "said: which git enters by itself, by settings that a container has written" "\".git/modules/new\" is a git directory that the copy was not made with. git can go by settings and hooks there that a container has written"
made; mkdir -p "$V/w.env" "$V/.git/worktrees/w" "$V/.git/worktrees/w"$'\n'; printf '../..\n' > "$V/.git/worktrees/w/commondir"; printf 'gitdir: ../.git/worktrees/w\n/../../../y/.git\n' > "$V/w.env/.git"; heard "a .git that goes on behind the end of its line"
says "said: git takes all of it for the path, so it is none of the copy's own" "git goes by other settings than the copy's in: w.env"
# A repository can have a bare one in it, for its tests. A container can put one anywhere, too.
made; mkdir -p "$V/t/x.git"; git init -q --bare "$V/t/x.git"; printf '%s.000000000\n' "$(( $(date +%s) + 5 ))" > "$P/.sets/1/made.bookstore"; heard "a bare repository that came with it"; is "said: nothing of a bare repository that came with it" "" "$(said)"
printf '1.000000000\n' > "$P/.sets/1/made.bookstore"; heard "one that a container has made, or changed"; says "said: one that a container has made, or changed" "there are folders that a container has made, or git there has written anew, and git goes by other settings than the copy's in: t/x.git"

# ── What goes over the copy, read-only ───────────────────────────────────────

settings() { lib "copies_hold 1; ${1:-$ENSURE >/dev/null;} rc=0; copies_settings 1 bookstore || rc=\$?; echo \"\$rc\"; printf '%s\\n' \"\${COPIES_SETTINGS[@]}\"; copies_release"; }
C="container/bookstore"
made; settings; C="$P/.sets/1/container/bookstore"
is "settings: the settings, the hooks and the two files that lead git elsewhere" "0 $C/config config $C/hooks hooks $C/commondir commondir $C/config.worktree config.worktree" "$(paste -sd ' ' - <<< "$OUT")"
is "settings: and those two are as a launch has them" "./|0" "$(cat "$C/commondir")|$(wc -c < "$C/config.worktree" | tr -d ' ')"
lib 'copies_hold 1; copies_ensure_repo 1 bookstore ai-containers-repo-bookstore "$WS/bookstore-1"; at="$(cd "$1" && find . -cnewer "$2" -print)"; copies_settings 1 bookstore; [[ -z "$(find "$1" -newer "$2" -print)" ]] && echo "as it was $at"; copies_release' "$C" "$P/.sets/1/original.bookstore"
is "settings: to ask for them changes nothing on the disk: a launch has noted by then when each was changed" "0 as it was " "$RC $OUT"
settings ':;'; is "settings: not without a look at the copy by this launch" 1 "${OUT%%$'\n'*}"
for how in 'rm -r hooks' 'rm config; ln -s /etc/passwd config' 'rm -r hooks; mkfifo hooks'; do
  made; settings "$ENSURE >/dev/null; ( cd \"\$COPIES_PROJECT/.sets/1/container/bookstore\"; $how );"; is "settings: not where one is not what it was [$how]" 1 "${OUT%%$'\n'*}"
  says "settings: which is said" "is not as it was made"
done
# Of a repository with a submodule: those of both, and each has to be where it was.
shelf() { world; in_base shelf; ENSURE="${ENSURE//bookstore/shelf}" ensure; name="${OUT##*|}"; V="$VOLS/$name/data"; }
again() { ENSURE="${ENSURE//bookstore/shelf}" ensure; }
shelf; is "submodule: a repository with one is copied" "0|shelf|1" "${OUT%|*}"
is "submodule: and it has its places to mount at" "./|0" "$(cat "$V/.git/modules/lib/commondir")|$(wc -c < "$V/.git/modules/lib/config.worktree" | tr -d ' ')"
lib "copies_hold 1; ${ENSURE//bookstore/shelf} >/dev/null; copies_settings 1 shelf; printf '%s\\n' \"\${COPIES_SETTINGS[@]}\"; copies_release"
is "submodule: its settings go over it as well" "config hooks commondir config.worktree modules/lib/config modules/lib/hooks modules/lib/commondir modules/lib/config.worktree" "$(awk 'NR % 2 == 0' <<< "$OUT" | paste -sd ' ' -)"
for how in 'rm -r .git/modules/lib' 'mv .git/modules/lib .git/modules/lib2' 'mv .git/modules/lib .git/kept; ln -s ../kept .git/modules/lib' 'mv .git/modules .git/kept; ln -s kept .git/modules'; do
  shelf; ( cd "$V" && eval "$how" ); again
  is "submodule: where its git directory is not where it was, the launch ends [$how]" 1 "${OUT%%|*}"; says "submodule: which is said" ".git/modules/lib is not where it was when the copy was made"
done

finish
