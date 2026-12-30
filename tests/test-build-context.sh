#!/usr/bin/env bash
# tests/test-build-context.sh — which files docker gets for an image, and out of which folder.
#
# docker reads the folder that it is given a moment later than build.sh looked at it, and
# hands a build the token where there is one. So build.sh takes what the Dockerfile copies
# out of the folder that it started from into one of its own first, with the modes, which
# count in docker's cache (build.sh: `_build_context()`).
#
# No docker: a fake one writes down what it was given while that is there.
set -uo pipefail

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
ENGINE_DIR="$REPO_DIR"; [[ -f "$REPO_DIR/base/entrypoint.sh" ]] && ENGINE_DIR="$REPO_DIR/base"

fails=0
pass() { printf 'PASS: %s\n' "$1"; }
fail() { printf 'FAIL: %s\n' "$1"; fails=$((fails + 1)); }
is() { if [[ "$2" == "$3" ]]; then pass "$1"; else fail "$1: expected [$2], got [$3]"; fi; }

TMP="$(mktemp -d)" && TMP="$(cd -P -- "$TMP" && pwd -P)" || { printf 'SCAFFOLD-FAILED: mktemp -d\n'; exit 1; }
trap 'chmod -R u+rwX "$TMP" 2>/dev/null; rm -rf "$TMP"' EXIT
export HOME="$TMP/home" TMPDIR="$TMP/tmp"; mkdir -p "$HOME" "$TMPDIR" "$TMP/bin" "$TMP/seen"
unset GITHUB_TOKEN GITHUB_PERSONAL_ACCESS_TOKEN IMAGE_NAME SANDBOX_CONF NO_CACHE AI_CONTAINER_GROUP
# shellcheck source=portability.sh
source "$REPO_DIR/tests/portability.sh"
# shellcheck source=lib-build-guard.sh
source "$REPO_DIR/tests/lib-build-guard.sh"
build_guard_check "$ENGINE_DIR" || { printf '\n%d failure(s)\n' "$fails"; exit 1; }

# listed <folder>: each name in it with its mode, a folder's without.
listed() { ( cd "$1" && find . -mindepth 1 | LC_ALL=C sort | while IFS= read -r f; do if [[ -d "$f" ]]; then printf '%s/\n' "$f"; else printf '%s %s\n' "$f" "$(p_stat_mode "$f")"; fi; done ); }
export SEEN="$TMP/seen"
cat > "$TMP/bin/docker" <<'FAKE'
#!/usr/bin/env bash
case "$1 ${2:-}" in
  # MEANWHILE: what happens on the host before the build, the first time that this is asked, or the second.
  'image inspect') echo x >> "$SEEN/asked"; [[ -z "${MEANWHILE:-}" || "$(grep -c x "$SEEN/asked")" != "${MEANWHILE_AT:-1}" ]] || bash -c "$MEANWHILE"; exit 1 ;;
  'build '*)
    printf '%s\n' "${!#}" > "$SEEN/from"; cp -Rp "${!#}" "$SEEN/context"
    [[ -z "${STOPPED:-}" ]] || kill -TERM "$PPID"
    exit "${BUILD_STATUS:-0}" ;;
esac
exit 0
FAKE
chmod +x "$TMP/bin/docker"; export PATH="$TMP/bin:$PATH"

