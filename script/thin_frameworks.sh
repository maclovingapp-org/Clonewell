#!/usr/bin/env bash
# Build phase: Clonewell is Apple silicon only, but Sparkle's Swift package embeds a Universal framework.
# Removes every non-arm64 slice from the embedded frameworks and re-signs what changed, inside out.
# The Developer ID export signs everything again; this keeps the build and the archive valid until then.
set -euo pipefail

FRAMEWORKS="$TARGET_BUILD_DIR/$FRAMEWORKS_FOLDER_PATH"
[[ -d "$FRAMEWORKS" ]] || exit 0
IDENTITY="${EXPANDED_CODE_SIGN_IDENTITY:--}"

sign() {
  codesign --force --sign "$IDENTITY" --options runtime \
    --preserve-metadata=identifier,entitlements,flags "$1"
}

for framework in "$FRAMEWORKS"/*.framework; do
  [[ -d "$framework" ]] || continue
  thinned=0
  while IFS= read -r -d '' file; do
    archs="$(lipo -archs "$file" 2>/dev/null)" || continue
    [[ "$archs" == "arm64" ]] && continue
    [[ " $archs " == *" arm64 "* ]] || { echo "error: $file has no arm64 slice ($archs)" >&2; exit 1; }
    lipo "$file" -thin arm64 -output "$file"
    thinned=1
  done < <(find "$framework/" -type f -print0)
  [[ $thinned -eq 1 ]] || continue

  echo "Thinned $(basename "$framework") to arm64"
  version="$(cd "$framework/Versions/Current" && pwd -P)"
  for bundle in "$version"/XPCServices/*.xpc "$version"/*.app; do
    [[ -d "$bundle" ]] && sign "$bundle"
  done
  for tool in "$version"/*; do
    [[ -f "$tool" && -x "$tool" && "$(basename "$tool")" != "$(basename "$framework" .framework)" ]] && sign "$tool"
  done
  sign "$framework"
done
