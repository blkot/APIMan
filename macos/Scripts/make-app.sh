#!/usr/bin/env bash
# Build the SwiftPM package and bundle it into a proper, ad-hoc-signed
# .app with LSUIElement (menu-bar-only, no Dock icon).
#
# Usage:  ./make-app.sh        (release build -> dist/APIMan.app)
#         CONFIG=debug ./make-app.sh
#         ./make-app.sh && open dist/APIMan.app
set -euo pipefail
cd "$(dirname "$0")/.."

APP_NAME="APIMan"
BUNDLE_ID="com.wangshenhao.APIMan"
CONFIG="${CONFIG:-release}"
BUILD_DIR=".build/$CONFIG"
DIST_DIR="dist"

echo "== Building ($CONFIG) =="
swift build -c "$CONFIG"

APP_DIR="$DIST_DIR/$APP_NAME.app"
echo "== Assembling $APP_DIR =="
rm -rf "$APP_DIR"
mkdir -p "$APP_DIR/Contents/MacOS" "$APP_DIR/Contents/Resources"
cp "$BUILD_DIR/$APP_NAME" "$APP_DIR/Contents/MacOS/$APP_NAME"

# SwiftPM puts target resources (Icons/*.png) in a <Name>_<Name>.bundle;
# Bundle.module finds it via Bundle.main.resourceURL.
RES_BUNDLE="$BUILD_DIR/${APP_NAME}_${APP_NAME}.bundle"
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
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleVersion</key>
    <string>1.0.0</string>
    <key>CFBundleShortVersionString</key>
    <string>1.0.0</string>
    <key>LSMinimumSystemVersion</key>
    <string>13.0</string>
    <key>LSUIElement</key>
    <true/>
    <key>NSHighResolutionCapable</key>
    <true/>
</dict>
</plist>
PLIST

echo "== Signing (ad-hoc, local only) =="
codesign --force --deep --sign - "$APP_DIR"

echo "Done: $(pwd)/$APP_DIR"
