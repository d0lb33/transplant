#!/bin/bash
# Build Transplant.app, the Mac app that sets up and builds games. It has all of its tools inside (bundle.py).
#   app/transplant/build.sh [--test | --dev] [--with-kit] [output folder]      default: build/
#   --test: an app that takes pictures of its own window (Snapshot.swift) and quits
#   --dev: an app beside the one you use, with settings, devices and a shared folder of its own (~/Transplant Dev)
#   --with-kit: takes along Microsoft's C++ libraries from the DAISY app. Only for a copy that you do not give to others
# TRANSPLANT_BUILD=<number> makes a release, which updates itself (release.py). A copy made without it never does.
# TRANSPLANT_SIGN=<certificate name> signs with it for others, else the app is signed for this Mac only. make_dmg.sh packs it.
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"; root="$(cd "$here/../.." && pwd)"
made=(); test=(); kit=(); fast=-O; id=io.github.d0lb33.transplant name=Transplant
while [[ "${1:-}" = --* ]]; do case "$1" in
    --test) test=("$here/Snapshot.swift" -D SNAPSHOT); id+=.test fast=-Onone;;      # keeps its window sizes apart too
    --dev) id+=.dev; name="Transplant Dev" fast=-Onone;;
    --with-kit) kit=(--with-kit);;
    *) echo "What is $1?" >&2; exit 2;;
esac; shift; done
out="${1:-$root/build}"; app="$out/$name.app"
rm -rf "$app"; mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
# The code that keeps saves the same, and mods, which is the device's own
parts="$(mktemp -d)"; trap 'rm -r "$parts"' EXIT
for f in SyncLink.m SaveSync.m Saves.m Mods.m ModPackage.m game_import.m zip_stream.m zip_blocks.c; do
    xcrun --sdk macosx clang -O2 -fobjc-arc -fmodules -DDAISY_MODS=1 -Wall -Wextra -Werror -target arm64-apple-macos14.0 -I "$root/ios" -I "$root/runtime" -c "$root/ios/$f" -o "$parts/$f.o" & made+=($!)
done
python3 "$here/bundle.py" "$app/Contents/Resources" ${kit[@]+"${kit[@]}"} & made+=($!)
for p in "${made[@]}"; do wait "$p"; done
xcrun --sdk macosx swiftc -j 6 $fast -swift-version 5 -parse-as-library -target arm64-apple-macos14.0 \
    "$here"/{App,Places,Sunrise,Welcome,Preferences,Guide,LibraryView,GamePage,Cache,Storage,Queue,SendSheet,Nearby,Devices,GameSettings,Libraries,FileSets,Cover,Port,PhoneApp,ThisMac,Setup,SaveSync,Place,Mods,Update,Updates,Demo}.swift ${test[@]+"${test[@]}"} \
    -import-objc-header "$here/Engine.h" "$parts"/*.o -lz -lcompression -o "$app/Contents/MacOS/Transplant"
plist="$app/Contents/Info.plist"
plutil -create xml1 "$plist"
put() { plutil -insert "$1" "-$2" "$3" "$plist"; }
put CFBundleIdentifier string "$id"
put CFBundleName string "$name"
put CFBundleDisplayName string "$name"
put CFBundleExecutable string Transplant
put CFBundlePackageType string APPL
put CFBundleShortVersionString string "1.0${TRANSPLANT_BUILD:+.$TRANSPLANT_BUILD}"
put CFBundleVersion string "${TRANSPLANT_BUILD:-1}"
if [ -n "${TRANSPLANT_BUILD:-}" ]; then        # where it looks for updates, and whose it takes. Tests name others
    put TransplantUpdates string "${TRANSPLANT_FEED:-https://github.com/d0lb33/transplant/releases/latest/download/update.json}"
    put TransplantUpdateKey string "${TRANSPLANT_FEED_KEY:-$(tr -d '[:space:]' < "$here/update-key.txt")}"
fi
put LSApplicationCategoryType string public.app-category.games
put LSMinimumSystemVersion string 14.0
put NSHighResolutionCapable bool YES
put NSLocalNetworkUsageDescription string "Transplant finds your iPhone or iPad, sends games to it, keeps saves the same, and shows its log."
put NSBonjourServices json '["_transplant._tcp","_transplant-pair._tcp"]'
put CFBundleDocumentTypes json '[{"CFBundleTypeName":"Game folder","CFBundleTypeRole":"Viewer","LSHandlerRank":"None","LSItemContentTypes":["public.folder","com.apple.application-bundle","public.zip-archive","com.apple.disk-image"]}]'
[ ! -d "$here/Transplant.icon" ] || "$here/icon.sh" "$app" "$plist"
"$here/sign.sh" "$app"
echo "Built $app"
