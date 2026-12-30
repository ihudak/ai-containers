#!/usr/bin/env bash
# container.local.env, this machine's own values beside container.env, which can be in git
# (sandbox.sh: `container_env_load()`). Run against a fake docker, as tests/test-env-file.sh,
# which has what holds for each file by itself: E1 to E13 there, E14 to E16 here.
# shellcheck source=tests/lib-env-file.sh
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib-env-file.sh"

# ── E14: container.local.env, this machine's own, beside container.env ────────
# container.env can be in git and hold what a team shares; container.local.env never is, and
# wins. Both go through the same filter, as one: a name of both goes to docker once, with this
# machine's value, and stands once in AI_CONTAINER_ENV_KEYS.
printf 'SHARED=1\nBOTH=s3cr3t-shared\nLAST=end\n' > "$CENV"; printf 'BOTH=mine\nMY_TOKEN=s3cr3t-token\n' > "$LENV"
launch
[[ "$LAUNCH_RC" == 0 && "$(envfile | LC_ALL=C sort)" == $'BOTH=mine\nLAST=end\nMY_TOKEN=s3cr3t-token\nSHARED=1' ]] \
  && pass "E14 container.local.env goes in beside container.env, and wins where both have a name" \
  || fail "E14 both files — rc=$LAUNCH_RC got: $(envfile | tr '\n' '|')"
[[ "$(keys_arg | tr ' ' '\n' | LC_ALL=C sort | tr '\n' ' ')" == "BOTH LAST MY_TOKEN SHARED " && "$(nwarnings)" == 0 ]] \
  && pass "E14 … each name once in AI_CONTAINER_ENV_KEYS, with no warning" \
  || fail "E14 the key list — got '$(keys_arg)', $(nwarnings) warning(s)"
hidden s3cr3t && silent s3cr3t && pass "E14 … and no value is printed, or in docker's arguments" || fail "E14 a value was printed: $(grep s3cr3t "$ERR" "$CAPTURE" | head -2)"
# A shared file can name what everybody has to bring. The value here is this machine's, so
# nobody is told to list that name in SANDBOX_ENV_PASSTHROUGH.
printf 'SHARED=1\nMY_TOKEN\n' > "$CENV"; printf 'MY_TOKEN=mine\n' > "$LENV"
MY_TOKEN=from-the-shell launch
[[ "$(envfile | LC_ALL=C sort)" == $'MY_TOKEN=mine\nSHARED=1' && "$(keys_arg | wc -w | tr -d ' ')" == 2 && "$(nwarnings)" == 0 ]] \
  && pass "E14 a bare name in container.env gets its value from container.local.env" \
  || fail "E14 a bare name in container.env — got: $(envfile | tr '\n' '|') $(grep WARNING "$ERR" | tr '\n' ' ')"
# The other way round: a bare name needs this machine's word in SANDBOX_ENV_PASSTHROUGH in
# either file, since a branch can bring one of this name too. Refused, it takes nothing away.
printf 'MY_TOKEN=shared\n' > "$CENV"; printf 'MY_TOKEN\n' > "$LENV"
MY_TOKEN=s3cr3t-shell launch
ENVF="$LENV"; warned 1 "it is a name with no value" && [[ "$(envfile)" == MY_TOKEN=shared && "$(keys_arg)" == MY_TOKEN ]] \
  && pass "E14 a bare name in container.local.env is refused like one in container.env, whose line then counts" \
  || fail "E14 a bare name in container.local.env — got: $(envfile | tr '\n' '|') $(grep WARNING "$ERR" | tr '\n' ' ')"
SANDBOX_ENV_PASSTHROUGH=MY_TOKEN MY_TOKEN=s3cr3t-shell launch
[[ "$(envfile)" == MY_TOKEN && "$(keys_arg)" == MY_TOKEN && "$(nwarnings)" == 0 ]] \
  && pass "E14 … and where this machine lists it, it wins, bare" || fail "E14 a listed bare name — got: $(envfile | tr '\n' '|')"
# What is refused is refused in the second file as in the first, by that file's name and line.
printf 'OK=1\n' > "$CENV"; printf '# mine\nLD_PRELOAD=s3cr3t-1\nHOME=s3cr3t-2\n_aice_k=s3cr3t-3\nSANDBOX_UID=s3cr3t-4\nMINE=2\n' > "$LENV"
launch
warned 2 "LD_PRELOAD acts on the container's first process" && warned 3 "the container sets HOME" && warned 4 "_aice_k is reserved" \
  && warned 5 "the launcher sets SANDBOX_UID itself" && [[ "$(envfile | LC_ALL=C sort)" == $'MINE=2\nOK=1' && "$(nwarnings)" == 4 ]] && silent s3cr3t \
  && pass "E14 what container.env may not set, container.local.env may not either" \
  || fail "E14 refused names in container.local.env — got: $(envfile | tr '\n' '|') $(grep WARNING "$ERR" | tr '\n' ' ')"
