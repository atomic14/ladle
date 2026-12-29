#!/bin/bash
# Build build/Ladle.app
set -euo pipefail
cd "$(dirname "$0")"
swift build -c release --product Ladle
bin=$(swift build -c release --product Ladle --show-bin-path)/Ladle
app=build/Ladle.app/Contents; mkdir -p "$app/MacOS" "$app/Resources"
if [ icon.swift -nt "$app/Resources/Ladle.icns" ]; then
  set=$(mktemp -d)/Ladle.iconset; mkdir "$set"; swift icon.swift "$set"; iconutil -c icns "$set" -o "$app/Resources/Ladle.icns"
fi
cp "$bin" "$app/MacOS/Ladle"
cat > "$app/Info.plist" <<'P'
<?xml version="1.0" encoding="UTF-8"?><!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict><key>CFBundleExecutable</key><string>Ladle</string><key>CFBundleIdentifier</key><string>local.ladle.app</string><key>CFBundleIconFile</key><string>Ladle</string><key>CFBundleName</key><string>Ladle</string>
<key>CFBundlePackageType</key><string>APPL</string><key>CFBundleShortVersionString</key><string>0.1</string><key>NSLocationUsageDescription</key><string>macOS only shows the names of nearby Wi-Fi networks to apps with Location access. Ladle doesn’t use or store your location.</string><key>LSMinimumSystemVersion</key><string>15.0</string><key>NSHighResolutionCapable</key><true/></dict></plist>
P
codesign --force -s - build/Ladle.app 2>/dev/null; echo "Built build/Ladle.app"
