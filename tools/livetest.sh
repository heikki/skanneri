#!/bin/zsh
# Builds a test copy of the app as build/Live.app and starts it in the background with the given arguments.
# The test copy has its own bundle id, so it does not touch the settings of the installed app.
# Example: tools/livetest.sh -previewPath testdata/album5-75dpi.jpg -simulateScan YES
# Stop it with: pkill -f "build/Live.app/Contents/MacOS/Live"
set -euo pipefail
# The app starts with / as its folder, so a relative path does not work there.
# Make the paths absolute: first from the current folder, then from the repository.
repo="${0:A:h:h}"
args=()
while (( $# )); do
  args+=("$1")
  if [[ $1 == -previewPath || $1 == -out ]] && (( $# > 1 )); then
    shift
    file="$1"
    if [[ $file != /* ]]; then
      if [[ -e $file ]]; then file="${file:A}"; else file="$repo/$file"; fi
    fi
    if [[ ${args[-1]} == -previewPath && ! -f $file ]]; then
      echo "livetest: preview not found: $1" >&2
      exit 1
    fi
    args+=("$file")
  fi
  shift
done
cd "$repo"
app=build/Live.app
mkdir -p $app/Contents/MacOS build/tools
# The test copy has its own @main, so the one in App.swift goes.
sed 's/^@main$//' Sources/App.swift > build/tools/AppNoMain.swift
swiftc -O -swift-version 5 -parse-as-library -target arm64-apple-macos14 \
  ${(f)"$(ls Sources/*.swift | grep -v App.swift)"} build/tools/AppNoMain.swift tools/livetest/TestMain.swift \
  -o $app/Contents/MacOS/Live
cat > $app/Contents/Info.plist <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleExecutable</key><string>Live</string>
  <key>CFBundleIdentifier</key><string>local.skanneri.livetest</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>NSPrincipalClass</key><string>NSApplication</string>
  <key>NSLocalNetworkUsageDescription</key><string>Test</string>
</dict>
</plist>
PLIST
codesign --force --sign - $app
open -g -n $app --args -ApplePersistenceIgnoreState YES "${args[@]}"
