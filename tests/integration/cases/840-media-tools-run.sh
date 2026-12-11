#!/usr/bin/env bash
# summary:  ffmpeg=ON and tesseract=ON with deu,lat: ffmpeg encodes a tone ffprobe reads back; tesseract lists its languages and reads a fixture image's words
# tags:     packages slow
# requires: docker launcher netadmin
# image:    services
# timeout:  600
#
# WHAT IS PROVEN, against the real image the `services` variant builds with
# ffmpeg=ON tesseract=ON tesseract-languages=deu,lat,chi_sim, in RESTRICTED mode, in the
# agent's NON-login shell:
#   1. ffmpeg generates and encodes a one-second 440 Hz tone, and ffprobe reads
#      its duration back (ffmpeg's lavfi filters, its encoders, ffprobe);
#   2. `tesseract --list-langs` lists eng and osd (tesseract-ocr's own) and the
#      configured deu, lat and chi_sim — one pack each, chi_sim's being
#      tesseract-ocr-chi-sim, as Debian names allow no `_`;
#   3. tesseract reads the words of tests/integration/fixtures/ocr-hello.png
#      ("HELLO SANDBOX", DejaVu Sans on white).
#
# The hermetic half is tests/test-media-tools.sh (keys, build args, layer shape).
#
# Mutations 840-842 demonstrate this case failing.
set -uo pipefail
. "$(dirname "${BASH_SOURCE[0]}")/../lib.sh"
fixtures="$(cd "$(dirname "${BASH_SOURCE[0]}")/../fixtures" && pwd)"

launcher_up restricted || it_finish
d="$(agent_exec "$IT_CID" 'mktemp -d' 2>&1)"
[[ "$d" == /* ]] || { fail "mktemp in the container: $d"; it_finish; }

# ── 1. ffmpeg encodes, ffprobe reads back ─────────────────────────────────────
dur="$(agent_exec "$IT_CID" "ffmpeg -hide_banner -loglevel error -f lavfi -i sine=frequency=440:duration=1 -y '$d/t.wav' && ffprobe -v error -show_entries format=duration -of csv=p=0 '$d/t.wav'" 2>&1)"
[[ "$dur" == 1.0* ]] && pass "ffmpeg encodes a 1 s tone and ffprobe reads back its duration ($dur s)" \
  || fail "ffmpeg/ffprobe: '$dur'"

# ── 2. The languages ──────────────────────────────────────────────────────────
langs="$(agent_exec "$IT_CID" 'tesseract --list-langs 2>/dev/null' 2>&1)"
missing=""; for l in eng osd deu lat chi_sim; do grep -qx "$l" <<<"$langs" || missing="$missing $l"; done
[[ -z "$missing" ]] && pass "tesseract lists eng, osd and the configured deu, lat and chi_sim" || fail "tesseract --list-langs lacks:$missing (got: $(tr '\n' ' ' <<<"$langs"))"

# ── 3. OCR ────────────────────────────────────────────────────────────────────
tar -C "$fixtures" -cf - ocr-hello.png | docker exec -i -u "$IT_LAUNCH_UID:$IT_LAUNCH_GID" "$IT_CID" tar -C "$d" -xf -
txt="$(agent_exec "$IT_CID" "tesseract '$d/ocr-hello.png' stdout 2>/dev/null" 2>&1)"
[[ "$txt" == *HELLO* && "$txt" == *SANDBOX* ]] && pass "tesseract reads the fixture image's words (HELLO SANDBOX)" \
  || fail "tesseract OCR of the fixture: '$txt'"

it_finish
