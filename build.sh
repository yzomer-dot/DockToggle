#!/bin/bash
# Builds DockToggle.app next to this script. Pass --install to copy it to /Applications and launch it.
set -e

DIR="$(cd "$(dirname "$0")" && pwd)"
APP="$DIR/build/DockToggle.app"

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

echo "Compiling…"
swiftc "$DIR/main.swift" \
    -O -swift-version 5 \
    -o "$APP/Contents/MacOS/DockToggle" \
    -framework Cocoa -framework ApplicationServices -framework ServiceManagement \
    -target "$(uname -m)-apple-macos13.0"

cat > "$APP/Contents/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleIdentifier</key><string>com.yaki.docktoggle</string>
    <key>CFBundleName</key><string>DockToggle</string>
    <key>CFBundleExecutable</key><string>DockToggle</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>1.0</string>
    <key>CFBundleVersion</key><string>1</string>
    <key>LSMinimumSystemVersion</key><string>13.0</string>
    <key>CFBundleIconFile</key><string>AppIcon</string>
    <key>LSUIElement</key><true/>
</dict>
</plist>
EOF

# Embed icon
if [[ -f "$DIR/AppIcon.icns" ]]; then
    cp "$DIR/AppIcon.icns" "$APP/Contents/Resources/AppIcon.icns"
fi

xattr -cr "$APP"
codesign --force --sign - --identifier com.yaki.docktoggle "$APP"
echo "Built: $APP"

if [[ "$1" == "--install" ]]; then
    pkill -x DockToggle 2>/dev/null || true
    rm -rf /Applications/DockToggle.app
    cp -R "$APP" /Applications/
    open /Applications/DockToggle.app
    echo "Installed to /Applications and launched."
fi
