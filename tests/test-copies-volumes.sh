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
says "another_docker: and it is said why" "its volume is in another Docker"
world; in_volume 1 bookstore; rm -rf "${V%/data}"; printf 'another-docker\n' > "$FAKE/id"; pick
is "another_docker: also where this one has no such volume" "2|1" "$OUT"
world; in_volume 1 bookstore; sed -i.old 's/^ai-containers.owner=.*/ai-containers.owner=sha256:somebody/' "${V%/data}/labels"; pick
is "another_home: a volume with the label of another home is not looked at" "2|1 " "$OUT $(looked)"
for how in none empty words; do
  world; in_volume 1 bookstore
  case "$how" in none) rm "$P/.sets/1/volume.bookstore" ;; empty) : > "$P/.sets/1/volume.bookstore" ;; words) printf 'a b c\n' > "$P/.sets/1/volume.bookstore" ;; esac
  pick; is "record: a copy whose volume is not on record ($how) holds the set" "2|1" "$OUT"
done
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
for how in 'ui /workspace/ui|add ui:copy to REPOS, or set SPECS_PATH=@ui' 'ui /workspace/ui-1|launch with @ui as the working directory'; do
  world; in_volume 1 bookstore; for f in original volume path made; do mv "$P/.sets/1/$f.bookstore" "$P/.sets/1/$f.ui"; done
  printf '@ui\n' > "$P/.sets/1/original.ui"; place="${how%%|*}"; place="${place#* }"
  printf '%s\n' "$place" > "$P/.sets/1/path.ui"; lib 'copies_not_named 1 ui @ui'
  says "not_named: a copy at $place, and what brings it back" "set 1 has a copy of @ui as well, which this launch does not name. To have it too, ${how#*|}"
done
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

finish
