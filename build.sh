#!/bin/bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
APP_DIR="/Applications/M720Lite.app"
CONTENTS_DIR="$APP_DIR/Contents"
MACOS_DIR="$CONTENTS_DIR/MacOS"
RES_DIR="$CONTENTS_DIR/Resources"
UI_DIR="$RES_DIR/ui"
MODULE_CACHE="/tmp/swift-module-cache"
ICONSET_DIR="/tmp/M720Lite.iconset"

mkdir -p "$MACOS_DIR" "$UI_DIR" "$MODULE_CACHE"

echo "Generating multi-resolution AppIcon.icns..."
rm -rf "$ICONSET_DIR"
mkdir -p "$ICONSET_DIR"
for sz in 16 32 128 256 512; do
  rsvg-convert -w "$sz" -h "$sz" "$SCRIPT_DIR/Assets/AppIcon.svg" -o "$ICONSET_DIR/icon_${sz}x${sz}.png"
  sz2=$((sz * 2))
  rsvg-convert -w "$sz2" -h "$sz2" "$SCRIPT_DIR/Assets/AppIcon.svg" -o "$ICONSET_DIR/icon_${sz}x${sz}@2x.png"
done
iconutil -c icns "$ICONSET_DIR" -o "$RES_DIR/AppIcon.icns"
rm -rf "$ICONSET_DIR"

echo "Copying UI resources..."
cp "$SCRIPT_DIR/Resources/ui/index.html" "$UI_DIR/index.html"

echo "Compiling M720Lite (arm64, optimized)..."
swiftc -O \
  -module-cache-path "$MODULE_CACHE" \
  -framework AppKit \
  -framework ApplicationServices \
  -framework CoreGraphics \
  -framework IOKit \
  -framework UniformTypeIdentifiers \
  -framework WebKit \
  "$SCRIPT_DIR/Sources/main.swift" \
  -o "$MACOS_DIR/M720Lite"

cat << 'EOF' > "$CONTENTS_DIR/Info.plist"
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>zh_CN</string>
    <key>CFBundleDisplayName</key>
    <string>M720Lite</string>
    <key>CFBundleExecutable</key>
    <string>M720Lite</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>CFBundleIdentifier</key>
    <string>com.yuyi.m720lite</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>M720Lite</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>1.1</string>
    <key>CFBundleVersion</key>
    <string>2</string>
    <key>LSMinimumSystemVersion</key>
    <string>13.0</string>
    <key>LSUIElement</key>
    <true/>
    <key>NSPrincipalClass</key>
    <string>NSApplication</string>
</dict>
</plist>
EOF

codesign --force --deep --sign - --identifier com.yuyi.m720lite "$APP_DIR"
touch "$APP_DIR"
echo "Built & signed: $APP_DIR"
du -sh "$APP_DIR"
ls -lh "$MACOS_DIR/M720Lite" "$RES_DIR/AppIcon.icns" "$UI_DIR/index.html"
