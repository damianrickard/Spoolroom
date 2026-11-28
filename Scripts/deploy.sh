#!/bin/bash
# Install signed development builds in Applications and on a paired iPhone.
set -euo pipefail
iphone_only=false
if [[ ${1:-} == --iphone-only ]]; then iphone_only=true; shift; fi
if [[ $# -ne 1 || -z "$1" ]]; then
    echo "Usage: $0 [--iphone-only] 'iPhone name or device identifier'" >&2
    exit 2
fi
device=$1
cd "$(dirname "$0")/.."
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
build_dir="$PWD/.build/deploy"
mkdir -p "$build_dir"
work=$(mktemp -d "${TMPDIR:-/tmp}/Spoolroom-deploy.XXXXXX")
stage=
cleanup() {
    if [[ -n "$stage" ]]; then rm -rf "$stage"; fi
    rm -rf "$work"
}
trap cleanup EXIT

build() {
    xcrun xcodebuild -project Spoolroom.xcodeproj -scheme "$1" -configuration Debug \
        -destination "$2" -derivedDataPath "$build_dir/$3" -allowProvisioningUpdates -quiet build
}
read_key() {
    /usr/libexec/PlistBuddy -c "Print :$2" "$1"
}
verify() {
    local app=$1 info=$2 cloud_id
    cloud_id=$(read_key "$info" SpoolroomCloudContainer)
    codesign --verify --strict -R='anchor apple generic' "$app"
    codesign -d --der --entitlements - "$app" | /usr/bin/derq query -x > "$work/entitlements.plist"
    if [[ -z "$cloud_id" ||
          "$(read_key "$work/entitlements.plist" 'com.apple.developer.icloud-services:0')" != CloudKit ||
          "$(read_key "$work/entitlements.plist" 'com.apple.developer.icloud-container-identifiers:0')" != "$cloud_id" ]]; then
        echo "iCloud signing does not match the configured container for $app." >&2
        exit 1
    fi
}

target=/Applications/Spoolroom.app
if [[ $iphone_only == false ]]; then
    build 'Spoolroom Mac' "platform=macOS,arch=$(uname -m)" mac
    mac_app="$build_dir/mac/Build/Products/Debug/Spoolroom.app"
    verify "$mac_app" "$mac_app/Contents/Info.plist"
    mac_id=$(read_key "$mac_app/Contents/Info.plist" CFBundleIdentifier)
    if [[ -L "$target" || ( -e "$target" && "$(read_key "$target/Contents/Info.plist" CFBundleIdentifier)" != "$mac_id" ) ]]; then
        echo "A different application or symbolic link occupies $target." >&2
        exit 1
    fi
    stage=$(mktemp -d '/Applications/.Spoolroom-install.XXXXXX')
    ditto "$mac_app" "$stage/Spoolroom.app"
    verify "$stage/Spoolroom.app" "$stage/Spoolroom.app/Contents/Info.plist"
    # Swap complete bundles atomically so an interrupted install preserves a working app.
    xcrun swift - "$stage/Spoolroom.app" "$target" <<'SWIFT'
import Darwin
import Foundation
let staged = CommandLine.arguments[1], target = CommandLine.arguments[2]
let flags = FileManager.default.fileExists(atPath: target) ? RENAME_SWAP : RENAME_EXCL
guard renamex_np(staged, target, UInt32(flags)) == 0 else { perror("Installing Spoolroom"); exit(1) }
SWIFT
    echo "Installed $target (build $(read_key "$target/Contents/Info.plist" CFBundleVersion))."
fi

build 'Spoolroom iOS' 'generic/platform=iOS' ios
ios_app="$build_dir/ios/Build/Products/Debug-iphoneos/Spoolroom.app"
verify "$ios_app" "$ios_app/Info.plist"
if [[ $iphone_only == false && "$(read_key "$ios_app/Info.plist" SpoolroomCloudContainer)" != "$(read_key "$target/Contents/Info.plist" SpoolroomCloudContainer)" ]]; then
    echo 'The iPhone build uses a different iCloud container from the Mac build.' >&2
    exit 1
fi
ios_id=$(read_key "$ios_app/Info.plist" CFBundleIdentifier)
ios_build=$(read_key "$ios_app/Info.plist" CFBundleVersion)
xcrun devicectl device install app --device "$device" "$ios_app" --timeout 180
xcrun devicectl device info apps --device "$device" --bundle-id "$ios_id" \
    --json-output "$work/apps.json" --timeout 60
installed_build=$(/usr/bin/plutil -extract result.apps.0.bundleVersion raw -o - "$work/apps.json")
if [[ "$installed_build" != "$ios_build" ]]; then
    echo "Expected iPhone build $ios_build, found $installed_build." >&2
    exit 1
fi
# Keep the device's confirmation beside the local build for later verification.
cp "$work/apps.json" "$build_dir/last-iphone-install.json"
echo "Verified $ios_id build $installed_build on $device."
