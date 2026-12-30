#!/usr/bin/env bash
# tests/test-host-git.sh — git on the host and what an agent wrote into a repository, in the
# places that no one script owns: what every script gets with bash-floor.sh and
# sandbox-common.sh, and what any of them prints for the user to type.
#
# An agent writes the settings of a repository, and git goes by them: it starts the programs
# that they name, and waits for ever at a pipe that they include. Each script's own git is
# tested where that script is.
set -uo pipefail
REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
ENGINE_DIR="$REPO_DIR"
[[ -f "$ENGINE_DIR/bash-floor.sh" ]] || ENGINE_DIR="$REPO_DIR/base"
fails=0
pass() { printf 'PASS: %s\n' "$1"; }
fail() { printf 'FAIL: %s\n' "$1"; fails=$((fails + 1)); }
is() { if [[ "$2" == "$3" ]]; then pass "$1"; else fail "$1: expected [$2], got [$3]"; fi; }   # <what> <expected> <got>

TMP="$(mktemp -d)" || { printf 'SCAFFOLD-FAILED: mktemp -d\n'; exit 1; }
TMP="$(cd "$TMP" && pwd -P)"; [[ -n "$TMP" ]] || { printf 'SCAFFOLD-FAILED: no temporary folder\n'; exit 1; }
TMP_OWNER="$BASHPID"
trap '[[ "$BASHPID" == "$TMP_OWNER" ]] && rm -rf "${TMP:?}"' EXIT
# shellcheck source=portability.sh
source "$(dirname "${BASH_SOURCE[0]}")/portability.sh"
# shellcheck source=lib-git-config.sh
source "$(dirname "${BASH_SOURCE[0]}")/lib-git-config.sh"
git_config_isolate "$TMP/gitconfig" || { printf 'SCAFFOLD-FAILED: git configuration\n'; exit 1; }
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.invalid GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.invalid
mapfile -t scripts < <(cd "$ENGINE_DIR" && git ls-files '*.sh' | grep -vE '^(tests|docs)/')
(( ${#scripts[@]} > 20 )) || { printf 'SCAFFOLD-FAILED: git lists %s scripts\n' "${#scripts[@]}"; exit 1; }

# ── docker build ─────────────────────────────────────────────────────────────
# buildx asks git about the folder it builds from unless both variables say no. That each
# build has them is seen in tests/test-build-args.sh and tests/test-copies-lib.sh, by a docker
# that notes them; here, that no script starts a build without the file that sets them
# (build.sh loads it where it is not loaded yet, which it says itself).
builds=0
for f in "${scripts[@]}"; do
  grep -vE '^[[:space:]]*#' "$ENGINE_DIR/$f" | grep -E '(^|[;&|(!][[:space:]]*|if )[[:space:]]*(!? ?)docker (buildx |image )?(build|bake) ' >/dev/null || continue
  builds=$((builds + 1))
  if [[ "$f" == sandbox-common.sh ]] || grep -qE '^(\[\[ -n "\$\{_SANDBOX_COMMON_SOURCED:-\}" \]\] \|\| )?source .*sandbox-common\.sh' "$ENGINE_DIR/$f"; then pass "docker build: $f has sandbox-common.sh"
  else fail "docker build: $f starts one without sandbox-common.sh, so buildx runs git in the project's repository"; fi
done
is "docker build: the scripts that start one were found" 2 "$builds"
is "docker build: neither variable is the shell's to turn on" "0 0" \
  "$(BUILDX_GIT_INFO=1 BUILDX_GIT_LABELS=full HOME="$TMP" bash -c 'source "$1" >/dev/null 2>&1; bash -c "echo \$BUILDX_GIT_INFO \$BUILDX_GIT_LABELS"' _ "$ENGINE_DIR/sandbox-common.sh")"

# ── What a script prints for the user to type ────────────────────────────────
# `git config --file <settings>` reads those of the repository one stands in as well: its
# pager, its includes. So it is printed with GIT_DIR=/dev/null, and never to look at settings,
# for which cat -v is there.
printed="$(cd "$ENGINE_DIR" && grep -nE "git config --file" "${scripts[@]}" | grep -E "(printf|echo) " | grep -vE '^[^:]+:[0-9]+:[[:space:]]*#')"
[[ -n "$printed" ]] || fail "printed: no script prints a git config --file, so nothing is checked here"
is "printed: each git config --file knows of no repository" "" "$(grep -v 'GIT_DIR=/dev/null git config --file' <<< "$printed")"
is "printed: and none is there to look at settings" "" "$(grep -E -- '--(list|get)' <<< "$printed" | grep -vE '<\(|\$\(')"

# ── PATH ─────────────────────────────────────────────────────────────────────
# path_after <PATH>: what bash-floor.sh makes of it.
path_after() { PATH="$1" "$BASH" -c 'source "$1"; printf "%s" "$PATH"' _ "$ENGINE_DIR/bash-floor.sh"; }
is "PATH: whole paths stay, in their order" "/a b:/usr/bin:/bin" "$(path_after '/a b:/usr/bin:/bin')"
is "PATH: an empty entry goes, wherever it is" "/x:/usr/bin:/bin" "$(path_after ':/x::/usr/bin:/bin:')"
is "PATH: so do . and other relative ones" "/x:/bin" "$(path_after '.:/x:bin:./node_modules/.bin:../y:/bin')"
# A ~ that nobody expanded, as in PATH="~/bin:$PATH", bash takes for the home folder by itself; the
# programs that it starts do not, and look in a folder of that name where they are.
# shellcheck disable=SC2088  # that it does not expand is the point, here and below
is "PATH: ~ and ~/bin are the home folder, as they are to bash" "/h m:/h m/bin:/x" "$(HOME="/h m" path_after '~:~/bin:/x')"
# shellcheck disable=SC2088
is "PATH: not with a home that is no whole path, or none" "/x /x" "$(HOME=h path_after '~/bin:/x') $(unset HOME; path_after '~/bin:/x')"
is "PATH: a ~ elsewhere, and another's home, go" "/x" "$(HOME=/h path_after 'a~/bin:~nobody-of-that-name/bin:~root/bin:/x')"
is "PATH: one with no whole path is not left empty" "/usr/bin:/bin" "$(path_after '.:')"
mkdir "$TMP/there"; printf '#!/bin/sh\necho ran >> "%s"\n' "$TMP/ran" > "$TMP/there/gtimeout"; chmod +x "$TMP/there/gtimeout"
is "PATH: a program that lies in the folder one is in is not found" "none" \
  "$(cd "$TMP/there" && PATH="/nowhere:" "$BASH" -c 'source "$1"; command -v gtimeout || echo none' _ "$ENGINE_DIR/bash-floor.sh")"

# ── own_git, of the maintainers' scripts ─────────────────────────────────────
R="$TMP/r"
git init -q "$R" && echo a > "$R/a" && git -C "$R" add a && git -C "$R" commit -qm one || { printf 'SCAFFOLD-FAILED: a repository\n'; exit 1; }
o_g() { p_timeout 40 "$BASH" -c 'source "$1"; _own_git_secs="$2"; shift 2; own_git "$@"' _ "$ENGINE_DIR/bash-floor.sh" "$@"; }   # <seconds> <git argument>…
is "own_git: says what git says, and its status" "a|0" "$(o_g 30 -C "$R" ls-files)|$?"
o_g 30 -C "$R" rev-parse --verify -q nothing >/dev/null 2>&1; is "own_git: the status of one that fails" 1 "$?"
printf '#!/bin/sh\necho "$0" >> "%s"\nexit 1\n' "$TMP/planted" > "$TMP/evil"; chmod +x "$TMP/evil"
git -C "$R" config core.fsmonitor "$TMP/evil"
git -C "$R" ls-files --others >/dev/null 2>&1; [[ -s "$TMP/planted" ]] || fail "own_git: SCAFFOLD: git ls-files does not start core.fsmonitor here"
rm -f "$TMP/planted"
o_g 30 -C "$R" ls-files --others >/dev/null 2>&1; is "own_git: core.fsmonitor is not started" "" "$(cat "$TMP/planted" 2>/dev/null)"
# A signature that nobody made: git log asks the program of the settings whether it is good.
signed="$(printf 'tree %s\nauthor t <t@example.invalid> 1700000000 +0000\ncommitter t <t@example.invalid> 1700000000 +0000\ngpgsig -----BEGIN PGP SIGNATURE-----\n \n x\n -----END PGP SIGNATURE-----\n\nsigned\n' \
  "$(git -C "$R" rev-parse 'HEAD^{tree}')" | git -C "$R" hash-object -t commit -w --stdin)"
git -C "$R" config log.showSignature true; git -C "$R" config gpg.program "$TMP/evil"
git -C "$R" log -1 --format=%h "$signed" >/dev/null 2>&1; [[ -s "$TMP/planted" ]] || fail "own_git: SCAFFOLD: git log does not start gpg.program here"
rm -f "$TMP/planted"
o_g 30 -C "$R" log -1 --format=%h "$signed" >/dev/null 2>&1; is "own_git: nor gpg.program" "" "$(cat "$TMP/planted" 2>/dev/null)"
mkfifo "$TMP/pipe"; git config --file "$R/.git/config" include.path "$TMP/pipe"
began=$SECONDS; o_g 2 -C "$R" ls-files >/dev/null 2>&1; rc=$?
is "own_git: one that waits at a pipe is ended, with 124" "124 in time" "$rc $( (( SECONDS - began < 20 )) && echo in time)"
# Where the script itself is ended, git goes with it.
"$BASH" -c 'source "$1"; own_git -C "$2" ls-files & wait' _ "$ENGINE_DIR/bash-floor.sh" "$R" >/dev/null 2>&1 & script=$!
waiting() { ps -axo args= 2>/dev/null | grep -F -- "-C $R ls-files" | grep -v -e grep -e bash-floor; }
for (( i = 0; i < 200; i++ )); do [[ -z "$(waiting)" ]] || break; sleep 0.05; done
[[ -n "$(waiting)" ]] || fail "own_git: SCAFFOLD: no git waits at the pipe"
inner="$(ps -axo pid=,ppid= | awk -v p="$script" '$2 == p { print $1; exit }')"
kill -KILL "$script" 2>/dev/null; [[ -z "$inner" ]] || kill -KILL "$inner" 2>/dev/null
for (( i = 0; i < 200; i++ )); do [[ -n "$(waiting)" ]] || break; sleep 0.05; done
is "own_git: no git is left where the script is ended" "" "$(waiting)"
( exec 3<>"$TMP/pipe" ) 2>/dev/null                        # were one left, it is let go

# None of those scripts starts git another way.
for f in changelog-coverage.sh check-sandbox-version.sh release-title.sh verify-on-host.sh; do
  is "own_git: $f starts git by it alone" "" "$(grep -nE '(^|[;&|(!][[:space:]]*|&& |if ! )git ' "$ENGINE_DIR/$f" | grep -vE '^[0-9]+:[[:space:]]*#' | grep -vE 'apt-get|git config --global|--rm')"
done

printf '\n%d failure(s)\n' "$fails"
exit "$(( fails > 0 ))"
