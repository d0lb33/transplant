#!/bin/bash
# shaders64.sh <booted simulator UDID>: a 64-bit Direct3D 11 program draws and computes with shaders the app was not built with.
# Then the shaders are taken out of the program's own file and built in, as tools/port_setup.py does, and none is made.
# HLSLC is the compiler in the DAISY app (vkd3d-shader); the program gets its shaders already compiled, as a game does.
set -euo pipefail
. "$(cd "$(dirname "$0")" && pwd)/sandbox.sh"
cd "$(dirname "$0")/../.."
udid=$1 py="${PYTHON:-python3}" id=local.daisy.Shaders64Test
hlslc="${HLSLC:-/Applications/DAISY.app/Contents/Resources/bin/hlslc}"
tmp="$(mktemp -d)"
trap 'xcrun simctl uninstall "$udid" $id 2>/dev/null || true; rm -rf "$tmp"' EXIT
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
"${LLD_LINK:-lld-link}" /nodefaultlib /entry:entry /subsystem:windows /dynamicbase /out:"$tmp/Game/shaders64.exe" "$tmp/t.obj" "$tmp/d3d11.lib" "$tmp/d3dcompiler_47.lib" "$tmp/kernel32.lib"
app() {
    "$py" -I -B tools/build_ios.py "$tmp/Game" "$tmp/out" shaders64.exe --auto --name Shaders64Test --bundle-id $id --device-family universal --sdk iphonesimulator --build "$@" > "$tmp/log" 2>&1 || { tail -20 "$tmp/log"; exit 1; }
    xcrun simctl install "$udid" "$tmp/out/Derived/Build/Products/Release-iphonesimulator/Shaders64Test.app"
}
app
run() {     # what else the log must say
    SIMCTL_CHILD_PE2_PLAY=1 xcrun simctl launch "$udid" $id > /dev/null
    local log; log="$(xcrun simctl get_app_container "$udid" $id data)/Documents/DAISY Logs/Current.log"
    for _ in $(seq 20); do sleep 1; grep -q "shaders64: " "$log" 2>/dev/null && break; done
    grep -E "^d3d11|shaders64: " "$log" || tail -20 "$log"
    grep -q "shaders64: passed" "$log"; grep -q "$1" "$log"
    if grep -E "MISSING SHADER|cannot be rewritten|did not compile" "$log"; then exit 1; fi
    xcrun simctl terminate "$udid" $id 2>/dev/null || true
    rm -f "$log"
}
run "shaders64: passed"
run "3 shaders of earlier runs are made ahead"      # the one that was created and never drawn with is not among them
xcrun simctl uninstall "$udid" $id
"$py" -I -B tools/find_d3d11_shaders.py "$tmp/Game" "$tmp/found"
"$py" -I -B tools/build_dx11lib.py "$tmp/found" "$tmp/library" --sdk iphonesimulator
rm -rf "$tmp/out"
app --d3d11-shaders "$tmp/library"
run "GPU, 4 shaders"
[ ! -s "$(xcrun simctl get_app_container "$udid" $id data)/Library/Caches/Direct3D 11 shaders.txt" ]
