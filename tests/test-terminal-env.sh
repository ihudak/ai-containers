#!/usr/bin/env bash
# What sandbox.sh tells the container about the terminal it was started from.
# docker's -t sets TERM=xterm and nothing else, which a program inside reads as 16
# colours: Claude Code then drew a status line's violet as bright white, invisible on
# a light background. COLORTERM is passed where it says 24-bit colour, and TERM where
# it is xterm-256color, which the image has a terminfo entry for; any other value
# stays out, since a TERM the image does not know breaks less, vim and top.
#
# Hermetic: fake `docker` capturing the run args, no daemon.
set -uo pipefail
# Hermetic: the developer's own pointers must not reach a launch — sandbox.sh
# mounts them writable and writes into the git repositories it protects there.
unset SANDBOX_COPIES VAULT_PATH SPECS_PATH DOCS_PATH ARCHITECTURE_REPO_PATH EXTRA_MOUNTS REPOS SANDBOX_ENV_FILE SANDBOX_WORKDIR AI_MACHINE_NAME

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# Layout-tolerant: this repo keeps the engine at the root, the mgd port under base/.
if [[ -f "$ROOT/base/sandbox.sh" ]]; then ENGINE="$ROOT/base"; else ENGINE="$ROOT"; fi
fails=0
pass() { printf 'PASS: %s\n' "$1"; }
fail() { printf 'FAIL: %s\n' "$1"; fails=$((fails + 1)); }

TMP="$(mktemp -d)" || { printf 'SCAFFOLD-FAILED: mktemp -d\n'; exit 1; }; REAL_HOME="$HOME"
trap 'rm -rf "$TMP"; export HOME="$REAL_HOME"' EXIT

export HOME="$TMP/home"; mkdir -p "$HOME"
export AI_CONTAINER_GROUP=default AI_CONTAINER_GROUP_INIT=clean SANDBOX_USER=tester
unset CONTAINER_NAME
CAPTURE="$TMP/docker-args.txt"
mkdir -p "$TMP/bin"
cat > "$TMP/bin/docker" <<DOCKER
#!/usr/bin/env bash
[[ "\$1" == volume ]] && exec bash "$ROOT/tests/lib-fake-docker-volume.sh" "$TMP/volumes" "\$@"
if [[ "\$1" == "run" ]]; then shift; printf '%s\n' "\$@" > "$CAPTURE"; exit 0; fi
exit 0
DOCKER
chmod +x "$TMP/bin/docker"
export PATH="$TMP/bin:$PATH"
SANDBOX_CONF="$TMP/sandbox.conf"; export SANDBOX_CONF; : > "$SANDBOX_CONF"
mkdir -p "$TMP/app"
LAUNCH="$TMP/p/myproj/.ai-containers"; mkdir -p "$LAUNCH"

# given <TERM or -> <COLORTERM or ->: launches from a terminal that sets these, `-` for
# one it does not, and prints the two as the container gets them, `-` where not passed.
given() {
  : > "$CAPTURE"
  ( cd "$LAUNCH" || exit 1
    unset TERM COLORTERM
    [[ "$1" == - ]] || export TERM="$1"
    [[ "$2" == - ]] || export COLORTERM="$2"
    bash "$ENGINE/sandbox.sh" restricted "$TMP/app" ) >/dev/null 2>"$TMP/err.txt" </dev/null
  # Only a -e's argument is a variable of the container.
  awk '
    prev == "-e" && /^TERM=/      { term = substr($0, 6) }
    prev == "-e" && /^COLORTERM=/ { colour = substr($0, 11) }
    { prev = $0; seen = 1 }
    END { if (!seen) print "no docker run"; else print (term == "" ? "-" : term), (colour == "" ? "-" : colour) }' "$CAPTURE"
}

# is <TERM> <COLORTERM> <want> <what>
is() {
  local got; got="$(given "$1" "$2")"
  if [[ "$got" == "$3" ]]; then pass "$4"; else fail "$4 — want: $3, got: $got"; tail -3 "$TMP/err.txt"; fi
}

is xterm-256color truecolor "xterm-256color truecolor" "a terminal with 24-bit colour says so in the container"
is xterm-256color 24bit     "xterm-256color 24bit"     "24bit, the other name for it, too"
is xterm-256color -         "xterm-256color -"         "one with 256 colours says that alone"
is xterm-kitty    truecolor "- truecolor"              "a TERM the image may not know stays out, its 24-bit colour goes in"
is tmux-256color  -         "- -"                      "… and with nothing said of 24-bit colour, nothing is passed"
is xterm          -         "- -"                      "a plain xterm is what docker sets anyway"
is dumb           -         "- -"                      "a dumb terminal is passed no colour"
is -              -         "- -"                      "no terminal, nothing passed"
is xterm-256color yes       "xterm-256color -"         "a COLORTERM that names no 24-bit colour stays out"

printf '\n%d failure(s)\n' "$fails"
exit $(( fails > 0 ))
