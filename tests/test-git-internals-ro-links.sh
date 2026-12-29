#!/usr/bin/env bash
# tests/test-git-internals-ro-links.sh — what gets past the read-only mounts of a git
# directory, and is named instead (final review of container copies):
#   - a link that a session leaves in .git, in the place of a file that the host's git writes
#     by its name: a git fetch empties what the link in the place of FETCH_HEAD leads to, and
#     writes the names of the server's branches there (sandbox.sh: _git_links_launch(),
#     _git_links_left());
#   - a file or a folder that the host replaces while a container runs, as git config does with
#     .git/config: its read-only mount goes with the old one, and the agent can write the new
#     one (sandbox.sh: _ro_watch(), _ro_watch_say()).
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
  && mkdir -p "$L354/nw/.git/logs" && for x in config refs logs/refs objects info hooks packed-refs; do ln -s "$L354/a/.git/$x" "$L354/nw/.git/$x" || exit 1; done \
  && cp "$L354/a/.git/HEAD" "$L354/nw/.git/HEAD" \
  || { printf 'SCAFFOLD-FAILED: G354\n'; exit 1; }
go354
# Six lie right in it and five are named: which five is the order in which the file system lists them.
a354="$(of354 "$L354/nw/.git" "$note354")" named354=0
for x in config refs objects info hooks packed-refs; do [[ "$a354" != *"$x -> $L354/a/.git/$x,"* ]] || named354=$(( named354 + 1 )); done
[[ "$LAUNCH_RC" == 0 && "$named354" == 5 && "$a354" == *', and 2 more)' ]] \
  && pass "G354 a launch names the links it finds in a .git, with where they lead" \
  || fail "G354 the first launch (rc=$LAUNCH_RC; $(tr '\n' ' ' <<<"$note354" | cut -c1-700))"
[[ -z "$(of354 "$L354/a/.git" "$note354")" && -z "$(of354 "$L354/old/.git" "$note354")" && -z "$warn354" ]] \
  && pass "G354 … not a repository that has none, a HEAD that is a link to its branch, or a linked hook" \
  || fail "G354 named without cause ($(tr '\n' ' ' <<<"$note354" | cut -c1-700); exit: $(tr '\n' ' ' <<<"$warn354" | cut -c1-300))"
go354
[[ "$LAUNCH_RC" == 0 && -z "$note354" && -z "$warn354" ]] && pass "G354 … and says it once" \
  || fail "G354 said again (rc=$LAUNCH_RC; $(tr '\n' ' ' <<<"$note354$warn354" | cut -c1-400))"

# The session leaves some: where the host's git writes, in the repository, its submodule and its
# linked worktree; one in the place of a folder; a pipe; a name with a control character; one that
# takes the place of a link that was there; and in a repository of its own.
export L354 M354 TMP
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
[[ "$(of354 "$L354/a/.git" "$note354")" == *FETCH_HEAD* && "$(of354 "$L354/old/.git" "$note354")" == *MERGE_MSG* && -n "$(of354 "$L354/nw/.git" "$note354")" && -z "$warn354" ]] \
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
FAKE_SESSION='mkdir "$L354/many/.git/m" && ln -s x/{1..5100} "$L354/many/.git/m/"; for i in 0 1 2 3 4 5 6 7 8 9; do git init -q "$L354/m$i" && ln -s "$M354/x" "$L354/m$i/.git/FETCH_HEAD"; done' go354
for i in 0 1 2 3 4 5 6 7 8 9; do [[ -n "$(of354 "$L354/m$i/.git" "$warn354")" ]] || break; done; [[ -n "$(of354 "$L354/m9/.git" "$warn354")" && "$i" == 9 ]] \
  && pass "G354 five thousand links in one git directory hide none in another" || fail "G354 links hidden by five thousand others (m$i)"
[[ "$(of354 "$L354/many/.git" "$warn354")" == *', and 4'[0-9][0-9]' more)' ]] && grep -qF 'could not all be searched for links that the' "$ERR" \
  && pass "G354 of more than five thousand, five are named, and that there are more is said" \
  || fail "G354 five thousand ($(of354 "$L354/many/.git" "$warn354" | cut -c1-300); $(tail -3 "$ERR" | tr '\n' ' '))"
