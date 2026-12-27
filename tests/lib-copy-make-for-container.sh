#!/usr/bin/env bash
# lib-copy-make-for-container.sh — copy_make_for_container <engine folder>: sees to it that
# the copy-make.sh in there knows --original-id and --for-container.
#
# SOURCED by the tests of what comes after it: copies-lib.sh, which hands both on, and
# sandbox.sh, which mounts what they make. A copy-make.sh that knows them stays as it is, and
# then this file does nothing. In the place of one that does not comes a stand-in: it has the
# script that is there make the copy, and then parts what that one leaves in one place:
#   - <copy>/.git/config and <copy>/.git/modules/<name>/config with harmless settings alone,
#     and empty hooks/ beside them, for the host;
#   - the whole of them in the folder of --for-container, for the container, with the list
#     `mounts` that names each.

copy_make_for_container() {
  local engine="${1:?}"
  # An engine from before there were copies has none.
  [[ -f "$engine/copy-make.sh" ]] && ! grep -qF -e '--for-container' "$engine/copy-make.sh" || return 0
  mv "$engine/copy-make.sh" "$engine/copy-make-as-it-is.sh" || return 1
  cat > "$engine/copy-make.sh" <<'STAND_IN' || return 1
#!/usr/bin/env bash
set -uo pipefail
die() { printf 'ERROR: %s\n' "$1" >&2; exit 1; }
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
args=() flags=() id="" into=""
for arg in "$@"; do
  case "$arg" in
    --original-id=*) id="${arg#*=}"; [[ "$id" =~ ^[0-9]+\ [0-9]+$ ]] || die "--original-id takes two numbers, and was given: $id" ;;
    --for-container=*) into="${arg#*=}"; [[ -n "$into" ]] || die "--for-container names no folder" ;;
    -*) flags+=("$arg") ;;
    *) args+=("$arg") ;;
  esac
done
(( ${#args[@]} == 2 )) || die "an original and a place for its copy, please"
copy="${args[1]}"
if [[ -n "$id" && -d "${args[0]}" ]]; then
  [[ "$(stat -L -c '%d %i' -- "${args[0]}" 2>/dev/null || stat -L -f '%d %i' -- "${args[0]}")" == "$id" ]] \
    || { printf 'ERROR: %s is another folder than the one that was to be copied\n' "${args[0]}" >&2; exit 4; }
fi
# Both folders can be there already, empty and for the user alone, and are empty again after a
# failure. The script that is there makes the first by itself.
ready=()
for dir in "$copy" ${into:+"$into"}; do
  [[ -e "$dir" || -L "$dir" ]] || continue
  [[ -d "$dir" && ! -L "$dir" && "$(stat -c %a -- "$dir" 2>/dev/null || stat -f %Lp -- "$dir")" == 700 ]] && rmdir -- "$dir" 2>/dev/null \
    || die "$dir is there, and is no empty folder with mode 700"
  ready+=("$dir")
done
bash "$here/copy-make-as-it-is.sh" "${args[@]}" ${flags[@]+"${flags[@]}"} || { rc=$?; for dir in ${ready[@]+"${ready[@]}"}; do mkdir -m 700 "$dir"; done; exit "$rc"; }
[[ -n "$into" ]] || exit 0
mkdir -m 700 "$into" || die "$into cannot be made"

# short <settings>: prints those of them that run nothing and lead nowhere.
short() {
  local entry key
  while IFS= read -r -d '' entry; do
    key="${entry%%$'\n'*}"
    case "$key" in
      core.repositoryformatversion|core.filemode|core.bare|core.symlinks|core.ignorecase|core.precomposeunicode) ;;
      core.autocrlf|core.eol|core.worktree|extensions.objectformat|extensions.partialclone) ;;
      remote.*.url|remote.*.pushurl|remote.*.fetch|branch.*.remote|branch.*.merge) ;;
      submodule.*.url|submodule.*.active|lfs.repositoryformatversion) ;;
      *) continue ;;
    esac
    GIT_DIR=/dev/null git config --file "$TMP_SHORT" --add "$key" "${entry#*$'\n'}" || return 1
  done < <(GIT_DIR=/dev/null git config --file "$1" --no-includes -z --list)
}
part() {  # <where in .git, with a / behind it, or nothing>
  local from="$copy/.git/$1" to="$into/$1"
  mkdir -p "$to" && mv "$from/config" "$to/config" && mv "$from/hooks" "$to/hooks" && mkdir "$from/hooks" || return 1
  find "$to/hooks" -type l -exec rm -f -- {} +
  TMP_SHORT="$from/config.short"
  : > "$TMP_SHORT" && short "$to/config" && mv "$TMP_SHORT" "$from/config" || return 1
  printf '%s\n' "${1}config" "${1}hooks" >> "$into/mounts"
}
part "" || die "the settings cannot be parted"
while IFS= read -r -d '' dir; do
  dir="${dir%/HEAD}"
  part "${dir#"$copy/.git/"}/" || die "the settings of a submodule cannot be parted"
done < <(find "$copy/.git/modules" -name HEAD -type f ! -path '*/logs/*' ! -path '*/refs/*' -print0 2>/dev/null)
STAND_IN
  chmod +x "$engine/copy-make.sh"
}
