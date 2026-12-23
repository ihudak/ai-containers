#!/usr/bin/env bash
# Tests for generate_allowlists (and allowlist_fragments, which chooses the
# fragments, with its helpers) in build.sh — the assembly of
# allowlist-domains.txt, allowlist-proxy-domains.txt and allowlist-cidrs.txt from
# the *.d/ fragment directories. This is the firewall's INPUT: a dropped fragment
# silently breaks agents at runtime, a stray one silently widens the sandbox, so
# this suite asserts the generated OUTPUT content, not just that build.sh runs.
#
# Hermetic: generates into a throwaway rsync copy of the repo (never the real
# allowlist-*.txt files), with a synthetic sandbox.conf supplied via the
# SANDBOX_CONF override hook (see sandbox-common.sh: config_file="${SANDBOX_CONF:-...}")
# and synthetic fragment directories (script_dir resolves to the temp copy once
# build.sh/sandbox-common.sh are sourced FROM there, so generate_allowlists reads
# and writes entirely inside the temp copy).
#
# tests/test-tools-d.sh already covers active_tool_fragments (listing, dedup,
# descriptor parsing) directly — this file only asserts that a tool's
# allowlist_fragment ends up (or doesn't) in the generated domains/proxy-domains
# output, which test-tools-d.sh does not check.
set -uo pipefail

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=portability.sh
source "$REPO_DIR/tests/portability.sh"
fails=0
pass() { printf 'PASS: %s\n' "$1"; }
fail() { printf 'FAIL: %s\n' "$1"; fails=$((fails+1)); }

TMP="$(mktemp -d)" || { printf 'SCAFFOLD-FAILED: mktemp -d\n'; exit 1; }; trap 'rm -rf "$TMP"' EXIT

# Isolated HOME: sandbox-common.sh reads ~/.ai-containers for the repo registry;
# not used by generate_allowlists itself but keep this hermetic against any
# future coupling, matching the rest of the suite's convention.
export HOME="$TMP/home"; mkdir -p "$HOME"

# ── Throwaway repo copy ──────────────────────────────────────────────────────────
# A real rsync copy (not just the two scripts) so relative sourcing
# (source "${_here}/sandbox-common.sh", source "${script_dir}/tools-lib.sh")
# resolves inside the copy. Exclude tests/ and heavy/irrelevant dirs; the real
# allowlist-*.txt / *.d/ fragment trees are excluded too — this suite writes its
# OWN synthetic fragment dirs into the copy so no real fragment leaks into what
# is being asserted on.
REPO="$TMP/repo"; mkdir -p "$REPO"
rsync -a --exclude='.git' --exclude='tests' --exclude='docs' \
      --exclude='allowlist-domains.d' --exclude='allowlist-proxy-domains.d' --exclude='allowlist-cidrs.d' \
      --exclude='allowlist-domains.txt' --exclude='allowlist-proxy-domains.txt' --exclude='allowlist-cidrs.txt' \
      --exclude='tools.d' \
      "$REPO_DIR"/ "$REPO"/

mkdir -p "$REPO/allowlist-domains.d" "$REPO/allowlist-proxy-domains.d" "$REPO/allowlist-cidrs.d" "$REPO/tools.d"

# Fingerprint the REAL repo's allowlist-*.txt (gitignored build output) before
# running anything, so we can prove at the end they were never regenerated.
real_txt_fingerprint() {
  for f in allowlist-domains.txt allowlist-proxy-domains.txt allowlist-cidrs.txt; do
    if [[ -f "$REPO_DIR/$f" ]]; then
      p_stat_meta "$REPO_DIR/$f"
    else
      printf '%s ABSENT\n' "$f"
    fi
  done
}
REAL_TXT_BEFORE="$(real_txt_fingerprint)"

# ── Synthetic sandbox.conf (via the SANDBOX_CONF override hook) ────────────────
CONF="$TMP/sandbox.conf"
cat > "$CONF" <<'EOF'
# schema-version: 3
copilot=OFF
github-cli=ON
codex=OFF
kiro=OFF
claude-code=OFF
gemini=OFF
graphify=OFF
yarn=OFF
kubectl=OFF
aws-cli=OFF
azure-cli=OFF
goreleaser=OFF
vale=OFF
angular-cli=OFF
php=OFF
android-sdk=OFF
expo=OFF
figma=OFF
google-fonts=OFF
bitbucket=OFF
gitlab=OFF
openjdk=21.0.5
graalvm-ce=
graalvm-oracle=
kotlin=
scala=
maven=
gradle=
ruby=
rails=
rust=
go=
EOF

# ── Synthetic fragment directories ──────────────────────────────────────────────
# base.txt — always included.
printf '# base domains\nbase-domain.example\n' > "$REPO/allowlist-domains.d/base.txt"
printf '# base cidrs\n10.0.0.0/8\n' > "$REPO/allowlist-cidrs.d/base.txt"

