#!/usr/bin/env bash
# tests/lib-project-init.sh — what the tests of project-init.sh's newer questions share:
# an engine copy and homes in a temp dir, and the wizard run by a pipe or at a terminal.
# Sourced, never run. tests/test-project-init-wizard.sh and tests/test-project-init.sh keep
# their own set-up: they stand for the scripts that ran the wizard before these questions,
# and are not to change with them.
#
# A run past its bound is SCAFFOLD-FAILED, never FAIL, for the reason in the head of
# tests/test-project-init-wizard.sh.
set -uo pipefail
# Hermetic: the developer's own pointers must not reach a run.
unset VAULT_PATH SPECS_PATH DOCS_PATH ARCHITECTURE_REPO_PATH EXTRA_MOUNTS REPOS SANDBOX_COPIES SANDBOX_ENV_FILE SANDBOX_WORKDIR
unset SANDBOX_MODE SANDBOX_COPIES_DIR AI_CONTAINERS_NO_GITIGNORE IMAGE_NAME AI_CONTAINER_GROUP XDG_CONFIG_HOME
REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TESTS_HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
[[ -f "$REPO_DIR/sandbox.sh" ]] || REPO_DIR="$REPO_DIR/base"
# shellcheck source=tests/portability.sh
source "$TESTS_HERE/portability.sh"
fails=0
pass() { printf 'PASS: %s\n' "$1"; }
fail() { printf 'FAIL: %s\n' "$1"; fails=$((fails+1)); }
# check <what> <expression> [<what there was>]
check() { if eval "$2"; then pass "$1"; else fail "$1${3:+ — $3}"; fi; }

TMP="$(mktemp -d)" && [[ -n "$TMP" ]] || { printf 'SCAFFOLD-FAILED: mktemp -d\n'; exit 1; }
TMP_OWNER="$BASHPID"
trap '[[ "$BASHPID" == "$TMP_OWNER" ]] && { chmod -R u+rwx "${TMP:?}" 2>/dev/null; rm -rf "${TMP:?}"; }' EXIT
# Without links, as `pwd -P` spells it, so that a path that is compared has one spelling.
TMP="$(cd "$TMP" && pwd -P)" && [[ -n "$TMP" ]] || { printf 'SCAFFOLD-FAILED: cannot enter the temp dir\n'; exit 1; }
# The wizard proposes a folder beside the repository that a project lies in, and in a TMPDIR
# within a checkout that would be beside the checkout: folders there stayed after a run. So
# these tests go where no repository lies above.
in_repository() {
  local d="$1"
  while [[ -n "$d" ]]; do [[ ! -e "$d/.git" && ! -L "$d/.git" ]] || return 0; d="${d%/*}"; done
  return 1
}
if in_repository "$TMP"; then
  rmdir "$TMP"; TMP=""
  for d in /tmp /var/tmp; do
    [[ -d "$d" && -w "$d" ]] && d="$(cd "$d" && pwd -P)" && ! in_repository "$d" || continue
    TMP="$(mktemp -d "$d/project-init-test.XXXXXX")" && [[ -n "$TMP" ]] && break
  done
  [[ -n "$TMP" ]] || { printf 'SCAFFOLD-FAILED: TMPDIR lies in a repository, and so does each other place for temporary files\n'; exit 1; }
fi
export GIT_CEILING_DIRECTORIES="$TMP"
# shellcheck source=tests/lib-git-config.sh
source "$TESTS_HERE/lib-git-config.sh"
git_config_isolate "$TMP/gitconfig" || { printf 'SCAFFOLD-FAILED: git_config_isolate\n'; exit 1; }

SCRIPTS="$TMP/scripts"
mkdir -p "$SCRIPTS" "$TMP/wiz-tmp" \
  && rsync -a --exclude='.git' --exclude='.claude' --exclude='.superpowers' --exclude='tests' --exclude='docs' \
       --exclude='projects.conf' --exclude='sandbox.env' --exclude='*.local.env' --exclude='container.env' "$REPO_DIR/" "$SCRIPTS/" \
  && [[ -f "$SCRIPTS/project-init.sh" ]] \
  || { printf 'SCAFFOLD-FAILED: could not copy the engine into %s\n' "$SCRIPTS"; exit 1; }
PCONF="$SCRIPTS/projects.conf"

# newworld: no project registered, an empty $W for the projects, and a home $H that has the
# group default, so that the wizard does not ask for its first contents.
W="$TMP/w" H="$TMP/home"
newworld() {
  chmod -R u+rwx "${W:?}" "${H:?}" 2>/dev/null
  rm -rf "${W:?}" "${H:?}"; rm -f "${PCONF:?}"
  mkdir -p "$W" "$H/.ai-containers/default"
}

