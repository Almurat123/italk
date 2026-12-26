#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
ROOT="$PWD"
BUILD_APP="$ROOT/build/dd-codex/Build/Products/Debug/iTalk Desktop.app"
# Never overwrite a running bundle. Build output is not an installation.
if pgrep -f "^$BUILD_APP/Contents/MacOS/iTalkDesktop( |$)" >/dev/null; then
  echo 'Quit iTalk Desktop running from the build directory before rebuilding.' >&2
  exit 1
fi
SIGNER="${ITALK_MAC_SIGN_IDENTITY:-}"
if [ -z "$SIGNER" ]; then
  SIGNER="$(security find-identity -v -p codesigning | awk '/Apple Development:/{print $2}')"
fi
if [ "$(printf '%s\n' "$SIGNER" | grep -c . || true)" != 1 ] || [ "$SIGNER" = '-' ]; then
  echo 'A unique Apple Development signing identity is required; set ITALK_MAC_SIGN_IDENTITY if necessary.' >&2
  exit 1
fi
INSTALL_APP="${ITALK_MAC_INSTALL_APP:-/Applications/iTalk Desktop.app}"
LOCK="$ROOT/build/dd-codex/.desktop-build-lock"
if ! mkdir "$LOCK" 2>/dev/null; then
  echo 'Another desktop packaging build is active.' >&2
  exit 1
fi
PACKAGE_STAGE=""
trap 'if [ -n "$PACKAGE_STAGE" ]; then rm -rf "$PACKAGE_STAGE"; fi; rmdir "$LOCK"' EXIT
xcodebuild -project apps/MacDesktop/iTalkDesktop.xcodeproj -scheme iTalkDesktop -destination 'platform=macOS,arch=arm64' -derivedDataPath build/dd-codex -clonedSourcePackagesDirPath build/dd-codex/SourcePackages -disableAutomaticPackageResolution -configuration Debug CODE_SIGNING_ALLOWED=NO build
# Sign a private copy, not the mutable Xcode build output. A later Xcode
# invocation must not be able to invalidate the signed release bundle.
PACKAGE_STAGE="$(mktemp -d "$ROOT/build/dd-codex/.desktop-package.XXXXXX")"
APP="$PACKAGE_STAGE/iTalk Desktop.app"
ditto "$BUILD_APP" "$APP"
RES="$APP/Contents/Resources"
mkdir -p "$APP/Contents/MacOS" "$RES/agent" "$RES/node/bin"
# The native Cua SDK is loaded by the signed iTalk process itself. Install the
# lockfile into the existing engine cache; do not run npm lifecycle scripts.
CUA="$ROOT/build/desktop-engines/cua-0.76.2-sdk"
mkdir -p "$CUA" "$APP/Contents/Frameworks" "$RES/CuaDriverLicenses"
cp apps/MacDesktop/CuaDriver/package.json apps/MacDesktop/CuaDriver/package-lock.json "$CUA/"
(cd "$CUA"; npm ci --ignore-scripts --no-audit --no-fund)
CUA_LIB="$CUA/node_modules/@trycua/cua-driver-darwin-arm64/libcua_driver_sdk.dylib"
printf '%s  %s\n' '56cfc2868ef0bfb4b00c8f3de91861fefe118491d6b937977aedf1bd79c479bc' "$CUA_LIB" | shasum -a 256 -c -
cp "$CUA_LIB" "$APP/Contents/Frameworks/"
cp apps/MacDesktop/CuaDriver/LICENSE apps/MacDesktop/CuaDriver/THIRD_PARTY_NOTICES.md "$RES/CuaDriverLicenses/"
cp apps/MacDesktop/Resources/desktop-model-manifest.json apps/MacDesktop/Resources/desktop-legacy-model-manifest.json apps/MacDesktop/Resources/desktop-expanded-model-manifest.json apps/MacDesktop/Resources/desktop-media-model-manifest.json apps/MacDesktop/Resources/desktop-gguf-model-manifest.json "$RES/"
for path in src bin skills node_modules package.json; do
  if [ -d "remote/agent/$path" ]; then
    mkdir -p "$RES/agent/$path"
    rsync -a --delete "remote/agent/$path/" "$RES/agent/$path/"
  else
    cp "remote/agent/$path" "$RES/agent/$path"
  fi
