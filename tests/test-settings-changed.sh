#!/usr/bin/env bash
# A launch says once when a setting that git can bring is another than at the last start:
# sandbox.env, sandbox.conf and one's own allowlists. A branch changes them with no word.
#
# What was so at the last start stands in ~/.ai-containers/.settings, and not in the project,
# where a branch could bring a record that agrees already.
# shellcheck disable=SC2034  # what check() gets is evaluated there
set -uo pipefail
unset VAULT_PATH SPECS_PATH DOCS_PATH ARCHITECTURE_REPO_PATH EXTRA_MOUNTS REPOS SANDBOX_ENV_FILE SANDBOX_WORKDIR
unset SANDBOX_MODE SANDBOX_COPIES IMAGE_NAME AI_CONTAINER_GROUP CONTAINER_MEMORY SANDBOX_CONF XDG_CONFIG_HOME
REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TESTS_HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
[[ -f "$REPO_DIR/sandbox.sh" ]] || REPO_DIR="$REPO_DIR/base"
# shellcheck source=tests/portability.sh
source "$TESTS_HERE/portability.sh"
fails=0
pass() { printf 'PASS: %s\n' "$1"; }
fail() { printf 'FAIL: %s\n' "$1"; fails=$((fails+1)); }
check() { if eval "$2"; then pass "$1"; else fail "$1${3:+ — $3}"; fi; }
TMP="$(mktemp -d)" && [[ -n "$TMP" ]] || { printf 'SCAFFOLD-FAILED: mktemp -d\n'; exit 1; }
TMP="$(cd "$TMP" && pwd -P)"
trap 'chmod -R u+rwx "${TMP:?}" 2>/dev/null; rm -rf "${TMP:?}"' EXIT

export HOME="$TMP/home"; mkdir -p "$HOME/.ai-containers/default" "$TMP/bin"
export AI_CONTAINER_GROUP_INIT=clean SANDBOX_USER=tester
cat > "$TMP/bin/docker" <<DOCKER
#!/usr/bin/env bash
[[ "\$1" == volume ]] && exec bash "$TESTS_HERE/lib-fake-docker-volume.sh" "$TMP/volumes" "\$@"
[[ "\$1" != run ]] || printf 'run\n' >> "$TMP/runs"
exit 0
DOCKER
chmod +x "$TMP/bin/docker"; export PATH="$TMP/bin:$PATH"
P="$TMP/shop"; DOT="$P/.ai-containers"; mkdir -p "$DOT"
# shellcheck source=shared-files.sh
source "$REPO_DIR/shared-files.sh"
for f in "${AI_CONTAINERS_SHARED_FILES[@]}" sandbox.conf; do cp -p "$REPO_DIR/$f" "$DOT/$f" || { printf 'SCAFFOLD-FAILED: %s\n' "$f"; exit 1; }; done
for d in allowlist-domains.d allowlist-proxy-domains.d allowlist-cidrs.d; do mkdir -p "$DOT/$d"; printf '# names\n' > "$DOT/$d/custom.txt"; done
env_is() { printf '%s\n' "$@" > "$DOT/sandbox.env"; }
# start [<VAR=value>…]: a launch. What it says of settings is in $said, its status in $rc
start() { ( cd "$DOT" && env "$@" bash ./sandbox.sh ) > "$TMP/out" 2>&1 < /dev/null; rc=$?; said="$(command grep -a '^SETTINGS:\|NOTE:.*settings' "$TMP/out")"; }
REC="$HOME/.ai-containers/.settings"
BASE=(IMAGE_NAME=shop SANDBOX_MODE=restricted CONTAINER_MEMORY=4g)

