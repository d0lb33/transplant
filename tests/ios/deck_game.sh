#!/bin/bash
# deck_game.sh <new folder> <folder of library/games.sh>: Deck Test for 32-bit and 64-bit, as programs and as packages for a
# simulator's library app. They start with the trackpad and WASD on the screen, and log all input that arrives.
set -eu
. "$(cd "$(dirname "$0")" && pwd)/sandbox.sh"
cd "$(dirname "$0")"
to="${1:?new folder}"; games="${2:?folder of games.sh}"; top="$(cd ../.. && pwd)"; py="${PYTHON:-/Applications/DAISY.app/Contents/Resources/py/arm64/bin/python3}"
llvm="${LLVM_WIN:-/opt/homebrew/opt/llvm/bin}"; lld="${LLD_LINK:-/opt/homebrew/bin/lld-link}"
mkdir -p "$to"/{deck32,deck64,lib32,lib64}
library() { printf 'LIBRARY %s\nEXPORTS\n' "$3" > "$to/$1/$3.def"; printf '%s\n' "${@:4}" >> "$to/$1/$3.def"; "$llvm/llvm-dlltool" -m "$2" -k -d "$to/$1/$3.def" -l "$to/$1/$3.lib"; }
user=(RegisterClassA@4 DefWindowProcA@16 CreateWindowExA@48 PeekMessageA@20 DispatchMessageA@4 TranslateMessage@4 GetAsyncKeyState@4 GetCursorPos@4 SetCursorPos@8 ShowCursor@4 RegisterRawInputDevices@12 GetRawInputData@20)
library lib32 i386 kernel32.dll ExitProcess@4 WriteFile@20 GetStdHandle@4; library lib32 i386 user32.dll "${user[@]}"; library lib32 i386 d3d9.dll Direct3DCreate9@4
library lib64 i386:x86-64 kernel32.dll ExitProcess WriteFile GetStdHandle; library lib64 i386:x86-64 user32.dll "${user[@]%@*}"; library lib64 i386:x86-64 d3d11.dll D3D11CreateDeviceAndSwapChain
clang -target i686-pc-windows-msvc -O2 -fno-stack-protector -Wno-deprecated-non-prototype -c deck_game.c -o "$to/lib32/g.obj"
"$lld" /nodefaultlib /entry:entry /subsystem:windows /base:0x400000 /fixed:no "/out:$to/deck32/deck32.exe" "$to/lib32/g.obj" "$to"/lib32/*.lib
clang -target x86_64-pc-windows-msvc -O1 -fno-stack-protector -mno-stack-arg-probe -I"$games/lib64" -c deck_game.c -o "$to/lib64/g.obj"
"$lld" /nodefaultlib /entry:entry /subsystem:windows /dynamicbase "/out:$to/deck64/deck64.exe" "$to/lib64/g.obj" "$to"/lib64/*.lib
shaders="$(dirname "$games")/shaders11"
for g in 32 64; do
    more=(--touch-input keyboard); [ $g = 64 ] && more=(--d3d11-shaders "$shaders")
    "$py" -I -B "$top/tools/build_ios.py" "$to/deck$g" "$to/build$g" "deck$g.exe" --auto --name "DeckTest$g" --display-name "Deck Test $g" --bundle-id "io.github.d0lb33.transplant.test.deck$g" \
        --controls wasd --sdk iphonesimulator --device-family universal ${more[@]+"${more[@]}"} > "$to/$g.log" 2>&1 || { tail -30 "$to/$g.log"; exit 1; }
    rm -f "$to/Deck Test $g.transplant"; "$py" -I -B "$top/tools/build_library.py" game "$to/build$g" "$to/Deck Test $g.transplant" >> "$to/$g.log" 2>&1 || { tail -30 "$to/$g.log"; exit 1; }
done
