#!/usr/bin/env bash
# tests/test-claude-permission-fix.sh — claude-permission-fix.sh: which groups have the
# hook that approves every permission request of Claude Code, and putting it in and
# taking it out.
#
# What it must never do is lose a setting. settings.json holds the user's plugins, status
# line and own hooks beside the fix, a container can write the file at any moment, and a
# group's .claude can be a link to the real one. So most cases here compare the file
# before and after.
#
# Hermetic: no docker, and a home of its own for each case, a new folder every time, so
# that nothing here ever removes a home. The JSON is asked of jq, which the script needs
# too; without it only the case for that runs.
set -uo pipefail

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# Layout-tolerant: the engine is at the repo root here; mgd-ai-containers keeps it in base/.
ENGINE_DIR="$REPO_DIR"
[[ -f "$ENGINE_DIR/sandbox.sh" ]] || ENGINE_DIR="$REPO_DIR/base"
DOCS_DIR="$REPO_DIR/docs"
[[ -f "$DOCS_DIR/troubleshooting.md" ]] || DOCS_DIR="$ENGINE_DIR/docs"
# shellcheck source=portability.sh
source "$REPO_DIR/tests/portability.sh"
SCRIPT="$ENGINE_DIR/claude-permission-fix.sh"
fails=0
pass() { printf 'PASS: %s\n' "$1"; }
fail() { printf 'FAIL: %s\n' "$1"; fails=$((fails + 1)); }
is() { if [[ "$2" == "$3" ]]; then pass "$1"; else fail "$1 (expected: $2; got: $3)"; fi; }
has() { if [[ "$2" == *"$3"* ]]; then pass "$1"; else fail "$1 (no \"$3\" in: $2)"; fi; }

SCRATCH="$(mktemp -d)" || { printf 'SCAFFOLD-FAILED: mktemp -d\n'; exit 1; }
SCRATCH_OWNER="$BASHPID"   # p_timeout forks (tests/test-exit-trap-ownership.sh)
trap '[[ "$BASHPID" == "$SCRATCH_OWNER" ]] && rm -rf "$SCRATCH"' EXIT
TMP="$(p_realdir "$SCRATCH")"
[[ -n "$TMP" && "$TMP" != / ]] || { printf 'SCAFFOLD-FAILED: no temporary folder\n'; exit 1; }
# The script's own temporary files, so that what it leaves there is seen.
mkdir "$TMP/tmp"; export TMPDIR="$TMP/tmp"

