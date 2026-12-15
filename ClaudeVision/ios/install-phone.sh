#!/bin/bash
# Build VisionClaude and install it on a paired iPhone (same flow Claude Code used).
# Usage:
#   ./install-phone.sh           # build + install + launch
#   ./install-phone.sh --no-launch
#   DEVICE_ID=… TEAM_ID=… BUNDLE_ID=… ./install-phone.sh
set -euo pipefail

ROOT="$(cd "$(dirname "$0")" && pwd)"
cd "$ROOT"

LAUNCH=1
for arg in "$@"; do
  case "$arg" in
    --no-launch) LAUNCH=0 ;;
    -h|--help)
      sed -n '2,8p' "$0"
      exit 0
      ;;
  esac
done

# Local overrides (gitignored): TEAM_ID, BUNDLE_ID, DEVICE_ID
if [[ -f "$ROOT/phone.env" ]]; then
  # shellcheck disable=SC1091
  source "$ROOT/phone.env"
fi

TEAM_ID="${TEAM_ID:-}"
BUNDLE_ID="${BUNDLE_ID:-com.claudevision.app}"
if [[ -z "$TEAM_ID" ]]; then
  echo "Set TEAM_ID (your Apple Developer team) in phone.env or the environment." >&2
  exit 1
fi
DERIVED="${DERIVED:-$ROOT/build/DerivedData}"
APP="$DERIVED/Build/Products/Debug-iphoneos/ClaudeVision.app"

pick_device() {
  if [[ -n "${DEVICE_ID:-}" ]]; then
    echo "$DEVICE_ID"
    return
  fi
  # Prefer a paired, available iPhone.
  local line id
  line="$(xcrun devicectl list devices 2>/dev/null | grep -i 'iPhone' | grep -i 'available' | head -1 || true)"
  if [[ -z "$line" ]]; then
    echo "No available iPhone found. Unlock it, keep it awake, and check: xcrun devicectl list devices" >&2
    exit 1
  fi
  id="$(echo "$line" | grep -Eo '[0-9A-F]{8}-[0-9A-F]{4}-[0-9A-F]{4}-[0-9A-F]{4}-[0-9A-F]{12}' | head -1)"
  if [[ -z "$id" ]]; then
    echo "Could not parse device id from: $line" >&2
    exit 1
  fi
  echo "$id"
}

echo "→ Generating Xcode project"
command -v xcodegen >/dev/null || { echo "Install xcodegen: brew install xcodegen" >&2; exit 1; }
xcodegen generate >/dev/null

DEVICE_ID="$(pick_device)"
echo "→ Device $DEVICE_ID"
echo "→ Team $TEAM_ID · bundle $BUNDLE_ID"

echo "→ Building"
rm -rf "$DERIVED"
xcodebuild \
  -project ClaudeVision.xcodeproj \
  -scheme ClaudeVision \
  -configuration Debug \
  -destination "generic/platform=iOS" \
  -derivedDataPath "$DERIVED" \
  -allowProvisioningUpdates \
  DEVELOPMENT_TEAM="$TEAM_ID" \
  PRODUCT_BUNDLE_IDENTIFIER="$BUNDLE_ID" \
  build

[[ -d "$APP" ]] || { echo "Build produced no app at $APP" >&2; exit 1; }

echo "→ Installing (unlock the phone if this fails)"
xcrun devicectl device install app --device "$DEVICE_ID" "$APP"

if [[ "$LAUNCH" -eq 1 ]]; then
  echo "→ Launching $BUNDLE_ID"
  xcrun devicectl device process launch \
    --terminate-existing \
    --device "$DEVICE_ID" \
    "$BUNDLE_ID" >/dev/null || echo "Install OK; open the app on the phone if launch failed (device locked?)."
fi

echo "✓ VisionClaude updated on the phone"
echo "  Say: Hey Jarvis, ask my bot …  (after Existing Grok Bot is configured)"
