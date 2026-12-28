#!/bin/bash
# mac_game.sh <booted simulator UDID>: a Mac game of our own (mac_kit/checks.m), packaged as any other and played twice in the
# library app. It says itself what works: preferences, saves, home, memory, window, key, click, Metal, sound and its end.
# KEEP=folder keeps the build there, and uses its app again. ARCH=x86_64 makes it an Intel game, which is translated.
set -eu
. "$(cd "$(dirname "$0")" && pwd)/sandbox.sh"
cd "$(dirname "$0")"
where="${1:?simulator UDID}"; top="$(cd ../.. && pwd)"; id=io.github.d0lb33.transplant.test.macgametest; arch="${ARCH:-arm64}"
if [ -n "${KEEP:-}" ]; then d="$KEEP"; mkdir -p "$d"; else d=$(mktemp -d); trap 'rm -r "$d"' EXIT; fi
game="$d/Checks.app/Contents"; mkdir -p "$game/MacOS" "$game/Resources/PlugIns" "$game/Frameworks"; printf level > "$game/Resources/level.txt"
cc=(xcrun clang -w -arch "$arch" -mmacosx-version-min=11.0); lib="$game/Frameworks/libhelper.dylib"
"${cc[@]}" -dynamiclib mac_kit/helper.c -install_name @rpath/libhelper.dylib -o "$lib"; "${cc[@]}" -bundle -Dhelper=plugged mac_kit/helper.c -o "$game/Resources/PlugIns/extra.so"
"${cc[@]}" -std=c++17 -c mac_kit/words.cpp -o "$d/words.o"
"${cc[@]}" -fobjc-arc mac_kit/checks.m "$d/words.o" -lc++ "$lib" -Wl,-rpath,@executable_path/../Frameworks -framework Cocoa -framework Metal -framework MetalKit -framework CoreVideo -framework QuartzCore -framework GameController -framework IOKit -framework AudioToolbox -o "$game/MacOS/checks"
for v in CFBundleExecutable=checks CFBundleName=Checks CFBundleIdentifier=io.github.d0lb33.transplant.test.checks CFBundleShortVersionString=1; do plutil -replace "${v%%=*}" -string "${v#*=}" "$game/Info.plist" 2>/dev/null ||
    { echo '{}' | plutil -convert xml1 -o "$game/Info.plist" -; plutil -replace "${v%%=*}" -string "${v#*=}" "$game/Info.plist"; }; done
app="$d/app/Derived/Build/Products/Release-iphonesimulator/Transplant.app"
([ -n "${KEEP:-}" ] && [ -d "$app" ] || python3 -B "$top/tools/build_library.py" app "$d/app" --sdk iphonesimulator --bundle-id "$id" > "$d/app.log" 2>&1 || { tail -40 "$d/app.log"; exit 1; }) & a=$!
TRANSPLANT_LIBRARY_SDK=iphonesimulator python3 -B - "$top" "$d" <<'P'
import pathlib, sys
sys.path.insert(0, sys.argv[1] + "/tools")
import mac_port
d = pathlib.Path(sys.argv[2]); (d / "port").mkdir(exist_ok=True); s = mac_port.scan(str(d / "Checks.app"))
assert not s["stop"], s["stop"]
port = {k: s[k] for k in ("folder", "exe", "title", "mac_profile", "mac_arch")} | {"launch": ""}
mac_port.build(d / "port", port, d / "Checks.transplant", None, lambda *a: None)
P
wait "$a"
sim() { xcrun simctl "$1" "$where" "${@:2}"; }
sim uninstall "$id" 2>/dev/null || true
sim install "$app"; data=$(sim get_app_container "$id" data); mkdir -p "$data/Documents"; cp "$d/Checks.transplant" "$data/Documents/"
log="$data/Documents/DAISY Logs/Current.log"; bad=0
for run in 1 2; do
    SIMCTL_CHILD_PE2_ADD=1 SIMCTL_CHILD_PE2_PLAY=1 SIMCTL_CHILD_PE2_GAME=io.github.d0lb33.transplant.test.checks xcrun simctl launch --terminate-running-process "$where" "$id" >/dev/null
    for _ in $(seq 40); do grep -q "^check run $run\$" "$log" 2>/dev/null && grep -q "^check end" "$log" && break; sleep .5; done
    sleep 1; [ "$run" = 1 ] || sleep 4; cp "$log" "$d/run$run.log"; grep "^check" "$d/run$run.log" || true
    grep -q "^check run $run\$" "$d/run$run.log" && grep -q "^check end" "$d/run$run.log" && [ "$(grep -c '^check .*: ok$' "$d/run$run.log")" = $((38 - run)) ] && ! grep -q "^check .*FAILED" "$d/run$run.log" || bad=1
    jobs=$(xcrun simctl spawn "$where" launchctl list); [[ "$jobs" = *"$id"* ]] || { echo "The app closed with the game"; bad=1; }
done
sim terminate "$id" 2>/dev/null || true; sim uninstall "$id"
[ "$bad" = 0 ] && echo "A Mac game works ($arch)" || { echo "A check failed"; exit 1; }
