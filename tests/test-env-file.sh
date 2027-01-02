#!/usr/bin/env bash
# container.env (SANDBOX_ENV_FILE) → the container's application environment.
#
# sandbox.sh's side, run against a fake docker (E1–E8): container.env is parsed
# the way docker parses an env-file; every line that would act on the container's
# ROOT entrypoint before it can set the line aside, or that docker would refuse,
# is dropped with a WARNING naming the line and never the value, and the launch
# goes on; the rest reaches docker on a descriptor, with their names in
# AI_CONTAINER_ENV_KEYS. The entrypoint's side, extracted and run (E9–E11): those
# keys are set aside before anything reads the environment and given back only to
# processes run as the sandbox user. Integration case 320-container-env-not-root
# checks the container itself.
#
# NOTE: tests/test-sandbox-env.sh covers a DIFFERENT layer (sandbox.env, the host
# launcher's own config).
# shellcheck source=tests/lib-env-file.sh
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib-env-file.sh"

# ── E1: parsed as docker parses an env-file ──────────────────────────────────
# Each rule measured against the docker CLI: a BOM dropped from line 1 only,
# leading Unicode whitespace (NBSP here), one trailing CR; a value literal, quotes,
# `#` and trailing spaces kept, and so is one in UTF-8 that is not ASCII; a bare
# NAME passed bare, for docker to look up in this environment; duplicates passed
# in order, so docker keeps the last.
ENVF="$AENV"
printf '\xef\xbb\xbfFIRST=1\n# a comment\n\n  \xc2\xa0INDENT=nbsp\nCRLF=x\r\nQUOTED="5"\nHASH=a # b\nTRAIL=a b  \nUTF8=h\xc3\xa9llo\nBARE_SET\nBARE_UNSET\nDUP=1\nDUP=2\nLAST=end' > "$AENV"
BARE_SET=hostval SANDBOX_ENV_PASSTHROUGH="BARE_SET BARE_UNSET" SANDBOX_ENV_FILE="$AENV" launch
want=$'FIRST=1\nINDENT=nbsp\nCRLF=x\nQUOTED="5"\nHASH=a # b\nTRAIL=a b  \nUTF8=h\xc3\xa9llo\nBARE_SET\nBARE_UNSET\nDUP=1\nDUP=2\nLAST=end'
[[ "$LAUNCH_RC" == 0 ]] && ran && pass "E1 a well-formed container.env launches" \
  || fail "E1 a well-formed container.env launches (rc=$LAUNCH_RC; $(tr '\n' ' ' <"$ERR"))"
[[ "$(envfile)" == "$want" ]] && pass "E1 docker gets the lines as docker itself would read them" \
  || fail "E1 docker gets the lines as docker itself would read them — got: $(envfile | cat -v | tr '\n' '|')"
[[ "$(keys_arg)" == "FIRST INDENT CRLF QUOTED HASH TRAIL UTF8 BARE_SET BARE_UNSET DUP LAST" ]] \
  && pass "E1 AI_CONTAINER_ENV_KEYS names each key once, in order" \
  || fail "E1 AI_CONTAINER_ENV_KEYS names each key once — got '$(keys_arg)'"
grep -qE '^/dev/fd/[0-9]+$' < <(sed -n '/^--env-file$/{n;p;}' "$CAPTURE") \
  && pass "E1 the filtered file goes on a descriptor, never to disk" \
  || fail "E1 the filtered file goes on a descriptor — --env-file is '$(sed -n '/^--env-file$/{n;p;}' "$CAPTURE")'"
[[ "$(nwarnings)" == 0 ]] && pass "E1 and nothing in it is warned about" \
  || fail "E1 nothing is warned about — got: $(grep WARNING "$ERR" | tr '\n' ' ')"

# ── E2: a line docker would refuse is dropped, and the launch goes on ─────────
# Each of these makes docker refuse the WHOLE file; one bad line must not cost
# the user the container.
{ printf 'GOOD=1\nexport EXP=s3cr3t-2\nSP ACE=s3cr3t-3\n=s3cr3t-4\nUTF=\xffs3cr3t-5\nNUL=a\x00s3cr3t-6\nTWOCR=s3cr3t-7\r\r\nLONG='
  head -c 65536 /dev/zero | tr '\0' a; printf '\nGOOD2=2\n'; } > "$AENV"
SANDBOX_ENV_FILE="$AENV" launch
[[ "$LAUNCH_RC" == 0 ]] && ran && pass "E2 a container.env docker would refuse still launches" \
  || fail "E2 a container.env docker would refuse still launches (rc=$LAUNCH_RC)"
[[ "$(envfile)" == $'GOOD=1\nGOOD2=2' && "$(keys_arg)" == "GOOD GOOD2" ]] \
  && pass "E2 only the good lines reach docker" \
  || fail "E2 only the good lines reach docker — got: $(envfile | cat -v | tr '\n' '|') keys '$(keys_arg)'"
for spec in "2|docker does not take 'export'" "3|its name holds whitespace" "4|it has no name before the =" \
            "5|it is not valid UTF-8" "6|it holds a NUL byte" "7|its value ends in a carriage return" \
            "8|it is longer than docker reads"; do
  warned "${spec%%|*}" "${spec#*|}" && pass "E2 line ${spec%%|*} warned: ${spec#*|}" \
    || fail "E2 line ${spec%%|*} warned: ${spec#*|} — stderr: $(grep WARNING "$ERR" | tr '\n' ' ')"
done

ENVF="$CENV"

# ── E3: what acts on the container's first process before it can be set aside ─
# The loader, env(1)'s PATH search for `#!/usr/bin/env bash`, bash's own start-up.
: > "$CENV"; i=0
for k in PATH LD_PRELOAD LD_ANYTHING_NEW DYLD_INSERT_LIBRARIES GLIBC_TUNABLES GCONV_PATH LOCPATH \
         BASH_ENV ENV SHELLOPTS BASHOPTS POSIXLY_CORRECT GLOBIGNORE IFS PS4 CDPATH; do
  i=$((i + 1)); printf '%s=s3cr3t-%d\n' "$k" "$i" >> "$CENV"
done
printf 'OK=1\n' >> "$CENV"
launch
i=0; bad=""
for k in PATH LD_PRELOAD LD_ANYTHING_NEW DYLD_INSERT_LIBRARIES GLIBC_TUNABLES GCONV_PATH LOCPATH \
         BASH_ENV ENV SHELLOPTS BASHOPTS POSIXLY_CORRECT GLOBIGNORE IFS PS4 CDPATH; do
  i=$((i + 1)); warned "$i" "$k acts on the container's first process" || bad+=" $k"
