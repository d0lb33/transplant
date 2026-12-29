#!/bin/bash
# window.sh: a small game that changes between a window and full screen, for Direct3D 9 (32 and 64 bits), 11 and 12, as a Mac app. Its Mac window has to follow:
# into full screen for a window without a frame and for the swap chain's own full screen, and back. It takes the screen for about half a minute for each.
# API="11 12" runs only those. KEEP=folder keeps the apps there, to look at them by hand.
set -euo pipefail
. "$(cd "$(dirname "$0")" && pwd)/sandbox.sh"
unset TRANSPLANT_CONTAINERS       # the apps are started, and have real containers with the test's own IDs
cd "$(dirname "$0")/../.."
py="${PYTHON:-/Applications/DAISY.app/Contents/Resources/py/arm64/bin/python3}"; llvm="${LLVM_WIN:-/opt/homebrew/opt/llvm/bin}"
if [ -n "${KEEP:-}" ]; then tmp="$KEEP"; mkdir -p "$tmp"; else tmp="$(mktemp -d)"; trap 'rm -rf "$tmp"' EXIT; fi
make() {       # its name, the API, the bits
    local d="$tmp/$1" bits="$3" m target flags=(); mkdir -p "$d/Game"
    if [ "$bits" = 64 ]; then m=i386:x86-64; target=x86_64-pc-windows-msvc; flags=(/dynamicbase /include:moved); else m=i386; target=i686-pc-windows-msvc; flags=(/base:0x400000 /fixed:no); fi
    lib() { local dll=$1; shift; { echo "LIBRARY $dll.dll"; echo EXPORTS; for f in "$@"; do if [ "$bits" = 64 ]; then echo "${f%@*}"; else echo "$f"; fi; done; } > "$d/$dll.def"
        "$llvm/llvm-dlltool" -m $m $([ "$bits" = 64 ] || echo -k) -d "$d/$dll.def" -l "$d/$dll.lib"; }
    lib kernel32 ExitProcess@4 GetTickCount@0 GetCommandLineA@0 Sleep@4 WriteFile@20 GetStdHandle@4 GetModuleHandleA@4
    lib user32 RegisterClassA@4 DefWindowProcA@16 CreateWindowExA@48 PeekMessageA@20 DispatchMessageA@4 SetWindowPos@28 GetSystemMetrics@4 GetClientRect@8 $([ "$bits" = 64 ] && echo SetWindowLongPtrA || echo SetWindowLongA@12)
    case $2 in 9) lib d3d9 Direct3DCreate9@4;; 11) lib d3d11 D3D11CreateDeviceAndSwapChain;; 12) lib d3d12 D3D12CreateDevice; lib dxgi CreateDXGIFactory1;; esac
    clang -target $target -DAPI=$2 -O1 -ffreestanding -fno-builtin -fno-stack-protector -mno-stack-arg-probe -Wno-deprecated-non-prototype -c tests/ios/window/window.c -o "$d/window.obj"
    "${LLD_LINK:-lld-link}" /nodefaultlib /entry:entry /subsystem:windows "${flags[@]}" /out:"$d/Game/window.exe" "$d/window.obj" "$d"/*.lib
    "$py" -I -B - "$PWD" "$d" "WindowTest$1" "$bits" <<'P'
import pathlib, sys
top, tmp, title, bits = sys.argv[1:]
sys.path.insert(0, top + "/tools")
import port_setup
port_setup.save(pathlib.Path(tmp) / "port", dict(folder=tmp + "/Game", exe="window.exe", bits=int(bits), title=title, files=[], steam="none", steam_app_id=0,
                                                 launch="", touch="xinput", menu_escape=False, game_files="inside", prepared_shaders=False))
P
    "$py" -I -B tools/port_setup.py build "$d/port" --for mac > "$d/build.log" 2>&1 || { tail -20 "$d/build.log"; exit 1; }
}
run() {        # its name, the steps
    app="$("$py" -c 'import json,sys; print(json.load(open(sys.argv[1]))["app"])' "$tmp/$1/port/done-mac.json")"; id="$(plutil -extract CFBundleIdentifier raw "$app/Contents/Info.plist")"
    log="$HOME/Library/Containers/$id/Data/Documents/DAISY Logs/Current.log"; rm -f "$log"
    defaults delete "$HOME/Library/Containers/$id/Data/Library/Preferences/$id.plist" 2>/dev/null || true       # the app remembers full screen of an earlier run
    open -n --env DAISY_OPTIONS="steps=$2" --env PE2_PLAY=1 "$app"
    for _ in $(seq 60); do sleep 1; grep -q "the last step\|FAILED" "$log" 2>/dev/null && break; done
    sleep 3; pkill -9 -f "$app/Contents/MacOS/" || true
    grep -E "^window test: |^mac window: " "$log" || true
    grep -q "the last step" "$log" || { echo "FAILED: $1"; tail -20 "$log"; exit 1; }
}
follows() { [ "$(grep -E "^mac window: (full screen|in a window)$" "$log" | cut -c13- | tr '\n' ',')" = "$1" ] || { echo "FAILED: the Mac's window did not follow"; exit 1; }; }
for one in ${API:-9 932 11 12}; do
    case $one in 932) make "$one" 9 32;; *) make "$one" "$one" 64;; esac
    echo "-- Direct3D ${one%32}, $([ "$one" = 932 ] && echo 32 || echo 64) bits"
    run "$one" "sbwfs"; follows "full screen,in a window,full screen,in a window,"
done
echo "window: passed"
