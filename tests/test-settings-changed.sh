#!/usr/bin/env bash
# A launch says once when a setting that git can bring is another than at the last start:
# sandbox.env, sandbox.conf and one's own allowlists. A branch changes them with no word.
#
# What was so at the last start stands in ~/.ai-containers/.settings, and not in the project,
# where a branch could bring a record that agrees already.
# shellcheck disable=SC2034  # what check() gets is evaluated there
set -uo pipefail
unset VAULT_PATH SPECS_PATH DOCS_PATH ARCHITECTURE_REPO_PATH EXTRA_MOUNTS REPOS SANDBOX_COPIES SANDBOX_ENV_FILE SANDBOX_WORKDIR
unset SANDBOX_MODE IMAGE_NAME AI_CONTAINER_GROUP CONTAINER_MEMORY SANDBOX_CONF XDG_CONFIG_HOME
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
TMP="$(cd "$TMP" && pwd -P)"; TMP_OWNER="$BASHPID"
trap '[[ "$BASHPID" == "$TMP_OWNER" ]] && { chmod -R u+rwx "${TMP:?}" 2>/dev/null; rm -rf "${TMP:?}"; }' EXIT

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
start() { ( cd "$DOT" && env "$@" bash ./sandbox.sh ) > "$TMP/out" 2>&1 < /dev/null; rc=$?; said="$(command grep -a '^SETTINGS:\|NOTE:.*settings\|NOTE:.*changes' "$TMP/out")"; }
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
OPEN=(IMAGE_NAME=shop SANDBOX_MODE=open CONTAINER_MEMORY=4g)
WAS="SETTINGS: SANDBOX_MODE was restricted at your last start, and is open now (sandbox.env)"
LATER="SETTINGS: SANDBOX_MODE was restricted when sandbox.env last decided it, and is open now (sandbox.env)"
OTHER="SETTINGS: sandbox.local.env is another than at your last start"
env_is "${BASE[@]}"; start; printf 'SANDBOX_MODE=restricted\n' > "$DOT/sandbox.local.env"; start; env_is "${OPEN[@]}"; start
check "a setting that sandbox.local.env decides is no news" '[[ "$rc" == 0 && -z "$said" ]]' "$said"
printf '# nothing\n' > "$DOT/sandbox.local.env"; start
check "  … and it is said at the first start where it counts, after that the file is another" '[[ "$said" == "$OTHER"$'"'\\n'"'"$LATER" ]]' "$said"
start; check "  … once" '[[ -z "$said" ]]' "$said"
# Both files say open. What the shared one says now is nothing that this launch goes by.
env_is "${BASE[@]}"; printf 'SANDBOX_MODE=open\n' > "$DOT/sandbox.local.env"; start; env_is "${OPEN[@]}"; start
check "  … also where it says the same as the shared file does now" '[[ "$rc" == 0 && -z "$said" ]]' "$said"
rm -f "$DOT/sandbox.local.env"; start; env_is "${BASE[@]}"; start; env_is "${OPEN[@]}"; start SANDBOX_MODE=restricted
check "  … nor one that the shell decides" '[[ "$rc" == 0 && -z "$said" ]]' "$said"
start; check "  … and it is said at the first start where it counts" '[[ "$said" == "$LATER" ]]' "$said"
env_is "${BASE[@]}"; start; env_is "${OPEN[@]}"; ( cd "$DOT" && bash ./sandbox.sh open ) > "$TMP/out" 2>&1 < /dev/null; said="$(command grep -a '^SETTINGS:' "$TMP/out")"
check "  … nor one that an argument decides" '[[ -z "$said" ]]' "$said"
start; check "  … which does not use the line up" '[[ "$said" == "$LATER" ]]' "$said"
rm -rf "${REC:?}"; env_is "${BASE[@]}"; start SANDBOX_MODE=discovery; env_is "${OPEN[@]}"; start
check "  … and what stood there at the very first start, decided by the shell, is known" '[[ "$said" == "$LATER" ]]' "$said"