done
# Build the locked native Iroh bridge and bundle it with the Agent. The
# installer already copies agent/bin; no Rust toolchain is required at runtime.
CARGO="${CARGO:-$HOME/.cargo/bin/cargo}"
IROH_TARGET="${ITALK_IROH_TARGET_DIR:-$ROOT/build/dd-codex/iroh-native-target}"
CARGO_TARGET_DIR="$IROH_TARGET" "$CARGO" build --locked --manifest-path remote/agent/native/iroh/Cargo.toml
cp "$IROH_TARGET/debug/italk-iroh-bridge" "$RES/agent/bin/italk-iroh-bridge"
chmod 755 "$RES/agent/bin/italk-iroh-bridge"
codesign --force --sign "$SIGNER" "$RES/agent/bin/italk-iroh-bridge"
NODE="$(command -v node)"
"$NODE" -e 'const [a,b]=process.versions.node.split(".").map(Number);if(a<22||(a===22&&b<13))process.exit(1)'
cp -L "$NODE" "$RES/node/bin/node"
chmod +x "$RES/node/bin/node"
cp apps/iOS/Assets.xcassets/OrbIconCircle.imageset/OrbIconCircle.png "$RES/"
ICONSET="$ROOT/build/dd-codex/desktop-qa/iTalk.iconset"
mkdir -p "$ICONSET"
# Use the full-bleed square app icon, not the circular in-app avatar.
ICON_SOURCE="apps/iOS/Assets.xcassets/AppIcon.appiconset/AppIcon.png"
for size in 16 32 128 256 512; do
  sips -z "$size" "$size" "$ICON_SOURCE" --out "$ICONSET/icon_${size}x${size}.png" >/dev/null
  doubled=$((size*2))
  sips -z "$doubled" "$doubled" "$ICON_SOURCE" --out "$ICONSET/icon_${size}x${size}@2x.png" >/dev/null
done
iconutil -c icns "$ICONSET" -o "$RES/iTalk.icns"
# Xcode's generated plist can omit CFBundleIconFile even with the build
# setting present. Register the packaged icon explicitly before signing.
PLIST="$APP/Contents/Info.plist"
# Xcode's generated plist can omit unknown or newly introduced privacy keys.
# Validate the final signed bundle's declarations rather than assuming the
# target settings were propagated. These are descriptions, not TCC grants.
python3 - "$PLIST" <<'PY'
import plistlib, sys
from pathlib import Path
p=Path(sys.argv[1]); info=plistlib.loads(p.read_bytes())
declared={
    'NSScreenCaptureUsageDescription':'iTalk 在你授权的电脑操作中捕获屏幕或窗口，以在 Mac 本地理解界面并验证操作结果。',
    'NSLocalNetworkUsageDescription':'iTalk 使用局域网与已配对的个人设备通信。',
    'NSBluetoothAlwaysUsageDescription':'iTalk 仅在你请求时发现附近的低功耗蓝牙设备。',
    'NSCameraUsageDescription':'仅在你主动使用相机功能时获取画面。',
    'NSAudioCaptureUsageDescription':'仅在你主动开启系统音频捕获功能时捕获系统音频。',
}
for key,value in declared.items(): info.setdefault(key,value)
services=info.setdefault('NSBonjourServices',[])
assert isinstance(services,list)
if '_italk-agent._tcp' not in services: services.append('_italk-agent._tcp')
required=[*declared,'NSMicrophoneUsageDescription','NSSpeechRecognitionUsageDescription','NSCalendarsFullAccessUsageDescription','NSRemindersFullAccessUsageDescription','NSContactsUsageDescription','NSLocationUsageDescription','NSPhotoLibraryUsageDescription','NSPhotoLibraryAddUsageDescription']
assert all(isinstance(info.get(k),str) and info[k].strip() for k in required), 'Missing privacy usage description'
p.write_bytes(plistlib.dumps(info,fmt=plistlib.FMT_XML))
print('PRIVACY_DECLARATIONS_OK',len(required))
PY
/usr/libexec/PlistBuddy -c 'Set :CFBundleIconFile iTalk.icns' "$PLIST" 2>/dev/null || /usr/libexec/PlistBuddy -c 'Add :CFBundleIconFile string iTalk.icns' "$PLIST"
test "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIconFile' "$PLIST")" = iTalk.icns
# The upstream static ONNX xcframework contains two circular compatibility
# symlinks. Xcode copies them into the generated bundle; remove only these
# known-invalid entries, leaving the package checkout and binary unchanged.
for bad in "$APP/Contents/Frameworks/onnxruntime.framework/Versions/A/A" "$APP/Contents/Frameworks/onnxruntime.framework/Versions/A/Resources/Resources"; do
  if [ -L "$bad" ]; then rm "$bad"; fi
done
# Package the pinned default voice only if all files have been verified.
if VOICE_DIR="$(python3 tools/manifest/prepare_desktop_voice.py --check 2>/dev/null)"; then
  mkdir -p "$RES/DefaultVoice"
  rsync -a --delete "$VOICE_DIR/" "$RES/DefaultVoice/"
else
  printf '%s\n' 'Default voice cache incomplete; model center download remains available.' >&2
fi
# Upstream release is pinned and checked against its published asset digest.
ENGINE="$ROOT/build/desktop-engines/sd-d813f43"
if [ ! -f "$ENGINE/release.zip" ]; then
  mkdir -p "$ENGINE"
  curl -fL --retry 2 --connect-timeout 10 "https://github.com/leejet/stable-diffusion.cpp/releases/download/master-1231-d813f43/sd-master-d813f43-bin-Darwin-macOS-26.7.3-arm64.zip" -o "$ENGINE/release.zip"
