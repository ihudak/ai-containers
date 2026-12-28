#!/usr/bin/env bash
# Unit tests for the `ffmpeg`, `tesseract`, `tesseract-languages` and
# `poppler-utils` sandbox.conf keys (spec 2026-12-11-media-tools-design.md).
#
# The keys bake Ubuntu's ffmpeg, tesseract (with language packs) and poppler into the
# image: build args only when on (D4), validation in build.sh, one layer each.
#
# WHAT THIS FILE CANNOT COVER, and what does: wiring and the layers' shape. That
# the layers build, ffmpeg encodes, tesseract reads text and pdftotext reads a PDF in a real container
# is integration case 840-media-tools-run (`services` variant), demonstrated
# failing by its mutations.
set -uo pipefail

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
[[ -f "$REPO_DIR/sandbox.sh" ]] || REPO_DIR="$REPO_DIR/base"
TESTS_HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=portability.sh
source "$TESTS_HERE/portability.sh"
fails=0
pass() { printf 'PASS: %s\n' "$1"; }
fail() { printf 'FAIL: %s\n' "$1"; fails=$((fails+1)); }
TMP_ROOT="$(mktemp -d)" || { printf 'SCAFFOLD-FAILED: mktemp -d\n'; exit 1; }
TRAP_OWNER="$BASHPID"
trap '[[ "$BASHPID" == "$TRAP_OWNER" ]] && rm -rf "$TMP_ROOT"' EXIT

# shellcheck source=lib-build-guard.sh
source "$(dirname "${BASH_SOURCE[0]}")/lib-build-guard.sh"
build_guard_check "$REPO_DIR" || { printf '\n%d failure(s)\n' "$fails"; exit 1; }

# ── Part A: build args, only when on (spec D4) ─────────────────────────────────
ba() {  # $1 = sandbox.conf body → every docker build arg, one per line
  local d
  d="$(mktemp -d "$TMP_ROOT/ba.XXXXXX")" || { printf 'SCAFFOLD-FAILED: mktemp\n' >&2; return 1; }
  printf '# schema-version: 4\n%s\n' "$1" > "$d/sandbox.conf"
  : > "$d/deux"   # what `deu*` would match, were the list glob-expanded
  ( export SANDBOX_CONF="$d/sandbox.conf"; cd "$d" || exit 1
    # shellcheck source=/dev/null
    source "$REPO_DIR/build.sh"
    declare -a args=(); build_args_from_config args; printf '%s\n' "${args[@]}" )
}
has() { local out; out="$(ba "$1")"; grep -qxF -- "$2" <<<"$out" && pass "$3" || fail "$3 (got: $(grep -E '^(INSTALL_FFMPEG|INSTALL_TESSERACT|TESSERACT_LANGUAGES|INSTALL_POPPLER_UTILS)=' <<<"$out" | tr '\n' ' '))"; }
has 'ffmpeg=ON' 'INSTALL_FFMPEG=1' "ffmpeg=ON → INSTALL_FFMPEG=1"
has 'tesseract=ON' 'INSTALL_TESSERACT=1' "tesseract=ON → INSTALL_TESSERACT=1"
has 'poppler-utils=ON' 'INSTALL_POPPLER_UTILS=1' "poppler-utils=ON → INSTALL_POPPLER_UTILS=1"
has $'tesseract=ON\ntesseract-languages=deu, lat,' 'TESSERACT_LANGUAGES=deu lat' "tesseract-languages='deu, lat,' → TESSERACT_LANGUAGES='deu lat'"
has $'tesseract=ON\ntesseract-languages=deu*' 'TESSERACT_LANGUAGES=deu*' "tesseract-languages='deu*' passes verbatim, never a file name (validate_config refuses it)"
for empty in 'tesseract-languages=' 'tesseract-languages=,' 'tesseract-languages=OFF'; do
  out="$(ba $'tesseract=ON\n'"$empty")"
  grep -qx 'INSTALL_TESSERACT=1' <<<"$out" && ! grep -q '^TESSERACT_LANGUAGES=' <<<"$out" \
    && pass "tesseract=ON with $empty → INSTALL_TESSERACT=1 and no TESSERACT_LANGUAGES" || fail "tesseract=ON with $empty (got: $(grep -E '^(INSTALL_TESSERACT|TESSERACT_LANGUAGES)=' <<<"$out" | tr '\n' ' '))"