env_is "${BASE[@]}"; start
check "a first start says nothing, and notes the settings" '[[ "$rc" == 0 && -z "$said" && "$(ls "$REC" | wc -l | tr -d " ")" == 1 ]]' "rc=$rc $said $(tail -5 "$TMP/out")"
check "  … for this person alone" '[[ "$(p_stat_mode "$REC"/*)" == 600 && "$(p_stat_mode "$REC")" == 700 ]]' "$(ls -la "$REC")"
start; check "a second with the same says nothing" '[[ "$rc" == 0 && -z "$said" ]]' "$said"
env_is IMAGE_NAME=shop SANDBOX_MODE=open CONTAINER_MEMORY=4g; start
check "a mode that is another now is said, with what it was" '[[ "$rc" == 0 && "$said" == "SETTINGS: SANDBOX_MODE was restricted at your last start, and is open now (sandbox.env)" ]]' "$said"
start; check "  … once" '[[ -z "$said" ]]' "$said"
env_is SANDBOX_MODE=open CONTAINER_MEMORY=4g PREVIEW_PORTS=3000; start
check "one that is new, and one that is gone" \
  '[[ "$said" == "SETTINGS: IMAGE_NAME was shop at your last start, and is not set now (sandbox.env)"$'"'\\n'"'"SETTINGS: PREVIEW_PORTS was not set at your last start, and is 3000 now (sandbox.env)" ]]' "$said"

# ── What counts is what a launch takes ───────────────────────────────────────
env_is "${BASE[@]}"; start; printf 'SANDBOX_MODE=restricted\n' > "$DOT/sandbox.local.env"; env_is IMAGE_NAME=shop SANDBOX_MODE=open CONTAINER_MEMORY=4g; start
check "a setting that sandbox.local.env decides is no news" '[[ "$rc" == 0 && -z "$said" ]]' "$said"
rm -f "$DOT/sandbox.local.env"; env_is "${BASE[@]}"; start; env_is IMAGE_NAME=shop SANDBOX_MODE=open CONTAINER_MEMORY=4g; start SANDBOX_MODE=restricted
check "  … nor one that the shell decides" '[[ "$rc" == 0 && -z "$said" ]]' "$said"
start; check "  … and it is said at the first start where it counts" '[[ "$said" == *"SANDBOX_MODE was restricted"*"is open now"* ]]' "$said"
env_is "${BASE[@]}"; start; env_is "${BASE[@]}" EXTRA_MOUNTS=/etc "PREVIEW_PORTS=$(printf '3\033[31m')"; start
check "a line that the loader ignores is no setting" '[[ -z "$said" ]]' "$said"

# The file is read as the launch reads it: in the user's language too, where more than ASCII
# counts as a blank, and past a NUL.
utf8="$(locale -a 2>/dev/null | command grep -iE '^(C|en_US)\.utf-?8$' | head -1)"
env_is "${BASE[@]}"; start; printf 'IMAGE_NAME=shop\n\xe2\x80\x83SANDBOX_MODE=open\nCONTAINER_MEMORY=4g\n' > "$DOT/sandbox.env"
( cd "$DOT" && LC_ALL="${utf8:-C}" bash -c 'source ./sandbox-common.sh; printf "%s" "${SANDBOX_MODE:-unset}"' ) > "$TMP/mode" 2>/dev/null; start LC_ALL="${utf8:-C}"
if [[ "$(cat "$TMP/mode")" == open ]]; then check "a line behind a wide blank is seen, where the launch takes it" '[[ "$said" == *"SANDBOX_MODE was restricted"*"is open now"* ]]' "$said"
else printf 'SKIP: a line behind a wide blank (no language here in which it is one)\n'; fi
env_is "${BASE[@]}"; start; printf 'IMAGE_NAME=shop\nSANDBOX_\0MODE=open\nCONTAINER_MEMORY=4g\n' > "$DOT/sandbox.env"; start
check "  … and one with a NUL in its name" '[[ "$said" == *"SANDBOX_MODE was restricted"*"is open now"* ]]' "$said"
env_is "${BASE[@]}"; start

