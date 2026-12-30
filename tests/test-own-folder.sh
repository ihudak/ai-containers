#!/usr/bin/env bash
# tests/test-own-folder.sh — a run stays with the folder that it started from.
#
# sandbox.sh and build.sh load more of their own scripts, and read what the project says,
# well after their start. By the path that could be another folder's by then, where a
# container can write above it, and its scripts would run on this computer. So the folder is
# entered, and has to be the one of the start (sandbox-common.sh: `_ac_in_dir()`).
#
# No docker: a fake one writes down what it was called with.
set -uo pipefail

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
ENGINE_DIR="$REPO_DIR"; [[ -f "$REPO_DIR/base/entrypoint.sh" ]] && ENGINE_DIR="$REPO_DIR/base"

fails=0
pass() { printf 'PASS: %s\n' "$1"; }
fail() { printf 'FAIL: %s\n' "$1"; fails=$((fails + 1)); }
is() { if [[ "$2" == "$3" ]]; then pass "$1"; else fail "$1: expected [$2], got [$3]"; fi; }

TMP="$(mktemp -d)" && TMP="$(cd -P -- "$TMP" && pwd -P)" || { printf 'SCAFFOLD-FAILED: mktemp -d\n'; exit 1; }
trap 'chmod -R u+rwX "$TMP" 2>/dev/null; rm -rf "$TMP"' EXIT
export HOME="$TMP/home" AI_CONTAINER_GROUP_INIT=clean; mkdir -p "$HOME" "$TMP/bin"
unset GITHUB_TOKEN GITHUB_PERSONAL_ACCESS_TOKEN IMAGE_NAME SANDBOX_CONF NO_CACHE AI_CONTAINER_GROUP SANDBOX_COPIES SANDBOX_MODE SANDBOX_WORKDIR \
  VAULT_PATH SPECS_PATH DOCS_PATH ARCHITECTURE_REPO_PATH REPOS EXTRA_MOUNTS TOOLS_D_DIR
# shellcheck source=lib-build-guard.sh
source "$REPO_DIR/tests/lib-build-guard.sh"
build_guard_check "$ENGINE_DIR" || { printf '\n%d failure(s)\n' "$fails"; exit 1; }

export CALLS="$TMP/calls" RAN="$TMP/ran"
cat > "$TMP/bin/docker" <<FAKE
#!/usr/bin/env bash
printf '%s\n' "\$1" >> "\$CALLS"
case "\$1" in
  volume) [[ "\$*" == *-vartmp-* || "\$*" == *-cache-* ]] && exec bash "$REPO_DIR/tests/lib-fake-docker-volume.sh" "$TMP/volumes" "\$@"; exit 0 ;;
  # An image with labels, of other files and settings: so each launch works out both digests.
  ps) [[ -z "\${SWAP:-}" || -e "$TMP/was" ]] || { mv "$TMP/p/.ai-containers" "$TMP/was" && mv "$TMP/other" "$TMP/p/.ai-containers"; }; exit 0 ;;
  image) [[ "\$*" != *payload-digest* ]] || printf '%064d %064d\n' 0 0; exit 0 ;;
esac
exit 0
FAKE
chmod +x "$TMP/bin/docker"

# One engine, and another folder whose scripts only say that they ran. host_checkout_preflight, which both
# scripts call right after their start, puts that one in the place of the first.
P="$TMP/p" E="$TMP/p/.ai-containers"
engine() {
  rm -rf "$P" "$TMP/other" "$TMP/was"; mkdir -p "$E" "$TMP/other"
  ( cd "$ENGINE_DIR" && cp -Rp ./*.sh Dockerfile Dockerfile.seed .dockerignore sandbox.conf ./*.d "$E/" ) || { printf 'SCAFFOLD-FAILED: cp\n'; exit 1; }
  printf 'IMAGE_NAME=own-folder-test\n' > "$E/sandbox.env"
  cp -R "$E/." "$TMP/other/"
  local f; for f in "$TMP/other"/*.sh; do printf 'printf "%%s\\n" "%s" >> "$RAN"\nreturn 0 2>/dev/null\nexit 0\n' "${f##*/}" > "$f"; done
  if [[ -n "${1:-}" ]]; then printf 'host_checkout_preflight() { mv "%s" "%s" && mv "%s" "%s"; }\n' "$E" "$TMP/was" "$TMP/other" "$E" >> "$E/host-preflight.sh"; fi
}
# called <script> [<variable>=<value>]…: RC, OUT; what docker was called with in $CALLS, what ran of the other in $RAN.
called() {
  local what=("./$1"); shift; : > "$CALLS"; : > "$RAN"
  [[ "${what[0]}" == ./build.sh ]] || what+=(open)
  OUT="$(cd "$E" && env "$@" PATH="$TMP/bin:$PATH" "$BASH" "${what[@]}" 2>&1 </dev/null)"; RC=$?
}