# An ENABLED boolean component (github-cli=ON above) — its fragment must be included.
printf 'enabled-component.example\n' > "$REPO/allowlist-domains.d/github-cli.txt"
# A DISABLED boolean component (copilot=OFF above) — its fragment must NOT be included.
printf 'disabled-component.example\n' > "$REPO/allowlist-domains.d/github-copilot.txt"

# A version-keyed component WITH a version set (openjdk=21.0.5) — sdkman.txt/openjdk.txt
# fragments are gated by any_has_versions on the JVM key group.
printf 'sdkman.example\n' > "$REPO/allowlist-domains.d/sdkman.txt"
printf 'openjdk-fragment.example\n' > "$REPO/allowlist-domains.d/openjdk.txt"
# A version-keyed component with NO versions anywhere (ruby empty) —
# rvm.txt must NOT be included.
printf 'rvm-fragment.example\n' > "$REPO/allowlist-domains.d/rvm.txt"

# custom.txt — included when present.
printf 'custom-domain.example\n' > "$REPO/allowlist-domains.d/custom.txt"
# …and never replaced by its template: custom.txt.example is copied only where
# there is no custom.txt yet (the second generation below checks that half).
printf 'template-domain.example\n' > "$REPO/allowlist-domains.d/custom.txt.example"

# angular-cli.txt — gated on is_active angular-cli, which the fixture's
# angular-cli=OFF is not (the second generation below pins it).
printf 'angular-fragment.example\n' > "$REPO/allowlist-domains.d/angular-cli.txt"
# php.txt — gated on is_active php: excluded for the fixture's php=OFF, included
# for the pin (second generation) and for ON (third).
printf 'php-fragment.example\n' > "$REPO/allowlist-domains.d/php.txt"
# android-sdk.txt / expo.txt — gated on is_enabled: excluded for the fixture's
# OFF, included in the second generation, and android-sdk.txt on an aarch64
# host too (the fragment is network policy, not the SDK).
printf 'android-sdk-fragment.example\n' > "$REPO/allowlist-domains.d/android-sdk.txt"
printf 'expo-fragment.example\n' > "$REPO/allowlist-domains.d/expo.txt"
# figma.txt — gated on is_enabled like expo.txt.
printf 'figma-fragment.example\n' > "$REPO/allowlist-domains.d/figma.txt"
# google-fonts.txt — gated on is_enabled like figma.txt.
printf 'google-fonts-fragment.example\n' > "$REPO/allowlist-domains.d/google-fonts.txt"
# bitbucket.txt and gitlab.txt — gated on is_enabled like figma.txt (issue #475).
printf 'bitbucket-fragment.example\n' > "$REPO/allowlist-domains.d/bitbucket.txt"
printf 'gitlab-fragment.example\n' > "$REPO/allowlist-domains.d/gitlab.txt"

# Unconditionally-included fragments referenced by generate_allowlists
# (listed with no gate) — nvm.txt / pyenv.txt.
printf 'nvm.example\n' > "$REPO/allowlist-domains.d/nvm.txt"
printf 'pyenv.example\n' > "$REPO/allowlist-domains.d/pyenv.txt"

# Proxy-domains family: its own base/custom + one enabled, one disabled fragment,
# distinct content from the domains family so a family mix-up is detectable.
printf 'proxy-enabled.example\n' > "$REPO/allowlist-proxy-domains.d/github-cli.txt"
printf 'proxy-custom.example\n' > "$REPO/allowlist-proxy-domains.d/custom.txt"
# NOTE: proxy family has no github-cli gate in build.sh (only
# copilot/kiro/claude-code/codex/gemini/graphify + tool fragments + custom are
# wired for allowlist-proxy-domains.txt) — kept here only to prove cross-family
# isolation: it must NEVER leak into allowlist-domains.txt or allowlist-cidrs.txt.

# Cidrs family: base + custom + copilot-gated fragment (copilot=OFF → excluded).
printf 'cidrs-custom.example\n' > "$REPO/allowlist-cidrs.d/custom.txt"
printf 'copilot-cidr.example/32\n' > "$REPO/allowlist-cidrs.d/github-copilot.txt"

# A tools.d-described tool with an allowlist_fragment, ACTIVE (dtctl-style: a
# version-keyed custom tool). Only active_tool_fragments' OUTPUT feeding into
# generate_allowlists is asserted here — dedup/listing itself is test-tools-d.sh's turf.
cat > "$REPO/tools.d/mytool.conf" <<'EOF'
repo=acme/mytool
binary=mytool
allowlist_fragment=mytool-frag
EOF
printf 'mytool-domain.example\n' > "$REPO/allowlist-domains.d/mytool-frag.txt"
printf 'mytool-proxy.example\n' > "$REPO/allowlist-proxy-domains.d/mytool-frag.txt"
echo 'mytool=1.0.0' >> "$CONF"

