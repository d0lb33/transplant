#!/bin/bash
# Makes "Little Sprout/Little Sprout.exe" from sprout.c. Needs LLVM and LLD, as tests/ios/library/games.sh does.
set -eu
cd "$(dirname "$0")"
llvm="${LLVM_WIN:-/opt/homebrew/opt/llvm/bin}"; lld="${LLD_LINK:-/opt/homebrew/bin/lld-link}"
tmp="$(mktemp -d)"; trap 'rm -r "$tmp"' EXIT
library() { printf 'LIBRARY %s\nEXPORTS\n' "$1" > "$tmp/$1.def"; printf '%s\n' "${@:2}" >> "$tmp/$1.def"; "$llvm/llvm-dlltool" -m i386 -k -d "$tmp/$1.def" -l "$tmp/$1.lib"; }
library kernel32.dll ExitProcess@4 GetTickCount@0 lstrlenA@4 GetCommandLineA@0 CreateFileA@28 ReadFile@20 WriteFile@20 CloseHandle@4 GetStdHandle@4
library user32.dll RegisterClassA@4 DefWindowProcA@16 CreateWindowExA@48 PeekMessageA@20 DispatchMessageA@4 GetAsyncKeyState@4
library d3d9.dll Direct3DCreate9@4
library dsound.dll DirectSoundCreate8@12
library xinput1_3.dll XInputGetState@8
clang -target i686-pc-windows-msvc -O2 -fno-stack-protector -Wno-deprecated-non-prototype -c sprout.c -o "$tmp/sprout.obj"
"$lld" /nodefaultlib /entry:entry /subsystem:windows /base:0x400000 /fixed:no /Brepro "/out:Little Sprout/Little Sprout.exe" "$tmp/sprout.obj" "$tmp"/*.lib
