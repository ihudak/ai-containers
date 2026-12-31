#!/usr/bin/env bash
# tests/test-copies-volumes.sh — sets that have a copy in a Docker volume: whether they are
# free, what a list says of them, and whether that still holds.
# shellcheck source=tests/lib-copies-volumes.sh
source "$(dirname "${BASH_SOURCE[0]}")/lib-copies-volumes.sh" || { echo 'SCAFFOLD-FAILED: no lib-copies-volumes.sh'; exit 1; }

# ── Whether a set is free ────────────────────────────────────────────────────

world; in_volume 1 bookstore; pick
is "free: a set with nothing but a finished copy in a volume" "1|" "$OUT"
is "free: after a look at the volume" "volume $WS/bookstore" "$(looked)"
pick; is "free: nothing is remembered of a volume: the next launch looks again" "1| volume $WS/bookstore" "$OUT $(looked)"

for how in 'commit -qam x' 'checkout -qb feat/x' 'stash'; do
  world; in_volume 1 bookstore; printf 'b\n' >> "$V/a.txt"; g "$V" $how; pick
  is "not_free: a set whose only copy is in a volume, with work in it (git $how)" "2|1" "$OUT"
done
says "not_free: and what is in it is said" "set 1 holds unfinished work (bookstore: 1 stash, and perhaps more: ./copies.sh list)"
world; in_folder 1 specs; in_volume 1 bookstore; printf 'b\n' >> "$V/a.txt"; pick
is "not_free: a set of a folder and a volume, with work in the volume alone" "2|1" "$OUT"
world; in_folder 1 specs; in_volume 1 bookstore; printf 'b\n' >> "$P/1/specs/a.txt"; pick
is "not_free: ... and with work in the folder alone" "2|1" "$OUT"
world; in_folder 1 specs; in_volume 1 bookstore; pick
is "free: ... and with work in neither" "1|" "$OUT"

# A launch has settings for the git directories alone that the copy was made with.
for kind in in_volume in_folder; do
  world; $kind 1 shelf; pick; is "submodule ($kind): a finished set is free" "1|" "$OUT"
  world; $kind 1 shelf; at="$P/1/shelf"; [[ "$kind" == in_folder ]] || at="$V"
  mv "$at/.git/modules/lib" "$at/.git/modules/lib2"; printf 'gitdir: ../.git/modules/lib2\n' > "$at/lib/.git"; pick
  is "submodule ($kind): not where its git directory is another one" "2|1" "$OUT"; says "submodule ($kind): which is said" ".git/modules/lib"
done
of_kind() { world; $kind 1 shelf; at="$P/1/shelf"; [[ "$kind" == in_folder ]] || at="$V"; }
for kind in in_volume in_folder; do
  of_kind; git init -q --bare "$at/.git/modules/in/new"; pick; is "submodule ($kind): nor where there is one more" "2|1" "$OUT"
  says "submodule ($kind): which is said as well, and is not called work" "set 1 could not be checked (shelf: not checked: \".git/modules/in/new\" is a git directory that the copy was not made with"
  says "submodule ($kind): and whoever reads that line knows what to do" "so it is left alone. To go on there: ./runme.sh --copy 1
COPIES: a container has added that git directory. Once all in set 1 is pushed, this removes the set: ./copies.sh rm 1"
  git init -q --bare "$at/.git/modules/in/two"; pick; is "submodule ($kind): which is said once" 1 "$(grep -c 'has added that git directory' "$TMP/err")"
  rm -rf "$at/.git/modules/in"; pick; is "submodule ($kind): but again once that is gone" "1|" "$OUT"
  # As an agent makes them, of the repository and of its submodule, by the path that its container has.
  of_kind; echo w.env >> "$at/.git/info/exclude"; g "$at" worktree add -q --detach "$at/w.env"; printf 'gitdir: %s/.git/worktrees/w.env\n' "$WS/shelf" > "$at/w.env/.git"; printf '%s/w.env/.git\n' "$WS/shelf" > "$at/.git/worktrees/w.env/gitdir"
  g "$at/lib" worktree add -q --detach "$at/lib/w.env"; printf 'gitdir: %s/.git/modules/lib/worktrees/w.env\n' "$WS/shelf" > "$at/lib/w.env/.git"; printf '%s/lib/w.env/.git\n' "$WS/shelf" > "$at/.git/modules/lib/worktrees/w.env/gitdir"
  pick; is "submodule ($kind): a linked worktree of either holds nothing" "1|" "$OUT"
