#!/bin/bash
# Two 64-bit games in one library. Each launch uses its own provider table.
set -euo pipefail
. "$(cd "$(dirname "$0")" && pwd)/sandbox.sh"
cd "$(dirname "$0")/../.."
udid="${1:?booted simulator UDID}"
py="${PYTHON:-/Applications/DAISY.app/Contents/Resources/py/arm64/bin/python3}"
tmp=$(mktemp -d)
id="io.github.d0lb33.transplant.test.variants$$"
sim() { xcrun simctl "$1" "$udid" "${@:2}"; }
trap 'sim uninstall "$id" 2>/dev/null || true; rm -rf "$tmp"' EXIT
"$py" -I -B tools/build_library.py app "$tmp/app" --sdk iphonesimulator --bundle-id "$id" > "$tmp/build.log" 2>&1 || { tail -25 "$tmp/build.log"; exit 1; }
sim install "$tmp/app/Derived/Build/Products/Release-iphonesimulator/Transplant.app"
docs="$(sim get_app_container "$id" data)/Documents"
mkdir -p "$docs"
for game in own off; do
    bash tests/ios/variants64/make.sh "$tmp/$game" "$game"
    "$py" -I -B tests/ios/variants64/prepare.py "$tmp/$game"
    TRANSPLANT_LIBRARY_SDK=iphonesimulator "$py" -I -B tools/port_setup.py build "$tmp/$game/port" --for library
    cp "$tmp/$game/port/Builds/iOS/"*.transplant "$docs/"
done
for title in VariantOwn VariantFixture VariantOwn; do
    log="$docs/DAISY Logs/Current.log"
    SIMCTL_CHILD_PE2_PLAY=1 SIMCTL_CHILD_PE2_ADD=1 SIMCTL_CHILD_PE2_GAME="$TRANSPLANT_ID.game.${title}probe64" sim launch "$id"
    for _ in {1..50}; do
        sleep .3
        if grep -q "$TRANSPLANT_ID.game.${title}probe64 loaded" "$log" 2>/dev/null && grep -q 'variants64: 0' "$log"; then break; fi
    done
    sim terminate "$id" || true
    grep -q "$TRANSPLANT_ID.game.${title}probe64 loaded" "$log" && grep -q 'variants64: 0' "$log" || { tail -30 "$log"; exit 1; }
    test "$(grep -c 'provider broken.dll failed' "$log")" = 1
    echo "Passed $title"
done