engine; called sandbox.sh
[[ "$RC" == 0 ]] && grep -qx run "$CALLS" && pass "the premise: a launch gets to docker run" || fail "the premise: a launch gets to docker run: $RC $OUT"
[[ "$OUT" == *"was NOT built from the files and the build-time settings"* ]] && pass "and compares both digests on the way" || fail "and compares both digests on the way: $OUT"
# The numbers of a folder come from stat. Without any, only what copies need is refused.
mkdir "$TMP/no-stat"; printf '#!/bin/sh\nexit 1\n' > "$TMP/no-stat/stat"; chmod +x "$TMP/no-stat/stat"
out="$(PATH="$TMP/no-stat:$PATH" "$BASH" -c 'source "$1/sandbox-common.sh"; printf "[%s] " "$_ac_script_dir_id"; ai_containers_config_digest "$1" >/dev/null; echo "$?"' _ "$E" 2>&1)"
is "where the system says of no folder which one it is: worked out all the same" "[] 0" "$out"
out="$("$BASH" -c 'source "$1/sandbox-common.sh"; _ac_script_dir_id=""; ai_containers_config_digest "$1"; echo "$?"' _ "$E" 2>&1)"
is "but not where only this one was away at the start" "ERROR: $E is another folder than at the start. See what stands there. 2" "$(tr '\n' ' ' <<< "$out" | sed 's/ $//')"

engine swap; called sandbox.sh
[[ "$RC" != 0 && "$OUT" == *"ERROR: $E is another folder than at the start"* ]] && pass "another folder there by then: the launch ends, and says it" || fail "another folder there by then: the launch ends, and says it: $RC $OUT"
is "  … with no script of that one run" "" "$(cat "$RAN")"
grep -qx run "$CALLS" && fail "  … and no container" || pass "  … and no container"
engine swap; called sandbox.sh SANDBOX_COPIES=on
[[ "$RC" != 0 && ! -s "$RAN" ]] && ! grep -qx run "$CALLS" && pass "the same with copies" || fail "the same with copies: $RC, ran: $(cat "$RAN"); $OUT"
# One that is there only while the launch works out what it mounts. What it goes by was read before that, in its
# own folder: a description in tools.d names folders of the home folder that a container gets, and sandbox.conf
# which of them count. Each of the two for itself, too.
mkdir -p "$HOME/.keys"; echo key > "$HOME/.keys/id"
for how in "both files of its own:evil=OFF::evil=ON:.keys" "a description of its own:evil=ON:.none:evil=ON:.keys" "a sandbox.conf of its own:evil=OFF:.keys:evil=ON:.keys"; do
  IFS=: read -r what conf1 dir1 conf2 dir2 <<< "$how"
  engine; rm -rf "$HOME/.ai-containers/default" "$TMP/there" "$TMP/back"
  printf '%s\n' "$conf1" >> "$E/sandbox.conf"; printf '%s\n' "$conf2" >> "$TMP/other/sandbox.conf"
  [[ -z "$dir1" ]] || printf 'config_dir=%s\n' "$dir1" > "$E/tools.d/evil.conf"; printf 'config_dir=%s\n' "$dir2" > "$TMP/other/tools.d/evil.conf"
  sed -i.bak -e "s|^  validate_sandbox_ids\$|&; mv '$E' '$TMP/was'; mv '$TMP/other' '$E'; : > '$TMP/there'|" \
    -e "s|^  ai_containers_provenance_warn |  mv '$E' '$TMP/other'; mv '$TMP/was' '$E'; : > '$TMP/back'; ls -d '$HOME'/.ai-containers/.verify-*-settings > '$TMP/held'; &|" "$E/sandbox.sh"
  called sandbox.sh
  [[ -e "$TMP/there" && -e "$TMP/back" && "$RC" == 0 ]] && grep -qx run "$CALLS" && pass "the premise: another folder with $what is there for a while, and the launch gets to docker run" || fail "the premise: another folder with $what is there for a while, and the launch gets to docker run: $RC $OUT"
  is "  … what its files name is not handed over" "" "$(cd "$HOME" && find .ai-containers -name id | head -1)"
