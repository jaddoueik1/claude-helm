#!/bin/bash
# Builds Helm and assembles a runnable Helm.app bundle.
# Usage: scripts/bundle.sh [debug|release]   (default: release)
set -euo pipefail

CONFIG="${1:-release}"
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

APP_NAME="Helm"
BUNDLE_ID="com.helm.app"
APP_DIR="$ROOT/$APP_NAME.app"
MACOS_DIR="$APP_DIR/Contents/MacOS"
RES_DIR="$APP_DIR/Contents/Resources"

echo "▶ Building ($CONFIG)…"
swift build -c "$CONFIG"

BIN_PATH="$(swift build -c "$CONFIG" --show-bin-path)"

echo "▶ Assembling $APP_NAME.app…"
rm -rf "$APP_DIR"
mkdir -p "$MACOS_DIR" "$RES_DIR"
cp "$BIN_PATH/$APP_NAME" "$MACOS_DIR/$APP_NAME"

# Bundle the test/runtime resources next to the executable (e.g. SwiftTerm has none,
# but copy any generated resource bundles if present).
for b in "$BIN_PATH"/*.bundle; do
  [ -e "$b" ] && cp -R "$b" "$RES_DIR/" || true
done

# Guard: the markdown renderer (Superpowers / doc previews) reads its vendored JS/CSS from
# the "${APP_NAME}_${APP_NAME}.bundle" SwiftPM resource bundle. A .app missing it hard-crashes
# the moment that view renders. Fail loudly here rather than ship a broken app.
if [ ! -d "$RES_DIR/${APP_NAME}_${APP_NAME}.bundle" ]; then
  echo "✗ ${APP_NAME}_${APP_NAME}.bundle missing from Resources — did 'swift build' emit it in $BIN_PATH?" >&2
  exit 1
fi

# App icon — generate once if missing, then bundle it.
if [ ! -f "$ROOT/Helm.icns" ]; then
  echo "▶ Generating app icon…"
  swift "$ROOT/scripts/make-icon.swift" "$ROOT/Helm.icns" || echo "  (icon generation skipped)"
fi
[ -f "$ROOT/Helm.icns" ] && cp "$ROOT/Helm.icns" "$RES_DIR/Helm.icns"

cat > "$APP_DIR/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key>            <string>$APP_NAME</string>
    <key>CFBundleDisplayName</key>     <string>$APP_NAME</string>
    <key>CFBundleIdentifier</key>      <string>$BUNDLE_ID</string>
    <key>CFBundleExecutable</key>      <string>$APP_NAME</string>
    <key>CFBundleIconFile</key>        <string>Helm</string>
    <key>CFBundlePackageType</key>     <string>APPL</string>
    <key>CFBundleVersion</key>         <string>1</string>
    <key>CFBundleShortVersionString</key> <string>1.0</string>
    <key>NSAppTransportSecurity</key>
    <dict>
      <key>NSAllowsLocalNetworking</key> <true/>
    </dict>
    <key>LSMinimumSystemVersion</key>  <string>14.0</string>
    <key>NSPrincipalClass</key>        <string>NSApplication</string>
    <key>NSHighResolutionCapable</key> <true/>
    <key>LSApplicationCategoryType</key> <string>public.app-category.developer-tools</string>
</dict>
</plist>
PLIST

echo "PkgInfo" > /dev/null; printf 'APPL????' > "$APP_DIR/Contents/PkgInfo"

# Ad-hoc codesign so TCC (file access) and notifications behave.
codesign --force --deep --sign - "$APP_DIR" >/dev/null 2>&1 || echo "  (codesign skipped)"

echo "✓ Built $APP_DIR"
echo "  Run with: open \"$APP_DIR\"   (or: \"$MACOS_DIR/$APP_NAME\")"
