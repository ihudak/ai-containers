#!/usr/bin/env bash
# Tests for check-sandbox-version.sh --check, the CI gate against a SILENT
# semantic sandbox.conf change. Builds a throwaway git repo per case so the real
# repo history is never involved.
set -uo pipefail
REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
fails=0
pass() { printf 'PASS: %s\n' "$1"; }
fail() { printf 'FAIL: %s\n' "$1"; fails=$((fails+1)); }

TMP="$(mktemp -d)" || { printf 'SCAFFOLD-FAILED: mktemp -d\n'; exit 1; }
# Owned by this shell only: make_repo runs in $( ), and no child of it may
# remove the configuration every git here reads (tests/test-exit-trap-ownership.sh).
TMP_OWNER="$BASHPID"
trap '[[ "$BASHPID" == "$TMP_OWNER" ]] && rm -rf "$TMP"' EXIT
# Every git this file runs reads only the configuration it makes (bugs review
# TST-69): a `commit.gpgsign` of yours failed its fixture commits.
# shellcheck source=lib-git-config.sh
source "$(dirname "${BASH_SOURCE[0]}")/lib-git-config.sh"
git_config_isolate "$TMP/gitconfig" \
  || { printf 'SCAFFOLD-FAILED: could not give git a configuration of its own\n'; exit 1; }

# Stand up a temp git repo containing the script, a committed baseline
# sandbox.conf, and a migrations/ dir. Echoes the repo path.
make_repo() {
  local d; d="$(mktemp -d)" || { printf 'SCAFFOLD-FAILED: mktemp -d\n'; exit 1; }
  cp "$REPO_DIR/check-sandbox-version.sh" "$REPO_DIR/bash-floor.sh" "$d/"
  mkdir -p "$d/migrations"
  cat > "$d/sandbox.conf" <<'EOF'
# schema-version: 3
copilot=ON
kubectl=OFF
graalvm-ce=
graalvm-oracle=
EOF
  git -C "$d" init -q
  git -C "$d" -c user.email=t@t -c user.name=t add -A
  git -C "$d" -c user.email=t@t -c user.name=t commit -qm baseline
  printf '%s' "$d"
}

# Case 1: purely additive change (new key, no removal) → passes silently, exit 0.
d="$(make_repo)"
printf 'newtool=OFF\n' >> "$d/sandbox.conf"
( cd "$d" && bash ./check-sandbox-version.sh --check ) >/dev/null 2>&1
[[ $? -eq 0 ]] && pass "additive change passes" || fail "additive change passes"
rm -rf "$d"

# Case 2: key removed, no bump, no hook → fails, exit 1, names the key.
d="$(make_repo)"
grep -v '^kubectl=' "$d/sandbox.conf" > "$d/tmp" && mv "$d/tmp" "$d/sandbox.conf"
err="$(cd "$d" && bash ./check-sandbox-version.sh --check 2>&1 >/dev/null)"; rc=$?
if [[ $rc -ne 0 ]] && grep -q 'kubectl' <<<"$err"; then
  pass "silent key removal fails and names the key"
else
  fail "silent key removal fails and names the key (rc=$rc)"
fi
rm -rf "$d"

# Case 3: key removed WITH a marker bump AND a matching hook → passes, exit 0.
d="$(make_repo)"
grep -v '^kubectl=' "$d/sandbox.conf" > "$d/tmp" && mv "$d/tmp" "$d/sandbox.conf"
sed -E 's/^# schema-version:.*/# schema-version: 4/' "$d/sandbox.conf" > "$d/tmp" && mv "$d/tmp" "$d/sandbox.conf"
printf '#!/usr/bin/env bash\nexit 0\n' > "$d/migrations/004-drop-kubectl.sh"
( cd "$d" && bash ./check-sandbox-version.sh --check ) >/dev/null 2>&1
[[ $? -eq 0 ]] && pass "covered key removal passes" || fail "covered key removal passes"
rm -rf "$d"

