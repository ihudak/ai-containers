#!/usr/bin/env bash
# Asserts the runtime agent-tool hooks are defined and wired into entrypoint.sh in all
# three modes. (grep '<name>$' matches only the call-sites; the '<name>() {' def line
# ends in '{', not the name, so it is not counted.)
set -uo pipefail
REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
fails=0; pass(){ printf 'PASS: %s\n' "$1"; }; fail(){ printf 'FAIL: %s\n' "$1"; fails=$((fails+1)); }
# Added for the useradd-wrapper section at the end, which extracts a function
# out of entrypoint.sh and runs it; everything above this is pure grep.
TMP="$(mktemp -d)" || { printf 'SCAFFOLD-FAILED: mktemp -d\n'; exit 1; }; TMP_OWNER="$BASHPID"
trap '[[ "$BASHPID" == "$TMP_OWNER" ]] && rm -rf "$TMP"' EXIT
bash -n "$REPO_DIR/entrypoint.sh" && pass "entrypoint.sh bash -n" || fail "entrypoint.sh bash -n"
grep -q 'run_agent_tools_reconcile()' "$REPO_DIR/entrypoint.sh" && pass "defines run_agent_tools_reconcile" || fail "defines run_agent_tools_reconcile"
grep -q 'link_agent_tools()' "$REPO_DIR/entrypoint.sh" && pass "defines link_agent_tools" || fail "defines link_agent_tools"
nr="$(grep -c 'run_agent_tools_reconcile$' "$REPO_DIR/entrypoint.sh")"; [[ "$nr" -ge 3 ]] && pass "reconcile wired in 3 modes ($nr)" || fail "reconcile wired in 3 modes ($nr)"
nl="$(grep -c 'link_agent_tools$' "$REPO_DIR/entrypoint.sh")"; [[ "$nl" -ge 3 ]] && pass "linker wired in 3 modes ($nl)" || fail "linker wired in 3 modes ($nl)"

# Regression guard: every mode must print its own network-posture banner. discovery
# previously printed none — the only mode combining unrestricted egress with a pcap
# that persists on the host, and the user could not tell which mode they were in.
# Extract each case-branch body (from "<mode>)" to its ";;") and require a boxed
# banner (╔...╗) inside it, so a future edit that drops one back out fails loudly.
for m in restricted discovery open; do
  block="$(awk -v m="$m" '
    $0 ~ "^[[:space:]]*"m"\\)" {grab=1; next}
    grab && /;;/ {grab=0}
    grab {print}
  ' "$REPO_DIR/entrypoint.sh")"
  if grep -q '╔' <<<"$block"; then
    pass "$m mode prints a network-posture banner"
  else
    fail "$m mode prints a network-posture banner"
  fi
done

# ── the benign useradd warning is dropped, and nothing else is ───────────────
# `useradd warning: …'s uid 502 outside of the UID_MIN 1000 and UID_MAX 60000
# range.` fires for every macOS host user, because macOS starts human UIDs at
# 501 and shadow-utils expects 1000+. Matching the host UID is the entire point
# of this design, so that line describes the feature working — and it is one of
# the first things a new user sees on every start.
#
# Tested by EXECUTION, not by grepping for the pattern: entrypoint.sh has no
# source guard, so the function is extracted by name and run against a stubbed
# `useradd`. What matters is not that the benign line goes but that NOTHING ELSE
# does — a wrapper that swallowed a real failure would be far worse than the
# cosmetic wart it replaces.
ew_fn="$TMP/useradd-wrapper.sh"
awk '/^useradd_matching_host_uid\(\) \{/,/^\}/' "$REPO_DIR/entrypoint.sh" > "$ew_fn"
if [[ ! -s "$ew_fn" ]]; then
  fail "the useradd wrapper could be extracted from entrypoint.sh"
else
  pass "the useradd wrapper could be extracted from entrypoint.sh"
  ew_run() {   # <stderr the fake useradd emits> <its exit status> → "rc|stderr"
    ( # shellcheck source=/dev/null
      source "$ew_fn"
      useradd() { printf '%s\n' "$1" >&2; return "$2"; }
      err="$( { useradd_matching_host_uid "$1" "$2"; printf 'RC=%s' "$?" >&3; } 2>&1 3>&1 )"
      printf '%s' "$err" | tr '\n' ' ' )
  }
  out="$(ew_run "useradd warning: bob's uid 502 outside of the UID_MIN 1000 and UID_MAX 60000 range." 0)"
  case "$out" in
    *"outside of the UID_MIN"*) fail "the benign UID_MIN warning is dropped (got: $out)" ;;
    *RC=0*)                     pass "the benign UID_MIN warning is dropped, and the status is still 0" ;;
    *)                          fail "the benign UID_MIN warning is dropped (unexpected: $out)" ;;
  esac
  # THE HALF THAT MATTERS. A real failure must survive the filter, message and
  # status both, or this wrapper has turned a cosmetic problem into a silent one.
  out="$(ew_run "useradd: UID 502 is not unique" 4)"
  case "$out" in
    *"is not unique"*RC=4*) pass "a real useradd failure keeps both its message and its exit status" ;;
    *)                      fail "a real useradd failure keeps both its message and its exit status (got: $out)" ;;
  esac
fi

# And the call site actually uses it — the wrapper can be perfect and unreached.
grep -q 'useradd_matching_host_uid -M -s /bin/bash' "$REPO_DIR/entrypoint.sh" \
  && pass "setup_sandbox_user calls the wrapper, not useradd directly" \
  || fail "setup_sandbox_user calls the wrapper, not useradd directly"

# ── in-container database servers ──────────────────────────────────────────────
# Grep-level, like the rest of this file: entrypoint.sh runs as root and is
# GREPPED-ONLY in the falsify tier. That a real server starts is integration case
# 780-postgres-server-runs. run_services deliberately takes NO env override for
# the runner's path — an override would let a project's data file choose what
# root executes. start gets container.env back (stash_app_env), minus the
# runner's test-only path knobs.
grep -q '^run_services() {' "$REPO_DIR/entrypoint.sh" && pass "defines run_services" || fail "defines run_services"
ns="$(grep -c '^[[:space:]]*run_services$' "$REPO_DIR/entrypoint.sh")"
[[ "$ns" -ge 3 ]] && pass "run_services wired in 3 modes ($ns)" || fail "run_services wired in 3 modes ($ns)"
grep -q '^  as_sandbox_user env -u AI_SERVICES_DIR -u AI_SERVICES_STATE_ROOT -u AI_SERVICES_LOG_ROOT \\$' "$REPO_DIR/entrypoint.sh" \
  && grep -qxF '    /usr/local/bin/start-services.sh start || true' "$REPO_DIR/entrypoint.sh" \
  && pass "the start phase runs as the sandbox user" \
  || fail "the start phase runs as the sandbox user"
