#!/usr/bin/env bash
set -euo pipefail
# On a Mac, Homebrew's bash without a language asks macOS for the user's each time that it sets the
# locale back, and a child of it ($( ), < <( )) can crash there: what it had to say is lost, or the
# script ends without a word. Nothing of ours is translated, so English is as good as any.
[[ "$OSTYPE" != darwin* || -n "${LC_ALL:-}${LANG:-}" ]] || export LANG=en_US.UTF-8
# A relative `cd` would search the host shell's CDPATH first, which moved a
# relative core.worktree somewhere else (GIT-17; G73).
unset CDPATH
# A bounded read that was cut off signals this process from a subshell (_rd_fail),
# and says why on the stderr saved here: every caller sends its own to /dev/null.
exec {_rd_errfd}>&2
trap 'exit 1' USR1

# sandbox.sh — run the AI sandbox container.
#
# Build the image with ./build.sh and manage repo volumes with ./repo.sh.

_here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=SCRIPTDIR/sandbox-common.sh
source "${_here}/sandbox-common.sh"
# The folder this launch started from, by which copies-lib.sh knows it later. Nothing to say where it
# cannot be told: only what copies need is refused then.
_here_id="$(_ac_dev_ino "$_here/." || true)"
# shellcheck source=host-preflight.sh
source "${_here}/host-preflight.sh"
# What copies need, also where there are none in the end: later in a launch another folder can stand at this
# path. An engine of before has no such file.
# shellcheck source=SCRIPTDIR/copies-lib.sh
[[ ! -f "${_here}/copies-lib.sh" ]] || source "${_here}/copies-lib.sh"
# shellcheck source=version.sh
# Sourced HERE and not from sandbox-common.sh: several test fixtures copy a
# hand-picked set of engine files into an isolated tree, and a new hard
# dependency in sandbox-common.sh breaks every one of them. Only the entry
# points that call version_report() need it — the same reason six entry points
# source bash-floor.sh directly.
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/version.sh"

# Parse a host-pointer value "[@]<source>[:ro|:rw]" into three globals the caller
# reads immediately: PTR_KIND (volume|path), PTR_SRC (repo name or host path),
# PTR_MODE (ro|rw — the trailing suffix when $3 is 1, else the $2 default).
parse_pointer_spec() {  # $1=raw value  $2=default mode  $3=allow_suffix(1|0)
  local val="$1" default_mode="$2" allow_suffix="$3"
  PTR_MODE="$default_mode"
  if [[ "$allow_suffix" == "1" ]]; then
    case "$val" in
      *:ro) PTR_MODE="ro"; val="${val%:ro}" ;;
      *:rw) PTR_MODE="rw"; val="${val%:rw}" ;;
    esac
  fi
  if [[ "${val:0:1}" == "@" ]]; then
    PTR_KIND="volume"; PTR_SRC="${val#@}"
  else
    PTR_KIND="path"; PTR_SRC="$val"
  fi
}

# For a @name pointer, echo "name:mode" to append to the repo list — UNLESS 'name'
# is already listed, in which case echo nothing (the existing REPOS/@primary entry
# wins) and note a mode divergence on stderr. Pass the current repo list as $3...
# _repo_volume_foreign <repo> <volume>: refuse the launch (exit 1) when <volume>
# exists and its ai-containers.repo label names a repo other than <repo>; the
# message names the prefix the volume belongs to where its name shows it.
_repo_volume_foreign() {
  local owner; owner="$(docker_volume_label "$2" ai-containers.repo)"
  [[ -z "$owner" || "$owner" == "$1" ]] && return 0
  printf "ERROR: repo '%s': volume %s is labelled for repo '%s'; refusing to attach it.\n" "$1" "$2" "$owner" >&2
  local base="${2%--wc-*}"
  if [[ "$base" == *"-repo-$owner" ]]; then
    printf "       It is repo '%s' of REPO_VOLUME_PREFIX=%s, whose name collides with '%s' here.\n" "$owner" "${base%-repo-"$owner"}" "$1" >&2
  fi
  printf "       Attach '%s' under its own prefix; to use the name '%s' here, register it again under another name.\n" "$owner" "$1" >&2
  exit 1
}

pointer_repo_entry() {  # $1=name  $2=mode  $3..=current repos_list entries
  local name="$1" mode="$2"; shift 2
  local e existing_mode
  for e in "$@"; do
    if [[ "${e%%:*}" == "$name" ]]; then
      # No mode given is no `:`, never a mode equal to the name: a repo named
      # rw attached rw:rw was mounted :ro (bugs review LNCH-34).
      existing_mode="ro"; [[ "$e" == *:* ]] && existing_mode="${e##*:}"
      if [[ "$existing_mode" != "$mode" && "$existing_mode $mode" != "copy rw" ]]; then
        printf "NOTE: repo '%s' is already mounted (%s); the pointer's :%s is ignored.\n" \
          "$name" "$existing_mode" "$mode" >&2
      fi
      return 0
    fi
  done
  printf '%s:%s' "$name" "$mode"
}

usage() {
  cat <<'EOF'
Usage:
  ./sandbox.sh restricted [primary]
  ./sandbox.sh discovery  [primary]
  ./sandbox.sh open       [primary]
  ./sandbox.sh --version

Options, anywhere among the arguments (see SANDBOX_COPIES):
  --copy <n>    Work in set <n> of this project's copies as it stands, unfinished work
                and all, also where copies are off.
  --copy new    Work in a new set.
  --no-copies   Share your own folders for this launch.

Commands:
  restricted  Run the container with the firewall enabled (agent runs as non-root, NET_ADMIN/NET_RAW dropped)
  discovery   Run the container with unrestricted egress and background capture (runs as sandbox user)
  open        Run with UNRESTRICTED egress and NO capture (no firewall, no logging)

Positional [primary] — selects the working directory inside the container:
  @<repo>     A REGISTERED repo (see ./repo.sh) becomes the working dir at
              /workspace/<repo>. It is attached writable automatically; if you
              also list it in REPOS it must be :rw or :rwcopy (not :ro).
  <host-path> A host directory, bind-mounted at /workspace/<basename> (rw) and
              used as the working dir.
  (omitted)   The working dir is SANDBOX_WORKDIR (below). Where that is not set either,
              it is the /workspace umbrella itself, and the launch says so; an empty
              SANDBOX_WORKDIR= means that on purpose.

With no arguments, mode and working dir default to SANDBOX_MODE / SANDBOX_WORKDIR
(from sandbox.env / sandbox.local.env); a positional arg or inline env var wins.

Everything is mounted under the /workspace umbrella: REPOS at /workspace/<name>,
EXTRA_MOUNTS at /workspace/<basename>, the personal vault at /workspace/vault,
the specs repo at /workspace/specs, the docs repo at /workspace/docs (read-only by default).
Agent outputs (.agent-blocked/, .agent-discovery/) are written to the host
directory where sandbox.sh is launched (git- and docker-ignored).

Related scripts:
  ./build.sh  Build the image (reads sandbox.conf, regenerates allowlists)
  ./repo.sh   Manage shared repo volumes (add / sync / list / rm)

Environment variables:
  IMAGE_NAME          Image to run (default: ai-sandbox).
  AI_CONTAINER_GROUP  Group name selecting which dotfile tree to mount (default: default):
                      a lowercase name (a-z, 0-9, dashes; max 32 chars) selecting
                      ~/.ai-containers/<group>/. 'host' is refused.
  AI_CONTAINER_GROUP_INIT
                      Non-interactive override for first-time group bootstrap:
                        clean | from:host (a copy of your $HOME's) | from:<name>
  SANDBOX_UID / SANDBOX_GID / SANDBOX_USER / SANDBOX_GROUP
                      Override the container user identity (default: detected from host).
  REPOS               Space-separated list of REGISTERED repo volumes to attach under
                      /workspace/<name>, each at native in-VM speed. Append :ro (default),
                      :rw, :copy, or :rwcopy. Register repos first with ./repo.sh add.
                        :ro      Shared, read-only. Many containers mount the same single
                                 copy. GIT_OPTIONAL_LOCKS=0 is set so read-only git ops
                                 (log/blame/status) don't try to write to .git.
                        :rw      Shared base volume, mounted writable directly (no copy).
                                 Intended for a SINGLE writer at a time; two containers
                                 writing one repo concurrently can wedge git state.
                        :rwcopy  Isolated per-workspace writable working copy, seeded once
                                 by a fast local copy from the shared base (no re-clone),
                                 keyed by the launch directory. Use for concurrent writers
                                 to the same repo. Volume backend only.
                        :copy    A copy of its own for each container, as SANDBOX_COPIES gives
                                 it of the specs repository and of an @name working directory:
                                 in a Docker volume, or in a folder where the repo is bound
                                 from one. With copies off it is attached :rw.
                      Examples:
                        REPOS="cluster"                       # cluster, read-only
                        REPOS="cluster:ro lib-a:ro app:rw"    # read 2, write 1 (shared base)
                        REPOS="cluster:ro app:copy"           # with copies on: an app for each container
  REPO_BACKEND        How a repo is backed; chosen when you run ./repo.sh add and
                      stored in the registry (changing it later has no effect on
                      already-added repos — re-add to change). auto (default) | volume | bind.
                        auto   — volume on macOS; on Linux, a direct host bind mount
                                 for 'path' repos (already native-speed there), volume
                                 for 'git' repos. One REPOS line works on both platforms.
                        volume — always a Docker named volume (identical behaviour
                                 everywhere; macOS-style :rwcopy isolated working copies).
                        bind   — bind-mount the host path for 'path' repos (falls back
                                 to volume for 'git' repos, which have no local path).
                      Note: with auto/bind, :rw on a bind-mounted repo writes LIVE to
                      the host source; with volume it writes to the shared in-VM base.
  EXTRA_MOUNTS        Space-separated list of extra HOST directories to bind-mount under
                      /workspace/<basename> (virtiofs; slower, but live-visible on the host
                      and needs no registration). Append :ro or :rw (default: rw), or
                      another -v option list such as :ro,z. Any other ':' is part of the
                      path, and a path holding one takes only :ro, :rw or :copy.
                      :copy marks an entry to be copied as SANDBOX_COPIES copies the specs
                      repository; with copies off it is mounted :rw. A folder whose own name
                      ends in one of these is given with its mode behind it: /src/x:copy:rw.
                      A name appearing in both EXTRA_MOUNTS and REPOS is an error.
  VAULT_PATH          Host personal knowledge base (Obsidian vault or any markdown KB) mounted
                      at /workspace/vault (also re-exported as VAULT_PATH=/workspace/vault);
                      when it is the working directory, VAULT_PATH points there instead.
                      Its .obsidian is read-only (and a linked one refuses the launch) unless
                      it is the working directory. The whole vault is read-only on a Windows
                      drive (WSL's /mnt/<drive>) or a share that ignores case, or when its
                      .obsidian is not a folder you can list.
                      qmd=ON in sandbox.conf enables in-container search of mounted markdown corpora;
                      its index cache (~/.cache/qmd) is group-scoped, persisting across restarts.
  SPECS_PATH          Host specs/design/plans repo mounted at /workspace/specs (also re-exported
                      as SPECS_PATH=/workspace/specs). Accepts @<name> for a registered repo
                      volume (mounted at /workspace/<name> instead).
  DOCS_PATH           Host product-documentation repo mounted READ-ONLY at /workspace/docs (also
                      re-exported as DOCS_PATH=/workspace/docs). Accepts @<name> (→ /workspace/<name>)
                      and a :ro/:rw suffix (default :ro). If that same directory is ALREADY
                      mounted — as the working dir, or as a repo in REPOS — DOCS_PATH re-points
                      at that mount instead of mounting it again, and inherits its mode. So a
                      DOCS_PATH exported once on the host does not collide with the project that
                      happens to BE the docs repo. To edit docs otherwise, use :rw.
  ARCHITECTURE_REPO_PATH
                      Host architecture repo (standards, radar, ADRs) mounted READ-ONLY at
                      /workspace/architecture (also re-exported as
                      ARCHITECTURE_REPO_PATH=/workspace/architecture). Same grammar and
                      re-point rules as DOCS_PATH: @<name> (→ /workspace/<name>), a :ro/:rw
                      suffix (default :ro), and the existing mount when that directory is
                      already the working dir or a repo in REPOS.
  SANDBOX_COPIES      Whether each container works in copies of its own, so that several can
                      run at once without sharing a checkout:
                        off    no copies (default)
                        specs  a copy of the specs repository (SPECS_PATH)
                        on     and one of the working directory
                      Anything else refuses the launch.
  SANDBOX_COPIES_DIR  The folder the copies are made in (default: ~/ai-containers-copies).
                      From sandbox.local.env or your shell, never sandbox.env.
  SANDBOX_COPIES_IGNORED
                      off leaves the files git ignores (.env, node_modules) out of the copies
                      (default: on).
  SANDBOX_COPIES_WALL Whether a copy is made by a program that can write to it alone and has no
                      network: on (default) goes on without that where this machine can never
                      do it, and says so; must refuses such a launch; off does without it.
                      From sandbox.local.env or your shell, never sandbox.env.
  SANDBOX_COPIES_MINUTES
                      How long making one copy may take, 1 to 1440 (default: 60).
                      From sandbox.local.env or your shell, never sandbox.env.
  SANDBOX_MOUNT_TIME_CHECK
                      off, and a container that cannot check its mounts by their numbers
                      (Docker Desktop on a Mac) does not check them by the time of their
                      last change either (default: on).
                      From sandbox.local.env or your shell, never sandbox.env.
  SANDBOX_GIT_LOCK    On a Mac git's settings (.git/config and the like) are locked in your own
                      folders while a container has them, so that no agent can change them by
                      another spelling of their names. Your own git config fails there as well
                      until the container ends. off leaves them unlocked (default: on).
                      From sandbox.local.env or your shell, never sandbox.env.
  SANDBOX_ENV_FILE    Path to a KEY=VALUE env-file injected into the container, instead of
                      <script_dir>/container.env, which can be in git, and of
                      <script_dir>/container.local.env, this machine's own, which wins and
                      is never in git. For in-container app env (DB_HOST, REDIS_URL, ...).
  SELF_HEALING_ENABLED  Set to 0 to disable self-healing allowlist (default: 1).
  GITHUB_PERSONAL_ACCESS_TOKEN
                        Forwarded into the container as-is for tools that expect this
                        exact variable name (github MCP servers, Claude Code github plugin).
  COPILOT_GITHUB_TOKEN  Forwarded for Copilot CLI auth. When unset, auto-extracted from
                        the group's gh hosts.yml so concurrent containers don't revoke
                        each other's Copilot sessions.
  GITLAB_TOKEN          Forwarded for glab, only when gitlab-cli is on in sandbox.conf.
  GITLAB_HOST           The GitLab that token is for (gitlab.com when unset).
                        Forwarded on the same condition.
  HEROKU_API_KEY        Forwarded for Heroku's CLI, only when heroku-cli is on in sandbox.conf.
  SKILL_CHAR_BUDGET     Characters Copilot CLI may spend listing skills to the model;
                        a skill past the budget is listed by name only, without its
                        description (default: 25000; Copilot's own default is 15000).
  SLASH_COMMAND_TOOL_CHAR_BUDGET
                        Characters Claude Code may spend listing skills to the model;
                        over it, skill descriptions are cut or left out (default:
                        80000; Claude Code's own is 30000 at a 1M context window,
                        6000 at 200K).
                        Overrides skillListingBudgetFraction in your Claude Code
                        settings, so to change the budget in a container, set this.
  PREVIEW_PORTS       Space-separated list of ports (or host:container pairs) to publish.
  CONTAINER_CPUS      CPU limit (default: 1.0).
  CONTAINER_MEMORY    Hard memory limit (default: 4g).
  CONTAINER_MEMORY_RESERVATION
                      Soft memory limit (default: 2g). Must be <= CONTAINER_MEMORY.
  CONTAINER_MEMORY_SWAP
                      Total memory + swap (default: 4g). Set equal to CONTAINER_MEMORY to
                      disable swap, or -1 for unlimited. Must be >= CONTAINER_MEMORY.
  CONTAINER_NOFILE    Open-file-descriptor limit, soft[:hard] (default: 1048576:1048576).
EOF
}

# ── Memory reconciliation ────────────────────────────────────────────────────────

# Parse a docker-style memory string (e.g. 512m, 2g, 1073741824, or -1) into bytes.
mem_to_bytes() {
  local v="${1,,}"
  if [[ "$v" == "-1" ]]; then printf '%s' "-1"; return 0; fi
  if [[ "$v" =~ ^([0-9]+)([bkmg]?)$ ]]; then
    local num="${BASH_REMATCH[1]}" unit="${BASH_REMATCH[2]}"
    case "$unit" in
      b|"") printf '%s' "$num" ;;
      k)    printf '%s' "$(( num * 1024 ))" ;;
      m)    printf '%s' "$(( num * 1024 * 1024 ))" ;;
      g)    printf '%s' "$(( num * 1024 * 1024 * 1024 ))" ;;
    esac
    return 0
  fi
  return 1
}

# Validate and reconcile CONTAINER_MEMORY / _RESERVATION / _SWAP before docker run.
validate_memory_limits() {
  mem_limit="${CONTAINER_MEMORY:-4g}"
  mem_reservation="${CONTAINER_MEMORY_RESERVATION:-2g}"
  mem_swap="${CONTAINER_MEMORY_SWAP:-4g}"

  local lim_b res_b swap_b
  if ! lim_b="$(mem_to_bytes "$mem_limit")"; then
    printf 'WARNING: CONTAINER_MEMORY="%s" is not a recognised memory value; skipping memory validation.\n' "$(_term "$mem_limit")" >&2
    return
  fi
  if ! res_b="$(mem_to_bytes "$mem_reservation")"; then
    printf 'WARNING: CONTAINER_MEMORY_RESERVATION="%s" is not a recognised memory value; skipping memory validation.\n' "$(_term "$mem_reservation")" >&2
    return
  fi
  if ! swap_b="$(mem_to_bytes "$mem_swap")"; then
    printf 'WARNING: CONTAINER_MEMORY_SWAP="%s" is not a recognised memory value; skipping memory validation.\n' "$(_term "$mem_swap")" >&2
    return
  fi

  if (( res_b > lim_b )); then
    printf 'WARNING: CONTAINER_MEMORY_RESERVATION (%s) exceeds CONTAINER_MEMORY (%s).\n' "$mem_reservation" "$mem_limit" >&2
    printf '         Lowering memory reservation to %s (the hard limit).\n' "$mem_limit" >&2
    mem_reservation="$mem_limit"
  fi

  if [[ "$swap_b" != "-1" ]] && (( swap_b < lim_b )); then
    printf 'WARNING: CONTAINER_MEMORY_SWAP (%s) is less than CONTAINER_MEMORY (%s); docker would reject this.\n' "$mem_swap" "$mem_limit" >&2
    printf '         Raising memory-swap to %s (disables swap; container is hard-capped at the memory limit).\n' "$mem_limit" >&2
    mem_swap="$mem_limit"
  fi
}

# ── Mount helpers ────────────────────────────────────────────────────────────────

# A group's own directories are meant to keep the agent away from your real
# config; one that is a link out of the group (left by an older copy, or made by
# hand) mounts what it points at instead. Named on every launch, not refused:
# a link made on purpose — a group sharing your real ~/.ssh — is yours to keep.
# run_container sets _group_guard_root.
_group_guard_root=""
_warn_group_link_out() {
  local original_src="$1" src="$2" groot
  [[ -n "$_group_guard_root" && "$original_src" == "$_group_guard_root"/* ]] || return 0
  groot="$(resolve_path "$_group_guard_root")"
  [[ "$src" == "$groot" || "$src" == "$groot"/* ]] && return 0
  printf 'WARNING: %s is a link out of the group, to %s;\n' "$original_src" "$src" >&2
  printf '         the container gets that directory, writable, not a copy of it. To keep a copy:\n' >&2
  printf '           rm %s && cp -a %s %s\n' "$(_q "$original_src")" "$(_q "$src/.")" "$(_q "$original_src/")" >&2
}

add_mount_if_exists() {
  local original_src="$2" dst="$3" opts="${4:-rw}"
  local src
  src="$(resolve_path "$original_src")"
  _warn_group_link_out "$original_src" "$src"
  if [[ -d "$src" ]]; then
    _bind_add "$1" "$src" "$dst" "$opts" "the group directory"
  else
    printf 'WARNING: skipping mount — directory not found: %s\n' "$original_src" >&2
  fi
}

add_file_mount_if_exists() {
  local original_src="$2" dst="$3" opts="${4:-rw}"
  local src
  src="$(resolve_path "$original_src")"
  [[ -f "$src" ]] && _warn_group_link_out "$original_src" "$src"
  if [[ -f "$src" ]]; then
    _bind_add "$1" "$src" "$dst" "$opts" "the group file"
  fi
}

# _group_scratch_mount <physical-src> <dst>: whether a writable bind is the
# group folder the container keeps across restarts on the host — the group's
# .local/state, by its physical path under the group directory (_git_skip_root)
# — mounted outside /workspace. (~/.cache and /var/tmp, the other two, are the
# group's Docker volumes, no host folder to walk.) launcher_ro_overlay does not
# walk it for launchers or for directories you cannot list. One mounted into
# /workspace (through EXTRA_MOUNTS, say) is the agent's like any mount and is
# walked (G92), and so is a group folder that is a link out of the group: its
# source is the directory the link leads to, which this does not match. Fails
# while the group directory is unknown.
_group_scratch_mount() {
  [[ -n "${_git_skip_root:-}" ]] || return 1
  [[ "$2" != /workspace && "$2" != /workspace/* ]] || return 1
  [[ "$1" == "$_git_skip_root/.local/state" ]]
}

# Launcher directories must not be writable from inside the container.
# A project's .ai-containers/ holds what the HOST runs or reads at the next
# launch — sandbox.sh, build.sh, the Dockerfile and entrypoint it builds,
# sandbox.env (SANDBOX_MODE, EXTRA_MOUNTS), sandbox.conf, container.env — and the
# documented launch mounts the whole project read-write (SANDBOX_WORKDIR=..).
# Left writable, the agent could rewrite any of them, and .ai-containers/ is
# gitignored, so `git status` would never show it. Docker mounts a nested bind
# on top of its parent (it orders mounts by destination depth), so each launcher
# is mounted again, read-only, inside every writable host bind that exposes it,
# and the rest of the mount stays writable.
#
# Which directories: this launcher's own, wherever it lives, and every other
# launcher a writable mount exposes (launcher_dirs_in) — a project attached as a
# :rw repo, a parent directory in EXTRA_MOUNTS, or an ai-containers checkout
# sitting in one. A launcher is matched by CONTENT (a directory holding both
# sandbox.sh and sandbox-common.sh), not by the name .ai-containers: the engine
# checkout itself is named ai-containers and is just as dangerous writable. A
# directory you cannot list, but the agent could still reach into (it owns it,
# so it can chmod it back; or its mode lets the agent search it), cannot be
# looked inside, so it is treated as if it held one; a writable mount ROOT you
# cannot list can be neither looked inside nor overlaid, so it refuses the
# launch.
#
# The directories BETWEEN the mount root and a launcher are pinned too, each
# bind-mounted onto itself read-write: an ordinary directory above a mount point
# can be renamed, and with it the read-only overlay moves out of the way of the
# path the host reads. A mount point cannot be renamed (EBUSY), and a self-bind
# changes nothing else about the directory. With the documented layout there is
# nothing between: the project is the mount root and .ai-containers its child.
# A SYMLINK on the path the host takes cannot be pinned that way, so one inside
# a writable mount is warned about instead. So is a symlink INSIDE a launcher
# (this one included, mounted or not) whose way out leads into a writable mount
# — to a file there, or through a link there the agent could repoint: the link
# is read-only with the launcher, but what the host reads is at the other end.
# A warning, not an overlay: turning link targets into mounts made mounts of
# the wrong paths, file binds that break `git checkout` in a checkout whose
# CLAUDE.md links to AGENTS.md, and scans with no bound. A link that stays
# inside its own launcher is not reported.
#
# launcher_ro_overlay <ro-flags-out> <verify-pairs-out> <this launcher's dir, as reached> <docker flag>...
# Reads the binds among the flags, `-v <src>:<dst>[:<opts>]` or a `--mount` record
# (_bind_read). Only a writable bind
# of a directory can expose a launcher: a named volume's source is a name and
# holds a copy, a file mount holds no directory, and a :ro bind is read-only
# already. Sources are canonicalised physically (`pwd -P`) and compared by path
# component, so /x/pro does not contain /x/proj. A mount that IS a launcher —
# one rooted at the engine itself (a checkout whose root holds the engine, as
# the working dir, or an engine directory nested in a checkout, such as
# mgd-ai-containers' base/, mounted on its own), or one rooted at a project's
# .ai-containers — cannot be made read-only without making that work impossible,
# so it is named with a NOTE instead. An engine reached INSIDE a larger writable
# mount is a launcher like any other and is overlaid. Launchers are handled
# shallowest-first: once a directory is overlaid read-only, everything inside
# it already is, so a launcher nested in another is skipped rather than pinned —
# a :rw pin there would punch a writable hole in the read-only parent.
#
# Robustness is part of the guarantee, because sandbox.sh runs under
# `set -euo pipefail` and an agent can name directories: everything here stays
# in arrays in this shell — no pipeline whose failure could end the loop early
# and leave later mounts unprotected, no newline- or tab-separated text a name
# could split — and every path is handed to docker in a form that carries it
# intact (_bind_mount_arg), or, where none can, not mounted, with a WARNING.
launcher_ro_overlay() {
  # shellcheck disable=SC2178  # nameref: shellcheck does not model `local -n`
  local -n _ro=$1 _vrfy=$2
  _rd_prep; _git_usable || true; _win_mounts
  local reached="$3" self src rest dst opts l at pin path part r skip i k depth max=0 d p pp kind ok mf mv
  local _br_src _br_dst _br_opts
  local x f e q w c inner how fin own
  local -a hsrc=() hdst=()
  local -A hvdone=()
  local uid="${SANDBOX_UID:-$(id -u)}" gid="${SANDBOX_GID:-$(id -g)}" you gident arep awt
  local -a acf=()
  local -a found unreadable cand bsrc=() bdst=() cl=() cat=() csrc=() cdst=() cdep=() ckind=() ro_dsts=() psrc pdst
  local -a _xm_t=() _xm_by=() _xm_j=() _xm_k=() ro_srcs=() _gdi_nowt=() rosrc=()
  local rs
  # The git directories whose index a mount's scan read against a worktree, and
  # those a scan found none for: "no worktree is known" is said once every mount
  # is scanned (bugs review GIT-54).
  local -A _gdi_wt_read=() _gdi_nowt_gone=()
  local -A gpv=() gfprot=()
  local -a scan links walk gdirs gfiles glinks gunr gro ug usrc udst udep ukind
  local g base what gmax gn gitmax cfg cdir gown gmade ocfg ocd k2 nocd wcd first ik ip ib rep al rk rh hk
  local -a hgro=() hgpre=() wkc=() hgv=() ek=() lnkd=()
  # The include walk's read of a config (_git_walk_keys), kept from the binding
  # pass, which takes core.hooksPath from it: one read a file (G120).
  local -A wkc_at=() wkc_n=() wkc_cut=() rodone=()
  # Set once every mount is scanned: from there on ro_dsts holds every overlay
  # above the git directory being checked (_cd_under_ro()).
  local _cd_ro_known=""
  local -a inc pgd=() pga=() pgc=() pgo=() pgx=()
  local -A seen=() tried=() scanned=() pinned=()
  # Included git config files read: each once per protected config, keyed by
  # device:inode however it is spelled (review of b3d2362: `./config` and
  # `.//config` made the walk exponential) — per config, not per launch, so one
  # repository's walk never marks a file read for another's (security review of
  # c0d48d9). At most 20 per config and 1000 per launch; past either, that
  # config is named in a WARNING rather than skipped in silence.
  local nl no=0 lmax ireads=0 ients=0 ipk=0 ipb=0
  local -A hkdone=()
  local -a unchecked=()
  # The agent's identity decides what it can reach; find needs it numeric (and
  # within a 32-bit id — GNU find rejects 4294967295 and up), and a find that
  # errors out finds nothing — so refuse rather than search blind.
  if [[ ! "$uid" =~ ^[0-9]{1,10}$ || ! "$gid" =~ ^[0-9]{1,10}$ ]] \
     || (( 10#$uid > 4294967294 || 10#$gid > 4294967294 )); then
    printf 'ERROR: SANDBOX_UID/SANDBOX_GID must be numeric ids from 0 to 4294967294 (got %q / %q).\n' "$uid" "$gid" >&2
    exit 1
  fi
  # Not root, either: capsh switching 0 to 0 clears no capabilities, so the
  # agent would keep DAC_OVERRIDE and own the allowlist the root refresh loop
  # reloads (bugs review ENV-4). A root host user lands here by default.
  if (( 10#$uid == 0 || 10#$gid == 0 )); then
    printf 'ERROR: the agent must not run as root (SANDBOX_UID=%s, SANDBOX_GID=%s).\n' "$(_term "$uid")" "$(_term "$gid")" >&2
    printf '       Launching as root (sudo, a root WSL distro)? Set a non-root identity,\n' >&2
    printf '       e.g. SANDBOX_UID=1000 SANDBOX_GID=1000, for repo.sh as well.\n' >&2
    exit 1
  fi
  you="$(id -u)"
  shift 3
  _cd_phys self "$reached" || self="$reached"
  while (( $# )); do
    # `-v`, or `--mount` for a name holding ':' (_bind_add; LNCH-22).
    if [[ ( "$1" != -v && "$1" != --mount ) || $# -lt 2 ]]; then shift; continue; fi
    _bind_read "$1" "$2"; shift 2
    src="$_br_src"; dst="$_br_dst"; opts="$_br_opts"
    # Every host bind, as run_container made it, read-only ones too: the mounted
    # host paths among them join the verify manifest (LNCH-27).
    if [[ "$src" == /* ]]; then hsrc+=("$src"); hdst+=("$dst"); fi
    if [[ ",$opts," == *,ro,* ]]; then
      # Kept to be scanned where it lies inside a writable mount (GIT-56).
      if [[ "$src" == /* && -d "$src" ]]; then
        if _cd_phys rs "$src"; then rosrc+=("$rs")
        else
          # One you cannot enter is kept too, placed by its name in its
          # directory: dropped here, it was passed over in silence, and the
          # agent, which owns a directory it can write, can make one so (bugs
          # review GIT-93; T78). One that is a link, or whose directory cannot
          # be entered either, cannot be placed, and is refused wherever it lies.
          rest="${src%"${src##*[!/]}"}"
          if [[ ! -L "$rest" ]] && _cd_phys rs "${rest%/*}/"; then rosrc+=("${rs%/}/${rest##*/}")
          else
            printf 'ERROR: %s, mounted read-only, cannot be entered by you, and the launch\n' "$(_term "$src")" >&2
            printf '       cannot tell where it lies (it is a link, or its directory cannot be entered),\n' >&2
            printf '       so it cannot tell whether a writable mount holds it; refusing the launch.\n' >&2
            printf '       Make it listable for you (chmod u+rx), or leave it out.\n' >&2
            exit 1
          fi
        fi
      # Every one was there when run_container made its bind: one that is not
      # now was changed meanwhile, and docker, which runs as root, would mount
      # what this pass cannot see.
      elif [[ "$src" == /* && ! -e "$src" ]]; then
        printf 'ERROR: %s, mounted read-only, was there when the launch looked and cannot be\n' "$(_term "$src")" >&2
        printf '       seen now: something is changing it; refusing the launch.\n' >&2
        exit 1
      fi
      continue
    fi
    if [[ "$src" != /* || ! -d "$src" ]]; then continue; fi
    # A mount root this launch cannot list cannot be searched for launchers,
    # and cannot be overlaid either (it IS the mount). -r/-x ask the kernel, so
    # ACLs and supplementary groups count.
    if [[ ! -r "$src" || ! -x "$src" ]]; then
      printf 'ERROR: %s cannot be listed by you, so the launcher cannot check it for\n' "$(_term "$src")" >&2
      printf '       launchers before mounting it writable at %s.\n' "$(_term "$dst")" >&2
      printf '       Make it listable (chmod u+rx, if it is yours), or mount it :ro.\n' >&2
      exit 1
    fi
    # Spelled as on disk, as every path compared with it is (GIT-38).
    _cd_phys src "$src" || continue
    bsrc+=("$src"); bdst+=("$dst")
  done

  # The folder for temporary files, whole, to write to: the launcher and the other scripts
  # keep files there that they use again on the host, and so does any other program, so the
  # agent would have a say in what runs here. /tmp as well where TMPDIR names another one,
  # which not every shell does; a Mac's programs have a folder of their own then (T100).
  local -a tmp_dirs=("${TMPDIR:-/tmp}")
  [[ "$OSTYPE" == darwin* ]] || tmp_dirs+=(/tmp)
  for p in "${tmp_dirs[@]}"; do
    _cd_phys pp "$p" || continue
    for i in ${bsrc[@]+"${!bsrc[@]}"}; do
      [[ "$pp" == "${bsrc[i]}" || "$pp" == "${bsrc[i]%/}"/* ]] || continue
      printf 'ERROR: %s is mounted writable at %s %s, and it holds %s, the folder for temporary files.\n' \
        "$(_term "${bsrc[i]}")" "$(_term "${bdst[i]}")" "$(_bind_who "${bdst[i]}")" "$(_term "$pp")" >&2
      printf '       The launcher, and other programs on this computer, keep files there that they use again,\n' >&2
      printf '       so the agent could have something run here. Refusing the launch.\n' >&2
      if [[ "$(_bind_who "${bdst[i]}")" == "by EXTRA_MOUNTS" ]]; then
        printf '       Name the folder in it that the container needs, or end its EXTRA_MOUNTS entry in :ro.\n' >&2
      else printf '       Name the folder in it that the container needs.\n' >&2; fi
      exit 1
    done
  done

  # A symlink on the path this launcher was reached through, inside a writable
  # mount: the agent can replace it, and the host's next `cd` through it lands
  # wherever the replacement points.
  p=""; rest="${reached#/}"
  while [[ -n "$rest" ]]; do
    part="${rest%%/*}"
    if [[ "$rest" == */* ]]; then rest="${rest#*/}"; else rest=""; fi
    if [[ -z "$part" ]]; then continue; fi
    p="$p/$part"
    if [[ ! -L "$p" ]]; then continue; fi
    _cd_phys pp "${p%/*}/" || continue
    for i in ${bsrc[@]+"${!bsrc[@]}"}; do
      if [[ "$pp" == "${bsrc[i]}" || "$pp" == "${bsrc[i]}"/* ]]; then
        printf 'WARNING: %s is a symlink inside a writable mount (%s); the agent can\n' "$(_term "$p")" "$(_term "${bdst[i]}")" >&2
        printf '         replace it, and a later launch through it would run what replaced it.\n' >&2
        printf '         Launch through the real path instead: %s\n' "$(_term "$self")" >&2
        break
      fi
    done
  done

  # A host path the launch mounts, reached through a step the agent can change
  # from inside: a link in a writable mount, or a directory there that the way
  # steps out of with `..`. It is resolved afresh at every launch, so the agent
  # repoints the link in one session and the next mounts what it then leads to,
  # your ~/.ssh as the vault say; pointed at nothing, a pointer was taken for
  # one that is not there (LNCH-26; T85). Judged here, before any overlay is
  # decided, so that none counts: a launcher's read-only overlay is the agent's
  # to arrange around a link whose target it chose the session before (ro_dsts
  # and pinned are empty; a mount's own root still counts as a mount point).
  for (( i = 0; i + 3 < ${#_host_ways[@]}; i += 4 )); do
    _host_way_judge "$i"; fin="$_host_way_end"
    # Each bind of what this way was resolved to joins the verify manifest, by
    # where the way ends: docker resolves the source again, and a concurrent
    # container can swap it for a link in between (LNCH-27; T90). Marked, so that
    # Colima's flow, which takes its ids in the VM, stays as it was.
    if [[ -n "$fin" && -d "${_host_ways[i+3]}" ]]; then
      _spell_rec fin
      for k in ${hsrc[@]+"${!hsrc[@]}"}; do
        e="$fin|${hdst[k]}"
        [[ "${hsrc[k]}" == "${_host_ways[i+3]}" && -z "${hvdone[$e]:-}" ]] || continue
        hvdone[$e]=1; _vrfy+=("$fin" "${hdst[k]}"); _host_verified[$e]=1
      done
    fi
  done

  # The vault's .obsidian (bugs review LNCH-36), now that the ways to what the
  # launch mounts are judged: Obsidian runs the plugins there, unsandboxed, with
  # your rights. Overlaid read-only below, like a launcher, in every writable
  # mount that exposes the vault (obs_l). One run_container found it cannot keep
  # (no directory, one you cannot list) made the vault's own mount read-only; a
  # writable mount that still exposes the vault refuses the launch. (A linked
  # one refused it in run_container.) Made, as you, where there is none, so the agent
  # cannot plant one — only where a writable mount exposes the vault and its
  # filesystem can keep it, so never on a read-only vault on a Windows drive.
  local obs_l="" ov="" ow="" ofs=""
  if [[ -n "$_obs_vault" ]] && _cd_phys ov "$_obs_vault"; then
    for i in ${bsrc[@]+"${!bsrc[@]}"}; do
      if [[ "$ov" == "${bsrc[i]}" || "$ov" == "${bsrc[i]}"/* ]]; then ow="$i"; break; fi
    done
    if [[ -n "$_obs_bad" && -n "$ow" ]]; then
      case "$_obs_bad" in
        notdir) x="is not a directory" ;;
        *)      x="cannot be listed by you" ;;
      esac
      printf 'ERROR: the vault'"'"'s .obsidian (%s) %s, and %s,\n' "$(_term "$ov/.obsidian")" "$x" "$(_term "${bsrc[ow]}")" >&2
      printf '       mounted writable at %s %s, reaches it: the agent could change what\n' "$(_term "${bdst[ow]}")" "$(_bind_who "${bdst[ow]}")" >&2
      printf '       Obsidian runs on the host (bugs review LNCH-36). Refusing the launch.\n' >&2
      printf '       Make .obsidian a directory you can list, or leave the vault out of that mount.\n' >&2
      exit 1
    fi
    if [[ -z "$_obs_bad" && -n "$ow" ]]; then
      if _win_fs "$ov"; then ofs=Linux; elif _ci_dir_aliases "$ov"; then ofs=case-sensitive; fi
      # None, where no bind could keep one read-only (GIT-41): the agent could
      # make one, so the writable mount that reaches the vault is refused, as
      # one holding a .obsidian is by GIT-41's check below.
      if [[ ! -e "$ov/.obsidian" && ! -L "$ov/.obsidian" && -n "$ofs" ]]; then
        printf 'ERROR: the vault %s has no .obsidian, and %s, mounted writable at %s %s,\n' "$(_term "$ov")" "$(_term "${bsrc[ow]}")" "$(_term "${bdst[ow]}")" "$(_bind_who "${bdst[ow]}")" >&2
        printf '       reaches it where no mount can keep one read-only (bugs review GIT-41): the agent\n' >&2
        printf '       could make one, with plugins Obsidian would run on the host (bugs review LNCH-36).\n' >&2
        printf '       Refusing the launch.\n' >&2
        _bind_way_out "${bdst[ow]}" "$ofs"
        exit 1
      fi
      if [[ ! -e "$ov/.obsidian" && ! -L "$ov/.obsidian" ]]; then
        if ! ( _hold "$ov" && mkdir ./.obsidian ) 2>/dev/null; then
          ( _hold "$ov" ) || _changed_since "$ov"
          printf 'ERROR: the vault %s has no .obsidian, and one could not be made there, so the agent,\n' "$(_term "$ov")" >&2
          printf '       which can write the vault, could make one, with plugins Obsidian would run on the\n' >&2
          printf '       host (bugs review LNCH-36). Refusing the launch. Make it (mkdir %s).\n' "$(_q "$ov/.obsidian")" >&2
          exit 1
        fi
      fi
      # What run_container saw is checked again: a concurrent container with
      # the vault writable could have made it a link since (final review of
      # 414e1fd), and the vault's mode was decided by what was there then.
      if ! [[ -d "$ov/.obsidian" && ! -L "$ov/.obsidian" ]] || ! _cd_phys obs_l "$ov/.obsidian"; then
        printf 'ERROR: the vault'"'"'s .obsidian (%s) is no longer a directory you can enter (a link,\n' "$(_term "$ov/.obsidian")" >&2
        printf '       say): it changed while the launch looked at it, and Obsidian runs what is there on\n' >&2
        printf '       the host (bugs review LNCH-36). Refusing the launch.\n' >&2
        exit 1
      fi
    fi
  fi

  # The agent's output directories, by source (LNCH-9).
  local -a outsrc=()
  local inout ox
  for i in ${bsrc[@]+"${!bsrc[@]}"}; do
    # By name too: run_container refuses an output directory that is a link, so
    # its source is the directory itself (automated security review of 8da6755).
    case "${bdst[i]}" in /workspace/.agent-blocked|/workspace/.agent-discovery)
      [[ "${bsrc[i]##*/}" == "${bdst[i]##*/}" ]] && outsrc+=("${bsrc[i]}") ;; esac
  done
  # Every launcher each mount exposes — and every directory there it cannot
  # see into — with where it lands in the container.
  for i in ${bsrc[@]+"${!bsrc[@]}"}; do
    src="${bsrc[i]}"; dst="${bdst[i]}"
    found=(); unreadable=()
    if [[ "$self" == "$src" || "$self" == "$src"/* ]]; then found+=("$self"); fi
    # The group's ~/.local/state is not walked. The git scan below rests on
    # the same premise: the host never runs git or a launcher from inside a
    # group folder. Walked, it cost every launch a pass over its trees (and
    # ~/.cache, a host folder then too, over pip's and uv's), locked read-only
    # any copy of ai-containers an agent cloned there, and refused the launch
    # past SANDBOX_LAUNCHER_MAX such copies or for a folder there the agent made
    # unlistable. The launcher that is running is still overlaid in it, since
    # finding it costs no walk (security review of the skip); a launcher another
    # mount's walk finds in it is still overlaid in its view, by the loop after
    # this one; and the hard-link check (_fs_linked_in) still lists it, since a
    # second name of a file git reads can lie there.
    if ! _group_scratch_mount "$src" "$dst"; then
      launcher_dirs_in found unreadable "$src" "$uid" "$gid" "$you"
      for l in ${unreadable[@]+"${unreadable[@]}"}; do _git_closed_seen[$l]=1; done
    fi
    # The launcher folder of a copy, empty where the project does not have it in git: a
    # runme.sh the agent put there would show in no git status, in a folder you open on
    # the host. Behind the launchers found, so that one with a launcher in it counts as that.
    # The container gets another folder in its place, to write in (_copied_twins), and that one
    # is nowhere among the mounts looked through here.
    for l in ${_copied_launchers[@]+"${_copied_launchers[@]}"}; do
      if [[ "$l" == "$src"/* ]]; then unreadable+=("$l"); fi
    done
    cand=(${found[@]+"${found[@]}"} ${unreadable[@]+"${unreadable[@]}"})
    # The vault's .obsidian, wherever this mount exposes it (LNCH-36): overlaid
    # as a launcher is, its kind telling it apart.
    if [[ -n "$obs_l" && ( "$obs_l" == "$src" || "$obs_l" == "$src"/* ) ]]; then cand+=("$obs_l"); fi
    for k in ${cand[@]+"${!cand[@]}"}; do
      l="${cand[k]}"
      kind=launcher
      if (( k >= ${#found[@]} )); then kind=unreadable; fi
      if [[ -n "$obs_l" && "$l" == "$obs_l" ]]; then kind=obsidian; fi
      if (( k >= ${#found[@]} )); then
        for x in ${_copied_launchers[@]+"${_copied_launchers[@]}"}; do if [[ "$l" == "$x" ]]; then kind=copy; fi; done
      fi
      if [[ "$l" == "$src" ]]; then at="$dst"
      elif [[ "$l" == "$src"/* ]]; then at="$dst/${l#"$src"/}"
      else continue; fi
      d="${at//[!\/]/}"
      cl+=("$l"); cat+=("$at"); csrc+=("$src"); cdst+=("$dst"); cdep+=("${#d}"); ckind+=("$kind")
      if (( ${#d} > max )); then max=${#d}; fi
    done
  done
  # And in every other writable mount that exposes it, where it lands there: an
  # outer mount's scan does not reach what lies past six levels or under a
  # pruned node_modules, and a launcher only the inner mount's scan found stayed
  # writable in the outer mount's view (GIT-51; T74). Another mount of the very
  # source it was found in counts too: the group's ~/.local/state is not
  # walked (_group_scratch_mount), and it also mounted into /workspace, where it
  # is walked, left the launcher found there writable through the group's own
  # mount (T93).
  local -A chave=()
  local nc=${#cl[@]}
  for (( k = 0; k < nc; k++ )); do chave[${cat[k]}]=1; done
  for (( k = 0; k < nc; k++ )); do
    for i in ${bsrc[@]+"${!bsrc[@]}"}; do
      src="${bsrc[i]}"; dst="${bdst[i]}"
      [[ "$src" != "${csrc[k]}" || "$dst" != "${cdst[k]}" ]] || continue
      if [[ "${cl[k]}" == "$src" ]]; then at="$dst"
      elif [[ "${cl[k]}" == "$src"/* ]]; then at="$dst/${cl[k]#"$src"/}"
      else continue; fi
      [[ -z "${chave[$at]:-}" ]] || continue
      chave[$at]=1
      d="${at//[!\/]/}"
      cl+=("${cl[k]}"); cat+=("$at"); csrc+=("$src"); cdst+=("$dst"); cdep+=("${#d}"); ckind+=("${ckind[k]}")
      if (( ${#d} > max )); then max=${#d}; fi
    done
  done

  # A read-only mount inside a writable one, past what that mount's scan reaches
  # (under its pruned node_modules, say), is writable through it: scanned for
  # launchers too, and what it finds overlaid in the writable mounts' views only.
  # Never in its own: it is read-only whole, and the :rw pins above a launcher
  # would make writable there what was mounted read-only (bugs review LNCH-24;
  # T75; GIT-56 is its twin for git directories).
  local rl rin
  for rl in ${rosrc[@]+"${rosrc[@]}"}; do
    rin=""
    for i in ${bsrc[@]+"${!bsrc[@]}"}; do if [[ "$rl" == "${bsrc[i]}"/* ]]; then rin=1; fi; done
    [[ -n "$rin" ]] || continue
    found=(); unreadable=()
    if [[ -r "$rl" && -x "$rl" ]]; then
      launcher_dirs_in found unreadable "$rl" "$uid" "$gid" "$you"
    # Its own root, which you cannot list, is what a scan would report inside
    # it: an unlistable directory the agent could reach into, by
    # launcher_dirs_in's rule (GIT-93; T78). What it holds, a git directory
    # too, is then read-only whole in the writable mounts' views.
    elif _agent_reaches "$rl" "$uid" "$gid" "$you"; then
      unreadable=("$rl")
    fi
    cand=(${found[@]+"${found[@]}"} ${unreadable[@]+"${unreadable[@]}"})
    for k in ${cand[@]+"${!cand[@]}"}; do
      l="${cand[k]}"
      kind=launcher
      if (( k >= ${#found[@]} )); then kind=unreadable; fi
      for i in ${bsrc[@]+"${!bsrc[@]}"}; do
        src="${bsrc[i]}"; dst="${bdst[i]}"
        [[ "$l" == "$src"/* ]] || continue
        at="$dst/${l#"$src"/}"
        [[ -z "${chave[$at]:-}" ]] || continue
        chave[$at]=1
        d="${at//[!\/]/}"
        cl+=("$l"); cat+=("$at"); csrc+=("$src"); cdst+=("$dst"); cdep+=("${#d}"); ckind+=("$kind")
        if (( ${#d} > max )); then max=${#d}; fi
      done
    done
  done

  # Two empty files make a launcher, and the agent can make unlistable
  # directories, so how many there are is the agent's to decide; each costs bind
  # mounts on every start and a pass of the loops below. Past
  # SANDBOX_LAUNCHER_MAX, refuse — as SANDBOX_GIT_MAX does — naming where, since
  # the agent could have planted them (tests/test-launcher-dir-ro.sh T46).
  lmax="${SANDBOX_LAUNCHER_MAX:-50}"
  _limit_ok SANDBOX_LAUNCHER_MAX "$lmax"
  # Counted as overlays, not as finds: each place once, however many scans find
  # it, and none nested in another candidate that IS overlaid — its
  # overlay covers it (review of 643d9bd). A mount root that holds a launcher is
  # not overlaid (it stays writable, with a NOTE), so it covers nothing: the
  # agent can write those two files there (security review of c0d48d9).
  # Ancestors are walked per candidate, so this stays linear in the number found.
  # Keyed by where each lands in the container, so a directory two mounts expose
  # counts per mount, and an ancestor covers it only within the same mount.
  # Only an overlay that can be MADE covers what is nested in it, decided by the
  # test the overlay loop uses: discounting what an unmountable one held let 3,000
  # launchers under one pass a cap of 5 (review of the batch 1 hotfix, LNCH-4; a
  # pin on the way counts too, security review of 019392c). Asked only of a
  # candidate that is some other one's ancestor, once each, and the count stops
  # past the cap: asked of every candidate up front it made 2,000 planted
  # launchers take 52 s to refuse (review of batch 9, finding 1).
  local -A lcand=() lcounted=() lbuild=()
  local lc=0 la lj
  for i in ${cl[@]+"${!cl[@]}"}; do
    if [[ "${cl[i]}" != "${csrc[i]}" && -z "${lcand[${cat[i]}]:-}" ]]; then lcand[${cat[i]}]="$i"; fi
  done
  for l in ${cat[@]+"${cat[@]}"}; do
    [[ -z "${lcounted[$l]:-}" ]] || continue
    lcounted[$l]=1
    la="${l%/*}"
    while [[ -n "$la" ]]; do
      if [[ -n "${lcand[$la]:-}" ]]; then
        if [[ -z "${lbuild[$la]:-}" ]]; then
          lj="${lcand[$la]}"; lbuild[$la]=no
          if _overlay_buildable "${cl[lj]}" "${cat[lj]}" "${csrc[lj]}" "${cdst[lj]}"; then lbuild[$la]=yes; fi
        fi
        if [[ "${lbuild[$la]}" == yes ]]; then break; fi
      fi
      la="${la%/*}"
    done
    if [[ -z "$la" ]]; then
      lc=$((lc + 1))
      if (( lc > lmax )); then break; fi
    fi
  done
  if (( lc > lmax )); then
    printf 'ERROR: the writable mounts hold more than %d launchers and unlistable directories\n' "$lmax" >&2
    printf '       to protect, and each adds bind mounts to every container start. Among them:\n' >&2
    for (( k = ${#cl[@]} - 1, x = 0; k >= 0 && x < 5; k--, x++ )); do
      printf '         %s\n' "$(_q "${cl[k]}")" >&2
    done
    printf '       Remove the ones that are not yours, mount narrower directories or :ro,\n' >&2
    printf '       or raise SANDBOX_LAUNCHER_MAX if every one of them is yours.\n' >&2
    exit 1
  fi

  # Every launcher in play: this one, mounted or not, and every one found.
  scan=("$self"); scanned[$self]=1
  for i in ${cl[@]+"${!cl[@]}"}; do
    if [[ "${ckind[i]}" == launcher && -z "${scanned[${cl[i]}]:-}" ]]; then
      scanned[${cl[i]}]=1; scan+=("${cl[i]}")
    fi
  done

  # A writable bind of a directory INSIDE a launcher (its allowlist fragments,
  # say) keeps those files writable whatever overlay the launcher gets. Its own
  # output directories are meant to be written; anything else is named.
  for i in ${bsrc[@]+"${!bsrc[@]}"}; do
    for x in "${scan[@]}"; do
      if [[ "${bsrc[i]}" != "$x"/* ]]; then continue; fi
      case "${bsrc[i]#"$x"/}" in .agent-blocked|.agent-discovery) continue ;; esac
      printf 'NOTE: %s, part of launcher %s, is mounted writable at %s;\n' "$(_term "${bsrc[i]}")" "$(_term "$x")" "$(_term "${bdst[i]}")" >&2
      printf '      what changes there the host reads at the next launch.\n' >&2
      break
    done
  done
  # And inside the vault's .obsidian (LNCH-36): a plugin's directory mounted
  # writable on its own, say.
  x="${obs_l:-${ov:+$ov/.obsidian}}"
  for i in ${bsrc[@]+"${!bsrc[@]}"}; do
    [[ -n "$x" && ( "${bsrc[i]}" == "$x"/* || ( -z "$obs_l" && "${bsrc[i]}" == "$x" ) ) ]] || continue
    printf 'NOTE: %s, the vault'"'"'s .obsidian or part of it, is mounted writable at %s;\n' "$(_term "${bsrc[i]}")" "$(_term "${bdst[i]}")" >&2
    printf '      Obsidian runs what changes there on the host.\n' >&2
  done

  # Shallowest first, so an outer read-only overlay is recorded before anything
  # nested in it is considered.
  for (( depth = 0; depth <= max; depth++ )); do
    for i in ${cat[@]+"${!cat[@]}"}; do
      if (( cdep[i] != depth )); then continue; fi
      at="${cat[i]}"; l="${cl[i]}"; src="${csrc[i]}"; dst="${cdst[i]}"; kind="${ckind[i]}"
      if [[ -n "${tried[$at]:-}" || -n "${seen[$at]:-}" ]]; then continue; fi
      tried[$at]=1
      skip=""
      for r in ${ro_dsts[@]+"${ro_dsts[@]}"}; do
        if [[ "$at" == "$r" || "$at" == "$r"/* ]]; then skip=1; break; fi
      done
      if [[ -n "$skip" ]]; then continue; fi
      if [[ "$l" == "$src" ]]; then
        seen[$at]=1
        # Not for one of the agent's output directories: the host reads what is
        # there as data and never launches from it, so the NOTE would be false,
        # and the agent's to print (review of the GIT-51 fix; T74).
        inout=""
        for ox in ${outsrc[@]+"${outsrc[@]}"}; do [[ "$ox" != "$src" ]] || inout=1; done
        if [[ "$kind" == obsidian ]]; then
          printf 'NOTE: %s, the vault'"'"'s .obsidian, stays writable at %s;\n' "$(_term "$l")" "$(_term "$dst")" >&2
          printf '      Obsidian runs the plugins there on the host.\n' >&2
        elif [[ -z "$inout" ]]; then
          printf 'NOTE: %s holds a launcher and stays writable at %s;\n' "$(_term "$l")" "$(_term "$dst")" >&2
          printf '      what changes there runs on the host at the next launch.\n' >&2
        fi
        continue
      fi
      # Searchable but not listable: what is inside can still be opened by name — a
      # FIFO sandbox.sh the host runs at the next launch, written through the
      # read-only overlay — and cannot be checked, so the launch is refused, as for
      # such a git directory (automated security review of c687370; T46). One the
      # launching user cannot search either hides nothing it can open by name.
      # Only one the agent could have written into (_agent_could_write). Another
      # user's it cannot write — an ordinary 0711 home directory, which this
      # refused (review of 7b41327; T25b) — keeps the overlay and the WARNING
      # (automated security review of cd83cb7; T25d).
      # Not in the agent's own output directories, whichever mount reaches them:
      # the host reads them only as data, and an unlistable one the agent left
      # there refused every later launch (LNCH-9; T55). It keeps the overlay and
      # the WARNING.
      inout=""
      for ox in ${outsrc[@]+"${outsrc[@]}"}; do
        if [[ "$l" == "$ox" || "$l" == "$ox"/* ]]; then inout=1; break; fi
      done
      if [[ "$kind" == unreadable && -x "$l" && -z "$inout" ]] && _agent_could_write "$l" "$uid" "$gid"; then
        printf 'ERROR: %s can be searched but not listed by you, so what is inside it cannot be\n' "$(_term "$l")" >&2
        printf '       checked for a FIFO the agent could write through a read-only overlay; refusing the launch.\n' >&2
        _unlistable_hint "$l" '       ' "$uid"
        exit 1
      fi
      # The pins this one needs, then whether docker can be handed all of them
      # and the overlay intact — all or nothing, never a partial set.
      psrc=(); pdst=()
      rest="${l#"$src"/}"; path="$src"; pin="$dst"
      while [[ "$rest" == */* ]]; do
        part="${rest%%/*}"; rest="${rest#*/}"
        path="$path/$part"; pin="$pin/$part"
        if [[ -z "${seen[$pin]:-}" ]]; then psrc+=("$path"); pdst+=("$pin"); fi
      done
      ok=1
      _overlay_buildable "$l" "$at" "$src" "$dst" || ok=""
      if [[ -z "$ok" ]]; then
        printf 'WARNING: cannot protect %s: docker cannot be handed that name intact,\n' "$(_term "$l")" >&2
        printf '         so it stays writable. Rename it on the host.\n' >&2
        continue
      fi
      for k in ${psrc[@]+"${!psrc[@]}"}; do
        seen[${pdst[k]}]=1; pinned[${pdst[k]}]=1
        _bind_mount_arg mf mv "${psrc[k]}" "${pdst[k]}" rw
        _ro+=("$mf" "$mv"); _vrfy+=("${psrc[k]}" "${pdst[k]}")
      done
      # In a copy the container has a folder of its own there, which it may write. The copy's own
      # is as far from it as under a read-only mount, so all below counts what is there as such.
      own="$l" w=ro
      if [[ -n "${_launch_set:-}" && -n "${_copied_twins[$l]:-}" ]]; then own="${_copied_twins[$l]}" w=rw; _copied_twin_at["$own"]="$at"; fi
      _bind_mount_arg mf mv "$own" "$at" "$w"
      _ro+=("$mf" "$mv"); _vrfy+=("$own" "$at")
      seen[$at]=1
      ro_dsts+=("$at")
      [[ "$kind" == unreadable ]] || ro_srcs+=("$l")
      if [[ "$w" == rw ]]; then
        printf 'WRITABLE:  %s  (for this set alone, and nothing on your computer runs it; launch from your own folder)\n' "$(_term "$at")" >&2
      elif [[ "$kind" == unreadable ]]; then
        printf 'WARNING: %s cannot be listed by you, so it cannot be checked for\n' "$(_term "$l")" >&2
        printf '         launchers; it is mounted read-only at %s.\n' "$(_term "$at")" >&2
        _unlistable_hint "$l" '         ' "$uid"
      elif [[ "$kind" == obsidian ]]; then
        # Every file under it for a second hard link too, which a read-only
        # bind does not cover (_ro_fifo_search, as GIT-31 for git's files).
        _ro_links_check[$l]="tree"
        printf 'READ-ONLY: %s  (Obsidian settings and plugins; edit them in Obsidian on the host)\n' "$(_term "$at")" >&2
      elif [[ "$kind" == copy ]] || _in_a_copy "$l"; then
        printf 'READ-ONLY: %s  (this is a copy; launch from your own folder)\n' "$(_term "$at")" >&2
      else
        printf 'READ-ONLY: %s  (launcher files; edit them on the host)\n' "$(_term "$at")" >&2
      fi
    done
  done

  # Git internals. What the HOST's git runs from a repository — its hooks, and
  # configuration whose keys run programs (core.hooksPath, core.fsmonitor,
  # core.sshCommand, filters, diff and merge drivers) — changed from inside the
  # container would run outside it at the next `git commit` or `git status`, and
  # nothing under .git/ shows in git status or git diff. So every git directory a
  # writable mount exposes (git_dirs_in) has its hooks/, config, config.worktree
  # and commondir mounted read-only, and every .git FILE (a linked worktree's or
  # a submodule's checkout, naming its git directory) likewise. Objects, refs and
  # the index stay writable: committing, branching, pushing and rebasing work;
  # what writes config (git config, git remote add, the upstream `push -u` would
  # record, `git submodule update --init`) does not.
  #
  # Two files git honours that a repository normally LACKS must exist to be
  # mounted, so they are made, as you, before mounting: commondir, which git
  # reads in any git directory and which would otherwise let the agent point git
  # at a config and hooks of its own — made holding `./`, this directory, which
  # git treats exactly as no commondir (measured over commit, merge, rebase,
  # stash, worktrees, gc, fsck and submodules; only `git rev-parse
  # --git-common-dir` prints the path absolute), as do libgit2 1.7 and 1.9,
  # dulwich and gitoxide; NOT `.`, which libgit2 refuses ("Repository not
  # found") — and config.worktree, made empty in every one, whatever
  # extensions.worktreeConfig says, which anything of yours can turn on (GIT-81).
  # They stay: removing
  # one at exit would detach it in any other container still running on that
  # repository. A commondir that is not `./` in a repository's own git directory
  # refuses the launch: git never writes one there, and it sends the host's git
  # elsewhere for config and hooks.
  #
  # Directories from the mount root down to each, the git directory itself
  # included, are pinned, so .git cannot be renamed out from under the overlay.
  # A .git SYMLINK cannot be pinned (it would be replaced, not renamed) and is
  # warned about; a .git, or a directory inside one, that you cannot list is
  # mounted read-only whole. Handled shallowest first, so one under a read-only
  # overlay (a launcher, another repository's hooks/) needs nothing more. Every
  # one is protected: each costs four to six bind mounts, and a bind mount adds
  # ~50 ms to every container start on Docker Desktop, so past 30 a NOTE says so
  # — but a cap leaving the rest writable could be filled by the agent to push a
  # real repository past it, so past 200 the launch is refused instead. A named
  # group's own directories are not scanned: the host's git never runs there.
  # Every bare repository gets the placeholders, a tracked test fixture too: a
  # list that exempted fixtures could name one you push to (GIT-11, LNCH-16; G79).
  # Read before the scan, which stops following past it (GIT-9; G83).
  gitmax="${SANDBOX_GIT_MAX:-200}"
  _limit_ok SANDBOX_GIT_MAX "$gitmax"
  ug=(); usrc=(); udst=(); udep=(); ukind=(); gmax=0
  _git_ro_dsts=(${ro_dsts[@]+"${ro_dsts[@]}"}); _gdi_nro=0; _gdi_rof=()
  for i in ${bsrc[@]+"${!bsrc[@]}"}; do
    src="${bsrc[i]}"; dst="${bdst[i]}"
    # The group's own mounts only: a directory mounted into /workspace from inside
    # the group's directory is the agent's to write like any other (G92).
    if [[ -n "${_git_skip_root:-}" && ( "$src" == "$_git_skip_root" || "$src" == "$_git_skip_root"/* ) \
          && "$dst" != /workspace && "$dst" != /workspace/* ]]; then continue; fi
    if _like "$src" '*/.git/*'; then
      printf 'NOTE: %s lies inside a git directory and is mounted writable at %s;\n' "$(_term "$src")" "$(_term "$dst")" >&2
      printf '      your host'\''s git may run what changes there.\n' >&2
    fi
    gdirs=(); gfiles=(); glinks=(); gunr=()
    _gdi_dst="$dst"
    git_dirs_in gdirs gfiles glinks gunr "$src"
    _gdi_dst=""
    _git_scan_srcs+=("$src"); _git_scan_dsts+=("$dst"); _git_bsrc=(${bsrc[@]+"${bsrc[@]}"}); _git_uid="$uid" _git_gid="$gid"
    # Not once a scan stopped past SANDBOX_GIT_MAX: the launch is refused below,
    # and a stat for each of 20,000 planted directories took it over a minute
    # and a half to say so (bugs review GIT-84; G197).
    if (( ${#_gdi_over[@]} == 0 )); then
      for f in ${gdirs[@]+"${gdirs[@]}"} ${gfiles[@]+"${gfiles[@]}"} ${glinks[@]+"${glinks[@]}"} ${gunr[@]+"${gunr[@]}"}; do
        _git_launch_seen[$f]="$(_git_ident "$f")"
      done
    fi
    for f in ${glinks[@]+"${glinks[@]}"}; do
      at="$dst${f#"$src"}"; skip=""
      for r in ${ro_dsts[@]+"${ro_dsts[@]}"}; do
        if [[ "$at" == "$r" || "$at" == "$r"/* ]]; then skip=1; break; fi
      done
      if [[ -n "$skip" || -n "${_git_lnk_named[$f]:-}" ]]; then continue; fi
      _git_lnk_named[$f]=1
      printf 'WARNING: %s is a symlink inside a writable mount (%s); the agent can\n' "$(_term "$f")" "$(_term "$dst")" >&2
      printf '         replace it with a git directory of its own, and your host'\''s git would\n' >&2
      printf '         run that one'\''s hooks there. Replace the link with what it names.\n' >&2
    done
    for g in ${gdirs[@]+"${gdirs[@]}"}; do ug+=("$g"); ukind+=(dir); usrc+=("$src"); udst+=("$dst"); done
    for g in ${gfiles[@]+"${gfiles[@]}"}; do ug+=("$g"); ukind+=(file); usrc+=("$src"); udst+=("$dst"); done
    for g in ${gunr[@]+"${gunr[@]}"}; do ug+=("$g"); ukind+=(unr); usrc+=("$src"); udst+=("$dst"); done
  done
  # A read-only mount inside a writable one, past what that mount's scan reaches
  # (under its pruned node_modules, say), is writable through it: scanned too,
  # and what it finds protected in the writable mount's view only, its own being
  # read-only whole. Not scanned, its .git config and hooks stayed writable there
  # (bugs review GIT-56; G157).
  for src in ${rosrc[@]+"${rosrc[@]}"}; do
    for j in ${bsrc[@]+"${!bsrc[@]}"}; do [[ "$src" == "${bsrc[j]}"/* ]] && break; j=""; done
    [[ -n "${j:-}" && -r "$src" && -x "$src" ]] || continue
    gdirs=(); gfiles=(); glinks=(); gunr=()
    # Where it lies in the writable mount's view, which is where what it holds
    # is protected: its .git files under an overlay there count toward no limit
    # either (review of the GIT-107 fix, A5).
    _gdi_dst="${bdst[j]}${src#"${bsrc[j]}"}"
    git_dirs_in gdirs gfiles glinks gunr "$src"
    _gdi_dst=""
    for f in ${gdirs[@]+"${gdirs[@]}"} ${gfiles[@]+"${gfiles[@]}"} ${gunr[@]+"${gunr[@]}"}; do
      k2="dir"
      if [[ -f "$f" ]]; then k2="file"; elif [[ ! -r "$f" || ! -x "$f" ]]; then k2="unr"; fi
      for j in ${bsrc[@]+"${!bsrc[@]}"}; do
        [[ "$f" == "${bsrc[j]}"/* ]] || continue
        _xm_t+=("$f"); _xm_by+=("$src"); _xm_j+=("$j"); _xm_k[${#_xm_t[@]}-1]="$k2"
      done
    done
    for f in ${glinks[@]+"${glinks[@]}"}; do _gdi_name_link "$f"; done
  done
  # Decided now that every mount is scanned: a linked worktree's git directory in
  # one mount, its checkout in another, waited for a worktree in the first while
  # the second's scan read its index against that checkout, and the warning was
  # false (bugs review GIT-54; G156).
  local -A nowt_said=()
  for g in ${_gdi_nowt[@]+"${_gdi_nowt[@]}"}; do
    [[ -z "${_gdi_wt_read[$g]:-}" && -z "${nowt_said[$g]:-}" ]] || continue
    nowt_said[$g]=1
    printf 'WARNING: no worktree is known for %s, so the submodules its index records are not followed.\n' "$(_term "$g")" >&2
    if [[ -n "${_gdi_nowt_gone[$g]:-}" ]]; then
      printf '         Its gitdir names %s, which is not there. If you removed that checkout,\n' "$(_term "${_gdi_nowt_gone[$g]}")" >&2
      printf '         git --git-dir=%s worktree prune stops this; if not, the gitdir was rewritten.\n' "$(_q "${g%/worktrees/*}")" >&2
    fi
  done
  # A git directory a .git file or commondir in one mount names inside ANOTHER
  # writable bind is protected in that bind's view, as if its scan had found it;
  # SANDBOX_GIT_MAX counts it like any other.
  # Keyed by where each lands in the container, so a directory two mounts expose
  # is protected in both views. Followed until nothing new turns up: a queued
  # target's own commondir names a git directory too, which was left writable
  # (review of 4a4e30c, HIGH). One inside the group's own directories, which are
  # not scanned because tools re-clone what they hold, is protected all the same
  # — left writable, the host's git would read it — and named.
  local -A uhave=()
  local j jj xq=0 xt xk xv2 cdt _gdi_warned=0
  local -a xwd=() xwu=()
  for k in ${ug[@]+"${!ug[@]}"}; do uhave[${udst[k]}${ug[k]#"${usrc[k]}"}]=1; done
  # What one mount's scan found, in every other writable mount that exposes it:
  # an outer mount's scan does not reach a repository under a pruned
  # node_modules or past its depth, and one only the inner mount's scan found
  # stayed writable in the outer mount's view (GIT-51; G142). Another mount of
  # the very source it was found in counts too: the group's own mounts are not
  # scanned (_git_skip_root), and a group folder also in EXTRA_MOUNTS left a
  # repository's config and hooks writable through the group's mount (G335), as
  # launcher_ro_overlay()'s twin loop did for launchers (T93).
  local nu=${#ug[@]}
  for (( k = 0; k < nu; k++ )); do
    for j in ${bsrc[@]+"${!bsrc[@]}"}; do
      [[ "${bsrc[j]}" != "${usrc[k]}" || "${bdst[j]}" != "${udst[k]}" ]] || continue
      [[ "${ug[k]}" == "${bsrc[j]}" || "${ug[k]}" == "${bsrc[j]}"/* ]] || continue
      xv2="${bdst[j]}${ug[k]#"${bsrc[j]}"}"
      [[ -z "${uhave[$xv2]:-}" ]] || continue
      uhave[$xv2]=1
      ug+=("${ug[k]}"); ukind+=("${ukind[k]}"); usrc+=("${bsrc[j]}"); udst+=("${bdst[j]}")
    done
  done
  while (( xq < ${#_xm_t[@]} )); do
    xt="${_xm_t[xq]}"; j="${_xm_j[xq]}"; xk="${_xm_k[xq]:-dir}"; xq=$((xq + 1))
    xv2="${bdst[j]}${xt#"${bsrc[j]}"}"
    [[ -z "${uhave[$xv2]:-}" ]] || continue
    uhave[$xv2]=1
    ug+=("$xt"); ukind+=("$xk"); usrc+=("${bsrc[j]}"); udst+=("${bdst[j]}")
    # Every directory under its worktrees/, as the scan takes them (GIT-78).
    if [[ "$xk" == dir ]]; then
      xwd=(); xwu=()
      _gdi_wt_kids "$xt" xwd xwu
      for cdt in ${xwd[@]+"${xwd[@]}"}; do _xm_t+=("$cdt"); _xm_by+=("$xt"); _xm_j+=("$j"); done
      for cdt in ${xwu[@]+"${xwu[@]}"}; do
        _xm_t+=("$cdt"); _xm_by+=("$xt"); _xm_j+=("$j"); _xm_k[${#_xm_t[@]}-1]=unr
      done
    fi
    if [[ "$xk" == dir && -f "$xt/commondir" ]]; then
      cdt=""; _git_ptr_read "$xt/commondir" cdt || true
      if [[ -n "$cdt" && "$cdt" != ./ && "$cdt" != . ]] && _gd_resolve "$xt" "$cdt" "$xt/commondir" cdt; then
        if _is_common_dir "$cdt"; then
          for jj in ${bsrc[@]+"${!bsrc[@]}"}; do
            if [[ "$cdt" == "${bsrc[jj]}" || "$cdt" == "${bsrc[jj]}"/* ]]; then
              _xm_t+=("$cdt"); _xm_by+=("$xt/commondir"); _xm_j+=("$jj")
            fi
          done
        elif _in_writable "$cdt"; then
          _gdi_not_git "$xt/commondir" "$cdt"
        fi
      fi
    fi
  done
  for k in ${ug[@]+"${!ug[@]}"}; do
    at="${udst[k]}${ug[k]#"${usrc[k]}"}"; d="${at//[!\/]/}"
    udep+=("${#d}")
    if (( ${#d} > gmax )); then gmax=${#d}; fi
  done
  gn=0
  # A scan that stopped past SANDBOX_GIT_MAX (GIT-9) did not follow everything, so
  # the launch is refused here, whatever the protection loop below would count:
  # it does not count what is skipped there, and a launch with submodules left
  # unfollowed must not go ahead (automated security review of 630f5b0, HIGH; G83).
  if (( ${#_gdi_over[@]} )); then
    printf 'ERROR: the writable mounts hold more than %d git directories and .git files to protect, and\n' "$gitmax" >&2
    printf '       each adds bind mounts to every container start, in each mount that exposes it.\n' >&2
    printf '       Among those past the limit:\n' >&2
    for x in "${_gdi_over[@]:0:5}"; do printf '         %s\n' "$(_q "$x")" >&2; done
    printf '       Mount narrower directories, or mount them :ro, or raise SANDBOX_GIT_MAX\n' >&2
    printf '       if every one of them is yours.\n' >&2
    exit 1
  fi
  # .git files under read-only overlays count toward no limit, and each is read
  # at every launch: past the limit that is said, with where they are, since
  # the agent can plant a launcher and any number of them in it (GIT-107).
  if (( _gdi_nro > gitmax )); then
    printf 'NOTE: %d .git files lie under read-only overlays here (a launcher directory, or one you cannot\n' "$_gdi_nro" >&2
    printf '      list), where they count toward no limit; each is read at every launch, which takes time.\n' >&2
    printf '      Among them:\n' >&2
    for x in ${_gdi_rof[@]+"${_gdi_rof[@]}"}; do printf '        %s\n' "$(_q "$x")" >&2; done
    printf '      Remove those that are not yours.\n' >&2
  fi
  _cd_ro_known=1
  for (( depth = 0; depth <= gmax; depth++ )); do
    for k in ${ug[@]+"${!ug[@]}"}; do
      if (( udep[k] != depth )); then continue; fi
      g="${ug[k]}"; src="${usrc[k]}"; dst="${udst[k]}"; kind="${ukind[k]}"
      at="$dst${g#"$src"}"; skip=""
      for r in ${ro_dsts[@]+"${ro_dsts[@]}"}; do
        if [[ "$at" == "$r" || "$at" == "$r"/* ]]; then skip=1; break; fi
      done
      if [[ -n "$skip" ]]; then
        # Under a read-only overlay (inside a launcher, under another's hooks/): no
        # binds of its own, but what git reads there by name is held to what any
        # repository's is. Two empty files made a launcher whose repository had
        # none of it: a hard-linked config, or a commondir into its objects/
        # (reviews of the GIT-31 fix).
        if [[ "$kind" == file ]]; then _ro_links_check[$g]="file"; fi
        if [[ "$kind" == dir ]]; then
          # Its commondir is held to the same as a protected one's: the overlay
          # covers a link, not what it leads to, nor a directory a commondir names
          # (bugs review GIT-62, GIT-64, GIT-67).
          _git_cd_check "$g" gown
          if [[ -n "$gown" ]]; then _git_cfg_frozen[$g]=1; fi
          # Named once, as a first protection names a repository's: what its
          # config sets that makes git run programs, and its hooks. It gets no
          # binds and never reached that report, so a repository the session
          # made inside a launcher it made, named when the container exited, was
          # not named again, and its config was then taken for frozen (bugs
          # review GIT-80; G202). After _git_cd_check, so a launch it refuses
          # records nothing. Where git did not run, or could not read the config,
          # the hooks were named, and the keys are by the next launch that can
          # read them, alone.
          rep=""; hk=""; gident="$(_git_ident "$g")"; arep=""; acf=()
          if ! _git_reported "$g" "" "$gident" || { _git_reported "$g" unread "$gident" && ! _git_reported "$g" read "$gident"; }; then
            if ! _git_reported "$g" hooks "$gident"; then rep="lies under a read-only overlay and was not reported before"
            elif ! _git_usable; then :
            elif _git_reported "$g" unread "$gident"; then rep="lies under a read-only overlay, where an earlier launch could not read its config"; hk=1
            else rep="lies under a read-only overlay and was reported where git did not run"; hk=1
            fi
          fi
          # Once a launch: a second mount that exposes it says nothing again.
          if [[ -n "${_git_rep_now[$g]:-}" ]]; then arep="${_git_rep_now[$g]}"
          elif [[ -n "$rep" ]]; then
            _git_report_once "$g" "$at" "$rep" "" "$hk"
            arep=named; if [[ -n "$_git_runs_unread" ]]; then arep=unread; fi
            _git_rep_now[$g]="$arep"
          fi
          # One an earlier engine reported had no alias named but a shell
          # command (_git_alias_once). Its config.worktree too, whether or not
          # a launch named keys there: no launch names that file on its own
          # under an overlay, which holds it read-only as it is.
          if [[ -z "$arep" ]]; then
            if [[ -n "$gown" ]]; then acf+=("$g/config"); fi
            acf+=("$g/config.worktree")
          fi
          # The overlay holds a file read-only, not what a link there leads to.
          x=1; if [[ -L "$g/config" || -L "$g/config.worktree" ]]; then x=""; fi
          _git_alias_once "$g" "$at" "$gident" "$x" "$arep" "" ${acf[@]+"${acf[@]}"}
          # A remote in a file (_git_legacy_warn), where git reads them: not in a
          # linked worktree's directory.
          if [[ -n "$gown" ]]; then _git_legacy_warn "$g"; fi
          # gitdir too, which names a linked worktree's checkout (final review of
          # the GIT-46 fix).
          for f in config config.worktree commondir gitdir; do
            if [[ -e "$g/$f" || -L "$g/$f" ]]; then _ro_links_check[$g/$f]="file"; fi
          done
          if [[ -d "$g/hooks" ]]; then _ro_links_check[$g/hooks]="hooks"; fi
          # Its includes, hooks path and links are judged after the pass, as a
          # protected repository's are, every one: one with no objects/ or no
          # config (a worktree's, whose config is its common directory's) was
          # not, and launched in silence (GIT-37; G116).
          # Whenever it has a commondir other than ./: git ignores a worktree's own
          # config, and a decoy there hid its config.worktree (review of the
          # GIT-36/37 fix).
          # One that cannot be resolved names a path that cannot exist, as the
          # protected path's does: the decoy beside it is not what git reads, and
          # what git would read once it exists cannot say the extension is off
          # (security review of a1b7ce7). An empty one is this directory, to git
          # and to _cd_phys alike.
          ocfg="$g/config"
          if [[ -f "$g/commondir" ]]; then
            cdir=""; _git_ptr_read "$g/commondir" cdir || true
            if [[ "$cdir" != ./ ]]; then
              if _cd_phys ocd "$g" "$cdir"; then ocfg="$ocd/config"
              else ocfg=/nonexistent/ai-launcher-unresolved-commondir/config; fi
            fi
          fi
          pgd+=("$g"); pga+=("$at"); pgc+=("$ocfg"); pgo[${#pgd[@]}-1]=1
        fi
        continue
      fi
      # Every one is protected — a cap that left some writable could be filled by
      # the agent (it can make repositories and unlistable directories) to push a
      # real one past it. Past SANDBOX_GIT_MAX (200), refuse instead: a bind mount
      # costs every start. The refusal names where the overflow is, since an agent
      # could have planted it, and a big tree (an AOSP-style checkout) can raise it.
      if (( gn >= gitmax )); then
        printf 'ERROR: the writable mounts hold more than %d git directories and .git files to protect, and\n' "$gitmax" >&2
        printf '       each adds bind mounts to every container start, in each mount that exposes it.\n' >&2
        printf '       Among those past the limit:\n' >&2
        x=0
        local -A capnamed=()
        for (( d = depth; d <= gmax && x < 5; d++ )); do
          for k2 in "${!ug[@]}"; do
            if (( udep[k2] == d && x < 5 )) && { (( d > depth )) || (( k2 >= k )); }; then
              # One a second mount exposes says where, or the list repeats itself.
              if [[ -n "${capnamed[${ug[k2]}]:-}" ]]; then
                printf '         %s (at %s)\n' "$(_q "${ug[k2]}")" "$(_q "${udst[k2]}${ug[k2]#"${usrc[k2]}"}")" >&2
              else
                printf '         %s\n' "$(_q "${ug[k2]}")" >&2
              fi
              capnamed[${ug[k2]}]=1; x=$((x + 1))
            fi
          done
        done
        printf '       Mount narrower directories, or mount them :ro, or raise SANDBOX_GIT_MAX\n' >&2
        printf '       if every one of them is yours.\n' >&2
        exit 1
      fi
      gro=(); cfg=""; hgro=(); hgpre=()
      if [[ "$kind" == dir ]]; then lnkd+=("$g"); fi
      if [[ "$kind" != dir ]]; then
        base="${g%/*}"; gro=("$g")      # a .git file, or read-only whole: pin what is above it
      else
        base="$g"
        # A config, config.worktree or commondir that is not a regular file (a FIFO)
        # is refused: a FIFO mounted read-only can still be written, so the agent
        # would feed the host's git whatever it reads there, fsmonitor and all —
        # reproduced (automated security review of 455fa85 and its review, HIGH;
        # G65). hooks/ must be a directory for the same reason.
        for f in HEAD config config.worktree commondir hooks; do
          [[ -e "$g/$f" && ! -L "$g/$f" ]] || continue
          if [[ "$f" == hooks && -d "$g/$f" ]] || [[ "$f" != hooks && -f "$g/$f" ]]; then continue; fi
          printf 'ERROR: %s is not a %s; refusing the launch.\n' "$(_term "$g/$f")" "$([[ "$f" == hooks ]] && printf directory || printf 'regular file')" >&2
          if _cd_refs_loc "$g"; then
            # Among a git directory's refs these are branches (GIT-70; G181).
            _cd_refs_say "$f"
          elif [[ "$f" == commondir || "$f" == config.worktree ]] && _made_plain "$g" "$f"; then
            :
          elif [[ "$f" == commondir ]]; then
            printf '       Through a read-only bind the agent could still write into it, and your host'\''s git\n' >&2
            printf '       would read what it writes.\n' >&2
            _cd_way_out "$g"
          elif [[ "$f" == HEAD ]]; then
            _head_say "$g"
          else
            printf '       Through a read-only bind the agent could still write into it, and your host'\''s git\n' >&2
            printf '       would read what it writes. Remove it on the host (rm %s).\n' "$(_q "$g/$f")" >&2
          fi
          exit 1
        done
        # Who it is, and whether its commondir is one git writes (_git_cd_check):
        # any other refuses the launch. Placeholders in one that holds no
        # repository are inert to git.
        cdir=""; gmade=""; gident=""; arep=""; acf=(); awt=""
        _git_cd_check "$g" gown
        if [[ -n "$gown" ]]; then
          cfg="$g/config"; gmade=1
          # A repository git reads with no config of its own gets an empty one, as
          # commondir gets ./ — or the agent could add one after the launch (G49).
          if [[ ! -e "$g/config" && ! -L "$g/config" ]]; then _git_make "$g" config || _git_cant_make "$g" config; fi
          _git_cfg_frozen[$g]=1
          # git makes hooks/ at init, but a repository can lack it — and then the
          # agent could make it.
          if [[ ! -e "$g/hooks" && ! -L "$g/hooks" ]]; then ( _hold "$g" && mkdir ./hooks ) 2>/dev/null || _git_cant_make "$g" hooks; fi
          # Not where its config sets core.worktree: git takes a git directory
          # with any commondir for a linked worktree's, reads core.worktree for
          # one only from config.worktree, and so took the current directory for
          # the work tree of one used with --git-dir. With none, the agent can
          # make one; the check after the session names it, and the next launch
          # refuses it (bugs review GIT-73; G187).
          nocd=""
          if [[ ! -e "$g/commondir" && ! -L "$g/commondir" ]] && _git_wt_cfg "$g"; then nocd=1; fi
          first=""
          if [[ -n "$nocd" ]]; then
            _git_nocd+=("$g")
            printf 'NOTE: %s sets core.worktree in its config, which git ignores beside a commondir,\n' "$(_term "$at")" >&2
            printf '      so this launch makes none there; one the agent makes is named when the container\n' >&2
            printf '      exits, and refuses the next launch.\n' >&2
          elif [[ ! -e "$g/commondir" && ! -L "$g/commondir" ]]; then
            if _git_make "$g" commondir $'./\n'; then first=1; else _git_cant_make "$g" commondir; fi
          elif [[ -f "$g/commondir" ]] && _git_wt_cfg "$g"; then
            # One an earlier launch made: it stays (a sibling container may have
            # it bound), and is named until you remove it.
            # Removing ./ leaves git reading the same config and hooks/, this
            # directory's; the command enters it physically and removes only a
            # ./ (_cd_cmd(), as GIT-70's refusals do), so a link the agent
            # repointed cannot send it to a commondir git wrote.
            printf 'WARNING: %s, which an earlier launch made, has git ignore the core.worktree\n' "$(_term "$g/commondir")" >&2
            printf '         this repository'\''s config sets: used with --git-dir, git takes the current\n' >&2
            printf '         directory for its work tree. Later launches make none there. Once no container\n' >&2
            wcd=""
            if _cd_bash wcd "$g" && [[ -n "$wcd" && "$wcd" != *$'\n' ]]; then
              printf '         uses the repository, remove it on the host, in bash or zsh:\n' >&2
              _cd_cmd "$wcd" '[ -f commondir ] && [ ! -L commondir ] && [ "$(cat commondir)" = ./ ] && rm commondir'
            else
              printf '         uses the repository, remove it on the host: %s cannot be entered by a\n' "$(_term "$g")" >&2
              printf '         command printed here, so look at it there first.\n' >&2
            fi
          fi
          # Freezing the config read-only freezes whatever is in it. The launch
          # that first protects a repository — the one that just made its
          # placeholder — is the one moment that can only be what was set before
          # the protection existed, possibly from inside a container: name the
          # keys there that make the host's git run programs, once. Every value
          # stays unprinted; a credential helper's can hold a secret.
          # A repository whose placeholder was already there — made by an
          # earlier engine, or planted with one the agent made — never had this
          # moment: it is named once too, by the record of what was reported.
          # Where git does not run no key is read, so the record says only that
          # the hooks were named (`hooks:`): the next launch where git runs names
          # the keys, and the hooks NOTE is not repeated meanwhile (re-review of
          # the GIT-24 fix). The same where git could not read the config
          # (`unread:` beside it), until a launch can and names them (`read:`).
          rep=""; hk=""; gident="$(_git_ident "$g")"
          if [[ -n "$first" ]]; then rep="is protected for the first time"; al=" already"
          elif ! _git_reported "$g" "" "$gident" || { _git_reported "$g" unread "$gident" && ! _git_reported "$g" read "$gident"; }; then
            if ! _git_reported "$g" hooks "$gident"; then rep="was protected by an earlier launch that did not report it"; al=""
            elif ! _git_usable; then :
            elif _git_reported "$g" unread "$gident"; then rep="was protected by an earlier launch that could not read its config"; al=""; hk=1
            else rep="was protected by an earlier launch where git did not run"; al=""; hk=1
            fi
          fi
          # Once a launch: a second mount that exposes it says nothing again.
          if [[ -n "${_git_rep_now[$g]:-}" ]]; then arep="${_git_rep_now[$g]}"
          elif [[ -n "$rep" ]]; then
            _git_report_once "$g" "$at" "$rep" "$al" "$hk"
            arep=named; if [[ -n "$_git_runs_unread" ]]; then arep=unread; fi
            _git_rep_now[$g]="$arep"
          fi
          # A remote in a file, which no bind holds (_git_legacy_warn; GAP-31).
          _git_legacy_warn "$g"
        elif [[ -f "$g/commondir" ]]; then
          # Physically, as git resolves it (strbuf_add_real_path), and without the
          # trailing CR git strips: `cd` reads `s/..` lexically, which named the
          # worktree's own directory, with no config, while git used A/.git
          # (review of batch 9, finding 3; G45).
          # Read as git reads it, or refused (_git_ptr_read; GIT-30). One that
          # cannot be resolved names a path that cannot exist, so both checks
          # below fail closed (security review of 99db199).
          cdir=""; _git_ptr_read "$g/commondir" cdir || true
          _cd_phys cfg "$g" "$cdir" || cfg=""
          # Not a path in the agent's tree, where it could plant one saying the
          # extension is off (security review of the commondir fix): a host path nothing makes.
          cfg="${cfg:-/nonexistent/ai-launcher-unresolved-commondir}/config"
        fi
        # config.worktree, empty, in every one, whatever extensions.worktreeConfig
        # says: git reads it from the moment anything turns that on (a git
        # sparse-checkout set of yours), and where none was made the agent could
        # write one, which the next launch bound as it was (bugs review GIT-81;
        # G199).
        if [[ -n "$cfg" && ! -e "$g/config.worktree" && ! -L "$g/config.worktree" ]]; then
          _git_make "$g" config.worktree || _git_cant_make "$g" config.worktree
        fi
        # The aliases that are no shell command, in a directory an earlier engine
        # reported and named none of (_git_alias_once): which files hold them is
        # decided here, before config.worktree's keys are named below, which
        # names its aliases with them; they are named, and recorded, once this
        # launch knows whether it binds the config. A linked worktree's
        # directory has only its config.worktree, and one that is empty has
        # nothing to name: not asked, and so not stat'ed, at every launch.
        if [[ -z "$arep" && ( -n "$gown" || -s "$g/config.worktree" ) ]]; then
          if [[ -z "$gident" ]]; then gident="$(_git_ident "$g")"; fi
          if [[ -n "$gown" ]]; then acf+=("$g/config"); fi
          if _git_reported "$g" wt "$gident"; then acf+=("$g/config.worktree"); fi
        fi
        # One that holds something no launch has named: an earlier engine made
        # none while the extension was off, so a session could write it. Its keys
        # are named once, where git runs (_git_exec_keys reads none where it does
        # not), and recorded only once some are named
        # (`wt:`): one that sets none, empty or not, is not recorded, so what a
        # container an earlier engine started writes into it later is still named
        # (G200; final review of the fix).
        # Not where this launch's report has just named that file's keys, or
        # could not read a config: it named them twice, and said the extension
        # was off where it could not read the config that turns it on.
        if [[ -z "$arep" && -s "$g/config.worktree" ]] && ! _git_reported "$g" wt "$gident"; then
          ek=(); mapfile -d '' -t ek < <(_git_exec_keys "$g/config.worktree")
          if (( ${#ek[@]} )); then
            rk=""; for e in "${ek[@]:0:10}"; do rk+="${rk:+, }$e"; done
            if (( ${#ek[@]} > 10 )); then rk+=", and $(( ${#ek[@]} - 10 )) more"; fi
            x="off here"; if _git_config_bool "$cfg" extensions.worktreeConfig; then x="on here"; fi
            printf 'NOTE: %s, which no launch has named before, sets\n' "$(_term "$at/config.worktree")" >&2
            printf '      what makes your host'\''s git run programs: %s.\n' "$(_term "$rk")" >&2
            printf '      git reads it while extensions.worktreeConfig is on (it is %s), and an earlier\n' "$x" >&2
            printf '      launch made none where that was off, so a session could write one.\n' >&2
            printf '      If you did not set them yourself, review them on the host:\n' >&2
            printf '        cat -v %s\n' "$(_q "$g/config.worktree")" >&2
            # Not one git could not read: the launch that can names what it sets.
            if ! _git_keys_unread "${ek[@]}"; then _git_report_record "$g" wt; awt=1; fi
          fi
        fi
        # Where a relative core.hooksPath has git look for the hooks a push runs:
        # here, a linked worktree's directory too (_git_push_hooks; GIT-45). The
        # last value of each file, from the read the include walk below then
        # uses; config.worktree's where git reads it. Hooks already there are
        # named once, by the record of reported repositories (`push:`), which an
        # earlier engine, that left the directory writable, did not make.
        if [[ -n "$cfg" ]]; then
          hgv=()
          for f in "$cfg" "$g/config.worktree"; do
            [[ -f "$f" ]] || continue
            if [[ "$f" == "$g/config.worktree" ]] && ! _git_config_bool "$cfg" extensions.worktreeConfig; then continue; fi
            # At most 1200 entries are read, past every budget below a file has:
            # read whole, a planted config of keys that run a program filled
            # memory before any budget counted them (automated security review
            # of the GIT-42 fix). A file read in part is cut, and its last
            # core.hooksPath asked of git.
            if [[ -z "${wkc_at[$f]+x}" ]]; then
              inc=(); mapfile -d '' -n 1200 -t inc < <(_git_walk_keys "$f")
              wkc_at[$f]=${#wkc[@]}; wkc_n[$f]=${#inc[@]}; wkc+=(${inc[@]+"${inc[@]}"})
              if (( ${#inc[@]} >= 1200 )); then wkc_cut[$f]=1; fi
            fi
            x=""
            for e in ${wkc[@]+"${wkc[@]:${wkc_at[$f]}:${wkc_n[$f]}}"}; do
              # A fixed prefix, not a split: every entry passes here (GIT-49).
              if [[ "$e" == core.hookspath$'\n'* ]]; then x="${e#core.hookspath$'\n'}"; fi
            done
            if [[ -n "${wkc_cut[$f]:-}" ]]; then _git_config_get x "$f" core.hooksPath || x=""; fi
            if [[ -n "$x" ]]; then hgv+=("$f" "$x"); fi
          done
          _git_push_hooks "$g" "$at" hgro hgpre ${hgv[@]+"${hgv[@]}"}
          for x in ${hgpre[@]+"${hgpre[@]}"}; do
            ! _git_reported "$x" push || continue
            rh=""
            for f in "${git_hook_names[@]}"; do
              if _hook_runs "$x/$f"; then rh+="${rh:+, }$f"; fi
            done
            if [[ -n "$rh" ]]; then
              printf 'NOTE: %s, where the core.hooksPath of %s has git look for the hooks\n' "$(_term "$x")" "$(_term "$at")" >&2
              printf '      a push into the repository runs, holds hooks your host'\''s git runs: %s.\n' "$(_term "$rh")" >&2
              printf '      If you did not put them there, review them on the host:\n' >&2
              printf '        ls -l %s\n' "$(_q "$x")" >&2
            fi
            _git_report_record "$x" push
          done
        fi
        # gitdir too, a linked worktree's: it names the checkout a relative
        # core.hooksPath is judged from, and written by the agent it chose that
        # (automated security review of c6316af; GIT-46).
        for f in config config.worktree commondir hooks gitdir; do
          if [[ -L "$g/$f" ]]; then
            printf 'WARNING: %s is a symlink, which cannot be mounted read-only in place;\n' "$(_term "$g/$f")" >&2
            printf '         what it leads to is what your host'\''s git reads. Replace the link with it.\n' >&2
          elif [[ -e "$g/$f" ]]; then
            gro+=("$g/$f")
          # Only where this launch tried to make one: elsewhere the commondir names
          # another repository's git directory, whose hooks/ git takes, and the
          # warning was false (GIT-64).
          elif [[ "$f" == hooks || ( "$f" == commondir && -z "$nocd" ) ]] && [[ -n "$gmade" && -z "${_gcm_seen[$g/$f]:-}" ]]; then
            printf 'WARNING: %s has no %s and one could not be made; the agent could make it.\n' "$(_term "$g")" "$(_term "$f")" >&2
          fi
        done
        gro+=(${hgro[@]+"${hgro[@]}"})
      fi
      # One with nothing to bind (every file git reads there a link) holds no
      # config read-only: its aliases are named by every launch.
      if (( ${#gro[@]} == 0 )); then
        if [[ "$kind" == dir ]]; then _git_alias_once "$g" "$at" "$gident" "" "$arep" "$awt" ${acf[@]+"${acf[@]}"}; fi
        continue
      fi
      psrc=(); pdst=()
      if [[ "$base" != "$src" ]]; then
        rest="${base#"$src"/}"; path="$src"; pin="$dst"
        while [[ -n "$rest" ]]; do
          part="${rest%%/*}"
          if [[ "$rest" == */* ]]; then rest="${rest#*/}"; else rest=""; fi
          path="$path/$part"; pin="$pin/$part"
          if [[ -z "${seen[$pin]:-}" ]]; then psrc+=("$path"); pdst+=("$pin"); fi
        done
      fi
      # FETCH_HEAD, writable, as a mount of its own: a link cannot take the place of a mount point,
      # and the host's next fetch would empty what one leads to (_git_links_launch), without
      # anybody's doing where an editor fetches by itself. The one file of those for which it can be
      # done: git writes it in place, and nothing renames another over it, as hooks do with
      # COMMIT_EDITMSG. Where names ignore case it would hold nothing (GIT-41); asked of the two files that
      # a launch holds, not of HEAD, which the agent can move aside. git takes an empty one for a fetch
      # that brought nothing. None is made where the agent is another user, who could not write it, nor
      # outside a .git: a project can have a bare repository among its files, and git status shows it. A
      # link there is named after the session.
      if [[ "$kind" == dir && ! "$g/COMMONDIR" -ef "$g/commondir" && ! "$g/CONFIG" -ef "$g/config" ]]; then
        if [[ "$uid" == "$you" && "$g/" == */.git/* && ! -e "$g/FETCH_HEAD" && ! -L "$g/FETCH_HEAD" ]]; then _git_make "$g" FETCH_HEAD || true; fi
        if [[ -f "$g/FETCH_HEAD" && ! -L "$g/FETCH_HEAD" && -z "${seen[$at/FETCH_HEAD]:-}" ]]; then psrc+=("$g/FETCH_HEAD"); pdst+=("$at/FETCH_HEAD"); fi
      fi
      ok=1
      for k2 in ${psrc[@]+"${!psrc[@]}"}; do
        if ! _mount_representable "${psrc[k2]}" "${pdst[k2]}"; then ok=""; fi
      done
      for f in "${gro[@]}"; do
        if ! _mount_representable "$f" "$dst${f#"$src"}"; then ok=""; fi
      done
      if [[ -z "$ok" ]]; then
        printf 'WARNING: cannot protect the git internals of %s: docker cannot be handed\n' "$(_term "$g")" >&2
        printf '         that name intact, so they stay writable. Rename it on the host.\n' >&2
      fi
      # Its aliases that are no shell command (_git_alias_once), now that the
      # launch knows whether it holds the config read-only: not one that is a
      # link, nor in a directory docker cannot be handed.
      if [[ "$kind" == dir ]]; then
        x=1; if [[ -z "$ok" || -L "$g/config" || -L "$g/config.worktree" ]]; then x=""; fi
        _git_alias_once "$g" "$at" "$gident" "$x" "$arep" "$awt" ${acf[@]+"${acf[@]}"}
      fi
      if [[ -z "$ok" ]]; then continue; fi
      gn=$((gn + 1))
      for k2 in ${psrc[@]+"${!psrc[@]}"}; do
        seen[${pdst[k2]}]=1; pinned[${pdst[k2]}]=1
        _bind_mount_arg mf mv "${psrc[k2]}" "${pdst[k2]}" rw
        _ro+=("$mf" "$mv"); _vrfy+=("${psrc[k2]}" "${pdst[k2]}")
      done
      what=""
      for f in "${gro[@]}"; do
        x="$dst${f#"$src"}"
        # Once: a place bound read-only already (a nested repository's own, as a
        # push hooks' directory) is not bound again, which docker refuses as a
        # --mount.
        if [[ -n "${rodone[$x]:-}" ]]; then continue; fi
        rodone[$x]=1
        # In a copy the container gets the settings and hooks that were made for it. The
        # copy's own stay what is judged here: those are what the host's git reads.
        own="$f"; if [[ -n "${_launch_set:-}" && -n "${_copied_files[$f]:-}" ]]; then own="${_copied_files[$f]}"; fi
        _bind_mount_arg mf mv "$own" "$x" ro
        _ro+=("$mf" "$mv"); _vrfy+=("$own" "$x")
        seen[$x]=1; ro_dsts+=("$x"); ro_srcs+=("$f")
        if [[ "$kind" != unr ]]; then
          if [[ -d "$f" ]]; then _ro_links_check[$f]="hooks"; else _ro_links_check[$f]="file"; fi
        fi
        [[ -d "$f" ]] || launcher_ro_files+=("$f")
        if [[ "$f" != "$g" ]]; then what+="${what:+, }${f##*/}"; fi
      done
      if [[ "$kind" == unr && -x "$g" ]]; then
        # Searchable but not listable: git still opens what is inside by name, and
        # what is inside cannot be checked for a FIFO the agent writes through the
        # read-only bind (review of 56c91c4, HIGH; G66). Refused, whoever owns it:
        # binding another user's whole needed its config proved inert, and each
        # review found another way it was not — exec keys, sendemail recipients,
        # a remote URL naming a repository the agent makes (GIT-13; the user's
        # choice, reviews of the batch 10 branch).
        printf 'ERROR: %s can be searched but not listed by you, so what your host'\''s git reads in\n' "$(_term "$g")" >&2
        printf '       it cannot be checked; refusing the launch.\n' >&2
        _unlistable_hint "$g" '       ' "$uid"
        exit 1
      fi
      if [[ "$kind" == unr ]]; then
        printf 'WARNING: %s cannot be listed by you, so what it holds cannot be\n' "$(_term "$g")" >&2
        printf '         protected one by one; it is mounted read-only whole at %s.\n' "$(_term "$at")" >&2
        _unlistable_hint "$g" '         ' "$uid"
      elif [[ "$kind" == file ]]; then
        printf 'READ-ONLY: %s  (names the git directory your host'\''s git uses here)\n' "$(_term "$at")" >&2
        gfprot[$g]=1
        # Kept in the record, for the next launch's scan to take when no index
        # leads to it any more (GIT-105; G321).
        _git_report_record "$g" file "${_git_launch_seen[$g]:-}"
      else
        x="what your host's git runs; change them on the host, while no container has this folder"
        if [[ -n "${_launch_set:-}" && -n "${_copied_whose[$g]:-}" ]]; then x="settings and hooks as $(_term "${_copied_whose[$g]}") had them when this copy was made"; fi
        printf 'READ-ONLY: %s: %s  (%s)\n' "$(_term "$at")" "$(_term "$what")" "$x" >&2
        pgd+=("$g"); pga+=("$at"); pgc+=("$cfg"); gpv[$at]=1
      fi
    done
  done
  # What is left of the settings and hooks made for the container of a copy: all of them
  # where the copy is mounted read-only whole, which has no overlay above. In a writable one
  # each has come by there, and what is on the way to it is pinned.
  if [[ -n "${_launch_set:-}" ]]; then
    for (( i = 0; i < ${#_copied_lines[@]}; i += 3 )); do
      f="${_copied_to[${_copied_lines[i]}]}"; own="${_copied_lines[i+2]}"
      for k in ${hsrc[@]+"${!hsrc[@]}"}; do
        x="${hdst[k]}/.git/${_copied_lines[i+1]}"
        [[ "${hsrc[k]}" == "$f" && -z "${rodone[$x]:-}" ]] || continue
        for w in ${bdst[@]+"${bdst[@]}"}; do
          [[ "$w" == "${hdst[k]}" ]] || continue
          printf 'ERROR: %s is not among what this launch holds read-only, so the\n' "$(_term "$f/.git/${_copied_lines[i+1]}")" >&2
          printf '       agent could write what your host'\''s git reads there; refusing the launch.\n' >&2
          _launch_copies_another
          exit 1
        done
        _bind_mount_arg mf mv "$own" "$x" ro
        _ro+=("$mf" "$mv"); _vrfy+=("$own" "$x")
      done
    done
    # And those of a copy in a volume, which is no folder that could be looked at here.
    what=""
    for (( i = 0; i + 1 < ${#_vol_ro[@]}; i += 2 )); do
      _bind_mount_arg mf mv "${_vol_ro[i]}" "${_vol_ro[i+1]}" ro
      _ro+=("$mf" "$mv"); _vrfy+=("${_vol_ro[i]}" "${_vol_ro[i+1]}")
      # One line for each git directory, whose own stand one after the other.
      x="${_vol_ro[i+1]}" what+="${what:+, }${_vol_ro[i+1]##*/}"
      w="${_vol_ro[i+3]:-}"; [[ "${w%/*}" != "${x%/*}" ]] || continue
      printf 'READ-ONLY: %s: %s  (settings and hooks as they were when this copy was made)\n' "$(_term "${x%/*}")" "$what" >&2
      what=""
    done
  fi
  # A rebase already stopped in a git directory this launch protects, whose
  # todo holds exec lines or cannot be read: said now too, since the check when
  # the container exits does not run for a launcher that is killed (GAP-15).
  local -a seqrec=()
  local -A seqhad=()
  local seqsum=""
  for k in ${pgd[@]+"${!pgd[@]}"}; do
    [[ -z "${pgo[k]:-}" && -z "${seqhad[${pgd[k]}]:-}" ]] || continue
    seqhad[${pgd[k]}]=1
    _git_seq_exec "${pgd[k]}" x seqsum
    _git_seq_seen[${pgd[k]}]="$x|$seqsum"
    [[ -z "$x" ]] || seqrec+=("$(_term "${pgd[k]}") ($(_term "$x"))")
  done
  _git_seq_warn "" ${seqrec[@]+"${seqrec[@]}"}
  _git_alias_flush
  _git_legacy_flush
  _git_links_launch ${lnkd[@]+"${lnkd[@]}"}
  # The record is what the next launch's scan finds a protected git directory by
  # when a session has cut it from the index that led to it (GIT-105); one this
  # launch could not add to is said, once.
  if [[ -n "$_git_rec_lost" ]]; then
    printf 'WARNING: %s, the record of what launches protect, cannot be kept
' "$(_term "$_git_reported_file")" >&2
    printf '         (%s). The next launch names again what this one named, and does not find a
' "$_git_rec_lost" >&2
    printf '         git directory a session cuts from the index that led to it (a submodule under vendor/
' >&2
    printf '         or node_modules/ dropped from its repository'\''s index): its config and hooks are then
' >&2
    printf '         writable. Make it a regular file you can write, or remove it.\n' >&2
    _git_rec_lost=""
  fi
  # The git directories a .git file or commondir named in another writable mount:
  # named unless that mount's own view of them is read-only now.
  # Protected means ITS binds were issued (gpv), or it lies under a read-only
  # overlay — never merely that some read-only bind sits inside it, which a
  # repository the agent nests in it provides (review of 4e7da47, HIGH). Each
  # (target, mount) is judged; one is marked done only once named; twenty are
  # named, then a count.
  local -A xm_done=()
  local xv xr xs xn=0 xgw=0
  for k in ${_xm_t[@]+"${!_xm_t[@]}"}; do
    # A .git file the walk up carried here (GIT-55) is no git directory to name;
    # one that could not be bound is named where its bind was refused.
    [[ "${_xm_k[k]:-dir}" == dir ]] || continue
    xv="${bdst[${_xm_j[k]}]}${_xm_t[k]#"${bsrc[${_xm_j[k]}]}"}"
    [[ -z "${xm_done[$xv]:-}" ]] || continue
    xs="${gpv[$xv]:-}"
    if [[ -n "$xs" && -n "${_git_skip_root:-}" && "${_xm_t[k]}" == "$_git_skip_root"/* ]]; then
      xm_done[$xv]=1
      if (( ++xgw <= 5 )); then
        printf 'NOTE: %s names %s, inside the container group'\''s own directories, which this launch\n' "$(_term "${_xm_by[k]}")" "$(_term "${_xm_t[k]}")" >&2
        printf '      protected there: a tool that deletes and re-clones it may fail with Resource busy.\n' >&2
        printf '      If that .git file is not yours, remove it on the host.\n' >&2
      fi
      continue
    fi
    if [[ -z "$xs" ]]; then
      for xr in ${ro_dsts[@]+"${ro_dsts[@]}"}; do
        if [[ "$xv" == "$xr" || "$xv" == "$xr"/* ]]; then xs=1; break; fi
      done
    fi
    [[ -z "$xs" ]] || continue
    xm_done[$xv]=1
    if (( ++xn <= 20 )); then
      printf 'WARNING: %s names %s, a git directory in another writable mount (%s),\n' "$(_term "${_xm_by[k]}")" "$(_term "${_xm_t[k]}")" "$(_term "${bdst[${_xm_j[k]}]}")" >&2
      printf '         which could not be protected there: your host'\''s git reads it. Check it on the host.\n' >&2
    fi
  done
  if (( xn > 20 )); then
    printf 'WARNING: … and %d more git directories in other writable mounts could not be protected.\n' "$((xn - 20))" >&2
  fi
  if (( xgw > 5 )); then
    printf 'NOTE: … and %d more in the container group'\''s own directories.\n' "$((xgw - 5))" >&2
  fi
  if (( _gdi_warned > 5 )); then
    printf 'WARNING: … and %d more commondirs of git directories in other mounts name what this launch cannot protect.\n' "$((_gdi_warned - 5))" >&2
  fi
  # Where git does not run nothing reads a config or an index (GIT-24): what that
  # leaves unchecked is said once, rather than passed over in silence. For a .git
  # file too: with git, the index of the git directory it names is read
  # (re-review of the GIT-24 fix).
  if (( gn > 0 )) && ! _git_usable; then
    printf 'WARNING: git is not installed on this host, is older than 2.18, or does not run, so\n' >&2
    printf '         no git config or index was read for the git directories and .git files\n' >&2
    printf '         protected here (%d): includes, keys that make git run a program, a\n' "$gn" >&2
    printf '         core.hooksPath that leads into a writable mount, and submodule checkouts\n' >&2
    printf '         outside the scan are not checked. Install git 2.18 or later on the host\n' >&2
    printf '         and launch again.\n' >&2
  fi
  if (( gn > 30 )); then
    printf 'NOTE: %d git directories were protected, each with its own bind mounts; that\n' "$gn" >&2
    printf '      adds seconds to every container start on Docker Desktop. Mount narrower\n' >&2
    printf '      directories, or mount the ones you will not change :ro.\n' >&2
  fi

  # A git directory that a .git file in a writable mount names outside every
  # writable mount — a linked worktree's, or a separate git directory, whose
  # checkout alone is mounted — is judged too, and so is its common directory,
  # with no binds of their own: the host's git reads their config, includes and
  # hooks for a command run in the checkout the agent can write. Only those the
  # launch protects, or found under a read-only overlay, were, and with husky's
  # layout under `git worktree` the agent wrote the hooks the host then ran
  # (GIT-44).
  # Git directories only, as git takes them: a planted .git file naming any
  # directory of the host had a file there read as its config. And at most
  # SANDBOX_GIT_MAX: .git files under a read-only overlay count toward nothing
  # else, and the agent can plant thousands (review of the GIT-44 fix).
  # The cap only for those named by .git files the launch did not protect —
  # under a read-only overlay, a planted launcher's — taken in the order found:
  # a protected .git file counts toward SANDBOX_GIT_MAX already, and the
  # repository a mount lies in is one per mount. Taken in hash order, a real
  # repository was cut while planted ones were judged (re-review of the GIT-44
  # fix).
  local -A pgk=()
  local t pass ncap=0
  local -a pgxo=()
  for k in ${pgd[@]+"${!pgd[@]}"}; do pgk[${pgd[k]}]=1; done
  for pass in 1 2; do
  for i in ${_gref_t[@]+"${!_gref_t[@]}"}; do
    t="${_gref_t[i]}"
    if [[ -n "${gfprot[${_gref_d[i]}/.git]:-}" ]] || ! _in_writable "${_gref_d[i]}"; then x=1; else x=2; fi
    [[ "$x" == "$pass" && -z "${pgk[$t]:-}" ]] || continue
    if _in_writable "$t" || ! _is_git_dir "$t"; then continue; fi
    pgk[$t]=1
    if (( pass == 2 )); then
      if (( ${#pgxo[@]} || ncap >= gitmax )); then pgxo+=("$t"); continue; fi
      ncap=$((ncap + 1))
    fi
    ocfg="$t/config"
    if [[ -f "$t/commondir" ]]; then
      cdir=""; _git_ptr_read "$t/commondir" cdir || true
      if [[ -n "$cdir" && "$cdir" != ./ ]]; then
        if _cd_phys ocd "$t" "$cdir"; then
          ocfg="$ocd/config"
          # A common directory is judged with its own config, which git takes
          # for this worktree, whether or not it was listed already as a $t
          # above, with the config ITS commondir names (which git takes for a
          # checkout whose .git names it). One mark for both left the second
          # met unjudged, which hung on the order of the mounts (bugs review
          # GIT-94; G213). Those protected in a writable mount are not judged
          # here at all.
          if [[ -z "${pgk[$ocd|own]:-}" ]] && ! _in_writable "$ocd" && _is_common_dir "$ocd"; then
            pgk[$ocd|own]=1; pgd+=("$ocd"); pga+=("$ocd"); pgc+=("$ocd/config"); pgx[${#pgd[@]}-1]=1
          fi
        else
          ocfg=/nonexistent/ai-launcher-unresolved-commondir/config
        fi
      fi
    fi
    pgd+=("$t"); pga+=("$t"); pgc+=("$ocfg"); pgx[${#pgd[@]}-1]=1
  done
  done
  if (( ${#pgxo[@]} )); then
    printf 'WARNING: .git files under read-only overlays here name more than %d git directories outside\n' "$gitmax" >&2
    printf '         every writable mount (SANDBOX_GIT_MAX); what these hold was not judged:\n' >&2
    for x in "${pgxo[@]:0:5}"; do printf '           %s\n' "$(_term "$x")" >&2; done
    if (( ${#pgxo[@]} > 5 )); then printf '         … and %d more.\n' "$(( ${#pgxo[@]} - 5 ))" >&2; fi
    printf '         Remove the .git files you did not make, or raise SANDBOX_GIT_MAX.\n' >&2
  fi

  # What a protected repository's git runs or reads from OUTSIDE its read-only
  # mounts — judged now that every overlay is decided, so a step into a
  # repository handled later counts as protected. A common directory's before
  # its linked worktrees', whose core.hooksPath its config sets (GIT-44).
  local -a kord=() _hpv_g=() _hpv_v=() _hxv_g=() _hxv_k=() _hxv_v=()
  # Each git directory once, however many mounts' views it was protected in: its
  # walks judge every view anyway, and a second pass spent the launch's budgets
  # again and repeated every NOTE (review of the GIT-51 fix). One under a
  # read-only overlay in any view keeps that view's check of its links, named
  # where it is under the overlay (final review of the GIT-51 fix).
  local -A kseen=() kovr=()
  local kkey
  for k in ${pgd[@]+"${!pgd[@]}"}; do
    kkey="${pgd[k]}|${pgc[k]}|${pgx[k]:-}"
    if [[ -n "${pgo[k]:-}" && -z "${kovr[$kkey]:-}" ]]; then kovr[$kkey]="${pga[k]}"; fi
  done
  for k in ${pgd[@]+"${!pgd[@]}"}; do
    [[ "${pgc[k]}" == "${pgd[k]}/config" ]] || continue
    kkey="${pgd[k]}|${pgc[k]}|${pgx[k]:-}"; [[ -z "${kseen[$kkey]:-}" ]] || continue
    kseen[$kkey]=1; kord+=("$k")
  done
  for k in ${pgd[@]+"${!pgd[@]}"}; do
    [[ "${pgc[k]}" != "${pgd[k]}/config" ]] || continue
    kkey="${pgd[k]}|${pgc[k]}|${pgx[k]:-}"; [[ -z "${kseen[$kkey]:-}" ]] || continue
    kseen[$kkey]=1; kord+=("$k")
  done
  for k in ${kord[@]+"${kord[@]}"}; do
    g="${pgd[k]}"; at="${pga[k]}"; cfg="${pgc[k]}"
    kkey="${pgd[k]}|${pgc[k]}|${pgx[k]:-}"
    # One under a read-only overlay: a link among what git reads by name is read
    # through, and the overlay covers the link, not where it leads. Named whatever
    # it leads to, a link that leads nowhere yet included, as a protected one's
    # is (GIT-37).
    if [[ -n "${kovr[$kkey]:-}" ]]; then
      for f in config config.worktree commondir hooks; do
        if [[ ! -L "$g/$f" ]]; then continue; fi
        printf 'WARNING: %s, under a read-only overlay, is a symlink: what it leads to is what your\n' "$(_term "${kovr[$kkey]}/$f")" >&2
        printf '         host'\''s git reads, and the overlay covers the link, not that. Replace the link\n' >&2
        printf '         on the host with what it names.\n' >&2
      done
    fi
    # One outside every writable mount: a link among them is named where its way
    # out is the agent's to change (GIT-44).
    if [[ -n "${pgx[k]:-}" ]]; then
      for f in config config.worktree commondir hooks; do
        if [[ ! -L "$g/$f" ]]; then continue; fi
        walk=()
        mapfile -d '' -t walk < <(_link_walk "$g/$f")
        if ! _walk_exposed how q w "" ${walk[@]+"${walk[@]}"}; then continue; fi
        printf 'WARNING: %s, outside every writable mount, leads somewhere the agent can change:\n' "$(_term "$g/$f")" >&2
        case "$how" in
          change)  printf '         it can change %s (at %s), which your host'\''s git reads or runs through it.\n' "$(_term "$q")" "$(_term "$w")" >&2 ;;
          linked)  printf '         it can write %s through another name of that file, in %s\n' "$(_term "$q")" "$(_term "$w")" >&2
                   printf '         (on the host, find %s -xdev -samefile %s lists it).\n' "$(_q "$w")" "$(_q "$q")" >&2 ;;
          unsearched) printf '         %s has another name, and %s could not be searched for it in full.\n' "$(_term "$q")" "$(_term "$w")" >&2 ;;
          repoint) printf '         it can repoint %s (at %s), a link on its way.\n' "$(_term "$q")" "$(_term "$w")" >&2 ;;
          replace) printf '         it can replace %s (at %s) with a link; the way steps out of it (..).\n' "$(_term "$q")" "$(_term "$w")" >&2 ;;
          unchecked) if _walk_perproc_step "$q"; then printf '         its way goes through %s, which each process sees as its own: it is resolved\n         where the program that follows it runs, not here, so it is not known to be safe.\n' "$(_term "$q")" >&2
                     else printf '         its way out was not followed to the end (too many steps or links, or a directory you cannot search), so it is not known to be safe.\n' >&2; fi ;;
        esac
        printf '         Your host'\''s git reads it for the checkout mounted here. Replace the link on the host\n' >&2
        printf '         with what it names.\n' >&2
      done
    fi
    # A file the config includes is read as part of it, so it can set anything
    # the config can — core.fsmonitor, core.hooksPath — from wherever it lies.
    # git resolves a relative path from the including file's directory. An
    # included file the agent cannot reach can include one it can, so the chain
    # is followed from every file found safe, to git's own depth of 10; a file
    # the agent can reach is named, not read (tests/test-git-internals-ro-config.sh G29).
    # Bounded per LAUNCH as well as per config: two configs per git directory and
    # up to SANDBOX_GIT_MAX planted git directories made 150 repos take 81 s (review
    # of the batch 1 hotfix; GIT-2). config.worktree whatever the extension says (GIT-81).
    local -A iseen=() hkp=() hkw=() hkr=() hkc=() icnd=() hxr=()
    local -a hcf=() hcfw=() hxf=() hxk=() hxv=() gpo=()
    local hxcut="" hxnew="" hxn=0 e2
    for f in "$g/config" "$g/config.worktree"; do
      # Through a link, for one outside every writable mount: its way out was
      # judged above, and what it leads to is what git reads (review of the
      # GIT-44 fix).
      if [[ ! -f "$f" ]] || { [[ -L "$f" ]] && [[ -z "${pgx[k]:-}" ]]; }; then continue; fi
      # Walked whatever extensions.worktreeConfig says: anything of yours can
      # turn it on while the file stays bound as it is (bugs review GIT-81; G42).
      # While the config git reads extensions from says it is off (the common
      # one, for a linked worktree's git directory, which has none of its own;
      # security review of 1978dff), what it sets is taken as git may not use
      # it, as an includeIf's is: a core.hooksPath there does not stop hooks/,
      # which git then runs, from being walked, and its core.worktree is no
      # checkout to judge from (G201).
      if [[ "$f" == */config.worktree && -f "$cfg" ]] && ! _git_config_bool "$cfg" extensions.worktreeConfig; then icnd[$f]=1; fi
      # An empty one, which every repository now has, sets nothing: not read,
      # which every launch would otherwise do once more for each repository.
      if [[ "$f" == */config.worktree && ! -s "$f" ]]; then continue; fi
      local -a ifile=("$f") idep=(0)
      local ii=0 icur itgt ikey inr=0 ient=0 icut="" icomp
      iseen=()
      ikey="$(_launcher_dev_ino "$f")" && iseen[$ikey]=1
      while (( ii < ${#ifile[@]} )); do
      icur="${ifile[ii]}"; ii=$((ii + 1))
      inc=()
      # At most 1200 entries, as above: a file read in part is cut.
      if [[ -n "${wkc_at[$icur]+x}" ]]; then
        inc=(${wkc[@]+"${wkc[@]:${wkc_at[$icur]}:${wkc_n[$icur]}}"})
        if [[ -n "${wkc_cut[$icur]:-}" ]]; then icut=1; hxcut=1; hkc[$icur]=1; fi
      else
        mapfile -d '' -n 1200 -t inc < <(_git_walk_keys "$icur")
        if (( ${#inc[@]} >= 1200 )); then icut=1; hxcut=1; hkc[$icur]=1; fi
      fi
      hkr[$icur]=1
      hxnew=""; hxn=0; if [[ -z "${hxr[$icur]:-}" ]]; then hxnew=1; hxr[$icur]=1; fi
      for e in ${inc[@]+"${inc[@]}"}; do
        # A key over 256 bytes (an includeIf condition, an alias name) is not
        # split: what it sets is not followed, and the cut WARNING says so (GIT-49).
        # Counted as a key that runs a program, or a planted file of them would
        # be read with no bound (review of the fix).
        if ! _git_kv "$e" ik ip; then
          icut=1
          if (( ++hxn > 1000 || ++ipk > 5000 )); then hxcut=1; ii=${#ifile[@]}; hkc[$icur]=1; break; fi
          continue
        fi
        # A key that runs a program: its value is kept for the check below, once
        # per file, where it names the program by a path (_git_prog; GIT-42). Not
        # counted as an include entry, where each costs a walk: a team's shared
        # config of aliases would cut the include walk. Bounded on their own, a
        # planted config of thousands making every launch slow: past 1000 in a
        # file, or 5000 or 256 K characters of them in a launch, the walk is cut as past
        # 100 include entries (planted repositories doubled a launch's time, in
        # silence; reviews of the fix); at most 50 are kept a git directory,
        # past which the check below says so.
        case "$ik" in
          include.path|includeif.*.path|core.hookspath|core.worktree) ;;
          *)
            if (( ++hxn > 1000 || ++ipk > 5000 || (ipb += ${#ip}) > 262144 )); then icut=1; hxcut=1; ii=${#ifile[@]}; hkc[$icur]=1; break; fi
            if [[ -n "$hxnew" ]] && _git_prog "$ik" "$ip" gpo; then
              for e2 in "${gpo[@]}"; do
                if (( ${#hxv[@]} >= 50 )); then hxcut=1; break; fi
                hxf+=("$icur"); hxk+=("$ik"); hxv+=("$e2")
              done
            fi
            continue ;;
        esac
        # Entries, not only files: each costs a walk, and one config can hold
        # thousands (re-review of c0d48d9; G38). core.hooksPath and core.worktree
        # count too: thousands of them in a planted config cost a launch seconds
        # (re-review of the GIT-35 fix).
        # The launch's budget counts only what is walked: empty and oversized values
        # cost nothing, and planted repositories spent it on them, cutting the walk
        # of every later config (GIT-19; G72). They still count per config.
        # Cut, the file's core keys are read for the check below by git, not lost (hkc).
        if (( ++ient > 100 )); then icut=1; ii=${#ifile[@]}; hkc[$icur]=1; break; fi
        # The last of each in this file, for the core.hooksPath check below.
        case "$ik" in
          core.hookspath) hkp[$icur]="$ip"; continue ;;
          core.worktree) hkw[$icur]="$ip"; continue ;;
        esac
        if [[ -z "$ip" ]]; then continue; fi
        # A value git cannot open (longer than PATH_MAX) includes nothing. One with
        # hundreds of components is not walked step by step — _path_walk is
        # quadratic in them (100 such entries took 54 s) — and is left unchecked,
        # which the cut WARNING says.
        if (( ${#ip} > 4096 )); then continue; fi
        if (( ++ients > 1000 )); then icut=1; ii=${#ifile[@]}; hkc[$icur]=1; break; fi
        icomp="${ip//[!\/]/}"
        if (( ${#icomp} > 128 )); then icut=1; continue; fi
        # shellcheck disable=SC2088  # '~/'* matches a LITERAL leading ~/ in the config value, expanded by hand
        case "$ip" in '~/'*) ip="$HOME/${ip#\~/}" ;; esac
        walk=()
        _cd_phys ib "${icur%/*}" || ib=""
        mapfile -d '' -t walk < <(_path_walk "$ib" "$ip")
        if ! _walk_exposed how q w "" ${walk[@]+"${walk[@]}"}; then
          if [[ "$ip" == /* ]]; then itgt="$ip"; else itgt="${icur%/*}/$ip"; fi
          if [[ -f "$itgt" ]] && (( idep[ii - 1] < 10 )) && ikey="$(_launcher_dev_ino "$itgt")" \
             && [[ -z "${iseen[$ikey]:-}" ]]; then
            iseen[$ikey]=1
            if (( inr >= 20 || ireads >= 1000 )); then
              icut=1
            else
              inr=$((inr + 1)); ireads=$((ireads + 1))
              ifile+=("$itgt"); idep+=("$((idep[ii - 1] + 1))")
              # Read only when its condition holds, or reached through one that is.
              if _like "$ik" 'includeif.*' || [[ -n "${icnd[$icur]:-}" ]]; then icnd[$itgt]=1; fi
            fi
          fi
          continue
        fi
        if [[ "$icur" == "$f" ]]; then
          printf 'WARNING: %s includes %s (%s), which the agent can redirect:\n' "$(_q "$at/${f##*/}")" "$(_q "$ip")" "$(_term "$ik")" >&2
        else
          printf 'WARNING: %s includes %s (%s in %s), which the agent can redirect:\n' "$(_q "$at/${f##*/}")" "$(_q "$ip")" "$(_term "$ik")" "$(_q "$icur")" >&2
        fi
        case "$how" in
          change)  printf '         it can write %s (at %s), which git reads as part of that config.\n' "$(_term "$q")" "$(_term "$w")" >&2 ;;
          linked)  printf '         it can write %s through another name of that file, in %s\n' "$(_term "$q")" "$(_term "$w")" >&2
                   printf '         (on the host, find %s -xdev -samefile %s lists it); git reads it as part of that config.\n' "$(_q "$w")" "$(_q "$q")" >&2 ;;
          unsearched) printf '         %s has another name, and %s could not be searched for it in full.\n' "$(_term "$q")" "$(_term "$w")" >&2 ;;
          repoint) printf '         it can repoint %s (at %s), a link on its way.\n' "$(_term "$q")" "$(_term "$w")" >&2 ;;
          replace) printf '         it can replace %s (at %s) with a link; the way steps out of it (..).\n' "$(_term "$q")" "$(_term "$w")" >&2 ;;
          unchecked) if _walk_perproc_step "$q"; then printf '         its way goes through %s, which each process sees as its own: it is resolved\n         where the program that follows it runs, not here, so it is not known to be safe.\n' "$(_term "$q")" >&2
                     else printf '         its way out was not followed to the end (too many steps or links, or a directory you cannot search), so it is not known to be safe.\n' >&2; fi ;;
        esac
        printf '         It can set what your host'\''s git runs. Move what it sets into %s on the host.\n' "${f##*/}" >&2
      done
      done
      # What git reads core.hooksPath from, below: this file and those it
      # includes that the agent cannot reach (one it can is named above).
      hcf+=("${ifile[@]}")
      if [[ "$f" == "$g/config.worktree" ]]; then hcfw+=("${ifile[@]}"); fi
      if [[ -n "$icut" ]]; then
        printf 'WARNING: not every include of %s was followed (100 entries, 1000 keys that run a program and 20 files per config; 1000 entries and files, and 5000 such keys of 256 K characters in all, per launch; keys of 256 characters; 128 path components);\n' "$(_q "$at/${f##*/}")" >&2
        printf '         what the rest set was not checked. Review them, with no git: cat -v %s, and each file that it includes\n' "$(_q "$f")" >&2
      fi
    done

    # Hooks run from a directory core.hooksPath names are project files the
    # overlay leaves writable — and hook managers keep the scripts they run
    # gitignored (husky's .husky/_), so a change need not show in git status.
    # The key is read where git reads it: the config, the files it includes that
    # the agent cannot reach, and config.worktree, whatever the extension says — the
    # files the include walk above read, which gave their keys too — the last
    # value of each, since git takes the last of them all. A relative one is
    # judged from each worktree git may run hooks in: where the .git lies, and
    # its core.worktree. The whole way is walked as an include's is — the way to
    # the core.worktree too: a link on it the agent can repoint, or a directory a
    # `..` steps out of that it can swap, sends git to hooks of its choosing;
    # resolved through them, a husky .husky/_ the agent had made a link to any
    # directory of the host was silent (GIT-35), and so was a submodule's
    # worktree made one (review of the fix). Every way is judged before any is
    # skipped as named.
    local b v y hd hwd hx hcond="" hopt="" hcut="" hkcut=""
    local -a hps=() hpx=() hwds=() hb=() hbd=() hbp=() wd=() wp=() wk=()
    local -A hseen=()
    local -a hfl=()
    if [[ "$cfg" == "$g/config" ]]; then
      hfl=("$cfg" ${hcf[@]+"${hcf[@]}"})
    else
      # A linked worktree's git directory: git takes core.hooksPath from the
      # common config, whose own judging collected what it and its includes
      # set (and judged it from the common config's core.worktree, and walked
      # the common hooks/ it runs), and from this one's config.worktree, its
      # values taken as git may not use them while the extension is off
      # (GIT-81) — never from a config of its own (GIT-44).
      hfl=(${hcfw[@]+"${hcfw[@]}"})
      for i in ${_hpv_g[@]+"${!_hpv_g[@]}"}; do
        [[ "${_hpv_g[i]}" == "${cfg%/config}" ]] || continue
        v="${_hpv_v[i]}"
        # Only one relative to a checkout: an absolute one, or one not judged, is
        # the same from every worktree, and was named once per worktree
        # (re-review of the GIT-44 fix).
        # (A :(optional) one stays: to a git older than 2.52 it is relative.)
        case "$v" in /*|'~'*|'%(prefix)/'*) continue ;; esac
        if [[ -z "${hseen[v:$v]:-}" ]]; then hseen[v:$v]=1; hps+=("$v"); fi
      done
    fi
    if (( ${#hfl[@]} )); then
      for f in "${hfl[@]}"; do
        [[ -z "${hseen[f:$f]:-}" ]] || continue
        hseen[f:$f]=1
        # core.worktree from the config and config.worktree alone: git never
        # takes it from a file they include (re-review of the GIT-35 fix), nor
        # from config.worktree while the extension is off: taken as a checkout,
        # it hid that a linked worktree's is not known (review of the GIT-81 plan).
        x=""; y=""
        if [[ "$f" == "$g/config" ]] || [[ "$f" == "$g/config.worktree" && -z "${icnd[$f]:-}" ]]; then y=1; fi
        if [[ -n "${hkr[$f]:-}" && -z "${hkc[$f]:-}" ]]; then
          v="${hkp[$f]:-}"
          if [[ -n "$y" ]]; then x="${hkw[$f]:-}"; fi
        else
          # Not read by the walk: a config that is a link, or one past a cut.
          _git_config_get v "$f" core.hooksPath || v=""
          if [[ -n "$y" ]]; then _git_config_get x "$f" core.worktree || x=""; fi
        fi
        if [[ -n "$v" ]]; then
          # From an includeIf, git may not use it, and run what hooks/ holds.
          if [[ -n "${icnd[$f]:-}" ]]; then hcond=1; fi
          if [[ -z "${hseen[v:$v]:-}" ]]; then hseen[v:$v]=1; hps+=("$v"); fi
        fi
        if [[ -n "$x" ]]; then _git_wt_perproc "$g" "$x" "$f"; fi
        if [[ -n "$x" && -z "${hseen[w:$x]:-}" ]]; then hseen[w:$x]=1; hb+=("$x"); fi
      done
    fi
    # For its linked worktrees, which take them from this config.
    if [[ "$cfg" == "$g/config" ]]; then
      for v in ${hps[@]+"${hps[@]}"}; do _hpv_g+=("$g"); _hpv_v+=("$v"); done
    fi
    # Each base: a directory, and what goes before the value when walked from it.
    # Where the .git lies, each checkout whose .git file names this git
    # directory, a linked worktree's own (gitdir), and each core.worktree.
    if _like "$g" '*/.git'; then hbd+=("${g%/*}"); hbp+=(""); hseen[r:${g%/*}]=1; fi
    for i in ${_gref_i[$g]:-}; do
      [[ -z "${hseen[r:${_gref_d[i]}]:-}" ]] || continue
      hseen[r:${_gref_d[i]}]=1; hbd+=("${_gref_d[i]}"); hbp+=("")
    done
    # Relative too, as git 2.48 and later can write it (worktree.useRelativePaths):
    # from this directory (review of the GIT-44 fix).
    if [[ "$cfg" != "$g/config" && -f "$g/gitdir" ]]; then
      x=""; _git_ptr_read "$g/gitdir" x gitdir || x=""
      if _like "$x" '*/.git'; then x="${x%/*}"; fi
      # One that does not exist — deleted and never pruned, or made in a container
      # with /workspace paths — is judged from where it would be: in a writable
      # mount the agent can make it; elsewhere git runs nothing there. Not named
      # as unknown on every launch (final review of the GIT-46 fix).
      if [[ -n "$x" ]]; then
        y="$x"
        if ! _cd_phys x "$g" "$y"; then
          [[ "$y" == /* ]] || y="$g/$y"
          y="$(_lex_norm "$y")"; _canon_lex x "$y"
        fi
        if [[ -n "$x" && -z "${hseen[r:$x]:-}" ]]; then hseen[r:$x]=1; hbd+=("$x"); hbp+=(""); fi
      fi
    fi
    for x in ${hb[@]+"${hb[@]}"}; do hbd+=("$g"); hbp+=("$x/"); done
    # And the git directory itself, where git runs every hook of a bare
    # repository and the push hooks (pre-receive, update, post-receive, …) of a
    # non-bare one and of a linked worktree (measured, git 2.56): one inside it
    # was made and bound read-only above, one that climbs out is judged here,
    # and its NOTE says it is for a push (GIT-45). A linked worktree whose
    # checkout this launch does not know is still named as such.
    local hnowt="" hpush=-1 ck
    if (( ! ${#hbd[@]} )) && [[ "$cfg" != "$g/config" ]]; then hnowt=1; fi
    if [[ -z "${hseen[r:$g]:-}" ]]; then hseen[r:$g]=1; hpush=${#hbd[@]}; hbd+=("$g"); hbp+=(""); fi
    # :(optional) is taken off by git 2.52 and later, which run hooks/ where the
    # rest does not exist (review of the GIT-35 fix); an older git, Ubuntu
    # 24.04's 2.43 among them, reads it as part of a relative path, which the
    # agent can make (re-review). Both readings are judged, whatever the git:
    # a host can hold two (macOS's /usr/bin/git beside Homebrew's), and the one
    # the launcher asks need not be the one that runs the hooks (third review).
    for v in ${hps[@]+"${hps[@]}"}; do
      [[ "$v" == ':(optional)'* ]] || continue
      hopt=1
      x="${v#:(optional)}"
      if [[ -n "$x" && -z "${hseen[v:$x]:-}" ]]; then hseen[v:$x]=1; hpx+=("$x"); fi
    done
    hps+=(${hpx[@]+"${hpx[@]}"})
    for v in ${hps[@]+"${hps[@]}"}; do
      [[ -n "$v" ]] || continue
      # As for an include: one git cannot open runs nothing (longer than PATH_MAX).
      if (( ${#v} > 4096 )); then continue; fi
      wd=(); wp=(); wk=()
      # shellcheck disable=SC2088  # '~/'* matches a LITERAL leading ~/ in the config value, expanded by hand
      case "$v" in
        /*) wd=(/); wp=("$v"); wk=("") ;;
        '~/'*) wd=(/); wp=("$HOME/${v#\~/}"); wk=("") ;;
        '~'*|'%(prefix)/'*)
          printf 'NOTE: %s takes its git hooks from %s (core.hooksPath), which the launcher does not expand\n' "$(_term "$at")" "$(_term "$v")" >&2
          printf '      (~user/, %%(prefix)/), so it is not judged. Check them before a git commit on the host.\n' >&2
          continue ;;
        *)
          # A linked worktree whose checkout this launch does not know: not judged,
          # and said so (automated security review of c6316af; GIT-46).
          if [[ -n "$hnowt" ]]; then
            printf 'NOTE: %s takes its git hooks from %s (core.hooksPath) relative to a checkout this launch\n' "$(_term "$at")" "$(_term "$v")" >&2
            printf '      does not know, so they are not judged. Check them before a git commit there.\n' >&2
          fi
          for i in "${!hbd[@]}"; do
            wd+=("${hbd[i]}"); wp+=("${hbp[i]}$v")
            if (( i == hpush )); then wk+=(push); else wk+=(""); fi
          done ;;
      esac
      for i in "${!wd[@]}"; do
        # Each walk counts in the launch's budget, which the include walk spends
        # too: the values times the worktrees took a planted repository's launch
        # from 0.9 s to 64 s (re-review of the GIT-35 fix). One with hundreds of
        # components is not walked step by step, as for an include, and named once.
        if (( ++ients > 1000 )); then hcut=1; break 2; fi
        ck='Check them before a git commit on the host.'
        if [[ "${wk[i]:-}" == push ]]; then ck='git runs them for a push into the repository: check them before one on the host.'; fi
        x="${wp[i]//[!\/]/}"
        if (( ${#x} > 128 )); then
          [[ -z "${hseen[u:$v]:-}" ]] || continue
          hseen[u:$v]=1
          printf 'NOTE: %s takes its git hooks from %s (core.hooksPath), whose way has too many\n' "$(_term "$at")" "$(_term "$v")" >&2
          printf '      components to follow, so it is not known to be safe. Check them before a git commit on the host.\n' >&2
          continue
        fi
        walk=()
        mapfile -d '' -t walk < <(_path_walk "${wd[i]}" "${wp[i]}")
        hd=""
        for x in ${walk[@]+"${walk[@]}"}; do [[ "$x" != =* ]] || hd="${x#=}"; done
        if ! _walk_exposed how q w "" ${walk[@]+"${walk[@]}"}; then
          if [[ -n "$hd" && -z "${hseen[h:$hd]:-}" ]]; then hseen[h:$hd]=1; hwds+=("$hd"); fi
          continue
        fi
        if [[ "$how" == change ]]; then
          [[ -z "${hseen[c:$w]:-}" ]] || continue
          hseen[c:$w]=1
          printf 'NOTE: %s runs its git hooks from %s (core.hooksPath), which the agent\n' "$(_term "$at")" "$(_term "$w")" >&2
          printf '      can change; hook managers keep those scripts gitignored (husky'\''s .husky/_),\n' >&2
          printf '      so a change need not show in git status. %s\n' "$ck" >&2
          continue
        fi
        # Where they are, as the agent sees it where a mount holds it.
        x="${hd:-${wp[i]}}"
        for b in ${bsrc[@]+"${!bsrc[@]}"}; do
          if [[ -n "$hd" && ( "$hd" == "${bsrc[b]}" || "$hd" == "${bsrc[b]}"/* ) ]]; then x="${bdst[b]}${hd#"${bsrc[b]}"}"; break; fi
        done
        # Once per value where the way was not followed to the end, whatever the base.
        if [[ "$how" == unchecked ]]; then x="$v"; if ! _walk_perproc_step "$q"; then q=""; fi; fi
        [[ -z "${hseen[o:$how:$q:$x]:-}" ]] || continue
        hseen[o:$how:$q:$x]=1
        printf 'NOTE: %s runs its git hooks from %s (core.hooksPath), and the agent can change the way there:\n' "$(_term "$at")" "$(_term "$x")" >&2
        case "$how" in
          repoint) printf '      it can repoint %s (at %s), a link on its way.\n' "$(_term "$q")" "$(_term "$w")" >&2 ;;
          replace) printf '      it can replace %s (at %s) with a link; the way steps out of it (..).\n' "$(_term "$q")" "$(_term "$w")" >&2 ;;
          unchecked) if _walk_perproc_step "$q"; then printf '      its way goes through %s, which each process sees as its own: it is resolved\n      where the program that follows it runs, not here, so it is not known to be safe.\n' "$(_term "$q")" >&2
                     else printf '      its way was not followed to the end (too many steps or links, or a directory you cannot search), so it is not known to be safe.\n' >&2; fi ;;
          *) printf '      it can change %s.\n' "$(_term "$q")" >&2 ;;
        esac
        printf '      %s\n' "$ck" >&2
      done
    done
    if [[ -n "$hcut" ]]; then
      printf 'WARNING: not every core.hooksPath of %s was judged (1000 ways per launch, with its includes);\n' "$(_q "$at")" >&2
      printf '         check its hooks before a git commit on the host: core.hooksPath in %s and in what that includes\n' "$(_q "$cfg")" >&2
    fi
    # A program a key in these files has the host's git run (core.fsmonitor, a
    # filter, a diff driver, a credential helper, a `!` alias, …), named by a
    # path (_git_prog): one the agent can change, or reach by a way it can
    # change, is named, as a core.hooksPath is (bugs review GIT-42). The files
    # are those core.hooksPath is read from, and a linked worktree's takes the
    # common config's relative ones from its own checkout, since git runs them
    # from the worktree's top. A relative one is judged from each checkout, and
    # from the git directory itself only in a bare repository, where git runs
    # them. Every way counts in the launch's budget.
    # Entries are typed (_git_prog): p: a path, u: one not followed. A linked
    # worktree takes the common config's relative paths, never what the main
    # worktree's config.worktree sets, which git applies to it alone (review).
    local -a hxq=() hxp=()
    local -A hxwt=()
    for f in ${hcfw[@]+"${hcfw[@]}"}; do hxwt[$f]=1; done
    for f in ${hfl[@]+"${hfl[@]}"}; do
      for i in ${hxf[@]+"${!hxf[@]}"}; do
        [[ "${hxf[i]}" == "$f" && -z "${hseen[p:${hxk[i]}:${hxv[i]}]:-}" ]] || continue
        hseen[p:${hxk[i]}:${hxv[i]}]=1; hxq+=("${hxk[i]}"); hxp+=("${hxv[i]}")
        if [[ "$cfg" == "$g/config" && -z "${hxwt[$f]:-}" ]]; then
          case "${hxv[i]}" in p:/*|'p:~'*|u:*) ;; *) _hxv_g+=("$g"); _hxv_k+=("${hxk[i]}"); _hxv_v+=("${hxv[i]}") ;; esac
        fi
      done
    done
    if [[ "$cfg" != "$g/config" ]]; then
      for i in ${_hxv_g[@]+"${!_hxv_g[@]}"}; do
        [[ "${_hxv_g[i]}" == "${cfg%/config}" ]] || continue
        [[ -z "${hseen[p:${_hxv_k[i]}:${_hxv_v[i]}]:-}" ]] || continue
        hseen[p:${_hxv_k[i]}:${_hxv_v[i]}]=1; hxq+=("${_hxv_k[i]}"); hxp+=("${_hxv_v[i]}")
      done
    fi
    for i in ${hxp[@]+"${!hxp[@]}"}; do
      v="${hxp[i]#?:}"
      if (( ${#v} > 4096 )); then continue; fi
      wd=(); wp=()
      # One the launcher cannot follow — a shell expansion or command, ~user/ —
      # is named so, once, never judged where it is not (review of the fix).
      # So is a relative one where this launch knows no checkout (as for a
      # core.hooksPath; GIT-46): git never runs it from the git directory.
      # shellcheck disable=SC2088  # '~/'* matches a LITERAL leading ~/ in the config value, expanded by hand
      case "${hxp[i]}" in
        # The key and why, never the value: a credential helper's can hold a
        # token (review of the fix).
        u:*)
          [[ -z "${hseen[n:${hxq[i]}:$v]:-}" ]] || continue
          hseen[n:${hxq[i]}:$v]=1
          printf 'NOTE: %s has your host'\''s git run a command (%s) the launcher does not follow\n' "$(_term "$at")" "$(_term "$(_git_key_shown "${hxq[i]}")")" >&2
          printf '      (%s), so it is not judged. Check it before a git command on the host runs it.\n' "$(_term "$v")" >&2
          continue ;;
        'p:~'[!/]*)
          [[ -z "${hseen[n:${hxq[i]}:$v]:-}" ]] || continue
          hseen[n:${hxq[i]}:$v]=1
          printf 'NOTE: %s has your host'\''s git run %s (%s), which the launcher does not expand\n' "$(_term "$at")" "$(_term "$v")" "$(_term "$(_git_key_shown "${hxq[i]}")")" >&2
          printf '      (~user/), so it is not judged. Check it before a git command on the host runs it.\n' >&2
          continue ;;
        p:/*) wd=(/); wp=("$v") ;;
        'p:~/'*) wd=(/); wp=("$HOME/${v#\~/}") ;;
        *)
          if [[ -n "$hnowt" ]]; then
            [[ -z "${hseen[n:${hxq[i]}:$v]:-}" ]] || continue
            hseen[n:${hxq[i]}:$v]=1
            printf 'NOTE: %s has your host'\''s git run %s (%s) relative to a checkout this launch\n' "$(_term "$at")" "$(_term "$v")" "$(_term "$(_git_key_shown "${hxq[i]}")")" >&2
            printf '      does not know, so it is not judged. Check it before a git command there runs it.\n' >&2
            continue
          fi
          for j in "${!hbd[@]}"; do
            if (( j == hpush && ${#hbd[@]} > 1 )); then continue; fi
            wd+=("${hbd[j]}"); wp+=("${hbp[j]}$v")
          done ;;
      esac
      for j in "${!wd[@]}"; do
        if (( ++ients > 1000 )); then hxcut=1; break 2; fi
        x="${wp[j]//[!\/]/}"
        if (( ${#x} > 128 )); then how=unchecked; q=""; w=""; hd=""
        else
          walk=()
          mapfile -d '' -t walk < <(_path_walk "${wd[j]}" "${wp[j]}")
          hd=""
          for x in ${walk[@]+"${walk[@]}"}; do [[ "$x" != =* ]] || hd="${x#=}"; done
          _walk_exposed how q w "" ${walk[@]+"${walk[@]}"} || continue
        fi
        # The program, as the agent sees it where a mount holds it.
        x="${hd:-$v}"
        for b in ${bsrc[@]+"${!bsrc[@]}"}; do
          if [[ -n "$hd" && ( "$hd" == "${bsrc[b]}" || "$hd" == "${bsrc[b]}"/* ) ]]; then x="${bdst[b]}${hd#"${bsrc[b]}"}"; break; fi
        done
        if [[ "$how" == unchecked ]]; then x="$v"; if ! _walk_perproc_step "$q"; then q=""; fi; fi
        [[ -z "${hseen[x:${hxq[i]}:$how:$q:$x]:-}" ]] || continue
        hseen[x:${hxq[i]}:$how:$q:$x]=1
        printf 'NOTE: %s has your host'\''s git run %s (%s), which leads somewhere the agent can change:\n' "$(_term "$at")" "$(_term "$x")" "$(_term "$(_git_key_shown "${hxq[i]}")")" >&2
        case "$how" in
          change)  printf '      it can change %s (at %s).\n' "$(_term "$q")" "$(_term "$w")" >&2 ;;
          linked)  printf '      it can write %s through another name of that file, in %s\n' "$(_term "$q")" "$(_term "$w")" >&2
                   printf '      (on the host, find %s -xdev -samefile %s lists it).\n' "$(_q "$w")" "$(_q "$q")" >&2 ;;
          unsearched) printf '      %s has another name, and %s could not be searched for it in full.\n' "$(_term "$q")" "$(_term "$w")" >&2 ;;
          repoint) printf '      it can repoint %s (at %s), a link on its way.\n' "$(_term "$q")" "$(_term "$w")" >&2 ;;
          replace) printf '      it can replace %s (at %s) with a link; the way steps out of it (..).\n' "$(_term "$q")" "$(_term "$w")" >&2 ;;
          unchecked) if _walk_perproc_step "$q"; then printf '      its way goes through %s, which each process sees as its own: it is resolved\n      where the program that follows it runs, not here, so it is not known to be safe.\n' "$(_term "$q")" >&2
                     else printf '      its way was not followed to the end (too many steps, links or components), so it is not known to be safe.\n' >&2; fi ;;
        esac
        printf '      Check it before a git command on the host runs it.\n' >&2
      done
    done
    if [[ -n "$hxcut" ]]; then
      printf 'WARNING: not every program the git config of %s has git run was judged (50 a git\n' "$(_q "$at")" >&2
      printf '         directory, 1000 ways per launch with its includes and hooks). Review them, with no git:\n' >&2
      printf '         cat -v %s, and each file that it includes\n' "$(_q "$cfg")" >&2
    fi
    # hooks/ where git may run it: no core.hooksPath, one an includeIf may not
    # apply, or one git falls back from (:(optional)).
    if (( ! ${#hps[@]} )) || [[ -n "$hcond$hopt" ]]; then
      if [[ -d "$g/hooks" && -z "${hseen[h:$g/hooks]:-}" ]] && { [[ ! -L "$g/hooks" ]] || [[ -n "${pgx[k]:-}" ]]; }; then hwds+=("$g/hooks"); fi
    fi
    # A hook that is a link: hooks/ is read-only, but the link's way out need
    # not be. Pointing hooks at scripts the project tracks is a common setup,
    # hence a NOTE. Only the names git runs are looked at, so the count is
    # bounded whatever hooks/ was filled with before it was protected. In a
    # directory core.hooksPath names whose way the agent cannot change, a hook
    # file is walked too: one with another name in a writable mount can be
    # written through it (review of the GIT-39 fix). One in hooks/ with another
    # name refuses the launch (GIT-31).
    # A core.hooksPath directory is walked once a launch, however many
    # repositories name it, and each of its walks counts in the launch's budget:
    # every way judged safe adds one, and planted repositories naming hundreds,
    # each holding the 28 names as long link chains, took a launch from 1.7 s to
    # 161 s, in silence (third review of the GIT-35 fix). hooks/ is a
    # repository's own, bounded by SANDBOX_GIT_MAX, as before.
    for hwd in ${hwds[@]+"${hwds[@]}"}; do
      [[ -d "$hwd" ]] || continue
      # hooks/ of one outside every writable mount, bound by nothing, is walked as
      # a core.hooksPath directory is: files too, once, counted.
      hx=""; if [[ "$hwd" != "$g/hooks" || -n "${pgx[k]:-}" ]]; then hx=1; fi
      if [[ -n "$hx" ]]; then
        x="$(_launcher_dev_ino "$hwd")" || x="$hwd"
        [[ -z "${hkdone[$x]:-}" ]] || continue
        hkdone[$x]=1
      fi
      for e in "${git_hook_names[@]}"; do
        f="$hwd/$e"
        walk=()
        # Past the budget, only these are skipped: hooks/ is the repository's own,
        # and is walked still (automated security review of fe955c3).
        if [[ -n "$hx" && ( -L "$f" || -f "$f" ) ]] && (( ++ients > 1000 )); then hkcut=1; continue 2; fi
        if [[ -L "$f" ]]; then
          mapfile -d '' -t walk < <(_link_walk "$f")
        elif [[ -n "$hx" && -f "$f" ]]; then
          walk=("=$f")
        else
          continue
        fi
        if ! _walk_exposed how q w "" ${walk[@]+"${walk[@]}"}; then continue; fi
        if [[ "$hwd" == "$g/hooks" ]]; then
          printf 'NOTE: %s/hooks/%s, a hook your host'\''s git runs, is a link the agent can redirect:\n' "$(_term "$at")" "$(_term "$e")" >&2
        else
          printf 'NOTE: %s, a hook your host'\''s git runs for %s (core.hooksPath),\n' "$(_term "$f")" "$(_term "$at")" >&2
          printf '      leads somewhere the agent can change:\n' >&2
        fi
        case "$how" in
          change)  printf '      it can change %s (at %s), which the hook runs.\n' "$(_term "$q")" "$(_term "$w")" >&2 ;;
          linked)  printf '      it can write %s through another name of that file, in %s\n' "$(_term "$q")" "$(_term "$w")" >&2
                   printf '      (on the host, find %s -xdev -samefile %s lists it); the hook runs it.\n' "$(_q "$w")" "$(_q "$q")" >&2 ;;
          unsearched) printf '      %s has another name, and %s could not be searched for it in full.\n' "$(_term "$q")" "$(_term "$w")" >&2 ;;
          repoint) printf '      it can repoint %s (at %s), a link on its way.\n' "$(_term "$q")" "$(_term "$w")" >&2 ;;
          replace) printf '      it can replace %s (at %s) with a link; the way steps out of it (..).\n' "$(_term "$q")" "$(_term "$w")" >&2 ;;
          unchecked) if _walk_perproc_step "$q"; then printf '      its way goes through %s, which each process sees as its own: it is resolved\n      where the program that follows it runs, not here, so it is not known to be safe.\n' "$(_term "$q")" >&2
                     else printf '      its way out was not followed to the end (too many steps or links, or a directory you cannot search), so it is not known to be safe.\n' >&2; fi ;;
        esac
        if [[ -L "$f" ]]; then
          printf '      Check it before a git commit on the host, or replace the link with what it names.\n' >&2
        else
          printf '      Check it before a git commit on the host, or remove its other name.\n' >&2
        fi
      done
    done
    if [[ -n "$hkcut" ]]; then
      printf 'WARNING: not every hook in the hook directories of %s was checked (1000 ways per\n' "$(_q "$at")" >&2
      printf '         launch, with its includes); check them before a git commit on the host.\n' >&2
    fi
  done

  # Symlinks in a launcher whose way out leads somewhere the agent can change.
  # Judged from the container side, now that the overlays are decided: every
  # writable bind that exposes a step on the way is checked, and the step is
  # safe only if each of them puts it under a read-only overlay — or, for a
  # directory a `..` steps out of, makes it a mount point (a mount root, a pin,
  # an overlay root), which cannot be swapped for a link. Scanned: every
  # launcher in play, except one that is itself a writable mount root — it is
  # writable by design, said so with a NOTE, and its links are the agent's to
  # make. Links that sit in a writable bind inside a launcher (an output
  # directory) are the agent's too, so they are not walked; links that point
  # INTO one are. At most 200 links of this launcher, and 200 of all the
  # others between them, so nothing the agent can write makes every later
  # launch slow — it decides how many other launchers there are (T38, T46).
  # The vault's .obsidian too (LNCH-36), with a budget of its own as this
  # launcher has: Obsidian follows a link there to whatever it names.
  local lk pat
  for x in "${scan[@]}" ${obs_l:+"$obs_l"}; do
    lk=launcher
    [[ -z "$obs_l" || "$x" != "$obs_l" ]] || lk=Obsidian
    inner=""
    for i in ${bsrc[@]+"${!bsrc[@]}"}; do
      if [[ "${bsrc[i]}" == "$x" ]]; then inner=1; break; fi
    done
    if [[ -n "$inner" ]]; then continue; fi
    # Past the shared budget, the rest are only named: planted launchers can
    # use it up before a real one is reached, and that must show.
    if [[ "$x" != "$self" && "$lk" != Obsidian ]] && (( no > 200 )); then unchecked+=("$x"); continue; fi
    nl=0
    links=()
    if [[ "$lk" == Obsidian ]]; then
      # Not pruned by name, which passed over a plugin whose id is vendor or
      # node_modules (review of 5297f26): only the node_modules and .git inside
      # a plugin's own folder, which Obsidian never loads, and its own .git,
      # which the git scan judges.
      pat="${x//\\/\\\\}"; pat="${pat//\*/\\*}"; pat="${pat//\?/\\?}"; pat="${pat//\[/\\[}"
      mapfile -d '' -t links < <(find "$x" -maxdepth 6 \
          \( -type d \( \( \( -name node_modules -o -name .git \) -path "$pat/plugins/*/*" \) -o -path "$pat/.git" \) \) -prune \
          -o -type l -print0 2>/dev/null)
    else
      mapfile -d '' -t links < <(find "$x" -maxdepth 6 \
          \( -type d \( -name node_modules -o -name .git -o -name vendor -o -name .venv -o -name target \) \) -prune \
          -o -type l -print0 2>/dev/null)
    fi
    for f in ${links[@]+"${links[@]}"}; do
      inner=""
      for i in ${bsrc[@]+"${!bsrc[@]}"}; do
        if [[ "${bsrc[i]}" == "$x"/* && "$f" == "${bsrc[i]}"/* ]]; then inner=1; break; fi
      done
      if [[ -n "$inner" ]]; then continue; fi
      if [[ "$x" == "$self" || "$lk" == Obsidian ]]; then
        if (( ++nl > 200 )); then
          printf 'NOTE: %s holds more than 200 symlinks; only the first 200 were checked.\n' "$(_term "$x")" >&2
          break
        fi
      elif (( ++no > 200 )); then
        unchecked+=("$x")
        break
      fi
      walk=()
      mapfile -d '' -t walk < <(_link_walk "$f")
      # A step inside this launcher and in no writable bind of its own (an output
      # directory, say) stays home — read-only with the launcher, or the working
      # dir someone is deliberately editing.
      if ! _walk_exposed how q w "$x" ${walk[@]+"${walk[@]}"}; then continue; fi
      printf 'WARNING: %s link %s leads somewhere the agent can change:\n' "$lk" "$(_term "$f")" >&2
      case "$how" in
        change)  printf '         it can change %s (at %s), which the host reads through it.\n' "$(_term "$q")" "$(_term "$w")" >&2 ;;
        linked)  printf '         it can write %s through another name of that file, in %s\n' "$(_term "$q")" "$(_term "$w")" >&2
                 printf '         (on the host, find %s -xdev -samefile %s lists it); the host reads it through the link.\n' "$(_q "$w")" "$(_q "$q")" >&2 ;;
        unsearched) printf '         %s has another name, and %s could not be searched for it in full.\n' "$(_term "$q")" "$(_term "$w")" >&2 ;;
        repoint) printf '         it can repoint %s (at %s), a link on its way.\n' "$(_term "$q")" "$(_term "$w")" >&2 ;;
        replace) printf '         it can replace %s (at %s) with a link; the way steps out of it (..).\n' "$(_term "$q")" "$(_term "$w")" >&2 ;;
        unchecked) if _walk_perproc_step "$q"; then printf '         its way goes through %s, which each process sees as its own: it is resolved\n         where the program that follows it runs, not here, so it is not known to be safe.\n' "$(_term "$q")" >&2
                     else printf '         its way out was not followed to the end (too many steps or links, or a directory you cannot search), so it is not known to be safe.\n' >&2; fi ;;
      esac
      printf '         Replace the link with what it names, or mount that directory :ro.\n' >&2
    done
  done
  if (( ${#unchecked[@]} )); then
    printf 'NOTE: the other launchers the writable mounts expose hold more than 200 symlinks between them;\n' >&2
    printf '      not all the links of these were checked:\n' >&2
    for x in "${unchecked[@]}"; do printf '        %s\n' "$(_q "$x")" >&2; done
  fi
  # A read-only bind is a mount on one name. Where a directory ignores case but
  # the kernel does not (WSL's drvfs: _ci_alias_fs), another spelling of that
  # name, or of any directory on its way below the mount root, is a name of its
  # own that no mount covers, and writable: from a container, .git/CONFIG wrote
  # the host's .git/config, .AI-CONTAINERS/sandbox.sh the launcher, and a pinned
  # directory renamed away (measured on Docker Desktop, platform-issues PLAT-8).
  # Where Windows looks the names up (_win_fs), its 8.3 short names are names of
  # their own as well, in a case-sensitive directory too (AI-CON~1/sandbox.sh
  # wrote through a read-only .ai-containers; automated security review of
  # 1ed3de8), and nothing on Linux lists them, so any name there counts.
  # No bind can close that, so every overlay, pin and file bind is checked, and
  # one that can be reached so refuses the launch (bugs review GIT-41).
  # A mounted host path (a pointer, an EXTRA_MOUNTS entry) is in the same list
  # for its verification (LNCH-27), but it is a mount of its own, not a bind below
  # a writable one: what lies under it is as writable through the outer mount on
  # any filesystem, so it is not judged here (bugs review LNCH-30).
  # The refusal names the bind as what it would be (a pin is a writable mount
  # of its own, not a read-only one), the mount it lies in, as the one whose
  # view holds it, and the ways out that mount has (bugs review LNCH-35).
  local _gw_why _gw_flip _gw_how _gw_j
  local -a _gw_in=()
  for ((k = 0; k < ${#_vrfy[@]}; k += 2)); do
    f="${_vrfy[k]}"
    [[ -z "${_host_verified[$f|${_vrfy[k+1]}]:-}" ]] || continue
    _gw_how="mounted read-only"
    [[ -z "${pinned[${_vrfy[k+1]}]:-}" ]] || _gw_how="pinned in place (a mount of its own)"
    # Every writable mount holding it, as before; the one whose view holds the
    # bind first.
    _gw_in=()
    for _gw_j in ${bsrc[@]+"${!bsrc[@]}"}; do
      if [[ "$f" == "${bsrc[_gw_j]}"/* && "${_vrfy[k+1]}" == "${bdst[_gw_j]}"/* ]]; then _gw_in+=("$_gw_j"); fi
    done
    for _gw_j in ${bsrc[@]+"${!bsrc[@]}"}; do
      if [[ "$f" == "${bsrc[_gw_j]}"/* && "${_vrfy[k+1]}" != "${bdst[_gw_j]}"/* ]]; then _gw_in+=("$_gw_j"); fi
    done
    for i in ${_gw_in[@]+"${_gw_in[@]}"}; do
      p="${bsrc[i]}"; rest="${f#"${bsrc[i]}"/}"
      while [[ -n "$rest" ]]; do
        part="${rest%%/*}"
        if [[ "$rest" == */* ]]; then rest="${rest#*/}"; else rest=""; fi
        _gw_why=""
        if _win_fs "$p"; then _gw_why=win
        elif _ci_name "$p" "$part" && _ci_alias_fs "$p"; then _gw_why=case; fi
        if [[ "$_gw_why" == win ]]; then
          printf 'ERROR: %s would be %s, but %s is on a filesystem where\n' "$(_term "${_vrfy[k+1]}")" "$_gw_how" "$(_term "$p")" >&2
          printf '       Windows looks names up (WSL'"'"'s drvfs under /mnt/<drive>, or SMB): it also reaches\n' >&2
          printf '       %s by its 8.3 short name, and by any other case where the directory ignores\n' "$(_q "$part")" >&2
          printf '       case, names no mount covers, so the agent could write it (bugs review GIT-41).\n' >&2
          printf '       A case-sensitive directory does not close it. Refusing the launch.\n' >&2
          printf '       %s is mounted writable at %s %s.\n' "$(_term "${bsrc[i]}")" "$(_term "${bdst[i]}")" "$(_bind_who "${bdst[i]}")" >&2
          _bind_way_out "${bdst[i]}" Linux
          exit 1
        elif [[ "$_gw_why" == case ]]; then
          _case_flip _gw_flip "$part"
          printf 'ERROR: %s would be %s, but %s ignores case\n' "$(_term "${_vrfy[k+1]}")" "$_gw_how" "$(_term "$p")" >&2
          printf '       and the kernel does not: in it, %s is %s by another name, which no\n' "$(_q "$_gw_flip")" "$(_q "$part")" >&2
          printf '       mount covers, so the agent could write it (bugs review GIT-41). Refusing the launch.\n' >&2
          printf '       %s is mounted writable at %s %s.\n' "$(_term "${bsrc[i]}")" "$(_term "${bdst[i]}")" "$(_bind_who "${bdst[i]}")" >&2
          _bind_way_out "${bdst[i]}" case-sensitive
          exit 1
        fi
        p="$p/$part"
      done
    done
  done
  # A read-only bind does not make a FIFO read-only: the agent can still open one
  # for writing through it, and feed the host's git, or a launcher the host runs,
  # whatever it reads there — reproduced (reviews of 455fa85 and 56c91c4, HIGH;
  # G65-G67). Any FIFO or device in what is bound read-only refuses the launch,
  # as does a directory there that cannot be searched for one.
  # What stays writable inside an overlay — the agent's output directories — is
  # not searched: nothing on the host reads it, and a FIFO or a mode-000
  # directory the agent left there refused every later launch (review of
  # c687370; T50).
  # Handed back for the search again just before docker runs (LNCH-11).
  # Each source once: one overlaid in two mounts' views (GIT-51) was searched
  # twice, both times, out of one time budget (review of the GIT-51 fix).
  local -a ro_once=()
  local -A ro_had=()
  local ro_s
  for ro_s in ${ro_srcs[@]+"${ro_srcs[@]}"}; do
    [[ -z "${ro_had[$ro_s]:-}" ]] || continue
    ro_had[$ro_s]=1; ro_once+=("$ro_s")
  done
  ro_srcs=(${ro_once[@]+"${ro_once[@]}"})
  launcher_ro_dirs=(${ro_srcs[@]+"${ro_srcs[@]}"}); launcher_rw_srcs=(${bsrc[@]+"${bsrc[@]}"})
  _ro_fifo_search ro_srcs bsrc _ro_links_check
  # The plugins the vault's .obsidian enables, at its first protection, once
  # every check above has passed, so a refused launch names them again
  # (_obs_plugins_name). Where it is overlaid, and where the vault is read-only.
  if [[ -n "$_obs_vault" && -n "$ov" ]]; then _obs_plugins_name "$ov"; fi
}

# _ro_fifo_search <read-only sources> <writable mount sources> [<link-checked>]:
# refuses the launch if any FIFO or device is in what is bound read-only, or a
# file with a second hard link in a source the third names (GIT-31) — see the end of
# launcher_ro_overlay. Run there, and again just before docker runs: a
# concurrent container with one of those directories writable could make a FIFO
# in between (LNCH-11; T57). Bounded at 30 s, past which the launch is refused
# naming the directory, since the agent decides how many files a planted
# launcher holds (LNCH-10; T56), and 90 s per launch over both runs (T59).
_ro_fifo_search() {
  local -n _fs_src=$1 _fs_rw=$2
  local x i e h fx ferr="" pat frc left fs_lc="" mnt
  local -a prune ft=() hn=() hits=()
  # The third, when given, names the sources also checked for a second hard link.
  if [[ -n "${3:-}" ]]; then local -n _fs_lc=$3; fs_lc=1; fi
  # One budget per launch, over both runs: 30 s a source let planted launchers,
  # each kept just under it, make a launch take hours (review of the batch 10
  # branch; T59). Each search gets what is left, at most 30 s.
  # Less what _fs_linked_in's listings took before it started.
  [[ -n "${_fs_deadline:-}" ]] || _fs_deadline=$((SECONDS + 90 - _fs_ml_spent))
  # Made only when there is something to search, and its error names TMPDIR: a
  # stale one in your shell stopped every launch, unnamed (LNCH-14; T53).
  if (( ${#_fs_src[@]} )); then
    ferr="$(mktemp "${TMPDIR:-/tmp}/ai-launcher-find.XXXXXX" 2>/dev/null)" && [[ -n "$ferr" ]] || {
      printf 'ERROR: cannot make a temporary file in %s (TMPDIR); set TMPDIR to a writable directory.\n' "$(_q "${TMPDIR:-/tmp}")" >&2
      exit 1
    }
  fi
  for x in ${_fs_src[@]+"${_fs_src[@]}"}; do
    fx=""
    if [[ -p "$x" || -b "$x" || -c "$x" ]]; then fx="$x"
    elif [[ -d "$x" ]]; then
      # One you cannot search (chmod 000) hides nothing your host's git can read.
      [[ -x "$x" ]] || continue
      left=$((_fs_deadline - SECONDS))
      if (( left <= 0 )); then
        printf 'ERROR: the search for FIFOs in what this launch binds read-only ran past its 90 s budget,\n' >&2
        printf '       at %s; refusing the launch. Something there holds very many files:\n' "$(_term "$x")" >&2
        printf '       mount narrower directories, or mount them :ro.\n' >&2
        rm -f "$ferr"; exit 1
      fi
      (( left <= 30 )) || left=30
      read -r -a ft <<< "$(_timeout_prefix "$left") "
      prune=()
      for i in ${_fs_rw[@]+"${!_fs_rw[@]}"}; do
        [[ "${_fs_rw[i]}" == "$x"/* ]] || continue
        # find -path takes a pattern: its metacharacters are escaped.
        pat="${_fs_rw[i]//\\/\\\\}"; pat="${pat//\*/\\*}"; pat="${pat//\?/\\?}"; pat="${pat//\[/\\[}"
        prune+=(-path "$pat" -o)
      done
      # From /: find fails where the launch's working directory cannot be searched (T45).
      # Nothing of a git directory is skipped: git reads objects/info/alternates
      # and the packs (automated security review of f1817ce); the 30 s bound is
      # what keeps the search short.
      frc=0
      if (( ${#prune[@]} )); then
        unset 'prune[${#prune[@]}-1]'
        fx="$(cd / && "${ft[@]}" find "$x" \( "${prune[@]}" \) -prune -o \( -type p -o -type b -o -type c \) -print -quit 2>"$ferr")" || frc=$?
      else
        fx="$(cd / && "${ft[@]}" find "$x" \( -type p -o -type b -o -type c \) -print -quit 2>"$ferr")" || frc=$?
      fi
      if (( frc == 124 || frc == 137 )); then
        printf 'ERROR: %s, bound read-only, could not be searched for FIFOs within %s s; refusing the launch.\n' "$(_term "$x")" "$left" >&2
        printf '       Something there holds very many files: mount narrower directories, or mount it :ro.\n' >&2
        rm -f "$ferr"; exit 1
      fi
      (( frc == 0 )) || {
        printf 'ERROR: %s, bound read-only, cannot be searched for FIFOs; refusing the launch:\n' "$(_term "$x")" >&2
        printf '       %s\n' "$(_term "$(head -c 512 "$ferr" | head -n 1)")" >&2
        rm -f "$ferr"; exit 1
      }
    fi
    [[ -n "$fx" ]] || continue
    printf 'ERROR: %s is a FIFO or device inside what this launch binds read-only; refusing the launch.\n' "$(_term "$fx")" >&2
    printf '       The agent could still write into it, and what reads it on the host would get that.\n' >&2
    h="${fx##*/}"
    if _like "$h" commondir; then _cd_way_out "${fx%/*}"
    else printf '       Remove it on the host (rm %s).\n' "$(_q "$fx")" >&2; _ptr_say "$fx"; fi
    rm -f "$ferr"; exit 1
  done
  rm -f "$ferr"
  # A file git reads by name with a second name: a read-only bind protects a
  # path, not the file behind it, so a hard link made before the first
  # protection still writes it (GIT-31). link() into a read-only bind fails
  # (EXDEV), so the container cannot make one later. In hooks/, only the names
  # git runs: a deduplicating tool links .sample hooks across repositories, and
  # git never runs one. A link is followed, and counts only when it leads into a
  # writable mount: the Nix store links every file it holds (reviews of the
  # GIT-31 fix).
  [[ -n "$fs_lc" ]] || return 0
  # -iname: where case is ignored git runs hooks/PRE-COMMIT as pre-commit (third
  # review of the GIT-38 fix).
  for e in "${git_hook_names[@]}"; do hn+=(-o -iname "$e"); done
  hn=("${hn[@]:1}")
  local -a lf=() ld=() lt=()
  for x in ${_fs_lc[@]+"${!_fs_lc[@]}"}; do
    case "${_fs_lc[$x]}" in
      file) lf+=("$x") ;;
      hooks) if [[ -d "$x" ]]; then ld+=("$x"); fi ;;
      tree) if [[ -d "$x" ]]; then lt+=("$x"); fi ;;
    esac
  done
  # The vault's .obsidian (LNCH-36): every regular file under it, since Obsidian
  # loads plugins, their settings and its own from all over it, but for the
  # node_modules and .git inside a plugin's own folder (plugins/<id>/…), which it
  # never loads and which pnpm and a local clone fill with hard links (final
  # review of 414e1fd) — not a folder of that name anywhere else, a plugin's
  # own included (automated security review of 39541d1) — and .obsidian's own
  # .git, whose files git reads the git scan judges (review of 5297f26). A link
  # in it is not followed: launcher_ro_overlay's link walk judges where it
  # leads, and what a directory link leads to is not looked into (stated in
  # bugs review LNCH-36): following links here refused launches where nothing
  # was writable (a store's hard links) and handed the agent the search's cost
  # (review of ca7c339).
  if (( ${#lt[@]} )); then
    left=$((_fs_deadline - SECONDS)); (( left > 0 )) || left=1; (( left <= 30 )) || left=30
    read -r -a ft <<< "$(_timeout_prefix "$left") "
    frc=0; x="$(mktemp "${TMPDIR:-/tmp}/ai-launcher-links.XXXXXX" 2>/dev/null)" && [[ -n "$x" ]] || {
      printf 'ERROR: cannot make a temporary file in %s (TMPDIR); set TMPDIR to a writable directory.\n' "$(_q "${TMPDIR:-/tmp}")" >&2
      exit 1
    }
    : > "$x"
    for e in "${lt[@]}"; do
      # find -path takes a pattern: its metacharacters are escaped.
      pat="${e//\\/\\\\}"; pat="${pat//\*/\\*}"; pat="${pat//\?/\\?}"; pat="${pat//\[/\\[}"
      (cd / && "${ft[@]}" find "$e" \( -type d \( \( \( -name node_modules -o -name .git \) -path "$pat/plugins/*/*" \) -o -path "$pat/.git" \) \) -prune \
          -o -type f -links +1 -print0 >> "$x" 2>/dev/null) || frc=$?
      (( frc == 0 )) || break
    done
    if (( frc == 124 || frc == 137 )); then
      rm -f "$x"
      printf 'ERROR: the vault'"'"'s .obsidian could not be checked for hard links within %s s; refusing\n' "$left" >&2
      printf '       the launch. Something there holds very many files.\n' >&2
      exit 1
    fi
    mapfile -d '' -t hits < "$x"; rm -f "$x"
    for h in ${hits[@]+"${hits[@]}"}; do
      mnt="${h%/*}"
      for i in ${_fs_rw[@]+"${!_fs_rw[@]}"}; do
        if [[ "$h" == "${_fs_rw[i]}"/* && ${#_fs_rw[i]} -lt ${#mnt} ]]; then mnt="${_fs_rw[i]}"; fi
      done
      printf 'ERROR: %s, in the vault'"'"'s .obsidian, has more than one hard link; refusing the launch.\n' "$(_term "$h")" >&2
      printf '       A read-only bind protects a path, not the file: through another name in a writable\n' >&2
      printf '       mount the agent could still write it, and Obsidian runs what is there on the host\n' >&2
      printf '       (bugs review LNCH-36). On the host,\n         find %s -xdev -samefile %s\n' "$(_q "$mnt")" "$(_q "$h")" >&2
      printf '       lists its names there (others may lie elsewhere on its filesystem). Read the file\n' >&2
      printf '       first, then copy it apart (cp, then mv over it).\n' >&2
      exit 1
    done
    hits=()
  fi
  # One find for the files, one for the hooks/ directories (a find each cost a
  # launch of 150 repositories most of a second, twice), within the search's
  # budget; one that runs out of time refuses, as the FIFO search does. Any other
  # failure is a link that leads nowhere, which the post-pass names.
  hits=()
  for e in file hooks; do
    if [[ "$e" == file ]]; then (( ${#lf[@]} )) || continue; else (( ${#ld[@]} )) || continue; fi
    left=$((_fs_deadline - SECONDS)); (( left > 0 )) || left=1; (( left <= 30 )) || left=30
    read -r -a ft <<< "$(_timeout_prefix "$left") "
    frc=0; x="$(mktemp "${TMPDIR:-/tmp}/ai-launcher-links.XXXXXX" 2>/dev/null)" && [[ -n "$x" ]] || {
      printf 'ERROR: cannot make a temporary file in %s (TMPDIR); set TMPDIR to a writable directory.\n' "$(_q "${TMPDIR:-/tmp}")" >&2
      exit 1
    }
    if [[ "$e" == file ]]; then
      (cd / && "${ft[@]}" find -L "${lf[@]}" -prune -type f -links +1 -print0 > "$x" 2>/dev/null) || frc=$?
    else
      (cd / && LC_ALL=C "${ft[@]}" find -L "${ld[@]}" -mindepth 1 -maxdepth 1 \( "${hn[@]}" \) -type f -links +1 -print0 > "$x" 2>/dev/null) || frc=$?
    fi
    if (( frc == 124 || frc == 137 )); then
      rm -f "$x"
      printf 'ERROR: the files your host'\''s git reads by name could not be checked for hard links within\n' >&2
      printf '       %s s; refusing the launch. Something there holds very many files: mount narrower\n' "$left" >&2
      printf '       directories, or mount them :ro.\n' >&2
      exit 1
    fi
    mapfile -d '' -t -O "${#hits[@]}" hits < "$x"; rm -f "$x"
  done
  _fs_other_names hits
  for h in ${hits[@]+"${hits[@]}"}; do
    _fs_reachable "$h" || continue
    # Found, not copied over: a copy wrote through a link the agent could plant
    # beside it, into a file of yours. The other name is most likely in the
    # same mount, where the agent could make it; one made on the host need not be.
    mnt="${h%/*}"
    for i in ${_fs_rw[@]+"${!_fs_rw[@]}"}; do
      if [[ "$h" == "${_fs_rw[i]}"/* && ${#_fs_rw[i]} -lt ${#mnt} ]]; then mnt="${_fs_rw[i]}"; fi
    done
    printf 'ERROR: %s has more than one hard link, and your host'\''s git reads it; refusing the launch.\n' "$(_term "$h")" >&2
    printf '       A read-only bind protects a path, not the file: the agent can still write it through\n' >&2
    printf '       another name. On the host,\n' >&2
    printf '         find %s%s -xdev -samefile %s\n' "$([[ -L "$h" ]] && printf -- '-L ')" "$(_q "$mnt")" "$(_q "$h")" >&2
    # The name git reads stays: removed, a worktree's commondir handed git the
    # config beside it (GIT-70's harm) and a config lost your settings (bugs
    # review GIT-77). Another name git reads too, a deduplicator's link between
    # two repositories' commondirs or two hooks of one, is copied apart, never
    # removed (review of the plan); so is another worktree's, a checkout's .git
    # file (two superprojects' at one submodule path), or a file of yours
    # (final review).
    printf '       lists its names. Keep %s%s, the name your host'\''s git reads here.\n' "$(_term "$h")" "$([[ -L "$h" ]] && printf ' and what it leads to')" >&2
    printf '       Of the others, copy apart one that lies in a git directory (another repository'\''s or another\n' >&2
    printf '       worktree'\''s), is a hook, is a checkout'\''s .git file, or is a file of yours; remove only one\n' >&2
    printf '       that is none of these.\n' >&2
    printf '       Read the file first: what is in it may have been written through another name.\n' >&2
    exit 1
  done
}

# Files with a second name reached through a link out of every writable mount,
# by device:inode: 1 when another name of it lies in a writable mount, or could
# not be ruled out; 0 when none does. Kept over both runs of _ro_fifo_search.
declare -A _fs_reach_cache=()
# _fs_other_names <hits-var>: called from _ro_fifo_search, for the files git
# reads with a second hard link. Fills _fs_reach_cache for each one reached
# through a link that leads out of every writable mount (_fs_rw) — the Nix store
# links every file it holds — from _fs_linked_in's listing of each writable
# mount on its device. Where the target lay decided it before, and a name an
# earlier session made in a wider mount went unseen (automated security review
# of the GIT-31 fix); a search per hook let the agent make every launch take
# hours, and a search that failed on a directory it cannot read was taken for
# "no other name" (review, and automated security review, of the GIT-36/37
# fix). It fails closed.
_fs_other_names() {
  local -n _fo_hits=$1
  local h t di r rc
  for h in ${_fo_hits[@]+"${_fo_hits[@]}"}; do
    [[ -L "$h" ]] || continue
    t="$(_fs_target "$h")"
    [[ -n "$t" ]] || continue
    _fs_in_rw "$t" && continue
    di="$(_launcher_dev_ino "$t")" || continue
    [[ -z "${_fs_reach_cache[$di]:-}" ]] || continue
    rc=0; _fs_linked_in "$di" _fs_rw r || rc=$?
    if (( rc == 1 )); then _fs_reach_cache[$di]=0; else _fs_reach_cache[$di]=1; fi
  done
}
# For _fs_linked_in, kept for the launch: the device of each writable mount, of
# each mount point below one and of its parent directory; the mount points
# below each writable mount, as indices into _fs_mp, found once a launch however
# many files are asked about (review of the GIT-43 fix: matched again for every
# file, a launch of planted links to thousands took minutes); the file
# listing its files with a second hard link, one "<dev> <ino>" line each, and
# whether that listing was cut short; and the answer for each file asked about
# ("<rc> <mount>", by "<dev> <ino>"). The listings take at most 60 s before the
# FIFO search starts its 90 s clock, which then counts only the time they took
# (review of the GIT-39 fix: started at the first listing, the clock counted the
# walks between them, and refused launches that had passed). They hold at most
# 64 MiB in all, and at most 256 files are asked about.
declare -A _fs_ml_dev=() _fs_ml_file=() _fs_ml_cut=() _fs_ml_ans=() _fs_ml_nest=()
_fs_ml_dir="" _fs_ml_spent=0 _fs_ml_bytes=67108864 _fs_ml_asked=0
# _fs_ml_devof <path>: its device in _fs_ml_dev, stat'ed once a launch; empty
# when it cannot be.
_fs_ml_devof() {
  local x
  [[ -z "${_fs_ml_dev[$1]+x}" ]] || return 0
  x="$(_launcher_dev_ino "$1")" || x=""
  _fs_ml_dev[$1]="${x%% *}"
}
# _fs_mounts_in <dir> <out-var>: the mount points below <dir>, as indices into
# _fs_mp: from /proc/self/mountinfo (_win_mounts), or from mount(8) where there
# is none (macOS); the table is read once a launch.
_fs_mp=(); _fs_mp_read=""
_fs_mounts_in() {
  local -n _fm_o=$2
  local _fm_i _fm_l
  _fm_o=()
  if [[ -z "$_fs_mp_read" ]]; then
    _fs_mp_read=1
    _win_mounts
    if [[ "$_wm_ok" == 1 ]]; then
      _fs_mp=(${_wm_mp[@]+"${_wm_mp[@]}"})
    else
      # "<what> on <mount point> (<type>, <options>)": the mount point may hold
      # " on " or " (", the options do not.
      while IFS= read -r _fm_l; do
        [[ "$_fm_l" == *" on /"*" ("* ]] || continue
        _fm_l="${_fm_l#* on /}"; _fs_mp+=("/${_fm_l% (*}")
      done < <(mount 2>/dev/null)
    fi
  fi
  for _fm_i in ${_fs_mp[@]+"${!_fs_mp[@]}"}; do
    if [[ "${_fs_mp[_fm_i]}" == "${1%/}"/?* ]]; then _fm_o+=("$_fm_i"); fi
  done
}
# _fs_linked_in <dev ino> <mounts-var> <out-var>: for a file with a second hard
# link that lies in no writable mount — one git reads or runs, or a launcher
# link leads to. Returns 0 when another name of it lies in one of <mounts>,
# setting <out-var> to that mount; 2 when that cannot be ruled out (a listing
# failed, ran out of time or space, or too many files were asked about),
# setting <out-var> to a mount it may lie in; 1 when none holds one. A hard link
# never leaves its device, so only the mounts on its device are listed, and the
# filesystems mounted inside them on it, which docker's recursive binds hand the
# agent too (bugs review GIT-43): each once per launch, whatever number of files is asked about (a search per file
# let planted configs make a launch take hours; review of the GIT-36/37 fix),
# and looked up with one grep, not loaded into the shell, whose memory and time
# the agent could fill with names. Shared by the hook, include and launcher link
# checks (_walk_exposed) and the hard-link refusal (_fs_other_names).
_fs_linked_in() {
  local -n _fl_m=$2 _fl_o=$3
  local _fl_di="$1" _fl_k _fl_x _fl_f _fl_left _fl_rc _fl_t0 _fl_sz _fl_hit="" _fl_bad="" _fl_q _fl_pp
  local -a _fl_t=() _fl_s=() _fl_on=() _fl_fs=() _fl_p=() _fl_n=()
  _fl_o=""
  _fl_x="${_fs_ml_ans[$_fl_di]:-}"
  if [[ -n "$_fl_x" ]]; then _fl_o="${_fl_x#* }"; return "${_fl_x%% *}"; fi
  for _fl_k in ${_fl_m[@]+"${_fl_m[@]}"}; do
    _fs_ml_devof "$_fl_k"
    if [[ -n "${_fs_ml_dev[$_fl_k]}" && "${_fs_ml_dev[$_fl_k]}" == "${_fl_di%% *}" ]]; then _fl_on+=("$_fl_k"); fi
    # -xdev does not enter a filesystem mounted inside it: one on the file's
    # device is listed on its own, unless its parent directory is on that
    # device too, and so in a listing already. One that cannot be stat'ed (a
    # directory on the way the agent made unsearchable) is listed too, which
    # fails, so nothing is ruled out (review of the GIT-43 fix).
    if [[ -z "${_fs_ml_nest[$_fl_k]+x}" ]]; then
      _fs_mounts_in "$_fl_k" _fl_n
      _fs_ml_nest[$_fl_k]="$(IFS=' '; printf '%s' "${_fl_n[*]}")"
    fi
    IFS=' ' read -r -a _fl_n <<< "${_fs_ml_nest[$_fl_k]}"
    for _fl_q in ${_fl_n[@]+"${_fl_n[@]}"}; do
      _fl_q="${_fs_mp[_fl_q]}"; _fl_pp="${_fl_q%/*}"; _fs_ml_devof "$_fl_q"; _fs_ml_devof "${_fl_pp:-/}"
      if [[ -z "${_fs_ml_dev[$_fl_q]}" ]] || [[ "${_fs_ml_dev[$_fl_q]}" == "${_fl_di%% *}" \
            && "${_fs_ml_dev[${_fl_pp:-/}]}" != "${_fl_di%% *}" ]]; then _fl_on+=("$_fl_q"); fi
    done
  done
  if (( ! ${#_fl_on[@]} )); then _fs_ml_ans[$_fl_di]="1 "; return 1; fi
  if (( ++_fs_ml_asked > 256 )); then
    _fl_o="${_fl_on[0]}"; _fs_ml_ans[$_fl_di]="2 $_fl_o"; return 2
  fi
  if (( _launcher_stat_gnu )); then _fl_s=(-c '%d %i'); else _fl_s=(-f '%d %i'); fi
  for _fl_k in "${_fl_on[@]}"; do
    if [[ -z "${_fs_ml_file[$_fl_k]:-}" ]]; then
      if [[ -z "$_fs_ml_dir" ]]; then
        _fs_ml_dir="$(mktemp -d "${TMPDIR:-/tmp}/ai-launcher-names.XXXXXX" 2>/dev/null)" && [[ -n "$_fs_ml_dir" ]] || {
          _fs_ml_dir=""
          printf 'ERROR: cannot make a temporary directory in %s (TMPDIR); set TMPDIR to a writable directory.\n' "$(_q "${TMPDIR:-/tmp}")" >&2
          exit 1
        }
      fi
      _fl_f="$_fs_ml_dir/${#_fs_ml_file[@]}"
      # Once the FIFO search's clock runs, at least 1 s, as its own searches get.
      if [[ -n "${_fs_deadline:-}" ]]; then
        _fl_left=$((_fs_deadline - SECONDS)); (( _fl_left > 0 )) || _fl_left=1
      else
        _fl_left=$((60 - _fs_ml_spent))
      fi
      _fl_rc=0
      if (( _fl_left <= 0 )); then
        # The 60 s are spent: not listed, so nothing in it is ruled out.
        { : > "$_fl_f"; } 2>/dev/null || true
        _fl_rc=1
      else
        (( _fl_left <= 30 )) || _fl_left=30
        read -r -a _fl_t <<< "$(_timeout_prefix "$_fl_left") "
        _fl_t0=$SECONDS
        # Each side's status, whether or not pipefail is on: a find that failed
        # or ran out of time, or a head that ran out of space, cuts it short.
        (cd / || exit 1
         "${_fl_t[@]}" find "$_fl_k" -xdev -type f -links +1 -exec stat "${_fl_s[@]}" {} + 2>/dev/null | head -c "$_fs_ml_bytes" > "$_fl_f"
         _fl_p=("${PIPESTATUS[@]}"); (( _fl_p[0] == 0 && _fl_p[1] == 0 ))) || _fl_rc=$?
        [[ -n "${_fs_deadline:-}" ]] || _fs_ml_spent=$((_fs_ml_spent + SECONDS - _fl_t0))
      fi
      _fl_sz="$(wc -c < "$_fl_f" 2>/dev/null)" || _fl_sz=""
      [[ "$_fl_sz" =~ ^[[:space:]]*[0-9]+[[:space:]]*$ ]] || { _fl_sz=0; _fl_rc=1; }
      _fs_ml_bytes=$((_fs_ml_bytes - _fl_sz))
      if (( _fs_ml_bytes <= 0 )); then _fs_ml_bytes=0; _fl_rc=1; fi
      # A last line cut short is no file's: it could match a shorter inode number.
      if (( _fl_rc != 0 )) && [[ -s "$_fl_f" && -n "$(tail -c 1 "$_fl_f" 2>/dev/null)" ]]; then
        { sed '$d' "$_fl_f" > "$_fl_f.t" && mv -f "$_fl_f.t" "$_fl_f"; } 2>/dev/null || { : > "$_fl_f"; } 2>/dev/null || true
      fi
      _fs_ml_file[$_fl_k]="$_fl_f"
      if (( _fl_rc != 0 )); then _fs_ml_cut[$_fl_k]=1; fi
    fi
    _fl_fs+=("${_fs_ml_file[$_fl_k]}")
    if [[ -n "${_fs_ml_cut[$_fl_k]:-}" && -z "$_fl_bad" ]]; then _fl_bad="$_fl_k"; fi
  done
  # One grep over every listing on the device; the first file it names is the mount.
  _fl_x="$(grep -l -x -F -- "$_fl_di" "${_fl_fs[@]}" 2>/dev/null | head -n 1)" || true
  if [[ -n "$_fl_x" ]]; then
    for _fl_k in "${_fl_on[@]}"; do
      if [[ "${_fs_ml_file[$_fl_k]}" == "$_fl_x" ]]; then _fl_hit="$_fl_k"; break; fi
    done
  fi
  if [[ -n "$_fl_hit" ]]; then _fl_o="$_fl_hit"; _fs_ml_ans[$_fl_di]="0 $_fl_o"; return 0; fi
  if [[ -n "$_fl_bad" ]]; then _fl_o="$_fl_bad"; _fs_ml_ans[$_fl_di]="2 $_fl_o"; return 2; fi
  _fs_ml_ans[$_fl_di]="1 "
  return 1
}
# _fs_ml_drop: the listings, done with once the FIFO search has run before
# docker, are not kept in TMPDIR (often memory) for the session: the agent can
# fill them with up to 64 MiB of names (re-review of the GIT-39 fix). A later
# question lists again, past the deadline, so it fails closed.
_fs_ml_drop() {
  if [[ -n "$_fs_ml_dir" ]]; then rm -rf "$_fs_ml_dir" 2>/dev/null || true; fi
  _fs_ml_dir=""; _fs_ml_file=(); _fs_ml_cut=()
}
# _fs_target <link>: where a link's way ends (_link_walk), or nothing.
_fs_target() {
  local -a w=()
  local i t=""
  mapfile -d '' -t w < <(_link_walk "$1")
  for i in ${w[@]+"${w[@]}"}; do [[ "$i" != =* ]] || t="${i#=}"; done
  printf '%s' "$t"
}
# _fs_in_rw <path>: inside one of _ro_fifo_search's writable mounts.
_fs_in_rw() {
  local i
  for i in ${_fs_rw[@]+"${_fs_rw[@]}"}; do
    if [[ "$1" == "$i" || "$1" == "$i"/* ]]; then return 0; fi
  done
  return 1
}
# _fs_reachable <path>: called from _ro_fifo_search, for a file git reads with a
# second hard link. Succeeds when the agent could reach a name of it: always,
# unless <path> is a link whose way ends outside every writable mount; then as
# _fs_other_names found, or could not rule out.
_fs_reachable() {
  local t di
  [[ -L "$1" ]] || return 0
  t="$(_fs_target "$1")"
  [[ -n "$t" ]] || return 0
  _fs_in_rw "$t" && return 0
  di="$(_launcher_dev_ino "$t")" || return 0
  [[ "${_fs_reach_cache[$di]:-1}" != 0 ]]
}

# _walk_exposed <how-var> <step-var> <at-var> <home> <step>...: called from
# launcher_ro_overlay, once its overlays are decided — it reads that function's
# bsrc, bdst, ro_dsts and pinned. Given a walk (_link_walk, _path_walk), succeeds
# at the first step the agent can change from inside the container, judged
# through every writable bind that exposes it: a step is safe only if each of
# them puts it under a read-only overlay or — for a directory a `..` steps out
# of — makes it a mount point (a mount root, a pin, an overlay root), which
# cannot be swapped for a link. Sets how (change, repoint or replace), the
# step's host path, and where the agent sees it; or, for a file in no writable
# mount with another name in one (linked) or one not ruled out (unsearched),
# the host path of that mount (_fs_linked_in). A step inside <home> and in no
# writable bind of <home>'s own is not judged. Its own names are prefixed, so
# none can shadow a variable the caller names.
_walk_exposed() {
  local -n _we_how=$1 _we_step=$2 _we_at=$3
  local _we_home="$4" _we_e _we_h _we_q _we_c _we_r _we_safe _we_in _we_j _we_d _we_rc
  shift 4
  for _we_e in "$@"; do
    case "$_we_e" in
      # A walk that ends at a directory it cannot search (GIT-114) is a step not
      # judged, unless the agent cannot reach that directory (another user's): then
      # nothing past it is the agent's, and your git cannot pass it either.
      \?*) _we_step="${_we_e#\?}"
           if [[ -d "$_we_step" && ! -x "$_we_step" && -n "${uid:-}" && -n "${gid:-}" ]] \
              && ! _agent_reaches "$_we_step" "$uid" "$gid" "$(id -u)"; then return 1; fi
           _we_how=unchecked; _we_at="$_we_step"; return 0 ;;
      # Spelled as on disk, here in the launcher's own shell, where each directory
      # is read once: a link's target written in another case leads to the same
      # place, and is judged against mounts by its prefix (GIT-38).
      =*) _we_h=change;  _we_q="${_we_e#=}"; _spell_rec _we_q
          # With a second name it can be changed through that one, under a
          # read-only overlay too — where the agent could make one: in a writable
          # mount (review of the GIT-31 fix).
          if [[ -f "$_we_q" && -n "$(cd / && find "$_we_q" -prune -type f -links +1 -print 2>/dev/null)" ]]; then
            for _we_j in ${bsrc[@]+"${!bsrc[@]}"}; do
              if [[ "$_we_q" == "${bsrc[_we_j]}" || "$_we_q" == "${bsrc[_we_j]}"/* ]]; then
                _we_how=change; _we_step="$_we_q"; _we_at="${bdst[_we_j]}${_we_q#"${bsrc[_we_j]}"}"; return 0
              fi
            done
            # In no writable mount, through a name that lies in one: made by an
            # earlier session with a wider mount, or by a tool that deduplicates
            # files. One not ruled out counts (bugs review GIT-39).
            # One whose device cannot be read is not ruled out either, as
            # _fs_reachable takes it (re-review of the GIT-39 fix).
            _we_rc=2; _we_j="its writable mounts"
            if _we_d="$(_launcher_dev_ino "$_we_q")"; then
              _we_rc=0; _fs_linked_in "$_we_d" bsrc _we_j || _we_rc=$?
            fi
            if (( _we_rc != 1 )); then
              if (( _we_rc == 0 )); then _we_how=linked; else _we_how=unsearched; fi
              _we_step="$_we_q"; _we_at="$_we_j"; return 0
            fi
          fi ;;
      ^*) _we_h=replace; _we_q="${_we_e#^}"; _spell_rec _we_q ;;
      *)  _we_h=repoint; _we_q="$_we_e"; _spell_rec _we_q ;;
    esac
    if [[ -n "$_we_home" && ( "$_we_q" == "$_we_home" || "$_we_q" == "$_we_home"/* ) ]]; then
      _we_in=""
      for _we_j in ${bsrc[@]+"${!bsrc[@]}"}; do
        if [[ "${bsrc[_we_j]}" == "$_we_home"/* && ( "$_we_q" == "${bsrc[_we_j]}" || "$_we_q" == "${bsrc[_we_j]}"/* ) ]]; then _we_in=1; break; fi
      done
      if [[ -z "$_we_in" ]]; then continue; fi
    fi
    # What a container has for the .ai-containers of a copy is mounted over the copy's own, which
    # counts as read-only: so it is in no such bind.
    for _we_j in ${_copied_twin_at[@]+"${!_copied_twin_at[@]}"}; do
      if [[ "$_we_q" == "$_we_j" || "$_we_q" == "$_we_j"/* ]]; then
        _we_how="$_we_h"; _we_step="$_we_q"; _we_at="${_copied_twin_at["$_we_j"]}${_we_q#"$_we_j"}"
        return 0
      fi
    done
    for _we_j in ${bsrc[@]+"${!bsrc[@]}"}; do
      if [[ "$_we_q" != "${bsrc[_we_j]}" && "$_we_q" != "${bsrc[_we_j]}"/* ]]; then continue; fi
      _we_c="${bdst[_we_j]}${_we_q#"${bsrc[_we_j]}"}"
      _we_safe=""
      for _we_r in ${ro_dsts[@]+"${ro_dsts[@]}"}; do
        if [[ "$_we_c" == "$_we_r" || "$_we_c" == "$_we_r"/* ]]; then _we_safe=1; break; fi
      done
      if [[ -z "$_we_safe" && "$_we_h" == replace ]]; then
        if [[ -n "${pinned[$_we_c]:-}" ]]; then _we_safe=1; fi
        for _we_r in "${bdst[@]}"; do
          if [[ "$_we_c" == "$_we_r" ]]; then _we_safe=1; break; fi
        done
      fi
      if [[ -z "$_we_safe" ]]; then
        _we_how="$_we_h"; _we_step="$_we_q"; _we_at="$_we_c"
        return 0
      fi
    done
  done
  return 1
}

# _bind_add <array> <source> <destination> <mode> <what>: append one host bind
# of the launch to <array>, in the form _bind_mount_arg picks. One docker cannot
# be handed intact (_mount_representable) refuses the launch, naming <what>:
# docker would refuse it, or mount another directory than the one the launcher
# checked (a name that is not UTF-8; bugs review LNCH-22). So does a name with a
# ':' whose mode is more than ro or rw, which --mount, as written here, cannot
# carry.
_bind_add() {
  local mf mv bad="$2" at=""
  if ! _mount_representable "$2" "$3"; then
    # The name at fault: the destination when the source is UTF-8 and either the
    # destination is not, or the source alone would pass (an EXTRA_MOUNTS link
    # whose own name, the destination's, is the bad one).
    if ! _utf8_valid "$2"; then :
    elif ! _utf8_valid "$3" || _mount_representable "$2" :; then bad="$3"; at=" at $(_term "$3")"; fi
    printf 'ERROR: %s %s cannot be mounted%s:\n' "$5" "$(_term "$2")" "$at" >&2
    if _utf8_valid "$bad"; then
      printf '       %s holds or meets a ":", so it reaches docker through --mount,\n' "$(_term "$bad")" >&2
      printf '       which refuses a name that ends in whitespace or holds a carriage return.\n' >&2
    else
      printf '       %s is not valid UTF-8, which docker rewrites, so the bind\n' "$(_term "$bad")" >&2
      printf '       would not be the one the launcher checked.\n' >&2
    fi
    printf '       Rename it, or leave it out; refusing the launch.\n' >&2
    exit 1
  fi
  if [[ "$2$3" == *:* && -n "$4" && "$4" != ro && "$4" != rw ]]; then
    bad="$2"; at=""
    if [[ "$2" != *:* ]]; then bad="$3"; at=" at $(_term "$3")"; fi
    printf 'ERROR: %s %s cannot be mounted%s:\n' "$5" "$(_term "$2")" "$at" >&2
    printf '       %s holds a ":", so it reaches docker through --mount,\n' "$(_term "$bad")" >&2
    printf '       which takes ro or rw here, not %s; refusing the launch.\n' "$(_term "$4")" >&2
    exit 1
  fi
  _bind_mount_arg mf mv "$2" "$3" "$4"
  local -n _ba_arr=$1
  _ba_arr+=("$mf" "$mv")
  # What made it, by where it lands: GIT-41's refusal names it and a way out it
  # has (bugs review LNCH-35).
  [[ -n "${_bw_made:-}" ]] || { declare -gA _bind_what=(); _bw_made=1; }
  _bind_what[$3]="$5"
}

# _bind_who <destination>: how the launch mounts the writable bind at
# <destination>, as a refusal names it: "as the working directory", "by
# EXTRA_MOUNTS", "by VAULT_PATH", … (from what _bind_add was told). Called from
# launcher_ro_overlay, inside run_container, whose workdir it reads: an @repo
# working directory is a REPOS bind too.
_bind_who() {
  [[ -n "${_bw_made:-}" ]] || { declare -gA _bind_what=(); _bw_made=1; }
  local bw="${_bind_what[$1]:-}"
  if [[ -n "${workdir:-}" && "$1" == "$workdir" ]]; then printf 'as the working directory'; return; fi
  case "$bw" in
    "EXTRA_MOUNTS entry") printf 'by EXTRA_MOUNTS' ;;
    "repo '"*"' bind source") bw="${bw#"repo '"}"; printf 'by REPOS (repo %s)' "$(_term "${bw%"' bind source"}")" ;;
    VAULT_PATH|SPECS_PATH|DOCS_PATH|ARCHITECTURE_REPO_PATH) printf 'by %s' "$bw" ;;
    "the group directory") printf 'as a directory of the container group' ;;
    "the output directory") printf 'as an output directory of the launch' ;;
    *) printf 'by this launch' ;;
  esac
}

# _bind_way_out <destination> <Linux|case-sensitive>: the ways out of a refusal
# over the writable bind at <destination> that it has: :ro only where its
# variable takes one (bugs review LNCH-35: "mount it :ro" was said of
# VAULT_PATH, SPECS_PATH and the working directory, which have none).
_bind_way_out() {
  [[ -n "${_bw_made:-}" ]] || { declare -gA _bind_what=(); _bw_made=1; }
  local bw="${_bind_what[$1]:-}" fs="a $2 filesystem" wsl=""
  [[ "$2" != Linux ]] || wsl=" (in WSL, the distro's own, such as ~/dev)"
  if [[ -n "${workdir:-}" && "$1" == "$workdir" ]]; then
    case "$bw" in
      "repo '"*"' bind source")
        printf '       Keep the project on %s%s, or register it again as a volume\n' "$fs" "$wsl" >&2
        printf '       (REPO_BACKEND=volume ./repo.sh add).\n' >&2 ;;
      *) printf '       Keep the project on %s%s.\n' "$fs" "$wsl" >&2 ;;
    esac
    return
  fi
  case "$bw" in
    "EXTRA_MOUNTS entry")
      printf '       Mount it from %s%s, or end its EXTRA_MOUNTS entry in :ro.\n' "$fs" "$wsl" >&2 ;;
    "repo '"*"' bind source")
      printf '       Keep it on %s%s, attach it :ro in REPOS, or register it\n' "$fs" "$wsl" >&2
      printf '       again as a volume (REPO_BACKEND=volume ./repo.sh add).\n' >&2 ;;
    DOCS_PATH|ARCHITECTURE_REPO_PATH)
      printf '       Keep it on %s%s, or drop the :rw from %s (read-only is its default).\n' "$fs" "$wsl" "$bw" >&2 ;;
    VAULT_PATH|SPECS_PATH)
      printf '       %s has no read-only form: keep it on %s%s,\n' "$bw" "$fs" "$wsl" >&2
      printf '       or mount it read-only through EXTRA_MOUNTS instead, with %s unset.\n' "$bw" >&2 ;;
    "the group directory")
      printf '       Keep ~/.ai-containers on %s%s.\n' "$fs" "$wsl" >&2 ;;
    *)
      printf '       Launch from, and keep what is mounted on, %s%s.\n' "$fs" "$wsl" >&2 ;;
  esac
}

# _bind_opts_ok <text>: is it a list of options `-v` takes after a bind's
# destination, or EXTRA_MOUNTS' own `copy`? Read by EXTRA_MOUNTS alone, whose entries
# may end in one; `copy` never reaches docker.
_bind_opts_ok() {
  local o
  local -a os
  [[ -n "$1" ]] || return 1
  IFS=, read -r -a os <<<"$1"
  for o in "${os[@]}"; do
    case "$o" in
      ro|rw|copy|z|Z|cached|delegated|consistent|nocopy|shared|slave|private|rshared|rslave|rprivate) ;;
      *) return 1 ;;
    esac
  done
  [[ "$1" != *, && "$1" != ,* && "$1" != *,,* ]]
}

# _bind_read <flag> <value>: one bind of the launch read back as docker reads
# it, into the caller's _br_src, _br_dst and _br_opts (empty where `-v` names
# no mode; "ro" for a read-only --mount). A `-v` value _bind_add wrote holds a
# ':' only as its separators; a --mount value is a CSV record. Returns 1 for
# any other flag.
_bind_read() {
  local s="$2" c f cur="" q=0 i
  local -a fs=()
  _br_src=""; _br_dst=""; _br_opts=""
  case "$1" in
    -v)
      _br_src="${s%%:*}"; s="${s#*:}"; _br_dst="${s%%:*}"
      if [[ "$s" == *:* ]]; then _br_opts="${s#*:}"; fi
      return 0 ;;
    --mount) ;;
    *) return 1 ;;
  esac
  for ((i = 0; i < ${#s}; i++)); do
    c="${s:i:1}"
    if (( q )); then
      if [[ "$c" != '"' ]]; then cur+="$c"
      elif [[ "${s:i+1:1}" == '"' ]]; then cur+='"'; i=$((i + 1))
      else q=0; fi
    elif [[ "$c" == '"' ]]; then q=1
    elif [[ "$c" == , ]]; then fs+=("$cur"); cur=""
    else cur+="$c"; fi
  done
  fs+=("$cur")
  for f in "${fs[@]}"; do
    case "$f" in
      source=*|src=*) _br_src="${f#*=}" ;;
      destination=*|dst=*|target=*) _br_dst="${f#*=}" ;;
      readonly|ro|readonly=true|ro=true|readonly=1|ro=1) _br_opts=ro ;;
    esac
  done
  return 0
}

# _lies_below <path> <place>: whether the path, in the container, is the place or below it, by
# what it says, with . and .. and a doubled / taken as docker takes them.
_lies_below() {
  local p="$1"
  if [[ "$p/" == *//* || "$p/" == */./* || "$p/" == */../* ]]; then p="$(_lex_norm "$p")"; fi
  [[ "$p/" == "$2"/* ]]
}

# _lies_aliased <path> <place> <its folder>: whether the path is the place or below it under
# another name: the directory that holds the place's folder on the host ignores case
# (_ci_name), and the name there is that folder. Not compared letter by letter, since more
# than A and a go together (a long s is an s). Whether both names are one in the container
# is its kernel's to say: a folder of ext4 or tmpfs that ignores case has one entry for both,
# a Mac's file sharing and WSL's can have one for each (bugs review GIT-41).
_lies_aliased() {
  local p c
  _ci_name "${3%/*}" "${3##*/}" || return 1
  p="$(_lex_norm "$1")"
  [[ "$p" == "${2%/*}"/* ]] || return 1
  c="${p#"${2%/*}"/}"; c="${c%%/*}"
  [[ "$c" != "${2##*/}" && ! -L "${3%/*}/$c" && "${3%/*}/$c" -ef "$3" ]]
}

# _mount_below <out> <place> <its folder> <docker flag>...: sets <out> to the first mount among
# the flags, a volume too, that lands at <place> or below it, under another name as well, as
# "<source> at <where>"; to nothing where there is none.
_mount_below() {
  local -n _mb_out=$1
  local _mb_at="$2" _mb_dir="$3" _br_src _br_dst _br_opts
  _mb_out=""; shift 3
  while (( $# >= 2 )); do
    if _bind_read "$1" "$2" && { _lies_below "$_br_dst" "$_mb_at" || _lies_aliased "$_br_dst" "$_mb_at" "$_mb_dir"; }; then
      _mb_out="$_br_src at $_br_dst"; return 0
    fi
    shift 2
  done
}

# _overlay_drop <out> <ro-flags> <verify-pairs> <place> <its folder>: takes out of what
# launcher_ro_overlay made each mount at <place> or below it, where a tmpfs lies, and its line
# for the manifest. With the tmpfs there the container reaches nothing of what they are to
# protect, and the entrypoint would refuse to start, since it finds the tmpfs in the place of
# what was checked: no container of the group would start any more, with what an agent can
# leave there. The same folder in another mount has an overlay of its own, at another place,
# which stays. Where one lies there under another name (_lies_aliased), nobody can say here
# whether the tmpfs hides it: nothing is taken out, <out> gets its place, and the caller
# leaves the tmpfs out.
_overlay_drop() {
  local -n _od_out=$1 _od_ro=$2 _od_vrfy=$3
  local _od_i _br_src _br_dst _br_opts
  local -a _od_r=() _od_v=()
  _od_out=""
  for (( _od_i = 0; _od_i + 1 < ${#_od_ro[@]}; _od_i += 2 )); do
    _bind_read "${_od_ro[_od_i]}" "${_od_ro[_od_i+1]}"
    if _lies_below "$_br_dst" "$4"; then continue; fi
    if _lies_aliased "$_br_dst" "$4" "$5"; then _od_out="$_br_dst"; return 0; fi
    _od_r+=("${_od_ro[_od_i]}" "${_od_ro[_od_i+1]}")
  done
  for (( _od_i = 0; _od_i + 1 < ${#_od_vrfy[@]}; _od_i += 2 )); do
    _lies_below "${_od_vrfy[_od_i+1]}" "$4" || _od_v+=("${_od_vrfy[_od_i]}" "${_od_vrfy[_od_i+1]}")
  done
  _od_ro=(${_od_r[@]+"${_od_r[@]}"}) _od_vrfy=(${_od_v[@]+"${_od_v[@]}"})
}

# _binds_sure <array of docker's flags>...: right before docker run, each folder
# and file of this computer in them in the form in which docker makes none that
# is missing (_bind_sure). Until then the launcher keeps them as _bind_mount_arg
# wrote them, which it reads back (_bind_read). A volume, whose name starts with
# no /, stays as it is. An entry of EXTRA_MOUNTS may have options of `-v`: those
# that --mount knows by another name go by that; :z and :Z, which have docker
# relabel the folder for SELinux, and nocopy it does not know, so one with them
# stays a `-v`. The same bind twice is handed over once: docker takes that of a
# `-v`, and refuses it of a --mount. _bound_at gets the place of each in the container.
_bound_files=() _bound_at=()
_binds_sure() {
  local _bs_n _bs_i _bs_o _bs_m _bs_more _bs_v _br_src _br_dst _br_opts
  local -a _bs_new=() _bs_os=()
  local -A _bs_had=()
  for _bs_n; do
    local -n _bs_f="$_bs_n"
    _bs_new=()
    for (( _bs_i = 0; _bs_i < ${#_bs_f[@]}; _bs_i++ )); do
      if [[ "${_bs_f[_bs_i]}" != -v && "${_bs_f[_bs_i]}" != --mount ]] || (( _bs_i + 1 >= ${#_bs_f[@]} )); then
        _bs_new+=("${_bs_f[_bs_i]}"); continue
      fi
      _bs_v="${_bs_f[_bs_i + 1]}"; _bs_i=$(( _bs_i + 1 ))
      _bind_read "${_bs_f[_bs_i - 1]}" "$_bs_v"
      if [[ "$_br_src" == /* && ! -d "$_br_src" ]]; then _bound_files+=("$_br_src"); fi
      _bound_at+=("$_br_dst")
      _bs_m="" _bs_more="" _bs_os=()
      [[ -z "$_br_opts" ]] || IFS=, read -r -a _bs_os <<< "$_br_opts"
      for _bs_o in ${_bs_os[@]+"${_bs_os[@]}"}; do
        case "$_bs_o" in
          # Two of a kind docker refuses of a `-v`. Of a --mount it takes the last: ro,rw,
          # which the launcher counts as read-only and does not look into, was writable.
          ro|rw) [[ -z "$_bs_m" ]] || { _bs_more=-; break; }; _bs_m="$_bs_o" ;;
          cached|delegated|consistent) [[ "$_bs_more" != *,consistency=* ]] || { _bs_more=-; break; }
            _bs_more+=",consistency=$_bs_o" ;;
          shared|slave|private|rshared|rslave|rprivate) [[ "$_bs_more" != *,bind-propagation=* ]] || { _bs_more=-; break; }
            _bs_more+=",bind-propagation=$_bs_o" ;;
          *) _bs_more=-; break ;;
        esac
      done
      if [[ "${_bs_f[_bs_i - 1]}" == --mount || "$_br_src" != /* || "$_bs_more" == - ]]; then
        _bs_new+=("${_bs_f[_bs_i - 1]}" "$_bs_v"); continue
      fi
      _bind_sure _bs_v "$_br_src" "$_br_dst" "$_bs_m"; _bs_v+="$_bs_more"
      [[ -z "${_bs_had[$_bs_v]:-}" ]] || continue
      _bs_had[$_bs_v]=1; _bs_new+=(--mount "$_bs_v")
    done
    _bs_f=(${_bs_new[@]+"${_bs_new[@]}"})
    unset -n _bs_f
  done
}

# _lc <variable> <text>: sets it to the text in small letters, as git and a disk that ignores
# case take them, whatever your language does with them: in Turkish the small I is no i, so
# .GIT, which is .git there, was none here, and was not protected. Letters beyond ASCII stay.
_lc() {
  local LC_ALL=C
  printf -v "$1" %s "${2,,}"
}
# _like <text> <pattern>: whether the text in such letters matches it.
# shellcheck disable=SC2053  # a pattern
_like() {
  local LC_ALL=C
  [[ "${1,,}" == $2 ]]
}

# _overlay_buildable <launcher> <its destination> <mount source> <mount destination>:
# can docker be handed the overlay and every pin between the mount root and it,
# intact? One test for the overlay loop and for SANDBOX_LAUNCHER_MAX's count, so
# the count cannot credit an overlay the loop will not make.
# _term <text>: text a scan found — a name the agent chose — made safe to print on
# the host's terminal: control characters become `?`, so an ESC ] 0 ; … BEL cannot
# retitle the window or cursor moves rewrite the warnings around it (bugs review
# LNCH-3). C0 and DEL, the C1 controls as UTF-8 encodes them (U+009B is a CSI to
# many terminals), and the bidi overrides and isolates that can make a warning
# read as something else (security review of 7b23d2e). Bytes, not a locale's
# classes, so it is the same everywhere; any other non-ASCII name stays readable,
# unlike %q — a raw 0x80-0x9F byte is also a UTF-8 continuation byte, so a lone
# one is left (a UTF-8 terminal does not take it for a control).
_term() {
  local LC_ALL=C s="$1"
  s="${s//[[:cntrl:]]/?}"
  s="${s//$'\xc2'[$'\x80'-$'\x9f']/?}"
  s="${s//$'\xe2\x80'[$'\xaa'-$'\xae']/?}"
  s="${s//$'\xe2\x81'[$'\xa6'-$'\xa9']/?}"
  printf '%s' "$s"
}

# _agent_could_write <dir> <agent uid> <agent gid>: whether the agent may have
# written into a directory the launcher can search but not list, so that what is
# inside (a FIFO, a repository) cannot be trusted unseen. Only the directory's own
# mode is judged; a writable directory inside another user's is not seen
# (LNCH-7). It could if the agent owns it, or its group (the agent's) or the
# other bits give write and search; if it is yours (LNCH-5: a file share that
# remaps ownership, as Docker Desktop and Colima do, shows what the agent made as
# yours, and you can always fix your own); or if it may carry an ACL, whose
# entries are not read: plain only when ls shows the bare mode, or GNU's
# SELinux-context '.' after it — a +, macOS's @ (it hides a +), anything else, or
# an ls that fails counts as one (automated security reviews of 63503a9, 64f8841).
_agent_could_write() {
  [[ -O "$1" ]] || _agent_bits_writable "$@"
}
# _agent_bits_writable <dir> <agent uid> <agent gid>: the mode and ACL half of it,
# apart from yours, so each can be tested on its own (T25g).
_agent_bits_writable() {
  local m a uu=0
  # An ACL entry can grant the agent write access whatever the mode says. getfacl,
  # where there is one, lists them: any beyond user::, group::, other:: and
  # mask:: counts, and a getfacl that fails counts too. Without it, only the +
  # that GNU's, BSD's and uutils' ls print is there to go by: busybox prints
  # none, so any other ls counts as one that saw an ACL (LNCH-6; T25g). uutils is
  # the default ls of recent Ubuntu releases (26.04: 0.10.0, measured with
  # setfacl: `d-wx-wx--x+`, plain `d-wx--x--x`); left out, every unlistable
  # directory there counted as agent-writable (LNCH-21; T25i). Its + marks any
  # extended attribute, an ACL included, so it can only over-report — but its
  # `.` for a security context takes the place of the +, where GNU's keeps the +,
  # so from uutils only the bare mode is plain.
  if command -v getfacl >/dev/null 2>&1; then
    a="$(cd / && getfacl -c -- "$1" 2>/dev/null)" || return 0
    while IFS= read -r m; do
      case "$m" in ''|user::*|group::*|other::*|mask::*) ;; *) return 0 ;; esac
    done <<< "$a"
  else
    case "$(uname -s 2>/dev/null)" in
      Darwin|*BSD|DragonFly) ;;
      *) case "$(cd / && ls --version 2>/dev/null)" in
           *"GNU coreutils"*) ;;
           # 0.1.0 or later: the release that first prints this name came after
           # ACL marking (0.0.24); a build naming itself so with an older number
           # is not taken at its word (automated security review of LNCH-21).
           *"(uutils coreutils) "[1-9]*|*"(uutils coreutils) 0."[1-9]*) uu=1 ;;
           *) return 0 ;;
         esac ;;
    esac
  fi
  m="$(cd / && LC_ALL=C ls -ld "$1" 2>/dev/null)" || m=""; m="${m%% *}"
  if (( uu )); then [[ "$m" =~ ^d[-rwxsStT]{9}$ ]] || return 0
  else [[ "$m" =~ ^d[-rwxsStT]{9}\.?$ ]] || return 0; fi
  [[ -n "$(cd / && find "$1" -maxdepth 0 \( -user "$2" -o \( -group "$3" -perm -0030 \) -o -perm -0003 \) -print 2>/dev/null)" ]]
}

# _unlistable_hint <dir> <indent> <agent uid>: how to make a directory listable —
# chmod it if it is yours, chown or sudo it back if the sandbox identity you chose
# owns it (LNCH-12), otherwise ask its owner (GIT-14).
_unlistable_hint() {
  if [[ -O "$1" ]]; then
    printf '%sRestore: chmod u+rx %s\n' "$2" "$(_q "$1")" >&2
  elif [[ -n "$(cd / && find "$1" -maxdepth 0 -user "$3" -print 2>/dev/null)" ]]; then
    printf '%sIt belongs to the sandbox identity (SANDBOX_UID=%s): sudo chmod u+rx %s, or chown it back.\n' "$2" "$3" "$(_q "$1")" >&2
  else
    printf '%sIt is not yours: ask its owner to make it listable, or leave it out of the writable mounts.\n' "$2" >&2
  fi
}

# _q <name>: a name quoted for the shell, as %q quotes it, safe to show and to
# paste. glibc counts the bidi overrides printable, and %q passed them to the
# terminal (LNCH-8; T52); replacing them with `?`, as _term does, made a pasted
# `rm` a glob (automated security review of f999f25). A name %q cannot render
# for the terminal is written as $'…' with every byte past the plainest ASCII
# as \xHH, which bash turns back into exactly that name.
_q() {
  local qs qi qc qo="" LC_ALL=C
  qs="$(printf '%q' "$1")"
  if [[ "$(_term "$qs")" == "$qs" ]]; then printf '%s' "$qs"; return 0; fi
  for (( qi = 0; qi < ${#1}; qi++ )); do
    qc="${1:qi:1}"
    case "$qc" in
      [A-Za-z0-9/._+,:@%=-]) qo+="$qc" ;;
      *) qo+="$(printf '\\x%02x' "'$qc")" ;;
    esac
  done
  printf "\$'%s'" "$qo"
}

_overlay_buildable() {
  local rest path pin
  _mount_representable "$1" "$2" || return 1
  rest="${1#"$3"/}"; path="$3"; pin="$4"
  while [[ "$rest" == */* ]]; do
    path="$path/${rest%%/*}"; pin="$pin/${rest%%/*}"; rest="${rest#*/}"
    _mount_representable "$path" "$pin" || return 1
  done
  return 0
}

# _link_walk <link>: resolves <link> the way the kernel does — one component at
# a time, from a physical directory, so `..` steps out of where a link really
# led rather than where its text pointed — and prints, NUL-separated, every
# symlink met (its physical path; <link> first), "^" and every directory a `..`
# steps out of (swap it for a link and the way changes), then "=" and the final
# path, which need not exist. Stops quietly after 40 links (a loop).
_link_walk() {
  local cur c t
  _cd_bash cur "${1%/*}/" || return 0
  c="${1##*/}"
  printf '%s\0' "$cur/$c"
  _readlink_exact t "$cur/$c" || return 0
  _path_walk "$cur" "$t" 1
}

# _path_walk <physical dir> <path> [<links met so far>]: the walk of <path> from
# <physical dir>, printed as _link_walk prints it — for a path that is not a
# link's target, such as a file a git config includes.
_path_walk() {
  local cur="$1" rest c t n="${3:-0}" steps=0 dots=0
  if [[ "$2" == /* ]]; then cur=""; rest="${2#/}"; else rest="$2"; fi
  # /proc and /dev/fd (on Linux a link into /proc/self, on macOS a filesystem of
  # its own) name another place for each process: git resolves /proc/self/cwd/x
  # from where git runs, this launcher from where it runs, and a way through one
  # judged here was judged somewhere git never goes (bugs review GIT-110). The
  # walk ends there `?<where>`, unchecked; from / too, which a base can be.
  if [[ "$cur" == / ]]; then cur=""; fi
  if _walk_perproc_step "$cur"; then printf '?%s\0' "$cur"; return 0; fi
  while [[ -n "$rest" ]]; do
    # Two budgets, for every step however it arrives: each link splices its
    # target in, so a short value through 40 links of `./././…` cost 14 s (review
    # of batch 9, finding 2). 256 steps that move the walk, and 1024 empty and
    # `.` ones, which the kernel does not count: a gitdir padded with 300 `./` is
    # an ordinary way (G290). Not more: each costs the slicing of what is left,
    # so 4000 took 3.4 s, and a core.worktree too long to enter is refused
    # before it is walked (_git_wt_long). And what is left is cut at 8192 bytes
    # after each link splices its target in: 40 links of 4 KB of ./ each had
    # every step copy 160 KB, 44 s a walk (the review of the second round). Cut short — by either, or past 40 links — the walk
    # ends `?<where>`, which _walk_exposed takes for a step the agent can change:
    # a way not followed to the end is not known to be safe.
    c="${rest%%/*}"
    if [[ "$rest" == */* ]]; then rest="${rest#*/}"; else rest=""; fi
    if [[ -z "$c" || "$c" == . ]]; then
      if (( ++dots > 1024 )); then printf '?%s\0' "${cur:-/}"; return 0; fi
      continue
    fi
    if (( ++steps > 256 )); then printf '?%s\0' "${cur:-/}"; return 0; fi
    case "$c" in
      ..) if [[ -n "$cur" ]]; then printf '^%s\0' "$cur"; fi; cur="${cur%/*}"; continue ;;
    esac
    if [[ -L "$cur/$c" ]]; then
      if (( ++n > 40 )); then printf '?%s\0' "$cur/$c"; return 0; fi
      printf '%s\0' "$cur/$c"
      _readlink_exact t "$cur/$c" || return 0
      if [[ "$t" == /* ]]; then cur=""; rest="${t#/}${rest:+/$rest}"; else rest="$t${rest:+/$rest}"; fi
      # At the directory, never the link: a cut is no way the kernel ends.
      if (( ${#rest} > 8192 )); then printf '?%s\0' "${cur:-/}"; return 0; fi
    else
      # In a directory it cannot search, -L above is false for any name, so a
      # link there would be walked as a directory: end at the directory, a step
      # not judged (bugs review GIT-114). One that is not there is walked on, as
      # git and the kernel would fail it.
      if [[ -d "${cur:-/}" && ! -x "${cur:-/}" ]]; then printf '?%s\0' "${cur:-/}"; return 0; fi
      cur="$cur/$c"
      if _walk_perproc_step "$cur"; then printf '?%s\0' "$cur"; return 0; fi
    fi
  done
  printf '=%s\0' "${cur:-/}"
}

# _walk_perproc_step <path>: whether <path> lies in /proc or /dev/fd, which
# name another place for each process (GIT-110), or in a procfs mounted
# elsewhere (a toolbox's /run/host/proc, from mountinfo: _win_mounts, which
# run_container and launcher_ro_overlay read before any walk; GIT-115). Without regard to case,
# as macOS's root filesystem takes /Dev/fd for /dev/fd.
_walk_perproc_step() {
  local _wps="${1,,}" _wpm
  [[ "$_wps" == /proc || "$_wps" == /proc/* || "$_wps" == /dev/fd || "$_wps" == /dev/fd/* ]] && return 0
  for _wpm in ${_wm_proc[@]+"${_wm_proc[@]}"}; do
    _wpm="${_wpm,,}"
    [[ "$_wps" == "$_wpm" || "$_wps" == "$_wpm"/* ]] && return 0
  done
  return 1
}

# _walk_perproc <physical dir> <path>: whether the way to <path> from <dir>
# cannot be followed as git follows it (_path_walk ending `?`): through /proc or
# /dev/fd, which git resolves in its own process (GIT-110), or cut short by the
# walk's budgets: a pointer padded past one with slashes or ./ reached /proc for
# git and was resolved here from the launcher's own directory (review of the
# GIT-110 fix). Not one cut short at a link past the 40th that the kernel cannot
# follow either (ELOOP: its own limit is 40 on Linux, 32 on macOS): git cannot
# follow it, and a link loop on a worktree's way is a broken worktree (G290).
_walk_perproc() {
  local -a _wpw=()
  local _wpe _wpf="$2"
  _wpp_dir=""
  [[ "$_wpf" == /* ]] || _wpf="$1/$2"
  mapfile -d '' -t _wpw < <(_path_walk "$1" "$2")
  for _wpe in ${_wpw[@]+"${_wpw[@]}"}; do
    [[ "$_wpe" == \?* ]] || continue
    _wpe="${_wpe#\?}"
    if [[ -L "$_wpe" ]] && ! _walk_perproc_step "$_wpe" && [[ ! -e "$_wpf" ]]; then continue; fi
    # A directory the walk cannot search (GIT-114): what lies past it, a link
    # into /proc among it, is not known. Left to the agent's reach: another
    # user's the agent cannot enter hides nothing it planted (_agent_reaches;
    # with the agent's identity unknown, as in pointer_already_mounted_as, every one counts).
    # Named in _wpp_dir, for the refusal to name with the chmod that restores it.
    if [[ -d "$_wpe" && ! -x "$_wpe" ]] && ! _walk_perproc_step "$_wpe"; then
      if [[ -n "${uid:-}" && -n "${gid:-}" ]] && ! _agent_reaches "$_wpe" "$uid" "$gid" "$(id -u)"; then continue; fi
      _wpp_dir="$_wpe"
    fi
    return 0
  done
  # A walk ends `=` or `?`; one that ends otherwise stopped at a link it could not
  # read, swapped as it was walked, and is not known to be safe (the review of
  # the GIT-110 fix).
  (( ${#_wpw[@]} )) || return 0
  [[ "${_wpw[-1]}" == =* || "${_wpw[-1]}" == \?* ]] || return 0
  return 1
}

# _hook_runs <path>: whether git may run the hook at <path>: a regular file it
# can execute, as this launcher sees it, or a link whose way this launcher
# cannot follow as git does (_link_walk ending `?`: through /proc or /dev/fd,
# or cut short), whatever -x says from here (GIT-110). A dangling link, or one
# to /dev/null, which disables a hook, is no hook.
_hook_runs() {
  [[ -f "$1" && -x "$1" ]] && return 0
  [[ -L "$1" ]] || return 1
  local -a _hrw=()
  local _hre
  mapfile -d '' -t _hrw < <(_link_walk "$1")
  for _hre in ${_hrw[@]+"${_hrw[@]}"}; do
    if [[ "$_hre" == \?* ]]; then return 0; fi
  done
  return 1
}

# _readlink_exact <var> <link>: a link's target, byte for byte — $(readlink)
# alone would drop any trailing newlines the target itself ends with. -n, not
# stripping one newline after the fact: macOS readlink adds its newline only
# when the target does not already end in one, so stripping ate the target's.
_readlink_exact() {
  local out
  out="$(readlink -n -- "$2" && printf x)" || return 1
  printf -v "$1" '%s' "${out%x}"
}

# container_env_filter <file> <its text> <lines-out> <keys-out> <docker run args>...: the lines
# of container.env that may go to the container, as env-file lines, and the names they set.
# <file> is for the messages; the text is _app_env_read's. Names that <keys-out> holds already
# are an earlier file's, which wins: their lines are passed over here, bare ones too, so that a
# name of both goes to docker once, and container.local.env and container.env are judged as one.
#
# container.env is the project's APPLICATION environment (DB_HOST, POSTGRES_*), and
# whoever can commit to the project writes it. `docker run --env-file` hands it to the
# ROOT entrypoint, where XTABLES_LIBDIR chooses the plugins iptables loads and
# ALLOWLIST_CIDRS_FILE the firewall's own allowlist — and every tool root runs reads
# keys of its own, so no deny-list closes that. The entrypoint therefore sets every key
# named in AI_CONTAINER_ENV_KEYS aside before it reads anything, and hands them back
# only to processes that run as the sandbox user (entrypoint.sh: stash_app_env()). What
# is left for this side, each refused with a WARNING naming the line (never the value)
# while the launch goes on:
#   - what acts before the entrypoint's first line can: the loader, env(1)'s PATH search
#     for the `#!/usr/bin/env bash` interpreter, bash's own start-up — env_key_denied;
#   - what the entrypoint could not set aside, or give back unchanged: a name that is not
#     a shell variable (bash passes `a.b=1` on and cannot unset it), bash's own variables,
#     HOME/USER/LOGNAME (the container sets them for the sandbox user), and a key this
#     launch passes with -e (setting it aside would unset the launcher's value) — read
#     from the docker run arguments themselves, so it cannot drift from them;
#   - knobs only root reads (SELF_HEALING_ENABLED, ALLOW_IPV6_BYPASS, the allowlist
#     and capture settings): from here they would silently do nothing, so the
#     warning says so, and where the two user-facing ones belong;
#   - the names stash_app_env uses itself (_aice_*), which it could not set aside;
#   - what sends the host's GITLAB_TOKEN to another server than GITLAB_HOST names,
#     while this launch passes one, and what redirects a stored login too
#     (GITLAB_API_HOST, CI auto-login) whenever glab is on; and the servers Heroku's
#     CLI would send its login to, whenever that is on.
#
# Parsed exactly as docker parses an env-file (measured against the docker CLI): a BOM
# is dropped from line 1, leading Unicode whitespace (Go's unicode.IsSpace) from every
# line, and one trailing CR; `#` starts a comment only as the first character left; a
# value is literal (quotes, `#`, trailing spaces kept); a bare NAME is passed bare, so
# docker still takes it from this shell's environment or drops it. A line docker would
# refuse — whitespace or nothing before `=` (`export NAME=` is the common one), invalid
# UTF-8, a NUL, more than 65535 bytes — would stop the whole launch; here only that line
# is refused. So is a value still ending in CR after the one docker drops: forwarded,
# docker would drop that one too.
container_env_filter() {
  local file="$1" text="$2"
  local -n _cef_lines="$3" _cef_keys="$4"
  shift 4
  local -A launcher=() seen=() passthrough=() earlier=()
  # A bare NAME takes the value docker finds in THIS shell, so it is the host's
  # secret, not the file's: only names this machine lists pass that way
  # (SANDBOX_ENV_PASSTHROUGH, machine-only; bugs review ENV-6).
  local _pt; local -a _pts=()
  read -ra _pts <<< "${SANDBOX_ENV_PASSTHROUGH:-}"
  for _pt in ${_pts[@]+"${_pts[@]}"}; do passthrough[$_pt]=1; done
  local prev="" a
  for a in "$@"; do
    [[ "$prev" == -e ]] && launcher["${a%%=*}"]=1
    prev="$a"
  done
  # keys_len: the length so far of "AI_CONTAINER_ENV_KEYS=<name> <name>…" — the
  # variable's own name, then a separator (= or space) and a name per key.
  local keys_var=AI_CONTAINER_ENV_KEYS
  local LC_ALL=C n=0 refused=0 raw line name why ws keys_len=${#keys_var}
  for name in ${_cef_keys[@]+"${_cef_keys[@]}"}; do earlier[$name]=1; keys_len=$((keys_len + 1 + ${#name})); done
  local -a uws=(
    $'\xc2\x85' $'\xc2\xa0' $'\xe1\x9a\x80'                                   # U+0085 U+00A0 U+1680
    $'\xe2\x80\x80' $'\xe2\x80\x81' $'\xe2\x80\x82' $'\xe2\x80\x83' $'\xe2\x80\x84' # U+2000…
    $'\xe2\x80\x85' $'\xe2\x80\x86' $'\xe2\x80\x87' $'\xe2\x80\x88' $'\xe2\x80\x89'
    $'\xe2\x80\x8a'                                                           # …U+200A
    $'\xe2\x80\xa8' $'\xe2\x80\xa9' $'\xe2\x80\xaf' $'\xe2\x81\x9f' $'\xe3\x80\x80' # U+2028 U+2029 U+202F U+205F U+3000
  )
  while IFS= read -r raw || [[ -n "$raw" ]]; do
    n=$((n + 1)); why=""
    # First, and then only its beginning is looked at: what follows takes long on a long line.
    if (( ${#raw} > 65535 )); then why="it is longer than docker reads (65535 bytes)"; raw="${raw:0:256}"; fi
    line="${raw%$'\r'}"
    (( n == 1 )) && line="${line#$'\xef\xbb\xbf'}"
    while :; do
      case "$line" in [[:space:]]*) line="${line:1}"; continue ;; esac
      for ws in "${uws[@]}"; do
        if [[ "$line" == "$ws"* ]]; then line="${line:${#ws}}"; continue 2; fi
      done
      break
    done
    [[ "$line" == '#'* || ( -z "$line" && -z "$why" ) ]] && continue
    name="${line%%=*}"
    [[ "$name" == [A-Za-z_]* && "$name" != *[!A-Za-z0-9_]* && -n "${earlier[$name]:-}" ]] && continue
    if [[ -n "$why" ]]; then :
    elif [[ "$line" == *"$_app_env_nul"* ]]; then why="it holds a NUL byte"
    elif [[ "$line" == *[![:ascii:]]* ]] && ! _utf8_valid "$line"; then why="it is not valid UTF-8"
    elif [[ "$line" == *$'\r' ]]; then why="its value ends in a carriage return"
    elif [[ -z "$name" ]]; then why="it has no name before the ="
    elif [[ "$name" == export[[:blank:]]* ]]; then why="docker does not take 'export': write NAME=value"
    elif [[ "$name" == *[[:blank:]]* ]]; then why="its name holds whitespace"
    elif [[ "$name" != [A-Za-z_]* || "$name" == *[!A-Za-z0-9_]* ]]; then why="its name is not a shell variable name"
    elif env_key_denied "$name"; then why="$name acts on the container's first process before it can be set aside"
    elif [[ -n "${launcher[$name]:-}" ]]; then
      [[ "$line" == *=* ]] || continue               # a bare one asks for just that
      # The plugins' settings: a project sets them here as well, so both is usual.
      case "$name" in
        WORKFLOWS_ANSWER_RECOMMENDED|WORKFLOWS_FABLE_ESCALATION)
          [[ "${line#*=}" != "${!name:-}" ]] || continue ;;
      esac
      why="the launcher sets $name itself"
      [[ "$name" != GITLAB_HOST ]] || why+=": set it beside GITLAB_TOKEN, in sandbox.local.env or your shell"
    elif [[ "$line" != *=* && -z "${passthrough[$name]:-}" ]] \
         && { { [[ "$name" == GITLAB_TOKEN ]] && is_active gitlab-cli; } || { [[ "$name" == HEROKU_API_KEY ]] && is_active heroku-cli; }; }; then
      why="it has no value here: set $name in sandbox.local.env"
    elif [[ "$line" != *=* && -z "${passthrough[$name]:-}" ]]; then
      # Not which one: what stands alone on a line can be a token, or the next line of a key.
      why="it is a name with no value. For a value of your own write NAME=value into container.local.env; to pass this machine's, list the name in SANDBOX_ENV_PASSTHROUGH (sandbox.local.env)"
    else
      case "$name" in
        HOME|USER|LOGNAME) why="the container sets $name for the sandbox user" ;;
        # bash assigns these itself, or will not let them go, so the shell would
        # hold bash's value rather than the file's. Measured on bash 5.1 and 5.2;
        # tests/test-env-file.sh re-measures whichever bash runs it.
        BASH|BASHOPTS|BASHPID|BASH_*|COMP_*|COMPREPLY|COPROC*|DIRSTACK|EPOCHREALTIME|EPOCHSECONDS)
          why="$name is bash's own variable" ;;
        EUID|FUNCNAME|GROUPS|HISTCMD|LINENO|MAPFILE|OLDPWD|OPTARG|OPTERR|OPTIND|PIPESTATUS|PPID)
          why="$name is bash's own variable" ;;
        PS1|PS2|PWD|RANDOM|READLINE_*|REPLY|SECONDS|SHLVL|SRANDOM|UID|_)
          why="$name is bash's own variable" ;;
        AI_CONTAINER_ENV_KEYS|_aice_*) why="$name is reserved for the launcher and the entrypoint" ;;
        # Knobs only the container's root setup reads (entrypoint.sh and the
        # daemons it starts as root); tests/test-env-file.sh fails if one is added
        # there without landing here or in the -e flags.
        SELF_HEALING_ENABLED|ALLOW_IPV6_BYPASS)
          why="only the container's root setup reads $name, and container.env does not reach it: set it in sandbox.env" ;;
        ALLOWLIST_DOMAINS_FILE|ALLOWLIST_CIDRS_FILE|ALLOWLIST_PROXY_DOMAINS_FILE|ALLOWLIST_IPV4_SET)
          why="only the container's root setup reads $name, and container.env does not reach it" ;;
        ALLOWLIST_IPV6_SET|BLOCKED_CAPTURE_ENABLED|BLOCKED_INTERNAL_DIR|NFLOG_GROUP|DISCOVERY_INTERNAL_DIR)
          why="only the container's root setup reads $name, and container.env does not reach it" ;;
        # Read as root by the entrypoint's Android SDK steps; the launcher sets both
        # itself when android-sdk=ON, and with it off they must not arrive at all.
        ANDROID_HOME|AI_ANDROID_SDK_PACKAGES)
          why="the launcher sets $name when android-sdk=ON in sandbox.conf, and container.env does not reach the container's root setup" ;;
        # And for its checks of the mounts: the second goes in on a Mac alone, and the
        # third with claude-code=ON.
        AI_LAUNCHER_ANCHOR|AI_LAUNCHER_LIST|AI_CLAUDE_SESSIONS)
          why="the launcher sets $name for the check of the mounts, and container.env does not reach the container's root setup" ;;
        # The same for the entrypoint's refresh of the container's copies.
        AI_CONTAINER_COPIES)
          why="the launcher sets $name when a container works in copies, and container.env does not reach the container's root setup" ;;
        # Each of these sends glab's token to another server although this launch
        # passes GITLAB_HOST with it (measured one by one, glab 1.141.0), and
        # whoever commits container.env would choose that server. GITLAB_API_HOST and
        # CI auto-login do so with a login stored in the group too. A bare name takes
        # this machine's value. Only what names glab's server: container.env can still
        # run a command in the agent's shell (GIT_CONFIG_*), as the project's own
        # code can, and that code reads the token (docs/security.md).
        GITLAB_API_HOST|GLAB_ENABLE_CI_AUTOLOGIN)
          if [[ "$line" == *=* ]] && is_active gitlab-cli; then
            why="$name can send a GitLab login to another server (for a separate API host, use 'glab auth login --api-host')"
          fi ;;
        GITLAB_REPO|GLAB_CONFIG_DIR|XDG_CONFIG_HOME|XDG_CONFIG_DIRS)
          if [[ "$line" == *=* && -n "${launcher[GITLAB_TOKEN]:-}" ]]; then
            why="$name can send your GITLAB_TOKEN to another server than GITLAB_HOST names"
          fi ;;
        # The same for Heroku's CLI (11.15.0), each measured to send the login or
        # HEROKU_API_KEY to the server it names, but HEROKU_CI_WEBSOCKET_URL, whose
        # code was read. With no key passed too: a login stored in the group goes the
        # same way. Case 855 fails when a release brings a name that is not here.
        HEROKU_HOST|HEROKU_LOGIN_HOST|HEROKU_GIT_HOST|HEROKU_PARTICLEBOARD_URL|HEROKU_DATA_HOST|HEROKU_POSTGRESQL_HOST|HEROKU_REDIS_HOST|HEROKU_EXEC_URL|HEROKU_CI_WEBSOCKET_URL|HEROKU_ANALYTICS_URL|PGDIAGNOSE_URL)
          if [[ "$line" == *=* ]] && is_active heroku-cli; then
            why="$name can send your Heroku login to another server"
          fi ;;
        # This machine's own token for glab, by each name that glab takes one from. From
        # here no GITLAB_HOST would go with it, and container.env could name the server, under
        # more names than one; from sandbox.local.env the launcher passes both.
        GITLAB_TOKEN|GITLAB_ACCESS_TOKEN|OAUTH_TOKEN)
          if [[ "$file" == "$script_dir/container.local.env" ]] && is_active gitlab-cli; then
            why="glab would send $name to whatever server container.env names. For glab, set GITLAB_TOKEN in sandbox.local.env, where GITLAB_HOST goes with it"
          fi ;;
        # With a key that the launcher passes it keeps the group's .netrc out, which git reads
        # before it asks for a key. It knows of none that stands here.
        HEROKU_API_KEY)
          if [[ "$file" == "$script_dir/container.local.env" ]] && is_active heroku-cli; then
            why="beside $name from here the group's stored login would still be in the container: set it in sandbox.local.env"
          fi ;;
      esac
    fi
    if [[ -n "$why" ]]; then
      (( ++refused > 100 )) || printf 'WARNING: %s line %d not passed to the container: %s.\n' "$file" "$n" "$why" >&2
      continue
    fi
    # Every name travels in one value, AI_CONTAINER_ENV_KEYS=…, and the kernel caps
    # one environment string at 128 KiB with its NUL (MAX_ARG_STRLEN): past that
    # the container could not start at all.
    if [[ -z "${seen[$name]:-}" ]] && (( keys_len + 1 + ${#name} > 131071 )); then
      printf 'WARNING: %s line %d not passed to the container: too many variables — their names no longer fit in one value.\n' "$file" "$n" >&2
      continue
    fi
    _cef_lines+=("$line")
    [[ -n "${seen[$name]:-}" ]] || { seen[$name]=1; _cef_keys+=("$name"); keys_len=$((keys_len + 1 + ${#name})); }
  done < <(printf '%s' "$text")
  (( refused <= 100 )) || printf 'WARNING: %s: %d more lines are not passed to the container either.\n' "$file" "$((refused - 100))" >&2
}

# What stands for a NUL in the text of an env-file, since bash can hold none: no UTF-8 has it.
_app_env_nul=$'\xff\xfe' _app_env_max=1048576
# _app_env_read <file> <own: its name, or nothing> <text-out>: reads an env-file, once, so that
# what is judged is what docker gets. own: one of the launcher's own two, by its name in the
# launcher's own folder, entered by _ac_in_dir, and only a regular file that is no link: a link
# could lead to any file of the host's. Another one is what SANDBOX_ENV_FILE names, which is
# the user's own word, and may be a link. Status: 0 read; 1 there is none; 2 the folder is
# another one now (_ac_in_dir says it); 3 no regular file; 4 cannot be read; 5 too large.
_app_env_read() {
  local file="$1" own="$2" end=""
  local -n _aer_text="$3"
  local LC_ALL=C
  local -a parts=()
  _aer_text=""
  # Its last word, behind a NUL, says how it went: a reader that dies says nothing.
  mapfile -d '' -t parts < <(
    set +e
    if [[ -n "$own" ]]; then
      _ac_in_dir "$script_dir" || { printf '\0folder'; exit; }
      [[ -e "./$own" || -L "./$own" ]] || { printf '\0none'; exit; }
      [[ -f "./$own" && ! -L "./$own" ]] || { printf '\0kind'; exit; }
      _rd_here=1 _rd_run "./$own" bash -c "$_obs_read_prog" _ "./$own" "$_launcher_stat_gnu" "$((_app_env_max + 1))" 2>/dev/null
    else head -c "$((_app_env_max + 1))" -- "$file" 2>/dev/null
    fi && printf '\0read')
  (( ${#parts[@]} > 0 )) && end="${parts[-1]}" && unset 'parts[-1]'
  case "$end" in read) ;; folder) return 2 ;; none) return 1 ;; kind) return 3 ;; *) return 4 ;; esac
  printf -v _aer_text "%s$_app_env_nul" ${parts[@]+"${parts[@]}"}
  _aer_text="${_aer_text%"$_app_env_nul"}"
  (( ${#_aer_text} <= _app_env_max )) || { _aer_text=""; return 5; }
}

# container_env_load <lines-out> <keys-out> <docker run args>...: what goes into the container
# of container.local.env, this machine's own, and of container.env, which can be in git: the
# first wins. Or of the file that SANDBOX_ENV_FILE names, instead of both. A file that is not
# read is named, and the launch goes on; not where the launcher's folder is another one now.
container_env_load() {
  local _cel_lines="$1" _cel_keys="$2" n shown text rc
  local -a names=(container.local.env container.env)
  shift 2
  if [[ -n "${SANDBOX_ENV_FILE:-}" ]]; then
    names=("")
    if [[ ! -f "$SANDBOX_ENV_FILE" ]]; then
      printf 'WARNING: SANDBOX_ENV_FILE=%s not found — skipping.\n' "$SANDBOX_ENV_FILE" >&2; names=()
    fi
    n="$script_dir/container.local.env"
    [[ ! -e "$n" || "$n" -ef "$SANDBOX_ENV_FILE" ]] || printf 'NOTE: %s is not read: SANDBOX_ENV_FILE names another file.\n' "$n" >&2
  fi
  for n in ${names[@]+"${names[@]}"}; do
    shown="${n:+$script_dir/}${n:-$SANDBOX_ENV_FILE}" text="" rc=0
    _app_env_read "$shown" "$n" text || rc=$?
    case "$rc" in
      0) printf 'Injecting project env-file: %s\n' "$shown" >&2
         container_env_filter "$shown" "$text" "$_cel_lines" "$_cel_keys" "$@" ;;
      1) ;;
      2) exit 1 ;;
      3) printf 'WARNING: %s is a link, or no file, and is not read. To use a file from another place, name it by SANDBOX_ENV_FILE in sandbox.local.env, which is then read instead of both.\n' "$shown" >&2 ;;
      5) printf 'WARNING: %s is larger than 1 MiB, and is not read.\n' "$shown" >&2 ;;
      *) printf 'WARNING: %s cannot be read, so nothing of it goes into the container.\n' "$shown" >&2 ;;
    esac
  done
}

# _agent_reaches <dir> <agent-uid> <agent-gid> <your-uid>: whether the agent
# could reach into <dir>, by launcher_dirs_in's rule: the agent owns it, so can
# chmod it back; you own it, which on a share that remaps ownership (Docker
# Desktop, Colima) is what the agent made, whatever its uid (LNCH-25); or its
# mode lets the agent's single group, or others, search it. Read with stat, not
# `find <dir> -maxdepth 0`: BSD find refuses a start point it cannot read and
# evaluates nothing, so on macOS a directory at mode 000 matched no rule
# (LNCH-28). A stat that fails counts as reachable.
_agent_reaches() {
  local x o g m
  if (( _launcher_stat_gnu )); then x="$(stat -c '%u %g %a' -- "$1" 2>/dev/null)" || return 0
  else x="$(stat -f '%u %g %Lp' -- "$1" 2>/dev/null)" || return 0
  fi
  read -r o g m <<< "$x"
  [[ "$o" =~ ^[0-9]+$ && "$g" =~ ^[0-9]+$ && "$m" =~ ^[0-7]+$ ]] || return 0
  [[ "$o" != "$2" && "$o" != "$4" ]] || return 0
  if [[ "$g" == "$3" ]]; then (( 8#$m & 8 )); else (( 8#$m & 1 )); fi
}

# launcher_dirs_in <launchers-out> <unreadable-out> <dir> <agent-uid> <agent-gid> <your-uid>: appends every
# launcher directory below <dir> — matched by CONTENT, a directory holding both
# sandbox.sh and sandbox-common.sh, which is what the host runs `./sandbox.sh`
# from (a project's .ai-containers/ copy, or an ai-containers checkout itself;
# sandbox.sh may be a symlink) — and every directory the search cannot see into
# although the agent (<uid>/<gid>) could reach inside it: one it owns, so can
# chmod back, one of yours, which on a share that remaps ownership (Docker
# Desktop, Colima) is what the agent made, whatever its uid, as
# _agent_could_write() counts it (LNCH-25), or one whose mode lets it search.
# A directory nobody but its owner can enter (a database's data directory,
# say) hides nothing the agent can touch, so it is not reported. Mode bits decide the agent's side; the kernel
# (-r/-x) decides yours. To six levels down, pruning dependency and VCS trees:
# it runs on every launch over every writable mount, measured at a few
# hundredths of a second over a ~/dev full of repos (far slower on a WSL drvfs
# path under /mnt/<drive>). NUL-delimited, and always returns 0.
launcher_dirs_in() {
  # shellcheck disable=SC2178  # nameref: shellcheck does not model `local -n`
  local -n _ldi_out=$1 _ldi_unr=$2
  local f
  local -a hits=()
  mapfile -d '' -t hits < <(find "$3" -mindepth 1 -maxdepth 7 \
      \( -name node_modules -o -name .git -o -name vendor -o -name .venv -o -name target \) -prune \
      -o -name sandbox.sh \( -type f -o -type l \) -print0 2>/dev/null)
  for f in ${hits[@]+"${hits[@]}"}; do
    if [[ -f "$f" && -f "${f%/sandbox.sh}/sandbox-common.sh" ]]; then _ldi_out+=("${f%/sandbox.sh}"); fi
  done
  # Candidates: a directory of yours whose owner bits deny you (exact — the
  # owner class is all that applies to you), or any directory you do not own
  # (which class applies to you, given supplementary groups and ACLs, only the
  # kernel knows) — in either case only where the agent's own class, from mode
  # bits and its single group, lets it reach in. -r/-x then ask the kernel.
  hits=()
  mapfile -d '' -t hits < <(find "$3" -mindepth 1 -maxdepth 6 \
      \( -name node_modules -o -name .git -o -name vendor -o -name .venv -o -name target \) -prune \
      -o -type d \
         \( \( -user "$6" ! -perm -0500 \) -o ! -user "$6" \) \
         \( -user "$4" -o -user "$6" -o \( -group "$5" -perm -0010 \) -o \( ! -group "$5" -perm -0001 \) \) \
         -print0 2>/dev/null)
  for f in ${hits[@]+"${hits[@]}"}; do
    if [[ ! -r "$f" || ! -x "$f" ]]; then _ldi_unr+=("$f"); fi
  done
  return 0
}

# git_dirs_in <gitdirs-out> <gitfiles-out> <links-out> <unreadable-out> <dir>: appends every
# git directory below <dir>, matched by CONTENT — a directory holding HEAD and
# either config and objects/ (a repository's own, bare or not, or a submodule's
# under .git/modules) or commondir (a linked worktree's, under .git/worktrees) —
# every `.git` FILE (a linked worktree's or a submodule's checkout, naming its git
# directory), every `.git` symlink, and every directory you cannot list that is
# a .git or lies inside one (an agent that owns it could `chmod 000` it in one
# session to hide what is inside from the next scan). Where git runs, a
# submodule's checkout is also found through its git directory's core.worktree,
# wherever it lies — a vendor/ is pruned by name, and submodules commonly live
# in one. Git directories to seven levels down, so a checkout's own .git is
# found to six, as launchers are; dependency trees are pruned outside .git, and
# a .git's object store, refs and logs, which hold nothing that runs.
# NUL-delimited; always returns 0.
# _git_index_read <records-out> <gitdir> <worktree>: the index's records (`ls-files
# -s -z`), read by the host's git WITHOUT the repository: GIT_DIR is a throwaway
# empty repository of the launcher's own, and only GIT_INDEX_FILE is the real
# one. The agent can write a repository's config — an agent-made repository's
# whole — and git reads it, includes and all, before the index: a FIFO include
# hung the launch, /dev/stdin read what you typed, and in a partial clone the
# read fetched a missing tree and ran remote.<name>.uploadpack (GIT-1; review of
# b3d2362). No object store is given either (an alternates file can be a FIFO
# too), so a sparse index, which needs trees to expand, cannot be read: that
# fails, as does any `error:`/`fatal:` git prints while exiting 0 (git 2.34 does
# on a partial read). A missing index records nothing. Fails on any of those.
_git_index_read() {
  # shellcheck disable=SC2178  # nameref: shellcheck does not model `local -n`
  local -n _gir_out=$1
  local g="$2" top="$3" fmt
  _gir_out=()
  # Not where git does not run: a shim would be run for nothing, once per
  # index (re-review of the GIT-24 fix).
  _git_usable || return 1
  [[ -e "$g/index" ]] || return 0
  [[ -f "$g/index" ]] || return 1
  # A split index reads its shared part from beside it, a file the agent can
  # make a FIFO too (re-review of c0d48d9; G37).
  local si
  for si in "$g"/sharedindex.*; do
    if [[ ( -e "$si" || -L "$si" ) && ! -f "$si" ]]; then return 1; fi
  done
  # A sparse index cannot be read this way: even with --sparse, git checks the
  # objects of a sparse index as it loads it, and handing it the object store
  # would hand it files the agent can make FIFOs. It fails, and is named; the
  # cost is that a sparse-index repository's gitlinks are not followed.
  # From the common directory's config for a linked worktree's git directory,
  # which has none of its own: a sha256 repository was read as sha1 and failed
  # (review of 3c754aa).
  local fcfg="$g/config" fcd=""
  if [[ ! -f "$fcfg" && -f "$g/commondir" ]]; then
    _git_ptr_read "$g/commondir" fcd || true
    [[ "$fcd" == /* ]] || fcd="$g/$fcd"
    _cd_phys fcd "$fcd" && fcfg="$fcd/config"
  fi
  fmt="$(_git_file_config "$fcfg" extensions.objectformat 2>/dev/null)" || fmt=sha1
  [[ "$fmt" =~ ^[a-z0-9]{1,16}$ ]] || return 1
  if [[ -z "$_gir_tmp" ]]; then
    # An empty answer is none, whatever mktemp ends with: made a whole path it is the folder one is
    # in, which the launch removes at its end. So the line after it makes none of an empty value either.
    _gir_tmp="$(mktemp -d "${TMPDIR:-/tmp}/ai-launcher-index.XXXXXX")" && [[ -n "$_gir_tmp" ]] || {
      _gir_tmp=""
      if [[ -z "$_gir_tmp_warned" ]]; then
        _gir_tmp_warned=1
        printf 'WARNING: cannot make a temporary directory in %s (TMPDIR); git indexes are not read, so the submodules they record are not followed\n' "$(_q "${TMPDIR:-/tmp}")" >&2
      fi
      return 1
    }
    [[ "$_gir_tmp" == /* ]] || _gir_tmp="${_gir_tmp:+$PWD/$_gir_tmp}"
  fi
  # From /, as _rd_run() starts it.
  if [[ ! -d "$_gir_tmp/$fmt/.git" ]]; then
    ( cd / && GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null \
      exec git init -q --object-format="$fmt" "$_gir_tmp/$fmt" ) >/dev/null 2>&1 || return 1
  fi
  # LC_ALL=C keeps git's error:/fatal: prefixes untranslated (d39480b). The
  # marker starts with a NUL: a git that dies mid-record, printing nothing on
  # stderr, would otherwise glue it onto the cut-off record and pass (G39).
  # Bounded where timeout(1) exists: the FIFO checks above are check-then-use, and
  # a concurrent container could swap the index for a FIFO after them, which
  # blocked the launch for ever (review of the batch 1 hotfix; GIT-4, G44). A
  # timeout is a read that failed.
  # Read once per launch, into a file: ls-files lists the same whatever worktree
  # it is given, so a second mount reading one index reuses the first read, and
  # mapfile reads a file in blocks where it read a pipe a byte at a time — 100k
  # entries cost seconds a read (review of 4e91bf3). A git that exited non-zero,
  # a cut-off record included, is a failed read (G39).
  local _gir_t=() _gir_f _gir_rc
  read -r -a _gir_t <<< "$(_timeout_prefix)"
  _gir_f="${_gir_cache[$g]:-}"
  if [[ -z "$_gir_f" ]]; then
    _gir_f="$_gir_tmp/idx.${#_gir_cache[@]}"; _gir_cache[$g]="$_gir_f"
    _gir_rc=0
    ( cd / && LC_ALL=C GIT_DIR="$_gir_tmp/$fmt/.git" GIT_INDEX_FILE="$g/index" \
      GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null GIT_NO_LAZY_FETCH=1 GIT_ALLOW_PROTOCOL=none \
      exec ${_gir_t[@]+"${_gir_t[@]}"} git -C "$top" -c core.fsmonitor=false --work-tree="$top" ls-files -s -z ) \
      >"$_gir_f" 2>"$_gir_f.err" || _gir_rc=$?
    if (( _gir_rc == 0 )) && grep -qE '^(error|fatal):' "$_gir_f.err" 2>/dev/null; then _gir_rc=1; fi
    printf '%s' "$_gir_rc" > "$_gir_f.rc"
  fi
  if [[ "$(cat "$_gir_f.rc" 2>/dev/null)" != 0 ]]; then _gir_out=(); return 1; fi
  mapfile -d '' -t _gir_out < "$_gir_f"
  return 0
}

# _is_git_dir <dir>: what git takes for a git directory — HEAD, with objects and
# refs (_git_has_store) or a commondir. Not a config: git needs none, and one without was not taken
# for a git directory, so the agent could add a config the host's git then read
# (automated security review of 4a4e30c).
_is_git_dir() {
  # A HEAD that is a link counts too: git takes one (review of 56c91c4; G68).
  # A FIFO counts as well, so that it is refused rather than hidden (G70).
  # A link counts whatever it leads to, a directory too (G71).
  if [[ -L "$1/HEAD" ]] || [[ -e "$1/HEAD" && ! -d "$1/HEAD" ]]; then
    # Beside a HEAD, a commondir that is anything but a directory: a dangling link
    # or a FIFO too, which _git_cd_check() refuses. Taken only where it was, or led
    # to, a regular file, a linked worktree's directory with one was no git
    # directory, and where its repository's own git directory was not taken either
    # (its objects/ moved aside before its first protection) nothing listed it
    # (review of the plan for GIT-78's fix; G188).
    _git_has_store "$1" || [[ -L "$1/commondir" ]] || [[ -e "$1/commondir" && ! -d "$1/commondir" ]] \
      || _git_dir_nocd "$1"
    return
  fi
  # With no HEAD, a regular commondir alone is enough, whatever objects/ and refs/
  # hold: git writes one in every linked worktree's directory, an earlier launch
  # made the ./ placeholder in every other it protected, and either is then bound
  # read-only, a mount point the agent cannot remove. HEAD, objects/ and refs/
  # are not, so moving one aside in one session hid the directory from the next
  # launch (GIT-7; G77, G78; automated security reviews of 855d205, 7429d87).
  # Only one holding the ./ a launch writes (_cd_ours), or lying where git writes
  # one: any regular file by that name was taken, a branch named commondir or a
  # plain file of yours, and _git_cd_check() then refused every launch (bugs
  # review GIT-79; G193). git takes no directory without a HEAD, so one left
  # alone here is none to git until the session writes a HEAD, which the check
  # after it then finds.
  # Where git keeps a linked worktree's directory (worktrees/<name>) any regular
  # commondir still counts: one whose repository was hidden before its first
  # protection, its own HEAD moved aside and its commondir naming a directory of
  # the agent's, was refused before, and left alone here launched in silence
  # (final review of GIT-79's fix; G193).
  if [[ -f "$1/commondir" && ! -L "$1/commondir" ]] && { _cd_wt_loc "$1" || _cd_ours "$1/commondir"; }; then return 0; fi
  _git_dir_nocd "$1"
}
# _git_dir_nocd <dir>: a hooks/ and a config that sets core.worktree, which is
# what a launch leaves bound in a git directory it gave no ./ (GIT-73). The ./
# was what found a protected directory again once a session had moved its HEAD,
# objects/ or refs/ aside; with none, the next launch bound nothing of it, the
# session wrote its config, and the host's git ran it. Whatever else the
# directory holds, a commondir the session made included, which then refuses
# the launch (bugs review GIT-85; G195). Not where git does not run: no config
# is read there, and every repository gets the ./.
_git_dir_nocd() {
  [[ -d "$1/hooks" && -f "$1/config" ]] || return 1
  _gdi_cost=$(( ${_gdi_cost:-0} + 1 ))
  _git_wt_cfg "$1"
}
# _cd_ours <commondir file>: it holds the ./ a launch writes there. Read as
# _git_ptr_read reads it, but a NUL, more than 4096 bytes or any other value is
# "no", not a refusal: this is asked of files that are none of git's. A read cut
# off still refuses the launch (_rd_run). What git writes (../.., libgit2 a full
# path) it writes only in a worktrees/<name> directory, taken by its place.
_cd_ours() {
  local LC_ALL=C _cw_v=""
  _gdi_cost=$(( ${_gdi_cost:-0} + 1 ))
  if IFS= read -r -d '' _cw_v < <(_rd 4097 "$1" 2>/dev/null) || (( ${#_cw_v} > 4096 )); then return 1; fi
  while [[ "$_cw_v" == *[$'\r\n'] ]]; do _cw_v="${_cw_v%?}"; done
  [[ "$_cw_v" == ./ ]]
}
# _gdi_loose_refs <dir>: a directory the scan found by its HEAD that is loose
# refs, not a repository: it lies in or under the refs/ or logs/ of a git
# directory, its objects and refs are regular files with no execute bit for
# anyone, and it has no commondir. A remote whose HEAD is set and that has
# branches objects and refs leaves exactly that in refs/remotes/<name>/, and the
# launch made commondir, config and hooks/ among them, after which git gc failed
# (bugs review GIT-74; G194). The second part is git's own refusal: it takes
# objects and refs by access(X_OK), which a file with no execute bit fails for
# every user, root too (run), and a commondir would move where it looks. Not by
# place alone: a HEAD and an objects/ planted beside a refs/ directory of yours
# would put every repository in it "under a git directory's refs/", and a real
# one's objects is a directory. The scan's candidates only: what a .git file,
# a commondir or a gitdir names is taken as before.
_gdi_loose_refs() {
  local _lr_p="$1" _lr_b
  [[ ! -e "$1/commondir" && ! -L "$1/commondir" ]] || return 1
  [[ -f "$1/objects" && -f "$1/refs" ]] || return 1
  _gdi_cost=$(( ${_gdi_cost:-0} + 1 ))
  # By the mode bits, not `-x`, which answers for this user alone: 0645 is no
  # execute for its owner, and root's git takes it (run). -type f: a link is
  # none, and its own mode need not have the bits (macOS, chmod -h).
  [[ "$(find "$1/objects" "$1/refs" -maxdepth 0 -type f ! -perm -100 ! -perm -010 ! -perm -001 -exec printf x \; 2>/dev/null)" == xx ]] || return 1
  while [[ "$_lr_p" == /*/* ]]; do
    _lr_b="${_lr_p##*/}"; _lr_p="${_lr_p%/*}"
    if [[ "${_lr_b,,}" == refs || "${_lr_b,,}" == logs ]] && _is_git_dir "$_lr_p"; then return 0; fi
  done
  return 1
}
# _gdi_tool_dir <dir>: a directory git-lfs (lfs/), git-annex (annex/) or git-svn
# (svn/) keeps inside the git directory it serves, under .git/modules a
# submodule's: named so, directly inside a directory there, with no HEAD (a link
# counts, as git takes one whose text starts refs/ without following it), no
# config and not both objects and refs. git uses such a directory neither as a
# git directory, which needs a HEAD, nor as the common directory a commondir or
# GIT_COMMON_DIR names, which needs both (run, git 2.56; review of the plan); and
# every git directory a launch protected under .git/modules holds the ./
# commondir it made there, bound read-only, by which the scan takes it
# (_is_git_dir) whatever else it holds. The tools write none of the three: lfs/
# holds objects/ and tmp/, annex/ objects/, an index and journals, svn/ refs/ and
# .metadata. Each got placeholders and binds, under SANDBOX_GIT_MAX (bugs review
# GIT-75; G203). The scan's candidates only, as _gdi_loose_refs; stats, no read.
_gdi_tool_dir() {
  local l; _lc l "$1"
  [[ "$l" == */.git/modules/*/lfs || "$l" == */.git/modules/*/annex || "$l" == */.git/modules/*/svn ]] || return 1
  [[ ! -e "$1/HEAD" && ! -L "$1/HEAD" && ! -e "$1/config" ]] && ! _git_has_store "$1"
}
# _git_has_store <dir>: objects and refs, more than git asks of them: git takes
# them by access(X_OK), an executable file as a directory, and a reftable
# repository keeps working with refs one. Anything there, a link included,
# counts, which only protects more: a directory so planted was no git
# directory to the launcher, and the host's git ran its config (bugs review
# GIT-69; G173).
_git_has_store() { [[ -e "$1/objects" || -L "$1/objects" ]] && [[ -e "$1/refs" || -L "$1/refs" ]]; }
# _is_common_dir <dir>: what git takes for the common directory a commondir names
# — objects and refs, whatever they are (_git_has_store; GIT-69); a HEAD is a
# worktree's, not needed here (automated security review of 236d347).
_is_common_dir() { _git_has_store "$1"; }
# _cd_own <git directory>: it has no commondir, or the ./ placeholder as a
# regular file, so git takes it as its own common directory and the protection
# loop makes and binds its config and hooks there (_git_cd_check(), GIT-67, GIT-68).
_cd_own() {
  local _co=""
  [[ ! -e "$1/commondir" && ! -L "$1/commondir" ]] && return 0
  [[ -f "$1/commondir" && ! -L "$1/commondir" ]] && _git_ptr_read "$1/commondir" _co && [[ "$_co" == ./ ]]
}
# What a refusal over a commondir tells you to do (_cd_way_out(), bugs review
# GIT-70). It used to print one `rm`, of a file chosen by what the directories
# held, and the agent writes what they hold: following it removed the ../.. git
# wrote in a linked worktree's directory, after which git read the config the
# agent had planted beside it, and the next launch started. So the advice is
# built from a few fixed parts, chosen by WHERE the directory lies and by which
# check failed, never by what is in it, each safe if what it says of the
# directory is true, which you know and the launcher cannot:
#   - where git keeps a linked worktree's directory (worktrees/<name>), but not
#     below a modules/ (_cd_in_modules), ../.. is written back, never removed: git then reads the config of the directory it
#     names, which the next launch holds to _git_cd_check()'s rule;
#   - elsewhere git writes no commondir, and it is removed: the directory is
#     then what it was without one, which the agent could make it whenever it
#     could write that file. Not under a read-only overlay, where nothing is
#     bound and only the launch after names what its config sets (GIT-80), git
#     reading it in between, nor where the overlays are not all known;
#   - under a refs/ or logs/ nothing is printed to run: a branch named commondir
#     is such a file, and the `rm` deleted it (run by the plan's reviewer);
#   - a directory is moved out, never removed.
# Any narrower advice is safe too, so a fix here takes a part away.
#
# _cd_wt_loc <dir>: by its place alone, where git keeps a linked worktree's
# directory, and the one place a commondir of ../.. is taken (_git_cd_check()).
# Not .git/modules/worktrees/<name>: that is the git directory of a submodule in
# a folder worktrees, since .git/modules is no repository that could have one.
_cd_wt_loc() { local _wl; _lc _wl "$1"; [[ "${_wl%/*}" == */worktrees && "$_wl" != */.git && "${_wl%/*}" != */.git/modules/worktrees ]]; }
# _cd_in_modules <dir>: where a git directory keeps those of its submodules, by
# their names: a name is the path unless .gitmodules says otherwise, and an agent
# writes that, so it can have .git in it too (a/.git/worktrees/lib). One with
# worktrees in it lies just where a linked worktree of the submodule above would,
# so the place does not tell which it is, and what lies in it is the agent's to
# write. No command is right for both: ../.. in the submodule's has git take the
# folder above for the repository, which the agent can have filled, and no
# commondir in the worktree's has it read the config beside it. So none is
# printed (G358): anywhere below a folder of that name, since it can be a linked
# worktree's (.git/worktrees/w/modules) or a separate git directory's as well,
# and what tells such a one from any other folder is what an agent can write.
_cd_in_modules() { local _im; _lc _im "$1"; [[ "$_im" == */modules/* ]]; }
# _cd_modules_say <dir>: what is said there instead of any command.
_cd_modules_say() {
  local _fd="${_rd_errfd:-2}" _ms_or=""
  _like "$1" '*/.git/modules/*' || _ms_or=", or one of a repository that lies in a folder named modules"
  printf '       By its place %s can be the git directory of\n' "$(_term "$1")" >&"$_fd"
  printf '       a submodule with worktrees in its name, or a linked worktree of a submodule%s.\n' "$_ms_or" >&"$_fd"
  printf '       What is right for the one has your host'\''s git run what the agent wrote for the other, so no\n' >&"$_fd"
  printf '       command is printed here, and none is safe that you make up. Run no git in this whole repository,\n' >&"$_fd"
  printf '       and open it in no editor, which runs git too: git status above a submodule looks into it. The safe\n' >&"$_fd"
  printf '       way is a fresh clone of the whole repository, and this one moved (mv) to a directory you never mount.\n' >&"$_fd"
  # Not cat at once: what lies there can be a FIFO.
  printf '       To look without git: this says what is there, and those that begin with - can be read with\n' >&"$_fd"
  printf '       cat -v. A commondir names the folder whose config and hooks/ git took, seen from where the\n' >&"$_fd"
  printf '       commondir lies; so look there too. Without one git took those beside it, and in any case the\n' >&"$_fd"
  printf '       config.worktree beside it.\n' >&"$_fd"
  printf '         ls -ld %s %s %s %s\n' "$(_q "$1/commondir")" "$(_q "$1/config.worktree")" "$(_q "$1/config")" "$(_q "${1%/*/*}/config")" >&"$_fd"
}
# _cd_refs_loc <path>: under a directory named refs or logs.
_cd_refs_loc() { local _rl="/${1,,}/"; [[ "$_rl" == */refs/* || "$_rl" == */logs/* ]]; }
# _cd_refs_say <name>: what is said there instead of any command.
_cd_refs_say() {
  local _fd="${_rd_errfd:-2}"
  printf '       It lies under a refs or logs directory: where that is a git directory'\''s, a branch or a tag\n' >&"$_fd"
  printf '       whose name ends in %s, or its log, is such a file, and this launcher cannot tell it from\n' "$(_term "$1")" >&"$_fd"
  printf '       git'\''s own. Do not remove it: that deletes the branch. Rename it (a branch: git branch -m),\n' >&"$_fd"
  printf '       or keep that repository out of the writable mounts. No command is printed here.\n' >&"$_fd"
}
# _cd_under_ro <dir>: 0 where a read-only overlay covers it in a writable
# mount's view, 1 where none does, 2 where that is not known: outside the
# overlay pass, and in it until the mounts are scanned, since the binds a
# repository adds (its hooks/) are decided after (_cd_ro_known).
_cd_under_ro() {
  [[ -n "${_cd_ro_known:-}" ]] && declare -p ro_dsts bsrc bdst >/dev/null 2>&1 || return 2
  local _ur_i _ur_r _ur_at
  for _ur_i in ${bsrc[@]+"${!bsrc[@]}"}; do
    [[ "$1" == "${bsrc[_ur_i]}" || "$1" == "${bsrc[_ur_i]}"/* ]] || continue
    _ur_at="${bdst[_ur_i]}${1#"${bsrc[_ur_i]}"}"
    for _ur_r in ${ro_dsts[@]+"${ro_dsts[@]}"}; do
      if [[ "$_ur_at" == "$_ur_r" || "$_ur_at" == "$_ur_r"/* ]]; then return 0; fi
    done
  done
  return 1
}
# _cd_cmd <dir> <what to run there>: a command that enters <dir> physically
# and runs only if that is where it is: a container still running on the tree
# can swap the directory, or one above it, for a link, and `rm <dir>/commondir`
# followed it. The first test says the path holds no link, the second that the
# shell is in it (bash's pwd -P resolves the path again; review of the plan).
_cd_cmd() {
  printf '         (cd -P -- %s && [ "$(pwd -P)" = %s ] && [ . -ef %s ] && %s)\n' "$(_q "$1")" "$(_q "$1")" "$(_q "$1")" "$2" >&"${_rd_errfd:-2}"
}
# _head_say <git dir>: what to do about a HEAD that is no regular file, and no
# link (the protection loop's first check). No command is printed: one that
# wrote HEAD opened a FIFO there, or followed a link put there meanwhile (bugs
# review GIT-76), and one that removed it first and then wrote a branch made a
# directory git took for none a repository, whose config the agent may have
# written (git status ran its core.fsmonitor), put a linked worktree on a branch
# another worktree had, and gave a submodule's git directory, normally at a
# commit, a branch (review of the plan). What to write is said by where the
# directory lies, never by what it holds; refs/ and logs/ are answered before.
_head_say() {
  local t; t="$(_term "$1")"
  printf '       Your host'\''s git takes no repository there while it is a directory, a socket or a device,\n' >&2
  printf '       and reads through a FIFO what the agent writes. If %s is not yours, move it (mv) to a directory you never mount.\n' "$t" >&2
  printf '       If it is yours, once no container runs on this tree, remove what is at %s/HEAD on the host\n' "$t" >&2
  if _cd_wt_loc "$1" && _cd_in_modules "$1"; then
    printf '       without writing into it (it may be a FIFO), and write a regular file there: for a submodule with\n' >&2
    printf '       worktrees in its name holding the commit it was at, which its superproject records; for a linked\n' >&2
    printf '       worktree naming its own branch (ref: refs/heads/<branch>). By its place it can be either.\n' >&2
  elif _cd_wt_loc "$1"; then
    printf '       without writing into it (it may be a FIFO), and write a regular file there naming that\n' >&2
    printf '       worktree'\''s own branch, never one another worktree has checked out (ref: refs/heads/<branch>);\n' >&2
    printf '       a bare repository that only lies in a directory named worktrees: its default branch.\n' >&2
  elif _like "$1" '*/.git/modules/*'; then
    printf '       without writing into it (it may be a FIFO), and write a regular file there holding the commit\n' >&2
    printf '       the submodule was at, which its superproject records.\n' >&2
  else
    printf '       without writing into it (it may be a FIFO), and write a regular file there naming the branch\n' >&2
    printf '       it was on (ref: refs/heads/<branch>).\n' >&2
  fi
  # What git then reads: the HEAD check comes before _git_cd_check, so a
  # commondir there is unchecked, and git takes config and hooks/ from where it
  # leads; naming the directory's own sent the user to the wrong files, and the
  # agent's core.fsmonitor ran (final review of the GIT-76 fix).
  printf '       git then reads %s/config.worktree, and the config and hooks/ of the directory its commondir\n' "$t" >&2
  printf '       names, or its own where it has none: read that commondir and those files first.\n' >&2
}
# _cd_way_out <git dir>: what to do about its commondir, one git does not
# write: a link, no regular file, one this launcher cannot read as git does, or
# any value but git's.
_cd_way_out() {
  local _wo_d="" _wo_ro=0 _wo_fd="${_rd_errfd:-2}" _wo_t
  # Under refs/ or logs/ as spelled, whether or not it can be entered.
  if _cd_refs_loc "$1"; then _cd_refs_say commondir; return 0; fi
  # By its physical path: a .git file's text reached here spelled /. at its end.
  # A name ending in a newline no $(pwd -P) gives back.
  if ! _cd_bash _wo_d "$1" || [[ -z "$_wo_d" || "$_wo_d" == *$'\n' ]]; then
    printf '       %s cannot be entered by a command printed here, so none is: look at it on the host\n' "$(_term "$1")" >&"$_wo_fd"
    printf '       before you remove anything there.\n' >&"$_wo_fd"
    return 0
  fi
  _wo_t="$(_term "$_wo_d")"
  if _cd_refs_loc "$_wo_d"; then _cd_refs_say commondir; return 0; fi
  if _cd_wt_loc "$_wo_d" && _cd_in_modules "$_wo_d"; then
    _cd_modules_say "$_wo_d"
    return 0
  fi
  _cd_under_ro "$_wo_d" || _wo_ro=$?
  if (( _wo_ro == 0 )) || { (( _wo_ro == 2 )) && ! _cd_wt_loc "$_wo_d"; }; then
    printf '       If %s is not yours, move it (mv) to a directory you never mount.\n' "$_wo_t" >&"$_wo_fd"
    if _cd_wt_loc "$_wo_d"; then
      printf '       In a linked worktree'\''s directory git writes ../.. there: write that back by hand.\n' >&"$_wo_fd"
      printf '       A file of yours that only shares the name: rename it.\n' >&"$_wo_fd"
    else
      printf '       If it is a repository of yours, it holds no commondir: git reads %s/config and\n' "$_wo_t" >&"$_wo_fd"
      printf '       %s/hooks once that is gone: read them\n' "$_wo_t" >&"$_wo_fd"
      printf '       before you remove it. A file of yours that only shares the name: rename it.\n' >&"$_wo_fd"
    fi
  elif _cd_wt_loc "$_wo_d"; then
    printf '       git writes ../.. there, in a linked worktree'\''s directory. To put that back, stop every\n' >&"$_wo_fd"
    printf '       container running on this tree, read %s/config.worktree if there is one, and run,\n' "$_wo_t" >&"$_wo_fd"
    printf '       in bash or zsh:\n' >&"$_wo_fd"
    _cd_cmd "$_wo_d" "rm -rf commondir && (set -C; printf '../..\\n' > commondir)"
    printf '       If %s is not yours, move it (mv) to a directory you never mount instead.\n' "$_wo_t" >&"$_wo_fd"
    _lc _wo_t "$_wo_d"; _wo_t="${_wo_t%/*/*}"
    if [[ "$_wo_t" != */.git ]]; then
      printf '       If it is a bare repository of yours that only lies in a directory named worktrees, move\n' >&"$_wo_fd"
      printf '       it out of there instead, and launch again.\n' >&"$_wo_fd"
    fi
    printf '       A file of yours that only shares the name: rename it instead; the command overwrites it.\n' >&"$_wo_fd"
  else
    printf '       If you did not make it, stop every container running on this tree and remove it on the\n' >&"$_wo_fd"
    printf '       host, in bash or zsh:\n' >&"$_wo_fd"
    _cd_cmd "$_wo_d" "rm commondir"
    printf '       git then reads %s/config and %s/hooks: read them first. A directory is not removed by\n' "$_wo_t" "$_wo_t" >&"$_wo_fd"
    printf '       that: move it out. A file of yours that only shares the name: rename it.\n' >&"$_wo_fd"
  fi
}
# _in_writable <path>: inside one of launcher_ro_overlay's writable binds (bsrc).
_in_writable() {
  local _w
  for _w in ${bsrc[@]+"${bsrc[@]}"}; do [[ "$1" == "$_w" || "$1" == "$_w"/* ]] && return 0; done
  return 1
}
# _gd_resolve <dir> <path> <named by> <out-var>: resolve a gitdir:/commondir value
# as git does (physically, relative to <dir>), into <out-var>; a target the agent
# could still make, or reach through a link it can repoint, inside any writable
# bind, is named (capped by the caller's _gdi_warned). Fails if nothing resolves.
_gd_resolve() {
  local -n _gr_out=$4
  local _gr_t _gr_lex _gr_c _gr_ld="" _gr_raw
  _gr_out=""
  if [[ "$2" == /* ]]; then _gr_t="$2"; else _gr_t="$1/$2"; fi
  _gr_raw="$_gr_t"
  _gr_lex="$(_lex_norm "$_gr_t")"
  if ! _cd_phys _gr_t "$_gr_t"; then
    # Where it would be, spelled as on disk, as well as how it is written: in
    # another case it names the same place (GIT-38). Only here: a subshell more
    # for every target that exists cost every launch (third review).
    _canon_lex _gr_c "$_gr_lex"
    if _in_writable "$_gr_lex" || _in_writable "$_gr_c"; then
      # Looked at again after the session: the rescan does not look under a
      # pruned node_modules (GIT-65; G168).
      _git_watch_add "$_gr_lex" "$3"
      if (( ++_gdi_warned <= 5 )); then
        printf 'WARNING: %s names %s, which does not exist; if the agent makes it, your host'\''s git\n' "$(_term "$3")" "$(_term "$_gr_lex")" >&2
        printf '         reads it unprotected until the next launch.\n' >&2
      fi
    fi
    return 1
  fi
  # Through a link: not a case difference, which leads where it is written.
  if [[ "$_gr_lex" != "$_gr_t" ]] && _lex_link_dir _gr_ld "$_gr_raw" \
     && { _in_writable "$_gr_lex" || _in_writable "$_gr_ld"; } && (( ++_gdi_warned <= 5 )); then
    printf 'WARNING: %s reaches %s through a link inside the mount, which the agent can repoint\n' "$(_term "$3")" "$(_term "$_gr_t")" >&2
    printf '         to a git directory this launch did not protect. Name the real path in it instead.\n' >&2
  fi
  _gr_out="$_gr_t"
}

# _git_cd_check <git dir> <out-var>: whether <git dir> is a repository's own git
# directory, which git takes for its own common directory, config and hooks/
# included, into <out-var> (1 or empty); the launch is refused where its
# commondir is not one git writes (bugs review GIT-62, GIT-64, GIT-67). git writes a
# commondir only in a linked worktree's directory (worktrees/<name>, in a .git, a
# module's git directory or a bare repository), as ../.., and libgit2 as that
# directory's full path; a directory with none, or with our ./, is its own. So any
# other value refuses the launch, a config beside it or not: one leading back to
# the directory, spelled so that the kernel and git resolve it apart (HEAD/..), let
# the agent write the config git read there, and one leading elsewhere let it
# choose that config, through a directory with a commondir of its own, one it made
# a repository later, or a step past a directory it swapped for a link (four
# reviews of the fix). ../.. steps out of two directories the launch pins, and a
# full path holds no link or .. to swap; the directory it names must be a
# repository's own git directory, so that the launch finds it and makes and binds
# its config and hooks/: one holding objects and refs, which a commondir is
# followed to wherever it lies (a bare one the agent filled later was not; second
# review), its name aside, as git takes no other for a common directory, with no
# commondir but our ./ (a worktree's directory nested in another's had its config
# read and not bound; third review). A link there is refused here, or by that
# directory's own check, whichever comes first (_cd_own()); the refusal names that
# commondir when it is what is wrong. A commondir that is a link refuses the
# launch too, in any git directory: the agent can repoint it, and git takes a
# dangling one for none
# (measured with git 2.56; G166). One that is no regular file is refused unread,
# here as before the protection loop calls this, since a FIFO blocked the read
# (G65; third review, for the overlay's caller); a regular one is read as git
# reads it (_git_ptr_read: $(...) dropped a NUL, and `.\0/` passed for ./;
# GIT-30).
_git_cd_check() {
  local -n _gcc_own=$2
  local _gcc_c="" _gcc_p="${1%/*}" _gcc_gp
  _gcc_own=""
  if [[ -L "$1/commondir" ]]; then
    printf 'ERROR: %s is a symlink; refusing the launch. git takes this repository'\''s\n' "$(_term "$1/commondir")" >&2
    printf '       configuration and hooks from the directory it names, or from this one when it\n' >&2
    printf '       leads nowhere, and the agent could repoint it. git never makes one.\n' >&2
    _cd_way_out "$1"
    exit 1
  fi
  if [[ ! -e "$1/commondir" ]]; then _gcc_own=1; return 0; fi
  if [[ ! -f "$1/commondir" ]]; then
    printf 'ERROR: %s is not a regular file; refusing the launch.\n' "$(_term "$1/commondir")" >&2
    if _made_plain "$1" commondir; then exit 1; fi
    printf '       The agent could write into it, and your host'\''s git would read what it writes.\n' >&2
    _cd_way_out "$1"
    exit 1
  fi
  _git_ptr_read "$1/commondir" _gcc_c || true
  if [[ "$_gcc_c" == ./ ]]; then _gcc_own=1; return 0; fi
  if _cd_wt_loc "$1"; then
    _gcc_gp="${_gcc_p%/*}"
    if [[ "$_gcc_c" == ../.. || "$_gcc_c" == "$_gcc_gp" || "$_gcc_c" == "$_gcc_gp"/ ]]; then
      if _is_common_dir "$_gcc_gp" && _cd_own "$_gcc_gp"; then
        return 0
      fi
      # What to do is said by which of the two failed and by where the two
      # directories lie, never by what they hold: this commondir is what git
      # writes, and the `rm` printed for it here handed git the config the agent
      # had planted beside it (GIT-70; G183, G184).
      local _gcc_t _gcc_g
      _gcc_t="$(_term "$1")"; _gcc_g="$(_term "$_gcc_gp")"
      printf 'ERROR: %s names %s, which is no repository'\''s own git directory\n' "$(_term "$1/commondir")" "$_gcc_g" >&2
      printf '       (one holding objects and refs, with no commondir but ./); refusing the\n' >&2
      printf '       launch. git takes its configuration and hooks for this worktree from there, and\n' >&2
      printf '       this launch cannot bind them read-only.\n' >&2
      if _cd_refs_loc "$1"; then
        _cd_refs_say commondir
      elif _cd_in_modules "$1"; then
        _cd_modules_say "$1"
      elif ! _is_common_dir "$_gcc_gp"; then
        printf '       %s holds no objects or no refs. If it is your repository'\''s git directory, put them back, or\n' "$_gcc_g" >&2
        printf '       clone the repository again. If %s is not a linked worktree of yours, move it (mv) to a\n' "$_gcc_t" >&2
        printf '       directory you never mount. Do not remove %s/commondir: git would then read %s/config.\n' "$_gcc_t" "$_gcc_t" >&2
        if ! _like "$_gcc_gp" '*/.git'; then
          printf '       If it is a bare repository of yours that only lies in a directory named worktrees, move\n' >&2
          printf '       it out of there instead, and launch again.\n' >&2
        fi
      elif _cd_wt_loc "$_gcc_gp"; then
        printf '       %s has a commondir of its own. If it is a linked worktree'\''s directory,\n' "$_gcc_g" >&2
        printf '       %s does not belong in it: git keeps none inside another'\''s.\n' "$_gcc_t" >&2
        printf '       Move %s (mv) to a directory you never mount.\n' "$_gcc_t" >&2
      else
        printf '       %s has a commondir of its own. No linked worktree'\''s directory lies there, so\n' "$_gcc_g" >&2
        printf '       %s/commondir is what is wrong.\n' "$_gcc_g" >&2
        _cd_way_out "$_gcc_gp"
      fi
      exit 1
    fi
  fi
  printf 'ERROR: %s sends git to %s for this repository'\''s\n' "$(_term "$1/commondir")" "$(_q "${_gcc_c:0:200}")" >&2
  printf '       configuration and hooks; refusing the launch. git writes a commondir only in a linked\n' >&2
  printf '       worktree'\''s directory, as ../.. (libgit2: that directory'\''s full path), naming the\n' >&2
  printf '       repository'\''s git directory.\n' >&2
  _cd_way_out "$1"
  exit 1
}

# _timeout_prefix [seconds]: the command that bounds a read (10 s by default), or
# nothing where there is none — Homebrew coreutils' `gtimeout`, else `timeout`,
# else GNU's `gnutimeout` (GIT-16; G44, G75). One that refuses an argument that
# is not UTF-8 is passed over: uutils' timeout, Ubuntu 26.04's, exits 125 for
# one ("invalid UTF-8 was detected in one or more arguments") and runs nothing,
# so every bounded read of a path holding such a byte read as empty, and the
# agent names the directories (bugs review GIT-66; G167). Ubuntu ships GNU's
# beside it as gnutimeout; with none that takes the byte, nothing bounds the
# read. Where none of the three is, as on a Mac before macOS 27 without Homebrew's
# coreutils, perl keeps the time (sandbox-common.sh: `_ac_perl_timeout`): an endless
# file for a config held a launch for ever there. Asked once per PATH.
_tp_cmd="" _tp_path=$'\n'
_timeout_prefix() {
  local c
  if [[ "${_tp_path-$'\n'}" != "$PATH" ]]; then
    _tp_cmd="" _tp_path="$PATH"
    # gtimeout first: Homebrew coreutils' name for the same GNU tool (G44, G75).
    # The probe runs this shell by its path, which PATH need not hold.
    for c in gtimeout timeout gnutimeout; do
      command -v "$c" >/dev/null 2>&1 || continue
      if "$c" -k 2 5 "${BASH:-/bin/sh}" -c : $'\xff' >/dev/null 2>&1; then _tp_cmd="$c"; break; fi
    done
    if [[ -z "$_tp_cmd" && -n "${_ac_perl_timeout:-}" ]] && command -v perl >/dev/null 2>&1; then _tp_cmd=perl; fi
  fi
  case "${_tp_cmd:-}" in
    '') ;;
    perl) printf 'perl -e %s %s' "$_ac_perl_timeout" "${1:-10}" ;;
    *) printf '%s -k 2 %s' "$_tp_cmd" "${1:-10}" ;;
  esac
}

# Bounded reads (GIT-10, GIT-23). A small file the agent can write — a .git
# file, a commondir, a gitdir, a config — is checked as a regular file and then
# read, and a concurrent container can swap it for a FIFO in between, which
# blocked the launch for ever (GIT-10). So every read is bounded, and one cut off
# refuses the launch rather than reading as unset. The bound is a time, though,
# and a regular file only slow to read — a config of thousands of entries on a
# busy host — was refused too, blamed on a FIFO (bugs review GIT-23). So a read
# may take _rd_long_secs while the launch's slow reads (those past _rd_secs)
# have taken less than _rd_budget_secs in all, and _rd_secs once they have:
# planted slow files cost the launch that much, no more. What a read takes
# includes its reader's time, which the pipe holds the read to; buffering the
# output to retry a read cut off lost that, and a small config whose listing is
# large then held the launch for minutes (review of the GIT-23 fix). A refusal
# says whether the file was swapped or only slow.
_rd_secs=2 _rd_long_secs=10 _rd_budget_secs=30
_rd_init=""; _rd_dir=""; _rd_tp=(); _rd_lim=0; _rd_here=""
# _rd_prep: where the launch's subshells — most reads run in $(…) or <(…) —
# count the time slow reads took. run_container and launcher_ro_overlay call it
# first, in the launcher's own shell; the EXIT trap removes it. Without it, or once a count
# could not be written (`ok` gone), every read gets _rd_secs, as before GIT-23.
_rd_prep() {
  [[ -z "$_rd_init" ]] || return 0
  _rd_init=1
  # The timeout command without its duration, which each read sets.
  read -r -a _rd_tp <<< "$(_timeout_prefix 1) "
  if (( ${#_rd_tp[@]} )); then unset '_rd_tp[-1]'; fi
  # Only in the launcher's own shell: one made in a subshell would be lost to
  # the next read, and to the EXIT trap (re-review of the GIT-23 fix).
  if (( BASH_SUBSHELL > 0 )); then return 0; fi
  _rd_dir="$(mktemp -d "${TMPDIR:-/tmp}/ai-launcher-read.XXXXXX" 2>/dev/null)" || _rd_dir=""
  if [[ -n "$_rd_dir" ]] && ! { : > "$_rd_dir/ok"; } 2>/dev/null; then _rd_dir=""; fi
}
# _rd_left: sets _rd_lim to the milliseconds slow reads may still take, 0 when
# they cannot be counted. No subshell: it runs before every read.
_rd_left() {
  local n spent=0 c="$_rd_dir/spent"
  _rd_lim=0
  [[ -n "$_rd_dir" && -f "$_rd_dir/ok" ]] || return 0
  if [[ -e "$c" || -L "$c" ]]; then
    # A count that is not a regular file, or a line in it that is not one, ends
    # the longer bound for the launch: `ok` goes now, not only when a slow read
    # tries to add to it (whether a read cut off at the bound counts as slow is
    # a race; G99 failed on it at the floor).
    [[ -f "$c" && ! -L "$c" ]] || { rm -f "$_rd_dir/ok"; return 0; }
    while IFS= read -r n; do
      [[ "$n" =~ ^[0-9]{1,9}$ ]] || { rm -f "$_rd_dir/ok"; return 0; }
      spent=$(( spent + 10#$n ))
    done < "$c"
  fi
  _rd_lim=$(( _rd_budget_secs * 1000 > spent ? _rd_budget_secs * 1000 - spent : 0 ))
}
# _rd_run <file> <command>...: <command>, which reads <file>, under that bound.
_rd_run() {
  # Most callers read through `< <(…)`, which inherits errexit: a command that
  # fails here unhandled would end the read with nothing refused (re-review of
  # the GIT-23 fix, HIGH).
  local -; set +e
  local f="$1" rc=0 lim t0 ms c
  local -a t=()
  shift
  _rd_prep
  _rd_left; lim="$_rd_lim"
  (( lim < _rd_long_secs * 1000 )) || lim=$(( _rd_long_secs * 1000 ))
  (( lim > _rd_secs * 1000 )) || lim=$(( _rd_secs * 1000 ))
  # Whole seconds, which every timeout(1) takes.
  lim=$(( (lim + 999) / 1000 ))
  if (( ${#_rd_tp[@]} )); then t=("${_rd_tp[@]}" "$lim"); fi
  # Digits only: the decimal point is the locale's, and not always . or ,.
  t0="${EPOCHREALTIME//[!0-9]/}"
  # From /: a version manager that stands in for git (asdf, mise) reads, in the folder it is
  # started in and in those above, which version to run, and an agent writes there. exec, so
  # that this is no process more. gh, which runme.sh asks for a token, is started in the
  # launcher's folder still: that line is in every project's own runme.sh. With _rd_here, in the
  # folder that the caller has entered (_hold, _ac_in_dir), whose files it names as ./<name>;
  # for head and _obs_read_prog alone, which run no git.
  ( { [[ -n "${_rd_here:-}" ]] || cd /; } && exec ${t[@]+"${t[@]}"} "$@" ) || rc=$?
  ms=$(( (${EPOCHREALTIME//[!0-9]/} - t0) / 1000 ))
  if (( ms > _rd_secs * 1000 )) && [[ -n "$_rd_dir" ]]; then
    c="$_rd_dir/spent"
    if [[ ( -f "$c" && ! -L "$c" ) || ! ( -e "$c" || -L "$c" ) ]]; then
      { printf '%d\n' "$ms" >> "$c"; } 2>/dev/null || rm -f "$_rd_dir/ok"
    else
      rm -f "$_rd_dir/ok"
    fi
  fi
  # 125 is the bound's own failure: it ran nothing, and the empty output is not
  # the file's (GIT-66).
  if (( rc == 125 && ${#t[@]} )); then _rd_fail "$f" norun; return 1; fi
  if (( rc == 124 || rc == 137 )); then
    if [[ ! -f "$f" ]]; then _rd_fail "$f" fifo "$lim"
    elif (( lim > _rd_secs )); then _rd_fail "$f" slow "$lim"
    else _rd_fail "$f" spent "$lim"; fi
    return 1
  fi
  return "$rc"
}
# _rd <bytes> <file>: the first <bytes> of a small file the agent can write.
_rd() {
  _rd_run "$2" head -c "$1" -- "$2"
}
# _git_ptr_read <file> <out-var> [gitdir]: a file git takes a path from (a
# commondir, a gitdir, a .git file), as this launcher and git both read it. git
# reads it whole, cuts its trailing CRs and LFs, and stops at the first NUL; the
# launcher read up to the NUL and cut after it, so `./\n\0\n` was the ./
# placeholder here and, to git, a directory named by a newline that the agent
# can make in .git, whose config the host's git ran (bugs review GIT-30). With
# no NUL, and no more than the 4096 bytes read, the two read it alike, a CR or
# LF inside included (git writes one for a path that holds it); anything else
# is refused (_rd_fail), not parsed as git would parse it, as parsers standing
# in for git failed review after review. A worktree's gitdir git also cuts off
# trailing spaces and tabs, and never writes one there: with `gitdir`, one
# there is refused too (review of the GIT-30 fix).
_git_ptr_read() {
  local -n _gpr_out=$2
  local LC_ALL=C _gpr_v=""
  _gpr_out=""
  if IFS= read -r -d '' _gpr_v < <(_rd 4097 "$1" 2>/dev/null) || (( ${#_gpr_v} > 4096 )); then
    _rd_fail "$1" odd; return 1
  fi
  while [[ "$_gpr_v" == *[$'\r\n'] ]]; do _gpr_v="${_gpr_v%?}"; done
  if [[ "${3:-}" == gitdir && "$_gpr_v" == *[$' \t'] ]]; then _rd_fail "$1" odd; return 1; fi
  # A path through /proc or /dev/fd: git resolves it in its own process, where
  # /proc/self/cwd is where git runs, and this launcher in its own, so the git
  # directory git uses went unprotected and its config ran (bugs review GIT-110);
  # and one padded with slashes or ./ past the walk's budgets, which hid such a
  # step (the review of that fix). git writes no such path. Walked from the
  # file's own directory, as git takes a relative one; the ./ placeholder needs
  # no walk.
  local _gpr_p="$_gpr_v" _gpr_b=""
  case "${1##*/}" in [.][Gg][Ii][Tt]) _gpr_p="${_gpr_p#gitdir: }" ;; esac
  if [[ -n "$_gpr_p" && "$_gpr_p" != ./ && "$_gpr_p" != . ]] && _cd_bash _gpr_b "${1%/*}" \
     && _walk_perproc "$_gpr_b" "$_gpr_p"; then
    if [[ -n "$_wpp_dir" ]]; then _rd_fail "$1" blocked "$_wpp_dir"; else _rd_fail "$1" proc; fi
    return 1
  fi
  _gpr_out="$_gpr_v"
}
# _rd_fail <file> <fifo|slow|spent|odd> <seconds>: a bounded read that was cut off
# is not an absent key — read as one, it failed open (automated security review
# of 116129d). The reads run in $(…) and <(…), where exit ends only the subshell,
# so the launcher itself is signalled; its USR1 trap refuses the launch. Nothing
# here may stop it first: errexit is on in a <(…) (re-review of the GIT-23 fix).
_rd_fail() {
  local -; set +e
  local why
  case "${2:-}" in
    slow) why="could not be read within ${3:-?} s, though it is a regular file" ;;
    odd) why="holds what git reads otherwise than this launcher: a NUL, more than 4096 bytes, or a gitdir's space or tab at its end" ;;
    norun) why="could not be read: the command that bounds the read ran nothing (it exited 125)" ;;
    spent) why="could not be read within ${3:-?} s, though it is a regular file, and this launch has no more time for slow reads" ;;
    long) why="sets a core.worktree of ${3:-?} bytes that this launcher cannot enter" ;;
    proc) why="names a path this launcher cannot follow as git does (through /proc or /dev/fd, which git resolves in its own process, or too long a way to follow to its end), so what git reaches there would go unprotected; git writes no such path" ;;
    procwt) why="sets a core.worktree this launcher cannot follow as git does (through /proc or /dev/fd, which git resolves where git runs, or too long a way to follow to its end), so the checkout git uses is not known" ;;
    blocked) why="names a way through $(_term "${3:-?}"), a directory you cannot search, so where git's way leads past it is not known (a link there into /proc would be resolved where git runs)" ;;
    *) why="could not be read within ${3:-its bound} s, and is not a regular file now (swapped for a FIFO, or removed)" ;;
  esac
  # To the launcher's own stderr: every caller sends its stderr to /dev/null, and
  # the refusal was silent (review of the batch 10 branch; G86).
  printf 'ERROR: %s %s; refusing the launch.\n' "$(_term "$1")" "$why" >&"${_rd_errfd:-2}"
  if [[ "${2:-}" == slow || "${2:-}" == spent ]]; then
    printf '       The host may be busy: launch again.\n' >&"${_rd_errfd:-2}"
  elif [[ "${2:-}" == long ]]; then
    printf '       It is too long to tell whether your git reaches a directory through it: git follows an\n' >&"${_rd_errfd:-2}"
    printf '       absolute path of any length, a component at a time, where this launcher enters a path in\n' >&"${_rd_errfd:-2}"
    printf '       one step, and what git uses there would go unprotected. If the directory is there, write\n' >&"${_rd_errfd:-2}"
    printf '       its real path in that file; if it is not, remove the core.worktree from it.\n' >&"${_rd_errfd:-2}"
  elif [[ "${2:-}" == procwt ]]; then
    printf '       Write the real path of the checkout in its place, or remove the core.worktree, on the host.\n' >&"${_rd_errfd:-2}"
  elif [[ "${2:-}" == blocked ]]; then
    # Never to remove the file: a gitdir or .git file the session did not make
    # names a real checkout (bugs review GIT-114's plan review).
    printf '       Make it searchable again (below), look inside it before you run git in that repository,\n' >&"${_rd_errfd:-2}"
    printf '       and launch again: the next launch judges the whole way.\n' >&"${_rd_errfd:-2}"
    _unlistable_hint "${3:-}" '       ' "${uid:-}" 2>&"${_rd_errfd:-2}"
  elif [[ "${2:-}" == odd || "${2:-}" == proc ]]; then
    why="${1##*/}"
    if _like "$why" commondir; then
      printf '       git writes one path and a newline there.\n' >&"${_rd_errfd:-2}"
      _cd_way_out "${1%/*}"
    else
      printf '       git writes one path and a newline there. If you did not make it, remove it on the host.\n' >&"${_rd_errfd:-2}"
      _ptr_say "$1"
    fi
  fi
  kill -s USR1 "$$" 2>/dev/null || true
}
# _ptr_say <file>: what a gitdir or a .git file that a refusal says to remove is
# for, and for a gitdir what to write in its place. No command, of git's or the
# shell's: one that reads the repository does what the agent's files choose
# (`git worktree repair` wrote a .git file wherever a planted worktrees/*/gitdir
# pointed, `git submodule update` ran a planted submodule.<name>.update: the
# first fix of this, withdrawn). For a .git file nothing to write either: the
# git directory you would name by hand can be one the agent planted beside the
# real one, whose config.worktree your git then runs in your own checkout (run
# by the plan's reviewer). A gitdir holds only a path, and nothing in it runs.
# By the file's name and place alone (bugs review GIT-82; G198).
_ptr_say() {
  local _ps_b; _lc _ps_b "${1##*/}"
  case "$_ps_b" in
    gitdir)
      _cd_wt_loc "${1%/*}" || return 0
      printf '       If this is a linked worktree'\''s directory, as its place says: with the gitdir gone, git gc\n'
      printf '       removes the directory, its HEAD, index and own refs with it (unless the worktree is locked).\n'
      printf '       If the worktree is yours, stop every container on this tree and write the file again as\n'
      printf '       soon as it is removed, one line:\n'
      printf '       the full path of the .git file in the checkout you made for that worktree (not one found\n'
      printf '       by searching for a .git file that names this directory: a decoy names it too).\n' ;;
    .git)
      printf '       If this directory is a checkout of yours (a linked worktree'\''s, or a submodule'\''s), git\n'
      printf '       finds its repository through that file: once it is removed, the checkout is detached from it.\n' ;;
  esac >&"${_rd_errfd:-2}"
}

# _cd_phys <out-var> <dir> [<path>]: the physical path of <dir>, or of <path>
# taken from <dir>, exactly — into <out-var>, never through $(...), which drops
# the trailing newlines a directory's name can end with: a decoy without one was
# read instead (review of the GIT-31 fix). A relative <path> goes through ./, as
# git takes it: cd reads a bare `-` as its previous directory. Fails if either
# cannot be entered.
#   Spelled as on disk (_disk_spell): bash's $PWD keeps the spelling it was
# given, and on a filesystem that ignores case (macOS's APFS, a WSL drive) a
# gitdir: or core.worktree spelled in another case names the same directory,
# while every "inside this mount" test is a prefix match: the git directory it
# named was never protected (bugs review GIT-38).
_cd_phys() {
  _cd_bash "$@" || return 1
  _disk_spell "$1"
}

# _cd_bash: _cd_phys as bash spells it, for a walk that only follows links;
# _walk_exposed spells its records before it judges them.
_cd_bash() {
  local -n _cb_out=$1
  local _cb_p="${3:-.}"
  _cb_out=""
  [[ "$_cb_p" == /* ]] || _cb_p="./$_cb_p"
  # LC_ALL=C: _git_exec_keys says why.
  LC_ALL=C IFS= read -r -d '' _cb_out < <(cd -P -- "$2" 2>/dev/null && cd -P -- "$_cb_p" 2>/dev/null && printf '%s\0' "$PWD") \
    || { _cb_out=""; return 1; }
  # bash keeps a leading //, which no mount's prefix matches: a gitdir: written
  # //<path> named a git directory never protected (second review of the GIT-38
  # fix). On Linux and macOS it is /.
  while [[ "$_cb_out" == //* ]]; do _cb_out="${_cb_out#/}"; done
}

# _ci_path <path>: whether a physical <path> crosses a directory that ignores
# case: some component, its case turned over, names the same file. Builtin
# tests only, so a case-sensitive filesystem costs no process (review of the
# GIT-38 fix: a process per step let an agent's tree stretch a launch tenfold).
# A link at the other spelling is not taken for one. Each prefix is checked
# once per shell (_ci_memo): walks and gitlinks ask about the same directories
# over and over, and a launch on a case-sensitive filesystem still took 2.5
# times as long (second review).
_ci_path() {
  [[ "$1" == /* ]] || return 1
  # Made once, by a flag: declare -p prints the whole table on every call.
  [[ -n "${_ci_memo_made:-}" ]] || { declare -gA _ci_memo=(); _ci_memo_made=1; }
  local _ci_p="${1%/}" _ci_s="" _ci_r _ci_c _ci_f
  while [[ -n "$_ci_p" && -z "${_ci_memo[$_ci_p]+x}" ]]; do
    _ci_s="/${_ci_p##*/}$_ci_s"; _ci_p="${_ci_p%/*}"
  done
  if [[ -n "$_ci_p" && "${_ci_memo[$_ci_p]}" == 1 ]]; then return 0; fi
  _ci_r="${_ci_s#/}"
  while [[ -n "$_ci_r" ]]; do
    _ci_c="${_ci_r%%/*}"
    if [[ "$_ci_r" == */* ]]; then _ci_r="${_ci_r#*/}"; else _ci_r=""; fi
    [[ -n "$_ci_c" ]] || continue
    _case_flip _ci_f "$_ci_c"
    if [[ "$_ci_f" != "$_ci_c" && ! -L "$_ci_p/$_ci_f" && "$_ci_p/$_ci_f" -ef "$_ci_p/$_ci_c" ]]; then
      _ci_memo[$_ci_p/$_ci_c]=1; return 0
    fi
    _ci_p="$_ci_p/$_ci_c"; _ci_memo[$_ci_p]=0
  done
  return 1
}

# _disk_spell <var>: the existing physical directory path in <var>, spelled as
# on disk where it crosses a directory that ignores case: from getcwd (an
# external pwd -P), one newline after it taken off exactly. Each directory is
# asked once per shell (_ds_cache); at most AI_CONTAINERS_SPELL_MAX (5000, a test
# knob) are asked per launch, then the launch is refused, named, as past
# SANDBOX_GIT_MAX: the agent can make directories (review of the GIT-38 fix).
# Unchanged where there is no pwd with an absolute path. Where readdir must
# spell it (_ds_readdir) and names nothing that is it, the launch is refused.
_disk_spell() {
  local -n _ds_v=$1
  local _ds_k="$_ds_v" _ds_r="" _ds_a _ds_rc=0
  [[ -n "$_ds_k" ]] || return 0
  _ci_path "$_ds_k" || _win_path "$_ds_k" || return 0
  [[ -n "${_ds_cache_made:-}" ]] || { declare -gA _ds_cache=(); _ds_cache_made=1; }
  if [[ -n "${_ds_cache[$_ds_k]+x}" ]]; then _ds_v="${_ds_cache[$_ds_k]}"; return 0; fi
  _ds_n=$(( ${_ds_n:-0} + 1 ))
  if (( _ds_n > ${AI_CONTAINERS_SPELL_MAX:-5000} )); then
    printf 'ERROR: more than %s directories on a filesystem that ignores case had to be read as\n' "${AI_CONTAINERS_SPELL_MAX:-5000}" >&2
    printf '       spelled on disk, the last %s; refusing the launch. Mount narrower directories, or :ro.\n' "$(_q "$_ds_k")" >&2
    kill -s USR1 "$$" 2>/dev/null || true
    exit 1
  fi
  if [[ -z "${_cd_phys_pwd:-}" ]]; then
    _cd_phys_pwd="$(type -P pwd 2>/dev/null)" || _cd_phys_pwd=""
    [[ "$_cd_phys_pwd" == /* ]] || _cd_phys_pwd=-
  fi
  # Where the kernel makes a dentry per spelling (WSL's drvfs), getcwd prints
  # the spelling a directory was reached by, so those directories are spelled
  # from readdir first (PLAT-8). getcwd is asked only if a directory that
  # ignores case on a filesystem whose kernel does too is left on the way.
  _ds_a="$_ds_k"
  _ds_readdir _ds_a || _ds_rc=$?
  if (( _ds_rc == 0 )); then _ds_cache[$_ds_k]="$_ds_a"; _ds_v="$_ds_a"; return 0; fi
  if (( _ds_rc == 2 )); then
    printf 'ERROR: nothing the listing of %s names is %s (it cannot be listed, it is\n' "$(_term "${_ds_a%/*}")" "$(_q "${_ds_a##*/}")" >&"${_rd_errfd:-2}"
    printf '       an 8.3 short name, or its case is not one this launcher folds), so %s cannot be spelled\n' "$(_q "$_ds_k")" >&"${_rd_errfd:-2}"
    printf '       as on disk to be compared with the mounts; refusing the launch. Write the path with\n' >&"${_rd_errfd:-2}"
    printf '       its long names, make the directory listable, mount narrower directories, or :ro.\n' >&"${_rd_errfd:-2}"
    kill -s USR1 "$$" 2>/dev/null || true
    exit 1
  fi
  _ds_v="$_ds_a"
  [[ "$_cd_phys_pwd" != - ]] || return 0
  LC_ALL=C IFS= read -r -d '' _ds_r < <(cd -- "$_ds_a" 2>/dev/null && "$_cd_phys_pwd" -P 2>/dev/null && printf '\0') || return 0
  _ds_r="${_ds_r%$'\n'}"
  [[ "$_ds_r" == /* ]] || return 0
  _ds_cache[$_ds_k]="$_ds_r"; _ds_v="$_ds_r"
}

# _ci_alias_fs <dir>: whether <dir>, a directory that ignores case, is on a
# filesystem whose kernel does not: one where each spelling of a name is a
# dentry of its own. WSL's drvfs (9p) is one, measured (platform-issues PLAT-8):
# a directory reached as PROJ is PROJ to getcwd, and a read-only bind, a mount
# on one dentry, does not cover the others (bugs review GIT-41). Where the
# kernel ignores case itself — ext4 and f2fs with casefold, a casefold tmpfs —
# a name has one dentry, and binds held for every spelling (the GIT-38 model).
# Linux only: the Mac half of PLAT-8 measures what Docker Desktop's file sharing
# does there. A filesystem whose type cannot be read counts as one. One stat
# per directory, cached; asked only of a directory that ignores case.
_ci_alias_fs() {
  [[ "$OSTYPE" == linux* ]] || return 1
  [[ -n "${_caf_made:-}" ]] || { declare -gA _caf=(); _caf_made=1; }
  if [[ -z "${_caf[$1]+x}" ]]; then
    case "$(stat -f -c %T -- "$1" 2>/dev/null)" in
      ext2/ext3|f2fs|tmpfs) _caf[$1]=0 ;;
      *) _caf[$1]=1 ;;
    esac
  fi
  [[ "${_caf[$1]}" == 1 ]]
}

# _ci_name <dir> <name>: <name>, its case turned over (_case_flip), names in
# <dir> the same file (a link at the other spelling is not taken for one):
# <dir> ignores case.
_ci_name() {
  local _cn_f
  _case_flip _cn_f "$2"
  [[ "$_cn_f" != "$2" && ! -L "$1/$_cn_f" && "$1/$_cn_f" -ef "$1/$2" ]]
}

# _ci_dir_aliases <dir>: <dir> ignores case and its kernel does not
# (_ci_alias_fs), judged by the first name at its top, of at most 20, that has
# another case. Linux only, as _ci_alias_fs is. One with no such name says no.
_ci_dir_aliases() {
  [[ "$OSTYPE" == linux* ]] || return 1
  local _cda_p _cda_n _cda_f _cda_i=0
  for _cda_p in "$1"/.[!.]* "$1"/..?* "$1"/*; do
    # A link is passed over: _ci_name takes no link for another spelling.
    [[ -e "$_cda_p" && ! -L "$_cda_p" ]] || continue
    (( ++_cda_i <= 20 )) || break
    _cda_n="${_cda_p##*/}"
    _case_flip _cda_f "$_cda_n"
    [[ "$_cda_f" != "$_cda_n" ]] || continue
    _ci_name "$1" "$_cda_n" && _ci_alias_fs "$1"
    return
  done
  return 1
}

# _pointer_ro_why <dir>: why a pointer with no read-only form (VAULT_PATH,
# SPECS_PATH) must still be mounted read-only from <dir> (bugs review LNCH-35):
# "win" where Windows looks names up, "case" where it ignores case and its
# kernel does not. There no bind keeps from the agent what the host runs from
# it — a .git, a launcher, the vault's .obsidian — since other spellings and 8.3
# short names reach it (GIT-41), and a content rule would let a session plant
# one before the next launch looked. Nothing when neither.
_pointer_ro_why() {
  if _win_fs "$1"; then printf win
  elif _ci_dir_aliases "$1"; then printf case
  fi
}

# _pointer_ro_warn <variable> <host dir> <mount point> <why>: says a pointer is
# mounted read-only, and why (_pointer_ro_why's, or the vault's .obsidian's).
_pointer_ro_warn() {
  local what=".git"
  [[ "$1" != VAULT_PATH ]] || what=".git, .obsidian"
  printf 'WARNING: %s (%s) is mounted read-only at %s:\n' "$1" "$(_term "$2")" "$3" >&2
  case "$4" in
    win)
      printf '         it is on a filesystem where Windows looks names up (WSL'"'"'s drvfs under /mnt/<drive>,\n' >&2
      printf '         or SMB), where nothing the host runs from it (%s) can be kept from the agent\n' "$what" >&2
      printf '         (bugs review GIT-41). For one the agent can write, keep it on a Linux filesystem\n' >&2
      printf '         (in WSL, the distro'"'"'s own, such as ~/dev).\n' >&2 ;;
    case)
      printf '         it ignores case and its kernel does not, so nothing the host runs from it (%s)\n' "$what" >&2
      printf '         can be kept from the agent (bugs review GIT-41). For one the agent can write, keep it\n' >&2
      printf '         on a case-sensitive filesystem.\n' >&2 ;;
    notdir)
      printf '         its .obsidian is not a directory, so what Obsidian would run from there cannot be\n' >&2
      printf '         kept from the agent (bugs review LNCH-36). Remove it, or make it a directory.\n' >&2 ;;
    unlist)
      printf '         its .obsidian cannot be listed by you, so it cannot be checked (bugs review LNCH-36).\n' >&2
      printf '         Make it listable (chmod u+rx).\n' >&2 ;;
  esac
}

# _obs_link_refuse <path>: the refusal for a vault whose .obsidian is a link (LNCH-36).
_obs_link_refuse() {
  printf 'ERROR: the vault'"'"'s .obsidian (%s) is a link. Obsidian runs the plugins where it\n' "$(_term "$1")" >&2
  printf '       leads, unsandboxed, with your rights, and the launch cannot keep that from the agent\n' >&2
  printf '       (bugs review LNCH-36). Refusing the launch. Make .obsidian a folder of the vault (copy\n' >&2
  printf '       what it leads to into it), or launch with the vault as the working directory (a host\n' >&2
  printf '       path, or an @repo registered as a bind of it, not a volume copy), or mount the vault\n' >&2
  printf '       read-only through EXTRA_MOUNTS instead of VAULT_PATH, keeping the vault, and where\n' >&2
  printf '       .obsidian leads, out of every writable mount.\n' >&2
  exit 1
}

# _obs_show <name>: a name the vault's .obsidian holds, as a NOTE prints it: as
# it is when it is plain (letters, digits, `.`, `_`, `-`), otherwise as bash's
# %q writes it in the C locale, so a zero-width character, a homoglyph or an
# escape sequence shows as the bytes it is (plan review, finding 9); a long one
# cut to its first 64 bytes.
_obs_show() {
  local LC_ALL=C
  if [[ "$1" =~ ^[A-Za-z0-9._-]{1,128}$ ]]; then printf '%s' "$1"
  elif (( ${#1} > 128 )); then printf '%q... (%d bytes)' "${1:0:64}" "${#1}"
  else printf '%q' "$1"; fi
}

# _obs_ids <out-assoc> <dir> <name>...: the identity of each entry <name> of
# <dir>, `obs <inode> <birth time>` as `stat` gives them without following a
# link, in one stat for all. No device: on a WSL disk, LVM, btrfs or APFS it is
# another number after a reboot (GIT-105), and every plugin would be named again
# (review of b1c251d). `obs` stands where git's identities have the device: a
# line of the record is split after three words, the rest read as a path
# (_git_rec_add), so with two an id `x /dir` wrote a line whose path was /dir…;
# and a line that starts with no digit is not taken for one at all. Each name
# is asked as ./<name>: GNU stat takes `-` for its standard input, after `--`
# too (review of 336540b). LC_ALL=C on stat itself: a function's local LC_ALL
# reaches a command only where LC_ALL was exported already, and in a locale
# that writes a decimal comma (de_DE) no identity read as one, so nothing was
# ever recorded (review of 336540b). Names with a control character are never
# asked.
_obs_ids() {
  local -n _oi_o=$1
  local LC_ALL=C _oi_d="$2" _oi_l _oi_i _oi_r _oi_n
  local -a _oi_a=()
  shift 2
  (( $# )) || return 0
  for _oi_n; do _oi_a+=("./$_oi_n"); done
  while LC_ALL=C IFS= read -r _oi_l; do
    _oi_i="${_oi_l%% *}"; _oi_r="${_oi_l#* }"
    _oi_i+=" ${_oi_r%% *}"; _oi_r="${_oi_r#* }"
    [[ "$_oi_i" =~ ^[0-9]+\ [0-9.-]+$ && "$_oi_r" == ./* ]] && _oi_o[${_oi_r#./}]="obs $_oi_i"
  done < <(cd -P -- "$_oi_d" 2>/dev/null && if (( _launcher_stat_gnu )); then
             LC_ALL=C stat -c '%i %.9W %n' -- "${_oi_a[@]}" 2>/dev/null
           else LC_ALL=C stat -f '%i %.9FB %N' -- "${_oi_a[@]}" 2>/dev/null; fi)
  return 0
}

# What reads community-plugins.json, run under _rd_run's bound: only if what it
# opened is the regular file at that name, not what a link swapped in after the
# type checks leads to, as version.sh's _ver_cat_own reads (review of b1c251d).
# The descriptor by fstat through stdin, and where that stat cannot (uutils),
# through /dev/fd/3, which on Linux is the open file itself.
_obs_read_prog='exec 3< "$1" || exit 1
if [ "$2" = 1 ]; then
  a=$(stat -c %d:%i - <&3 2>/dev/null) || a=""
  [ -n "$a" ] || a=$(stat -L -c %d:%i /dev/fd/3 2>/dev/null) || a=""
  b=$(stat -c %d:%i -- "$1" 2>/dev/null) || b=""
else
  a=$(stat -f %d:%i <&3 2>/dev/null) || a=""
  b=$(stat -f %d:%i -- "$1" 2>/dev/null) || b=""
fi
[ -n "$a" ] && [ "$a" = "$b" ] || exit 3
exec head -c "${3:-65537}" <&3'

# _obs_plugins_name <vault, physical>: name, in a NOTE, each plugin the vault's
# .obsidian holds that no launch has named before (bugs review LNCH-36): each
# folder in its plugins/ and each id its community-plugins.json enables.
# Obsidian runs, on the host, unsandboxed, every enabled plugin from the folder
# whose manifest.json has its id, whatever that folder's name. Read-only freezes
# what a session before the protection put there; and a launch with the vault
# as the working directory, an engine copy before LNCH-36 or a mount of
# .obsidian itself leaves it writable still, so each name is recorded, not the
# folder once, and what is added later is named by the next launch. Recorded in
# the record git's first protection keeps (_git_report_record): a folder as
# `obsidian-dir=<name>:<path>` by its own inode and birth time, so one removed
# and put back is named again (review of b1c251d); an id as
# `obsidian-id=<id>:<path>` by .obsidian's. Fifty folders and fifty ids a
# launch, the rest by the next, folders kept apart so ten thousand ids cannot
# hold one back. A name with a control character, or over 255 bytes, cannot be
# recorded: five are shown and the rest counted, at every launch. Said at every
# launch, unrecorded: a list that cannot be read (a link, not a regular file,
# over 64 KiB, not readable by you, swapped while read), one that holds more
# than a list of names (Obsidian may take `[1]` for the id "1"), and a plugins/
# that is a link, that you cannot list, or that holds more than 1000 entries. A
# read the time bound cuts off refuses the launch (_rd_fail). Every JSON string
# in the list is taken for an id, in the C locale. Not for a .obsidian you
# cannot search: the WARNING that made the vault read-only says it cannot be
# checked. Not covered: a plugin whose code or settings changed in place, and an
# id enabled again after a launch named it, its folder left in place.
_obs_plugins_name() {
  local LC_ALL=C o="$1/.obsidian" f oid="" why="" odd="" dwhy="" c t e k i nm was
  local rws=$'^[ \t\r\n]*$' rlist=$'^[ \t\r\n]*\\[[ \t\r\n,]*\\][ \t\r\n]*$'
  local ropen=$'^[ \t\r\n]*\\[' rclose=$'\\][ \t\r\n]*$' sdir="" sid="" sx="" mdir=0 mid=0 mx=0
  local -a ids=() dirs=() dn=() pdir=() pid=() xn=()
  local -A seen=() did=()
  [[ -d "$o" && ! -L "$o" && -x "$o" ]] || return 0
  f="$o/community-plugins.json"
  if [[ -L "$f" ]]; then why="it is a link"
  elif [[ -e "$f" && ! -f "$f" ]]; then why="it is not a regular file"
  elif [[ -f "$f" && ! -r "$f" ]]; then why="you cannot read it"
  elif [[ -f "$f" ]]; then
    # A NUL as a newline: the count is in bytes, and no NUL reaches bash. In the
    # C locale, which this function's own LC_ALL does not reach when yours is
    # not exported: macOS's tr stops at a byte that is no UTF-8, and one planted
    # there kept every id from being named.
    if ! c="$(_rd_run "$f" bash -c "$_obs_read_prog" _ "$f" "$_launcher_stat_gnu" 2>/dev/null | LC_ALL=C tr '\0' '\n' && printf x)" \
       || [[ "$c" != *x ]]; then
      why="it changed while it was read, or could not be opened"
    else
      c="${c%x}"
      if (( ${#c} > 65536 )); then why="it is over 64 KiB"
      else
        # In the C locale: in a UTF-8 one a byte that is no UTF-8 ended a
        # string's match, and every id after it went unnamed (plan review,
        # finding 1). Obsidian reads it as U+FFFD and loads the rest.
        mapfile -t ids < <(printf '%s' "$c" | LC_ALL=C grep -aoE '"([^"\\]|\\.)*"')
        # A list of names is one [ ] holding them, with commas and JSON's white
        # space, or nothing at all; anything else is odd: a nested list (review
        # of b1c251d), a bare string, a name outside the brackets (review of
        # 336540b).
        t="$(printf '%s' "$c" | LC_ALL=C sed -E 's/"([^"\\]|\\.)*"//g'; printf x)"; t="${t%x}"
        if [[ "$t" =~ $rws ]] && (( ${#ids[@]} == 0 )); then :
        elif [[ "$t" =~ $rlist && "$c" =~ $ropen && "$c" =~ $rclose ]]; then :
        else odd=1; fi
      fi
    fi
  fi
  if [[ -L "$o/plugins" ]]; then dwhy="it is a link"
  elif [[ -d "$o/plugins" ]]; then
    if [[ ! -r "$o/plugins" || ! -x "$o/plugins" ]]; then dwhy="you cannot list it"
    else
      mapfile -d '' -n 1001 dirs < <(find "$o/plugins" -mindepth 1 -maxdepth 1 -print0 2>/dev/null)
      if (( ${#dirs[@]} > 1000 )); then dwhy="it holds more than 1000 entries"; unset 'dirs[1000]'; fi
    fi
  fi
  if (( _launcher_stat_gnu )); then oid="$(LC_ALL=C stat -c '%i %.9W' -- "$o" 2>/dev/null)" || oid=""
  else oid="$(LC_ALL=C stat -f '%i %.9FB' -- "$o" 2>/dev/null)" || oid=""; fi
  if [[ "$oid" =~ ^[0-9]+\ [0-9.-]+$ ]]; then oid="obs $oid"; else oid=""; fi
  # Folders first: the code is there.
  for e in ${dirs[@]+"${dirs[@]}"}; do
    nm="${e##*/}"
    if (( ${#nm} <= 255 )) && [[ "$nm" != *[[:cntrl:]]* ]]; then dn+=("$nm"); fi
  done
  _obs_ids did "$o/plugins" ${dn[@]+"${dn[@]}"}
  for e in ${dirs[@]+"${dirs[@]}"}; do
    nm="${e##*/}"; k="obsidian-dir=$nm"
    [[ -z "${seen[$k]:-}" ]] || continue
    seen[$k]=1
    if [[ -n "${did[$nm]:-}" ]]; then
      ! _git_reported "$o" "$k" "${did[$nm]}" || continue
      pdir+=("$nm")
    else xn+=("$nm"); fi
  done
  for e in ${ids[@]+"${ids[@]}"}; do
    nm="${e:1:${#e}-2}"; k="obsidian-id=$nm"
    [[ -z "${seen[$k]:-}" ]] || continue
    seen[$k]=1
    if [[ -n "$oid" ]] && (( ${#nm} <= 255 )) && [[ "$nm" != *[[:cntrl:]]* ]]; then
      ! _git_reported "$o" "$k" "$oid" || continue
      pid+=("$nm")
    else xn+=("$nm"); fi
  done
  for i in ${pdir[@]+"${!pdir[@]}"}; do
    if (( i < 50 )); then sdir+="${sdir:+, }$(_obs_show "${pdir[i]}")"; else mdir=$(( mdir + 1 )); fi
  done
  for i in ${pid[@]+"${!pid[@]}"}; do
    if (( i < 50 )); then sid+="${sid:+, }$(_obs_show "${pid[i]}")"; else mid=$(( mid + 1 )); fi
  done
  for i in ${xn[@]+"${!xn[@]}"}; do
    if (( i < 5 )); then sx+="${sx:+, }$(_obs_show "${xn[i]}")"; else mx=$(( mx + 1 )); fi
  done
  if [[ -n "$sdir$sid$sx" ]]; then
    if [[ -n "$sdir$sid" ]]; then
      printf 'NOTE: the vault'"'"'s .obsidian (%s) holds community plugins no launch has named before.\n' "$(_term "$o")" >&2
    else
      printf 'NOTE: the vault'"'"'s .obsidian (%s) holds community plugins named at every launch.\n' "$(_term "$o")" >&2
    fi
    printf '      Obsidian runs, on your host, unsandboxed, with your rights, each plugin its\n' >&2
    printf '      community-plugins.json enables, from the folder in plugins/ whose manifest.json has its id.\n' >&2
    if [[ -n "$sdir" ]]; then printf '        folders in plugins/: %s\n' "$sdir" >&2; fi
    if (( mdir )); then printf '        and %d more folders, which the next launch names\n' "$mdir" >&2; fi
    if [[ -n "$sid" ]]; then printf '        enabled: %s\n' "$sid" >&2; fi
    if (( mid )); then printf '        and %d more, which the next launch names\n' "$mid" >&2; fi
    if [[ -n "$sx" ]]; then
      printf '        named at every launch, since they cannot be recorded: %s\n' "$sx" >&2
      if (( mx )); then printf '        and %d more such names\n' "$mx" >&2; fi
    fi
    printf '      A session that could write it could have added one, or changed one'"'"'s code or settings\n' >&2
    printf '      (bugs review LNCH-36). If you did not install them all yourself, check them on the host\n' >&2
    printf '      before you next open the vault in Obsidian, which runs them:\n' >&2
    printf '        cat -v %s\n' "$(_q "$f")" >&2
    printf '        ls -la %s | cat -v\n' "$(_q "$o/plugins")" >&2
    printf '        grep -H '"'"'"id"'"'"' %s/plugins/*/manifest.json | cat -v\n' "$(_q "$o")" >&2
    # Recorded once said. The git pass has said, and cleared, why the record
    # could not be kept: what these writes could not do is said here.
    was="$_git_rec_lost"; _git_rec_lost=""
    for i in ${pdir[@]+"${!pdir[@]}"}; do
      (( i < 50 )) || break
      _git_report_record "$o" "obsidian-dir=${pdir[i]}" "${did[${pdir[i]}]}"
    done
    for i in ${pid[@]+"${!pid[@]}"}; do
      (( i < 50 )) || break
      _git_report_record "$o" "obsidian-id=${pid[i]}" "$oid"
    done
    if [[ -n "$_git_rec_lost" ]]; then
      printf '      This launch could not record that it named them (%s): the next launch names them again.\n' "$_git_rec_lost" >&2
    fi
    _git_rec_lost="$was"
  fi
  if [[ -n "$why" ]]; then
    printf 'NOTE: the vault'"'"'s .obsidian (%s) has a community-plugins.json that could not be read (%s):\n' "$(_term "$o")" "$why" >&2
    printf '      it lists the plugins Obsidian runs on your host, unsandboxed. Check it on the host before\n' >&2
    printf '      you next open the vault in Obsidian:\n' >&2
    printf '        ls -la %s\n' "$(_q "$f")" >&2
  fi
  if [[ -n "$odd" ]]; then
    printf 'NOTE: the vault'"'"'s .obsidian (%s) has a community-plugins.json that holds more than a list of\n' "$(_term "$o")" >&2
    printf '      names, which Obsidian may read as plugins to run on your host. Check it on the host before\n' >&2
    printf '      you next open the vault in Obsidian:\n' >&2
    printf '        cat -v %s\n' "$(_q "$f")" >&2
  fi
  if [[ -n "$dwhy" ]]; then
    printf 'NOTE: the vault'"'"'s .obsidian (%s) has a plugins folder that could not be looked through (%s):\n' "$(_term "$o")" "$dwhy" >&2
    printf '      Obsidian runs plugins from the folders in it, on your host, unsandboxed. Check it on the\n' >&2
    printf '      host before you next open the vault in Obsidian:\n' >&2
    printf '        ls -la %s\n' "$(_q "$o/plugins")" >&2
  fi
  return 0
}

# _u8_locale: a UTF-8 locale bash turns Cyrillic over in, into _u8_loc, or -
# where there is none; asked once, in a subshell, so the launcher's own locale
# is never changed.
_u8_locale() {
  [[ -z "${_u8_loc:-}" ]] || return 0
  _u8_loc="$(for _ul in C.UTF-8 C.utf8 en_US.UTF-8; do
    LC_ALL="$_ul"; _ut=$'\xd0\xb6'
    if [[ "${_ut~~}" == $'\xd0\x96' ]]; then printf '%s' "$_ul"; exit 0; fi
  done 2>/dev/null; printf -)"
}

# _case_flip <var> <name>: <name> with its case turned over, into <var>. bash
# turns over the letters of the current locale only, so under C a name with no
# ASCII letter (Док) came back as it was, and a directory by such a name was
# never seen to ignore case (automated security review of 1ed3de8). Such a name
# is turned over under a UTF-8 locale (_u8_locale), in a subshell, once per
# name; where there is none it stays as it was, and a WARNING says so, once.
_case_flip() {
  local -n _cf_v=$1
  local LC_ALL=C                   # in Turkish the other case of i is no I
  _cf_v="${2~~}"
  [[ "$_cf_v" == "$2" && "$2" == *[![:ascii:]]* ]] || return 0
  [[ -n "${_cfl_made:-}" ]] || { declare -gA _cfl=(); _cfl_made=1; }
  if [[ -z "${_cfl[$2]+x}" ]]; then
    _u8_locale
    if [[ "$_u8_loc" != - ]]; then
      _cfl[$2]="$(LC_ALL="$_u8_loc"; printf '%s/' "${2~~}")"; _cfl[$2]="${_cfl[$2]%/}"
    else
      _cfl[$2]="$2"
      if [[ -z "${_cf_warned:-}" ]]; then
        _cf_warned=1
        printf 'WARNING: no UTF-8 locale here (C.UTF-8 or en_US.UTF-8), so a name with no ASCII letter,\n' >&"${_rd_errfd:-2}"
        printf '         such as %s, was not tried in another case: a directory by such a name that\n' "$(_q "$2")" >&"${_rd_errfd:-2}"
        printf '         ignores case is not seen. Install one, or keep such names out of the mounts.\n' >&"${_rd_errfd:-2}"
      fi
    fi
  fi
  _cf_v="${_cfl[$2]}"
}

# _win_fs <dir>: whether <dir> is on a filesystem where Windows looks names up,
# or that holds NTFS's names: WSL's drvfs (9p with aname=drvfs; virtiofs on a
# WSL kernel), SMB (cifs, and the FUSE clients smbnetfs and gvfs), and NTFS
# mounted from Linux (ntfs3, ntfs-3g as fuseblk). Windows also reaches a name by its 8.3
# short name, on a volume that makes them (C:, by default), in a case-sensitive
# directory too: from a container, a read-only bind on .ai-containers did not
# cover AI-CON~1 (measured on Docker Desktop; automated security review of
# 1ed3de8). Nothing on Linux lists short names, so every name there counts as
# having one. Only drvfs over 9p is measured; SMB counts by the protocol
# (Windows and Samba both answer to 8.3 names by default), NTFS because its
# directories index the short names, virtiofs because WSL can serve drvfs over
# it (automated security review of 0e0ea9a). Not every type unknown here: an
# NFS home would be refused. Decided by the mount <dir> lies on, from
# /proc/self/mountinfo read once (_win_mounts); where that cannot be read, by
# statfs's type, a 9p one counting as drvfs. statfs names every FUSE filesystem
# fuse (virtiofs, smbnetfs, ntfs-3g, sshfs alike: GNU stat has no virtiofs), so
# there each counts, on any kernel: it fails closed (bugs review GIT-47).
# Linux only; cached.
_win_fs() {
  [[ "$OSTYPE" == linux* ]] || return 1
  [[ -n "${_wf_made:-}" ]] || { declare -gA _wf=(); _wf_made=1; }
  if [[ -z "${_wf[$1]+x}" ]]; then
    _win_mounts
    local _wf_i _wf_n=-1 _wf_r=0
    if [[ "$_wm_ok" == 1 ]]; then
      # Under no Windows mount: the common case, and no further look.
      for _wf_i in ${_wm_win[@]+"${!_wm_win[@]}"}; do
        [[ "${_wm_win[_wf_i]}" == / || "$1" == "${_wm_win[_wf_i]}" || "$1" == "${_wm_win[_wf_i]}"/* ]] && _wf_r=1
      done
      if [[ "$_wf_r" == 1 ]]; then
        for _wf_i in "${!_wm_mp[@]}"; do
          [[ "${_wm_mp[_wf_i]}" == / || "$1" == "${_wm_mp[_wf_i]}" || "$1" == "${_wm_mp[_wf_i]}"/* ]] || continue
          (( ${#_wm_mp[_wf_i]} >= _wf_n )) || continue
          _wf_n="${#_wm_mp[_wf_i]}"; _wf_r="${_wm_is[_wf_i]}"
        done
      fi
    else
      case "$(stat -f -c %T -- "$1" 2>/dev/null)" in
        v9fs|cifs|smb|smb2|smb3|ntfs|fuseblk|fuse) _wf_r=1 ;;
      esac
    fi
    _wf[$1]="$_wf_r"
  fi
  [[ "${_wf[$1]}" == 1 ]]
}

# _win_path <path>: whether a physical <path> lies on, or crosses, such a
# filesystem (_win_fs): then each of its names there is spelled from readdir,
# which lists no short name (_ds_readdir).
_win_path() {
  local _wp_p="$1"
  [[ "$_wp_p" == /* ]] || return 1
  while :; do
    _win_fs "${_wp_p:-/}" && return 0
    [[ -n "$_wp_p" ]] || return 1
    _wp_p="${_wp_p%/*}"
  done
}

# _win_mounts [mountinfo]: /proc/self/mountinfo (or the file given, for tests),
# once: every mount point (_wm_mp), whether it is drvfs or SMB (_wm_is), those
# that are (_wm_win), and the procfs mounts other than / (_wm_proc, for
# _walk_perproc_step); _wm_ok=1 if read. Mount points are unescaped as the
# kernel escapes them (\040, \011, \012, \134).
# The list is taken in one go: `read` goes back to the end of each line, and the
# kernel then writes the list anew from its beginning. Docker Desktop in WSL
# keeps a mount for each folder that a container was given while it runs, also
# once the container is gone, and with 5000 of them that took 49 s at every
# launch (measured; now half a second).
# shellcheck disable=SC2120  # [mountinfo] is the tests' (G345); the launcher reads its own
_win_mounts() {
  [[ -z "${_wm_ok:-}" ]] || return 0
  local _wm_src="${1:-/proc/self/mountinfo}"
  _wm_ok=0; _wm_mp=(); _wm_is=(); _wm_win=(); _wm_proc=(); _wm_wsl=0
  case "$(cat /proc/sys/kernel/osrelease 2>/dev/null)" in *[Mm]icrosoft*|*WSL*) _wm_wsl=1 ;; esac
  [[ -r "$_wm_src" ]] || return 0
  local _wm_l _wm_p _wm_t _wm_o _wm_j LC_ALL=C IFS=' '
  local -a _wm_lines=() _wm_f
  mapfile -t _wm_lines < "$_wm_src"
  local -; set -f                  # until this returns: a word of a line is no pattern
  for _wm_l in ${_wm_lines[@]+"${_wm_lines[@]}"}; do
    # <id> <parent> <device> <root> <mount point> <options> [<more>…] - <type> <source> <options>
    # shellcheck disable=SC2206  # by words, which is what a line is
    _wm_f=($_wm_l)
    _wm_p="${_wm_f[4]:-}"
    if [[ "$_wm_p" == *\\* ]]; then
      _wm_p="${_wm_p//\\040/ }"; _wm_p="${_wm_p//\\011/$'\t'}"
      _wm_p="${_wm_p//\\012/$'\n'}"; _wm_p="${_wm_p//\\134/\\}"
    fi
    for ((_wm_j = 6; _wm_j < ${#_wm_f[@]}; _wm_j++)); do [[ "${_wm_f[_wm_j]}" != - ]] || break; done
    _wm_t="${_wm_f[_wm_j+1]:-}"; _wm_o=",${_wm_f[_wm_j+3]:-},"
    _wm_mp+=("$_wm_p")
    case "$_wm_t" in
      cifs|smb3|smb2|smbfs|drvfs|ntfs|ntfs3|fuseblk|fuse.smbnetfs|fuse.gvfsd-fuse) _wm_is+=(1) ;;
      virtiofs) _wm_is+=("$_wm_wsl") ;;
      9p) if [[ "$_wm_o" == *,aname=drvfs[,\;]* ]]; then _wm_is+=(1); else _wm_is+=(0); fi ;;
      *) _wm_is+=(0) ;;
    esac
    [[ "${_wm_is[-1]}" == 0 ]] || _wm_win+=("$_wm_p")
    [[ "$_wm_t" != proc || "$_wm_p" == / ]] || _wm_proc+=("$_wm_p")
  done
  _wm_ok=1
}

# _ds_readdir <var>: the physical path in <var>, each name in a directory that
# ignores case on a filesystem whose kernel does not (_ci_alias_fs), and every
# name where Windows looks names up (_win_fs), spelled as readdir lists it:
# there an 8.3 short name (LONGNA~1) is the directory too, in a case-sensitive
# one as well, and readdir never lists it (automated security review of
# 0e0ea9a). Fails, with the rest respelled, if a directory that ignores
# case on another filesystem is on the way, for getcwd to spell. Each prefix
# once per shell (_dr_cache). The glob reads the directory once, in a subshell
# under a UTF-8 locale (_u8_locale), so a case bash folds only there is folded;
# the agent decides how many entries it holds, as for the scan. A directory
# whose listing names nothing that is the name — it cannot be read, folds a
# case bash does not, or the name is a short name — returns 2, with the path to it in <var>, and nothing is
# cached: getcwd would print the spelling given (automated security review of
# 1ed3de8).
_ds_readdir() {
  local -n _dr_v=$1
  local _dr_p="" _dr_r="${_dr_v#/}" _dr_c _dr_k _dr_m _dr_hit _dr_rc=0
  local -a _dr_g
  [[ -n "${_dr_cache_made:-}" ]] || { declare -gA _dr_cache=(); _dr_cache_made=1; }
  while [[ -n "$_dr_r" ]]; do
    _dr_c="${_dr_r%%/*}"
    if [[ "$_dr_r" == */* ]]; then _dr_r="${_dr_r#*/}"; else _dr_r=""; fi
    [[ -n "$_dr_c" ]] || continue
    _dr_k="$_dr_p/$_dr_c"
    if [[ -n "${_dr_cache[$_dr_k]+x}" ]]; then
      _dr_p="${_dr_cache[$_dr_k]% *}"; [[ "${_dr_cache[$_dr_k]##* }" == 0 ]] || _dr_rc=1; continue
    fi
    if _win_fs "${_dr_p:-/}" || { _ci_name "${_dr_p:-/}" "$_dr_c" && _ci_alias_fs "${_dr_p:-/}"; }; then
      _u8_locale
      _dr_g=()
      mapfile -d '' _dr_g < <(
        [[ "$_u8_loc" == - ]] || LC_ALL="$_u8_loc"
        shopt -s nocaseglob dotglob nullglob; shopt -u failglob
        _dr_l=("$_dr_p"/["${_dr_c:0:1}"]"${_dr_c:1}")
        (( ${#_dr_l[@]} == 0 )) || printf '%s\0' "${_dr_l[@]}")
      _dr_hit=""
      for _dr_m in ${_dr_g[@]+"${_dr_g[@]}"}; do
        if [[ ! -L "$_dr_m" && "$_dr_m" -ef "$_dr_p/$_dr_c" ]]; then _dr_hit="${_dr_m##*/}"; break; fi
      done
      if [[ -z "$_dr_hit" ]]; then _dr_v="$_dr_p/$_dr_c"; return 2; fi
      _dr_c="$_dr_hit"
    elif _ci_name "${_dr_p:-/}" "$_dr_c"; then
      _dr_rc=1
    fi
    _dr_p="$_dr_p/$_dr_c"
    _dr_cache[$_dr_k]="$_dr_p $_dr_rc"
  done
  _dr_v="${_dr_p:-/}"
  return "$_dr_rc"
}

# _spell_rec <var>: a path a walk reports spelled as on disk: a link by the
# directory it is in and its own name, anything else by its longest existing
# directory and the rest — a walk can end where nothing exists yet, which the
# agent can make (second review of the GIT-38 fix). A walk's records are
# physical already, so no cd: a subshell per record doubled a launch over an
# agent's links (second review).
_spell_rec() {
  local -n _sr_v=$1
  local _sr_d="$_sr_v" _sr_rest=""
  if [[ -L "$_sr_d" ]]; then _sr_rest="/${_sr_d##*/}"; _sr_d="${_sr_d%/*}"; fi
  while [[ "$_sr_d" == /?* && ! -d "$_sr_d" ]]; do
    _sr_rest="/${_sr_d##*/}$_sr_rest"; _sr_d="${_sr_d%/*}"
  done
  _disk_spell _sr_d
  _sr_v="${_sr_d%/}$_sr_rest"
  [[ -n "$_sr_v" ]] || _sr_v=/
}

# _canon_lex <out-var> <path>: an absolute, lexically normal <path> that need not
# exist, its longest existing directory taken by _cd_phys (spelled as on disk,
# links resolved) and the rest as written: where it would be, for a test of
# whether it lies in a mount (GIT-38).
_canon_lex() {
  local -n _cl_out=$1
  local _cl_d="$2" _cl_rest="" _cl_p
  while [[ "$_cl_d" == /?* && ! -d "$_cl_d" ]]; do
    _cl_rest="/${_cl_d##*/}$_cl_rest"; _cl_d="${_cl_d%/*}"
  done
  if _cd_phys _cl_p "${_cl_d:-/}"; then _cl_out="${_cl_p%/}$_cl_rest"; else _cl_out="$2"; fi
}

# _lex_link_dir <out-var> <path>: the directory, by _cd_phys, of the first
# symlink on the way of an absolute <path> as written; fails if there is none.
# Before it, a `..` steps where it is written to. A difference between how a
# path is written and where it is can be a link, or only its case or Unicode
# form (GIT-38). Not on the normalised path: `lnk/..` drops the link (review of
# the GIT-38 fix).
_lex_link_dir() {
  local -n _ll_out=$1
  local _ll_p="" _ll_rest="${2#/}" _ll_c
  while [[ -n "$_ll_rest" ]]; do
    _ll_c="${_ll_rest%%/*}"
    if [[ "$_ll_rest" == */* ]]; then _ll_rest="${_ll_rest#*/}"; else _ll_rest=""; fi
    case "$_ll_c" in
      ''|.) continue ;;
      ..) _ll_p="${_ll_p%/*}"; continue ;;
    esac
    if [[ -L "$_ll_p/$_ll_c" ]]; then _cd_phys _ll_out "${_ll_p:-/}"; return; fi
    _ll_p="$_ll_p/$_ll_c"
  done
  return 1
}

# _gdi_add_top <dir>: called from git_dirs_in; adds <dir> to its tops, once.
_gdi_add_top() {
  local _gat
  for _gat in ${tops[@]+"${tops[@]}"}; do [[ "$_gat" != "$1" ]] || return 0; done
  tops+=("$1")
}

# _gdi_points_back <.git file> <git directory>: whether the .git file's gitdir:
# names <git directory>, resolved physically from the file's own directory, as
# git resolves it; a link is read through, as git reads it (bugs review GIT-57).
_gdi_points_back() {
  local _pb_v="" _pb_d=""
  [[ -f "$1" ]] || return 1
  _git_ptr_read "$1" _pb_v || return 1
  [[ "$_pb_v" == "gitdir: "* ]] || return 1
  _cd_phys _pb_d "${1%/*}" "${_pb_v#gitdir: }" || return 1
  [[ "$_pb_d" == "$2" ]]
}

# _path_gone <path>: <path> names nothing, and is not merely hidden: walked as
# written (`..` stepping back where it is written), every directory on the way
# to the first name that is not there can be searched. A file or a link on the
# way, or a path that is there, is not gone.
_path_gone() {
  local _pg_p="" _pg_rest="${1#/}" _pg_c
  while [[ -n "$_pg_rest" ]]; do
    _pg_c="${_pg_rest%%/*}"
    if [[ "$_pg_rest" == */* ]]; then _pg_rest="${_pg_rest#*/}"; else _pg_rest=""; fi
    case "$_pg_c" in
      ''|.) continue ;;
      ..) _pg_p="${_pg_p%/*}"; continue ;;
    esac
    if [[ ! -e "$_pg_p/$_pg_c" && ! -L "$_pg_p/$_pg_c" ]]; then [[ -x "${_pg_p:-/}" ]]; return; fi
    _pg_p="$_pg_p/$_pg_c"
    [[ -d "$_pg_p" && ! -L "$_pg_p" ]] || return 1
  done
  return 1
}

# _git_wt_long <config file> <core.worktree as written>: one of more than 1000
# bytes that could not be entered refuses the launch, naming the file and the
# length, never the value; succeeds when it did. git follows an absolute
# core.worktree a component at a time, whatever its length (measured, git 2.56:
# 60 KB), and enters a relative one with one chdir; this launcher enters either
# with one cd, a relative one behind ./, which the kernel refuses at the length
# a path can have. The checkout git used was then no worktree here: the
# submodules its index records were not followed, and one under a pruned
# node_modules went unprotected behind "no worktree is known" (bugs review
# GIT-101; G292). Long and not entered cannot be told from too long to enter,
# so both refuse: on Linux a value of 1001 to about 4090 bytes is refused
# because it is not there, has a file on its way or cannot be searched, never
# for its length, and the refusal's words fit both. 1000 bytes, under the
# shortest such length there is (macOS's 1024) less the ./ and the NUL, so no
# table of platforms. Bytes: the count is taken in the C locale, and only the
# count. Asked whatever extensions.worktreeConfig says, as the two places are.
_git_wt_long() {
  local _wl_n
  _byte_len _wl_n "$2"
  (( _wl_n > 1000 )) || return 1
  _rd_fail "$1" long "$_wl_n"
  return 0
}
_byte_len() { local LC_ALL=C; printf -v "$1" '%s' "${#2}"; }

# _path_parts <array name> <path>: the path's components, split at every / in
# one pass, in time linear in its length. A leading or a doubled / gives an
# empty component, which the caller passes over. Split by the shell's own word
# splitting on / alone, with pathname expansion off for the moment (as
# split_env_list does), so a * in a name stays a name; no process is started.
_path_parts() {
  local -n _pp_o="$1"
  local IFS=/ _pp_f=0
  case "$-" in *f*) _pp_f=1 ;; esac
  set -f
  # shellcheck disable=SC2206  # intentional unquoted split on / alone; set -f above blocks pathname expansion
  _pp_o=($2)
  (( _pp_f )) || set +f
  return 0
}

# _gdi_blocked <path> <this mount>: a path a pointer names (a worktree's
# gitdir, an index's gitlink, a submodule's core.worktree) that cannot be
# reached because a directory on the way cannot be searched, by you: that
# directory, the first on the way, is protected read-only whole (kind unr, the
# chmod that restores it named) in each writable mount that holds it below its
# root, in <this mount>'s view or carried into the other's, as an unlistable
# directory the scan finds is. The agent owns the directories it can write and
# can chmod 000 one; where the scan does not look for unlistable directories
# (under a pruned name, deeper than six levels), the checkout behind it was
# neither bound nor named, and the agent could restore the mode in the next
# session and point its .git at a repository of its own (bugs review GIT-60;
# G153). Succeeds when it protected one.
# The way is walked from / as the kernel walks it, a component at a time from a
# physical directory: a link outside every writable mount is read and its target
# taken in its place, so a `..` after it steps back from where it led, and the
# directory that blocks the way is found where it is, which is how the mounts'
# sources are spelled. Walked as written, a checkout named through a link
# outside the mounts was found under no mount, and was neither bound nor named
# (bugs review GIT-96; a pointer through such a directory now refuses the launch
# first, GIT-114, and G290 checks that). Each directory is tested as it is entered, so
# nothing is asked about what lies below one that cannot be searched. A link in
# a writable mount, which the agent could have planted, ends the walk, judging
# nothing, before it is read; so do a name that is not there and more links
# than Linux follows (40). The walk starts no process but one readlink for each
# link outside the writable mounts. The path's own length is the only other bound: a
# `.` or an empty component is no step. So the way is split into its components
# once (_path_parts) and each is taken in turn. A link's target is split the
# same way and its components wait, the first on top, to be taken before the
# way goes on, so a link costs what its target is long, never what is left of
# the way. Taken off the front of a string one at a time, each step copied all
# that was left, and a core.worktree of 16 KB, which nothing bounds, cost a
# launch a minute (bugs review GIT-97; G291). The cost still grows with the
# way's length: a core.worktree, the one pointer with no bound on its length,
# is refused before it comes here when it is long (_git_wt_long; GIT-101), and
# a way of many real directories still costs the square of its depth, each
# test below looking the whole of it up again (GIT-102).
_gdi_blocked() {
  local _gb_p="" _gb_c _gb_t _gb_n=0 _gb_b="" _gb_j _gb_did="" _gb_k _gb_sn=0
  local -a _gb_w=() _gb_tw=() _gb_s=()
  [[ "$1" == /* ]] || return 1
  _path_parts _gb_w "$1"
  for _gb_c in ${_gb_w[@]+"${_gb_w[@]}"}; do
    # This component of the way, then every one a link's target left waiting.
    while :; do
      case "$_gb_c" in
        ''|.) ;;
        ..) _gb_p="${_gb_p%/*}" ;;
        *)
          if [[ -L "$_gb_p/$_gb_c" ]]; then
            if _in_writable "$_gb_p/$_gb_c"; then return 1; fi
            (( ++_gb_n <= 40 )) || return 1
            _readlink_exact _gb_t "$_gb_p/$_gb_c" || return 1
            if [[ "$_gb_t" == /* ]]; then _gb_p=""; fi
            _path_parts _gb_tw "$_gb_t"
            for (( _gb_k = ${#_gb_tw[@]} - 1; _gb_k >= 0; _gb_k-- )); do
              _gb_s[_gb_sn]="${_gb_tw[_gb_k]}"; _gb_sn=$((_gb_sn + 1))
            done
          else
            _gb_p="$_gb_p/$_gb_c"
            [[ -d "$_gb_p" ]] || return 1
            if [[ ! -x "$_gb_p" ]]; then _gb_b="$_gb_p"; break 2; fi
          fi ;;
      esac
      (( _gb_sn > 0 )) || break
      _gb_sn=$((_gb_sn - 1)); _gb_c="${_gb_s[_gb_sn]}"
    done
  done
  [[ -n "$_gb_b" ]] || return 1
  # Its parent, which could be entered, spelled as on disk: where names ignore
  # case, or through macOS's /System/Volumes/Data firmlink, the way could spell
  # a mount's source otherwise and be under none of them (bugs review GIT-98).
  _gb_t="${_gb_b%/*}"
  if _cd_phys _gb_t "${_gb_t:-/}"; then _gb_b="${_gb_t%/}/${_gb_b##*/}"; fi
  # Only one the agent could reach into, by launcher_dirs_in's rule: one it owns,
  # which it can chmod back, one of yours (LNCH-25), or one whose mode lets it
  # search. A directory nobody but its owner can enter (a database's data
  # directory) hides nothing the agent can touch. The rescan after the session
  # gets the launch's identity too (_git_uid, _git_gid; GIT-99); with none at
  # hand, every one counts.
  if [[ -n "${uid:-}" && -n "${gid:-}" ]] && ! _agent_reaches "$_gb_b" "$uid" "$gid" "$(id -u)"; then
    return 1
  fi
  for _gb_j in ${bsrc[@]+"${!bsrc[@]}"}; do
    [[ "$_gb_b" == "${bsrc[_gb_j]}"/* ]] || continue
    _gb_did=1
    if [[ "${bsrc[_gb_j]}" == "$2" ]]; then
      if [[ -z "${had[$_gb_b]:-}" ]]; then had[$_gb_b]=1; _gdi_unr+=("$_gb_b"); fi
    else
      _xm_t+=("$_gb_b"); _xm_by+=("$1"); _xm_j+=("$_gb_j"); _xm_k[${#_xm_t[@]}-1]=unr
    fi
  done
  [[ -n "$_gb_did" ]] || return 1
  # What was being looked for behind it, kept in the record (`want:`): the
  # directory is bound whole, so no launch sees the .git there, and once the
  # index that named the checkout drops it nothing leads there again (review of
  # the GIT-105 fix, A1). Only by the launch itself, never by the scan after the
  # session, which runs in a subshell and names what it finds. And only a way
  # written as the path it is, which is how an index's checkout comes here:
  # the scan takes a recorded path only where it is the directory's own, and
  # the other pointers (a core.worktree, a gitdir) are in files a launch binds
  # read-only, so they lead here again by themselves.
  if [[ -z "${_gb_norec:-}" ]] && (( BASH_SUBSHELL == 0 )); then
    # Past SANDBOX_GIT_MAX of them the launch is refused, as for any number the
    # agent can plant at no cost: an index entry each, behind one directory it
    # made unsearchable, and a thousand of them took a launch from 2 s to 44 s,
    # and every later one 20 s (re-review of the fix, C3). Each path once,
    # however many mounts expose it, and whatever its length: one too long to
    # record cost the same walk (last review, D2).
    if [[ -z "${_git_want_had[$1]:-}" ]]; then
      _git_want_had[$1]=1; _git_want_n=$((_git_want_n + 1))
      if (( ${#_git_want_new[@]} < 5 )); then _git_want_new+=("$1"); fi
    fi
    if [[ -z "${_git_want_dhad[$_gb_b]:-}" ]]; then
      _git_want_dhad[$_gb_b]=1
      if (( ${#_git_want_dirs[@]} < 5 )); then _git_want_dirs+=("$_gb_b"); fi
    fi
    if (( _git_want_n > ${gitmax:-200} )); then
      printf 'ERROR: more than %d checkouts that an index, a core.worktree or a gitdir names lie behind\n' "${gitmax:-200}" >&2
      printf '       directories that cannot be searched, so none of them can be looked at; refusing the\n' >&2
      printf '       launch. Among them:\n' >&2
      for _gb_c in "${_git_want_new[@]}"; do printf '         %s\n' "$(_q "$_gb_c")" >&2; done
      printf '       In their way (five at most):\n' >&2
      for _gb_c in "${_git_want_dirs[@]}"; do
        printf '         %s\n' "$(_q "$_gb_c")" >&2
        _unlistable_hint "$_gb_c" '           ' "${uid:-$(id -u)}"
      done
      printf '       Or remove the entries from the index if they are not yours, or raise SANDBOX_GIT_MAX.\n' >&2
      exit 1
    fi
    if [[ "/$1/" != *"/./"* && "/$1/" != *"/../"* && "$1" != *"//"* ]] && (( ${#1} <= 4096 )); then
      _git_report_record "$1" want "0 0 0"
    fi
  fi
  return 0
}

# _gdi_name_link <.git link>: names a .git link inside a writable mount, as
# launcher_ro_overlay names one a scan finds, once a launch however many find
# it, in the view of the first mount that exposes it outside a read-only
# overlay (bugs review GIT-55).
_gdi_name_link() {
  local _nl_j _nl_at _nl_r _nl_skip
  [[ -z "${_git_lnk_named[$1]:-}" ]] || return 0
  for _nl_j in ${bsrc[@]+"${!bsrc[@]}"}; do
    [[ "$1" == "${bsrc[_nl_j]}"/* ]] || continue
    _nl_at="${bdst[_nl_j]:-}${1#"${bsrc[_nl_j]}"}"; _nl_skip=""
    for _nl_r in ${ro_dsts[@]+"${ro_dsts[@]}"}; do
      if [[ "$_nl_at" == "$_nl_r" || "$_nl_at" == "$_nl_r"/* ]]; then _nl_skip=1; break; fi
    done
    [[ -z "$_nl_skip" ]] || continue
    _git_lnk_named[$1]=1
    printf 'WARNING: %s is a symlink inside a writable mount (%s); the agent can\n' "$(_term "$1")" "$(_term "${bdst[_nl_j]:-}")" >&2
    printf '         replace it with a git directory of its own, and your host'\''s git would\n' >&2
    printf '         run that one'\''s hooks there. Replace the link with what it names.\n' >&2
    return 0
  done
}

# _lex_norm <absolute path>: the path with . and .. resolved by name alone, no link
# followed — what it says, to compare with where it physically leads.
_lex_norm() {
  local -a out=()
  local p rest="${1#/}"
  # Split by hand: `read` stopped at a newline inside a component (GIT-18; G74).
  while [[ -n "$rest" ]]; do
    p="${rest%%/*}"
    if [[ "$rest" == */* ]]; then rest="${rest#*/}"; else rest=""; fi
    case "$p" in
      ''|.) ;;
      ..) if (( ${#out[@]} )); then unset 'out[-1]'; fi ;;
      *) out+=("$p") ;;
    esac
  done
  local IFS=/
  printf '/%s' "${out[*]}"
}

# _gdi_follow <dir> <path> <mount root> <named by> [own]: called from git_dirs_in, whose
# _gdi_dirs and had it extends. <path>, relative to <dir> unless absolute, is
# resolved physically, as git resolves a gitdir: or commondir; a git directory it
# leads to inside <mount root> joins the queue. One that is not a git directory
# there gets nothing made in it, and is named: git would refuse it, but an agent
# could make it one by the next launch. With a fifth argument (_gdi_out_cd), a
# common directory it leads to in a writable mount must be a repository's own.
_gdi_follow() {
  local t
  _gd_resolve "$1" "$2" "$4" t || return 0
  # Named by a .git file: its directory is that git directory's worktree, whose
  # index records its submodules (a linked worktree's or a separate git dir's
  # were never read; review of 236d347).
  # Every referrer is kept: one .git file must not choose the worktree a git
  # directory's index is read against (review of 3c754aa, HIGH).
  if _like "$4" '*/.git' && [[ -z "${gref[$t|$1]:-}" ]]; then
    gref[$t|$1]=1; gtop_g+=("$t"); gtop_d+=("$1"); _gref_add "$t" "$1"
    # A referrer for one already read: read it again, with this worktree too — a
    # decoy found first was otherwise the only one (review of 4e91bf3).
    # Every git directory takes its worktrees from referrers too: git uses a .git
    # file's directory for a */.git it names as well (review of the GIT-36/37 fix).
    if [[ -n "${gread[$t]:-}" && -n "${greftop[$t]:-}" ]]; then unset 'gread[$t]'; _gdi_ionly+=("$t"); fi
  fi
  if _like "$4" '*/.git' && ! _in_writable "$t"; then _gdi_out_cd "$t" "$3"; fi
  # A git directory outside this mount, reached from a .git file in it, that is
  # not a */.git or .git/modules one: its index is read here, against that .git
  # file's directory, which is this mount's — no other mount's scan sees the
  # referrer (a linked worktree in another mount than its main repository;
  # review of 8b3e0c5). It is protected by launcher_ro_overlay's queue.
  # A .git/modules/* one too: a submodule checkout mounted alone has its git
  # directory in the superproject, outside the mount (review of 3edee25).
  if _like "$4" '*/.git' && [[ "$t" != "$3" && "$t" != "$3"/* \
        && -z "${ionly_had[$t]:-}" ]] && _is_git_dir "$t"; then
    ionly_had[$t]=1; _gdi_ionly+=("$t")
  fi
  local _ok=""
  if [[ "$4" == */commondir ]]; then _is_common_dir "$t" && _ok=1; else _is_git_dir "$t" && _ok=1; fi
  # A .git directory is one whatever it holds, as the scan takes it (GIT-7,
  # GIT-48): one a decoy .git file or a planted commondir named first, while its
  # HEAD or objects/ were moved aside, was marked seen and only warned about, and
  # the gitdir that names its checkout then skipped it (bugs review GIT-61; G154).
  if [[ -z "$_ok" && -d "$t" && ! -L "$t" ]] && _like "$t" '*/.git'; then _ok=1; fi
  # Named by the commondir of a git directory outside every writable mount: git
  # takes it as the common directory whatever its own commondir says, and the
  # protection loop makes and binds its config and hooks only where it has none
  # but ./ (_git_cd_check()). A linked worktree's directory there passed as one,
  # its config neither made nor bound; refused, as a worktree's ../.. naming one
  # is (bugs review GIT-68; G171).
  if [[ -n "${5:-}" && -n "$_ok" ]] && _in_writable "$t" && ! _cd_own "$t"; then
    printf 'ERROR: %s names %s, which is no repository'\''s own git directory\n' "$(_term "$4")" "$(_term "$t")" >&2
    printf '       (one with no commondir but ./); refusing the launch. git takes its\n' >&2
    printf '       configuration and hooks from there for a checkout in a writable mount, and\n' >&2
    printf '       the agent could write them. Point %s at its repository'\''s\n' "$(_term "$4")" >&2
    printf '       own git directory, and launch again.\n' >&2
    # Never the target's commondir removed: git reads the target's config for
    # that checkout with it or without (GIT-70).
    if _cd_refs_loc "$t"; then
      _cd_refs_say commondir
    else
      printf '       If %s is not yours, move it (mv) to a directory you never mount. Do not remove\n' "$(_term "$t")" >&2
      printf '       %s/commondir: git would read %s/config for that checkout all the same.\n' "$(_term "$t")" "$(_term "$t")" >&2
    fi
    exit 1
  fi
  # Inside ANOTHER writable bind: recorded, and protected in that bind's view by
  # launcher_ro_overlay once every mount is scanned (reviews of dcf7dab, 4e7da47).
  local _j
  if [[ -n "$_ok" ]]; then
    for _j in ${bsrc[@]+"${!bsrc[@]}"}; do
      [[ "${bsrc[_j]}" != "$3" ]] || continue
      if [[ "$t" == "${bsrc[_j]}" || "$t" == "${bsrc[_j]}"/* ]]; then
        _xm_t+=("$t"); _xm_by+=("$4"); _xm_j+=("$_j")
      fi
    done
  fi
  # No git directory, in ANOTHER writable mount: named and watched as one in this
  # mount is, below. It was passed in silence, and nothing looked at it again
  # after a session that made it a repository (bugs review GIT-86; G193).
  if [[ -z "$_ok" && "$t" != "$3" && "$t" != "$3"/* && -z "${had[$t]:-}" ]] && _in_writable "$t"; then
    had[$t]=1; _gdi_not_git "$4" "$t"
  fi
  [[ "$t" == "$3" || "$t" == "$3"/* ]] || return 0
  [[ -z "${had[$t]:-}" ]] || return 0
  had[$t]=1
  if [[ -n "$_ok" ]]; then
    _gdi_dirs+=("$t")
  else
    _gdi_not_git "$4" "$t"
  fi
}

# _gdi_not_git <named by> <directory>: a .git file or commondir in reach names a
# directory in a writable mount that is no git directory. Named, with what
# follows: the agent can make it one, which the host's git then reads, and the
# check after the session looks at it again, where the scan may not (under
# node_modules), and where a common directory with no HEAD is no git directory
# to a scan by content (bugs review GIT-63; G169).
_gdi_not_git() {
  _git_watch_add "$2" "$1"
  if (( ++_gdi_warned <= 5 )); then
    printf 'WARNING: %s names %s, which is not a git directory; nothing there is protected.\n' "$(_term "$1")" "$(_term "$2")" >&2
    printf '         if the agent makes it one, your host'\''s git reads it unprotected until the next\n' >&2
    printf '         launch; when the container exits it is checked again, and named if git would run something.\n' >&2
  fi
}

# _gdi_out_cd <git directory> <mount root>: a git directory outside every
# writable mount that git uses for a checkout in one (a .git file names it, or a
# mount lies in its repository) takes its config and hooks from the common
# directory its commondir names. One that leads into a writable mount is
# followed as a commondir the scan finds is: protected in the mounts that expose
# it, and named where it is not there, is reached through a link the mount
# holds, or is no git directory. One outside them all is judged with it
# (GIT-44). Before, it was left to that mount's scan, which a pruned
# node_modules stops (bugs review GIT-65; G168).
_gdi_out_cd() {
  local c=""
  [[ -z "${ocd_had[$1]:-}" ]] || return 0
  ocd_had[$1]=1
  [[ -f "$1/commondir" ]] || return 0
  _git_ptr_read "$1/commondir" c || return 0
  [[ -n "$c" && "$c" != ./ && "$c" != . ]] || return 0
  _gdi_follow "$1" "$c" "$2" "$1/commondir" own
}

# _gdi_wt_kids <git directory> <out: directories> <out: unlistable>: every
# directory directly inside its worktrees/, where git keeps a linked worktree's
# directory, whatever each holds. Such a directory has no objects or refs, so
# what made it a git directory to the scan was a regular commondir, or inside a
# .git a regular gitdir: with its commondir a dangling link or a FIFO (and the
# gitdir gone) the launch never asked _git_cd_check(), bound nothing and said
# nothing, the session made the link's target, and the host's git in the
# checkout ran the agent's config. Taken by where it lies, never by what it
# holds, which the agent writes; each then goes through what any git directory
# does (bugs review GIT-78; G188 to G192).
# A worktrees that is a link refuses the launch, and so does a link in it: git
# reaches a worktree's directory through either (measured, git 2.56), a link
# cannot be pinned, and the agent could repoint it. One you cannot list, and a
# directory in it you cannot list, are bound read-only whole, as inside a .git.
# What is neither a directory nor a link there is passed over: git cannot enter it.
_gdi_wt_kids() {
  # shellcheck disable=SC2178  # nameref: shellcheck does not model `local -n`
  local -n _wk_d=$2 _wk_u=$3
  local _wk_m="$1/worktrees" _wk_k
  local -a _wk_l=()
  if [[ -L "$_wk_m" ]]; then
    printf 'ERROR: %s is a symlink; refusing the launch. git reaches every linked\n' "$(_term "$_wk_m")" >&2
    printf '       worktree'\''s directory through it, and takes each worktree'\''s configuration and\n' >&2
    printf '       hooks by what it finds there; the agent could repoint it. git never makes one.\n' >&2
    printf '       If you made it, put the directory it leads to in its place, on the host. If you\n' >&2
    printf '       did not, look at where it leads first. No command is printed here.\n' >&2
    exit 1
  fi
  [[ -d "$_wk_m" ]] || return 0
  _disk_spell _wk_m
  if [[ ! -r "$_wk_m" || ! -x "$_wk_m" ]]; then _wk_u+=("$_wk_m"); return 0; fi
  mapfile -d '' -t _wk_l < <(find "$_wk_m" -mindepth 1 -maxdepth 1 \( -type d -o -type l \) -print0 2>/dev/null)
  for _wk_k in ${_wk_l[@]+"${_wk_l[@]}"}; do
    if [[ -L "$_wk_k" ]]; then
      printf 'ERROR: %s is a symlink; refusing the launch. git takes a linked worktree'\''s\n' "$(_term "$_wk_k")" >&2
      printf '       directory through it, with the configuration and hooks it finds there, and the\n' >&2
      printf '       agent could repoint it. git never makes one.\n' >&2
      printf '       If you made it, put the directory it leads to in its place, on the host. If you\n' >&2
      printf '       did not, look at where it leads first. No command is printed here.\n' >&2
      exit 1
    fi
    _git_wt_kid[$_wk_k]=1
    if [[ ! -r "$_wk_k" || ! -x "$_wk_k" ]]; then _wk_u+=("$_wk_k"); else _wk_d+=("$_wk_k"); fi
  done
}

# _gdi_bare_up <dir> <mount root>: called from git_dirs_in's walk up from a mount.
# git's discovery asks of each directory, after its .git, whether it is itself a
# git directory, a bare repository, and stops there: git run in the mount then
# reads its config, through core.worktree too. One is taken as the repository the
# mount lies in, as a .git directory there is: judged out of every writable
# mount, protected in another writable mount's view, where that mount's scan
# stopped at a pruned node_modules (bugs review GIT-72; G176). Fails where <dir>
# is no git directory.
_gdi_bare_up() {
  _is_git_dir "$1" || return 1
  [[ -z "${ionly_had[$1]:-}" ]] || return 0
  ionly_had[$1]=1; _gdi_ionly+=("$1")
  if ! _in_writable "$1"; then
    gquiet[$1]=1; _gref_add "$1" "$1"; _gdi_out_cd "$1" "$2"
    return 0
  fi
  local _j
  for _j in ${bsrc[@]+"${!bsrc[@]}"}; do
    [[ "${bsrc[_j]}" != "$2" ]] || continue
    if [[ "$1" == "${bsrc[_j]}"/* ]]; then _xm_t+=("$1"); _xm_by+=("$2"); _xm_j+=("$_j"); fi
  done
}

git_dirs_in() {
  # shellcheck disable=SC2178  # nameref: shellcheck does not model `local -n`
  local -n _gdi_dirs=$1 _gdi_files=$2 _gdi_links=$3 _gdi_unr=$4
  local f lf g wt wcf wtp co rel back nref pb nc0
  local -a hits=() nogits=()
  local -A had=() nogit=()
  # git's own names however they are spelled: where case is ignored git opens
  # .GIT/head and .GIT/CONFIG as its own, and a repository the agent spelled so
  # was never found (second review of the GIT-38 fix). Elsewhere this finds a
  # few more names that the content checks below turn down.
  # The path patterns only for an entry whose name could match: seven -ipath
  # tests on every entry made every launch's scan half as slow again (third
  # review of the GIT-38 fix).
  mapfile -d '' -t hits < <(LC_ALL=C find "$5" -mindepth 1 -maxdepth 8 \
      \( \( \( -name node_modules -o -name vendor -o -name .venv -o -name target \) ! -ipath '*/.git/*' \) \
         -o \( \( -iname objects -o -iname refs -o -iname logs \) \
              \( -ipath '*/.git/objects' -o -ipath '*/.git/refs' -o -ipath '*/.git/logs' \
                 -o -ipath '*/.git/modules/*/objects' -o -ipath '*/.git/modules/*/refs' -o -ipath '*/.git/modules/*/logs' \) \) \) -prune \
      -o -iname HEAD ! -type d -print0 \
      -o -iname commondir -type f -print0 \
      -o -iname config -type f -print0 \
      -o -iname .git \( -type f -o -type l -o -type d \) -print0 \
      -o -type d -ipath '*/.git/*' -print0 2>/dev/null)
  for f in ${hits[@]+"${hits[@]}"}; do
    _lc lf "$f"
    # Matched only in another case: git's only where its directory ignores case.
    # On a case-sensitive filesystem a .Git is not git's, and was left alone
    # before (third review).
    case "$f" in
      */.git|*/HEAD|*/commondir|*/config|*/.git/*) ;;
      *) _ci_path "$f" || continue ;;
    esac
    if [[ "${lf##*/}" == .git ]]; then
      if [[ -L "$f" ]]; then _gdi_links+=("$f")
      elif [[ -f "$f" ]]; then _gdi_files+=("$f"); had[$f]=1
      elif [[ -d "$f" && ( ! -r "$f" || ! -x "$f" ) ]]; then _gdi_unr+=("$f")
      # A .git directory is protected whatever its HEAD holds: HEAD is not bound,
      # and `mv .git/HEAD .git/H` in one session hid the repository from the next
      # launch (GIT-7; G77). Queued once; its HEAD, if any, is skipped below.
      # Seven levels at most, as for one found by its HEAD (G12).
      elif [[ -d "$f" && -z "${had[$f]:-}" ]] && { rel="${f#"$5"/}"; rel="${rel//[!\/]/}"; (( ${#rel} < 7 )); }; then
        _gdi_dirs+=("$f"); had[$f]=1
      fi
      continue
    fi
    # A link is a HEAD whatever it leads to: git takes one whose text starts
    # refs/ without following it, and HEAD -> refs/heads was taken for a
    # directory (review of 7b41327, HIGH; G71). Taking every link over-accepts,
    # which only protects more.
    if [[ -d "$f" && ! -L "$f" ]]; then
      if [[ ! -r "$f" || ! -x "$f" ]]; then _gdi_unr+=("$f")
      # The git directories inside a .git count whatever their HEAD holds, as the
      # .git itself does: a linked worktree's (it has a commondir or a gitdir) and
      # a submodule's (objects and refs). One whose HEAD the agent removed was
      # dropped (automated security review of 855d205, HIGH; G78).
      # A worktree's under any git directory (a bare repository's too) has a
      # commondir or a gitdir; a submodule's has any of what git keeps there.
      elif [[ -z "${had[$f]:-}" ]]; then
        if [[ "${lf%/*}" == */worktrees ]] && [[ -f "$f/commondir" || -f "$f/gitdir" ]]; then
          _gdi_dirs+=("$f"); had[$f]=1
        # Both objects and refs as git takes them (_git_has_store), or any one of
        # these: git gc writes refs, a file, in every git directory's info/,
        # which either alone took for one (review of GIT-69's fix).
        # Not a submodule's lfs/, annex/ or svn/ (_gdi_tool_dir; GIT-75).
        elif [[ "$lf" == */.git/modules/* ]] && ! _gdi_tool_dir "$f" && { _git_has_store "$f" || [[ -d "$f/objects" || -d "$f/refs" \
               || -f "$f/config" || -d "$f/hooks" || -f "$f/index" || -f "$f/commondir" ]]; }; then
          _gdi_dirs+=("$f"); had[$f]=1
        fi
      fi
      continue
    fi
    g="${f%/*}"
    [[ -z "${had[$g]:-}" && -z "${nogit[$g]:-}" ]] || continue
    # Loose refs named HEAD, objects and refs are passed over, and left unmarked
    # in `had`, so that one a .git file names is still taken (_gdi_loose_refs; GIT-74).
    nc0=${_gdi_cost:-0}
    if _is_git_dir "$g" && ! _gdi_loose_refs "$g"; then _gdi_dirs+=("$g"); had[$g]=1; continue; fi
    # One that took a read to tell (a commondir or a config beside no HEAD, loose
    # refs) is counted, and past SANDBOX_GIT_MAX the launch is refused: the agent
    # can plant any number, and each cost every launch a process (final review
    # of GIT-79's fix: 500 took a launch from 2 s to 11 s; G196).
    nogit[$g]=1
    (( ${_gdi_cost:-0} > nc0 )) || continue
    nogits+=("$g")
    if (( ${#nogits[@]} > ${gitmax:-200} )); then
      printf 'ERROR: %s holds more than %d directories this launch had to read to tell that they\n' "$(_term "$5")" "${gitmax:-200}" >&2
      printf '       are no git directories (a file named commondir, or a config beside a hooks, with\n' >&2
      printf '       no HEAD; loose refs named HEAD, objects and refs), and each read costs every\n' >&2
      printf '       launch. Among them:\n' >&2
      for g in "${nogits[@]:0:5}"; do printf '         %s\n' "$(_q "$g")" >&2; done
      printf '       Remove those that are not yours, mount narrower directories, or raise\n' >&2
      printf '       SANDBOX_GIT_MAX if every one of them is yours.\n' >&2
      exit 1
    fi
  done
  # Submodules the scan cannot see — a vendor/ is pruned by name, and submodules
  # commonly live in one: an absorbed one's checkout through its git directory's
  # core.worktree, and every submodule a repository's INDEX records (a gitlink),
  # whose .git may be a directory embedded in the checkout. Followed until
  # nothing new turns up, so a submodule's own submodules are found too. The
  # index is read with git, fsmonitor off, so a config tampered with before this
  # protection existed runs nothing here; without git, only what the scan sees.
  for g in ${_gdi_dirs[@]+"${_gdi_dirs[@]}"}; do had[$g]=1; done
  # _gdi_follow's WARNINGs: five named, then a count — every .git file is the
  # agent's to write (re-review of batch 9).
  local n=0 nf=0 top rec mode path tgt _gdi_warned=0
  local -a gtop_g=() gtop_d=() tops=() _gdi_ionly=()
  local _j
  local qq
  local -A ionly_had=() gpend=() gquiet=() gread=() gref=() greftop=() gwarned=() ocd_had=()
  local gchanged up=""
  local ni=0
  # The repository a mount sits in, when the mount is a subdirectory of one: its
  # index, outside the mount and out of the agent's reach, records submodules
  # inside it that the scan prunes (review of 3edee25; G60). Index only.
  # Past every .git inside a writable bind, which the agent could have planted
  # between a nested mount and the real repository (review of 4e91bf3), to the
  # first one outside them all. An unreadable one out there is the user's own
  # (a sparse index), and is not named on every launch.
  up="${5%/*}"
  while [[ -n "$up" ]]; do
    # A directory or a regular file only: a FIFO planted as .git blocked the read
    # for ever (automated security review of 4a800a9; G64). Quiet only where the
    # .git itself is out of every writable bind.
    # One that is no git directory, a link to one too, git passes over, and goes
    # on up: so does this walk, which stopped there and judged no repository
    # (bugs review GIT-52; G155). _is_git_dir takes more than git does, so it
    # never passes over one git would use (an objects or refs that is a file
    # included, GIT-69). A link the agent could repoint is still named.
    # A .git that is neither a directory nor a regular file is passed over too:
    # a link that leads nowhere, one that loops or that you may not follow, a
    # FIFO, a device, a link to either. git 2.45 takes each for no .git and asks
    # the directory itself; git 2.56 still does for a dangling link, and dies at
    # the others (both measured; git's source has the change in 2.54). With one
    # in a bare repository's directory, which the agent can make in a writable
    # mount, that repository was not asked about: nothing of it was bound, and
    # outside every mount the next repository up was judged in its place (bugs
    # review GIT-95; G240). The .git is tested here, never opened (G64).
    if { [[ -d "$up/.git" ]] && ! { _cd_phys tgt "$up/.git" && _is_git_dir "$tgt"; }; } \
       || [[ ( -e "$up/.git" || -L "$up/.git" ) && ! -d "$up/.git" && ! -f "$up/.git" ]]; then
      if [[ -L "$up/.git" ]] && _in_writable "$up/.git"; then _gdi_name_link "$up/.git"; fi
      if _gdi_bare_up "$up" "$5"; then _in_writable "$up" || break; fi
      up="${up%/*}"; continue
    fi
    if [[ ( -d "$up/.git" || -f "$up/.git" ) && ! -L "$up/.git" ]]; then
      if [[ -d "$up/.git" ]]; then
        if _is_git_dir "$up/.git" && [[ -z "${ionly_had[$up/.git]:-}" ]]; then
          ionly_had[$up/.git]=1; _gdi_ionly+=("$up/.git")
          # Judged too, when out of every writable bind: husky's layout for a
          # project not at the git root has its hooks in the mounted directory
          # (review of the GIT-44 fix). In ANOTHER writable bind, past what its
          # scan reached, it is protected in that bind's view, as a .git file's
          # target is (re-review of the GIT-44 fix).
          if ! _in_writable "$up/.git"; then
            gquiet[$up/.git]=1; _gref_add "$up/.git" "$up"; _gdi_out_cd "$up/.git" "$5"
          else
            for _j in ${bsrc[@]+"${!bsrc[@]}"}; do
              [[ "${bsrc[_j]}" != "$5" ]] || continue
              if [[ "$up/.git" == "${bsrc[_j]}"/* ]]; then _xm_t+=("$up/.git"); _xm_by+=("$5"); _xm_j+=("$_j"); fi
            done
          fi
        elif _is_git_dir "$up/.git" && ! _in_writable "$up/.git"; then
          # Queued already by a .git file lower in the mount that names it, which
          # the agent can write: quiet all the same, as the repository the mount
          # lies in, out of every writable bind, is (bugs review GIT-100; G253).
          gquiet[$up/.git]=1
        fi
      else
        # The file itself, in another writable mount past that mount's scan, is
        # bound read-only in that mount's view, as the scan binds one it finds:
        # the agent could otherwise point it at a git directory of its own, and
        # the host's git would use that one here (bugs review GIT-55; G142).
        for _j in ${bsrc[@]+"${!bsrc[@]}"}; do
          [[ "${bsrc[_j]}" != "$5" ]] || continue
          if [[ "$up/.git" == "${bsrc[_j]}"/* ]]; then
            _xm_t+=("$up/.git"); _xm_by+=("$5"); _xm_j+=("$_j"); _xm_k[${#_xm_t[@]}-1]="file"
          fi
        done
        tgt=""; _git_ptr_read "$up/.git" tgt || true
        if [[ "$tgt" == "gitdir: "* ]]; then
          _gdi_follow "$up" "${tgt#gitdir: }" "$5" "$up/.git"
          if ! _in_writable "$up/.git"; then
            tgt="${tgt#gitdir: }"; [[ "$tgt" == /* ]] || tgt="$up/$tgt"
            # The git directory it names too: one in the agent's reach is its to make
            # unreadable (automated security review of 1a30bb4).
            if _cd_phys tgt "$tgt" && ! _in_writable "$tgt"; then gquiet[$tgt]=1; fi
          fi
        fi
      fi
      _in_writable "$up" || break
    elif [[ -L "$up/.git" ]] && { [[ -d "$up/.git" || -f "$up/.git" ]] || _in_writable "$up/.git"; }; then
      # A link out of every writable bind is the user's: git follows it, as
      # `repo` checkouts have it, and so does this; skipped, the next repository
      # up was judged instead (re-review of the GIT-44 fix).
      # One in a writable mount past that mount's scan is the agent's to repoint:
      # named, as the scan names one, and followed as one outside them (bugs
      # review GIT-55; G142).
      if _in_writable "$up/.git"; then _gdi_name_link "$up/.git"; fi
      if [[ -d "$up/.git" ]] && _cd_phys tgt "$up/.git" && _is_git_dir "$tgt" && [[ -z "${ionly_had[$tgt]:-}" ]]; then
        ionly_had[$tgt]=1; _gdi_ionly+=("$tgt")
        # Its checkout is where the link lies: the worktree its index is read
        # against, as a .git file's directory is; and a target in ANOTHER
        # writable bind is protected there, as a .git directory is (final review
        # of the GIT-44 fix).
        if [[ -z "${gref[$tgt|$up]:-}" ]]; then gref[$tgt|$up]=1; gtop_g+=("$tgt"); gtop_d+=("$up"); fi
        # The checkout a relative core.hooksPath is judged from, wherever the
        # target lies (second final review of the GIT-44 fix; GIT-46).
        _gref_add "$tgt" "$up"
        if ! _in_writable "$tgt"; then
          gquiet[$tgt]=1; _gdi_out_cd "$tgt" "$5"
        elif [[ "$tgt" == "$5" || "$tgt" == "$5"/* ]]; then
          # In this mount, past what its scan reached: protected here, as a .git
          # file's target is (_gdi_follow; GIT-46).
          if [[ -z "${had[$tgt]:-}" ]]; then had[$tgt]=1; _gdi_dirs+=("$tgt"); fi
        else
          for _j in ${bsrc[@]+"${!bsrc[@]}"}; do
            [[ "${bsrc[_j]}" != "$5" ]] || continue
            if [[ "$tgt" == "${bsrc[_j]}"/* ]]; then _xm_t+=("$tgt"); _xm_by+=("$up/.git"); _xm_j+=("$_j"); fi
          done
        fi
      elif [[ -f "$up/.git" ]]; then
        # One that leads to a file, which git reads as a .git file: followed as
        # one (review of the GIT-55 fix; G142), out of every writable mount too,
        # quiet there as a .git file is (bugs review GIT-52; G155).
        tgt=""; _git_ptr_read "$up/.git" tgt || true
        if [[ "$tgt" == "gitdir: "* ]]; then
          _gdi_follow "$up" "${tgt#gitdir: }" "$5" "$up/.git"
          if ! _in_writable "$up/.git"; then
            tgt="${tgt#gitdir: }"; [[ "$tgt" == /* ]] || tgt="$up/$tgt"
            if _cd_phys tgt "$tgt" && ! _in_writable "$tgt"; then gquiet[$tgt]=1; fi
          fi
        fi
      fi
      _in_writable "$up" || break
    elif [[ ! -e "$up/.git" && ! -L "$up/.git" ]] && _gdi_bare_up "$up" "$5"; then
      _in_writable "$up" || break
    fi
    up="${up%/*}"
  done
  local -A tseen=()
  local q wxk wptr gone _gdi_wk
  local -a _gdi_wkd=() _gdi_wku=()
  local -a links=() _gdi_all=() _gdi_fcnt=()
  local gover="" _gdi_fk=0 _gdi_ff _gdi_fro _gdi_fat _gdi_fr
  local _rq _rqp _rqk _rqt _rqd _rqn=0 _rq_done="" _gb_norec=""
  local -A _rqid=() _rqunr=()
  local -a _rqnm=()
  while :; do
  while (( n < ${#_gdi_dirs[@]} || nf < ${#_gdi_files[@]} || ni < ${#_gdi_ionly[@]} )); do
    # Past SANDBOX_GIT_MAX the launch is refused anyway: following on, and
    # reading an index per planted repository, cost minutes first (GIT-9; G83).
    # The .git files count too, as the protection loop counts each: 3000 planted
    # ones, naming directories that are not there, were all read and resolved
    # before the launch was refused, 43 s later (bugs review GIT-107; G326).
    # Not those under a read-only overlay, which the protection loop does not
    # count either: the overlay holds them, and a launcher directory may hold
    # any number (G126). They are still read, each at every launch, so past
    # the limit the launch says where they are (_gdi_rof).
    while (( _gdi_fk < ${#_gdi_files[@]} )); do
      _gdi_ff="${_gdi_files[_gdi_fk]}"; _gdi_fk=$((_gdi_fk + 1)); _gdi_fro=""
      if [[ -n "${_gdi_dst:-}" ]]; then
        _gdi_fat="$_gdi_dst${_gdi_ff#"$5"}"
        for _gdi_fr in ${_git_ro_dsts[@]+"${_git_ro_dsts[@]}"}; do
          if [[ "$_gdi_fat" == "$_gdi_fr"/* ]]; then _gdi_fro=1; break; fi
        done
      fi
      if [[ -z "$_gdi_fro" ]]; then _gdi_fcnt+=("$_gdi_ff")
      else
        _gdi_nro=$((_gdi_nro + 1))
        if (( ${#_gdi_rof[@]} < 5 )); then _gdi_rof+=("$_gdi_ff"); fi
      fi
    done
    if (( ${#_gdi_dirs[@]} + ${#_gdi_fcnt[@]} > ${gitmax:-200} )); then
      gover=1
      _gdi_all=(${_gdi_dirs[@]+"${_gdi_dirs[@]}"} ${_gdi_fcnt[@]+"${_gdi_fcnt[@]}"})
      _gdi_over+=("${_gdi_all[@]:${gitmax:-200}:5}"); _gdi_all=()
      break 2
    fi
    # A .git FILE names the git directory git uses there (`gitdir: <path>`), and a
    # linked worktree's commondir its common one; either can lie where the scan
    # does not go (node_modules, past depth 8), and was mounted read-only while
    # what it names stayed writable for the host's git to read (review of batch
    # 9, finding 4; G47). Each is followed into the queue.
    if (( nf < ${#_gdi_files[@]} )); then
      f="${_gdi_files[nf]}"; nf=$((nf + 1))
      # Only CR and LF stripped, as git does: `gitdir: g ` names `g ` (security
      # review of e2741b1).
      tgt=""; _git_ptr_read "$f" tgt || true
      [[ "$tgt" == "gitdir: "* ]] || continue
      _gdi_follow "${f%/*}" "${tgt#gitdir: }" "$5" "$f"
      continue
    fi
    if (( n >= ${#_gdi_dirs[@]} )); then
      # Index only: protected through the queue, its commondir followed there.
      g="${_gdi_ionly[ni]}"; ni=$((ni + 1))
    else
      g="${_gdi_dirs[n]}"; n=$((n + 1))
      # Every directory under its worktrees/, whatever it holds (GIT-78): queued
      # here, so one a .git file or a commondir led to has its own taken too.
      _gdi_wkd=(); _gdi_wku=()
      _gdi_wt_kids "$g" _gdi_wkd _gdi_wku
      for _gdi_wk in ${_gdi_wkd[@]+"${_gdi_wkd[@]}"}; do
        if [[ -z "${had[$_gdi_wk]:-}" ]]; then _gdi_dirs+=("$_gdi_wk"); had[$_gdi_wk]=1; fi
      done
      for _gdi_wk in ${_gdi_wku[@]+"${_gdi_wku[@]}"}; do
        [[ -z "${had[$_gdi_wk]:-}" ]] || continue
        had[$_gdi_wk]=1
        # One inside a .git the scan queued too, unmarked: the protection loop
        # binds it once, the second being under the first's overlay (G190).
        _gdi_unr+=("$_gdi_wk")
      done
      # A commondir that is a link is read through, as git reads it; the protection
      # step names the link itself, which the agent can repoint (security review).
      if [[ -f "$g/commondir" ]]; then
        tgt=""; _git_ptr_read "$g/commondir" tgt || true
        if [[ -n "$tgt" && "$tgt" != ./ && "$tgt" != . ]]; then _gdi_follow "$g" "$tgt" "$5" "$g/commondir"; fi
      fi
    fi
    # The worktree its index is read against: where a .git directory lies, a
    # submodule's core.worktree, and only for a git directory that is neither (a
    # linked worktree's, a separate git dir) the directories of the .git files
    # naming it — each of them, once, so a decoy adds a worktree to check and
    # cannot replace one (review of 3c754aa, HIGH; G53).
    tops=(); top=""
    if _like "$g" '*/.git'; then tops=("${g%/*}"); fi
    # Its core.worktree, from config and config.worktree, for every git directory,
    # resolved physically, as git takes it (chdir, then its real path): a `..`
    # after a link steps out of where the link leads, and a relative one goes
    # through ./, or cd takes `-` for its previous directory (GIT-32, GIT-33; G113).
    for wcf in "$g/config" "$g/config.worktree"; do
      # An empty one, which every repository now has, sets none (GIT-81).
      [[ -s "$wcf" ]] || continue
      _git_config_get wt "$wcf" core.worktree || continue
      if [[ -n "$wt" ]] && _cd_phys wtp "$g" "$wt"; then _git_wt_perproc "$g" "$wt" "$wcf"; _gdi_add_top "$wtp"
      elif [[ -n "$wt" ]]; then
        # Too long to tell whether git reaches it: refused (GIT-101), before the
        # walk through /proc, whose budget such a value can exceed. The check
        # after a session, where a refusal only cuts the search short, goes on.
        if _git_wt_long "$wcf" "$wt"; then continue; fi
        _git_wt_perproc "$g" "$wt" "$wcf"
        # Not reached for a directory on the way you cannot search (GIT-60).
        [[ "$wt" == /* ]] || wt="$g/$wt"
        _gdi_blocked "$wt" "$5" || true
      fi
    done
    # A linked worktree, with extensions.worktreeConfig on, takes the common
    # config's core.worktree too, resolved from its own git directory (review of
    # the GIT-36/37 fix). Read whatever the extension says, as config.worktree
    # is (GIT-81): anything of yours can turn it on.
    if [[ -f "$g/commondir" ]]; then
      tgt=""; _git_ptr_read "$g/commondir" tgt || true
      if [[ -n "$tgt" && "$tgt" != ./ && "$tgt" != . ]] && _cd_phys wcf "$g" "$tgt" \
         && _git_config_get wt "$wcf/config" core.worktree && [[ -n "$wt" ]]; then
        if _cd_phys wtp "$g" "$wt"; then _git_wt_perproc "$g" "$wt" "$wcf/config"; _gdi_add_top "$wtp"
        # One too long to enter from here is refused, as above (GIT-101).
        elif ! _git_wt_long "$wcf/config" "$wt"; then
          _git_wt_perproc "$g" "$wt" "$wcf/config"
          # Not reached from here for a directory on the way you cannot search:
          # a relative one leads elsewhere from this directory than from the
          # repository's, which is all the place above asks about (GIT-60,
          # GIT-103; G295).
          [[ "$wt" == /* ]] || wt="$g/$wt"
          _gdi_blocked "$wt" "$5" || true
        fi
      fi
    fi
    # Every git directory — a .git one too, a linked worktree's, a separate git
    # dir, a submodule's — also takes the directories of the .git files naming it
    # (review of 8b3e0c5; git uses that directory for any it names, review of the
    # GIT-36/37 fix), and a linked worktree's gitdir, each once and at most twenty:
    # a decoy adds one to check and cannot replace one (review of 3c754aa). A
    # submodule's core.worktree replaced them, and once the ./ placeholder exists
    # git ignores one in config and uses the .git file's directory (GIT-36; G115).
    tseen=(); nref=0
    for wcf in ${tops[@]+"${tops[@]}"}; do tseen[$wcf]=1; done
    # A linked worktree's git directory points back at its checkout's .git file
    # (gitdir): one more candidate, inside this mount — a decoy pointer adds a
    # checkout to check, no more.
    if [[ -f "$g/gitdir" ]]; then
      tgt=""; _git_ptr_read "$g/gitdir" tgt gitdir || true
      if _like "$tgt" '*/.git'; then tgt="${tgt%/*}"; fi
      # Relative too, as git 2.48 and later can write it (worktree.useRelativePaths):
      # from this git directory, as the overlay reads it for core.hooksPath. Taken
      # only absolute, the checkout of such a worktree under a pruned directory
      # was never reached (bugs review GIT-53; G143).
      if [[ -n "$tgt" && "$tgt" != /* ]]; then tgt="$g/$tgt"; fi
      # One behind a directory you cannot search, made so by the agent, is not
      # reached: that directory is protected whole (_gdi_blocked; GIT-60).
      if [[ "$tgt" == /* ]] && { [[ ! -d "$tgt" ]] || [[ ! -x "$tgt" ]]; }; then _gdi_blocked "$tgt" "$5" || true; fi
      # Only a checkout whose .git names this git directory back: the agent can
      # write gitdir before the first protection, and one naming any directory
      # in the mount silenced "no worktree is known" while the real checkout,
      # under a pruned directory, went unread (bugs review GIT-57).
      if [[ "$tgt" == /* && -d "$tgt" ]] && _cd_phys tgt "$tgt" \
         && [[ "$tgt" == "$5" || "$tgt" == "$5"/* ]]; then
        pb=""
        if _gdi_points_back "$tgt/.git" "$g"; then
          pb=1; if [[ -z "${tseen[$tgt]:-}" ]]; then tseen[$tgt]=1; tops+=("$tgt"); fi
        fi
        # Its .git is taken like one the scan finds, which under a pruned
        # directory it does not, whatever it is and names, and whatever else
        # names the checkout (a core.worktree the agent writes here, where git
        # never reads one, named it first and the bind stopped): a file is bound
        # read-only and followed, so one an earlier session pointed at a
        # repository of the agent's protects that repository too; a link is
        # named; a directory, a repository the agent made there, is protected as
        # one (bugs review GIT-58; G146). Pointing back, it is a known referrer,
        # so following it does not read this git directory again.
        if [[ -L "$tgt/.git" ]]; then
          if [[ -z "${had[$tgt/.git]:-}" ]]; then _gdi_links+=("$tgt/.git"); had[$tgt/.git]=1; fi
        elif [[ -f "$tgt/.git" ]]; then
          if [[ -z "${had[$tgt/.git]:-}" ]]; then _gdi_files+=("$tgt/.git"); had[$tgt/.git]=1; fi
          if [[ -n "$pb" ]]; then gref[$g|$tgt]=1; fi
        elif [[ -d "$tgt/.git" && -z "${had[$tgt/.git]:-}" ]]; then
          if [[ ! -r "$tgt/.git" || ! -x "$tgt/.git" ]]; then _gdi_unr+=("$tgt/.git"); else _gdi_dirs+=("$tgt/.git"); fi
          had[$tgt/.git]=1
        fi
      fi
      # One in ANOTHER writable mount, past that mount's scan (under its pruned
      # node_modules, say), which only this gitdir reaches: its .git is taken in
      # that mount's view, as the walk up takes one there (GIT-55). A file is
      # bound read-only, and followed when it names another git directory, so
      # one an earlier session pointed at a repository of the agent's protects
      # that repository too; a link is named; a directory is protected as a
      # repository. Left writable, the agent could point it at a repository of
      # its own, whose hooks the host's git would run there (bugs review GIT-59;
      # G152). One that points back names this git directory, protected here.
      if [[ "$tgt" == /* && -d "$tgt" ]] && _cd_phys tgt "$tgt" \
         && [[ "$tgt" != "$5" && "$tgt" != "$5"/* ]] && _in_writable "$tgt/.git"; then
        if [[ -L "$tgt/.git" ]]; then
          _gdi_name_link "$tgt/.git"
        elif [[ -f "$tgt/.git" || -d "$tgt/.git" ]]; then
          wxk="file"
          if [[ -d "$tgt/.git" ]]; then
            wxk="dir"; if [[ ! -r "$tgt/.git" || ! -x "$tgt/.git" ]]; then wxk="unr"; fi
          fi
          for _j in ${bsrc[@]+"${!bsrc[@]}"}; do
            [[ "${bsrc[_j]}" != "$5" && "$tgt/.git" == "${bsrc[_j]}"/* ]] || continue
            _xm_t+=("$tgt/.git"); _xm_by+=("$g/gitdir"); _xm_j+=("$_j"); _xm_k[${#_xm_t[@]}-1]="$wxk"
          done
          if [[ "$wxk" == file ]] && ! _gdi_points_back "$tgt/.git" "$g"; then
            wptr=""; _git_ptr_read "$tgt/.git" wptr || true
            if [[ "$wptr" == "gitdir: "* ]]; then _gdi_follow "$tgt" "${wptr#gitdir: }" "$5" "$tgt/.git"; fi
          fi
        fi
      fi
    fi
    for (( q = 0; q < ${#gtop_g[@]}; q++ )); do
      [[ "${gtop_g[q]}" == "$g" && -z "${tseen[${gtop_d[q]}]:-}" ]] || continue
      tseen[${gtop_d[q]}]=1
      # Refused past twenty, as SANDBOX_GIT_MAX refuses: skipping the rest let
      # decoys that sort first leave the real checkout unchecked (automated
      # security review of 3edee25). No real tree has that many.
      if (( ++nref > 20 )); then
        printf 'ERROR: more than 20 .git files in %s name %s; refusing the launch.\n' "$(_term "$5")" "$(_term "$g")" >&2
        printf '       Among them, in:\n' >&2
        for (( qq = 0; qq < 5 && qq < ${#tops[@]}; qq++ )); do printf '         %s\n' "$(_term "${tops[qq]}")" >&2; done
        printf '       Remove the .git files that are not yours.\n' >&2
        exit 1
      fi
      tops+=("${gtop_d[q]}")
    done
    greftop[$g]=1
    # None yet: the .git file naming it may turn up later (through an index read
    # later still), so it waits, and is retried until no waiting one gains one
    # (automated security review of 3edee25).
    if (( ${#tops[@]} == 0 )); then
      gpend[$g]=1
      continue
    fi
    unset 'gpend[$g]'
    for top in "${tops[@]}"; do
      if [[ -f "$top/.git" && ! -L "$top/.git" && -z "${had[$top/.git]:-}" ]] && _like "$g" '*/.git/modules/*' \
         && [[ "$top" == "$5" || "$top" == "$5"/* ]]; then
        _gdi_files+=("$top/.git"); had[$top/.git]=1
      fi
    done
    _git_usable || continue
    # Read once: what ls-files lists does not depend on the worktree, and a read
    # per referrer let each planted .git file cost another (review of 8b3e0c5).
    links=()
    gread[$g]=1; _gdi_wt_read[$g]=1
    if ! _git_index_read links "$g" "${tops[0]}"; then
      [[ -z "${greftop[$g]:-}" || -z "${gwarned[$g]:-}" ]] || continue
      links=()
      if [[ -z "${gquiet[$g]:-}" ]]; then
        gwarned[$g]=1
        printf 'WARNING: cannot read the index of %s; submodules recorded in it are not followed,\n' "$(_q "$g")" >&2
        printf '         so a checkout of one that the scan does not reach is not protected.\n' >&2
      fi
    fi
    local gskip=0 gnl=0 r dsp
    local -a gco=() gphys=()
    local -A gres=()
    # Where each existing checkout physically is, resolved in ONE subshell per
    # index: a $(cd; pwd -P) per (gitlink, worktree top) pair, with 20 tops the
    # agent can plant, cost minutes for an index of its with thousands of
    # gitlinks; and an index with more than 1000 refuses the launch (GIT-8; G82).
    for rec in ${links[@]+"${links[@]}"}; do
      [[ "${rec%% *}" == 160000 ]] || continue
      # Past 1000 the launch is refused, as past SANDBOX_GIT_MAX: the agent writes
      # the index, and a cut that only warned left the gitlink it put last
      # unprotected (automated security review of the batch 10 branch; G82).
      if (( ++gnl > 1000 )); then
        printf 'ERROR: the index of %s records more than 1000 submodules; refusing the launch:\n' "$(_q "$g")" >&2
        printf '       a checkout of one past them would not be protected. Mount narrower directories, or :ro.\n' >&2
        exit 1
      fi
      path="${rec#*$'\t'}"
      for top in "${tops[@]}"; do
        co="$top/$path"
        if [[ "$co" == "$5"/* ]] && [[ -e "$co" || -L "$co" ]]; then gco+=("$co"); fi
      done
    done
    if (( ${#gco[@]} )); then
      mapfile -d '' -t gphys < <(cd / && for r in "${gco[@]}"; do
        if cd -P -- "$r" 2>/dev/null; then printf '%s\0' "$PWD"; else printf '\0'; fi; done)
      for (( r = 0; r < ${#gco[@]}; r++ )); do gres[${gco[r]}]="${gphys[r]:-}"; done
      # bash keeps the spelling it was given: one in another case, on a
      # filesystem that ignores case, is a case difference, and named below. Left
      # as written, it was a writable pin over a launcher's read-only overlay
      # (review of the GIT-38 fix).
      for (( r = 0; r < ${#gco[@]}; r++ )); do
        [[ "${gres[${gco[r]}]}" == "${gco[r]}" ]] || continue
        dsp="${gco[r]}"; _disk_spell dsp; gres[${gco[r]}]="$dsp"
      done
    fi
    gnl=0
    for rec in ${links[@]+"${links[@]}"}; do
      mode="${rec%% *}"; path="${rec#*$'\t'}"
      [[ "$mode" == 160000 && -n "$path" ]] || continue
      (( ++gnl <= 1000 )) || break
      # The index is the agent's to write, and git reads a hand-made entry such
      # as ../../victim as is: a path that steps out (.., ., an empty or
      # absolute component), or that a link on the way sends elsewhere, is not
      # followed (re-review of c0d48d9; tests/test-git-internals-ro-index.sh G36).
      # Named, not skipped in silence: a skipped gitlink is a checkout this launch
      # does not protect (review of the batch 1 hotfix; GIT-3).
      # Five named per index, then a count: the index is the agent's, and one with
      # 100,000 such entries printed 100,000 WARNINGs (review of batch 9, finding 5).
      case "/$path/" in */../*|*/./*|*//*)
        if (( ++gskip <= 5 )); then
          printf 'WARNING: the index of %s records a submodule at %s, which steps out of it; not followed.\n' "$(_q "$g")" "$(_q "$path")" >&2
        fi
        continue ;;
      esac
      for top in "${tops[@]}"; do
        co="$top/$path"; f="$co/.git"
        [[ "$co" == "$5"/* ]] || continue
        if [[ -e "$co" || -L "$co" ]]; then
          if [[ "${gres[$co]:-}" != "$co" ]]; then
            # A checkout you cannot search, made so by the agent, is protected
            # whole, and so is the first such directory on the way to one that
            # cannot be reached at all (below): gone silent, the agent could
            # point its .git elsewhere in the next session (GIT-60; G153).
            if [[ -d "$co" && ! -L "$co" && ! -x "$co" ]] && _gdi_blocked "$co" "$5"; then continue; fi
            if (( ++gskip <= 5 )); then
              printf 'WARNING: submodule %s of %s is not where its index says (a link on the way, a case or\n' "$(_q "$co")" "$(_q "$g")" >&2
              printf '         Unicode difference, or a directory you cannot search); its checkout is not protected.\n' >&2
            fi
            continue
          fi
        else
          _gdi_blocked "$co" "$5" || true
          continue
        fi
        if [[ -L "$f" ]]; then
          [[ -n "${had[$f]:-}" ]] || { _gdi_links+=("$f"); had[$f]=1; }
        elif [[ -f "$f" ]]; then
          [[ -n "${had[$f]:-}" ]] || { _gdi_files+=("$f"); had[$f]=1; }
        elif [[ -d "$f" && -z "${had[$f]:-}" ]]; then
          # An embedded .git directory, whatever it holds, as the scan takes one
          # (GIT-61; G154).
          _gdi_dirs+=("$f"); had[$f]=1
        fi
      done
    done
    if (( gskip > 5 )); then
      printf 'WARNING: … and %d more submodules of %s were not followed, for the same reasons.\n' "$((gskip - 5))" "$(_q "$g")" >&2
    fi
  done
  # What an earlier launch protected in this mount that nothing above led to,
  # taken from the record (_git_rec_add) once, after everything else is
  # followed, so that only what is no longer reached costs a look. The scan
  # reaches a git directory under a pruned vendor/, or past its depth, only
  # through an index, and a session that dropped the entry from that index left
  # it unprotected at the next launch, in silence (bugs review GIT-105; G320).
  #   A git directory, or a .git file a launch bound, while it is still the one
  # recorded and reached by no link: by its inode and birth time, not its
  # device, which is another number after a reboot on some hosts (a WSL disk,
  # LVM, btrfs, APFS). A directory made again at the path was never protected,
  # and is found, like any other, by what leads to it. What is taken is
  # followed like anything the scan found, its own index read too.
  #   One that is not there may only be hidden: the agent owns the directories
  # on the way, and one it made unsearchable is bound whole, as for a checkout
  # an index names (_gdi_blocked; GIT-60). And a checkout a launch could not
  # reach for such a directory (a `want:` line, which _gdi_blocked records) has
  # its .git taken once it can be reached, whatever that is: no launch saw it,
  # so there is no identity to hold it to (review of the GIT-105 fix, A1; G324).
  #   The agent cannot make a recorded path stale at will, a protected one being
  # pinned, but the record only grows: past five times SANDBOX_GIT_MAX paths
  # that had to be looked at one by one the launch is refused, naming the
  # record, rather than left to slow down for ever (the same review, A4).
  if [[ -z "$_rq_done" ]]; then
    _rq_done=1
    _git_reported_load
    for (( _rq = 0; _rq < ${#_git_rec_p[@]}; _rq++ )); do
      _rqp="${_git_rec_p[_rq]}"; _rqk="${_git_rec_k[_rq]}"
      [[ "$_rqp" == "$5"/* ]] || continue
      if [[ ! -e "$_rqp" && ! -L "$_rqp" ]] || [[ "$_rqk" == want && -d "$_rqp" && ! -L "$_rqp" && ! -x "$_rqp" ]]; then
        if [[ -z "${_rqid[$_rqp]+x}" ]]; then
          _rqid[$_rqp]="?"
          # Not one behind a directory already bound whole: a thousand recorded
          # checkouts behind one unsearchable directory each cost the walk, and
          # what it starts, again (re-review of the GIT-105 fix, C3).
          for g in ${_gdi_unr[@]+"${_gdi_unr[@]}"}; do
            if [[ "$_rqp" == "$g" || "$_rqp" == "$g"/* ]]; then continue 2; fi
          done
          _gb_norec=1; _gdi_blocked "$_rqp" "$5" || true; _gb_norec=""
        fi
        continue
      fi
      _rqt="$_rqp"
      if [[ "$_rqk" == want ]]; then
        [[ -d "$_rqp" && ! -L "$_rqp" ]] || continue
        _rqt="$_rqp/.git"
        [[ -e "$_rqt" || -L "$_rqt" ]] || continue
      elif [[ "$_rqk" == file ]]; then [[ -f "$_rqp" && ! -L "$_rqp" ]] || continue
      else [[ -d "$_rqp" && ! -L "$_rqp" ]] || continue; fi
      [[ -z "${had[$_rqt]:-}" ]] || continue
      if [[ -z "${_rqid[$_rqt]+x}" ]]; then
        if (( ${#_rqunr[@]} == 0 )); then
          _rqunr[/]=1; for g in ${_gdi_unr[@]+"${_gdi_unr[@]}"}; do _rqunr[$g]=1; done
        fi
        if (( ${#_rqnm[@]} < 5 )); then _rqnm+=("$_rqt"); fi
        if (( ++_rqn > 5 * ${gitmax:-200} )); then
          printf 'ERROR: %s names more than %d paths in %s\n' "$(_term "$_git_reported_file")" "$(( 5 * ${gitmax:-200} ))" "$(_term "$5")" >&2
          printf '       that are still there, but that no index and no .git file leads to any more, and each\n' >&2
          printf '       has to be looked at; refusing the launch. Among them:\n' >&2
          for g in "${_rqnm[@]}"; do printf '         %s\n' "$(_q "$g")" >&2; done
          printf '       Remove those that are not yours, or raise SANDBOX_GIT_MAX if they are. (Removing\n' >&2
          printf '       that file ends this too, and with it what the file is for: a git directory a session\n' >&2
          printf '       drops from an index is then found only by what still leads to it.)\n' >&2
          exit 1
        fi
        if [[ "$_rqk" == want ]]; then _rqid[$_rqt]="want"
        else _rqid[$_rqt]="$(_git_ident "$_rqt")"; _rqid[$_rqt]="${_rqid[$_rqt]#* }"; fi
      fi
      # Compared as the record compares it, the birth time in any locale's form (GIT-108).
      [[ "$_rqk" == want ]] || _git_id_same "${_rqid[$_rqt]}" "${_git_rec_i[_rq]#* }" || continue
      [[ -z "${_rqunr[$_rqt]:-}" ]] || continue
      # As the kernel reaches it, no link on the way: its directory's own path.
      if ! { _cd_bash _rqd "${_rqt%/*}" && [[ "$_rqd/${_rqt##*/}" == "$_rqt" ]]; }; then _rqid[$_rqt]="?"; continue; fi
      had[$_rqt]=1
      if [[ -L "$_rqt" ]]; then _gdi_links+=("$_rqt")
      elif [[ -f "$_rqt" ]]; then _gdi_files+=("$_rqt")
      elif [[ ! -r "$_rqt" || ! -x "$_rqt" ]]; then _gdi_unr+=("$_rqt"); _rqunr[$_rqt]=1
      else _gdi_dirs+=("$_rqt"); fi
    done
    if (( n < ${#_gdi_dirs[@]} || nf < ${#_gdi_files[@]} )); then continue; fi
  fi
  # Every waiting git directory that has gained a worktree is read; repeated
  # until none does.
  gchanged=""
  for g in ${gpend[@]+"${!gpend[@]}"}; do
    for (( q = 0; q < ${#gtop_g[@]}; q++ )); do
      if [[ "${gtop_g[q]}" == "$g" ]]; then unset 'gpend[$g]'; _gdi_ionly+=("$g"); gchanged=1; break; fi
    done
  done
  [[ -n "$gchanged" ]] || break
  done
  if (( _gdi_warned > 5 )); then
    printf 'WARNING: … and %d more .git files or commondirs in %s name what this launch cannot protect.\n' "$((_gdi_warned - 5))" "$(_term "$5")" >&2
  fi
  # Named only if its index records a submodule: a removed or deinit'd submodule,
  # or a linked worktree checked out outside every mount, is ordinary (review of
  # 4e91bf3). ls-files lists the same whatever worktree, so $g serves as one.
  for g in ${gpend[@]+"${!gpend[@]}"}; do
    [[ -z "$gover" ]] || break
    [[ -f "$g/index" ]] || continue
    gone=""
    # A linked worktree checked out where the agent cannot write is not its to steer.
    if [[ -f "$g/gitdir" ]]; then
      tgt=""; _git_ptr_read "$g/gitdir" tgt gitdir || true
      # Only a real one: the agent can rewrite gitdir, and a path that leads
      # nowhere (GIT-6), or to any existing file (automated security review of
      # 3fd28c7), silenced the worktree's submodules. Quiet only for a regular
      # .git file outside every writable mount whose own gitdir: names this git
      # directory back (G80).
      # Physically where it says: a .. or a link on the way made a .git inside a
      # writable mount pass as outside them (automated security review of efbfcc3).
      # bash's spelling for "no link on the way", the one on disk for "outside
      # every mount": in another case on a filesystem that ignores case it is the
      # same .git file (third review of the GIT-38 fix).
      # A relative one from this git directory, resolved physically first, as
      # git resolves it: judged where it leads, so the no-link check below holds
      # for it by construction (bugs review GIT-53; G143).
      if [[ -n "$tgt" && "$tgt" != /* && "$tgt" == */* ]]; then
        if _cd_bash back "$g" "${tgt%/*}"; then tgt="$back/${tgt##*/}"; else tgt=""; fi
      fi
      # A checkout that is gone, every directory on the way to the name that is
      # not there searchable (_path_gone), so not hidden: deleted and never
      # pruned, or a gitdir the agent rewrote to hide the real checkout (GIT-6;
      # G80). Nothing here tells them apart, so it is still said, with the prune
      # that stops it for one you deleted (GIT-54; G156).
      if [[ "$tgt" == /* ]] && _like "$tgt" '*/.git' && _path_gone "${tgt%/*}"; then gone="${tgt%/*}"; fi
      if [[ "$tgt" == /* && -f "$tgt" && ! -L "$tgt" ]] && _like "$tgt" '*/.git' \
         && _cd_bash back "${tgt%/*}" && [[ "$back/${tgt##*/}" == "$tgt" ]] \
         && _canon_lex back "$tgt" && ! _in_writable "$back"; then
        back=""; _git_ptr_read "$tgt" back || true
        back="${back#gitdir: }"
        if [[ "$back" != /* ]]; then back="${tgt%/*}/$back"; fi
        if [[ "$(cd "$back" 2>/dev/null && pwd -P)" == "$g" ]]; then continue; fi
      fi
    fi
    links=()
    _git_index_read links "$g" "$g" || continue
    for rec in ${links[@]+"${links[@]}"}; do
      [[ "${rec%% *}" == 160000 ]] || continue
      # Said by launcher_ro_overlay once every mount is scanned, unless another
      # mount's scan read this index against a worktree (GIT-54).
      _gdi_nowt+=("$g")
      if [[ -n "$gone" ]]; then _gdi_nowt_gone[$g]="$gone"; fi
      break
    done
  done
  return 0
}

# _git_usable: succeeds when git runs on this host. `command -v` is not enough:
# macOS keeps /usr/bin/git on PATH whether or not the Command Line Tools are
# installed, and without them it only offers to install them and exits 1, so
# every key read through it came back unset (review of the GIT-24 fix, M2).
# Asked once, at the start of run_container (and of launcher_ro_overlay, for a
# caller that runs it alone) in the launcher's own shell, and kept, so a shim
# that opens an installer is not run once per read.
_git_usable() {
  local g p
  local -a t=()
  if [[ -z "$_git_ok" ]]; then
    _git_ok=0
    if ! g="$(command -v git 2>/dev/null)"; then
      :
    elif [[ "$g" -ef /usr/bin/git && "$(uname -s 2>/dev/null)" == Darwin ]] \
         && ! { p="$(xcode-select -p 2>/dev/null)" && [[ -n "$p" && -x "$p/usr/bin/git" ]]; }; then
      # Without a developer directory holding a git (the Command Line Tools,
      # or Xcode), running the shim opens the tools' installer. -p alone can
      # name one since removed (third review of the GIT-24 fix), and fails
      # outright on a Mac that never had them, where an empty answer made the
      # test the shim's own /usr/bin/git (review of the GIT-28 fix, L2). -ef,
      # not ==: through PATH it can be /usr//bin/git, or a link to it.
      :
    else
      # A known answer, not only an exit status: a git older than 2.18 has no
      # --type=bool, which every read here uses, and would read every key as
      # unset (re-review of the GIT-24 fix).
      read -r -a t <<< "$(_timeout_prefix 10) "
      if [[ "$(cd / && GIT_DIR=/dev/null "${t[@]}" git config --file /dev/null --type=bool --default true \
              --get ai-launcher.probe 2>/dev/null)" == true ]]; then
        _git_ok=1
      fi
    fi
  fi
  (( _git_ok ))
}

# _git_config_bool <config-file> <key>: succeeds when git reads the key as true
# (--type=bool). Where git does not run it fails: there is nothing to read a
# config with. An awk parser stood in for git once and misread its syntax both
# ways ("true" and 1k as off, \t0 as on), and no single guess is safe for every
# caller (bugs review GIT-24; G98). A caller for which "off" is not the cautious
# answer asks _git_usable itself; the include walk need not, since with no git
# there are no includes to walk.
_git_config_bool() {
  local v
  _git_usable || return 1
  v="$(_git_file_config "$1" --type=bool --get "$2" 2>/dev/null)" || return 1
  [[ "$v" == true ]]
}

# _git_cant_make <git-dir> <name>: <name> is something the launch makes in a
# git directory so there is something to bind read-only (config, hooks/, the ./
# commondir, config.worktree), and it could not be made. Refused where the agent
# could write the git directory: one of yours, which the agent, running as you,
# could have made read-only in an earlier session, to make it writable again in
# the next and write one your host's git reads (bugs review GIT-48), and one
# the agent's own uid, group or an ACL lets it write (_agent_could_write, which
# reads launcher_ro_overlay's uid and gid). Any other only warns: the agent
# cannot write it either. One that appeared meanwhile is left to the checks
# that judge what is there.
declare -A _gcm_seen=()
_git_cant_make() {
  ( _hold "$1" ) || _changed_since "$1"
  [[ ! -e "$1/$2" && ! -L "$1/$2" ]] || return 0
  _gcm_seen["$1/$2"]=1
  if _agent_could_write "$1" "$uid" "$gid"; then
    printf 'ERROR: cannot make %s, which the launch holds read-only so the agent\n' "$(_term "$1/$2")" >&2
    printf '       cannot write one your host'\''s git reads; refusing the launch.\n' >&2
    # Advice that can be followed, as _unlistable_hint gives it.
    if [[ -O "$1" ]]; then
      printf '       Make it writable for you (chmod u+w %s), or, on a read-only filesystem,\n' "$(_q "$1")" >&2
      printf '       mount the repository :ro.\n' >&2
    elif [[ -n "$(cd / && find "$1" -maxdepth 0 -user "$uid" -print 2>/dev/null)" ]]; then
      printf '       It belongs to the sandbox identity (SANDBOX_UID=%s): sudo chmod u+w %s,\n' "$uid" "$(_q "$1")" >&2
      printf '       or chown it back.\n' >&2
    else
      printf '       The agent can write into it (its group, the other bits or an ACL), and you\n' >&2
      printf '       cannot: take that away, or leave the repository out of the writable mounts.\n' >&2
    fi
    exit 1
  fi
  printf 'WARNING: %s has no %s and one could not be made; the agent could make it.\n' "$(_term "$1")" "$(_term "$2")" >&2
}

# _git_push_hooks <git-dir> <at> <ro-var> <pre-var> [<config> <value>]...: git
# runs the push hooks (pre-receive, update, post-receive, …) in the git
# directory, a non-bare repository's and a linked worktree's too (measured, git
# 2.56), and a relative core.hooksPath is relative to where hooks run, so the
# agent could write the hooks a push into the repository runs on the host (bugs
# review GIT-45). Each <value> is a core.hooksPath that <config> sets: the
# config git reads for this directory, and the config.worktree it reads with
# it. For a relative one that stays inside the git directory (no `..`), its
# first directory there is set in <ro-var>, to be bound read-only, and is made,
# as you, where there is none: nothing below it can then be made or changed
# (husky's .husky/_ gets .git/.husky). One whose first component is a name git
# itself keeps there — a directory that must stay writable (objects/, refs/,
# logs/, …) or one of its files (config, HEAD, index, a worktree's locked, …),
# which must never become a directory — is left to the judging, and so is one
# docker cannot be handed (_mount_representable), whose bind would cost the
# repository all of its own (review of the fix). <pre-var> gets the
# directories the values name that were there already, whose hooks are named
# once. A file or a link on the way refuses the launch. One that climbs out of
# the git directory, one an include sets, and the git directory itself (`.`)
# are judged from it with the rest.
_git_push_hooks() {
  local g="$1" at="$2" f v r c cur rest i dir low
  local -n _gph_ro=$3 _gph_pre=$4
  local -a rs=() cs=()
  _gph_ro=(); _gph_pre=()
  shift 4
  while (( $# >= 2 )); do
    f="$1"; v="$2"; shift 2
    # Both readings of :(optional), as the judging takes them.
    rs=("$v"); if [[ "$v" == ':(optional)'* ]]; then rs+=("${v#:(optional)}"); fi
    for r in "${rs[@]}"; do
      case "$r" in ''|/*|'~'*|'%(prefix)/'*) continue ;; esac
      (( ${#r} <= 4096 )) || continue
      cs=(); rest="$r"
      while [[ -n "$rest" ]]; do
        c="${rest%%/*}"
        if [[ "$rest" == */* ]]; then rest="${rest#*/}"; else rest=""; fi
        case "$c" in ''|.) ;; ..) cs=(..); break ;; *) cs+=("$c") ;; esac
      done
      if (( ! ${#cs[@]} )) || [[ "${cs[0]}" == .. ]]; then continue; fi
      cur="$g/${cs[0]}"
      # hooks/ by what it is, not its name: HOOKS is another directory where
      # names are compared case-sensitively. Never through a link: .git/.husky
      # made a link to hooks/ turned the bind off, to be swapped for a directory
      # of hooks in that session (final review of the fix).
      if [[ ! -L "$cur" && -d "$cur" && ! -L "$g/hooks" && "$cur" -ef "$g/hooks" ]]; then continue; fi
      _lc low "${cs[0]}"
      case "$low" in
        objects|refs|logs|info|worktrees|modules|lfs|rr-cache|svn|rebase-merge|rebase-apply|sequencer|\
        head|orig_head|fetch_head|merge_head|cherry_pick_head|revert_head|rebase_head|auto_merge|bisect_*|\
        *_editmsg|*_msg|merge_mode|merge_rr|config|config.worktree|commondir|gitdir|index|sharedindex.*|\
        packed-refs|shallow|description|locked|*.lock|reftable|gc.log|gc.pid|fsmonitor--daemon*|\
        notes_merge_*|merge_autostash|edit_description|branches|remotes) continue ;;
      esac
      _mount_representable "$cur" "$cur" || continue
      # What is there already, as far as it goes: a link or a non-directory refuses.
      dir="$g"
      for (( i = 0; i < ${#cs[@]}; i++ )); do
        dir="$dir/${cs[i]}"
        if [[ -L "$dir" ]] || { [[ -e "$dir" ]] && [[ ! -d "$dir" ]]; }; then
          printf 'ERROR: %s is %s, where the core.hooksPath of %s (%s)\n' "$(_term "$dir")" "$([[ -L "$dir" ]] && printf 'a symlink' || printf 'not a directory')" "$(_term "$at")" "$(_term "$v")" >&2
          printf '       has your host'\''s git look for the hooks a push into the repository runs,\n' >&2
          printf '       so it cannot be held read-only; refusing the launch. If you did not make it,\n' >&2
          printf '       remove it on the host (rm %s); if you did not set that value, remove that:\n' "$(_q "$dir")" >&2
          printf '         GIT_DIR=/dev/null git config --file %s --unset core.hooksPath\n' "$(_q "$f")" >&2
          exit 1
        fi
        [[ -d "$dir" ]] || break
      done
      dir="$g"; for c in "${cs[@]}"; do dir="$dir/$c"; done
      if [[ -d "$dir" ]]; then _gph_pre+=("$dir"); fi
      if [[ ! -e "$cur" ]] && ! ( _hold "$g" && mkdir "./${cs[0]}" ) 2>/dev/null; then
        # Refused where the git directory is yours, which the agent, running as
        # you, could have made read-only in an earlier session to fill this in
        # the next (review of the fix); another user's it cannot change either.
        # One of yours on a read-only filesystem is refused too, the message
        # saying how to mount it instead.
        ( _hold "$g" ) || _changed_since "$g"
        if [[ -O "$g" ]]; then
          printf 'ERROR: cannot make %s, where the core.hooksPath of %s (%s) has your\n' "$(_term "$cur")" "$(_term "$at")" "$(_term "$v")" >&2
          printf '       host'\''s git look for the hooks a push into the repository runs, to hold it\n' >&2
          printf '       read-only; refusing the launch. Make %s writable for you (chmod u+w),\n' "$(_q "$g")" >&2
          printf '       or, on a read-only filesystem, mount the repository :ro;\n' >&2
          printf '       or, if you did not set that value, remove it: GIT_DIR=/dev/null git config --file %s --unset core.hooksPath\n' "$(_q "$f")" >&2
          exit 1
        fi
        printf 'WARNING: cannot make %s, where the core.hooksPath of %s has git look for\n' "$(_term "$cur")" "$(_term "$at")" >&2
        printf '         push hooks; it is judged as the agent could make it.\n' >&2
        continue
      fi
      for c in ${_gph_ro[@]+"${_gph_ro[@]}"}; do [[ "$c" != "$cur" ]] || continue 2; done
      _gph_ro+=("$cur")
    done
  done
  # Each once.
  local -a pre=(${_gph_pre[@]+"${_gph_pre[@]}"})
  _gph_pre=()
  for cur in ${pre[@]+"${pre[@]}"}; do
    for c in ${_gph_pre[@]+"${_gph_pre[@]}"}; do [[ "$cur" != "$c" ]] || continue 2; done
    _gph_pre+=("$cur")
  done
}
# _git_config_get <out-var> <config-file> <key>: a key's value from one git
# config file, read by git, into <out-var> as git has it: up to the NUL git ends
# it with, a trailing newline included ($(...) dropped one, and a core.worktree
# naming `wt<newline>` was read as a decoy `wt`; review of the GIT-31 fix).
# Fails when it is unset, and always where git does not run: then core.hooksPath
# unset lists the hooks in hooks/, and a core.worktree is not followed, which the
# launch's WARNING names when it protects a git directory (GIT-24).
_git_config_get() {
  local -n _gcg_out=$1
  _gcg_out=""
  _git_usable || return 1
  # LC_ALL=C: _git_exec_keys says why.
  LC_ALL=C IFS= read -r -d '' _gcg_out < <(_git_file_config "$2" --null --get "$3" 2>/dev/null) || { _gcg_out=""; return 1; }
}

# _git_kv <entry> <key-var> <value-var>: a `<key>\n<value>` entry git config
# printed (--null), split at its first newline — one with none is a key with no
# value — looking at no more than its first 257 characters: git prints a key
# of any length (an includeIf condition, an alias name), and splitting by
# pattern (${e%%$'\n'*}, ${e#*$'\n'}) was quadratic in it, three planted keys
# of 64 KB taking a launch from 2 s to 19 s (final review of the GIT-42 fix;
# bugs review GIT-49). Fails for a key over 256 characters, which no key the
# launcher acts on needs; the caller says what it then skipped. No regex and
# no locale switch: a bounded regex, compiled on every call, cost 2 ms a call,
# and 5000 planted keys took a launch from 2 s to 15 s (review of the fix).
_git_kv() {
  local -n _kv_k=$2 _kv_v=$3
  local _kv_h="${1:0:257}"
  _kv_k=""; _kv_v=""
  if [[ "$_kv_h" == *$'\n'* ]]; then
    _kv_k="${_kv_h%%$'\n'*}"; _kv_v="${1:${#_kv_k}+1}"
  else
    (( ${#1} <= 256 )) || return 1
    _kv_k="$1"
  fi
  [[ -n "$_kv_k" ]]
}

# The keys whose value is a program git runs, or a command line a shell runs
# (section and name in lower case, as git prints them). With core.hooksPath,
# the includes and protocol.allow, they are the keys _git_exec_keys names.
# git-lfs's too, which it reads from the repository's config and runs when a
# smudge has to fetch an object (a checkout, a pull, a stash), on a host whose
# global config holds the lfs filter: its custom transfer program, with the
# keys that choose it and hand it arguments, and its extensions (feature-gaps
# review GAP-16). And three of git's own that were missing: a remote's helper
# (remote.<name>.vcs, run as git-remote-<vcs>), gc.recentObjectsHook, and
# uploadpack.packObjectsHook (review of the fix, B4).
_git_prog_keys='core\.(fsmonitor|sshcommand|editor|pager|askpass|gitproxy|alternaterefscommand)|sequence\.editor|pager\..+|diff\.external|diff\..+\.(command|textconv)|merge\..+\.driver|filter\..+\.(clean|smudge|process)|credential\.(.+\.)?helper|gpg\.(.+\.)?program|remote\..+\.(uploadpack|receivepack)|(difftool|mergetool|man|browser)\..+\.(cmd|path)|web\.browser|alias\..+|submodule\..+\.update|trailer\..+\.(command|cmd)|gpg\.ssh\.defaultkeycommand|sendemail\.(.+\.)?(tocmd|cccmd|headercmd|sendmailcmd|smtpserver)|imap\.tunnel|instaweb\.httpd|guitool\..+\.cmd|interactive\.difffilter|tar\..+\.command|hook\..+\.command|remote\..+\.vcs|gc\.recentobjectshook|uploadpack\.packobjectshook|lfs\.customtransfer\..+\.(path|args)|lfs\.(.+\.)?standalonetransferagent|lfs\.extension\..+\.(clean|smudge)|(diff|merge)\.(gui)?tool|mergetool\..+\.layout|instaweb\.modulepath|svn\.authorsprog'

# _git_key_shown <key>: a config key as it may be printed: a credential.<url>
# key's user and password (`https://user:token@host`) blanked, since a NOTE
# printed on every launch would show them (review of the GIT-42 fix).
_git_key_shown() {   # <key> [variable]: printed, or set in <variable>
  local k="$1"
  if [[ "$k" == credential.*://*@* ]]; then k="${k/:\/\/*@/://***@}"; fi
  if [[ -n "${2:-}" ]]; then printf -v "$2" '%s' "$k"; else printf '%s' "$k"; fi
}

# _git_prog_wopt <wrapper> <option>: what an option of a wrapper the reading
# steps over is, in _gpx: `skip` (it takes no argument), `arg` (the next word is
# its argument), `end` (--), or `u:<why>` for one that is not followed. Each
# wrapper's own options, by name: read from one list for all of them, an option
# the list lacked that takes an argument (ionice -c 3, stdbuf -o L, xargs -L 1)
# had its argument taken for the program, found on PATH, and the program after
# it went unread; one that takes none, read as taking one, hid the program too.
# An option that changes the directory or the root the program is found from
# (env -C, sudo -D), and any option not listed here, is not followed (bugs
# review GIT-106).
_git_prog_wopt() {
  local _wo_cd='u:a wrapper that changes the directory the program is found from'
  _gpx='u:an option of a wrapper that is not followed'
  if [[ "$2" == -- ]]; then _gpx=end; return 0; fi
  case "$1" in
    exec)
      case "$2" in -c|-l|-cl|-lc) _gpx=skip ;; -a) _gpx=arg ;; esac ;;
    command)
      case "$2" in -p) _gpx=skip ;; esac ;;
    nohup) ;;
    setsid)
      case "$2" in -c|-f|-w|--ctty|--fork|--wait) _gpx=skip ;; esac ;;
    unbuffer)
      case "$2" in -p) _gpx=skip ;; esac ;;
    env)
      case "$2" in
        -S*|--split-string|--split-string=*) _gpx='u:env -S' ;;
        -C*|--chdir|--chdir=*) _gpx="$_wo_cd" ;;
        -|-i|-0|-v|--ignore-environment|--null|--debug|--unset=*) _gpx=skip ;;
        -u|--unset) _gpx=arg ;;
      esac ;;
    nice)
      case "$2" in
        -n|--adjustment) _gpx=arg ;;
        --adjustment=*) _gpx=skip ;;
        *) if [[ "$2" =~ ^-n?-?[0-9]+$ ]]; then _gpx=skip; fi ;;
      esac ;;
    timeout)
      case "$2" in
        -s|-k|--signal|--kill-after) _gpx=arg ;;
        --signal=*|--kill-after=*|--foreground|--preserve-status|-v|--verbose|-p) _gpx=skip ;;
      esac ;;
    sudo)
      case "$2" in
        -D*|-R*|--chdir|--chdir=*|--chroot|--chroot=*) _gpx="$_wo_cd" ;;
        -u|-g|-h|-p|-r|-t|-T|-U|-C|--user|--group|--host|--prompt|--role|--type|--command-timeout|--other-user|--close-from) _gpx=arg ;;
        -E|-H|-n|-k|-S|-b|-A|-B|-N|-P|--preserve-env|--preserve-env=*|--set-home|--non-interactive|--reset-timestamp|--stdin|--background|--askpass|--bell|--no-update|--preserve-groups|--user=*|--group=*|--host=*|--prompt=*|--role=*|--type=*|--command-timeout=*|--other-user=*|--close-from=*) _gpx=skip ;;
      esac ;;
    doas)
      case "$2" in -u) _gpx=arg ;; -n) _gpx=skip ;; esac ;;
    stdbuf)
      case "$2" in
        -i|-o|-e|--input|--output|--error) _gpx=arg ;;
        -i?*|-o?*|-e?*|--input=*|--output=*|--error=*) _gpx=skip ;;
      esac ;;
    ionice)
      case "$2" in
        -c|-n|--class|--classdata) _gpx=arg ;;
        -t|--ignore|--class=*|--classdata=*) _gpx=skip ;;
        *) if [[ "$2" =~ ^-[cn][0-9]+$ ]]; then _gpx=skip; fi ;;
      esac ;;
    chrt)
      case "$2" in
        -T|-P|-D|--sched-runtime|--sched-period|--sched-deadline) _gpx=arg ;;
        --batch|--fifo|--idle|--other|--rr|--deadline|--reset-on-fork|--verbose|--all-tasks|--max|--sched-runtime=*|--sched-period=*|--sched-deadline=*) _gpx=skip ;;
        *) if [[ "$2" =~ ^-[bfiordRvam]+$ ]]; then _gpx=skip; fi ;;
      esac ;;
    taskset)
      case "$2" in -a|-c|-ac|-ca|--all-tasks|--cpu-list) _gpx=skip ;; esac ;;
    xargs)
      case "$2" in
        -a|-d|-E|-L|-n|-P|-s|--max-args|--max-procs|--max-lines|--max-chars|--delimiter|--arg-file|--eof|--process-slot-var) _gpx=arg ;;
        --null|--no-run-if-empty|--verbose|--exit|--open-tty|--max-args=*|--max-procs=*|--max-lines=*|--max-chars=*|--delimiter=*|--arg-file=*|--eof=*|--process-slot-var=*) _gpx=skip ;;
        *) if [[ "$2" =~ ^-[0rtxo]+$ || "$2" =~ ^-[nPLs][0-9]+$ ]]; then _gpx=skip; fi ;;
      esac ;;
    watch)
      case "$2" in
        -n|--interval|-q|--equexit) _gpx=arg ;;
        --differences|--differences=*|--no-title|--beep|--errexit|--chgexit|--color|--exec|--precise|--no-wrap|--no-rerun|--interval=*) _gpx=skip ;;
        *) if [[ "$2" =~ ^-[dtbegcxpwr]+$ || "$2" =~ ^-n[0-9.]+$ ]]; then _gpx=skip; fi ;;
      esac ;;
  esac
  return 0
}

# _git_prog_iopt <interpreter> <option>: what an interpreter's own option is, in
# _gpx: `skip`, `arg` (the next word is its argument), `end` (--), `inline`
# (code on the command line), `script` (the next word is the script: php -f),
# `dir` (the next word is a directory or file it loads code from: perl -I,
# bash --rcfile), `mod` (the next word is a module it loads: node -r), `rlib`
# (ruby -r), `pymod` (python -m), `warg` and `xarg` (python -W and -X) and
# `darg` (php -d), whose next word is checked; with a value attached to the
# option, that value in _gpx_v and the kind followed by `=` (`dir=`, `mod=`,
# …); or `u:<why>` for one that is not followed. An option's argument was
# skipped whatever it loaded (node -r ./evil.js, perl -I ./lib, ruby -r ./evil,
# php -d auto_prepend_file=…), and an option nobody listed was passed over, so
# a file the agent can write ran unnamed (bugs review GIT-106). Only options
# known to load nothing are passed over now; any other is not followed.
_git_prog_iopt() {
  local _io_o="$2"
  _gpx='u:an option of the interpreter that is not followed'; _gpx_v=""
  if [[ "$_io_o" == -- ]]; then _gpx=end; return 0; fi
  case "$1" in
    sh)
      case "$_io_o" in
        -) _gpx=end ;;
        -o|+o|-O|+O) _gpx=arg ;;
        --posix|--norc|--noprofile|--noediting|--restricted|--verbose) _gpx=skip ;;
        --rcfile|--init-file) _gpx=dir ;;
        --*) ;;
        *)
          if [[ "$_io_o" =~ ^[-+][aefhkmnptuvxBCEHPT]+$ ]]; then _gpx=skip
          elif [[ "$_io_o" == [-+]*c* ]]; then _gpx=inline; fi ;;
      esac ;;
    python)
      case "$_io_o" in
        -W) _gpx=warg ;;
        -W?*) _gpx=warg=; _gpx_v="${_io_o:2}" ;;
        -X) _gpx=xarg ;;
        -X?*) _gpx=xarg=; _gpx_v="${_io_o:2}" ;;
        --*) ;;
        *)
          if [[ "$_io_o" =~ ^-[BbdEIOPqRsSuvx]+$ ]]; then _gpx=skip
          elif [[ "$_io_o" =~ ^-[BbdEIOPqRsSuvx]*m$ ]]; then _gpx=pymod
          elif [[ "$_io_o" =~ ^-[BbdEIOPqRsSuvx]*m(.+)$ ]]; then _gpx=pymod=; _gpx_v="${BASH_REMATCH[1]}"
          elif [[ "$_io_o" =~ ^-[A-Za-z]*c ]]; then _gpx=inline; fi ;;
      esac ;;
    perl)
      case "$_io_o" in
        -I) _gpx=dir ;;
        -I?*) _gpx=dir=; _gpx_v="${_io_o:2}" ;;
        -M|-m) _gpx='u:a module loaded by name' ;;
        -M?*|-m?*)
          # Only pragmas that load nothing from the directory git runs it in: any
          # other module is perl source inserted in a `use`, and lib, blib and
          # their like add directories there to what later ones load from.
          if [[ "$_io_o" =~ ^-[Mm]-?(strict|warnings|utf8|feature|integer|bytes|open|v?5[0-9._]*)(=[A-Za-z0-9_:,]*)?$ ]]; then _gpx=skip
          else _gpx='u:a module loaded by name'; fi ;;
        --*) ;;
        *)
          # -i takes the rest of its word for a backup suffix (-ie is no -e).
          if [[ "$_io_o" =~ ^-[wWXtTacnplsuU]*i[A-Za-z0-9._~]*$ ]]; then _gpx=skip
          elif [[ "$_io_o" =~ ^-[A-Za-z0-9]*[eE] ]]; then _gpx=inline
          elif [[ "$_io_o" =~ ^-[wWXtTacnplsuU]+$ || "$_io_o" =~ ^-0[0-9a-fA-FxX]*$ || "$_io_o" =~ ^-l[0-7]*$ \
                  || "$_io_o" =~ ^-C[0-9A-Za-z]*$ || "$_io_o" =~ ^-F[A-Za-z0-9:,=]+$ ]]; then _gpx=skip; fi ;;
      esac ;;
    ruby)
      case "$_io_o" in
        -I) _gpx=dir ;;
        -I?*) _gpx=dir=; _gpx_v="${_io_o:2}" ;;
        -r) _gpx=rlib ;;
        -r?*) _gpx=rlib=; _gpx_v="${_io_o:2}" ;;
        # Not -F: ruby reads a pattern only attached to it, and the word after
        # a bare -F is the script (review of the GIT-106 fix, B2).
        -E|--encoding|--external-encoding|--internal-encoding) _gpx=arg ;;
        # Not --jit and its like: one of its options hands flags to a C compiler.
        --disable=gems|--disable-gems|--disable=did_you_mean|--verbose|--encoding=*|--external-encoding=*|--internal-encoding=*) _gpx=skip ;;
        --*) ;;
        *)
          if [[ "$_io_o" =~ ^-E[A-Za-z0-9:_-]+$ || "$_io_o" =~ ^-[wvalnpsdyU]+$ || "$_io_o" =~ ^-W([0-2]|:[a-z-]+)?$ \
                || "$_io_o" =~ ^-K[A-Za-z]?$ || "$_io_o" =~ ^-0[0-7]*$ || "$_io_o" =~ ^-[wvalnps]*i[A-Za-z0-9._~]*$ \
                || "$_io_o" =~ ^-T[0-9]?$ || "$_io_o" =~ ^-F[A-Za-z0-9:,=]*$ ]]; then _gpx=skip
          elif [[ "$_io_o" =~ ^-[A-Za-z0-9]*e ]]; then _gpx=inline; fi ;;
      esac ;;
    node)
      case "$_io_o" in
        -r|--require|--import|--loader|--experimental-loader) _gpx=mod ;;
        --require=*|--import=*|--loader=*|--experimental-loader=*) _gpx=mod=; _gpx_v="${_io_o#*=}" ;;
        --eval|--eval=*|--print|--print=*) _gpx=inline ;;
        -c|--check|--no-warnings|--no-deprecation|--trace-warnings|--trace-deprecation|--enable-source-maps|--harmony|--experimental-vm-modules|--no-experimental-fetch|--experimental-fetch) _gpx=skip ;;
        --*)
          if [[ "$_io_o" =~ ^--(max-old-space-size|stack-size)=[0-9]+$ ]]; then _gpx=skip; fi ;;
        *) if [[ "$_io_o" =~ ^-[A-Za-z]*[ep] ]]; then _gpx=inline; fi ;;
      esac ;;
    php)
      case "$_io_o" in
        -f) _gpx=script ;;
        -n|-q|-C|-H) _gpx=skip ;;
        -d) _gpx=darg ;;
        -d?*) _gpx=darg=; _gpx_v="${_io_o:2}" ;;
        -r|-B|-R|-F|-E) _gpx=inline ;;
      esac ;;
    lua)
      case "$_io_o" in
        -e*) _gpx=inline ;;
        -l*) _gpx='u:a module loaded by name' ;;
        -E|-W|-v) _gpx=skip ;;
      esac ;;
    pwsh)
      _lc _io_o "$_io_o"
      case "$_io_o" in
        -file|-f) _gpx=script ;;
        -noprofile|-nop|-noninteractive|-noni|-nologo|-nol|-mta|-sta) _gpx=skip ;;
        -executionpolicy|-ex|-ep|-inputformat|-outputformat|-windowstyle|-w) _gpx=arg ;;
        -c|-command|-e|-ec|-encodedcommand|-commandwithargs|-cwa) _gpx=inline ;;
      esac ;;
  esac
  return 0
}

# _git_layout_plain <value>: a mergetool layout of the characters a layout is
# written with (windows, tabs and groups: LOCAL,BASE/MERGED, +, @, ()), nothing
# git's vimdiff tool could hand to eval as code (GIT-113).
_git_layout_plain() {
  local LC_ALL=C
  [[ "$1" =~ ^[A-Za-z0-9@,/+()\ $'\t']*$ ]]
}

# _git_prog <key> <value> <out-array>: what a key that runs a program has git
# run, as entries `p:<path>` to judge where it lies and `u:<why>` for a command
# that cannot be followed, which says why and never what the value holds (a
# credential helper's can hold a token; review of the fix); fails when there
# is neither (GIT-42). A key whose value is a whole path, run with no shell
# (*.path, gpg.program), gives that path. Any other is read as the shell reads
# a command line, up to its eighth word: past a `!` (an alias, a credential
# helper), and past the wrappers exec, command, nohup, env, nice, timeout and
# their like, each with its own options (_git_prog_wopt), itself judged where
# named by a path; an interpreter (sh, python3, node, …) gives the script it
# runs, any word, as a path from where git runs it, past the options of its
# own that load nothing, with what the others load (_git_prog_iopt: perl -I's
# directory, node -r's file, python's `-m mod` as mod.py, which it runs from
# the checkout first), and itself where named by a path; any other program
# counts where named by a path, one found on PATH (git-lfs, ssh) does not, and
# its arguments are not read. Not followed, and said so: a word holding a
# shell expansion, quoting or an operator (`$HOME/x`,
# `"$(git rev-parse --git-dir)"/x`, a function), inline code (sh -c, perl -e,
# node -pe, …), env -S, a value over 4096 bytes, and (bugs review GIT-106) what
# the shell itself runs or reads (`. ./x`, eval, time, trap, if, …), an
# assignment before the program, which can change what is found and loaded
# (PATH=, BASH_ENV=, NODE_OPTIONS=; the program after it is still read), an
# option of a wrapper or an interpreter that is not known to be inert, a
# module loaded by name, a wrapper that changes directory, and an interpreter
# given no script, which runs what git hands it. A key git runs with no shell
# is read as git reads it (core.askpass, core.gitproxy,
# gpg.ssh.defaultKeyCommand, a credential helper it prefixes). Not: a boolean
# core.fsmonitor, an alias or submodule update that is not a shell command
# (such an alias is named once, by _git_exec_keys, and what the git command it
# stands for may run is not judged here; nor is one in a file the config
# includes, where only the include is named).
# Bytes, in the C locale, and every step linear in the value, which the agent
# writes: a strip by pattern took 17 s for one with 64000 leading spaces
# (review of the fix).
_git_prog() {
  local -n _gp_o=$3
  local LC_ALL=C _gp_v="$2" _gp_w _gp_b _gp_s="" _gp_wr="" _gp_a="" _gp_d="" _gp_n=0
  local _gp_rq='^"([^"]*)"' _gp_rs="^'([^']*)'" _gp_rm='[$`(){};|&<>\"'"'"'*?[]' _gp_ro=$'[;&|`\n]|\\$\\(|[<>]\\(|(^|[ \t])=\\('
  local _gp_ex="" _gp_t="" _gp_seen="" _gp_end="" _gp_asg="" _gp_k _gpx="" _gpx_v="" _gp_lit="" _gp_p _gp_ns=""
  # The shell splits words on space and tab, and ends a command at a newline:
  # split on any [[:space:]], `!git<VT>./evil` was read as git, found on PATH,
  # where the shell runs ./git<VT>./evil, and a newline before the program
  # passed for a space (automated security reviews of the pushed fix).
  local _gp_ws=$' \t' _gp_rw=$'^[ \t]*' _gp_rn=$'^[^ \t]*'
  local _gp_x='a shell expansion, quoting or an operator'
  _gp_o=()
  if (( ${#_gp_v} > 4096 )); then _gp_o=("u:a value of ${#_gp_v} bytes"); return 0; fi
  case "$1" in
    core.fsmonitor) [[ ! "${_gp_v,,}" =~ ^(true|false|yes|no|on|off|-?[0-9]+)?$ ]] || return 1 ;;
    alias.*|submodule.*.update) [[ "$_gp_v" == '!'* ]] || return 1 ;;
    # git-lfs's keys that only choose its transfer program or hand it its
    # arguments: named at a first protection, and no program themselves.
    lfs.customtransfer.*.args|lfs.standalonetransferagent|lfs.*.standalonetransferagent) return 1 ;;
    # The tool git-mergetool--lib sources as $MERGE_TOOLS_DIR/<name>, git's own
    # mergetools directory (git --exec-path), never the checkout: no tool git
    # ships has a / in its name, and one with a / is a path from there that ..
    # leads anywhere, sourced before any prompt (bugs review GIT-111).
    diff.tool|merge.tool|diff.guitool|merge.guitool)
      [[ "$_gp_v" == */* ]] || return 1
      _gp_o=("u:a tool name holding a /, which git sources as a file from its own mergetools directory"); return 0 ;;
    # git's vimdiff tool copies a layout it does not know into the command it
    # hands to eval, inside double quotes: `$(…)` or a backquote there runs at
    # git mergetool (bugs review GIT-113).
    mergetool.*.layout)
      ! _git_layout_plain "$_gp_v" || return 1
      _gp_o=("u:a layout holding what git's vimdiff tool hands to eval"); return 0 ;;
    # git-svn runs the value from where it runs when that is an executable file,
    # and through the shell otherwise (backquotes): only an absolute path of
    # characters the shell takes as they are is the same program both ways;
    # `/usr/bin/true;./evil.sh` ran ./evil.sh (review of the GIT-111 fix).
    svn.authorsprog)
      if [[ "$_gp_v" =~ ^/[A-Za-z0-9._/+@%=,:-]+$ ]]; then _gp_o=("p:$_gp_v")
      else _gp_o=("u:a program git-svn runs from where it runs, or through the shell"); fi
      return 0 ;;
    # git-instaweb writes it into the Apache config it makes, unquoted, and
    # Apache takes a relative one from a server root inside the git directory.
    instaweb.modulepath)
      if [[ "$_gp_v" == /* && "$_gp_v" != *$'\n'* ]]; then _gp_o=("p:$_gp_v")
      else _gp_o=("u:a module directory git-instaweb takes relative to its server root, or one holding a newline"); fi
      return 0 ;;
    # A remote's helper is the program git-remote-<vcs>: found on PATH, or,
    # with a / in the name, a path from where git runs (review of the fix, B4).
    remote.*.vcs)
      [[ "$_gp_v" =~ / ]] || return 1
      _gp_o=("p:git-remote-$_gp_v"); return 0 ;;
    # Keys git runs with no shell, each read as git reads it: quotes and a
    # leading ~ are part of the name, so `~/x` is the file x in a directory
    # named ~ under the checkout, and "/usr/bin/x" in quotes a path under a
    # directory named ". Read as a command line, both were judged somewhere
    # git never looks (last review of the GIT-106 fix, D1; git 2.53, measured).
    #   core.askpass: the whole value is the program. core.gitproxy: the value
    # up to ` for `.
    core.askpass|core.gitproxy)
      case "$1" in
        core.gitproxy) _gp_w="${_gp_v%% for *}" ;;
        *) _gp_w="$_gp_v" ;;
      esac
      [[ "$_gp_w" =~ / ]] || return 1
      if [[ "$_gp_w" == '~'* ]]; then _gp_w="./$_gp_w"; fi
      _gp_o=("p:$_gp_w"); return 0 ;;
    # A credential helper that neither starts with ! nor is an absolute path is
    # run as `git credential-<value>`, through the shell: its first word, with
    # a / in it, is the file git-credential-<word> from where git runs, whatever
    # the word starts with, and what follows the word is the shell's to read.
    credential.helper|credential.*.helper)
      [[ "$_gp_v" =~ $_gp_rw ]]; _gp_w="${_gp_v:${#BASH_REMATCH[0]}}"
      if [[ -n "$_gp_w" && "$_gp_w" != '!'* && "$_gp_w" != /* ]]; then
        [[ "$_gp_w" =~ $_gp_rn ]]; _gp_p="${BASH_REMATCH[0]}"
        if [[ "$_gp_p" == *$'\n'* ]]; then _gp_o=("u:another command after it"); return 0; fi
        if [[ "$_gp_p" =~ [[:cntrl:]] ]]; then _gp_o=("u:a control character"); return 0; fi
        if [[ "$_gp_p" =~ $_gp_rm ]]; then _gp_o=("u:$_gp_x"); return 0; fi
        if [[ "$_gp_p" =~ / ]]; then _gp_o=("p:git-credential-$_gp_p"); fi
        if [[ "${_gp_w:${#_gp_p}}" =~ $_gp_ro ]]; then _gp_o+=("u:another command after it"); fi
        (( ${#_gp_o[@]} )); return
      fi ;;
    mergetool.*.path|difftool.*.path|man.*.path|browser.*.path|gpg.program|gpg.*.program|lfs.customtransfer.*.path)
      [[ "$_gp_v" =~ / ]] || return 1
      _gp_o=("p:$_gp_v")
      # Run with no shell, so a leading ~ is a home directory only where the
      # program that reads the key makes it one, and not every one does: judged
      # both in your home and as the directory named ~ under the checkout.
      if [[ "$_gp_v" == '~'* ]]; then _gp_o+=("p:./$_gp_v"); fi
      return 0 ;;
  esac
  # gpg.ssh.defaultKeyCommand git splits into words itself and runs with no
  # shell: quotes and backslashes as a shell takes them, words split at blanks,
  # nothing expanded (`"./k dir/cmd" a` ran ./k dir/cmd, `sh ./x.sh` ran the
  # script, a vertical tab split nothing; measured, git 2.53). So it is read
  # here as a command line is, wrappers and interpreters and all, with what
  # only a shell does left out: a leading ! is part of the name, and a ~ is
  # never a home directory. Read as its first word only, `sh ./evil.sh` gave
  # no entry (last check of the GIT-106 fix, E1).
  if [[ "$1" == gpg.ssh.defaultkeycommand ]]; then _gp_ns=1; fi
  [[ "$_gp_v" =~ $_gp_rw ]]; _gp_v="${_gp_v:${#BASH_REMATCH[0]}}"
  if [[ -z "$_gp_ns" && "$_gp_v" == '!'* ]]; then _gp_v="${_gp_v:1}"; fi
  while :; do
    [[ "$_gp_v" =~ $_gp_rw ]]; _gp_v="${_gp_v:${#BASH_REMATCH[0]}}"
    [[ -n "$_gp_v" ]] || break
    if (( _gp_n++ >= 8 )); then _gp_ex=1; break; fi
    case "$_gp_v" in
      \"*|\'*)
        if [[ "$_gp_v" == \"* ]]; then [[ "$_gp_v" =~ $_gp_rq ]]; else [[ "$_gp_v" =~ $_gp_rs ]]; fi \
          || { _gp_o+=("u:$_gp_x"); return 0; }
        _gp_w="${BASH_REMATCH[1]}"; _gp_v="${_gp_v:${#BASH_REMATCH[0]}}"
        # A quoted word with more of it after the quote: not followed.
        if [[ -n "$_gp_v" && "${_gp_v:0:1}" != [$_gp_ws] ]]; then _gp_o+=("u:$_gp_x"); return 0; fi
        _gp_lit=1 ;;
      *) [[ "$_gp_v" =~ $_gp_rn ]]; _gp_w="${BASH_REMATCH[0]}"; _gp_v="${_gp_v:${#_gp_w}}"; _gp_lit="" ;;
    esac
    if [[ -n "$_gp_ns" ]]; then _gp_lit=1; fi
    if [[ "$_gp_w" == *$'\n'* ]]; then _gp_o+=("u:another command after it"); return 0; fi
    if [[ "$_gp_w" =~ [[:cntrl:]] ]]; then _gp_o+=("u:a control character"); return 0; fi
    if [[ "$_gp_w" =~ $_gp_rm ]]; then _gp_o+=("u:$_gp_x"); return 0; fi
    # The argument an option takes: skipped, or what the option loads.
    if [[ -n "$_gp_a" ]]; then
      _gp_k="$_gp_a"; _gp_a=""
    elif [[ -n "$_gp_s" && -z "$_gp_end" && ( "$_gp_w" == -* || ( "$_gp_s" == sh && "$_gp_w" == +* ) ) ]]; then
      # An interpreter's own option.
      _git_prog_iopt "$_gp_s" "$_gp_w"
      case "$_gpx" in
        skip) continue ;;
        end) _gp_end=1; continue ;;
        inline) _gp_o+=("u:inline code"); return 0 ;;
        u:*) _gp_o+=("$_gpx"); return 0 ;;
        *=) _gp_k="${_gpx%=}"; _gp_w="$_gpx_v"; _gp_lit=1 ;;
        *) _gp_a="$_gpx"; continue ;;
      esac
    elif [[ -n "$_gp_s" ]]; then
      _gp_k=script
    elif [[ -n "$_gp_wr" && -z "$_gp_end" && "$_gp_w" == -* ]]; then
      # A wrapper's own option.
      _git_prog_wopt "$_gp_wr" "$_gp_w"
      case "$_gpx" in
        skip) continue ;;
        end) _gp_end=1; continue ;;
        arg) _gp_a=arg; continue ;;
        *) _gp_o+=("$_gpx"); return 0 ;;
      esac
    else
      _gp_k=""
    fi
    # A leading ~ is your home directory only where the shell makes it one: at
    # the start of a word outside quotes. In quotes, and in a value attached to
    # an option (-I~/lib, --require=~/x), the shell hands the ~ on as it is,
    # and the file is one in a directory named ~ under the checkout, which the
    # agent can make: judged there (./~/x), where the entry p:~/x was judged in
    # your home and nothing was said (reviews of the GIT-106 fix, B3 and C1).
    _gp_p="$_gp_w"
    if [[ -n "$_gp_lit" && "$_gp_p" == '~'* ]]; then _gp_p="./$_gp_p"; fi
    case "$_gp_k" in
      arg) continue ;;
      script) _gp_o+=("p:$_gp_p"); _gp_t=1; break ;;
      pymod)
        # python takes the module's name as it is: ~.x is the file ~/x.py in the
        # checkout, whatever the shell would have made of a ~ at a word's start.
        _gp_p="${_gp_w//.//}.py"
        if [[ "$_gp_p" == '~'* ]]; then _gp_p="./$_gp_p"; fi
        _gp_o+=("p:$_gp_p"); _gp_t=1; break ;;
      dir)
        _gp_o+=("p:$_gp_p")
        # ruby may expand a ~ itself, and bash does for --rcfile: judged in your
        # home as well.
        if [[ ( "$_gp_s" == ruby || "$_gp_s" == sh ) && "$_gp_p" != "$_gp_w" ]]; then _gp_o+=("p:$_gp_w"); fi
        continue ;;
      mod|rlib)
        # By a path it is that file; by name it is found where the interpreter
        # looks, the checkout's node_modules among them, or it is one of the
        # few of ruby's own that load nothing else.
        # shellcheck disable=SC2088  # '~/'* matches a LITERAL leading ~/ in the config value
        case "$_gp_w" in
          /*|./*|../*) _gp_o+=("p:$_gp_w"); continue ;;
          '~/'*)
            # The shell made it your home directory, or ruby does (its require
            # expands a ~); to node it is a module named ~, looked for under
            # the checkout's node_modules, which falls to the name below.
            if [[ -z "$_gp_lit" ]]; then _gp_o+=("p:$_gp_w"); continue; fi
            if [[ "$_gp_k" == rlib ]]; then _gp_o+=("p:$_gp_w" "p:./$_gp_w"); continue; fi ;;
        esac
        if [[ "$_gp_k" == rlib && "$_gp_w" =~ ^(set|json|yaml|time|date|pp|fileutils|optparse|securerandom|digest|uri|ostruct|English|shellwords|tempfile|open3|erb|csv|stringio|pathname|logger|benchmark|base64|zlib|socket|timeout|etc)$ ]]; then continue; fi
        _gp_o+=("u:a module loaded by name"); return 0 ;;
      warg)
        [[ "$_gp_w" =~ ^[a-z]+$ ]] || { _gp_o+=("u:an option of the interpreter that is not followed"); return 0; }
        continue ;;
      xarg)
        [[ "$_gp_w" =~ ^(utf8|dev|faulthandler|importtime|tracemalloc)(=[0-9a-z]*)?$ ]] \
          || { _gp_o+=("u:an option of the interpreter that is not followed"); return 0; }
        continue ;;
      darg)
        [[ "$_gp_w" =~ ^(memory_limit|max_execution_time|display_errors|error_reporting|short_open_tag)=[A-Za-z0-9_-]*$ ]] \
          || { _gp_o+=("u:an option of the interpreter that is not followed"); return 0; }
        continue ;;
    esac
    # What timeout and taskset take before the program, a duration and a mask
    # or a list of CPUs, whatever it looks like (timeout takes `inf`). chrt's
    # priority only where it is a plain number: a chrt that needs none for the
    # policy takes the word for the program, so one with a / in it is read as
    # the program, and any other is not followed, since chrt takes more for a
    # number than digits (`chrt -b " 0" ./x` ran ./x, with the quoted word read
    # here as a program found on PATH; review of the GIT-106 fix, B1).
    if [[ -n "$_gp_d" ]]; then
      _gp_k="$_gp_d"; _gp_d=""
      if [[ "$_gp_k" != chrt || "$_gp_w" =~ ^[0-9]+$ ]]; then continue; fi
      if [[ ! "$_gp_w" =~ / ]]; then _gp_o+=("u:a priority of chrt that cannot be told from the program"); return 0; fi
    fi
    # An assignment before the program: what it sets can change the program
    # found (PATH=) and what a shell or an interpreter loads first (BASH_ENV=,
    # NODE_OPTIONS=, PERL5LIB=, GIT_*), so the command is named as not followed;
    # the program after it is read all the same.
    if [[ "$_gp_w" =~ ^[A-Za-z_][A-Za-z0-9_]*[+]?= ]]; then _gp_asg=1; continue; fi
    # The command word. Named by a path it is judged, a wrapper or an
    # interpreter too: ./env and bin/python3 are files like any other.
    _gp_wr=""; _gp_end=""
    if [[ "$_gp_w" =~ / ]]; then _gp_o+=("p:$_gp_p"); fi
    _gp_b=""; if (( ${#_gp_w} <= 256 )); then _gp_b="${_gp_w##*/}"; fi
    case "$_gp_b" in
      exec|env|command|nohup|nice|timeout|sudo|doas|setsid|stdbuf|ionice|chrt|taskset|xargs|watch|unbuffer)
        _gp_wr="$_gp_b"; _gp_seen=wrapper
        case "$_gp_b" in timeout|taskset|chrt) _gp_d="$_gp_b" ;; esac
        continue ;;
      sh|bash|dash|zsh|ksh|ksh93|mksh|ash) _gp_s='sh' ;;
      python|python[0-9]*|pypy|pypy[0-9]*) _gp_s=python ;;
      perl|perl5*) _gp_s=perl ;;
      ruby|ruby[0-9]*) _gp_s=ruby ;;
      node|nodejs|node[0-9]*) _gp_s=node ;;
      php|php[0-9]*) _gp_s=php ;;
      lua|lua[0-9]*|luajit|luajit[-0-9]*) _gp_s=lua ;;
      pwsh|powershell) _gp_s=pwsh ;;
      tclsh|tclsh[0-9]*) _gp_s=other ;;
    esac
    if [[ -n "$_gp_s" ]]; then _gp_seen=interpreter; continue; fi
    if [[ "$_gp_w" =~ / ]]; then _gp_t=1; break; fi
    # A word with no /: what the shell itself runs or reads its arguments as
    # code is not followed; any other is a program found on PATH, which is not
    # judged, and whose arguments are not read.
    case "$_gp_w" in
      .|source|eval|builtin|trap|'time'|coproc|'if'|'then'|'elif'|'else'|'fi'|'while'|'until'|'do'|'done'|'for'|'case'|'esac'|'select'|'function'|'in'|'!'|noglob|nocorrect|enable|compgen|mapfile|readarray|bind|fc|autoload|zmodload|emulate|sched|zcompile|repeat|foreach|always|-*|+*)
        _gp_o+=("u:a shell builtin or keyword that runs or reads its arguments"); return 0 ;;
    esac
    _gp_t=1
    break
  done
  if [[ -n "$_gp_asg" ]]; then _gp_o+=("u:an assignment before the program"); fi
  # Fail closed (automated security review of the fix): the words ran out
  # before the program did, or what follows it runs another command
  # (`git status; ./x`, `git log | ./x`), which is not followed.
  if [[ -n "$_gp_ex" && -z "$_gp_t" ]]; then _gp_o+=("u:more than eight words before the program"); return 0; fi
  # A wrapper and no program, or an interpreter and no script: it runs what
  # git hands it (a textconv or a filter set to `sh` runs the file), or what it
  # reads.
  if [[ -z "$_gp_t" && "$_gp_seen" == wrapper ]]; then _gp_o+=("u:a wrapper whose program was not found"); return 0; fi
  if [[ -z "$_gp_t" && "$_gp_seen" == interpreter ]]; then _gp_o+=("u:an interpreter given no script"); return 0; fi
  if [[ "$_gp_v" =~ $_gp_ro ]]; then _gp_o+=("u:another command after it"); fi
  (( ${#_gp_o[@]} ))
}

# _git_exec_keys <config-file>...: the keys these git config files set that make
# git run a program, or read another file of keys (an include), NUL-separated,
# each once, values never printed. Read with git, which runs nothing from a
# file it only lists; with no git on this host, none. A boolean core.fsmonitor
# is git's own daemon, and a submodule's update runs a program only when it
# starts with '!'. An alias that does not is a git command with arguments, and
# some git commands run a program an argument names (`rebase --exec ./x`); a
# repository's alias is used over one of the same name in your own config, so
# `git st` there ran ./x (measured, git 2.53). Each is named too, as what it is,
# after the keys that run a program for certain, so that ten of them cannot
# push one of those out of the ten a NOTE shows. With -p before the files, only
# those aliases (_git_alias_once); an argument, since a variable could come
# from the environment and silence the list (review of the GAP-30 fix). A file
# that does not exist sets nothing. One that is there and cannot be read, or
# that git cannot parse, is named as not checked, first, and the caller records
# nothing as named (_git_keys_unread): read as setting nothing, a config the
# agent made unreadable in the session that wrote it was recorded, and what it
# held was named by no launch once you made it readable again (the same
# review; git exits 1 for a file it may not open, as for no match, and 128 for
# one it cannot parse: measured, git 2.53). git lists
# only the keys that count (--get-regexp, as _git_walk_keys does, in the C
# locale, GIT-91), at most 1200
# of them a file, and a file cut there is named first: read whole, in this
# loop, under the read bound, 300,000 aliases refused every launch as slow
# (bugs review GIT-89), and counted among every entry, 1200 harmless ones hid a
# key after them (review of the plan). core.worktree runs nothing, but set in
# config.worktree it is the checkout a relative core.hooksPath is judged from
# once git reads that file; named there in words of its own, never from config,
# where a repository used with --git-dir sets it (GIT-73, GIT-88).
_git_exec_keys() {
  local f rec k v n ks plain="" rc
  if [[ "${1:-}" == -p ]]; then plain=1; shift; fi
  local re="^(core\\.hookspath|core\\.worktree|include\\.path|includeif\\..+\\.path|protocol\\.(ext\\.)?allow|${_git_prog_keys})\$"
  local -A had=() hadp=()
  local -a out=() cut=() pa=()
  _git_usable || return 0
  for f in "$@"; do
    if [[ ! -f "$f" ]]; then continue; fi
    if [[ ! -r "$f" ]]; then cut+=("(${f##*/}, which git could not read: not checked)"); continue; fi
    n=0; rc=""
    # In the C locale, as every read here up to a NUL that the agent can write before: bash
    # older than 5.3 takes the byte behind an unfinished UTF-8 letter for its rest, the NUL
    # too, and gave two keys as one, the second named by nothing.
    while LC_ALL=C IFS= read -r -d '' rec; do
      # git's status, which the reader writes after git's keys: no key starts with `=`.
      if [[ "$rec" == =* ]]; then rc="${rec#=}"; continue; fi
      if (( ++n > 1200 )); then cut+=("(${f##*/}: more than 1200 keys that can run a program, the rest not read)"); break; fi
      # A key over 256 bytes is named by its size, once (GIT-49).
      if ! _git_kv "$rec" k v; then
        if [[ -z "${had[long]:-}" ]]; then had[long]=1; out+=("(a key of more than 256 characters)"); fi
        continue
      fi
      # git's own filter, in the C locale; bash's =~ in a UTF-8 one matched no
      # key whose subsection is not valid UTF-8 (bugs review GIT-91).
      if [[ -n "${had[$k]:-}" ]]; then continue; fi
      case "$k" in
        core.fsmonitor) if [[ "${v,,}" =~ ^(true|false|yes|no|on|off|-?[0-9]+)?$ ]]; then continue; fi ;;
        alias.*)
          if [[ "$v" != '!'* ]]; then
            if [[ -z "${hadp[$k]:-}" ]]; then hadp[$k]=1; pa+=("$k"); fi
            continue
          fi ;;
        submodule.*.update) if [[ "$v" != '!'* ]]; then continue; fi ;;
        # A path runs a program; a host name does not (review of the batch 10 branch).
        sendemail.smtpserver|sendemail.*.smtpserver) if [[ "$v" != /* ]]; then continue; fi ;;
        # A tool name is a program git ships (no /), a layout one git's vimdiff
        # tool reads as a layout (bugs review GIT-111, GIT-113): only the others
        # make git run what the agent wrote.
        diff.tool|merge.tool|diff.guitool|merge.guitool) if [[ "$v" != */* ]]; then continue; fi ;;
        mergetool.*.layout) if _git_layout_plain "$v"; then continue; fi ;;
        core.worktree)
          [[ "${f##*/}" == config.worktree ]] || continue
          had[$k]=1; out+=("core.worktree (the checkout a relative hook path is taken from)"); continue ;;
      esac
      had[$k]=1
      _git_key_shown "$k" ks; out+=("$ks")
    done < <(rc=0; LC_ALL=C _git_file_config "$f" --null --get-regexp "$re" 2>/dev/null || rc=$?; printf '=%d\0' "$rc" 2>/dev/null || true)
    # 1 is no key that counts. The status comes down the pipe, never from a
    # wait on the process substitution, which bash 5.1 to 5.3 report as failed
    # now and then under load (version.sh: `_ver_run()`; GIT-50, TST-29). A
    # reader that wrote none ended before it could, and its file counts as
    # unread; not where the loop stopped reading at the cut, which is what
    # ended it.
    if (( n <= 1200 )) && [[ "$rc" != 0 && "$rc" != 1 ]]; then cut+=("(${f##*/}, which git could not read: not checked)"); fi
  done
  if [[ -n "$plain" ]]; then out=(); fi
  for k in ${cut[@]+"${cut[@]}"} ${out[@]+"${out[@]}"}; do printf '%s\0' "$k"; done
  # One set both ways (the last wins for git) is named above, as a program.
  for k in ${pa[@]+"${pa[@]}"}; do
    if [[ -n "${had[$k]:-}" ]]; then continue; fi
    _git_key_shown "$k" ks; printf '%s (a git command, which may itself run a program)\0' "$ks"
  done
}
# _git_keys_unread <item>...: whether _git_exec_keys named a file among these
# as one git could not read. No key starts with a parenthesis, so no key the
# agent writes passes for it.
_git_keys_unread() {
  local e
  for e; do
    if [[ "$e" == '('*', which git could not read: not checked)' ]]; then return 0; fi
  done
  return 1
}

# _git_unread_say <names, each between spaces> <what to do> <its second line>:
# the lines a NOTE ends with where git could not read a config it names. Which
# git reads for the directory: its own, or its common directory's.
_git_unread_say() {
  local n="${1# }"
  n="${n% }"; n="${n//  /, }"
  printf '      git could not read %s, which it reads for that git directory, so nothing it\n' "$n" >&2
  printf '      sets is checked. If it is damaged, do not repair it: make a fresh clone, on the host\n' >&2
  printf '      (docs/container-copies.md in your ai-containers folder says how, under "A damaged .git").\n' >&2
  printf '      If it is only closed to you, make it readable, and %s\n' "$2" >&2
  printf '      %s\n' "$3" >&2
}
# _git_alias_once <git dir> <where the agent sees it> <identity> <frozen> <reported> <wt-named> [<config file>...]:
# name, once, the aliases a git directory's config sets that are no shell
# command, where an earlier engine reported the directory and named none of
# them: a launch names them with the keys that run programs (_git_exec_keys)
# only since they were found to reach one (`alias.st = rebase --exec ./x`), and
# a config reported before that is frozen as it was. The caller chooses the
# files: the directory's own config where git reads it (not a linked
# worktree's), and its config.worktree where a launch has named that file's
# keys (`wt:`) or an overlay holds it; one not yet named is named whole, aliases
# too, where the launch decides that, and with <wt-named> and no file it has
# just done so, which is the naming. With <reported> this launch's report has
# just named them (`named`), or could not read a config (`unread`), and nothing
# is read here. Recorded (`al:`, by _git_alias_flush) once they were named or
# none was set, and only where <frozen> says the launch holds the config
# read-only, in every mount that exposes the directory: one it cannot bind (a
# link, a directory with nothing to bind, or, in one mount and not another, a
# name docker cannot be handed) the agent can still write, so its aliases are
# named by every launch. Of those, the first twenty of a launch: each is a read
# the agent could otherwise have a launch make up to SANDBOX_GIT_MAX times, and
# every one past them is named as not read (reviews of the GAP-30 fix). A
# directory is dealt with once a launch, however many mounts expose it. Where
# git does not run nothing is read and nothing recorded.
_git_alias_once() {
  local g="$1" at="$2" id="$3" fz="$4" rep="$5" awt="$6" rk="" e f un=""
  local -a ek=() cmd=()
  shift 6
  # Before any return: another mount's call may be the one that names them.
  if [[ -z "$fz" ]]; then _git_alias_open[$g]=1; fi
  if [[ -z "$rep" && $# -eq 0 ]]; then
    if [[ -z "$awt" ]]; then return 0; fi
    rep=named
  fi
  _git_usable || return 0
  [[ -z "${_git_alias_now[$g]:-}" ]] || return 0
  _git_alias_now[$g]=1
  if [[ -z "$id" ]]; then id="$(_git_ident "$g")"; fi
  ! _git_reported "$g" al "$id" || return 0
  if [[ -n "$rep" ]]; then
    if [[ "$rep" == unread ]]; then un=" ? "; fi
  else
    if [[ -z "$fz" ]] && (( ++_git_alias_open_n > 20 )); then _git_alias_skipped+=("$at"); return 0; fi
    mapfile -d '' -t ek < <(_git_exec_keys -p "$@")
    for e in ${ek[@]+"${ek[@]}"}; do
      if _git_keys_unread "$e"; then e="${e#\(}"; un+=" ${e%%,*} "; fi
    done
    if (( ${#ek[@]} )); then
      for e in "${ek[@]:0:10}"; do rk+="${rk:+, }$e"; done
      if (( ${#ek[@]} > 10 )); then rk+=", and $(( ${#ek[@]} - 10 )) more"; fi
      if [[ -n "$fz" ]]; then
        printf 'NOTE: %s was reported by an earlier launch, which named no alias but a shell\n' "$(_term "$at")" >&2
        printf '      command. Its config sets: %s.\n' "$(_term "$rk")" >&2
      else
        printf 'NOTE: %s has a config this launch cannot hold read-only, so its aliases are\n' "$(_term "$at")" >&2
        printf '      named at every launch. It sets: %s.\n' "$(_term "$rk")" >&2
      fi
      printf '      Some git commands run a program an argument names (rebase --exec), and git uses a\n' >&2
      printf '      repository'\''s alias over one of the same name in your own config.\n' >&2
      # Not for a file git cannot read: the command fails on it.
      for f; do
        if [[ -f "$f" && "$un" != *" ${f##*/} "* ]]; then cmd+=("$f"); fi
      done
      if (( ${#cmd[@]} )); then
        printf '      If you did not set them yourself, review them on the host:\n' >&2
        for f in "${cmd[@]}"; do printf '        cat -v %s\n' "$(_q "$f")" >&2; done
      fi
      # Only aliases are named here, so the whole file is the host's to read.
      if [[ -n "$un" ]]; then
        _git_unread_say "$un" 'read all of it' 'before you run git there: of what it sets, a later launch names only the aliases.'
      fi
    fi
  fi
  if [[ -n "$fz" && -z "$un" ]]; then _git_alias_rec[$g]="$id"; fi
}
# _git_alias_flush: once every mount that exposes each git directory has been
# seen, record (`al:`) those whose aliases this launch named, but for one some
# mount exposes without holding its config read-only (a name docker can be
# handed in one mount and not in another: recorded by the first, an alias
# written through the second was named by no launch; last review of the GAP-30
# fix); and name those past the twenty that were not read, together, where
# each printed as it was met read as the end of another directory's WARNING.
_git_alias_flush() {
  local g
  for g in ${_git_alias_rec[@]+"${!_git_alias_rec[@]}"}; do
    if [[ -n "${_git_alias_open[$g]:-}" ]]; then continue; fi
    _git_report_record "$g" al "${_git_alias_rec[$g]}"
  done
  _git_alias_rec=()
  if (( ${#_git_alias_skipped[@]} )); then
    printf 'NOTE: more than 20 git directories have a config this launch cannot hold read-only\n' >&2
    printf '      (each has a WARNING of its own); the aliases of the rest are not named at this launch:\n' >&2
    for g in "${_git_alias_skipped[@]}"; do printf '        %s\n' "$(_term "$g")" >&2; done
  fi
  _git_alias_skipped=()
}

# _git_legacy_list <git dir> <out-var> [new]: the remotes git still reads from
# files in a git directory, `remotes/<name>` and `branches/<name>`, as a list
# of at most five and then a count; empty where there is none. git takes a
# remote from such a file when the config sets no url for a remote of that
# name (with no origin there a bare `git push` went to the URL in
# remotes/origin, and so it did with an origin that had only a fetch refspec:
# measured, git 2.53), and neither directory is bound: nothing git itself does
# today writes them, and a bind mount for each would add two to every
# repository's five (feature-gaps review GAP-31, the user's choice: named, not
# bound). With <new>, only those the launch did not see (_git_legacy_seen),
# for the check after the session: one it saw and the session wrote again is
# not told apart, which the launch's WARNING says. At most 100 are read at
# launch, and 200 after it: the agent writes the directory, and the launch
# says where it stopped. A directory that cannot be listed is named as one,
# under a key no file's name can be.
_git_legacy_list() {
  local -n _gl_o=$2
  local g="$1" new="${3:-}" d e n=0 cap=100 more=""
  local -a names=()
  _gl_o=""
  if [[ -n "$new" ]]; then
    # Past what the launch could read, a new one cannot be told from an old.
    if [[ -n "${_git_legacy_full[$g]:-}" ]]; then return 1; fi
    cap=200
  fi
  for d in remotes branches; do
    [[ -d "$g/$d" ]] || continue
    if [[ ! -r "$g/$d" || ! -x "$g/$d" ]]; then
      e="$d/, which cannot be listed"
      if [[ -z "$new" ]]; then _git_legacy_seen[$g/$d//]=1; names+=("$e")
      elif [[ -z "${_git_legacy_seen[$g/$d//]:-}" ]]; then names+=("$e"); fi
      continue
    fi
    # What is there but a directory, a link followed: git opens the name.
    # LC_ALL=C: _git_exec_keys says why.
    while LC_ALL=C IFS= read -r -d '' e; do
      if (( ++n > cap )); then more=1; break; fi
      e="$d/${e##*/}"
      if [[ -z "$new" ]]; then _git_legacy_seen[$g/$e]=1; names+=("$e")
      elif [[ -z "${_git_legacy_seen[$g/$e]:-}" ]]; then names+=("$e"); fi
    done < <(find -L "$g/$d/" -mindepth 1 -maxdepth 1 ! -type d -print0 2>/dev/null)
    if [[ -n "$more" ]]; then break; fi
  done
  if [[ -n "$more" && -z "$new" ]]; then _git_legacy_full[$g]=1; fi
  (( ${#names[@]} )) || return 1
  for e in "${names[@]:0:5}"; do _gl_o+="${_gl_o:+, }$e"; done
  if (( ${#names[@]} > 5 )); then _gl_o+=", and ${more:+at least }$(( ${#names[@]} - 5 )) more"; fi
  return 0
}
# _git_legacy_warn <git dir>: note, at every launch, a git directory that holds
# such files, for the one WARNING _git_legacy_flush prints: they stay writable,
# so no record of having said it would hold. Once a launch, however many
# mounts expose the directory. Each is kept for the check after the session,
# one under a read-only overlay too: the overlay holds a link there, not the
# directory the link leads to.
_git_legacy_warn() {
  local g="$1" l=""
  [[ -z "${_git_legacy_done[$g]:-}" ]] || return 0
  _git_legacy_done[$g]=1
  _git_legacy_dirs+=("$g")
  # No fork where neither directory is there, as in any repository git made
  # in the last years.
  [[ -d "$g/remotes" || -d "$g/branches" ]] || return 0
  _git_legacy_list "$g" l || return 0
  # The path as a shell takes it, for the command the WARNING ends with.
  _git_legacy_found+=("$(_q "$g") ($(_term "$l"))")
}
# _git_legacy_flush: the WARNING for them, one for the launch, twenty git
# directories and then a count: one of five lines for each was a thousand
# lines where the agent had planted two hundred (review of the GAP-31 fix).
# Which twenty is the order of the pass, which the agent can fill with its
# own, so the count says how the rest come to be listed.
_git_legacy_flush() {
  local r
  (( ${#_git_legacy_found[@]} )) || return 0
  printf 'WARNING: these git directories hold remotes git reads from files, not from their config:\n' >&2
  for r in "${_git_legacy_found[@]:0:20}"; do printf '           %s\n' "$r" >&2; done
  if (( ${#_git_legacy_found[@]} > 20 )); then
    printf '           … and %d more, which a launch lists once these are dealt with\n' "$(( ${#_git_legacy_found[@]} - 20 ))" >&2
  fi
  printf '         Where the config sets no url for a remote of that name, your host'\''s git fetches from\n' >&2
  printf '         and pushes to the URL such a file holds. A session can write one, and rewrite one\n' >&2
  printf '         already there: when the container exits, only a new name is named. If you did not\n' >&2
  printf '         make them, remove them on the host; to keep one, move it into the config:\n' >&2
  printf '           git --git-dir=<git directory> remote rename <name> <name>\n' >&2
  _git_legacy_found=()
}

# _git_report_once <git dir> <where the agent sees it> <what happened> <al> [hooks-named]:
# name, once, what a git directory already holds that makes the host's git run
# programs — the keys its config sets and the hooks its hooks/ holds
# (_git_runs) — and record that they were named (_git_report_record): at a first
# protection, for one an earlier launch protected without naming them, and for
# one under a read-only overlay, which gets no binds of its own (GIT-80). With a
# fifth argument the hooks were named by an earlier launch, which read no key
# (git did not run, or could not read the config), and are not named again.
_git_report_once() {
  local g="$1" at="$2" rep="$3" al="$4" hk="${5:-}" rk rh f
  local -a ek=() cmd=()
  _git_runs "$g" rk rh
  if [[ -n "$hk" ]]; then rh=""; fi
  if [[ -n "$rk" ]]; then
    printf 'NOTE: %s %s, and its config%s sets\n' "$(_term "$at")" "$rep" "$al" >&2
    printf '      what makes your host'\''s git run programs: %s.\n' "$(_term "$rk")" >&2
    # Not for one git cannot read: the command fails on it.
    for f in "$g/config" "$g/config.worktree"; do
      if [[ -f "$f" && "$_git_runs_unread" != *" ${f##*/} "* ]]; then cmd+=("$f"); fi
    done
    if (( ${#cmd[@]} )); then
      # cat, not git: git would go by these very settings in the repository's own folder, start
      # the pager that they name, and wait for ever where they include a pipe.
      printf '      If you did not set them yourself, review them on the host:\n' >&2
      for f in "${cmd[@]}"; do printf '        cat -v %s\n' "$(_q "$f")" >&2; done
    fi
    if [[ -n "$_git_runs_unread" ]]; then
      _git_unread_say "$_git_runs_unread" 'read it before you' 'run git there; the next launch names what it sets.'
    fi
  fi
  # The same moment freezes hooks/ as it is, and a repository the agent
  # made in a subdirectory arrives with whatever hooks it put there.
  if [[ -n "$rh" ]]; then
    printf 'NOTE: %s %s, and its hooks/%s\n' "$(_term "$at")" "$rep" "$al" >&2
    printf '      holds hooks your host'\''s git runs: %s.\n' "$(_term "$rh")" >&2
    printf '      If you did not put them there, review them on the host:\n' >&2
    printf '        ls -l %s\n' "$(_q "$g/hooks")" >&2
  fi
  # Not as reported where git does not run: no key was read, and the
  # launch with git that its WARNING asks for must still name them
  # (review of the GIT-24 fix, M1).
  # A config.worktree whose keys that read named is recorded too (`wt:`);
  # one that named none is not, so what is written into it later is named
  # by the launch that finds it (final review of the GIT-81 fix).
  # Nor where a config could not be read (_git_runs_unread): the launch that
  # can read it names what it sets (review of the GAP-30 fix). That the aliases
  # were named is recorded once the launch knows whether every mount holds the
  # config read-only (`al:`, _git_alias_once, _git_alias_flush).
  # The directory is recorded all the same, as one whose hooks were named
  # (`hooks:`): the record is what the next scan finds it by (GIT-105), an
  # older engine's scan too, which knows that line. `unread:` beside it says
  # why no key was named, for what the next launch says.
  # One recorded as unread gets `read:` once its keys are named: an engine
  # before this one takes the `hooks:` line for a launch where git did not
  # run, reads the config it cannot parse as setting nothing, and records the
  # directory as named, so `unread:` with no `read:` means the keys are still
  # to be named whatever else the record holds (last review of the GAP-30 fix).
  if _git_usable; then
    if [[ -z "$_git_runs_unread" ]]; then
      _git_report_record "$g"
      if _git_reported "$g" unread; then _git_report_record "$g" read; fi
      ek=(); mapfile -d '' -t ek < <(_git_exec_keys "$g/config.worktree")
      if (( ${#ek[@]} )); then _git_report_record "$g" wt; fi
    else
      _git_report_record "$g" hooks; _git_report_record "$g" unread
    fi
  else _git_report_record "$g" hooks; fi
}

# _git_runs <git dir> <keys-out> <hooks-out>: what in this git directory makes
# the host's git run a program, names only, comma-separated: the keys its config
# sets (_git_exec_keys; config.worktree too, as the first protection reads it),
# ten at most and then a count, and the hooks git would run — a name from
# githooks(5), executable, through a link too — unless core.hooksPath sends git
# elsewhere (a key named above). A commondir naming another directory sends git
# there for config and hooks; one this launch protected was frozen, and
# reported, then, so only config.worktree counts (a linked worktree's, from
# `git worktree add`), else that one's. A commondir or hooks/ that is a link, or
# a commondir that leads nowhere, cannot be checked here and is named as such.
# With a fourth argument the directory is read as a common directory a commondir
# named, its own config, its commondir unread (GIT-69). _git_runs_unread holds
# the names of the configs among them git could not read (_git_keys_unread),
# each between spaces.
_git_runs_unread=""
_git_runs() {
  local -n _gr_k=$2 _gr_h=$3
  local g="$1" c="$1" cd="" e hp="" own=1 n=0
  local -a ek=() cf=()
  _gr_k=""; _gr_h=""; _git_runs_unread=""
  # With a fourth argument it is a common directory as a commondir named it:
  # git reads its config, its own commondir unread (GIT-69).
  if [[ -n "${4:-}" ]]; then :
  # git reads a commondir through a link (automated security review of 7121741).
  elif [[ -L "$g/commondir" ]] || [[ -e "$g/commondir" && ! -f "$g/commondir" ]]; then
    _gr_k="commondir, a link or not a file: what git reads through it is not checked"; return 0
  elif [[ -f "$g/commondir" ]]; then
    _git_ptr_read "$g/commondir" cd || true
    if [[ -n "$cd" && "$cd" != ./ ]]; then
      _cd_phys c "$g" "$cd" || c=""
      if [[ -z "$c" ]]; then _gr_k="commondir, which leads nowhere it can be checked"; return 0; fi
      # Frozen only where the launch bound its config, or an overlay holds it
      # read-only: a linked worktree's directory the launch saw has none bound,
      # and the session can make it the common directory a new one names
      # (bugs review GIT-71; G175).
      if [[ -n "${_git_cfg_frozen[$c]:-}" ]]; then own=""; fi
    fi
  fi
  if [[ -n "$own" ]]; then cf+=("$c/config"); fi
  cf+=("$g/config.worktree")
  mapfile -d '' -t ek < <(_git_exec_keys "${cf[@]}")
  for e in ${ek[@]+"${ek[@]}"}; do
    if _git_keys_unread "$e"; then e="${e#\(}"; _git_runs_unread+=" ${e%%,*} "; fi
  done
  for e in ${ek[@]+"${ek[@]:0:10}"}; do _gr_k+="${_gr_k:+, }$e"; done
  if (( ${#ek[@]} > 10 )); then _gr_k+=", and $(( ${#ek[@]} - 10 )) more"; fi
  [[ -n "$own" ]] || return 0
  # Where git does not run both reads fail, so hooks/ is listed whatever
  # core.hooksPath says. That may name a hook git would not run; the ones in a
  # core.hooksPath directory, which _git_exec_keys would name with git, go
  # unnamed (GIT-24; G98).
  _git_config_get hp "$c/config" core.hooksPath || hp=""
  if [[ -z "$hp" && -f "$g/config.worktree" ]] && _git_config_bool "$c/config" extensions.worktreeConfig; then
    _git_config_get hp "$g/config.worktree" core.hooksPath || hp=""
  fi
  [[ -z "$hp" ]] || return 0
  # git follows a hooks/ that is a link, and runs what it finds there.
  if [[ -L "$c/hooks" ]]; then _gr_h="hooks/, a link: what git runs through it is not checked"; return 0; fi
  if [[ -d "$c/hooks" ]]; then
    for e in "${git_hook_names[@]}"; do
      if _hook_runs "$c/hooks/$e"; then _gr_h+="${_gr_h:+, }$e"; (( ++n )); fi
    done
  fi
  return 0
}

# _git_ident <path>: what is at <path> — its device, inode and birth time (0
# where the filesystem keeps none), and a link's target text: a git directory
# made again at a path, even on a reused inode, or a .git link repointed, is
# another one (automated security review of 7121741; review of 7121741). The
# birth time is to the nanosecond: in whole seconds, overlayfs gave a directory
# removed and made again within the second its inode and its second back, and
# the re-made repository went unreported (G93 at the floor, on Colima). Where
# stat is uutils' it is in whole seconds all the same: 0.10.0 prints no
# fraction for %.9W (measured; GNU's is there as gnustat), so one made again
# within the second it was first made in is the same one there: a stated
# limit (bugs review PLAT-12, the user's choice). In the C locale, on stat
# itself: GNU's writes the birth time with the locale's decimal point (`,` in
# de_DE, `٫` in ps_AF), and a record written in one locale did not match the
# directory read in another (bugs review GIT-108; _git_id_same reads both).
_git_ident() {
  local i="" _gi_to=""
  if (( _launcher_stat_gnu )); then i="$(LC_ALL=C stat -c '%d %i %.9W' -- "$1" 2>/dev/null)" || i=""
  else i="$(LC_ALL=C stat -f '%d %i %.9FB' -- "$1" 2>/dev/null)" || i=""; fi
  [[ -n "$i" ]] || i="?"
  # With a mark behind the text, since a caller's $( ) takes the ends of line off that it ends in.
  if [[ -L "$1" ]]; then _readlink_exact _gi_to "$1" 2>/dev/null || _gi_to=""; i+=" -> $_gi_to."; fi
  printf '%s' "$i"
}

# The repositories whose keys and hooks a launch has named, one `<identity>
# <path>` line each (_git_ident; a path with a newline as %q writes it in the C locale, GIT-90). The
# first protection — the launch that makes the commondir placeholder — names
# them. A repository whose placeholder was there already, made by an earlier
# engine or planted with one the agent made, never had that moment, and is
# named once too (feature-gaps review GAP-12). Recorded only after the NOTE is
# printed, so a launch refused on the way reports it again. Read once per
# launch. Machine-local, like image-projects.conf, and never mounted.
_git_reported_file="${ai_containers_root}/git-reported.conf"
declare -A _git_reported_set=()
# Its lines by identity as _git_id_same compares them (_git_rec_index; GIT-108).
declare -A _git_reported_sec=()
# The files git reads by name in every git directory launcher_ro_overlay finds,
# protected or under a read-only overlay, that _ro_fifo_search checks for a
# second hard link (GIT-31): `file` (config, config.worktree, commondir, a .git
# file) or `hooks` (a hooks/ directory: the names git runs, a link followed).
declare -A _ro_links_check=()
_git_reported_loaded=""
# The record is also what a launch protected, by path, for the scan (GIT-105):
# a git directory the scan reaches only through a repository's index (a
# submodule under a pruned vendor/ or node_modules/, or deeper than the scan
# goes) is gone from the next scan once a session drops its entry from that
# index, which stays writable; unprotected then, in silence, the session wrote
# its config, and the host's git ran it once the entry was put back. So every
# git directory a launch reported, and every .git file it bound (`file:<path>`),
# is taken by the next scan of a mount that holds it, while it is still what
# was recorded (_git_ident): its path, kind and identity, in parallel arrays.
# One you can no longer list is bound whole, as the scan binds one it finds.
# And where a directory on the way to a checkout could not be searched, so that
# it was bound whole and its .git never seen, the checkout is recorded
# (`want:<path>`, by _gdi_blocked) and its .git taken once it can be reached.
_git_rec_p=() _git_rec_i=() _git_rec_k=()
_git_rec_lost=""           # why a line of the record could not be written, for the launch to say
# _git_unq <text> <out-var>: a path as _git_report_record wrote it with a
# newline in it, bash's %q in the C locale ($'…'), read back. No eval: the file
# is data. Every escape ansic quoting writes; any other fails.
_git_unq() {
  local -n _gu_o=$2
  local LC_ALL=C _gu_s="$1" _gu_c _gu_n _gu_i _gu_r=""
  [[ "$_gu_s" == "\$'"*"'" && ${#_gu_s} -ge 3 ]] || return 1
  _gu_s="${_gu_s:2:${#_gu_s}-3}"
  for (( _gu_i = 0; _gu_i < ${#_gu_s}; _gu_i++ )); do
    _gu_c="${_gu_s:_gu_i:1}"
    if [[ "$_gu_c" != \\ ]]; then
      [[ "$_gu_c" != "'" ]] || return 1
      _gu_r+="$_gu_c"; continue
    fi
    _gu_i=$(( _gu_i + 1 )); _gu_c="${_gu_s:_gu_i:1}"
    case "$_gu_c" in
      n) _gu_r+=$'\n' ;; t) _gu_r+=$'\t' ;; r) _gu_r+=$'\r' ;; a) _gu_r+=$'\a' ;; b) _gu_r+=$'\b' ;;
      e|E) _gu_r+=$'\e' ;; f) _gu_r+=$'\f' ;; v) _gu_r+=$'\v' ;;
      \\|"'"|'"'|'?') _gu_r+="$_gu_c" ;;
      [0-7])
        _gu_n="${_gu_s:_gu_i:3}"; [[ "$_gu_n" =~ ^[0-7]{1,3} ]] || return 1
        _gu_n="${BASH_REMATCH[0]}"; (( 8#$_gu_n > 0 && 8#$_gu_n < 256 )) || return 1
        printf -v _gu_c "\\$_gu_n"; _gu_r+="$_gu_c"; _gu_i=$(( _gu_i + ${#_gu_n} - 1 )) ;;
      *) return 1 ;;
    esac
  done
  _gu_o="$_gu_r"
}
# _git_rec_add <line>: one line of the record, for the scan: `<device> <inode>
# <birth> <path>`, the path as it is, `hooks:` or `file:` before it, or `want:`
# before a checkout a launch could not reach (no identity: `0 0 0`). Not one
# whose identity could not be read (`?`), nor `wt:`, `push:`, `al:`, `unread:`
# and `read:` lines, which say what was named, or not read, about a directory
# another line holds.
_git_rec_add() {
  local LC_ALL=C _ra_l="$1" _ra_i _ra_p _ra_k=dir
  [[ "$_ra_l" == [0-9]*" "*" "*" "?* ]] || return 0
  _ra_i="${_ra_l%% *}"; _ra_p="${_ra_l#* }"
  _ra_i+=" ${_ra_p%% *}"; _ra_p="${_ra_p#* }"
  _ra_i+=" ${_ra_p%% *}"; _ra_p="${_ra_p#* }"
  case "$_ra_p" in
    hooks:*) _ra_p="${_ra_p#hooks:}" ;;
    want:*) _ra_p="${_ra_p#want:}"; _ra_k="want" ;;
    file:*) _ra_p="${_ra_p#file:}"; _ra_k="file" ;;
  esac
  if [[ "$_ra_p" == "\$'"* ]]; then _git_unq "$_ra_p" _ra_p || return 0; fi
  [[ "$_ra_p" == /* ]] || return 0
  _git_rec_p+=("$_ra_p"); _git_rec_i+=("$_ra_i"); _git_rec_k+=("$_ra_k")
}
# _git_id_split <identity> <head-var> <sec-var> <frac-var>: an identity as the
# record compares it (bugs review GIT-108): `[<device>|obs] <inode> <birth>`,
# the birth time's whole seconds and the digits of its fraction apart, its
# trailing zeros dropped (none where stat wrote none, or only zeros: GNU's and
# BSD's write nine digits, another stat may write fewer), and the inode before
# it, without the device: a reboot renumbers it on some hosts (a WSL disk, LVM,
# btrfs, APFS), and every repository was named again, as protected by an
# earlier launch that did not report it, and recorded twice (bugs review
# GIT-112). The scan by path already compared without it (GIT-105). Any separator: GNU's stat wrote the locale's (`,` in de_DE, `٫` in ps_AF)
# until _git_ident asked for the C locale, and the lines it wrote stay in the
# record. rc 1 for any other form (`?`, a link's `… -> target`), which is
# compared as it is written.
_git_id_split() {
  local LC_ALL=C _gis_re='^(((obs|[0-9]+) )?[0-9]+) ([0-9]+)([^0-9 ]+([0-9]+))?$'
  local -n _gis_h=$2 _gis_s=$3 _gis_f=$4
  [[ "$1" =~ $_gis_re ]] || return 1
  _gis_h="${BASH_REMATCH[1]##* }"; _gis_s="${BASH_REMATCH[4]}"; _gis_f="${BASH_REMATCH[6]}"
  while [[ "$_gis_f" == *0 ]]; do _gis_f="${_gis_f%0}"; done
}
# _git_id_same <identity> <identity>: rc 0 when they are one directory's: the
# same inode, whatever the device (GIT-112), the same whole seconds, and the same
# fraction where both have one (_git_id_split). A stat that writes none
# (uutils', PLAT-12), and a line one wrote, are compared in whole seconds: a
# record written in one locale, or by one stat, held nothing for a launch in
# another (GIT-108).
_git_id_same() {
  local _gim_ha _gim_sa _gim_fa _gim_hb _gim_sb _gim_fb
  [[ "$1" != "$2" ]] || return 0
  _git_id_split "$1" _gim_ha _gim_sa _gim_fa && _git_id_split "$2" _gim_hb _gim_sb _gim_fb || return 1
  [[ "$_gim_ha" == "$_gim_hb" && "$_gim_sa" == "$_gim_sb" ]] || return 1
  [[ -z "$_gim_fa" || -z "$_gim_fb" || "$_gim_fa" == "$_gim_fb" ]]
}
# _git_rec_index <line>: a line of the record, kept for _git_rec_has under its
# identity's inode (not its device: GIT-112), its whole seconds and the rest of the
# line, its fraction (`-` for none) among those of such lines.
_git_rec_index() {
  local LC_ALL=C _gri_l="$1" _gri_i _gri_r _gri_h _gri_s _gri_f _gri_k
  [[ "$_gri_l" == *" "*" "*" "?* ]] || return 0
  _gri_i="${_gri_l%% *}"; _gri_r="${_gri_l#* }"
  _gri_i+=" ${_gri_r%% *}"; _gri_r="${_gri_r#* }"
  _gri_i+=" ${_gri_r%% *}"; _gri_r="${_gri_r#* }"
  _git_id_split "$_gri_i" _gri_h _gri_s _gri_f || return 0
  _gri_k="$_gri_h $_gri_s $_gri_r"
  _git_reported_sec[$_gri_k]="${_git_reported_sec[$_gri_k]:- }${_gri_f:--} "
}
# _git_rec_has <identity> <kind:path>: rc 0 when the record holds that line, or
# one whose identity is the same by _git_id_same.
_git_rec_has() {
  local _grh_h _grh_s _grh_f _grh_l
  [[ -z "${_git_reported_set["$1 $2"]:-}" ]] || return 0
  _git_id_split "$1" _grh_h _grh_s _grh_f || return 1
  _grh_l="${_git_reported_sec["$_grh_h $_grh_s $2"]:-}"
  [[ -n "$_grh_l" ]] || return 1
  [[ -z "$_grh_f" || "$_grh_l" == *" - "* || "$_grh_l" == *" $_grh_f "* ]]
}
_git_reported_load() {
  local line
  [[ -z "$_git_reported_loaded" ]] || return 0
  _git_reported_loaded=1
  [[ -f "$_git_reported_file" && ! -L "$_git_reported_file" && -r "$_git_reported_file" ]] || return 0
  while LC_ALL=C IFS= read -r line || [[ -n "$line" ]]; do
    [[ -n "$line" ]] || continue
    _git_reported_set[$line]=1; _git_rec_index "$line"; _git_rec_add "$line"
  done < "$_git_reported_file" 2>/dev/null || true
}
# A second argument, `hooks`, is the record of a launch that named the hooks
# and read no key, since git did not run or could not read the config:
# `<identity> hooks:<path>`, a line no physical path can make, so an older
# engine matches it to nothing. Any other is the kind before the path of a line
# that says more about a directory: `unread` (git could not read its config),
# `read` (it since could, and the keys were named), `wt`, `al`, `push`.
# A third argument is the identity, where the caller has it (_git_ident forks).
_git_reported() {    # <git dir, physical> [hooks] [identity]: rc 0 when it is in the record
  local p="$1"
  # A path with a newline as %q writes it in the C locale ($'…'), which no
  # physical path starts with: one line was all it could not be, and it was
  # named at every launch (bugs review GIT-90); the C locale, or %q spells a
  # byte past ASCII otherwise in another (review of the plan).
  if [[ "$p" == *$'\n'* ]]; then LC_ALL=C printf -v p '%q' "$p"; fi
  _git_reported_load
  # By identity as _git_id_same compares it, so a line written in another
  # locale, or by another stat, holds it (GIT-108).
  _git_rec_has "${3:-$(_git_ident "$1")}" "${2:+$2:}$p"
}
# A third argument is the identity, where the caller has it (_git_ident forks).
# A line that cannot be written is said by the launch, once (_git_rec_lost):
# the record is what the next scan finds a protected directory by (GIT-105).
_git_report_record() {   # <git dir, physical> [hooks] [identity]: add it, once, on a line of its own; quiet
  local id line last="" p="$1"
  # As _git_reported reads it (GIT-90).
  if [[ "$p" == *$'\n'* ]]; then LC_ALL=C printf -v p '%q' "$p"; fi
  _git_reported_load
  id="${3:-$(_git_ident "$1")}"
  # The identity of a link carries its target's text, a newline in it included
  # (_git_ident), and no line here is about a link: one swapped in between the
  # scan and this point is not recorded, or its target could write a line of
  # its own into the record (noticed in the re-review of the GIT-105 fix).
  if [[ "$id" == *$'\n'* || "$id" == *' -> '* ]]; then return 0; fi
  # Held already, by a line in another locale's form too: none is added (GIT-108).
  ! _git_rec_has "$id" "${2:+$2:}$p" || return 0
  line="$id ${2:+$2:}$p"
  _git_reported_set[$line]=1; _git_rec_index "$line"; _git_rec_add "$line"
  if [[ -L "$_git_reported_file" ]]; then _git_rec_lost="it is a link"; return 0; fi
  if [[ -e "$_git_reported_file" && ! ( -f "$_git_reported_file" && -r "$_git_reported_file" \
        && -w "$_git_reported_file" ) ]]; then
    _git_rec_lost="it is not a regular file you can read and write"; return 0
  fi
  mkdir -p "$ai_containers_root" 2>/dev/null || { _git_rec_lost="its directory cannot be made"; return 0; }
  if [[ -s "$_git_reported_file" ]]; then
    { last="$(tail -c 1 "$_git_reported_file")" || last=""; } 2>/dev/null
    if [[ -n "$last" ]]; then line=$'\n'"$line"; fi
  fi
  { printf '%s\n' "$line" >> "$_git_reported_file"; } 2>/dev/null || _git_rec_lost="a write to it failed"
  return 0
}

# _hold <folder> [<device inode>]: goes into <folder> and stays there, for a subshell: `.` is that very
# folder from then on, and what is read, made or renamed as ./<name> is in it, whatever a container that
# can write a folder above it puts in its place meanwhile: a link to another repository of yours, whose
# settings a write by path went into. Its device and inode are in _hold_id then. Fails where it is not
# the folder meant: by the two numbers where they are given, else by the path, which has no link on it as
# it was judged. The external pwd says where this is, since it asks the kernel; bash says how it got there.
_hold() {
  local at=""
  _hold_id=""
  cd -P -- "$1" 2>/dev/null || return 1
  _hold_id="$(_launcher_dev_ino .)" || return 1
  if [[ -n "${2:-}" ]]; then [[ "$_hold_id" == "$2" ]] || return 1; return 0; fi
  if [[ -z "${_cd_phys_pwd:-}" ]]; then
    _cd_phys_pwd="$(type -P pwd 2>/dev/null)" || _cd_phys_pwd=""
    [[ "$_cd_phys_pwd" == /* ]] || _cd_phys_pwd=-
  fi
  # Without that program the path is all there is; the launch says so where it reads the manifest.
  [[ "$_cd_phys_pwd" != - ]] || return 0
  LC_ALL=C IFS= read -r -d '' at < <("$_cd_phys_pwd" -P 2>/dev/null && printf '\0') || return 1
  [[ "$at" == "$1"$'\n' ]] || return 1
}

# _changed_since <path>: ends the launch, since <path> is not what it was when it was judged.
_changed_since() {
  printf 'ERROR: %s is no longer what was checked; refusing the launch.\n' "$(_term "$1")" >&2
  printf '       A container already running on an overlapping tree may be changing it.\n' >&2
  printf '       Stop other containers on this workspace and relaunch.\n' >&2
  exit 1
}

# _git_make <git directory> <name> [<text>]: the file <name> that git reads there and that is missing, with
# <text> in it or empty: in that very folder (_hold), and never over something or through a link (set -C).
_git_make() {
  ( _hold "$1" && set -C && printf '%s' "${3:-}" > "./$2" ) 2>/dev/null
}

# _ro_files_snapshot <file>...: what each file bound read-only on its own holds
# at launch, kept for _ro_files_restore (bugs review GIT-41). A container's
# kernel compares names case-sensitively, so .git/CONFIG is not the mount point
# of config's read-only bind; a host share that ignores case (virtiofs on macOS,
# measured on Colima) opens it as config, and the write lands. A directory has
# one dentry in the guest, so a directory bind holds under any spelling, and only
# these files need it. Only a file whose own name ignores case here is kept:
# elsewhere the container cannot reach it, and a change while the container ran
# was made on the host, which putting it back would undo. Read under the bound
# every read of a file the agent can write gets (_rd_run); one over 1 MiB is
# named and not kept. Read in its folder (_hold), whose device and inode are kept
# too: where a link stands in that one's place by now, what it leads to is not
# what was checked, and the launch is refused.
_ro_files_snapshot() {
  local f d n o m k
  (( $# )) || return 0
  for f; do
    d="${f%/*}"; n="${f##*/}"; _case_flip o "$n"; o="$d/$o"
    [[ "$o" != "$f" && ! -L "$o" && "$o" -ef "$f" ]] || continue
    if [[ -z "$_ro_snap_dir" ]]; then
      _ro_snap_dir="$(mktemp -d "${TMPDIR:-/tmp}/ai-containers-ro.XXXXXX" 2>/dev/null)" && [[ -n "$_ro_snap_dir" ]] || {
        _ro_snap_dir=""
        printf 'WARNING: could not make a directory to keep the read-only git files in, so one the\n' >&2
        printf '         container writes under a name spelled in another case is not put back.\n' >&2
        return 0
      }
      # It is read from other folders too.
      [[ -z "$_ro_snap_dir" || "$_ro_snap_dir" == /* ]] || _ro_snap_dir="$PWD/$_ro_snap_dir"
    fi
    k="$_ro_snap_dir/${#_ro_snap_src[@]}"
    # Says the folder's two numbers, and the file's mode, or `-` where it is not kept.
    m="$(
      _hold "$d" "${_ro_snap_id[$d]:-}" || exit 0
      if [[ -f "./$n" && ! -L "./$n" ]] && _rd_here=1 _rd_run "$f" head -c 1048577 -- "./$n" > "$k" 2>/dev/null \
         && (( $(wc -c < "$k") <= 1048576 )); then
        if (( _launcher_stat_gnu )); then m="$(stat -c '%a' -- "./$n" 2>/dev/null)"; else m="$(stat -f '%Lp' "./$n" 2>/dev/null)"; fi
        [[ "$m" =~ ^[0-7]{3,4}$ ]] || m=644
      else m=-; fi
      printf '%s %s' "$_hold_id" "$m")" || m=""
    [[ "$m" =~ ^([0-9]+\ [0-9]+)\ ([0-7]{3,4}|-)$ ]] || _changed_since "$f"
    _ro_snap_id[$d]="${BASH_REMATCH[1]}"; m="${BASH_REMATCH[2]}"
    if [[ "$m" != - ]]; then
      _ro_snap_src+=("$f"); _ro_snap_mode+=("$m")
    else
      rm -f "$k"
      printf 'WARNING: %s could not be kept as it is (over 1 MiB, or not a regular file), so if\n' "$(_term "$f")" >&2
      printf '         the container writes it under a name spelled in another case, it is not put back.\n' >&2
    fi
  done
}

# _ro_files_restore: when the container exits, each file _ro_files_snapshot kept
# that no longer holds what it did — changed, removed, or replaced by a link or a
# FIFO (not read: the type is checked first, and the compare is bounded) — is put
# back, and named in a WARNING. Its directory is still writable from a sibling
# container, so nothing there is opened or moved by a name another process could
# plant: the copy is made by an exclusive create under a random name, with its
# mode from the umask (no chmod, which follows a link), and renamed over the file
# without following a link at the destination. What stood there is never moved:
# a regular file's content, or a link's target, is copied into a directory of the
# launcher's own, ~/.ai-containers/.restored/<time>-<pid>, which the WARNING names
# (the change may be the user's own, made on the host while the container ran:
# git push -u, git remote add). Not covered: the host's git reads the changed
# file until the container exits, and a launcher killed before then puts nothing
# back. Never a refusal, and the container's exit status stays the launcher's.
# Hidden: a name no group can have, where `restored` was listed, removable and
# selectable as a group (bugs review PRJ-18).
#   All of it in the folder of the launch, known by its device and inode (_hold).
# A sibling container that can write a folder above it can have put a link to
# another repository of yours in its place: by path, this project's settings went
# over that one's. Where the folder is another, or gone, nothing is written, and
# that is said.
_ro_files_restore() {
  local i f d n k tmp rd="" keep msg gone runs goes out
  local -a t=() was=() away=()
  local -A unread=()
  (( ${#_ro_snap_src[@]} )) || return 0
  read -r -a t <<< "$(_timeout_prefix 2) "
  # Which of them hold what they did, all in one go, since nearly always each does.
  mapfile -t was < <(
    n=""
    for i in "${!_ro_snap_src[@]}"; do
      f="${_ro_snap_src[i]}"; d="${f%/*}"
      if [[ "$d" != "$n" ]]; then n=""; if _hold "$d" "${_ro_snap_id[$d]:--}"; then n="$d"; fi; fi
      if [[ -z "$n" ]]; then echo another
      elif [[ -f "./${f##*/}" && ! -L "./${f##*/}" ]] \
         && ${t[@]+"${t[@]}"} cmp -s "$_ro_snap_dir/$i" "./${f##*/}" 2>/dev/null; then echo same; else echo no; fi
    done)
  for i in "${!_ro_snap_src[@]}"; do
    [[ "${was[i]:-}" != same ]] || continue
    f="${_ro_snap_src[i]}"; d="${f%/*}"; n="${f##*/}"; k="$_ro_snap_dir/$i"; out="${was[i]:-}"
    # What stood there, kept where only the launcher writes.
    if [[ "$out" != another && -z "$rd" ]]; then
      rd="$ai_containers_root/.restored/$(date +%Y%m%d%H%M%S)-$$"
      if ! { mkdir -p "$ai_containers_root" && { mkdir -m 700 "$ai_containers_root/.restored" \
                 || [[ -d "$ai_containers_root/.restored" && ! -L "$ai_containers_root/.restored" ]]; } \
             && mkdir -m 700 "$rd"; } 2>/dev/null || [[ -L "$rd" || ! -d "$rd" ]]; then rd=-; fi
    fi
    keep=""; [[ "$rd" == - ]] || keep="$rd/$i-$n"
    tmp=".$n.restore-$$-$RANDOM$RANDOM"
    [[ "$out" == another ]] || out="$(_ro_file_back "$f" "${_ro_snap_id[$d]:--}" "$k" "${_ro_snap_mode[i]}" "$tmp" "$keep" ${t[@]+"${t[@]}"})" || out=""
    if [[ "$out" == another ]]; then
      [[ -n "${unread[$d]:-}" ]] || away+=("$d")
      unread[$d]+="${unread[$d]:+, }$(_term "$n")"; continue
    fi
    [[ "$out" == *kept ]] || keep=""
    gone=""; [[ "$out" != *gone ]] || gone=1
    if [[ "$out" == put* ]]; then msg="It is put back as it was at launch"
    else msg="It could NOT be put back; check it before running git there"; fi
    printf 'WARNING: %s changed while the container ran: on this host the container can write\n' "$(_term "$f")" >&2
    printf '         it under a name spelled in another case, past its read-only mount. %s.\n' "$msg" >&2
    printf '         (It can write it under its own name too, once git on this computer has replaced it, as git\n' >&2
    printf '         config and git push -u do.)\n' >&2
    if [[ -n "$keep" && ! -L "$keep" && -s "$keep" ]] && [[ "${f##*/}" == config || "${f##*/}" == config.worktree ]]; then
      # A read that is cut off signals this process, which is to go on.
      runs="" goes=""; trap : USR1; _git_set_new "$k" "$keep" runs goes || true; trap 'exit 1' USR1
      [[ -z "$runs" ]] || printf '         It had your host'\''s git run what was not set at launch: %s.\n' "$(_term "$runs")" >&2
      [[ -z "$goes" ]] || printf '         It sent git here to fetch or push elsewhere, or by another way: %s.\n' "$(_term "$goes")" >&2
    fi
    if [[ -n "$keep" ]]; then
      printf '         What it held is kept in %s;\n' "$(_term "$keep")" >&2
      printf '         if you changed it on the host yourself meanwhile: diff %s %s\n' "$(_q "$f")" "$(_q "$keep")" >&2
    elif [[ -n "$gone" ]]; then
      printf '         (It had been removed.)\n' >&2
    else
      printf '         What it held could not be kept.\n' >&2
    fi
  done
  for d in ${away[@]+"${away[@]}"}; do
    printf 'WARNING: %s is not the folder that it was at launch: it is gone, or a link or another\n' "$(_term "$d")" >&2
    printf '         folder is in its place. So nothing was put back there, and whether the container\n' >&2
    printf '         changed this is not known: %s.\n' "${unread[$d]}" >&2
    printf '         If you did not do that yourself, look at it before you run git there:\n' >&2
    printf '           ls -ld %s\n' "$(_q "$d")" >&2
  done
}

# _ro_file_back <file> <device inode> <as it was> <mode> <name for the new file> <where to keep what
# stands there, or nothing> [<time limit>...]: puts one file back, for _ro_files_restore, in the folder that
# has the two numbers (_hold). For a subshell. Says `another` where that is not in its place; else `put` or `not`, and
# whether what stood there is `kept`, was `gone`, or is `lost`.
_ro_file_back() {
  exec 2>/dev/null
  f="./${1##*/}"; k="$3"; m="${4: -3}"; tmp="./$5"; keep="$6"; stood=lost
  _hold "${1%/*}" "$2" || { echo another; exit 0; }
  shift 6
  if [[ ! -e "$f" && ! -L "$f" ]]; then stood=gone
  elif [[ -z "$keep" ]]; then :
  elif [[ -L "$f" ]]; then ! printf 'a link to: %s\n' "$(readlink -- "$f")" > "$keep" || stood=kept
  elif [[ -f "$f" ]]; then ! "$@" head -c 1048576 -- "$f" > "$keep" || stood=kept
  else ! printf 'not a regular file (a FIFO, a device or a directory)\n' > "$keep" || stood=kept; fi
  if ( umask "$(printf '%03o' $(( 0777 & ~8#$m )))"; set -C; cat -- "$k" > "$tmp" ) \
     && [[ -f "$tmp" && ! -L "$tmp" ]] \
     && { mv -T -f -- "$tmp" "$f" || { [[ ! -d "$f" || -L "$f" ]] && mv -h -f -- "$tmp" "$f"; }; }; then
    echo "put $stood"
  else
    # A Mac's rm -f fails where a file is in the place of the folder, as git submodule absorbgitdirs
    # puts one there, and the launcher ended here without a word, all checks after it left out.
    rm -f -- "$tmp" || true
    echo "not $stood"
  fi
}

# On a Mac a read-only mount of a single file does not hold: the container reaches it under another
# spelling (.git/CONFIG), and under its own once git on the host has put a new file in its place
# (_ro_files_snapshot, _ro_watch). In a copy, which people are told to open in an editor meanwhile,
# the files that are read-only one by one are locked on this disk as well (chflags uchg), for as
# long as the container runs: nobody can write, replace, rename or remove one then, not by any
# name, and git on the host neither, which says "could not write config file". In your own folders
# _git_lock does the same. Linux has no such lock for an ordinary user.
#   Which files a launch locks is on record beside the set's others (`locked`, with a NUL behind
# each name) before it locks one, so that where the launcher was killed the next launch of the set
# can take the locks off, and a lock of yours is never taken off: what is locked already is left
# out. While a container goes on without its launcher, they stay.
#
# _copy_of <path>: sets _co_set, the folder of the set of this launch that has it, and _co_rec, the
# one with the set's records. 1 where it is in none.
_co_set="" _co_rec=""
_copy_sets=()                # the sets of this launch: folder as the disk spells it, records
_copy_of() {
  local k
  for (( k = 0; k < ${#_copy_sets[@]}; k += 2 )); do
    _co_set="${_copy_sets[k]}" _co_rec="${_copy_sets[k+1]}"
    [[ "$1" != "$_co_set"/* ]] || return 0
  done
  return 1
}
# _copy_lock: right before docker run, after everything that is made or read there.
_copy_locked=()              # the sets with a lock of this launch: folder, records
_copy_lock() {
  local f i way why=""
  local -a all=() of=() is=() lock=() sets=(${_launch_held[@]+"${_launch_held[@]}"})
  local -A dealt=()
  [[ "$OSTYPE" == darwin* && -x /usr/bin/chflags ]] || return 0
  if [[ -n "${_launch_set:-}" ]]; then sets+=("$COPIES_PROJECT" "$_launch_set"); fi
  _copy_sets=()
  for (( i = 0; i < ${#sets[@]}; i += 2 )); do
    # The files are spelled as on the disk, and SANDBOX_COPIES_DIR as somebody typed it.
    if _cd_phys way "${sets[i]}/${sets[i+1]}"; then _copy_sets+=("$way" "${sets[i]}/.sets/${sets[i+1]}"); fi
  done
  for f in ${launcher_ro_files[@]+"${launcher_ro_files[@]}"}; do
    if [[ -n "${dealt[$f]:-}" || ! -f "$f" || -L "$f" || ! -O "$f" ]] || ! _copy_of "$f"; then continue; fi
    dealt[$f]=1; all+=("$f"); of+=("$_co_rec")
    if [[ -z "${dealt["=$_co_rec"]:-}" ]]; then dealt["=$_co_rec"]=1; _copy_locked+=("$_co_set" "$_co_rec"); fi
  done
  if (( ${#all[@]} == 0 )); then
    # None is right where every copy is mounted read-only whole, or none is.
    for f in ${launcher_rw_srcs[@]+"${launcher_rw_srcs[@]}"}; do
      for (( i = 0; i < ${#sets[@]}; i += 2 )); do
        if _folder_in "$f" "${sets[i]}/${sets[i+1]}" || _folder_in "${sets[i]}/${sets[i+1]}" "$f"; then why="none of their files was found"; fi
      done
    done
  else mapfile -t is < <(cd / && LC_ALL=C /usr/bin/stat -f %Sf -- "${all[@]}" 2>/dev/null); fi
  if (( ${#all[@]} == 0 )); then :
  elif (( ${#is[@]} != ${#all[@]} )); then why="their flags cannot be read"
  else
    for i in "${!all[@]}"; do
      [[ ",${is[i]}," != *,[us]chg,* ]] || continue
      if { printf '%s\0' "${all[i]}" >> "${of[i]}/locked"; } 2>/dev/null; then lock+=("${all[i]}")
      else why="nothing can be recorded in ${of[i]}"; fi
    done
    # Each in its folder (_hold): by path, a link there would have another repository's settings locked.
    for f in ${lock[@]+"${lock[@]}"}; do
      way="$(if _hold "${f%/*}" "${_ro_snap_id[${f%/*}]:-}"; then LC_ALL=C /usr/bin/chflags -h uchg "./${f##*/}" 2>&1 && _launcher_times "./${f##*/}"
             else echo "$f is no longer what was checked"; false; fi)" \
        || [[ -n "$why" ]] || { why="${way%%$'\n'*}"; way="./${f##*/}"; why=${why/"$way"/"$f"}; why="${why:-chflags failed}"; }
      # The lock is a change of the file: a container on a Mac knows it by the time of this one now. What
      # is said of a failure names no file by its numbers, and changes nothing there.
      _launcher_changed "$f" "$way"
    done
    _launcher_times_put
  fi
  [[ -n "$why" ]] || return 0
  printf 'NOTE: the settings of the copies could not all be locked on this disk (%s).\n' "$(_term "$why")" >&2
  printf '      So a container can write them past its read-only mounts; what it changed there is named, or\n' >&2
  printf '      put back, when it has ended. Run no git in the copies on your computer before that.\n' >&2
}
# _copy_unlock <folder of a set> <its records>: takes the locks off that a launch put there. Only from
# a file of yours in the set, by a way that has no link in it.
_copy_unlock() {
  local f way set bad=""
  local -a was=() off=()
  [[ -f "$2/locked" && ! -L "$2/locked" ]] && _cd_phys set "$1" || return 0
  if [[ "$OSTYPE" == darwin* && -x /usr/bin/chflags ]]; then
    { mapfile -d '' -t was < "$2/locked"; } 2>/dev/null || true
    for f in ${was[@]+"${was[@]}"}; do
      [[ "$f" == "$set"/* && -f "$f" && ! -L "$f" && -O "$f" ]] && _cd_phys way "${f%/*}" && [[ "$way" == "${f%/*}" ]] || continue
      off+=("$f")
    done
    for f in ${off[@]+"${off[@]}"}; do ( _hold "${f%/*}" && /usr/bin/chflags -h nouchg "./${f##*/}" ) 2>/dev/null || bad=1; done
    if [[ -n "$bad" ]]; then
      printf 'WARNING: some files in %s are still locked, as they were while the container ran. To end that:\n' "$(_term "$1")" >&2
      printf '         chflags -R nouchg %s\n' "$(_q "$1")" >&2
    fi
  fi
  rm -f -- "${2:?}/locked" 2>/dev/null || true
}
# _copy_unlock_all: what this launch has locked, once.
_copy_unlock_all() {
  local i
  for (( i = 0; i < ${#_copy_locked[@]}; i += 2 )); do _copy_unlock "${_copy_locked[i]}" "${_copy_locked[i+1]}"; done
  _copy_locked=()
}

# The same for the folders of yours that a launch mounts themselves, unless you do not want it: SANDBOX_GIT_LOCK=off
# (docs/superpowers/specs/2026-12-31-mac-git-lock-design.md). Your own git config fails there as well while the
# container runs, and a NOTE at each launch says so.
#   Several containers can have one folder. So each file has a record of who needs its lock: a folder with a
# number for its name in ~/.ai-containers/.git-locks (with a dot: no container group can have that name). In it
# is `file`, with the inodes of the file's folder and of the file, and its path, a NUL behind each; and beside
# that one file for each launch that needs the lock, which has the launch's line of _seed_proc for its name and
# holds the name of its container and the id of the Docker that has it, where that said one. The first launch
# locks the file, and the last one that leaves takes the lock off. A file that is locked and not on record was
# locked by you, and is left alone.
#   The record comes before the lock and goes after it: so what a launch has locked is on record at every moment,
# also where the launch is killed. Whatever changes a record, with the lock that belongs to it, is done under
# /usr/bin/lockf on .git-locks/.lock, by one process at a time; the kernel gives that back when the process
# ends, however it ends.
#   A launch counts for as long as its process lives or docker says that its container runs; where docker does
# not answer, or another Docker does than the one on record, it counts as well. A lock that nobody needs any more
# is taken off by the next launch, of any project and with the setting on or off (_git_locks_clean).
_git_locks_dir="$ai_containers_root/.git-locks"
_git_lock_me=""              # the name of this launch in there, for as long as it needs a lock

# From here to _git_locks_alone: what runs under lockf, in a bash of its own, in the folder of the records.
# _git_locks_read: sets _gl_file and _gl_ino, by the numbers of the records. Without a whole path in it a record is
# of a launch that was killed before it locked anything.
_git_locks_read() {
  local r i f
  _gl_file=() _gl_ino=()
  for r in [1-9]*; do
    [[ -d "$r" && "$r" != *[!0-9]* ]] || continue
    i="" f=""
    { LC_ALL=C IFS= read -r -d '' i && LC_ALL=C IFS= read -r -d '' f; } 2>/dev/null < "$r/file" || f=""
    _gl_ino[r]="$i" _gl_file[r]="$f"
  done
}
# _git_locks_here <file> [<device inode of its folder>]: goes into its folder (_hold), for a subshell, so that no
# link can turn the way. Fails where no file of yours is there, or a link. Else _gl_now has the two inodes, and
# _gl_flags the file's flags, a comma around each.
_git_locks_here() {
  local n="./${1##*/}" i
  _hold "${1%/*}" "${2:-}" && [[ -f "$n" && ! -L "$n" && -O "$n" ]] \
    && read -r i _gl_flags < <(/usr/bin/stat -f '%i %Sf' -- "$n") || return 1
  _gl_now="${_hold_id#* } $i" _gl_flags=",$_gl_flags,"
}
# _git_locks_on <file> <device inode of its folder> <its record> <the inodes in there> <launch> <its container>: puts
# the launch on record and locks the file, for a subshell. Says + and the file's line of _launcher_times; or =
# where you have locked it; or - and why it is not locked.
_git_locks_on() {
  local n="./${1##*/}" why
  _git_locks_here "$1" "$2" || { printf '%s' "-$1 is no longer what was checked"; return; }
  if [[ "$_gl_now" != "$4" ]]; then
    [[ "$_gl_flags" != *,[us]chg,* ]] || { printf '='; return; }
    { [[ -d "$3" ]] || mkdir -- "$3"; } && printf '%s\0' "$_gl_now" "$1" > "$3/file"
  fi && printf '%s\n' "$6" > "$3/$5" || { printf '%s' "-nothing can be recorded in ${3%/*}"; return; }
  if [[ "$_gl_flags" != *,uchg,* ]] && ! why="$(/usr/bin/chflags -h uchg "$n" 2>&1)"; then
    rm -f -- "$3/$5"
    why="${why%%$'\n'*}"; why="${why/"$n"/"$1"}"; printf '%s' "-${why:-chflags failed}"; return
  fi
  printf '+%s' "$(_launcher_times "$n")"
}
# _git_locks_join <launch> <its container: name and Docker, a blank between>: _git_locks_on for each file on stdin,
# given as its path and the device and inode of its folder or nothing, a NUL behind each. Its answers, a NUL
# behind each.
_git_locks_join() {
  local f id r last=0
  local -A on_record=()
  _git_locks_read
  for r in "${!_gl_file[@]}"; do last="$r" on_record["=${_gl_file[r]}"]="$r"; done
  while LC_ALL=C IFS= read -r -d '' f && LC_ALL=C IFS= read -r -d '' id; do
    r="${on_record["=$f"]:-$(( last + 1 ))}"
    # shellcheck disable=SC2154  # _git_locks_alone sets _gl_dir
    printf '%s\0' "$(_git_locks_on "$f" "$id" "$_gl_dir/$r" "${_gl_ino[r]:-}" "$@")"
    (( r <= last )) || [[ ! -d "$r" ]] || last="$r"
  done
}
# _git_locks_off <file> <the inodes on record>: takes the lock off, for a subshell. 1 where it is still on the file,
# as far as one can tell. Another file in that folder is one that you have put there, after you took the lock off.
_git_locks_off() {
  _git_locks_here "$1" || return 1
  [[ "$_gl_now" == "$2" ]] || { [[ "${_gl_now% *}" == "${2% *}" ]]; return; }
  [[ "$_gl_flags" != *,uchg,* ]] || /usr/bin/chflags -h nouchg "./${1##*/}"
}
# _git_locks_leave <launch>...: takes these off every record, and the lock off each file for which nobody is left.
# Says the files on which it still is, a NUL behind each.
_git_locks_leave() {
  local r h
  local -a off=()
  _git_locks_read
  for h; do rm -f -- [1-9]*/"$h"; done
  for r in "${!_gl_file[@]}"; do
    for h in "$r"/[1-9]*; do [[ ! -e "$h" ]] || continue 2; done
    [[ -z "${_gl_file[r]}" ]] || ( _git_locks_off "${_gl_file[r]}" "${_gl_ino[r]}" ) || printf '%s\0' "${_gl_file[r]}"
    off+=("$r")
  done
  (( ${#off[@]} == 0 )) || { rm -f -- "${off[@]/%//file}"; rmdir -- "${off[@]}"; }
  return 0
}
# _git_locks_alone <one of these two> <argument>...: runs it while no other launch is at the records. Fails where
# another one is for 20 s.
_git_locks_alone() {
  /usr/bin/lockf -k -s -t 20 "$_git_locks_dir/.lock" "${BASH:-bash}" -c "$(declare -f _launcher_dev_ino _launcher_times _hold \
      _git_locks_read _git_locks_here _git_locks_on _git_locks_join _git_locks_off _git_locks_leave)
    export LC_ALL=C; _cd_phys_pwd='' _launcher_stat_gnu=$_launcher_stat_gnu
    cd -P -- \"\$1\" || exit 1; _gl_dir=\"\$PWD\"; shift; \"\$@\"" _ "$_git_locks_dir" "$@" 2>/dev/null
}

# _git_lock: right behind _copy_lock, for the files that lie in no copy. Your own locks stay as they are.
_git_lock() {
  local f i n=0 why=""
  local -a all=() out=()
  local -A dealt=()
  [[ "${SANDBOX_GIT_LOCK:-on}" == on && "$OSTYPE" == darwin* ]] || return 0
  for f in ${launcher_ro_files[@]+"${launcher_ro_files[@]}"}; do
    if [[ -n "${dealt[$f]:-}" || ! -f "$f" || -L "$f" || ! -O "$f" ]] || _copy_of "$f"; then continue; fi
    dealt[$f]=1; all+=("$f" "${_ro_snap_id[${f%/*}]:-}")
  done
  (( ${#all[@]} > 0 )) || return 0
  if [[ ! -x /usr/bin/lockf || ! -x /usr/bin/chflags ]]; then why="this macOS has no /usr/bin/lockf"
  elif ! declare -F copies_run >/dev/null; then why="copies-lib.sh is not there"
  elif ! { mkdir -p "$ai_containers_root" && { [[ -d "$_git_locks_dir" ]] || mkdir -m 700 "$_git_locks_dir"; } && [[ ! -L "$_git_locks_dir" ]]; } 2>/dev/null; then
    why="nothing can be recorded in $_git_locks_dir"
  elif _git_lock_me="$(_seed_proc "$$")"; [[ -z "$_git_lock_me" ]]; then why="the system does not say when this launch began"
  else
    # Without an id the container is known by its name alone.
    _copies_docker_id=""; ! declare -F _copies_docker >/dev/null || _copies_docker || true
    LC_ALL=C mapfile -d '' -t out < <(printf '%s\0' "${all[@]}" | _git_locks_alone _git_locks_join "$_git_lock_me" "$_run_name $_copies_docker_id")
    for i in "${!out[@]}"; do
      case "${out[i]}" in
        # As in _copy_lock. Also of a file that another launch had locked, which can have been a moment ago.
        +*) n=$(( n + 1 )); _launcher_changed "${all[2*i]}" "${out[i]#+}" ;;
        -*) why="${why:-${out[i]#-}}" ;;
      esac
    done
    (( 2 * ${#out[@]} == ${#all[@]} )) || why="${why:-another launch was at the records of the locks for too long}"
    _launcher_times_put
  fi
  if (( n > 0 )); then
    printf 'NOTE: git'\''s settings are locked in the folders of yours that this container has, until it ends. On\n' >&2
    printf '      your computer, too, git config fails there, git push -u does not remember the branch, and git\n' >&2
    printf '      branch -d leaves its settings behind. To switch this off: SANDBOX_GIT_LOCK=off. If a launch is\n' >&2
    printf '      killed, the next one takes its locks off; by hand: chflags nouchg .git/config\n' >&2
  fi
  [[ -n "$why" ]] || return 0
  printf 'NOTE: git'\''s settings could not all be locked in the folders of yours that this container has\n' >&2
  printf '      (%s).\n' "$(_term "$why")" >&2
  printf '      There it is as without the lock: a container can write them past its read-only mounts, and what\n' >&2
  printf '      it changed is put back when it has ended. Until then, run no git there on your computer. To do\n' >&2
  printf '      without the lock, and without this line: SANDBOX_GIT_LOCK=off\n' >&2
}
# _container_goes_on <name>: 0 where docker says that this container runs, 1 where it has none that does, 2 where
# it does not answer.
_container_goes_on() {
  local state
  copies_run 5 docker ps -a --filter "name=^/$1\$" --format '{{.State}}' || return 2
  for state in ${COPIES_OUT[@]+"${COPIES_OUT[@]}"}; do
    case "$state" in running|paused|restarting) return 0 ;; esac
  done
  return 1
}
# _git_launch_over <its file in a record>: 0 where that launch needs the lock no more. 1 as well where docker does
# not answer, which it is then not asked again (silent). 2 where its container is in another Docker than the one
# that answers: that one knows nothing of it.
_git_launch_over() {
  local box="" in="" rc=0
  ! _copies_alive "${1##*/}" || return 1
  { read -r box in || true; } 2>/dev/null < "$1" || true
  # Killed before it had written that, and so before there was a container.
  [[ -n "$box" ]] || return 0
  [[ -z "$silent" ]] || return 1
  if [[ -n "$in" ]]; then
    declare -F _copies_docker >/dev/null && _copies_docker || { silent=1; return 1; }
    [[ "$in" == "$_copies_docker_id" ]] || return 2
  fi
  _container_goes_on "$box" || rc=$?
  (( rc < 2 )) || silent=1
  (( rc == 1 ))
}
# _git_locks_elsewhere <file of a launch in a record>, where its container is in another Docker: names what is still
# locked for it, and the way out. 1 where nothing is, since you have taken the locks off by hand.
_git_locks_elsewhere() {
  local r i f box in flags more="" q=""
  local -a where=()
  local -A seen=()
  { read -r box in || true; } 2>/dev/null < "$1" || true
  for r in "$_git_locks_dir"/[1-9]*/"${1##*/}"; do
    { LC_ALL=C IFS= read -r -d '' i && LC_ALL=C IFS= read -r -d '' f; } 2>/dev/null < "${r%/*}/file" || continue
    flags="$(/usr/bin/stat -f %Sf -- "$f" 2>/dev/null)" || flags=""
    [[ ",$flags," == *,uchg,* ]] || continue
    case "$f" in */.git/*) f="${f%/.git/*}/.git" ;; */.git) ;; *) f="${f%/*}" ;; esac
    [[ -z "${seen["=$f"]:-}" ]] || continue
    seen["=$f"]=1; where+=("$f"); q+=" $(_q "$f")"
  done
  (( ${#where[@]} > 0 )) || return 1
  (( ${#where[@]} == 1 )) || more=" and $(( ${#where[@]} - 1 )) more"
  printf 'NOTE: git'\''s settings stay locked in %s%s: the container %s is in the Docker %s, and another one answers here.\n' \
    "$(_term "${where[0]}")" "$more" "$(_term "$box")" "$(_term "$in")" >&2
  printf '      If it has ended: chflags -R nouchg%s\n' "$q" >&2
}
# _git_locks_clean [<launch>]: takes the locks off that nobody needs any more, and those that this one needed alone.
# At the start of each launch, before it looks at any file there, and at its end. Costs nothing where nothing
# was ever locked.
_git_locks_clean() {
  local r h any rc need="" silent=""
  local -a over=() left=()
  local -A seen=()
  [[ -d "$_git_locks_dir" && ! -L "$_git_locks_dir" && "$OSTYPE" == darwin* ]] && declare -F copies_run >/dev/null || return 0
  _copies_docker_id=""
  for r in "$_git_locks_dir"/[1-9]*; do
    [[ -d "$r" ]] || continue
    any=""
    for h in "$r"/[1-9]*; do
      [[ -f "$h" ]] || continue
      any=1
      [[ -z "${seen["=${h##*/}"]:-}" ]] || continue
      seen["=${h##*/}"]=1
      rc=0; [[ "${h##*/}" == "${1:-}" ]] || _git_launch_over "$h" || rc=$?
      # Said once in a launch: at its start.
      if (( rc == 2 )) && [[ -z "${1:-}" ]]; then _git_locks_elsewhere "$h" || rc=0; fi
      if (( rc == 0 )); then need=1; over+=("${h##*/}"); fi
    done
    [[ -n "$any" ]] || need=1
  done
  [[ -n "$need" ]] || return 0
  LC_ALL=C mapfile -d '' -t left < <(_git_locks_alone _git_locks_leave ${over[@]+"${over[@]}"} || printf '!\0')
  (( ${#left[@]} > 0 )) || return 0
  if [[ "${left[-1]}" == '!' ]]; then
    [[ -n "${1:-}" ]] || return 0
    printf 'WARNING: git'\''s settings are still locked in the folders that this container had, since another launch was\n' >&2
    printf '         at the records of the locks for too long. The next launch takes them off; by hand:\n' >&2
    printf '           chflags nouchg .git/config\n' >&2
    return 0
  fi
  printf 'WARNING: a launch had locked these files of git, and now it cannot take the lock off: they are not where\n' >&2
  printf '         they were, or the disk does not let it.\n' >&2
  for r in "${left[@]:0:20}"; do printf '           %s\n' "$(_term "$r")" >&2; done
  (( ${#left[@]} <= 20 )) || printf '           … and %d more\n' "$(( ${#left[@]} - 20 ))" >&2
  printf '         If git cannot write its settings there (Operation not permitted), go to where that folder is\n' >&2
  printf '         now, and: chflags nouchg .git/config\n' >&2
}
# _git_unlock: when the container has ended. Once.
_git_unlock() {
  [[ -z "$_git_lock_me" ]] || _git_locks_clean "$_git_lock_me"
  _git_lock_me=""
}
# _locks_stay <container>: right after docker run, for the locks of the copies and these. It returns as well while
# the container goes on: somebody left that with Ctrl-P Ctrl-Q, or the client was ended. Then, and where docker
# does not say, the locks stay, and the next launch takes them off (for a copy: the next one of its set).
_locks_stay() {
  local rc=0
  [[ -n "$_git_lock_me" || ${#_copy_locked[@]} -gt 0 ]] || return 0
  _container_goes_on "$1" || rc=$?
  (( rc == 1 )) || { _git_lock_me=""; _copy_locked=(); }
}

# _git_set_new <settings as they were> <as they are> <runs-out> [<goes-out>]: what in the second
# file makes git run programs, by _git_exec_keys, and is not set so in the first; or that git cannot
# read it. And what says where git fetches from and pushes to, by which way and with which login, and
# is not set as in the first, or gone: every key of a remote and of an url, a submodule's and
# git-lfs's address, http and credential; a branch's remote only where it is none of those that were
# there, since git push -u writes one. Names alone: an address can hold a password.
_git_goes_keys='remote\..+|url\..+|submodule\..+\.url|lfs\.(.+\.)?(url|pushurl)|http\..+|credential\..+|branch\..+\.(remote|pushremote)'
_git_set_new() {
  local -n _sn_o=$3
  if [[ -n "${4:-}" ]]; then local -n _sn_g=$4; else local _sn_g; fi
  local LC_ALL=C _sn_e _sn_k _sn_v _sn_x _sn_re="^(${_git_goes_keys})\$"
  local -a _sn_now=() _sn_diff=()
  local -A _sn_had=() _sn_is=() _sn_new=() _sn_said=() _sn_rem=([.]=1)
  _sn_o="" _sn_g=""
  while IFS= read -r -d '' _sn_e; do
    _sn_had["=$_sn_e"]=1
    if _git_kv "$_sn_e" _sn_k _sn_v && [[ "$_sn_k" == remote.*.* ]]; then _sn_k="${_sn_k#remote.}"; _sn_rem["${_sn_k%.*}"]=1; fi
  done < <(_git_file_config "$1" --null --list 2>/dev/null)
  while IFS= read -r -d '' _sn_e; do
    _sn_is["=$_sn_e"]=1
    if [[ -n "${_sn_had["=$_sn_e"]:-}" ]] || ! _git_kv "$_sn_e" _sn_k _sn_v; then continue; fi
    _sn_diff+=("$_sn_e")
    _git_key_shown "$_sn_k" _sn_k; _sn_new["=$_sn_k"]=1
  done < <(_git_file_config "$2" --null --list 2>/dev/null)
  mapfile -d '' -t _sn_now < <(_git_exec_keys "$2")
  for _sn_e in ${_sn_now[@]+"${_sn_now[@]}"}; do
    # A word of ours can stand behind the key, in brackets.
    _sn_x="${_sn_e% (*}"
    if [[ "$_sn_e" == '('* || -n "${_sn_new["=$_sn_e"]:-}" || -n "${_sn_new["=$_sn_x"]:-}" ]]; then _sn_o+="${_sn_o:+, }$_sn_e"; _sn_said["=$_sn_e"]=1; _sn_said["=$_sn_x"]=1; fi
  done
  for _sn_e in ${_sn_had[@]+"${!_sn_had[@]}"}; do
    if [[ -z "${_sn_is["$_sn_e"]:-}" ]]; then _sn_diff+=("${_sn_e#=}"); fi
  done
  for _sn_e in ${_sn_diff[@]+"${_sn_diff[@]}"}; do
    _git_kv "$_sn_e" _sn_k _sn_v && [[ "$_sn_k" =~ $_sn_re ]] || continue
    if [[ "$_sn_k" == branch.* || "$_sn_k" == remote.pushdefault ]] && [[ -n "${_sn_rem["$_sn_v"]:-}" ]]; then continue; fi
    _git_key_shown "$_sn_k" _sn_k
    if [[ "$_sn_k" == *://*@* ]]; then _sn_k="${_sn_k/:\/\/*@/://***@}"; fi
    [[ -z "${_sn_said["=$_sn_k"]:-}" ]] || continue
    _sn_said["=$_sn_k"]=1; _sn_g+="${_sn_g:+, }$_sn_k"
  done
}

# What the host replaces while a container runs. A bind mount is of a file or a folder, not of a
# name: git config, git push -u and an editor's "publish" write .git/config anew beside it and
# rename that over it, a hook manager can make hooks/ anew, and then the read-only mount goes with
# the old one, and the agent can write the new one (measured on a Linux disk and in a folder of a
# Mac: every kind of replacement does it, for a file and for a folder). So what stands there after
# the session is held against what stood there before it: of settings, what makes git run programs
# and was not set, and what sends it to another place; of hooks/, where the folder is another, each hook that git would run and that is
# not as it was; a .git file, a commondir or a gitdir that says something else; and any other
# folder that is another. Where the mount held, no container wrote it, and hooks that you add
# to the same folder are yours. Named, not put back: a change can be yours too. Not what
# _ro_files_restore puts back, nor the settings and hooks of a copy, which copies_altered looks at.
#   _ro_watch_prog does the reading, both times, in one process that can be ended: it keeps the
# files in the folder of _ro_files_snapshot (`keep`), or prints the numbers of those that are not
# as they were (`look`), and d<n> for a folder.
_ro_watch_f=() _ro_watch_d=()
# shellcheck disable=SC2016  # expanded by the bash that runs it
_ro_watch_prog='
  export LC_ALL=C; mode="$1" to="$2" gnu="$3" n="$4"; shift 4; i=0
  for f in "${@:1:n}"; do
    if [[ ! -f "$f" || -L "$f" ]]; then
      if [[ "$mode" == keep ]]; then : > "$to/w$i"; else printf "%s\0" "$i"; fi
    elif [[ "$mode" == keep ]]; then
      if [[ -s "$f" ]]; then head -c 1048577 < "$f" > "$to/w$i" || exit 1; else : > "$to/w$i" || exit 1; fi
    elif [[ -s "$f" || -s "$to/w$i" ]]; then cmp -s "$to/w$i" "$f" || printf "%s\0" "$i"; fi
    i=$((i + 1))
  done
  shift "$n"
  (( $# )) || exit 0
  if (( gnu )); then as=(-c "%d %i %.9W"); else as=(-f "%d %i %.9FB"); fi
  mapfile -t now < <(stat "${as[@]}" -- "$@" 2>/dev/null)
  if (( ${#now[@]} != $# )); then
    now=(); for f; do now+=("$(stat "${as[@]}" -- "$f" 2>/dev/null || echo gone)"); done
  fi
  if [[ "$mode" == keep ]]; then printf "%s\n" "${now[@]}" > "$to/folders" || exit 1; exit 0; fi
  mapfile -t was < "$to/folders"
  for i in "${!now[@]}"; do [[ "${now[i]}" == "${was[i]:-}" ]] || printf "d%s\0" "$i"; done
'
# _ro_watch: right before docker run.
_ro_watch() {
  local f i n rc=0
  local -a t=()
  local -A watched=()
  for f in ${_ro_snap_src[@]+"${_ro_snap_src[@]}"} ${_copied_files[@]+"${!_copied_files[@]}"}; do watched[$f]=1; done
  for f in ${launcher_ro_files[@]+"${launcher_ro_files[@]}"}; do
    [[ -z "${watched[$f]:-}" ]] || continue
    watched[$f]=1; _ro_watch_f+=("$f")
  done
  for f in ${launcher_ro_dirs[@]+"${launcher_ro_dirs[@]}"}; do
    [[ -z "${watched[$f]:-}" && -d "$f" && ! -L "$f" ]] || continue
    watched[$f]=1; _ro_watch_d+=("$f")
  done
  (( ${#_ro_watch_f[@]} + ${#_ro_watch_d[@]} )) || return 0
  [[ -n "$_ro_snap_dir" ]] || _ro_snap_dir="$(mktemp -d "${TMPDIR:-/tmp}/ai-containers-ro.XXXXXX" 2>/dev/null)" || _ro_snap_dir=""
  read -r -a t <<< "$(_timeout_prefix 10) "
  if [[ -n "$_ro_snap_dir" ]]; then
    ( cd / && exec ${t[@]+"${t[@]}"} "${BASH:-bash}" -c "$_ro_watch_prog" _ keep "$_ro_snap_dir" "$_launcher_stat_gnu" "${#_ro_watch_f[@]}" \
        ${_ro_watch_f[@]+"${_ro_watch_f[@]}"} ${_ro_watch_d[@]+"${_ro_watch_d[@]}"} ) >/dev/null 2>&1 || rc=$?
  else rc=1; fi
  for i in ${_ro_watch_d[@]+"${!_ro_watch_d[@]}"}; do
    f="${_ro_watch_d[i]}"
    (( rc == 0 )) && [[ "${_ro_links_check[$f]:-}" == hooks ]] || continue
    for n in "${git_hook_names[@]}"; do
      [[ -f "$f/$n" && -x "$f/$n" ]] || continue
      ${t[@]+"${t[@]}"} head -c 1048577 -- "$f/$n" > "$_ro_snap_dir/h$i.$n" 2>/dev/null || rc=1
    done
  done
  (( rc != 0 )) || return 0
  _ro_watch_f=(); _ro_watch_d=()
  printf 'WARNING: what the container has read-only could not be kept as it is now (in %s), so nothing\n' "$(_term "${TMPDIR:-/tmp}")" >&2
  printf '         is said after the session if the host replaced some of it and the container then wrote it.\n' >&2
}
# _made_by_docker <path>: whether an empty folder stands there, where a file belongs. Docker makes a
# source that is missing for a -v, and Docker Desktop in WSL for a --mount as well, as root (measured,
# 29.10.2). _made_words <path>...: how they come there and what to do, by where they really are.
_made_by_docker() {
  [[ -d "$1" && ! -L "$1" && -r "$1" ]] || return 1
  [[ -z "$(find "$1/" -mindepth 1 -maxdepth 1 2>/dev/null | head -n 1)" ]]
}
_made_words() {
  local f q="" sure=1
  (( EUID != 0 )) || sure=""
  for f in "$@"; do q+=" $(_q "$f")"; [[ -n "$(find "$f" -prune -user 0 2>/dev/null)" ]] || sure=""; done
  if [[ -n "$sure" ]]; then printf '         Docker made that, as root: the file was not there at the moment when\n' >&2
  else printf '         An empty one is most likely docker'\''s: the file was not there at the moment when\n' >&2; fi
  printf '         docker looked, since another folder stood in that place (docs/security.md says more).\n' >&2
  printf '         git may not run there now.\n' >&2
  printf 'WARNING: once that is removed, git goes by the config and the hooks beside it again. If a container\n' >&2
  printf '         could write there, read them first. Then, when no container uses that repository, this\n' >&2
  printf '         removes what is empty and nothing else:\n' >&2
  printf '           rmdir%s\n' "$q" >&2
}
# _made_plain <git directory> <name>: at a launch, says that of the one there, if it is such a folder
# and removing it is all there is to do. Not in a linked worktree's directory, where git has ../.. in
# commondir and reads the config beside it once there is none, which an agent can have written; there,
# among refs, and under a read-only overlay _cd_way_out knows better.
_made_plain() {
  local _mp_d="" _mp_ro=0
  _made_by_docker "$1/$2" && _cd_bash _mp_d "$1" && [[ -n "$_mp_d" ]] || return 1
  ! _cd_wt_loc "$_mp_d" && ! _cd_refs_loc "$_mp_d" || return 1
  _cd_under_ro "$_mp_d" || _mp_ro=$?
  (( _mp_ro != 0 )) || return 1
  _made_words "$_mp_d/$2"
}
# _ro_made_say: when the container has ended: each source that was a file at the launch, or was no
# folder right before docker run (_bound_files, by _binds_sure), and is an empty folder now, in one
# word. By its path, on purpose: where another repository stood in this one's place, the folder is
# in that one. A link that is gone by now is missed.
_ro_made_say() {
  local f d
  local -a made=() plain=() wt=()
  local -A seen=()
  for f in ${launcher_ro_files[@]+"${launcher_ro_files[@]}"} ${_bound_files[@]+"${_bound_files[@]}"}; do
    [[ "$f" != */hooks ]] && _made_by_docker "$f" || continue
    d=""; _cd_bash d "$f" && [[ -n "$d" && -z "${seen[$d]:-}" ]] || continue
    seen[$d]=1; made+=("$d")
  done
  (( ${#made[@]} )) || return 0
  printf 'WARNING: a folder stands now where a file was when this container was launched:\n' >&2
  for f in "${made[@]:0:20}"; do printf '         %s\n' "$(_term "$f")" >&2; done
  (( ${#made[@]} <= 20 )) || printf '         and %s more\n' "$(( ${#made[@]} - 20 ))" >&2
  for f in "${made[@]:0:20}"; do
    if [[ "$f" == */commondir ]] && _cd_wt_loc "${f%/*}"; then wt+=("${f%/*}"); else plain+=("$f"); fi
  done
  (( ${#plain[@]} == 0 )) || _made_words "${plain[@]}"
  for f in ${wt[@]+"${wt[@]:0:3}"}; do _cd_way_out "$f"; done
}
# _ro_watch_say: when the container has ended.
_ro_watch_say() {
  local e f i n k short="" w to
  local -a t=() other=() run=() away=() rep=() look=() goes=()
  (( ${#_ro_watch_f[@]} + ${#_ro_watch_d[@]} )) || return 0
  read -r -a t <<< "$(_timeout_prefix 10) "
  # Reads that are cut off signal this process, which is to go on here.
  trap 'short=1' USR1
  mapfile -d '' -t other < <(cd / && ${t[@]+"${t[@]}"} "${BASH:-bash}" -c "$_ro_watch_prog" _ look "$_ro_snap_dir" "$_launcher_stat_gnu" "${#_ro_watch_f[@]}" \
    ${_ro_watch_f[@]+"${_ro_watch_f[@]}"} ${_ro_watch_d[@]+"${_ro_watch_d[@]}"} 2>/dev/null || printf '=\0')
  for e in ${other[@]+"${other[@]}"}; do
    if [[ "$e" == = ]]; then short=1; continue; fi
    if [[ "$e" == d* ]]; then
      i="${e#d}"; f="${_ro_watch_d[i]}"
      [[ -e "$f" || -L "$f" ]] || continue
      if [[ "${_ro_links_check[$f]:-}" != hooks ]]; then rep+=("$(_term "$f")"); continue; fi
      k=""; if [[ -L "$f" ]]; then k="a link now"; fi
      for n in "${git_hook_names[@]}"; do
        _hook_runs "$f/$n" || continue
        if [[ ! -L "$f/$n" && -f "$_ro_snap_dir/h$i.$n" ]] && ${t[@]+"${t[@]}"} cmp -s "$_ro_snap_dir/h$i.$n" "$f/$n" 2>/dev/null; then continue; fi
        k+="${k:+, }$n"
      done
      [[ -z "$k" ]] || { run+=("$(_term "$f") ($k)"); look+=("ls -l $(_q "$f")"); }
      continue
    fi
    f="${_ro_watch_f[e]}" w="$_ro_snap_dir/w$e"
    [[ -e "$f" || -L "$f" ]] || continue
    if _made_by_docker "$f"; then continue; fi            # _ro_made_say has named it
    if [[ "${f##*/}" == config || "${f##*/}" == config.worktree ]]; then
      if [[ -L "$f" || ! -f "$f" ]]; then run+=("$(_term "$f") (a link, or no file any more)"); look+=("ls -ld $(_q "$f")"); continue; fi
      k="" to=""; _git_set_new "$w" "$f" k to
      [[ -z "$to" ]] || goes+=("$(_term "$f") ($(_term "$to"))" "cat -v $(_q "$f")")
      [[ -z "$k" ]] || { run+=("$(_term "$f") ($(_term "$k"))"); look+=("cat -v $(_q "$f")"); }
    else
      if [[ -L "$f" ]]; then _readlink_exact k "$f" 2>/dev/null || k=""; k="a link to $k"
      else k="$(${t[@]+"${t[@]}"} head -c 300 -- "$f" 2>/dev/null | tr -d '\0')" || k=""; fi
      away+=("$(_term "$f") ($(_term "$k"))")
    fi
  done
  trap 'exit 1' USR1
  if (( ${#run[@]} )); then
    printf 'WARNING: while the container ran, git'\''s settings or hooks changed in a repository that it could\n' >&2
    printf '         otherwise not change them in, and your host'\''s git now runs what it did not run before:\n' >&2
    for e in "${run[@]:0:20}"; do printf '           %s\n' "$e" >&2; done
    if (( ${#run[@]} > 20 )); then printf '           … and %d more\n' "$(( ${#run[@]} - 20 ))" >&2; fi
    printf '         When git on your computer writes its settings, or a program there makes hooks/ anew, the\n' >&2
    printf '         container'\''s read-only mount goes with the old one. So this can be your own change, or the\n' >&2
    printf '         container'\''s. Look at it before you run git there or open it in an editor:\n' >&2
    for e in "${look[@]:0:20}"; do printf '           %s\n' "$e" >&2; done
  fi
  if (( ${#goes[@]} )); then
    printf 'WARNING: while the container ran, settings changed that say where git here fetches from and pushes\n' >&2
    printf '         to, or by which way and login; it goes by them from now on:\n' >&2
    for (( i = 0; i < ${#goes[@]} && i < 40; i += 2 )); do printf '           %s\n' "${goes[i]}" >&2; done
    if (( ${#goes[@]} > 40 )); then printf '           … and %d more\n' "$(( ${#goes[@]} / 2 - 20 ))" >&2; fi
    printf '         That is as it should be if you did it (git remote add). If not, the container did, and your\n' >&2
    printf '         next push would go to its address. Look before you fetch or push there:\n' >&2
    for (( i = 1; i < ${#goes[@]} && i < 40; i += 2 )); do printf '           %s\n' "${goes[i]}" >&2; done
  fi
  if (( ${#away[@]} )); then
    printf 'WARNING: while the container ran, a file changed that says where git finds a repository, and your\n' >&2
    printf '         host'\''s git goes by it. It says now:\n' >&2
    for e in "${away[@]:0:20}"; do printf '           %s\n' "$e" >&2; done
    if (( ${#away[@]} > 20 )); then printf '           … and %d more\n' "$(( ${#away[@]} - 20 ))" >&2; fi
    printf '         If that was not you (git worktree move or repair), run no git there before it is as it was.\n' >&2
  fi
  if (( ${#rep[@]} )); then
    printf 'WARNING: while the container ran, these folders were replaced on your computer, and with that the\n' >&2
    printf '         mounts over them ended, so the container could write what your computer runs or reads there:\n' >&2
    for e in "${rep[@]:0:20}"; do printf '           %s\n' "$e" >&2; done
    if (( ${#rep[@]} > 20 )); then printf '           … and %d more\n' "$(( ${#rep[@]} - 20 ))" >&2; fi
    printf '         Look at what is in them, or make them anew, before you use them.\n' >&2
  fi
  if [[ -n "$short" ]]; then
    printf 'WARNING: it could not all be checked whether git'\''s settings and hooks are as they were before the\n' >&2
    printf '         session. Look at .git/config and .git/hooks before you run git in what the container had.\n' >&2
  fi
  return 0
}

# _git_seq_exec <git dir> <out-var> [<sum-var>]: what a rebase, a cherry-pick or
# revert of several commits, or a git am stopped in this git directory would run
# or write when it is continued, as words to print, or nothing; and, with a
# third argument, a checksum of the files those words are about. Its state is
# files under .git that stay writable, since a rebase inside the container
# needs them, and nothing under .git shows in `git status`:
# - a rebase's todo (rebase-merge/git-rebase-todo): `git rebase --continue` on
#   the host runs every `exec` (or `x`) line of it, while `git status` shows
#   the next two lines only. A session that left a rebase stopped, an exec
#   placed third, had the host run it, and nothing named it (feature-gaps
#   review GAP-15). Counted as git reads a line: blanks, the command, then a
#   blank or the end. sequencer/todo is read the same, though git refuses an
#   exec there.
# - the merge strategy (rebase-merge/strategy; `strategy` in sequencer/opts):
#   one that is not git's own is run as the program git-merge-<name>, and a
#   name with a / in it is a path from the checkout: `../../x`, beside a
#   directory named git-merge-.., ran ./x at `git rebase --continue` with no
#   exec line anywhere (measured, git 2.53, while fixing GAP-15). Any name but
#   the six git ships is named.
# - a git am's saved options for git apply (rebase-apply/apply-opt, which a
#   rebase with --apply keeps too): `--build-fake-ancestor=<path>` there had
#   `git am --continue` write an index over the file it names, any file of
#   yours (review of the GAP-15 fix, A2; measured, git 2.53). Any option but
#   the few that only say how a patch is matched is named: --reject too, which
#   writes .rej files, and --directory, --include and --exclude, so your own
#   git am with one of those, stopped, is named at each launch.
# A file, or its directory, that is a link or no regular file is named as not
# read; a read cut off is the launch's to refuse, like any other (_rd_run).
_git_seq_re=$'^[ \t]*(exec|x)([ \t\r]|$)'
_git_seq_exec() {
  local -n _gs_o=$2
  local LC_ALL=C _gs_g="$1" _gs_d _gs_t _gs_n _gs_w _gs_s _gs_sum="" _gs_c
  local _gs_ao="^( *'(--whitespace=[a-z-]+|-C[0-9]+|-p[0-9]+|--ignore-whitespace|--ignore-space-change)')* *\$"
  _gs_o=""
  for _gs_d in rebase-merge sequencer rebase-apply; do
    [[ -e "$_gs_g/$_gs_d" || -L "$_gs_g/$_gs_d" ]] || continue
    if [[ -L "$_gs_g/$_gs_d" || ! -d "$_gs_g/$_gs_d" ]]; then
      _gs_o+="${_gs_o:+; }$_gs_d, a link or no directory: not read"; continue
    fi
    if [[ "$_gs_d" != rebase-apply ]]; then
      _gs_t="$_gs_d/git-rebase-todo"; [[ "$_gs_d" == rebase-merge ]] || _gs_t="$_gs_d/todo"
      _gs_w=""
      if [[ ! -e "$_gs_g/$_gs_t" && ! -L "$_gs_g/$_gs_t" ]]; then :
      elif [[ -L "$_gs_g/$_gs_t" || ! -f "$_gs_g/$_gs_t" ]]; then _gs_w="$_gs_t, a link or no regular file: not read"
      else
        # grep's status is 1 where no line matches; its count says so.
        _gs_n="$(_rd_run "$_gs_g/$_gs_t" grep -a -c -E -- "$_git_seq_re" "$_gs_g/$_gs_t" 2>/dev/null)" || true
        if [[ ! "$_gs_n" =~ ^[0-9]+$ ]]; then _gs_w="$_gs_t: not read"
        elif (( 10#$_gs_n == 1 )); then _gs_w="$_gs_t: 1 exec line"
        elif (( 10#$_gs_n > 1 )); then _gs_w="$_gs_t: $_gs_n exec lines"; fi
        if [[ -n "$_gs_w" && -n "${3:-}" ]]; then _git_seq_sum "$_gs_g/$_gs_t"; _gs_sum+="$_gs_c "; fi
      fi
      [[ -z "$_gs_w" ]] || _gs_o+="${_gs_o:+; }$_gs_w"
    fi
    # The strategy: a rebase's in a file of its own, a cherry-pick's or a
    # revert's among its options, which git reads as a config file. And what
    # git am hands git apply.
    case "$_gs_d" in
      rebase-merge) _gs_t="$_gs_d/strategy" ;;
      sequencer) _gs_t="$_gs_d/opts" ;;
      *) _gs_t="$_gs_d/apply-opt" ;;
    esac
    _gs_w=""; _gs_s=""
    if [[ ! -e "$_gs_g/$_gs_t" && ! -L "$_gs_g/$_gs_t" ]]; then continue
    elif [[ -L "$_gs_g/$_gs_t" || ! -f "$_gs_g/$_gs_t" ]]; then _gs_w="$_gs_t, a link or no regular file: not read"
    elif [[ "$_gs_d" == sequencer ]]; then
      if ! _git_usable; then _gs_w="$_gs_t: not read, git does not run on this host"
      else _git_config_get _gs_s "$_gs_g/$_gs_t" options.strategy || _gs_s=""; fi
    else
      # More than a name's or a few options' worth, or a NUL in it, is neither.
      if IFS= read -r -d '' _gs_s < <(_rd 4097 "$_gs_g/$_gs_t" 2>/dev/null) || (( ${#_gs_s} > 4096 )); then _gs_s="?"; fi
      while [[ "$_gs_s" == *[$'\r\n'] ]]; do _gs_s="${_gs_s%?}"; done
    fi
    if [[ -n "$_gs_w" ]]; then :
    elif [[ "$_gs_d" == rebase-apply ]]; then
      [[ "$_gs_s" =~ $_gs_ao ]] || _gs_w="$_gs_t: options for git apply that are not known to write nothing"
    else
      case "$_gs_s" in
        ''|ort|recursive|resolve|octopus|ours|subtree) ;;
        *) _gs_w="$_gs_t: a merge strategy that is not git's own, which git runs as a program" ;;
      esac
    fi
    [[ -n "$_gs_w" ]] || continue
    _gs_o+="${_gs_o:+; }$_gs_w"
    if [[ -n "${3:-}" ]]; then _git_seq_sum "$_gs_g/$_gs_t"; _gs_sum+="$_gs_c "; fi
  done
  if [[ -n "${3:-}" ]]; then printf -v "$3" '%s' "$_gs_sum"; fi
  return 0
}
# _git_seq_sum <file>: in _gs_c, a SHA-256 of what the file holds, for telling
# whether a session changed it. Not a CRC: a todo with one exec line swapped
# and four bytes of a comment adjusted had the same cksum, and was taken for
# unchanged (re-review of the GAP-15 fix, C2). One that cannot be taken (a
# link, no regular file, no digest tool on this host, a read cut off) is a
# value no other is equal to, so the file counts as changed.
_git_seq_sum() {
  _gs_c=""
  if [[ -f "$1" && ! -L "$1" ]]; then
    _gs_c="$(_rd_run "$1" cat -- "$1" 2>/dev/null | ai_containers_sha256 2>/dev/null)" || _gs_c=""
  fi
  [[ "$_gs_c" =~ ^[0-9a-f]{64}$ ]] || _gs_c="?$BASHPID.$SECONDS.$RANDOM$RANDOM"
}
# What a launch said of each git directory it protects (_git_seq_exec's words
# and the digest of the files they are about): when the container exits, one
# that is as it was is not named again. Your own `git rebase -x "make test"`,
# stopped, was named twice a launch otherwise (review of the GAP-15 fix, A3).
declare -A _git_seq_seen=()
# _git_seq_warn <when> <record>...: the WARNING for them, twenty named.
_git_seq_warn() {
  local when="$1" rec; shift
  (( $# )) || return 0
  printf 'WARNING: a rebase, a cherry-pick or a git am is stopped in these git directories%s.\n' "$when" >&2
  printf '         Continuing it on your host (git rebase --continue, git am --continue) acts on what its\n' >&2
  printf '         files under .git say, which the agent can write: it runs every exec line of a rebase'\''s\n' >&2
  printf '         todo, of which git status shows the next two lines only, and a merge strategy that is\n' >&2
  printf '         not git'\''s own; and git am hands git apply its saved options, one of which writes a file:\n' >&2
  for rec in "${@:1:20}"; do printf '           %s\n' "$rec" >&2; done
  if (( $# > 20 )); then printf '           … and %d more\n' "$(( $# - 20 ))" >&2; fi
  printf '         Read them before you continue (git rebase --edit-todo shows the todo), or abort\n' >&2
  printf '         (git rebase --abort, git cherry-pick --abort, git am --abort).\n' >&2
}

# Links in a git directory. git writes many of its files by opening them by name: FETCH_HEAD at
# every fetch and pull, COMMIT_EDITMSG, MERGE_MSG and SQUASH_MSG, the logs of HEAD and of each
# branch; and a new index, packed-refs or shallow it puts where a link there leads. So where a
# session leaves a link in the place of one, the host's git empties a file of yours, or makes one,
# and what it writes there can be the agent's: a fetch writes the names of the server's branches,
# and one that was a line of shell ran from a profile (tried with git 2.34 to 2.98). No mount closes
# that: git gives index its new content by a rename, which a mount refuses, and any branch has a log.
# git itself makes no link there, but for a HEAD that names a branch (core.preferSymlinkRefs);
# git-new-workdir, `repo` and people do. So a launch names once what it finds, and the check after
# the session what was not there before. Pipes and devices with them: git would read from one what
# the agent writes, or wait for it for ever.
#
# _git_lnk_of <path>: sets _gu_dir, the outermost git directory of _git_lnk_own that has it, or is
# it. 1 where none does.
_gu_dir=""
_git_lnk_of() {
  local d="$1"
  _gu_dir=""
  while [[ -n "$d" ]]; do
    [[ -z "${_git_lnk_own[$d]:-}" ]] || _gu_dir="$d"
    d="${d%/*}"
  done
  [[ -n "$_gu_dir" ]]
}
# _git_links_prog, in one process that can be ended: for each git directory a record `=<path>`, then
# the way to each link, pipe and device in it, from there (./…), and to each folder that cannot be
# listed, `.` for itself, so that none hides in it; `!` where a search failed or found more than
# 500, a limit for each, so that one full of links hides none in another; `+` at the end.
#   Each is searched whole, by itself, but for
# - the folders of its loose objects, objects/<xx>, and those of git-lfs, lfs/objects/<xx>/<yy>: git
#   puts files into them that nobody reads for their names, and there can be 65,000 of them (58 s
#   for one repository on a Mac). As folders alone, so a link in the place of one is seen, and at
#   these places alone, since an agent can make a git directory at lib/objects/ab;
# - hooks/, which the launch judges, and where git writes nothing;
# - the other git directories in it, which have a search of their own;
# - in one that is no .git (a bare repository, .bare beside its worktrees), the checkouts, whose
#   links are nobody's business here: a folder with a .git in it that has no name git uses itself,
#   or an agent could hide logs/ by a .git in it.
# shellcheck disable=SC2016  # expanded by the bash that runs it
_git_links_prog='
  export LC_ALL=C; shopt -s nullglob dotglob
  leave() { local x="${1//\\/\\\\}"; x="${x//\*/\\*}"; x="${x//\?/\\?}"; skip+=(-o -path "${x//\[/\\[}"); }
  checkouts() {
    local e
    (( ++n <= 500 )) || return 0
    for e in "$1"/*; do
      [[ -d "$e" && ! -L "$e" ]] || continue
      case "${e,,}" in ./logs|./refs|./objects|./info|./modules|./worktrees|./lfs|./hooks|./rebase-merge|./rebase-apply|./sequencer|./rr-cache|./reftable|./annex|./svn) continue ;; esac
      if [[ -e "$e/.git" || -L "$e/.git" ]]; then leave "$e"; else checkouts "$e"; fi
    done
  }
  some() {  # [unlistable]: of what comes in, the first 500, or those of the folders that cannot be listed
    local d i=0
    while IFS= read -r -d "" d; do
      [[ -z "${1:-}" || ! -r "$d" || ! -x "$d" ]] || continue
      (( ++i <= 500 )) || { printf "!\0"; break; }
      printf "%s\0" "$d"
    done
  }
  for g; do
    printf "=%s\0" "$g"
    cd -- "$g" 2>/dev/null || { [[ ! -d "$g" ]] || printf ".\0"; continue; }
    skip=() n=0
    for o; do [[ "$o" != "$g"/* ]] || leave "./${o#"$g"/}"; done
    [[ "$g/" == */.git/* ]] || checkouts .
    but=(-type d \( -path "./objects/[0-9a-f][0-9a-f]" -o -path "./lfs/objects/[0-9a-f][0-9a-f]/[0-9a-f][0-9a-f]" -o -path ./hooks "${skip[@]}" \) -prune)
    find . "${but[@]}" -o \( -type l -o -type p -o -type b -o -type c \) -print0 2>/dev/null | some; rc=${PIPESTATUS[0]}
    # Not 0: a folder that could not be listed, or one that went meanwhile, or 500 were enough.
    if (( rc > 0 )); then find . "${but[@]}" -o -type d -print0 2>/dev/null | some unlistable; fi
  done
  printf "+\0"
'
# _git_links_in <paths-out> <identities-out> <seconds> <git dir>...: what _git_links_prog finds in
# them. The identity is the inode and the time of the last change to it, which nobody can set: a
# link that takes the place of another is another. 1 where the search did not see all.
_git_links_in() {
  local -n _gl_f=$1 _gl_i=$2
  local LC_ALL=C f t g="" rc=1
  local -a ft=() got=() dirs=() fmt=(-f '%i %.9Fc')
  read -r -a ft <<< "$(_timeout_prefix "$3") "
  shift 3
  _gl_f=(); _gl_i=()
  for f; do if [[ -d "$f" && ! -L "$f" ]]; then dirs+=("$f"); fi; done
  (( ${#dirs[@]} )) || return 0
  mapfile -d '' -t got < <(cd / && exec ${ft[@]+"${ft[@]}"} "${BASH:-bash}" -c "$_git_links_prog" _ "${dirs[@]}" 2>/dev/null)
  if (( ${#got[@]} )) && [[ "${got[-1]}" == + ]]; then rc=0; fi
  for f in ${got[@]+"${got[@]}"}; do
    case "$f" in
      =*) g="${f#=}"; continue ;;
      !) rc=1; continue ;;
      +) break ;;
      .) f="$g" ;;
      *) f="$g/${f#./}" ;;
    esac
    if [[ "${f##*/}" == HEAD && -L "$f" ]] && _readlink_exact t "$f" && [[ "$t" == refs/* && "/$t/" != */../* ]]; then continue; fi
    _gl_f+=("$f")
  done
  (( ${#_gl_f[@]} )) || return "$rc"
  if (( _launcher_stat_gnu )); then fmt=(-c '%i %.9Z'); fi
  mapfile -t _gl_i < <(cd / && printf '%s\0' "${_gl_f[@]}" | LC_ALL=C xargs -0 stat "${fmt[@]}" -- 2>/dev/null || true)
  # One that went meanwhile has no line, and then nobody knows whose the others are.
  if (( ${#_gl_i[@]} != ${#_gl_f[@]} )); then _gl_i=("${_gl_f[@]/*/?}"); fi
  return "$rc"
}
# _git_links_text <out> <path>...: by the outermost git directory, what is to be said of the paths
# in it: five of them, those that lie right in it first, and how many more there are.
_git_links_text() {
  local -n _gx_o=$1
  local f t pass
  local -A many=()
  shift
  for pass in near far; do
    for f; do
      _git_lnk_of "$f" || continue
      if [[ "$f" == "$_gu_dir" || "${f%/*}" == "$_gu_dir" ]]; then t=near; else t=far; fi
      [[ "$t" == "$pass" ]] || continue
      many[$_gu_dir]=$(( ${many[$_gu_dir]:-0} + 1 ))
      (( ${many[$_gu_dir]} <= 5 )) || continue
      t="$(_term "${f#"$_gu_dir"/}")"
      if [[ "$f" == "$_gu_dir" ]]; then t="it cannot be listed itself"
      elif [[ -L "$f" ]]; then t+=" -> $(_term "$(readlink -- "$f" 2>/dev/null | head -c 200)")"
      elif [[ -p "$f" ]]; then t+=", a pipe"
      elif [[ -d "$f" ]]; then t+=", which cannot be listed"
      else t+=", a device"; fi
      _gx_o[$_gu_dir]+="${_gx_o[$_gu_dir]:+, }$t"
    done
  done
  for f in ${many[@]+"${!many[@]}"}; do
    if (( ${many[$f]} > 5 )); then _gx_o[$f]+=", and $(( ${many[$f]} - 5 )) more"; fi
  done
}
# _git_links_look <git dir>...: the command that shows all of them, which runs nothing.
_git_links_look() {
  local g
  printf '           find' >&2
  for g in "${@:1:20}"; do printf ' %s' "$(_q "$g")" >&2; done
  printf ' -type l -exec ls -ldq {} +\n' >&2
}
# _git_links_launch <git dir>...: what is there as the session begins, kept for the check after it,
# and named once: by a digest of what there is, in the record of what was reported, so that one
# which a session left while its launcher was killed is named by the next launch.
_git_links_launch() {
  local g f i k id LC_ALL=C
  local -a hit=() ids=() dirs=() rec=()
  local -A txt=() sum=()
  (( $# )) || return 0
  for g; do _git_lnk_own[$g]=1; done
  if ! _git_links_in hit ids 10 "${!_git_lnk_own[@]}"; then
    printf 'WARNING: the git directories in the writable mounts could not all be searched for links that git\n' >&2
    printf '         would write through (10 s, or more than 500 in one). So the check after the session can\n' >&2
    printf '         name some that were there before it.\n' >&2
  fi
  for i in ${hit[@]+"${!hit[@]}"}; do
    f="${hit[i]}"
    [[ -z "${_git_lnk_seen[$f]:-}" ]] || continue
    _git_lnk_seen[$f]="${ids[i]}"
    if _git_lnk_of "$f"; then sum[$_gu_dir]+="$f ${ids[i]}"$'\n'; fi
  done
  for g; do
    [[ -n "${sum[$g]:-}" ]] || continue
    k="$(printf '%s' "${sum[$g]}" | sort | ai_containers_sha256 2>/dev/null)" || k=""
    id="$(_git_ident "$g")"; sum[$g]=""; k="${k:0:16}"
    if [[ -n "$k" ]] && _git_reported "$g" "links-$k" "$id"; then continue; fi
    dirs+=("$g"); rec+=("$k" "$id")
  done
  (( ${#dirs[@]} )) || return 0
  _git_links_text txt "${hit[@]}"
  printf 'NOTE: links, pipes or devices are in these git directories, where git makes none itself:\n' >&2
  for g in "${dirs[@]:0:20}"; do printf '           %s (%s)\n' "$(_term "$g")" "${txt[$g]}" >&2; done
  if (( ${#dirs[@]} > 20 )); then printf '           … and %d more\n' "$(( ${#dirs[@]} - 20 ))" >&2; fi
  printf '      git on your computer writes through a link into what it leads to: a git fetch or pull empties\n' >&2
  printf '      the file behind FETCH_HEAD. If you made them (git-new-workdir and repo do), all is well. If\n' >&2
  printf '      not, run no git there before they are gone. To see them all, and where they lead:\n' >&2
  _git_links_look "${dirs[@]}"
  printf '      This is said once.\n' >&2
  for (( i = 0; i < ${#dirs[@]}; i++ )); do
    if [[ -n "${rec[2 * i]}" ]]; then _git_report_record "${dirs[i]}" "links-${rec[2 * i]}" "${rec[2 * i + 1]}"; fi
  done
}
# _git_links_left <seconds> <git dir that the session made>...: after the session, the WARNING for
# what was not there when it began, in those the launch protects too. Last of the checks and with a
# time of its own, so that a .git with very many folders takes none from the search for repositories
# that the session made.
_git_links_left() {
  local i f secs="$1" short=""
  local -a hit=() ids=() left=() dirs=()
  local -A txt=()
  shift
  for f; do if [[ -d "$f" && ! -L "$f" ]]; then _git_lnk_own[$f]=1; fi; done
  (( ${#_git_lnk_own[@]} )) || return 0
  if (( secs > 10 )); then secs=10; fi
  if (( secs <= 0 )) || ! _git_links_in hit ids "$secs" "${!_git_lnk_own[@]}"; then short=1; fi
  for i in ${hit[@]+"${!hit[@]}"}; do
    f="${hit[i]}"
    if [[ "${ids[i]}" == \? || "${_git_lnk_seen[$f]:-}" != "${ids[i]}" ]]; then left+=("$f"); fi
  done
  if (( ${#left[@]} )); then
    _git_links_text txt "${left[@]}"; dirs=("${!txt[@]}")
    printf 'WARNING: the session left links, pipes or devices in these git directories, where git makes\n' >&2
    printf '         none itself:\n' >&2
    for f in "${dirs[@]:0:20}"; do printf '           %s (%s)\n' "$(_term "$f")" "${txt[$f]}" >&2; done
    if (( ${#dirs[@]} > 20 )); then printf '           … and %d more\n' "$(( ${#dirs[@]} - 20 ))" >&2; fi
    printf '         git on your computer writes through a link into what it leads to: a git fetch or pull\n' >&2
    printf '         empties the file behind FETCH_HEAD, and writes names into it that the agent can have\n' >&2
    printf '         chosen. So run no git there, and open it in no editor, which fetches by itself, before\n' >&2
    printf '         they are gone. To see them all, and where they lead:\n' >&2
    _git_links_look "${dirs[@]}"
    printf '         Remove each that is not yours (rm). If git ran there meanwhile, look at those files too.\n' >&2
  fi
  if [[ -n "$short" ]]; then
    printf 'WARNING: the git directories in the writable mounts could not all be searched for links that the\n' >&2
    printf '         session left there and git would write through (10 s, or more than 500 in one). Run no git\n' >&2
    printf '         there before you have looked: find <the git directory> -type l\n' >&2
  fi
}

# _git_after_session: the launch scan runs once, so a git directory the agent
# makes during the session is protected only by the next launch, and the host's
# git would run what it holds before then (GAP-12). When the container exits,
# the writable mounts the launch scanned are scanned again, and named in a
# WARNING: every new git directory that makes git run something (_git_runs) or
# cannot be listed, and every new .git file or link, which can send git to
# another directory. A plain `git init` or clone holds nothing git runs. "New"
# is by identity (_git_ident), so a .git link repointed is new.
#   Each mount is scanned in a subshell of its own, since git_dirs_in refuses by
# exiting; that, a scan stopped past SANDBOX_GIT_MAX, a bounded read cut off
# (which signals this process), or the deadline (AI_CONTAINERS_RESCAN_SECONDS,
# 30 s) is said to have cut the search short — never a refusal: the container
# has already run. Index reads start afresh: the index stays writable, and a
# gitlink added in the session leads where the launch never looked (review of
# 7121741). Only on a normal return from docker run. What lies below a
# node_modules, a vendor, a .venv or a target is searched as little as at the
# launch.
_git_after_session() {
  (( ${#_git_scan_srcs[@]} )) || return 0
  local _gas_cut="" i rec
  local -a recs=() run=() away=() seq=() leg=() newd=() shut=()
  local -A named=() seqnamed=() legnamed=()
  trap '_gas_cut=1' USR1
  mapfile -d '' -t recs < <(
    exec 2>/dev/null
    # What git_dirs_in reads of the launch's own state: the writable binds, the
    # bound, and the agent's identity, without which a directory it cannot reach
    # was taken for one it could, and named as made in the session (GIT-99).
    bsrc=(${_git_bsrc[@]+"${_git_bsrc[@]}"}); uid="$_git_uid" gid="$_git_gid"
    gitmax="${SANDBOX_GIT_MAX:-200}"; _rd_errfd=""
    # A read cut off here only says the search was cut short, so it gets the
    # first bound: the longer one would lengthen a scan after the session.
    _rd_long_secs="$_rd_secs"
    lim="${AI_CONTAINERS_RESCAN_SECONDS:-30}"; [[ "$lim" =~ ^[0-9]{1,6}$ ]] || lim=30
    deadline=$(( SECONDS + 10#$lim ))
    for si in "${!_git_scan_srcs[@]}"; do
      src="${_git_scan_srcs[si]}"; _gdi_dst="${_git_scan_dsts[si]:-}"
      if (( SECONDS >= deadline )); then printf 'C\0\0\0'; break; fi
      [[ -d "$src" ]] || continue
      (
        _gir_cache=(); _gir_tmp=""; trap 'rm -rf "${_gir_tmp:-}"' EXIT
        gdirs=(); gfiles=(); glinks=(); gunr=(); _gdi_over=(); _gdi_nowt=()
        declare -A _gdi_wt_read=() _gdi_nowt_gone=()
        git_dirs_in gdirs gfiles glinks gunr "$src" || true
        if (( ${#_gdi_over[@]} )); then printf 'C\0\0\0'; fi
        # A rebase the session left stopped, in any git directory, one that was
        # stopped at launch too if the session changed what it would run (GAP-15).
        for f in ${gdirs[@]+"${gdirs[@]}"}; do
          if (( SECONDS >= deadline )); then printf 'C\0\0\0'; exit 0; fi
          q=""; qs=""; _git_seq_exec "$f" q qs || true
          # Not one the launch named that is as it was (A3).
          if [[ -n "$q" && "${_git_seq_seen[$f]-}" != "$q|$qs" ]]; then printf 'Q\0%s\0%s\0' "$f" "$q"; fi
        done
        for f in ${gdirs[@]+"${gdirs[@]}"} ${gunr[@]+"${gunr[@]}"} ${gfiles[@]+"${gfiles[@]}"} ${glinks[@]+"${glinks[@]}"}; do
          if (( SECONDS >= deadline )); then printf 'C\0\0\0'; exit 0; fi
          [[ "${_git_launch_seen[$f]:-}" != "$(_git_ident "$f")" ]] || continue
          if [[ -L "$f" ]]; then printf 'A\0%s\0%s\0' "$f" "a link"
          elif [[ -f "$f" ]]; then printf 'A\0%s\0%s\0' "$f" "a .git file"
          elif [[ ! -r "$f" || ! -x "$f" ]]; then printf 'R\0%s\0%s\0' "$f" "cannot be listed, so it was not checked"; printf 'N\0%s\0\0' "$f"
          else
            k=""; h=""; _git_runs "$f" k h || true
            # Where git does not run no key is read, so every new one is named
            # (re-review of the GIT-24 fix).
            if ! _git_usable; then k="${k:-not read, git does not run on this host}"; fi
            if [[ -n "$k$h" ]]; then printf 'R\0%s\0%s\0' "$f" "${k:+config: $k}${k:+${h:+; }}${h:+hooks: $h}"; fi
            # A remote in a file, in a git directory the session made (GAP-31).
            k=""; if _git_legacy_list "$f" k; then printf 'L\0%s\0%s\0' "$f" "$k"; fi
            printf 'N\0%s\0\0' "$f"
          fi
        done
        exit 0
      ) || printf 'C\0\0\0'
    done
    # …and in one the launch protected, which holds neither directory
    # read-only: those the launch did not see.
    for w in ${_git_legacy_dirs[@]+"${_git_legacy_dirs[@]}"}; do
      if (( SECONDS >= deadline )); then printf 'C\0\0\0'; break; fi
      [[ -d "$w/remotes" || -d "$w/branches" ]] || continue
      k=""; if _git_legacy_list "$w" k new; then printf 'L\0%s\0%s\0' "$w" "$k"; fi
    done
    # What the launch named in a writable mount as no git directory, or not
    # there: the scan above does not look under a pruned node_modules, and finds
    # a common directory by content only with a HEAD, which one needs none of
    # (bugs review GIT-63, GIT-65; G168, G169).
    for w in ${_git_watch[@]+"${_git_watch[@]}"}; do
      if (( SECONDS >= deadline )); then printf 'C\0\0\0'; break; fi
      [[ -d "$w" ]] || continue
      if [[ ! -r "$w" || ! -x "$w" ]]; then printf 'R\0%s\0%s\0' "$w" "cannot be listed, so it was not checked"; continue; fi
      _is_common_dir "$w" || _is_git_dir "$w" || continue
      k=""; h=""; _git_runs "$w" k h || true
      # A commondir named it too: git reads its own config then (GIT-69). Both
      # are read, since a .git file may name it as well (review of the fix).
      if [[ -n "${_git_watch_cd[$w]:-}" ]]; then
        k2=""; h2=""; _git_runs "$w" k2 h2 common || true
        [[ -z "$k2" || ", $k, " == *", $k2, "* ]] || k+="${k:+, }$k2"
        [[ -z "$h2" || ", $h, " == *", $h2, "* ]] || h+="${h:+, }$h2"
      fi
      if ! _git_usable; then k="${k:-not read, git does not run on this host}"; fi
      if [[ -n "$k$h" ]]; then printf 'R\0%s\0%s\0' "$w" "${k:+config: $k}${k:+${h:+; }}${h:+hooks: $h}"; fi
    done
    # A repository protected with no placeholder (GIT-73): a commondir made there
    # sends git elsewhere for its config and hooks.
    for w in ${_git_nocd[@]+"${_git_nocd[@]}"}; do
      if (( SECONDS >= deadline )); then printf 'C\0\0\0'; break; fi
      if [[ -e "$w/commondir" || -L "$w/commondir" ]]; then printf 'A\0%s\0%s\0' "$w/commondir" "a commondir, where the launch made none"; fi
    done
    # A folder that the session closed: none of the searches sees what is in it,
    # and git run in it does (mode 311: entered by name, not listed).
    you="$(id -u)"
    for src in "${_git_scan_srcs[@]}"; do
      if (( SECONDS >= deadline )); then printf 'C\0\0\0'; break; fi
      found=(); gunr=(); launcher_dirs_in found gunr "$src" "$uid" "$gid" "$you"
      for f in ${gunr[@]+"${gunr[@]}"}; do
        [[ -n "${_git_closed_seen[$f]:-}" ]] || printf 'U\0%s\0\0' "$f"
      done
    done
  ) || true
  trap 'exit 1' USR1
  for (( i = 0; i + 2 < ${#recs[@]}; i += 3 )); do
    case "${recs[i]}" in
      C) _gas_cut=1 ;;
      L)
        [[ -z "${legnamed[${recs[i+1]}]:-}" ]] || continue; legnamed[${recs[i+1]}]=1
        leg+=("$(_term "${recs[i+1]}") ($(_term "${recs[i+2]}"))") ;;
      N) newd+=("${recs[i+1]}") ;;
      U)
        [[ -z "${named["${recs[i+1]}"]:-}" ]] || continue; named["${recs[i+1]}"]=1
        shut+=("${recs[i+1]}") ;;
      Q)
        [[ -z "${seqnamed[${recs[i+1]}]:-}" ]] || continue; seqnamed[${recs[i+1]}]=1
        seq+=("$(_term "${recs[i+1]}") ($(_term "${recs[i+2]}"))") ;;
      R|A)
        [[ -z "${named[${recs[i+1]}]:-}" ]] || continue; named[${recs[i+1]}]=1
        rec="$(_term "${recs[i+1]}") ($(_term "${recs[i+2]}"))"
        if [[ "${recs[i]}" == R ]]; then run+=("$rec"); else away+=("$rec"); fi ;;
    esac
  done
  if (( ${#run[@]} )); then
    printf 'WARNING: the session made git repositories in a writable mount that this launch did\n' >&2
    printf '         not protect, and your host'\''s git could run what they hold:\n' >&2
    for rec in "${run[@]:0:20}"; do printf '           %s\n' "$rec" >&2; done
    if (( ${#run[@]} > 20 )); then printf '           … and %d more\n' "$(( ${#run[@]} - 20 ))" >&2; fi
    printf '         Review them on the host before you run git there: cat -v <the folder>/config, and what is in\n' >&2
    printf '         its hooks. The next launch keeps containers from changing them, but takes nothing out.\n' >&2
  fi
  if (( ${#away[@]} )); then
    printf 'WARNING: the session made .git files or links in a writable mount; each can send your\n' >&2
    printf '         host'\''s git to another git directory, whose config and hooks it would run:\n' >&2
    for rec in "${away[@]:0:20}"; do printf '           %s\n' "$rec" >&2; done
    if (( ${#away[@]} > 20 )); then printf '           … and %d more\n' "$(( ${#away[@]} - 20 ))" >&2; fi
    printf '         Check where each leads before you run git there.\n' >&2
  fi
  if (( ${#shut[@]} )); then
    printf 'WARNING: the session left folders that cannot be listed, so nobody knows what is in them. A\n' >&2
    printf '         repository in one can have your host'\''s git run programs, or write through a link:\n' >&2
    for rec in "${shut[@]:0:20}"; do printf '           %s\n' "$(_term "$rec")" >&2; done
    if (( ${#shut[@]} > 20 )); then printf '           … and %d more\n' "$(( ${#shut[@]} - 20 ))" >&2; fi
    printf '         Run no git in there. Remove what is not yours, or open it (chmod u+rx) and launch again,\n' >&2
    printf '         which looks into it. A launch can refuse to start while it is closed.\n' >&2
  fi
  if (( ${#leg[@]} )); then
    printf 'WARNING: the session made files git reads a remote from, in these git directories. Where\n' >&2
    printf '         the config sets no url for a remote of that name, your host'\''s git fetches from\n' >&2
    printf '         and pushes to the URL such a file holds:\n' >&2
    for rec in "${leg[@]:0:20}"; do printf '           %s\n' "$rec" >&2; done
    if (( ${#leg[@]} > 20 )); then printf '           … and %d more\n' "$(( ${#leg[@]} - 20 ))" >&2; fi
    printf '         Remove them on the host before you run git there, unless you made them.\n' >&2
  fi
  _git_seq_warn " now that the container has exited" ${seq[@]+"${seq[@]}"}
  if [[ -n "$_gas_cut" ]]; then
    printf 'WARNING: the writable mounts could not all be searched for git repositories the session\n' >&2
    printf '         made (past SANDBOX_GIT_MAX, a refusal, a read cut off, or the time limit). Launch\n' >&2
    printf '         again before you run git in them: the next launch names, or refuses, what is there.\n' >&2
  fi
  i="${AI_CONTAINERS_RESCAN_SECONDS:-30}"; [[ "$i" =~ ^[0-9]{1,6}$ ]] || i=30
  _git_links_left "$(( 10#$i ))" ${newd[@]+"${newd[@]}"}
  return 0
}

# _git_file_config <config-file> <git-config-args>...: git config on one FILE,
# never on the repository the launcher happens to run from. A git started inside
# a repository reads its config first — includes and all — and the launcher runs
# from inside the project, whose config can include a file the agent writes: an
# include loop there made every such call die, silencing every check built on it
# (tests/test-git-internals-ro-config.sh G30). GIT_DIR=/dev/null stops the discovery.
_git_file_config() {
  local f="$1"; shift
  # A regular file only (-f follows a link to one): git config blocks on a FIFO,
  # and a directory the agent made a git directory of can hold one as its config
  # (review of 1a30bb4; G65).
  [[ -f "$f" ]] || return 1
  GIT_DIR=/dev/null _rd_run "$f" git config --file "$f" "$@"
}

# _git_walk_keys <config-file>: every include.path and includeIf.*.path the file
# sets — whatever the condition, since one that does not hold today may hold
# tomorrow — its core.hooksPath and core.worktree, and every key that makes git
# run a program (_git_exec_keys), each as `<key>\n<value>` (section and name in
# lower case, as git prints them), NUL-separated, in the file's order. One read
# gives the include walk, the core.hooksPath check and the program check what
# they need (a read each cost 150 repositories of six includes 27% more; review
# of the GIT-35 fix). With no git, none. In the C locale, where git's pattern
# sees bytes: in a UTF-8 one it matched no key whose subsection, an includeIf
# condition say, is not valid UTF-8 (bugs review GIT-91).
_git_walk_keys() {
  _git_usable || return 0
  LC_ALL=C _git_file_config "$1" --null --get-regexp "^(include(if\\..*)?\\.path|core\\.(hookspath|worktree)|${_git_prog_keys})\$" 2>/dev/null || true
}

# Seed a per-workspace writable working-copy volume from a repo's shared base
# volume using a fast local copy inside the VM (no network, no re-clone). The
# working copy is labeled with its parent repo and originating launch dir so
# `repo.sh list --copies` / `repo.sh gc` can identify and prune it later, and
# with this HOME's id (ai_containers_owner_id()), which tells project.sh this
# home's copies from another's on a daemon several homes share. A launch never
# fails over the id: without one the copy is made unlabelled, as before.
#
# An existing working copy is taken as seeded, so a copy cut short (a failed
# run, an interrupt, a full disk, a launcher killed, the VM stopped) left a
# volume that every later launch mounted, empty or in part, with no word (bugs
# review LNCH-31). So a seeding is recorded before the volume is made, in
# _seed_dir/<daemon id>/<volume>: a file of this home holding the launcher's pid
# and start time, put in place whole by a hard link, which fails where one is
# there. The record goes only once the copy has finished. A launch reads it
# after it has asked docker about the volume, so a seeding that began in
# between is seen; and while it is there, no launch mounts the volume:
# - its launcher is still running: another launch is seeding it now, and this
#   one is refused, so that neither copies into, nor removes, the other's;
# - its launcher is gone, killed or stopped with no chance to clean up: the
#   volume was never mounted, so it is removed and seeded again;
# - it vanished as it was read: that seeding finished.
# It is a daemon's: a launch through another docker context or DOCKER_HOST
# talks to another daemon, whose volume of that name is another volume. Another
# home on the same daemon keeps records of its own, which this one does not see
# (docs/troubleshooting.md, "Several homes on one docker"). The EXIT trap
# (_seed_wc_drop) removes a volume this launch's copy did not finish. A record
# is never in the volume itself: the agent could remove it there, and the next
# launch would copy over its work.
_seed_wc_vol="" _seed_wc_name="" _seed_wc_rec="" _seed_wc_pid=""
# _seed_vol_state <volume>: 0 when it exists, 1 when docker says there is no
# such volume, 2 when docker could not say: one it could not find for another
# reason (a busy daemon) is never taken for one that is not there.
_seed_vol_state() {
  local out
  out="$(docker volume inspect "$1" 2>&1 >/dev/null)" && return 0
  [[ "${out,,}" == *"no such volume"* ]] && return 1
  return 2
}
seed_workcopy_volume() {
  local base_vol="$1" wc_vol="$2" repo_name="${3:-}" launch="${4:-}" owner
  local dir rec me tmp vst=0 rst=0 crc=0
  rec="$(seed_record_path "$wc_vol")"; dir="${rec%/*}"
  # The volume first, then the record: a seeding that began after the look at
  # the volume has its record by now, and is seen (review of the LNCH-31 fix).
  _seed_vol_state "$wc_vol" || vst=$?
  _seed_rec_state "$rec" || rst=$?
  if (( vst == 2 )); then
    printf 'ERROR: docker could not say whether the working copy "%s" exists; launch again once it answers.\n' "$wc_vol" >&2
    exit 1
  fi
  if (( rst == 1 )); then
    printf 'ERROR: the working copy "%s" is being seeded by another launch (pid %s), which has not\n' "$wc_vol" "${_seed_rec_held%% *}" >&2
    printf '       finished; run this again once it has.\n' >&2
    exit 1
  fi
  if (( rst == 2 )); then
    if (( vst == 0 )) && ! docker volume rm "$wc_vol" >/dev/null 2>&1; then
      printf 'ERROR: the working copy "%s" was left half-seeded by a launch that did not finish, and could\n' "$wc_vol" >&2
      printf '       not be removed (does a container use it?). Remove it, then launch again: docker volume rm %s\n' "$wc_vol" >&2
      exit 1
    fi
    rm -f -- "$rec" || { printf 'ERROR: could not remove %s.\n' "$rec" >&2; exit 1; }
    if (( vst == 0 )); then
      printf 'NOTE: the working copy "%s" was left half-seeded by a launch that did not finish; it is\n' "$wc_vol" >&2
      printf '      removed and seeded again.\n' >&2
    fi
  elif (( vst == 0 )); then
    return 0
  fi
  # The copy runs the project image, which --pull=never never fetches. An image
  # not built yet is named before any volume is made, not after (LNCH-31).
  if ! docker image inspect "$image_name" >/dev/null 2>&1; then
    printf 'ERROR: the image "%s" is not built, so the working copy "%s" cannot be seeded.\n' "$(_term "$image_name")" "$(_term "$wc_vol")" >&2
    printf '       Build it first: ./build.sh\n' >&2
    exit 1
  fi
  # The record, whole and exclusively: written beside, then hard-linked into
  # place, which fails where one is there; of two launches that both found no
  # volume, one seeds and the other is refused.
  me="$(_seed_proc "$$")"; tmp="$dir/.$wc_vol.$$"
  if [[ -z "$me" ]] || ! { { [[ -d "$dir" ]] || { mkdir -p "$_seed_dir" && chmod 700 "$_seed_dir" && mkdir -p "$dir"; } || [[ -d "$dir" ]]; } \
                           && ( set -o noclobber; printf '%s\n' "$me" > "$tmp" ) && ln "$tmp" "$rec"; } 2>/dev/null; then
    rm -f -- "$tmp" 2>/dev/null || true
    if [[ -n "$me" && ( -e "$rec" || -L "$rec" ) ]]; then
      printf 'ERROR: the working copy "%s" is being seeded by another launch, which has not finished;\n' "$wc_vol" >&2
      printf '       run this again once it has.\n' >&2
    else
      printf 'ERROR: could not record the seeding of the working copy "%s" in %s.\n' "$wc_vol" "$dir" >&2
    fi
    exit 1
  fi
  rm -f -- "$tmp"
  _seed_wc_rec="$rec"
  # Seeded by another launch between the look above and the record: its.
  vst=0; _seed_vol_state "$wc_vol" || vst=$?
  if (( vst != 1 )); then
    rm -f -- "$rec"; _seed_wc_rec=""
    (( vst == 0 )) && return 0
    printf 'ERROR: docker could not say whether the working copy "%s" exists; launch again once it answers.\n' "$wc_vol" >&2
    exit 1
  fi
  # ./repo.sh sync and reset write to the base, and a copy made meanwhile would be half of the old and
  # half of the new. The EXIT trap gives the claim back once the copy's container is gone.
  if ! repo_base_claim "$base_vol" copying "$image_name"; then
    printf "ERROR: repo '%s' cannot be copied now: %s. Launch again when that is over.\n" "$repo_name" "$(_ac_term "$BASE_HOLDER")" >&2
    exit 1
  fi
  # rm claims it as well, and can have removed it before: docker would make an empty one of its name.
  vst=0; _seed_vol_state "$base_vol" || vst=$?
  if (( vst != 0 )); then
    printf "ERROR: the volume of repo '%s', %s, is not there any more, or docker does not say. ./repo.sh list shows what is.\n" "$repo_name" "$base_vol" >&2
    exit 1
  fi
  printf 'Seeding writable working copy "%s" from "%s" (one-time local copy)...\n' "$wc_vol" "$base_vol" >&2
  local labels=(--label "ai-containers.workcopy=1")
  [[ -n "$repo_name" ]] && labels+=(--label "ai-containers.repo=${repo_name}")
  [[ -n "$launch" ]] && labels+=(--label "ai-containers.launch-dir=${launch}")
  if owner="$(ai_containers_owner_id 2>/dev/null)"; then labels+=(--label "ai-containers.owner=${owner}"); fi
  _seed_wc_vol="$wc_vol" _seed_wc_name="${wc_vol}-seed-$$"
  docker volume create "${labels[@]}" "$wc_vol" >/dev/null
  if ! repo_base_still "$base_vol"; then
    printf "ERROR: what kept others from the volume of repo '%s' meanwhile has ended, as where docker was started anew. Nothing is copied. Launch again.\n" "$repo_name" >&2
    exit 1
  fi
  # In the background, so that the EXIT trap can stop it before it removes the
  # volume: a copy still running would make the volume again, empty.
  # --entrypoint bash bypasses entrypoint.sh (which ignores args and would run the
  # firewall/restricted flow). cp -a preserves the ownership set on the base volume.
  docker run --rm --pull=never --name "$_seed_wc_name" --label "ai-containers.base-copying=$base_vol" --entrypoint bash \
    -v "$base_vol":/src:ro \
    -v "$wc_vol":/dst \
    "$image_name" -c 'cp -a /src/. /dst/' &
  _seed_wc_pid=$!
  wait "$_seed_wc_pid" || crc=$?
  _seed_wc_pid=""
  repo_base_release "$base_vol"
  if (( crc != 0 )); then
    printf 'ERROR: seeding the working copy "%s" from "%s" failed.\n' "$wc_vol" "$base_vol" >&2
    exit 1
  fi
  if ! rm -f -- "$rec"; then
    printf 'ERROR: could not remove %s, the record of the seeding just finished.\n' "$rec" >&2
    exit 1
  fi
  _seed_wc_vol="" _seed_wc_name="" _seed_wc_rec=""
}

# _seed_wc_drop: run by the EXIT trap. It removes a working copy whose seeding
# did not finish (seed_workcopy_volume): the copy's container first, which the
# copy's own PID 1 would not let a TERM end (review of the LNCH-31 fix), then its
# client, so that nothing makes the volume again, then the volume and its
# record. A volume that cannot be removed keeps its record, so the next launch
# removes it and seeds it again.
_seed_wc_drop() {
  [[ -n "${_seed_wc_rec:-}" ]] || return 0
  local i=0
  if [[ -n "${_seed_wc_name:-}" ]]; then docker rm -f "$_seed_wc_name" >/dev/null 2>&1 || true; fi
  if [[ -n "${_seed_wc_pid:-}" ]]; then
    kill "$_seed_wc_pid" 2>/dev/null || true
    while kill -0 "$_seed_wc_pid" 2>/dev/null && (( i < 50 )); do sleep 0.1; i=$(( i + 1 )); done
    kill -KILL "$_seed_wc_pid" 2>/dev/null || true
    wait "$_seed_wc_pid" 2>/dev/null || true
  fi
  if [[ -n "${_seed_wc_name:-}" ]]; then docker rm -f "$_seed_wc_name" >/dev/null 2>&1 || true; fi
  if [[ -z "${_seed_wc_vol:-}" ]] || docker volume rm "$_seed_wc_vol" >/dev/null 2>&1; then
    rm -f -- "$_seed_wc_rec" 2>/dev/null || true
    [[ -z "${_seed_wc_vol:-}" ]] || printf 'NOTE: the working copy "%s" was not seeded to the end and is removed; the next launch seeds it again.\n' "$_seed_wc_vol" >&2
  else
    printf 'WARNING: the working copy "%s" was not seeded to the end and could not be removed now;\n' "$_seed_wc_vol" >&2
    printf '         the next launch removes it and seeds it again.\n' >&2
  fi
  _seed_wc_vol="" _seed_wc_rec=""
}

split_env_list() {  # $1=raw value (e.g. "$REPOS", "$EXTRA_MOUNTS", "$PREVIEW_PORTS")
  # Word-split a whitespace-separated env list WITHOUT pathname expansion.
  # Unquoted `for x in $VAR` splits on $IFS but also globs, so a value like
  # "*.txt" silently becomes whatever the launch directory happens to contain.
  # `set -f` blocks that; the prior state is captured and restored so this never
  # leaks noglob into the caller. Prints one entry per line; prints NOTHING for
  # an empty/unset value — callers rely on that (`while IFS= read -r … done < <(…)`
  # correctly iterates zero times, rather than once over an empty string).
  #
  # An intermediate fix used `IFS=' ' read -r -a … <<< "$raw"` instead: `read`
  # only splits WITHIN a single line and stops at the first newline regardless
  # of $IFS, so a value like $'x\ny' silently kept "x" and dropped "y" with no
  # warning. This word-splits on $IFS (space/tab/newline) the same way the old
  # unquoted `(${value})` did, matching what `set -f` alone is missing from that
  # original form.
  local raw="${1:-}"
  [[ -n "$raw" ]] || return 0
  local -a entries=()
  local noglob=0
  case "$-" in *f*) noglob=1 ;; esac
  set -f
  # shellcheck disable=SC2206  # intentional unquoted word-split; set -f above blocks pathname expansion
  entries=($raw)
  (( noglob )) || set +f
  local e
  for e in "${entries[@]}"; do
    printf '%s\n' "$e"
  done
}

# Compare two git URLs for "same repository" without pretending to be a URL
# parser: drop the scheme with its own port, any user@, a trailing .git and a
# trailing slash, fold scp-form host:path to host/path, and lowercase.
# ssh://git@h:22/t/x.git, git@h:t/x and https://h/t/X all reduce to h/t/x, and
# file:///t/x to /t/x. The user@ stands before the host alone: with an @ taken
# anywhere, https://evil/x@github.com/o/r was github.com/o/r. What it cannot
# know: a Host of your ssh configuration, and a server's second name.
normalise_git_url() {
  local u="$1" scheme="" host="" path
  u="${u%/}"; u="${u%.git}"; u="${u%/}"; path="$u"
  if [[ "$u" == *://* && "${u%%://*}" != *[!A-Za-z0-9+.-]* ]]; then
    scheme="${u%%://*}" u="${u#*://}"
    host="${u%%[/?#]*}"; path="${u#"$host"}"; host="${host##*@}"
    case "$scheme" in
      [Ss][Ss][Hh]|git+ssh) host="${host%:22}" ;;
      [Hh][Tt][Tt][Pp][Ss]) host="${host%:443}" ;;
      [Hh][Tt][Tt][Pp]) host="${host%:80}" ;;
      git) host="${host%:9418}" ;;
      file) ;;
      *) host="$scheme://$host" ;;
    esac
  elif [[ "${u%%/*}" == *:* ]]; then
    host="${u%%:*}"; host="${host##*@}"; path="/${u#*:}"
  fi
  printf '%s' "$host$path" | tr 'A-Z' 'a-z'
}

# _checkout_origin_url <dir>: the origin URL of the checkout <dir> is in, as
# `git remote get-url origin` printed it, but read from the checkout's config
# FILE (_git_file_config: bounded, no includes), never by running git there:
# get-url read the repository's config, includes and all, with no bound, so a
# FIFO an include named hung the launch, and it ran macOS's git shim without
# asking whether git runs (bugs review GIT-25). The checkout is found as git
# finds it, the nearest .git at or above <dir>; a .git file's gitdir: and a
# linked worktree's commondir are followed, read bounded. Of several URLs the
# first decides, an empty one emptying the list, as git reads them. A shorthand
# (url.<base>.insteadOf) is expanded as get-url expanded it, by
# `git ls-remote --get-url` outside any repository, which reads only your system
# and global config: the registry holds the URL repo.sh cloned, and its seed
# container has no ~/.gitconfig. Fails where git does not run (_git_usable), as
# git -C did where there was no git.
_checkout_origin_url() {
  local d="$1" gd t
  _git_usable || return 1
  while :; do
    if [[ -d "$d/.git" ]]; then gd="$d/.git"; break; fi
    if [[ -f "$d/.git" ]]; then
      # Only CR and LF stripped, as git does (security review of e2741b1).
      t=""; _git_ptr_read "$d/.git" t || true
      [[ "$t" == "gitdir: "* ]] || return 1
      t="${t#gitdir: }"; [[ "$t" == /* ]] || t="$d/$t"
      gd="$t"; break
    fi
    [[ -n "$d" ]] || return 1
    d="${d%/*}"
  done
  if [[ -f "$gd/commondir" ]]; then
    t=""; _git_ptr_read "$gd/commondir" t || true
    [[ -n "$t" ]] || return 1
    [[ "$t" == /* ]] || t="$gd/$t"
    gd="$t"
  fi
  _config_origin_url "$gd/config"
}
# _config_origin_url <config file>: the same of that file.
_config_origin_url() {
  local t u=""
  local -a tp=()
  # At most 1200, as a config's keys are read (_git_exec_keys): past that the
  # origin is unknown, since an empty one later would empty the list; read
  # whole in this loop under the read bound, 300,000 refused the launch as slow
  # (review of the GIT-89 plan).
  local n=0
  # LC_ALL=C: _git_exec_keys says why.
  while LC_ALL=C IFS= read -r -d '' t; do
    if (( ++n > 1200 )); then return 1; fi
    if [[ -z "$t" ]]; then u=""; elif [[ -z "$u" ]]; then u="$t"; fi
  done < <(_git_file_config "$1" --null --get-all remote.origin.url 2>/dev/null)
  [[ -n "$u" ]] || return 1
  # `--`: the URL is the agent's to write, and is never read as an option.
  read -r -a tp <<< "$(_timeout_prefix 10) "
  if t="$(cd / && GIT_DIR=/dev/null "${tp[@]}" git ls-remote --get-url -- "$u" 2>/dev/null)" && [[ -n "$t" ]]; then
    u="$t"
  fi
  printf '%s' "$u"
}

# Is this host directory already mounted in this container under some name?
#
# A host pointer — VAULT_PATH, SPECS_PATH, DOCS_PATH, ARCHITECTURE_REPO_PATH —
# names a directory. That same directory may already be attached as the primary
# workspace, or as a repo volume listed in REPOS. When it is, mounting it a
# second time is at best a duplicate and at worst a refusal to start: the name
# each pointer wants (/workspace/docs) can already be taken by the repo of the
# same name.
#
# Reported 2026-08-21 by a user whose DOCS_PATH is exported once on the host for
# every project, and whose docs project is itself attached as repo `docs`:
#
#   REPO: /workspace/docs  (rw, shared base volume ai-containers-repo-docs)
#   ERROR: name 'docs' is used by REPOS, but DOCS_PATH also mounts at /workspace/docs.
#
# Nothing was wrong with that setup. The pointer and the repo were the same
# checkout, and the only remedies were to unset a global variable for one
# project or to rename the repo. Now the pointer re-points at the mount that is
# already there — the same accommodation the primary-path case has always had
# (see the DOCS_PATH block), extended to repo volumes.
#
# Identity is PROVEN, never guessed: only a path-sourced repo has a host
# directory to compare, and both sides are resolved with resolve_path first. A
# git-sourced repo records a URL, so a host path cannot be shown to be the same
# checkout and the caller keeps its collision error.
#
# $1 = resolved host directory. Echoes the repo name and returns 0 when found.
pointer_already_mounted_as() {
  local want="$1" name
  # 0. A copy: where this launch mounted it, never a repo volume of the same remote.
  for name in "${!_copied_to[@]}"; do
    if [[ "${_copied_to[$name]}" == "$want" ]]; then
      printf '%s' "${_copied_at[$name]#/workspace/}"
      return 0
    fi
  done
  # 1. The same DIRECTORY, for a path-sourced repo. Exact identity.
  if (( ${#repo_source_real[@]} )); then
    for name in "${!repo_source_real[@]}"; do
      if [[ "${repo_source_real[$name]}" == "$want" ]]; then
        printf '%s' "$name"
        return 0
      fi
    done
  fi
  # 2. The same REPOSITORY, for a git-sourced repo. The registry holds the URL
  # it was cloned from and there is no host directory to compare, so ask the
  # pointer's own checkout what it came from. This is the case a user hits when
  # the project they work in was seeded with `repo.sh add <name> <git-url>` —
  # reported 2026-08-21, where DOCS_PATH and the repo were the same repository
  # and the launcher could not tell.
  #
  # "Same upstream" is a weaker claim than "same directory", and deliberately
  # enough: what the caller needs to decide is whether mounting again would be a
  # DUPLICATE, and two checkouts of one repository at /workspace/docs and
  # /workspace/docs is exactly that. A second checkout you genuinely want beside
  # the first belongs in REPOS or EXTRA_MOUNTS under its own name.
  # Read only with a git-sourced repo to compare it with: the agent can write
  # the checkout's config.
  local want_url=""
  if (( ${#repo_source_url[@]} )); then want_url="$(_checkout_origin_url "$want" || true)"; fi
  if [[ -n "$want_url" ]]; then
    want_url="$(normalise_git_url "$want_url")"
    for name in "${!repo_source_url[@]}"; do
      if [[ "${repo_source_url[$name]}" == "$want_url" ]]; then
        printf '%s' "$name"
        return 0
      fi
    done
  fi
  return 1
}

# REPOS_PATH as the container must see it. The same plugins run on the host, so
# a host profile exporting REPOS_PATH as a HOST directory is ordinary, and
# forwarding it verbatim handed the container a path that does not exist there
# (reported 2026-10-10). Everything the launcher mounts lands under /workspace,
# so a value there is an in-container path and is kept. Any other value names a
# host directory: it is mapped through the first host bind holding it (when
# binds nest, each gives a path to the same files), or becomes /workspace when
# none does, the usual case being a directory that HOLDS the mounted checkouts.
#
# $1 = configured value (may be empty), $2.. = docker mount flags. Echoes the
# in-container path.
repos_path_in_container() {
  local val="$1"; shift
  case "$val" in
    "") printf '/workspace'; return 0 ;;
    /workspace|/workspace/*) printf '%s' "$val"; return 0 ;;
  esac
  local host arg prev="" _br_src _br_dst _br_opts
  host="$(resolve_path "${val/#\~/$HOME}")"
  # One in a folder that this launch copied is in the copy.
  for arg in "${!_copied_to[@]}"; do
    if [[ "$host" == "${_copied_from[$arg]}" || "$host" == "${_copied_from[$arg]}"/* ]]; then
      printf '%s%s' "${_copied_at[$arg]}" "${host#"${_copied_from[$arg]}"}"
      return 0
    fi
  done
  for arg in "$@"; do
    # A host bind is `-v /src:/workspace/<name>[:mode]`, or `--mount` for a name
    # holding ':' (_bind_add; LNCH-22); a volume's source does not start with
    # `/`, and holds no host directory to map.
    if [[ "$prev" == -v || "$prev" == --mount ]] && _bind_read "$prev" "$arg" \
       && [[ "$_br_src" == /* && "$_br_dst" == /workspace* ]] \
       && [[ "$host" == "$_br_src" || "$host" == "$_br_src"/* ]]; then
      printf '%s%s' "$_br_dst" "${host#"$_br_src"}"
      return 0
    fi
    prev="$arg"
  done
  printf '/workspace'
}

# Device and inode of a path, "<dev> <ino>": GNU `stat -c` or BSD `stat -f`
# (macOS has only the latter). The platform is probed once, on `/` (always
# searchable — a probe of `.` fails in an unsearchable working directory and
# would mistake GNU for BSD), as tests/portability.sh does, rather than falling
# back on failure: GNU `stat -f` does not fail, it reports the FILESYSTEM
# instead. Anything that is not two numbers is discarded, so a misdetection
# degrades to the entrypoint's skip instead of handing it garbage. Prints
# nothing and returns non-zero when the path cannot be stat'ed.
if stat -c '%i' / >/dev/null 2>&1; then _launcher_stat_gnu=1; else _launcher_stat_gnu=0; fi
_launcher_dev_ino() {
  local out
  if (( _launcher_stat_gnu )); then out="$(stat -c '%d %i' "$1" 2>/dev/null)"; else out="$(stat -f '%d %i' "$1" 2>/dev/null)"; fi
  [[ "$out" =~ ^[0-9]+\ [0-9]+$ ]] || return 1
  printf '%s\n' "$out"
}
# _launcher_times <path>...: of each, a link its own: "<dev> <ino> <mode, hexadecimal> <links> <when it was
# last changed (ctime), with nanoseconds> <path>".
_launcher_times() {
  if (( _launcher_stat_gnu )); then LC_ALL=C stat -c '%d %i %f %h %.9Z %n' "$@" 2>/dev/null; else LC_ALL=C stat -f '%d %i %Xp %l %.9Fc %N' "$@" 2>/dev/null; fi
}
# _launcher_is_time <time>: whether it is one that nobody can set. With seven zeros at its end it is of a
# disk that keeps none so exact (HFS+, exFAT), and on some of those it is the time that `touch` sets.
_launcher_is_time() { [[ "$1" =~ ^[1-9][0-9]*\.[0-9]{9}$ && "$1" != *0000000 ]]; }
# _launcher_list: what a container on a Mac goes by, for _launcher_times_put: for each entry of the manifest
# its source, its "<dev> <ino>", when it was last changed, the things in it, and its destination.
_launcher_list=()
# _launcher_times_put: writes that beside the manifest, as `times`: first when the manifest was last changed,
# by which the container tells whether such a time arrives at all, then the last three of each entry. In a
# file of its own: an image built before this reads the manifest alone.
_launcher_times_put() {
  local i when=""
  (( ${#_launcher_list[@]} > 0 )) || return 0
  read -r _ _ _ _ when _ < <(_launcher_times "$_launcher_verify_dir/manifest") || when=""
  _launcher_is_time "$when" || return 0
  { printf '%s\0' "$when"
    for (( i = 0; i < ${#_launcher_list[@]}; i += 5 )); do printf '%s\0' "${_launcher_list[@]:i+2:3}"; done; } > "$_launcher_verify_dir/times"
}
# _launcher_changed <source> <a line of _launcher_times>: this launch itself has changed that file since, as
# the lock of a copy's files does (_copy_lock), so it has another time now. Only where it is the one that
# was judged: else the old time stays, and the container refuses.
_launcher_changed() {
  local i dev ino when
  read -r dev ino _ _ when _ <<< "$2"
  _launcher_is_time "$when" || when=-
  for (( i = 0; i < ${#_launcher_list[@]}; i += 5 )); do
    [[ "${_launcher_list[i]}" != "$1" || "${_launcher_list[i+1]}" != "$dev $ino" ]] || _launcher_list[i+2]="$when"
  done
}
# _launcher_entry <path, in the folder that is held> <destination>, on a Mac: its device and inode, and what
# a container there knows it by, since the file sharing gives it other numbers, but the time of the last
# change (measured on Colima 0.10.3, virtiofs, for folders and files): "<dev> <ino> <when> <things in it>".
# The things are up to 12, <name>=<when> with a comma between, for a folder in which somebody makes a file
# before docker mounts it: then its own time is another one, and theirs are not. Nobody can set such a time,
# and to move or link a file changes it. So no file that has a second name already, nothing that is a mount
# of its own (_vdsts), and all read from inside the folder, which has to be the one with those numbers. "-" for what the disk does not say. 1 where it is another one by now.
#   And "mounts" where nothing is in it but such. Docker Desktop changes a folder that something is mounted into
# (measured on 4.43.1), so one that lies in another mounted one as well, and has nothing in it by which to know
# it, has another time in each container. That one looks whether it is as empty as it was.
# shellcheck disable=SC2178,SC2128  # there is a word in here, and a list in a function of copies-lib.sh
_launcher_entry() {
  local ids said="" dev ino mode links when name own="" things="" kept=0
  ids="$(_launcher_dev_ino "$1")" || return 1
  # One that you cannot enter has its own time alone.
  if [[ -d "$1" ]]; then
    said="$(cd -P -- "$1" 2>/dev/null || exit 0
      shopt -s dotglob nullglob; set +f; names=(.) only=mounts; [[ -r . ]] || only=""
      for name in *; do
        [[ -z "${_vdsts["$2/$name"]:-}" ]] || continue
        only=""; [[ "$name" != *[!A-Za-z0-9._-]* ]] || continue
        names+=("./$name"); (( ${#names[@]} <= 60 )) || break      # some of them can be links
      done
      if _launcher_times "${names[@]}" && [[ -n "$only" ]]; then echo "$only"; fi)"
  fi
  # The first line is the entry's own, and what follows are the things in it.
  [[ -n "$said" ]] || { said="$(_launcher_times "$1")" || return 1; said="${said%%$'\n'*}"; }
  while read -r dev ino mode links when name && (( kept < 12 )); do
    if [[ "$dev" == mounts ]]; then things="$dev"
    elif [[ -z "$own" ]]; then
      [[ "$dev $ino" == "$ids" ]] || return 1
      own=-; ! _launcher_is_time "$when" || own="$when"
    elif [[ "$name" == ./* && ( "$mode" == 4??? || ( "$mode" == 8??? && "$links" == 1 ) ) ]] && _launcher_is_time "$when"; then
      things+="${things:+,}${name#./}=$when"; kept=$(( kept + 1 ))
    fi
  done <<< "$said"
  printf '%s %s %s\n' "$ids" "$own" "${things:--}"
}

# Colima's file sharing does not keep device:inode across a bind, so the host's
# stat is no use to the entrypoint's check there; Colima's VM's is. It reports
# the device:inode every container of that VM sees, a swap made by a concurrent
# container included, since that one is made in the VM (PLAT-3, GAP-11; measured
# on Colima 0.10.3 with virtiofs). A change made on the Mac shows in the VM about
# a second late, but the containers see it through the same cache, so the two
# never disagree. Nothing here decides that the check runs: the entrypoint still
# compares the verify directory's own device:inode first, and skips with its
# NOTE: unless the VM asked is the one the container runs in.
#
# _colima_profile: the Colima profile whose socket docker uses, or non-zero.
_colima_profile() {
  command -v colima >/dev/null 2>&1 || return 1
  local ep="${DOCKER_HOST:-}" base="${COLIMA_HOME:-$HOME/.colima}" p
  [[ -n "$ep" ]] || ep="$(docker context inspect --format '{{.Endpoints.docker.Host}}' 2>/dev/null)" || return 1
  [[ "$ep" == "unix://$base/"*/docker.sock ]] || return 1
  p="${ep#"unix://$base/"}"; p="${p%/docker.sock}"
  [[ "$p" == [A-Za-z0-9]* && "$p" != *[!A-Za-z0-9._-]* ]] || return 1
  printf '%s\n' "$p"
}
# _vm_dev_ino_load <map> <path>...: fills the associative array <map> with
# path → "dev ino" as Colima's VM sees each path, in one `colima ssh` (~0.3 s).
# The paths go to a fixed program on stdin, NUL-separated, never through the VM's
# shell: the agent names the directories. As on a Linux host (LNCH-27), each id
# is taken from the directory that holds the path, while the VM holds it: the
# program enters it (`cd -P`), prints where it is (`pwd -P`) and asks about the
# name there, a link or anything but a directory or a regular file being no
# entry. An id is kept only where the VM's directory is the one judged, byte for
# byte (the VM prints a share's path as it was given, so the host's spelling as
# on disk is what it compares with); read by path, a parent a concurrent
# container had just swapped for a link gave whatever the link led to (PLAT-11).
# A path whose directory the VM cannot enter is "N" when it lies under none of
# the VM's file shares, which the program lists first from the VM's mount table:
# docker cannot mount it, and the launch says so. Under a share, the agent could have made
# that directory unsearchable for the moment it is read, so it is absent, as is
# any other path (security review of PLAT-11's fix). Returns non-zero off Colima.
# The share list is printed once, before xargs: xargs runs the program again for
# each batch of paths past its command-line limit (~128 KiB in the VM), and a
# header printed by every run put the reader out of step for every later batch,
# those paths recorded 0:0 and the launch refused (bugs review LNCH-32).
# shellcheck disable=SC2016  # the VM's sh expands it; $1 is _vm_hold_prog
_vm_hold_main='cat /proc/self/mounts 2>/dev/null | while read -r _ m t _; do
case $t in virtiofs|9p|fuse.sshfs) printf "%s\n" "$m" ;; esac
done; printf "\0"
exec xargs -0 sh -c "$1" sh'
# shellcheck disable=SC2016  # the VM's sh expands it, from the paths on its stdin
_vm_hold_prog='for p do
d=${p%/*}; n=${p##*/}
printf "%s\0" "$p"
( if cd -P -- "${d:-/}" 2>/dev/null; then
  pwd -P; printf "\0"
  if [ -L "./$n" ]; then r=L
  elif [ ! -d "./${n:-.}" ] && [ ! -f "./$n" ]; then r=X
  else r=$(stat -c "%d %i" -- "./${n:-.}" 2>/dev/null) || r=X; fi
  printf "%s\0" "$r"
else printf "\0N\0"; fi )
done'
_vm_dev_ino_load() {
  # shellcheck disable=SC2178  # a nameref to the caller's associative array
  local -n _vl_map="$1"; shift
  local _vl_prof _vl_p _vl_w _vl_r _vl_d _vl_m _vl_shr _vl_tp=() _vl_shares=()
  _vl_prof="$(_colima_profile)" || return 1
  read -r -a _vl_tp <<<"$(_timeout_prefix 20)"
  {
  LC_ALL=C IFS= read -r -d '' _vl_shr || _vl_shr=""
  # The mount table writes a space, a tab, a newline and a backslash as \NNN.
  while LC_ALL=C IFS= read -r _vl_m; do
    [[ "$_vl_m" == /* ]] || continue
    printf -v _vl_m '%b' "${_vl_m//\\/\\0}"
    _vl_shares+=("${_vl_m%/}")
  done <<<"$_vl_shr"
  while LC_ALL=C IFS= read -r -d '' _vl_p && LC_ALL=C IFS= read -r -d '' _vl_w && LC_ALL=C IFS= read -r -d '' _vl_r; do
    if [[ "$_vl_r" == N ]]; then
      (( ${#_vl_shares[@]} )) || continue
      for _vl_m in "${_vl_shares[@]}"; do [[ "$_vl_p" == "$_vl_m" || "$_vl_p" == "$_vl_m"/* ]] && continue 2; done
      _vl_map["$_vl_p"]=N; continue
    fi
    _vl_d="${_vl_p%/*}"
    [[ "$_vl_w" == "${_vl_d:-/}"$'\n' && "$_vl_r" =~ ^[0-9]+\ [0-9]+$ ]] || continue
    _vl_map["$_vl_p"]="$_vl_r"
  done
  } < <(printf '%s\0' "$@" | ${_vl_tp[@]+"${_vl_tp[@]}"} colima ssh -p "$_vl_prof" -- sh -c "$_vm_hold_main" sh "$_vm_hold_prog" 2>/dev/null)
  return 0
}

# Set by run_container when it creates a launcher-mount verify dir; removed by
# the EXIT trap below. A global, not a run_container local, so the trap can see
# it, and guarded with :- so `set -u` is satisfied when no dir was made.
_launcher_verify_dir=""
# Where _ro_files_snapshot keeps the read-only git files as they were at launch,
# and which it kept (GIT-41); the directory is removed by the EXIT trap below.
_ro_snap_dir=""
_ro_snap_src=() _ro_snap_mode=()
declare -A _ro_snap_id=()
# The group's directory, physical: launcher_ro_overlay does not scan the group's
# own mounts (those outside /workspace) for git repositories, since the host's git
# never runs there; a directory mounted into /workspace from inside it is scanned
# like any other (G92). Set by run_container.
_git_skip_root=""
_gir_tmp="" _gir_tmp_warned=""
# Every host path the launch mounts, four fields each: what it is, as it was
# set, that made absolute, and what the launch resolved it to (_host_way_add;
# judged by launcher_ro_overlay, LNCH-26).
_host_ways=()
# The verify manifest's entries that are mounted host paths, "<source>|<destination>" (LNCH-27).
declare -A _host_verified=()
_git_ok=""                  # whether git runs here, asked once (_git_usable)
declare -A _gir_cache=()   # git directory → its read index, once per launch
_fs_deadline=""             # the FIFO search's deadline, once per launch (_ro_fifo_search)
# _ci_path's and _disk_spell's state, never from the environment: _cd_phys_pwd is
# the program run as pwd.
_ci_memo_made="" _ds_cache_made="" _ds_n=0 _cd_phys_pwd="" _caf_made="" _dr_cache_made=""
_u8_loc="" _cfl_made="" _cf_warned="" _wf_made="" _wm_ok=""
# The hooks git runs, by name (githooks(5)); anything else in hooks/ is inert.
git_hook_names=(applypatch-msg pre-applypatch post-applypatch pre-commit
  pre-merge-commit prepare-commit-msg commit-msg post-commit pre-rebase post-checkout
  post-merge pre-push pre-receive update proc-receive post-receive post-update
  reference-transaction push-to-checkout pre-auto-gc post-rewrite sendemail-validate
  fsmonitor-watchman p4-changelist p4-prepare-changelist p4-post-changelist
  p4-pre-submit post-index-change)
_gdi_over=()               # git directories past SANDBOX_GIT_MAX where a scan stopped (GIT-9)
# What a scan needs to tell a .git file under a read-only overlay, which counts
# toward no limit (GIT-107): where the mount it scans lands in the container,
# and the overlays decided before the scans. The .git files under them, counted,
# and the first five.
_gdi_dst="" _gdi_nro=0
_git_want_n=0 _git_want_new=() _git_want_dirs=()   # checkouts behind unsearchable directories this launch (_gdi_blocked)
declare -A _git_want_had=() _git_want_dhad=()
_git_ro_dsts=() _gdi_rof=()
_git_scan_dsts=()          # where each of _git_scan_srcs lands, for the rescan
_gdi_cost=0                # reads made to tell that a directory is no git directory (_cd_ours, _gdi_loose_refs, _git_dir_nocd)
# What the launch scan found (git_dirs_in), by path, and the writable sources it
# scanned: _git_after_session scans them again when the container exits.
declare -A _git_launch_seen=()
# The .git links named this launch, by path: the scans and the walk up name each once.
declare -A _git_lnk_named=()
_git_scan_srcs=()
# Each .git a scan follows, a file or the directory a mount lies in: the git
# directory, and the checkout git runs hooks in for it (GIT-44), with the
# indices of each git directory's checkouts (a list searched per git directory
# made a launch with 2000 planted .git files quadratic; review of the GIT-44 fix).
_gref_t=() _gref_d=()
declare -A _gref_i=()
# _gref_add <git directory> <checkout>
_gref_add() { _gref_t+=("$1"); _gref_d+=("$2"); _gref_i[$1]+="$(( ${#_gref_t[@]} - 1 )) "; }
_git_bsrc=()               # every writable bind source of the launch (bsrc), for the rescan
_git_uid="" _git_gid=""    # the agent's identity at the launch, for the rescan (GIT-99)
# The vault's .obsidian (bugs review LNCH-36), for launcher_ro_overlay, set by
# run_container's VAULT_PATH block: the vault, when its .obsidian is to be kept
# read-only in every writable mount that exposes it (_obs_vault); and when it
# cannot be (_obs_bad: notdir or unlist), why, so that a writable mount still
# exposing it refuses the launch.
_obs_vault="" _obs_bad=""
# Directories in a writable mount a .git file or commondir names that were no git
# directory, or not there, at launch: _git_after_session looks at each again
# (GIT-63, GIT-65). Each is named by a .git file or a git directory the launch
# counts toward SANDBOX_GIT_MAX, and the look is inside the rescan's deadline.
_git_watch=()
declare -A _git_watch_had=() _git_watch_cd=()
# The git directories protected with no commondir placeholder, their config
# setting core.worktree (GIT-73): _git_after_session names one made in the session.
_git_nocd=()
# The directories taken under a git directory's worktrees/ (_gdi_wt_kids; GIT-78).
declare -A _git_wt_kid=()
# _git_wt_perproc <git dir> <core.worktree> <config file>: refuses the launch where
# core.worktree reaches its checkout through /proc or /dev/fd, which git resolves
# where git runs, or a way past the walk's budgets: the launcher took
# <git dir>/W for the checkout of core.worktree=/proc/self/cwd/W, and git, run
# in r, r/sub or r/W, took r/W, r/sub/W or r/W/W (bugs review GIT-110).
# Relative to the git directory, as git takes it.
_git_wt_perproc() {
  [[ -n "$2" ]] || return 0
  _walk_perproc "$1" "$2" || return 0
  if [[ -n "$_wpp_dir" ]]; then _rd_fail "$3" blocked "$_wpp_dir"; else _rd_fail "$3" procwt; fi
}
# _git_wt_cfg <git directory>: its config sets core.worktree, which git reads only
# where there is no commondir. Not for a submodule's under .git/modules: git
# reaches it through the .git file in its checkout and takes that directory for
# the work tree either way, and the placeholder keeps the agent from making one.
_git_wt_cfg() {
  # shellcheck disable=SC2034  # _gw is _git_config_get's out variable; only whether the key is set is asked
  local _gw=""
  ! _like "$1" '*/.git/modules/*' || return 1
  # Nor for a directory taken under a git directory's worktrees/ (_gdi_wt_kids):
  # git writes a commondir in every one, and a config planted there would leave
  # this one for the session to make (GIT-78; G189).
  [[ -z "${_git_wt_kid[$1]:-}" ]] || return 1
  # Set, to nothing too: git takes an empty one for set, and refuses every
  # command there ("cannot chdir to ''"). Asked whether the value is empty, a
  # launch made the placeholder beside it, and git then ignored it and worked
  # from any directory (bugs review GIT-104; G294).
  _git_config_get _gw "$1/config" core.worktree
}
# The git directories whose config this launch bound read-only, or that lie under
# a read-only overlay: their own common directory, config included (_git_runs).
declare -A _git_cfg_frozen=()
# The git directories this launch's report has named, each `named` or `unread`
# (_git_alias_once's <reported>): one two mounts expose is reported once.
declare -A _git_rep_now=()
# How many configs this launch cannot hold read-only it has read for aliases.
_git_alias_open_n=0
# The remotes git reads from files (_git_legacy_list): each one a launch saw,
# the git directories where it could not read them all, those it has dealt
# with, those the check after the session looks at again, and the lines of
# the launch's WARNING (_git_legacy_flush).
declare -A _git_legacy_seen=() _git_legacy_full=() _git_legacy_done=()
_git_legacy_dirs=(); _git_legacy_found=()
# Links in the git directories (_git_links_launch): the git directories that the launch protects, each
# searched then and after the session; and each link that was there, by its path.
declare -A _git_lnk_own=() _git_lnk_seen=()
# The folders in a writable mount that could not be listed at the launch (launcher_dirs_in).
declare -A _git_closed_seen=()
# The git directories _git_alias_once has dealt with at this launch; those
# whose aliases are named, with the identity to record; those some mount
# exposes without holding their config read-only; and those past the twenty
# that were not read (_git_alias_flush).
declare -A _git_alias_now=() _git_alias_rec=() _git_alias_open=()
_git_alias_skipped=()
# _git_watch_add <directory> [named by]: one a commondir names is git's common
# directory as it is, its own commondir unread, so its own config is what the
# check after the session reads there (GIT-69).
_git_watch_add() {
  if [[ "${2:-}" == */commondir ]]; then _git_watch_cd[$1]=1; fi
  [[ -z "${_git_watch_had[$1]:-}" ]] || return 0
  _git_watch_had[$1]=1; _git_watch+=("$1")
}
# _launch_copies_give_back: the set of copies that this launch has, last of all: until then
# the launcher can still be at work in it. Nothing where copies are off.
#   Where this launch ends while docker still starts the container (_run_name: a closed
# terminal), neither would show the set as taken for a moment: this launch's record counts
# only while it runs, and `docker ps` lists only a container that does. So it stays until
# docker says that the container runs or is over, 5 s at most.
_run_name=""
_launch_copies_give_back() {
  local end=$(( SECONDS + 5 )) rc=1
  # A closed terminal can send more than one, and another would end the wait.
  trap '' HUP INT TERM
  # A trap can run in the middle of `IFS= read`, and has that IFS then.
  local IFS=$' \t\n'
  repo_base_release --all
  declare -F copies_release >/dev/null || return 0
  if [[ -n "$_run_name" && ( -n "$_launch_set" || ${#_launch_held[@]} -gt 0 || -n "$_git_lock_me" ) ]]; then
    while (( SECONDS < end )); do
      rc=0; copies_run 2 docker ps -a --filter "name=^/$_run_name\$" --format '{{.State}}' || rc=$?
      case "${COPIES_OUT[0]:-}" in running|exited) break ;; esac
      sleep 0.5
    done
    # The locks stay for as long as an agent is in there; the next launch of the set takes them off.
    [[ "${COPIES_OUT[0]:-}" != running ]] || _copy_locked=()
    # Those in your own folders also where docker does not say so: this launch stays on record, and the next one
    # asks again.
    (( rc == 0 )) && [[ "${COPIES_OUT[0]:-}" != @(running|paused|restarting) ]] || _git_lock_me=""
  fi
  _copy_unlock_all
  _git_unlock
  copies_release || true
  for (( end = 0; end < ${#_launch_held[@]}; end += 2 )); do
    COPIES_PROJECT="${_launch_held[end]}"
    copies_release "${_launch_held[end + 1]}" || true
  done
}
trap '_seed_wc_drop || true; rm -rf "${_launcher_verify_dir:-}" "${_gir_tmp:-}" "${_rd_dir:-}" "${_fs_ml_dir:-}" "${_ro_snap_dir:-}" "${_ac_settings_dir:-}" 2>/dev/null; _launch_copies_give_back' EXIT

# _limit_ok <variable> <value>: refuses the launch where a limit is no whole number.
_limit_ok() {
  if [[ ! "$2" =~ ^[1-9][0-9]{0,5}$ ]]; then
    printf 'ERROR: %s must be a whole number from 1 to 999999 (got %s).\n' "$1" "$(_q "$2")" >&2
    exit 1
  fi
}

# _host_way_add <what> <path as set> <what the launch resolved it to>: records a
# host path the launch mounts, for launcher_ro_overlay to judge the way to it
# (LNCH-26). A relative one is taken from where the launch physically runs, its
# leading ./ and ../ resolved on paper, which is exact against a physical
# directory: joined to $PWD as written, the default launch's `..` would be a
# step out of the launcher's own directory, inside the writable project.
_host_way_add() {
  local w="$2" base
  if [[ "$w" != /* ]]; then
    base="$(pwd -P 2>/dev/null)" || base="$PWD"
    while :; do
      case "$w" in
        ./*)  w="${w#./}" ;;
        ../*) base="${base%/*}"; w="${w#../}" ;;
        ..)   base="${base%/*}"; w="" ;;
        *)    break ;;
      esac
    done
    w="$base/$w"
  fi
  _host_ways+=("$1" "$2" "$w" "$3")
}

# _host_way_judge <i>: refuses the launch where the agent can change the way to the
# host path that starts at <i> in _host_ways, judged against its caller's writable
# mounts and overlays (_walk_exposed: bsrc, bdst, ro_dsts, pinned). Sets
# _host_way_end, where the way ends. The walk's last record, that end, is not
# judged: that directory being writable is what the mount is for. It is compared
# with what the launch resolved, for a link swapped for a directory in between.
_host_way_end=""
_host_way_judge() {
  local how="" step="" at=""
  local -a walk=()
  _host_way_end=""
  mapfile -d '' -t walk < <(_path_walk "" "${_host_ways[$1+2]}")
  if (( ${#walk[@]} )) && [[ "${walk[${#walk[@]}-1]}" == =* ]]; then
    _host_way_end="${walk[${#walk[@]}-1]#=}"; unset "walk[${#walk[@]}-1]"
  fi
  if _walk_exposed how step at "" ${walk[@]+"${walk[@]}"}; then
    _host_way_refuse "${_host_ways[$1]}" "${_host_ways[$1+1]}" "$how" "$step" "$at"
  fi
  if [[ -d "${_host_ways[$1+3]}" ]] && ! [[ -n "$_host_way_end" && "$_host_way_end" -ef "${_host_ways[$1+3]}" ]]; then
    _host_way_refuse "${_host_ways[$1]}" "${_host_ways[$1+1]}" changed "" ""
  fi
}

# _host_way_refuse <what> <path as set> <how> <step> <where the agent sees it>:
# the refusal for a host path whose way the agent can change (LNCH-26). Built
# from fixed parts: where the way leads now is never offered as the path to use
# instead, since the agent may have chosen it already.
_host_way_refuse() {
  case "$3" in
    repoint)
      printf 'ERROR: %s (%s) is reached through the link %s,\n' "$1" "$(_term "$2")" "$(_term "$4")" >&2
      printf '       which lies in a writable mount (%s in the container): the agent can repoint it,\n' "$(_term "$5")" >&2
      printf '       so where it leads may be the agent'\''s choice already, and the launch would mount that;\n' >&2
      printf '       refusing the launch. On the host, see where it leads before you use it\n' >&2
      printf '       (ls -l -- %s), and give a path with no link the agent can reach on the way.\n' "$(_q "$4")" >&2 ;;
    replace)
      printf 'ERROR: %s (%s) steps out (..) of %s,\n' "$1" "$(_term "$2")" "$(_term "$4")" >&2
      printf '       a directory in a writable mount (%s in the container): the agent can swap it for a\n' "$(_term "$5")" >&2
      printf '       link, so where the way leads may be the agent'\''s choice already, and the launch would\n' >&2
      printf '       mount that; refusing the launch. Give the path without that step.\n' >&2 ;;
    changed)
      printf 'ERROR: %s (%s) led somewhere else when the launch resolved it than it\n' "$1" "$(_term "$2")" >&2
      printf '       does now: something is changing it; refusing the launch.\n' >&2 ;;
    *)
      if _walk_perproc_step "$4"; then
        printf 'ERROR: %s (%s) goes through %s, which each process sees as its own:\n' "$1" "$(_term "$2")" "$(_term "$4")" >&2
        printf '       the docker daemon resolves it in a process of its own, not in this launcher, so it is\n' >&2
        printf '       not known to be safe; refusing the launch. Give the real path (bugs review GIT-110).\n' >&2
      else
        printf 'ERROR: %s (%s) could not be followed to its end at %s\n' "$1" "$(_term "$2")" "$(_term "$4")" >&2
        printf '       (too many links or steps, or a directory you cannot search),\n' >&2
        printf '       so it is not known to be safe; refusing the launch.\n' >&2
      fi ;;
  esac
  exit 1
}

# _pointer_missing <variable> <as set> <resolved>: a pointer (VAULT_PATH and the
# rest) whose directory is not there is not mounted, with a WARNING. One you are
# not permitted to reach is another matter: the agent owns the directories it
# can write and can chmod one, and a pointer behind it then went unmounted and
# what it holds unprotected, with a WARNING that it did not exist, while the
# agent could restore the mode in that very session (bugs review GIT-93; T78).
# So that refuses. Which of the two it is, the kernel says: `cd -P` there (a
# plain cd works a `..` out on paper), its error read in the C locale. No path
# is walked and no directory judged here: three forms that did were each got
# round, through a link the last time (the reviews of the fix), and the kernel
# follows whatever the way is made of. The cost, the user's choice: a stale
# export into a directory you may not enter (another user's home) stops the
# launch too, where it used to warn. No chmod is printed, since nothing here
# knows which directory is in the way; nor the advice to unset the pointer,
# which leaves what lies behind it unprotected where a writable mount holds it.
# A cd that succeeds, after the test that sent the launch here failed, is a
# directory something is changing meanwhile, and refuses as well.
_pointer_missing() {
  local why
  why="$( ( LC_ALL=C; cd -P -- "$3" ) 2>&1 )" || true
  if [[ -z "$why" ]]; then
    printf 'ERROR: %s is set to %s, which was no directory when the launch\n' "$1" "$(_term "$2")" >&2
    printf '       looked and is one now: something is changing it; refusing the launch.\n' >&2
    exit 1
  fi
  if [[ "$why" == *': Permission denied' ]]; then
    printf 'ERROR: %s is set to %s, which you are not permitted to reach:\n' "$1" "$(_term "$2")" >&2
    printf '       a directory on the way there cannot be searched by you, so what lies behind it\n' >&2
    printf '       can be neither mounted nor protected; refusing the launch. Find that directory\n' >&2
    printf '       and make it searchable for you again.\n' >&2
    exit 1
  fi
  printf 'WARNING: %s is set but directory does not exist: %s\n' "$1" "$2" >&2
}

# The agent's identity: numeric, within a 32-bit id, and never root — capsh
# switching 0 to 0 clears no capabilities (bugs review ENV-4). Checked first in
# run_container, before a group is made or a credential copied (review of
# batch 2, F8), and again where launcher_ro_overlay feeds the ids to find.
validate_sandbox_ids() {
  local uid="${SANDBOX_UID:-$(id -u)}" gid="${SANDBOX_GID:-$(id -g)}"
  if [[ ! "$uid" =~ ^[0-9]{1,10}$ || ! "$gid" =~ ^[0-9]{1,10}$ ]] \
     || (( 10#$uid > 4294967294 || 10#$gid > 4294967294 )); then
    printf 'ERROR: SANDBOX_UID/SANDBOX_GID must be numeric ids from 0 to 4294967294 (got %q / %q).\n' "$uid" "$gid" >&2
    exit 1
  fi
  if (( 10#$uid == 0 || 10#$gid == 0 )); then
    printf 'ERROR: the agent must not run as root (SANDBOX_UID=%s, SANDBOX_GID=%s).\n' "$uid" "$gid" >&2
    printf '       Launching as root (sudo, a root WSL distro)? Set a non-root identity,\n' >&2
    printf '       e.g. SANDBOX_UID=1000 SANDBOX_GID=1000, for repo.sh as well.\n' >&2
    exit 1
  fi
}

# _group_gh_token <hosts.yml>: prints the first oauth_token of the group's gh
# hosts.yml, for COPILOT_GITHUB_TOKEN, or nothing.
#
# That file is in the agent's ~/.config/gh, a writable mount, so it is the
# agent's to replace (bugs review LNCH-29):
# - a link to your own ~/.config/gh/hosts.yml, or to another group's, made the
#   next launch hand the container the token the group was made to keep from it;
# - a file at mode 000 ended every launch of the group under set -e.
#
# So only a regular file that is not a link is read, through one open checked
# to be the very file judged so, as project-files.sh: `_proj_read()` reads a
# project's files. The open and the read run in a child under a time bound
# (_timeout_prefix): a sibling container of the group shares that directory and
# can swap a FIFO in between the check and the open, where the open blocks
# (review of the LNCH-29 fix). Anything else is a WARNING, never the end of the
# launch.
_gh_read_prog='
  f="$1"; want="$2"; b=""
  { exec {fd}<"$f"; } 2>/dev/null || { printf unreadable; exit 0; }
  # The open is the very file the launcher checked, by its inode: ls -L gives
  # the open file'"'"'s for /dev/fd/N on Linux, where it is a link into /proc,
  # and on macOS, whose fdescfs node carries it
  # (project-files.sh: `_proj_fd_is()`). A file swapped in between the check
  # and the open, a link to your own hosts.yml included, has another (review of
  # the LNCH-29 fix).
  if [[ -f "/dev/fd/$fd" ]] && read -r b _ < <(ls -diL "/dev/fd/$fd" 2>/dev/null) && [[ -n "$b" && "$b" == "$want" ]]; then
    # The whole of the first 64 KiB: an awk that exits at the first match would
    # end head with SIGPIPE, which pipefail reports.
    printf "ok %s" "$(head -c 65536 <&"$fd" | awk '"'"'/oauth_token:/ && t == "" { t = $2 } END { print t }'"'"')"
  else
    printf changed
  fi'
_group_gh_token() {
  local f="$1" out="" rc=0 secs=5 ino=""
  local -a tp=()
  [[ -e "$f" || -L "$f" ]] || return 0
  if [[ -L "$f" || ! -f "$f" ]]; then
    printf 'WARNING: %s is a link or not a regular file, so no Copilot token is read from it.\n' "$(_term "$f")" >&2
    printf '         The agent can make it one, to have a launch hand it a token from elsewhere.\n' >&2
    printf '         Remove it, then run "gh auth login" in the container (or set COPILOT_GITHUB_TOKEN):\n' >&2
    printf '           rm %s\n' "$(_q "$f")" >&2
    return 0
  fi
  read -r ino _ < <(ls -di "$f" 2>/dev/null) || ino=""
  read -r -a tp <<< "$(_timeout_prefix "$secs")"
  out="$("${tp[@]}" "${BASH:-bash}" -c "set -uo pipefail; $_gh_read_prog" _ "$f" "$ino" 2>/dev/null)" || rc=$?
  case "$rc:$out" in
    "0:ok "*) printf '%s' "${out#ok }" ;;
    0:unreadable) printf 'WARNING: %s cannot be read, so no Copilot token is taken from it.\n' "$(_term "$f")" >&2 ;;
    0:changed) printf 'WARNING: %s changed while it was being opened, so no Copilot token is read from it.\n' "$(_term "$f")" >&2 ;;
    *) printf 'WARNING: %s could not be read within %s s (was a FIFO put there?), so no Copilot token\n' "$(_term "$f")" "$secs" >&2
       printf '         is taken from it.\n' >&2 ;;
  esac
  return 0
}

run_container() {
  _ac_settings_hold || exit 1
  check_config
  validate_sandbox_ids
  # In the launcher's own shell, before any read: the pointer checks below read
  # a checkout's config in $(…), where neither answer would be kept (GIT-25).
  # The procfs mounts first (_wm_proc, GIT-115): pointer_already_mounted_as walks
  # pointers here, before launcher_ro_overlay reads them, in <(…) subshells that
  # could keep no cache of their own.
  _rd_prep; _git_usable || true; _win_mounts
  # The group is checked before anything is made: a REPOS :rwcopy volume, the
  # output directories (review of batch 11). `host` is refused, and so is a group
  # directory that is a link: through one the container gets whatever it points
  # at, your real $HOME's dot-directories among them, as the removed host group
  # did — and the git scan, which skips the group's own directories, skipped what
  # lay under the link's target (G92).
  local group="${AI_CONTAINER_GROUP:-default}" _gsf
  if [[ "$group" == host ]]; then
    _gsf="$(host_group_source "$script_dir")"
    [[ -z "$_gsf" ]] || printf 'NOTE: AI_CONTAINER_GROUP=host is set in %s.\n' "$(_term "$_gsf")" >&2
  fi
  validate_group_name "$group"
  local _gr="$HOME/.ai-containers/$group" _glt _ghome _gpar _ghid
  _ghome="$(cd "$HOME" 2>/dev/null && pwd -P)" || _ghome=""
  # $HOME's device:inode: an alias of it by another path — a bind mount, a macOS
  # firmlink, another case on a case-insensitive filesystem — has the same pair
  # where its path differs (LNCH-19).
  _ghid="$(_launcher_dev_ino "$HOME/.")" || _ghid=""
  if [[ -L "$_gr" ]]; then
    _glt="$(cd "$_gr" 2>/dev/null && pwd -P)" || _glt=""
    _gpar="$(cd "$HOME/.ai-containers" 2>/dev/null && pwd -P)" || _gpar=""
    printf 'ERROR: the group directory %s is a link%s; a group must be a directory of its own:\n' \
      "$(_q "$_gr")" "${_glt:+ (to $(_q "$_glt"))}" >&2
    printf '       through a link the container gets whatever it points at, writable.\n' >&2
    # The way out depends on where it leads: `cp -a` of $HOME would copy the whole
    # home, every other group with it (review of 18011da; G92).
    if [[ ! -e "$_gr" ]]; then
      printf '       It leads nowhere: remove it (rm %s) and launch again.\n' "$(_q "$_gr")" >&2
    elif [[ -z "$_glt" ]]; then
      printf '       It leads to something that is not a directory you can enter: remove it (rm %s)\n' "$(_q "$_gr")" >&2
      printf '       and launch again.\n' >&2
    elif [[ "$_glt" == "$_ghome" ]] || { [[ -n "$_ghid" ]] && [[ "$(_launcher_dev_ino "$_gr/.")" == "$_ghid" ]]; }; then
      printf '       It leads to your home directory. Remove it (rm %s) and launch with\n' "$(_q "$_gr")" >&2
      printf '       AI_CONTAINER_GROUP_INIT=from:host, which makes the group as a copy of your credentials.\n' >&2
    elif [[ "${_glt%/*}" == "$_gpar" && "${_glt##*/}" == [a-z0-9]* && "${_glt#"$_gpar/"}" != *[!a-z0-9-]* && ${#_glt} -le $(( ${#_gpar} + 33 )) && "${_glt##*/}" != host ]]; then
      printf '       It leads to the group %s: use AI_CONTAINER_GROUP=%s, or remove the link (rm %s)\n' \
        "$(_q "${_glt##*/}")" "$(_q "${_glt##*/}")" "$(_q "$_gr")" >&2
      printf '       and launch with AI_CONTAINER_GROUP_INIT=from:%s for a copy of it.\n' "$(_q "${_glt##*/}")" >&2
    elif [[ -n "$_ghome" && "$_glt" == "$_ghome"/* ]]; then
      # Inside $HOME: a directory of yours, the group's own made beside it.
      printf '       Remove the link (rm %s) and launch again: the group is made as a directory of its own.\n' "$(_q "$_gr")" >&2
    else
      printf '       To keep groups on another disk, link ~/.ai-containers itself, not one group.\n' >&2
    fi
    exit 1
  fi
  # A group directory that IS your home by another route — ~/.ai-containers moved
  # to $HOME's parent and the group named after $HOME — mounts the real
  # dot-directories as surely as a link (review of 18011da; G92).
  if [[ -d "$_gr" ]] && { { [[ -n "$_ghome" ]] && [[ "$(cd "$_gr" 2>/dev/null && pwd -P)" == "$_ghome" ]]; } \
       || { [[ -n "$_ghid" ]] && [[ "$(_launcher_dev_ino "$_gr/.")" == "$_ghid" ]]; }; }; then
    printf 'ERROR: the group directory %s is your home directory; the container would get your\n' "$(_q "$_gr")" >&2
    printf '       real dot-directories, writable. Pick another group name, or move ~/.ai-containers.\n' >&2
    exit 1
  fi
  local mode="$1"
  local primary_arg="${2:-}"
  # Host directory where sandbox.sh was invoked. Agent outputs (.agent-blocked,
  # .agent-discovery) are written here so they persist host-visibly beside the
  # container files. These dirs are git- and docker-ignored.
  local launch_dir="$PWD"
  local capture_enabled="0"

  if [[ -n "${SSH_SCOPE_DIR:-}" ]]; then
    echo "Note: SSH_SCOPE_DIR is no longer used; .ssh is now part of the group at ~/.ai-containers/<group>/.ssh/. See CHANGELOG." >&2
  fi

  local capabilities=(--cap-add=NET_ADMIN --cap-add=NET_RAW)
  [[ "$mode" == "open" ]] && capabilities=()
  # Every launch bind-mounts host directories, and an SELinux daemon denies a
  # labelled container both those and the firewall's kernel modules
  # (sandbox-common.sh: selinux_security_opt()). Asked before anything is created,
  # so an unknown SELINUX_LABEL refuses the launch cleanly.
  local selinux_opt
  selinux_opt="$(selinux_security_opt)" || exit 1
  case "${SANDBOX_MOUNT_TIME_CHECK:-on}" in
    on|off) ;;
    *) printf 'ERROR: SANDBOX_MOUNT_TIME_CHECK takes on or off; it is: %s\n' "$(_term "$SANDBOX_MOUNT_TIME_CHECK")" >&2; exit 1 ;;
  esac
  case "${SANDBOX_GIT_LOCK:-}" in
    ""|off) ;;
    on) [[ "$OSTYPE" == darwin* ]] || printf 'NOTE: SANDBOX_GIT_LOCK=on does nothing on this computer: only a Mac can lock files like that.\n' >&2 ;;
    *) printf 'ERROR: SANDBOX_GIT_LOCK takes on or off; it is: %s\n' "$(_term "$SANDBOX_GIT_LOCK")" >&2; exit 1 ;;
  esac
  # What a launch that was killed has left locked, before this one looks at any file.
  _git_locks_clean
  local sandbox_username="${SANDBOX_USER:-$(id -un)}"
  local dev_home="/home/$sandbox_username"

  # Agent outputs → host launch dir, surfaced under the /workspace umbrella.
  # Mounted writable, and docker follows a link there: one the agent left in the
  # launch dir in an earlier session (launched from the project root, the launch
  # dir is the agent's to write) mounted wherever it pointed — a launcher, ~/.ssh
  # — writable for the agent (automated security review of 8da6755; T60). A link,
  # or anything but a directory, refuses the launch.
  local output_mount_flags=() output_dirs=() _od
  for _od in .agent-discovery .agent-blocked; do
    [[ "$mode" == discovery && "$_od" == .agent-discovery ]] || [[ "$mode" == restricted && "$_od" == .agent-blocked ]] || continue
    if [[ -L "$launch_dir/$_od" ]] || { [[ -e "$launch_dir/$_od" ]] && [[ ! -d "$launch_dir/$_od" ]]; }; then
      printf 'ERROR: %s is not a directory (a link, or something else), and it would be mounted\n' "$(_term "$launch_dir/$_od")" >&2
      printf '       writable for the agent wherever it leads; refusing the launch. Remove it on the host.\n' >&2
      exit 1
    fi
    # In the folder this launcher runs in, whatever is in its place by name.
    mkdir -p "./$_od"
    _bind_add output_mount_flags "$launch_dir/$_od" "/workspace/$_od" "" "the output directory"; output_dirs+=("$_od")
  done
  [[ "$mode" != discovery ]] || capture_enabled="1"
  # open: no firewall capture, no output mounts.

  # Names already claimed under the /workspace umbrella (collision detection).
  local -A repos_used=()
  local -A repo_mode=()
  # Resolved host source of each mounted PATH-backed repo, keyed by repo name.
  # A host pointer (VAULT_PATH/SPECS_PATH/DOCS_PATH/ARCHITECTURE_REPO_PATH)
  # naming a directory that is ALREADY mounted under some repo name must
  # re-point at that mount rather than mount it twice or refuse to start — see
  # pointer_already_mounted_as below.
  local -A repo_source_real=()
  # Same, for GIT-sourced repos: the registry holds a URL, so identity is proven
  # by comparing the pointer directory's own `origin` against it.
  local -A repo_source_url=()

  # ── Primary working directory (positional arg) ──────────────────────────────
  #   @name     → registered repo <name> becomes the working dir (must be writable)
  #   host path → mounted at /workspace/<basename> (rw) and used as the working dir
  #   (omitted) → the /workspace umbrella itself
  local workdir="/workspace"
  local primary_repo="" primary_path=""
  local -a marks_off=()            # EXTRA_MOUNTS entries marked :copy, with copies off
  if [[ -n "$primary_arg" ]]; then
    if [[ "${primary_arg:0:1}" == "@" ]]; then
      primary_repo="${primary_arg#@}"
      validate_repo_name "$primary_repo" || exit 1
      if ! repo_is_registered "$primary_repo"; then
        printf "ERROR: primary repo '%s' (selected with @) is not registered.\n" "$primary_repo" >&2
        printf "       Add it first:   ./repo.sh add %s <host-path-or-git-url>\n" "$primary_repo" >&2
        printf "       See registered: ./repo.sh list\n" >&2
        exit 1
      fi
      workdir="/workspace/$primary_repo"
    else
      primary_path="$(resolve_path "${primary_arg/#\~/$HOME}")"
      if [[ ! -d "$primary_path" ]]; then
        printf 'ERROR: primary workspace directory does not exist: %s\n' "$primary_arg" >&2
        exit 1
      fi
      _host_way_add "the working directory" "${primary_arg/#\~/$HOME}" "$primary_path"
      workdir="/workspace/$(basename "$primary_path")"
    fi
  fi

  # ── EXTRA_MOUNTS: ad-hoc host bind mounts at /workspace/<basename> ───────────
  local extra_mount_flags=()
  if [[ -n "${EXTRA_MOUNTS:-}" ]]; then
    while LC_ALL=C IFS= read -r entry; do
      local dir opt real_dir base marked=""
      # A trailing `:<options>` is the mode, as `-v` reads it (`:ro`, `:rw`,
      # `:ro,z`, …); anything else after a ':' is part of the path, a directory
      # named `a:b` say (bugs review LNCH-22).
      dir="$entry"; opt="rw"
      if [[ "$entry" == *:* ]] && _bind_opts_ok "${entry##*:}"; then
        dir="${entry%:*}"; opt="${entry##*:}"
      fi
      # `:copy` marks the entry to be copied, and a copy is there to be written to.
      if [[ ",$opt," == *,copy,* ]]; then
        if [[ "$opt" != copy ]]; then
          printf 'ERROR: EXTRA_MOUNTS entry %s: copy stands alone, since a copy is always read-write.\n' "$(_term "$entry")" >&2
          exit 1
        fi
        opt="rw"; marked=1
      fi
      real_dir="$(resolve_path "${dir/#\~/$HOME}")"
      if [[ ! -d "$real_dir" ]]; then
        printf 'ERROR: EXTRA_MOUNTS path does not exist: %s\n' "$(_term "$dir")" >&2
        if [[ -n "$marked" && -d "${entry/#\~/$HOME}" ]]; then
          printf '       :copy at the end is a mark. For the folder of that name put its mode behind it: %s:rw\n' "$(_term "$entry")" >&2
        fi
        exit 1
      fi
      _host_way_add "EXTRA_MOUNTS entry" "${dir/#\~/$HOME}" "$real_dir"
      base="$(basename "$dir")"
      if [[ -n "${repos_used[$base]:-}" ]]; then
        printf "ERROR: name '%s' (EXTRA_MOUNTS) collides with %s at /workspace/%s.\n" "$(_term "$base")" "${repos_used[$base]}" "$(_term "$base")" >&2
        exit 1
      fi
      repos_used["$base"]="EXTRA_MOUNTS"
      if [[ -n "$marked" ]]; then
        _copies_marked+=("$real_dir")
        if [[ -d "${entry/#\~/$HOME}" ]]; then
          printf 'WARNING: %s is taken for %s with the mark :copy, and there is a folder of the whole name too.\n' "$(_term "$entry")" "$(_term "$dir")" >&2
          printf '         For that one put its mode behind it: %s:rw\n' "$(_term "$entry")" >&2
        fi
        if [[ "$_copies_mode" == off && -z "$_copies_want" ]]; then
          marks_off+=("$entry")
        fi
      fi
      _bind_add extra_mount_flags "$real_dir" "/workspace/$base" "$opt" "EXTRA_MOUNTS entry"
    done < <(split_env_list "$EXTRA_MOUNTS")
    _marks_off_say ${marks_off[@]+"${marks_off[@]}"}
  fi

  # Primary given as a host path → bind-mount it (rw) as a /workspace sibling.
  if [[ -n "$primary_path" ]]; then
    local pbase; pbase="$(basename "$primary_path")"
    if [[ -n "${repos_used[$pbase]:-}" ]]; then
      printf "ERROR: primary path basename '%s' collides with %s at /workspace/%s.\n" "$(_term "$pbase")" "${repos_used[$pbase]}" "$(_term "$pbase")" >&2
      exit 1
    fi
    repos_used["$pbase"]="primary"
    _bind_add extra_mount_flags "$primary_path" "/workspace/$pbase" rw "the primary"
  fi

  # ── REPOS: attach registered repo volumes at /workspace/<name> ───────────────
  local repo_mount_flags=()
  # For _launch_in_copies, which can put a copy in the place of one: their names in order, the
  # folder of each that is bound from the host, what the launch says of each, and the places of
  # those that got a copy.
  local -a repo_order=() repo_lines=()
  local -A repo_bind=() repo_copied=()
  local git_optional_locks_env=()
  # Effective list = REPOS, plus the @primary repo (as :rw) if not already
  # listed. split_env_list (defined above) does the actual splitting; see
  # its own header for why this is not `read -r -a … <<<` any more.
  local repos_list=() _repos_entry
  if [[ -n "${REPOS:-}" ]]; then
    while LC_ALL=C IFS= read -r _repos_entry; do
      repos_list+=("$_repos_entry")
    done < <(split_env_list "$REPOS")
  fi
  if [[ -n "$primary_repo" ]]; then
    local _found=0 _e
    for _e in ${repos_list[@]+"${repos_list[@]}"}; do
      [[ "${_e%%:*}" == "$primary_repo" ]] && _found=1
    done
    (( _found )) || repos_list+=("$primary_repo:rw")
  fi

  # ── Host-pointer @name desugar ───────────────────────────────────────────────
  # DOCS_PATH/SPECS_PATH/ARCHITECTURE_REPO_PATH may name a registered repo volume
  # (@name); treat it like a REPOS entry so the loop below mounts it at
  # /workspace/<name> (reusing an existing entry instead of double-mounting).
  # Host-path forms are handled after the loop.
  local docs_kind="" docs_src="" docs_mode=""
  local specs_kind="" specs_src="" specs_mode=""
  local arch_kind="" arch_src="" arch_mode=""
  local PTR_KIND PTR_SRC PTR_MODE _entry docs_entry="" specs_rw=""
  if [[ -n "${DOCS_PATH:-}" ]]; then
    parse_pointer_spec "$DOCS_PATH" ro 1
    docs_kind="$PTR_KIND"; docs_src="$PTR_SRC"; docs_mode="$PTR_MODE"
    if [[ "$docs_kind" == "volume" ]]; then
      _entry="$(pointer_repo_entry "$docs_src" "$docs_mode" ${repos_list[@]+"${repos_list[@]}"})"
      [[ -n "$_entry" ]] && { repos_list+=("$_entry"); docs_entry=1; }
    fi
  fi
  if [[ -n "${SPECS_PATH:-}" ]]; then
    parse_pointer_spec "$SPECS_PATH" rw 0
    specs_kind="$PTR_KIND"; specs_src="$PTR_SRC"; specs_mode="$PTR_MODE"
    if [[ "$specs_kind" == "volume" ]]; then
      # With copies on, the specs are a copy, there to be written to. That DOCS_PATH names the same
      # repository, and comes first, is no wish to have that read-only, but where it says :ro. The
      # entry stays as it is, for the repository itself, and only a copy in its place is writable
      # (_launch_copies_mount).
      if [[ -n "$docs_entry" && "$docs_src" == "$specs_src" && "$docs_mode" == ro && "$DOCS_PATH" != *:ro ]] \
         && [[ "$_copies_mode" != off || -n "$_copies_want" ]]; then
        specs_rw="$specs_src"
      else
        _entry="$(pointer_repo_entry "$specs_src" "$specs_mode" ${repos_list[@]+"${repos_list[@]}"})"
        [[ -n "$_entry" ]] && repos_list+=("$_entry")
      fi
    fi
  fi
  if [[ -n "${ARCHITECTURE_REPO_PATH:-}" ]]; then
    parse_pointer_spec "$ARCHITECTURE_REPO_PATH" ro 1
    arch_kind="$PTR_KIND"; arch_src="$PTR_SRC"; arch_mode="$PTR_MODE"
    if [[ "$arch_kind" == "volume" ]]; then
      _entry="$(pointer_repo_entry "$arch_src" "$arch_mode" ${repos_list[@]+"${repos_list[@]}"})"
      [[ -n "$_entry" ]] && repos_list+=("$_entry")
    fi
  fi
  if [[ ${#repos_list[@]} -gt 0 ]]; then
    local ws_tag; ws_tag="$(workcopy_tag "$launch_dir")"
    # Every entry's volumes are checked before ANY is seeded or mounted: a repo
    # volume is found by name, and under a nested REPO_VOLUME_PREFIX two repos'
    # names collide, a working copy's (`<base>--wc-<tag>`) as much as a base
    # volume's. Attaching would hand the agent ANOTHER repo's data, :rw included
    # (bugs review REPO-13; repo.sh refuses it the same way, REPO-11). An
    # unlabelled volume, made before labels, names no owner.
    local _pe _pn _pm _prec
    for _pe in "${repos_list[@]}"; do
      _pn="${_pe%%:*}"; _pm="ro"; [[ "$_pe" == *:* ]] && _pm="${_pe##*:}"
      _prec="$(repo_registry_lookup "$_pn" 2>/dev/null)" || continue
      [[ "$(repo_record_backend "$_prec")" == "bind" ]] && continue
      _repo_volume_foreign "$_pn" "$(repo_volume_name "$_pn")"
      [[ "$_pm" == "rwcopy" ]] && _repo_volume_foreign "$_pn" "$(repo_workcopy_volume_name "$_pn" "$ws_tag")"
    done
    local -a repo_marks_off=()
    for entry in "${repos_list[@]}"; do
      local rname rmode
      rname="${entry%%:*}"
      # No mode given is no `:` (pointer_repo_entry(), LNCH-34).
      rmode="ro"; [[ "$entry" == *:* ]] && rmode="${entry##*:}"

      if ! validate_repo_name "$rname"; then
        exit 1
      fi
      if [[ "$rmode" != "ro" && "$rmode" != "rw" && "$rmode" != "rwcopy" && "$rmode" != "copy" ]]; then
        printf "ERROR: REPOS entry '%s' has invalid mode '%s' (expected :ro, :rw, :copy, or :rwcopy).\n" "$entry" "$rmode" >&2
        exit 1
      fi
      if [[ -n "${repos_used[$rname]:-}" ]]; then
        printf "ERROR: name '%s' is used by both %s and REPOS — they both mount at /workspace/%s.\n" \
          "$rname" "${repos_used[$rname]}" "$rname" >&2
        exit 1
      fi
      if ! repo_is_registered "$rname"; then
        printf "ERROR: REPOS entry '%s' is not a registered repo.\n" "$rname" >&2
        printf "       Add it first:   ./repo.sh add %s <host-path-or-git-url>\n" "$rname" >&2
        printf "       See registered: ./repo.sh list\n" >&2
        exit 1
      fi

      # `:copy` marks the entry to be copied, and a copy is there to be written to.
      if [[ "$rmode" == copy ]]; then
        rmode=rw
        if [[ "$_copies_mode" == off && -z "$_copies_want" ]]; then repo_marks_off+=("$entry"); else _copies_marked_repos[$rname]=1; fi
      fi

      repos_used["$rname"]="REPOS"
      repo_mode["$rname"]="$rmode"; repo_order+=("$rname")
      local rrecord rsource rbackend
      rrecord="$(repo_registry_lookup "$rname")"
      rsource="$(repo_record_field "$rrecord" 3)"
      rbackend="$(repo_record_backend "$rrecord")"
      # Only a path-sourced repo has a host directory to compare against; a
      # git-sourced one records a URL, and nothing here can prove that a host
      # path is the same checkout.
      if [[ "$(repo_record_field "$rrecord" 2)" == "path" ]]; then
        repo_source_real["$rname"]="$(resolve_path "${rsource/#\~/$HOME}")"
      else
        repo_source_url["$rname"]="$(normalise_git_url "$rsource")"
      fi

      if [[ "$rbackend" == "bind" ]]; then
        # Linux + path source: bind-mount the registered host path directly
        # (native speed here, no volume). :rw is a live host dir.
        if [[ "$rmode" == "rwcopy" ]]; then
          printf "ERROR: repo '%s': :rwcopy needs a volume backend, but this host bind-mounts it.\n" "$rname" >&2
          printf "       Use :rw for a live bind mount, or set REPO_BACKEND=volume for an isolated copy.\n" >&2
          exit 1
        fi
        local rreal; rreal="$(resolve_path "$rsource")"
        _host_way_add "repo '$rname' bind source" "$rsource" "$rreal"
        if [[ ! -d "$rreal" ]]; then
          printf "ERROR: repo '%s' bind source does not exist on this host: %s\n" "$rname" "$rsource" >&2
          printf "       Re-point it: ./repo.sh rm %s && ./repo.sh add %s <host-path>\n" "$rname" "$rname" >&2
          exit 1
        fi
        _bind_add repo_mount_flags "$rreal" "/workspace/$rname" "$rmode" "repo '$rname' bind source"
        repo_bind["$rname"]="$rreal"
        _repo_say "$rname" "$rmode, bind $rreal"
      else
        if ! repo_volume_exists "$rname"; then
          printf "ERROR: repo '%s' is registered but its docker volume (%s) is missing.\n" \
            "$rname" "$(repo_volume_name "$rname")" >&2
          printf "       Re-seed it: ./repo.sh sync %s   (or ./repo.sh rm %s && ./repo.sh add ...)\n" "$rname" "$rname" >&2
          exit 1
        fi
        local base_vol; base_vol="$(repo_volume_name "$rname")"
        case "$rmode" in
          ro)
            # Shared, read-only: many containers mount the same single copy.
            repo_mount_flags+=(-v "$base_vol:/workspace/$rname:ro")
            _repo_say "$rname" "ro, shared volume $base_vol"
            ;;
          rw)
            # Shared base, writable directly — no copy. Intended for a single
            # writer; concurrent :rw writers to one repo can wedge git state
            # (use :rwcopy for isolated concurrent writers).
            repo_mount_flags+=(-v "$base_vol:/workspace/$rname")
            _repo_say "$rname" "rw, shared base volume $base_vol"
            ;;
          rwcopy)
            # Isolated, per-workspace writable working copy seeded from the base.
            local wc_vol; wc_vol="$(repo_workcopy_volume_name "$rname" "$ws_tag")"
            seed_workcopy_volume "$base_vol" "$wc_vol" "$rname" "$launch_dir"
            repo_mount_flags+=(-v "$wc_vol:/workspace/$rname")
            _repo_say "$rname" "rwcopy, working copy $wc_vol"
            ;;
        esac
      fi
    done
    _marks_off_say ${repo_marks_off[@]+"${repo_marks_off[@]}"}
    # Read-only repo mounts can break git operations that want to write .git;
    # disabling optional locks keeps log/blame/status working read-only.
    git_optional_locks_env=(-e GIT_OPTIONAL_LOCKS=0)
  fi

  # The working directory must be writable when a primary repo is selected.
  if [[ -n "$primary_repo" ]]; then
    case "${repo_mode[$primary_repo]:-}" in
      rw|rwcopy) : ;;
      ro)
        printf "ERROR: primary repo '%s' is attached :ro, but the working directory must be writable.\n" "$primary_repo" >&2
        printf "       Use REPOS=\"%s:rw\" (or :rwcopy), or drop it from REPOS to attach it writable automatically.\n" "$primary_repo" >&2
        exit 1
        ;;
    esac
  fi

  # ── Copies: this launch's own, in the place of your folders ─────────────────
  # From here on the working directory, a marked EXTRA_MOUNTS entry and the specs
  # are the copies, wherever this launch has one.
  if [[ "$_copies_mode" != off || -n "$_copies_want" ]]; then
    _launch_in_copies; trap - INT; _repo_said
    if [[ -n "$specs_rw" && -z "${repo_copied["/workspace/$specs_rw"]:-}" ]]; then
      printf "NOTE: repo '%s' is already mounted (ro); the pointer's :rw is ignored.\n" "$specs_rw" >&2
    fi
  else _launch_copies_off; fi

  # Corpus names collected for one consolidated qmd nudge (see below).
  local qmd_corpora=()

  # ── Personal vault → /workspace/vault ────────────────────────────────────────
  local vault_mount_flags=()
  local vault_env_args=()
  if [[ -n "${VAULT_PATH:-}" ]]; then
    local vault_real
    vault_real="$(resolve_path "${VAULT_PATH/#\~/$HOME}")"
    _host_way_add VAULT_PATH "${VAULT_PATH/#\~/$HOME}" "$vault_real"
    _copy_instead vault_real
    if [[ -d "$vault_real" ]]; then
      local vault_at vault_wd="" vault_mode=rw vault_why="" vault_obs="$vault_real/.obsidian"
      # The vault IS the working directory: a host path, or an @repo bound from
      # it (a volume-backed one is a copy; the vault itself may still be mounted
      # writable elsewhere). The user's way to let the agent write Obsidian's
      # plugins and scripts: its .obsidian stays writable, VAULT_PATH points at
      # the working directory, as SPECS_PATH and DOCS_PATH do (mounted a second
      # time at /workspace/vault, a vault folder named "vault" was refused as a
      # name clash), and GIT-41 judges it as the working directory.
      if [[ -n "$primary_path" && "$primary_path" -ef "$vault_real" ]] \
         || [[ -n "$primary_repo" && -n "${repo_source_real[$primary_repo]:-}" \
               && "${repo_source_real[$primary_repo]}" -ef "$vault_real" \
               && "$(repo_record_backend "$(repo_registry_lookup "$primary_repo")")" == bind ]]; then
        vault_wd=1
      fi
      # Otherwise its .obsidian is kept read-only in every writable mount that
      # exposes the vault: Obsidian runs the plugins there, unsandboxed, with your
      # rights (bugs review LNCH-36). One that cannot be — no directory, or one
      # you cannot list — makes the vault's own mount read-only, and a writable
      # mount still exposing it refuses the launch (launcher_ro_overlay). A link
      # refuses the launch here: judging where it leads, its links, hard links and
      # FIFOs without an overlay there, failed open three reviews running (the
      # user's choice, 2026-12-03).
      if [[ -z "$vault_wd" ]]; then
        _obs_vault="$vault_real"
        if [[ -L "$vault_obs" ]]; then
          _obs_link_refuse "$vault_obs"
        elif [[ -e "$vault_obs" && ! -d "$vault_obs" ]]; then _obs_bad="notdir"
        elif [[ -d "$vault_obs" && ( ! -r "$vault_obs" || ! -x "$vault_obs" ) ]]; then _obs_bad="unlist"
        fi
      fi
      if [[ -n "$vault_wd" ]]; then
        vault_env_args+=(-e "VAULT_PATH=$workdir")
        qmd_corpora+=("VAULT_PATH")
      elif vault_at="$(pointer_already_mounted_as "$vault_real")"; then
        vault_env_args+=(-e "VAULT_PATH=/workspace/$vault_at")
        qmd_corpora+=("VAULT_PATH")
      elif [[ -n "${repos_used[vault]:-}" ]]; then
        printf "ERROR: name 'vault' is used by %s, but VAULT_PATH also mounts at /workspace/vault.\n" "${repos_used[vault]}" >&2
        printf "       They are different directories; rename the repo or point VAULT_PATH elsewhere.\n" >&2
        exit 1
      else
        # Read-only where nothing in it can be protected (LNCH-35), or where its
        # .obsidian cannot be. Decided here, before launcher_ro_overlay makes
        # anything in a repository it protects.
        vault_why="$(_pointer_ro_why "$vault_real")"
        [[ -n "$vault_why" ]] || vault_why="$_obs_bad"
        if [[ -n "$vault_why" ]]; then
          vault_mode=ro
          _pointer_ro_warn VAULT_PATH "$vault_real" /workspace/vault "$vault_why"
        fi
        _bind_add vault_mount_flags "$vault_real" /workspace/vault "$vault_mode" VAULT_PATH
        vault_env_args+=(-e VAULT_PATH=/workspace/vault)
        qmd_corpora+=("VAULT_PATH")
      fi
    else
      _pointer_missing VAULT_PATH "$VAULT_PATH" "$vault_real"
    fi
  fi

  # ── Specs repo → /workspace/specs (host path) or /workspace/<name> (@name) ────
  local specs_mount_flags=()
  local specs_env_args=()
  if [[ -n "${SPECS_PATH:-}" ]]; then
    if [[ "$specs_kind" == "volume" ]]; then
      # Mounted by the repo loop at /workspace/<name>; just re-export the pointer.
      specs_env_args+=(-e "SPECS_PATH=/workspace/$specs_src")
      qmd_corpora+=("SPECS_PATH")
    else
      local specs_real
      specs_real="$(resolve_path "${specs_src/#\~/$HOME}")"
      _host_way_add SPECS_PATH "${specs_src/#\~/$HOME}" "$specs_real"
      _copy_instead specs_real
      if [[ -d "$specs_real" ]]; then
        local specs_at
        if [[ -n "$primary_path" && "$specs_real" == "$primary_path" ]]; then
          specs_env_args+=(-e "SPECS_PATH=$workdir")
          qmd_corpora+=("SPECS_PATH")
        elif specs_at="$(pointer_already_mounted_as "$specs_real")"; then
          specs_env_args+=(-e "SPECS_PATH=/workspace/$specs_at")
          qmd_corpora+=("SPECS_PATH")
        elif [[ -n "${repos_used[specs]:-}" ]]; then
          printf "ERROR: name 'specs' is used by %s, but SPECS_PATH also mounts at /workspace/specs.\n" "${repos_used[specs]}" >&2
          printf "       They are different directories; rename the repo or point SPECS_PATH elsewhere.\n" >&2
          exit 1
        else
          # Read-only where nothing in it can be protected (LNCH-35), as VAULT_PATH.
          local specs_mode=rw specs_why
          specs_why="$(_pointer_ro_why "$specs_real")"
          if [[ -n "$specs_why" ]]; then
            specs_mode=ro
            _pointer_ro_warn SPECS_PATH "$specs_real" /workspace/specs "$specs_why"
          fi
          _bind_add specs_mount_flags "$specs_real" /workspace/specs "$specs_mode" SPECS_PATH
          specs_env_args+=(-e SPECS_PATH=/workspace/specs)
          qmd_corpora+=("SPECS_PATH")
        fi
      else
        _pointer_missing SPECS_PATH "$specs_src" "$specs_real"
      fi
    fi
  fi

  # ── Docs repo → /workspace/docs (grounding), /workspace/<name> (@name), or the
  #    working-dir mount when the docs repo IS the working dir ───────────────────
  local docs_mount_flags=()
  local docs_env_args=()
  if [[ -n "${DOCS_PATH:-}" ]]; then
    if [[ "$docs_kind" == "volume" ]]; then
      docs_env_args+=(-e "DOCS_PATH=/workspace/$docs_src")
      qmd_corpora+=("DOCS_PATH")
    else
      local docs_real
      docs_real="$(resolve_path "${docs_src/#\~/$HOME}")"
      _host_way_add DOCS_PATH "${docs_src/#\~/$HOME}" "$docs_real"
      _copy_instead docs_real
      if [[ -n "$primary_path" && "$docs_real" == "$primary_path" ]]; then
        # Docs repo IS the working dir: already mounted rw by the primary at
        # $workdir. Re-point DOCS_PATH there; any :ro/:rw suffix is moot.
        docs_env_args+=(-e "DOCS_PATH=$workdir")
        qmd_corpora+=("DOCS_PATH")
      elif [[ -d "$docs_real" ]]; then
        local docs_at
        if docs_at="$(pointer_already_mounted_as "$docs_real")"; then
          # Same checkout, already attached as a repo. Re-point at that mount —
          # and note its mode wins: attached :rw, the docs are writable, which is
          # correct when that repo IS what you are working in. The :ro default
          # applies to a docs repo mounted BY this pointer, not to one you have
          # deliberately attached for editing.
          docs_env_args+=(-e "DOCS_PATH=/workspace/$docs_at")
          qmd_corpora+=("DOCS_PATH")
        elif [[ -n "${repos_used[docs]:-}" ]]; then
          printf "ERROR: name 'docs' is used by %s, but DOCS_PATH also mounts at /workspace/docs.\n" "${repos_used[docs]}" >&2
          printf "       They are different directories; rename the repo or point DOCS_PATH elsewhere.\n" >&2
          exit 1
        else
          _bind_add docs_mount_flags "$docs_real" /workspace/docs "$docs_mode" DOCS_PATH
          docs_env_args+=(-e DOCS_PATH=/workspace/docs)
          qmd_corpora+=("DOCS_PATH")
        fi
      else
        _pointer_missing DOCS_PATH "$docs_src" "$docs_real"
      fi
    fi
  fi

  # ── Architecture repo → /workspace/architecture (grounding), /workspace/<name>
  #    (@name), or the working-dir mount when it IS the working dir ─────────────
  # Same grammar and re-point rules as DOCS_PATH, and read-only by default for
  # the same reason: workflows ground against it. The NAME comes from
  # product-architecture's own tooling (its MCP server and slash commands read
  # ARCHITECTURE_REPO_PATH as the repository root), so it is re-exported under
  # that name, at that root, for them to work in here unchanged.
  local arch_mount_flags=()
  local arch_env_args=()
  if [[ -n "${ARCHITECTURE_REPO_PATH:-}" ]]; then
    if [[ "$arch_kind" == "volume" ]]; then
      arch_env_args+=(-e "ARCHITECTURE_REPO_PATH=/workspace/$arch_src")
      qmd_corpora+=("ARCHITECTURE_REPO_PATH")
    else
      local arch_real
      arch_real="$(resolve_path "${arch_src/#\~/$HOME}")"
      _host_way_add ARCHITECTURE_REPO_PATH "${arch_src/#\~/$HOME}" "$arch_real"
      _copy_instead arch_real
      if [[ -n "$primary_path" && "$arch_real" == "$primary_path" ]]; then
        # It IS the working dir: already mounted rw at $workdir, so the :ro
        # default and any suffix are moot — authoring an ADR there just works.
        arch_env_args+=(-e "ARCHITECTURE_REPO_PATH=$workdir")
        qmd_corpora+=("ARCHITECTURE_REPO_PATH")
      elif [[ -d "$arch_real" ]]; then
        local arch_at
        if arch_at="$(pointer_already_mounted_as "$arch_real")"; then
          arch_env_args+=(-e "ARCHITECTURE_REPO_PATH=/workspace/$arch_at")
          qmd_corpora+=("ARCHITECTURE_REPO_PATH")
        elif [[ -n "${repos_used[architecture]:-}" ]]; then
          printf "ERROR: name 'architecture' is used by %s, but ARCHITECTURE_REPO_PATH also mounts at /workspace/architecture.\n" "${repos_used[architecture]}" >&2
          printf "       They are different directories; rename the repo or point ARCHITECTURE_REPO_PATH elsewhere.\n" >&2
          exit 1
        else
          _bind_add arch_mount_flags "$arch_real" /workspace/architecture "$arch_mode" ARCHITECTURE_REPO_PATH
          arch_env_args+=(-e ARCHITECTURE_REPO_PATH=/workspace/architecture)
          qmd_corpora+=("ARCHITECTURE_REPO_PATH")
        fi
      else
        _pointer_missing ARCHITECTURE_REPO_PATH "$arch_src" "$arch_real"
      fi
    fi
  fi

  # ── Consolidated qmd search nudge ────────────────────────────────────────────
  # qmd is a single global sandbox.conf toggle, not a per-mount capability, so
  # warn once if any markdown corpus is mounted but in-container search was not
  # baked into the image.
  if [[ ${#qmd_corpora[@]} -gt 0 ]] && ! is_enabled qmd; then
    local qmd_joined
    printf -v qmd_joined '%s, ' "${qmd_corpora[@]}"
    qmd_joined="${qmd_joined%, }"
    printf 'WARNING: qmd=OFF in sandbox.conf, but markdown corpora are mounted (%s). Set qmd=ON and rebuild for in-container search.\n' \
      "$qmd_joined" >&2
  fi

  # ── Group resolution (the name was checked at the top) ─────────────────────
  local group_root
  mkdir -p "$HOME/.ai-containers"
  group_root="$HOME/.ai-containers/$group"
  _group_guard_root="$group_root"
  ensure_group_exists "$group" "$group_root"
  ensure_group_scaffold "$group_root"
  _cd_phys _git_skip_root "$group_root" || _git_skip_root=""

  # ── Credential mounts (enabled components only) ──────────────────────────────
  # Stage git config files into the group directory before mounting. Docker Desktop
  # on macOS (VirtioFS) bind-mounts a specific inode; if git/editors atomically
  # replace the file after the container starts the old inode gets link count 0 and
  # reads fail. Mounting from the group dir (which nothing replaces while running)
  # avoids this. The copy is refreshed on every container start.
  [[ -f "$HOME/.gitconfig"        ]] && cp "$HOME/.gitconfig"        "$group_root/.gitconfig"        2>/dev/null || true
  [[ -f "$HOME/.gitignore_global" ]] && cp "$HOME/.gitignore_global" "$group_root/.gitignore_global" 2>/dev/null || true
  local gitconfig_src="$group_root/.gitconfig"
  local gitignore_src="$group_root/.gitignore_global"
  local config_mount_flags=()
  add_mount_if_exists      config_mount_flags "$group_root/.ssh"         "$dev_home/.ssh"
  add_mount_if_exists      config_mount_flags "$group_root/.agents"      "$dev_home/.agents"
  add_file_mount_if_exists config_mount_flags "$gitconfig_src"           "$dev_home/.gitconfig" ro
  add_file_mount_if_exists config_mount_flags "$gitignore_src"           "$dev_home/.gitignore_global" ro

  if any_enabled github-cli copilot; then
    install -d "$group_root/.config/gh"
    add_mount_if_exists config_mount_flags "$group_root/.config/gh" "$dev_home/.config/gh"
  fi
  if is_enabled copilot; then
    install -d "$group_root/.copilot"
    add_mount_if_exists config_mount_flags "$group_root/.copilot" "$dev_home/.copilot"
  fi
  if is_enabled kiro; then
    install -d "$group_root/.kiro" "$group_root/.local/share/kiro-cli"
    add_mount_if_exists config_mount_flags "$group_root/.kiro"                  "$dev_home/.kiro"
    add_mount_if_exists config_mount_flags "$group_root/.local/share/kiro-cli"  "$dev_home/.local/share/kiro-cli"
  fi
  if is_enabled claude-code; then
    install -d "$group_root/.claude" "$group_root/.local/share/claude"
    [[ -e "$group_root/.claude.json" ]] || printf '{}\n' > "$group_root/.claude.json"
    add_mount_if_exists      config_mount_flags "$group_root/.claude"      "$dev_home/.claude"
    add_file_mount_if_exists config_mount_flags "$group_root/.claude.json" "$dev_home/.claude.json"
    # Claude Code installs natively (agent-tools-reconcile.sh): ~/.local/share/claude holds
    # versions/<v>; the updater's bookkeeping in ~/.local/state/claude rides on the whole
    # ~/.local/state mount below. Group-scoped exactly like ~/.local/share/kiro-cli above,
    # and for the same reason — without it the install is redone on every container start
    # and every self-update dies with the container, which is the whole capability this
    # is meant to restore.
    add_mount_if_exists config_mount_flags "$group_root/.local/share/claude" "$dev_home/.local/share/claude"
  fi
  if is_enabled codex; then
    install -d "$group_root/.codex"
    add_mount_if_exists config_mount_flags "$group_root/.codex" "$dev_home/.codex"
  fi
  if is_enabled gemini; then
    install -d "$group_root/.gemini"
    add_mount_if_exists config_mount_flags "$group_root/.gemini" "$dev_home/.gemini"
  fi
  if is_active heroku-cli; then
    # The plugins `heroku plugins:install` adds.
    install -d "$group_root/.local/share/heroku"
    add_mount_if_exists config_mount_flags "$group_root/.local/share/heroku" "$dev_home/.local/share/heroku"
    # `heroku login` writes ~/.netrc (the container has no keyring), a file directly
    # in the home, so the group keeps that one file, as it does ~/.claude.json. Made
    # here, or docker would make a directory of the name; 0600 from the start. Never
    # filled from yours, which can hold a login for any server.
    # Not with a HEROKU_API_KEY: git reads ~/.netrc before it asks the CLI for the key
    # (measured), so a deploy would use the login, and the agent could read it. A key
    # with fewer rights would limit nothing.
    if [[ -z "${HEROKU_API_KEY:-}" ]]; then
      [[ -e "$group_root/.netrc" ]] || ( umask 077; : > "$group_root/.netrc" )
      add_file_mount_if_exists config_mount_flags "$group_root/.netrc" "$dev_home/.netrc"
    fi
  fi
  if is_active ruby; then
    # A docker volume, never a bind mount — a bind mount cannot host an rvm
    # install on macOS at all. rvm_volume_ensure creates it on first use and
    # migrates a pre-volume ~/.rvm across if one is there.
    local rvm_vol
    if rvm_vol="$(rvm_volume_ensure "$group" "$group_root" "$image_name")"; then
      config_mount_flags+=(-v "$rvm_vol:$dev_home/.rvm")
    else
      printf 'WARNING: no rvm volume for group %s — Ruby will be unavailable.\n' "$group" >&2
    fi
  fi

  # android-sdk=ON: the group's Android SDK volume at ~/Android/Sdk (spec D2), and
  # ANDROID_HOME plus the packages to install for android-sdk-reconcile.sh — on an
  # x86-64 host only, since Google ships the SDK's Linux tools for no other (D15).
  # Elsewhere one WARNING, and the container starts without it.
  local android_env=()
  if is_enabled android-sdk; then
    if host_supports_android_sdk; then
      local sdk_vol sdk_pkgs
      if android_sdk_volume_ensure "$group" sdk_vol; then
        config_mount_flags+=(-v "$sdk_vol:$dev_home/Android/Sdk")
        sdk_pkgs="$(android_sdk_package_names | tr '\n' ' ')"
        android_env=(-e "ANDROID_HOME=$dev_home/Android/Sdk" -e "AI_ANDROID_SDK_PACKAGES=${sdk_pkgs% }")
      else
        printf 'WARNING: no Android SDK volume for group %s — the SDK will be unavailable.\n' "$group" >&2
      fi
    else
      printf 'WARNING: android-sdk=ON: the Android SDK'"'"'s Linux tools are x86-64 only and docker here runs %s; starting without it.\n' \
        "$ANDROID_SDK_ARCH" >&2
    fi
  fi
  if [[ -n "$(runtime_tools_csv)" ]]; then
    install -d "$group_root/.ai-tools"
    add_mount_if_exists config_mount_flags "$group_root/.ai-tools" "$dev_home/.ai-tools"
  fi
  # .yarn/.aws/.azure/.kube are group-scoped like every dir above. They were
  # mounted straight from $HOME until now only because they predate the group
  # system and were never revisited — not because a cloud credential deserves a
  # weaker boundary than a Claude Code token. Two consequences worth naming: a
  # container can no longer write the developer's real AWS/Azure credentials,
  # and `kubectl config use-context` inside the sandbox stops flipping the
  # host's current context out from under whatever else is using it.
  #
  # What a group STARTS with is _copy_group_slice's decision, not this one: an
  # existing group gets an empty dir here, a group bootstrapped from:host or
  # from:<group> inherits the real files. .aws/.azure/.kube are in that slice;
  # .yarn is mounted but deliberately not copied, being a regenerable package
  # cache like .ai-tools and .cache/ms-playwright rather than a credential.
  if is_enabled yarn; then
    install -d "$group_root/.yarn"
    add_mount_if_exists config_mount_flags "$group_root/.yarn" "$dev_home/.yarn"
  fi
  if is_enabled aws-cli; then
    install -d "$group_root/.aws"
    add_mount_if_exists config_mount_flags "$group_root/.aws" "$dev_home/.aws"
  fi
  if is_enabled azure-cli; then
    install -d "$group_root/.azure"
    add_mount_if_exists config_mount_flags "$group_root/.azure" "$dev_home/.azure"
  fi
  if is_enabled kubectl; then
    install -d "$group_root/.kube"
    add_mount_if_exists config_mount_flags "$group_root/.kube" "$dev_home/.kube"
  fi
  # Tool config dirs (dtctl/dtmgd/...) are group-scoped like agent
  # credentials: created lazily in the group and seeded ONCE from the host home
  # if present, so a sandboxed agent never writes the developer's real host
  # config. The seed happens only when the group dir does not yet exist.
  #
  # A tool may split its state over more than one directory (e.g. config in one,
  # credentials in another), so config_dir is a space-separated LIST.
  local _tname _cdir; local -a _cdirs
  while IFS= read -r _tname; do
    is_active "$_tname" || continue
    tools_read_descriptor "$_tname" || continue
    [[ -n "$TOOL_config_dir" ]] || continue
    # config_dir may list several space-separated paths. Split with read -ra
    # rather than an unquoted expansion: bare word-splitting also GLOBS, so a
    # descriptor containing a metacharacter would expand against the launch dir.
    read -ra _cdirs <<< "$TOOL_config_dir"
    for _cdir in "${_cdirs[@]}"; do
      # A dangling link here is what the old `cp -a` of a relative link left:
      # the launcher's own artefact, so it is replaced, not tripped over.
      if [[ -L "$group_root/$_cdir" && ! -e "$group_root/$_cdir" ]]; then
        printf 'NOTE: replacing the dangling link %s in the group with a copy.\n' "$(_q "$group_root/$_cdir")" >&2
        rm -f "$group_root/$_cdir"
      fi
      if [[ ! -e "$group_root/$_cdir" && -e "$HOME/$_cdir" ]]; then
        install -d "$(dirname "$group_root/$_cdir")"
        _copy_dereferenced "$HOME/$_cdir" "$group_root/$_cdir"
      else
        install -d "$group_root/$_cdir"
      fi
      add_mount_if_exists config_mount_flags "$group_root/$_cdir" "$dev_home/$_cdir"
    done
  done < <(tools_list_names)
  # ~/.cache and ~/.local/state are mounted whole, whatever sandbox.conf says, so what any
  # tool keeps there survives --rm: qmd's index, the caches of pip, uv and node-gyp (npm's
  # is ~/.npm, not here), Claude Code's updater state. One nested mount per tool left
  # every other tool's cache and state to vanish with the container. Playwright's browser
  # binaries (~500 MB, downloaded at run time into ~/.cache/ms-playwright because only the
  # OS libraries are baked) are the costly case: without this every container start
  # re-downloads them. The cost is paid once per group, not once per project and not once
  # per run.
  install -d "$group_root/.local/state"
  add_mount_if_exists config_mount_flags "$group_root/.local/state" "$dev_home/.local/state"
  # ~/.cache is the group's Docker volume, never a bind of a host folder: a cache is
  # thousands of small files, which a Mac's virtiofs serves one slow request at a time
  # (measured on Colima: a uv install 8-9x slower, creating, reading and deleting small
  # files 40-60x), and GNU tar's `..` placeholder fails there, as on /var/tmp's bind. It
  # is made, and refused when of the name but not the group's, as the temp volume is
  # (sandbox-common.sh: `_group_volume_ensure()`). The launch that makes it fills it once
  # from the host folder the bind was (cache_volume_copy_old), which keeps qmd's index and
  # Playwright's browsers; that folder itself is never changed or removed.
  # A group this launch made from another first gets that group's qmd index out of its
  # cache volume (cache_volume_copy_qmd), which the copy of the old folder then leaves.
  local cache_vol cache_made
  cache_volume_ensure "$group" cache_vol cache_made || exit 1
  if [[ "$cache_made" == 1 ]]; then
    local cache_uid="${SANDBOX_UID:-$(id -u)}" cache_gid="${SANDBOX_GID:-$(id -g)}"
    if [[ -n "${GROUP_INIT_FROM:-}" ]]; then
      cache_volume_copy_qmd "$GROUP_INIT_FROM" "$cache_vol" "$image_name" "$cache_uid" "$cache_gid"
    fi
    cache_volume_copy_old "$group_root/.cache" "$cache_vol" "$image_name" "$cache_uid" "$cache_gid" "$group"
  fi
  config_mount_flags+=(-v "$cache_vol:$dev_home/.cache")
  # /var/tmp is mounted whole too, and each launch works in a folder of its own
  # inside it (the container's start-up makes it, agent-tmp.sh), so two
  # containers of one group never share scratch files and a container's
  # leftovers can be found by its label. It is the group's Docker volume, never
  # a bind of a host folder: GNU tar holds back a link whose target holds `..`
  # behind a mode-000 placeholder, which macOS virtiofs cannot open, so an
  # archive unpacked into $TMPDIR failed on a Mac — the bug that put ~/.rvm on a
  # volume (sandbox-common.sh: `# ~/.rvm is backed by a Docker NAMED VOLUME`).
  # One that cannot be made, or of the name but not this group's, refuses the
  # launch: `docker run -v` would make it itself, unlabelled, and group.sh, which
  # knows a temp volume by its label, would never take it for the group's.
  local vartmp_vol
  vartmp_vol="$(vartmp_volume_ensure "$group")" || exit 1
  config_mount_flags+=(-v "$vartmp_vol:/var/tmp")
  # The bind version's folder is never mounted, copied or removed here: named,
  # with how to copy it into the volume and how to remove it, at every launch
  # while it is there.
  local _old_vt="$group_root/.var-tmp" _vt_f _vt_v
  if [[ -e "$_old_vt" || -L "$_old_vt" ]]; then
    # The old folder is bound as every bind of a launch is (_bind_mount_arg):
    # `-v` splits at every ':', so a home holding one gets --mount. It lies in
    # the group directory, which this launch binds already, so docker can be
    # handed its name intact.
    _bind_mount_arg _vt_f _vt_v "$_old_vt" /src ro
    # The copy runs as the agent's uid, so what it makes is the agent's: as root
    # it was root's, and on Colima, where root reads a bind's files as 0:0,
    # `cp -a` kept that, so an old 0700 folder was closed to the agent (case
    # 525). Each entry goes INTO /dst, which the start-up keeps root's 1777
    # (entrypoint.sh: `setup_agent_tmp()`), never /src/. onto it, which would
    # carry the old folder's mode and owner onto the volume's top folder.
    printf 'NOTE: %s is no longer mounted: /var/tmp is now the Docker volume %s.\n' "$(_q "$_old_vt")" "$vartmp_vol" >&2
    printf '      To copy what it holds into the volume:\n' >&2
    printf '        docker run --rm --pull=never %s--user %s --entrypoint find %s %s -v %s:/dst %s /src -mindepth 1 -maxdepth 1 -exec cp -dR --preserve=mode,timestamps,links -t /dst {} +\n' \
      "${selinux_opt:+$selinux_opt }" "${SANDBOX_UID:-$(id -u)}:${SANDBOX_GID:-$(id -g)}" \
      "$_vt_f" "$(_q "$_vt_v")" "$vartmp_vol" "$(_q "$image_name")" >&2
    printf '      Then, once nothing in it is needed and no container of group "%s" runs:\n' "$group" >&2
    printf '        rm -rf %s\n' "$(_q "$_old_vt")" >&2
  fi
  # Gradle's and Maven's user homes hold the wrapper distributions (~130 MB per
  # Gradle version) and every dependency a build downloads; with --rm, a start
  # without these mounts fetched all of it again. Gated on ANY JVM key, not on
  # gradle=/maven=: gradlew and mvnw need only a JDK. Mounted but not copied by
  # _copy_group_slice, being caches like .yarn — though gradle.properties and
  # settings.xml can hold repository credentials, which this keeps in the group.
  #
  # Concurrent builds in two containers of one group share the file locks, but
  # Gradle asks a lock's holder to release it over loopback, which does not cross
  # containers: the second build can wait out Gradle's 60 s lock timeout.
  if any_has_versions openjdk graalvm-ce graalvm-oracle kotlin scala maven gradle; then
    local _jvm_dir
    for _jvm_dir in .gradle .m2; do
      install -d "$group_root/$_jvm_dir"
      add_mount_if_exists config_mount_flags "$group_root/$_jvm_dir" "$dev_home/$_jvm_dir"
    done
  fi

  # Resolve COPILOT_GITHUB_TOKEN from the group's gh hosts.yml if not set.
  local copilot_token="${COPILOT_GITHUB_TOKEN:-}"
  if is_enabled copilot && [[ -z "$copilot_token" ]]; then
    copilot_token="$(_group_gh_token "$group_root/.config/gh/hosts.yml")"
    if [[ -z "$copilot_token" ]]; then
      printf 'HINT: No gh auth token found for group "%s".\n' "$group" >&2
      printf '      Run "gh auth login" inside the container to authenticate Copilot CLI.\n' >&2
    fi
  fi

  # Build -p flags from PREVIEW_PORTS.
  local port_flags=()
  if [[ -n "${PREVIEW_PORTS:-}" ]]; then
    while IFS= read -r p; do
      port_flags+=(-p "$p")
    done < <(split_env_list "$PREVIEW_PORTS")
  fi

  local mem_limit mem_reservation mem_swap
  validate_memory_limits

  # A Gradle build of an Android app — Gradle, the Kotlin daemon and, for React
  # Native, a clang++ per CPU — dies by an OOM kill that names nothing useful
  # (spec D13). Measured 2026-12-11 on an Expo SDK 54 app, 4 CPUs: killed at
  # 8 GB after 48 minutes, built at 16 GB in 34.
  if (( ${#android_env[@]} )); then
    local sdk_mem
    if sdk_mem="$(mem_to_bytes "$mem_limit")" && [[ "$sdk_mem" != -1 ]] && (( sdk_mem < 16 * 1024 * 1024 * 1024 )); then
      printf 'NOTE: android-sdk=ON with a memory limit under 16 GB (%s): a React Native build with native code was\n' "$mem_limit" >&2
      printf '      OOM-killed at 8 GB and built at 16 GB (4 CPUs). Set CONTAINER_MEMORY=16g (docs/components/android-sdk.md).\n' >&2
    fi
  fi

  if [[ -z "${CONTAINER_CPUS:-}" && -z "${CONTAINER_MEMORY:-}" ]]; then
    printf 'HINT: running at default limits (%s CPU / %s RAM) — the minimum for a single agent doing light work.\n' "${CONTAINER_CPUS:-1.0}" "$mem_limit" >&2
    printf '      For an agent plus a real build toolchain, CONTAINER_CPUS=4 CONTAINER_MEMORY=8g CONTAINER_MEMORY_SWAP=8g is more comfortable.\n' >&2
  fi

  # Does this image come from the files sitting next to it? Warned about here,
  # at the last moment before the container starts, because that is when the
  # answer is actionable and when somebody is watching the terminal.
  ai_containers_provenance_warn "$image_name" "$script_dir"

  # /dev/shm sizing. Docker's default is 64 MB, and headless Chromium dies on it
  # — the single most common Playwright-in-Docker failure, and one CONTAINER_MEMORY
  # cannot fix, because /dev/shm is a tmpfs sized independently of the memory
  # cgroup: a 16g container still crashes. Playwright's own docs reach for
  # `--ipc=host`, which fixes it by sharing the HOST's IPC namespace; this
  # project does not spend isolation to buy convenience, and --shm-size buys the
  # same result without it.
  #
  # Only passed when something actually needs it, so every container that does
  # not ask for Playwright composes exactly the `docker run` it composed before.
  # CONTAINER_SHM_SIZE overrides, and works on its own for anything else that
  # needs shared memory (it is not tied to this one component's key).
  local shm_flags=()
  if [[ -n "${CONTAINER_SHM_SIZE:-}" ]]; then
    shm_flags=(--shm-size="$CONTAINER_SHM_SIZE")
  elif is_active playwright; then
    shm_flags=(--shm-size=1g)
  fi

  # Container name. CONTAINER_NAME overrides; the default combines the
  # project's name with this process's PID, so several containers started
  # against the very same workspace (e.g. one editing, others
  # read-only-investigating) still get distinct names instead of colliding on
  # Docker's random adjective_surname default — which gives no clue which
  # running container is which task. The PID alone already guarantees
  # uniqueness; the project name is just there for legibility in `docker ps`.
  # launch_dir is "<project>/.ai-containers" (the documented invocation is
  # always `cd <project>/.ai-containers && ./sandbox.sh`), so its basename is
  # ".ai-containers" itself — useless, and Docker rejects a leading '.' in
  # --name outright. dirname(launch_dir) is the project folder.
  local container_name="${CONTAINER_NAME:-}"
  if [[ -z "$container_name" ]]; then
    local proj; proj="$(sanitize_volume_token "$(basename "$(dirname "$launch_dir")")")"
    # Docker requires --name to START with [a-zA-Z0-9]. sanitize_volume_token
    # only fixes disallowed characters, not a disallowed LEADING one — a
    # project folder named e.g. ".hidden" or "-scratch" would still crash the
    # same way ".ai-containers" did. Strip any such leading characters; if
    # nothing alphanumeric is left, fall back to a plain default.
    proj="$(printf '%s' "$proj" | LC_ALL=C sed -E 's/^[^a-zA-Z0-9]+//')"
    [[ -z "$proj" ]] && proj="workspace"
    container_name="${proj}${_launch_set:+-$_launch_set}-$$"
  fi
  printf 'Container name: %s\n' "$(_term "$container_name")" >&2
  # This launch's folder under /var/tmp: date, time and the launcher's pid, so it
  # is unique per launch and TMPDIR (/var/tmp/<this>) stays short enough for the
  # 108-byte limit on a unix socket path.
  local agent_tmp_slot; agent_tmp_slot="$(date +%y%m%d-%H%M%S)-$$"
  # The folders the running containers use, which the start-up's pruning must
  # keep (agent-tmp.sh): their ai-containers.tmpslot labels, from one docker ps
  # at every launch, since the launcher cannot look inside the volume to ask only
  # when there is an old folder. Only a value of the folder-name form is kept,
  # so another tool's label, a path or a value with a space never reaches the
  # start-up. `?` when docker cannot list them: the start-up then removes nothing.
  local agent_tmp_running="" _atr_out _atr_l
  if _atr_out="$(docker ps --filter label=ai-containers.tmpslot \
       --format '{{.Label "ai-containers.tmpslot"}}' 2>/dev/null)"; then
    while IFS= read -r _atr_l; do
      [[ "$_atr_l" =~ ^[0-9]{6}-[0-9]{6}-[0-9]+$ ]] || continue
      agent_tmp_running+="${agent_tmp_running:+ }$_atr_l"
    done <<<"$_atr_out"
  else
    agent_tmp_running="?"
  fi

  # ~/.claude/sessions is the container's own, in memory, and gone with it. Claude Code
  # keeps a file there for each open session, named by its process id alone, and every
  # container counts those from 1: two of a group wrote into one file, and one can take
  # another's for a crash's, so sessions were missing from `claude agents --json`. What
  # the group's folder holds is not touched. It is made here where it is missing, or
  # docker would make it as root. Where it is a link, docker would set the tmpfs up
  # wherever that leads in the container, which the agent of another one can choose: the
  # launch is refused, and the entrypoint looks where the mount landed, should one be put
  # there after this (entrypoint.sh: `verify_claude_sessions()`). So only an image that says
  # it has that look gets one (Dockerfile: `LABEL ai-containers.claude-sessions=checked`):
  # one from before, or one that cannot be asked, shares the folder as it did.
  #   Nothing else lies there or below, so that nobody has to work out what the tmpfs hides
  # and what lies on top of it. Where a mount of yours does (a tool's config_dir), the group
  # shares the folder. And what the guards below mount there is dropped after them.
  local sessions_env=() sessions_flags=() _cs="" _cs_at="" _cs_by=""
  if is_enabled claude-code; then
    _cs="$group_root/.claude/sessions" _cs_at="$dev_home/.claude/sessions"
    _mount_below _cs_by "$_cs_at" "$_cs" ${output_mount_flags[@]+"${output_mount_flags[@]}"} ${repo_mount_flags[@]+"${repo_mount_flags[@]}"} \
      ${extra_mount_flags[@]+"${extra_mount_flags[@]}"} ${vault_mount_flags[@]+"${vault_mount_flags[@]}"} ${specs_mount_flags[@]+"${specs_mount_flags[@]}"} \
      ${docs_mount_flags[@]+"${docs_mount_flags[@]}"} ${arch_mount_flags[@]+"${arch_mount_flags[@]}"} ${config_mount_flags[@]+"${config_mount_flags[@]}"}
    if [[ -n "$_cs_by" ]]; then
      printf 'NOTE: the group shares ~/.claude/sessions, as before: %s is mounted there, so this container gets no folder of its own.\n' "$(_term "$_cs_by")" >&2
      _cs_at=""
    elif [[ "$(docker image inspect --format '{{index .Config.Labels "ai-containers.claude-sessions"}}' "$image_name" 2>/dev/null)" != checked ]]; then
      printf 'NOTE: the group shares ~/.claude/sessions, as before: this image does not say that it can give a container its own. ./build.sh ends that.\n' >&2
      _cs_at=""
    else
      if [[ ! -e "$_cs" && ! -L "$_cs" ]]; then ( umask 077; mkdir "$_cs" ) 2>/dev/null || true; fi
      if [[ -L "$_cs" || ( -e "$_cs" && ! -d "$_cs" ) ]]; then
        printf 'ERROR: %s is not a directory (a link, or something else), and docker\n' "$(_q "$_cs")" >&2
        printf '       would mount this container'"'"'s own ~/.claude/sessions wherever it leads; refusing the\n' >&2
        printf '       launch. Remove it on the host; the next launch makes the directory.\n' >&2
        exit 1
      fi
      sessions_flags=(--tmpfs "$_cs_at:uid=${SANDBOX_UID:-$(id -u)},gid=${SANDBOX_GID:-$(id -g)},mode=0700")
      sessions_env=(-e "AI_CLAUDE_SESSIONS=$_cs_at")
    fi
  fi

  # Last, once every bind mount is known: see launcher_ro_overlay.
  # shellcheck disable=SC2034  # launcher_ro_dirs/launcher_rw_srcs: set by launcher_ro_overlay, read through _ro_fifo_search's namerefs
  local launcher_ro_flags=() launcher_verify=() launcher_ro_files=() launcher_ro_dirs=() launcher_rw_srcs=()
  launcher_ro_overlay launcher_ro_flags launcher_verify "$script_dir" \
    ${output_mount_flags[@]+"${output_mount_flags[@]}"} \
    ${repo_mount_flags[@]+"${repo_mount_flags[@]}"} \
    ${extra_mount_flags[@]+"${extra_mount_flags[@]}"} \
    ${vault_mount_flags[@]+"${vault_mount_flags[@]}"} \
    ${specs_mount_flags[@]+"${specs_mount_flags[@]}"} \
    ${docs_mount_flags[@]+"${docs_mount_flags[@]}"} \
    ${arch_mount_flags[@]+"${arch_mount_flags[@]}"} \
    ${config_mount_flags[@]+"${config_mount_flags[@]}"}
  if [[ -n "$_cs_at" ]]; then
    _overlay_drop _cs_by launcher_ro_flags launcher_verify "$_cs_at" "$_cs"
    if [[ -n "$_cs_by" ]]; then
      printf 'NOTE: the group shares ~/.claude/sessions, as before: what is read-only in it goes by another name of that folder, %s, so this container gets none of its own. Once no container of the group runs, remove %s on the host.\n' \
        "$(_term "$_cs_by")" "$(_q "$_cs")" >&2
      sessions_flags=() sessions_env=()
    fi
  fi

  # A concurrent container on an overlapping writable tree could swap one of the
  # launcher mounts' SOURCES for a symlink between the scan above and the moment
  # Docker resolves it, so the new container would mount an arbitrary host path.
  # Guard it: record each launcher mount's source identity (device:inode) now,
  # in a directory only this launch can reach — under $HOME/.ai-containers, where
  # the group mounts already come from, never inside /workspace — and hand it to
  # the root entrypoint, which re-checks every mount before the agent shell
  # exists and refuses to start on a mismatch (entrypoint.sh: verify_launcher_
  # mounts). The verify directory is itself mounted read-only and is the anchor:
  # if its own device:inode does not survive the mount, this filesystem does not
  # preserve them (the file sharing of a Mac), and the entrypoint goes by when
  # each source was last changed; where that does not survive either, it says so
  # and skips rather than refusing every launch.
  local launcher_verify_flags=() launcher_anchor_env=()
  # Again, just before docker: a FIFO made since the overlay pass (LNCH-11).
  _ro_fifo_search launcher_ro_dirs launcher_rw_srcs _ro_links_check
  _fs_ml_drop
  # The output directories join the manifest: checked for a link above, they
  # could be swapped for one before docker resolves them, by a concurrent
  # container of the same project; the entrypoint refuses a swap as for any
  # overlay (review of the batch 10 branch, reproduced; T61).
  local _vod0=${#launcher_verify[@]}
  for _od in ${output_dirs[@]+"${output_dirs[@]}"}; do launcher_verify+=("$launch_dir/$_od" "/workspace/$_od"); done
  if (( ${#launcher_verify[@]} )); then
    # Under the physical ~/.ai-containers, as the group's mounts are
    # (resolve_path): a $HOME that is not UTF-8, with ~/.ai-containers a link
    # to a directory that is, refused the launch at this one bind (final review
    # of the LNCH-22 fix).
    local _vroot
    _vroot="$(cd "$HOME/.ai-containers" 2>/dev/null && pwd -P)" || _vroot="$HOME/.ai-containers"
    _launcher_verify_dir="$_vroot/.verify-$$-$RANDOM"
    local _vdir="$_launcher_verify_dir"
    if mkdir -p "$_vdir" 2>/dev/null; then
      # Best-effort sweep of verify dirs a crashed launch left behind: older than
      # an hour AND whose launcher pid is gone. The age keeps it off a dir another
      # launch is still setting up (a pid can look dead from another pid
      # namespace, or another host sharing $HOME). Never fatal: a dir that will
      # not go must not cost this launch, under set -e, its start.
      local _old _opid
      while IFS= read -r -d '' _old; do
        _opid="${_old##*/.verify-}"; _opid="${_opid%%-*}"
        if [[ "$_opid" =~ ^[0-9]+$ ]] && ! kill -0 "$_opid" 2>/dev/null; then
          rm -rf "$_old" 2>/dev/null || true
        fi
      done < <(find "$_vroot" -mindepth 1 -maxdepth 1 -type d -name '.verify-*' -mmin +60 -print0 2>/dev/null)
      local _i _vsrc _vdst _vdev _vino _vwhen _vin
      # The read-only FILE binds the git-internals pass made, checked again where
      # their inodes are recorded: a concurrent container could swap one for a
      # FIFO after the pass (review of 455fa85). Tagged there, not guessed from
      # names, which also matched a worktree named config (review of 56c91c4).
      local -A _vrof=()
      for _vsrc in ${launcher_ro_files[@]+"${launcher_ro_files[@]}"}; do _vrof[$_vsrc]=1; done
      : > "$_vdir/manifest"
      # The output directories by the physical launch directory, as every
      # other entry is spelled: a launch through a link keeps the link in $PWD,
      # and the entries are read from the directory that holds them, which must
      # be the one judged (below, and in Colima's VM).
      local _ldp
      _cd_phys _ldp "$launch_dir" || _ldp="$launch_dir"
      for (( _i = _vod0; _i < ${#launcher_verify[@]}; _i += 2 )); do
        launcher_verify[_i]="$_ldp/${launcher_verify[_i]#"$launch_dir"/}"
      done
      # On Colima, every device:inode comes from its VM, the verify directory's
      # included, or none does: the entrypoint then checks there as on Linux. A
      # source the VM cannot stat, or not in the directory judged, is recorded as
      # 0:0, which refuses the launch, as a host stat that fails does (PLAT-3,
      # PLAT-11).
      local -A _vm_di=()
      local _vm_on=0 _vpaths=("$_vdir")
      for (( _i = 0; _i < ${#launcher_verify[@]}; _i += 2 )); do _vpaths+=("${launcher_verify[_i]}"); done
      if _vm_dev_ino_load _vm_di "${_vpaths[@]}" && [[ "${_vm_di[$_vdir]:-}" =~ ^[0-9]+\ [0-9]+$ ]]; then _vm_on=1; fi
      # Each entry's device:inode is taken from the directory that holds it, while
      # that directory is held, and its true path must be the one judged: read by
      # path, an entry whose parent a concurrent container had just swapped for a
      # link gave the id of whatever the link led to, docker followed the same
      # link, and the entrypoint's comparison passed, a repository's .git from
      # elsewhere mounted writable among them (LNCH-27; T90). The parent, not the
      # entry: a read-only mount you cannot enter is one (GIT-93). One subshell
      # for each parent; the external pwd, which asks the kernel where the held
      # directory is, where bash would print how it got there. On a Linux host,
      # and on a Mac where the entrypoint goes by the times (_vby=times); not where
      # Colima's VM gives the ids: there a hold on the host proves nothing.
      local -A _vpar=() _vhid=()
      local -a _vhl=()
      local _vhold=0 _vp _vk _vn _vgot _vj _vby=numbers
      local -A _vdsts=()
      _launcher_list=()
      if (( ! _vm_on )) && [[ "$OSTYPE" == darwin* && "${SANDBOX_MOUNT_TIME_CHECK:-on}" == on ]]; then
        _vby="times"
        for (( _i = 0; _i < ${#launcher_verify[@]}; _i += 2 )); do _vdsts["${launcher_verify[_i+1]}"]=1; done
      fi
      if (( ! _vm_on )) && [[ "$OSTYPE" == linux* || "$_vby" == times ]]; then
        if [[ -z "${_cd_phys_pwd:-}" ]]; then
          _cd_phys_pwd="$(type -P pwd 2>/dev/null)" || _cd_phys_pwd=""
          [[ "$_cd_phys_pwd" == /* ]] || _cd_phys_pwd=-
        fi
        if [[ "$_cd_phys_pwd" == - ]]; then
          printf 'NOTE: no pwd program on PATH: the verify manifest is read by path, which a concurrent container swapping a directory for a link at that moment can get past.\n' >&2
        else
          _vhold=1
          for (( _i = 0; _i < ${#launcher_verify[@]}; _i += 2 )); do
            _vp="${launcher_verify[_i]%/*}"; _vpar[${_vp:-/}]+="$_i "
          done
          for _vp in "${!_vpar[@]}"; do
            _vgot=""; _vhl=()
            { IFS= read -r -d '' _vgot || _vgot=""; mapfile -t _vhl; } < <(
              cd -P -- "$_vp" 2>/dev/null || exit 0
              _vgot="$("$_cd_phys_pwd" -P 2>/dev/null && printf x)" || exit 0; _vgot="${_vgot%x}"
              # A Mac takes other letters for the same name, and somebody can have typed those. Then it is
              # the one judged when each name on the way is no link and leads to this very folder.
              if [[ "$_vgot" != "$_vp"$'\n' && "$_vby" == times ]]; then
                _vn="$(_ac_dev_ino .)" || _vn=""
                [[ -z "$_vn" || "$(_ac_held_id "$_vp")" != "$_vn" ]] || _vgot="$_vp"$'\n'
              fi
              printf '%s\0' "$_vgot"
              for _vk in ${_vpar[$_vp]}; do
                _vn="${launcher_verify[_vk]##*/}"
                # A link, or anything but a directory or a regular file (a FIFO or
                # a device swapped in), is no entry: asked here, beside the stat,
                # as the file binds were checked beside theirs.
                if [[ -L "./$_vn" ]]; then printf 'L\n'
                elif [[ ! -d "./${_vn:-.}" && ! -f "./$_vn" ]]; then printf 'X\n'
                elif [[ "$_vby" == times ]]; then _launcher_entry "./${_vn:-.}" "${launcher_verify[_vk+1]}" || printf 'X\n'
                else _launcher_dev_ino "./${_vn:-.}" || printf 'X\n'; fi
              done)
            # Byte for byte against the parent as it was judged, which every
            # entry's maker spelled as on disk already (GIT-38). Not respelled
            # here: a respelling enters the directory again, by path, and a link
            # swapped in at that moment would spell itself right (final review).
            [[ "$_vgot" == "$_vp"$'\n' ]] || continue
            _vj=0
            for _vk in ${_vpar[$_vp]}; do _vhid[$_vk]="${_vhl[_vj]:-}"; _vj=$(( _vj + 1 )); done
          done
        fi
      fi
      for (( _i = 0; _i < ${#launcher_verify[@]}; _i += 2 )); do
        _vsrc="${launcher_verify[_i]}"; _vdst="${launcher_verify[_i+1]}"
        # A mounted host path the VM cannot enter the directory of lies outside
        # its shares. By -v docker made an empty directory in the VM, and the
        # container had that; by --mount it refuses, in words that do not say why.
        _vk="$_vsrc|$_vdst"
        if (( _vm_on )) && [[ -n "${_host_verified[$_vk]:-}" && "${_vm_di[$_vsrc]:-}" == N ]]; then
          printf 'ERROR: %s is not shared with the machine of Colima, where docker is, so no\n' "$(_term "$_vsrc")" >&2
          printf '       container can have it; refusing the launch. Add its folder to `mounts` in the settings of\n' >&2
          printf '       Colima (colima stop, then colima start --edit), or leave it out of this launch.\n' >&2
          exit 1
        fi
        # Checked again where the inode is recorded: a concurrent container could
        # swap a protected config for a FIFO after the overlay pass, and the
        # entrypoint only compares inodes with these (review of 455fa85).
        if [[ -n "${_vrof[$_vsrc]:-}" ]] && [[ -p "$_vsrc" || -b "$_vsrc" || -c "$_vsrc" || -L "$_vsrc" || ! -e "$_vsrc" ]]; then
          printf 'ERROR: %s is no longer what was checked; refusing the launch.\n' "$(_term "$_vsrc")" >&2
          exit 1
        fi
        if (( _vm_on )); then
          if [[ "${_vm_di[$_vsrc]:-}" =~ ^[0-9]+\ [0-9]+$ ]]; then read -r _vdev _vino <<<"${_vm_di[$_vsrc]}"; else _vdev=0; _vino=0; fi
        elif (( _vhold )); then
          if [[ ! "${_vhid[$_i]:-}" =~ ^[0-9]+\ [0-9]+(\ [-0-9.]+\ [^ ]+)?$ ]]; then
            printf 'ERROR: %s is no longer what was checked; refusing the launch.\n' "$(_term "$_vsrc")" >&2
            printf '       A container already running on an overlapping tree may be changing it.\n' >&2
            printf '       Stop other containers on this workspace and relaunch.\n' >&2
            [[ "$_vby" != times ]] || printf '       If no other container runs: docs/troubleshooting.md, "is no longer what was checked".\n' >&2
            exit 1
          fi
          read -r _vdev _vino _vwhen _vin <<<"${_vhid[$_i]}"
          [[ "$_vby" != times ]] || _launcher_list+=("$_vsrc" "$_vdev $_vino" "$_vwhen" "$_vin" "$_vdst")
        elif read -r _vdev _vino < <(_launcher_dev_ino "$_vsrc"); then :; else _vdev=0; _vino=0; fi
        printf '%s\0%s\0%s\0' "$_vdev" "$_vino" "$_vdst" >> "$_vdir/manifest"
      done
      launcher_verify_flags=(); _bind_add launcher_verify_flags "$_vdir" /run/ai-launcher ro "the verify directory"
      local _adev="" _aino=""
      if (( _vm_on )); then read -r _adev _aino <<<"${_vm_di[$_vdir]}"
      else read -r _adev _aino < <(_launcher_dev_ino "$_vdir") || true; fi
      # And what a container on a Mac knows each by. _copy_lock writes it once more.
      _launcher_times_put
      launcher_anchor_env=(-e "AI_LAUNCHER_ANCHOR=${_adev}:${_aino}")
      # On a Mac the inode of the manifest too: by that the container sees whether that of a single file arrives.
      if (( ${#_launcher_list[@]} > 0 )) && read -r _ _aino < <(_launcher_dev_ino "$_vdir/manifest"); then
        launcher_anchor_env+=(-e "AI_LAUNCHER_LIST=$_aino")
      fi
    else
      printf 'WARNING: could not create %s; launcher mounts will not be verified against\n' "$_vdir" >&2
      printf '         a concurrent-container swap this launch.\n' >&2
    fi
  fi

  # What each file bound read-only on its own holds now, put back if the container
  # writes it under another spelling (GIT-41).
  _ro_files_snapshot ${launcher_ro_files[@]+"${launcher_ro_files[@]}"}
  # And what it holds now, against what the host replaces meanwhile.
  _ro_watch

  local repos_path_ctr
  repos_path_ctr="$(repos_path_in_container "${REPOS_PATH:-}" \
    ${extra_mount_flags[@]+"${extra_mount_flags[@]}"} \
    ${repo_mount_flags[@]+"${repo_mount_flags[@]}"} \
    ${vault_mount_flags[@]+"${vault_mount_flags[@]}"} \
    ${specs_mount_flags[@]+"${specs_mount_flags[@]}"} \
    ${docs_mount_flags[@]+"${docs_mount_flags[@]}"} \
    ${arch_mount_flags[@]+"${arch_mount_flags[@]}"})"

  # Composer's cache in the group's ~/.cache volume, so a group downloads each
  # package once. Set here, not in the image: only the launcher knows the sandbox
  # user's home. Explicit because Composer falls back to ~/.composer/cache, outside
  # the volume, when it decides the system is not XDG. is_active: a pinned series
  # is as on as ON.
  local php_env=()
  if is_active php; then
    php_env=(-e "COMPOSER_CACHE_DIR=$dev_home/.cache/composer")
  fi

  # This machine's name and the engine's version, for the identity line of the AI
  # workflow plugins' status line inside the container.
  local machine_name="${AI_MACHINE_NAME:-}" engine_version
  if [[ -z "$machine_name" ]]; then
    machine_name="$(hostname -s 2>/dev/null || uname -n 2>/dev/null)" || machine_name=""
    machine_name="${machine_name%%.*}"
  fi
  engine_version="$(version_engine "$script_dir" 2>/dev/null)" || engine_version=""
  [[ -n "$engine_version" ]] || engine_version="unknown"

  # What the terminal this launch was started from can draw. docker's -t says `xterm`
  # and nothing else, which a program inside reads as 16 colours. TERM goes in only as
  # xterm-256color, which the image has a terminfo entry for: one it does not know
  # breaks less, vim and top.
  local term_env=()
  [[ "${TERM:-}" != xterm-256color ]] || term_env+=(-e TERM="$TERM")
  case "${COLORTERM:-}" in truecolor|24bit) term_env+=(-e COLORTERM="$COLORTERM") ;; esac

  # glab's token, and the GitLab it is for. The host always goes in with the token:
  # without it glab sends the token to its default server, which the group's first
  # login to a self-managed GitLab changes (measured). Only for a project that turned
  # glab on, so a token you export for host-side tools is not handed to every container.
  local gitlab_env=()
  if is_active gitlab-cli; then
    if [[ -n "${GITLAB_TOKEN:-}" ]]; then
      gitlab_env=(-e GITLAB_HOST="${GITLAB_HOST:-gitlab.com}" -e GITLAB_TOKEN)
    elif [[ -n "${GITLAB_HOST:-}" ]]; then
      gitlab_env=(-e GITLAB_HOST="$GITLAB_HOST")
    fi
  fi

  # Heroku's CLI: your key, on the same condition, and its own updates off. It was
  # installed by root, so it cannot replace itself: left on, it leaves a process
  # waiting for up to an hour and then says to run an npm command that fails here
  # (measured).
  local heroku_env=()
  if is_active heroku-cli; then
    heroku_env=(-e HEROKU_DISABLE_AUTOUPDATE=1 -e HEROKU_SKIP_NEW_VERSION_CHECK=1
                ${HEROKU_API_KEY:+-e HEROKU_API_KEY})
  fi

  # Every -e this launch passes, in one array: container_env_filter reads the names
  # from it, so a key added here is refused from container.env with no second edit.
  # A token goes in by name alone, and docker takes its value from this shell's
  # environment: docker's arguments stay readable by every user of the machine
  # (`ps`) for as long as the container runs (bugs review LNCH-40).
  # Exported here: one set without `export` would reach docker as nothing.
  [[ -z "$copilot_token" ]] || export COPILOT_GITHUB_TOKEN="$copilot_token"
  export GITHUB_PERSONAL_ACCESS_TOKEN GITLAB_TOKEN HEROKU_API_KEY
  local launcher_env=(
    -e DEV_CONTAINER_MODE="$mode"
    -e DISCOVERY_CAPTURE_ENABLED="$capture_enabled"
    -e DISCOVERY_CAPTURE_DIR="/workspace/.agent-discovery"
    -e BLOCKED_CAPTURE_DIR="/workspace/.agent-blocked"
    -e HOST_WORKSPACE_DIR="$launch_dir"
    # Read by the AI workflow plugins' status line (its identity line).
    -e AI_CONTAINER_NAME="$container_name"
    -e AI_CONTAINER_VERSION="$engine_version"
    -e AI_MACHINE_NAME="$machine_name"
    ${term_env[@]+"${term_env[@]}"}
    -e IMAGE_NAME="$image_name"
    -e SANDBOX_UID="${SANDBOX_UID:-$(id -u)}"
    -e SANDBOX_GID="${SANDBOX_GID:-$(id -g)}"
    -e SANDBOX_USER="${SANDBOX_USER:-$(id -un)}"
    -e SANDBOX_GROUP="${SANDBOX_GROUP:-$(id -gn)}"
    -e AI_AGENTS_ENABLED="$(enabled_agents_csv)"
    -e AI_RUNTIME_TOOLS="$(runtime_tools_csv)"
    # Not TMPDIR itself: a -e reaches the root entrypoint, where TMPDIR would
    # redirect root's own temporary files. The image's profile script exports
    # TMPDIR from this for the sandbox user's shells only.
    -e AI_AGENT_TMPDIR="/var/tmp/$agent_tmp_slot"
    -e AI_AGENT_TMP_RUNNING="$agent_tmp_running"
    -e RUBY_VERSIONS="$(versions_to_space "$(version_list ruby)")"
    -e AI_SERVICES="$(services_csv)"
    ${php_env[@]+"${php_env[@]}"}
    ${android_env[@]+"${android_env[@]}"}
    -e REPOS_PATH="$repos_path_ctr"
    # Copilot CLI lists skills for the model within this many characters (its
    # own default is 15000) and lists a skill past it by name only, with no
    # description. A default, not a constant: a host value wins, as for REPOS_PATH.
    -e SKILL_CHAR_BUDGET="${SKILL_CHAR_BUDGET:-25000}"
    # Claude Code's skill listing gets this many characters when it is set;
    # otherwise context tokens x 3 x skillListingBudgetFraction (0.01: 30000 at a
    # 1M window, 6000 at 200K), and over budget descriptions are cut or left out.
    # It overrides that settings fraction, so a host value wins here too.
    -e SLASH_COMMAND_TOOL_CHAR_BUDGET="${SLASH_COMMAND_TOOL_CHAR_BUDGET:-80000}"
    ${sessions_env[@]+"${sessions_env[@]}"}
    ${git_optional_locks_env[@]+"${git_optional_locks_env[@]}"}
    ${SELF_HEALING_ENABLED:+-e SELF_HEALING_ENABLED="$SELF_HEALING_ENABLED"}
    ${ALLOW_IPV6_BYPASS:+-e ALLOW_IPV6_BYPASS="$ALLOW_IPV6_BYPASS"}
    ${GITHUB_PERSONAL_ACCESS_TOKEN:+-e GITHUB_PERSONAL_ACCESS_TOKEN}
    # The workflow plugins' branch identifier (the ai-workflows README has you
    # export it on the host), forwarded like the token: only when set here.
    ${GIT_USER_INITIALS:+-e GIT_USER_INITIALS="$GIT_USER_INITIALS"}
    # Whether their sessions take the recommended answer by themselves, the same way.
    ${WORKFLOWS_ANSWER_RECOMMENDED:+-e WORKFLOWS_ANSWER_RECOMMENDED="$WORKFLOWS_ANSWER_RECOMMENDED"}
    # And whether they write high-risk code on the dearer model.
    ${WORKFLOWS_FABLE_ESCALATION:+-e WORKFLOWS_FABLE_ESCALATION="$WORKFLOWS_FABLE_ESCALATION"}
    ${copilot_token:+-e COPILOT_GITHUB_TOKEN}
    ${gitlab_env[@]+"${gitlab_env[@]}"}
    ${heroku_env[@]+"${heroku_env[@]}"}
    ${_copies_env[@]+"${_copies_env[@]}"}
    ${vault_env_args[@]+"${vault_env_args[@]}"}
    ${specs_env_args[@]+"${specs_env_args[@]}"}
    ${docs_env_args[@]+"${docs_env_args[@]}"}
    ${arch_env_args[@]+"${arch_env_args[@]}"}
    ${launcher_anchor_env[@]+"${launcher_anchor_env[@]}"}
  )

  # container.env, filtered (container_env_filter), and the names it sets, which the
  # entrypoint sets aside from root; container.local.env with it (container_env_load).
  # Handed over on a descriptor held open for docker run: a process substitution expanded
  # into an array assignment is closed once the assignment ends, and docker then finds
  # nothing at /dev/fd/N.
  local app_env_flags=()
  local _app_lines=() _app_keys=() _app_fd
  container_env_load _app_lines _app_keys "${launcher_env[@]}"
  if (( ${#_app_lines[@]} )); then
    exec {_app_fd}< <(printf '%s\n' "${_app_lines[@]}")
    # By name, as a token goes: a value can stand where a name should, the last line of a key say,
    # and docker's arguments are everybody's to read.
    export AI_CONTAINER_ENV_KEYS="${_app_keys[*]}"
    app_env_flags=(--env-file "/dev/fd/$_app_fd" -e AI_CONTAINER_ENV_KEYS)
  fi

  # --pull=never: IMAGE_NAME may come from a committed sandbox.env, and an image
  # this machine never built must not be fetched from a registry and run with
  # the group's credentials mounted. ./build.sh (or runme.sh) builds it first.
  # --security-opt=no-new-privileges: every process in the container, a
  # `docker exec` session included, starts unable to gain privileges through a
  # setuid-root or file-capability binary. The entrypoint gives the agent shell
  # the same flag itself (RT-10); an exec session is outside that tree (RT-11).
  # ai-containers.owner, this HOME's id, as the volumes a launch makes carry it:
  # group.sh rm, on a daemon several homes share, tells another home's container
  # from this one's by it (the review of feature-gaps review GAP-35).
  local _run_rc=0 _run_own _run_sets=""
  local -a _run_ownlab=()
  if _run_own="$(ai_containers_owner_id 2>/dev/null)"; then _run_ownlab=(--label "ai-containers.owner=$_run_own"); fi
  # The set of copies this container has: by this, a launch sees that it is taken also
  # where this launcher is gone (copies-lib.sh). One moment is open: where this launcher
  # alone is killed (SIGKILL) while docker still creates the container, nothing shows the
  # set as taken until the container runs (_launch_copies_give_back waits for that).
  # A launch without copies that mounts sets by hand has them as well. All of them are in the one
  # label, a comma between them: of two with one name docker keeps the last.
  if [[ -n "$_launch_set" ]]; then _run_ownlab+=(--label "ai-containers.copyset=${COPIES_PROJECT##*/}/$_launch_set")
  elif (( ${#_launch_held[@]} > 0 )); then
    printf -v _run_sets '%s/%s,' "${_launch_held[@]##*/}"
    _run_ownlab+=(--label "ai-containers.copyset=${_run_sets%,}")
  fi
  _run_name="$container_name"
  _copy_lock
  _git_lock
  _binds_sure output_mount_flags repo_mount_flags extra_mount_flags vault_mount_flags specs_mount_flags docs_mount_flags \
    arch_mount_flags config_mount_flags launcher_ro_flags launcher_verify_flags
  _launch_copies_over
  # Once more, and for an image without labels for the first time: what this launch goes by was read in there.
  ( _ac_in_dir "$script_dir" ) || exit 1
  _launch_copies_vols_there
  docker run -it --rm --pull=never \
    --name "$container_name" \
    --label "ai-containers.tmpslot=$agent_tmp_slot" \
    ${_run_ownlab[@]+"${_run_ownlab[@]}"} \
    ${capabilities[@]+"${capabilities[@]}"} \
    --security-opt=no-new-privileges \
    ${selinux_opt:+"$selinux_opt"} \
    ${shm_flags[@]+"${shm_flags[@]}"} \
    --add-host=host.docker.internal:host-gateway \
    ${app_env_flags[@]+"${app_env_flags[@]}"} \
    ${port_flags[@]+"${port_flags[@]}"} \
    ${sessions_flags[@]+"${sessions_flags[@]}"} \
    --cpus="${CONTAINER_CPUS:-1.0}" \
    --memory="$mem_limit" \
    --memory-reservation="$mem_reservation" \
    --memory-swap="$mem_swap" \
    --ulimit nofile="${CONTAINER_NOFILE:-1048576:1048576}" \
    "${launcher_env[@]}" \
    ${output_mount_flags[@]+"${output_mount_flags[@]}"} \
    ${repo_mount_flags[@]+"${repo_mount_flags[@]}"} \
    ${extra_mount_flags[@]+"${extra_mount_flags[@]}"} \
    ${vault_mount_flags[@]+"${vault_mount_flags[@]}"} \
    ${specs_mount_flags[@]+"${specs_mount_flags[@]}"} \
    ${docs_mount_flags[@]+"${docs_mount_flags[@]}"} \
    ${arch_mount_flags[@]+"${arch_mount_flags[@]}"} \
    ${config_mount_flags[@]+"${config_mount_flags[@]}"} \
    ${launcher_ro_flags[@]+"${launcher_ro_flags[@]}"} \
    ${launcher_verify_flags[@]+"${launcher_verify_flags[@]}"} \
    -w "$workdir" \
    "$image_name" || _run_rc=$?
  _locks_stay "$_run_name"
  _run_name=""
  _copy_unlock_all
  _git_unlock
  _ro_made_say
  _ro_files_restore
  _ro_watch_say
  _git_after_session
  _launch_copies_remember
  return "$_run_rc"
}

# ── Copies: what this launch is asked for ────────────────────────────────────────

# _launch_args <argument>...: takes --copy and --no-copies out of the arguments,
# wherever they stand, and leaves the others, the mode and the primary, in
# _launch_rest. _copies_want is then the set asked for: "" (any that is free, or a
# new one), `new`, or its number. --help and --version answer in any place.
_copies_mode=off _copies_want="" _copies_none="" _launch_rest=()
_launch_args() {
  local want arg more=""
  _copies_want="" _copies_none="" _launch_rest=()
  for arg in "$@"; do
    case "$arg" in --help|--version) _launch_rest=("$arg"); return 0 ;; esac
    # Whatever stands behind it: the answer is that there is ./build.sh.
    [[ "$arg" != build || ${#_launch_rest[@]} -gt 0 ]] || { _launch_rest=(build); return 0; }
  done
  while (( $# )); do
    case "$1" in
      --copy|--copy=*)
        if [[ "$1" == --copy=* ]]; then want="${1#*=}"
        elif (( $# > 1 )); then want="$2"; shift
        else want=""; fi
        if [[ -z "$want" ]]; then
          printf 'ERROR: --copy needs the number of a set behind it, or new.\n' >&2
          exit 1
        elif [[ "$want" != new && ! "$want" =~ ^[1-9][0-9]{0,5}$ ]]; then
          printf 'ERROR: --copy takes the number of a set, or new; it was given: %s\n' "$(_term "$want")" >&2
          exit 1
        elif [[ -n "$_copies_want" && "$want" != "$_copies_want" ]]; then
          printf 'ERROR: a launch works in one set, and --copy was given %s and %s.\n' "$_copies_want" "$want" >&2
          exit 1
        fi
        _copies_want="$want" ;;
      --no-copies) _copies_none=1 ;;
      --*) _launch_unknown "$1" ;;
      *) _launch_rest+=("$1") ;;
    esac
    shift
  done
  if [[ -n "$_copies_want" && -n "$_copies_none" ]]; then
    printf 'ERROR: --copy and --no-copies ask for opposite things; give one of them.\n' >&2
    exit 1
  fi
  # Behind the mode and the primary nothing is read. It can be an option mistyped, and
  # the launch would work in the originals in place of a copy.
  case "${_launch_rest[0]:-${SANDBOX_MODE:-}}" in restricted|discovery|open) ;; *) return 0 ;; esac
  for arg in ${_launch_rest[@]+"${_launch_rest[@]:2}"}; do
    if _dashed "$arg"; then _launch_unknown "$arg"; fi
    more+="${arg:+ $arg}"
  done
  [[ -n "$more" ]] || return 0
  if [[ "${SANDBOX_COPIES:-off}" == off && -z "$_copies_want$_copies_none" ]]; then
    printf 'WARNING: nothing is read behind the working directory, and this is ignored: %s\n' "$(_term "${more# }")" >&2
  else
    printf 'ERROR: nothing is read behind the working directory, and this launch was given: %s\n' "$(_term "${more# }")" >&2
    exit 1
  fi
}
# _launch_unknown <argument>: refuses the launch over an option there is not.
_launch_unknown() {
  printf 'ERROR: unknown option: %s\n' "$(_term "$1")" >&2
  printf '       ./sandbox.sh --help lists them; each begins with two plain dashes.\n' >&2
  exit 1
}
# _dashed <text>: whether it begins with a dash, or with one of the longer ones that a
# text field or a web page puts in its place (U+2010 to U+2015, U+2212).
_dashed() {
  local LC_ALL=C
  [[ "$1" == -* || "$1" == $'\xe2\x80'[$'\x90'-$'\x95']* || "$1" == $'\xe2\x88\x92'* ]]
}

# _copies_setting: sets _copies_mode, what is copied: `off`, `specs` (the specs
# repository) or `on` (and the working directory). SANDBOX_COPIES says it, and after
# _launch_args a --no-copies turns it off.
_copies_setting() {
  case "${SANDBOX_COPIES:-off}" in
    off|specs|on) _copies_mode="${SANDBOX_COPIES:-off}" ;;
    *)
      printf 'ERROR: SANDBOX_COPIES is %s; it takes one of three values:\n' "$(_term "$SANDBOX_COPIES")" >&2
      printf '         off    no copies (the default)\n' >&2
      printf '         specs  each container gets a copy of the specs repository\n' >&2
      printf '         on     and one of the working directory\n' >&2
      exit 1 ;;
  esac
  if [[ -n "$_copies_none" ]]; then _copies_mode=off; fi
}

# _copies_runme_note: with copies on, says how to give --copy where this project's
# runme.sh hands no arguments on. Launcher template 1 ends in a bare ./sandbox.sh, so
# `./runme.sh --copy 3` arrives here as `./runme.sh`, and nothing here can tell. That
# one adds nothing to a launch but a build, so the line to use is one for sandbox.sh.
# Any other can hold settings, which that line would lose, and is to be mended: with "$@" alone
# behind the call, since what is given to runme.sh can be a mode and a folder as well. Those of
# the call itself have a place in sandbox.local.env.
_copies_runme_note() {
  local f="$_here/runme.sh" launch="$command" primary="${_launch_rest[1]:-${SANDBOX_WORKDIR:-}}" runs
  local note="NOTE: this project's runme.sh seems to hand no arguments on, so --copy and --no-copies do nothing there." own=""
  [[ "$_copies_mode" != off && -z "$_copies_want" && -f "$f" ]] || return 0
  _runme_drops_args "$f" || return 0
  [[ -z "$primary" ]] || launch+=" $(_q "$primary")"
  # Template 1 is known by what it runs. An earlier sync could add the unset to it.
  runs="$(LC_ALL=C grep -avE '^[[:space:]]*(#|$)|^unset CDPATH$' -- "$f" 2>/dev/null | cksum)" || runs=""
  if [[ "$runs" != "873705002 202" && "$PWD" -ef "$_here" ]]; then
    printf '%s\n      Mend it once: the call of sandbox.sh in it is to be ./sandbox.sh "$@"\n' "$note" >&2
    [[ -z "${_launch_rest[0]:-}" ]] || own="SANDBOX_MODE=${_launch_rest[0]}"
    [[ -z "${_launch_rest[1]:-}" ]] || own+="${own:+ and }SANDBOX_WORKDIR=${_launch_rest[1]}"
    [[ -z "$own" ]] || printf '      and what stands behind it now goes into sandbox.local.env: %s\n' "$(_term "$own")" >&2
    printf '      Until then this works, without what runme.sh sets itself: cd %s && ./sandbox.sh --copy 3 %s\n' "$(_q "$_here")" "$launch" >&2
  elif [[ "$runs" != "873705002 202" ]]; then
    printf '%s\n      Put "$@" behind its call of sandbox.sh, as in: ./sandbox.sh %s "$@"\n' "$note" "$launch" >&2
  # It changes to its own folder first, so a launch from elsewhere is none of its.
  elif [[ "$PWD" -ef "$_here" ]]; then
    printf '%s\n      Give them to sandbox.sh instead, for example: cd %s && ./sandbox.sh --copy 3 %s\n' "$note" "$(_q "$_here")" "$launch" >&2
  fi
}
# _marks_off_say [<entry>…]: says that the mark :copy in these does nothing, with copies off.
_marks_off_say() {
  if (( $# == 1 )); then
    printf 'COPIES: the mark in %s has no effect while copies are off (SANDBOX_COPIES, --no-copies); it is mounted read-write\n' "$(_term "$1")" >&2
  elif (( $# > 1 )); then
    printf 'COPIES: the marks in %s have no effect while copies are off (SANDBOX_COPIES, --no-copies); these are mounted read-write\n' "$(_term "$*")" >&2
  fi
}

# ── Copies: a launch in its own set ──────────────────────────────────────────────
#
# With copies on, run_container resolves what you named as ever, and then
# _launch_in_copies puts the copy of each original in the original's place. What comes
# after it, the pointers, the read-only overlays, the verify manifest, the checks after
# the session, takes the copy for the folder you named. The order matters:
# - Every way is judged before anything is copied, and against the writable mounts this
#   launch would have WITHOUT copies: an agent of an earlier session had those, and
#   through a link it turned the launch would copy whatever that leads to now.
# - What is known by then to refuse the launch does so before a copy is made
#   (_launch_copies_sure). What comes later (a group that is not there, a cache or temp
#   volume that is another's, what launcher_ro_overlay finds) leaves a set behind, free,
#   that the next launch takes.
# - The set is this launch's from copies_pick to the EXIT trap, so until the checks
#   after the session are done with it (_launch_copies_give_back).

# What this launch copies: each original as the launch resolved it, and its device and inode
# at that moment (_launch_copies_same); its copy, and the device and inode of that; and where the
# container has it. Only the numbers in _copied_to have a copy.
_copied_from=() _copied_id=() _copied_to=() _copied_to_id=() _copied_at=()
_copied_launchers=()    # the folder .ai-containers of each copy, for launcher_ro_overlay
# By that folder, what the container gets in its place, to write in (copies_launcher); and by that,
# where the container has it.
declare -A _copied_twins=() _copied_twin_at=()
# The settings and hooks made for the containers of these copies (_launch_copies_for_container):
# by the path of the copy's own, the one to mount in its place; the number of the copy, the
# place in its .git and that path, for each; and by a git directory in a copy, the original.
declare -A _copied_files=() _copied_whose=()
_copied_lines=()
_copies_marked=()       # the EXTRA_MOUNTS entries marked :copy, resolved
# The registered repositories that lie in a Docker volume, and whose copy does (copies_ensure_repo):
# their names in order; and by the name, where the container has the copy, its volume and its name
# in the set; and what is mounted read-only over the settings and hooks of each: on the host, in
# the container.
_vol_from=() _vol_ro=()
declare -A _vol_at=() _vol_to=() _vol_name=()
declare -A _copies_marked_repos=()      # the REPOS entries marked :copy
_copies_env=()          # what the container is told of its copies
_launch_set=""          # the number of this launch's set; empty where nothing is copied
_launch_held=()         # with copies off, the sets that it mounts all the same: project's folder, number

_launch_in_copies() {
  local number="" rc=0 i base dir name _br_src _br_dst _br_opts
  # The working directory, where it is a folder of the host: also as a repository that is bound.
  local primary_src="$primary_path"
  [[ -z "$primary_repo" ]] || primary_src="${repo_bind[$primary_repo]:-}"
  # The host binds of this launch as it would be without copies: source, place in the
  # container, and how it is mounted (_bind_who). Writable ones, then read-only ones.
  local -a bsrc=() bdst=() bwho=() rsrc=() rdst=() rwho=() pointers=()
  # For copies_again: how this launch was called, from where, and what it was given.
  COPIES_CALL=./sandbox.sh; [[ "$launch_dir" -ef "$_here" ]] || COPIES_CALL="$(_q "$_here/sandbox.sh")"
  COPIES_CALL="cd $(_q "$launch_dir") && $COPIES_CALL" COPIES_GIVEN=" $mode${primary_arg:+ $(_q "$primary_arg")}"
  if [[ "$_copies_want" == new ]]; then
    [[ "$_copies_mode" != off ]] || _copies_mode=on
  else number="$_copies_want"; fi
  if [[ -n "$number" ]]; then
    copies_project "$_here" || rc=$?
    (( rc != 2 )) || exit 1
  fi
  _launch_copies_choose "$number"
  _launch_copies_no_copy "$_here" ${_copied_from[@]+"${_copied_from[@]}"}
  dir="$(copies_dir)" || exit 1
  _launch_would_mount
  # Also where nothing is copied: other launches have sets there.
  _launch_copies_exposed "$dir"
  if (( ${#_copied_from[@]} + ${#_vol_from[@]} == 0 )); then
    if [[ -z "$_copies_want" ]]; then
      # Where something was there, it has a line of its own.
      if [[ "$_copies_mode" == on && ${#_copies_shared[@]} == 0 ]]; then printf 'COPIES: nothing is copied: this launch has no working directory, and no specs folder (SPECS_PATH)\n' >&2
      elif [[ "$_copies_mode" == specs && ${#_copies_shared[@]} == 0 ]]; then printf 'COPIES: nothing is copied: this launch has no specs folder (SPECS_PATH)\n' >&2; fi
      return 0
    fi
    # Says so where there is no such set, or somebody has it.
    [[ -z "$number" ]] || copies_pick "$number" || exit 1
    _launch_copies_none
  fi
  _launch_copies_sure
  _launch_copies_judge "$dir"
  # A Ctrl-C ends the launch from here on, whatever it hits: a docker client that catches
  # it ends as one that failed does, and the launch would go on without what it was to do.
  # run_container takes this back.
  trap 'exit 130' INT
  [[ -n "$number" ]] || copies_project "$_here" --make ${_copied_from[@]+"${_copied_from[@]}"} || exit 1
  # What --copy <n> mounts from a set, whatever is copied by itself (_launch_copies_choose).
  COPIES_OF=(${_copied_from[@]+"${_copied_from[@]}"} ${primary_path:+"$primary_path"})
  for name in ${repo_order[@]+"${repo_order[@]}"}; do
    [[ "${repo_mode[$name]}" == rwcopy ]] || COPIES_OF+=("${repo_bind[$name]:-@$name}")
  done
  for (( i = 0; i + 1 < ${#extra_mount_flags[@]}; i += 2 )); do
    ! _bind_read "${extra_mount_flags[i]}" "${extra_mount_flags[i+1]}" || COPIES_OF+=("$_br_src")
  done
  [[ "$specs_kind" != path ]] || COPIES_OF+=("$(resolve_path "${specs_src/#\~/$HOME}")")
  copies_pick "$_copies_want" || exit 1
  _launch_set="$COPIES_SET"
  _copy_unlock "$COPIES_PROJECT/$_launch_set" "$COPIES_PROJECT/.sets/$_launch_set"

  # The working directory has the set's number in its name: agents keep their
  # conversations by that path, in a home that all containers of a group share.
  name=""
  for i in "${!_copied_from[@]}"; do
    [[ -n "$primary_src" && "${_copied_from[i]}" -ef "$primary_src" ]] || continue
    _copied_at[i]="$workdir-$_launch_set" name=1
  done
  if [[ -n "$primary_repo" && -n "${_vol_at[$primary_repo]:-}" ]]; then _vol_at[$primary_repo]="$workdir-$_launch_set" name=1; fi
  base="${workdir##*/}-$_launch_set"
  if [[ -n "$name" && -n "${repos_used[$base]:-}" ]]; then
    printf 'ERROR: the working directory of set %s is /workspace/%s in the container, and that name is\n' "$_launch_set" "$(_term "$base")" >&2
    printf '       used by %s. Leave that out of this launch.\n' "${repos_used[$base]}" >&2
    exit 1
  fi
  _launch_copies_make
  # Of every set, also of those that this launch passed over: a container on a Mac reaches a
  # copy's own settings as .git/CONFIG, past the mount, and where its launcher was killed nobody
  # has put them back (_ro_files_restore).
  copies_altered --once || true
  if (( ${#_copied_to[@]} + ${#_vol_to[@]} == 0 )); then
    [[ -z "$_copies_want" ]] || _launch_copies_none
    copies_release
    _launch_set=""
    return 0
  fi
  # The image that the set is looked at in afterwards, built now where it is missing: after
  # the session nobody waits for a build, and to end it with Ctrl-C would look like lost
  # work. The library asks for it once: where that failed, here or for a look before, it
  # is not tried again by this launch, nor after the session.
  copies_image \
    || printf 'COPIES: set %s cannot be looked at when this container has ended, so the next launch counts it as unfinished unless it can look then\n' "$_launch_set" >&2
  _launch_copies_visible
  _launch_copies_mount
}

# _launch_copies_off: what a launch without copies says of them: nothing, but where it
# shows a container the folder they are in.
_launch_copies_off() {
  local dir
  local -a bsrc=() bdst=() bwho=() rsrc=() rdst=() rwho=() pointers=()
  dir="$(_launch_copies_dir_set)"
  # As nearly every launch without copies: nobody has any.
  [[ -e "$copies_dirs_file" || -L "$copies_dirs_file" || -e "$HOME/ai-containers-copies" || "$dir" != "$HOME/ai-containers-copies" ]] || return 0
  _launch_would_mount
  _launch_copies_exposed "$dir" off
}

# _launch_copies_dir_set: the folder for the copies as it was set, ~ read as your home.
_launch_copies_dir_set() {
  local dir="${SANDBOX_COPIES_DIR:-$HOME/ai-containers-copies}"
  printf '%s' "${dir/#\~/$HOME}"
}

# _launch_copies_no_copy <folder>…: refuses to copy a copy, or to launch from one, as a
# project can be whose launcher is in git: git would run in what an agent wrote. A copy is
# known by its path, <the project's folder>/<number>/<name>, and by the records of that
# number beside it (copies-lib.sh), whatever SANDBOX_COPIES_DIR says now. By a file
# .sets/project alone any folder that an agent can write to would pass for one.
_launch_copies_no_copy() {
  local folder way rest number name
  for folder; do
    _cd_bash folder "$folder" || continue
    way="${folder%/*}"
    while [[ "$way" == */* ]]; do
      number="${way##*/}" rest="${folder#"$way"/}"; name="${rest%%/*}" way="${way%/*}"
      [[ "$number" =~ ^[1-9][0-9]{0,5}$ && -f "$way/.sets/project" && -d "$way/.sets/$number" ]] || continue
      printf 'ERROR: %s is a copy itself, and is not copied (by the record %s).\n' "$(_term "$way/$number/$name")" "$(_term "$way/.sets/project")" >&2
      # Not "or without copies": this launcher can come from a branch that an agent wrote.
      printf '       Launch from the repository it was made from.\n' >&2
      exit 1
    done
  done
}

# _launch_copies_none: a launch that was asked for a set by name does not start in your own
# folders instead.
_launch_copies_none() {
  if [[ "$_copies_want" == new ]]; then printf 'ERROR: --copy new: this launch mounts nothing that can be copied, so it would work in\n' >&2
  else printf 'ERROR: --copy %s: that set has no copy of what this launch mounts, so it would work in\n' "$_copies_want" >&2; fi
  printf '       your own folders, and nothing is launched.\n' >&2
  copies_read_on
  exit 1
}

# _launch_copies_shared <folder or @name> <why>: says once that it is not copied.
declare -A _copies_shared=()
_launch_copies_shared() {
  [[ -z "${_copies_shared[$1]:-}" ]] || return 0
  _copies_shared[$1]=1
  printf 'NOTE: %s is shared, not copied: %s. So every container works in the %s itself\n' \
    "$(_term "$1")" "$2" "$( [[ "$1" == @* ]] && printf repository || printf folder )" >&2
}
# _launch_copies_wanted <folder> <why it cannot be copied>, with the word for that in COPIES_WHY:
# refuses the launch where somebody counts on a copy: by the mark :copy, or since a set of this
# project has one from before. A container can have brought that about, by removing .git, or by
# putting there what a message has told you to remove. Then it would get the folder itself, with
# nothing but one line about it. One that never was a repository is shared with that line.
# How to have it shared all the same stands on the page alone, as for any copy that cannot be made.
_launch_copies_wanted() {
  local n was
  if copies_made_of "$1"; then
    n="$COPIES_MADE_OF"
    case "$COPIES_WHY" in
      not-top) was="was a repository of its own when set $n was made, and is a folder in another one now" ;;
      no-origin) was="had a remote named origin when set $n was made, and has none now" ;;
      *) was="was a git repository when set $n was made, and is none now" ;;
    esac
    printf 'ERROR: %s %s.\n' "$(_term "$1")" "$was" >&2
  elif _is_one_of "$1" ${_copies_marked[@]+"${_copies_marked[@]}"}; then
    printf 'ERROR: %s has the mark :copy, and cannot be copied: %s.\n' "$(_term "$1")" "$2" >&2
  else return 0; fi
  printf '       A container can have brought that about, and would get the folder itself, so nothing is\n' >&2
  printf '       launched. docs/container-copies.md (in your ai-containers folder) says what to do, under\n' >&2
  printf '       "A damaged .git".\n' >&2
  copies_read_on
  exit 1
}

# _launch_copies_choose <number>: what is to be copied, into _copied_from and _copied_at: what
# SANDBOX_COPIES names, the marked entries, and with --copy <number> what that set has a
# copy of already. One original is copied once, whatever names it, and has one place.
# shellcheck disable=SC2178,SC2128  # there is a word in here, and a list in a function of copies-lib.sh
_launch_copies_choose() {
  local i specs="" there="" specs_repo="" name
  local _br_src _br_dst _br_opts
  local -a held=() marked=()
  [[ -z "$1" || -z "$COPIES_PROJECT" ]] || { copies_repos "$1"; held=(${COPIES_REPOS[@]+"${COPIES_REPOS[@]}"}); }
  if [[ "$specs_kind" == path ]]; then
    specs="$(resolve_path "${specs_src/#\~/$HOME}")"
    # One that is not there is named where the pointers are resolved.
    [[ -d "$specs" ]] && { [[ "$_copies_mode" != off ]] || _launch_copies_has "$specs"; } || specs=""
    # The folder that a repository was added from: SPECS_PATH leads to that repository then
    # (pointer_already_mounted_as), so it is @<name>, however it is written.
    for name in "${!repo_source_real[@]}"; do
      if [[ -n "$specs" && "${repo_source_real[$name]}" -ef "$specs" && ! "$specs" -ef "${primary_path:-/nonexistent}" ]]; then specs_repo="$name" specs=""; fi
    done
  else specs_repo="$specs_src"; fi
  _launch_copies_choose_repos "$1"

  for (( i = 0; i + 1 < ${#extra_mount_flags[@]}; i += 2 )); do
    _bind_read "${extra_mount_flags[i]}" "${extra_mount_flags[i+1]}" || continue
    [[ -z "$primary_path" || "$_br_dst" != "$workdir" ]] || continue
    [[ "$_br_dst" != /workspace/specs || "$_br_opts" == ro || ! "$_br_src" -ef "${specs:-/nonexistent}" ]] || there=1
    if _launch_copies_has "$_br_src"; then marked+=("$_br_src" "$_br_dst")
    elif _is_one_of "$_br_src" ${_copies_marked[@]+"${_copies_marked[@]}"}; then
      if [[ "$_copies_mode" != off ]]; then marked+=("$_br_src" "$_br_dst")
      else _launch_copies_shared "$_br_src" "set $1 has no copy of it, and copies are off"; fi
    fi
  done
  # The specs have a place of their own only where no other setting names them.
  if [[ -n "$specs" && ! "$specs" -ef "${primary_path:-/nonexistent}" ]] && ! _is_one_of "$specs" ${marked[@]+"${marked[@]}"}; then
    _launch_copies_add "$specs" /workspace/specs
    if _is_one_of "$specs" ${_copied_from[@]+"${_copied_from[@]}"} && [[ -n "${repos_used[specs]:-}" && -z "$there" ]]; then
      _launch_name_taken specs SPECS_PATH
    fi
  fi
  if [[ -n "$primary_path" ]] && { [[ "$_copies_mode" == on || ( -n "$specs" && "$specs" -ef "$primary_path" ) ]] || _launch_copies_has "$primary_path"; }; then
    _launch_copies_add "$primary_path" "$workdir"
  fi
  for (( i = 0; i < ${#marked[@]}; i += 2 )); do _launch_copies_add "${marked[i]}" "${marked[i+1]}"; done
}
# _launch_copies_choose_repos <number>, in there: the registered repositories among it. Copied is the
# working directory, the specs, what has the mark, and what the set asked for has a copy of. One
# that lies in a volume gets its copy in a volume (_vol_from); one that is a folder of the host,
# as on Linux, is copied as the folder it is.
#   A working directory has to be writable, so :rw there does not say that it is to be shared.
# With :ro somebody has asked for the original, which nobody can write to there, and :rwcopy has a
# copy already.
_launch_copies_choose_repos() {
  local name wants
  for name in ${repo_order[@]+"${repo_order[@]}"}; do
    wants=""
    if [[ "$name" == "$primary_repo" && "$_copies_mode" == on ]] || [[ "$name" == "$specs_repo" && "$_copies_mode" != off ]]; then wants=1; fi
    if [[ "${repo_mode[$name]}" == rwcopy ]]; then
      if [[ -n "$wants" && -z "${_copies_shared["@$name"]:-}" ]]; then
        _copies_shared["@$name"]=1
        printf 'NOTE: @%s gets no copy of its own: REPOS has it as :rwcopy, and all containers of this launch directory share that one\n' "$name" >&2
      fi
      continue
    elif _launch_copies_has "${repo_bind[$name]:-@$name}"; then wants=1
    elif [[ -n "${_copies_marked_repos[$name]:-}" ]]; then
      if [[ "$_copies_mode" != off ]]; then wants=1
      else _launch_copies_shared "@$name" "set $1 has no copy of it, and copies are off"; fi
    elif [[ -n "$wants" && "${repo_mode[$name]}" == ro && "$name" != "$specs_rw" ]]; then
      _launch_copies_shared "@$name" "REPOS has it read-only"; wants=""
    fi
    [[ -n "$wants" ]] || continue
    if [[ -z "${repo_bind[$name]:-}" ]]; then _vol_from+=("$name"); _vol_at[$name]="/workspace/$name"
    else
      [[ -z "${_copies_marked_repos[$name]:-}" ]] || _copies_marked+=("${repo_bind[$name]}")
      _launch_copies_add "${repo_bind[$name]}" "/workspace/$name"
    fi
  done
}
# _launch_copies_has <folder or @name>, in _launch_copies_choose: whether the set asked for has a copy of it.
_launch_copies_has() {
  local k
  for (( k = 1; k < ${#held[@]}; k += 2 )); do _same_original "${held[k]}" "$1" && return 0; done
  return 1
}
# _same_original <original> <other>: each a folder, or @<name> for a repository in a volume, which
# no path is: beside this launch there can be a folder of that name.
_same_original() {
  if [[ "$1$2" == *@* && ( "$1" == @* || "$2" == @* ) ]]; then [[ "$1" == "$2" ]]; else [[ "$1" -ef "$2" ]]; fi
}
# _is_one_of <folder> <folder>…: whether the first is one of the others, by the disk's word.
_is_one_of() {
  local other
  for other in "${@:2}"; do [[ ! "$1" -ef "$other" ]] || return 0; done
  return 1
}
# A folder that a repository in a volume was added from is another place than that volume, and one
# that a repository is bound from is copied at both of its places (_launch_copies_mount).
_launch_copies_add() {  # <original> <where the container has it>
  local id
  ! _is_one_of "$1" ${_copied_from[@]+"${_copied_from[@]}"} || return 0
  id="$(_launch_copies_number "$1")" || id=unknown
  _copied_from+=("$1"); _copied_id+=("$id"); _copied_at+=("$2")
}
# _launch_copies_number <folder, without links>: its device and inode, taken from the folder
# that has this very path. By the path alone it could be the one that a link leads to, which a
# container puts there for a moment, now and when the copy is made. So the folder is entered,
# and from there on held; each step up from it, which nobody can turn, has to have the path's
# next name for the folder below. 1 where it does not, or the system has no numbers.
_launch_copies_number() { _ac_held_id "$1"; }

# _launch_copies_sure: refuses a launch that would be refused later, or that docker would
# not run, before a copy is made for it. Which git copies need, copy-make.sh says; but where
# none runs, to ask it opens an installer on a Mac.
_launch_copies_sure() {
  local i dir name said you agent
  # What lies in a volume is copied in a container, which brings its own.
  if (( ${#_copied_from[@]} > 0 )) && ! _git_usable; then
    printf 'ERROR: copies are made with git, and it does not run on this machine.\n' >&2
    printf '       Install it (on a Mac: xcode-select --install).\n' >&2
    copies_read_on
    exit 1
  fi
  # A copy belongs to whoever launches, and stays theirs: an owner given to files that an agent
  # chose could be given to the wrong ones. On a Mac the file sharing shows the agent all of
  # it as its own. In a launch validate_sandbox_ids has seen the number; asked again, since
  # (( )) runs what stands in anything else.
  you="$(id -u)" agent="${SANDBOX_UID:-$you}"
  if [[ ! "$agent" =~ ^[0-9]{1,10}$ ]]; then
    printf 'ERROR: SANDBOX_UID/SANDBOX_GID must be numeric ids from 0 to 4294967294 (got %q / %q).\n' "$agent" "${SANDBOX_GID:-$(id -g)}" >&2
    exit 1
  fi
  if [[ "$OSTYPE" != darwin* ]] && (( 10#$agent != you )); then
    printf 'ERROR: the agent of this launch is user %s (SANDBOX_UID), and you are user %s. A copy belongs to\n' "$agent" "$you" >&2
    printf '       you, so the agent may not be able to write in it. Nothing is copied; refusing the launch.\n' >&2
    printf '       Launch as user %s%s. Or, for this launch, work\n' "$agent" "$( (( you == 0 )) || printf ', or without SANDBOX_UID' )" >&2
    printf '       in your own folders: --no-copies.\n' >&2
    exit 1
  fi
  _limit_ok SANDBOX_LAUNCHER_MAX "${SANDBOX_LAUNCHER_MAX:-50}"
  _limit_ok SANDBOX_GIT_MAX "${SANDBOX_GIT_MAX:-200}"
  # By these numbers a copy is known to be one of the folder that was judged. Without them a
  # container that turns a folder into a link could have another one copied.
  for i in "${!_copied_from[@]}"; do
    [[ "${_copied_id[i]}" == unknown ]] || continue
    printf 'ERROR: which folder %s is cannot be told for sure: it led elsewhere when the launch\n' "$(_term "${_copied_from[i]}")" >&2
    printf '       looked, or the system does not say its device and inode. Nothing is copied; refusing the\n' >&2
    printf '       launch. See what stands there before you try again.\n' >&2
    exit 1
  done
  # A pointer that is mounted under a name of its own, which something else has.
  for (( i = 0; i < ${#pointers[@]}; i += 4 )); do
    dir="$(resolve_path "${pointers[i+1]}")" name="${pointers[i+2]#/workspace/}"
    [[ -d "$dir" ]] && ! _is_one_of "$dir" "${primary_path:-/nonexistent}" ${_copied_from[@]+"${_copied_from[@]}"} \
      && ! pointer_already_mounted_as "$dir" >/dev/null || continue
    if [[ "$name" == vault && -L "$dir/.obsidian" ]]; then _obs_link_refuse "$dir/.obsidian"; fi
    [[ -z "${repos_used[$name]:-}" ]] || _launch_name_taken "$name" "${pointers[i]}"
  done
  ! said="$(docker image inspect "$image_name" 2>&1 >/dev/null)" || return 0
  printf 'ERROR: there is no image %s to run, so nothing is copied: %s\n' "$(_term "$image_name")" "$(_term "${said%%$'\n'*}")" >&2
  printf '       Build it first: ./build.sh\n' >&2
  exit 1
}
_launch_name_taken() {  # <name> <pointer>
  printf "ERROR: name '%s' is used by %s, but %s also mounts at /workspace/%s.\n" "$1" "${repos_used[$1]}" "$2" "$1" >&2
  printf "       They are different directories; rename the repo or point %s elsewhere.\n" "$2" >&2
  exit 1
}

# _launch_would_mount: fills bsrc and the others of _launch_in_copies, and pointers: name,
# value, place and mode of each pointer to a host folder. Those are resolved only after
# this, and the group's folders mounted; of the group, every folder counts.
_launch_would_mount() {
  local i d _br_src _br_dst _br_opts
  local -a flags=(${output_mount_flags[@]+"${output_mount_flags[@]}"} ${extra_mount_flags[@]+"${extra_mount_flags[@]}"} ${repo_mount_flags[@]+"${repo_mount_flags[@]}"})
  for (( i = 0; i + 1 < ${#flags[@]}; i += 2 )); do
    _bind_read "${flags[i]}" "${flags[i+1]}" || continue
    [[ "$_br_src" != /* ]] || _launch_would_add "$_br_src" "$_br_dst" "$_br_opts" "$(_bind_who "$_br_dst")"
  done
  [[ -z "${VAULT_PATH:-}" ]] || pointers+=(VAULT_PATH "${VAULT_PATH/#\~/$HOME}" /workspace/vault rw)
  [[ "$specs_kind" != path ]] || pointers+=(SPECS_PATH "${specs_src/#\~/$HOME}" /workspace/specs rw)
  [[ "$docs_kind" != path ]] || pointers+=(DOCS_PATH "${docs_src/#\~/$HOME}" /workspace/docs "$docs_mode")
  [[ "$arch_kind" != path ]] || pointers+=(ARCHITECTURE_REPO_PATH "${arch_src/#\~/$HOME}" /workspace/architecture "$arch_mode")
  for (( i = 0; i < ${#pointers[@]}; i += 4 )); do
    _launch_would_add "$(resolve_path "${pointers[i+1]}")" "${pointers[i+2]}" "${pointers[i+3]}" "by ${pointers[i]}"
  done
  for d in "$_gr"/*/ "$_gr"/.[!.]*/; do
    d="${d%/}"; _launch_would_add "$d" "$dev_home/${d##*/}" rw "as a directory of the container group"
  done
}
_launch_would_add() {  # <source> <place> <mode> <how>
  local dir
  [[ -d "$1" ]] && _cd_phys dir "$1" || return 0
  if [[ ",$3," == *,ro,* ]]; then rsrc+=("$dir") rdst+=("$2") rwho+=("$4")
  else bsrc+=("$dir") bdst+=("$2") bwho+=("$4"); fi
}

# _launch_copies_judge <the folder for the copies>: refuses the launch where the agent could
# have turned a way to what it mounts, copied or not, as launcher_ro_overlay does with the
# mounts of the launch as it is; or the way to that folder, which would put the sets there
# are, and the work in them, out of sight.
#   What is copied has to be the very folder at the end of a way that was judged. A launch
# resolves a path more than once, and a link that stood there one of those times would have
# the way to one folder judged, and another one copied. The number is what both have in common.
_launch_copies_judge() {
  local i k ways=${#_host_ways[@]}
  local -A sure=()
  local uid="${SANDBOX_UID:-$(id -u)}" gid="${SANDBOX_GID:-$(id -g)}"
  local -a ro_dsts=()
  local -A pinned=()
  for (( i = 0; i < ${#pointers[@]}; i += 4 )); do
    _host_way_add "${pointers[i]}" "${pointers[i+1]}" "$(resolve_path "${pointers[i+1]}")"
  done
  _host_way_add "the folder for the copies" "$(_launch_copies_dir_set)" "$1"
  for (( i = 0; i + 3 < ${#_host_ways[@]}; i += 4 )); do
    _host_way_judge "$i"
    for k in "${!_copied_from[@]}"; do
      [[ "${_host_ways[i+3]}" == "${_copied_from[k]}" ]] || continue
      [[ -n "$_host_way_end" && "$(_launch_copies_number "$_host_way_end")" == "${_copied_id[k]}" ]] \
        || _host_way_refuse "${_host_ways[i]}" "${_host_ways[i+1]}" changed "" ""
      sure[$k]=1
    done
  done
  for k in "${!_copied_from[@]}"; do
    [[ -n "${sure[$k]:-}" ]] || _host_way_refuse "a folder to be copied" "${_copied_from[k]}" changed "" ""
  done
  # run_container records the pointers' own when it comes to them.
  _host_ways=(${_host_ways[@]+"${_host_ways[@]:0:ways}"})
}

# _launch_copies_dirs <this launch's folder for the copies> [off]: sets dirs, the folders that no
# container is to be shown: this one, the usual one, and those that launches of this home have
# used for other projects; whose, whose sets those have; and silent, those that did not answer.
# One that holds no set has nothing to show, but for this launch's own with copies on, which is
# about to.
_launch_copies_dirs() {
  local dir owners rc i at fd end=$(( SECONDS + _ac_read_secs ))
  local -a others=("$HOME/ai-containers-copies") more=() alive=() ask=() fds pids
  local -A line_of=() asked=()
  if [[ -e "$copies_dirs_file" || -L "$copies_dirs_file" ]]; then
    if [[ -f "$copies_dirs_file" && ! -L "$copies_dirs_file" ]] && { mapfile -t -n 1001 more < "$copies_dirs_file"; } 2>/dev/null; then
      if (( ${#more[@]} > 1000 )); then
        printf 'COPIES: %s has more than 1000 lines, and what comes behind them is not looked at. Take out those whose folder is gone\n' "$(_term "$copies_dirs_file")" >&2
      fi
      others+=("${more[@]:0:1000}")
      for i in "${!more[@]}"; do line_of["/${more[i]}"]=$(( i + 1 )); done
    else
      printf 'COPIES: %s cannot be read, so this launch does not know where other projects have copies\n' "$(_term "$copies_dirs_file")" >&2
    fi
  fi
  dirs=() whose=() silent=()
  if [[ -z "${2:-}" ]]; then dirs+=("$1"); whose+=(""); alive+=("$1"); fi
  for dir in "$1" "${others[@]}"; do
    [[ "$dir" == /* && -z "${asked["/$dir"]:-}" ]] && ! _is_word "$dir" ${dirs[@]+"${dirs[@]}"} || continue
    asked["/$dir"]=1; ask+=("$dir")
  done
  # Behind each can be a disk that is not there any more, so they are asked side by side, and
  # there is one time limit for all. As _ac_read_bounded asks; no more than a hundred at once,
  # since a Mac gives a program 256 open files.
  for (( at = 0; at < ${#ask[@]}; at += 100 )); do
    fds=() pids=()
    for dir in "${ask[@]:at:100}"; do
      exec {fd}< <(exec "${BASH:-bash}" -c "$_launch_copies_owners" _ "$dir" 2>/dev/null)
      fds+=("$fd"); pids+=("$!")
    done
    for i in "${!fds[@]}"; do
      dir="${ask[at + i]}" fd="${fds[i]}" owners="" rc=0
      LC_ALL=C IFS= read -r -d '' -t "$(( end > SECONDS ? end - SECONDS : 0 )).01" -u "$fd" owners || rc=$?
      exec {fd}<&-
      if (( rc > 128 )); then
        kill -KILL "${pids[i]}" 2>/dev/null || true
        silent["/$dir"]=1 owners=""
        printf 'COPIES: %s, where launches have kept copies, does not answer. Whether this launch shows it to a container goes by its name alone.' "$(_term "$dir")" >&2
        [[ -z "${line_of["/$dir"]:-}" ]] || printf ' If it is gone for good, take line %s out of %s' "${line_of["/$dir"]}" "$(_term "$copies_dirs_file")" >&2
        printf '\n' >&2
      else
        while [[ "$owners" == *[$'\r\n'] ]]; do owners="${owners%?}"; done
        [[ -n "$owners" ]] && ! _is_one_of "$dir" ${alive[@]+"${alive[@]}"} || continue
        alive+=("$dir")
      fi
      dirs+=("$dir"); whose+=("$owners")
    done
  done
}
_is_word() { local other; for other in "${@:2}"; do [[ "$1" != "$other" ]] || return 0; done; return 1; }   # <text> <text>…
# What looks into such a folder, in a process that can be ended: nothing where there is no set,
# else a line, and the launcher directories that the records there name, a line each.
# shellcheck disable=SC2016  # the shell that is started expands it
_launch_copies_owners='
cd / && export LC_ALL=C || exit 1
n=0
for f in "$1"/*/.sets/project; do
  [[ -e "$f" ]] || continue
  (( n > 0 )) || echo sets
  (( ++n <= 100 )) || break
  [[ -f "$f" && ! -L "$f" ]] && IFS= read -r -n 4096 line < "$f" && [[ "$line" == /*/* ]] && printf "%s\n" "$line"
done
exit 0'
# _launch_copies_whose <what that printed>: whose they are, for a message.
_launch_copies_whose() {
  local -a lines=()
  mapfile -t lines <<< "$1"
  case "${#lines[@]}" in
    0|1) printf 'other projects' ;;
    2) _term "${lines[1]%/*}" ;;
    *) printf '%s and %s more' "$(_term "${lines[1]%/*}")" "$(( ${#lines[@]} - 2 ))" ;;
  esac
}
# _launch_copies_exposed <the folder for the copies> [off]: a container that is shown that
# folder, or something in it, has the sets of others before it. A writable mount of it
# refuses the launch, a read-only one is named. With copies off a writable one is named, and
# one of a set that somebody has refuses; else this launch has it. The same holds for the
# folders of other projects.
_launch_copies_exposed() {
  local i dir which group="" copies="" how what taken held rc
  local d
  local -a dirs=() whose=()
  local -A silent=()
  if [[ -z "${2:-}" ]]; then
    # By their paths: the group's folders are made by its first launch, after this.
    _canon_lex group "$_gr"; _canon_lex copies "$1"
    if [[ "$copies/" == "$group"/* || "$group" == "$copies"/* ]]; then
      printf 'ERROR: the folder for the copies, %s, and the folder of the container group, %s, lie\n' "$(_term "$1")" "$(_term "$_gr")" >&2
      printf '       in one another, and that one every container of the group has. Name another one for the\n' >&2
      printf '       copies: SANDBOX_COPIES_DIR in sandbox.local.env\n' >&2
      exit 1
    fi
  fi
  _launch_copies_dirs "$1" "${2:-}"
  for d in ${dirs[@]+"${!dirs[@]}"}; do
    dir="${dirs[d]}"
    which="the folder for the copies, $(_term "$dir")"
    [[ "$dir" == "$1" ]] || which="the folder for the copies of $(_launch_copies_whose "${whose[d]}"), $(_term "$dir")"
    for i in "${!bsrc[@]}"; do
      _launch_copies_shown "${bsrc[i]}" "$dir" || continue
      if [[ -n "${2:-}" ]]; then
        rc=0 held=""
        [[ "$how" != "lies in" || -n "${silent["/$dir"]:-}" ]] || _launch_copies_hold "${bsrc[i]}" "$dir" || rc=$?
        (( rc != 2 )) || exit 1
        if (( rc == 1 )); then
          printf 'ERROR: %s, mounted writable at %s %s,\n' "$(_term "${bsrc[i]}")" "$(_term "${bdst[i]}")" "${bwho[i]}" >&2
          printf '       lies in set %s in %s, which is %s: two containers would write to it.\n' "${taken%%/*}" "$which" "$(copies_is "${taken#*/}")" >&2
          printf '       End that one first, or launch from the repository that the copy was made from.\n' >&2
          exit 1
        fi
        printf 'WARNING: %s, mounted writable at %s %s,\n' "$(_term "${bsrc[i]}")" "$(_term "${bdst[i]}")" "${bwho[i]}" >&2
        if [[ -n "$held" ]]; then printf '         lies in set %s in %s: no launch with copies gets that until this one has ended.\n' "$held" "$which" >&2
        else printf '         %s %s: this container can write to %s.\n' "$how" "$which" "$what" >&2; fi
        continue
      fi
      printf 'ERROR: %s, mounted writable at %s %s,\n' "$(_term "${bsrc[i]}")" "$(_term "${bdst[i]}")" "${bwho[i]}" >&2
      printf '       %s %s: this container could write to %s.\n' "$how" "$which" "$what" >&2
      if [[ "$dir" == "$1" ]]; then
        printf '       Leave it out, or mount a narrower folder, or have the copies elsewhere\n' >&2
        printf '       (SANDBOX_COPIES_DIR in sandbox.local.env).\n' >&2
      else printf '       Leave it out, or mount a narrower folder.\n' >&2; fi
      exit 1
    done
    [[ -z "${2:-}" ]] || continue
    for i in "${!rsrc[@]}"; do
      _launch_copies_shown "${rsrc[i]}" "$dir" || continue
      printf 'WARNING: %s, mounted read-only at %s %s,\n' "$(_term "${rsrc[i]}")" "$(_term "${rdst[i]}")" "${rwho[i]}" >&2
      printf '         %s %s: this container can read %s.\n' "$how" "$which" "$what" >&2
    done
  done
  # What says where the others' are: no launch mounts it by itself, but a folder above it can.
  [[ -e "$copies_dirs_file" ]] || return 0
  for i in "${!bsrc[@]}"; do
    _folder_in "$ai_containers_root" "${bsrc[i]}" || continue
    printf 'WARNING: %s, mounted writable at %s %s,\n' "$(_term "${bsrc[i]}")" "$(_term "${bdst[i]}")" "${bwho[i]}" >&2
    printf '         shows %s, by which launches know where other projects have copies: this container can change it.\n' "$(_term "$copies_dirs_file")" >&2
  done
}
# _launch_copies_lib: ends a launch that needs copies-lib.sh, where it was not there at the start.
_launch_copies_lib() {
  declare -F copies_hold >/dev/null && return 0
  printf 'ERROR: %s is not there. Bring it back with ./sync-to-projects.sh, in your ai-containers folder.\n' "$(_term "$_here/copies-lib.sh")" >&2
  exit 1
}
# _launch_copies_hold <folder> <folder for copies that it lies in>: takes the set in there that
# the folder lies in, or where it lies in none all of that project's, for as long as this launch
# runs: a launch with copies would else hand it to a second container. Sets which, their
# numbers. 1 where somebody has one, which is taken then, "<n>/<who>"; 2 where nothing can be
# recorded, which is said.
_launch_copies_hold() {
  local way="${1%/}" rest="" n rc
  taken="" held=""
  while [[ ! "$way" -ef "$2" ]]; do
    rest="${way##*/}/$rest" way="${way%/*}"
    [[ -n "$way" ]] || return 0
  done
  [[ -n "$rest" ]] || return 0
  _launch_copies_lib
  COPIES_PROJECT="$way/${rest%%/*}"; rest="${rest#*/}"
  [[ -d "$COPIES_PROJECT/.sets" ]] || return 0
  copies_sets
  for n in ${COPIES_SETS[@]+"${COPIES_SETS[@]}"}; do
    ! copies_is_number "${rest%%/*}" || [[ "$n" == "${rest%%/*}" ]] || continue
    rc=0; copies_hold "$n" || rc=$?
    if (( rc == 1 )); then taken="$n/$(copies_holder "$n" || printf 'a launch')"; fi
    (( rc == 0 )) || return "$rc"
    _launch_held+=("$COPIES_PROJECT" "$n")
    _copy_unlock "$COPIES_PROJECT/$n" "$COPIES_PROJECT/.sets/$n"
    # From here on somebody works in it, so what was found in it before does not count.
    copies_got "$n"
    held+="${held:+, }$n"
  done
}
# _launch_copies_shown <mounted folder> <the folder for the copies>, in _launch_copies_exposed:
# whether the one shows the other; how and what are the words for it then.
_launch_copies_shown() {
  if [[ -n "${silent["/$2"]:-}" ]]; then
    if [[ "$2/" == "${1%/}"/* ]]; then how=shows what="every set"
    elif [[ "$1/" == "$2"/* ]]; then how="lies in" what="a set that another one may have"
    else return 1; fi
  elif _folder_in "$2" "$1"; then how=shows what="every set"
  elif _folder_in "$1" "$2"; then how="lies in" what="a set that another one may have"
  else return 1; fi
}
# _folder_in <folder> <other>: whether the one is the other, or lies in it. The disk
# compares, not the text, since one can take x and X for the same; and <folder> need not
# be there yet.
_folder_in() {
  local way="${1%/}"
  while :; do
    [[ ! "${way:-/}" -ef "$2" ]] || return 0
    [[ -n "$way" ]] || return 1
    way="${way%/*}"
  done
}

# _launch_copies_visible: names each original that this container can still write to, whole
# or in part, through a mount that shows it under another name.
_launch_copies_visible() {
  local i k part
  local -A named=()
  for i in "${!_copied_to[@]}"; do
    for k in "${!bsrc[@]}"; do
      # The agent's output goes to the launch directory, which lies in the project.
      case "${bdst[k]}" in /workspace/.agent-blocked|/workspace/.agent-discovery) continue ;; esac
      [[ -z "${named["$i ${bsrc[k]}"]:-}" ]] && ! _is_one_of "${bsrc[k]}" "${_copied_from[@]}" || continue
      if _folder_in "${_copied_from[i]}" "${bsrc[k]}"; then part=""
      elif _folder_in "${bsrc[k]}" "${_copied_from[i]}"; then part="a part of "
      else continue; fi
      named["$i ${bsrc[k]}"]=1
      printf 'WARNING: %s is copied, and this container can write to %sthe original all the same:\n' "$(_term "${_copied_from[i]}")" "$part" >&2
      printf '         %s is mounted writable at %s %s.\n' "$(_term "${bsrc[k]}")" "$(_term "${bdst[k]}")" "${bwho[k]}" >&2
    done
  done
}

# _launch_copies_gits <original>: sets own and common, its git directory and the one that has
# its settings, which differ for a linked worktree. Found from the files, whose reads are
# bounded: git itself would read the settings with all they include, and wait for ever for a
# pipe among those. 1 where they lead nowhere.
_launch_copies_gits() {
  local to=""
  own="$1/.git"
  if [[ -f "$own" ]]; then
    _git_ptr_read "$own" to || true
    [[ "$to" == "gitdir: "* ]] && _cd_phys own "$1" "${to#gitdir: }" || return 1
  fi
  common="$own"
  if [[ -f "$own/commondir" ]]; then
    _git_ptr_read "$own/commondir" to || true
    _cd_phys common "$own" "$to" || return 1
  fi
  [[ -d "$common" ]] && _cd_phys common "$common"
}
# _launch_copies_settings <original>: names, once, what makes git run programs there
# (_git_report_once), before it is copied. The container gets it all, and in the original it
# can be looked at and changed; the copy itself has none of it.
_launch_copies_settings() {
  local own="" common=""
  _launch_copies_gits "$1" && ! _git_reported "$common" || return 0
  _git_report_once "$common" "$common" "is about to be copied" ""
}
# _launch_copies_submodule <original> <modules/…> <folder for the container>: the same for a
# submodule. Which ones come along is known once the copy is there. One whose git directory
# lies in its own checkout, as old ones do, is named by its name, and what the container gets
# is shown for it.
_launch_copies_submodule() {
  local own="" common="" at="" name="" d
  if _launch_copies_gits "$1"; then
    for d in "$own" "$common"; do
      if [[ -z "$at" && -f "$d/$2/config" ]]; then _cd_phys at "$d/$2" || at=""; name="$at"; fi
    done
  fi
  [[ -n "$at" ]] || { at="$3/$2"; name="the submodule ${2#modules/} of $1"; }
  _git_reported "$at" || _git_report_once "$at" "$name" "was copied for this container" ""
}

_in_a_copy() {  # <folder>: whether it lies in a copy of this launch, as a launcher that a team keeps in git
  local copy
  for copy in ${_copied_to[@]+"${_copied_to[@]}"}; do [[ "$1/" != "$copy"/* ]] || return 0; done
  return 1
}

# _launch_copies_for_container <i> <whether it was there before>: finds what the container gets
# in the place of the copy's own settings and hooks. Those are harmless, since an editor on
# the host runs git in a copy by itself; the original's are in a folder beside the set's
# records (copies-lib.sh), with a list, `mounts`, of what is to be mounted. No container can
# write there. But a line that led elsewhere would show this one any file of the host's, and
# docker makes what is not there, on the host. So anything but the list's own form refuses
# the launch. Without that folder the container gets what the copy itself has, which is all of
# it in a copy from before there was one, and next to nothing where somebody removed it.
#   git makes no hooks folder for itself, and many a program that copies or tidies folders drops
# an empty one: where the copy's is gone, it is made, as for any other repository.
_launch_copies_for_container() {
  local copy="${_copied_to[$1]}" from="${_copied_from[$1]}" had="$2" dir g="" list line d k
  local -a lines=()
  if ! dir="$(copies_for_container "$_launch_set" "${copy##*/}")"; then
    printf 'COPIES: set %s has no record of the settings and hooks of %s, so the container gets those that the copy itself has. A new set has them all: %s\n' \
      "$_launch_set" "$(_term "${copy##*/}")" "$(copies_again new)" >&2
    return 0
  fi
  list="$dir/mounts"
  [[ -d "$dir" && ! -L "$dir" && -f "$list" && ! -L "$list" ]] && _cd_phys dir "$dir" \
    || _launch_copies_unfit "$copy" "$(_term "$dir") has no list of them (mounts)"
  [[ -d "$copy/.git" && ! -L "$copy/.git" ]] && _cd_phys g "$copy/.git" || _launch_copies_unfit "$copy" "it has no folder .git"
  mapfile -t lines < "$list"
  for line in "${lines[@]}"; do
    _launch_copies_is_place "$line" || _launch_copies_unfit "$copy" "$(_term "$list") has a line that none of its kind has: $(copies_shown "$line")"
    if [[ "$line" == *hooks && ! -e "$g/$line" && ! -L "$g/$line" ]] && _launch_copies_plain "$g" "${line%hooks}config"; then
      ( _hold "$g" && mkdir -- "./$line" ) 2>/dev/null || true
    fi
    for d in "$dir" "$g"; do
      _launch_copies_plain "$d" "$line" && continue
      k="file"; [[ "$line" == *config ]] || k="folder"
      _launch_copies_unfit "$copy" "$(_term "$list") names $line, which is no $k in $(_term "$d"), or behind a link"
    done
    [[ -z "${_copied_files["$g/$line"]:-}" ]] || continue
    _copied_files["$g/$line"]="$dir/$line"
    _copied_lines+=("$1" "$line" "$dir/$line")
    d="$g/$line"; _copied_whose["${d%/*}"]="$from"
  done
  for line in config "${lines[@]}"; do
    line="${line%config}"; line="${line%hooks}"
    for d in config hooks; do
      [[ -n "${_copied_files["$g/$line$d"]:-}" ]] || _launch_copies_unfit "$copy" "$(_term "$list") does not name $line$d"
    done
  done
  for line in "${lines[@]}"; do
    [[ "$line" == *config ]] || continue
    [[ -n "$had" || "$line" == config ]] || _launch_copies_submodule "$from" "${line%/config}" "$dir"
  done
}
_launch_copies_is_place() {  # <line> [more]: config or hooks, of the repository or of a submodule; more: commondir and config.worktree too
  local LC_ALL=C kinds='config|hooks'
  [[ -z "${2:-}" ]] || kinds+='|commondir|config[.]worktree'
  [[ "$1" =~ ^(modules/([A-Za-z0-9._-]+/)+)?($kinds)$ && "$1" != */./* && "$1" != */../* ]]
}
_launch_copies_plain() {  # <folder> <line>: it is there, a file or a folder as its name says, and nothing on the way is a link
  local way="$1" rest="$2/"
  while [[ -n "$rest" ]]; do
    way+="/${rest%%/*}" rest="${rest#*/}"
    [[ ! -L "$way" ]] || return 1
  done
  if [[ "$2" == *config ]]; then [[ -f "$way" ]]; else [[ -d "$way" ]]; fi
}
_launch_copies_unfit() {  # <copy> <why>, in _launch_copies_for_container
  printf 'ERROR: the settings and hooks for the container cannot be put into the copy %s:\n' "$(_term "$1")" >&2
  printf '       %s; refusing the launch.\n' "$2" >&2
  if [[ -n "$had" ]]; then _launch_copies_another
  elif copies_undo "$_launch_set" "${1##*/}"; then printf '       What was copied is removed.\n' >&2; fi
  exit 1
}
_launch_copies_another() {
  printf '       To work in another set: %s\n' "$(copies_again new)" >&2
  printf '       To be rid of this one, which asks first: ./copies.sh rm %s\n' "$_launch_set" >&2
}

# _launch_copies_of_another <original>: whether the set has a copy of another repository, which was
# in this place then: a fresh clone of one, say. A copy is known by the path of its original, and
# what tells is the address of origin, then and now (normalise_git_url). Where that differs in the
# same folder, somebody gave it another address: the copy stays, and that is said. In another
# folder it can be another repository, or the same one by another way in, which nobody can know
# here. So that gets a copy of its own from copies_ensure, and once the first address is back, it has
# the first copy again. A fresh clone from the same address goes on with its copies. So does a
# folder that was moved, the specs say: or a fresh copy would stand in the container, beside the
# one with the work.
_launch_copies_of_another() {
  local k at="" dir was="" now shown
  shown="$(_term "$1")"
  if ! _launch_copies_known "$1"; then
    for (( k = 0; k + 1 < ${#have[@]}; k += 2 )); do
      copies_original_moved "$_launch_set" "${have[k]}" "${have[k + 1]}" "$1" || continue
      copies_disown "$_launch_set" "${have[k]}" "$1" || exit 1
      printf 'COPIES: %s was at %s when set %s was made: it has its copy there again\n' "$shown" "$(_term "${have[k + 1]}")" "$_launch_set" >&2
      have[k + 1]="$1"
      break
    done
  fi
  now="$(_checkout_origin_url "$1")" && now="$(normalise_git_url "$now")" || return 0
  for (( k = 0; k + 1 < ${#have[@]}; k += 2 )); do
    [[ "${have[k + 1]}" -ef "$1" ]] || continue
    at="$k"
    dir="$(copies_for_container "$_launch_set" "${have[k]}")" && was="$(_config_origin_url "$dir/config")" && was="$(normalise_git_url "$was")" || return 0
    [[ "$was" != "$now" ]] || return 0
    break
  done
  for (( k = 0; k + 1 < ${#have[@]}; k += 2 )); do
    copies_disowned "${have[k + 1]}" "$1" && dir="$(copies_for_container "$_launch_set" "${have[k]}")" && dir="$(_config_origin_url "$dir/config")" || continue
    [[ "$(normalise_git_url "$dir")" == "$now" ]] || continue
    [[ -z "$at" ]] || copies_disown "$_launch_set" "${have[at]}" || exit 1
    copies_disown "$_launch_set" "${have[k]}" "$1" || exit 1
    printf 'COPIES: %s comes from %s again, so it has the copy that it had before\n' "$shown" "$(_term "$now")" >&2
    return 0
  done
  [[ -n "$at" ]] || return 0
  if copies_same_folder "$_launch_set" "${have[at]}" "$1"; then
    printf 'COPIES: the copy of %s in set %s has the origin that it was made with, %s; %s has %s now. A new set gets that: %s\n' \
      "$shown" "$_launch_set" "$(_term "$was")" "$shown" "$(_term "$now")" "$(copies_again new)" >&2
    return 0
  fi
  copies_disown "$_launch_set" "${have[at]}" || exit 1
  printf 'NOTE: %s is another folder than when set %s was made, and comes from another address: %s then, %s now.\n' \
    "$shown" "$_launch_set" "$(_term "$was")" "$(_term "$now")" >&2
  printf '      So it gets a copy of its own. The old one stays, and no container gets it until the first address is\n' >&2
  printf '      back: %s\n' "$(_term "$COPIES_PROJECT/$_launch_set/${have[at]}")" >&2
}

_launch_copies_known() {  # <folder>, in _launch_copies_make: whether the set has a copy by this path
  local k
  for (( k = 1; k < ${#have[@]}; k += 2 )); do [[ ! "${have[k]}" -ef "$1" ]] || return 0; done
  return 1
}

# _launch_copies_make: the copies that the set does not have yet, and what the launch says of
# it all. One that cannot be a copy stays shared, and leaves _copied_from.
_launch_copies_make() {
  local i rc from why k t0=$SECONDS added="" listed="" had
  local -a have=()
  copies_repos "$_launch_set"; have=(${COPIES_REPOS[@]+"${COPIES_REPOS[@]}"})
  for i in "${!_copied_from[@]}"; do _launch_copies_of_another "${_copied_from[i]}"; done
  copies_repos "$_launch_set"; have=(${COPIES_REPOS[@]+"${COPIES_REPOS[@]}"})
  for i in "${!_copied_from[@]}"; do
    from="${_copied_from[i]}" had="" rc=0
    for (( k = 1; k < ${#have[@]}; k += 2 )); do [[ ! "${have[k]}" -ef "$from" ]] || had=1; done
    if [[ -z "$had" ]]; then
      _launch_copies_settings "$from"
      trap 'printf "COPIES: stopped. Nothing was launched, and the next launch removes the half copy\n" >&2; exit 130' INT
      # What makes the copy is heard only once it has ended.
      k="${SANDBOX_COPIES_MINUTES:-60} minutes"; [[ "$k" != "1 minutes" ]] || k="1 minute"
      _say_after 5 "COPIES: still copying $(_term "$from")" \
        "it may take up to $k (SANDBOX_COPIES_MINUTES). Ctrl-C ends it: nothing is launched, and the next launch removes the half copy"
    fi
    copies_ensure "$_launch_set" "$from" "${_copied_at[i]}" "${_copied_id[i]}" || rc=$?
    _say_no_more
    trap 'exit 130' INT
    if (( rc == 3 )); then
      case "$COPIES_WHY" in
        not-git) why="it is not a git repository" ;;
        not-top) why="it is a folder in a git repository, not the whole of it" ;;
        *) why="it has no remote named origin, so nothing would bring the work back" ;;
      esac
      _launch_copies_wanted "$from" "$why"
      _launch_copies_shared "$from" "$why"
      unset '_copied_from[i]' '_copied_at[i]'
      continue
    fi
    if (( rc > 128 )); then
      printf 'ERROR: the copying of %s was stopped by a signal (status %s), so nothing is launched.\n' "$(_term "$from")" "$rc" >&2
      exit "$rc"
    fi
    # Anything else it has said itself.
    (( rc == 0 )) || exit 1
    _launch_copies_same "$i" "$had"
    _copied_to[i]="$COPIES_PATH"
    _copied_to_id[i]="$(_launcher_dev_ino "$COPIES_PATH/.")" || _copied_to_id[i]=""
    listed+="${listed:+, }${COPIES_PATH##*/}"
    [[ -n "$had" ]] || added+="${added:+, }${COPIES_PATH##*/}"
    _launch_copies_for_container "$i" "$had"
  done
  for from in ${_vol_from[@]+"${_vol_from[@]}"}; do _launch_copies_make_vol "$from"; done
  (( ${#_copied_to[@]} + ${#_vol_to[@]} > 0 )) || return 0
  t0=$(( SECONDS - t0 )); (( t0 > 0 )) || t0=1
  if [[ -n "$COPIES_NEW" ]]; then printf 'COPIES: set %s, new: %s (%s s)\n' "$_launch_set" "$(_term "$listed")" "$t0" >&2
  elif [[ -n "$added" ]]; then printf 'COPIES: set %s: %s; new in it: %s (%s s)\n' "$_launch_set" "$(_term "$listed")" "$(_term "$added")" "$t0" >&2
  else printf 'COPIES: set %s: %s\n' "$_launch_set" "$(_term "$listed")" >&2; fi
  [[ -z "$COPIES_NEW" ]] || _launch_copies_many
  # Who asks for a set by its number wants what is in it.
  copies_is_number "$_copies_want" || return 0
  for (( k = 0; k + 1 < ${#have[@]}; k += 2 )); do
    for from in "${COPIES_OF[@]}"; do ! _same_original "${have[k + 1]}" "$from" || continue 2; done
    if [[ "${have[k + 1]}" == @* && "${repo_mode[${have[k + 1]#@}]:-}" == rwcopy ]]; then
      printf 'COPIES: set %s has a copy of %s as well, and this launch does not mount it, since REPOS has %s as :rwcopy\n' "$_launch_set" "${have[k + 1]}" "${have[k + 1]}" >&2
      continue
    fi
    copies_not_named "$_launch_set" "${have[k]}" "${have[k + 1]}"
  done
}
# _launch_copies_make_vol <name>, in _launch_copies_make: the copy of a registered repository in a
# volume. It was a git repository when it was added, so where none can be copied now, it is being
# written to, or somebody has damaged it, and the container would get the repository itself: there
# is no answer after which it is shared.
_launch_copies_make_vol() {
  local name="$1" rc=0 k had="" minutes="${SANDBOX_COPIES_MINUTES:-60} minutes" what="copying"
  for (( k = 1; k < ${#have[@]}; k += 2 )); do [[ "${have[k]}" != "@$name" ]] || { had=1; what="at work on the copy of"; }; done
  [[ "$minutes" != "1 minutes" ]] || minutes="1 minute"
  trap 'printf "COPIES: stopped. Nothing was launched, and the next launch removes the half copy\n" >&2; exit 130' INT
  _say_after 5 "COPIES: still $what @$name" \
    "it may take up to $minutes (SANDBOX_COPIES_MINUTES). Ctrl-C ends it: nothing is launched, and the next launch removes the half copy"
  COPIES_VOLUME="" COPIES_NAME="" COPIES_ADDED=""
  copies_ensure_repo "$_launch_set" "$name" "$(repo_volume_name "$name")" "${_vol_at[$name]}" || rc=$?
  _say_no_more
  trap 'exit 130' INT
  if (( rc > 128 )); then
    printf 'ERROR: the copying of @%s was stopped by a signal (status %s), so nothing is launched.\n' "$name" "$rc" >&2
    exit "$rc"
  fi
  # Anything else it has said itself.
  (( rc == 0 )) || exit 1
  # With no name, or another one than docker gives to volumes, docker would mount something else.
  if [[ ! "$COPIES_VOLUME" =~ ^[a-zA-Z0-9][a-zA-Z0-9_.-]+$ || -z "$COPIES_NAME" ]]; then
    printf 'ERROR: no volume is known for the copy of @%s; refusing the launch.\n' "$name" >&2
    exit 1
  fi
  _vol_to[$name]="$COPIES_VOLUME" _vol_name[$name]="$COPIES_NAME"
  listed+="${listed:+, }$COPIES_NAME in a Docker volume"
  [[ -z "$COPIES_ADDED" ]] || added+="${added:+, }$COPIES_NAME"
  _launch_copies_vol_settings "$name" "$COPIES_ADDED"
}
# _launch_copies_vol_settings <name> <1 where the copy was made now>: what is mounted read-only over
# the copy's own settings and hooks, into _vol_ro: files that were made for it, beside the set's
# records, where no container can write. A line that led elsewhere would show this one any file of
# the host's, so each has to be of the form that those have; and all four have to be there, of the
# repository itself and of each submodule that has one of them, or the next container's git would run
# what the last one left in the one that is missing.
_launch_copies_vol_settings() {
  local name="$1" i from place dir="" need at base="$COPIES_PROJECT/.sets/$_launch_set/container/${_vol_name[$1]}"
  # By git directory: "/", and "/modules/<submodule>/" for each.
  local -A seen=() gits=([/]=1)
  copies_settings "$_launch_set" "${_vol_name[$name]}" || exit 1
  for (( i = 0; i + 1 < ${#COPIES_SETTINGS[@]}; i += 2 )); do
    from="${COPIES_SETTINGS[i]}" place="${COPIES_SETTINGS[i+1]}"
    if [[ "$from" != "$base/"* || "$from/" == */../* ]] || ! _launch_copies_is_place "$place" more || ! _cd_phys dir "${from%/*}"; then
      printf 'ERROR: the settings and hooks for the copy of @%s have an entry that none of its kind has: %s at %s;\n' "$name" "$(_term "$from")" "$(_term "$place")" >&2
      printf '       refusing the launch.\n' >&2
      _launch_copies_another
      exit 1
    fi
    at="/$place"; seen[$place]=1 gits["${at%/*}/"]=1
    _vol_ro+=("$dir/${from##*/}" "${_vol_at[$name]}/.git/$place")
    if [[ -n "$2" && "$place" == *config ]] && ! _git_reported "$dir"; then
      need="${place#modules/}" need="the submodule ${need%/config} of @$name"
      [[ "$place" != config ]] || need="@$name"
      _git_report_once "$dir" "$need" "was copied for this container" ""
    fi
  done
  for at in "${!gits[@]}"; do
    for need in config hooks commondir config.worktree; do
      need="${at#/}$need"
      [[ -z "${seen[$need]:-}" ]] || continue
      printf 'ERROR: the settings and hooks for the copy of @%s lack %s; refusing the launch.\n' "$name" "$need" >&2
      _launch_copies_another
      exit 1
    done
  done
}
# _launch_copies_vols_there: right before docker run, whether each volume of a copy still is: -v would
# make a missing one anew, empty, and the container would work in that.
_launch_copies_vols_there() {
  local name rc
  for name in ${_vol_from[@]+"${_vol_from[@]}"}; do
    rc=0; copies_volume "$_launch_set" "${_vol_name[$name]}" || rc=$?
    [[ "$rc" != 0 || "$COPIES_VOLUME" != "${_vol_to[$name]}" ]] || continue
    printf 'ERROR: the volume with the copy of @%s, %s, was there a moment ago, and docker does not\n' "$name" "${_vol_to[$name]}" >&2
    printf '       show it now; refusing the launch. Launch again.\n' >&2
    exit 1
  done
}
# _launch_copies_same <i> <whether it was there before>: refuses the launch where the copy at
# COPIES_PATH is one of another folder than that whose way was judged: a container that
# still runs can put a link in the place of a folder on the way for a moment. By device and
# inode, since one folder can have two paths (a bind mount).
_launch_copies_same() {
  local k what=""
  local -a made=()
  copies_repos "$_launch_set"; made=(${COPIES_REPOS[@]+"${COPIES_REPOS[@]}"})
  for (( k = 0; k + 1 < ${#made[@]}; k += 2 )); do
    [[ "${made[k]}" != "${COPIES_PATH##*/}" || "$(_launcher_dev_ino "${made[k+1]}")" != "${_copied_id[$1]}" ]] || return 0
  done
  if [[ -z "$2" ]] && copies_undo "$_launch_set" "${COPIES_PATH##*/}"; then what=" What was copied is removed."; fi
  printf 'ERROR: %s led somewhere else when its copy was taken than when the launch looked:\n' "$(_term "${_copied_from[$1]}")" >&2
  printf '       something is changing it; refusing the launch.%s\n' "$what" >&2
  exit 1
}
# _launch_copies_many: from the fourth set on, how many there are and what they take. On a disk
# where copies share blocks (APFS, btrfs, XFS) du counts those in each, so it is a bound.
_launch_copies_many() {
  local n kb size=""
  copies_sets; n="${#COPIES_SETS[@]}"
  (( n >= 4 )) || return 0
  copies_run 2 du -sk "$COPIES_PROJECT" || true
  if [[ "${COPIES_OUT[*]: -1}" =~ ^([0-9]+)[[:space:]] ]]; then
    kb="${BASH_REMATCH[1]}"
    if (( kb < 1024 * 1024 )); then size="$(( kb / 1024 + 1 )) MB"
    else size="$(( kb / 1024 / 1024 )).$(( kb / 1024 % 1024 * 10 / 1024 )) GB"; fi
  fi
  # Those in volumes no command here can measure in a moment.
  [[ -z "$size" || ${#_vol_to[@]} == 0 ]] || size+=", and what is in Docker volumes comes on top"
  printf 'COPIES: this project has %s sets now%s. ./copies.sh list shows them, and ./copies.sh gc offers to remove the free ones\n' \
    "$n" "${size:+, which take up to $size}" >&2
}

# _launch_copies_mount: puts the copies in the place of the originals, in what run_container
# has composed so far and in what it reads from here on.
_launch_copies_mount() {
  local i k at dir why mode rc mounted="" name _br_src _br_dst _br_opts
  local -a flags=()
  local -A bound=()
  for name in extra_mount_flags repo_mount_flags; do
    local -n _lcm_flags="$name"
    flags=(${_lcm_flags[@]+"${_lcm_flags[@]}"}); _lcm_flags=()
    for (( k = 0; k + 1 < ${#flags[@]}; k += 2 )); do
      _bind_read "${flags[k]}" "${flags[k+1]}"
      if [[ "$_br_src" != /* ]]; then
        # A volume, at /workspace/<name of the repository>.
        at="${_br_dst#/workspace/}"; [[ "$at" != "$specs_rw" ]] || _br_opts=""
        if [[ "$name" == repo_mount_flags && -n "${_vol_to[$at]:-}" ]]; then
          flags[k+1]="${_vol_to[$at]}:${_vol_at[$at]}${_br_opts:+:$_br_opts}" repo_copied[$_br_dst]=1
        fi
        _lcm_flags+=("${flags[k]}" "${flags[k+1]}")
        continue
      fi
      for i in "${!_copied_to[@]}"; do
        [[ "$_br_src" -ef "${_copied_from[i]}" ]] || continue
        at="$_br_dst"
        [[ "$at" != "$workdir" ]] || at="${_copied_at[i]}"
        [[ -z "$specs_rw" || "$_br_dst" != "/workspace/$specs_rw" ]] || _br_opts=rw
        _bind_add "$name" "${_copied_to[i]}" "$at" "$_br_opts" "${_bind_what[$_br_dst]:-}"
        bound[$at]=1; [[ "$name" == extra_mount_flags ]] || repo_copied[$_br_dst]=1
        continue 2
      done
      _lcm_flags+=("${flags[k]}" "${flags[k+1]}")
    done
    unset -n _lcm_flags
  done
  for i in "${!_copied_to[@]}"; do
    at="${_copied_at[i]}" mode=rw rc=0
    # The specs, which nothing else names. Read-only where nothing in them can be
    # protected, as a folder of yours would be.
    if [[ -z "${bound[$at]:-}" ]]; then
      why="$(_pointer_ro_why "${_copied_to[i]}")"
      if [[ -n "$why" ]]; then mode=ro; _pointer_ro_warn SPECS_PATH "${_copied_to[i]}" "$at" "$why"; fi
      _bind_add extra_mount_flags "${_copied_to[i]}" "$at" "$mode" SPECS_PATH
    fi
    repos_used["${at#/workspace/}"]="${repos_used["${at#/workspace/}"]:-a copy}"
    _host_way_add "the copy" "${_copied_to[i]}" "${_copied_to[i]}"
    dir="${_copied_to[i]}/.ai-containers"
    # In that very folder (_hold), by its numbers: its path can be in other letters than on the disk,
    # as somebody typed SANDBOX_COPIES_DIR, and by the path _hold would refuse that.
    if [[ ! -e "$dir" && ! -L "$dir" ]] \
       && ! ( [[ -n "${_copied_to_id[i]}" ]] && _hold "${_copied_to[i]}" "${_copied_to_id[i]}" && mkdir -- ./.ai-containers ) 2>/dev/null; then
      printf 'ERROR: %s cannot be made, so the agent could make it, with files in it that you\n' "$(_term "$dir")" >&2
      printf '       would launch; refusing the launch. Take another set: %s\n' "$(copies_again new)" >&2
      exit 1
    fi
    if [[ -d "$dir" && ! -L "$dir" ]] && _cd_phys at "$dir"; then dir="$at"; _copied_launchers+=("$dir"); fi
    # In a copy that is read-only whole nobody writes, and so nobody needs one. By the name as the
    # disk has it: where a team calls the folder .AI-Containers, copies-lib.sh would look past it.
    if [[ "$mode" == rw && "${dir##*/}" == .ai-containers ]]; then
      copies_launcher "$_launch_set" "${_copied_to[i]##*/}" || rc=$?
      (( rc != 2 )) || exit 1
      (( rc != 0 )) || _copied_twins["$dir"]="$COPIES_LAUNCHER"
    fi
    mounted+="${mounted:+$'\n'}${_copied_at[i]}"
  done
  for name in ${_vol_from[@]+"${_vol_from[@]}"}; do
    at="${_vol_at[$name]}"
    repos_used["${at#/workspace/}"]="${repos_used["${at#/workspace/}"]:-a copy}"
    mounted+="${mounted:+$'\n'}$at"
    repo_lines+=("" "REPO: $at  (copy of volume $(repo_volume_name "$name"), in set $_launch_set: volume ${_vol_to[$name]})")
  done
  _copies_env=(-e "AI_CONTAINER_COPIES=$mounted")
  for i in "${!_copied_to[@]}"; do
    [[ -n "$primary_src" && "${_copied_from[i]}" -ef "$primary_src" ]] || continue
    primary_path="${_copied_to[i]}"
    _launch_copies_workdir "${_copied_at[i]}"
    return 0
  done
  if [[ -n "$primary_repo" && -n "${_vol_to[$primary_repo]:-}" ]]; then _launch_copies_workdir "${_vol_at[$primary_repo]}"; fi
}
# _launch_copies_workdir <place>: the working directory is a copy, at this place, which has the set's
# number in its name. Where it is a registered repository, every pointer to that leads there.
_launch_copies_workdir() {
  local was="$primary_repo" now="${1#/workspace/}"
  workdir="$1"
  [[ -n "$was" ]] || return 0
  primary_repo=""
  [[ "$specs_kind" != volume || "$specs_src" != "$was" ]] || specs_src="$now"
  [[ "$docs_kind" != volume || "$docs_src" != "$was" ]] || docs_src="$now"
  [[ "$arch_kind" != volume || "$arch_src" != "$was" ]] || arch_src="$now"
  if [[ -n "${repo_source_real[$was]:-}" ]]; then repo_source_real[$now]="${repo_source_real[$was]}"; unset 'repo_source_real[$was]'; fi
  if [[ -n "${repo_source_url[$was]:-}" ]]; then repo_source_url[$now]="${repo_source_url[$was]}"; unset 'repo_source_url[$was]'; fi
}
# _repo_say <name> <what>: how a repository of REPOS is mounted. With copies on it can get a copy
# yet, so this is kept for _repo_said, which leaves out those that did.
_repo_say() {
  local line="REPO: /workspace/$1  ($2)"
  if [[ "$_copies_mode" == off && -z "$_copies_want" ]]; then printf '%s\n' "$line" >&2; else repo_lines+=("$1" "$line"); fi
}
_repo_said() {
  local i
  for (( i = 0; i + 1 < ${#repo_lines[@]}; i += 2 )); do
    [[ -n "${repo_copied["/workspace/${repo_lines[i]}"]:-}" ]] || printf '%s\n' "${repo_lines[i+1]}" >&2
  done
}

# _copy_instead <variable>: the folder in it, or where this launch copied that, the copy.
_copy_instead() {
  local -n _ci_dir=$1
  local i
  for i in "${!_copied_to[@]}"; do
    if [[ "${_copied_from[i]}" -ef "$_ci_dir" ]]; then _ci_dir="${_copied_to[i]}"; return 0; fi
  done
}

# _launch_copies_over, after _binds_sure: has the library put on record which folders of the copies this
# container has something mounted over: Docker Desktop on a Mac gives those a new change time, by
# which a set would count as changed (copies-lib.sh: `_copies_mounted_over()`).
_launch_copies_over() {
  local i
  [[ "$OSTYPE" == darwin* && -n "$_launch_set" ]] || return 0
  # (What is mounted elsewhere is no folder in the copy, and stays out.)
  for i in "${!_copied_to[@]}"; do
    copies_record_over "$_launch_set" "${_copied_to[i]##*/}" "${_bound_at[@]#"${_copied_at[i]}/"}"
  done
}

# _launch_copies_remember: looks what is unfinished in the set, now that its container is
# gone and while its files are still in the cache (copies-lib.sh). A Ctrl-C ends the look
# alone, and the container's status stays the launch's either way. Every call of docker in
# there has a limit of the library's, and none is made outside of it.
_launch_copies_remember() {
  [[ -n "$_launch_set" ]] || return 0
  _say_after 3 "COPIES: looking for unfinished work in set $_launch_set, for the next launch; Ctrl-C skips that"
  trap : INT
  (
    trap - INT
    copies_after_session "$_launch_set"
  ) || true
  trap - INT
  _say_no_more
}
# _say_after <seconds> <line> [<more>]: prints the line once that time has passed, if
# _say_no_more has not come by then. With <more>, again after half a minute, one minute, two,
# four and so on, with how long it has been and that. The wait is for the end of a pipe that
# this launch holds open; what it has started has the pipe as well and may outlive it, so each
# second it looks whether the launch is there.
_say_fd=""
_say_after() {
  exec {_say_fd}> >(
    t0=$SECONDS next="$1" spent=0 told=""
    while rc=0; IFS= read -r -t 1 _ || rc=$?; (( rc > 128 )) && kill -0 "$$" 2>/dev/null; do
      spent=$(( SECONDS - t0 ))
      (( spent >= next )) || continue
      if [[ -n "$told" ]]; then
        if (( spent < 60 )); then told="$spent seconds"; elif (( spent < 120 )); then told="1 minute"; else told="$(( spent / 60 )) minutes"; fi
        told=", for $told now; $3"
      fi
      printf '%s\n' "$2$told" >&2 || break
      told="${3:-}"
      [[ -n "$told" ]] || break
      while (( next <= spent )); do next=$(( next < 30 ? 30 : next * 2 )); done
    done
  )
}
_say_no_more() {
  [[ -z "$_say_fd" ]] || exec {_say_fd}>&-
  _say_fd=""
}

# ── Entry point ──────────────────────────────────────────────────────────────────

# Mode + primary workdir fall back to SANDBOX_MODE / SANDBOX_WORKDIR (loaded from
# sandbox.env / sandbox.local.env by sandbox-common.sh) when the positional args are
# omitted — so a bare `./sandbox.sh` launches from config. A positional arg always wins;
# with no arg and no env value, mode → usage (help) and workdir → the /workspace umbrella.
_launch_args "$@"
set -- ${_launch_rest[@]+"${_launch_rest[@]}"}
command="${1:-${SANDBOX_MODE:-usage}}"

case "$command" in
  restricted|discovery|open)
    host_checkout_preflight "$_here" || exit 1
    # In a shell of its own: it only says something, and no fault in it is to end a launch.
    # What an argument decides is not sandbox.env's this time.
    ( settings_changed_say "$_here" ${1:+SANDBOX_MODE} ${_copies_want:+SANDBOX_COPIES} ${_copies_none:+SANDBOX_COPIES} ) || true
    _copies_setting
    _copies_runme_note
    if [[ "$_copies_mode" != off || -n "$_copies_want" ]]; then
      _launch_copies_lib
    fi
    # Set to nothing, it is left out on purpose; not set at all, the line that named the
    # project may be lost, and the container would be there as if nothing were wrong.
    if [[ -z "${2:-}" && -z "${SANDBOX_WORKDIR+set}" ]]; then
      printf 'WARNING: no project folder is set, so this container works in /workspace itself.\n' >&2
      printf '         To set one: SANDBOX_WORKDIR=/path/to/project in sandbox.local.env. If you want none,\n' >&2
      printf '         write SANDBOX_WORKDIR= there, with nothing behind it, and this is not said again.\n' >&2
    fi
    run_container "$command" "${2:-${SANDBOX_WORKDIR:-}}"
    ;;
  build)
    printf 'ERROR: "sandbox.sh build" has been removed. Use ./build.sh instead.\n' >&2
    exit 1
    ;;
  -h|--help|help|usage)
    usage
    ;;
  -V|--version|version)
    # Pure output: no build, no container. The generated runme.sh short-circuits
    # to here BEFORE its own ./build.sh for the same reason.
    version_report "$script_dir"
    ;;
  *)
    usage >&2
    exit 1
    ;;
esac
