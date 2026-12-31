#!/bin/bash
# switch.sh: a 64-bit Direct3D 11 game is built for the iPhone, for the Mac, and for each again, with the commands a person
# uses. After the first build nothing is translated or compiled again. Then the Mac app, which has the iPhone's code, addresses
# and shaders, runs and draws. RUNS=n: how often it is started (5), as macOS places its own memory elsewhere at each start.
# FIRST=mac builds for the Mac first. KEEP=folder keeps the builds there.
set -euo pipefail
. "$(cd "$(dirname "$0")" && pwd)/sandbox.sh"
cd "$(dirname "$0")/../.."
py="${PYTHON:-/Applications/DAISY.app/Contents/Resources/py/arm64/bin/python3}"
hlslc="${HLSLC:-/Applications/DAISY.app/Contents/Resources/bin/hlslc}"
title="SwitchTest$$"
if [ -n "${KEEP:-}" ]; then tmp="$KEEP"; mkdir -p "$tmp"; else tmp="$(mktemp -d)"; trap 'rm -rf "$tmp"' EXIT; fi
mkdir "$tmp/Game"
lib() { local dll=$1; shift; { echo "LIBRARY $dll.dll"; echo EXPORTS; printf '%s\n' "$@"; } > "$tmp/$dll.def"
    "${LLVM_WIN:-/opt/homebrew/opt/llvm/bin}/llvm-dlltool" -m i386:x86-64 -d "$tmp/$dll.def" -l "$tmp/$dll.lib"; }
lib d3d11 D3D11CreateDevice
lib d3dcompiler_47 D3DReflect
lib kernel32 GetStdHandle WriteFile ExitProcess Sleep
for s in vertex:vs pixel:ps unused:ps compute:cs; do
    "$hlslc" -x hlsl -b dxbc-tpf -p "${s#*:}_5_0" -e "${s%:*}" -o "$tmp/${s%:*}" tests/ios/shaders64/shaders.hlsl
    (cd "$tmp" && xxd -i "${s%:*}" | sed 's/^unsigned char/static const unsigned char/; /^unsigned int/d') >> "$tmp/made.h"
done
clang -target x86_64-pc-windows-msvc -O1 -ffreestanding -fno-stack-protector -mno-stack-arg-probe -I"$tmp" -c tests/ios/shaders64/shaders64.c -o "$tmp/t.obj"
echo 'void entry(void); void (*moved)(void) = entry;' > "$tmp/moved.c"       # an address in its data, so that the program can move
clang -target x86_64-pc-windows-msvc -O1 -c "$tmp/moved.c" -o "$tmp/moved.obj"
"${LLD_LINK:-lld-link}" /nodefaultlib /entry:entry /include:moved /subsystem:windows /dynamicbase /out:"$tmp/Game/shaders64.exe" "$tmp/t.obj" "$tmp/moved.obj" "$tmp/d3d11.lib" "$tmp/d3dcompiler_47.lib" "$tmp/kernel32.lib"
"$py" -I -B - "$PWD" "$tmp" "$title" <<'P'
import pathlib, sys
top, tmp, title = sys.argv[1:]
sys.path.insert(0, top + "/tools")
import port_setup
port_setup.save(pathlib.Path(tmp) / "port", dict(folder=tmp + "/Game", exe="shaders64.exe", bits=64, title=title, files=[], steam="none", steam_app_id=0,
                                                 launch="", touch="xinput", menu_escape=False, game_files="inside", prepared_shaders=True))
P
port="$tmp/port"
build() {       # for what, and whether all of it has to come from the build before
    "$py" -I -B tools/port_setup.py build "$port" --for "$1" > "$tmp/$1.log" 2>&1 || { tail -20 "$tmp/$1.log"; exit 1; }
    "$py" -I -B - "$port/built-$1.json" "$2" <<'P'
import json, sys
c = json.load(open(sys.argv[1]))["cache"]
print(sys.argv[1].rsplit("built-", 1)[1][:-5], {k: v for k, v in c.items() if k != "seconds"}, "in", c["seconds"]["total"], "s", flush=True)
if sys.argv[2] == "reused" and (c["modules_translated"] or c["c_compiled"]):
    sys.exit("FAILED: made again")
P
}
one=library two=mac; [ "${FIRST:-}" = mac ] && one=mac two=library
said() { "$py" -I -B tools/port_setup.py forecast "$port" | "$py" -I -B -c 'import json,sys; f=json.load(sys.stdin)[sys.argv[1]]; print("forecast", sys.argv[1], f); sys.exit(f["state"] != sys.argv[2] and "FAILED: not " + sys.argv[2])' "$1" "$2"; }
said $one first
build $one first
said $one ready; said $two ready       # what the app says before a build
before="$(ls -lT "$port/Builds/Shared/shaders11/shaders.metallib")"
build $two reused; build $one reused; build $two reused
[ "$(ls -lT "$port/Builds/Shared/shaders11/shaders.metallib")" = "$before" ] || { echo "FAILED: the shaders were made again"; exit 1; }
name="$("$py" -c 'import json,sys; print(json.load(open(sys.argv[1]))["app"])' "$port/done-mac.json")"
id="$(plutil -extract CFBundleIdentifier raw "$name/Contents/Info.plist")"
log="$HOME/Library/Containers/$id/Data/Documents/DAISY Logs/Current.log"
nm "$port"/Builds/macOS/App/obj64_maccatalyst/*.s.o > /dev/null
grep -q "Addresses of the modules: the same for a Mac and an iPhone" "$port/mac.log"
for _ in $(seq "${RUNS:-5}"); do
    rm -f "$log"
    PE2_PLAY=1 "$name/Contents/MacOS/$(plutil -extract CFBundleExecutable raw "$name/Contents/Info.plist")" > /dev/null 2>&1 & pid=$!
    for _ in $(seq 100); do sleep .2; grep -q "shaders64: " "$log" 2>/dev/null && break; done
    kill $pid 2>/dev/null || true; wait $pid 2>/dev/null || true
    grep -E "^d3d11|shaders64: |unavailable" "$log" || true
    grep -q "shaders64: passed" "$log" && grep -q "^d3d11: .*, 4 shaders" "$log" && grep -Eq "shaders64.exe at 0x71[0-9a-f]{8}" "$log" || { echo "FAILED: the Mac app"; tail -20 "$log"; exit 1; }
    if grep -E "MISSING SHADER|cannot be rewritten|did not compile" "$log"; then exit 1; fi
done
echo "switch: passed"
