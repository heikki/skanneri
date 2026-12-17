#!/bin/zsh
# Builds a test copy of the app and starts it in the background with the given arguments.
# The test copy has its own bundle id, so it does not touch the settings of the installed app.
# The test copy and a copy of the preview go to ~/Library/Caches/local.skanneri.livetest.
# The test copy then does not read the Documents folder, and macOS does not ask for permission.
# Example: tools/livetest.sh -previewPath testdata/album5-75dpi.jpg -simulateScan YES
# Stop it with: pkill -f "local.skanneri.livetest/Live.app/Contents/MacOS/Live"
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
source tools/lib/swiftc.sh
source tools/lib/sign.sh
cache=~/Library/Caches/local.skanneri.livetest
app=$cache/Live.app
mkdir -p $app/Contents/MacOS
# Copy the preview out of the repository, because the repository can be in the Documents folder.
for (( i = 1; i < ${#args}; i++ )); do
  if [[ ${args[i]} == -previewPath ]]; then
    # Keep the file name, because the app shows it.
    rm -rf $cache/preview && mkdir -p $cache/preview
    cp "${args[i+1]}" $cache/preview/
    args[i+1]="$cache/preview/${args[i+1]:t}"
  elif [[ ${args[i]} == -out && ${args[i+1]} == $HOME/Documents/* ]]; then
    echo "livetest: macOS asks for permission for -out in the Documents folder. Use a folder outside it." >&2
  fi
done
# The test copy has its own @main, so the app's entry point in SkanneriApp.swift stays out.
swiftc -O -swift-version 5 -parse-as-library -target arm64-apple-macos26 \
  ${(f)"$(ls Sources/*.swift | grep -v SkanneriApp.swift)"} tools/livetest/TestMain.swift \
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
sign_app $app
open -g -n $app --args -ApplePersistenceIgnoreState YES "${args[@]}"