done
[[ -s "$TMP/held" ]] && pass "what was read lies where no container gets to" || fail "what was read lies where no container gets to"
is "  … and nothing of it stays" "" "$(ls -d "$HOME"/.ai-containers/.verify-* 2>/dev/null)"
rm -rf "$HOME/.keys"
# What has changed since the last start, and which project this is, is asked of the own folder as well.
engine; echo 'IMAGE_NAME=of-another' > "$TMP/other/sandbox.env"
out="$("$BASH" -c 'source "$1/sandbox-common.sh"; a="$(settings_now "$1")"; was="$(_ac_dir_real "$1")"; mv "$1" "$2"; ln -s "$3" "$1"; settings_now "$1"; [[ "$a" == *END && "$(_ac_dir_real "$1")" == "$was" ]] && echo " the same place"; _ac_dir_real "$3"' _ "$E" "$TMP/was" "$TMP/other" 2>&1)"
is "another folder there: its settings are not noted, and the project stays the one that it was" "ERROR: $E is another folder than at the start. See what stands there. the same place $TMP/other" "$(tr '\n' ' ' <<< "$out" | sed 's/  */ /g; s/ $//')"
# As before: a sandbox.conf that is not there, or that cannot be read, is named by its own path.
engine; rm "$E/sandbox.conf"; called sandbox.sh
[[ "$RC" != 0 && "$OUT" == *"ERROR: sandbox.conf not found in $E"* ]] && pass "no sandbox.conf: said, with the place" || fail "no sandbox.conf: said, with the place: $RC $OUT"
if [[ "$(id -u)" == 0 ]]; then printf 'SKIP: a sandbox.conf that cannot be read (running as root)\n'
else
  engine; chmod 000 "$E/sandbox.conf"; called sandbox.sh
  [[ "$RC" != 0 && "$OUT" == *"ERROR: $E/sandbox.conf cannot be read"* ]] && ! grep -qx run "$CALLS" && pass "  … one that cannot be read the same" || fail "  … one that cannot be read the same: $RC $OUT"
fi
engine; mv "$HOME/.ai-containers" "$TMP/groups"; echo x > "$HOME/.ai-containers"; called sandbox.sh
[[ "$RC" != 0 && "$OUT" == *"nothing can be written to $HOME/.ai-containers"* ]] && ! grep -qx run "$CALLS" && pass "  … and with no place for them the launch ends, and says it" || fail "  … and with no place for them the launch ends, and says it: $RC $OUT"
rm "$HOME/.ai-containers"; mv "$TMP/groups" "$HOME/.ai-containers"
# A disk that is full: what is cut short is no description.
printf '#!/bin/sh\ncase "$*" in *acli.conf*) echo "cp: no space" >&2; exit 1 ;; esac\nexec "%s" "$@"\n' "$(type -P cp)" > "$TMP/bin/cp"; chmod +x "$TMP/bin/cp"
engine; called sandbox.sh; rm "$TMP/bin/cp"
[[ "$RC" != 0 && "$OUT" == *"ERROR: $E/tools.d/acli.conf cannot be copied to $HOME/.ai-containers"* ]] && ! grep -qx run "$CALLS" && pass "a description that cannot be taken along ends the launch, and is named" || fail "a description that cannot be taken along ends the launch, and is named: $RC $OUT"
# The files of one's own choice are read where they are.
engine; mkdir "$TMP/mine"; printf 'ruby=off\n' > "$TMP/mine/my.conf"; called sandbox.sh SANDBOX_CONF="$TMP/mine/my.conf"
[[ "$RC" != 0 && "$OUT" == *"ruby=off must be written in capitals"* ]] && pass "SANDBOX_CONF names another one: that is read" || fail "SANDBOX_CONF names another one: that is read: $RC $OUT"
# What goes into the container is read late, from container.env and container.local.env. A later look ends the
# launch as well, so what is asked is whether any of the other folder's two was read before.
engine; printf 'A=1\n' > "$E/container.env"; called sandbox.sh
[[ "$RC" == 0 && "$OUT" == *"Injecting project env-file: $E/container.env"* ]] && pass "the premise: container.env is read" || fail "the premise: container.env is read: $RC $OUT"
engine; for f in container.env container.local.env; do printf 'A=1\n' > "$TMP/other/$f"; done; called sandbox.sh SWAP=1
[[ -e "$TMP/was" && "$RC" != 0 && "$OUT" == *"ERROR: $E is another folder than at the start"* && "$OUT" != *Injecting* ]] && ! grep -qx run "$CALLS" \
  && pass "another folder there when these two are read: none of that one's is" || fail "another folder there when these two are read: $RC $OUT"

