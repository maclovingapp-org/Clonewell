#!/usr/bin/env bash
# Renders every main surface with sample data, offscreen, in light and dark (Debug build).
# The app is opened in the background (-g) and never takes focus.
#   ./script/snapshots.sh <output-folder>
set -euo pipefail
OUT="${1:?usage: snapshots.sh <output-folder>}"
APP="$HOME/Library/Developer/Xcode/DerivedData/Clonewell-local/Build/Products/Debug/Clonewell.app"
mkdir -p "$OUT"
# The app renders into a local temporary folder: writing to a network or removable volume would
# make macOS ask for permission. The shell copies the images over afterwards.
TMP="$(mktemp -d)"
open -g -n "$APP" --args -ClonewellSample -ClonewellSnapshots "$TMP" -ApplePersistenceIgnoreState YES
for _ in $(seq 1 120); do
  sleep 1
  [[ -f "$TMP/16-menu-bar-mark.png" ]] && break
done
sleep 1
cp "$TMP"/*.png "$OUT"/
rm -rf "$TMP"
ls "$OUT" | wc -l | xargs echo "images:"
