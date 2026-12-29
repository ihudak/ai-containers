#!/usr/bin/env bash
# tests/test-bind-sources.sh — each folder and file of the computer goes to
# docker in the form in which docker makes none that is missing: --mount
# type=bind, never -v (sandbox-common.sh: _bind_sure(); sandbox.sh:
# _binds_sure()). By -v docker, which is root, makes a missing source: where a
# container that can write a folder above a repository put a link to another
# one in its place right before docker looked, that one had an empty folder
# .git/commondir from then on, and git no longer ran there.
#
# The other tests read docker's arguments in the shorter form
# (lib-docker-mounts.sh); this one reads them as they are.
# shellcheck source=tests/lib-git-internals-ro.sh
source "$(dirname "${BASH_SOURCE[0]}")/lib-git-internals-ro.sh"

fns="$TMP/fns.sh"
for f in _bind_sure _bind_mount_arg; do
  awk -v f="$f() {" 'index($0, f) == 1 {p = 1} p {print} p && /^}/ {exit}' "$ENGINE/sandbox-common.sh"
done > "$fns"
for f in _bind_read _binds_sure; do
  awk -v f="$f() {" 'index($0, f) == 1 {p = 1} p {print} p && /^}/ {exit}' "$ENGINE/sandbox.sh"
done >> "$fns"
same() {  # <what> <wanted> <got>
  if [[ "$3" == "$2" ]]; then pass "$1"; else fail "$1 (want: $(printf %q "$2"); got: $(printf %q "$3"))"; fi
}

# ── One bind ─────────────────────────────────────────────────────────────────
sure() { bash -c 'set -euo pipefail; source "$1"; _bind_sure v "$2" "$3" "$4"; printf "%s." "$v"' _ "$fns" "$@"; }
mkdir -p "$TMP/b/sp " "$TMP/b/nb"$'\xc2\xa0' "$TMP/b/é" "$TMP/b/nl"$'\n' "$TMP/b/c"$'\r\n'"r"; : > "$TMP/b/f "
same "a bind with no mode"        "type=bind,\"source=/a/b\",\"destination=/w/b\"."                    "$(sure /a/b /w/b '')"
same "  … read-only"              "type=bind,\"source=/a/b\",\"destination=/w/b\",readonly."           "$(sure /a/b /w/b ro)"
same "  … writable, written out"  "type=bind,\"source=/a/b\",\"destination=/w/b\",readonly=false."     "$(sure /a/b /w/b rw)"
same "a comma and a quote, as a CSV record has them" 'type=bind,"source=/a,b""c","destination=/w/b""".' "$(sure '/a,b"c' '/w/b"' '')"
same "a folder whose name ends in a blank gets /. behind it, which docker takes off" \
  "type=bind,\"source=$TMP/b/sp /.\",\"destination=/w/sp /.\",readonly." "$(sure "$TMP/b/sp " '/w/sp ' ro)"
same "  … and only where the name ends so" "type=bind,\"source=$TMP/b/sp /.\",\"destination=/w/vault\"." "$(sure "$TMP/b/sp " /w/vault '')"
same "  … in a no-break space"    "type=bind,\"source=$TMP/b/nb"$'\xc2\xa0'"/.\",\"destination=/w/x\"." "$(sure "$TMP/b/nb"$'\xc2\xa0' /w/x '')"
same "  … in a line end"          "type=bind,\"source=$TMP/b/nl"$'\n'"/.\",\"destination=/w/x\"."      "$(sure "$TMP/b/nl"$'\n' /w/x '')"
same "  … a file never"           "type=bind,\"source=$TMP/b/f \",\"destination=/w/f \"."              "$(sure "$TMP/b/f " '/w/f ' '')"
same "a CR before an LF is there twice, of which docker drops one" \
  "type=bind,\"source=$TMP/b/c"$'\r\r\n'"r\",\"destination=/w/c"$'\r\r\n'"r\"." "$(sure "$TMP/b/c"$'\r\n'r "/w/c"$'\r\n'r '')"

