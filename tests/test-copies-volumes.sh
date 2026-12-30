#!/usr/bin/env bash
# tests/test-copies-volumes.sh — sets that have a copy in a Docker volume, with real
# repositories and a fake docker.
#
# A volume is a folder here, $VOLS/<name>, with its labels in a file beside its data. Where a
# container has it, the fake moves the data there and back again, so that its files stay what
# they are: a copy of them would have other change times. A container has the paths of this
# machine, as in tests/test-copies-lib.sh, which has the cases for copies in folders.
set -uo pipefail
unset SANDBOX_COPIES SANDBOX_COPIES_DIR SANDBOX_COPIES_IGNORED SANDBOX_COPIES_WALL SANDBOX_COPIES_MINUTES SANDBOX_UID SANDBOX_GID SANDBOX_CONF \
  REPO_SEED_IMAGE REPO_VOLUME_PREFIX SELINUX_LABEL XDG_CONFIG_HOME CDPATH

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
ENGINE_DIR="$REPO_DIR"
[[ -f "$ENGINE_DIR/copy-judge.sh" ]] || ENGINE_DIR="$REPO_DIR/base"
# shellcheck source=portability.sh
source "$(dirname "${BASH_SOURCE[0]}")/portability.sh"

fails=0
pass() { printf 'PASS: %s\n' "$1"; }
fail() { printf 'FAIL: %s\n' "$1"; fails=$((fails + 1)); }
# In a command substitution the exit ends that alone, so the end of the run asks for the file.
scaffold() {
  printf 'SCAFFOLD-FAILED: %s\n' "$1"
  [[ ! -d "${TMP:-}" ]] || printf '%s\n' "$1" >> "$TMP/refused"
  exit 1
}
command -v git >/dev/null 2>&1 || scaffold "no git"

TMP="$(mktemp -d "${TMPDIR:-/tmp}/copies-volumes-test.XXXXXX")" || scaffold "mktemp -d"
TMP="$(p_realdir "$TMP")"
[[ -n "$TMP" ]] || scaffold "the temporary folder has no path"
TMP_OWNER="$BASHPID"
clean_up() { command chmod -R u+rwX "${TMP:?}"; command rm -rf "${TMP:?}"; } 2>/dev/null
trap '[[ "$BASHPID" == "$TMP_OWNER" ]] && clean_up' EXIT