done
# Of a copy in a folder there can be an answer that is kept, and copies from before the list was on record.
kind=in_folder; of_kind; git init -q --bare "$at/.git/modules/new"; lib 'copies_remember 1'; pick
is "submodule: the next launch does not look at it once more" "2|1|" "$OUT|$(looked)"; says "submodule: and says why all the same" "\".git/modules/new\" is a git directory that the copy was not made with"
rm -rf "$at/.git/modules/new"; pick; is "submodule: until something changes there" "1|" "$OUT"
# answer_of_before: the kept answer that a launcher without this rule left, which said that the set is free.
answer_of_before() {
  lib 'f="$COPIES_PROJECT/.sets/1/judged" s="$COPIES_PROJECT/.sets/stamp"; _copies_ignore; _copies_stamp "$s"; : > "$f"; touch -r "$s" "$f"; date="$(_copies_own_date "$f")"
    { printf "MOMENT\t%s\nIGNORE\t%s\n" "$date" "$_copies_ignored_by"; printf "shelf\t%s\n" $'"'HEAD\\t.\\tmain'"' $'"'HEAD\\tlib\\tmain'"' DONE; } > "$f"; touch -r "$s" "$f"; rm -f "$s"'
}
of_kind; git init -q --bare "$at/.git/modules/new"; sleep 0.02; answer_of_before; pick; is "submodule: an answer from before this was asked counts no more" "2|1" "$OUT"
of_kind; answer_of_before; pick; is "submodule: a finished set is free after such a one, too" "1|folder $WS/shelf" "$OUT$(looked)"
of_kind; rm "$P/.sets/1/container/shelf/mounts"; git init -q --bare "$at/.git/modules/new"; pick; is "submodule: of a copy from before the list was on record nobody asks that" "1|" "$OUT"
of_kind; : > "$P/.sets/1/container/shelf/mounts"; pick; is "submodule: but a damaged list is not one from before" "2|1" "$OUT"
# Whoever asks for such a set by its number gets it, and hears of it.
taken() { lib 'export LAUNCH=$$; copies_hold 1; rc=0; copies_ensure 1 "$1" "$2" || rc=$?; echo "$rc $COPIES_PATH"' "$O/shelf" "$WS/shelf"; }
of_kind; taken; is "added: a copy as it was made is taken, and nothing is said of it" "0 $at|" "$OUT|$(said)"
git init -q --bare "$at/.git/modules/new"; taken; is "added: one with a git directory more is taken as well" "0 $at" "$OUT"
says "added: and that one is named" "in the copy of $O/shelf in set 1, \".git/modules/new\" is a git directory that the copy was not made with. git can go by settings and hooks there that a container has written"
for x in a b c d; do git init -q --bare "$at/.git/modules/$x"; done; taken; is "added: three of them, however many there are" 3 "$(grep -c 'was not made with' "$TMP/err")"
of_kind; rm "$P/.sets/1/container/shelf/mounts"; git init -q --bare "$at/.git/modules/new"; taken; is "added: nor is anything said where the list is from before" "0 $at|" "$OUT|$(said)"
world; in_volume 1 shelf; rm "$P/.sets/1/container/shelf/mounts"; pick; is "submodule: nor where nobody knows any more what it was made with" "2|1" "$OUT"
says "submodule: which is said, too" "which git directories the copy was made with is not on record"

