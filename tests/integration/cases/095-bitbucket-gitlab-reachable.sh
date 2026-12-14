#!/usr/bin/env bash
# summary:  the bitbucket= and gitlab= fragments let git over HTTPS, git over
#           SSH on ports 22 and 443, and each REST API through restricted mode
# tags:     network-mode restricted slow needs-external
# requires: docker netadmin external
# timeout:  900
#
# Issue #475. The allowlist is the two fragments exactly as this tree has
# them, read with the harness's own comment stripper, so a host a vendor moves
# fails here, in the nightly run, rather than in a user's push: Bitbucket moved
# git over SSH from bitbucket.org to ssh.bitbucket.org on 2026-12-10.
#
# Every probe runs as the sandbox user sandbox_up creates (uid 1000, as 070 and
# 089 run theirs), with no key and no token; not as agent_exec's uid, the
# host's, which is 1001 on a CI runner and has no passwd entry there, where ssh
# refuses to run at all ("No user exists for uid 1001"). A git server that
# lists a public repository's HEAD, an API that answers with any HTTP status,
# and an SSH server that answers "Permission denied (publickey)" were each
# reached; behind the firewall, a host not allowed times out instead, and curl
# reports 000. Any status, not only 200: Bitbucket rate-limits anonymous API
# calls per address, a CI runner's shared one included, and a 429 is an answer
# too. The repositories are long-lived public ones (x265 on Bitbucket,
# gitlab-runner on GitLab).
#
# The SSH probes check each server's host key against the vendor's published
# ED25519 key (Bitbucket's https://bitbucket.org/site/ssh; GitLab's, whose
# SHA256 fingerprint eUXGGm1Y… https://gitlab.com/help/instance_configuration
# publishes), so a pass means that vendor answered; a vendor rotating its key
# fails here too, which is when a user's known_hosts needs the new one.
#
# The last check is the control: github.com, which this allowlist does not
# hold, must be blocked, or the probes above would pass on a container whose
# firewall let everything out.
#
# Bounds: a probe of a blocked host takes its own limit (25 s for git and ssh,
# 15 s for curl) on each try of a 45 s it_wait, so about 70 s at worst; eight
# such probes and the control fit the 900 s above.
. "$(dirname "${BASH_SOURCE[0]}")/../lib.sh"

frag() { it_strip_comments < "$IT_REPO_DIR/allowlist-domains.d/$1.txt"; }
hosts="$(frag bitbucket) $(frag gitlab)"
[[ -n "${hosts// /}" ]] || { fail "the bitbucket and gitlab fragments hold no host"; it_finish; }
adir="$(it_scratch)"
# shellcheck disable=SC2086  # one host per word, as allowlist_write takes them
allowlist_write "$adir" "$(printf '%s ' $hosts)" "" ""
sandbox_up restricted "$adir" || it_finish

as_sandbox() { docker exec -u 1000:1000 "$IT_CID" bash -c "$1"; }

bb_key='ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIIazEu89wgQZ4bqs3d63QSMzYVa0MuJ2e2gKTKqu+UUO'
gl_key='ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIAfuCHKVTjquxvt6CM6tdG4SLp1Btn/nOeHHE5UOzRdf'
kh="/tmp/it-095-known-hosts"
if ! as_sandbox "printf '%s\\n' 'ssh.bitbucket.org $bb_key' '[altssh.bitbucket.org]:443 $bb_key' \
     'gitlab.com $gl_key' '[altssh.gitlab.com]:443 $gl_key' > $kh"; then
  fail "could not write the vendors' host keys in the container"; it_finish
fi

git_lists_head() {  # $1=url — the server lists the repository's HEAD
  local out
  out="$(as_sandbox "GIT_TERMINAL_PROMPT=0 timeout 25 git -c credential.helper= ls-remote '$1' HEAD 2>&1")"
  [[ "$out" =~ (^|$'\n')[0-9a-f]{40}[[:space:]]HEAD($'\n'|$) ]]
}
ssh_answers() {  # $1=host $2=port — the vendor's SSH server refuses us for want of a key
  local out
  out="$(as_sandbox "timeout 25 ssh -F /dev/null -p '$2' -o BatchMode=yes -o ConnectTimeout=10 \
    -o StrictHostKeyChecking=yes -o UserKnownHostsFile=$kh -o GlobalKnownHostsFile=/dev/null \
    -o HostKeyAlgorithms=ssh-ed25519 -o LogLevel=ERROR \
    -o IdentitiesOnly=yes -o IdentityFile=/dev/null -T 'git@$1' 2>&1")"
  [[ "$out" == *"Permission denied (publickey)"* ]]
}
api_answers() {  # $1=url — any HTTP status, over a verified TLS connection
  local out
  out="$(as_sandbox "curl -sS --max-time 15 -o /dev/null -w '%{http_code}' '$1' 2>/dev/null")"
  [[ "$out" =~ ^[1-5][0-9][0-9]$ ]]
}
check() {  # $1=label $2…=probe
  local label="$1"; shift
  if it_wait 45 "$@"; then pass "reachable: $label"; else fail "reachable: $label"; fi
}

check "bitbucket.org, git over HTTPS" git_lists_head https://bitbucket.org/multicoreware/x265_git.git
check "api.bitbucket.org, the REST API" api_answers https://api.bitbucket.org/2.0/repositories/multicoreware/x265_git
check "ssh.bitbucket.org:22, git over SSH" ssh_answers ssh.bitbucket.org 22
check "altssh.bitbucket.org:443, git over SSH" ssh_answers altssh.bitbucket.org 443
check "gitlab.com, git over HTTPS" git_lists_head https://gitlab.com/gitlab-org/gitlab-runner.git
check "gitlab.com, the REST API" api_answers 'https://gitlab.com/api/v4/projects/gitlab-org%2Fgitlab-runner'
check "gitlab.com:22, git over SSH" ssh_answers gitlab.com 22
check "altssh.gitlab.com:443, git over SSH" ssh_answers altssh.gitlab.com 443

if as_sandbox "curl -sS --max-time 15 -o /dev/null https://github.com/" >/dev/null 2>&1; then
  fail "blocked: github.com, which this allowlist does not hold, was reachable"
else
  pass "blocked: github.com, which this allowlist does not hold"
fi

it_finish
