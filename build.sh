#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
APP="$PWD/dist/FlowTrail v2.app"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" "$PWD/.build/module-cache"
xcrun swiftc -O -target arm64-apple-macosx12.0 -module-cache-path "$PWD/.build/module-cache" Sources/main.swift -o "$APP/Contents/MacOS/FlowTrailV2" -framework AppKit -framework Metal -framework QuartzCore -framework IOSurface
cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleExecutable</key><string>FlowTrailV2</string>
<key>CFBundleIdentifier</key><string>local.flowtrail.v2</string>
<key>CFBundleName</key><string>FlowTrail v2</string>
<key>CFBundleDisplayName</key><string>FlowTrail v2</string>
<key>CFBundleIconFile</key><string>AppIcon</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>2.0.0</string>
<key>CFBundleVersion</key><string>15</string>
<key>LSMinimumSystemVersion</key><string>12.0</string>
<key>LSUIElement</key><true/>
<key>NSAppSleepDisabled</key><true/>
<key>NSHighResolutionCapable</key><true/>
</dict></plist>
PLIST
ICONSET="$PWD/.build/AppIcon-v2.iconset"
mkdir -p "$ICONSET"
for size in 16 32 128 256 512; do
    sips -z "$size" "$size" Assets/AppIcon.png --out "$ICONSET/icon_${size}x${size}.png" >/dev/null
    double=$((size * 2))
    sips -z "$double" "$double" Assets/AppIcon.png --out "$ICONSET/icon_${size}x${size}@2x.png" >/dev/null
done
python3 Sources/make_icon.py "$ICONSET" "$APP/Contents/Resources/AppIcon.icns"
codesign --force --sign - "$APP"
"$APP/Contents/MacOS/FlowTrailV2" --self-test
"$APP/Contents/MacOS/FlowTrailV2" --power-test
codesign --verify --deep --strict "$APP"
echo "Built: $APP"