# The folders keep their answer, as in a set that has nothing else.
world; in_folder 1 specs; in_volume 1 bookstore; lib 'copies_remember 1'
is "kept: the answer for the folder of a set that has a volume as well, after a look at both" "0 folder $WS/specs volume $WS/bookstore" "$RC $(looked)"
pick; is "kept: the next launch looks at the volume alone" "1| volume $WS/bookstore" "$OUT $(looked)"
world; in_folder 1 specs; in_volume 1 bookstore; lib 'copies_remember 1'; printf 'b\n' >> "$V/a.txt"; pick
is "kept: which holds the set where work is in it" "2|1" "$OUT"
world; in_folder 1 specs; in_volume 1 bookstore; lib 'copies_remember 1'; sleep 0.02; printf 'b\n' >> "$P/1/specs/a.txt"; pick
is "kept: and where the folder changed since, that is looked at too" "2|1" "$OUT"
world; in_folder 1 specs; in_volume 1 bookstore; printf 'echo more >> %q\n' "$P/1/specs/a.txt" > "$FAKE/during"; pick
is "during: a folder that changed while a set of both was looked at" "2|1" "$OUT"
lib 'cat "$COPIES_PROJECT/.sets/1/judged"'; silent_on "kept: nothing is written down of what was in the volume" bookstore
world; in_volume 1 bookstore; lib 'copies_judge 1 --kept'
is "kept: there is no kept answer for a set with a volume" "1" "$RC"

# ── A volume of which nobody can tell ────────────────────────────────────────

world; in_volume 1 bookstore; rm -rf "${V%/data}"; pick
is "gone: a volume that is not there any more holds no set" "1|" "$OUT"
world; in_folder 1 specs; in_volume 1 bookstore; rm -rf "${V%/data}"; printf 'b\n' >> "$P/1/specs/a.txt"; pick
is "gone: but the folder beside it does" "2|1" "$OUT"
world; in_volume 1 bookstore; printf 'another-docker\n' > "$FAKE/id"; pick
is "another_docker: the set is left alone" "2|1" "$OUT"
says "another_docker: and it is said why" "is in the Docker this-docker, and another one answers here"
world; in_volume 1 bookstore; rm -rf "${V%/data}"; printf 'another-docker\n' > "$FAKE/id"; pick
is "another_docker: also where this one has no such volume" "2|1" "$OUT"
world; in_volume 1 bookstore; sed -i.old 's/^ai-containers.owner=.*/ai-containers.owner=sha256:somebody/' "${V%/data}/labels"; pick
is "another_home: a volume with the label of another home is not looked at" "2|1 " "$OUT $(looked)"
for how in none empty words; do
  world; in_volume 1 bookstore
  case "$how" in none) rm "$P/.sets/1/volume.bookstore" ;; empty) : > "$P/.sets/1/volume.bookstore" ;; words) printf 'a b c\n' > "$P/.sets/1/volume.bookstore" ;; esac
  pick; is "record: a copy whose volume is not on record ($how) holds the set" "2|1" "$OUT"
done
# What the set has on record of a copy can be lost, or damaged, and then its volume can hold work
# all the same.
work_in() { printf 'b\n' >> "$V/a.txt"; g "$V" commit -qam x; name="$(basename "${V%/data}")"; }
for how in 'rm -f' ': >' 'chmod 000'; do
  [[ "$how $(id -u)" != 'chmod 000 0' ]] || { printf 'SKIP: lost: a record that may not be read (running as root)\n'; continue; }
  world; in_volume 1 bookstore; work_in; eval "$how \"\$P/.sets/1/original.bookstore\""; pick
  is "lost: a copy whose original is not on record any more [$how] holds the set, and its volume stays" "2|1 $name" "$OUT $(volumes)"
  says "lost: and it is said why, with the volume [$how]" "its record is lost, or cannot be read. Its Docker volume: $name"
  lib 'copies_hold 1; copies_describe 1'; is "lost: a list says that not all could be checked [$how]" 2 "$RC"
  lib 'export LAUNCH=$$; copies_drop 1'; is "lost: whoever removes the set all the same removes the volume with it [$how]" "0 " "$RC $(volumes)$(ls "$P/.sets/1" 2>/dev/null)"