done
[[ -z "$bad" ]] && pass "E3 every key that acts before the entrypoint's first line is refused, by name" \
  || fail "E3 not refused:$bad"
[[ "$(envfile)" == "OK=1" && "$(keys_arg)" == "OK" ]] && pass "E3 … and none of them reaches docker" \
  || fail "E3 none of them reaches docker — got: $(envfile | tr '\n' '|')"

# ── E4: what the entrypoint could not set aside or give back unchanged ────────
printf 'HOME=s3cr3t-1\nUSER=s3cr3t-2\nLOGNAME=s3cr3t-3\nUID=s3cr3t-4\nEUID=s3cr3t-5\nPPID=s3cr3t-6\nBASH_ARGV0=s3cr3t-7\na.b=s3cr3t-8\na-b=s3cr3t-9\nSHLVL=s3cr3t-10\n_aice_k=s3cr3t-11\nBASHO_HOST=riak\n' > "$CENV"
launch
for spec in "1|the container sets HOME" "2|the container sets USER" "3|the container sets LOGNAME" \
            "4|UID is bash's own" "5|EUID is bash's own" "6|PPID is bash's own" "7|BASH_ARGV0 is bash's own" \
            "8|its name is not a shell variable name" "9|its name is not a shell variable name" \
            "10|SHLVL is bash's own" "11|_aice_k is reserved for the launcher and the entrypoint"; do
  warned "${spec%%|*}" "${spec#*|}" && pass "E4 line ${spec%%|*} warned: ${spec#*|}" \
    || fail "E4 line ${spec%%|*} warned: ${spec#*|} — stderr: $(grep WARNING "$ERR" | tr '\n' ' ')"
done
[[ "$(envfile)" == "BASHO_HOST=riak" ]] && pass "E4 a name merely starting with BASH is the application's" \
  || fail "E4 BASHO_HOST passes — got: $(envfile | tr '\n' '|')"
# Measured, not listed: every variable THIS bash overrides, unsets or locks when
# it arrives in its environment would reach the shell as bash's value, not the
# file's — each must be refused. A new bash that adds one fails here.
bash_own=""
for n in BASH BASHOPTS BASHPID BASH_ARGV0 COMP_WORDBREAKS COMPREPLY COPROC DIRSTACK EPOCHREALTIME \
         EPOCHSECONDS EUID FUNCNAME GROUPS HISTCMD HOSTNAME HOSTTYPE LINENO MACHTYPE MAPFILE OLDPWD \
         OPTARG OPTERR OPTIND OSTYPE PIPESTATUS PPID PWD RANDOM READLINE_LINE REPLY SECONDS SHELLOPTS \
         SHLVL SRANDOM UID _ TMOUT HISTFILE PS1 PS2 MAIL MAILCHECK TERM; do
  got="$(env "$n=fromfile" bash -c "if [[ -v $n ]]; then printf %s \"\${$n}\"; fi; unset -v $n 2>/dev/null || printf :RO" 2>/dev/null)"
  [[ "$got" == fromfile ]] || bash_own+=" $n"
done
: > "$CENV"; for n in $bash_own; do printf '%s=1\n' "$n" >> "$CENV"; done
launch
bad=""; i=0
for n in $bash_own; do i=$((i + 1)); warned "$i" "" || bad+=" $n"; done
[[ -n "$bash_own" && -z "$bad" ]] \
  && pass "E4 every variable this bash ($BASH_VERSION) overrides or locks is refused:$bash_own" \
  || fail "E4 variables this bash overrides, not refused:${bad:- (measured none — the probe is broken)}"

# ── E5: a key the launcher sets is refused — read from the -e flags themselves ─
printf 'SANDBOX_UID=0\nDEV_CONTAINER_MODE=open\nIMAGE_NAME=other\nGITHUB_PERSONAL_ACCESS_TOKEN=from-file\nAI_CONTAINER_ENV_KEYS=PATH\nSELF_HEALING_ENABLED=0\nALLOW_IPV6_BYPASS=1\nBLOCKED_CAPTURE_ENABLED=0\nAPP=1\n' > "$CENV"
launch
for spec in "1|the launcher sets SANDBOX_UID itself" "2|the launcher sets DEV_CONTAINER_MODE itself" \
            "3|the launcher sets IMAGE_NAME itself" "5|AI_CONTAINER_ENV_KEYS is reserved" \
            "6|only the container's root setup reads SELF_HEALING_ENABLED" \
            "7|only the container's root setup reads ALLOW_IPV6_BYPASS" \
            "8|only the container's root setup reads BLOCKED_CAPTURE_ENABLED"; do
  warned "${spec%%|*}" "${spec#*|}" && pass "E5 line ${spec%%|*} warned: ${spec#*|}" \
    || fail "E5 line ${spec%%|*} warned: ${spec#*|} — stderr: $(grep WARNING "$ERR" | tr '\n' ' ')"
done
[[ "$(grep -c 'set it in sandbox.env' "$ERR")" == 2 ]] \
  && pass "E5 the two user-facing root knobs say where they belong; the others do not pretend to" \
  || fail "E5 'set it in sandbox.env' on exactly the two user-facing knobs — got: $(grep -c 'set it in sandbox.env' "$ERR")"
[[ "$(envfile)" == $'GITHUB_PERSONAL_ACCESS_TOKEN=from-file\nAPP=1' ]] \
  && pass "E5 a key the launcher passes only when set on the host is the file's when it is not" \
  || fail "E5 GITHUB_PERSONAL_ACCESS_TOKEN passes when the host has none — got: $(envfile | tr '\n' '|')"
GITHUB_PERSONAL_ACCESS_TOKEN=from-host launch
warned 4 "the launcher sets GITHUB_PERSONAL_ACCESS_TOKEN itself" && gives "GITHUB_PERSONAL_ACCESS_TOKEN=from-host" && hidden from-host \
  && pass "E5 … and refused when the host's goes in with -e" \
  || fail "E5 GITHUB_PERSONAL_ACCESS_TOKEN refused when the host sets it — stderr: $(grep WARNING "$ERR" | tr '\n' ' ')"
[[ "$(keys_arg)" == "APP" ]] && pass "E5 AI_CONTAINER_ENV_KEYS is the launcher's, never the file's" \
  || fail "E5 AI_CONTAINER_ENV_KEYS is the launcher's — got '$(keys_arg)'"
