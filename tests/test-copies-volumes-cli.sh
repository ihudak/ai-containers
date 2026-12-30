#!/usr/bin/env bash
# tests/test-copies-volumes-cli.sh — what ./copies.sh shows of copies in Docker volumes, and what
# it removes. tests/test-copies-cli.sh has all else that it does.
# shellcheck source=tests/lib-copies-volumes.sh
source "$(dirname "${BASH_SOURCE[0]}")/lib-copies-volumes.sh" || { echo 'SCAFFOLD-FAILED: no lib-copies-volumes.sh'; exit 1; }
command -v script >/dev/null 2>&1 || scaffold "no script(1), so no question can be answered"
cp -R "$ENG/." "$LAUNCHER/" && cp "$ENGINE_DIR/copies.sh" "$LAUNCHER/" || scaffold "the launcher's folder"

cli() { OUT="$( (cd "$LAUNCHER" && p_timeout 300 bash ./copies.sh "$@") 2>"$TMP/err" </dev/null)"; RC=$?; }
# tty <answer> <argument>…: with a terminal, where the answer is typed once the question is there.
tty() {
  local answer="$1" i; shift
  rm -f "${TMP:?}/tty.over"; : > "$TMP/tty"; : > "$TMP/err"
  { for (( i = 0; i < 2400; i++ )); do grep -q 'confirm:' "$TMP/tty" && break; [[ ! -e "$TMP/tty.over" ]] || exit 0; sleep 0.05; done
    printf '%b' "$answer"; for (( i = 0; i < 2400; i++ )); do [[ ! -e "$TMP/tty.over" ]] || exit 0; sleep 0.05; done; } \
    | ( cd "$LAUNCHER" && p_pty bash ./copies.sh "$@"; r=$?; : > "$TMP/tty.over"; exit "$r" ) > "$TMP/tty" 2>&1
  RC=$?; OUT="$(tr -d '\r' < "$TMP/tty")"
}
# A state goes on below itself, where the line is full.
tells() { if [[ "$(printf '%s\n' "$OUT" "$(cat "$TMP/err")" | tr -s ' \n' ' ')" == *"$2"* ]]; then pass "$1"; else fail "$1: not said: [$2]; but: $OUT / $(said)"; fi; }       # <what> <text>
squeezed() { sed 's/  */ /g; s/ $//' <<< "$OUT"; }
left() { printf '%s|%s|%s' "$(volumes)" "$(ls "$P/1" 2>/dev/null | paste -sd ' ' -)" "$(ls "$P/.sets/1" 2>/dev/null | paste -sd ' ' -)"; }

# ── list ─────────────────────────────────────────────────────────────────────

world; in_folder 1 specs; in_volume 1 bookstore; cli list
is "list: a copy in a volume says so, and is free" "1 - bookstore main free, in a Docker volume| specs main free" "$(squeezed | sed -n '2,3p' | paste -sd '|' -)"
tells "list: with the name of its volume" "bookstore is in the volume $(basename "${V%/data}")"
silent_on "list: @bookstore is no folder that is not there" "which is not there"
printf 'b\n' >> "$V/a.txt"; git -C "$V" checkout -q -b feat/x; cli list
tells "list: what is unfinished in it" "1 - bookstore feat/x all pushed, branch remains, in a Docker volume"
tells "list: all of it" "1 file changed"
printf 'shop/1|%s|shop-1-77\n' "$OWNER" > "$FAKE/containers"; : > "$FAKE/looked"; cli list
is "list: of a set in use its branch, read as text in a container, and no look at the rest" "1 shop-1-77 bookstore feat/x in use, in a Docker volume|" "$(squeezed | grep -F ' bookstore ' | head -1)|$(looked)"
world; in_volume 1 bookstore; echo another-docker > "$FAKE/id"; cli list
tells "list: a volume in another Docker" "is in the Docker this-docker, and another one answers here"
world; in_volume 1 bookstore; rm -rf "${V%/data}"; cli list
tells "list: a volume that is gone" "its volume is gone from this Docker"
world; in_volume 1 bookstore; cli list --sizes
[[ "$OUT" =~ "bookstore is in the volume $(basename "${V%/data}")  ("[0-9.,]+[A-Z]?")" ]] && pass "list: --sizes measures the volume as well" || fail "list: --sizes measures the volume as well: $OUT / $(said)"

