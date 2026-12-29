#!/bin/bash
# library.sh catalyst | <booted simulator UDID>: one app without a game takes packages and runs each (tools/build_library.py):
# two 32-bit games, one with its own launcher and its own steam_api.dll, and in the simulator a 64-bit one.
# FEW=1, in a simulator: with as few addresses as an iPhone app has (few_addresses.c).
# In the simulator the app then takes an update of itself, starts again by itself, runs a 32-bit and a 64-bit game on it, and goes
# back to its own engine when the update is damaged.
# KEEP=folder keeps the build there, and uses it again.
# On a Mac the packages are unpacked and signed by a tool, because what a sandboxed Mac app writes is in quarantine and does
# not load. A simulator takes them as a phone does, but signs for nobody. Only a device checks a real certificate.
set -eu
. "$(cd "$(dirname "$0")" && pwd)/sandbox.sh"
cd "$(dirname "$0")"
where="${1:?catalyst or a simulator UDID}"; top="$(cd ../.. && pwd)"; py="${PYTHON:-/Applications/DAISY.app/Contents/Resources/py/arm64/bin/python3}"
if [ -n "${KEEP:-}" ]; then d="$KEEP"; mkdir -p "$d"; else d=$(mktemp -d); trap 'rm -r "$d"' EXIT; fi
sdk=iphonesimulator; [ "$where" = catalyst ] && sdk=maccatalyst
id=io.github.d0lb33.transplant.test.librarytest; ssl="${OPENSSL:-/opt/homebrew/opt/openssl@3/bin/openssl}"

# the signer, with a made-up identity of three certificates
s="$d/sign"; mkdir -p "$s"
clang -fobjc-arc -fmodules -DDAISY_SIGN_TEST -Wall -I"$top/runtime" -I"$top/ios" game_sign.m "$top"/ios/{game_import.m,zip_stream.m,zip_blocks.c} \
    -framework Foundation -framework Security -lz -lcompression -o "$s/game_sign"
if [ ! -f "$s/t.p12" ]; then (cd "$s"
    "$ssl" req -x509 -newkey rsa:2048 -nodes -keyout ca.key -out ca.pem -days 900 -subj "/O=Test/CN=Test Root"
    "$ssl" req -newkey rsa:2048 -nodes -keyout i.key -out i.csr -subj "/O=Test/CN=Test Issuer"
    "$ssl" x509 -req -in i.csr -CA ca.pem -CAkey ca.key -CAcreateserial -days 800 -extfile <(echo basicConstraints=critical,CA:TRUE) -out i.pem
    "$ssl" req -newkey rsa:2048 -nodes -keyout l.key -out l.csr -subj "/CN=Test Developer/OU=TESTTEAM01/O=Test"
    "$ssl" x509 -req -in l.csr -CA i.pem -CAkey i.key -CAcreateserial -days 300 -extfile <(printf 'extendedKeyUsage=critical,codeSigning\nkeyUsage=critical,digitalSignature\n') -out l.pem
    "$ssl" pkcs12 -export -legacy -inkey l.key -in l.pem -out t.p12 -passout pass:test
    for x in ca i; do "$ssl" x509 -in $x.pem -outform der -out $x.der; done) > "$s/log" 2>&1 || { cat "$s/log"; exit 1; }; fi

[ -d "$d/games" ] || bash library/games.sh "$d/games"
if [ "$sdk" = iphonesimulator ] && [ ! -d "$d/shaders11" ]; then      # Orbit Test's shaders ready in its package, as the Mac app makes them
    "$py" -I -B "$top/tools/find_d3d11_shaders.py" "$d/games/orbit" "$d/dxbc11" > "$d/shaders.log" && "$py" -I -B "$top/tools/build_dx11lib.py" "$d/dxbc11" "$d/shaders11" --sdk "$sdk" >> "$d/shaders.log" 2>&1
