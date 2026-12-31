#!/bin/bash
# switch32.sh: as switch.sh, for a 32-bit Direct3D 9 game. The Mac app runs and notes the shaders that it met. The iPhone's build
# compiles them, and the next Mac build takes that library: its app finds them all there and reads the right colors back.
# KEEP=folder keeps the builds there.
set -euo pipefail
. "$(cd "$(dirname "$0")" && pwd)/sandbox.sh"
unset TRANSPLANT_CONTAINERS       # the Mac app is started, and has a real container with the test's own ID
cd "$(dirname "$0")/../.."
py="${PYTHON:-/Applications/DAISY.app/Contents/Resources/py/arm64/bin/python3}"
if [ -n "${KEEP:-}" ]; then tmp="$KEEP"; mkdir -p "$tmp"; else tmp="$(mktemp -d)"; trap 'rm -rf "$tmp"' EXIT; fi
mkdir "$tmp/Game"
lib() { local dll=$1; shift; { echo "LIBRARY $dll.dll"; echo EXPORTS; printf '%s\n' "$@"; } > "$tmp/$dll.def"
    "${LLVM_WIN:-/opt/homebrew/opt/llvm/bin}/llvm-dlltool" -m i386 -k -d "$tmp/$dll.def" -l "$tmp/$dll.lib"; }
lib kernel32 ExitProcess@4 Sleep@4 GetStdHandle@4 WriteFile@20
lib user32 RegisterClassA@4 DefWindowProcA@16 CreateWindowExA@48 PeekMessageA@20 DispatchMessageA@4
lib d3d9 Direct3DCreate9@4
clang -target i686-pc-windows-msvc -O1 -ffreestanding -fno-stack-protector -Wno-deprecated-non-prototype -c tests/ios/switch/paint.c -o "$tmp/paint.obj"
"${LLD_LINK:-lld-link}" /nodefaultlib /entry:entry /subsystem:windows /base:0x400000 /fixed:no /out:"$tmp/Game/paint.exe" "$tmp/paint.obj" "$tmp"/{kernel32,user32,d3d9}.lib
"$py" -I -B - "$PWD" "$tmp" "PaintTest$$" <<'P'
import pathlib, sys
top, tmp, title = sys.argv[1:]
sys.path.insert(0, top + "/tools")
import port_setup
port_setup.save(pathlib.Path(tmp) / "port", dict(folder=tmp + "/Game", exe="paint.exe", bits=32, title=title, files=[], steam="none", steam_app_id=0,
                                                 launch="", touch="xinput", menu_escape=False, game_files="inside", prepared_shaders=True))
P
port="$tmp/port"
build() {       # for what, and whether all of its code has to come from the build before
    "$py" -I -B tools/port_setup.py build "$port" --for "$1" > "$tmp/$1.log" 2>&1 || { tail -20 "$tmp/$1.log"; exit 1; }
    "$py" -I -B - "$port/built-$1.json" "$2" <<'P'
import json, sys
c = json.load(open(sys.argv[1]))["cache"]
print(sys.argv[1].rsplit("built-", 1)[1][:-5], {k: v for k, v in c.items() if k != "seconds"}, "in", c["seconds"]["total"], "s", flush=True)
if sys.argv[2] == "reused" and (c["modules_translated"] or c["c_compiled"]):
    sys.exit("FAILED: made again")
P
}
run() {
    app="$("$py" -c 'import json,sys; print(json.load(open(sys.argv[1]))["app"])' "$port/done-mac.json")"
    log="$HOME/Library/Containers/$(plutil -extract CFBundleIdentifier raw "$app/Contents/Info.plist")/Data/Documents/DAISY Logs/Current.log"
    rm -f "$log"
    PE2_PLAY=1 "$app/Contents/MacOS/$(plutil -extract CFBundleExecutable raw "$app/Contents/Info.plist")" > /dev/null 2>&1 & pid=$!
    for _ in $(seq 150); do sleep .2; grep -q "^paint: " "$log" 2>/dev/null && break; done
    kill $pid 2>/dev/null || true; wait $pid 2>/dev/null || true
    grep -E "^d3d: |^paint: " "$log" || true
    grep -q "^paint: passed" "$log" || { echo "FAILED: the Mac app"; tail -20 "$log"; exit 1; }
}
build mac first; run
for t in mac library; do        # what the app says before the next build
    "$py" -I -B tools/port_setup.py forecast "$port" | "$py" -I -B -c 'import json,sys; f=json.load(sys.stdin)[sys.argv[1]]; print("forecast", sys.argv[1], f); sys.exit(f["state"] != "ready" and "FAILED: not ready")' $t
done
build library reused
made="$(ls "$port"/Builds/iOS/App/shaders-air 2>/dev/null | grep -c '\.air$' || true)"
[ "$made" -ge 2 ] || { echo "FAILED: the iPhone's build has $made of the shaders that the Mac met"; exit 1; }
build mac reused
lib="$app/Contents/Resources/shaders.metallib"
[ "$(xxd -s 11 -l 1 -p "$lib")" = 82 ] || { echo "FAILED: not a library for iOS"; exit 1; }
run
grep -q "shader library loaded" "$log" || { echo "FAILED: the library"; exit 1; }
if grep -E "d3d: variant|MISSING SHADER" "$log"; then echo "FAILED: a shader was made again"; exit 1; fi
echo "switch32: passed"