# How the launcher keeps one until then (_bind_mount_arg): a name with a `:` in it, which -v would
# take for the end of the name, already as a --mount, whichever of the two names has it.
kept() { bash -c 'set -euo pipefail; source "$1"; _bind_mount_arg f v "$2" "$3" "$4"; printf "%s %s." "$f" "$v"' _ "$fns" "$@"; }
same "kept: a name with a : and no mode" '--mount type=bind,"source=/a:b","destination=/w/b".'           "$(kept /a:b /w/b '')"
same "  … read-only"                     '--mount type=bind,"source=/a:b","destination=/w/b",readonly.'  "$(kept /a:b /w/b ro)"
same "  … writable"                      '--mount type=bind,"source=/a:b","destination=/w/b".'           "$(kept /a:b /w/b rw)"
same "  … where the container has it"    '--mount type=bind,"source=/a","destination=/w/a:b",readonly.'  "$(kept /a /w/a:b ro)"
same "kept: any other, as a -v"          '-v /a/b:/w/b.|-v /a/b:/w/b:ro.|-v /a/b:/w/b:rw.' "$(kept /a/b /w/b '')|$(kept /a/b /w/b ro)|$(kept /a/b /w/b rw)"

# ── docker_bind: a file whose name ends in a blank ───────────────────────────
# A folder of such a name goes with /. behind it; a file cannot, and docker's own words would not say which.
for f in _utf8_valid _mount_representable docker_bind; do
  awk -v f="$f() {" 'index($0, f) == 1 {p = 1} p {print} p && /^}/ {exit}' "$ENGINE/sandbox-common.sh"
done >> "$fns"
: > "$TMP/b/plain"
bind() { bash -c 'set -uo pipefail; source "$1"; a=(); docker_bind a "$2" "$3" ro "Your file" 2>"$4"; printf "%s %s" "$?" "${a[*]}"' _ "$fns" "$1" "$2" "$TMP/err.bind"; }
same "a file goes as a --mount too" "0 --mount type=bind,\"source=$TMP/b/plain\",\"destination=/w/plain\",readonly" "$(bind "$TMP/b/plain" /w/plain)"
same "  … one whose name ends in a blank is refused" "1 " "$(bind "$TMP/b/f " /w/f)"
grep -qF 'ERROR: Your file' "$TMP/err.bind" && grep -qF 'docker takes no file whose name' "$TMP/err.bind" && pass "  … in the launcher's own words" || fail "words for a file with a blank ($(tr '\n' ' ' < "$TMP/err.bind"))"
same "  … and so is one whose place in the container would have such a name" "1 " "$(bind "$TMP/b/plain" '/w/plain ')"
same "  … but not a folder" "0 --mount type=bind,\"source=$TMP/b/sp /.\",\"destination=/w/sp /.\",readonly" "$(bind "$TMP/b/sp " '/w/sp ')"