done
world; in_volume 1 bookstore; work_in; rm "$P/.sets/1/original.bookstore"; : > "$FAKE/keeps"; lib 'copies_drop 1'
is "lost: and where docker keeps it, it stays on record, as one whose record is lost" "2 $name this-docker " "$RC $(cat "$P/.sets/1/volume.bookstore") $(names "$P/.sets/1" | grep -E '^(making|original)')"
world; in_volume 1 bookstore; work_in; rm "$P/.sets/1/original.bookstore"; echo another-docker > "$FAKE/id"; lib 'copies_hold 1; copies_describe 1 >/dev/null || true; copies_elsewhere'
[[ "$OUT" == *"The volume $name is in the Docker this-docker, and stays there"* ]] && pass "lost: one in another Docker is named as such" || fail "lost: one in another Docker is named as such: $OUT ($(said))"
world; in_volume 1 bookstore; rm "$P/.sets/1/original.bookstore"; rm -rf "${V%/data}"; lib 'copies_hold 1; copies_describe 1'
is "lost: but where the volume is gone as well, nothing is left that could be" "0||" "$RC|$OUT|$(names "$P/.sets/1" | grep bookstore)"
world; in_volume 1 bookstore; rm "$P/.sets/1/original.bookstore"; printf '1 long-ago\n' > "$P/.sets/1/making.bookstore"; pick
is "half: a copy that a launch was at, and never finished, is removed, and holds nothing" "1|1 " "$OUT $(volumes)"; says "half: which is said" "half a copy of bookstore, left by a launch that was stopped, is removed"
world; in_volume 1 bookstore; name="$(basename "${V%/data}")"; rm "$P/.sets/1/original.bookstore"; : > "$P/.sets/1/volume.bookstore"; printf '1 long-ago\n' > "$P/.sets/1/making.bookstore"; pick
is "half: one whose volume is not on record holds nothing either, and that volume stays" "1|1 $name " "$OUT $(volumes) $(names "$P/.sets/1" | grep bookstore)"
says "half: which is said, with what names it" "half a copy of bookstore, left by a launch that was stopped, is removed, but for its volume, which is not on record. ./copies.sh gc names it"
# With both records gone the rest of what is on record tells of the copy, also beside another one in a volume.
for how in 'rm -f' ': >'; do
  world; in_volume 1 specs; in_volume 1 bookstore; work_in; for x in original volume; do eval "$how \"\$P/.sets/1/$x.bookstore\""; done; pick
  is "lost: a copy of which neither record is there holds the set, beside another one in a volume [$how]" "2|1" "$OUT"; says "lost: and is named [$how]" "bookstore: not checked: its record is lost, or cannot be read. Its Docker volume is not on record either"
done
world; in_folder 1 specs; in_folder 1 bookstore; echo - > "$P/.sets/1/folder.bookstore"; rm -rf "$P/1/bookstore" "$P/.sets/1/original.bookstore"; pick; is "lost: but nothing is left of one in a folder that somebody has removed" "1|" "$OUT"
# The answer that is kept is of the folders. What is lost can come back.
world; in_folder 1 specs; in_volume 1 bookstore; printf 'b\n' >> "$P/1/specs/a.txt"; mv "$P/.sets/1/original.bookstore" "$TMP/away"; lib 'copies_hold 1; copies_remember 1; cat "$COPIES_PROJECT/.sets/1/judged"; copies_release'
[[ "$OUT" == *"specs"$'\t'WORK* && "$OUT" != *bookstore* ]] && pass "lost: nothing of that is kept with the answer of the folders" || fail "lost: nothing of that is kept with the answer of the folders: $OUT ($(said))"
world; in_volume 1 bookstore; : > "$FAKE/dies"; pick
is "not_checked: a look that failed frees nothing" "2|1" "$OUT"

# ── A list for people, and whether it still holds ────────────────────────────

describe() { lib 'copies_hold 1; copies_describe 1'; }
world; in_volume 1 bookstore; describe
is "describe: a finished set has nothing to tell" "0|" "$RC|$OUT"
printf 'b\n' >> "$V/a.txt"; printf 'x\n' > "$V/new.env"; describe
is "describe: what is in a volume is told" "1|bookstore, on main:
  1 file changed
  ignored files that are new or changed since the copy was made:
    new.env" "$RC|$OUT"
silent_on "describe: @bookstore is no folder that is not there" "which is not there"
world; in_volume 1 bookstore; rm -rf "${V%/data}"; describe
is "describe: a volume that is gone" "0|bookstore:
  its volume is gone from this Docker, and with it what was in it" "$RC|$OUT"