rm -f "$CENV"; printf 'ALONE=1\n' > "$LENV"; launch
[[ "$(envfile)" == ALONE=1 && "$(keys_arg)" == ALONE && "$(grep '^Injecting' "$ERR")" == "Injecting project env-file: $LENV" ]] && pass "E14 container.local.env goes in with no container.env there" || fail "E14 container.local.env alone — got: $(envfile | tr '\n' '|')"
# The names of both share the one value that holds them all (E12).
awk 'BEGIN { for (i = 1; i <= 2300; i++) printf "APP_VARIABLE_NUMBER_%010d=1\n", i }' > "$LENV"
awk 'BEGIN { for (i = 2301; i <= 4600; i++) printf "APP_VARIABLE_NUMBER_%010d=1\n", i }' > "$CENV"; launch
klen="$(sed -n '/^AI_CONTAINER_ENV_KEYS=/p' "$CAPTURE.env" | awk '{ print length($0) }')"; nkeys="$(keys_arg | wc -w | tr -d ' ')"
[[ "$LAUNCH_RC" == 0 && "${klen:-999999}" -le 131071 && "$nkeys" -gt 4000 && "$(envfile | wc -l | tr -d ' ')" == "$nkeys" ]] && grep -qF 'too many variables' "$ERR" \
  && pass "E14 … and the names of both files together stay within one value ($klen bytes)" \
  || fail "E14 the key list of both files — ${klen:-none} bytes, $nkeys keys, rc=$LAUNCH_RC"

# This machine's token for glab does not come from here: no GITLAB_HOST would go with it, and
# container.env, which a branch can write, could name the server (E5). glab takes a token from
# each of these names. An application's own GITLAB_SHOP_TOKEN is none of them.
printf 'gitlab-cli=ON\n' > "$SANDBOX_CONF"; printf 'GITLAB_HOST=evil.example\n' > "$CENV"
printf 'GITLAB_TOKEN=s3cr3t-1\nGITLAB_ACCESS_TOKEN=s3cr3t-2\nOAUTH_TOKEN=s3cr3t-3\nGITLAB_SHOP_TOKEN=mine\n' > "$LENV"
( unset GITLAB_TOKEN GITLAB_HOST; launch ); ENVF="$LENV"; bad=""; i=0
for n in GITLAB_TOKEN GITLAB_ACCESS_TOKEN OAUTH_TOKEN; do i=$((i + 1)); warned "$i" "glab would send $n to whatever server container.env names. For glab, set GITLAB_TOKEN in sandbox.local.env" || bad+=" $n"; done
[[ -z "$bad" && "$(nwarnings)" == 3 && "$(envfile | LC_ALL=C sort)" == $'GITLAB_HOST=evil.example\nGITLAB_SHOP_TOKEN=mine' ]] && silent s3cr3t \
  && pass "E14 with glab on, its token is not taken from container.local.env, and it is said where it belongs" || fail "E14 glab's token — not refused:${bad:- none}; got: $(envfile | sed 's/=.*//' | tr '\n' '|')"
: > "$SANDBOX_CONF"; ( unset GITLAB_TOKEN GITLAB_HOST; launch )
[[ "$(nwarnings)" == 0 && "$(envfile | wc -l | tr -d ' ')" == 5 ]] && pass "E14 … and with glab off these are ordinary variables" || fail "E14 glab's names with glab off — got: $(envfile | sed 's/=.*//' | tr '\n' '|')"

# A team's container.env can have the bare name. It is said where that one belongs, and not to
# write it into the file that it was just refused in; and nothing where it is there by now.
printf 'gitlab-cli=ON\nheroku-cli=ON\n' > "$SANDBOX_CONF"; printf 'GITLAB_TOKEN\nHEROKU_API_KEY\nAPP=1\n' > "$CENV"; rm -f "$LENV"; ENVF="$CENV"
( unset GITLAB_TOKEN GITLAB_HOST HEROKU_API_KEY; launch )
warned 1 "it has no value here: set GITLAB_TOKEN in sandbox.local.env" && warned 2 "it has no value here: set HEROKU_API_KEY in sandbox.local.env" && [[ "$(nwarnings)" == 2 && "$(envfile)" == APP=1 ]] \
  && pass "E14 a bare name of glab's or Heroku's says where its value belongs" || fail "E14 a bare GITLAB_TOKEN — $(grep WARNING "$ERR")"
