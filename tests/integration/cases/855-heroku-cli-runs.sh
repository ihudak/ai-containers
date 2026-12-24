#!/usr/bin/env bash
# summary:  heroku-cli=ON in restricted mode: heroku runs, reaches Heroku's API, keeps a login for the next container, and gives git its credentials for a deploy
# tags:     packages slow needs-external
# requires: docker launcher netadmin
# image:    services
# timeout:  600
#
# WHAT IS PROVEN, against the real image the `services` variant builds with
# heroku-cli=ON, in RESTRICTED mode, in the agent's non-login shell:
#   1. heroku is installed and runs;
#   2. it reaches Heroku's API through the firewall: a made-up key is refused by
#      Heroku itself, not by the network;
#   3. with a key, git gets it for git.heroku.com, where a deploy goes. The CLI sets
#      git up for that by itself in ~/.gitconfig, which is the host's and read-only
#      here, so the image's /etc/gitconfig has to hold it. The launch therefore has a
#      ~/.gitconfig, as a developer's does: with none the CLI's own write succeeds;
#   4. its background updater never started: it cannot replace what root installed;
#   5. a login lands in the group's folder on the host, readable by you alone;
#   6. and the next container of the group is logged in;
#   7. the CLI has no variable that looks like a server's name (…HOST, …URL, …) and
#      that nobody has looked at. It sends the login to whatever some of them name, so
#      container.env may not set those (sandbox.sh: `container_env_filter()`), and ON
#      installs the newest release: when this fails, find out whether the new name gets
#      the login, refuse it there if it does, and add it to the list below. A name of
#      another kind, or one not read as process.env.NAME or process.env['NAME'], is
#      not seen.
#
# There is no account to use, so 5 and 6 log in to a stand-in for Heroku's login
# server and API inside the container, over loopback. It is the real `heroku login`,
# in a terminal, storing what the stand-in hands it. Passing HEROKU_API_KEY in from
# the host is hermetic (tests/test-tool-config-mounts.sh).
#
# Mutations 855-860 demonstrate this case failing.
set -uo pipefail
. "$(dirname "${BASH_SOURCE[0]}")/../lib.sh"

launcher_prepare || it_finish
printf '[user]\n\tname = it\n\temail = it@example.invalid\n' > "$IT_LAUNCH_HOME/.gitconfig"
launcher_up restricted || it_finish

# ── 1. Installed, and it runs ─────────────────────────────────────────────────
ver="$(agent_exec "$IT_CID" 'heroku --version 2>/dev/null' 2>&1)"
[[ "$ver" =~ ^heroku/[0-9]+\.[0-9]+\.[0-9]+\  ]] && pass "heroku runs ($ver)" || fail "heroku --version: '$ver'"

# ── 2. Heroku's API, through the firewall ─────────────────────────────────────
api_out="$(it_scratch)/api.out"
api_answers() {
  agent_exec "$IT_CID" 'HEROKU_API_KEY=it-855-made-up timeout 25 heroku auth:whoami' > "$api_out" 2>&1
  grep -qF 'Error ID: unauthorized' "$api_out"
}
if it_wait 60 api_answers; then
  pass "Heroku's API answers in restricted mode (it refuses a made-up key)"
else
  fail "heroku auth:whoami in restricted mode: '$(head -c 300 "$api_out" | tr '\n' ' ')'"
fi

# ── 3. git's credentials for a deploy ─────────────────────────────────────────
if agent_exec "$IT_CID" 'git config --global it.probe 1' >/dev/null 2>&1; then
  fail "the container's global git config is writable, so this proves nothing"
else
  cred="$(agent_exec "$IT_CID" 'printf "protocol=https\nhost=git.heroku.com\n\n" | HEROKU_API_KEY=it-855-key GIT_TERMINAL_PROMPT=0 timeout 30 git credential fill' 2>&1)"
  grep -qxF 'password=it-855-key' <<<"$cred" && pass "git gets the key for git.heroku.com, with a read-only ~/.gitconfig" \
    || fail "git credential fill for git.heroku.com: '$(tr '\n' ' ' <<<"$cred" | head -c 300)'"
fi

# ── 4. No background updater ──────────────────────────────────────────────────
# The CLI touches ~/.cache/heroku/autoupdate as it starts one, on its first run.
upd="$(agent_exec "$IT_CID" 'cd ~/.cache/heroku && { [ -e autoupdate ] && echo started || echo none; }' 2>&1)"
[[ "$upd" == none ]] && pass "the CLI's background updater has not started" || fail "the CLI's background updater: '$upd'"

