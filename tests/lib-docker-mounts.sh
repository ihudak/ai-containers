#!/usr/bin/env bash
# tests/lib-docker-mounts.sh — for the tests' fake dockers. Sourced, never run.
#
# The launcher hands docker each folder and file of the computer as
#   --mount type=bind,"source=<source>","destination=<place>"[,readonly]
# since docker makes one that is missing for a -v (sandbox-common.sh:
# _bind_sure(); tests/test-bind-sources.sh looks at that form). What the other
# tests ask is which source is where, read-only or not, and they ask it in the
# shorter form, -v <source>:<place>[:ro|:rw]. A fake docker that starts with
#   source "<this file>"; mounts_as_v "$@"; set -- "${MOUNTS_AS_V[@]}"
# has its arguments in that form. A name with a ':' has none, and stays.
mounts_as_v() {
  local LC_ALL=C a prev="" s d o more                  # in Turkish a to z has no i
  shopt -s extglob
  MOUNTS_AS_V=()
  for a; do
    if [[ "$prev" == --mount && "$a" =~ ^type=bind,\"source=(.*)\",\"destination=(.*)\"((,readonly|,readonly=false)?)((,[a-z-]+=[a-z]+)*)$ ]]; then
      s="${BASH_REMATCH[1]}" d="${BASH_REMATCH[2]}" o="${BASH_REMATCH[3]}" more="${BASH_REMATCH[5]}"
      if [[ "$s$d" != *:* ]]; then
        s="${s//\"\"/\"}" d="${d//\"\"/\"}"
        s="${s//$'\r\r\n'/$'\r\n'}" d="${d//$'\r\r\n'/$'\r\n'}"
        case "$o" in ,readonly) o=,ro ;; ,readonly=false) o=,rw ;; esac
        o+="${more//,*([a-z-])=/,}"; o="${o/#,/:}"      # consistency=cached is cached there
        MOUNTS_AS_V[${#MOUNTS_AS_V[@]}-1]=-v
        a="${s%/.}:${d%/.}$o"
      fi
    fi
    MOUNTS_AS_V+=("$a"); prev="$a"
  done
}