# ── sandbox.conf ─────────────────────────────────────────────────────────────
env_is "${BASE[@]}"; start; printf 'brand-new=OFF\nother-new=\n' >> "$DOT/sandbox.conf"; start
check "a component that a sync adds, switched off, is no news" '[[ -z "$said" ]]' "$said"
sed -i.bak 's/^brand-new=OFF/brand-new=ON/; s/^ruby=.*/ruby=3.4.5/' "$DOT/sandbox.conf"; rm -f "$DOT/sandbox.conf.bak"; start
check "one that is switched on is, and a version" '[[ "$said" == *"SETTINGS: brand-new was OFF at your last start, and is ON now (sandbox.conf)"* && "$said" == *"SETTINGS: ruby was "*" and is 3.4.5 now (sandbox.conf)"* && "$(wc -l <<<"$said" | tr -d " ")" == 2 ]]' "$said"

# ── One's own allowlists ─────────────────────────────────────────────────────
printf '# more\na.example\nb.example # why\n' >> "$DOT/allowlist-domains.d/custom.txt"; start
check "names that are new in an allowlist are said together" '[[ "$said" == "SETTINGS: 2 name(s) are new in allowlist-domains.d/custom.txt: a.example, b.example" ]]' "$said"
printf '# names\nb.example\n' > "$DOT/allowlist-domains.d/custom.txt"; start
check "  … and those that are gone" '[[ "$said" == "SETTINGS: 1 name(s) are gone from allowlist-domains.d/custom.txt: a.example" ]]' "$said"
for i in {10..40}; do printf 'n%s.example\n' "$i"; done >> "$DOT/allowlist-domains.d/custom.txt"; start
check "  … five, and then how many" '[[ "$said" == "SETTINGS: 31 name(s) are new in allowlist-domains.d/custom.txt: n10.example, n11.example, n12.example, n13.example, n14.example, …" ]]' "$said"

# ── What is printed ──────────────────────────────────────────────────────────
env_is "${BASE[@]}"; start; long="$(printf 'x%.0s' {1..5000})"; env_is "${BASE[@]}" "REPOS_PATH=/$long"; start
check "a long value is cut" '(( ${#said} < 300 )) && [[ "$said" == *"REPOS_PATH was not set"*"…"* ]]' "${#said}"
printf 'c\033[31m.example\n\xe2\x80\xaed.example\n' >> "$DOT/allowlist-domains.d/custom.txt"; printf 'evil\033[31m=ON\nother-two=\033[31mred\n' >> "$DOT/sandbox.conf"; start
raw() { LC_ALL=C command grep -aq $'\033\\|\xe2\x80\xae' <<<"$1"; }     # an escape sequence, or a letter that turns the text round
check "nothing reaches the terminal as it is" '[[ "$said" == *"are new in"*"c?[31m.example"* ]] && ! raw "$said"' "$(cat -v <<<"$said")"
cp "$REPO_DIR/sandbox.conf" "$DOT/sandbox.conf"; printf '# names\n' > "$DOT/allowlist-domains.d/custom.txt"; start
for i in {10..60}; do printf 'comp-%s=ON\n' "$i"; done >> "$DOT/sandbox.conf"; start
check "twenty components at most, and then how many" '[[ "$(wc -l <<<"$said" | tr -d " ")" == 21 && "$said" == *"SETTINGS: … and 31 more in sandbox.conf" ]]' "$(tail -2 <<<"$said")"
# A branch can fill the list, so nothing that opens the container stands behind it.
env_is "${BASE[@]}"; start
for i in {110..160}; do printf 'comp-%s=ON\n' "$i"; done >> "$DOT/sandbox.conf"; printf 'z.example\n' >> "$DOT/allowlist-domains.d/custom.txt"; env_is IMAGE_NAME=shop SANDBOX_MODE=discovery CONTAINER_MEMORY=4g; start
check "  … behind the mode and the names of the allowlists" '[[ "$(sed -n 1p <<<"$said")" == *"SANDBOX_MODE was restricted"* && "$(sed -n 2p <<<"$said")" == *"new in allowlist-domains.d/custom.txt: z.example" ]]' "$(head -3 <<<"$said")"