# A Mac's du puts blanks before the size.
printf '#!/bin/sh\nprintf "    12K\\t/copy\\n"\n' > "$TMP/bin/du"; chmod +x "$TMP/bin/du"; cli list --sizes; rm "$TMP/bin/du"
tells "list: --sizes, by a du that puts blanks before it" "bookstore is in the volume $(basename "${V%/data}") (12K)"

# ── rm ───────────────────────────────────────────────────────────────────────

world; in_folder 1 specs; in_volume 1 bookstore; name="$(basename "${V%/data}")"; printf 'x\n' > "$V/new"; tty 'yes\n' rm 1
is "rm: a set of both goes after a yes" "0 ||" "$RC $(left)"
tells "rm: and what would be lost is shown before" "1 new file"; tells "rm: and where it lies" "bookstore in the volume $name"
world; in_volume 1 bookstore; whole="$(left)"; tty 'no\n' rm 1; is "rm: and not after a no" "1 $whole" "$RC $(left)"
world; in_folder 1 specs; in_volume 1 bookstore; name="$(basename "${V%/data}")"; echo another-docker > "$FAKE/id"; tty 'yes\n' rm 1
is "rm: with its volume in another Docker, a yes removes the rest and leaves the volume" "0 $name||" "$RC $(left)"
tells "rm: that is said before the question, with the volume, the Docker and what brings it back" \
  "The volume $name is in the Docker this-docker, and stays there. Only what is on record here goes, and then nothing knows of it any more. If you have only switched to another Docker: with that one again, the set is as it was."
[[ "${OUT%%The volume $name is in the Docker*}" != *confirm:* ]] && pass "rm: and not after it" || fail "rm: and not after it: $OUT"
world; in_volume 1 bookstore; whole="$(left)"; printf '%s|shop-1-77|Exited (0) 2 days ago\n' "$(basename "${V%/data}")" > "$FAKE/holders"; tty 'yes\n' rm 1
is "rm: a stopped container that has the volume keeps the set" "1 $whole" "$RC $(left)"; tells "rm: and is named" "docker rm shop-1-77"

# ── gc ───────────────────────────────────────────────────────────────────────

world; in_folder 1 specs; in_volume 1 bookstore; cli gc --yes; is "gc: a free set of both goes" "0 ||" "$RC $(left)"
world; in_volume 1 bookstore; printf 'b\n' >> "$V/a.txt"; whole="$(left)"; cli gc --yes; is "gc: one with work in the volume stays" "0 $whole" "$RC $(left)"
world; in_volume 1 bookstore; whole="$(left)"; echo another-docker > "$FAKE/id"; cli gc --yes
is "gc: and one whose volume is in another Docker, whatever is said" "0 $whole" "$RC $(left)"
world; in_folder 2 specs; in_volume 1 bookstore; name="$(basename "${V%/data}")"; rm -rf "$P/.sets/1" "$P/1"; cli gc --yes
is "gc: a volume that no record names is not removed" "0 $name" "$RC $(volumes)"
tells "gc: but named, with what removes it" "No set has the volume $name on record. Once nothing in it is needed: docker volume rm $name"
world; in_volume 1 bookstore; name="$(basename "${V%/data}")"; rm -rf "$P/.sets/1" "$P/1"; cli gc
tells "gc: also where the project has no set" "No set has the volume $name on record"
world; in_volume 1 bookstore; rm -rf "$P/.sets/1" "$P/1"; sed -i.old "s,^ai-containers.copies-dir=.*,ai-containers.copies-dir=$TMP/not/plugged/in," "${V%/data}/labels"; cli gc
silent_on "gc: and nothing is said where the folder that would name it is not there" "on record"

cli help; tells "help: a copy can be in a volume" "Docker volume"

finish