fi
engine=(); [ "$sdk" = iphonesimulator ] && engine=(--engine "$d/1.transplantengine")
"$py" -I -B "$top/tools/build_library.py" app "$d/app-$sdk" --sdk "$sdk" --bundle-id "$id" --build-number 1 ${engine[@]+"${engine[@]}"} > "$d/app.log" 2>&1 || { tail -40 "$d/app.log"; exit 1; }
app="$d/app-$sdk/Derived/Build/Products/Release-$sdk/Transplant.app"
package() {     # name, title, touch input, then the program if it has another name and more options
    local exe="${4:-$1}" title="$2"; [ $# -gt 3 ] && more=("${@:5}") || more=()
    "$py" -I -B "$top/tools/build_ios.py" "$d/games/$1" "$d/$sdk/$1" "$exe.exe" --auto --name "${2// /}" --display-name "$2" --bundle-id "io.github.d0lb33.transplant.test.$1" \
        --touch-input "$3" --sdk "$sdk" --device-family universal ${more[@]+"${more[@]}"} > "$d/$1.log" 2>&1 || { tail -40 "$d/$1.log"; exit 1; }
    rm -f "$d/$sdk/$2.transplant"; "$py" -I -B "$top/tools/build_library.py" game "$d/$sdk/$1" "$d/$sdk/$2.transplant" >> "$d/$1.log" 2>&1 || { tail -40 "$d/$1.log"; exit 1; }
    rm -rf "$d/signed/$1"; "$s/game_sign" "$s/t.p12" "$d/$sdk/$2.transplant" "$d/signed/$1" "$s/i.der" "$s/ca.der"
    while IFS= read -r lib; do
        codesign --verify -vv "$lib"
        ! xcrun nm -mu "$lib" | grep -E '_(daisy|pe2|a64|w64)_' | grep -v '_pe2_layer_trace\|_pe2_present_surface'       # it must need nothing of the app
    done < <(find "$d/signed/$1" -name '*.dylib')
}
package paddle "Paddle Test" xinput & package meteor "Meteor Test" keyboard &
package launched "Launcher Test" xinput paddle --steam game --launcher launcher.exe &
all=("paddle:this is Paddle Test" "meteor:this is Meteor Test" "launched:its own steam_api.dll answered")
if [ "$sdk" = iphonesimulator ]; then package orbit "Orbit Test" xinput orbit --d3d11-shaders "$d/shaders11" & all+=("orbit:this is Orbit Test"); fi
for job in $(jobs -p); do wait "$job"; done

sim() { xcrun simctl "$1" "$where" "${@:2}"; }
if [ -n "${FEW:-}" ] && [ "$sdk" = iphonesimulator ]; then
    xcrun -sdk "$sdk" clang -arch arm64 -target arm64-apple-ios17.0-simulator -dynamiclib few_addresses.c -o "$d/few.dylib"; codesign -f -s - "$d/few.dylib" 2>/dev/null
    export SIMCTL_CHILD_DYLD_INSERT_LIBRARIES="$d/few.dylib"
fi
if [ "$sdk" = maccatalyst ]; then
    data="$HOME/Library/Containers/$id/Data"; ready="$app/Contents/Resources/TestGames"; rm -rf "$ready"; mkdir -p "$ready"
    for g in paddle:Paddle meteor:Meteor launched:Launcher; do "$s/game_sign" - "$d/$sdk/${g#*:} Test.transplant" "$ready/${g%%:*}"; done
else
    sim install "$app"; data=$(sim get_app_container "$id" data); mkdir -p "$data/Documents"; cp "$d/$sdk"/*.transplant "$data/Documents/"
fi
log="$data/Documents/DAISY Logs/Current.log"
for g in "${all[@]}"; do
    rm -f "$log"; pid=
    if [ "$sdk" = maccatalyst ]; then PE2_PLAY=1 PE2_PACKAGES="$ready" PE2_GAME="io.github.d0lb33.transplant.test.${g%%:*}" "$app/Contents/MacOS/Transplant" >/dev/null 2>&1 & pid=$!
    else SIMCTL_CHILD_PE2_PLAY=1 SIMCTL_CHILD_PE2_ADD=1 SIMCTL_CHILD_PE2_GAME="io.github.d0lb33.transplant.test.${g%%:*}" sim launch "$id" >/dev/null; fi
    for _ in $(seq 200); do grep -q "60 frames drawn\|FAILED\|exited (code" "$log" 2>/dev/null && break; sleep .1; done
    if [ -n "$pid" ]; then kill "$pid" 2>/dev/null || true; wait "$pid" 2>/dev/null || true; else sim terminate "$id" || true; fi
    if ! grep -qF "${g#*:}" "$log" || ! grep -q "60 frames drawn" "$log" || grep -q FAILED "$log"; then echo "FAILED: $g"; cut -c1-300 "$log"; exit 1; fi
done
if [ "$sdk" = iphonesimulator ]; then
    grep -q "d3d11: .*, 2 shaders" "$log" || { echo "FAILED: the shaders of the package were not found"; cut -c1-300 "$log"; exit 1; }
    # iOS would start the app again without the limit, and mostly does not after a process that holds that much
    if [ -n "${FEW:-}" ]; then sim uninstall "$id"; echo "library: passed on $where with few addresses"; exit 0; fi
    for page in welcome steps empty firstgame; do      # the first run: each page opens and stays
        rm -f "$log"; pid=$(SIMCTL_CHILD_PE2_ONBOARD=$page sim launch "$id"); pid=${pid##* }; sleep 4
        if ! kill -0 "$pid" 2>/dev/null || grep -q "uncaught" "$log"; then echo "FAILED: the page $page closed the app"; grep -m 3 "uncaught" "$log" || true; exit 1; fi
        sim terminate "$id"
    done
    # an update of the app: the same engine as version 2, made a day later
    python3 - "$d/1.transplantengine" "$d/2.transplantengine" <<'END'
import plistlib, sys, zipfile
with zipfile.ZipFile(sys.argv[1]) as a, zipfile.ZipFile(sys.argv[2], "w", zipfile.ZIP_DEFLATED) as b:
    info = plistlib.loads(a.read("Info.plist"))
    b.writestr("Info.plist", plistlib.dumps(info | {"CFBundleVersion": "2", "TransplantMade": info["TransplantMade"] + 86400}))
    b.writestr("engine.dylib", a.read("engine.dylib"))
END
    waits() { for _ in $(seq 150); do grep -q "$1" "$log" 2>/dev/null && return; sleep .1; done; echo "FAILED: $2"; tail -20 "${log/Current/Previous}" "$log" | cut -c1-300; exit 1; }
    plays() { rm -f "$log"; SIMCTL_CHILD_PE2_PLAY=1 SIMCTL_CHILD_PE2_GAME="io.github.d0lb33.transplant.test.$1" sim launch "$id" >/dev/null; waits "60 frames drawn" "$1 does not run on $2"; waits "Transplant engine: $2, $3" "$1 does not run on engine $2"; sim terminate "$id"; }
    mkdir -p "$d/away"; mv "$data/Documents"/*.transplant "$d/away/"; cp "$d/2.transplantengine" "$data/Documents/"; now="$data/Library/Application Support/Engine/Now"
    mkdir -p "$data/Library/Application Support/Games/io.github.d0lb33.transplant.test.paddle"; echo progress > "$data/Library/Application Support/Games/io.github.d0lb33.transplant.test.paddle/made-up.sav"
    kept() { (cd "$data/Library/Application Support"; find Games Library -type f ! -name '*.log' ! -path '*/DAISY Logs/*' -exec shasum {} + | sort -k 2); }; kept > "$d/before"
    rm -f "$log"; SIMCTL_CHILD_PE2_ADD=1 sim launch "$id" >/dev/null
    waits "Transplant engine: 2, an update" "the app did not start again with its update"; rm "$data/Documents/2.transplantengine"
    for _ in $(seq 60); do [ -e "$now/Tries" ] || break; sleep .1; done; [ ! -e "$now/Tries" ] || { echo "FAILED: the update's start does not count as one that worked"; exit 1; }
    sim terminate "$id"; kept > "$d/after"; diff "$d/before" "$d/after" || { echo "FAILED: the update changed games or saves"; exit 1; }
    plays paddle 2 "an update"; plays orbit 2 "an update"
    cp "$now/engine.dylib" "$d/whole.dylib"; head -c 1000000 "$d/whole.dylib" > "$now/engine.dylib"
    plays paddle 1 "the app's own"
    cp "$d/whole.dylib" "$now/engine.dylib"; plays paddle 2 "an update"
    grep -q progress "$data/Library/Application Support/Games/io.github.d0lb33.transplant.test.paddle/made-up.sav" || { echo "FAILED: a save is gone after going back"; exit 1; }
    mv "$d/away"/*.transplant "$data/Documents/"
    # from this game to the one beside it with a controller: the app has to come back by itself, in the other game
    press() { for b in "$@"; do echo "$b" > "$d/pad"; sleep .15; echo 0 > "$d/pad"; sleep .5; done; }
    rm -f "$log"
    echo 0 > "$d/pad"; SIMCTL_CHILD_PE2_PAD="$d/pad" SIMCTL_CHILD_PE2_PLAY=1 SIMCTL_CHILD_PE2_GAME=io.github.d0lb33.transplant.test.orbit sim launch "$id" >/dev/null
    sleep 1; for _ in $(seq 150); do grep -q "60 frames drawn" "$log" 2>/dev/null && break; sleep .1; done; sleep 1
    echo c00 > "$d/pad"; sleep .8; echo 0 > "$d/pad"; sleep 1; press 2 2 10; sleep 1; press 8 10; sleep .5; press 2 10
    for _ in $(seq 150); do grep -q "60 frames drawn" "$log" 2>/dev/null && ! grep -q "Orbit Test\|closing," "$log" && break; sleep .1; done
    if ! grep -q "60 frames drawn" "$log" || grep -q "this is Orbit Test" "$log"; then echo "FAILED: the app did not come back in another game"; tail -5 "${log/Current/Previous}" "$log"; exit 1; fi
    sim uninstall "$id"
fi
echo "library: passed on $where"