# ── The launch's flags ───────────────────────────────────────────────────────
all() { bash -c 'set -euo pipefail; source "$1"; shift; one=(--label x "$@"); two=(-v /a/b:/w/b:ro); none=()
  _binds_sure one none two; printf "%s\n" ${one[@]+"${one[@]}"} "#${#none[@]}" ${two[@]+"${two[@]}"}' _ "$fns" "$@" 2>&1 | tr '\n' ' '; }
B='type=bind,"source=/a/c","destination=/w/c"' T='#0 --mount type=bind,"source=/a/b","destination=/w/b",readonly '
same "a folder goes as a --mount, what is no bind as it was"  "--label x --mount $B $T"                      "$(all -v /a/c:/w/c)"
same "a volume stays a -v"                    "--label x -v vol:/w/c -v vol:/w/d:ro $T"                       "$(all -v vol:/w/c -v vol:/w/d:ro)"
same "a --mount stays as it is"               "--label x --mount type=bind,\"source=/a:c\",\"destination=/w/c\" $T" "$(all --mount 'type=bind,"source=/a:c","destination=/w/c"')"
same "the same bind twice is handed over once" "--label x --mount $B,readonly #0 --mount type=bind,\"source=/a/b\",\"destination=/w/b\",readonly " "$(all -v /a/c:/w/c:ro -v /a/c:/w/c:ro)"
same "  … also where another part of the launch has it" "--label x --mount type=bind,\"source=/a/b\",\"destination=/w/b\",readonly #0 " "$(all -v /a/b:/w/b:ro)"
same "what --mount has by another name goes by that" "--label x --mount $B,readonly,consistency=cached --mount type=bind,\"source=/a/d\",\"destination=/w/d\",bind-propagation=rslave $T" \
  "$(all -v /a/c:/w/c:ro,cached -v /a/d:/w/d:rslave)"
for o in ro,rw rw,ro cached,delegated ro,rshared,rslave; do
  same "two options of one kind ($o) leave it a -v, which docker refuses" "--label x -v /a/c:/w/c:$o $T" "$(all -v "/a/c:/w/c:$o")"
done
same "what it does not have (:z) leaves it a -v" "--label x -v /a/c:/w/c:ro,z -v /a/d:/w/d:Z $T"              "$(all -v /a/c:/w/c:ro,z -v /a/d:/w/d:Z)"

# ── A whole launch ───────────────────────────────────────────────────────────
# A docker that does with the sources what docker does: it makes a folder for a -v whose source is
# missing, and refuses a --mount of one. FAKE_BEFORE is what somebody does right before it looks.
# FAKE_DESKTOP: it makes that one too, as Docker Desktop does in WSL.
cat > "$TMP/bin/docker" <<DOCKER
#!/usr/bin/env bash
[[ "\$1" == volume ]] && exec bash "$ROOT/tests/lib-fake-docker-volume.sh" "$TMP/volumes" "\$@"
[[ "\$1" == run ]] || exit 0
printf '%s\n' "\$@" > "$CAPTURE"
[[ -z "\${FAKE_BEFORE:-}" ]] || bash -c "\$FAKE_BEFORE"
prev=""
for a; do
  case "\$prev" in
    --mount) s="\${a#*source=}"; s="\${s%%\\"*}"
             [[ -e "\$s" || -z "\${FAKE_DESKTOP:-}" ]] || mkdir -p "\$s"
             [[ -e "\$s" ]] || { echo "docker: Error response from daemon: invalid mount config for type \"bind\": bind source path does not exist: \$s" >&2; exit 125; } ;;
    -v) s="\${a%%:*}"; [[ "\$s" != /* || -e "\$s" ]] || mkdir -p "\$s" ;;
  esac
  prev="\$a"
done
echo "the agent ran" >> "$TMP/ran"
exit 0
DOCKER
mkdir -p "$TMP/vault/.obsidian" "$TMP/area" "$TMP/specs" "$TMP/docs" "$TMP/arch" "$TMP/lib" "$TMP/other" "$HOME/.ai-containers" \
  && printf 'lib|path|%s|2026-01-01|2026-01-01|bind\n' "$TMP/lib" > "$HOME/.ai-containers/repos.conf" || { printf 'SCAFFOLD-FAILED: folders\n'; exit 1; }
"${G[@]}" init -q "$TMP/area/app" && "${G[@]}" init -q "$TMP/other/repo" && "${G[@]}" -C "$TMP/other/repo" commit -q --allow-empty -m theirs \
  && other="$(cd "$TMP/other/repo/.git" && ls -A | tr '\n' ' ')" || { printf 'SCAFFOLD-FAILED: repositories\n'; exit 1; }
EXTRA_MOUNTS="$TMP/area" VAULT_PATH="$TMP/vault" SPECS_PATH="$TMP/specs" DOCS_PATH="$TMP/docs" ARCHITECTURE_REPO_PATH="$TMP/arch:rw" REPOS="lib" launch "$PROJ"
by_v="$(awk 'p == "-v" && /^\// {print} {p = $0}' "$CAPTURE" 2>/dev/null)"
n="$(awk 'p == "--mount" && /^type=bind,/ {n++} {p = $0} END {print n + 0}' "$CAPTURE" 2>/dev/null)"
[[ "$LAUNCH_RC" == 0 && -z "$by_v" && "$n" -gt 12 ]] && grep -qxF "type=bind,\"source=$TMP/area/app/.git/commondir\",\"destination=/workspace/area/app/.git/commondir\",readonly" "$CAPTURE" \
  && grep -qx 'type=bind,"source=.*","destination=/run/ai-launcher",readonly' "$CAPTURE" \
  && [[ "$(grep -cE '","destination=/workspace/(area|vault|specs|docs|architecture|lib|proj|\.agent-blocked)"' "$CAPTURE")" == 8 ]] \
  && pass "a launch hands docker no folder or file of the computer by -v" \
  || fail "a launch (rc=$LAUNCH_RC; $n by --mount; by -v: $(tr '\n' ' ' <<< "$by_v"); $(grep -F ERROR "$ERR" | head -2 | tr '\n' ' '))"

rm -f "$TMP/ran"
EXTRA_MOUNTS="$TMP/area" FAKE_BEFORE="mv '$TMP/area/app' '$TMP/area/away' && ln -s '$TMP/other/repo' '$TMP/area/app'" launch "$PROJ"
now="$(cd "$TMP/other/repo/.git" && ls -A | tr '\n' ' ')"
[[ "$LAUNCH_RC" != 0 && "$now" == "$other" && ! -e "$TMP/ran" ]] && "${G[@]}" -C "$TMP/other/repo" log -1 >/dev/null 2>&1 \
  && pass "a link to another repository, put in a repository's place before docker looks, has nothing made in that one" \
  || fail "a link before docker looks (rc=$LAUNCH_RC; the other's .git: $now; git there: $("${G[@]}" -C "$TMP/other/repo" log -1 --format=%s 2>&1 | head -1))"

# ── A docker that makes what is missing by --mount too ───────────────────────
# Docker Desktop in WSL does (measured, 29.10.2): the launcher cannot keep it from that, so it says what
# was made, where that really is, and how to be rid of it.
again() { rm -f "$TMP/area/app"; mv "$TMP/area/away" "$TMP/area/app"; }
swap="mv '$TMP/area/app' '$TMP/area/away' && ln -s '$TMP/other/repo' '$TMP/area/app'"
words="is most likely docker's"
again; EXTRA_MOUNTS="$TMP/area" FAKE_DESKTOP=1 launch "$PROJ"
[[ "$LAUNCH_RC" == 0 ]] && ! grep -qF "$words" "$ERR" && pass "a session after which each file is a file has no word of it" \
  || fail "a session with nothing made (rc=$LAUNCH_RC): $(grep -F "$words" "$ERR" | head -2)"
EXTRA_MOUNTS="$TMP/area" FAKE_DESKTOP=1 FAKE_BEFORE="$swap" launch "$PROJ"
r="$(cd "$TMP/other/repo/.git" && pwd -P)"
# What the launch handed over of that repository and is not in the other one: on Linux FETCH_HEAD is among
# it, which the launcher binds where a disk tells letters apart.
handed="$(sed -n "s|^type=bind,\"source=$TMP/area/app/\.git/\([A-Za-z_.]*\)\",.*|\1|p" "$CAPTURE" | LC_ALL=C sort -u | while IFS= read -r f; do [[ " $other" == *" $f "* ]] || printf '%s ' "$f"; done)"
[[ "$handed" == *"commondir "*"config.worktree "* ]] || { printf 'SCAFFOLD-FAILED: nothing was handed over that is missing: %s\n' "$handed"; exit 1; }
# It makes that one only where the agent has the number of whoever launches: as root it has another.
three="FETCH_HEAD commondir config.worktree "; [[ "${SANDBOX_UID:-$EUID}" == "$EUID" ]] || three="commondir config.worktree "
[[ "$(uname -s)" != Linux || "$handed" == "$three" ]] && pass "on Linux it is these: $three" || fail "on Linux it is $three: $handed"
said="$(sed -n "s|^         $r/\([A-Za-z_.]*\)\$|\1|p" "$ERR" | LC_ALL=C sort | tr '\n' ' ')"
[[ "$(grep -cF "$words" "$ERR")" == 1 && "$said" == "$handed" ]] && ! grep -qE 'no file any more|says where git finds' "$ERR" \
  && pass "folders that docker made in another repository are named after the session, in one word, by where they are" \
  || fail "folders that docker made (handed over: $handed; said: $said): $(grep -A9 -F "$words" "$ERR"; grep -E 'no file any more|says where git finds' "$ERR")"
cmd="$(sed -n 's/^ *\(rmdir .*\)$/\1/p' "$ERR" | head -1)"
[[ -n "$(grep 'WARNING: once' "$ERR")" && "$(grep -n 'WARNING: once' "$ERR" | cut -d: -f1)" -lt "$(grep -n '^ *rmdir ' "$ERR" | cut -d: -f1)" ]] && pass "  … and what git reads then is said before the command, not after it" || fail "  … the order: $(grep -nE 'WARNING: once|rmdir' "$ERR")"
( cd / && bash -c "$cmd" ); [[ -n "$cmd" && "$(cd "$r" && ls -A | tr '\n' ' ')" == "$other" ]] && "${G[@]}" -C "$TMP/other/repo" log -1 >/dev/null 2>&1 \
  && pass "  … and the command that it gives puts that right, while the link still stands" || fail "  … the command [$cmd]: $(cd "$r" && ls -A | tr '\n' ' ')"
again
# The next launch with that repository is refused, and says the same.
for f in commondir config.worktree; do
  rm -rf "${r:?}/commondir" "${r:?}/config.worktree"; mkdir "$r/$f"
  EXTRA_MOUNTS="$TMP/other" launch "$PROJ"; cmd="$(sed -n 's/^ *\(rmdir .*\)$/\1/p' "$ERR" | head -1)"
  [[ "$LAUNCH_RC" != 0 ]] && grep -qF "ERROR: $r/$f is not a regular file" "$ERR" && grep -qF "$words" "$ERR" && ! grep -qE '(^|[ (])rm ' "$ERR" \
    && pass "an empty folder $f refuses the launch, and it is said how it came there" || fail "an empty folder $f (rc=$LAUNCH_RC): $(head -8 "$ERR")"
  ( cd / && bash -c "$cmd" ); EXTRA_MOUNTS="$TMP/other" launch "$PROJ"; [[ "$LAUNCH_RC" == 0 ]] && pass "  … and after the command the launch starts" || fail "  … after [$cmd]: $(head -4 "$ERR")"
  rm -rf "${r:?}/$f"; mkdir "$r/$f"; : > "$r/$f/x"
  EXTRA_MOUNTS="$TMP/other" launch "$PROJ"
  [[ "$LAUNCH_RC" != 0 ]] && ! grep -qF "$words" "$ERR" && pass "  … one with something in it is not docker's" || fail "  … one with something in it (rc=$LAUNCH_RC): $(head -8 "$ERR")"
  rm -rf "${r:?}/$f"
done

# In a linked worktree's directory git has ../.. in commondir, and without one it reads the config
# beside it, which an agent can have written. So there it is not told to remove it only.
"${G[@]}" -C "$TMP/other/repo" worktree add -q "$TMP/other/wt" >/dev/null 2>&1 && [[ -f "$r/worktrees/wt/commondir" ]] || { printf 'SCAFFOLD-FAILED: a worktree\n'; exit 1; }
rm "$r/worktrees/wt/commondir"; mkdir "$r/worktrees/wt/commondir"
EXTRA_MOUNTS="$TMP/other" launch "$PROJ"
[[ "$LAUNCH_RC" != 0 ]] && grep -qF "ERROR: $r/worktrees/wt/commondir is not a regular file" "$ERR" && ! grep -qF "$words" "$ERR" && ! grep -qF rmdir "$ERR" && grep -qF "printf '../..\\n' > commondir" "$ERR" \
  && pass "an empty folder commondir of a linked worktree: git's own text goes back there" || fail "an empty folder commondir of a linked worktree (rc=$LAUNCH_RC): $(head -12 "$ERR")"
rmdir "$r/worktrees/wt/commondir"; printf '../..\n' > "$r/worktrees/wt/commondir"
EXTRA_MOUNTS="$TMP/other" FAKE_DESKTOP=1 FAKE_BEFORE="rm '$r/worktrees/wt/commondir'" launch "$PROJ"
grep -qxF "         $r/worktrees/wt/commondir" "$ERR" && ! grep -qE 'rmdir .*worktrees/wt/commondir' "$ERR" && grep -qF "printf '../..\\n' > commondir" "$ERR" \
  && pass "  … and so after a session that ends with one" || fail "  … after a session: $(grep -A12 '^WARNING: a folder' "$ERR")"

# A submodule can lie in a folder worktrees: its git directory is no linked worktree's, and ../.. in there
# would have git take the folder above for the repository.
rm -rf "${r:?}/worktrees/wt/commondir"; printf '../..\n' > "$r/worktrees/wt/commondir"
repo="$r/modules/worktrees/lib"; "${G[@]}" init -q "$TMP/other/lib" && mkdir -p "${repo%/*}" && mv "$TMP/other/lib/.git" "$repo" || { printf 'SCAFFOLD-FAILED: a submodule\n'; exit 1; }
mkdir "$repo/commondir"; EXTRA_MOUNTS="$TMP/other" launch "$PROJ"; cmd="$(sed -n 's/^ *\(rmdir .*\)$/\1/p' "$ERR" | head -1)"
[[ "$LAUNCH_RC" != 0 && "$cmd" == "rmdir $repo/commondir" ]] && ! grep -qF '../..' "$ERR" \
  && pass "an empty folder commondir of a submodule in a folder worktrees: only the rmdir" || fail "a submodule in a folder worktrees (rc=$LAUNCH_RC, [$cmd]): $(head -12 "$ERR")"
rmdir "$repo/commondir"; printf 'junk\n' > "$repo/commondir"; EXTRA_MOUNTS="$TMP/other" launch "$PROJ"
[[ "$LAUNCH_RC" != 0 ]] && grep -qF 'rm commondir' "$ERR" && ! grep -qF "printf '../.." "$ERR" \
  && pass "  … and one with other words in it is to be removed, not written anew" || fail "  … one with other words in it (rc=$LAUNCH_RC): $(head -12 "$ERR")"
rm -rf "${r:?}/modules" "$TMP/other/lib"
# Whose folder it is: root's is docker's for sure, anybody else's is not. For root itself no folder is,
# since its own have the same number.
for f in _made_words _q _term; do awk -v f="$f() {" 'index($0, f) == 1 {p = 1} p {print} p && /^}/ {exit}' "$ENGINE/sandbox.sh"; done > "$TMP/fns.made"
grep -q '^_ac_term() {' "$ENGINE/sandbox-common.sh" && awk 'index($0, "_ac_term() {") == 1 {p = 1} p {print} p && /^}/ {exit}' "$ENGINE/sandbox-common.sh" >> "$TMP/fns.made"
mkdir -p "$TMP/by" "$TMP/made"
sure="Docker made that, as root"; (( EUID != 0 )) || sure="$words"
for f in "0:$sure" "33:$words"; do
  printf '#!/bin/sh\nfor a; do last="$a"; done; [ "$last" != %s ] || echo "$1"\n' "${f%%:*}" > "$TMP/by/find"; chmod +x "$TMP/by/find"
  o="$(PATH="$TMP/by:$PATH" bash -c 'source "$1"; _made_words "$2"' _ "$TMP/fns.made" "$TMP/made" 2>&1)"
  [[ "$o" == *"${f#*:}"* ]] && pass "a folder of the user with number ${f%%:*}: ${f#*:}" || fail "a folder of the user with number ${f%%:*}: $o"
done

# ── What a later change could undo unseen ────────────────────────────────────
# The other tests read both forms as one, and a write by path does the same as one in the folder as long as
# nobody is in the way. So by the text: each list of docker's flags is named to _binds_sure, …
run="$(awk '/^  docker run -it/ {p = 1} p {print} p && !/\\$/ {exit}' "$ENGINE/sandbox.sh")"
call="$(awk '/^  _binds_sure / {p = 1} p {print} p && !/\\$/ {exit}' "$ENGINE/sandbox.sh")"
missing=""; n=0
for f in $(LC_ALL=C grep -oE '\$\{[a-z_]*(mount|launcher)[a-z_]*_flags\[@\]' <<< "$run" | sed 's/^..//; s/\[@\]$//' | sort -u); do
  n=$((n + 1)); grep -qw -- "$f" <<< "$call" || missing+=" $f"
done
[[ "$n" -ge 10 && -z "$missing" ]] && pass "each of the $n lists of mounts that docker run gets goes through _binds_sure" \
  || fail "lists of mounts that go to docker as they are:$missing (of $n)"
# … none of the scripts hands docker a host path by a -v written out, …
raw="$(LC_ALL=C grep -nE -- "(^|[ (])-v +[\"']?(/|~|\\\$\{?(HOME|PWD|script_dir|dir|src|real|root|legacy|old|launch_dir)\b)" "$ENGINE"/*.sh | grep -vE '^[^:]*:[0-9]+: *(#|printf)|command -v|"\$(old|new)":/' || true)"
[[ -z "$raw" ]] && pass "no script hands docker a folder of the host by a -v written out" || fail "a -v with a host path: $raw"
# … and the launcher makes nothing in a git directory, the vault, a copy or the launch directory by its path.
bypath="$(LC_ALL=C grep -nE '(mkdir|touch|(^|[^0-9&>])>{1,2}\|?) *(-p +|-- +)*"\$\{?(g|ov|cur|launch_dir)\b' "$ENGINE/sandbox.sh" | grep -vE '^[0-9]+: *#|printf .*(mkdir|>).*>&2$' || true)"
[[ -z "$bypath" ]] && pass "the launcher makes nothing by path where a container can put a link in the way" || fail "made by path: $bypath"

printf '\n%d failure(s)\n' "$fails"
exit "$fails"