engine swap; called build.sh
[[ "$RC" != 0 && ! -s "$RAN" && "$OUT" == *"ERROR: $E is another folder than at the start"* ]] && ! grep -qx build "$CALLS" && pass "and a build" || fail "and a build: $RC, ran: $(cat "$RAN"); $OUT"
# In build_image() a later look ends the build as well, so the function that writes the allowlists is asked by itself.
engine
out="$("$BASH" -c 'source "$1/build.sh"; mv "$1" "$2" && mv "$3" "$1" || exit 9; rc=0; generate_allowlists || rc=$?; echo "$rc"' _ "$E" "$TMP/was" "$TMP/other" 2>&1)"
is "the allowlists are not written into another folder, and that is no success" \
  "ERROR: $E is another folder than at the start. See what stands there. 1 " "$(tr '\n' ' ' <<< "$out")$(cd "$E" && ls allowlist-*.txt 2>/dev/null)"

# What a launch puts aside of sandbox.conf and tools.d, asked of the function itself: a launch that goes on
# after it failed is ended by something later as well.
held() { ( cd "$P" && "$BASH" -c 'source "$1/sandbox-common.sh"; eval "$2"; [[ -z "$_ac_settings_dir" ]] || rm -rf "$_ac_settings_dir"' _ "$E" "$1" 2>&1 ); }
engine; mkdir -p "$P/mine.d"; cp "$E/tools.d/acli.conf" "$P/mine.d/"; cp "$E/sandbox.conf" "$P/mine.conf"
is "both of one's own choice: nothing is put aside, and that is no failure" "0 []" "$(SANDBOX_CONF="$P/mine.conf" TOOLS_D_DIR="$P/mine.d" held '_ac_settings_hold; echo "$? [$_ac_settings_dir]"')"
is "tools.d of one's own choice: only sandbox.conf is" "0 sandbox.conf" "$(TOOLS_D_DIR="$P/mine.d" held '_ac_settings_hold; echo "$? $(ls "$_ac_settings_dir")"')"
is "no room for the descriptions: a failure" 1 "$(held 'mkdir() { [[ "$*" != */tools.d ]] && command mkdir "$@"; }; _ac_settings_hold; echo "$?"')"
out="$(held 'mv "$1" "$1.was"; mkdir "$1"; _ac_settings_hold; echo "$?"')"
is "another folder there by then: a failure, and said" "ERROR: $E is another folder than at the start. See what stands there. 1" "$(tr '\n' ' ' <<< "$out" | sed 's/ $//')"
engine; mv "$HOME/.ai-containers" "$TMP/groups"; echo x > "$HOME/.ai-containers"
is "no place for them: a failure, and said" "ERROR: nothing can be written to $HOME/.ai-containers. 1 []" "$(held '_ac_settings_hold; echo "$? [$_ac_settings_dir]"' | tr '\n' ' ' | sed 's/ $//')"
rm "$HOME/.ai-containers"; mv "$TMP/groups" "$HOME/.ai-containers"
if [[ "$(id -u)" == 0 ]]; then printf 'SKIP: a sandbox.conf that cannot be read, by itself (running as root)\n'
else chmod 000 "$E/sandbox.conf"; is "a sandbox.conf that cannot be read: a failure" "1" "$(held '_ac_settings_hold; echo "$?"' | tail -1)"; chmod 644 "$E/sandbox.conf"; fi
# The digest of the settings is about the folder itself, whatever a launch has put aside of it; and a tools.d of
# one's own choice stays the one that counts.
engine; sed -i.bak 's/^dtctl=.*/dtctl=ON/' "$E/sandbox.conf"; mkdir -p "$P/mine.d"; sed 's/^allowlist_fragment=.*/allowlist_fragment=figma/' "$E/tools.d/dtctl.conf" > "$P/mine.d/dtctl.conf"
is "the digest goes by tools.d as it is by now, and not by what was put aside" "another one" \
  "$(held '_ac_settings_hold; a="$(ai_containers_config_digest "$1")"; cp mine.d/dtctl.conf "$1/tools.d/"; b="$(ai_containers_config_digest "$1")"; [[ "$a$b" =~ ^[0-9a-f]{128}$ && "$a" != "$b" ]] && echo "another one"')"
