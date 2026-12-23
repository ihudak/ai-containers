#!/usr/bin/env bash
# summary:  gitlab-cli=ON in restricted mode: glab runs, reaches GitLab.com with gitlab= off, keeps its config in the group, and works in a repository the launcher protects
# tags:     packages slow needs-external
# requires: docker launcher netadmin
# image:    services
# timeout:  600
#
# WHAT IS PROVEN, against the real image the `services` variant builds with
# gitlab-cli=ON, in RESTRICTED mode, in the agent's non-login shell:
#   1. glab is installed and runs. ON names no version, so this is also the
#      lookup of the newest one (tools.d/gitlab-cli.conf: latest_url): GitLab has
#      no file named "latest", and a lookup that broke installs nothing, with
#      only a warning in the build log;
#   2. it reads a public project (glab's own) from GitLab.com's API through the
#      firewall. The variant leaves gitlab= off, so the only thing that can have
#      allowed gitlab.com is the descriptor's allowlist_fragment;
#   3. what it writes to its config is in the group's folder on the host, which
#      is where a login has to land to outlive the container;
#   4. in a terminal, in a repository of the host's, whose .git/config the
#      launcher binds read-only, `glab mr list` lists merge requests once the two
#      settings docs/components/gitlab-cli.md has the user write on the host are
#      there. Without them glab writes them itself on first use and, where it
#      cannot, stops. A terminal matters: with none, `mr list` writes nothing.
#      The docs' recipe is glab's own, undocumented, so this is also what says a
#      newer glab has changed it.
#
# No login: there is no account to use. Passing GITLAB_TOKEN and GITLAB_HOST in
# is hermetic (tests/test-tool-config-mounts.sh), as are the lookup's failures
# (tests/test-tools-d.sh).
#
# Mutations 850-853 demonstrate this case failing.
set -uo pipefail
. "$(dirname "${BASH_SOURCE[0]}")/../lib.sh"

proj="$(it_scratch)/proj"
launcher_engine_in "$proj" || it_finish
hostgit() {  # plain git, reading none of the developer's configuration
  GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 \
    git -C "$proj" -c user.email=host@example.invalid -c user.name=host -c commit.gpgsign=false "$@"
}
if ! { GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 git init -q "$proj" \
       && hostgit commit -q --allow-empty -m base \
       && hostgit remote add origin https://gitlab.com/gitlab-org/cli.git; }; then
  fail "could not make the repository on the host"; it_finish
fi
# What the docs have the user write.
hostgit config remote.origin.glab-resolved-base base
hostgit config remote.origin.glab-resolved-head head

launcher_up restricted "$proj" || it_finish

# ── 1. Installed, and it runs ─────────────────────────────────────────────────
ver="$(agent_exec "$IT_CID" 'glab --version' 2>&1)"
[[ "$ver" =~ ^glab\ [0-9]+\.[0-9]+\.[0-9]+ ]] && pass "glab runs ($ver)" || fail "glab --version: '$ver'"

# ── 2. GitLab.com's API, through the firewall ─────────────────────────────────
api_out="$(it_scratch)/api.out"
reads_project() {
  agent_exec "$IT_CID" 'timeout 25 glab api projects/gitlab-org%2Fcli' > "$api_out" 2>&1
  grep -qF '"path_with_namespace":"gitlab-org/cli"' "$api_out"
}
if it_wait 60 reads_project; then
  pass "glab reads a public project from GitLab.com in restricted mode, with gitlab= off"
else
  fail "glab api in restricted mode: '$(head -c 300 "$api_out" | tr '\n' ' ')'"
fi

# ── 3. Its config is the group's ──────────────────────────────────────────────
set_out="$(agent_exec "$IT_CID" 'glab config set -g editor it-850-editor' 2>&1)"
cfg="$IT_LAUNCH_HOME/.ai-containers/default/.config/glab-cli/config.yml"
if grep -qxF 'editor: it-850-editor' "$cfg" 2>/dev/null; then
  pass "what glab writes to its config is in the group's folder on the host"
else
  fail "no such setting in the group's glab config (glab: '$set_out'; $cfg: $(ls -l "$cfg" 2>&1))"
fi

# ── 4. In a terminal, in a protected repository ───────────────────────────────
mr_out="$(it_scratch)/mr.out"
lists_mrs() {
  docker exec -t -u "$IT_LAUNCH_UID:$IT_LAUNCH_GID" -w /workspace/proj "$IT_CID" \
    bash -c 'TERM=xterm timeout 25 glab mr list --per-page 1' > "$mr_out" 2>&1 </dev/null
  grep -qF 'open merge request' "$mr_out"
}
if agent_exec "$IT_CID" 'git -C /workspace/proj config it.probe 1' >/dev/null 2>&1; then
  fail "the repository's .git/config is writable in the container, so this proves nothing"
elif it_wait 60 lists_mrs; then
  pass "glab mr list works in a terminal, in a repository whose .git/config is read-only"
else
  fail "glab mr list in a protected repository: '$(LC_ALL=C tr -cd '[:print:]\n' < "$mr_out" | tr '\n' ' ' | head -c 400)'"
fi

it_finish