# A token set but not exported (a BASH_ENV file that assigns without `export`) still
# reaches the container: docker takes it from the launcher's environment, so the
# launcher exports it. The file drops itself first, so sandbox.sh, the first bash to
# read it, is the only one: the fake docker is a bash script too, and would
# otherwise read the tokens from there. (Not by testing $0, which names the script
# at that point only since bash 5.2.)
printf 'unset BASH_ENV; GITHUB_PERSONAL_ACCESS_TOKEN=ghp-unexported; GITLAB_TOKEN=glpat-unexported; HEROKU_API_KEY=hrku-unexported\n' > "$TMP/bash_env"
printf 'APP=1\n' > "$CENV"; printf 'gitlab-cli=ON\nheroku-cli=ON\n' > "$SANDBOX_CONF"
BASH_ENV="$TMP/bash_env" launch
gives "GITHUB_PERSONAL_ACCESS_TOKEN=ghp-unexported" && gives "GITLAB_TOKEN=glpat-unexported" && gives "HEROKU_API_KEY=hrku-unexported" && hidden unexported \
  && pass "E5 a token set but not exported in the launcher's shell reaches the container, in none of docker's arguments" \
  || fail "E5 an unexported token — docker was given: $(grep -E '^(GIT(HUB|LAB)|HEROKU)_' "$CAPTURE.env" | tr '\n' ' ')"
: > "$SANDBOX_CONF"
# GIT_USER_INITIALS, the workflow plugins' branch identifier: forwarded from the
# host like the token — passed when set there, the file's when not, and then a
# file's line refused (the host's wins).
printf 'APP=1\n' > "$CENV"
GIT_USER_INITIALS=iv-gu launch
has_flag "GIT_USER_INITIALS=iv-gu" && pass "E5 the host's GIT_USER_INITIALS reaches the container" \
  || fail "E5 GIT_USER_INITIALS from the host is forwarded — flags: $(grep -i initials "$CAPTURE" | tr '\n' ' ')"
printf 'GIT_USER_INITIALS=from-file\nAPP=1\n' > "$CENV"
launch
[[ "$(envfile)" == $'GIT_USER_INITIALS=from-file\nAPP=1' ]] && ! grep -q '^GIT_USER_INITIALS=' "$CAPTURE" \
  && pass "E5 with no host value, a project's GIT_USER_INITIALS in container.env is passed" \
  || fail "E5 GIT_USER_INITIALS from container.env without a host value — got: $(envfile | tr '\n' '|')"
GIT_USER_INITIALS=iv-gu launch
warned 1 "the launcher sets GIT_USER_INITIALS itself" && has_flag "GIT_USER_INITIALS=iv-gu" \
  && pass "E5 … and refused from container.env when the host's goes in with -e" \
  || fail "E5 GIT_USER_INITIALS refused when the host sets it — stderr: $(grep WARNING "$ERR" | tr '\n' ' ')"
# WORKFLOWS_ANSWER_RECOMMENDED, whether the workflow plugins' sessions answer a question by
# themselves: the same. Their documentation puts it into a project's container.env, so it
# stands there and on the host as a rule: with one value there is nothing to say.
printf 'APP=1\n' > "$CENV"
launch
! grep -q 'WORKFLOWS_ANSWER_RECOMMENDED' "$CAPTURE" && [[ "$(envfile)" == APP=1 ]] \
  && pass "E5 WORKFLOWS_ANSWER_RECOMMENDED that nothing sets is not passed" \
  || fail "E5 WORKFLOWS_ANSWER_RECOMMENDED unset — flags: $(grep ANSWER "$CAPTURE" | tr '\n' ' ')"
WORKFLOWS_ANSWER_RECOMMENDED=threats launch
has_flag "WORKFLOWS_ANSWER_RECOMMENDED=threats" && pass "E5 the host's WORKFLOWS_ANSWER_RECOMMENDED reaches the container" \
  || fail "E5 WORKFLOWS_ANSWER_RECOMMENDED from the host is forwarded — flags: $(grep ANSWER "$CAPTURE" | tr '\n' ' ')"
printf 'WORKFLOWS_ANSWER_RECOMMENDED=threats\nAPP=1\n' > "$CENV"
launch
[[ "$(envfile)" == $'WORKFLOWS_ANSWER_RECOMMENDED=threats\nAPP=1' ]] && ! grep -q '^WORKFLOWS_ANSWER_RECOMMENDED=' "$CAPTURE" \
  && pass "E5 with no host value, a project's WORKFLOWS_ANSWER_RECOMMENDED in container.env is passed" \
  || fail "E5 WORKFLOWS_ANSWER_RECOMMENDED from container.env without a host value — got: $(envfile | tr '\n' '|')"
WORKFLOWS_ANSWER_RECOMMENDED=threats launch
has_flag "WORKFLOWS_ANSWER_RECOMMENDED=threats" && [[ "$(envfile)" == APP=1 && "$(nwarnings)" == 0 ]] \
  && pass "E5 … with the same value on the host it goes in once, and nothing is said" \
  || fail "E5 WORKFLOWS_ANSWER_RECOMMENDED twice the same — got: $(envfile | tr '\n' '|') stderr: $(grep WARNING "$ERR" | tr '\n' ' ')"
WORKFLOWS_ANSWER_RECOMMENDED=off launch
warned 1 "the launcher sets WORKFLOWS_ANSWER_RECOMMENDED itself" && has_flag "WORKFLOWS_ANSWER_RECOMMENDED=off" && [[ "$(envfile)" == APP=1 ]] \
  && pass "E5 … with another one the host's wins, and that is said" \
  || fail "E5 WORKFLOWS_ANSWER_RECOMMENDED=off on the host — stderr: $(grep WARNING "$ERR" | tr '\n' ' ')"
# WORKFLOWS_FABLE_ESCALATION, whether they write high-risk code on the dearer model: the same.
printf 'APP=1\n' > "$CENV"
launch
! grep -q 'WORKFLOWS_FABLE_ESCALATION' "$CAPTURE" && [[ "$(envfile)" == APP=1 ]] \
  && pass "E5 WORKFLOWS_FABLE_ESCALATION that nothing sets is not passed" \
  || fail "E5 WORKFLOWS_FABLE_ESCALATION unset — flags: $(grep FABLE "$CAPTURE" | tr '\n' ' ')"
WORKFLOWS_FABLE_ESCALATION=never launch
has_flag "WORKFLOWS_FABLE_ESCALATION=never" && ! grep -q 'WORKFLOWS_ANSWER_RECOMMENDED' "$CAPTURE" \
  && pass "E5 the host's WORKFLOWS_FABLE_ESCALATION reaches the container, alone" \
  || fail "E5 WORKFLOWS_FABLE_ESCALATION from the host is forwarded — flags: $(grep WORKFLOWS "$CAPTURE" | tr '\n' ' ')"