engine; sed -i.bak 's/^dtctl=.*/dtctl=ON/' "$E/sandbox.conf"
is "  … and by a tools.d of one's own choice, also then" "the same, and not the folder's" \
  "$(a="$(TOOLS_D_DIR="$P/mine.d" held 'ai_containers_config_digest "$1"')" b="$(TOOLS_D_DIR="$P/mine.d" held '_ac_settings_hold; ai_containers_config_digest "$1"')" c="$(held 'ai_containers_config_digest "$1"')"
     [[ "$a" =~ ^[0-9a-f]{64}$ && "$a" == "$b" && "$a" != "$c" ]] && echo "the same, and not the folder's" || echo "$a $b $c")"
# Without a build.sh there is no digest, and that is not said of any other folder. Of this one it is: another
# folder, an empty one here, has taken its place.
engine; is "the digest of this folder, with an empty one there by then: that is said, with a status of its own" \
  "ERROR: $E is another folder than at the start. See what stands there. 2" "$(held 'mv "$1" "$1.was"; mkdir "$1"; ai_containers_config_digest "$1"; echo "$?"' | tr '\n' ' ' | sed 's/ $//')"
# What a launch says of changed settings: nothing of another folder, and it never ends a launch.
engine; out="$(held 'settings_now "$1" > now; echo "$? $(tail -1 now)"; mv "$1" "$1.was"; mkdir "$1"; settings_now "$1" > now 2>/dev/null; echo "$? [$(cat now)]"')"
is "the settings of another folder: a failure, and none are given" "0 END 1 []" "$(tr '\n' ' ' <<< "$out" | sed 's/ $//')"
engine; is "a project that cannot be told by a number: nothing is said of its settings, and that is no failure" "0" "$(held 'ai_containers_project_id() { return 1; }; settings_changed_say "$1"; echo "$?"')"
# When a folder was made, to the nanosecond, as GNU's stat says it and as a Mac's; anything else is no answer.
born() { "$BASH" -c 'source "$1/sandbox-common.sh"; gnu="$2" bsd="$3"; stat() { case "$1 $2" in "-c %.9W") [[ -n "$gnu" ]] && printf "%s\n" "$gnu" ;; "-f %.9FB") [[ -n "$bsd" ]] && printf "%s\n" "$bsd" ;; *) return 1 ;; esac; }; _ac_born /x; echo " $?"' _ "$E" "$@"; }
is "when it was made: by GNU's stat" "1766000000.123456789 0" "$(born 1766000000.123456789 1.000000001)"
is "  … by a Mac's, which knows no -c" "1766000000.123456789 0" "$(born "" 1766000000.123456789)"
is "  … and no answer where neither says it, or not that exactly" " 1; 1; 1; 1;" "$(for how in '' - 0.000000000 1766000000; do born "$how" ""; done | tr '\n' ';')"

# The numbers of a folder, by its very path: none, and a failure, for one that cannot be entered, or that is named from here.
mkdir "$TMP/numbered"; got="$(cd "$TMP" && "$BASH" -c 'source "$1/sandbox-common.sh"; for f in "$2/numbered" "$2/no-such" numbered; do _ac_held_id "$f"; echo ": $?"; done' _ "$E" "$TMP")"
[[ "$got" =~ ^[0-9]+\ [0-9]+$'\n: 0\n: 1\n: 1'$ ]] && pass "a folder's numbers: none, and a failure, where it cannot be entered or has no whole path" || fail "a folder's numbers: none, and a failure, where it cannot be entered or has no whole path: $got"

# A script that a container gets is a copy that nobody writes to, and that is what was read.
mkdir "$P/taken"; is "a script taken for a container: read-only for all" "0 -r--r--r--" \
  "$(held '_ac_take "$1" "$_ac_script_dir_id" "$PWD/taken" repo-git-reset.sh; echo "$? $(ls -l taken/repo-git-reset.sh | cut -c1-10)"')"
