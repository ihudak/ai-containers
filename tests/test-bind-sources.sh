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
awk -v f='_bind_sure() {' 'index($0, f) == 1 {p = 1} p {print} p && /^}/ {exit}' "$ENGINE/sandbox-common.sh" > "$fns"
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
same "what it does not have (:z) leaves it a -v" "--label x -v /a/c:/w/c:ro,z -v /a/d:/w/d:Z $T"              "$(all -v /a/c:/w/c:ro,z -v /a/d:/w/d:Z)"

# ── A whole launch ───────────────────────────────────────────────────────────
# A docker that does with the sources what docker does: it makes a folder for a -v whose source is
# missing, and refuses a --mount of one. FAKE_BEFORE is what somebody does right before it looks.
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
             [[ -e "\$s" ]] || { echo "docker: Error response from daemon: invalid mount config for type \"bind\": bind source path does not exist: \$s" >&2; exit 125; } ;;
    -v) s="\${a%%:*}"; [[ "\$s" != /* || -e "\$s" ]] || mkdir -p "\$s" ;;
  esac
  prev="\$a"
done
echo "the agent ran" >> "$TMP/ran"
exit 0
DOCKER
mkdir -p "$TMP/vault/.obsidian" "$TMP/area" "$TMP/specs" "$TMP/docs" "$TMP/other" || { printf 'SCAFFOLD-FAILED: folders\n'; exit 1; }
"${G[@]}" init -q "$TMP/area/app" && "${G[@]}" init -q "$TMP/other/repo" && "${G[@]}" -C "$TMP/other/repo" commit -q --allow-empty -m theirs \
  && other="$(cd "$TMP/other/repo/.git" && ls -A | tr '\n' ' ')" || { printf 'SCAFFOLD-FAILED: repositories\n'; exit 1; }
EXTRA_MOUNTS="$TMP/area" VAULT_PATH="$TMP/vault" SPECS_PATH="$TMP/specs" DOCS_PATH="$TMP/docs" launch "$PROJ"
by_v="$(awk 'p == "-v" && /^\// {print} {p = $0}' "$CAPTURE" 2>/dev/null)"
n="$(awk 'p == "--mount" && /^type=bind,/ {n++} {p = $0} END {print n + 0}' "$CAPTURE" 2>/dev/null)"
[[ "$LAUNCH_RC" == 0 && -z "$by_v" && "$n" -gt 12 ]] && grep -qxF "type=bind,\"source=$TMP/area/app/.git/commondir\",\"destination=/workspace/area/app/.git/commondir\",readonly" "$CAPTURE" \
  && grep -qx 'type=bind,"source=.*","destination=/run/ai-launcher",readonly' "$CAPTURE" \
  && pass "a launch hands docker no folder or file of the computer by -v" \
  || fail "a launch (rc=$LAUNCH_RC; $n by --mount; by -v: $(tr '\n' ' ' <<< "$by_v"); $(grep -F ERROR "$ERR" | head -2 | tr '\n' ' '))"

rm -f "$TMP/ran"
EXTRA_MOUNTS="$TMP/area" FAKE_BEFORE="mv '$TMP/area/app' '$TMP/area/away' && ln -s '$TMP/other/repo' '$TMP/area/app'" launch "$PROJ"
now="$(cd "$TMP/other/repo/.git" && ls -A | tr '\n' ' ')"
[[ "$LAUNCH_RC" != 0 && "$now" == "$other" && ! -e "$TMP/ran" ]] && "${G[@]}" -C "$TMP/other/repo" log -1 >/dev/null 2>&1 \
  && pass "a link to another repository, put in a repository's place before docker looks, has nothing made in that one" \
  || fail "a link before docker looks (rc=$LAUNCH_RC; the other's .git: $now; git there: $("${G[@]}" -C "$TMP/other/repo" log -1 --format=%s 2>&1 | head -1))"

printf '\n%d failure(s)\n' "$fails"
exit "$fails"
