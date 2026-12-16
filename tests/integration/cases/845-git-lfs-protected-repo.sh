#!/usr/bin/env bash
# summary:  git-lfs=ON: in a repository the launcher protects, git in the container writes an LFS file, not its pointer, and stores a pointer on commit
# tags:     packages
# requires: docker launcher netadmin
# image:    services
# timeout:  600
#
# WHAT IS PROVEN, against the real image the `services` variant builds with
# git-lfs=ON, in RESTRICTED mode, as the agent, in a repository made on the host
# and launched as the working directory, so its .git/config and .git/hooks are
# bound read-only. The repository is in the state an agent reported on
# 2026-12-15: the object in .git/lfs, its pointer in the working tree.
#   1. `git lfs checkout` writes the file from the local store;
#   2. a plain `git checkout` writes the file too, not the pointer (the filter is
#      in /etc/gitconfig; without it a checkout writes pointers, the reported bug);
#   3. with the file's content put in the working tree by hand, `git status` is
#      clean: the clean filter turns the file back into its pointer;
#   4. a commit stores a pointer, and the object lands in the host's .git/lfs;
#   5. a pointer whose object is not in .git/lfs, with its LFS server blocked by
#      the firewall, fails the checkout rather than leaving the pointer in place
#      (filter.lfs.required), and within the image's git-lfs limits
#      (lfs.dialtimeout, lfs.transfer.maxretries in /etc/gitconfig): with
#      git-lfs's own, the checkout was still waiting after 12 minutes
#      (measured 2026-12-16). Bounded here at 300 s, so a lost limit fails the
#      case rather than hanging it.
#
# The repository is made with plain git (hash-object, update-index), with no
# global or system configuration, and the pointers are written to the working
# tree only after the commit, so the host's own git-lfs, if it has one, plays
# no part: a working-tree file the commit re-reads goes through the host's
# clean filter, and git-lfs 3.7 then installs its hooks in the repository.
# Its origin is a TEST-NET-1 address (RFC 5737), on no allowlist. Nothing is
# downloaded.
#
# The hermetic half is tests/test-git-lfs.sh (key, build arg, layer shape).
#
# Mutations 845-846 demonstrate this case failing.
set -uo pipefail
. "$(dirname "${BASH_SOURCE[0]}")/../lib.sh"

sha256() {  # stdin → its SHA-256, hex
  if command -v sha256sum >/dev/null 2>&1; then sha256sum; else shasum -a 256; fi | cut -d' ' -f1
}
pointer() {  # $1=oid $2=size → an LFS pointer, as git-lfs writes one
  printf 'version https://git-lfs.github.com/spec/v1\noid sha256:%s\nsize %s\n' "$1" "$2"
}

proj="$(it_scratch)/proj"
launcher_engine_in "$proj" || it_finish
hostgit() {  # plain git, reading none of the developer's configuration
  GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 \
    git -C "$proj" -c user.email=host@example.invalid -c user.name=host -c commit.gpgsign=false "$@"
}
add_pointer() {  # $1=name $2=pointer text (its last newline cut by $(...)) → staged as a blob, as is
  local blob
  blob="$(printf '%s\n' "$2" | hostgit hash-object -w --stdin)" || return 1
  hostgit update-index --add --cacheinfo "100644,$blob,$1"
}

content="$proj/.x.content"
printf 'git-lfs case 845, %s-%s\n' "$$" "$RANDOM" > "$content"
oid="$(sha256 < "$content")"; size="$(wc -c < "$content" | tr -d ' ')"
gone_oid="$(printf 'no such object %s' "$RANDOM" | sha256)"
blocked_origin=https://192.0.2.1/lfs-845.git
if ! { hostgit init -q -b main \
       && printf '*.bin filter=lfs diff=lfs merge=lfs -text\n' > "$proj/.gitattributes" \
       && hostgit add .gitattributes \
       && add_pointer x.bin "$(pointer "$oid" "$size")" \
       && add_pointer gone.bin "$(pointer "$gone_oid" 42)" \
       && hostgit commit -qm 'two LFS pointers' \
       && hostgit remote add origin "$blocked_origin" \
       && pointer "$oid" "$size" > "$proj/x.bin" \
       && pointer "$gone_oid" 42 > "$proj/gone.bin" \
       && mkdir -p "$proj/.git/lfs/objects/${oid:0:2}/${oid:2:2}" \
       && mv "$content" "$proj/.git/lfs/objects/${oid:0:2}/${oid:2:2}/$oid"; }; then
  fail "could not create the LFS repository on the host"; it_finish