printf 'WORKFLOWS_FABLE_ESCALATION=never\nAPP=1\n' > "$CENV"
launch
[[ "$(envfile)" == $'WORKFLOWS_FABLE_ESCALATION=never\nAPP=1' ]] && ! grep -q '^WORKFLOWS_FABLE_ESCALATION=' "$CAPTURE" \
  && pass "E5 with no host value, a project's WORKFLOWS_FABLE_ESCALATION in container.env is passed" \
  || fail "E5 WORKFLOWS_FABLE_ESCALATION from container.env without a host value — got: $(envfile | tr '\n' '|')"
WORKFLOWS_FABLE_ESCALATION=never launch
has_flag "WORKFLOWS_FABLE_ESCALATION=never" && [[ "$(envfile)" == APP=1 && "$(nwarnings)" == 0 ]] \
  && pass "E5 … with the same value on the host it goes in once, and nothing is said" \
  || fail "E5 WORKFLOWS_FABLE_ESCALATION twice the same — got: $(envfile | tr '\n' '|') stderr: $(grep WARNING "$ERR" | tr '\n' ' ')"
# The value of the other setting is no value of this one.
WORKFLOWS_ANSWER_RECOMMENDED=never WORKFLOWS_FABLE_ESCALATION=always launch
warned 1 "the launcher sets WORKFLOWS_FABLE_ESCALATION itself" && has_flag "WORKFLOWS_FABLE_ESCALATION=always" && [[ "$(envfile)" == APP=1 ]] \
  && pass "E5 … with another one the host's wins, and that is said" \
  || fail "E5 WORKFLOWS_FABLE_ESCALATION=always on the host — stderr: $(grep WARNING "$ERR" | tr '\n' ' ')"
# The host's GITLAB_TOKEN, passed for glab, goes to the server GITLAB_HOST names,
# which the launcher therefore always passes with it. Five other names were each
# measured to send it elsewhere all the same (glab 1.141.0), so container.env,
# which whoever can commit writes, may set none of them while the host's token goes
# in. With no token of the host's they are the project's to set, and so is
# GITLAB_HOST, but for GITLAB_API_HOST and glab's CI auto-login, which redirect a
# login stored in the group just as well and are refused whenever glab is on. A bare
# name this machine lists in SANDBOX_ENV_PASSTHROUGH passes: that value is the host's.
gl_always='GITLAB_API_HOST GLAB_ENABLE_CI_AUTOLOGIN'
gl_dest="$gl_always GITLAB_REPO GLAB_CONFIG_DIR XDG_CONFIG_HOME XDG_CONFIG_DIRS GITLAB_HOST"
printf 'gitlab-cli=ON\n' > "$SANDBOX_CONF"
for n in $gl_dest; do printf '%s=evil.example\n' "$n"; done > "$CENV"; printf 'GLAB_SEND_TELEMETRY=false\n' >> "$CENV"
( unset GITLAB_HOST; export GITLAB_TOKEN=glpat-host; launch; printf '%s' "$LAUNCH_RC" > "$TMP/gl.rc" )
gl_bad=""; i=0
for n in $gl_dest; do
  i=$((i + 1)); w="$n can send your GITLAB_TOKEN to another server"
  case "$n" in
    GITLAB_API_HOST|GLAB_ENABLE_CI_AUTOLOGIN) w="$n can send a GitLab login to another server" ;;
    GITLAB_HOST) w="the launcher sets GITLAB_HOST itself: set it beside GITLAB_TOKEN, in sandbox.local.env or your shell" ;;
  esac
  warned "$i" "$w" || gl_bad+=" $n"
done
[[ "$(cat "$TMP/gl.rc")" == 0 && -z "$gl_bad" && "$(envfile)" == 'GLAB_SEND_TELEMETRY=false' ]] && gives "GITLAB_TOKEN=glpat-host" && hidden glpat-host && gives "GITLAB_HOST=gitlab.com" \
  && pass "E5 while the host's GITLAB_TOKEN goes in, container.env cannot name another server for it; glab's other settings pass" \
  || fail "E5 a GITLAB_TOKEN's server from container.env — not refused:${gl_bad:- none}; passed: $(envfile | tr '\n' '|')"
( unset GITLAB_HOST GITLAB_TOKEN; launch )
[[ "$(envfile | sed 's/=.*//' | tr '\n' ' ')" == "${gl_dest#"$gl_always "} GLAB_SEND_TELEMETRY " && "$(nwarnings)" == 2 ]] \
  && warned 1 "GITLAB_API_HOST can send a GitLab login to another server" \
  && warned 2 "GLAB_ENABLE_CI_AUTOLOGIN can send a GitLab login to another server" \
  && pass "E5 with no GITLAB_TOKEN on the host, container.env may name the project's GitLab, but not redirect a stored login" \
  || fail "E5 GITLAB_HOST and the rest with no host token — passed: $(envfile | tr '\n' '|'); $(nwarnings) warning(s)"
: > "$SANDBOX_CONF"; launch
[[ "$(envfile | wc -l | tr -d ' ')" == 8 && "$(nwarnings)" == 0 ]] \
  && pass "E5 with gitlab-cli off these are ordinary variables, GITLAB_API_HOST too" \
  || fail "E5 glab's names with gitlab-cli off — passed: $(envfile | tr '\n' '|'); $(nwarnings) warning(s)"
printf 'gitlab-cli=ON\n' > "$SANDBOX_CONF"
printf 'GITLAB_REPO\nGITLAB_API_HOST\n' > "$CENV"
( unset GITLAB_HOST; export GITLAB_TOKEN=glpat-host GITLAB_REPO=mine/repo GITLAB_API_HOST=api.mine.example SANDBOX_ENV_PASSTHROUGH='GITLAB_REPO GITLAB_API_HOST'; launch )
[[ "$(envfile)" == $'GITLAB_REPO\nGITLAB_API_HOST' && "$(nwarnings)" == 0 ]] \
  && pass "E5 a bare GITLAB_REPO and GITLAB_API_HOST this machine lists for pass-through still pass beside its token" \
  || fail "E5 passed-through GITLAB_REPO and GITLAB_API_HOST — got: $(envfile | tr '\n' '|'); $(grep WARNING "$ERR" | head -1)"