unchanged() { lib 'copies_hold 1; rc=0; copies_describe 1 >/dev/null || rc=$?; eval "$1"; rc2=0; copies_unchanged 1 "$rc" || rc2=$?; echo "$rc $rc2"' "$1"; }
export V
world; in_volume 1 bookstore; unchanged :
is "unchanged: nothing happened in a volume" "0 0" "$OUT"
for how in 'echo b >> "$V/a.txt"' 'echo x > "$V/late.env"' 'mv "$V" "$V.away"; rm -rf "${V%/data}"' 'echo another-docker > "$FAKE/id"'; do
  world; in_volume 1 bookstore; unchanged "$how"; is "unchanged: not after [$how]" "0 1" "$OUT"
done
world; in_folder 1 specs; in_volume 1 bookstore; unchanged :
is "unchanged: nothing happened in a set of both" "0 0" "$OUT"
for how in 'echo b >> "$COPIES_PROJECT/1/specs/a.txt"' 'echo b >> "$V/a.txt"'; do
  world; in_folder 1 specs; in_volume 1 bookstore; unchanged "$how"; is "unchanged: not in a set of both after [$how]" "0 1" "$OUT"
done

# ── @bookstore is no path ────────────────────────────────────────────────────

world; in_volume 1 bookstore; mkdir -p "$TMP/here/@bookstore/.git" "$TMP/here/other"; ln -sfn "$O/bookstore" "$TMP/here/@specs"
lib 'copies_repos 1; printf "%s " "${COPIES_REPOS[@]}"'; is "original: it is given as it is on record" "bookstore @bookstore " "$OUT"
lib 'copies_made_of @bookstore; echo "$COPIES_MADE_OF"'; is "original: the set that has a copy of it is found" "0|1" "$RC|$OUT"
lib 'copies_made_of "$1"' "$TMP/here/@bookstore"; is "original: not for a folder of that name in the folder one is in" "1" "$RC"
world; in_volume 1 specs; lib 'copies_made_of "$1"' "$O/specs"; is "original: nor for one that a link of that name leads to" "1" "$RC"
world; in_volume 1 bookstore; lib 'copies_altered'
is "altered: git on this computer never comes into a volume, so nothing is looked for" "0|" "$RC|$(said)"
# The copy of a folder beside it, whose original a link of that name leads to.
world; in_volume 1 specs; lib 'copies_hold 1; copies_ensure 1 "$1" /workspace/specs; echo "${COPIES_PATH##*/}"; copies_release' "$O/specs"
is "original: a folder is copied beside the volume, and not taken for it" "0 @specs" "$RC $(cat "$P/.sets/1/original.specs" 2>/dev/null)"
[[ "$OUT" == specs?* && -f "$P/1/$OUT/a.txt" ]] && pass "original: under a name of its own" || fail "original: under a name of its own: $OUT ($(said))"
rm -rf "$TMP/here/@bookstore" "$TMP/here/@specs"

# What a launch says of a copy that it does not name.
mkdir -p "$HOME/.ai-containers"; printf 'ui|git|https://example.invalid/ui.git|2026-12-30|2026-12-30|volume\n' > "$HOME/.ai-containers/repos.conf"
for how in 'ui /workspace/ui|add ui:copy to REPOS, or set SPECS_PATH=@ui' 'ui /workspace/ui-1|launch with @ui as the working directory'; do
  world; in_volume 1 bookstore; for f in original volume path made; do mv "$P/.sets/1/$f.bookstore" "$P/.sets/1/$f.ui"; done
  printf '@ui\n' > "$P/.sets/1/original.ui"; place="${how%%|*}"; place="${place#* }"
  printf '%s\n' "$place" > "$P/.sets/1/path.ui"; lib 'copies_not_named 1 ui @ui'
  says "not_named: a copy at $place, and what brings it back" "set 1 has a copy of @ui as well, which this launch does not name. To have it too, ${how#*|}"
done
rm "$HOME/.ai-containers/repos.conf"; lib 'copies_not_named 1 ui @ui'
says "not_named: one that is not registered any more has to be added first" "not registered any more: first ./repo.sh add ui with its address, in your ai-containers folder. To have it too"
world; lib 'echo "${COPIES_PROJECT##*/}"'; is "project: a launch that copies volumes alone names no folder" "0 shop" "$RC $OUT"
world; in_volume 1 bookstore; printf 'b\n' >> "$V/a.txt"; lib 'COPIES_OF=(@bookstore); copies_pick "" >/dev/null; copies_release'
silent_on "not_named: one that it names is not told of" "does not name"
world; in_volume 1 bookstore; printf 'b\n' >> "$V/a.txt"; lib 'COPIES_OF=("$1"); copies_pick "" >/dev/null; copies_release' "$O/bookstore"
says "not_named: one that it does not is" "set 1 has a copy of @bookstore as well, which this launch does not name"

