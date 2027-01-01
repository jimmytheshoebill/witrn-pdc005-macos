#!/bin/zsh
# Builds dist/PDC005.app and the dist/pdc005 command.
set -euo pipefail
cd "${0:A:h}/.."
swift build -c release
bin=$(swift build -c release --show-bin-path)
app=dist/PDC005.app
rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp "$bin/PDC005App" "$app/Contents/MacOS/PDC005"
cp "$bin/pdc005" dist/pdc005
swift scripts/make-icon.swift "$app/Contents/Resources/AppIcon.icns"
cat > "$app/Contents/Info.plist" <<'P'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleExecutable</key><string>PDC005</string>
  <key>CFBundleIdentifier</key><string>local.pdc005</string>
  <key>CFBundleName</key><string>PDC005</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>1.0</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>NSHighResolutionCapable</key><true/>
</dict></plist>
P
codesign --force --sign - "$app"
codesign --verify --strict "$app"
echo "Built $app"