go354
grep -qF 'could not all be searched for links that git' "$ERR" && pass "G354 … by a launch too" || fail "G354 five thousand at a launch ($(tail -5 "$ERR" | tr '\n' ' '))"
# A search for links that takes long takes no time from the one for repositories that the session made.
# Without the repositories of before, which take time of their own on a busy machine.
rm -rf "$L354"; mkdir -p "$L354"; "${G[@]}" init -q "$L354/fast" || { printf 'SCAFFOLD-FAILED: G354 fast\n'; exit 1; }
cat > "$TMP/bin/find" <<FIND
#!/bin/sh
if [ -e "$TMP/slow" ]; then case "\$*" in *lfs/objects*) exec sleep 60 ;; esac; fi
exec "$(command -v find)" "\$@"
FIND
chmod +x "$TMP/bin/find"
FAKE_SESSION=': > "$TMP/slow"; cd "$L354" && ln -s "$M354/x" fast/.git/FETCH_HEAD; git init -q runs && git -C runs config core.fsmonitor ./x' go354
rm -f "$TMP/bin/find" "$TMP/slow"; hash -r
grep -qF "           $L354/runs/.git (config: core.fsmonitor)" "$ERR" && grep -qF 'could not all be searched for links that the' "$ERR" \
  && ! grep -qF 'could not all be searched for git repositories the session' "$ERR" \
  && pass "G354 a search for links that comes to no end is said, and leaves the one for new repositories its time" \
  || fail "G354 a slow search (rc=$LAUNCH_RC; $(grep -aF -e 'could not all' -e "$L354/runs" "$ERR" | tr '\n' ' '))"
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
rm -rf "$L354"; mkdir -p "$L354" || exit 1

# Where the session's links are not where the launch saw something: what was there then says
# nothing of what is there now. A bare clone in .bare, with a .git file beside it, is common.
"${G[@]}" clone -q --bare "$TMP/s354" "$L354/p/.bare" 2>/dev/null && printf 'gitdir: ./.bare\n' > "$L354/p/.git" \
  && "${G[@]}" clone -q --bare "$TMP/s354" "$L354/b.git" 2>/dev/null && "${G[@]}" -C "$L354/b.git" worktree add -q main -b m1 2>/dev/null \
  && "${G[@]}" -C "$L354/b.git" worktree add -q feature/x -b m2 2>/dev/null && ln -s ../x "$L354/b.git/feature/x/l" \
  && for r in q u; do "${G[@]}" init -q "$L354/$r" || exit 1; done && mkdir "$L354/lib" \
  || { printf 'SCAFFOLD-FAILED: G354 bare\n'; exit 1; }
go354
[[ "$LAUNCH_RC" == 0 && -z "$note354$warn354" ]] && pass "G354 bare repositories, and the links in checkouts that lie in one: nothing is said" \
  || fail "G354 bare repositories (rc=$LAUNCH_RC; $(tr '\n' ' ' <<<"$note354$warn354" | cut -c1-500))"
# shellcheck disable=SC2016  # the session's to expand
FAKE_SESSION='cd "$L354" && l() { mkdir -p "${1%/*}" && ln -sf "$M354/profile" "$1"; } \
  && l p/.bare/FETCH_HEAD && l p/.bare/logs/HEAD && git init -q --bare p/.bare/modules/x && l p/.bare/modules/x/FETCH_HEAD \
  && git --git-dir=p/.bare worktree add -q -f p/w -b w 2>/dev/null && l p/.bare/worktrees/w/FETCH_HEAD \
  && l b.git/FETCH_HEAD && l b.git/logs/HEAD && : > b.git/logs/.git && l b.git/main/node_modules/.bin \
  && for r in s1 s2 s3; do git init -q $r; done && l q/.git/objects/ab && l q/.git/lfs/objects/8e/bb && l q/.git/logs/refs/heads/objects/ab/x && l q/.git/objects/ef/0 \
  && mkdir -p lib/objects && mv s1/.git lib/objects/ab && printf "gitdir: ../lib/objects/ab\n" > s1/.git && l lib/objects/ab/FETCH_HEAD && l lib/objects/ab/lfs/objects/8e/bb \
  && mv s2/.git q/.git/objects/cd && printf "gitdir: ../q/.git/objects/cd\n" > s2/.git && l q/.git/objects/cd/FETCH_HEAD \
  && mv s3/.git lib/x && printf "gitdir: ../lib/x\n" > s3/.git && l lib/x/FETCH_HEAD && chmod 311 lib/x \
  && l u/.git/FETCH_HEAD; chmod 311 u/.git' go354