# ── What stands in the set's folder ──────────────────────────────────────────

world; in_volume 1 bookstore; rm "$P/1/@in-docker-volumes"; pick
is "marker: the set is free without it, too" "1|" "$OUT"
world; in_folder 1 specs; printf 'x\n' > "$P/1/@in-docker-volumes"; pick
is "marker: where the set has no volume on record, it is something that nobody knows" "2|1" "$OUT"
world; in_volume 1 bookstore; rm "$P/1/@in-docker-volumes"; mkdir "$P/1/@in-docker-volumes"; pick
is "marker: a folder of that name is, too" "2|1" "$OUT"

# ── Where a copy lies ────────────────────────────────────────────────────────

where() { lib 'rc=0; copies_volume 1 "$1" || rc=$?; echo "$rc $COPIES_VOLUME"' "$1"; [[ -z "$(said)" ]] || fail "volume: something is said: $(said)"; }
world; in_folder 1 specs; in_volume 1 bookstore; name="$(basename "${V%/data}")"
where bookstore; is "volume: a copy in a volume that is there" "0 $name" "$OUT"
where specs; is "volume: one in a folder" "1 " "$OUT"
where ui; is "volume: none of that name" "3 " "$OUT"
rm "$P/.sets/1/original.bookstore"; where bookstore; is "volume: one without its record is none that is listed" "3 " "$OUT"
world; in_volume 1 bookstore; name="$(basename "${V%/data}")"; echo another-docker > "$FAKE/id"; where bookstore; is "volume: in another Docker" "2 $name" "$OUT"
world; in_volume 1 bookstore; name="$(basename "${V%/data}")"; : > "$FAKE/silent"; where bookstore; is "volume: with no answer from docker" "2 $name" "$OUT"
world; in_volume 1 bookstore; name="$(basename "${V%/data}")"; rm -rf "${V%/data}"; where bookstore; is "volume: gone from this Docker" "4 $name" "$OUT"

# ── Removing a set ───────────────────────────────────────────────────────────

drop() { lib "export LAUNCH=\$\$; copies_drop 1 ${1:-}"; }
left() { printf '%s|%s|%s' "$(volumes)" "$(ls "$P/1" 2>/dev/null | paste -sd ' ' -)" "$(ls "$P/.sets/1" 2>/dev/null | paste -sd ' ' -)"; }
both() { world; in_folder 1 specs; in_volume 1 bookstore; name="$(basename "${V%/data}")"; whole="$(left)"; }
both; drop; is "drop: a set of a folder and a volume goes, and all that is on record of it" "0 ||" "$RC $(left)"
both; printf '%s|shop-1-77|Exited (0) 2 days ago\n' "$name" > "$FAKE/holders"; drop
is "drop: where a stopped container has the volume, nothing goes, the folder neither" "2 $whole" "$RC $(left)"
says "drop: which is named, with what to do" "shop-1-77, Exited (0) 2 days ago"; says "drop: and nothing is lost by that" "docker rm"
both; : > "$FAKE/keeps"; drop; is "drop: where docker does not remove the volume, the set is as it was" "2 $whole" "$RC $(left)"
says "drop: and that is said" "docker did not remove the volume $name"
both; rm -rf "${V%/data}"; drop; is "drop: a volume that is gone holds nothing up" "0 ||" "$RC $(left)"
both; sed -i.old 's/^ai-containers.owner=.*/ai-containers.owner=sha256:somebody/' "${V%/data}/labels"; drop
is "drop: a volume of another home is not removed, nor the set" "2 $whole" "$RC $(left)"
both; : > "$FAKE/silent"; drop; is "drop: nor anything where docker does not answer" "1 $whole" "$RC $(left)"
both; echo another-docker > "$FAKE/id"; drop; is "drop: nor where the volume is in another Docker" "2 $whole" "$RC $(left)"
says "drop: which is said" "is in the Docker this-docker, and another one answers here"
both; echo another-docker > "$FAKE/id"; drop --elsewhere; is "drop: but for what is on record, where somebody was asked about that" "0 $name||" "$RC $(left)"
says "drop: and what stays, and where, is said" "the volume $name stays in the Docker this-docker"
# Docker can fall silent between the question whether all of it can go and the removal.
for how in '' --elsewhere; do
  both; lib 'eval "$(declare -f _copies_volume_state | sed "1s/_copies_volume_state/_real_state/")"; N=0; _copies_volume_state() { local r=0; N=$(( N + 1 )); (( N != 2 )) || : > "$FAKE/silent"; _real_state "$@" || r=$?; rm -f "$FAKE/silent"; return "$r"; }; copies_drop 1 '"$how"
  is "drop: where docker falls silent in the middle, nothing goes [$how]" "2 $whole" "$RC $(left)"; says "drop: which is said [$how]" "docker does not say"
