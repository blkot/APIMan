#!/usr/bin/env bash
# Build the SwiftPM package and bundle it into a proper .app with LSUIElement
# (menu-bar-only, no Dock icon). Also builds and signs the `apiman` CLI.
#
# Usage:
#   ./make-app.sh
#   CODESIGN_IDENTITY="Developer ID Application: Your Name (TEAMID)" ./make-app.sh
#   CONFIG=debug ./make-app.sh
#
# Isolated test app (does not share production defaults/keychain/socket):
#   ./make-test-app.sh
#
# Optional overrides: APP_NAME, BUNDLE_ID, DIST_DIR, CONFIG, CODESIGN_IDENTITY.
#
# Production builds should use a stable Developer ID identity: the Broker uses
# code-signing identity and Keychain access control, both of which are
# unreliable with ad-hoc signatures.
set -euo pipefail
cd "$(dirname "$0")/.."

PRODUCT_NAME="APIMan"
APP_NAME="${APP_NAME:-$PRODUCT_NAME}"
BUNDLE_ID="${BUNDLE_ID:-com.wangshenhao.APIMan}"
CLI_NAME="${CLI_NAME:-apiman}"
CLI_BUNDLE_ID="com.wangshenhao.APIMan.cli"
CONFIG="${CONFIG:-release}"
IDENTITY="${CODESIGN_IDENTITY:--}"
BUILD_DIR=".build/$CONFIG"
DIST_DIR="${DIST_DIR:-dist}"
VERSION="$(tr -d '[:space:]' < VERSION)"
BUILD_NUMBER="$(tr -d '[:space:]' < BUILD)"

echo "== Building ($CONFIG) =="
swift build -c "$CONFIG" --disable-sandbox --product "$PRODUCT_NAME"
swift build -c "$CONFIG" --disable-sandbox --product APIManCLI

APP_DIR="$DIST_DIR/$APP_NAME.app"
CLI_DIR="$DIST_DIR/bin"
echo "== Assembling $APP_DIR =="
rm -rf "$APP_DIR" "$CLI_DIR"
mkdir -p "$APP_DIR/Contents/MacOS" "$APP_DIR/Contents/Resources" "$CLI_DIR"
cp "$BUILD_DIR/$PRODUCT_NAME" "$APP_DIR/Contents/MacOS/$APP_NAME"
cp "$BUILD_DIR/APIManCLI" "$CLI_DIR/$CLI_NAME"
cp "Resources/AppIcon.icns" "$APP_DIR/Contents/Resources/AppIcon.icns"

# SwiftPM puts target resources (Icons/*.png) in a <Name>_<Name>.bundle;
# Bundle.module finds it via Bundle.main.resourceURL.
RES_BUNDLE="$BUILD_DIR/${PRODUCT_NAME}_${PRODUCT_NAME}.bundle"
if [ -d "$RES_BUNDLE" ]; then
    cp -R "$RES_BUNDLE" "$APP_DIR/Contents/Resources/"
    echo "  bundled resources: $RES_BUNDLE"
fi

cat > "$APP_DIR/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key>
    <string>$APP_NAME</string>
    <key>CFBundleDisplayName</key>
    <string>$APP_NAME</string>
    <key>CFBundleIdentifier</key>
    <string>$BUNDLE_ID</string>
    <key>CFBundleExecutable</key>
    <string>$APP_NAME</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>CFBundleIconName</key>
    <string>AppIcon</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleVersion</key>
    <string>$BUILD_NUMBER</string>
    <key>CFBundleShortVersionString</key>
    <string>$VERSION</string>
    <key>LSMinimumSystemVersion</key>
    <string>13.0</string>
    <key>LSUIElement</key>
    <true/>
    <key>NSHighResolutionCapable</key>
    <true/>
</dict>
</plist>
PLIST

echo "== Signing with '$IDENTITY' =="
if [ "$IDENTITY" = "-" ]; then
    codesign --force --sign - --identifier "$CLI_BUNDLE_ID" "$CLI_DIR/$CLI_NAME"
    codesign --force --deep --sign - "$APP_DIR"
else
    codesign --force --options runtime --timestamp --sign "$IDENTITY" \
        --identifier "$CLI_BUNDLE_ID" "$CLI_DIR/$CLI_NAME"
    codesign --force --deep --options runtime --timestamp --sign "$IDENTITY" "$APP_DIR"
fi

echo "Done:"
echo "  App: $(pwd)/$APP_DIR"
echo "  CLI: $(pwd)/$CLI_DIR/$CLI_NAME"
