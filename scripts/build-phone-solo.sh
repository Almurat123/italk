#!/bin/bash
# IT-1222-SOLO (apps/iOS/PhoneControl.swift). No changes to the main Xcode project.
set -euo pipefail
cd "$(dirname "$0")/.."
case "${1:-Debug}" in
  Debug|Release) configuration="${1:-Debug}" ;;
  *) echo "Usage: $0 [Debug|Release] [Xcode build settings...]" >&2; exit 2 ;;
esac
if (( $# > 0 )); then shift; fi
df -h /
if (( $(df -k / | awk 'NR==2 {print $4}') < 20971520 )); then
  echo 'At least 20 GiB of free space is required.' >&2
  exit 1
fi
node scripts/prepare-phone-native.mjs
kit=build/dd-codex/SourcePackages/artifacts/mobile-dive-ca2f037f1
xcrun --sdk iphoneos swiftc -swift-version 5 -target arm64-apple-ios27.0 \
  -sdk "$(xcrun --sdk iphoneos --show-sdk-path)" -D DIVE_FLIGHT -parse-as-library \
  -module-name PhoneKit -I "$kit/include" "$kit"/swift/*.swift apps/PhoneKit/PhoneKit.swift \
  -emit-library -static -emit-module -emit-module-path "$kit/include/PhoneKit.swiftmodule" \
  -o "$kit/include/libPhoneKit.a"
node scripts/phone-project.mjs
xcodebuild -project iTalkPhone.xcodeproj -scheme iTalk -configuration "$configuration" \
  -destination 'generic/platform=iOS' -derivedDataPath build/dd-codex \
  -disableAutomaticPackageResolution -allowProvisioningUpdates ONLY_ACTIVE_ARCH=YES ARCHS=arm64 "$@" build
app="build/dd-codex/Build/Products/$configuration-iphoneos/iTalk.app"
route="$app/PlugIns/iTalkRoute.appex"
test -f "$app/Notices.txt"
test -x "$route/iTalkRoute"
test "$(plutil -extract NSExtension.NSExtensionPointIdentifier raw "$route/Info.plist")" = com.apple.networkextension.packet-tunnel
test "$(plutil -extract CFBundleIdentifier raw "$route/Info.plist")" = "$(plutil -extract CFBundleIdentifier raw "$app/Info.plist").route"
binaries=("$app/iTalk" "$route/iTalkRoute")
for dylib in "$app/iTalk.debug.dylib" "$route/iTalkRoute.debug.dylib"; do
  if [[ -f "$dylib" ]]; then binaries+=("$dylib"); fi
done
links=$(otool -L "${binaries[@]}")
if [[ $links == *XCTest* || $links == *XCUIAutomation* || $links != *ScreenCaptureKit* ]]; then
  echo "Unexpected phone framework linkage" >&2
  exit 1
fi
if [[ " $* " != *" CODE_SIGNING_ALLOWED=NO "* ]]; then
  codesign --verify --deep --strict "$app"
  for bundle in "$app" "$route"; do
    codesign -d --entitlements - --xml "$bundle" 2>/dev/null | plutil -convert json -o - - |
      node -e "if(!JSON.parse(require('fs').readFileSync(0,'utf8'))['com.apple.developer.networking.networkextension']?.includes('packet-tunnel-provider')) process.exit(1)"
  done
fi
echo "$configuration embedded route: $app"