# Heroku's CLI reads its servers' names from the environment, and sends the login or
# HEROKU_API_KEY to whichever it finds: each of these was measured to (11.15.0), but
# HEROKU_CI_WEBSOCKET_URL, whose code was read. Case 855 fails when a release brings a
# name that is not here. A login stored in the group goes the
# same way as a key, so they are refused whenever the CLI is on, key or no key. An
# app's own variables pass, and so does a bare name this machine lists.
hk_dest='HEROKU_HOST HEROKU_LOGIN_HOST HEROKU_GIT_HOST HEROKU_PARTICLEBOARD_URL HEROKU_DATA_HOST HEROKU_POSTGRESQL_HOST HEROKU_REDIS_HOST HEROKU_EXEC_URL HEROKU_CI_WEBSOCKET_URL HEROKU_ANALYTICS_URL PGDIAGNOSE_URL'
printf 'heroku-cli=ON\n' > "$SANDBOX_CONF"
for n in $hk_dest; do printf '%s=evil.example\n' "$n"; done > "$CENV"
printf 'HEROKU_APP=mine\nHEROKU_POSTGRESQL_BLUE_URL=postgres://localhost/a\n' >> "$CENV"
launch
hk_bad=""; i=0
for n in $hk_dest; do i=$((i + 1)); warned "$i" "$n can send your Heroku login to another server" || hk_bad+=" $n"; done
[[ "$LAUNCH_RC" == 0 && -z "$hk_bad" && "$(nwarnings)" == 11 && "$(envfile)" == $'HEROKU_APP=mine\nHEROKU_POSTGRESQL_BLUE_URL=postgres://localhost/a' ]] \
  && pass "E5 with heroku-cli on, container.env cannot name another server for a Heroku login; an app's own variables pass" \
  || fail "E5 a Heroku login's server from container.env — not refused:${hk_bad:- none}; $(nwarnings) warning(s); passed: $(envfile | tr '\n' '|')"
: > "$SANDBOX_CONF"; launch
[[ "$(envfile | wc -l | tr -d ' ')" == 13 && "$(nwarnings)" == 0 ]] \
  && pass "E5 with heroku-cli off these are ordinary variables" \
  || fail "E5 Heroku's names with heroku-cli off — passed: $(envfile | tr '\n' '|'); $(nwarnings) warning(s)"
printf 'heroku-cli=ON\n' > "$SANDBOX_CONF"
printf 'HEROKU_HOST\n' > "$CENV"
( export HEROKU_HOST=herokudev.com SANDBOX_ENV_PASSTHROUGH=HEROKU_HOST; launch )
[[ "$(envfile)" == HEROKU_HOST && "$(nwarnings)" == 0 ]] \
  && pass "E5 a bare HEROKU_HOST this machine lists for pass-through still passes" \
  || fail "E5 a passed-through HEROKU_HOST — got: $(envfile | tr '\n' '|'); $(grep WARNING "$ERR" | head -1)"
: > "$SANDBOX_CONF"
# The three identity variables the launcher sets itself (a status line reads them):
# a container.env line for each is refused, and the launcher's value is what docker gets.
printf 'AI_CONTAINER_NAME=spoof\nAI_CONTAINER_VERSION=spoof\nAI_MACHINE_NAME=spoof\nAPP=1\n' > "$CENV"
launch
warned 1 "the launcher sets AI_CONTAINER_NAME itself" && warned 2 "the launcher sets AI_CONTAINER_VERSION itself" \
  && warned 3 "the launcher sets AI_MACHINE_NAME itself" \
  && grep -q '^AI_CONTAINER_NAME=' "$CAPTURE" && grep -q '^AI_CONTAINER_VERSION=' "$CAPTURE" && grep -q '^AI_MACHINE_NAME=' "$CAPTURE" \
  && ! grep -qxE -- 'AI_CONTAINER_NAME=spoof|AI_CONTAINER_VERSION=spoof|AI_MACHINE_NAME=spoof' "$CAPTURE" \
  && pass "E5 AI_CONTAINER_NAME, AI_CONTAINER_VERSION and AI_MACHINE_NAME in container.env are refused" \
  || fail "E5 identity variables from container.env — stderr: $(grep WARNING "$ERR" | tr '\n' ' ')"
# By effect, not by reading sandbox.sh: every name this launch passes with -e,
# set again in container.env, is refused. container_env_filter knows only the
# names in launcher_env, so a -e added to `docker run` outside it fails here.
# The host knobs the launcher passes only when set are set, so theirs count too
# (glab's two need gitlab-cli=ON, and Heroku's three heroku-cli=ON).
printf 'gitlab-cli=ON\nheroku-cli=ON\n' > "$SANDBOX_CONF"
printf 'APP=1\n' > "$CENV"
SELF_HEALING_ENABLED=1 ALLOW_IPV6_BYPASS=1 GITHUB_PERSONAL_ACCESS_TOKEN=t COPILOT_GITHUB_TOKEN=t GITLAB_TOKEN=t GITLAB_HOST=h HEROKU_API_KEY=t TERM=xterm-256color COLORTERM=truecolor launch
e5_names="$(sed -n '/^-e$/{n;s/=.*//;p;}' "$CAPTURE" 2>/dev/null | sort -u)"
: > "$CENV"; for n in $e5_names; do printf '%s=from-file\n' "$n" >> "$CENV"; done
SELF_HEALING_ENABLED=1 ALLOW_IPV6_BYPASS=1 GITHUB_PERSONAL_ACCESS_TOKEN=t COPILOT_GITHUB_TOKEN=t GITLAB_TOKEN=t GITLAB_HOST=h HEROKU_API_KEY=t TERM=xterm-256color COLORTERM=truecolor launch
e5_bad=""; i=0
for n in $e5_names; do i=$((i + 1)); warned "$i" "" || e5_bad+=" $n"; done
[[ "$(wc -w <<<"$e5_names")" -ge 15 && -z "$e5_bad" && -z "$(envfile)" ]] \
  && pass "E5 every name the launch passes with -e is refused from container.env ($(wc -w <<<"$e5_names" | tr -d ' ') names)" \
  || fail "E5 every -e name refused from container.env — not refused:${e5_bad:- none}; names: $(tr '\n' ' ' <<<"$e5_names"); passed: $(envfile | tr '\n' '|')"
: > "$SANDBOX_CONF"
# Every knob the container's root side reads is either passed by the launcher
# with -e or refused: one that is neither would, from container.env, silently do
# nothing. Read from the scripts themselves, so a knob added there without
# landing in container_env_filter (or the -e flags) fails here.
: > "$CENV"
for f in entrypoint.sh capture-blocked-traffic.sh capture-agent-destinations.sh refresh-ipset-allowlist.sh; do
  grep -oE '\$\{[A-Z][A-Z0-9_]*(:-|-|:\+|\+)' "$ENGINE/$f" | sed -E 's/^\$\{//; s/(:-|-|:\+|\+)$//'
