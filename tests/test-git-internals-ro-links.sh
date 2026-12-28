#!/usr/bin/env bash
# tests/test-git-internals-ro-links.sh — what gets past the read-only mounts of a git
# directory, and is named instead (final review of container copies):
#   - a link that a session leaves in .git, in the place of a file that the host's git writes
#     by its name: a git fetch empties what the link in the place of FETCH_HEAD leads to, and
#     writes the names of the server's branches there (sandbox.sh: _git_links_launch(),
#     _git_links_left()).
#
# One of the tests/test-git-internals-ro-*.sh files, which share
# tests/lib-git-internals-ro.sh. Hermetic: a fake docker, real git repositories.
# shellcheck source=tests/lib-git-internals-ro.sh
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib-git-internals-ro.sh" \
  || { printf 'SCAFFOLD-FAILED: cannot load tests/lib-git-internals-ro.sh\n'; exit 1; }

gi_warm_up

# ── G354: links in .git ──────────────────────────────────────────────────────
L354="$TMP/lk354"; M354="$TMP/mine354"; note354="" warn354=""
blk354() {  # what the launch said of links (note354), and the check after the session (warn354)
  note354="$(LC_ALL=C sed -n '/^NOTE: links, pipes or devices are in these git directories/,/^      This is said once/p' "$ERR")"
  warn354="$(LC_ALL=C sed -n '/^WARNING: the session left links, pipes or devices/,/^         Remove each that is not yours/p' "$ERR")"
}
go354() { EXTRA_MOUNTS="$L354" launch "$TMP/app"; blk354; }          # a launch; FAKE_SESSION from the caller
of354() { LC_ALL=C grep -aF "           $1 (" <<<"$2"; }                # <git directory> <words>: its line there
mkdir -p "$L354" "$M354" && printf 'mine\n' > "$M354/profile" && "${G[@]}" init -q "$TMP/s354" && "${G[@]}" -C "$TMP/s354" commit -q --allow-empty -m s \
  && for r in a old; do "${G[@]}" init -q "$L354/$r" && "${G[@]}" -C "$L354/$r" commit -q --allow-empty -m i || exit 1; done \
  && "${G[@]}" -C "$L354/a" worktree add -q "$L354/w" 2>/dev/null \
  && "${G[@]}" -C "$L354/a" -c protocol.file.allow=always submodule --quiet add "$TMP/s354" sub \
  && [[ -d "$L354/a/.git/modules/sub" && -d "$L354/a/.git/worktrees/w" ]] \
  && rm "$L354/old/.git/HEAD" && ln -s refs/heads/main "$L354/old/.git/HEAD" && ln -s ../../x "$L354/old/.git/hooks/pre-commit" \
  && "${G[@]}" init -q --bare "$L354/b.git" && mkdir -p "$L354/b.git/main/node_modules" && ln -s ../x "$L354/b.git/main/node_modules/.bin" \
  && mkdir -p "$L354/nw/.git/logs" && for x in config refs logs/refs objects info hooks packed-refs; do ln -s "$L354/a/.git/$x" "$L354/nw/.git/$x" || exit 1; done \
  && cp "$L354/a/.git/HEAD" "$L354/nw/.git/HEAD" \
  || { printf 'SCAFFOLD-FAILED: G354\n'; exit 1; }
go354
[[ "$LAUNCH_RC" == 0 && "$(of354 "$L354/nw/.git" "$note354")" == *"refs -> $L354/a/.git/refs"* && "$(of354 "$L354/nw/.git" "$note354")" == *', and '[1-9]' more)' ]] \
  && pass "G354 a launch names the links it finds in a .git, with where they lead" \
  || fail "G354 the first launch (rc=$LAUNCH_RC; $(tr '\n' ' ' <<<"$note354" | cut -c1-700))"
[[ -z "$(of354 "$L354/a/.git" "$note354")" && -z "$(of354 "$L354/old/.git" "$note354")" && "$note354" != *b.git* && -z "$warn354" ]] \
  && pass "G354 … not a repository that has none, a HEAD that is a link to its branch, a linked hook, or the links of a checkout in a bare repository" \
  || fail "G354 named without cause ($(tr '\n' ' ' <<<"$note354" | cut -c1-700); exit: $(tr '\n' ' ' <<<"$warn354" | cut -c1-300))"
go354
[[ "$LAUNCH_RC" == 0 && -z "$note354" && -z "$warn354" ]] && pass "G354 … and says it once" \
  || fail "G354 said again (rc=$LAUNCH_RC; $(tr '\n' ' ' <<<"$note354$warn354" | cut -c1-400))"