# Case 4: key removed WITH a marker bump but NO matching hook → fails, exit 1,
# names both the missing key and the expected hook filename pattern.
d="$(make_repo)"
grep -v '^kubectl=' "$d/sandbox.conf" > "$d/tmp" && mv "$d/tmp" "$d/sandbox.conf"
sed -E 's/^# schema-version:.*/# schema-version: 4/' "$d/sandbox.conf" > "$d/tmp" && mv "$d/tmp" "$d/sandbox.conf"
err="$(cd "$d" && bash ./check-sandbox-version.sh --check 2>&1 >/dev/null)"; rc=$?
if [[ $rc -ne 0 ]] && grep -q 'kubectl' <<<"$err" && grep -q '004-\*\.sh' <<<"$err"; then
  pass "bump without matching hook fails and names key + expected hook pattern"
else
  fail "bump without matching hook fails and names key + expected hook pattern (rc=$rc)"
fi
rm -rf "$d"

# Case 5: git is unusable against the repo (a bind-mounted repo owned by a
# different UID — the exact scenario Increment 4's containerised floor run
# hit — is stood in for here by deleting .git, which makes every git call
# fail the same way: nonzero, no output). Before the fix, `git show
# base_ref:sandbox.conf` failing for THIS reason was indistinguishable from
# "no sandbox.conf at that ref" and the gate silently exited 0 — the exact
# defect this case guards: a real key removal would sail through unflagged in
# any environment where git cannot run. Must now fail LOUDLY instead.
d="$(make_repo)"
rm -rf "$d/.git"
err="$(cd "$d" && bash ./check-sandbox-version.sh --check 2>&1 >/dev/null)"; rc=$?
if [[ $rc -ne 0 ]] && grep -qi 'git is unusable' <<<"$err"; then
  pass "git-unusable repo fails loudly, not silently 'nothing to compare'"
else
  fail "git-unusable repo fails loudly, not silently 'nothing to compare' (rc=$rc, err=$err)"
fi
rm -rf "$d"

# Case 6: --help prints the header and exits 0.
d="$(make_repo)"
out="$(cd "$d" && bash ./check-sandbox-version.sh --help 2>&1)"; rc=$?
if [[ $rc -eq 0 ]] && grep -q 'CI gate against a SILENT' <<<"$out"; then
  pass "--help prints the header and exits 0"
else
  fail "--help prints the header and exits 0 (rc=$rc)"
fi
rm -rf "$d"

# Case 7: a conf with no schema-version line and no key line, at the base and
# now, is read as version 0 with no keys: nothing removed, exit 0. Both readers
# must survive a zero-match grep under set -e/pipefail.
d="$(make_repo)"
printf '# no keys, no version\n' > "$d/sandbox.conf"
git -C "$d" -c user.email=t@t -c user.name=t commit -qam empty
out="$(cd "$d" && bash ./check-sandbox-version.sh --check 2>&1)"; rc=$?
if [[ $rc -eq 0 ]] && grep -q 'OK (no key removed' <<<"$out"; then
  pass "a conf with no keys and no schema-version passes"
else
  fail "a conf with no keys and no schema-version passes (rc=$rc, out=$out)"
fi
rm -rf "$d"

# Case 8: a base ref with no sandbox.conf (the first commit) has nothing to
# compare: exit 0, saying so.
d="$(make_repo)"
git -C "$d" rm -q --cached sandbox.conf
git -C "$d" -c user.email=t@t -c user.name=t commit -qm 'no conf'
out="$(cd "$d" && bash ./check-sandbox-version.sh --check 2>&1)"; rc=$?
if [[ $rc -eq 0 ]] && grep -q 'nothing to compare' <<<"$out"; then
  pass "a base ref with no sandbox.conf passes, saying there is nothing to compare"
else
  fail "a base ref with no sandbox.conf passes, saying there is nothing to compare (rc=$rc, out=$out)"
fi
rm -rf "$d"

