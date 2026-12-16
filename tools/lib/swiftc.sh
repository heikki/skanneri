# Sets the Xcode toolchain for swiftc. Source this file from a zsh script.
# The app uses the SwiftUI macros (@State, @Observable). Only Xcode has the plugins of these macros.
# The Command Line Tools cannot compile the app.
dev=${DEVELOPER_DIR:-$(xcode-select -p 2>/dev/null || true)}
if [[ $dev != *.app/Contents/Developer ]]; then
  # xcode-select can point to the Command Line Tools also when Xcode is installed.
  dev=/Applications/Xcode.app/Contents/Developer
fi
if [[ ! -d $dev ]]; then
  echo "Xcode is necessary. The Command Line Tools do not have the SwiftUI macro plugins." >&2
  echo "Install Xcode from the App Store, then run: sudo xcode-select -s /Applications/Xcode.app" >&2
  exit 1
fi
export DEVELOPER_DIR=$dev
swiftc() { xcrun --sdk macosx swiftc "$@" }
