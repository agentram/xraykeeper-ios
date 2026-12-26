#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/../.."
repo="$PWD"
xcrun --sdk iphoneos --show-sdk-path >/dev/null
xcrun --sdk iphonesimulator --show-sdk-path >/dev/null
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
export GOBIN="$work"
export PATH="$work:$PATH"
# Work in a temporary module so the build never changes the source tree.
mkdir "$work/source"
cp go.mod go.sum "$work/source/"
ln -s "$repo/mobile" "$repo/internal" "$work/source/"
cd "$work/source"
export GOWORK=off
if [[ "${1:-}" == "--audit-only" ]]; then
    go install golang.org/x/vuln/cmd/govulncheck@v1.11.0
    for sdk in iphoneos iphonesimulator; do
        clang="$(xcrun --sdk "$sdk" --find clang)"
        sysroot="$(xcrun --sdk "$sdk" --show-sdk-path)"
        if [[ "$sdk" == iphoneos ]]; then
            minimum="-miphoneos-version-min=16.0"
        else
            minimum="-mios-simulator-version-min=16.0"
        fi
        flags="-isysroot $sysroot $minimum -arch arm64"
        GOOS=ios GOARCH=arm64 CGO_ENABLED=1 CC="$clang" \
            CGO_CFLAGS="$flags" CGO_LDFLAGS="$flags" \
            govulncheck ./mobile/androidbridge
    done
    exit
fi
go install golang.org/x/mobile/cmd/gomobile golang.org/x/mobile/cmd/gobind
mkdir -p "$repo/apps/ios/Frameworks"
GOOS=ios GOARCH=arm64 CGO_ENABLED=1 python3 "$repo/apps/ios/third_party_notices.py" \
    --out "$repo/apps/ios/App/ThirdPartyNotices.txt" ./mobile/androidbridge
go list golang.org/x/mobile/bind >/dev/null
gomobile bind -target=ios/arm64,iossimulator/arm64 -iosversion=16.0 -trimpath \
    -ldflags="-s -w -checklinkname=0" -o "$work/MobileCore.xcframework" ./mobile/androidbridge
rm -rf "$repo/apps/ios/Frameworks/MobileCore.xcframework"
mv "$work/MobileCore.xcframework" "$repo/apps/ios/Frameworks"
