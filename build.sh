#!/bin/zsh
# Builds Skanneri.app next to this script. Pass --install to copy it to ~/Applications and start it.
set -euo pipefail
cd "${0:A:h}"

APP=build/Skanneri.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
# tools/make-icon.swift draws the icon. Run it again after a change to the drawing.
cp Resources/AppIcon.icns "$APP/Contents/Resources/"

swiftc -O -swift-version 5 -parse-as-library -target arm64-apple-macos14 Sources/*.swift \
  -o "$APP/Contents/MacOS/Skanneri"

cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key><string>Skanneri</string>
  <key>CFBundleDisplayName</key><string>Skanneri</string>
  <key>CFBundleIdentifier</key><string>local.skanneri</string>
  <key>CFBundleExecutable</key><string>Skanneri</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>1.0</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSPrincipalClass</key><string>NSApplication</string>
  <key>NSLocalNetworkUsageDescription</key><string>Skanneri connects to your scanner on the local network.</string>
  <key>NSPhotoLibraryAddUsageDescription</key><string>Skanneri tallentaa skannatut kuvat Kuviin.</string>
  <key>NSPhotoLibraryUsageDescription</key><string>Skanneri etsii valitun albumin Kuvat-kirjastosta.</string>
  <key>NSAppleEventsUsageDescription</key><string>Skanneri näyttää skannatun kuvan Kuvat-sovelluksessa.</string>
  <key>NSBonjourServices</key><array><string>_scanner._tcp</string></array>
</dict>
</plist>
PLIST

codesign --force --sign - "$APP"
echo "Built $APP"

if [[ "${1:-}" == "--install" ]]; then
  pkill -x Skanneri 2>/dev/null || true
  rm -rf ~/Applications/Skanneri.app
  cp -R "$APP" ~/Applications/
  open ~/Applications/Skanneri.app
  echo "Installed to ~/Applications/Skanneri.app and started"
fi