# ── sandbox.local.env ────────────────────────────────────────────────────────
# It is to be this machine's alone, and git writes over it all the same where a branch has one.
mkdir -p "$TMP/secret-place"; printf 'EXTRA_MOUNTS=%s\n' "$TMP/secret-place" > "$DOT/sandbox.local.env"; start
check "a sandbox.local.env that is there now is said, first of all" '[[ "$rc" == 0 && "$said" == "SETTINGS: sandbox.local.env is there now, and was not at your last start" ]]' "$said"
start; check "  … once" '[[ -z "$said" ]]' "$said"
printf 'GITHUB_PERSONAL_ACCESS_TOKEN=ghp_secret\n' >> "$DOT/sandbox.local.env"; env_is "${BASE[@]}"; start
check "  … one that is another too, before a mode that changed" '[[ "$(sed -n 1p <<<"$said")" == "$OTHER" && "$(sed -n 2p <<<"$said")" == *"SANDBOX_MODE was open"* ]]' "$said"
check "  … and neither its keys nor its values are printed or noted" '! command grep -rq "ghp_secret\|secret-place\|EXTRA_MOUNTS" "$REC" && [[ "$said" != *secret* && "$said" != *EXTRA* ]]' "$said"
{ long="$(printf 'x%.0s' {1..1000})"; for (( i = 0; i < 1100; i++ )); do printf '# %s\n' "$long"; done; printf 'SANDBOX_MODE=restricted\n'; } > "$DOT/sandbox.local.env"; start; sed -i.bak 's/^SANDBOX_MODE=restricted/SANDBOX_MODE=discovery/' "$DOT/sandbox.local.env"; rm -f "$DOT/sandbox.local.env.bak"; start
check "  … a change behind a megabyte of comments is seen too" '[[ "$said" == "$OTHER" ]]' "$said"
rm -f "$DOT/sandbox.local.env"; start
check "  … one that is gone" '[[ "$said" == "SETTINGS: sandbox.local.env is gone since your last start" ]]' "$said"
ln -s nowhere "$DOT/sandbox.local.env"; start
check "  … and one that is a link to nothing is there" '[[ "$rc" == 0 && "$said" == "SETTINGS: sandbox.local.env is there now, and was not at your last start" ]]' "$said"
rm -f "$DOT/sandbox.local.env"; start
mkdir -p "$TMP/sum"; printf 'A=1\n' > "$TMP/sum/sandbox.local.env"
got="$( ( cd "$DOT" && bash -c 'set -e; source ./sandbox-common.sh; settings_local_sum "$1"; ai_containers_sha256() { return 1; }; k="$(settings_local_sum "$1")"; printf "[%s]" "$k"' _ "$TMP/sum" ) 2>/dev/null )"
check "  … no checksum where this machine can make none, which ends nobody that asks" '[[ "$got" =~ ^[0-9a-f]{64}.\[\]$ ]]' "$got"
sed -i.bak '/^sandbox.local.env|/d' "$REC"/*; rm -f "$REC"/*.bak; printf '# x\n' > "$DOT/sandbox.local.env"; start
check "  … and where nothing was noted of it, nothing is said" '[[ -z "$said" ]]' "$said"
rm -f "$DOT/sandbox.local.env"; start
env_is "${BASE[@]}"; start; env_is IMAGE_NAME=shop CONTAINER_MEMORY=4g; start SANDBOX_MODE=restricted
check "a setting that is gone, and that the shell sets, is no news" '[[ "$rc" == 0 && -z "$said" ]]' "$said"
printf 'SANDBOX_MODE=restricted\n' > "$DOT/sandbox.local.env"; start; said="${said#*start}"
check "  … nor where sandbox.local.env does" '[[ "$rc" == 0 && -z "$said" ]]' "$said"
rm -f "$DOT/sandbox.local.env"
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
cp "$DOT/sandbox.conf" "$TMP/conf.added"; sed '/^brand-new=/d; /^other-new=/d' "$TMP/conf.added" > "$DOT/sandbox.conf"; start
check "  … nor one that a sync takes away" '[[ -z "$said" ]]' "$said"
cp "$TMP/conf.added" "$DOT/sandbox.conf"; start
sed -i.bak 's/^brand-new=OFF/brand-new=ON/; s/^ruby=.*/ruby=3.4.5/' "$DOT/sandbox.conf"; rm -f "$DOT/sandbox.conf.bak"; start
check "one that is switched on is, and a version" '[[ "$said" == *"SETTINGS: brand-new was OFF at your last start, and is ON now (sandbox.conf)"* && "$said" == *"SETTINGS: ruby was "*" and is 3.4.5 now (sandbox.conf)"* && "$(wc -l <<<"$said" | tr -d " ")" == 2 ]]' "$said"