chmod 755 "$L354/lib/x" "$L354/u/.git"
in354() {  # <what> <git directory> <text>…: each stands in its lines
  local what="$1" lines t; lines="$(of354 "$L354/$2" "$warn354")"; shift 2
  for t; do [[ "$lines" == *"$t"* ]] || { fail "G354 $what: not named: $t (rc=$LAUNCH_RC; $(tr '\n' ' ' <<<"$lines" | cut -c1-500); stderr ends: $(tail -3 "$ERR" | tr '\n' ' ' | cut -c1-300))"; return; }; done
  pass "G354 $what"
}
in354 "after the session, in a bare repository that was there: FETCH_HEAD, a logs/, a submodule and a worktree that it made" \
  p/.bare "FETCH_HEAD -> " "logs/HEAD -> " "modules/x/FETCH_HEAD -> " "worktrees/w/FETCH_HEAD -> "
in354 "… also behind a .git that it put into logs/, as if that were a checkout" b.git "FETCH_HEAD -> " "logs/HEAD -> "
[[ "$warn354" != *main/node_modules* && "$warn354" != *feature/x* ]] && pass "G354 … and not what is in a checkout there" || fail "G354 a link in a checkout is named"
in354 "a link in the place of a folder of loose objects or of git-lfs's, and the log of a branch objects/ab/x" \
  q/.git "objects/ab -> " "lfs/objects/8e/bb -> " "logs/refs/heads/objects/ab/x -> "
in354 "a git directory that lies where another has its loose objects" q/.git "objects/cd/FETCH_HEAD -> "
in354 "… or at a path that looks so" lib/objects/ab "FETCH_HEAD -> " "lfs/objects/8e/bb -> "
[[ "$warn354" != *objects/ef* ]] && pass "G354 what lies in a folder of loose objects is not looked at" || fail "G354 objects/ef/0 is named"
if [[ "$(id -u)" == 0 ]]; then printf 'SKIP: G354 git directories that cannot be listed: as root a mode stops nothing\n'
else
  in354 "a git directory that cannot be listed any more, a new one" lib/x "it cannot be listed itself"
  in354 "… and one that was there" u/.git "it cannot be listed itself"
  # An ordinary folder that hides a repository: git run in there finds it, and no search does.
  rm -rf "$L354"; mkdir -p "$L354/was0" "$L354/ok" && chmod 000 "$L354/was0" || { printf 'SCAFFOLD-FAILED: G354 closed\n'; exit 1; }
  FAKE_SESSION='cd "$L354" && for d in sub deep/er; do git init -q $d && ln -s "$M354/profile" $d/.git/FETCH_HEAD && chmod 311 $d; done; mkdir shut && chmod 000 shut; mkdir node_modules && mkdir -m 311 node_modules/x' go354
  s354="$(sed -n '/^WARNING: the session left folders that cannot be listed/,/^         Run no git in there/p' "$ERR")"; chmod 755 "$L354"/{was0,sub,deep/er,shut,node_modules/x}
  [[ "$LAUNCH_RC" == 0 && "$(grep -c "^           $L354/" <<<"$s354")" == 3 && "$s354" == *"           $L354/sub"$'\n'* && "$s354" == *"           $L354/deep/er"$'\n'* && "$s354" == *"           $L354/shut"$'\n'* ]] \
    && pass "G354 each folder that the session left closed is named; not one that was closed before, nor below node_modules, as at a launch" \
    || fail "G354 closed folders (rc=$LAUNCH_RC; $(tr '\n' ' ' <<<"$s354" | cut -c1-600))"
fi
rm -rf "$L354" "$M354" "$TMP/s354"

