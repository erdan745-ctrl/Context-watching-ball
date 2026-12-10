#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")" && pwd)"
APP_NAME="ContextOrb"
APP_DISPLAY_NAME="Context Orb"
BUNDLE_ID="com.local.context-orb"
SWIFT_ARGS=(-O -swift-version 5)
if [[ "${1:-}" == "--codex" ]]; then
  APP_NAME="CodexContextOrb"
  APP_DISPLAY_NAME="Codex Context Orb"
  BUNDLE_ID="com.local.context-orb.codex"
  SWIFT_ARGS+=(-D CODEX_ORB "$ROOT/Sources/CodexTelemetry.swift" "$ROOT/Sources/CodexCompactTrigger.swift")
elif [[ $# -ne 0 ]]; then
  echo "Usage: $0 [--codex]" >&2
  exit 2
fi
APP_DIR="$ROOT/$APP_NAME.app"
BIN_DIR="$APP_DIR/Contents/MacOS"
RES_DIR="$APP_DIR/Contents/Resources"

mkdir -p "$BIN_DIR" "$RES_DIR"

cat > "$APP_DIR/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>zh_CN</string>
    <key>CFBundleExecutable</key>
    <string>$APP_NAME</string>
    <key>CFBundleIdentifier</key>
    <string>$BUNDLE_ID</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>$APP_NAME</string>
    <key>CFBundleDisplayName</key>
    <string>$APP_DISPLAY_NAME</string>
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
  "${SWIFT_ARGS[@]}" \
  -framework AppKit \
  -framework ApplicationServices \
  -framework Carbon \
  "$ROOT/Sources/Telemetry.swift" \
  "$ROOT/Sources/AntigravityInspector.swift" \
  "$ROOT/Sources/CompactTrigger.swift" \
  "$ROOT/Sources/OrbView.swift" \
  "$ROOT/Sources/PopoverView.swift" \
  "$ROOT/Sources/main.swift" \
  -o "$BIN_DIR/$APP_NAME"

codesign --force --deep --sign - "$APP_DIR" >/dev/null 2>&1 || true

echo "Built $APP_DIR ($(du -sh "$BIN_DIR/$APP_NAME" | awk '{print $1}'))"