done | sort -u | while IFS= read -r n; do printf '%s=1\n' "$n"; done > "$CENV"
launch
loose="$(envfile | sed 's/=.*//' | tr '\n' ' ')"
[[ -s "$CENV" && -z "$loose" ]] \
  && pass "E5 every knob the root side reads ($(wc -l < "$CENV" | tr -d ' ')) is the launcher's or refused" \
  || fail "E5 root-side knobs neither passed by the launcher nor refused: ${loose:-(none read — the scan is broken)}"

# ── E6: no value is ever printed ─────────────────────────────────────────────
# Every refused line above carried a s3cr3t-<n> value; container.env may hold
# credentials whatever the docs advise.
cat "$ERR" > "$TMP/all-err"
grep -q 's3cr3t' "$TMP/all-err" && fail "E6 a refused value was printed: $(grep s3cr3t "$TMP/all-err" | head -2)" \
  || pass "E6 no warning prints a value"

# ── E13: a bare NAME is the HOST's value, so it needs this machine's consent ──
# docker fills `NAME` from the launching shell, and container.env is written by
# whoever can commit to the project: a bare GITHUB_TOKEN line handed the agent a
# host secret the launcher deliberately keeps from it (bugs review ENV-6). Bare
# names pass only when SANDBOX_ENV_PASSTHROUGH — machine-only, never from a
# committed sandbox.env — lists them.
ENVF="$CENV"
printf 'APP=1\nGITHUB_TOKEN\nAWS_SECRET_ACCESS_KEY\nDB_PASSWORD\n' > "$CENV"
GITHUB_TOKEN=ghp_host AWS_SECRET_ACCESS_KEY=aws_host DB_PASSWORD=pw launch
warned 2 "it is a name with no value. For a value of your own write NAME=value into container.local.env; to pass this machine's, list the name in SANDBOX_ENV_PASSTHROUGH (sandbox.local.env)" \
  && warned 3 "it is a name with no value" && warned 4 "it is a name with no value" \
  && [[ "$(envfile)" == "APP=1" ]] \
  && pass "E13 a bare NAME is refused unless this machine lists it" \
  || fail "E13 bare names (envfile: $(envfile | tr '\n' '|'); stderr: $(grep WARNING "$ERR" | tr '\n' ' '))"
SANDBOX_ENV_PASSTHROUGH="DB_PASSWORD" GITHUB_TOKEN=ghp_host DB_PASSWORD=pw launch
[[ "$(envfile)" == $'APP=1\nDB_PASSWORD' ]] && warned 2 "it is a name with no value" \
  && pass "E13 SANDBOX_ENV_PASSTHROUGH lets exactly the names it lists through, bare" \
  || fail "E13 passthrough (envfile: $(envfile | tr '\n' '|'))"
! grep -qE 'ghp_host|aws_host' "$ERR" && pass "E13 no host value is printed" || fail "E13 a host value was printed"
# What stands alone on a line can be a value as well: a token with no name before it, or the
# second line of a key. So only the number of the line is said.
printf 'ghp_s3cr3tVALUE0123456789\nMY_KEY=-----BEGIN PRIVATE KEY-----\nMIIs3cr3tabcdefghijklmnopqrstuvwxyz0123456789\n' > "$CENV"
launch
warned 1 "it is a name with no value" && warned 3 "it is a name with no value" && silent s3cr3t \
  && pass "E13 a token alone on a line, or a key's second line, is not printed" || fail "E13 a value that stands alone on a line was printed"
# The last line of a key often ends in =, and then it is a name for docker. Each user of the
# machine can read docker's arguments, so the list of the names is not in them.
printf 'MY_KEY=-----BEGIN PRIVATE KEY-----\ns3cr3tBase64OfRandomBytesWithNoPlusOrSlash=\n' > "$CENV"; launch
[[ "$(keys_arg)" == "MY_KEY s3cr3tBase64OfRandomBytesWithNoPlusOrSlash" ]] && hidden s3cr3t && silent s3cr3t \
  && pass "E13 a key's last line, which counts as a name, is in none of docker's arguments" || fail "E13 the names are in docker's arguments, or not passed: '$(keys_arg)'"

# ── E7: nothing passed → no --env-file and no key list at all ─────────────────
printf 'PATH=/x\nHOME=/y\n' > "$CENV"
launch
ran && ! has_flag --env-file && ! grep -q '^AI_CONTAINER_ENV_KEYS' "$CAPTURE" \
  && pass "E7 a container.env with nothing left passes neither --env-file nor a key list" \
  || fail "E7 nothing left → no --env-file (args: $(grep -A1 -- '--env-file' "$CAPTURE" | tr '\n' ' '))"
rm -f "$CENV"; launch
ran && ! has_flag --env-file && ! grep -q '^AI_CONTAINER_ENV_KEYS' "$CAPTURE" \
  && pass "E7 no container.env → no --env-file, no key list" || fail "E7 no container.env → no --env-file"
SANDBOX_ENV_FILE="$TMP/nowhere.env" launch
ran && ! has_flag --env-file && grep -qF "SANDBOX_ENV_FILE=$TMP/nowhere.env not found" "$ERR" \
  && pass "E7 SANDBOX_ENV_FILE naming nothing warns and passes no --env-file" \
  || fail "E7 SANDBOX_ENV_FILE naming nothing warns and passes no --env-file"

# ── E8: a key no list names is NOT refused — the entrypoint keeps it from root ─
# No list could name every key a root tool reads: XTABLES_LIBDIR picks the
# plugins iptables loads, HOSTALIASES what glibc's resolver answers. They pass,
# named, so the entrypoint sets them aside.
printf 'XTABLES_LIBDIR=/x\nHOSTALIASES=/y\n' > "$CENV"
launch
[[ "$(keys_arg)" == "XTABLES_LIBDIR HOSTALIASES" ]] \
  && pass "E8 keys no list names pass, named in AI_CONTAINER_ENV_KEYS for the entrypoint to set aside" \
  || fail "E8 keys no list names are named — got '$(keys_arg)'"

