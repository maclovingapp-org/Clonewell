#!/usr/bin/env bash
# Runs Clonewell's tests: the core engine on real APFS disk images it creates (no admin rights,
# never a real disk), the service, schedules and stores. Then builds the app to catch interface errors.
#
#   ./script/test.sh            core tests and an app build
#   ./script/test.sh --core     core tests only
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"
SCRATCH="$HOME/Library/Developer/Xcode/DerivedData/Clonewell-local/spm"
run() { if [[ -x "$SLOT" ]]; then "$SLOT" Clonewell -- "$@"; else "$@"; fi; }
run swift test --scratch-path "$SCRATCH"
if [[ "${1:-}" != "--core" ]]; then
  run xcodebuild -project Clonewell.xcodeproj -scheme Clonewell -configuration Debug \
    -derivedDataPath "$HOME/Library/Developer/Xcode/DerivedData/Clonewell-local" \
    -destination 'platform=macOS,arch=arm64' -allowProvisioningUpdates build -quiet
  echo "App build passed."
fi