fi
for h in pre-push post-checkout post-commit post-merge; do
  [[ ! -e "$proj/.git/hooks/$h" ]] || { fail "setup: the host's git-lfs installed .git/hooks/$h"; it_finish; }
done

launcher_up restricted "$proj" || it_finish
ash() { agent_exec "$IT_CID" "cd /workspace/proj && $1"; }   # a shell command line, in the repository
asum() { agent_exec "$IT_CID" "sha256sum /workspace/proj/$1 2>/dev/null | cut -d' ' -f1"; }

# ── 1. git lfs checkout writes the file ───────────────────────────────────────
out="$(ash 'git lfs checkout x.bin' 2>&1)"
[[ "$(asum x.bin)" == "$oid" ]] && pass "git lfs checkout turns the pointer in the working tree into the file" \
  || fail "git lfs checkout: x.bin is not the file (sha256 $(asum x.bin), want $oid): $out"

# ── 2. a plain checkout writes the file, not the pointer ──────────────────────
out="$(ash 'rm -f x.bin && git checkout -- x.bin' 2>&1)"
[[ "$(asum x.bin)" == "$oid" ]] && pass "a plain git checkout writes the file, not its pointer" \
  || fail "git checkout: x.bin is not the file (sha256 $(asum x.bin), want $oid; head: $(agent_exec "$IT_CID" 'head -c 60 /workspace/proj/x.bin' 2>&1)): $out"

# ── 3. status runs the clean filter ───────────────────────────────────────────
# Copied in by hand, the file's stat changes, so status must hash it through the
# clean filter, which gives back the pointer the index holds. Without the filter
# git hashes the content itself, and the file shows as modified.
st="$(ash "cp .git/lfs/objects/${oid:0:2}/${oid:2:2}/$oid x.bin && git status --porcelain --untracked-files=no" 2>&1)"
[[ -z "$st" ]] && pass "git status is clean with the file's content in the working tree (the clean filter ran)" \
  || fail "git status: $st"

# ── 4. a commit stores a pointer and the object ───────────────────────────────
out="$(ash "printf 'y %s\n' $RANDOM > y.bin && git add y.bin \
  && git -c user.email=agent@example.invalid -c user.name=agent commit -qm y && git cat-file -p HEAD:y.bin" 2>&1)"
y_oid="$(sed -n 's/^oid sha256:\([0-9a-f]\{64\}\)$/\1/p' <<<"$out")"
y_obj="$proj/.git/lfs/objects/${y_oid:0:2}/${y_oid:2:2}/$y_oid"
if [[ "$(head -1 <<<"$out")" == 'version https://git-lfs.github.com/spec/v1' && -n "$y_oid" \
      && -f "$y_obj" && "$(sha256 < "$y_obj")" == "$y_oid" ]]; then
  pass "a commit stores a pointer, and the object is in the host's .git/lfs"
else
  fail "a commit stores a pointer and the object (HEAD:y.bin: $(head -3 <<<"$out" | tr '\n' '|'); object: ${y_oid:+$y_obj})"
fi

# ── 5. a missing object, its server blocked, fails the checkout ──────────────
start=$SECONDS
out="$(ash 'rm -f gone.bin && timeout 300 git checkout -- gone.bin' 2>&1)"; rc=$?
took=$((SECONDS - start))
head="$(agent_exec "$IT_CID" 'head -c 40 /workspace/proj/gone.bin 2>/dev/null' 2>&1)"
if [[ "$rc" -ne 0 && "$rc" -ne 124 && "$out" == *'smudge filter lfs failed'* && "$head" != version\ https://git-lfs* ]]; then
  pass "a missing object whose server the firewall blocks fails the checkout in ${took}s (smudge filter lfs failed), leaving no pointer behind"
else
  fail "a missing object, server blocked: checkout rc=$rc after ${took}s, gone.bin starts '$head': $out"
fi

it_finish
