#!/bin/zsh
# Builds Skanneri.app.
#   ./build.sh                    Builds build/Skanneri.app from the files in the folder, also changes that are not committed.
#   ./build.sh --install          Also replaces ~/Applications/Skanneri.app with the new build.
#                                 An open Skanneri keeps running. The new version starts at the next launch.
#   ./build.sh --install --restart  Also closes an open Skanneri and starts the new version. An open preview is lost.
# Many sessions can work in this folder. A lock lets only one build run at a time.
set -euo pipefail
cd "${0:A:h}"
ROOT=$PWD
source "$ROOT/tools/lib/swiftc.sh"
source "$ROOT/tools/lib/sign.sh"

install=0 restart=0
for arg in "$@"; do
  case $arg in
    --install) install=1 ;;
    --restart) restart=1 ;;
    *) echo "Unknown argument: $arg" >&2; exit 2 ;;
  esac
done
if (( restart && !install )); then echo "--restart needs --install" >&2; exit 2; fi

# Wait for the lock, for 5 minutes at most. A lock of a process that stopped is removed.
LOCK=$ROOT/build/.lock
mkdir -p build
waited=0
until mkdir "$LOCK" 2>/dev/null; do
  owner=$(cat "$LOCK/pid" 2>/dev/null || true)
  if [[ -n $owner ]] && ! kill -0 $owner 2>/dev/null; then rm -rf "$LOCK"; continue; fi
  if (( waited >= 300 )); then echo "Another build holds $LOCK for 5 minutes. Stop." >&2; exit 1; fi
  (( waited == 0 )) && echo "Another build runs. Waiting..." >&2
  sleep 2; (( waited += 2 ))
done
echo $$ > "$LOCK/pid"
CLEAN=""
cleanup() { rm -rf "$LOCK"; [[ -n $CLEAN ]] && rm -rf "$CLEAN"; return 0 }
trap cleanup EXIT INT TERM

# The build uses the files in the folder, also changes that are not committed.
SRC=$ROOT
# The app shows a mark in its window title when the build is not a clean commit of origin/master.
# Then the user knows that the app is a temporary version.
BUILD_MARK=""
commit=$(git rev-parse --short HEAD 2>/dev/null || echo "?")
branch=$(git rev-parse --abbrev-ref HEAD 2>/dev/null || echo "?")
if [[ -n $(git status --porcelain 2>/dev/null) ]]; then
  BUILD_MARK="$commit+muutokset"
elif [[ $branch != master ]] || ! git merge-base --is-ancestor HEAD origin/master 2>/dev/null; then
  BUILD_MARK="$commit"
fi
[[ $branch != master && -n $BUILD_MARK ]] && BUILD_MARK="$BUILD_MARK, $branch"
echo "Building commit $commit${BUILD_MARK:+ (temporary version: $BUILD_MARK)}"

APP=$SRC/build/Skanneri.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
# tools/make-icon.swift draws the icon. Run it again after a change to the drawing.
cp "$SRC/Resources/AppIcon.icns" "$APP/Contents/Resources/"

swiftc -O -swift-version 5 -parse-as-library -target arm64-apple-macos26 "$SRC"/Sources/*.swift \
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
  <key>LSMinimumSystemVersion</key><string>26.0</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSPrincipalClass</key><string>NSApplication</string>
  <key>NSLocalNetworkUsageDescription</key><string>Skanneri connects to your scanner on the local network.</string>
  <key>NSPhotoLibraryAddUsageDescription</key><string>Skanneri tallentaa skannatut kuvat Kuviin.</string>
  <key>NSPhotoLibraryUsageDescription</key><string>Skanneri etsii valitun albumin Kuvat-kirjastosta.</string>
  <key>NSAppleEventsUsageDescription</key><string>Skanneri näyttää skannatun kuvan Kuvat-sovelluksessa.</string>
  <key>NSBonjourServices</key><array><string>_scanner._tcp</string></array>
  <key>SkanneriBuildMark</key><string>BUILD_MARK_VALUE</string>
</dict>
</plist>
PLIST
sed -i '' "s|BUILD_MARK_VALUE|${BUILD_MARK//&/and}|" "$APP/Contents/Info.plist"

sign_app "$APP"
echo "Built $APP"

if (( install )); then
  (( restart )) && { pkill -x Skanneri 2>/dev/null || true }
  # A new copy gets new files. An open Skanneri keeps the old files and runs on.
  rm -rf ~/Applications/Skanneri.app
  cp -R "$APP" ~/Applications/
  if (( restart )); then
    open ~/Applications/Skanneri.app
    echo "Installed to ~/Applications/Skanneri.app and started"
  else
    echo "Installed to ~/Applications/Skanneri.app. The new version starts at the next launch."
  fi
fi
