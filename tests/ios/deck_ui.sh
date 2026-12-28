#!/bin/sh
# deck_ui.sh mac [folder for pictures], or deck_ui.sh <booted simulator UDID> [folder]: ios/TouchDeck.m with recorded input.
set -eu
. "$(cd "$(dirname "$0")" && pwd)/sandbox.sh"
cd "$(dirname "$0")"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
frameworks="-framework UIKit -framework Foundation -framework QuartzCore -framework CoreGraphics -framework Metal -framework GameController"
if [ "${1:-}" = mac ]; then
    sdk=$(xcrun --sdk macosx --show-sdk-path)
    xcrun --sdk macosx clang -target arm64-apple-ios18.0-macabi -isystem "$sdk/System/iOSSupport/usr/include" \
        -iframework "$sdk/System/iOSSupport/System/Library/Frameworks" -fobjc-arc $frameworks -Wall -Werror deck_ui.m -o "$tmp/probe"
    "$tmp/probe" ${2:+"$2"}
    exit
fi
xcrun --sdk iphonesimulator clang -target arm64-apple-ios18.0-simulator -fobjc-arc $frameworks -Wall -Werror deck_ui.m -o "$tmp/probe"
xcrun simctl spawn "${1:-booted}" "$tmp/probe" ${2:+"$2"}
