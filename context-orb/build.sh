#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")" && pwd)"
APP_DIR="$ROOT/ContextOrb.app"
BIN_DIR="$APP_DIR/Contents/MacOS"
RES_DIR="$APP_DIR/Contents/Resources"

mkdir -p "$BIN_DIR" "$RES_DIR"

cat > "$APP_DIR/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>zh_CN</string>
    <key>CFBundleExecutable</key>
    <string>ContextOrb</string>
    <key>CFBundleIdentifier</key>
    <string>com.local.context-orb</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>ContextOrb</string>
    <key>CFBundleDisplayName</key>
    <string>Context Orb</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>1.0.0</string>
    <key>CFBundleVersion</key>
    <string>1</string>
    <key>LSMinimumSystemVersion</key>
    <string>13.0</string>
    <key>LSUIElement</key>
    <true/>
    <key>NSHighResolutionCapable</key>
    <true/>
</dict>
</plist>
PLIST

swiftc \
  -O \
  -swift-version 5 \
  -framework AppKit \
  -framework ApplicationServices \
  -framework Carbon \
  "$ROOT/Sources/Telemetry.swift" \
  "$ROOT/Sources/AntigravityInspector.swift" \
  "$ROOT/Sources/CompactTrigger.swift" \
  "$ROOT/Sources/OrbView.swift" \
  "$ROOT/Sources/PopoverView.swift" \
  "$ROOT/Sources/main.swift" \
  -o "$BIN_DIR/ContextOrb"

codesign --force --deep --sign - "$APP_DIR" >/dev/null 2>&1 || true

echo "Built $APP_DIR ($(du -sh "$BIN_DIR/ContextOrb" | awk '{print $1}'))"