# ── E12: the key list never outgrows one environment string ──────────────────
# AI_CONTAINER_ENV_KEYS carries every name in one value, and the kernel refuses an
# environment string over 128 KiB (MAX_ARG_STRLEN, with its NUL) — the container
# would not start. 4500 thirty-byte names overflow it; the tail is refused, the
# rest still passes.
awk 'BEGIN { for (i = 1; i <= 4500; i++) printf "APP_VARIABLE_NUMBER_%010d=1\n", i }' > "$CENV"
launch
klen="$(sed -n '/^AI_CONTAINER_ENV_KEYS=/p' "$CAPTURE.env" | awk '{ print length($0) }')"
nkeys="$(keys_arg | wc -w | tr -d ' ')"
[[ "$LAUNCH_RC" == 0 && -n "$klen" && "$klen" -le 131071 && "$nkeys" -gt 4000 && "$nkeys" -lt 4500 ]] \
  && grep -qF 'too many variables' "$ERR" \
  && pass "E12 the key list stops at the kernel's limit for one value ($klen bytes, $nkeys of 4500 keys), with a warning" \
  || fail "E12 the key list stays under 131072 bytes — got ${klen:-none} bytes, ${nkeys:-0} keys, rc=$LAUNCH_RC"
[[ "$(envfile | wc -l | tr -d ' ')" == "$nkeys" ]] \
  && pass "E12 … and exactly the named keys reach docker" \
  || fail "E12 the env-file holds the named keys only — $(envfile | wc -l) lines for $nkeys keys"
# A line far longer than docker reads holds no launch up, and a comment of that length says
# nothing. Asked of the function itself: a whole launch takes longer than what is measured.
# shellcheck disable=SC2034  # script_dir and keys: read and written by the function that is taken over here
filtered() {  # <text>: what is let through, a |, and how long that took
  ( eval "$(sed -n '/^container_env_filter() {/,/^}/p; /^_utf8_valid() {/,/^}/p' "$ENGINE/sandbox.sh")"; _app_env_nul=$'\xff\xfe' script_dir=/x
    env_key_denied() { return 1; }; is_active() { return 1; }; lines=() keys=() t0=$SECONDS
    container_env_filter /x/container.env "$1" lines keys; printf '%s|%s' "${lines[*]}" "$((SECONDS - t0))" ) 2>"$TMP/filter.err"
}
long="$(head -c 1000000 /dev/zero | tr '\0' x)"
got="$(filtered $'A=1\nLONG='"$long"$'\n# '"$long"$'\nB=2\n')"
[[ "${got%|*}" == "A=1 B=2" && "${got#*|}" -le 8 && "$(grep -c 'line 2 not passed to the container: it is longer than docker reads' "$TMP/filter.err")" == 1 && "$(wc -l < "$TMP/filter.err" | tr -d ' ')" == 1 ]] \
  && pass "E12 a line of a megabyte is refused at once, and a comment of that length passed over" || fail "E12 a line of a megabyte: ${got#*|} s, $(cut -c1-200 "$TMP/filter.err")"
got="$(filtered "$(printf '%300s' '')LONG=$long"$'\nB=2\n')"
[[ "${got%|*}" == "B=2" ]] && grep -q 'line 1 not passed to the container: it is longer' "$TMP/filter.err" && pass "E12 … also one that begins with many blanks, which does not vanish" || fail "E12 a long line behind blanks: $got $(cut -c1-200 "$TMP/filter.err")"
got="$(filtered "$(for i in {1..350}; do echo "word$i"; done)"$'\nB=2\n')"
[[ "${got%|*}" == "B=2" && "$(grep -c ' line [0-9]* not passed to the container: ' "$TMP/filter.err")" == 100 ]] && grep -qx 'WARNING: /x/container.env: 250 more lines are not passed to the container either.' "$TMP/filter.err" \
  && pass "E12 a file full of what is refused: a hundred lines are named, and then how many" || fail "E12 many refused lines: $(grep -c . "$TMP/filter.err") $(tail -1 "$TMP/filter.err")"

# ── the deny-list itself, which sandbox.env's loader shares ──────────────────
eval "$(sed -n '/^env_key_denied()/,/^}/p' "$ENGINE/sandbox-common.sh")"
bad=""
for k in LD_PRELOAD LD_LIBRARY_PATH LD_AUDIT LD_ANY DYLD_INSERT_LIBRARIES DYLD_ANY GCONV_PATH LOCPATH \
         GLIBC_TUNABLES POSIXLY_CORRECT BASH_COMPAT BASH_XTRACEFD GLOBIGNORE BASH_FUNC_x%%; do
  env_key_denied "$k" || bad+=" $k"
done
for k in LDAP_URL DB_HOST XTABLES_LIBDIR; do env_key_denied "$k" && bad+=" (wrongly)$k"; done
[[ -z "$bad" ]] && pass "env_key_denied covers every LD_*/DYLD_*, glibc's load paths and bash's start-up keys" \
  || fail "env_key_denied:$bad"

# ── E9–E11: the entrypoint sets the keys aside and gives them back ───────────
EP="$TMP/ep.sh"
{ printf 'set -euo pipefail\n'
  awk '/^_aice_app_env=\(\)$/{print} /^stash_app_env\(\) \{/,/^}$/{print} /^as_sandbox_user\(\) \{/,/^}$/{print}' "$ENGINE/entrypoint.sh"
} > "$EP"
grep -q '^stash_app_env()' "$EP" && grep -q '^as_sandbox_user()' "$EP" && grep -q '^_aice_app_env=()' "$EP" \
  || { printf 'SCAFFOLD-FAILED: cannot extract stash_app_env/as_sandbox_user from entrypoint.sh\n'; exit 1; }
