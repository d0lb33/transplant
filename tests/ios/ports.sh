#!/bin/bash
# Build both bundled PE probes for both SDKs and validate unsigned export. Build both for Mac Catalyst too.
set -euo pipefail
. "$(cd "$(dirname "$0")" && pwd)/sandbox.sh"
cd "$(dirname "$0")/../.."
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
py="${PYTHON:-python3}"
for bits in 32 64; do
    exe=loader-test.exe
    src=tests/ipados/data
    if [[ "$bits" = 64 ]]; then
        exe=probe64.exe
        src=tests/ipados64/data
    fi
    name="Port$bits"
    out="$tmp/$name"
    game="$tmp/Game $bits"
    ipa="$tmp/$name.ipa"
    mkdir "$game"
    cp "$src/$exe" "$game/"
    printf '%s\n' "$exe" --auto --name "$name" --device-family universal > "$tmp/port.args"
    "$py" -I -B tools/build_ios.py "$game" "$out" "@$tmp/port.args" \
        --sdk both --build --app-version 2.3 --build-number 42 --ipa "$ipa"
    (cd "$tmp" && shasum -a 256 -c "$name.ipa.sha256")
    test -s "$ipa.symbols/UUID.txt"
    sim="$out"
    if [[ "$bits" = 32 ]]; then sim="$out/iphonesimulator"; fi
    app="$sim/Derived/Build/Products/Release-iphonesimulator/$name.app"
    xcrun vtool -show-build "$app/$name" | grep -E 'platform +IOSSIMULATOR'
    test "$(plutil -extract CFBundleVersion raw "$app/Info.plist")" = 42
    test "$(plutil -extract CFBundleShortVersionString raw "$app/Info.plist")" = 2.3
    if "$py" -I -B tools/package_ios.py "$app" "$game" "$tmp/invalid.ipa"; then
        echo "Unexpectedly accepted a simulator app" >&2
        exit 1
    fi
    test ! -e "$tmp/invalid.ipa"
    # the same app for a Mac: signed for this Mac, in the sandbox
    "$py" -I -B tools/build_ios.py "$game" "$tmp/Mac$bits" "@$tmp/port.args" --sdk maccatalyst --build
    app="$tmp/Mac$bits/Derived/Build/Products/Release-maccatalyst/$name.app"
    xcrun vtool -show-build "$app/Contents/MacOS/$name" | grep -E 'platform +MACCATALYST'
    codesign --verify --strict "$app"
    codesign -d --entitlements - --xml "$app" 2>/dev/null | plutil -extract 'com\.apple\.security\.app-sandbox' raw - | grep -x true
done