# ── 5. and 6. A login, and the next container ─────────────────────────────────
standin='require("http").createServer((q, s) => { q.resume(); q.on("end", () => {
  const j = (o, c) => { s.writeHead(c || 200, {"content-type": "application/json"}); s.end(JSON.stringify(o)); };
  if (q.url === "/auth") return j({browser_url: "/browser", cli_url: "/cli", token: "t"});
  if (q.url === "/cli") return j({access_token: "it-855-token"});
  if (q.url === "/account" && q.headers.authorization === "Bearer it-855-token") return j({email: "it-855@example.invalid"});
  j({id: "unauthorized", message: "no"}, 401); }); }).listen(8099, "127.0.0.1")'
at='HEROKU_HOST=http://127.0.0.1:8099 HEROKU_LOGIN_HOST=http://127.0.0.1:8099'
standin_up() {  # $1=cid
  docker exec -d -u "$IT_LAUNCH_UID:$IT_LAUNCH_GID" "$1" node -e "$standin" \
    && it_wait 20 agent_exec "$1" 'curl -s -o /dev/null http://127.0.0.1:8099/'
}
whoami_out() { agent_exec "$1" "$at timeout 25 heroku auth:whoami 2>/dev/null" 2>&1; }

netrc="$IT_LAUNCH_HOME/.ai-containers/default/.netrc"
standin_up "$IT_CID" || fail "the stand-in server did not start"
[[ -z "$(whoami_out "$IT_CID")" ]] || fail "logged in before any login, so this proves nothing"
# A key press answers "Press any key to open up the browser"; `script` is the terminal.
login_out="$(agent_exec "$IT_CID" "for i in \$(seq 30); do sleep 1; printf y; done | $at timeout 40 script -qec 'heroku login' /dev/null" 2>&1)"
if grep -qF 'password it-855-token' "$netrc" 2>/dev/null; then
  mode="$(stat -c '%a' "$netrc" 2>/dev/null || stat -f '%Lp' "$netrc")"
  [[ "$mode" == 600 ]] && pass "a login is in the group's folder on the host, mode 600" || fail "the group's .netrc has mode $mode, want 600"
else
  fail "no login in the group's .netrc (heroku login: '$(LC_ALL=C tr -cd '[:print:]\n' <<<"$login_out" | tr '\n' ' ' | head -c 300)')"
fi

sandbox_down "$IT_CID"
launcher_up restricted || it_finish
standin_up "$IT_CID" || fail "the stand-in server did not start in the second container"
who="$(whoami_out "$IT_CID")"
[[ "$who" == 'it-855@example.invalid' ]] && pass "the next container of the group is logged in" \
  || fail "the next container is not logged in: '$who'"

# ── 7. The variables that name a server ───────────────────────────────────────
known=' HEROKU_HOST HEROKU_LOGIN_HOST HEROKU_GIT_HOST HEROKU_PARTICLEBOARD_URL HEROKU_DATA_HOST HEROKU_POSTGRESQL_HOST HEROKU_REDIS_HOST HEROKU_EXEC_URL HEROKU_CI_WEBSOCKET_URL HEROKU_ANALYTICS_URL PGDIAGNOSE_URL '
known+='HEROKU_BUILDPACK_REGISTRY_URL HEROKU_STATUS_HOST SSO_URL '   # these get no login
names="$(agent_exec "$IT_CID" 'cd "$(dirname "$(readlink -f /usr/local/bin/node)")/../lib/node_modules/heroku" \
  && grep -rhoE "process\.env(\.|\[.)[A-Za-z0-9_]*(HOST|URL|URI|ENDPOINT|DOMAIN)[A-Za-z0-9_]*" dist node_modules/@heroku* --include="*.js" | sed "s/.*[^A-Za-z0-9_]//" | sort -u' 2>&1)"
new=""; for n in $names; do [[ "$known" == *" $n "* ]] || new+=" $n"; done
if [[ "$names" != *HEROKU_HOST* ]]; then fail "could not read the CLI's variables: '$(head -c 200 <<<"$names")'"
elif [[ -z "$new" ]]; then pass "every variable of the CLI's that looks like a server's name is known ($(wc -w <<<"$names" | tr -d ' ') names)"
else fail "the CLI has variables that look like a server's name and nobody has looked at:$new"; fi

it_finish