# The command, and as JSON writes it: written out here, not read from the code.
CMD='echo '\''{"hookSpecificOutput":{"hookEventName":"PermissionRequest","decision":{"behavior":"allow"}}}'\'
CMDJ='"echo '\''{\"hookSpecificOutput\":{\"hookEventName\":\"PermissionRequest\",\"decision\":{\"behavior\":\"allow\"}}}'\''"'
FIXH="{\"type\":\"command\",\"command\":$CMDJ}"
OWNH='{"type":"command","command":"./mine.sh"}'
# hooks <entry>...: a settings.json with these entries under PermissionRequest.
hooks() { local IFS=,; printf '{"hooks":{"PermissionRequest":[%s]}}\n' "$*"; }
FIXED="$(hooks "{\"matcher\":\"*\",\"hooks\":[$FIXH]}")"

# world: a new home with no group in it.
worlds=0 GDIR=""
world() {
  worlds=$((worlds + 1))
  export HOME="$TMP/home$worlds"
  GDIR="$HOME/.ai-containers"
  mkdir -p "$GDIR" || { printf 'SCAFFOLD-FAILED: mkdir\n'; exit 1; }
}
file() { printf '%s' "$GDIR/$1/.claude/settings.json"; }
mk() {   # <group> [<settings.json>]
  mkdir -p "$GDIR/$1/.claude"
  if (( $# > 1 )); then printf '%s' "$2" > "$(file "$1")"; fi
}
run() { OUT="$(bash "$SCRIPT" "$@" 2>&1 </dev/null)"; RC=$?; }
# row <group>: what the last status said of it.
row() { sed -n "s/^$1  *//p" <<<"$OUT"; }
state() { run status "$1"; row "$1"; }
left() { ls -A "$GDIR/$1/.claude" | tr '\n' ' '; }

# ── Without jq ────────────────────────────────────────────────────────────────
mkdir "$TMP/nojq"
for t in bash env cat head tail wc tr mktemp rm mv cp ls cut dirname basename stat id uname mkdir \
         grep sed awk cmp sort date chmod sha256sum shasum readlink find printf sleep; do
  if p="$(command -v "$t" 2>/dev/null)" && [[ "$p" == /* ]]; then ln -sf "$p" "$TMP/nojq/$t"; fi
done
world; mk fip '{"theme":"dark"}'
for c in "status" "apply fip" "revoke fip"; do
  # shellcheck disable=SC2086  # the words of the command
  OUT="$(PATH="$TMP/nojq" bash "$SCRIPT" $c 2>&1 </dev/null)"; RC=$?
  is "no jq: $c stops" 1 "$RC"
  has "no jq: $c says what is missing" "$OUT" "needs jq"
  has "no jq: $c says how to get it" "$OUT" "brew install jq"
done
is "no jq: nothing is changed" '{"theme":"dark"}' "$(cat "$(file fip)")"
OUT="$(PATH="$TMP/nojq" bash "$SCRIPT" help 2>&1 </dev/null)"; RC=$?
is "no jq: help works" 0 "$RC"

if ! command -v jq >/dev/null 2>&1; then
  printf 'SKIP: everything but the case without jq: no jq here\n'
  printf '\n%d failure(s)\n' "$fails"; exit "$(( fails > 0 ))"
fi

# ── The documented hook, and the one that is applied ──────────────────────────
world; mk fip
run apply fip
is "apply where there is no settings.json works" 0 "$RC"
block="$(awk '/^```json$/ { on = 1; next } /^```$/ { on = 0 } on' "$DOCS_DIR/troubleshooting.md")"
is "it gives the settings that the documentation has" "$(jq -S . <<<"$block")" "$(jq -S . "$(file fip)" 2>&1)"
got="$(jq -r '.hooks.PermissionRequest[0].hooks[0].command' "$(file fip)" 2>&1)"
is "the command is the documented one" "$CMD" "$got"
if [[ "$got" == "$CMD" ]]; then
  is "and it answers a request with allow" allow "$(bash -c "$got" | jq -r '.hookSpecificOutput.decision.behavior')"
fi

# ── status ────────────────────────────────────────────────────────────────────
world
run status
has "no groups: status says so" "$OUT" "No container groups yet"
is "no groups: that is no failure" 0 "$RC"
world; rmdir "$GDIR"
run status
has "no ~/.ai-containers: the same" "$OUT" "No container groups yet"
is "no ~/.ai-containers: no failure either" 0 "$RC"

world
mk none; mk empty '{}'; mk plain '{"theme":"dark"}'
mk star "$FIXED"
mk blank "$(hooks "{\"matcher\":\"\",\"hooks\":[$FIXH]}")"
mk nomatch "$(hooks "{\"hooks\":[$FIXH]}")"
mk bash "$(hooks "{\"matcher\":\"Bash\",\"hooks\":[$FIXH]}")"
mk cond "$(hooks "{\"matcher\":\"*\",\"hooks\":[{\"type\":\"command\",\"if\":\"Bash(git *)\",\"command\":$CMDJ}]}")"
mk both "$(hooks "{\"matcher\":\"Bash\",\"hooks\":[$FIXH]}" "{\"matcher\":\"*\",\"hooks\":[$FIXH]}")"
mk off "${FIXED%\}*}, \"disableAllHooks\":true}"
mk own "$(hooks "{\"matcher\":\"*\",\"hooks\":[$OWNH]}")"
mk mixed "$(hooks "{\"matcher\":\"*\",\"hooks\":[$FIXH,$OWNH]}")"
mk near "$(hooks "{\"matcher\":\"*\",\"hooks\":[{\"type\":\"command\",\"command\":${CMDJ/allow/deny}}]}")"
mk elsewhere "{\"hooks\":{\"PreToolUse\":[{\"matcher\":\"*\",\"hooks\":[$FIXH]}]}}"
mk partoff "{\"disableAllHooks\":true,\"hooks\":{\"PermissionRequest\":[{\"matcher\":\"Bash\",\"hooks\":[$FIXH]}]}}"
mk noneoff '{"disableAllHooks":true}'
mkdir -p "$GDIR/bare" "$GDIR/.verify-1/.claude" "$GDIR/host/.claude"
run status
is "all of them can be told: status succeeds" 0 "$RC"
for g in none empty plain bare elsewhere; do is "status: $g" "not applied" "$(row "$g")"; done
for g in star blank nomatch both; do is "status: $g" "applied" "$(row "$g")"; done
is "status: for one tool only" "applied for Bash only" "$(row bash)"
is "status: for some calls only" "applied for Bash(git *) only" "$(row cond)"
is "status: all hooks turned off" "applied, but off: disableAllHooks is set" "$(row off)"
is "status: the same, for one tool" "applied for Bash only, but off: disableAllHooks is set" "$(row partoff)"
is "status: the same, without the fix" "not applied" "$(row noneoff)"
is "status: another hook is not the fix" "not applied (has another PermissionRequest hook)" "$(row own)"
is "status: nor is one that denies" "not applied (has another PermissionRequest hook)" "$(row near)"
is "status: the fix beside another" "applied (has another PermissionRequest hook)" "$(row mixed)"
is "status: a hidden folder and host are no groups" "" "$(grep -E 'verify|^host' <<<"$OUT")"
is "status: with groups there it does not say that there are none" 0 "$(grep -c 'No container groups' <<<"$OUT")"
run status bash own
is "status of two groups shows these two" "bash own " "$(sed 1d <<<"$OUT" | awk '{ print $1 }' | tr '\n' ' ')"

run status own bash
is "status: a table as wide as its longest name, or its heading" "GROUP   FIX
own     not applied (has another PermissionRequest hook)
bash    applied for Bash only" "$OUT"
run status elsewhere bash
is "status: the same with a longer name" "GROUP       FIX
elsewhere   not applied
bash        applied for Bash only" "$OUT"

mk esc "$(hooks "{\"matcher\":\"a\\u001b[31mb\",\"hooks\":[$FIXH]}")"
is "status: an escape sequence in a matcher stays out of the terminal" "applied for a?[31mb only" "$(state esc)"

for bad in '{bad' '' '{}{}'; do
  mk bad "$bad"
  is "status: '$bad' is not valid JSON" "unknown: settings.json is not valid JSON" "$(state bad)"
  run status bad; is "status: '$bad' is a failure" 1 "$RC"
done
for bad in '[]' '{"hooks":[]}' '{"hooks":{"PermissionRequest":{}}}' '{"hooks":{"PermissionRequest":[1]}}' '{"hooks":{"PermissionRequest":[{"hooks":{}}]}}'; do
  mk bad "$bad"
  is "status: '$bad' has another form" "unknown: settings.json does not have the form that Claude Code writes" "$(state bad)"
done
run status
is "one unknown among others: status fails" 1 "$RC"
is "  and still shows the others" applied "$(row star)"
{ printf '{"x":"'; head -c 1048576 /dev/zero | tr '\0' x; printf '"}'; } > "$(file bad)"
is "status: a huge file is not read" "unknown: settings.json is larger than 1 MiB" "$(state bad)"

# ── apply ─────────────────────────────────────────────────────────────────────
OLD='{
  "theme": "dark",
  "enabledPlugins": {
    "ü@x": true
  },
  "hooks": {
    "Stop": [
      {
        "hooks": [
          {
            "type": "command",
            "command": "say done"
          }
        ]
      }
    ],
    "PermissionRequest": [
      {
        "matcher": "Edit",
        "hooks": [
          {
            "type": "command",
            "command": "./mine.sh"
          }
        ]
      }
    ]
  },
  "model": "opus"
}'
world; mk fip "$OLD"$'\n'; chmod 600 "$(file fip)"
run apply fip
is "apply succeeds" 0 "$RC"
is "apply says what it did, and how to undo it" "Applied to group fip: Claude Code there now approves every permission request,
with or without --dangerously-skip-permissions. To undo: ./claude-permission-fix.sh revoke fip" "$OUT"
is "apply: status sees it, and the other hook" "applied (has another PermissionRequest hook)" "$(state fip)"
is "apply: the other keys stay, in their order" "theme enabledPlugins hooks model" "$(jq -r 'keys_unsorted | join(" ")' "$(file fip)")"
is "apply: nothing but the hook is new" "$(jq -S . <<<"$OLD")" "$(jq -S 'del(.hooks.PermissionRequest[1])' "$(file fip)")"
is "apply: the mode stays" 600 "$(p_stat_mode "$(file fip)")"
is "apply: nothing else is left in the folder" "settings.json " "$(left fip)"
cp "$(file fip)" "$TMP/once"
run apply fip
is "apply again says that it is there" "Group fip already has the fix." "$OUT"
is "apply again is no failure" 0 "$RC"
if cmp -s "$TMP/once" "$(file fip)"; then pass "apply again changes nothing"; else fail "apply again changes nothing"; fi

mk part "$(hooks "{\"matcher\":\"Bash\",\"hooks\":[$FIXH]}")"
run apply part
is "apply: where it was there for one tool, it is for all" applied "$(state part)"
mk off '{"disableAllHooks":true}'
run apply off
has "apply: says that all hooks are turned off there" "$OUT" "NOTE: group off has disableAllHooks set"
is "  and applies it" "applied, but off: disableAllHooks is set" "$(state off)"
run apply off
has "apply again says it as well" "$OUT" "NOTE: group off has disableAllHooks set"
mkdir -p "$GDIR/bare"
( umask 077; bash "$SCRIPT" apply bare >/dev/null 2>&1 )
is "apply: a group with no .claude gets one" applied "$(state bare)"
is "  and the file has the mode of a new one" 600 "$(p_stat_mode "$(file bare)" 2>&1)"

# What a hook that was taken out by hand leaves behind.
for empty in '{"theme":"dark","hooks":{}}' '{"hooks":{"PermissionRequest":[]}}' '{"hooks":{"Stop":[],"PermissionRequest":[]}}' \
             '{"hooks":null}' '{"hooks":{"PermissionRequest":null}}'; do
  mk left "$empty"
  run apply left
  is "apply: into $empty" "0 applied" "$RC $(state left)"
  run revoke left
  is "  and out again" "0 not applied" "$RC $(state left)"
  is "  with the rest as it was" "$(jq -c '{theme, stop: .hooks?.Stop?}' <<<"$empty")" "$(jq -c '{theme, stop: .hooks?.Stop?}' "$(file left)")"
done

# ── revoke ────────────────────────────────────────────────────────────────────
run revoke fip
is "revoke succeeds" 0 "$RC"
is "revoke says what it did" "Removed from group fip: Claude Code there asks for permission again." "$OUT"
is "apply, then revoke: the same bytes" "$OLD"$'\n.' "$(cat "$(file fip)"; printf .)"
is "revoke: the mode stays" 600 "$(p_stat_mode "$(file fip)")"
run revoke fip
is "revoke where it is not says so" "Group fip does not have the fix; nothing changed." "$OUT"
is "  and is no failure" 0 "$RC"
is "  and changes nothing" "$OLD" "$(cat "$(file fip)")"

mk two "$(hooks "{\"matcher\":\"Bash\",\"hooks\":[$FIXH]}" "{\"matcher\":\"*\",\"hooks\":[$OWNH,$FIXH]}" "{\"matcher\":\"*\",\"hooks\":[$FIXH]}" "{\"matcher\":\"Read\",\"hooks\":[$OWNH]}")"
run revoke two
is "revoke: every fix goes, every own hook stays" \
  "$(hooks "{\"matcher\":\"*\",\"hooks\":[$OWNH]}" "{\"matcher\":\"Read\",\"hooks\":[$OWNH]}")" "$(jq -c . "$(file two)")"
mk only "$FIXED"
run revoke only
is "revoke: what is left empty goes with it" "{}" "$(jq -c . "$(file only)")"
mk stop '{"hooks":{"Stop":[],"PermissionRequest":[{"hooks":['"$FIXH"']}]}}'
run revoke stop
is "revoke: other events stay, empty ones too" '{"hooks":{"Stop":[]}}' "$(jq -c . "$(file stop)")"

world; mk a '{}'; mk b '{}'
run apply a b
is "apply takes several groups" "applied applied" "$(state a) $(state b)"
run revoke a b
is "revoke does too" "not applied not applied" "$(state a) $(state b)"

# ── Files that are left alone ─────────────────────────────────────────────────
for bad in '{bad' '' '[]' '{ // mine
}'; do
  for c in apply revoke; do
    world; mk bad "$bad"
    run "$c" bad
    is "$c: '$bad' is a failure" 1 "$RC"
    is "$c: '$bad' stays as it is" "$bad." "$(cat "$(file bad)"; printf .)"
    has "$c: '$bad': says that nothing changed" "$OUT" "nothing changed"
  done
done
world; mk bad '{bad'; mk fip '{}'
run apply bad fip
is "apply: a group that fails, then one that works: a failure" 1 "$RC"
is "  and the second one has the fix" applied "$(state fip)"

# ── Links ─────────────────────────────────────────────────────────────────────
# A dotfile manager's settings.json, which from:host copies as the link it is; and a
# .claude or a group that leads to the real ~/.claude: the fix must not get there.
links() {   # <what is a link> <settings.json of your own>: a new world, with the group `ln`
  world; mkdir "$HOME/.claude"
  printf '%s' "$2" > "$HOME/.claude/settings.json"
  case "$1" in
    settings.json) mk ln; LINK="$(file ln)"; ln -s "$HOME/.claude/settings.json" "$LINK" ;;
    .claude)       mkdir "$GDIR/ln"; LINK="$GDIR/ln/.claude"; ln -s "$HOME/.claude" "$LINK" ;;
    group)         LINK="$GDIR/ln"; ln -s "$HOME" "$LINK" ;;
  esac
}
for what in settings.json .claude group; do
  links "$what" '{"theme":"dark"}'
  is "$what is a link: status cannot tell" "unknown: $LINK is a link" "$(state ln)"
  run status; is "$what is a link: status shows it among all" "unknown: $LINK is a link" "$(row ln)"
  run apply ln
  is "$what is a link: apply refuses" 1 "$RC"
  has "$what is a link: and says why" "$OUT" "$LINK is a link"
  is "$what is a link: what it leads to stays" '{"theme":"dark"}' "$(cat "$HOME/.claude/settings.json")"
  if [[ -L "$LINK" ]]; then pass "$what is a link: and is one still"; else fail "$what is a link: and is one still"; fi
  links "$what" "$FIXED"
  run revoke ln
  is "$what is a link: revoke refuses" 1 "$RC"
  is "$what is a link: and leaves what it leads to" "$FIXED" "$(cat "$HOME/.claude/settings.json")"
done
world; mk ln; ln -s "$TMP/nowhere" "$(file ln)"
run apply ln
is "a link to nothing: apply refuses" 1 "$RC"
if [[ ! -e "$TMP/nowhere" && -L "$(file ln)" ]]; then pass "  and makes nothing where it leads"; else fail "  and makes nothing where it leads"; fi

# The other way round: your own ~/.claude leads to the group's, or its settings.json does, or
# ~/.ai-containers leads to where your home is. No link lies on the way to the group's then.
own_is() {   # <what is a link> <settings.json>: a new world, where the settings of $NAME are your own
  world; NAME=mine
  case "$1" in
    .claude)        mk mine "$2"; ln -s "$GDIR/mine/.claude" "$HOME/.claude" ;;
    settings.json)  mk mine "$2"; mkdir "$HOME/.claude"; ln -s "$(file mine)" "$HOME/.claude/settings.json" ;;
    .ai-containers) mkdir "$HOME/.claude"; printf '%s' "$2" > "$HOME/.claude/settings.json"
                    rmdir "$GDIR"; ln -s "${HOME%/*}" "$GDIR"; NAME="${HOME##*/}" ;;
  esac
}
for what in .claude settings.json .ai-containers; do
  for c in apply revoke; do
    if [[ "$c" == apply ]]; then was='{"theme":"dark"}'; else was="$FIXED"; fi
    own_is "$what" "$was"
    run "$c" "$NAME"
    is "your own $what is a link to a group: $c refuses" 1 "$RC"
    has "  and says why" "$OUT" "its settings are your own, in $HOME/.claude; nothing changed"
    is "  and your own stay as they are" "$was" "$(cat "$HOME/.claude/settings.json")"
  done
  is "your own $what is a link to a group: status" "unknown: its settings are your own, in $HOME/.claude" "$(state "$NAME")"
done

world; mk pipe; mkfifo "$(file pipe)"
for c in status apply revoke; do
  OUT="$(p_timeout 20 bash "$SCRIPT" "$c" pipe 2>&1 </dev/null)"; RC=$?
  is "a pipe for settings.json: $c ends with an error" 1 "$RC"
done
world; mk dir; mkdir "$(file dir)"
is "a folder for settings.json" "unknown: settings.json is not a regular file that can be read" "$(state dir)"
world; mkdir "$GDIR/f"; : > "$GDIR/f/.claude"
is "a file for .claude" "unknown: $GDIR/f/.claude is not a folder" "$(state f)"
run apply f; is "  apply refuses" 1 "$RC"
# An agent owns that folder and can shut it: what is in it is then unknown, not absent.
if [[ "$(id -u)" == 0 ]]; then printf 'SKIP: folders that are shut: root enters them, and writes there\n'
else
  world; mk shut "$FIXED"; chmod 000 "$GDIR/shut"
  is "a group's folder that cannot be entered" "unknown: $GDIR/shut cannot be entered" "$(state shut)"
  run revoke shut; is "  revoke refuses" 1 "$RC"
  chmod 700 "$GDIR/shut"
  world; mk full '{}'; chmod 500 "$GDIR/full/.claude"
  run apply full
  is "a .claude that cannot be written: a failure" 1 "$RC"
  has "  which says so" "$OUT" "settings.json cannot be written; nothing changed"
  chmod 700 "$GDIR/full/.claude"
  is "  and the file stays" "{}" "$(cat "$(file full)")"
  world; mkdir "$GDIR/none"; chmod 500 "$GDIR/none"
  run apply none
  is "a group where .claude cannot be made: a failure" 1 "$RC"
  has "  which says so" "$OUT" "$GDIR/none/.claude cannot be made; nothing changed"
  chmod 700 "$GDIR/none"
  world; mk shut "$FIXED"; chmod 000 "$GDIR/shut/.claude"
  is "a .claude that cannot be entered" "unknown: $GDIR/shut/.claude cannot be entered" "$(state shut)"
  run apply shut; is "  apply refuses" 1 "$RC"
  chmod 700 "$GDIR/shut/.claude"
  is "  and what was in it is there" "$FIXED" "$(cat "$(file shut)")"
fi

# ── Changed meanwhile ─────────────────────────────────────────────────────────
# Claude Code in a running container writes the file while the edit is made. This jq puts
# another settings.json in place when it is asked for the edit, a program that ends in
# `| add` or `| strip`, and then does its own work.
REAL_JQ="$(command -v jq)"
mkdir "$TMP/bin"
cat > "$TMP/bin/jq" <<JQ
#!/usr/bin/env bash
for a in "\$@"; do
  case "\$a" in
    *"| add"|*"| strip") if [[ -n "\${SWAP:-}" ]]; then printf '%s' "\$SWAP" > "\$SWAP_TO.new"; mv "\$SWAP_TO.new" "\$SWAP_TO"; fi ;;
  esac
done
exec "$REAL_JQ" "\$@"
JQ
chmod +x "$TMP/bin/jq"
for c in apply revoke; do
  world
  if [[ "$c" == apply ]]; then mk fip '{}'; else mk fip "$FIXED"; fi
  OUT="$(SWAP='{"theme":"x"}' SWAP_TO="$(file fip)" PATH="$TMP/bin:$PATH" bash "$SCRIPT" "$c" fip 2>&1 </dev/null)"; RC=$?
  is "$c: changed meanwhile is a failure" 1 "$RC"
  has "$c: changed meanwhile: says so" "$OUT" "changed meanwhile"
  is "$c: changed meanwhile: the new file stays" '{"theme":"x"}' "$(cat "$(file fip)")"
  is "$c: changed meanwhile: nothing is left beside it" "settings.json " "$(left fip)"
done
world; mk fip
OUT="$(SWAP='{"theme":"x"}' SWAP_TO="$(file fip)" PATH="$TMP/bin:$PATH" bash "$SCRIPT" apply fip 2>&1 </dev/null)"; RC=$?
is "apply: made meanwhile is a failure" 1 "$RC"
is "apply: made meanwhile: that file stays" '{"theme":"x"}' "$(cat "$(file fip)")"
# A jq that fails at the edit, says nothing there, or loses a setting: the settings are not
# replaced by that.
for how in 'exit 3' 'exit 0' 'echo "{}"; exit 0'; do
  world; mk fip '{"theme":"dark"}'
  # shellcheck disable=SC2016  # expanded by the script that is written
  printf '#!/usr/bin/env bash\nfor a in "$@"; do case "$a" in *"| add") %s ;; esac; done\nexec "%s" "$@"\n' "$how" "$REAL_JQ" > "$TMP/bin/jq"
  OUT="$(PATH="$TMP/bin:$PATH" bash "$SCRIPT" apply fip 2>&1 </dev/null)"; RC=$?
  is "a jq that does it wrong ($how) is a failure" 1 "$RC"
  if [[ "$how" == echo* ]]; then has "a jq that loses a setting: says so" "$OUT" "the edit would change more than the hook; nothing changed"; fi
  is "a jq that does it wrong ($how): the file stays" '{"theme":"dark"}' "$(cat "$(file fip)")"
done

# ── The language on a Mac ─────────────────────────────────────────────────────
# Homebrew's bash without one can crash in a child, so what is started has one, there alone.
# shellcheck disable=SC2016  # expanded by the script that is written
printf '#!/usr/bin/env bash\nprintf "%%s\\n" "${LANG-none}" > "$TOLD"\nexec "%s" "$@"\n' "$REAL_JQ" > "$TMP/bin/jq"
world; mk fip '{}'
lang() { env -u LC_ALL -u LANG TOLD="$TMP/told" PATH="$TMP/bin:$PATH" "$@" bash "$SCRIPT" status >/dev/null 2>&1; cat "$TMP/told"; }
is "only a Mac that names no language is given one" "none C en_US.UTF-8 C none" \
  "$(lang OSTYPE=linux-gnu) $(lang OSTYPE=linux-gnu LANG=C) $(lang OSTYPE=darwin24) $(lang OSTYPE=darwin24 LANG=C) $(lang OSTYPE=darwin24 LC_ALL=C)"

# ── Your own ~/.claude ────────────────────────────────────────────────────────
world; mk fip '{}'; mkdir "$HOME/.claude"; printf '%s' "$FIXED" > "$HOME/.claude/settings.json"
run status
has "the fix in your own settings: status warns" "$OUT" "WARNING: your own $HOME/.claude/settings.json has the fix"
is "  which is no failure" 0 "$RC"
run apply fip; run revoke fip
is "  and nobody changes it" "$FIXED" "$(cat "$HOME/.claude/settings.json")"
mv "$HOME/.claude/settings.json" "$HOME/dotfile"; ln -s "$HOME/dotfile" "$HOME/.claude/settings.json"
run status
has "  through a link too" "$OUT" "WARNING: your own"
printf '{"theme":"dark"}' > "$HOME/dotfile"
run status
if [[ "$OUT" != *WARNING* ]]; then pass "your own settings without it: no warning"; else fail "your own settings without it: no warning ($OUT)"; fi
printf '{bad' > "$HOME/dotfile"
run status
is "your own settings that cannot be read are no failure" 0 "$RC"
has "  but status says that it could not look" "$OUT" "NOTE: your own"

# ── Arguments ─────────────────────────────────────────────────────────────────
world; mk fip '{}'
for c in "apply" "revoke" "apply nosuch" "revoke nosuch" "status nosuch" "apply host" "apply ../x" "apply --all" "frob"; do
  # shellcheck disable=SC2086  # the words of the command
  run $c
  is "'$c' is refused" 1 "$RC"
done
# A name that is none is refused as that, also where such a folder is.
mkdir "$GDIR/host" "$HOME/x"
for g in host ../x; do
  run apply "$g"; is "'$g' is no group, although there is a folder" 1 "$RC"
  is "  and gets nothing" "" "$(ls -A "$GDIR/$g")"
done
run apply nosuch
has "a group that is not there is named" "$OUT" 'no group "nosuch"'
if [[ ! -e "$GDIR/nosuch" ]]; then pass "  and not made"; else fail "  and not made"; fi
for c in help -h --help ""; do
  # shellcheck disable=SC2086
  run $c
  is "'$c' shows the usage" "0 Usage:" "$RC $(head -n 1 <<<"$OUT")"
done
printf '#!/bin/sh\nexit 0\n' > "$TMP/bin/mktemp"; chmod +x "$TMP/bin/mktemp"; rm "$TMP/bin/jq"
OUT="$(TMPDIR="$TMP/gone" bash "$SCRIPT" apply fip 2>&1 </dev/null)"; RC=$?
is "no temporary folder: a failure that says so" "1 ERROR: cannot make a temporary folder." "$RC $(tail -n 1 <<<"$OUT")"
OUT="$(PATH="$TMP/bin:$PATH" bash "$SCRIPT" apply fip 2>&1 </dev/null)"; RC=$?
is "a mktemp that names none: the same" "1 ERROR: cannot make a temporary folder." "$RC $OUT"
is "  and nothing is changed" "{}" "$(cat "$(file fip)")"
is "nothing is left among the temporary files" "" "$(ls -A "$TMPDIR")"

printf '\n%d failure(s)\n' "$fails"
exit "$(( fails > 0 ))"
