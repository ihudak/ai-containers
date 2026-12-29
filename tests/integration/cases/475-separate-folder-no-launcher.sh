#!/usr/bin/env bash
# summary:  container files in a folder of their own: the agent works in the project and finds the launcher's .ai-containers nowhere
# tags:     mounts fast
# requires: docker launcher
#
# `project-init.sh --separate` puts the container files beside the project, and its
# sandbox.local.env names the project by SANDBOX_WORKDIR. The promise is that a container
# never sees them: not read-only, as case 450 has it for a project that holds its launcher,
# but not at all. tests/test-project-init-where.sh reads the arguments of docker run; here a
# launch from what the wizard wrote is asked from the inside, by name and by the mounts.
#
# The wizard writes projects.conf beside itself, so it runs from a copy of the engine. The
# launch gets no working folder from here: it has to come from the file the wizard wrote,
# and with mutation 475 that is the folder of the launcher.
. "$(dirname "${BASH_SOURCE[0]}")/../lib.sh"

same() { if [[ "$2" == "$3" ]]; then pass "$1"; else fail "$1 — expected [$2], got [${3//$'\n'/ }]"; fi; }

dir="$(it_scratch)"; proj="$dir/bookstore"; box="$dir/workspace/bookstore"
mkdir -p "$proj" "$dir/engine"
printf 'marker-project\n' > "$proj/MARKER"
launcher_prepare || it_finish
# shellcheck source=shared-files.sh
source "$IT_REPO_DIR/shared-files.sh" || { fail "shared-files.sh can be read"; it_finish; }
for f in "${AI_CONTAINERS_SHARED_FILES[@]}" project-init.sh project-files.sh shared-files.sh sandbox.conf projects.conf.example \
         allowlist-domains.d allowlist-proxy-domains.d allowlist-cidrs.d tools.d services.d; do
  [[ ! -e "$IT_REPO_DIR/$f" ]] || cp -pR "$IT_REPO_DIR/$f" "$dir/engine/" || { fail "a copy of the engine: $f"; it_finish; }
done

# The path is given; each question that is left gets the answer it proposes.
if printf '\n%.0s' {1..12} | HOME="$IT_LAUNCH_HOME" bash "$dir/engine/project-init.sh" --separate "$proj" > "$dir/init.log" 2>&1 \
   && [[ -x "$box/.ai-containers/runme.sh" ]]
then pass "project-init.sh --separate makes the setup beside the project"
else fail "project-init.sh --separate makes the setup beside the project"; sed 's/^/     /' "$dir/init.log"; it_finish; fi
same "the project holds what it held" "MARKER" "$(ls -A "$proj")"

# shellcheck disable=SC2034  # read by lib.sh: launcher_up runs the sandbox.sh there
IT_ENGINE_DIR="$box/.ai-containers"
IT_LAUNCHER_ENV_KEYS=" ${IT_LAUNCHER_ENV_KEYS//$'\n'/ } "; IT_LAUNCHER_ENV_KEYS="${IT_LAUNCHER_ENV_KEYS/ SANDBOX_WORKDIR / }"
launcher_up open || it_finish

assert_agent_reads "$IT_CID" /workspace/bookstore/MARKER marker-project
assert_writable    "$IT_CID" /workspace/bookstore
same "the agent starts in the project" /workspace/bookstore "$(docker inspect --format '{{.Config.WorkingDir}}' "$IT_CID")"
# The same search finds the marker, so that nothing found is not a search that does not work.
found="$(agent_exec "$IT_CID" "find /workspace \\( -iname .ai-containers -o -name sandbox.sh -o -name MARKER \\) 2>/dev/null")"
same "no .ai-containers in the container, and no launcher" /workspace/bookstore/MARKER "$found"
mounts="$(docker inspect --format '{{range .Mounts}}{{.Source}}{{"\n"}}{{end}}' "$IT_CID")"
if grep -qF "/bookstore" <<<"$mounts" && ! grep -qF "/workspace/bookstore" <<<"$mounts"
then pass "nothing of the folder is mounted"
else fail "nothing of the folder is mounted — the mounts: $(tr '\n' ' ' <<<"$mounts")"; fi

it_finish