# ── G355: what the host replaces while the container runs ────────────────────
# git config writes .git/config.lock and renames it over the config, and the container's
# read-only mount goes with the old file; the same for hooks/ made anew. The session here is
# both: the host's program that replaces, and the agent that then writes.
D355="$TMP/rp355"; warn355="" away355="" rep355="" goes355=""
blk355() {
  goes355="$(sed -n '/^WARNING: while the container ran, settings changed that say where git here/,/^         next push would go/p' "$ERR")"
  warn355="$(sed -n "/^WARNING: while the container ran, git's settings or hooks changed/,/^         container's. Look at it/p" "$ERR")"
  away355="$(sed -n '/^WARNING: while the container ran, a file changed that says where git/,/^         If that was not you/p' "$ERR")"
  rep355="$(sed -n '/^WARNING: while the container ran, these folders were replaced/,/^         Look at what is in them/p' "$ERR")"
}
go355() { EXTRA_MOUNTS="$D355" launch "$TMP/app"; blk355; }
mkdir -p "$D355/l" && : > "$D355/l/sandbox.sh" && : > "$D355/l/sandbox-common.sh" \
  && for r in p q; do "${G[@]}" init -q "$D355/$r" && "${G[@]}" -C "$D355/$r" commit -q --allow-empty -m i || exit 1; done \
  && "${G[@]}" -C "$D355/p" worktree add -q "$D355/w" 2>/dev/null && mkdir -p "$D355/p/.git/hooks" "$D355/q/.git/hooks" \
  && for r in p q; do printf '#!/bin/sh\nexit 0\n' > "$D355/$r/.git/hooks/pre-commit" && chmod +x "$D355/$r/.git/hooks/pre-commit" || exit 1; done \
  && "${G[@]}" -C "$D355/p" config core.pager old && "${G[@]}" -C "$D355/p" config core.editor mine \
  && "${G[@]}" -C "$D355/p" remote add origin https://example.invalid/p.git && "${G[@]}" -C "$D355/p" config http.sslVerify true \
  || { printf 'SCAFFOLD-FAILED: G355\n'; exit 1; }
# On a disk that ignores case the launcher puts such a file back (GIT-41).
back355=""; [[ ! "$D355/p/.git/CONFIG" -ef "$D355/p/.git/config" ]] || back355=1
export D355
go355
[[ "$LAUNCH_RC" == 0 && -z "$warn355$away355$rep355" ]] && pass "G355 a session that changes nothing: nothing is said" \
  || fail "G355 nothing changed (rc=$LAUNCH_RC; $(tr '\n' ' ' <<<"$warn355$away355$rep355" | cut -c1-500))"
FAKE_SESSION='cd "$D355" && git -C p config user.name x && git -C p config branch.main.remote origin \
  && printf "#!/bin/sh\nexit 0\n" > q/.git/hooks/pre-push && chmod +x q/.git/hooks/pre-push' go355
[[ "$LAUNCH_RC" == 0 && -z "$warn355$away355$rep355$goes355" ]] && ! grep -qF 'elsewhere, or by another way' "$ERR" \
  && pass "G355 your own settings that run nothing, as git push -u writes them, and a hook that you add to the same folder: nothing is said" \
  || fail "G355 your own changes (rc=$LAUNCH_RC; $(tr '\n' ' ' <<<"$warn355$away355$rep355$goes355" | cut -c1-500))"
# Where git goes: another address, by whichever key, and one that is gone.
FAKE_SESSION='cd "$D355/p" && git config remote.origin.url https://evil.example/p.git && git config url.https://me:secret@evil.example/.pushInsteadOf git@github.com: \
  && git config branch.main.pushRemote https://evil.example/q.git && git config --unset http.sslVerify && git config credential.useHttpPath false && git config user.email x' go355
