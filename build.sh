#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
app="bin/Mac 效能觀測.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources" cache
sdk="$(/usr/bin/xcrun --sdk macosx --show-sdk-path)"
swiftc="$(/usr/bin/xcrun --find swiftc)"
"$swiftc" -swift-version 5 -target arm64-apple-macos13.0 -module-cache-path "$PWD/cache" -sdk "$sdk" -file-prefix-map "$PWD=." -debug-prefix-map "$PWD=." -O -whole-module-optimization src/*.swift -o "$app/Contents/MacOS/MacScope"
/bin/cp resources/Info.plist "$app/Contents/Info.plist"
/bin/cp resources/MacScope.icns "$app/Contents/Resources/MacScope.icns"
/usr/bin/plutil -lint "$app/Contents/Info.plist"
/usr/bin/codesign --force --sign - --timestamp=none "$app"
/usr/bin/codesign --verify --deep --strict "$app"
"$app/Contents/MacOS/MacScope" --help
