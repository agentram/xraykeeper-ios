#!/usr/bin/env bash
# Build XrayKeeper Tunnel with your signing team and install it on an iPhone connected
# to this Mac. Usage: scripts/install_device.sh TEAM_ID [DEVICE_ID]
#
# Needs a paid Apple Developer Program team: the Packet Tunnel (Network
# Extensions) capability is not available to a free Personal Team. Sign in to
# that account once in Xcode > Settings > Accounts; the script never asks for
# Apple credentials. Xcode creates the App IDs, registers the iPhone and makes
# the development profiles on the first run (automatic signing).
# If Xcode reports that the App ID is not available, choose your own, for
# example BUNDLE_ID=com.example.xraykeeper scripts/install_device.sh TEAM_ID.
set -euo pipefail

if [[ -n "${BUNDLE_ID:-}" && ! "$BUNDLE_ID" =~ ^[A-Za-z0-9-]+(\.[A-Za-z0-9-]+)+$ ]]; then
  echo "BUNDLE_ID must look like com.example.xraykeeper" >&2
  exit 2
fi
if [[ $# -lt 1 || $# -gt 2 || ! "$1" =~ ^[A-Z0-9]{10}$ ]]; then
  echo "Usage: $0 TEAM_ID [DEVICE_ID]" >&2
  echo "TEAM_ID is the 10-character team ID from developer.apple.com > Account > Membership details." >&2
  exit 2
fi
team="$1"
root="$(cd "$(dirname "$0")/.." && pwd)"
cd "$root"
ios="$root/.build/core/apps/ios"
step() { printf '\n==> %s\n' "$*"; }

devices_json="$(mktemp "${TMPDIR:-/tmp}/xraykeeper-devices.XXXXXXXX")"
trap 'rm -f -- "$devices_json"' EXIT
xcrun devicectl list devices --json-output "$devices_json" >/dev/null
device="${2:-$(python3 - "$devices_json" <<'PY'
import json, sys
devices = json.load(open(sys.argv[1]))["result"]["devices"]
phones = [d for d in devices
          if d.get("hardwareProperties", {}).get("platform") == "iOS"
          and d.get("hardwareProperties", {}).get("reality") == "physical"
          and d.get("connectionProperties", {}).get("pairingState") == "paired"]
print(phones[0]["identifier"] if len(phones) == 1 else "")
PY
)}"
if [[ -z "$device" ]]; then
  echo "Connect one iPhone with a cable, unlock it and tap Trust, or pass its identifier:" >&2
  xcrun devicectl list devices 2>&1 | grep -v simulated >&2 || true
  exit 1
fi

step "Prepare the pinned XrayKeeper source"
python3 scripts/prepare_core.py

step "Build Xray for iOS"
"$ios/build-core.sh"

step "Generate the iOS project"
(cd "$ios" && xcodegen generate)

step "Build and sign for team $team"
(cd "$ios" && xcodebuild -project XrayKeeperTunnel.xcodeproj -scheme XrayKeeperTunnel -configuration Release \
  -destination 'generic/platform=iOS' -derivedDataPath DerivedData-device \
  -allowProvisioningUpdates -allowProvisioningDeviceRegistration \
  DEVELOPMENT_TEAM="$team" CODE_SIGN_STYLE=Automatic ${BUNDLE_ID:+XRAYKEEPER_BUNDLE_ID="$BUNDLE_ID"} build)

app="$ios/DerivedData-device/Build/Products/Release-iphoneos/XrayKeeperTunnel.app"
step "Install on $device"
xcrun devicectl device install app --device "$device" "$app"

step "Installed XrayKeeper Tunnel $(cat "$root/.build/core/APP_VERSION"). Open it on the iPhone."