# ── The record ───────────────────────────────────────────────────────────────
cp "$REC"/* "$TMP/rec"; env_is IMAGE_NAME=shop SANDBOX_MODE=open CONTAINER_MEMORY=4g
( cd "$DOT" && bash ./sandbox.sh --version ) >/dev/null 2>&1; ( cd "$DOT" && bash ./sandbox.sh --help ) >/dev/null 2>&1
check "a question for the version or the help is no start" 'cmp -s "$TMP/rec" "$REC"/*'
mkdir -p "$TMP/other"; cp -R "$DOT" "$TMP/other/.ai-containers"; ( cd "$TMP/other/.ai-containers" && bash ./sandbox.sh ) > "$TMP/out" 2>&1 < /dev/null
check "each project has a record of its own" '[[ "$(ls "$REC" | wc -l | tr -d " ")" == 2 ]] && ! command grep -q "^SETTINGS:" "$TMP/out"' "$(command grep SETTINGS "$TMP/out" | head -3)"
start & start & wait
check "two starts at once leave a whole record" '[[ "$(cat "$REC"/* | command grep -c "^sandbox.env|SANDBOX_MODE|")" == 2 && -z "$(ls -A "$REC" | command grep -v "^[0-9a-f]*$")" ]]' "$(ls -A "$REC")"
rm -rf "${REC:?}"; ln -s "$TMP/other" "$REC"; start
check "a link in its place is not followed, and the launch goes on" '[[ "$rc" == 0 && "$said" == *NOTE:* && "$(ls -A "$TMP/other")" == .ai-containers ]]' "rc=$rc $said"
rm -f "$REC"; if [[ "$(id -u)" == 0 ]]; then printf 'SKIP: a record that cannot be written (running as root)\n'
else
  mkdir "$REC"; chmod 500 "$REC"; : > "$TMP/runs"; start; chmod 700 "$REC"
  check "  … and so where it cannot be written, with one note" '[[ "$rc" == 0 && -s "$TMP/runs" && "$(command grep -c NOTE: <<<"$said")" == 1 ]]' "rc=$rc $said"
fi
: > "$DOT/sandbox.env"; rm "$DOT/sandbox.env"; start SANDBOX_MODE=open
check "a setup with no sandbox.env starts as before" '[[ "$rc" == 0 ]]' "rc=$rc $(tail -3 "$TMP/out")"
# With nothing set anywhere the record is empty, and the second start read a name in it that
# was none, which ended the launch (integration cases 465 and 660 found it).
rm -rf "$DOT"/allowlist-*.d; printf '# nothing\n' > "$DOT/sandbox.conf"; : > "$TMP/runs"; start SANDBOX_MODE=open; one="$rc"; start SANDBOX_MODE=open
check "a setup that sets nothing at all starts, a second time too" '[[ "$one$rc" == 00 && -z "$said" && "$(wc -l < "$TMP/runs" | tr -d " ")" == 2 ]]' "$one $rc $(tail -3 "$TMP/out")"
env_is SANDBOX_MODE=open; start; check "  … and what it sets then is said" '[[ "$rc" == 0 && "$said" == *"SANDBOX_MODE was not set"* ]]' "$rc $said"
# Whatever goes wrong in there, a launch does not end by it.
printf 'settings_now() { exit 7; }\n' >> "$DOT/sandbox-common.sh"; start; check "a fault in the look at the settings ends no launch" '[[ "$rc" == 0 ]]' "$rc"
printf 'settings_changed_say() { local -A a=(); : "${a[""]}"; exit 7; }\n' >> "$DOT/sandbox-common.sh"; start; check "  … nor one in what it says" '[[ "$rc" == 0 ]]' "$rc"

printf '\n%d failure(s)\n' "$fails"
exit "$(( fails > 0 ))"
