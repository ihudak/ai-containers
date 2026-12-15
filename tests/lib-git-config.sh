#!/usr/bin/env bash
# lib-git-config.sh — git_config_isolate <file>: every git the calling test runs
# reads only the configuration it makes (bugs review TST-69).
#
# A test that commits, tags or merges in a repository of its own did so with
# your whole git configuration read: the system file, ~/.gitconfig, the XDG
# one, an exported GIT_CONFIG_GLOBAL. A `commit.gpgsign = true` of yours then
# had every commit ask gpg to sign it, which fails, prompts or waits for a key
# to be touched; a `tag.gpgSign` made a lightweight tag an annotated one, which
# opens your editor. So such a test calls this first, once its temporary
# directory exists and before its first git:
#
#   # shellcheck source=lib-git-config.sh
#   source "$(dirname "${BASH_SOURCE[0]}")/lib-git-config.sh"
#   git_config_isolate "$TMP/gitconfig" || { printf 'SCAFFOLD-FAILED: ...\n'; exit 1; }
#
# The file becomes the test's whole global configuration, and no system file is
# read. It carries one thing over: every safe.directory git honours (the system,
# global and command scopes). The floor job runs as root on a checkout another
# user owns, which git reads only through the safe.directory its global config
# holds, and these tests run git on the real checkout as well as their own. A
# file, not GIT_CONFIG_COUNT: git drops the command scope for the upload-pack of
# a clone, so a clone of the checkout would still be refused (measured with git
# 2.34, the floor's). It also unsets what points git at another repository and
# what changes the repository `git init` makes. CI's floor job signs every
# commit and tag through a gpg and an editor that record their calls, so a test
# that does not isolate shows.
#
# Returns 1, saying why on stderr, when the file cannot be written, the capture
# fails, or git reads anything besides the file (a git before 2.32 ignores
# GIT_CONFIG_GLOBAL without a word).

git_config_isolate() {   # <an absolute path the test owns; it is overwritten>
  local cfg="${1:-}" rc i why
  local -a rec=()
  [[ "$cfg" == /* ]] || { printf 'git_config_isolate: not an absolute path: %s\n' "$cfg" >&2; return 1; }
  # What points git at a repository, and the one file only `git config` reads:
  # with GIT_DIR exported (a suite run from a hook) a fixture's git would act
  # on that repository, and the capture below would read its config. The list
  # is the one `git rev-parse --local-env-vars` prints, less the two that carry
  # the command scope, which the capture still has to read.
  unset GIT_CONFIG GIT_DIR GIT_WORK_TREE GIT_IMPLICIT_WORK_TREE GIT_INDEX_FILE \
    GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES GIT_COMMON_DIR \
    GIT_GRAFT_FILE GIT_SHALLOW_FILE GIT_NO_REPLACE_OBJECTS GIT_REPLACE_REF_BASE \
    GIT_PREFIX
  # And what changes the repository `git init` makes, as init.templateDir,
  # init.defaultObjectFormat and init.defaultRefFormat would: a template's
  # hooks ran at the fixture's first commit, and a reftable fixture is one
  # version.sh refuses.
  unset GIT_TEMPLATE_DIR GIT_DEFAULT_HASH GIT_DEFAULT_REF_FORMAT
  : > "$cfg" || { printf 'git_config_isolate: cannot write %s\n' "$cfg" >&2; return 1; }
  # Read from /, so no repository's own config is read; a value with a
  # newline stays whole (-z). git's exit status comes last, as a record of its
  # own: 1 is "none set", anything else a failure.
  mapfile -d '' -t rec < <(cd / && git config -z --show-scope --get-all safe.directory; printf 'rc=%s\0' "$?")
  rc=""; (( ${#rec[@]} > 0 )) && rc="${rec[${#rec[@]}-1]#rc=}"
  if [[ "$rc" != 0 && "$rc" != 1 ]]; then
    printf 'git_config_isolate: reading safe.directory failed (git exited %s)\n' "${rc:-?}" >&2
    return 1
  fi
  for (( i = 0; i + 2 < ${#rec[@]}; i += 2 )); do
    case "${rec[i]}" in
      system|global|command) git config --file "$cfg" --add safe.directory "${rec[i+1]}" || return 1 ;;
    esac
  done
  # git reads ~/.config/git/ignore and ~/.config/git/attributes with no
  # configuration naming them; naming /dev/null stops that.
  git config --file "$cfg" core.excludesFile /dev/null || return 1
  git config --file "$cfg" core.attributesFile /dev/null || return 1
  unset GIT_CONFIG_PARAMETERS GIT_CONFIG_COUNT
  export GIT_CONFIG_GLOBAL="$cfg" GIT_CONFIG_NOSYSTEM=1 GIT_ATTR_NOSYSTEM=1
  mapfile -d '' -t rec < <(cd / && git config -z --show-origin --list)
  for (( i = 0; i < ${#rec[@]}; i += 2 )); do
    if [[ "${rec[i]}" != "file:$cfg" ]]; then
      why=""; [[ "${rec[i]}" == file:* ]] && why=" (a git before 2.32 ignores GIT_CONFIG_GLOBAL)"
      printf 'git_config_isolate: git still reads %s%s\n' "${rec[i]}" "$why" >&2
      return 1
    fi
  done
  (( ${#rec[@]} > 0 )) || { printf 'git_config_isolate: git reads nothing of %s\n' "$cfg" >&2; return 1; }
}