done
# Review Focus 2: a project that never sets the keys gets no new arg at all.
for off in $'ffmpeg=OFF\ntesseract=OFF\npoppler-utils=OFF' 'copilot=ON' $'tesseract=OFF\ntesseract-languages=deu'; do
  out="$(ba "$off")"
  if [[ -z "$out" ]]; then fail "'${off//$'\n'/ }': no build args at all — nothing verified"
  elif grep -qE '^(INSTALL_FFMPEG|INSTALL_TESSERACT|TESSERACT_LANGUAGES|INSTALL_POPPLER_UTILS)=' <<<"$out"; then
    fail "'${off//$'\n'/ }' emits $(grep -E '^(INSTALL_FFMPEG|INSTALL_TESSERACT|TESSERACT_LANGUAGES|INSTALL_POPPLER_UTILS)=' <<<"$out" | tr '\n' ' ')"
  else pass "'${off//$'\n'/ }' → none of the media build args (the config digest does not move)"; fi
done

# ── Part B: validate_config ────────────────────────────────────────────────────
VC_TMP="$(mktemp -d "$TMP_ROOT/vc.XXXXXX")"; : > "$VC_TMP/deux"
vc() { printf '# schema-version: 4\n%s\n' "$1" > "$VC_TMP/sandbox.conf"
  VC_OUT="$(cd "$VC_TMP" && SANDBOX_CONF="$VC_TMP/sandbox.conf" bash -c "source '$REPO_DIR/build.sh'; check_config; validate_config" 2>&1)"; VC_RC=$?; }
good() { vc "$1"; [[ "$VC_RC" -eq 0 ]] && pass "accepts '${1//$'\n'/ }'" || fail "accepts '${1//$'\n'/ }' (rc=$VC_RC, out=$VC_OUT)"; }
bad() { vc "$1"; [[ "$VC_RC" -ne 0 && "$VC_OUT" == *"$2"* ]] && pass "refuses '${1//$'\n'/ }': $2" || fail "refuses '${1//$'\n'/ }' with '$2' (rc=$VC_RC, out=$VC_OUT)"; }
good 'ffmpeg=ON'; good 'tesseract=OFF'; good 'poppler-utils=ON'; good 'poppler-utils=OFF'
good $'tesseract=ON\ntesseract-languages=chi_sim,script-latn,eng'
good $'tesseract=OFF\ntesseract-languages=OFF'
bad 'ffmpeg=yes' 'ffmpeg takes ON or OFF'
bad 'tesseract=1' 'tesseract takes ON or OFF'
bad 'poppler-utils=24.02' 'poppler-utils takes ON or OFF'
bad 'tesseract-languages=deu' 'tesseract-languages is set but tesseract is off'
for code in DEU 'deu fra' 'de*u' 'deu*' '$(id)' '-deu'; do
  bad $'tesseract=ON\ntesseract-languages='"$code" "tesseract-languages entry \"$code\" is not a tesseract language code"
done

# ── Part F: shipped defaults; the fingerprint ARG renamed (spec D6) ────────────
for kv in 'ffmpeg=OFF' 'tesseract=OFF' 'tesseract-languages=' 'poppler-utils=OFF'; do
  grep -qx "$kv" "$REPO_DIR/sandbox.conf" && pass "sandbox.conf ships $kv" || fail "sandbox.conf ships $kv"
done
left="$(grep -rln 'SURY_PHP_KEY_FPR' "$REPO_DIR"/Dockerfile "$REPO_DIR"/*.sh "$TESTS_HERE" "$REPO_DIR"/docs/components "$REPO_DIR"/AGENTS.md 2>/dev/null | grep -v 'test-media-tools.sh')"
[[ -z "$left" ]] && pass "no SURY_PHP_KEY_FPR is left (BuildKit warned on KEY in an ARG name)" || fail "SURY_PHP_KEY_FPR still in: $left"