# The session leaves some: where the host's git writes, in the repository, its submodule and its
# linked worktree; one in the place of a folder; a pipe; a name with a control character; one that
# takes the place of a link that was there; and in a repository of its own.
export L354 M354
FAKE_SESSION='cd "$L354" && ln -sf "$M354/profile" a/.git/FETCH_HEAD && ln -sf "$M354/new" a/.git/COMMIT_EDITMSG \
  && rm -f a/.git/logs/HEAD && ln -s "$M354/log" a/.git/logs/HEAD && ln -sf "$M354/profile" a/.git/modules/sub/FETCH_HEAD \
  && ln -sf "$M354/profile" a/.git/worktrees/w/FETCH_HEAD && mkdir -p a/.git/rebase-x && ln -s "$M354" "a/.git/rebase-x/$(printf "q\033[31m")" \
  && mkfifo old/.git/MERGE_MSG && ln -sfn "$M354" nw/.git/info && git init -q made && ln -s "$M354/profile" made/.git/FETCH_HEAD' go354
a354="$(of354 "$L354/a/.git" "$warn354")"
[[ "$LAUNCH_RC" == 0 && "$a354" == *"(FETCH_HEAD -> $M354/profile, "* || "$a354" == *", FETCH_HEAD -> $M354/profile, "* ]] && [[ "$a354" == *"COMMIT_EDITMSG -> $M354/new"* && "$a354" == *', and 1 more)' ]] \
  && pass "G354 after the session, the links it left in a .git are named: those right in it first, five, and how many more" \
  || fail "G354 after the session (rc=$LAUNCH_RC; $(tr '\n' ' ' <<<"$warn354" | tr -d '\033' | cut -c1-900))"
[[ "$(of354 "$L354/old/.git" "$warn354")" == *'(MERGE_MSG, a pipe)' && "$(of354 "$L354/made/.git" "$warn354")" == *"(FETCH_HEAD -> $M354/profile)" ]] \
  && pass "G354 … a pipe, and a link in a repository that the session made" \
  || fail "G354 a pipe, a new repository ($(tr '\n' ' ' <<<"$warn354" | tr -d '\033' | cut -c1-900))"
[[ "$(of354 "$L354/nw/.git" "$warn354")" == *"(info -> $M354)" ]] \
  && pass "G354 … of the links that were there before, only the one that leads elsewhere now" \
  || fail "G354 the links of before ($(of354 "$L354/nw/.git" "$warn354"))"
! LC_ALL=C grep -q $'\e' "$ERR" && pass "G354 … a name with a control character is shown without it" || fail "G354 a control character came through"
# The command that it prints shows them all, in one line, and changes nothing.
c354="$(LC_ALL=C grep -a '^           find ' <<<"$warn354")"; o354="$(cd / && bash -c "$c354" 2>&1)"
[[ "$(grep -c . <<<"$c354")" == 1 && "$(LC_ALL=C grep -ac -- '-> ' <<<"$o354")" -ge 9 && "$o354" == *modules/sub/FETCH_HEAD* && "$o354" == *worktrees/w/FETCH_HEAD* && "$(<"$M354/profile")" == mine ]] \
  && pass "G354 … the command that it prints lists every one, and changes nothing" \
  || fail "G354 the command ($c354; $(tr '\n' ' ' <<<"$o354" | cut -c1-500))"
go354
[[ "$(of354 "$L354/a/.git" "$note354")" == *FETCH_HEAD* && "$(of354 "$L354/old/.git" "$note354")" == *MERGE_MSG* && "$(of354 "$L354/nw/.git" "$note354")" == *"info -> $M354"* && -z "$warn354" ]] \
  && pass "G354 the next launch names what is new since the last one that did, and nothing after its session" \
  || fail "G354 the launch after (note: $(tr '\n' ' ' <<<"$note354" | cut -c1-700); exit: $(tr '\n' ' ' <<<"$warn354" | cut -c1-200))"
go354
[[ "$LAUNCH_RC" == 0 && -z "$note354$warn354" ]] && pass "G354 … once" || fail "G354 the launch after that ($(tr '\n' ' ' <<<"$note354$warn354" | cut -c1-400))"

# A folder that nobody can list hides nothing.
if [[ "$(id -u)" == 0 ]]; then printf 'SKIP: G354 a folder that cannot be listed: as root a mode stops nothing\n'
else
  "${G[@]}" init -q "$L354/hid" && "${G[@]}" -C "$L354/hid" commit -q --allow-empty -m i || { printf 'SCAFFOLD-FAILED: G354 hid\n'; exit 1; }
  FAKE_SESSION='cd "$L354/hid/.git" && ln -sf "$M354/log" logs/HEAD && chmod 300 logs' go354
  chmod 755 "$L354/hid/.git/logs"
  [[ "$(of354 "$L354/hid/.git" "$warn354")" == *'(logs, which cannot be listed)' ]] && pass "G354 a folder that the session made unlistable is named" \
    || fail "G354 an unlistable folder ($(tr '\n' ' ' <<<"$warn354" | cut -c1-500))"
