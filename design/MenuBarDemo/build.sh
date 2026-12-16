#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
out="$PWD/.build/menu-bar-demo"
app="$out/Keep3 Menu Bar Demo.app"
resources="$app/Contents/Resources"
mkdir -p "$app/Contents/MacOS" "$resources"
# Compile the same island outline as Keep3, without linking or launching the app.
{
  echo 'import SwiftUI'
  sed -n '/^enum TopSurfacePresentationStyle: /,/^}/p; /^struct TopSurfaceShape: /,/^}/p' Keep3/Overlay/TopSurfaceView.swift
  sed -n '/^extension TopSurfacePresentationStyle {/,/^}/p' Keep3/Overlay/IslandMotion.swift
} > "$out/Outline.swift"
if [[ -n "${1:-}" ]]; then
  cp "$1" "$resources/MenuBar.png"
fi
for scene in Coast Forest Summit; do
  cp "Keep3/Resources/Assets.xcassets/Card${scene}.imageset/$scene.svg" "$resources/"
done
cp Keep3/Resources/Assets.xcassets/AppIcon.appiconset/icon_128x128@2x.png "$resources/Keep3.png"
cat > "$app/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
<key>CFBundleExecutable</key><string>MenuBarDemo</string>
<key>CFBundleIdentifier</key><string>local.keep3.preview.menubar</string>
<key>CFBundleName</key><string>Keep3 菜单栏预览</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleVersion</key><string>1</string>
<key>CFBundleShortVersionString</key><string>1.0</string>
<key>CFBundleDevelopmentRegion</key><string>zh_CN</string>
<key>NSHighResolutionCapable</key><true/>
<key>LSMinimumSystemVersion</key><string>14.0</string>
</dict></plist>
PLIST
xcrun swiftc -swift-version 6 -parse-as-library -warnings-as-errors \
  -target "$(uname -m)-apple-macosx14.0" "$out/Outline.swift" design/MenuBarDemo/*.swift \
  -o "$app/Contents/MacOS/MenuBarDemo"
codesign --force --sign - "$app"
echo "$app"