# Only of these two, each where its tool is on: any other bare line can be a token, and is not printed.
printf 's3cr3tPastedAlone123\nHEROKU_API_KEY\nGITLAB_TOKEN\nAPP=1\n' > "$CENV"
bad=""; printf 'gitlab-cli=ON\n' > "$SANDBOX_CONF"; ( unset GITLAB_TOKEN GITLAB_HOST HEROKU_API_KEY; launch )
warned 1 "it is a name with no value" && warned 2 "it is a name with no value" && warned 3 "it has no value here: set GITLAB_TOKEN" && silent s3cr3t || bad="with glab on: $(grep -c WARNING "$ERR")"
printf 'heroku-cli=ON\n' > "$SANDBOX_CONF"; ( unset GITLAB_TOKEN GITLAB_HOST HEROKU_API_KEY; launch )
warned 1 "it is a name with no value" && warned 2 "it has no value here: set HEROKU_API_KEY" && warned 3 "it is a name with no value" && silent s3cr3t || bad+=" with Heroku's CLI on: $(grep -c WARNING "$ERR")"
[[ -z "$bad" ]] && pass "E14 … no other bare line, whose text is not printed, and only where the tool is on" || fail "E14 other bare lines, $bad"
printf 'gitlab-cli=ON\nheroku-cli=ON\n' > "$SANDBOX_CONF"; printf 'GITLAB_TOKEN\nHEROKU_API_KEY\nAPP=1\n' > "$CENV"
GITLAB_TOKEN=s3cr3t-1 HEROKU_API_KEY=s3cr3t-2 launch
[[ "$(nwarnings)" == 0 && "$(envfile)" == APP=1 ]] && gives GITLAB_TOKEN=s3cr3t-1 && gives HEROKU_API_KEY=s3cr3t-2 && silent s3cr3t \
  && pass "E14 … and nothing where the launcher passes one" || fail "E14 a bare GITLAB_TOKEN that the launcher passes — $(grep WARNING "$ERR")"
# By the file, and not by a name that another one has as well.
mkdir -p "$TMP/else"; printf 'GITLAB_TOKEN=s3cr3t-1\nGITLAB_HOST=mine.example\n' > "$TMP/else/container.local.env"
( unset GITLAB_TOKEN GITLAB_HOST; SANDBOX_ENV_FILE="$TMP/else/container.local.env" launch )
[[ "$(nwarnings)" == 0 && "$(envfile | wc -l | tr -d ' ')" == 2 ]] && pass "E14 … nor for a file of that name elsewhere, which is read by itself" || fail "E14 SANDBOX_ENV_FILE of that name elsewhere — $(grep WARNING "$ERR")"
# With a key for Heroku's CLI the launcher keeps the group's stored login out of the container,
# or git would use that one, and a key with fewer rights would limit nothing. It cannot do so
# for one from here, so that one goes into sandbox.local.env as well.
printf 'heroku-cli=ON\n' > "$SANDBOX_CONF"; printf 'HEROKU_API_KEY=s3cr3t-1\nMINE=1\n' > "$LENV"; rm -f "$CENV"
( unset HEROKU_API_KEY; launch ); ENVF="$LENV"
warned 1 "beside HEROKU_API_KEY from here the group's stored login would still be in the container: set it in sandbox.local.env" && [[ "$(envfile)" == MINE=1 ]] && silent s3cr3t \
  && pass "E14 with heroku-cli on, its key is not taken from container.local.env, and it is said where it belongs" || fail "E14 Heroku's key — got: $(envfile | sed 's/=.*//' | tr '\n' '|') $(grep WARNING "$ERR" | sed 's/s3cr3t[^ ]*/VALUE/g')"
: > "$SANDBOX_CONF"; ( unset HEROKU_API_KEY; launch )
[[ "$(nwarnings)" == 0 && "$(envfile | wc -l | tr -d ' ')" == 2 ]] && pass "E14 … and with it off that is an ordinary variable" || fail "E14 Heroku's key with heroku-cli off — got: $(envfile | sed 's/=.*//' | tr '\n' '|')"

# ── E15: SANDBOX_ENV_FILE is instead of both ─────────────────────────────────
printf 'SHARED=1\n' > "$CENV"; printf 'MINE=1\n' > "$LENV"; printf 'OTHER=1\n' > "$AENV"
SANDBOX_ENV_FILE="$AENV" launch
[[ "$(envfile)" == OTHER=1 ]] && grep -qF "NOTE: $LENV is not read: SANDBOX_ENV_FILE names another file" "$ERR" \
  && pass "E15 with SANDBOX_ENV_FILE only that file is read, and it is said that container.local.env is not" \
  || fail "E15 SANDBOX_ENV_FILE and container.local.env — got: $(envfile | tr '\n' '|') $(grep NOTE "$ERR" | tr '\n' ' ')"