# A second tools.d tool sharing the SAME fragment, but INACTIVE — proves the
# fragment is included because mytool is active, not unconditionally.
cat > "$REPO/tools.d/othertool.conf" <<'EOF'
repo=acme/othertool
binary=othertool
allowlist_fragment=othertool-frag
EOF
printf 'othertool-domain.example\n' > "$REPO/allowlist-domains.d/othertool-frag.txt"
echo 'othertool=OFF' >> "$CONF"

# A third tools.d tool installed from a vendored repo file (install=repo-file).
# Fragment inclusion must follow its sandbox.conf key exactly like a release-based
# tool — the fetch mode has no bearing on the allowlist.
cat > "$REPO/tools.d/exttool.conf" <<'EOF'
repo=acme/vendored
binary=ext-cli
install=repo-file
repo_path=utils/ext/ext-cli-linux-${ARCH}
allowlist_fragment=exttool-frag
EOF
printf 'exttool-domain.example\n' > "$REPO/allowlist-domains.d/exttool-frag.txt"
printf 'exttool-proxy.example\n' > "$REPO/allowlist-proxy-domains.d/exttool-frag.txt"
echo 'exttool=ON' >> "$CONF"

# build.sh's sourced guard, checked before anything here reaches build.sh;
# tests/lib-build-guard.sh says why (bugs review TST-56).
# shellcheck source=lib-build-guard.sh
source "$(dirname "${BASH_SOURCE[0]}")/lib-build-guard.sh"
build_guard_check "$REPO" || { printf '\n%d failure(s)\n' "$fails"; exit 1; }

# ── Generate ─────────────────────────────────────────────────────────────────────
gen_out="$(cd "$REPO" && SANDBOX_CONF="$CONF" bash -c '
  set -euo pipefail
  source ./sandbox-common.sh
  source ./build.sh
  generate_allowlists
' 2>&1)"
gen_rc=$?

[[ "$gen_rc" -eq 0 ]] && pass "generate_allowlists runs to completion" \
                       || fail "generate_allowlists runs to completion (rc=$gen_rc): $gen_out"

DOMAINS="$REPO/allowlist-domains.txt"
PROXY="$REPO/allowlist-proxy-domains.txt"
CIDRS="$REPO/allowlist-cidrs.txt"

[[ -f "$DOMAINS" && -f "$PROXY" && -f "$CIDRS" ]] \
  && pass "all three allowlist output files were generated" \
  || fail "all three allowlist output files were generated"

# ── base.txt always included ────────────────────────────────────────────────────
grep -qxF 'base-domain.example' "$DOMAINS" 2>/dev/null \
  && pass "domains: base.txt is always included" || fail "domains: base.txt is always included"
grep -qxF '10.0.0.0/8' "$CIDRS" 2>/dev/null \
  && pass "cidrs: base.txt is always included" || fail "cidrs: base.txt is always included"

# ── custom.txt included when present ────────────────────────────────────────────
grep -qxF 'custom-domain.example' "$DOMAINS" 2>/dev/null \
  && pass "domains: custom.txt is included when present" || fail "domains: custom.txt is included when present"
grep -qxF 'cidrs-custom.example' "$CIDRS" 2>/dev/null \
  && pass "cidrs: custom.txt is included when present" || fail "cidrs: custom.txt is included when present"
grep -qxF 'proxy-custom.example' "$PROXY" 2>/dev/null \
  && pass "proxy-domains: custom.txt is included when present" || fail "proxy-domains: custom.txt is included when present"
[[ "$(cat "$REPO/allowlist-domains.d/custom.txt")" == 'custom-domain.example' ]] \
  && ! grep -qxF 'template-domain.example' "$DOMAINS" 2>/dev/null \
  && pass "domains: an existing custom.txt is kept, not replaced by custom.txt.example" \
  || fail "domains: custom.txt was replaced by its template ($(head -c 200 "$REPO/allowlist-domains.d/custom.txt"))"

# ── angular-cli.txt follows is_active angular-cli ────────────────────────────────
! grep -qxF 'angular-fragment.example' "$DOMAINS" 2>/dev/null \
  && pass "domains: angular-cli.txt is excluded for angular-cli=OFF" || fail "domains: angular-cli.txt is excluded for angular-cli=OFF"
! grep -qxF 'php-fragment.example' "$DOMAINS" 2>/dev/null \
  && pass "domains: php.txt is excluded for php=OFF" || fail "domains: php.txt is excluded for php=OFF"
for f in android-sdk expo figma google-fonts bitbucket gitlab; do
  ! grep -qxF "$f-fragment.example" "$DOMAINS" 2>/dev/null \
    && pass "domains: $f.txt is excluded for $f=OFF" || fail "domains: $f.txt is excluded for $f=OFF"