fi
printf '%s  %s\n' '1c86c0fdba77c5defd6f0c10bd995e9ef08f5d1742b039132417f24ac18315d6' "$ENGINE/release.zip" | shasum -a 256 -c -
HELPER="$APP/Contents/Helpers/StableDiffusion"
mkdir -p "$HELPER" "$RES/StableDiffusionLicenses"
unzip -oq "$ENGINE/release.zip" sd-cli libstable-diffusion.dylib -d "$HELPER"
unzip -oq "$ENGINE/release.zip" '*.txt' -d "$RES/StableDiffusionLicenses"
codesign --force --sign - "$HELPER/libstable-diffusion.dylib"
codesign --force --sign - "$HELPER/sd-cli"
LLAMA="$ROOT/build/desktop-engines/llama-b13171"
mkdir -p "$LLAMA"
if [ ! -f "$LLAMA/release.tar.gz" ]; then
  curl -fL --retry 2 --connect-timeout 10 "https://github.com/ggml-org/llama.cpp/releases/download/b13171/llama-b13171-bin-macos-arm64.tar.gz" -o "$LLAMA/release.tar.gz"
fi
printf '%s  %s\n' '2aabc6be47f7287c30c734c6af2118a765b8e1db17bde84af3a34c134561d84b' "$LLAMA/release.tar.gz" | shasum -a 256 -c -
tar -xzf "$LLAMA/release.tar.gz" -C "$LLAMA"
LH="$APP/Contents/Helpers/Llama"
mkdir -p "$LH"
rsync -a "$LLAMA/llama-b13171/"lib*.dylib "$LLAMA/llama-b13171/llama-server" "$LLAMA/llama-b13171/llama-quantize" "$LLAMA/llama-b13171/LICENSE" "$LH/"
find "$LH" -type f \( -name '*.dylib' -o -name 'llama-server' -o -name 'llama-quantize' \) -exec codesign --force --sign - {} \;
codesign --force --deep --sign - "$APP"
codesign --force --sign "$SIGNER" "$APP/Contents/Frameworks/libcua_driver_sdk.dylib"
codesign --force --sign "$SIGNER" "$RES/agent/bin/italk-iroh-bridge"
# A consistent development identity keeps the app's TCC designated
# requirement stable across rebuilds. Never publish an ad-hoc fallback.
codesign --force --sign "$SIGNER" "$APP"
codesign --verify --deep --strict "$APP"
codesign -dv --verbose=2 "$APP" 2>&1 | grep '^Authority=Apple Development:' >/dev/null
DEST="$ROOT/build/dd-codex/desktop-release/iTalk Desktop.app"
if [ "${1:-}" = '--install' ]; then DEST="$INSTALL_APP"; fi
if pgrep -f "^$DEST/Contents/MacOS/iTalkDesktop( |$)" >/dev/null; then
  echo 'Quit the target iTalk Desktop before replacing it.' >&2
  exit 1
fi
mkdir -p "$(dirname "$DEST")"
STAGE="$(mktemp -d "$(dirname "$DEST")/.italk-stage.XXXXXX")"
ditto "$APP" "$STAGE/iTalk Desktop.app"
codesign --verify --deep --strict "$STAGE/iTalk Desktop.app"
if [ -e "$DEST" ]; then mv "$DEST" "$STAGE/previous.app"; fi
if ! mv "$STAGE/iTalk Desktop.app" "$DEST" || ! codesign --verify --deep --strict "$DEST"; then
  if [ -e "$DEST" ]; then mv "$DEST" "$STAGE/failed.app"; fi
  if [ -e "$STAGE/previous.app" ]; then mv "$STAGE/previous.app" "$DEST"; fi
  echo "Release failed; diagnostic staging kept at $STAGE" >&2
  exit 1
fi
if [ -e "$STAGE/previous.app" ]; then rm -rf "$STAGE/previous.app"; fi
rmdir "$STAGE"
if [ "$DEST" = "$INSTALL_APP" ]; then
  LSREGISTER="/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"
  # Xcode can register the unsigned build product. Ensure the installed,
  # verified app wins system lookup rather than a mutable development copy.
  for candidate in "$BUILD_APP" "$ROOT/build/dd-codex/desktop-release/iTalk Desktop.app"; do
    if [ "$candidate" != "$DEST" ] && [ -d "$candidate" ]; then
      "$LSREGISTER" -u "$candidate" || true
    fi
  done
  # ditto preserves the bundle directory timestamp; refresh it before
  # registration so IconServices sees updated application resources.
  touch "$DEST"
  "$LSREGISTER" -f "$DEST"
fi
printf 'VERIFIED RELEASE %s\n' "$DEST"
