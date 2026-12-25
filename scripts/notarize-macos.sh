#!/usr/bin/env bash
# Notarize a Developer ID signed app, staple the ticket, and zip it for release.
# Usage: notarize-macos.sh <app> <output.zip>
# Needs an App Store Connect API key: ASC_KEY_ID, ASC_ISSUER_ID, and ASC_KEY_PATH (path to the .p8).
set -euo pipefail

APP="${1:?usage: notarize-macos.sh <app> <output.zip>}"
ZIP="${2:?usage: notarize-macos.sh <app> <output.zip>}"
AUTH=(
  --key "${ASC_KEY_PATH:?Set ASC_KEY_PATH}"
  --key-id "${ASC_KEY_ID:?Set ASC_KEY_ID}"
  --issuer "${ASC_ISSUER_ID:?Set ASC_ISSUER_ID}"
)

WORK_DIR="$(mktemp -d)"
trap 'rm -rf "$WORK_DIR"' EXIT

ditto -c -k --sequesterRsrc --keepParent "$APP" "$WORK_DIR/upload.zip"
echo "Submitting $(basename "$APP") to Apple..."
xcrun notarytool submit "$WORK_DIR/upload.zip" "${AUTH[@]}" --wait --timeout 30m --output-format json > "$WORK_DIR/result.json" || true

STATUS="$(plutil -extract status raw -o - "$WORK_DIR/result.json" 2>/dev/null || true)"
if [ "$STATUS" != "Accepted" ]; then
  echo "Notarization failed (status: ${STATUS:-unknown})" >&2
  cat "$WORK_DIR/result.json" >&2
  ID="$(plutil -extract id raw -o - "$WORK_DIR/result.json" 2>/dev/null || true)"
  [ -z "$ID" ] || xcrun notarytool log "$ID" "${AUTH[@]}" >&2 || true
  exit 1
fi

xcrun stapler staple "$APP"
xcrun stapler validate "$APP"
spctl --assess --type execute --verbose=2 "$APP"

mkdir -p "$(dirname "$ZIP")"
rm -f "$ZIP"
ditto -c -k --sequesterRsrc --keepParent "$APP" "$ZIP"
echo "Notarized: $ZIP"
