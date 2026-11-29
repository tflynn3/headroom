#!/bin/bash
# Builds dist/Headroom.app. Apple's Command Line Tools are enough; Xcode isn't required.
#   scripts/build.sh             build
#   scripts/build.sh --install   build and copy to /Applications
#   scripts/build.sh --test      run the safety tests
set -euo pipefail
cd "$(dirname "$0")/.."

flags=()
if ! xcodebuild -version >/dev/null 2>&1; then
  # The macOS 27 SDK needs a SwiftUI macro plugin that only ships with Xcode, so use a 26 SDK.
  export SDKROOT="${SDKROOT:-$(ls -d /Library/Developer/CommandLineTools/SDKs/MacOSX26*.sdk | sort -V | tail -1)}"
  tools=/Library/Developer/CommandLineTools
  flags=(-Xswiftc -plugin-path -Xswiftc "$tools/usr/lib/swift/host/plugins/testing"
         -Xlinker -rpath -Xlinker "$tools/Library/Developer/Frameworks")
fi

if [ "${1:-}" = "--test" ]; then
  exec swift test ${flags[@]+"${flags[@]}"}
fi

swift build -c release
bin="$(swift build -c release --show-bin-path)"
app=dist/Headroom.app
rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Helpers" "$app/Contents/Resources"
cp "$bin/HeadroomApp" "$app/Contents/MacOS/Headroom"
cp "$bin/headroom-cli" "$app/Contents/Helpers/headroom"
ditto Sources/HeadroomApp/Icons "$app/Contents/Resources/Icons"
cp scripts/Info.plist "$app/Contents/Info.plist"

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
swift scripts/make-icon.swift "$work/AppIcon.iconset"
iconutil -c icns -o "$app/Contents/Resources/AppIcon.icns" "$work/AppIcon.iconset"

# Signed for this Mac only. macOS may ask for folder access again after a rebuild.
codesign --force --sign - "$app/Contents/Helpers/headroom"
codesign --force --sign - "$app"
echo "Built $app"

if [ "${1:-}" = "--install" ]; then
  if pgrep -f '/Applications/Headroom.app/Contents/MacOS/Headroom' >/dev/null; then
    echo "Quit Headroom first, then run this again." >&2
    exit 1
  fi
  rm -rf /Applications/Headroom.app
  ditto "$app" /Applications/Headroom.app
  echo "Installed /Applications/Headroom.app"
fi