# Case 9: a marker written with a leading zero is a decimal number (bugs review
# PRJ-29). Base 08, now 09 with a hook 009: a covered removal, which passes;
# base 08, now 8: not bumped, which is refused as such. Read as octal, 09 ended
# the check with `invalid octal number`, and 08 against 8 asked for a hook 008.
d="$(make_repo)"
sed -E 's/^# schema-version:.*/# schema-version: 08/' "$d/sandbox.conf" > "$d/tmp" && mv "$d/tmp" "$d/sandbox.conf"
git -C "$d" -c user.email=t@t -c user.name=t commit -qam 'marker 08'
grep -v '^kubectl=' "$d/sandbox.conf" > "$d/tmp" && mv "$d/tmp" "$d/sandbox.conf"
sed -E 's/^# schema-version:.*/# schema-version: 09/' "$d/sandbox.conf" > "$d/tmp" && mv "$d/tmp" "$d/sandbox.conf"
printf '#!/usr/bin/env bash\nexit 0\n' > "$d/migrations/009-drop-kubectl.sh"
out="$(cd "$d" && bash ./check-sandbox-version.sh --check 2>&1)"; rc=$?
if [[ $rc -eq 0 ]] && grep -q 'covered by schema-version 9 + hook' <<<"$out"; then
  pass "a marker of 09 over 08, with a hook 009, is a covered removal (bugs review PRJ-29)"
else
  fail "a marker of 09 over 08, with a hook 009 (rc=$rc, out=$out)"
fi
sed -E 's/^# schema-version:.*/# schema-version: 8/' "$d/sandbox.conf" > "$d/tmp" && mv "$d/tmp" "$d/sandbox.conf"
rm -f "$d/migrations/009-drop-kubectl.sh"
out="$(cd "$d" && bash ./check-sandbox-version.sh --check 2>&1)"; rc=$?
if [[ $rc -ne 0 ]] && grep -q 'schema-version was not bumped' <<<"$out"; then
  pass "a marker of 8 over 08 is not a bump (bugs review PRJ-29)"
else
  fail "a marker of 8 over 08 is not a bump (rc=$rc, out=$out)"
fi
rm -rf "$d"

# A partial clone names the file and does not have it, or does not even have the list of files,
# and this fetches nothing: that is no "nothing to compare", which would let a removal through.
# With all of it, and with a commit that has no such file or is not there, it is as it was.
s="$(make_repo)"
grep -v '^kubectl=' "$s/sandbox.conf" > "$s/tmp" && mv "$s/tmp" "$s/sandbox.conf"
git -C "$s" -c user.email=t@t -c user.name=t commit -qam 'without kubectl'
git -C "$s" config uploadpack.allowFilter true; git -C "$s" config uploadpack.allowAnySHA1InWant true
for f in blob:none tree:0 none; do
  d="$TMP/clone-${f/:/-}"
  if [[ "$f" == none ]]; then git clone -q "file://$s" "$d"; else git clone -q --filter="$f" "file://$s" "$d"; fi 2>/dev/null \
    || { fail "SCAFFOLD: a clone with the filter $f"; continue; }
  out="$(cd "$d" && BASE_REF=HEAD^ bash ./check-sandbox-version.sh --check 2>&1)"; rc=$?
  if [[ "$f" == none ]]; then
    [[ $rc -eq 1 && "$out" == *'schema-version was not bumped'* ]] && pass "a whole clone: the removal is found" || fail "a whole clone (rc=$rc, out=$out)"
  elif [[ $rc -eq 1 && "$out" == *'is not in this clone'* ]]; then pass "a clone with --filter=$f is refused, not passed"
  else fail "a clone with --filter=$f (rc=$rc, out=$out)"; fi
done
git -C "$s" rm -q --cached sandbox.conf; git -C "$s" -c user.email=t@t -c user.name=t commit -qm 'no conf'
for ref in HEAD 1234567890123456789012345678901234567890 no-such-ref; do
  out="$(cd "$s" && BASE_REF="$ref" bash ./check-sandbox-version.sh --check 2>&1)"; rc=$?
  [[ $rc -eq 0 && "$out" == *'nothing to compare'* ]] && pass "no sandbox.conf at $ref: nothing to compare" || fail "no sandbox.conf at $ref (rc=$rc, out=$out)"
done
rm -rf "$s"

printf '\n%d failure(s)\n' "$fails"
exit "$fails"