# ── One's own allowlists ─────────────────────────────────────────────────────
printf '# more\na.example\nb.example # why\n' >> "$DOT/allowlist-domains.d/custom.txt"; start
check "names that are new in an allowlist are said together" '[[ "$said" == "SETTINGS: 2 name(s) are new in allowlist-domains.d/custom.txt: a.example, b.example" ]]' "$said"
printf '# names\nb.example\n' > "$DOT/allowlist-domains.d/custom.txt"; start
check "  … and those that are gone" '[[ "$said" == "SETTINGS: 1 name(s) are gone from allowlist-domains.d/custom.txt: a.example" ]]' "$said"
for i in {10..40}; do printf 'n%s.example\n' "$i"; done >> "$DOT/allowlist-domains.d/custom.txt"; start
check "  … five, and then how many" '[[ "$said" == "SETTINGS: 31 name(s) are new in allowlist-domains.d/custom.txt: n10.example, n11.example, n12.example, n13.example, n14.example, …" ]]' "$said"

# container.local.env as well: a branch that has one puts it in the place of this person's, and
# takes it away again.
printf 'MY_TOKEN=ghp_secret\n' > "$DOT/container.local.env"; start
check "a container.local.env that is there now is said" '[[ "$rc" == 0 && "$said" == "SETTINGS: container.local.env is there now, and was not at your last start" ]]' "$said"
start; check "  … once" '[[ -z "$said" ]]' "$said"
printf 'MY_TOKEN=ghp_other\n' > "$DOT/container.local.env"; start
check "  … one that is another, and not what is in it" '[[ "$said" == "SETTINGS: container.local.env is another than at your last start" ]] && ! command grep -q ghp_ "$TMP/out" "$REC"/*' "$said"
rm -f "$DOT/container.local.env"; start; check "  … one that is gone" '[[ "$said" == "SETTINGS: container.local.env is gone since your last start" ]]' "$said"
sed -i.bak '/^container.local.env|/d' "$REC"/*; rm -f "$REC"/*.bak; printf 'A=1\n' > "$DOT/container.local.env"; start
check "  … and nothing at the first start of a launcher that notes it" '[[ "$rc" == 0 && -z "$said" ]]' "$said"
rm -f "$DOT/container.local.env"; start

# ── Files that are used by lying there ───────────────────────────────────────
mkdir -p "$DOT/tools.d" "$DOT/services.d"; printf 'x\n' > "$DOT/tools.d/one.conf"; start; start
printf 'x\n' > "$DOT/tools.d/zz.conf"; printf '*\n' > "$DOT/allowlist-proxy-domains.d/gitlab.txt"; printf 'A=1\n' > "$DOT/container.env"; start
check "a file in tools.d, services.d or a list's folder that is new is said, by its name alone, and so is container.env" \
  '[[ "$said" == "SETTINGS: 3 file(s) that a launch or a build uses are new since your last start, as after a sync: allowlist-proxy-domains.d/gitlab.txt, container.env, tools.d/zz.conf" ]]' "$said"
start; check "  … once" '[[ -z "$said" ]]' "$said"
for i in {10..40}; do printf 'x\n' > "$DOT/services.d/s$i.sh"; done; start
check "  … twenty at most, and how many there are" '[[ "$said" == *"31 file(s) that"*"services.d/s29.sh, …" ]]' "$said"
printf 'x\n' > "$DOT/tools.d/a"$'\033[31m\n'"b|c"; start
check "  … and no odd name reaches the terminal" '[[ "$said" == *"1 file(s) that"* ]] && ! LC_ALL=C command grep -aq $'"'\\033'"' <<<"$said" && [[ "$(wc -l <<<"$said" | tr -d " ")" == 1 ]]' "$(cat -v <<<"$said")"
( cd "$DOT/tools.d" && for (( i = 0; i < 2100; i++ )); do : > "f$i"; done ); start
check "  … and where there are more than are noted, that is said" '[[ "$said" == *"NOTE: the list of the files in tools.d, services.d and the folders of the allowlists is longer than"* ]]' "$(cut -c1-300 <<<"$said")"
rm -rf "${DOT:?}/tools.d" "${DOT:?}/services.d" "$DOT/allowlist-proxy-domains.d/gitlab.txt" "$DOT/container.env"; start; check "  … one that is gone is no news" '[[ -z "$said" ]]' "$said"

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

# ── How much of it there can be ───────────────────────────────────────────────
# Whoever writes a branch decides how long these files are. A record that grew past what is
# read of it counted as none, and nothing was said from then on.
cp "$REPO_DIR/sandbox.conf" "$DOT/sandbox.conf"; printf '# names\n' > "$DOT/allowlist-domains.d/custom.txt"; env_is "${BASE[@]}"; start
long="$(printf 'k%.0s' {1..2200})"; for (( i = 0; i < 2000; i++ )); do printf '%s%s=\n' "$long" "$i"; done >> "$DOT/sandbox.conf"
for (( i = 0; i < 100000; i++ )); do printf 'n%s.example\n' "$i"; done > "$DOT/allowlist-domains.d/custom.txt"; s=$SECONDS; start; s=$(( SECONDS - s ))
check "a file of megabytes: how far it was read is said" '[[ "$said" == *"NOTE: sandbox.conf is longer than 64 KiB or 2000 lines"* && "$said" == *"NOTE: allowlist-domains.d/custom.txt is longer than"* ]]' "$(cut -c1-300 <<<"$said" | head -5)"
check "  … the record stays small, and the launch quick" '(( $(cat "$REC"/* | wc -c) < 400000 && s < 30 ))' "$(cat "$REC"/* | wc -c) bytes, $s s"
env_is "${OPEN[@]}"; start; check "  … and the mode is said behind it as ever" '[[ "$said" == *"$WAS"* ]]' "$(cut -c1-300 <<<"$said" | head -5)"
cp "$REPO_DIR/sandbox.conf" "$DOT/sandbox.conf"; printf '# names\n' > "$DOT/allowlist-domains.d/custom.txt"; env_is "${BASE[@]}"; start
long="$(printf 'x%.0s' {1..100000})"; env_is "${BASE[@]}" "REPOS_PATH=/a$long"; start; env_is "${BASE[@]}" "REPOS_PATH=/a${long}y"; start
check "of a long value a change at its end is seen, and little is noted" '[[ "$said" == *"REPOS_PATH was /axx"* ]] && (( $(cat "$REC"/* | wc -c) < 10000 ))' "$(cut -c1-300 <<<"$said") $(cat "$REC"/* | wc -c)"
# What the cut leaves out is not gone: one line more in front pushes another one behind it.
for (( i = 0; i < 2500; i++ )); do printf 'n%s.example\n' "$i"; done > "$DOT/allowlist-domains.d/custom.txt"; env_is "${BASE[@]}"; start
{ printf 'front.example\n'; cat "$DOT/allowlist-domains.d/custom.txt"; } > "$TMP/front"; cp "$TMP/front" "$DOT/allowlist-domains.d/custom.txt"; start
check "of a list that is cut a name that is new is said, and none is said to be gone" '[[ "$said" == *"1 name(s) are new in allowlist-domains.d/custom.txt: front.example"* && "$said" != *"gone from"* ]]' "$said"
printf 'n0.example\n' > "$DOT/allowlist-domains.d/custom.txt"; start; printf '# none\n' > "$DOT/allowlist-domains.d/custom.txt"; start
check "  … and one that is short again says it as ever" '[[ "$said" == *"1 name(s) are gone from allowlist-domains.d/custom.txt: n0.example"* ]]' "$said"
cp "$REPO_DIR/sandbox.conf" "$TMP/conf.whole"; { printf 'front-one=ON\n'; cat "$TMP/conf.whole"; for (( i = 0; i < 2100; i++ )); do printf 'comp-%s=ON\n' "$i"; done; } > "$DOT/sandbox.conf"; start
{ printf 'front-one=OFF\nfront-two=ON\n'; sed 1d "$DOT/sandbox.conf"; } > "$TMP/front"; cp "$TMP/front" "$DOT/sandbox.conf"; start
check "of a sandbox.conf that is cut the same: what is another is said, and nothing to be gone" \
  '[[ "$said" == *"front-one was ON at your last start, and is OFF now"* && "$said" == *"front-two was not set at your last start, and is ON now"* && "$said" != *"comp-"* ]]' "$said"
cp "$TMP/conf.whole" "$DOT/sandbox.conf"; start
check "  … nor at the first start at which it is short again" '[[ "$rc" == 0 && "$said" != *comp-* && "$said" != *front-* ]]' "$(head -3 <<<"$said")"
printf 'last-one=ON\n' >> "$DOT/sandbox.conf"; start; cp "$TMP/conf.whole" "$DOT/sandbox.conf"; start
check "  … and after that what is gone is said as ever" '[[ "$said" == "SETTINGS: last-one was ON at your last start, and is not set now (sandbox.conf)" ]]' "$said"
env_is "${BASE[@]}"; start; for f in "$REC"/*; do sed -i.bak '$d' "$f"; rm -f "$f.bak"; done; env_is "${OPEN[@]}"; start
check "a record that was cut short is said, and not taken for a first start" '[[ "$rc" == 0 && "$said" == "SETTINGS: what was noted at your last start cannot be read, so what changed since then is not known." ]]' "$said"
start; check "  … and is whole again after that" '[[ -z "$said" ]]' "$said"
# The look comes before the launcher's own at that file, which ends the launch.
mkfifo "$TMP/pipe"
for what in "a link to a pipe:$TMP/pipe" "a link to a device without an end:/dev/zero"; do
  rm -f "$DOT/sandbox.conf"; ln -s "${what#*:}" "$DOT/sandbox.conf"
  ( ulimit -v 4000000 2>/dev/null; cd "$DOT" && p_timeout 20 bash ./sandbox.sh ) > "$TMP/out" 2>&1 < /dev/null; rc=$?
  check "sandbox.conf as ${what%%:*} is not read" '[[ "$rc" != 124 ]] && command grep -q "NOTE: sandbox.conf is a link, or no file, so changes in it are not named" "$TMP/out" && command grep -q "sandbox.conf not found" "$TMP/out"' "rc=$rc $(tail -3 "$TMP/out")"
done
rm -f "$DOT/sandbox.conf"; cp "$REPO_DIR/sandbox.conf" "$TMP/conf"; sed 's/^ruby=.*/ruby=3.4.5/' "$TMP/conf" > "$DOT/conf2"; ln -s conf2 "$DOT/sandbox.conf"; start
check "  … nor one as a link to a file, whose settings a launch takes" '[[ "$rc" == 0 && "$said" == "NOTE: sandbox.conf is a link, or no file, so changes in it are not named." ]]' "rc=$rc $said"
rm -f "$DOT/sandbox.conf"; mv "$DOT/conf2" "$DOT/sandbox.conf"; start
check "  … and what was noted before it is what counts after it" '[[ "$said" == *"SETTINGS: ruby was "*" and is 3.4.5 now (sandbox.conf)" && "$(wc -l <<<"$said" | tr -d " ")" == 1 ]]' "$said"
env_is "${BASE[@]}"; start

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
rm -f "$REC"; start; for f in "$REC"/*; do cp "$f" "$TMP/aside"; rm -f "$f"; ln -s "$TMP/aside" "$f"; done; cp "$TMP/aside" "$TMP/aside.was"; env_is "${OPEN[@]}"; start
check "  … nor one at the record's own name" '[[ "$rc" == 0 && "$said" == *NOTE:* && "$said" != *SETTINGS:* && -L "$f" ]] && cmp -s "$TMP/aside" "$TMP/aside.was"' "rc=$rc $said"
rm -f "$f"; mkdir "$f"; start
check "  … nor a folder there, into which a rename would put it" '[[ "$rc" == 0 && "$said" == *NOTE:* && "$said" != *SETTINGS:* && -z "$(ls -A "$f")" ]]' "rc=$rc $said $(ls -A "$f")"
rm -rf "${REC:?}"; env_is IMAGE_NAME=shop SANDBOX_MODE=open CONTAINER_MEMORY=4g
if [[ "$(id -u)" == 0 ]]; then printf 'SKIP: a record that cannot be written (running as root)\n'
else
  mkdir "$REC"; chmod 500 "$REC"; : > "$TMP/runs"; start; chmod 700 "$REC"
  check "  … and so where it cannot be written, with one note" '[[ "$rc" == 0 && -s "$TMP/runs" && "$(command grep -c NOTE: <<<"$said")" == 1 ]]' "rc=$rc $said"
fi
if [[ -c /dev/full ]]; then
  rm -rf "${REC:?}"; env_is "${BASE[@]}"; start; cp "$REC"/* "$TMP/rec"; env_is "${OPEN[@]}"; REAL_MKTEMP="$(command -v mktemp)"; export REAL_MKTEMP
  printf '#!/bin/sh\nout="$("$REAL_MKTEMP" "$@")" || exit\ncase "$out" in */.settings/.new.*) rm -f "$out"; ln -s /dev/full "$out" ;; esac\nprintf "%%s\\n" "$out"\n' > "$TMP/bin/mktemp"; chmod +x "$TMP/bin/mktemp"; start; rm -f "$TMP/bin/mktemp"
  check "  … and on a full disk: the record stays as it was, with nothing half written beside it" \
    '[[ "$rc" == 0 && "$said" == *"NOTE: the settings of this start could not be noted"* && "$(ls -A "$REC" | wc -l | tr -d " ")" == 1 ]] && cmp -s "$TMP/rec" "$REC"/*' "rc=$rc $said $(ls -A "$REC")"
  rm -rf "${REC:?}"
else printf 'SKIP: a full disk (no /dev/full here)\n'; fi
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