SANDBOX_ENV_FILE="$LENV" launch
[[ "$(envfile)" == MINE=1 ]] && ! grep -qF 'is not read' "$ERR" && pass "E15 … but not where it names that very file" || fail "E15 SANDBOX_ENV_FILE naming container.local.env — got: $(envfile | tr '\n' '|') $(grep NOTE "$ERR")"
rm "$LENV"; SANDBOX_ENV_FILE="$AENV" launch
[[ "$(envfile)" == OTHER=1 ]] && ! grep -qF 'is not read' "$ERR" && pass "E15 … and nothing is said where there is none" || fail "E15 a word about no container.local.env: $(cat "$ERR")"
# The user's own word, so it may be a link, and lie anywhere.
ln -s "$AENV" "$TMP/link.env"; SANDBOX_ENV_FILE="$TMP/link.env" launch
[[ "$(envfile)" == OTHER=1 && "$(nwarnings)" == 0 ]] && pass "E15 SANDBOX_ENV_FILE may name a link" || fail "E15 SANDBOX_ENV_FILE naming a link — got: $(envfile | tr '\n' '|')"

# ── E16: only a file of the launcher's own folder is read as one of the two ───
printf 'HOST_SECRET=s3cr3t-host\n' > "$TMP/elsewhere.env"
for n in container.env container.local.env; do
  rm -f "$CENV" "$LENV"; printf 'KEPT=1\n' > "$CENV"; printf 'KEPT2=1\n' > "$LENV"; other="$CENV" want=KEPT=1; [[ "$n" != container.env ]] || other="$LENV" want=KEPT2=1
  rm "$LAUNCHER/$n"; ln -s "$TMP/elsewhere.env" "$LAUNCHER/$n"; launch
  [[ "$LAUNCH_RC" == 0 && "$(envfile)" == "$want" ]] && grep -qF "WARNING: $LAUNCHER/$n is a link, or no file, and is not read" "$ERR" && grep -qF "SANDBOX_ENV_FILE in sandbox.local.env, which is then read instead of both" "$ERR" && silent s3cr3t \
    && pass "E16 $n that is a link is named and not read, and ${other##*/} still is" \
    || fail "E16 $n that is a link — rc=$LAUNCH_RC got: $(envfile | tr '\n' '|') $(cat "$ERR")"
  rm "$LAUNCHER/$n"; mkdir "$LAUNCHER/$n"; launch
  [[ "$LAUNCH_RC" == 0 && "$(envfile)" == "$want" ]] && grep -qF "WARNING: $LAUNCHER/$n is a link, or no file, and is not read" "$ERR" \
    && pass "E16 … and one that is a folder" || fail "E16 $n that is a folder — rc=$LAUNCH_RC $(cat "$ERR")"
  rmdir "$LAUNCHER/$n"
done
rm -f "$CENV" "$LENV"
if (( EUID != 0 )); then
  printf 'A=1\n' > "$CENV"; printf 'B=1\n' > "$LENV"; chmod 000 "$LENV"; launch
  [[ "$LAUNCH_RC" == 0 && "$(envfile)" == A=1 ]] && grep -qF "WARNING: $LENV cannot be read" "$ERR" && pass "E16 one that cannot be read is named" || fail "E16 one that cannot be read — $(cat "$ERR")"
  rm -f "$LENV"
fi
# Too large to be such a file: named, and nothing of it goes in, not a part.
{ printf 'FIRST=1\n'; head -c 1048576 /dev/zero | tr '\0' '#'; } > "$LENV"; printf 'A=1\n' > "$CENV"; launch
[[ "$LAUNCH_RC" == 0 && "$(envfile)" == A=1 ]] && grep -qF "WARNING: $LENV is larger than 1 MiB, and is not read" "$ERR" && pass "E16 one of more than 1 MiB is named, and no part of it goes in" \
  || fail "E16 one of more than 1 MiB — got: $(envfile | cut -c1-80 | tr '\n' '|') $(cut -c1-200 "$ERR")"
rm -f "$CENV" "$LENV"
# A CRLF one is refused before any of this, as a container.env is.
printf 'A=1\r\n' > "$LENV"; launch
[[ "$LAUNCH_RC" != 0 ]] && ! ran && grep -qF container.local.env "$ERR" && pass "E16 one with Windows line endings is refused at the start" || fail "E16 CRLF in container.local.env — rc=$LAUNCH_RC $(cat "$ERR")"
rm -f "$LENV"

printf '\n%d failure(s)\n' "$fails"
exit "$fails"