is "  … and a copy that is not what was read, as on a full disk, is none" "$E/repo-git-reset.sh: nothing can be written to $P/taken2 1" \
  "$(mkdir "$P/taken2"; held 'cat() { echo other; }; _ac_take "$1" "$_ac_script_dir_id" "$PWD/taken2" repo-git-reset.sh; echo " $?"')"
is "  … nor one of a file with much behind a NUL, which can also be one that is being written" "$E/odd.sh: it has a NUL in it, or was changed meanwhile 1" \
  "$({ printf 'echo\0'; head -c 5000 /dev/zero | tr '\0' x; } > "$E/odd.sh"; held '_ac_take "$1" "$_ac_script_dir_id" "$PWD/taken2" odd.sh; echo " $?"'; rm "$E/odd.sh")"
# The label for the files alone: the folder is another one by then, and that has its own status.
is "an image's files against another folder: that is said, and is no answer" "ERROR: $E is another folder than at the start. See what stands there. 2" \
  "$(held 'docker() { printf "%064d <no value>\n" 0; }; mv "$1" "$1.was"; mkdir "$1"; ai_containers_provenance_warn img "$1"; echo "$?"' | tr '\n' ' ' | sed 's/ $//')"
engine

# The digests: from inside, as for this very folder, and by the path, as for any other one.
engine
cat > "$TMP/both" <<'BOTH'
source "$1/sandbox-common.sh"
for f in ai_containers_config_digest ai_containers_payload_digest; do
  a="$("$f" "$1")"; b="$("$f" "$1/.")"
  [[ "$a" =~ ^[0-9a-f]{64}$ && "$a" == "$b" ]] && printf 'same '|| printf '%s: %s, %s ' "$f" "$a" "$b"
done
BOTH
both() { "$BASH" "$TMP/both" "$E" 2>&1; }
is "both digests are the same from inside and by the path" "same same " "$(both)"
config() { "$BASH" -c 'source "$1/sandbox-common.sh"; ai_containers_config_digest "$1"' _ "$E"; }
one="$(config)"
sed -E 's/^(kubectl|dtctl)=.*/\1=ON/; s/^ruby=.*/ruby=3.4.5/' "$ENGINE_DIR/sandbox.conf" > "$E/sandbox.conf"; echo 'repo=x/y' >> "$E/tools.d/dtctl.conf"
is "also with other settings" "same same " "$(both)"
[[ "$(config)" != "$one" ]] && pass "which change it" || fail "which change it: $one"
is "from another folder than the project's, too" "$(config)" "$(cd / && config)"
# With another configuration, named by a path from where this is called: it is that one's, in a build's labels
# as in a launch's check.
cp "$ENGINE_DIR/sandbox.conf" "$P/mine.conf"; sed -i.bak 's/^php=.*/php=ON/' "$P/mine.conf"
two="$(cd "$P" && SANDBOX_CONF=mine.conf config)"
[[ "$two" =~ ^[0-9a-f]{64}$ && "$two" != "$(config)" ]] && pass "SANDBOX_CONF by a relative path is what the digest goes by" || fail "SANDBOX_CONF by a relative path is what the digest goes by: $two"
# In sandbox.local.env it has never said what is built; the digest went by it, and still does.
two="$(SANDBOX_CONF="$P/mine.conf" config)"; echo "SANDBOX_CONF=$P/mine.conf" > "$E/sandbox.local.env"
is "a SANDBOX_CONF of sandbox.local.env: the digest goes by it, and the build does not" "$two $E/sandbox.conf ./sandbox.conf" \
  "$("$BASH" -c 'source "$1/sandbox-common.sh"; ai_containers_config_digest "$1"; _ac_in_own; echo "$config_shown $config_file"' _ "$E" | tr '\n' ' ' | sed 's/ $//')"
rm "$E/sandbox.local.env"
is "  … also where the folder has been entered already" "$two" "$(cd "$P" && SANDBOX_CONF=mine.conf "$BASH" -c 'source "$1/sandbox-common.sh"; _ac_in_own; ai_containers_config_digest "$1"' _ "$E")"

printf '\n%d failure(s)\n' "$fails"
exit "$(( fails > 0 ))"