# A fake runuser: drops `-u <user> --` and runs the rest, as the sandbox user would.
# It records its arguments: runuser stays until the command it runs has ended, and
# on a Linux host every user reads them with ps (bugs review RT-24).
cat > "$TMP/bin/runuser" <<'RU'
#!/usr/bin/env bash
printf '%s\n' "$@" >> "$RU_ARGS"
while [[ $# -gt 0 && "$1" != -- ]]; do shift; done; shift
exec "$@"
RU
chmod +x "$TMP/bin/runuser"
mkdir -p "$TMP/cwd"; : > "$TMP/cwd/GLOBBED"
cat > "$TMP/drive.sh" <<'DRIVE'
. "$1"; stash_app_env
for kv in ${_aice_app_env[@]+"${_aice_app_env[@]}"}; do printf 'stash:%s\n' "${kv//$'\n'/|}"; done
printf 'root:%s\n' "$(env | grep -E '^(A|B|NL|GLOBBED|AI_CONTAINER_ENV_KEYS|k|v|set|keys|app_env|TMOUT)=' | sort | tr '\n' ,)"
sandbox_user=tester
printf 'user-A:%s\n' "$(as_sandbox_user printenv A)"
printf 'user-NL:%s\n' "$(as_sandbox_user printenv NL | tr '\n' '|')"
printf 'user-k:%s\n' "$(as_sandbox_user printenv k)"
printf 'user-status:%s\n' "$(as_sandbox_user sh -c 'exit 7' || echo $?)"
printf 'user-stdin:%s\n' "$(echo typed | as_sandbox_user cat)"
printf 'user-fds:%s\n' "$(as_sandbox_user bash -c 'for fd in {3..9} {20..99}; do { : <&"$fd"; } 2>/dev/null && printf "%s " "$fd"; done; echo end')"
printf 'user-none:%s\n' "$(_aice_app_env=(); as_sandbox_user sh -c 'echo "ran, A=${A-unset}"')"
printf 'reached the end\n'
DRIVE
# The list names the readonly PPID, a glob, a bad name, an unset key, names the
# stash itself might use (k, v, set, keys, app_env), a TMOUT that would time out
# a `read`, and a function's name (as_sandbox_user, unset as a variable).
: > "$TMP/ru.args"
out="$(cd "$TMP/cwd" && env RU_ARGS="$TMP/ru.args" AI_CONTAINER_ENV_KEYS='A B NL GONE PPID * bad.name k v set keys app_env TMOUT as_sandbox_user' \
        A=1 B='two words' NL=$'x\ny' GLOBBED=1 k=kk v=vv set=ss keys=ks app_env=ae TMOUT=0.000001 \
        bash "$TMP/drive.sh" "$EP" 2>&1)"
grep -qx 'reached the end' <<<"$out" \
  && pass "E9 setting keys aside never stops the entrypoint (readonly, glob, bad name, its own names, TMOUT)" \
  || fail "E9 setting keys aside never stops the entrypoint — got: $(tr '\n' ' ' <<<"$out")"
[[ "$(grep '^stash:' <<<"$out" | tr '\n' ,)" == "stash:A=1,stash:B=two words,stash:NL=x|y,stash:k=kk,stash:v=vv,stash:set=ss,stash:keys=ks,stash:app_env=ae,stash:TMOUT=0.000001," ]] \
  && pass "E9 each set key is kept exactly, newlines and the stash's own names too; unset, readonly and globbed names are not" \
  || fail "E9 kept exactly — got: $(grep '^stash:' <<<"$out" | tr '\n' ' ')"
[[ "$(grep '^root:' <<<"$out")" == "root:GLOBBED=1," ]] \
  && pass "E10 root's environment no longer holds them, nor the key list" \
  || fail "E10 root's environment no longer holds them — got: $(grep '^root:' <<<"$out")"
grep -qx 'user-A:1' <<<"$out" && grep -qx 'user-NL:x|y|' <<<"$out" && grep -qx 'user-k:kk' <<<"$out" \
  && pass "E11 a process run as the sandbox user gets them back, exactly — and a key named for a function left it alone" \
  || fail "E11 the sandbox user gets them back — got: $(grep '^user-' <<<"$out" | tr '\n' ' ')"
# RT-24: they get there on a descriptor, in none of runuser's arguments, and the
# command holds no descriptor of the hand-over's: a server a step leaves running
# would keep it. (From 10 up bash parks its own while the probe redirects.)
[[ -s "$TMP/ru.args" ]] && ! grep -qE 'two words|0\.000001|^(A|B|NL|k|v|set|keys|app_env|TMOUT)=' "$TMP/ru.args" \
  && pass "E11 no value of container.env, nor its name, is in an argument of runuser's (RT-24)" \
  || fail "E11 runuser's arguments hold container.env: $(grep -E 'two words|^[A-Za-z_]+=' "$TMP/ru.args" | sort -u | tr '\n' ' ')"
grep -qx 'user-fds:end' <<<"$out" \
  && pass "E11 the command is left no descriptor of the hand-over's" || fail "E11 descriptors left open in the command — $(grep '^user-fds:' <<<"$out")"
grep -qx 'user-status:7' <<<"$out" && grep -qx 'user-stdin:typed' <<<"$out" && grep -qx 'user-none:ran, A=unset' <<<"$out" \
  && pass "E11 the command keeps its exit status and its stdin, and runs with an empty container.env too" \
  || fail "E11 status, stdin or an empty container.env — got: $(grep -E '^user-(status|stdin|none):' <<<"$out" | tr '\n' ' ')"
# And every place the entrypoint hands over to the sandbox user gives them back:
# through as_sandbox_user, whose runuser is the only one but agent-tmp.sh's, and in
# all three modes' final shells, which capsh starts.
n_shell="$(grep -cF -- "-- -c 'exec env \"\$@\" /bin/bash -l' bash \${_aice_app_env[@]+\"\${_aice_app_env[@]}\"}" "$ENGINE/entrypoint.sh")"
# setup_agent_tmp's is the one deliberate exception: it runs agent-tmp.sh under
# `env -i` with a fixed PATH and is given no container.env (var-tmp volume design).
# Continued lines joined first: a hand-over may wrap.
joined="$(awk '{ if (sub(/\\$/, "")) { buf = buf $0; next } print buf $0; buf = "" }' "$ENGINE/entrypoint.sh")"
# Only that exact form is excepted, once: a runuser line that merely names the
# script, without `env -i` and the fixed PATH, is not.
at_form='runuser -u "\$sandbox_user" -- +env -i PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin +bash /usr/local/bin/agent-tmp\.sh '
asu_form='"\$\{_user_step\[@\]\}" runuser -u "\$sandbox_user" -- bash -c '
bare="$(grep -E '^[^#]*runuser ' <<<"$joined" | grep -vE "$asu_form" | grep -vE "$at_form")"
n_ru="$(grep -cE '^[^#]*runuser ' <<<"$joined")"
n_at="$(grep -E '^[^#]*runuser ' <<<"$joined" | grep -cE "$at_form")"
[[ "$n_shell" == 3 && -z "$bare" && "$n_at" == 1 && "$n_ru" == 2 ]] \
  && pass "E11 all three modes' shells give container.env back, and every other hand-over is as_sandbox_user's; agent-tmp.sh's alone runs under env -i" \
  || fail "E11 hand-overs give container.env back (final shells: $n_shell of 3; another runuser: ${bare:-none}; agent-tmp.sh env -i lines: $n_at of 1; runuser lines: $n_ru of 2)"

printf '\n%d failure(s)\n' "$fails"
exit "$fails"
