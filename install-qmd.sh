#!/usr/bin/env bash
# install-qmd.sh — the qmd layer's npm install, run by the Dockerfile as root.
#
# qmd's node-llama-cpp needs `stdout-update@^4.0.1`, and 4.1.1 (2026-12-22) was
# published with its code in dist/ while its package.json still names lib/, so
# importing it always fails and so does node-llama-cpp's install script (bugs
# review BLD-15). Only on that failure, qmd is installed again without install
# scripts, stdout-update is put back to 4.0.1 inside it, and the scripts are
# run. The plain install comes first, so this stops running by itself once a
# mended release is out; any other failure fails the build as it is.
set -euo pipefail

log="$(mktemp)"
trap 'rm -f "$log"' EXIT

if npm install -g @tobilu/qmd 2>&1 | tee "$log"; then exit 0; fi

grep -q 'stdout-update/lib/index\.js' "$log" || exit 1

echo "WARNING: qmd's dependency stdout-update is broken as published; installing qmd with stdout-update 4.0.1 instead." >&2
npm install -g --ignore-scripts @tobilu/qmd
root="$(npm root -g)"
cd "$root/@tobilu/qmd"
npm install --no-save --no-package-lock --omit=dev --ignore-scripts stdout-update@4.0.1
npm rebuild
# npm rebuild's status is not enough to say the module loads.
cd node_modules/node-llama-cpp
node -e 'import("node-llama-cpp").catch(e => { console.error(e); process.exit(1); })'