done
# A project synced before the figma, google-fonts, bitbucket and gitlab keys
# existed has none of those lines: its allowlist must be byte for byte the one
# all four OFF give.
# Generated in a copy, so the files the checks below read are untouched.
NOKEY="$TMP/repo-nokey"; cp -a "$REPO" "$NOKEY"; grep -v -e '^figma=' -e '^google-fonts=' -e '^bitbucket=' -e '^gitlab=' "$CONF" > "$TMP/conf-nokey"
(cd "$NOKEY" && SANDBOX_CONF="$TMP/conf-nokey" bash -c '
  set -euo pipefail
  source ./sandbox-common.sh
  source ./build.sh
  generate_allowlists
' >/dev/null 2>&1)
! grep -q -e '^figma=' -e '^google-fonts=' -e '^bitbucket=' -e '^gitlab=' "$TMP/conf-nokey" && cmp -s "$DOMAINS" "$NOKEY/allowlist-domains.txt" \
  && pass "domains: no figma=, google-fonts=, bitbucket= or gitlab= line at all gives the same allowlist as all four OFF" \
  || fail "domains: no figma=, google-fonts=, bitbucket= or gitlab= line gives another allowlist than all four OFF: $(diff "$DOMAINS" "$NOKEY/allowlist-domains.txt" 2>&1 | head -5)"

# ── ENABLED component's fragment is included; DISABLED sibling is not ──────────
grep -qxF 'enabled-component.example' "$DOMAINS" 2>/dev/null \
  && pass "domains: an ENABLED component's fragment is included" \
  || fail "domains: an ENABLED component's fragment is included"
grep -qxF 'disabled-component.example' "$DOMAINS" 2>/dev/null \
  && fail "domains: a DISABLED component's fragment must NOT be included" \
  || pass "domains: a DISABLED component's fragment must NOT be included"
grep -qxF 'copilot-cidr.example/32' "$CIDRS" 2>/dev/null \
  && fail "cidrs: a DISABLED component's (copilot=OFF) fragment must NOT be included" \
  || pass "cidrs: a DISABLED component's (copilot=OFF) fragment must NOT be included"

# ── version-keyed component: fragment included only when it HAS versions ──────
grep -qxF 'sdkman.example' "$DOMAINS" 2>/dev/null \
  && pass "domains: version-keyed fragment (sdkman) included when a JVM component has versions" \
  || fail "domains: version-keyed fragment (sdkman) included when a JVM component has versions"
grep -qxF 'openjdk-fragment.example' "$DOMAINS" 2>/dev/null \
  && pass "domains: openjdk.txt included when openjdk has versions" \
  || fail "domains: openjdk.txt included when openjdk has versions"
grep -qxF 'rvm-fragment.example' "$DOMAINS" 2>/dev/null \
  && fail "domains: rvm.txt must NOT be included when ruby has no versions" \
  || pass "domains: rvm.txt must NOT be included when ruby has no versions"

# ── unconditional fragments (no gate) still land ────────────────────────────────
grep -qxF 'nvm.example' "$DOMAINS" 2>/dev/null \
  && pass "domains: unconditional nvm.txt fragment is included" \
  || fail "domains: unconditional nvm.txt fragment is included"
grep -qxF 'pyenv.example' "$DOMAINS" 2>/dev/null \
  && pass "domains: unconditional pyenv.txt fragment is included" \
  || fail "domains: unconditional pyenv.txt fragment is included"

# ── tools.d allowlist_fragment: included only when the tool is ACTIVE ──────────
grep -qxF 'mytool-domain.example' "$DOMAINS" 2>/dev/null \
  && pass "domains: active tool's allowlist_fragment is included" \
  || fail "domains: active tool's allowlist_fragment is included"
grep -qxF 'mytool-proxy.example' "$PROXY" 2>/dev/null \
  && pass "proxy-domains: active tool's allowlist_fragment is included" \
  || fail "proxy-domains: active tool's allowlist_fragment is included"
grep -qxF 'othertool-domain.example' "$DOMAINS" 2>/dev/null \
  && fail "domains: an INACTIVE tool's allowlist_fragment must NOT be included" \
  || pass "domains: an INACTIVE tool's allowlist_fragment must NOT be included"

# install=repo-file changes only HOW the binary is fetched, never the allowlist:
# an active repo-file tool's fragment lands in both families.
grep -qxF 'exttool-domain.example' "$DOMAINS" 2>/dev/null \
  && pass "domains: active repo-file tool's allowlist_fragment is included" \
  || fail "domains: active repo-file tool's allowlist_fragment is included"
grep -qxF 'exttool-proxy.example' "$PROXY" 2>/dev/null \
  && pass "proxy-domains: active repo-file tool's allowlist_fragment is included" \
  || fail "proxy-domains: active repo-file tool's allowlist_fragment is included"

# ── Each output file only gets its OWN fragment family (no cross-family leaks) ──
grep -qxF 'proxy-enabled.example' "$DOMAINS" 2>/dev/null \
  && fail "domains: must not leak proxy-domains.d fragments" \
  || pass "domains: must not leak proxy-domains.d fragments"
grep -qxF 'base-domain.example' "$PROXY" 2>/dev/null \
  && fail "proxy-domains: must not leak allowlist-domains.d/base.txt" \
  || pass "proxy-domains: must not leak allowlist-domains.d/base.txt"
grep -qxF 'base-domain.example' "$CIDRS" 2>/dev/null \
  && fail "cidrs: must not leak allowlist-domains.d fragments" \
  || pass "cidrs: must not leak allowlist-domains.d fragments"
grep -qxF '10.0.0.0/8' "$DOMAINS" 2>/dev/null \
  && fail "domains: must not leak allowlist-cidrs.d fragments" \
  || pass "domains: must not leak allowlist-cidrs.d fragments"

# ── Comments / blank lines pass through verbatim (no filtering at assembly time) ──
# include_fragment is a plain `cat` with no comment/blank stripping — the
# generated file must therefore still carry the fragment's own '#' comment line.
grep -qxF '# base domains' "$DOMAINS" 2>/dev/null \
  && pass "domains: fragment comment lines pass through verbatim" \
  || fail "domains: fragment comment lines pass through verbatim"

# ── Deduplication: two DISTINCT active tools sharing one allowlist_fragment ────
# yield that fragment's content exactly once (active_tool_fragments pipes through
# `sort -u` on fragment NAMES before generate_allowlists includes each by name).
cat > "$REPO/tools.d/thirdtool.conf" <<'EOF'
repo=acme/thirdtool
binary=thirdtool
allowlist_fragment=mytool-frag
EOF
echo 'thirdtool=1.0.0' >> "$CONF"
gen_out2="$(cd "$REPO" && SANDBOX_CONF="$CONF" bash -c '
  set -euo pipefail
  source ./sandbox-common.sh
  source ./build.sh
  generate_allowlists
' 2>&1)"
gen_rc2=$?
[[ "$gen_rc2" -eq 0 ]] && pass "generate_allowlists (shared fragment) runs to completion" \
                        || fail "generate_allowlists (shared fragment) runs to completion (rc=$gen_rc2): $gen_out2"
count="$(grep -cxF 'mytool-domain.example' "$DOMAINS" 2>/dev/null)"
[[ "$count" -eq 1 ]] \
  && pass "domains: a fragment shared by two active tools is included exactly once" \
  || fail "domains: a fragment shared by two active tools is included exactly once (found $count times)"

# ── Header lines are present (sanity: real generated-file shape) ───────────────
grep -q '^# AUTO-GENERATED by build.sh' "$DOMAINS" 2>/dev/null \
  && pass "domains: AUTO-GENERATED header present" || fail "domains: AUTO-GENERATED header present"
grep -q '^# AUTO-GENERATED by build.sh' "$PROXY" 2>/dev/null \
  && pass "proxy-domains: AUTO-GENERATED header present" || fail "proxy-domains: AUTO-GENERATED header present"
grep -q '^# AUTO-GENERATED by build.sh' "$CIDRS" 2>/dev/null \
  && pass "cidrs: AUTO-GENERATED header present" || fail "cidrs: AUTO-GENERATED header present"

# ── include_fragment, allowlist_fragments and its two helpers directly ─────────
# Unit-level check of the helpers in isolation, beyond their effect on the
# assembled files above. allowlist_fragments is also what the launcher's config
# digest reads (sandbox-common.sh: ai_containers_config_digest(), issue #462),
# so the list it prints is pinned whole for the fixture's sandbox.conf.
( cd "$REPO" && SANDBOX_CONF="$CONF" bash -c '
  set -euo pipefail
  source ./sandbox-common.sh
  source ./build.sh
  out1="$(include_fragment "allowlist-domains.d/base.txt")"
  [[ "$out1" == *"base-domain.example"* ]] && echo "PASS: include_fragment cats an existing fragment" \
    || echo "FAIL: include_fragment cats an existing fragment"
  out2="$(include_fragment "allowlist-domains.d/does-not-exist.txt")"
  [[ -z "$out2" ]] && echo "PASS: include_fragment is silent for a missing fragment" \
    || echo "FAIL: include_fragment is silent for a missing fragment"
  out3="$(fragment_if_enabled "allowlist-domains.d/github-cli.txt" github-cli)"
  [[ "$out3" == "allowlist-domains.d/github-cli.txt" ]] && echo "PASS: fragment_if_enabled lists the fragment when the component is ON" \
    || echo "FAIL: fragment_if_enabled lists the fragment when the component is ON (got: $out3)"
  out4="$(fragment_if_enabled "allowlist-domains.d/github-copilot.txt" copilot)"
  [[ -z "$out4" ]] && echo "PASS: fragment_if_enabled lists nothing when the component is OFF" \
    || echo "FAIL: fragment_if_enabled lists nothing when the component is OFF (got: $out4)"
  out5="$(fragment_if_has_versions "allowlist-domains.d/sdkman.txt" openjdk graalvm-ce graalvm-oracle kotlin scala maven gradle)"
  [[ "$out5" == "allowlist-domains.d/sdkman.txt" ]] && echo "PASS: fragment_if_has_versions lists the fragment when a key in the group has versions" \
    || echo "FAIL: fragment_if_has_versions lists the fragment when a key in the group has versions (got: $out5)"
  out6="$(fragment_if_has_versions "allowlist-domains.d/rvm.txt" ruby)"
  [[ -z "$out6" ]] && echo "PASS: fragment_if_has_versions lists nothing when no key in the group has versions" \
    || echo "FAIL: fragment_if_has_versions lists nothing when no key in the group has versions (got: $out6)"
  # What the config chose, not what is on disk: a fragment with no file is
  # listed all the same, and include_fragment then adds nothing for it.
  out7="$(fragment_if_enabled "allowlist-domains.d/no-such-fragment.txt" github-cli)"
  [[ "$out7" == "allowlist-domains.d/no-such-fragment.txt" ]] && echo "PASS: a chosen fragment is listed whether or not its file is there" \
    || echo "FAIL: a chosen fragment is listed whether or not its file is there (got: $out7)"
  d=allowlist-domains.d
  want="$(printf "%s\n" "$d/base.txt" "$d/github-cli.txt" "$d/exttool-frag.txt" "$d/mytool-frag.txt" \
    "$d/sdkman.txt" "$d/openjdk.txt" "$d/nvm.txt" "$d/pyenv.txt" "$d/custom.txt")"
  got="$(allowlist_fragments domains)"
  [[ "$got" == "$want" ]] && echo "PASS: allowlist_fragments domains lists what the fixture chose, in order" \
    || echo "FAIL: allowlist_fragments domains lists what the fixture chose, in order (got: $(tr "\n" " " <<<"$got"))"
  d=allowlist-proxy-domains.d
  want="$(printf "%s\n" "$d/exttool-frag.txt" "$d/mytool-frag.txt" "$d/custom.txt")"
  got="$(allowlist_fragments proxy)"
  [[ "$got" == "$want" ]] && echo "PASS: allowlist_fragments proxy lists what the fixture chose, in order" \
    || echo "FAIL: allowlist_fragments proxy lists what the fixture chose, in order (got: $(tr "\n" " " <<<"$got"))"
  d=allowlist-cidrs.d
  want="$(printf "%s\n" "$d/base.txt" "$d/custom.txt")"
  got="$(allowlist_fragments cidrs)"
  [[ "$got" == "$want" ]] && echo "PASS: allowlist_fragments cidrs lists what the fixture chose, in order" \
    || echo "FAIL: allowlist_fragments cidrs lists what the fixture chose, in order (got: $(tr "\n" " " <<<"$got"))"
  # A kind it does not know is refused, never answered with an empty list: the
  # digest would then leave that allowlist out without a word.
  rc=0; got="$(allowlist_fragments domain)" || rc=$?
  [[ "$rc" == 1 && -z "$got" ]] && echo "PASS: allowlist_fragments refuses a kind it does not know" \
    || echo "FAIL: allowlist_fragments refuses a kind it does not know (rc $rc, got: $got)"
  # And write_allowlist passes the refusal on, writing nothing: read through a
  # process substitution, it wrote a file holding the header alone and returned 0.
  rc=0; write_allowlist domain allowlist-bogus.txt || rc=$?
  [[ "$rc" == 1 && ! -e allowlist-bogus.txt ]] && echo "PASS: write_allowlist writes nothing for a kind allowlist_fragments refuses" \
    || echo "FAIL: write_allowlist writes nothing for a kind allowlist_fragments refuses (rc $rc, file: $(ls allowlist-bogus.txt 2>&1))"
  echo "HELPERS-DONE"
' ) > "$TMP/helpers.out" 2>&1
cat "$TMP/helpers.out"
fails=$(( fails + $(grep -c '^FAIL' "$TMP/helpers.out") ))
# The script runs under set -e: one that died part way printed no FAIL: line for
# the checks it never reached, and passed by saying nothing.
grep -qx 'HELPERS-DONE' "$TMP/helpers.out" \
  || fail "the helper checks ran to the end ($(grep -v '^PASS' "$TMP/helpers.out" | tail -1))"

# ── The real fragments: GitHub's addresses are everyone's, not Copilot's ───────
# github.com, api.github.com and codeload.github.com are in the base domain list,
# for every image. Their published address ranges were in the Copilot fragment
# alone, so an image without Copilot had none: the firewall then knew github.com
# only by whatever address DNS gave at the last refresh, and a git clone that
# got another one was blocked on first contact (seen: a Claude Code plugin
# install from a public repository). The ranges are base's; the Copilot
# fragment keeps only what GitHub publishes for Copilot beyond them.
RB="$REPO_DIR/allowlist-cidrs.d/base.txt"; RC="$REPO_DIR/allowlist-cidrs.d/github-copilot.txt"
real_entries() { grep -vE '^[[:space:]]*(#|$)' "$1" | sed 's/[[:space:]]*$//'; }
grep -qxF '140.82.112.0/20' < <(real_entries "$RB") && grep -qxF '192.30.252.0/22' < <(real_entries "$RB") \
  && grep -qF 'https://api.github.com/meta' "$RB" \
  && pass "the base ranges hold GitHub's published web, API and git ranges, and say where they are from" \
  || fail "the base ranges lack GitHub's ($(real_entries "$RB" | wc -l | tr -d ' ') entries)"
dup="$(comm -12 <(real_entries "$RB" | LC_ALL=C sort -u) <(real_entries "$RC" | LC_ALL=C sort -u) | head -3 | tr '\n' ' ')"
[[ -z "$dup" && -n "$(real_entries "$RC")" ]] \
  && pass "the Copilot ranges repeat nothing the base ranges hold" \
  || fail "ranges in both the base and the Copilot fragment: $dup"
# As refresh-ipset-allowlist.sh reads them: one it does not take for an address
# or a range it tries to resolve as a name.
bad=""
while IFS= read -r e; do
  if [[ "$e" =~ ^([0-9]{1,3})\.([0-9]{1,3})\.([0-9]{1,3})\.([0-9]{1,3})(/([0-9]{1,2}))?$ ]] \
     && (( 10#${BASH_REMATCH[1]} <= 255 && 10#${BASH_REMATCH[2]} <= 255 && 10#${BASH_REMATCH[3]} <= 255 \
           && 10#${BASH_REMATCH[4]} <= 255 && 10#${BASH_REMATCH[6]:-32} <= 32 )); then continue; fi
  if [[ "$e" == *:* && "$e" =~ ^[0-9a-fA-F:]+(/([0-9]{1,3}))?$ ]] && (( 10#${BASH_REMATCH[2]:-128} <= 128 )); then continue; fi
  bad+="$e "
done < <(cat <(real_entries "$RB") <(real_entries "$RC"))
[[ -z "$bad" ]] && pass "every entry of both is an address or a range, which refresh-ipset-allowlist.sh takes" \
  || fail "not an address or a range: $bad"
# gh calls cafe.github.com (the name is in its binary, gh 2.103.3), and it was in
# no fragment.
grep -qxF 'cafe.github.com' < <(real_entries "$REPO_DIR/allowlist-domains.d/github-cli.txt") \
  && pass "the GitHub CLI fragment allows cafe.github.com" \
  || fail "the GitHub CLI fragment lacks cafe.github.com"

# ── A second generation: a pinned angular-cli, and a family with only a template ──
# angular-cli=19 is a pin, which is_active counts as on. The cidrs family loses
# its custom.txt and gets a custom.txt.example: build.sh makes custom.txt from it,
# says so, and includes it, naming it as build.sh spells its directory (`cd`
# and `pwd`, which drop a `/./` that TMPDIR may hold). The key's line is
# replaced, not appended to: the first line of a key is the one read.
sed -i.bak -e 's/^angular-cli=OFF$/angular-cli=19/' -e 's/^php=OFF$/php=8.4/' \
  -e 's/^android-sdk=OFF$/android-sdk=ON/' -e 's/^expo=OFF$/expo=ON/' \
  -e 's/^figma=OFF$/figma=ON/' -e 's/^google-fonts=OFF$/google-fonts=ON/' \
  -e 's/^bitbucket=OFF$/bitbucket=ON/' -e 's/^gitlab=OFF$/gitlab=ON/' "$CONF" && rm -f "$CONF.bak"
rm -f "$REPO/allowlist-cidrs.d/custom.txt"
printf 'cidrs-template.example\n' > "$REPO/allowlist-cidrs.d/custom.txt.example"
gen2_out="$(cd "$REPO" && AI_CONTAINERS_ARCH=aarch64 SANDBOX_CONF="$CONF" bash -c '
  set -euo pipefail
  source ./sandbox-common.sh
  source ./build.sh
  generate_allowlists
' 2>&1)"
gen2_rc=$?
[[ "$gen2_rc" -eq 0 ]] && grep -qxF 'angular-fragment.example' "$DOMAINS" 2>/dev/null \
  && pass "domains: angular-cli.txt is included for a pinned angular-cli=19" \
  || fail "domains: angular-cli.txt for angular-cli=19 (rc=$gen2_rc): $gen2_out"
[[ "$gen2_rc" -eq 0 ]] && grep -qxF 'php-fragment.example' "$DOMAINS" 2>/dev/null \
  && pass "domains: php.txt is included for a pinned php=8.4 (a pin is as active as ON)" \
  || fail "domains: php.txt for php=8.4 (rc=$gen2_rc): $gen2_out"
for f in android-sdk expo figma google-fonts bitbucket gitlab; do
  [[ "$gen2_rc" -eq 0 ]] && grep -qxF "$f-fragment.example" "$DOMAINS" 2>/dev/null \
    && pass "domains: $f.txt is included for $f=ON (an aarch64 host too)" \
    || fail "domains: $f.txt for $f=ON (rc=$gen2_rc): $gen2_out"
done
[[ "$(cat "$REPO/allowlist-cidrs.d/custom.txt" 2>/dev/null)" == 'cidrs-template.example' ]] \
  && grep -qxF 'cidrs-template.example' "$CIDRS" 2>/dev/null \
  && [[ "$gen2_out" == *"Created $(cd "$REPO" && pwd)/allowlist-cidrs.d/custom.txt from template"* ]] \
  && pass "cidrs: a missing custom.txt is made from custom.txt.example, said, and included" \
  || fail "cidrs: custom.txt from its template (rc=$gen2_rc): $gen2_out"

# ── gitlab-cli brings gitlab.txt itself, once ────────────────────────────────────
# glab can do nothing without gitlab.com, so its descriptor names the fragment
# the gitlab= key adds. With both keys on it is one fragment, not two: every
# entry is looked up on every refresh. In copies, with a tools.d of their own.
GLREPO="$TMP/repo-glab"; cp -a "$REPO" "$GLREPO"; mkdir -p "$GLREPO/glab-tools.d"
cp "$REPO_DIR/tools.d/gitlab-cli.conf" "$GLREPO/glab-tools.d/" 2>/dev/null
for pair in OFF:OFF:0 ON:OFF:1 1.141.0:OFF:1 OFF:ON:1 ON:ON:1; do
  IFS=: read -r cli key want <<<"$pair"
  { grep -v -e '^gitlab=' -e '^gitlab-cli=' "$CONF"; printf 'gitlab=%s\ngitlab-cli=%s\n' "$key" "$cli"; } > "$TMP/conf-glab"
  rm -f "$GLREPO/allowlist-domains.txt"
  gl_out="$(cd "$GLREPO" && TOOLS_D_DIR="$GLREPO/glab-tools.d" SANDBOX_CONF="$TMP/conf-glab" bash -c '
    set -euo pipefail
    source ./sandbox-common.sh
    source ./build.sh
    generate_allowlists
  ' 2>&1)"; gl_rc=$?
  got="$(grep -cxF 'gitlab-fragment.example' "$GLREPO/allowlist-domains.txt" 2>/dev/null)"
  [[ "$gl_rc" -eq 0 && "$got" == "$want" ]] \
    && pass "domains: gitlab-cli=$cli with gitlab=$key lists gitlab.txt $want time(s)" \
    || fail "domains: gitlab-cli=$cli with gitlab=$key lists gitlab.txt ${got:-no file} time(s), want $want (rc=$gl_rc: $gl_out)"
done

# ── A third generation: php=ON ───────────────────────────────────────────────────
sed -i.bak 's/^php=8.4$/php=ON/' "$CONF" && rm -f "$CONF.bak"
gen3_out="$(cd "$REPO" && SANDBOX_CONF="$CONF" bash -c '
  set -euo pipefail
  source ./sandbox-common.sh
  source ./build.sh
  generate_allowlists
' 2>&1)"
gen3_rc=$?
[[ "$gen3_rc" -eq 0 ]] && grep -qxF 'php-fragment.example' "$DOMAINS" 2>/dev/null \
  && pass "domains: php.txt is included for php=ON" \
  || fail "domains: php.txt for php=ON (rc=$gen3_rc): $gen3_out"

# The real fragment: what Composer needs in restricted mode (spec D9). GitHub's
# dist downloads are base.txt's already.
for host in packagist.org repo.packagist.org getcomposer.org; do
  grep -qxF "$host" < <(real_entries "$REPO_DIR/allowlist-domains.d/php.txt" 2>/dev/null) \
    && pass "the PHP fragment allows $host" || fail "the PHP fragment lacks $host"
done

# The real Android SDK, Expo, Figma, Google Fonts, Bitbucket and GitLab
# fragments (Android and Expo: spec D9, D10, completed from a discovery-mode
# measurement; Bitbucket and GitLab: case 095 probes each host).
for pair in android-sdk:dl.google.com android-sdk:maven.google.com android-sdk:repo.reactnative.dev expo:exp.host expo:reactnative.directory expo:www.jitpack.io figma:mcp.figma.com figma:api.figma.com figma:www.figma.com google-fonts:fonts.googleapis.com google-fonts:fonts.gstatic.com bitbucket:bitbucket.org bitbucket:api.bitbucket.org bitbucket:ssh.bitbucket.org bitbucket:altssh.bitbucket.org gitlab:gitlab.com gitlab:altssh.gitlab.com; do
  grep -qxF "${pair#*:}" < <(real_entries "$REPO_DIR/allowlist-domains.d/${pair%%:*}.txt" 2>/dev/null) \
    && pass "the ${pair%%:*} fragment allows ${pair#*:}" || fail "the ${pair%%:*} fragment lacks ${pair#*:}"
done

# ── Hermeticity: the real repo's allowlist-*.txt build output was never touched ──
REAL_TXT_AFTER="$(real_txt_fingerprint)"
[[ "$REAL_TXT_BEFORE" == "$REAL_TXT_AFTER" ]] \
  && pass "real repo's allowlist-*.txt files were never regenerated" \
  || fail "real repo's allowlist-*.txt files were never regenerated"

printf '\n%d failure(s)\n' "$fails"
exit "$([[ "$fails" -eq 0 ]] && echo 0 || echo 1)"
