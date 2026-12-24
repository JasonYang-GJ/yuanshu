#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
BUILD_DIR="$ROOT_DIR/build"
MODULES_DIR="$BUILD_DIR/modules"
APP_BUNDLE="$BUILD_DIR/Yuanshu.app"
CONTENTS_DIR="$APP_BUNDLE/Contents"
MACOS_DIR="$CONTENTS_DIR/MacOS"
FRAMEWORKS_DIR="$CONTENTS_DIR/Frameworks"
RESOURCES_DIR="$CONTENTS_DIR/Resources"

cd "$ROOT_DIR"
mkdir -p "$MODULES_DIR"

echo "[1/3] Compiling YuanshuCore (Swift 6 arm64)..."
swiftc -swift-version 6 \
  -target arm64-apple-macosx14.0 \
  -emit-library -emit-module \
  -module-name YuanshuCore \
  -emit-module-path "$MODULES_DIR/YuanshuCore.swiftmodule" \
  -o "$MODULES_DIR/libYuanshuCore.dylib" \
  -Xlinker -install_name -Xlinker @rpath/libYuanshuCore.dylib \
  -framework AppKit \
  -framework ApplicationServices \
  -framework AVFoundation \
  -framework CoreGraphics \
  -framework ScreenCaptureKit \
  -framework Security \
  -framework ImageIO \
  -framework UniformTypeIdentifiers \
  Sources/YuanshuCore/Agent/*.swift \
  Sources/YuanshuCore/System/*.swift \
  Sources/YuanshuCore/Voice/*.swift

echo "[2/3] Compiling YuanshuApp (Swift 6 arm64)..."
swiftc -swift-version 6 \
  -parse-as-library \
  -target arm64-apple-macosx14.0 \
  -I "$MODULES_DIR" \
  -L "$MODULES_DIR" \
  -lYuanshuCore \
  -Xlinker -rpath -Xlinker @executable_path/../Frameworks \
  -framework AppKit \
  -framework SwiftUI \
  -o "$BUILD_DIR/YuanshuApp" \
  Sources/YuanshuApp/*.swift

echo "[3/3] Packaging $APP_BUNDLE..."
rm -rf "$APP_BUNDLE"
mkdir -p "$MACOS_DIR" "$FRAMEWORKS_DIR" "$RESOURCES_DIR"
cp "$BUILD_DIR/YuanshuApp" "$MACOS_DIR/YuanshuApp"
cp "$MODULES_DIR/libYuanshuCore.dylib" "$FRAMEWORKS_DIR/libYuanshuCore.dylib"

# The icon rarely changes, so it is only rebuilt when the PNG is newer.
ICON_PNG="$ROOT_DIR/assets/branding/yuanshu-icon.png"
ICON_ICNS="$BUILD_DIR/AppIcon.icns"
if [ ! -f "$ICON_ICNS" ] || [ "$ICON_PNG" -nt "$ICON_ICNS" ]; then
  ICONSET="$BUILD_DIR/AppIcon.iconset"
  rm -rf "$ICONSET"
  mkdir -p "$ICONSET"
  for size in 16 32 128 256 512; do
    sips -z "$size" "$size" "$ICON_PNG" --out "$ICONSET/icon_${size}x${size}.png" >/dev/null
    sips -z "$((size * 2))" "$((size * 2))" "$ICON_PNG" --out "$ICONSET/icon_${size}x${size}@2x.png" >/dev/null
  done
  iconutil -c icns "$ICONSET" -o "$ICON_ICNS"
  rm -rf "$ICONSET"
fi
cp "$ICON_ICNS" "$RESOURCES_DIR/AppIcon.icns"

cat > "$CONTENTS_DIR/Info.plist" << 'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleDevelopmentRegion</key>
  <string>zh_CN</string>
  <key>CFBundleExecutable</key>
  <string>YuanshuApp</string>
  <key>CFBundleIconFile</key>
  <string>AppIcon</string>
  <key>CFBundleIdentifier</key>
  <string>com.yuanshu.mac</string>
  <key>CFBundleInfoDictionaryVersion</key>
  <string>6.0</string>
  <key>CFBundleName</key>
  <string>元枢</string>
  <key>CFBundleDisplayName</key>
  <string>元枢 Yuanshu</string>
  <key>CFBundlePackageType</key>
  <string>APPL</string>
  <key>CFBundleShortVersionString</key>
  <string>2.0.0</string>
  <key>CFBundleVersion</key>
  <string>1</string>
  <key>LSMinimumSystemVersion</key>
  <string>14.0</string>
  <key>LSUIElement</key>
  <true/>
  <key>NSAppTransportSecurity</key>
  <dict>
    <key>NSAllowsLocalNetworking</key>
    <true/>
  </dict>
  <key>NSMicrophoneUsageDescription</key>
  <string>元枢需要麦克风权限以支持语音提问与语音控制。</string>
  <key>NSScreenCaptureUsageDescription</key>
  <string>元枢需要屏幕录制权限以在指路和执行模式下理解当前屏幕界面。</string>
</dict>
</plist>
EOF

# macOS ties permissions and Keychain access to the signature. A developer certificate keeps them
# across builds; an ad-hoc signature changes with the code. Override with YUANSHU_SIGN_IDENTITY.
SIGN_IDENTITY="${YUANSHU_SIGN_IDENTITY:-}"
if [ -z "$SIGN_IDENTITY" ]; then
  SIGN_IDENTITY="$(security find-identity -v -p codesigning 2>/dev/null \
    | sed -nE 's/^ *[0-9]+\) ([0-9A-F]{40}) "(Developer ID Application|Apple Development|Mac Developer).*/\1/p' \
    | head -n 1)"
fi
# A certificate from create-signing-cert.sh is not trusted by the system, so -v would hide it.
if [ -z "$SIGN_IDENTITY" ]; then
  SIGN_IDENTITY="$(security find-identity -p codesigning 2>/dev/null \
    | sed -nE 's/^ *[0-9]+\) ([0-9A-F]{40}) "Yuanshu Local Signing".*/\1/p' \
    | head -n 1)"
fi
if [ -n "$SIGN_IDENTITY" ]; then
  echo "Signing with identity $SIGN_IDENTITY"
else
  SIGN_IDENTITY="-"
  echo "Signing ad-hoc (no developer certificate found)"
fi
sign() {
  local output
  if ! output="$(codesign --force --sign "$SIGN_IDENTITY" --identifier "$1" "$2" 2>&1)"; then
    echo "Signing failed: $output" >&2
    exit 1
  fi
}
sign com.yuanshu.mac.core "$FRAMEWORKS_DIR/libYuanshuCore.dylib"
sign com.yuanshu.mac "$APP_BUNDLE"
codesign --verify --deep --strict "$APP_BUNDLE"
echo "Built successfully: $APP_BUNDLE"