# fn <function> <argument>…: a function of project-init.sh, in a shell of its own that has
# sourced it. What it prints is in $out, what it complains of in $err, its status in $rc.
fn() {
  # shellcheck disable=SC2016  # expanded by the bash that is started here
  out="$(cd / && HOME="$H" bash -c 'source "$1/project-init.sh"; set +e; shift; "$@"' _ "$SCRIPTS" "$@" 2>"$TMP/fn.err")"; rc=$?
  # shellcheck disable=SC2034  # read by the test files that source this
  err="$(< "$TMP/fn.err")"
}

# A wizard's answers after its first question about the project: name, image, CPUs, memory,
# reservation, swap, group, extra mounts, all as proposed.
REST=$'\n\n\n\n\n\n\n\n'
# wiz ANSWERS [ARG…]: one run of the wizard with ANSWERS as its whole input, no terminal.
# Sets out (stdout and stderr) and rc.
wiz() {
  local in="$TMP/answers"
  printf '%s' "$1" > "$in"; shift
  # shellcheck disable=SC2016  # expanded by the bash that is started here
  HOME="$H" p_timeout 60 bash -c 'export TMPDIR="$1"; cd "$2"; exec bash "$3" "${@:5}" < "$4"' \
    _ "$TMP/wiz-tmp" "$W" "$SCRIPTS/project-init.sh" "$in" "$@" > "$TMP/wiz.out" 2>&1; rc=$?
  out="$(< "$TMP/wiz.out")"
  if (( rc == 124 || rc == 125 )); then printf 'SCAFFOLD-FAILED: a wizard run passed 60 s or could not be bounded (%s): %s\n' "$rc" "$out"; exit 1; fi
}
# wiz_tty ANSWERS [ARG…]: the same at a terminal. Each answer, one a line, is typed once the
# wizard waits for it: once its output has grown since the last one and ends with a prompt's
# ": ". Answers that nobody asked for are left over in $unasked.
wiz_tty() {
  local raw="$TMP/wiz.raw" st="$TMP/wiz.status" left="$TMP/wiz.left" a
  local -a answers=()
  [[ -z "$1" ]] || mapfile -t answers <<< "${1%$'\n'}"
  shift; : > "$raw"; rm -f "$st"; : > "$left"
  # shellcheck disable=SC2016  # expanded by the bash at the terminal
  (
    was=0
    for a in ${answers[@]+"${answers[@]}"}; do
      for (( i = 0; i < 1200; i++ )); do
        if [[ -e "$st" ]]; then printf '%s\n' "$a" >> "$left"; continue 2; fi
        now="$(wc -c < "$raw" | tr -d ' ')"
        (( now > was )) && [[ "$(tail -c 2 "$raw")" == ": " ]] && break
        sleep 0.05
      done
      was="$now"
      printf '%s\n' "$a"
    done
    for (( i = 0; i < 1200; i++ )); do [[ ! -e "$st" ]] || break; sleep 0.05; done
  ) | ( cd "$W" && HOME="$H" TMPDIR="$TMP/wiz-tmp" p_pty bash -c 'f="$1"; shift; bash "$@"; echo $? > "$f"' _ "$st" "$SCRIPTS/project-init.sh" "$@" ) > "$raw" 2>&1
  # shellcheck disable=SC2034  # read by the test files that source this
  out="$(tr -d '\r' < "$raw")" unasked="$(< "$left")"
  rc="$(cat "$st" 2>/dev/null)" || rc=""
  [[ -n "$rc" ]] || { printf 'SCAFFOLD-FAILED: the wizard at a terminal did not end: %s\n' "$out"; exit 1; }
}
# has LINE: $out holds LINE as a whole line. says TEXT: it holds it somewhere.
has() { command grep -qxF -- "$1" <<<"$out"; }
says() { command grep -qF -- "$1" <<<"$out"; }
# registered: the lines of projects.conf that name a project.
registered() { command grep -v '^#' "$PCONF" 2>/dev/null | command grep -v '^$'; }
# files_of <folder>: what is in it, one line an entry with the content's sum, less the
# version that a run notes there.
files_of() {
  ( cd "$1" && find . -mindepth 1 ! -name engine-version | LC_ALL=C sort | while IFS= read -r f; do
      if [[ -f "$f" ]]; then printf '%s %s\n' "$f" "$(cksum < "$f")"; else printf '%s\n' "$f"; fi
    done )
}
# reg <root> [<project>]: a registered setup in <root>, whose project is another folder where
# one is given.
reg() {
  mkdir -p "$1/.ai-containers"
  printf 'IMAGE_NAME=img\nSANDBOX_WORKDIR=..\n' > "$1/.ai-containers/sandbox.env"
  if [[ -n "${2:-}" ]]; then mkdir -p "$2"; printf 'SANDBOX_WORKDIR=%s\n' "$2" > "$1/.ai-containers/sandbox.local.env"; fi
  printf '%s\n' "$1" >> "$PCONF"
}