# own <path>…: ends the run at a path that is empty or lies elsewhere. Some paths below are
# what the library said, and a library that is broken says nothing, or anything.
own() {
  local p
  for p in "$@"; do [[ "$p" == "$TMP"/?* && "$p/" != */../* ]] || scaffold "a path that is not this test's own: [$p]"; done
}
export TMP ENG="$TMP/engine" FAKE="$TMP/fake" VOLS="$TMP/vols" WS="$TMP/ws" HOME="$TMP/home" TMPDIR="$TMP/tmp"
mkdir -p "$ENG" "$FAKE" "$VOLS" "$WS" "$HOME" "$TMPDIR" "$TMP/bin" "$TMP/orig" "$TMP/remote" "$TMP/c" "$TMP/here" "$TMP/template" "$TMP/for"
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.invalid GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.invalid
# shellcheck source=lib-git-config.sh
source "$(dirname "${BASH_SOURCE[0]}")/lib-git-config.sh"
git_config_isolate "$TMP/gitconfig" || scaffold "git configuration"
git config --file "$TMP/gitconfig" protocol.file.allow always
git config --file "$TMP/gitconfig" init.defaultBranch main
# After a commit git tidies up in the background, and a .git that changes then looks like somebody's work.
git config --file "$TMP/gitconfig" maintenance.auto false
git config --file "$TMP/gitconfig" gc.auto 0
export GIT_CEILING_DIRECTORIES="$TMP" SANDBOX_COPIES_WALL=off
# A path that is no path of this machine, as @bookstore, is looked for here where somebody forgets that.
cd "$TMP/here" || scaffold "cd"

# The engine is a copy, so that no sandbox.local.env of this checkout is read. A look has longer
# than 30 s, as in tests/test-copies-lib.sh.
cp "$ENGINE_DIR"/{bash-floor,sandbox-common,tools-lib,copies-lib,copies-volumes,copy-judge,copy-make,copy-wall}.sh "$ENGINE_DIR/Dockerfile.seed" "$ENG/" \
  && cp -R "$ENGINE_DIR/tools.d" "$ENG/" || scaffold "a copy of the engine"
sed 's/^_copies_limit=30 /_copies_limit=150 /' "$ENGINE_DIR/copies-lib.sh" > "$ENG/copies-lib.sh"
grep -q '^_copies_limit=150 ' "$ENG/copies-lib.sh" || scaffold "the limit of a look"

# ── The fake docker ──────────────────────────────────────────────────────────
# $FAKE/log         each call, one line
# $FAKE/id          the id of this Docker
# $FAKE/containers  what `docker ps` finds of sets: <label>|<owner>|<name>
# $FAKE/bad         calls that it refused
# and switches: silent, dies, during (run after the judge, before its container ends)
export DOCKER_MOUNTS="$REPO_DIR/tests/lib-docker-mounts.sh"
cat > "$TMP/bin/docker" <<'FAKE_DOCKER'
#!/usr/bin/env bash
source "$DOCKER_MOUNTS"; mounts_as_v "$@"; set -- "${MOUNTS_AS_V[@]}"
set -uo pipefail
{ printf '%q ' "$@"; echo; } >> "$FAKE/log"
bad() { printf '%s\n' "$1" >> "$FAKE/bad"; printf 'docker: %s\n' "$1" >&2; exit 125; }
if [[ -e "$FAKE/silent" ]]; then printf 'Cannot connect to the Docker daemon\n' >&2; exit 1; fi
label() { sed -n "s/^$2=//p" "$VOLS/$1/labels"; }                                      # <volume> <key>
case "$1 ${2:-}" in
  'info --format') if [[ "$3" == '{{.ID}}' ]]; then cat "$FAKE/id"; else printf '[]\n'; fi ;;
  'volume inspect')
    shift 2; format=""; [[ "$1" != --format ]] || { format="$2"; shift 2; }
    [[ "$#" == 1 && -n "$1" ]] || bad "volume inspect: $*"
    [[ -d "$VOLS/$1" ]] || { printf '[]\nError response from daemon: get %s: no such volume\n' "$1" >&2; exit 1; }
    [[ -n "$format" ]] || { printf '[{}]\n'; exit 0; }
    format="${format#'{{if .Labels}}'}" format="${format%'{{end}}'}"
    while [[ "$format" =~ \{\{index\ \.Labels\ \"([^\"]+)\"\}\} ]]; do format="${format/"${BASH_REMATCH[0]}"/"$(label "$1" "${BASH_REMATCH[1]}")"}"; done
    [[ "$format" != *'{{'* ]] || bad "a format nobody knows: $format"
    printf '%s\n' "$format" ;;
  'ps --filter')
    case "$*" in
      *'--filter label=ai-containers.copyset '*) cat "$FAKE/containers" ;;
      *) bad "ps: $*" ;;
    esac ;;
  'ps '*) case "$*" in *'--filter label=ai-containers.judge '*|*'--filter label=ai-containers.copying '*) ;; *) bad "ps: $*" ;; esac ;;
  'image '*) ;;
  'rm '*) ;;
  'run '*)
    shift
    ro="" net="" judge="" lists="" ignore="" folders=() volumes=()
    while (( $# > 0 )); do
      from="" to="" how=""
      case "$1" in
        --rm|--pull=never) shift ;;
        --read-only) ro=1; shift ;;
        --network) net="$2"; shift 2 ;;
        --tmpfs|--user|--name|--entrypoint|--label|--memory|--memory-swap|--pids-limit) shift 2 ;;
        -e) export "${2?}"; shift 2 ;;
        -v) IFS=: read -r from to how <<< "$2"; shift 2 ;;
        -*) bad "an option nobody knows: $1" ;;
        *) break ;;
      esac
      [[ -n "$to" ]] || continue
      [[ "$how" == ro ]] || bad "a mount that is not read-only: $from:$to:$how"
      if [[ "$from" != /* ]]; then
        # The real one would make it, empty and with no label.
        [[ -d "$VOLS/$from/data" ]] || bad "a volume that is not there: $from"
        volumes+=("$from"$'\t'"$to"); continue
      fi
      case "$to" in
        /copy-judge.sh) judge="$from" ;;
        /walked) lists="$from" ;;
        /git-ignore) ignore="$from" ;;
        "$WS"/*) folders+=("$from"$'\t'"$to") ;;
        *) bad "a mount nobody knows: $from:$to" ;;
      esac
    done
    [[ -n "$ro" && "$net" == none && -n "$judge" && -n "$lists" ]] || bad "not shut in, or no judge"
    [[ -z "$ignore" ]] || export GIT_CONFIG_VALUE_0="$ignore"
    [[ "$2 $3" == '-k 2' ]] || bad "no time limit inside: $*"
    shift 4
    [[ ! -e "$FAKE/dies" ]] || { echo 'OCI runtime create failed' >&2; exit 126; }
    for p in "${folders[@]}"; do cp -Rp "${p%%$'\t'*}" "${p#*$'\t'}" || exit 1; done
    for p in "${volumes[@]}"; do mv "$VOLS/${p%%$'\t'*}/data" "${p#*$'\t'}" || exit 1; done
    args=("${@//\/copy-judge.sh/$judge}"); args=("${args[@]/#\/walked\//$lists/}")
    mkdir "$FAKE/tmp"; TMPDIR="$FAKE/tmp"; unset HOME
    printf '%s\n' "${folders[@]/*$'\t'/folder }" "${volumes[@]/*$'\t'/volume }" | sed '/^$/d' >> "$FAKE/looked"
    "${args[@]}"
    for p in "${volumes[@]}"; do mv "${p#*$'\t'}" "$VOLS/${p%%$'\t'*}/data" || exit 1; done
    rm -rf "${WS:?}"/* "${FAKE:?}/tmp"
    [[ ! -e "$FAKE/during" ]] || bash "$FAKE/during" ;;
  *) bad "a command nobody knows: $*" ;;
esac
FAKE_DOCKER
chmod +x "$TMP/bin/docker"
export PATH="$TMP/bin:$PATH"

# ── The originals, and sets of both kinds ────────────────────────────────────

g() { own "$1"; git -C "$1" "${@:2}" >"$TMP/g.out" 2>&1 || scaffold "git ${*:2} in $1: $(tr '\n' ' ' < "$TMP/g.out")"; }
O="$TMP/orig" LAUNCHER="$TMP/orig/shop/.ai-containers"
for r in bookstore specs; do
  git init -q --bare "$TMP/remote/$r.git" && git init -q "$TMP/seed.$r" || scaffold "git init"
  printf '*.env\n' > "$TMP/seed.$r/.gitignore"; printf 'a\n' > "$TMP/seed.$r/a.txt"
  g "$TMP/seed.$r" add .; g "$TMP/seed.$r" commit -qm one; g "$TMP/seed.$r" push -q "$TMP/remote/$r.git" main
  git clone -q "$TMP/remote/$r.git" "$O/$r" 2>"$TMP/g.out" || scaffold "git clone: $(cat "$TMP/g.out")"
  printf 'secret\n' > "$O/$r/local.env"
  "$ENG/copy-make.sh" --for-container="$TMP/for/$r" "$O/$r" "$TMP/template/$r" 2>"$TMP/g.out" || scaffold "copy-make.sh: $(cat "$TMP/g.out")"
done
mkdir -p "$LAUNCHER"
OWNER="$(bash -c 'source "$ENG/sandbox-common.sh"; ai_containers_owner_id')" && [[ "$OWNER" == sha256:* ]] || scaffold "no id of this home: $OWNER"

moment() { local -x LC_ALL=C; : > "$TMP/now"; { gnustat -c %.9Y "$TMP/now" || stat -c %.9Y "$TMP/now" || stat -f %Fm "$TMP/now"; } 2>/dev/null; }
WORLDS=0 P="$TMP/no-world-yet"
world() {   # a copies' folder with no set, and a Docker with no volume; P is the project's folder
  WORLDS=$(( WORLDS + 1 ))
  export SANDBOX_COPIES_DIR="$TMP/c/$WORLDS"
  P="$SANDBOX_COPIES_DIR/shop"; own "$P"
  mkdir -p "$P/.sets"; printf '%s\n' "$LAUNCHER" > "$P/.sets/project"
  rm -rf "${VOLS:?}"/* "${WS:?}"/* "${FAKE:?}"/{silent,dies,during,tmp}
  printf 'this-docker\n' > "$FAKE/id"
  : > "$FAKE/log"; : > "$FAKE/containers"; : > "$FAKE/looked"
}
in_folder() {   # <n> <repository>
  mkdir -p "$P/$1" "$P/.sets/$1"
  cp -Rp "$TMP/template/$2" "$P/$1/$2"
  printf '%s\n' "$O/$2" > "$P/.sets/$1/original.$2"; printf '%s\n' "$WS/$2" > "$P/.sets/$1/path.$2"; moment > "$P/.sets/$1/made.$2"
}
in_volume() {   # <n> <repository>: V is its data then
  local v="ai-containers-copy-$2-w$WORLDS.$1"
  mkdir -p "$P/$1" "$P/.sets/$1" "$VOLS/$v"; V="$VOLS/$v/data"
  cp -Rp "$TMP/template/$2" "$V"
  printf '%s\n' "ai-containers.copy=1" "ai-containers.repo=$2" "ai-containers.owner=$OWNER" > "$VOLS/$v/labels"
  printf '@%s\n' "$2" > "$P/.sets/$1/original.$2"; printf '%s this-docker\n' "$v" > "$P/.sets/$1/volume.$2"
  printf '%s\n' "$WS/$2" > "$P/.sets/$1/path.$2"; moment > "$P/.sets/$1/made.$2"
  printf 'text for people\n' > "$P/$1/@in-docker-volumes"
  sleep 0.02
}

PRE='set -euo pipefail; source "$ENG/copies-lib.sh"; copies_project "$1" --make; shift; '
OUT="" RC=0
lib() { OUT="$(p_timeout 400 bash -c "$PRE$1" launcher "$LAUNCHER" "${@:2}" 2>"$TMP/err")"; RC=$?; }
said() { tr '\n' ' ' < "$TMP/err"; }
pick() { : > "$FAKE/looked"; lib 'copies_pick "${1:-}"; printf "%s|%s\n" "$COPIES_SET" "$COPIES_NEW"; copies_release' "$@"; }
looked() { paste -sd ' ' "$FAKE/looked"; }
is() { if [[ "$2" == "$3" ]]; then pass "$1"; else fail "$1: expected [$2], got [$3] (rc=$RC, said: $(said))"; fi; }       # <what> <expected> <got>
says() { if [[ "$(cat "$TMP/err")" == *"$2"* ]]; then pass "$1"; else fail "$1: not said: [$2]; but: $(said)"; fi; }        # <what> <text>
silent_on() { if [[ "$(cat "$TMP/err")$OUT" != *"$2"* ]]; then pass "$1"; else fail "$1: said: $OUT $(said)"; fi; }         # <what> <text>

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

[[ ! -s "$FAKE/bad" ]] || fail "the fake docker refused: $(sort -u "$FAKE/bad" | head -5)"
[[ ! -e "$TMP/refused" ]] || fail "a step of the test itself failed: $(head -3 "$TMP/refused")"
printf '%s failure(s)\n' "$fails"
exit $(( fails > 0 ))
