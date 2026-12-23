#!/usr/bin/env bash
# Builds Clonewell and launches the real .app bundle.
#
#   ./script/build_and_run.sh [--release] [--no-build] [-- <app arguments>]
#
#   --release    Build the Release configuration (default: Debug).
#   --no-build   Launch the last build.
#   Debug-only app arguments: -ClonewellFixtures (run on generated disk images),
#   -ClonewellSample (sample data for screenshots).
#
# DerivedData lives outside the SMB drive: a DerivedData folder on it breaks code signing.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"
CONFIG=Debug
BUILD=1
APP_ARGS=()
while [[ $# -gt 0 ]]; do
  case "$1" in
    --release) CONFIG=Release ;;
    --no-build) BUILD=0 ;;
    --) shift; APP_ARGS=("$@"); break ;;
    -h|--help) sed -n '2,12p' "$0"; exit 0 ;;
    *) echo "Unknown option: $1" >&2; exit 2 ;;
  esac
  shift
done
DERIVED="$HOME/Library/Developer/Xcode/DerivedData/Clonewell-local"
APP="$DERIVED/Build/Products/$CONFIG/Clonewell.app"
mkdir -p build
if [[ $BUILD -eq 1 ]]; then
  if [[ project.yml -nt Clonewell.xcodeproj/project.pbxproj ]]; then xcodegen generate --quiet; fi
  CMD=(xcodebuild -project Clonewell.xcodeproj -scheme Clonewell -configuration "$CONFIG" -derivedDataPath "$DERIVED"
       -destination 'platform=macOS,arch=arm64' -allowProvisioningUpdates build)
  if [[ -x "$SLOT" ]]; then CMD=("$SLOT" Clonewell -- "${CMD[@]}"); fi
  if ! "${CMD[@]}" > build/last-build.log 2>&1; then
    grep -E "error:|\*\* BUILD" build/last-build.log | tail -30
    echo "Build failed; full log: build/last-build.log" >&2
    exit 1
  fi
  echo "Built $CONFIG."
fi
[[ -d "$APP" ]] || { echo "No app at $APP. Build first." >&2; exit 1; }
pkill -f "$APP/Contents/MacOS/Clonewell" 2>/dev/null || true
/usr/bin/open -n "$APP" --args "${APP_ARGS[@]+"${APP_ARGS[@]}"}"
echo "Launched $APP"