# ── Part E: the Dockerfile layers ──────────────────────────────────────────────
DF="$REPO_DIR/Dockerfile"
fl="$(awk '/^ARG INSTALL_FFMPEG=0$/{g=1} g{print} g && /^$/{exit}' "$DF")"
tl="$(awk '/^ARG INSTALL_TESSERACT=0$/{g=1} g{print} g && /^$/{exit}' "$DF")"
purge_at="$(grep -n '^# ── Cleanup: remove compile-time -dev packages' "$DF" | cut -d: -f1)"
f_at="$(grep -n '^ARG INSTALL_FFMPEG=0$' "$DF" | cut -d: -f1)"; t_at="$(grep -n '^ARG INSTALL_TESSERACT=0$' "$DF" | cut -d: -f1)"
[[ -n "$fl" && -n "$tl" && -n "$purge_at" && "$f_at" -gt "$purge_at" && "$t_at" -gt "$purge_at" ]] \
  && pass "E both layers exist, after the cleanup purge (nothing they need is purged)" || fail "E layers / order (purge=$purge_at ffmpeg=$f_at tesseract=$t_at)"
grep -qF 'if [ "$INSTALL_FFMPEG" = "1" ]; then' <<<"$fl" && grep -qF 'apt-get install -y --no-install-recommends ffmpeg' <<<"$fl" \
  && grep -qF 'ffmpeg -version >/dev/null' <<<"$fl" && grep -qF 'ffprobe -version >/dev/null' <<<"$fl" && grep -qF 'rm -rf /var/lib/apt/lists/*' <<<"$fl" \
  && pass "E ffmpeg: skipped when off, Ubuntu's package, the build fails unless ffmpeg and ffprobe run" || fail "E ffmpeg layer"
grep -qx 'ARG TESSERACT_LANGUAGES=' <<<"$tl" && grep -qF 'if [ "$INSTALL_TESSERACT" = "1" ]; then' <<<"$tl" && grep -qF 'pkgs=(tesseract-ocr)' <<<"$tl" \
  && pass "E tesseract: skipped when off; tesseract-ocr, with English" || fail "E tesseract basics"
chk_at="$(grep -nF 'info="$(apt-cache show "$pkg" 2>/dev/null)"' <<<"$tl" | head -1 | cut -d: -f1)"
inst_at="$(grep -nF 'apt-get install -y --no-install-recommends "${pkgs[@]}"' <<<"$tl" | head -1 | cut -d: -f1)"
[[ -n "$chk_at" && -n "$inst_at" && "$chk_at" -lt "$inst_at" ]] && grep -qF 'for code in $TESSERACT_LANGUAGES; do' <<<"$tl" \
  && grep -qF "ERROR: tesseract-languages=\${code}: no \${pkg} package in Ubuntu's archive (sandbox.conf)." <<<"$tl" \
  && grep -qF 'pkg="tesseract-ocr-${code//_/-}"' <<<"$tl" && grep -qF '[ -z "$info" ]' <<<"$tl" \
  && pass "E each code becomes its Debian package name (chi_sim → tesseract-ocr-chi-sim: no _ in package names), checked by name before the install — a virtual name (no package) fails too — and a missing one is named (Review Focus 3)" || fail "E language check"
grep -qF 'tesseract --list-langs >/dev/null' <<<"$tl" && grep -qF 'rm -rf /var/lib/apt/lists/*' <<<"$tl" \
  && pass "E the build fails unless tesseract runs; apt's lists are dropped" || fail "E tesseract final check"
pl="$(awk '/^ARG INSTALL_POPPLER_UTILS=0$/{g=1} g{print} g && /^$/{exit}' "$DF")"
p_at="$(grep -n '^ARG INSTALL_POPPLER_UTILS=0$' "$DF" | cut -d: -f1)"
[[ -n "$pl" && -n "$p_at" && -n "$purge_at" && "$p_at" -gt "$purge_at" ]] && grep -qF 'if [ "$INSTALL_POPPLER_UTILS" = "1" ]; then' <<<"$pl" \
  && grep -qF 'apt-get install -y --no-install-recommends poppler-utils poppler-data' <<<"$pl" && grep -qF 'rm -rf /var/lib/apt/lists/*' <<<"$pl" \
  && pass "E poppler-utils: skipped when off, after the cleanup purge, and with poppler-data, which --no-install-recommends leaves out: without it pdftotext drops Chinese, Japanese and Korean text whose font the PDF does not embed" || fail "E poppler-utils layer (purge=$purge_at poppler=$p_at)"
grep -qF 'pdftotext -v' <<<"$pl" && grep -qF 'pdftoppm -v' <<<"$pl" && grep -qF 'test -d /usr/share/poppler/cMap' <<<"$pl" \
  && pass "E the build fails unless pdftotext and pdftoppm run and the code tables are there" || fail "E poppler-utils final check"

printf '\n%d failure(s)\n' "$fails"
exit "$fails"
