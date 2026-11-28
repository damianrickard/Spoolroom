#!/bin/bash
# Builds a self-contained app for the current Mac using Apple's developer tools.
set -euo pipefail
cd "$(dirname "$0")"
build_dir=".build/macos"
app="Spoolroom.app"
mkdir -p "$build_dir/module-cache" "$build_dir/$app/Contents/MacOS" "$build_dir/$app/Contents/Resources"
arch_name="$(uname -m)"
# macOS 27 declares SwiftUI macros in the platform toolchain.
plugin_dir="$(xcrun --sdk macosx --show-sdk-platform-path 2>/dev/null || true)/Developer/usr/lib/swift/host/plugins"
if [[ ! -f "$plugin_dir/libSwiftUIMacros.dylib" && -d /Applications/Xcode.app ]]; then
  plugin_dir="/Applications/Xcode.app/Contents/Developer/Platforms/MacOSX.platform/Developer/usr/lib/swift/host/plugins"
fi
compiler_options=()
if [[ -f "$plugin_dir/libSwiftUIMacros.dylib" ]]; then
  compiler_options+=(-load-plugin-library "$plugin_dir/libSwiftUIMacros.dylib")
fi
xcrun swiftc "${compiler_options[@]}" -O -swift-version 5 -module-cache-path "$build_dir/module-cache" \
  -target "${arch_name}-apple-macos14.0" -module-name Spoolroom \
  Native/*.swift -o "$build_dir/$app/Contents/MacOS/Spoolroom"
cp Resources/Info.plist "$build_dir/$app/Contents/Info.plist"
xcrun swift -module-cache-path "$build_dir/module-cache" Scripts/make-icon.swift "$build_dir/$app/Contents/Resources/AppIcon.icns"
plutil -lint "$build_dir/$app/Contents/Info.plist"
codesign --force --sign - "$build_dir/$app"
codesign --verify --strict "$build_dir/$app"
ditto "$build_dir/$app" "$app"
codesign --verify --strict "$app"
ditto -c -k --keepParent --norsrc "$app" Spoolroom-macOS.zip
printf 'Built %s and Spoolroom-macOS.zip\n' "$app"
