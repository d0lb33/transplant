#!/bin/bash
# shaders12.sh <booted simulator UDID, or mac>: a 64-bit Direct3D 12 program draws and computes with shaders the app was not built with
# (tools/build_ios.py --device-shaders). The second launch has them from the first, and with W64_MAKE12=0 they are missing.
# DXC is the compiler in the DAISY app; the program gets its shaders already compiled, as a game does. KEEP=<folder> keeps the build.
set -euo pipefail
. "$(cd "$(dirname "$0")" && pwd)/sandbox.sh"
cd "$(dirname "$0")/../.."
sdk= udid=$1 py="${PYTHON:-python3}" id=local.daisy.Shaders12Test
dxc="${DXC:-/Applications/DAISY.app/Contents/Resources/kit/sc/bin/dxc}"
tmp="${KEEP:-$(mktemp -d)}"; mkdir -p "$tmp/Game"
[ "$udid" = mac ] && sdk=maccatalyst || sdk=iphonesimulator
clean() { [ "$udid" = mac ] || xcrun simctl uninstall "$udid" $id 2>/dev/null || true; [ -n "${KEEP:-}" ] || rm -rf "$tmp"; }
trap clean EXIT
lib() { local dll=$1; shift; { echo "LIBRARY $dll.dll"; echo EXPORTS; printf '%s\n' "$@"; } > "$tmp/$dll.def"
    "${LLVM_WIN:-/opt/homebrew/opt/llvm/bin}/llvm-dlltool" -m i386:x86-64 -d "$tmp/$dll.def" -l "$tmp/$dll.lib"; }
lib d3d12 D3D12CreateDevice
lib kernel32 GetStdHandle WriteFile ExitProcess Sleep
for s in vertex:vs pixel:ps compute:cs; do "$dxc" -T "${s#*:}_6_0" -E "${s%:*}" -Qstrip_rootsignature -Fo "$tmp/${s%:*}" tests/ios/shaders12/shaders.hlsl > /dev/null; done
"$dxc" -T rootsig_1_1 -E RS -Fo "$tmp/root" tests/ios/shaders12/shaders.hlsl > /dev/null
rm -f "$tmp/made.h"
for s in vertex pixel compute root; do (cd "$tmp" && xxd -i $s | sed 's/^unsigned char/static const unsigned char/; /^unsigned int/d') >> "$tmp/made.h"; done
clang -target x86_64-pc-windows-msvc -O1 -ffreestanding -fno-stack-protector -mno-stack-arg-probe -I"$tmp" -c tests/ios/shaders12/shaders12.c -o "$tmp/t.obj"
"${LLD_LINK:-lld-link}" /nodefaultlib /entry:entry /subsystem:windows /dynamicbase /out:"$tmp/Game/shaders12.exe" "$tmp/t.obj" "$tmp/d3d12.lib" "$tmp/kernel32.lib"
"$py" -I -B tools/build_ios.py "$tmp/Game" "$tmp/out" shaders12.exe --auto --name Shaders12Test --bundle-id $id --device-family universal --sdk $sdk --device-shaders --build > "$tmp/log" 2>&1 || { tail -20 "$tmp/log"; exit 1; }
app="$tmp/out/Derived/Build/Products/Release-$sdk/Shaders12Test.app"
test -s "$(find "$app" -name ShaderTranslatorLicenses.txt)"
if [ "$udid" = mac ]; then data=~/Library/Containers/$id/Data; rm -rf "$data/Library/Application Support/Shaders12Test" 2>/dev/null || true
else xcrun simctl install "$udid" "$app"; fi
run() {     # what the program says, what else the log must say, the rest: settings
    local end=$1 more=$2 log; shift 2
    if [ "$udid" = mac ]; then log="$data/Documents/DAISY Logs/Current.log"; rm -f "$log" 2>/dev/null || true; env PE2_PLAY=1 "$@" "$app/Contents/MacOS/Shaders12Test" > "$tmp/run" 2>&1 & pid=$!
    else env SIMCTL_CHILD_PE2_PLAY=1 "${@/#/SIMCTL_CHILD_}" xcrun simctl launch "$udid" $id > /dev/null; log="$(xcrun simctl get_app_container "$udid" $id data)/Documents/DAISY Logs/Current.log"; rm -f "$log.old"; fi
    for _ in $(seq 40); do sleep 1; grep -q "shaders12: " "$log" 2>/dev/null && break; done
    grep -E "^d3d12|shaders12: " "$log" || tail -20 "$log"
    grep -q "shaders12: $end" "$log"; grep -qE "$more" "$log"
    if [ "$udid" = mac ]; then kill $pid 2>/dev/null || true; wait $pid 2>/dev/null || true; else xcrun simctl terminate "$udid" $id 2>/dev/null || true; rm -f "$log"; fi
}
run passed "made cs_.* here" W64_MAKE12=first
again="$(run passed "shaders12: passed" W64_MAKE12=first)"; echo "$again"
if grep -q "d3d12: made" <<< "$again"; then echo "The second launch made them again"; exit 1; fi
[ "$udid" = mac ] || run "failed at 12" "d3d12: .*(missing|MISSING)" W64_MAKE12=0
