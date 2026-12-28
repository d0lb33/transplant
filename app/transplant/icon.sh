#!/bin/bash
# Puts the layered icon (icon.py) into an app: icon.sh <app> <Info.plist> [macosx | iphoneos | iphonesimulator]
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"; app="$1"; plist="$2"; platform="${3:-macosx}"
out="$app"; target=(--minimum-deployment-target 18.0 --target-device iphone --target-device ipad)
if [ "$platform" = macosx ]; then out="$app/Contents/Resources"; target=(--minimum-deployment-target 14.0 --target-device mac); fi
tmp="$(mktemp -d)"; trap 'rm -r "$tmp"' EXIT
xcrun actool "$here/Transplant.icon" --compile "$out" --app-icon Transplant --include-all-app-icons --platform "$platform" "${target[@]}" \
    --output-partial-info-plist "$tmp/partial.plist" --output-format human-readable-text --notices --warnings --errors > "$tmp/said" 2>&1 || { cat "$tmp/said" >&2; exit 1; }
if grep -q "error:" "$tmp/said"; then cat "$tmp/said" >&2; exit 1; fi        # it can end well after one
/usr/libexec/PlistBuddy -c "Merge $tmp/partial.plist" "$plist"