# The sandbox-user start strips the test-only path overrides; root's prepare
# goes further (env -i, below), so exactly one invocation uses the strip list.
nstrip="$(grep -c 'env -u AI_SERVICES_DIR -u AI_SERVICES_STATE_ROOT -u AI_SERVICES_LOG_ROOT' "$REPO_DIR/entrypoint.sh")"
[[ "$nstrip" -eq 1 ]] && pass "the start invocation strips the path overrides ($nstrip)" || fail "the start invocation strips the path overrides ($nstrip)"
grep -q '^  env -i PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin \\$' "$REPO_DIR/entrypoint.sh" \
  && pass "the prepare invocation starts from an empty environment (env -i, fixed PATH)" \
  || fail "the prepare invocation starts from an empty environment (env -i, fixed PATH)"
grep -q 'AI_SERVICES_RUNNER' "$REPO_DIR/entrypoint.sh" \
  && fail "run_services takes no env override for the runner path" \
  || pass "run_services takes no env override for the runner path"

# ── what reaches each phase, by EXECUTION ─────────────────────────────────────
# container.env (project-writable, and writable from inside the container)
# reaches this ROOT process. In `prepare` the postgres adapter EXECUTES
# "<lib root>/<major>/bin/postgres --version" and mkdirs+chowns its socket dir,
# so any variable that reaches root's prepare can choose a binary root runs or a
# path root chowns. The claim is therefore about what does NOT arrive.
#
# run_services is extracted by name and run with its fixed runner path pointed
# at a fake that records the environment it was given. runuser is a stub that
# checks its `-u <user> --` shape and runs the rest; everything else is real.
# as_sandbox_user is every other user step before the capability drop (the
# skill installs, the reconciles, the git config): each one starts with NET_ADMIN
# and NET_RAW out of its bounding set and no_new_privs set, so nothing it leaves
# running can regain them through a setuid or file-capability binary (RT-8).
asu_out="$(
  eval "$(grep -m1 '^_user_step=' "$REPO_DIR/entrypoint.sh")"
  eval "$(awk '/^as_sandbox_user\(\) \{/,/^\}/' "$REPO_DIR/entrypoint.sh")"
  setpriv() { local o=""; while (( $# )) && [[ "$1" != -- ]]; do o+=" $1"; shift; done; shift; printf 'setpriv:%s\n' "$o"; "$@"; }
  runuser() { [[ "${1:-}" == -u && "${2:-}" == alice && "${3:-}" == -- ]] || return 97; shift 3; "$@"; }
  sandbox_user=alice; _aice_app_env=(APP=1)
  as_sandbox_user sh -c 'echo "ran APP=$APP"'
)"
[[ "$asu_out" == $'setpriv: --bounding-set=-net_admin,-net_raw --no-new-privs\nran APP=1' ]] \
  && pass "as_sandbox_user drops NET_ADMIN/NET_RAW and sets no_new_privs before runuser (RT-8)" \
  || fail "as_sandbox_user without the RT-8 setpriv (got: $(tr '\n' ';' <<<"$asu_out"))"

rs_fn="$TMP/run-services.sh"; rs_fake="$TMP/fake-start-services.sh"
cat > "$rs_fake" <<FAKE
#!/bin/sh
env > "$TMP/env.\$1"
FAKE
chmod +x "$rs_fake"
awk '/^run_services\(\) \{/,/^\}/' "$REPO_DIR/entrypoint.sh" \
  | sed "s#/usr/local/bin/start-services.sh#$rs_fake#g" > "$rs_fn"
n_fake="$(grep -c "$rs_fake" "$rs_fn")"
if [[ "$n_fake" -lt 3 ]]; then
  fail "run_services could be extracted with its runner path replaced in all 3 places (got $n_fake)"
else
  pass "run_services could be extracted with its runner path replaced in all 3 places"
  rm -f "$TMP"/env.*
  ( # shellcheck source=/dev/null
    source "$rs_fn"
    eval "$(grep -m1 '^_user_step=' "$REPO_DIR/entrypoint.sh")"
    eval "$(awk '/^as_sandbox_user\(\) \{/,/^\}/' "$REPO_DIR/entrypoint.sh")"
    setpriv() { local o=""; while (( $# )) && [[ "$1" != -- ]]; do o+=" $1"; shift; done; shift; echo "$o" >> "$TMP/setpriv.log"; "$@"; }
    runuser() { printf '%s\n' "$@" >> "$TMP/runuser.args"; [[ "${1:-}" == -u && "${2:-}" == alice && "${3:-}" == -- ]] || return 97; shift 3; "$@"; }
    # container.env as stash_app_env keeps it: what start needs, and the runner's
    # test-only path overrides, which must not reach it from there either.
    # shellcheck disable=SC2034  # read by the extracted as_sandbox_user
    _aice_app_env=(POSTGRES_ROLES=app_user AI_SERVICES_DIR=/evil2 AI_SERVICES_STATE_ROOT=/evil2 AI_SERVICES_LOG_ROOT=/evil2)
    # shellcheck disable=SC2034  # read by the extracted run_services, which shellcheck cannot see
    sandbox_user=alice
    export AI_SERVICES=postgres=ON SANDBOX_UID=4242 SANDBOX_GID=4343 \
           AI_SERVICES_DIR=/evil AI_SERVICES_STATE_ROOT=/evil AI_SERVICES_LOG_ROOT=/evil \
           AI_SERVICES_PG_LIB_ROOT=/evil AI_SERVICES_PG_MAJOR_FILE=/evil AI_SERVICES_PG_SOCKET_DIR=/etc \
           PG_LIB_ROOT=/evil DATABASE_URL=postgres://app_user@localhost/myapp_test
    run_services ) >/dev/null 2>&1
  # A shell adds its own PWD/SHLVL/_ to whatever it was handed; those are the
  # fake's, not the caller's.
  prep_names="$(sed -n 's/=.*//p' "$TMP/env.prepare" 2>/dev/null | grep -vxE 'PWD|OLDPWD|SHLVL|_' | sort | tr '\n' ' ')"
  [[ "$prep_names" == "AI_SERVICES PATH SANDBOX_GID SANDBOX_UID " ]] \
    && pass "root's prepare receives exactly AI_SERVICES, PATH, SANDBOX_UID, SANDBOX_GID" \
    || fail "root's prepare receives exactly AI_SERVICES, PATH, SANDBOX_UID, SANDBOX_GID (got: ${prep_names:-no prepare run at all})"
  prep_vals="$(grep -E '^(AI_SERVICES|PATH|SANDBOX_UID|SANDBOX_GID)=' "$TMP/env.prepare" 2>/dev/null | sort | tr '\n' ' ')"
  [[ "$prep_vals" == "AI_SERVICES=postgres=ON PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin SANDBOX_GID=4343 SANDBOX_UID=4242 " ]] \
    && pass "those four carry the caller's AI_SERVICES/SANDBOX_UID/SANDBOX_GID and a fixed PATH" \
    || fail "prepare's four values (got: $prep_vals)"
  start_env="$(cat "$TMP/env.start" 2>/dev/null)"
  if [[ -z "$start_env" ]]; then
    fail "the start phase ran (via runuser -u <sandbox user> --) — nothing was recorded"
  else
    pass "the start phase ran (via runuser -u <sandbox user> --)"
    grep -qE '^AI_SERVICES_(DIR|STATE_ROOT|LOG_ROOT)=' <<<"$start_env" \
      && fail "start receives no AI_SERVICES_DIR/_STATE_ROOT/_LOG_ROOT" \
      || pass "start receives no AI_SERVICES_DIR/_STATE_ROOT/_LOG_ROOT"
    [[ "$(cat "$TMP/setpriv.log" 2>/dev/null)" == ' --bounding-set=-net_admin,-net_raw --no-new-privs' ]] \
      && pass "start runs with NET_ADMIN/NET_RAW out of its bounding set and no_new_privs (RT-8)" \
      || fail "start ran without the RT-8 setpriv (log: $(cat "$TMP/setpriv.log" 2>/dev/null))"
    grep -qx 'POSTGRES_ROLES=app_user' <<<"$start_env" \
      && pass "start still receives container.env (POSTGRES_ROLES), which it needs" \
      || fail "start still receives container.env (POSTGRES_ROLES)"
    ! grep -qE 'app_user|evil2' "$TMP/runuser.args" \
      && pass "… and none of its values is in an argument of runuser's (RT-24)" \
      || fail "runuser's arguments hold container.env: $(grep -E 'app_user|evil2' "$TMP/runuser.args" | tr '\n' ' ')"
  fi
  # Nothing to start is a SUCCESS, under the entrypoint's own `set -e`: no
  # AI_SERVICES, or no runner in this image, returns 0 and runs nothing. A
  # non-zero there would end every container start that asked for no server.
  rm -f "$TMP"/env.*
  sed "s#$rs_fake#$TMP/no-such-runner.sh#g" "$rs_fn" > "$TMP/run-services-norunner.sh"
  for rs_case in "unset:$rs_fn" "set:$TMP/run-services-norunner.sh"; do
    rs_out="$( set -euo pipefail
      # shellcheck source=/dev/null
      source "${rs_case#*:}"
      if [[ "${rs_case%%:*}" == unset ]]; then unset AI_SERVICES; else export AI_SERVICES=postgres=ON; fi
      run_services; echo reached )" 2>/dev/null
    [[ "$rs_out" == reached && ! -e "$TMP/env.prepare" ]] \
      && pass "run_services with nothing to start (AI_SERVICES ${rs_case%%:*}, runner $([[ ${rs_case%%:*} == unset ]] && echo present || echo absent)) returns 0 and runs nothing" \
      || fail "run_services with nothing to start (${rs_case%%:*}) ended the entrypoint or ran the runner (out: $rs_out)"
  done
fi
# LAST before the exec in each mode, so the ready line is the last thing printed
# before the prompt.
for m in restricted discovery open; do
  block="$(awk -v m="$m" '
    $0 ~ "^[[:space:]]*"m"\\)" {grab=1; next}
    grab && /;;/ {grab=0}
    grab {print}
  ' "$REPO_DIR/entrypoint.sh")"
  order="$(grep -E '^[[:space:]]*(run_agent_skill_install|run_services|exec capsh)' <<<"$block" \
           | awk '{print $1}' | tr '\n' ' ')"
  [[ "$order" == "run_agent_skill_install run_services exec " ]] \
    && pass "$m: run_services runs after the skill install and immediately before exec capsh" \
    || fail "$m: run_services order (got: $order)"
done

# android-sdk=ON (Android SDK plan, Task 6): after the Ruby steps, in every mode,
# the volume's root handed to the agent, the reconcile run as the agent, then
# the binaries linked onto /usr/local/bin — all before the agent tools.
for m in restricted discovery open; do
  block="$(awk -v m="$m" '
    $0 ~ "^[[:space:]]*"m"\\)" {grab=1; next}
    grab && /;;/ {grab=0}
    grab {print}
  ' "$REPO_DIR/entrypoint.sh")"
  # The root chown comes BEFORE any step that runs agent-controlled code (the
  # rvm reconcile sources the agent-writable ~/.rvm/scripts/rvm): run after
  # one, it would chown wherever the agent had pointed ~/Android meanwhile.
  first="$(grep -E '^[[:space:]]*(chown_rvm_root|chown_android_sdk_root|run_ruby_reconcile)$' <<<"$block" | tr -d ' ' | tr '\n' ' ')"
  order="$(grep -E '^[[:space:]]*(link_default_ruby|run_android_sdk_reconcile|link_android_sdk|run_agent_tools_reconcile)$' <<<"$block" | tr -d ' ' | tr '\n' ' ')"
  [[ "$first" == "chown_rvm_root chown_android_sdk_root run_ruby_reconcile " \
     && "$order" == "link_default_ruby run_android_sdk_reconcile link_android_sdk run_agent_tools_reconcile " ]] \
    && pass "$m: the Android SDK's root chown runs before any agent code; the reconcile and the links after Ruby, before the agent tools" \
    || fail "$m: Android SDK wiring order (got: $first| $order)"
done
fn_body() { awk -v f="$1" '$0 ~ "^"f"\\(\\) \\{" {g=1} g {print} g && /^}/ {exit}' "$REPO_DIR/entrypoint.sh"; }
grep -qF 'env HOME="/home/$sandbox_user" ANDROID_HOME="${ANDROID_HOME}" AI_ANDROID_SDK_PACKAGES="${AI_ANDROID_SDK_PACKAGES:-}"' <<<"$(fn_body run_android_sdk_reconcile)" \
  && grep -qF 'bash /usr/local/bin/android-sdk-reconcile.sh || true' <<<"$(fn_body run_android_sdk_reconcile)" \
  && grep -qF 'as_sandbox_user' <<<"$(fn_body run_android_sdk_reconcile)" \
  && pass "the reconcile runs as the sandbox user, with a fixed environment, and cannot fail the start" \
  || fail "run_android_sdk_reconcile shape"
# chown_android_sdk_root, driven against a temp home with a recording chown:
# plain directories are handed over with -h (never following a link), and a
# link at ~/Android or at ~/Android/Sdk gets nothing.
ct="$(mktemp -d)"
run_chown() {
  : > "$ct/calls"
  bash -c "chown() { printf '%s\n' \"\$*\" >> '$ct/calls'; }; sandbox_user=dev; ANDROID_HOME=x; $(fn_body chown_android_sdk_root | sed "s|/home/|$ct/home/|g"); chown_android_sdk_root" 2>&1
}
mkdir -p "$ct/home/dev/Android/Sdk"; run_chown >/dev/null
[[ "$(cat "$ct/calls")" == "-h 1000:1000 $ct/home/dev/Android/Sdk $ct/home/dev/Android" ]] \
  && pass "chown_android_sdk_root hands ~/Android/Sdk and ~/Android to the agent with -h, non-recursively" \
  || fail "chown_android_sdk_root, plain directories (calls: $(cat "$ct/calls"))"
rm -rf "$ct/home/dev/Android"; mkdir -p "$ct/elsewhere/Sdk"; ln -s "$ct/elsewhere" "$ct/home/dev/Android"; run_chown >/dev/null
[[ ! -s "$ct/calls" ]] && pass "a link at ~/Android: root chowns nothing (it would follow it anywhere)" \
  || fail "chown_android_sdk_root followed a linked ~/Android (calls: $(cat "$ct/calls"))"
rm -f "$ct/home/dev/Android"; mkdir -p "$ct/home/dev/Android"; ln -s "$ct/elsewhere/Sdk" "$ct/home/dev/Android/Sdk"; run_chown >/dev/null
[[ ! -s "$ct/calls" ]] && pass "a link at ~/Android/Sdk: root chowns nothing" \
  || fail "chown_android_sdk_root followed a linked Sdk (calls: $(cat "$ct/calls"))"
rm -rf "$ct"
# _link_android_sdk_bins <sdk> <bin-dir>, driven against temp directories.
lt="$(mktemp -d)"; mkdir -p "$lt/sdk/cmdline-tools/latest/bin" "$lt/sdk/platform-tools" "$lt/bin"
# Each fake tool prints the path it was invoked by: 24.0's sdkmanager finds the
# SDK from that path, and through a symlink fails ("Could not determine SDK
# root", measured 2026-12-11), so what is linked must run the tool by its path.
for b in cmdline-tools/latest/bin/sdkmanager cmdline-tools/latest/bin/android platform-tools/adb; do printf '#!/bin/sh\necho "$0 $*"\n' > "$lt/sdk/$b"; chmod +x "$lt/sdk/$b"; done
mkdir -p "$lt/bin/avdmanager.d"
out="$(bash -c "$(fn_body _link_android_sdk_bins); _link_android_sdk_bins '$lt/sdk' '$lt/bin'" 2>&1)"; rc=$?
[[ "$rc" -eq 0 && ! -L "$lt/bin/sdkmanager" && -x "$lt/bin/sdkmanager" \
   && "$("$lt/bin/sdkmanager" --list_installed 'a b')" == "$lt/sdk/cmdline-tools/latest/bin/sdkmanager --list_installed a b" \
   && "$("$lt/bin/android" sdk)" == "$lt/sdk/cmdline-tools/latest/bin/android sdk" \
   && "$("$lt/bin/adb" version)" == "$lt/sdk/platform-tools/adb version" && ! -e "$lt/bin/avdmanager" ]] \
  && pass "sdkmanager, android (the Android CLI of tools 24.0) and adb get launchers on the bin dir that run each tool by its own path, arguments intact; a tool not installed (avdmanager) gets none" \
  || fail "_link_android_sdk_bins (rc=$rc; out: $out; $(ls -l "$lt/bin" | tr '\n' ' '))"
rm -rf "$lt/bin/sdkmanager"; mkdir "$lt/bin/sdkmanager"
out="$(bash -c "$(fn_body _link_android_sdk_bins); _link_android_sdk_bins '$lt/sdk' '$lt/bin'" 2>&1)"; rc=$?
[[ "$rc" -eq 0 && -d "$lt/bin/sdkmanager" && ! -L "$lt/bin/sdkmanager" ]] \
  && pass "a real directory where a link would go is left alone, and the start goes on" || fail "link over a directory (rc=$rc)"
rm -rf "$lt"

# run_copies_refresh (container copies): in every mode, once the firewall stands and
# there is a user, after the agent tools, and before the servers, whose ready lines
# are the last. Extracted by name and run with a fake in the script's place.
for m in restricted discovery open; do
  block="$(awk -v m="$m" '
    $0 ~ "^[[:space:]]*"m"\\)" {grab=1; next}
    grab && /;;/ {grab=0}
    grab {print}
  ' "$REPO_DIR/entrypoint.sh")"
  order="$(grep -E '^[[:space:]]*(apply_[a-z]*_firewall|setup_sandbox_user|run_agent_tools_reconcile|run_copies_refresh|run_services)$' <<<"$block" | tr -d ' ' | tr '\n' ' ')"
  [[ "${order#apply_"$m"_firewall }" == "setup_sandbox_user run_agent_tools_reconcile run_copies_refresh run_services " ]] \
    && pass "$m: run_copies_refresh runs after the agent tools and before run_services" || fail "$m: run_copies_refresh wiring (got: $order)"
done
cr_fake="$TMP/fake-copies-refresh.sh"; cr_fn="$TMP/run-copies-refresh.sh"
printf '#!/bin/sh\necho "ran HOME=$HOME APP=$APP COPIES=$AI_CONTAINER_COPIES"\nexit 3\n' > "$cr_fake"; chmod +x "$cr_fake"
awk '/^run_copies_refresh\(\) \{/,/^\}/' "$REPO_DIR/entrypoint.sh" | sed "s#/usr/local/bin/copies-refresh.sh#$cr_fake#g" > "$cr_fn"
cr_run() {  # <AI_CONTAINER_COPIES, or UNSET>: sets cr_out
  # An assignment of its own: in a list errexit is off, and the entrypoint has it on.
  cr_out="$( set -euo pipefail
    # shellcheck source=/dev/null
    source "$cr_fn"
    as_sandbox_user() { echo "as the user"; APP=1 "$@"; }
    # shellcheck disable=SC2034  # read by the extracted function
    sandbox_user=alice
    if [[ "$1" == UNSET ]]; then unset AI_CONTAINER_COPIES; else export AI_CONTAINER_COPIES="$1"; fi
    run_copies_refresh
    echo reached )"
}
cr_run $'/workspace/specs\n/workspace/my app-1'
[[ "$cr_out" == $'as the user\nran HOME=/home/alice APP=1 COPIES=/workspace/specs\n/workspace/my app-1\nreached' ]] \
  && pass "run_copies_refresh hands the paths to the script, as the sandbox user, and a failure of it does not end the start" \
  || fail "run_copies_refresh (got: $(tr '\n' ';' <<<"$cr_out"))"
for v in UNSET ""; do
  cr_run "$v"
  [[ "$cr_out" == reached ]] && pass "run_copies_refresh without copies (${v:-empty}) does nothing" || fail "run_copies_refresh without copies (${v:-empty}): $(tr '\n' ';' <<<"$cr_out")"
done
chmod -x "$cr_fake"; cr_run /workspace/specs
[[ "$cr_out" == reached ]] && pass "run_copies_refresh in an image without the script does nothing" || fail "run_copies_refresh without the script: $(tr '\n' ';' <<<"$cr_out")"

# setup_agent_tmp (var-tmp volume design, steps 1 to 3): the launch's /var/tmp
# folder is made and old ones pruned by agent-tmp.sh as the agent's user, with a
# fixed environment, never container.env. Extracted by name; the script path is
# replaced by a fake that records its arguments and environment, and runuser,
# setpriv, chown and chmod are stubs that record theirs.
for m in restricted discovery open; do
  block="$(awk -v m="$m" '
    $0 ~ "^[[:space:]]*"m"\\)" {grab=1; next}
    grab && /;;/ {grab=0}
    grab {print}
  ' "$REPO_DIR/entrypoint.sh")"
  # After the user exists, and with nothing between it and chown_rvm_root: the
  # next command line of the block, comments and blank lines aside, is that one.
  order="$(grep -E '^[[:space:]]*(setup_sandbox_user|setup_agent_tmp|chown_rvm_root|run_services)$' <<<"$block" | tr -d ' ' | tr '\n' ' ')"
  next="$(awk '/^[[:space:]]*setup_agent_tmp$/ {f=1; next} f && !/^[[:space:]]*(#|$)/ {gsub(/[[:space:]]/, ""); print; exit}' <<<"$block")"
  [[ "$order" == "setup_sandbox_user setup_agent_tmp chown_rvm_root run_services " && "$next" == chown_rvm_root ]] \
    && pass "$m: setup_agent_tmp runs after setup_sandbox_user, just before chown_rvm_root, before run_services" \
    || fail "$m: setup_agent_tmp wiring (got: $order; next: $next)"
done
at_fake="$TMP/fake-agent-tmp.sh"; at_fn="$TMP/setup-agent-tmp.sh"; at_log="$TMP/at.log"
cat > "$at_fake" <<FAKE
#!/bin/sh
{ printf 'args:%s|' "\$#"; printf '[%s]' "\$@"; printf '\n'; } >> "$at_log"
env | sed -n 's/^/env:/p' >> "$at_log"
exit "\$(cat "$TMP/at.exit")"
FAKE
awk '/^setup_agent_tmp\(\) \{/,/^\}/' "$REPO_DIR/entrypoint.sh" \
  | sed "s#/usr/local/bin/agent-tmp.sh#$at_fake#g" > "$at_fn"
if ! grep -q "$at_fake" "$at_fn"; then
  fail "setup_agent_tmp could be extracted with its script path replaced"
else
  pass "setup_agent_tmp could be extracted with its script path replaced"
  # at_run <running|UNSET> <AI_AGENT_TMPDIR|UNSET> <fake exit>; appends the after-state to the log
  at_run() {
    : > "$at_log"
    ( set -euo pipefail
      # shellcheck source=/dev/null
      source "$at_fn"
      eval "$(grep -m1 '^_user_step=' "$REPO_DIR/entrypoint.sh")"
      setpriv() { local o=""; while (( $# )) && [[ "$1" != -- ]]; do o+=" $1"; shift; done; shift; echo "setpriv:$o" >> "$at_log"; "$@"; }
      runuser() { echo "runuser:$1 $2 $3" >> "$at_log"; [[ "${1:-}" == -u && "${2:-}" == alice && "${3:-}" == -- ]] || return 97; shift 3; "$@"; }
      chown() { echo "chown:$*" >> "$at_log"; }
      chmod() { echo "chmod:$*" >> "$at_log"; }
      # shellcheck disable=SC2034  # read by the extracted function
      sandbox_user=alice; _aice_app_env=(APP=1); export APP=1; echo "$3" > "$TMP/at.exit"
      if [[ "$1" == UNSET ]]; then unset AI_AGENT_TMP_RUNNING; else export AI_AGENT_TMP_RUNNING="$1"; fi
      if [[ "$2" == UNSET ]]; then unset AI_AGENT_TMPDIR; else export AI_AGENT_TMPDIR="$2"; fi
      # Bare, as PID 1 calls it: under `|| rc=$?` errexit is off for the whole body.
      setup_agent_tmp
      echo "reached"
      echo "tmpdir:${AI_AGENT_TMPDIR-unset}"
      echo "running:${AI_AGENT_TMP_RUNNING-unset}" ) >> "$at_log" 2>&1
  }
  S=200101-000000-1
  at_run UNSET /var/tmp/$S 0
  grep -qE '^(chown|chmod|args):' "$at_log" && fail "agent-tmp: variable unset runs no chown, chmod or script" || pass "agent-tmp: variable unset runs no chown, chmod or script"
  grep -qx 'reached' "$at_log" && pass "agent-tmp: variable unset returns 0 (bare, under errexit)" || fail "agent-tmp: variable unset returns 0 under errexit"
  grep -qx 'running:unset' "$at_log" && pass "agent-tmp: AI_AGENT_TMP_RUNNING is unset after the step (unset case)" || fail "agent-tmp: running var after unset case"

  at_run "" /var/tmp/$S 0
  [[ "$(grep -E '^(chown|chmod):' "$at_log" | tr '\n' ' ')" == "chown:root:root /var/tmp chmod:1777 /var/tmp " ]] \
    && pass "agent-tmp: empty-but-set runs chown root:root and chmod 1777 on /var/tmp only, no -R" \
    || fail "agent-tmp: root part (got: $(grep -E '^(chown|chmod):' "$at_log" | tr '\n' ' '))"
  grep -qxF "args:3|[/var/tmp][$S][]" "$at_log" && pass "agent-tmp: script gets /var/tmp <slot> <empty running>, three arguments" || fail "agent-tmp: args for empty running (got: $(grep '^args:' "$at_log"))"
  grep -qx 'running:unset' "$at_log" && pass "agent-tmp: AI_AGENT_TMP_RUNNING is unset after the step (empty case)" || fail "agent-tmp: running var after empty case"
  grep -qx "tmpdir:/var/tmp/$S" "$at_log" && pass "agent-tmp: AI_AGENT_TMPDIR kept when the script exits 0" || fail "agent-tmp: tmpdir kept on success"

  at_run "a b ?" /var/tmp/$S 0
  grep -qxF "args:3|[/var/tmp][$S][a b ?]" "$at_log" && pass "agent-tmp: script gets exactly /var/tmp <slot> <running value>, three arguments" || fail "agent-tmp: args (got: $(grep '^args:' "$at_log"))"
  grep -qx 'running:unset' "$at_log" && pass "agent-tmp: AI_AGENT_TMP_RUNNING is unset after the step (listed case)" || fail "agent-tmp: running var after listed case"
  [[ "$(grep '^env:' "$at_log" | sed 's/^env://' | grep -vE '^(PWD|OLDPWD|SHLVL|_)=' | tr '\n' ' ')" == "PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin " ]] \
    && pass "agent-tmp: script's environment is exactly the fixed PATH" \
    || fail "agent-tmp: script env (got: $(grep '^env:' "$at_log" | tr '\n' ' '))"
  grep -qx 'setpriv: --bounding-set=-net_admin,-net_raw --no-new-privs' "$at_log" && grep -qx 'runuser:-u alice --' "$at_log" \
    && pass "agent-tmp: runs through the RT-8 setpriv and runuser -u <sandbox user> --" \
    || fail "agent-tmp: drop (log: $(tr '\n' ';' < "$at_log"))"

  at_run "" /var/tmp/$S 1
  grep -qx 'tmpdir:unset' "$at_log" && grep -qx 'reached' "$at_log" && grep -qx 'running:unset' "$at_log" \
    && pass "agent-tmp: a failing script unsets AI_AGENT_TMPDIR, returns 0, unsets the running var" \
    || fail "agent-tmp: failure handling (got: $(grep -E '^(reached|tmpdir|running):' "$at_log" | tr '\n' ' '))"

  at_run "" /etc/x 0
  grep -qxF "args:3|[/var/tmp][][]" "$at_log" && grep -qx 'running:unset' "$at_log" \
    && pass "agent-tmp: an AI_AGENT_TMPDIR outside /var/tmp/ gives the script an empty slot, and the running var is unset" \
    || fail "agent-tmp: outside slot (got: $(grep '^args:' "$at_log"))"
fi

# The agent shell must not be root: capsh switching 0 to 0 clears no
# capabilities (bugs review ENV-4). sandbox.sh refuses it; the entrypoint does
# too, for a container started some other way, before anything else runs.
fn="$TMP/refuse_root_identity.sh"
sed -n '/^refuse_root_identity()/,/^}/p' "$REPO_DIR/entrypoint.sh" > "$fn"
[[ -s "$fn" ]] || fail "refuse_root_identity() not found in entrypoint.sh"
for v in "SANDBOX_UID=0 SANDBOX_GID=1000" "SANDBOX_UID=1000 SANDBOX_GID=0" "SANDBOX_UID=00 SANDBOX_GID=1000" \
         "SANDBOX_UID=+0 SANDBOX_GID=1000" "SANDBOX_UID=-0 SANDBOX_GID=1000" "SANDBOX_UID=0x0 SANDBOX_GID=1000" \
         "SANDBOX_UID=4294967296 SANDBOX_GID=1000"; do
  out="$(env -i HOME="$TMP" PATH=/usr/bin:/bin $v bash -c ". '$fn'; refuse_root_identity; echo reached" 2>&1)"; rc=$?
  [[ "$rc" != 0 && "$out" != *reached* && "$out" == *'must not run as root'* ]] \
    && pass "the entrypoint refuses $v" || fail "entrypoint with $v (rc=$rc; out: $out)"
done
out="$(env -i HOME="$TMP" PATH=/usr/bin:/bin SANDBOX_UID=' 0' SANDBOX_GID=1000 bash -c ". '$fn'; refuse_root_identity; echo reached" 2>&1)"; rc=$?
[[ "$rc" != 0 && "$out" != *reached* ]] && pass "the entrypoint refuses a padded SANDBOX_UID=' 0'" || fail "padded uid (rc=$rc; out: $out)"
out="$(env -i HOME="$TMP" PATH=/usr/bin:/bin SANDBOX_UID=1000 SANDBOX_GID=1000 bash -c ". '$fn'; refuse_root_identity; echo reached" 2>&1)"
[[ "$out" == reached ]] && pass "the entrypoint lets a non-root identity through" || fail "entrypoint refused 1000:1000 ($out)"
# With a user NAME, the check is on what the name resolves to: an ordinary
# user passes, and a name that resolves to nothing is refused (it falls back to
# 0, never to "unknown, so allowed"). A fake `id` answers both, so the case is
# the same on every host: a real `nobody` is 65534 on Linux and -2 on macOS.
idbin="$TMP/idbin"; mkdir -p "$idbin"
cat > "$idbin/id" <<'FAKEID'
#!/bin/sh
case "$1 $2" in
  "-u alice") echo 4242 ;;
  "-g alice") echo 4343 ;;
  *) exit 1 ;;
esac
FAKEID
chmod +x "$idbin/id"
out="$(env -i HOME="$TMP" PATH="$idbin:/usr/bin:/bin" bash -c ". '$fn'; refuse_root_identity alice; echo reached" 2>&1)"
[[ "$out" == reached ]] && pass "the entrypoint lets a named non-root user through (alice, 4242:4343)" \
  || fail "entrypoint refused the named user alice ($out)"
out="$(env -i HOME="$TMP" PATH="$idbin:/usr/bin:/bin" bash -c ". '$fn'; refuse_root_identity no-such-user-ai-containers; echo reached" 2>&1)"; rc=$?
[[ "$rc" != 0 && "$out" != *reached* ]] && pass "a user name that resolves to nothing is refused" \
  || fail "an unresolvable user name was let through (rc=$rc; out: $out)"
# And after the user is set up, whatever useradd made of the id: the user capsh
# switches to must not resolve to uid 0.
grep -qF 'refuse_root_identity "$sandbox_user"' "$REPO_DIR/entrypoint.sh" \
  && pass "setup_sandbox_user re-checks the user it made before anyone switches to it" \
  || fail "no post-setup uid check in entrypoint.sh"
first="$(grep -nE '^(verify_launcher_mounts|refuse_root_identity|case "\$mode" in)$' "$REPO_DIR/entrypoint.sh" | cut -d: -f2 | tr '\n' ' ')"
[[ "$first" == "verify_launcher_mounts refuse_root_identity case \"\$mode\" in " ]] \
  && pass "refuse_root_identity runs before any mode does anything" \
  || fail "refuse_root_identity wiring (order: $first)"

# ~/.claude/sessions has to be this container's own tmpfs (sandbox.sh: AI_CLAUDE_SESSIONS). Docker
# sets one up where a link leads, and a container of the group from before this can put one
# there at the moment of the launch: to /tmp, say, and the firewall's list was the agent's.
# What counts is where the kernel says that the mount is, whatever stands at the path by now.
fn="$TMP/verify_claude_sessions.sh" cs_mi="$TMP/cs.mountinfo"
awk '/^verify_claude_sessions\(\) \{/,/^\}/' "$REPO_DIR/entrypoint.sh" | sed "s#/proc/self/mountinfo#$cs_mi#g" > "$fn"
grep -qF "$cs_mi" "$fn" && pass "verify_claude_sessions could be extracted, with its list of mounts replaced" \
  || fail "verify_claude_sessions could be extracted, with its list of mounts replaced"
cs_mount() {  # <mount point, as the kernel writes it> [<type> [<root>]]: the list of a container with this mount in it
  printf '%s\n' '812 700 0:95 / / rw,relatime master:301 - overlay overlay rw' '830 812 0:31 /g/.claude /home/dev/.claude rw - btrfs /dev/sda rw' \
    "831 830 0:120 ${3:-/} $1 rw,nosuid shared:7 master:2 - ${2:-tmpfs} tmpfs rw,mode=700" '840 812 0:99 / /dev rw - tmpfs tmpfs rw' > "$cs_mi"
}
# What is at the path, by the number of its device (no link followed): the tmpfs, or not.
mkdir -p "$TMP/csbin"; printf '#!/bin/sh\n[ "$1" = -c ] && [ "$2" = %%Hd:%%Ld ] && cat "%s"\n' "$TMP/cs.dev" > "$TMP/csbin/stat"; chmod +x "$TMP/csbin/stat"; echo 0:31 > "$TMP/cs.dev"
cs_check() { env -i HOME="$TMP" PATH="$TMP/csbin:/usr/bin:/bin" ${1:+AI_CLAUDE_SESSIONS="$1"} "$BASH" -c "set -euo pipefail; . '$fn'; verify_claude_sessions; echo reached" 2>&1; }
cs_ok() { out="$(cs_check "$1")"; [[ "$out" == reached ]] && pass "$2" || fail "$2 (got: $out)"; }
cs_refused() {
  local rc=0; out="$(cs_check "$1")" || rc=$?
  [[ "$rc" != 0 && "$out" != *reached* && "$out" == *"ERROR: $1 is not the folder"*"launch again."* ]] && pass "$2" || fail "$2 (rc=$rc; got: $out)"
}
cs_at="$TMP/cs/sessions"; mkdir -p "$cs_at"
cs_mount "$cs_at"; cs_ok "$cs_at" "a ~/.claude/sessions that is the container's tmpfs lets it start"
cs_mount /elsewhere; cs_ok "" "no AI_CLAUDE_SESSIONS, as from an older launcher: nothing to check"
cs_refused "$cs_at" "a tmpfs that landed elsewhere, and a plain folder at the path again, end the start"
rmdir "$cs_at"; ln -s /proc "$cs_at"
cs_refused "$cs_at" "a tmpfs that landed elsewhere, and a link to some other mount at the path, end the start"
cs_mount /tmp; cs_refused "$cs_at" "a tmpfs that landed in /tmp ends the start"
cs_mount "$cs_at/x"; cs_refused "$cs_at" "a tmpfs below the path is not the one at it"
cs_mount "$cs_at" ext4; cs_refused "$cs_at" "a mount at the path that is no tmpfs ends the start"
cs_mount '/home/a\040b\134c\011d\134040/.claude/sessions'
cs_ok $'/home/a b\\c\td\\040/.claude/sessions' "a blank, a backslash and a tab in the path are read as the kernel writes them"
cs_refused '/home/a\040b\134c\011d\134040/.claude/sessions' "  … and the kernel's spelling itself is another path"
# In a folder that ignores case the kernel names the place as it is on the disk (measured).
cs_mount "${cs_at%/*}/Sessions"; cs_refused "$cs_at" "a tmpfs beside the path, and something else at it, ends the start"
echo 0:120 > "$TMP/cs.dev"; cs_ok "$cs_at" "a tmpfs that the kernel names in other letters is the one at the path"
cs_mount "${cs_at%/*}/Sessions" ext4; cs_refused "$cs_at" "  … but no other kind of mount there"
cs_mount /elsewhere/sessions; cs_refused "$cs_at" "  … and none in another folder"
# A group that lies on a tmpfs of the host: each mount from it is of the type, and has the number
# of what is at the path, a link that another container has put there too. Its root is a folder.
cs_mount "${cs_at%/*}/l" tmpfs /books/.claude/l
cs_refused "$cs_at" "a folder of a group on a tmpfs, mounted beside the path, is not the container's tmpfs"
cs_mount "$cs_at" tmpfs /books/.claude/sessions
cs_refused "$cs_at" "  … nor is one that is mounted at the path itself"
printf '#!/bin/sh\nexit 1\n' > "$TMP/csbin/stat"; cs_mount "$cs_at"; cs_ok "$cs_at" "the tmpfs at the path is enough where nothing can be told of what is at it"
rm "$cs_mi"; out="$(cs_check "$cs_at")"; rc=$?
[[ "$rc" != 0 && "$out" != *reached* ]] && pass "no list of mounts to read ends the start" || fail "no list of mounts to read (rc=$rc; got: $out)"
first="$(grep -nE '^(verify_claude_sessions|case "\$mode" in)$' "$REPO_DIR/entrypoint.sh" | cut -d: -f2 | tr '\n' ' ')"
[[ "$first" == "verify_claude_sessions case \"\$mode\" in " ]] \
  && pass "verify_claude_sessions runs before any mode does anything" || fail "verify_claude_sessions wiring (order: $first)"
# The launcher asks an image for its label before it gives a container that tmpfs: it has to
# stand in the Dockerfile that ships this entrypoint, and be the one that the launcher wants.
cs_label="$(sed -n 's/^LABEL \(ai-containers\.claude-sessions\)=\(.*\)$/\1 \2/p' "$REPO_DIR/Dockerfile")"
[[ "$cs_label" == "ai-containers.claude-sessions checked" ]] && grep -qx 'COPY entrypoint.sh /entrypoint.sh' "$REPO_DIR/Dockerfile" \
  && grep -qF "'{{index .Config.Labels \"${cs_label% *}\"}}'" "$REPO_DIR/sandbox.sh" \
  && pass "the image's label says that its entrypoint has the check, and the launcher asks for it" \
  || fail "the label of the check (Dockerfile: '$cs_label')"
# And no image is built with the label where the entrypoint does not call the check.
cs_run="$(sed -n 's/^RUN \(grep .*verify_claude_sessions .*\)$/\1/p' "$REPO_DIR/Dockerfile")"
cs_built() { bash -euo pipefail -c "${cs_run//\/entrypoint.sh/"$TMP/cs.entrypoint"}" 2>&1; }
cp "$REPO_DIR/entrypoint.sh" "$TMP/cs.entrypoint"; out="$(cs_built)"; rc=$?
sed 's/^verify_claude_sessions$/# verify_claude_sessions/' "$REPO_DIR/entrypoint.sh" > "$TMP/cs.entrypoint"; out2="$(cs_built)"; rc2=$?
[[ -n "$cs_run" && "$rc" == 0 && -z "$out" && "$rc2" != 0 && "$out2" == *ERROR*ai-containers.claude-sessions* ]] \
  && pass "the build ends where the entrypoint does not call the check that the label promises" \
  || fail "the build's look at the entrypoint (RUN '$cs_run': rc=$rc '$out'; without the call rc=$rc2 '$out2')"

# ── the restricted firewall's rules, in order, by EXECUTION ────────────────────
# apply_restricted_firewall is run with recording iptables/ip6tables, its
# refresh script replaced and the refresh loop's sleep failing, so it returns.
# Each family accepts its _recent set after its live set and before NFLOG
# (issue #464). The IPv6 chain lets out neighbour discovery's solicitations
# and advertisements, without which no IPv6 neighbour is reachable, and then
# drops any source that is not this container's, ICMPv6 included: a process
# with no privilege can send IPv6 from any address (issue #472).
fw_log="$TMP/fw.log"; : > "$fw_log"
printf '#!/usr/bin/env bash\nprintf "refresh %%s\\n" "$*" >> %q\n' "$fw_log" > "$TMP/fw-refresh"; chmod +x "$TMP/fw-refresh"
awk '/^apply_restricted_firewall\(\) \{/,/^\}/' "$REPO_DIR/entrypoint.sh" \
  | sed "s|/usr/local/bin/refresh-ipset-allowlist.sh|$TMP/fw-refresh|g" > "$TMP/fw-fn.sh"
if [[ "$(grep -c "$TMP/fw-refresh" "$TMP/fw-fn.sh")" == 2 ]]; then
  pass "apply_restricted_firewall could be extracted with its refresh script replaced in both places"
else
  fail "apply_restricted_firewall could be extracted with its refresh script replaced in both places"
fi
FW_LOG="$fw_log" bash -c '
  set -euo pipefail
  iptables()  { printf "4 %s\n" "$*" >> "$FW_LOG"; }
  ip6tables() { printf "6 %s\n" "$*" >> "$FW_LOG"; }
  sleep() { return 1; }
  domains_file=/d cidrs_file=/c ipv4_set_name=allowed_ipv4 ipv6_set_name=allowed_ipv6
  . "$1"
  apply_restricted_firewall
  wait
' _ "$TMP/fw-fn.sh" 2>/dev/null
expect_fw="refresh /d /c allowed_ipv4 allowed_ipv6
4 -F OUTPUT
4 -P OUTPUT DROP
4 -A OUTPUT -m conntrack --ctstate ESTABLISHED,RELATED -j ACCEPT
4 -A OUTPUT -o lo -j ACCEPT
4 -A OUTPUT -p udp --dport 53 -j ACCEPT
4 -A OUTPUT -p tcp --dport 53 -j ACCEPT
4 -A OUTPUT -m set --match-set allowed_ipv4 dst -j ACCEPT
4 -A OUTPUT -m set --match-set allowed_ipv4_recent dst -j ACCEPT
4 -A OUTPUT -j NFLOG --nflog-prefix BLOCKED --nflog-group 100
6 -F OUTPUT
6 -P OUTPUT DROP
6 -A OUTPUT -p ipv6-icmp --icmpv6-type 135 -j ACCEPT
6 -A OUTPUT -p ipv6-icmp --icmpv6-type 136 -j ACCEPT
6 -A OUTPUT -m addrtype ! --src-type LOCAL -j DROP
6 -A OUTPUT -m conntrack --ctstate ESTABLISHED,RELATED -j ACCEPT
6 -A OUTPUT -o lo -j ACCEPT
6 -A OUTPUT -p udp --dport 53 -j ACCEPT
6 -A OUTPUT -p tcp --dport 53 -j ACCEPT
6 -A OUTPUT -m set --match-set allowed_ipv6 dst -j ACCEPT
6 -A OUTPUT -m set --match-set allowed_ipv6_recent dst -j ACCEPT
6 -A OUTPUT -j NFLOG --nflog-prefix BLOCKED --nflog-group 100"
if [[ "$(cat "$fw_log")" == "$expect_fw" ]]; then
  pass "the restricted firewall: each family's _recent set after its live set, before NFLOG; IPv6 lets neighbour discovery out, then drops any foreign source"
else
  fail "the restricted firewall's rules — got: $(tr '\n' '|' < "$fw_log")"
fi

# Where ip6tables cannot be used, the warning box is printed; ALLOW_IPV6_BYPASS=1
# hides all of it, as the box and AGENTS.md say, where it hid only the hint
# under the box (bugs review RT-23).
fw6() {  # $1 = ALLOW_IPV6_BYPASS or empty; the run's stderr
  # shellcheck disable=SC2069  # deliberate: stderr is what is captured, stdout dropped
  FW_LOG="$fw_log" ALLOW_IPV6_BYPASS="$1" bash -c '
    set -euo pipefail
    iptables()  { :; }
    ip6tables() { return 1; }
    sleep() { return 1; }
    domains_file=/d cidrs_file=/c ipv4_set_name=allowed_ipv4 ipv6_set_name=allowed_ipv6
    . "$1"
    apply_restricted_firewall
    wait
  ' _ "$TMP/fw-fn.sh" 2>&1 >/dev/null
}
fw6_plain="$(fw6 "")"; fw6_bypass="$(fw6 1)"
if [[ "$fw6_plain" == *'IPv6 egress is UNRESTRICTED'* && "$fw6_plain" == *'Hint: set ALLOW_IPV6_BYPASS=1'* \
      && "$fw6_bypass" != *IPv6* && "$fw6_bypass" != *ALLOW_IPV6_BYPASS* ]]; then
  pass "with no ip6tables the IPv6 warning is printed, and ALLOW_IPV6_BYPASS=1 hides all of it"
else
  fail "the IPv6 warning (unset: $(tr '\n' '|' <<<"$fw6_plain"); set: $(tr '\n' '|' <<<"$fw6_bypass"))"
fi

printf '\n%d failure(s)\n' "$fails"; exit "$fails"