done
# Stopped anywhere on its way, it leaves nothing that looks like a copy whose record is lost.
for (( k = 1; k < 40; k++ )); do
  world; in_folder 1 bookstore; echo - > "$P/.sets/1/folder.bookstore"
  lib 'N=0; rm() { command rm "$@" || return; N=$(( N + 1 )); (( N != '"$k"' )) || kill -KILL $$; }; copies_drop 1'; [[ "$RC" != 0 ]] || break
  pick; [[ "$OUT" == "1|"* && "$(said)" != *lost* ]] || break
done
(( RC == 0 && k > 5 && k < 40 )) && [[ "$OUT" == "" ]] && pass "drop: stopped after any of $(( k - 1 )) steps, it leaves a set that the next launch gets" || fail "drop: stopped after step $k, it leaves $OUT ($(said))"
both; : > "$FAKE/silent"; drop --elsewhere; is "drop: which does not stand for a Docker that does not answer" "1 $whole" "$RC $(left)"
both; sed -i.old 's/^ai-containers.owner=.*/ai-containers.owner=sha256:somebody/' "${V%/data}/labels"; drop --elsewhere
is "drop: nor for another home" "2 $whole" "$RC $(left)"
# Which volume it is nobody can say where that is not on record. So the volume stays, and what is left
# on record goes only where somebody was asked about that.
for how in 'rm -f' ': >' 'echo no-such-line >' 'chmod 000'; do
  [[ "$how $(id -u)" != 'chmod 000 0' ]] || { printf 'SKIP: drop: a record that may not be read (running as root)\n'; continue; }
  for lost in '' ', and neither is its original'; do
    both; eval "$how \"\$P/.sets/1/volume.bookstore\""; [[ -z "$lost" ]] || eval "$how \"\$P/.sets/1/original.bookstore\""; whole="$(left)"
    drop; is "drop: nor where its volume is not on record [$how]$lost" "2 $whole" "$RC $(left)"
    lib 'copies_hold 1; copies_describe 1 >/dev/null || true; copies_elsewhere'
    is "drop: before the question it is said that it stays, and what names it [$how]$lost" "The volume of the copy bookstore is not on record, so nobody can say which one it is. It stays, with what is in it. If it is in this Docker, ./copies.sh gc names it, with the command that removes it." "$OUT"
    drop --elsewhere; is "drop: but for what is on record, where somebody was asked about that [$how]$lost" "0 $name||" "$RC $(left)"
    says "drop: and that it stays is said [$how]$lost" "the volume of the copy bookstore is not on record, and stays"
  done
done
# Of half a copy nobody has to be asked: no container ever had it.
both; rm "$P/.sets/1/original.bookstore"; printf '1 long-ago\n' > "$P/.sets/1/making.bookstore"; echo another-docker > "$FAKE/id"; drop; is "drop: half a copy in another Docker holds nothing up" "0 $name||" "$RC $(left)"
says "drop: what stays there is said" "the volume $name stays in the Docker this-docker"
both; printf '%s\n' 'volume rm' > "$FAKE/kill"; drop; pick
is "drop: a launch that is killed at it leaves half a copy, which the next one removes" "1|" "$OUT"
is "drop: with its volume" "" "$(volumes)"

# ── Which volumes there are of a repository ──────────────────────────────────

