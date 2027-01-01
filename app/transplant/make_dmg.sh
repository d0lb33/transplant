#!/bin/bash
# Packs Transplant.app as an installer: a disk image whose window shows where to drag the app.
#   app/transplant/make_dmg.sh [app] [Transplant.dmg]          default: build/Transplant.app and build/Transplant.dmg
# With TRANSPLANT_SIGN=<Developer ID> the disk is signed too, and TRANSPLANT_NOTARY=<profile of notarytool> has Apple check it.
# docs/RELEASE.md says what that needs.
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"; root="$(cd "$here/../.." && pwd)"
app="${1:-$root/build/Transplant.app}"; dmg="${2:-$root/build/Transplant.dmg}"
codesign --verify --deep --strict "$app"
tmp="$(mktemp -d)"; disk=""
finish() { [ -z "$disk" ] || hdiutil detach -quiet "$disk" || true; rm -rf "$tmp"; }; trap finish EXIT
xcrun --sdk macosx swiftc -parse-as-library -target arm64-apple-macos14.0 "$here/installer/art.swift" -o "$tmp/art"
name="$(basename "$app")"; size="$(du -sm "$app" | cut -f1)"
hdiutil create -quiet -size "$((size + 40))m" -fs HFS+ -volname "${name%.app}" "$tmp/disk.dmg"
mkdir "$tmp/at"; disk="$(hdiutil attach -nobrowse -noautoopen -mountrandom "$tmp/at" "$tmp/disk.dmg" | awk -F'\t' '/\/dev\//{ if ($3 != "") print $3 }' | tail -1)"
[ -d "$disk" ] || { echo "The disk could not be opened" >&2; exit 1; }
ditto "$app" "$disk/$name"; ln -s /Applications "$disk/Applications"
mkdir "$disk/.background"; "$tmp/art" "$disk/.background/background.tiff" ${TRANSPLANT_NOTARY:+notarized}
python3 "$here/installer/layout.py" "$disk" "$name"
if [ -f "$app/Contents/Resources/Transplant.icns" ]; then cp "$app/Contents/Resources/Transplant.icns" "$disk/.VolumeIcon.icns"; xcrun SetFile -a C "$disk" 2>/dev/null || true; fi
rm -rf "$disk/.fseventsd" "$disk/.Trashes"
hdiutil detach -quiet "$disk"; disk=""
rm -f "$dmg"; hdiutil convert -quiet "$tmp/disk.dmg" -format UDZO -imagekey zlib-level=9 -o "$dmg"
if [ -n "${TRANSPLANT_SIGN:-}" ]; then
    codesign --force --timestamp -s "$TRANSPLANT_SIGN" "$dmg"
    if [ -n "${TRANSPLANT_NOTARY:-}" ]; then xcrun notarytool submit "$dmg" --keychain-profile "$TRANSPLANT_NOTARY" --wait; xcrun stapler staple "$dmg"; fi
fi
echo "Made $dmg, $(du -h "$dmg" | cut -f1 | tr -d ' ')"
