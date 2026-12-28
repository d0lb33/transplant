#!/bin/sh
set -eu
. "$(cd "$(dirname "$0")" && pwd)/sandbox.sh"
cd "$(dirname "$0")"
tmp=$(mktemp -d)
trap 'rm -f "$tmp/probe" "$tmp/logprobe" "$tmp/Current.log" "$tmp/Previous.log"; rmdir "$tmp"' EXIT
if [ "${1:-}" = mac ]; then      # the same UIKit checks as a Mac Catalyst tool, with no simulator
    sdk=$(xcrun --sdk macosx --show-sdk-path)
    xcrun --sdk macosx clang -target arm64-apple-ios18.0-macabi -isystem "$sdk/System/iOSSupport/usr/include" \
        -iframework "$sdk/System/iOSSupport/System/Library/Frameworks" -fobjc-arc \
        -framework UIKit -framework Foundation -framework QuartzCore -framework CoreGraphics -framework Metal -framework GameController \
        -Wall -Werror -DDAISY_IOS_DIAGNOSTICS=1 -DDAISY_TOUCH_CONTROLLER=1 touch_ui.m clock_rest.c ../../ios/PadMenu.m ../../ios/ControlProfiles.m ../../ios/ControlsUI.m ../../ios/TouchDeck.m ../../ios/Diagnostics.m ../../ios/PerfMonitor.m -o "$tmp/probe"
    "$tmp/probe"
    exit
fi
compile_probe() {
    xcrun --sdk iphonesimulator clang -target arm64-apple-ios18.0-simulator \
        -fobjc-arc -framework UIKit -framework Foundation -framework QuartzCore -framework CoreGraphics -framework Metal -framework GameController \
        -Wall -Werror "$@"
}
compile_probe -DDAISY_IOS_DIAGNOSTICS=1 -DDAISY_TOUCH_CONTROLLER=1 touch_ui.m clock_rest.c ../../ios/PadMenu.m ../../ios/ControlProfiles.m ../../ios/ControlsUI.m ../../ios/TouchDeck.m ../../ios/Diagnostics.m ../../ios/PerfMonitor.m -o "$tmp/probe"
xcrun simctl spawn "${1:-booted}" "$tmp/probe"
compile_probe diagnostics.m -o "$tmp/logprobe"
xcrun simctl spawn "${1:-booted}" "$tmp/logprobe" "$tmp" first
xcrun simctl spawn "${1:-booted}" "$tmp/logprobe" "$tmp" second
