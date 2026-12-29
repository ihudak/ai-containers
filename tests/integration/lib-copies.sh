#!/usr/bin/env bash
# lib-copies.sh — what the cases about container copies (660 to 664) share. SOURCED by
# them, after lib.sh; never run.
#
# copies_world makes a small world as a person has it, all of it in the case's own
# scratch directory, $CW:
#
#   $CW/origins/<name>.git   the remote; every container has the folder at /workspace/origins
#   $CW/dev/<name>           the original, on main, as that person cloned it
#   $CW/colleague/<name>     somebody else's clone, by which main moves on
#
# An original names its remote by the path a CONTAINER has it at. The host has no such
# path, so a launcher that asked the remote anything would fail: copies are made without it.
#
# The launches are launcher_start's and launcher_leave's, not launcher_up's: what the
# launcher finds in a set when its container has ended is half of what is tested here.

# shellcheck source=tests/portability.sh
. "$IT_LIB_DIR/../portability.sh"
# shellcheck source=tests/lib-git-config.sh
. "$IT_LIB_DIR/../lib-git-config.sh"

CW=""; copies_names=""
copies_world() {  # <name>… → $CW; the first is the project, from whose .ai-containers it is launched
  local name from
  launcher_prepare || return 1
  CW="$(it_scratch)"
  mkdir -p "$CW/origins" "$CW/dev" "$CW/colleague" \
    && git_config_isolate "$CW/gitconfig" \
    && git config --file "$CW/gitconfig" user.name "a person" \
    && git config --file "$CW/gitconfig" user.email person@example.invalid \
    || { fail "copies_world: no scratch directory, or no git configuration of the case's own"; return 1; }
  for name in "$@"; do
    from="$CW/colleague/$name"
    {
      git init -q --bare -b main "$CW/origins/$name.git" && git init -q -b main "$from" \
        && printf 'the %s\n' "$name" > "$from/README" && printf '.env\n.ai-containers/\n' > "$from/.gitignore" \
        && git -C "$from" add . && git -C "$from" commit -qm "the first" \
        && git -C "$from" remote add origin "$CW/origins/$name.git" && git -C "$from" push -q origin main \
        && git clone -q "$CW/origins/$name.git" "$CW/dev/$name" \
        && git -C "$CW/dev/$name" remote set-url origin "/workspace/origins/$name.git" \
        && printf 'KEY=of-this-machine\n' > "$CW/dev/$name/.env"
    } >"$CW/setup.log" 2>&1 || { fail "copies_world: $name could not be made"; sed 's/^/     /' "$CW/setup.log"; return 1; }
  done
  copies_names="$(IFS='|'; printf '%s' "$*")"
  launcher_engine_in "$CW/dev/$1" || return 1
  # shellcheck disable=SC2034  # lib.sh launches from there
  IT_LAUNCH_DIR="$CW/dev/$1/.ai-containers"
  export EXTRA_MOUNTS="$CW/origins"
}
# copies_advance <name>: somebody else moves main on at the remote, by one commit, which
# brings a file NEWS.<n>. Prints the commit.
copies_advance() {
  local at="${CW:?}/colleague/$1" n
  {
    git -C "$at" pull -q --ff-only origin main && n="$(git -C "$at" rev-list --count HEAD)" \
      && printf 'news %s\n' "$n" > "$at/NEWS.$n" && git -C "$at" add . && git -C "$at" commit -qm "news $n" \
      && git -C "$at" push -q origin main
  } >"$CW/advance.log" 2>&1 || { sed 's/^/     /' "$CW/advance.log" >&2; return 1; }
  git -C "$at" rev-parse HEAD
}
copies_remote_has() { git -C "${CW:?}/origins/$1.git" rev-parse -q --verify "refs/heads/$2"; }   # <name> <branch> → the commit

# copies_set: the number of the set that the launch of $IT_LAUNCH_ERR got.
copies_set() { sed -nE "s/^COPIES: set ([0-9]+)(, new)?: ($copies_names)([,; ].*)?\$/\1/p" "$IT_LAUNCH_ERR" | head -1; }
# agent_git <cid> <folder below /workspace> <git arguments, as one string for the shell>
agent_git() { agent_exec "$1" "cd '/workspace/$2' && git -c user.name=agent -c user.email=agent@example.invalid $3"; }

# assert_said <file> <text> <what it means>: a line of the launch holds that text.
assert_said() {
  if grep -qF -- "$2" "$1" 2>/dev/null; then pass "$3"
  else fail "$3 — nothing says: $2"; grep -a 'COPIES:\|ERROR\|WARNING' "$1" 2>/dev/null | sed 's/^/     /'; fi
}
assert_not_said() {
  if grep -qF -- "$2" "$1" 2>/dev/null; then fail "$3 — it says: $(grep -F -- "$2" "$1" | head -1)"
  else pass "$3"; fi
}
assert_same() {  # <what> <want> <got>
  if [[ "$2" == "$3" ]]; then pass "$1"; else fail "$1 — expected '$2', got '${3:-<nothing>}'"; fi
}

# copies_tree <folder>: a line for each thing in it (kind, mode, links, size, date, name)
# and one for each file's content. Not .ai-containers, where a launch writes what the
# agent was refused.
copies_tree() {
  (
    cd "$1" || exit 1
    if [[ "$_P_STAT_GNU" == 1 ]]; then find . -path ./.ai-containers -prune -o -exec stat -c '%A %h %s %Y %N' {} +
    else find . -path ./.ai-containers -prune -o -exec stat -f '%Sp %l %z %m %N %Y' {} +; fi
    find . -path ./.ai-containers -prune -o -type f -exec cksum {} +
  ) | LC_ALL=C sort
}
copies_keep_trees() { local n; for n; do copies_tree "$CW/dev/$n" > "$CW/before.$n"; done; }   # <name>…
assert_originals_unchanged() {  # <name>…, after copies_keep_trees
  local n
  for n; do
    if [[ ! -s "$CW/before.$n" ]]; then fail "the original of $n is as it was — it was never looked at"; continue; fi
    copies_tree "$CW/dev/$n" > "$CW/after.$n"
    if cmp -s "$CW/before.$n" "$CW/after.$n"; then pass "the original of $n is as it was: every name, mode, date and byte, .git included"
    else fail "the original of $n is as it was"; diff "$CW/before.$n" "$CW/after.$n" | head -20 | sed 's/^/     /'; fi
  done
}