# of <repository>: without a project of its own, as repo.sh asks.
of() { OUT="$(p_timeout 60 bash -c 'set -euo pipefail; source "$ENG/copies-lib.sh"; rc=0; copies_volumes_of "$1" || rc=$?; echo "$rc"; printf "%s %s %s %s %s\n" "${COPIES_VOLUMES[@]}"' _ "$1" 2>"$TMP/err")"; RC=$?; OUT="$(sed '/^ *$/d' <<< "$OUT" | LC_ALL=C sort | paste -sd '|' -)"; }
v_of() { printf 'ai-containers-copy-%s-w%s.%s' "$1" "$WORLDS" "$2"; }
world; of bookstore; is "of: none" "0" "$OUT"
world; in_volume 1 bookstore; in_volume 2 specs; in_volume 3 bookstore; of bookstore
is "of: each copy with its set, its project and its Docker" "0|$(v_of bookstore 1) 1 $LAUNCHER this-docker known|$(v_of bookstore 3) 3 $LAUNCHER this-docker known" "$OUT"
# Another project, whose copies are in another folder.
other="$TMP/c/other.$WORLDS"; mkdir -p "$other/lamp/.sets/7"; echo /srv/lamp/.ai-containers > "$other/lamp/.sets/project"; echo @bookstore > "$other/lamp/.sets/7/original.x"; echo 'far-away another-docker' > "$other/lamp/.sets/7/volume.x"
echo "$other" >> "$HOME/.ai-containers/copies-dirs.conf"; of bookstore
is "of: also in another project, in another folder, in another Docker" "0|$(v_of bookstore 1) 1 $LAUNCHER this-docker known|$(v_of bookstore 3) 3 $LAUNCHER this-docker known|far-away 7 /srv/lamp/.ai-containers another-docker known" "$OUT"
chmod 000 "$other"; of bookstore; chmod 755 "$other"
if [[ "$(id -u)" == 0 ]]; then printf 'SKIP: of: a folder that cannot be read (running as root)\n'; else is "of: where a folder cannot be read, the list may lack some" "2" "${OUT%%|*}"; fi
world; in_volume 1 bookstore; rm -rf "$P/.sets/1"; of bookstore
is "of: a volume that no record names is lost" "0|$(v_of bookstore 1)   this-docker lost" "$OUT"
sed -i.old "s,^ai-containers.copies-dir=.*,ai-containers.copies-dir=$TMP/not/plugged/in," "${V%/data}/labels"; of bookstore
is "of: where the folder that would have the record is not there, it is away: nobody can say more" "2|$(v_of bookstore 1)  $TMP/not/plugged/in this-docker away" "$OUT"
world; in_volume 1 bookstore; rm "$P/.sets/1/original.bookstore"; of bookstore; is "of: one whose original is not on record goes by the label of its volume" "0|$(v_of bookstore 1) 1 $LAUNCHER this-docker known" "$OUT"
of specs; is "of: and is none of another repository" "0" "$OUT"
printf '1 long-ago\n' > "$P/.sets/1/making.bookstore"; of bookstore; is "of: half a copy is none, and not lost" "0" "$OUT"
for how in 'rm -f' ': >'; do
  world; in_volume 1 bookstore; eval "$how \"\$P/.sets/project\""; of bookstore; is "of: where it is not on record whose sets these are, the volume is still one that a set has, and the list may lack some [$how]" "2|$(v_of bookstore 1) 1 $P this-docker known" "$OUT"
done
world; in_volume 1 bookstore; rm -rf "$P/.sets/1"; sed -i.old 's/^ai-containers.owner=.*/ai-containers.owner=sha256:somebody/' "${V%/data}/labels"; of bookstore; is "of: nothing is said of another home's" "0" "$OUT"
world; in_volume 1 bookstore; : > "$FAKE/silent"; of bookstore
is "of: with no answer from docker, what is on record, and that it may lack some" "2|$(v_of bookstore 1) 1 $LAUNCHER this-docker known" "$OUT"
# Removed by another launch between the two looks.
world; in_volume 1 bookstore; printf 'rm -rf %q %q\n' "${V%/data}" "$P/.sets/1" > "$FAKE/after-ls"; of bookstore; is "of: one that goes meanwhile is not lost" "0" "$OUT"

finish
