#!/bin/bash
# Build Transplant.app, the Mac app that sets up and builds games with this checkout's tools.
#   app/transplant/build.sh [--test] [output folder]      default: build/
#   --test: an app that takes pictures of its own window (Snapshot.swift) and quits
# The app runs tools/port_setup.py from this checkout, so keep the checkout where it is.
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"; root="$(cd "$here/../.." && pwd)"
made=(); test=(); if [ "${1:-}" = --test ]; then shift; test=("$here/Snapshot.swift" -D SNAPSHOT); fi
out="${1:-$root/build}"; app="$out/Transplant.app"
rm -rf "$app"; mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
# The code that keeps saves the same, and mods, which is the device's own
parts="$(mktemp -d)"; trap 'rm -r "$parts"' EXIT
for f in SyncLink.m SaveSync.m Saves.m Mods.m ModPackage.m game_import.m zip_stream.m zip_blocks.c; do
    xcrun --sdk macosx clang -O2 -fobjc-arc -fmodules -DDAISY_MODS=1 -Wall -Wextra -Werror -target arm64-apple-macos14.0 -I "$root/ios" -I "$root/runtime" -c "$root/ios/$f" -o "$parts/$f.o" & made+=($!)
done
for p in "${made[@]}"; do wait "$p"; done
xcrun --sdk macosx swiftc -O -swift-version 5 -parse-as-library -target arm64-apple-macos14.0 \
    "$here"/{App,LibraryView,GamePage,SendSheet,Nearby,Devices,GameSettings,Libraries,FileSets,Cover,Port,PhoneApp,ThisMac,Setup,SaveSync,Place,Mods,Demo}.swift ${test[@]+"${test[@]}"} \
    -import-objc-header "$here/Engine.h" "$parts"/*.o -lz -lcompression -o "$app/Contents/MacOS/Transplant"
plist="$app/Contents/Info.plist"
plutil -create xml1 "$plist"
put() { plutil -insert "$1" "-$2" "$3" "$plist"; }
put CFBundleIdentifier string "local.daisy.transplant${test[@]:+.test}"      # a test keeps its window sizes apart
put CFBundleName string Transplant
put CFBundleExecutable string Transplant
put CFBundlePackageType string APPL
put CFBundleShortVersionString string 0.2
put CFBundleVersion string 2
put LSMinimumSystemVersion string 14.0
put NSHighResolutionCapable bool YES
put TransplantCheckout string "$root"
put NSLocalNetworkUsageDescription string "Transplant finds your iPhone or iPad, sends games to it, keeps saves the same, and shows its log."
put NSBonjourServices json '["_transplant._tcp","_transplant-pair._tcp"]'
put CFBundleDocumentTypes json '[{"CFBundleTypeName":"Game folder","CFBundleTypeRole":"Viewer","LSHandlerRank":"None","LSItemContentTypes":["public.folder","com.apple.application-bundle","public.zip-archive","com.apple.disk-image"]}]'
codesign --force --sign - "$app" 2>/dev/null
echo "Built $app"
