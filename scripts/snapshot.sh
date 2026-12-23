#!/bin/zsh
# Draws the panel, Settings pages, HUD and effects editor to PNGs in a folder, using a pretend sound system.
# Nothing is shown on screen and the Mac's sound is never touched. Runs only if the build succeeded.
# Usage: scripts/snapshot.sh [folder] [panel|sizes|settings|hud|effects|<settings page>]
set -euo pipefail
cd "$(dirname "$0")/.."
OUT=${1:-/tmp/gsd-snap}
nice -n 15 swift build -j "${BUILD_JOBS:-2}" --product MacApp
BIN="$(swift build --show-bin-path)/MacApp"
rm -rf "$OUT"
if [ -n "${2:-}" ]; then "$BIN" -SnapshotTo "$OUT" -Only "$2"; else "$BIN" -SnapshotTo "$OUT"; fi
ls "$OUT"