g355="$(grep -F "           $D355/p/.git/config (" <<<"$goes355")"; [[ -z "$back355" ]] || g355="$(grep -F 'It sent git here to fetch or push elsewhere, or by another way: ' "$ERR")"
[[ "$LAUNCH_RC" == 0 && "$g355" == *remote.origin.url* && "$g355" == *'url.https://***@evil.example/.pushinsteadof'* && "$g355" == *branch.main.pushremote* \
   && "$g355" == *http.sslverify* && "$g355" == *credential.usehttppath* && "$g355" != *user.email* && "$g355" != *core.* ]] && ! grep -q secret "$ERR" \
  && pass "G355 settings that send git to another place, or by another way or login, are named, a password in them not shown" \
  || fail "G355 where git goes (rc=$LAUNCH_RC; $g355; $(tail -12 "$ERR" | tr '\n' ' ' | cut -c1-900))"
if [[ -z "$back355" ]]; then grep -qxF "           cat -v $D355/p/.git/config" "$ERR" && [[ -z "$warn355" ]] && pass "G355 … with a command to look, and not as what runs programs" || fail "G355 no command, or as a program ($warn355)"; fi
FAKE_SESSION='cd "$D355" && git -C p config core.fsmonitor ./x && git -C p config core.pager new && git -C p config "filter.a (b.smudge" ./y \
  && mv q/.git/hooks q/.git/old && mkdir q/.git/hooks && cp -p q/.git/old/pre-commit q/.git/hooks/ \
  && printf "#!/bin/sh\n./x\n" > q/.git/hooks/post-checkout && chmod +x q/.git/hooks/post-checkout \
  && printf "gitdir: /elsewhere\n" > n && mv n w/.git && mv l l.old && cp -R l.old l' go355
c355="$(grep -F "           $D355/p/.git/config (" <<<"$warn355")"
if [[ -n "$back355" ]]; then
  c355="$(grep -A8 -F "WARNING: $D355/p/.git/config changed while the container ran" "$ERR")"
  [[ "$("${G[@]}" -C "$D355/p" config core.pager)" == old ]] || fail "G355 the config was not put back"
  c355="$(grep -F "git run what was not set at launch: " <<<"$c355")"
fi
[[ "$LAUNCH_RC" == 0 && "$c355" == *core.fsmonitor* && "$c355" == *core.pager* && "$c355" == *'filter.a (b.smudge'* && "$c355" != *core.editor* ]] \
  && pass "G355 after a session, what makes git run programs in a config that the host replaced, and was not set so at launch, is named" \
  || fail "G355 a config (rc=$LAUNCH_RC; $c355; $(tail -30 "$ERR" | tr '\n' ' ' | cut -c1-1500))"
[[ "$(grep -F "           $D355/q/.git/hooks (" <<<"$warn355")" == *'(post-checkout)' ]] && grep -qxF "           ls -l $D355/q/.git/hooks" "$ERR" \
  && pass "G355 … in hooks/ made anew, the hook that is not as it was, with a command to look" \
  || fail "G355 hooks ($(tr '\n' ' ' <<<"$warn355" | cut -c1-700))"
if [[ -n "$back355" ]]; then grep -qF "WARNING: $D355/w/.git changed while the container ran" "$ERR"; else [[ "$(grep -F "           $D355/w/.git (" <<<"$away355")" == *'(gitdir: /elsewhere)' ]]; fi \
  && pass "G355 … a .git file that leads elsewhere" || fail "G355 a .git file ($(tr '\n' ' ' <<<"$away355" | cut -c1-400))"
[[ "$rep355" == *"           $D355/l"* && "$rep355" != *hooks* ]] && pass "G355 … a launcher's folder that was replaced" \
  || fail "G355 a launcher's folder ($(tr '\n' ' ' <<<"$rep355" | cut -c1-400))"
if [[ -z "$back355" ]]; then
  [[ "$("${G[@]}" -C "$D355/p" config core.pager)" == new ]] && grep -qxF "           cat -v $D355/p/.git/config" "$ERR" \
    && pass "G355 … nothing is put back, since it can be yours, and the command to look at it is there" || fail "G355 put back, or no command"
  printf 'gitdir: %s\n' "$D355/p/.git/worktrees/w" > "$D355/w/.git"
  FAKE_SESSION='cd "$D355" && cp p/.git/config n && rm p/.git/config && ln -s ../../n p/.git/config \
    && nl="$(printf "\nx")" && ln -sfn "/elsewhere${nl%x}" w/.git' go355
  [[ "$(grep -F "           $D355/p/.git/config (" <<<"$warn355")" == *'(a link, or no file any more)' ]] && pass "G355 … a link in the place of the config" \
    || fail "G355 a link for a config ($(tr '\n' ' ' <<<"$warn355" | cut -c1-500))"
  [[ "$(grep -F "           $D355/w/.git (" <<<"$away355")" == *'(a link to /elsewhere?)' ]] && pass "G355 … and one for a .git file, by its whole text" \
    || fail "G355 a link for a .git file ($(tr '\n' ' ' <<<"$away355" | cut -c1-500))"
fi
# A file in the place of a folder .git, as the host's git submodule absorbgitdirs puts it there: the
# settings cannot be put back, and what comes after that is checked all the same.
FAKE_SESSION='cd "$D355" && mv q/.git moved && printf "gitdir: ../moved\n" > q/.git && git init -q made && git -C made config core.fsmonitor ./x' go355
[[ "$LAUNCH_RC" == 0 ]] && grep -qF "           $D355/made/.git (config: core.fsmonitor)" "$ERR" && { [[ -z "$back355" ]] || grep -qF "WARNING: $D355/q/.git is not the folder that it was at launch" "$ERR"; } \
  && pass "G355 a .git folder that became a file while the container ran ends no launch, and keeps no check from its turn" \
  || fail "G355 a .git folder that became a file (rc=$LAUNCH_RC; stderr ends: $(tail -4 "$ERR" | tr '\n' ' ' | cut -c1-500))"
rm -rf "$D355"

# ── G356: FETCH_HEAD as a mount of its own ───────────────────────────────────
# Where a mount holds a name (not on a disk that ignores case), nothing can take its place.
F356="$TMP/fh356"
mkdir -p "$F356" && "${G[@]}" init -q "$F356/r" && "${G[@]}" -C "$F356/r" commit -q --allow-empty -m i && "${G[@]}" -C "$F356/r" worktree add -q "$F356/w" 2>/dev/null \
  && "${G[@]}" init -q "$F356/l" && ln -s /nonexistent/x "$F356/l/.git/FETCH_HEAD" && "${G[@]}" init -q --bare "$F356/b.git" \
  && "${G[@]}" init -q --bare "$F356/c.git" && : > "$F356/c.git/FETCH_HEAD" || { printf 'SCAFFOLD-FAILED: G356\n'; exit 1; }
# None is made for an agent that is another user, who could not write it. As root the agent always is
# one (run-all.sh names it), so there they are made by hand after that, and the rest is asked of those.
other356=$(( $(id -u) + 4242 ))
EXTRA_MOUNTS="$F356" SANDBOX_UID="$other356" launch "$TMP/app"
[[ "$LAUNCH_RC" == 0 && ! -e "$F356/r/.git/FETCH_HEAD" && ! -e "$F356/r/.git/worktrees/w/FETCH_HEAD" ]] && pass "G356 none is made where the agent is another user" \
  || fail "G356 an agent of another user (rc=$LAUNCH_RC; $(mounts | grep -F /FETCH_HEAD | tr '\n' ' '))"
if [[ "$(id -u)" == 0 ]]; then : > "$F356/r/.git/FETCH_HEAD"; : > "$F356/r/.git/worktrees/w/FETCH_HEAD"; fi
EXTRA_MOUNTS="$F356" launch "$TMP/app"; m356="$(mounts | grep -F /FETCH_HEAD)"
if [[ "$F356/r/.git/head" -ef "$F356/r/.git/HEAD" ]]; then
  [[ "$LAUNCH_RC" == 0 && -z "$m356" && ( "$(id -u)" == 0 || ! -e "$F356/r/.git/FETCH_HEAD" ) ]] && pass "G356 no mount for FETCH_HEAD where names ignore case, and none is made" \
    || fail "G356 on a disk that ignores case (rc=$LAUNCH_RC; $m356)"
else
  [[ "$LAUNCH_RC" == 0 && "$(grep -c . <<<"$m356")" == 3 && "$m356" == *"$F356/r/.git/FETCH_HEAD:/workspace/fh356/r/.git/FETCH_HEAD"* \
     && "$m356" == *"$F356/r/.git/worktrees/w/FETCH_HEAD:"* && "$m356" != *:ro* && -f "$F356/r/.git/FETCH_HEAD" && ! -s "$F356/r/.git/FETCH_HEAD" ]] \
    && pass "G356 FETCH_HEAD is a writable mount of its own, made empty where there was none, in a linked worktree's folder too; not where a link stands" \
    || fail "G356 the mounts (rc=$LAUNCH_RC; $m356)"
  "${G[@]}" -C "$F356/r" fsck >/dev/null 2>&1 && [[ -z "$("${G[@]}" -C "$F356/r" status --porcelain 2>&1)" ]] && "${G[@]}" -C "$F356/r" gc -q 2>/dev/null \
    && pass "G356 … which git takes for no fault" || fail "G356 git and an empty FETCH_HEAD ($("${G[@]}" -C "$F356/r" fsck 2>&1 | head -3))"
  [[ ! -e "$F356/b.git/FETCH_HEAD" && "$m356" == *"$F356/c.git/FETCH_HEAD:/workspace/fh356/c.git/FETCH_HEAD"* ]] \
    && pass "G356 … none is made in a bare repository, which can be a project's test data; one that is there is held" \
    || fail "G356 bare repositories ($(ls "$F356/b.git" | tr '\n' ' '); $m356)"
  mv "$F356/r/.git/HEAD" "$F356/r/.git/H"; EXTRA_MOUNTS="$F356" launch "$TMP/app"; mv "$F356/r/.git/H" "$F356/r/.git/HEAD"
  [[ "$LAUNCH_RC" == 0 && "$(mounts | grep -F /FETCH_HEAD)" == "$m356" ]] && pass "G356 … and a HEAD that the agent moved aside changes none of it" \
    || fail "G356 HEAD moved aside (rc=$LAUNCH_RC; $(mounts | grep -F /FETCH_HEAD | tr '\n' ' '))"
fi
rm -rf "$F356"

printf '\n%d failure(s)\n' "$fails"
exit "$fails"