E="$TMP/project/.ai-containers"
engine() {
  chmod -R u+rwX "$TMP/project" 2>/dev/null; rm -rf "$TMP/project" "$TMP/other"; mkdir -p "$TMP/project"
  mkdir "$E"; ( cd "$ENGINE_DIR" && cp -Rp ./*.sh Dockerfile Dockerfile.seed .dockerignore ./*.d "$E/" ) || { printf 'SCAFFOLD-FAILED: cp\n'; exit 1; }
  sed -E 's/^([a-z0-9-]+)=(ON|[0-9].*)$/\1=OFF/' "$ENGINE_DIR/sandbox.conf" > "$E/sandbox.conf"
  printf 'IMAGE_NAME=context-test\n' > "$E/sandbox.env"; echo 'EXTRA_MOUNTS=/private' > "$E/sandbox.local.env"
}
# build [<variable>=<value>]…: build.sh of that engine. RC, OUT, and what docker saw in $SEEN.
build() { clear_seen; OUT="$(env "$@" "$BASH" "$E/build.sh" 2>&1 </dev/null)"; RC=$?; LEFT="$(ls -A "$TMPDIR")"; }
clear_seen() { chmod -R u+rwX "$SEEN"; rm -rf "${SEEN:?}"/*; }
# direct: only the step that hands the files to docker, without the lists and the labels, which take longer.
direct() { clear_seen; OUT="$("$BASH" -c 'source "$1/build.sh"; _build_from_copy -t x' _ "$E" 2>&1 </dev/null)"; RC=$?; LEFT="$(ls -A "$TMPDIR")"; }

engine; build
is "it is built" 0 "$RC"
from="$(cat "$SEEN/from" 2>/dev/null)"
[[ "$from" == "$TMPDIR"/ai-containers-build.* ]] && pass "docker gets a folder of the run's own" || fail "docker gets a folder of the run's own: $from: $OUT"
is "which is gone in the end" "" "$LEFT"
# What the Dockerfile copies, by a reading of its own: each word but the first and the last.
wanted="$( { printf '%s\n' ./Dockerfile ./.dockerignore; awk '$1 == "COPY" || $1 == "ADD" { for (i = 2; i < NF; i++) print "./" $i }' "$E/Dockerfile"; } | while IFS= read -r f; do ( cd "$E" && find "$f" | while IFS= read -r g; do if [[ -d "$g" ]]; then printf '%s/\n' "$g"; else printf '%s %s\n' "$g" "$(p_stat_mode "$g")"; fi; done ); done | LC_ALL=C sort -u)"
[[ "$(wc -l <<< "$wanted")" -gt 25 ]] && pass "the premise: the Dockerfile copies files" || fail "the premise: the Dockerfile copies files: $wanted"
is "in it is what the Dockerfile copies, with the modes, and nothing else" "$wanted" "$(listed "$SEEN/context" 2>/dev/null | LC_ALL=C sort -u)"
( cd "$SEEN/context" && find . -type f -exec cmp -s {} "$E/{}" \; -o -type f -print ) > "$TMP/differ" 2>&1; is "and as it stands there" "" "$(cat "$TMP/differ")"
[[ -s "$SEEN/context/allowlist-domains.txt" ]] && pass "the lists that build.sh makes among it" || fail "the lists that build.sh makes among it"
# Modes count in docker's cache, so they do not go by the umask of whoever builds.
before="$(listed "$SEEN/context")"; ( umask 077; rm -rf "${SEEN:?}"/*; "$BASH" "$E/build.sh" >/dev/null 2>&1 </dev/null )
is "the same modes with another umask" "$(grep -v 'allowlist-.*txt' <<< "$before")" "$(listed "$SEEN/context" | grep -v 'allowlist-.*txt')"
build BUILD_STATUS=7; is "a build that fails: its status, and nothing is left" "7 " "$RC $LEFT"
build STOPPED=1; [[ "$RC" != 0 && -z "$LEFT" ]] && pass "one that is stopped: nothing is left" || fail "one that is stopped: nothing is left: $RC $LEFT"
build TMPDIR="$TMP/no-such"; [[ "$RC" != 0 && ! -e "$SEEN/from" && "$OUT" == *"no temporary folder can be made in $TMP/no-such"* ]] && pass "no temporary folder: no build, and that is said" || fail "no temporary folder: no build, and that is said: $RC $OUT"
# Another folder by then.
mkdir "$TMP/other"; cp -R "$E/." "$TMP/other/"; rm "$TMP/other"/allowlist-*.txt
build MEANWHILE="mv '$E' '$E.was'; mv '$TMP/other' '$E'"
[[ "$RC" != 0 && ! -e "$SEEN/from" && "$OUT" == *"$E is another folder than at the start"* ]] && pass "another folder there by then: no build, and that is said" || fail "another folder there by then: no build, and that is said: $RC $(cat "$SEEN/from" 2>/dev/null) $OUT"
is "and nothing is written into that one" "" "$(cd "$E" && ls allowlist-*.txt 2>/dev/null)"
# Only once the lists are made: then it is the copy for docker that finds it.
engine; mkdir "$TMP/other"; cp -R "$E/." "$TMP/other/"
build MEANWHILE_AT=2 MEANWHILE="mv '$E' '$E.was'; mv '$TMP/other' '$E'"
[[ "$RC" != 0 && ! -e "$SEEN/from" && -s "$E.was/allowlist-domains.txt" && "$OUT" == *"$E is another folder than at the start"* && -z "$LEFT" ]] && pass "  … also right before docker" || fail "  … also right before docker: $RC $LEFT $(cat "$SEEN/from" 2>/dev/null) $OUT"
# What can be closed goes too, and does not make a good build a bad one.
engine; chmod 555 "$E/services.d"; direct; is "a folder in it that nobody may write to: built, and nothing is left" "0 " "$RC $LEFT"
# A link, or a pipe, where a file is copied, in a folder of it too.
ended() { direct; [[ "$RC" != 0 && ! -e "$SEEN/from" && "$OUT" == *"$2 is a link"* && -z "$LEFT" ]] && pass "$1: no build, and it is named" || fail "$1: no build, and it is named: $RC $(cat "$SEEN/from" 2>/dev/null) $LEFT $OUT"; }
engine; mv "$E/agent-tmp.sh" "$E/real"; ln -s real "$E/agent-tmp.sh"; ended "a link in a file's place" agent-tmp.sh
engine; ln -s /etc/hostname "$E/services.d/x"; ended "a link in a folder" services.d/x
engine; mkfifo "$E/tools.d/x"; ended "a pipe in a folder" tools.d/x
engine; mv "$E/Dockerfile" "$E/real"; ln -s real "$E/Dockerfile"; ended "the Dockerfile itself a link" Dockerfile
engine; rm "$E/Dockerfile"; ended "no Dockerfile" Dockerfile
# A link on the way to a name would be followed: what lies behind it is not this folder's.
for line in 'COPY lnk/in /x/' 'COPY lnk/. /x/' 'COPY deep/l*/in /x/'; do
  engine; mkdir "$TMP/project/away" "$E/deep"; echo in > "$TMP/project/away/in"; ln -s ../away "$E/lnk"; ln -s ../../away "$E/deep/lnk"
  echo "$line" >> "$E/Dockerfile"; ended "$line, a link on the way" lnk
done
# One that comes right after the look, before tar goes there: find is the last that looks.
mkdir "$TMP/late"; printf '#!/bin/sh\n"%s" "$@"; rc=$?\ncase "$*" in *-quit*) mv "%s" "%s"; ln -s ../away "%s" ;; esac\nexit $rc\n' \
  "$(type -P find)" "$E/deep" "$E/was" "$E/deep" > "$TMP/late/find"; chmod +x "$TMP/late/find"
for line in 'COPY deep/in /x/' 'COPY deep/er /x/' 'COPY dee*/in Dockerfile.seed /x/'; do
  engine; mkdir -p "$TMP/project/away/er" "$E/deep/er"; echo theirs | tee "$TMP/project/away/in" > "$TMP/project/away/er/in"; echo mine | tee "$E/deep/in" > "$E/deep/er/in"
  echo "$line" >> "$E/Dockerfile"; PATH="$TMP/late:$PATH" direct
  [[ "$RC" != 0 && ! -e "$SEEN/from" && "$OUT" == *"deep is another folder by now"* && -L "$E/deep" && -z "$LEFT" ]] && pass "$line, and a link on the way right after the look: no build, and it is named" || fail "$line, and a link on the way right after the look: no build, and it is named: $RC $(cat "$SEEN/context/deep/in" "$SEEN/context/deep/er/in" 2>/dev/null) $LEFT $OUT"
  [[ ! -L "$E/deep" ]] || rm "$E/deep"
done
# A folder that is taken whole can bring a link along, one that was there for a moment. What lies further down in
# it comes with it, and nothing is written through that link, into what it leads to.
mkdir "$TMP/turns"; printf '#!/bin/sh\n"%s" "$@"; rc=$?\ncase "$*" in "-cf - "*./deep\ *) rm "%s"; mv "%s" "%s" ;; esac\nexit $rc\n' \
  "$(type -P tar)" "$E/deep/in" "$TMP/in.was" "$E/deep/in" > "$TMP/turns/tar"; chmod +x "$TMP/turns/tar"
printf '#!/bin/sh\n"%s" "$@"; rc=$?\ncase "$*" in *-quit*) mv "%s" "%s"; ln -s "%s" "%s" ;; esac\nexit $rc\n' \
  "$(type -P find)" "$E/deep/in" "$TMP/in.was" "$TMP/project/away" "$E/deep/in" > "$TMP/turns/find"; chmod +x "$TMP/turns/find"
for line in 'COPY deep deep/in/f /x/' 'COPY deep deep/in/sub/g /x/'; do
  engine; rm -rf "$TMP/in.was"; mkdir -p "$TMP/project/away" "$E/deep/in/sub"; for f in f sub/g; do echo mine > "$E/deep/in/$f"; done
  echo "$line" >> "$E/Dockerfile"; PATH="$TMP/turns:$PATH" direct
  [[ -d "$E/deep/in" && ! -L "$E/deep/in" ]] && pass "the premise: a link came and went ($line)" || fail "the premise: a link came and went ($line): $OUT"
  is "  … and nothing is written to where it led" "" "$(ls -A "$TMP/project/away")"
  is "  … and the folder is taken once, as it was then" "0 a link" "$RC $([[ ! -L "$SEEN/context/deep/in" ]] || echo a link)"
done
engine; mkdir -p "$E/deep/in"; echo mine > "$E/deep/in/f"; echo 'COPY deep deep/in/f /x/' >> "$E/Dockerfile"; direct
is "a folder and a file in it: both are there" "0 mine" "$RC $(cat "$SEEN/context/deep/in/f" 2>/dev/null)"
# has <name>…: those of them that docker got.
has() { ( cd "$SEEN/context" 2>/dev/null && for n in "$@"; do [[ ! -e "$n" ]] || printf '%s;' "$n"; done ); }
# Lines that people can add. What is not there is docker's to say, and nothing from outside comes along.
engine; echo out > "$TMP/project/outside"; mkdir -p "$E/https:/example.invalid"
# The last three are named as words that stand for no file: an option, a here-document, an address.
for f in .dotted.x a.x b.x c.x d.x slash.x --chmod=755 '<<HERE' https:/example.invalid/b.x; do echo "$f" > "$E/$f"; done
cat >> "$E/Dockerfile" <<'LINES'
COPY --chmod=755 version.sh tools-lib.sh /x/
COPY --from=builder /a.x /x
ADD https://example.invalid/b.x /x
ADD git@example.invalid:a/b.git /x
COPY <<HERE /x/
HERE
copy --chown=1:1 c.x ./link-agent-tools.sh /x/
COPY no.lock* not-there ../outside ${APP}/
COPY *dotted.* /x/
COPY /sla*h.x /x/
COPY group.sh \
  # why
  \

  d.x /x/
RUN <<END
COPY t FROM stdin;
END
LINES
direct; is "options, patterns, comments, here-documents, what is not there: docker is asked" 0 "$RC"
is "  … with what is there, and nothing else" "version.sh;tools-lib.sh;c.x;.dotted.x;slash.x;group.sh;d.x;" "$(has version.sh tools-lib.sh c.x .dotted.x slash.x group.sh d.x a.x b.x outside sandbox.sh --chmod=755 '<<HERE' https:)"
# A name with a dot in front is a name like any other. `.` and `..` are none: the folder above stays out, with every bash.
engine; echo out > "$TMP/project/outside"; mkdir "$E/deep"; for f in x.y deep/.y deep/z; do echo "$f" > "$E/$f"; done
printf 'COPY .* /x/\nCOPY ./deep/./.* /x/\n' >> "$E/Dockerfile"; direct
is "names with a dot in front by a pattern: those, and no folder above" "0 .dockerignore;deep/.y;" "$RC $(has .dockerignore deep/.y deep/z x.y sandbox.sh outside .ai-containers)"
for line in 'COPY dee*/. /x/' 'COPY dee*/./ /x/' 'COPY ./deep/. /x/' 'COPY deep//./z /x/' 'COPY ./deep/./z deep/z Dockerfile.seed /x/'; do
  engine; mkdir "$E/deep"; echo z > "$E/deep/z"; chmod 640 "$E/deep/z"; echo "$line" >> "$E/Dockerfile"; direct
  is "$line: that is there, with its mode" "0 deep/z; 640" "$RC $(has deep/z sandbox.sh) $(p_stat_mode "$SEEN/context/deep/z" 2>/dev/null)"
done
engine; mkdir -p "$E/a/b/c"; for f in a/x a/b/c/y a/b/c/z; do echo "$f" > "$E/$f"; done; echo 'COPY a/b/c/y a/b/*/z /x/' >> "$E/Dockerfile"; direct
is "names further down, and nothing beside them" "0 a/b/c/y;a/b/c/z;" "$RC $(has a/x a/b/c/y a/b/c/z sandbox.sh)"
# Where the line does not say it plainly, all goes that .dockerignore does not name; links as they are.
for line in 'COPY ${F} /x/' 'COPY . /x/' 'COPY **/a.x /x/' 'COPY ["a.x", "/x/"]' 'COPY "a.x" /x/' "COPY 'a.x' /x/" 'COPY [ab].x /x/' 'COPY a\.x /x/' \
  'RUN --mount=type=bind,target=/m ls /m' 'RUN --mount=target=/m ls /m' 'RUN --mount=type=cache,target=/c --mount=type=bind,source=a.x,target=/y ls' \
  'RUN --mount=type=bind,from=b,target=/b --mount=type=bind,target=/m x --from=y'; do
  engine; echo a > "$E/a.x"; ln -s a.x "$E/l.x"; mkdir "$E/.git"; echo "$line" >> "$E/Dockerfile"
  # What is this machine's own, or can hold a token, is in no image.
  for f in sandbox.local.env container.env container.local.env; do echo "MY_TOKEN=x" > "$E/$f"; done
  direct; is "$line: all of the folder" "0 Dockerfile;.dockerignore;a.x;l.x;sandbox.sh;tools.d/acli.conf;" \
    "$RC $(has Dockerfile .dockerignore a.x l.x sandbox.sh tools.d/acli.conf .git sandbox.conf Dockerfile.seed sandbox.local.env container.env container.local.env)"
done
engine; printf 'COPY . /x/\n' >> "$E/Dockerfile"; printf '\ngroup.sh\n!group.sh\n' >> "$E/.dockerignore"; direct
is "one that .dockerignore takes back goes along" "0 group.sh;sandbox.conf;" "$RC $(has group.sh sandbox.conf)"
engine; echo 'RUN --mount=type=secret,id=x --mount=target=/c,type=cache --mount=type=bind,from=b,target=/b true' >> "$E/Dockerfile"; direct; is "mounts that take nothing out of it change nothing" "0 " "$RC $(has sandbox.sh)"
# A docker that is a snap sees files in the home folder only.
is "for a docker that is a snap the folder is in the home folder" "$HOME" "$("$BASH" -c 'source "$1/sandbox-common.sh"; type() { echo /snap/bin/docker; }; _ac_dir_for_docker at x && [[ -d "$at" ]] && rmdir "$at" && printf %s "${at%/ai-containers-x.*}"' _ "$E")"

printf '\n%d failure(s)\n' "$fails"
exit "$(( fails > 0 ))"