fi
# No time left, and more than there is room for: both are said.
FAKE_SESSION='ln -sf "$M354/late" "$L354/old/.git/SQUASH_MSG"' AI_CONTAINERS_RESCAN_SECONDS=0 go354
[[ -z "$warn354" ]] && grep -qF 'could not all be searched for git repositories the session' "$ERR" \
  && pass "G354 with no time left, the check says that it did not see all" || fail "G354 no time left ($(tail -4 "$ERR" | tr '\n' ' '))"
"${G[@]}" init -q "$L354/many" || { printf 'SCAFFOLD-FAILED: G354 many\n'; exit 1; }
FAKE_SESSION='mkdir "$L354/many/.git/m" && cd / && ln -s x/{1..5100} "$L354/many/.git/m/"' go354
[[ "$(of354 "$L354/many/.git" "$warn354")" == *', and 4'[0-9][0-9][0-9]' more)' ]] && grep -qF 'could not all be searched for git repositories the session' "$ERR" \
  && pass "G354 of more than five thousand, five are named, and that there are more is said" \
  || fail "G354 five thousand ($(of354 "$L354/many/.git" "$warn354" | cut -c1-300); $(tail -3 "$ERR" | tr '\n' ' '))"
go354
grep -qF 'could not all be searched for links that git' "$ERR" && pass "G354 … by a launch too" || fail "G354 five thousand at a launch ($(tail -5 "$ERR" | tr '\n' ' '))"
# In another language, and with a name that ends in half a letter.
u354="$(p_utf8)"
if [[ -z "$u354" ]] || ! p_half_names "$TMP"; then printf 'SKIP: G354 a name that ends in half a letter: not here\n'
else
  "${G[@]}" init -q "$L354/half" || { printf 'SCAFFOLD-FAILED: G354 half\n'; exit 1; }
  LC_ALL="$u354" FAKE_SESSION='cd "$L354/half/.git" && ln -s "$M354/x" "$(printf "a\351")" && ln -s "$M354/x" b && ln -s "$M354/x" c' go354
  h354="$(of354 "$L354/half/.git" "$warn354")"
  [[ "$h354" == *a* && "$h354" == *" b -> "* || "$h354" == *"(b -> "* ]] && [[ "$(LC_ALL=C grep -ao -- "-> $M354/x" <<<"$h354" | grep -ac .)" == 3 ]] \
    && pass "G354 … each of three links, one with a name that ends in half a letter" || fail "G354 half a letter ($(LC_ALL=C cat -v <<<"$h354"))"
fi
rm -rf "$L354" "$M354" "$TMP/s354"

# ── G356: FETCH_HEAD as a mount of its own ───────────────────────────────────
# Where a mount holds a name (not on a disk that ignores case), nothing can take its place.
F356="$TMP/fh356"
mkdir -p "$F356" && "${G[@]}" init -q "$F356/r" && "${G[@]}" -C "$F356/r" commit -q --allow-empty -m i && "${G[@]}" -C "$F356/r" worktree add -q "$F356/w" 2>/dev/null \
  && "${G[@]}" init -q "$F356/l" && ln -s /nonexistent/x "$F356/l/.git/FETCH_HEAD" || { printf 'SCAFFOLD-FAILED: G356\n'; exit 1; }
EXTRA_MOUNTS="$F356" launch "$TMP/app"; m356="$(mounts | grep -F /FETCH_HEAD)"
if [[ "$F356/r/.git/head" -ef "$F356/r/.git/HEAD" ]]; then
  [[ "$LAUNCH_RC" == 0 && -z "$m356" && ! -e "$F356/r/.git/FETCH_HEAD" ]] && pass "G356 no mount for FETCH_HEAD where names ignore case, and none is made" \
    || fail "G356 on a disk that ignores case (rc=$LAUNCH_RC; $m356)"
else
  [[ "$LAUNCH_RC" == 0 && "$(grep -c . <<<"$m356")" == 2 && "$m356" == *"$F356/r/.git/FETCH_HEAD:/workspace/fh356/r/.git/FETCH_HEAD"* \
     && "$m356" == *"$F356/r/.git/worktrees/w/FETCH_HEAD:"* && "$m356" != *:ro* && -f "$F356/r/.git/FETCH_HEAD" && ! -s "$F356/r/.git/FETCH_HEAD" ]] \
    && pass "G356 FETCH_HEAD is a writable mount of its own, made empty where there was none, in a linked worktree's folder too; not where a link stands" \
    || fail "G356 the mounts (rc=$LAUNCH_RC; $m356)"
  "${G[@]}" -C "$F356/r" fsck >/dev/null 2>&1 && [[ -z "$("${G[@]}" -C "$F356/r" status --porcelain 2>&1)" ]] && "${G[@]}" -C "$F356/r" gc -q 2>/dev/null \
    && pass "G356 … which git takes for no fault" || fail "G356 git and an empty FETCH_HEAD ($("${G[@]}" -C "$F356/r" fsck 2>&1 | head -3))"
fi
rm -rf "$F356"

printf '\n%d failure(s)\n' "$fails"
exit "$fails"
