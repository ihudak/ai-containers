#!/usr/bin/env bash
# tests/lib-copies-volumes.sh — what the tests/test-copies-volumes*.sh files share: a fake
# docker that knows volumes, real repositories, and a folder for the copies.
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
# $FAKE/holders     containers that have a volume, stopped ones too: <volume>|<name>|<how it stands>
# $FAKE/bad         calls that it refused
# $FAKE/seen        what was on record when a volume, and then a copy, was made
# and switches: silent, dies, keeps (no volume is removed), during (run after the judge, before its container ends), planted (run
# after copy-make.sh, with $COPY and $SIDE), kill (a word: at the call that has it, the launch is killed),
# slow (what copies goes on until it is ended)
export DOCKER_MOUNTS="$REPO_DIR/tests/lib-docker-mounts.sh"
cat > "$TMP/bin/docker" <<'FAKE_DOCKER'
#!/usr/bin/env bash
source "$DOCKER_MOUNTS"; mounts_as_v "$@"; set -- "${MOUNTS_AS_V[@]}"
set -uo pipefail
{ printf '%q ' "$@"; echo; } >> "$FAKE/log"
bad() { printf '%s\n' "$1" >> "$FAKE/bad"; printf 'docker: %s\n' "$1" >&2; exit 125; }
if [[ -e "$FAKE/silent" ]]; then printf 'Cannot connect to the Docker daemon\n' >&2; exit 1; fi
label() { sed -n "s/^$2=//p" "$VOLS/$1/labels"; }                                      # <volume> <key>
[[ ! -s "$FAKE/kill" || " $* " != *" $(cat "$FAKE/kill") "* ]] || { rm "$FAKE/kill"; kill -KILL "$LAUNCH"; exit 1; }
on_record() { ( cd "$SANDBOX_COPIES_DIR/shop" && printf '%s:' "$1" && find . -mindepth 1 ! -path './.sets/.*' ! -path './.sets/*/container/*/*' ! -name project ! -name launch | sed 's,^\./,,' | LC_ALL=C sort | paste -sd ' ' - ) >> "$FAKE/seen"; }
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
  'volume create')
    shift 2; labels=()
    while [[ "${1:-}" == --label ]]; do labels+=("$2"); shift 2; done
    [[ "$#" == 1 && "$1" =~ ^[a-zA-Z0-9][a-zA-Z0-9_.-]+$ ]] || bad "volume create: $*"
    on_record create
    [[ -d "$VOLS/$1" ]] || { mkdir -p "$VOLS/$1/data"; printf '%s\n' "${labels[@]}" > "$VOLS/$1/labels"; }
    printf '%s\n' "$1" ;;
  'volume ls')
    [[ "$3 $4 $5 $6 $7 $8" == '--filter label=ai-containers.copy=1 --filter label=ai-containers.owner='*' --format {{.Name}}|{{.Label "ai-containers.repo"}}|{{.Label "ai-containers.copies-dir"}}' ]] || bad "$*"
    for v in "$VOLS"/*; do
      v="${v##*/}"; [[ "$(label "$v" ai-containers.copy)" == 1 && "$(label "$v" ai-containers.owner)" == "${6#label=ai-containers.owner=}" ]] || continue
      printf '%s|%s|%s\n' "$v" "$(label "$v" ai-containers.repo)" "$(label "$v" ai-containers.copies-dir)"
    done
    [[ ! -e "$FAKE/after-ls" ]] || bash "$FAKE/after-ls" ;;
  'volume rm')
    [[ "$#" == 3 ]] || bad "$*"
    [[ -d "$VOLS/$3" ]] || { printf 'Error response from daemon: get %s: no such volume\n' "$3" >&2; exit 1; }
    ! grep -q "^$3|" "$FAKE/holders" && [[ ! -e "$FAKE/keeps" ]] || { printf 'Error response from daemon: remove %s: volume is in use\n' "$3" >&2; exit 1; }
    chmod -R u+rwX "$VOLS/$3"; rm -rf "${VOLS:?}/$3" ;;
  'ps --filter')
    case "$*" in
      *'--filter label=ai-containers.copyset '*) cat "$FAKE/containers" ;;
      *) bad "ps: $*" ;;
    esac ;;
  'ps --all') [[ "$3 $4 $5 $6" == '--filter volume='*' --format {{.Names}}, {{.Status}}' ]] || { case "$*" in *'--filter label=ai-containers.judge '*|*'--filter label=ai-containers.copying '*) exit 0 ;; *) bad "ps: $*" ;; esac; }
    sed -n "s/^${4#volume=}|\(.*\)|/\1, /p" "$FAKE/holders" ;;
  'ps '*) case "$*" in *'--filter label=ai-containers.judge '*|*'--filter label=ai-containers.copying '*) ;; *) bad "ps: $*" ;; esac ;;
  'image '*) ;;
  'rm '*) [[ "$*" != 'rm -f ai-containers-copying-'* ]] || : > "$FAKE/slow.off" ;;
  'run '*)
    shift
    # What makes a copy, and what looks after it: by the name of the container.
    if [[ " $* " == *' --name ai-containers-copying-'* ]]; then
      given=" $* " at=() said=()
      while (( $# > 0 )); do
        case "$1" in
          -v) IFS=: read -r from to how <<< "$2"
              if [[ "$from" != /* ]]; then [[ -d "$VOLS/$from/data" ]] || bad "a volume that is not there: $from"; from="$VOLS/$from/data"; fi
              [[ -e "$from" ]] || bad "a mount of nothing: $from"
              at+=("$to"$'\t'"$from"); [[ "$how" == ro ]] || said+=("$to"); shift 2 ;;
          -e) export "${2?}"; shift 2 ;;
          --rm|--read-only|--pull=never|--no-healthcheck) shift ;;
          --*) shift 2 ;;
          *) break ;;
        esac
      done
      [[ "$1 $2 $3" == 'ai-containers-seed -k 5' && "$4" =~ ^[0-9]+$ ]] || bad "another image, or no time limit inside: $*"
      shift 4
      for must in '--rm ' '--pull=never ' '--network none ' '--ipc none ' '--read-only ' '--tmpfs /tmp ' '--cap-drop ALL ' '--security-opt no-new-privileges ' \
        '--security-opt seccomp=/' "--memory ${REPO_HELPER_MEMORY:-4g} " "--memory-swap ${REPO_HELPER_MEMORY:-4g} " '--pids-limit 512 ' '--log-driver none ' '--hostname copy.localdomain ' \
        '--label ai-containers.copyset=shop/' '--label ai-containers.owner=sha256:' '--entrypoint timeout ' ' -k 5 '; do [[ "$given" == *" ${must# }"* ]] || bad "not shut in: without $must"; done
      sc="${given#* seccomp=}"; grep -q '"socket"' "${sc%% *}" || bad "a list for seccomp that is none"
      args=("$@")
      for i in "${!args[@]}"; do for p in "${at[@]}"; do to="${p%%$'\t'*}" from="${p#*$'\t'}"
        if [[ "${args[i]}" == "$to" || "${args[i]}" == "$to"/* ]]; then args[i]="$from${args[i]#"$to"}"; elif [[ "${args[i]}" == *"=$to" ]]; then args[i]="${args[i]%"$to"}$from"; fi
      done; done
      kind=look; [[ "$given" != *' /engine/copy-make.sh '* ]] || kind=copying
      printf '%s writes %s user %s\n' "$kind" "${said[*]}" "$(sed -n 's/.* --user \([^ ]*\) .*/\1/p' <<< "$given")" >> "$FAKE/ran"
      mkdir -p "$FAKE/tmp"; export TMPDIR="$FAKE/tmp"; HOME="$FAKE/tmp"
      if [[ "$kind" == copying ]]; then
        on_record copying
        [[ "$given" == *"--label ai-containers.base-copying=ai-containers-repo-"* ]] || bad "nobody can tell from which base it copies"
        [[ ! -e "$FAKE/slow" ]] || { : > "$FAKE/slow.on"; for (( i = 0; i < 600; i++ )); do [[ ! -e "$FAKE/slow.off" ]] || exit 137; sleep 0.1; done; }
        rc=0; "${args[@]}" || rc=$?
        if [[ -e "$FAKE/planted" ]]; then
          for p in "${at[@]}"; do case "$p" in /copy$'\t'*) export COPY="${p#*$'\t'}" ;; /side$'\t'*) export SIDE="${p#*$'\t'}" ;; esac; done
          bash "$FAKE/planted"
        fi
        exit "$rc"
      fi
      "${args[@]}"; exit
    fi
    # A few bytes, or a size: with the volume read-only, and shut in as well.
    if [[ " $* " == *' --name ai-containers-reading-'* ]]; then
      [[ " $* " == *' --network none '* && " $* " == *' --read-only '* && " $* " == *' --cap-drop ALL '* && " $* " =~ ' -v '([a-zA-Z0-9_.-]+)':/copy:ro ' ]] || bad "not shut in: $*"
      from="$VOLS/${BASH_REMATCH[1]}/data"; [[ -d "$from" ]] || bad "a volume that is not there: $from"
      while [[ "$1" != ai-containers-seed ]]; do shift; done
      shift 4; args=("$@"); for i in "${!args[@]}"; do [[ "${args[i]}" != /copy* ]] || args[i]="$from${args[i]#/copy}"; done
      "${args[@]}"; exit
    fi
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

# Who is at a base: sandbox-common.sh has the two functions; here they write down that they were called.
cat >> "$ENG/sandbox-common.sh" <<'EOS'
repo_base_claim() { printf 'claim %s %s\n' "$1" "$2" >> "$FAKE/claims"; [[ ! -e "$FAKE/at-claim" ]] || bash "$FAKE/at-claim"; BASE_HOLDER="somebody else"; return "$(cat "$FAKE/claimed" 2>/dev/null || echo 0)"; }
repo_base_release() { printf 'release %s\n' "$1" >> "$FAKE/claims"; }
EOS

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
# shelf has a submodule, bookstore.
git init -q --bare "$TMP/remote/shelf.git" && git init -q "$TMP/seed.shelf" || scaffold "git init"
printf 'a\n' > "$TMP/seed.shelf/a.txt"; g "$TMP/seed.shelf" submodule --quiet add "$TMP/remote/bookstore.git" lib; g "$TMP/seed.shelf" add .; g "$TMP/seed.shelf" commit -qm one
g "$TMP/seed.shelf" push -q "$TMP/remote/shelf.git" main; git clone -q --recurse-submodules "$TMP/remote/shelf.git" "$O/shelf" 2>"$TMP/g.out" || scaffold "git clone: $(cat "$TMP/g.out")"
"$ENG/copy-make.sh" --for-container="$TMP/for/shelf" "$O/shelf" "$TMP/template/shelf" 2>"$TMP/g.out" || scaffold "copy-make.sh: $(cat "$TMP/g.out")"
grep -qx modules/lib/config "$TMP/for/shelf/mounts" || scaffold "no submodule in the copy: $(cat "$TMP/for/shelf/mounts")"
mkdir -p "$LAUNCHER"
OWNER="$(bash -c 'source "$ENG/sandbox-common.sh"; ai_containers_owner_id')" && [[ "$OWNER" == sha256:* ]] || scaffold "no id of this home: $OWNER"

moment() { local -x LC_ALL=C; : > "$TMP/now"; { gnustat -c %.9Y "$TMP/now" || stat -c %.9Y "$TMP/now" || stat -f %Fm "$TMP/now"; } 2>/dev/null; }
WORLDS=0 P="$TMP/no-world-yet"
world() {   # a copies' folder with no set, and a Docker with no volume; P is the project's folder
  WORLDS=$(( WORLDS + 1 ))
  export SANDBOX_COPIES_DIR="$TMP/c/$WORLDS"
  P="$SANDBOX_COPIES_DIR/shop"; own "$P"
  rm -f "$HOME/.ai-containers/copies-dirs.conf"; mkdir -p "$SANDBOX_COPIES_DIR"; printf '%s\n' "$SANDBOX_COPIES_DIR" > "$HOME/.ai-containers/copies-dirs.conf"
  mkdir -p "$P/.sets"; printf '%s\n' "$LAUNCHER" > "$P/.sets/project"
  chmod -R u+rwX "$VOLS"; rm -rf "${VOLS:?}"/* "${WS:?}"/* "${FAKE:?}"/{silent,dies,during,tmp,planted,kill,keeps,after-ls,slow,slow.on,slow.off,claimed,at-claim}
  printf 'this-docker\n' > "$FAKE/id"
  : > "$FAKE/log"; : > "$FAKE/containers"; : > "$FAKE/holders"; : > "$FAKE/looked"; : > "$FAKE/seen"; : > "$FAKE/ran"; : > "$FAKE/claims"
}
in_base() {   # <repository> [<address>]: the volume that ./repo.sh add made of it; B is its data
  B="$VOLS/ai-containers-repo-$1/data"; rm -rf "${B%/data}"; mkdir -p "${B%/data}"
  cp -Rp "$O/$1" "$B"
  printf '%s\n' "ai-containers.repo=$1" "ai-containers.type=git" "ai-containers.source=${2:-https://example.invalid/$1.git}" > "${B%/data}/labels"
}
in_folder() {   # <n> <repository>
  mkdir -p "$P/$1" "$P/.sets/$1/container"
  cp -Rp "$TMP/template/$2" "$P/$1/$2"; cp -Rp "$TMP/for/$2" "$P/.sets/$1/container/$2"
  printf '%s\n' "$O/$2" > "$P/.sets/$1/original.$2"; printf '%s\n' "$WS/$2" > "$P/.sets/$1/path.$2"; moment > "$P/.sets/$1/made.$2"
}
in_volume() {   # <n> <repository>: V is its data then
  local v="ai-containers-copy-$2-w$WORLDS.$1"
  mkdir -p "$P/$1" "$P/.sets/$1/container" "$VOLS/$v"; V="$VOLS/$v/data"
  cp -Rp "$TMP/template/$2" "$V"; cp -Rp "$TMP/for/$2" "$P/.sets/$1/container/$2"
  printf '%s\n' "ai-containers.copy=1" "ai-containers.repo=$2" "ai-containers.owner=$OWNER" "ai-containers.copies-dir=$SANDBOX_COPIES_DIR" > "$VOLS/$v/labels"
  printf '@%s\n' "$2" > "$P/.sets/$1/original.$2"; printf '%s this-docker\n' "$v" > "$P/.sets/$1/volume.$2"
  printf '%s\n' "$WS/$2" > "$P/.sets/$1/path.$2"; moment > "$P/.sets/$1/made.$2"
  printf 'text for people\n' > "$P/$1/@in-docker-volumes"
  sleep 0.02
}

PRE='set -euo pipefail; source "$ENG/copies-lib.sh"; copies_project "$1" --make; shift; '
OUT="" RC=0
lib() { OUT="$(p_timeout 400 bash -c "$PRE$1" launcher "$LAUNCHER" "${@:2}" 2>"$TMP/err")"; RC=$?; }
said() { tr '\n' ' ' < "$TMP/err"; }
pick() { : > "$FAKE/looked"; lib 'copies_pick ""; printf "%s|%s\n" "$COPIES_SET" "$COPIES_NEW"; copies_release'; }
looked() { paste -sd ' ' "$FAKE/looked"; }
is() { if [[ "$2" == "$3" ]]; then pass "$1"; else fail "$1: expected [$2], got [$3] (rc=$RC, said: $(said))"; fi; }       # <what> <expected> <got>
says() { if [[ "$(cat "$TMP/err")" == *"$2"* ]]; then pass "$1"; else fail "$1: not said: [$2]; but: $(said)"; fi; }        # <what> <text>
silent_on() { if [[ "$(cat "$TMP/err")$OUT" != *"$2"* ]]; then pass "$1"; else fail "$1: said: $OUT $(said)"; fi; }         # <what> <text>

ENSURE='rc=0; copies_ensure_repo 1 bookstore ai-containers-repo-bookstore "$WS/bookstore-1" || rc=$?; echo "$rc|$COPIES_NAME|${COPIES_ADDED}|$COPIES_VOLUME"'
ensure() { lib "export LAUNCH=\$\$; ${1:-} copies_hold 1; ${2:-} $ENSURE; copies_release"; }        # [<code before the set is taken>] [<code after that>]
names() { ( cd "$1" 2>/dev/null && for f in *; do [[ ! -e "$f" && ! -L "$f" ]] || printf '%s\n' "$f"; done ); }      # <folder>
volumes() { names "$VOLS" | grep -- -copy- | paste -sd ' ' -; }
# finish: the last line of each of them.
finish() {
  [[ ! -s "$FAKE/bad" ]] || fail "the fake docker refused: $(sort -u "$FAKE/bad" | head -5)"
  [[ ! -e "$TMP/refused" ]] || fail "a step of the test itself failed: $(head -3 "$TMP/refused")"
  printf '%s failure(s)\n' "$fails"
  exit $(( fails > 0 ))
}
