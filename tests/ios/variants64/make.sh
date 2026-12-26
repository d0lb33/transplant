#!/bin/bash
# A replacement executable, a proxy with a PE forwarder, two plug-ins and a DLL that refuses to start.
set -euo pipefail
cd "$(dirname "$0")"
work="$1"
mkdir -p "$work/Game" "$work/Overlay/One" "$work/Overlay/Two"
cp ../../ipados64/data/probe64.exe "$work/Game/"
echo adjacent > "$work/Overlay/near.txt"
printf '%s\n' 'LIBRARY kernel32.dll' EXPORTS GetLastError LoadLibraryA LoadLibraryExA GetProcAddress GetModuleFileNameA GetFileAttributesA GetStdHandle WriteFile ExitProcess > "$work/kernel32.def"
"${LLVM_WIN:-/opt/homebrew/opt/llvm/bin}/llvm-dlltool" -m i386:x86-64 -d "$work/kernel32.def" -l "$work/kernel32.lib"
printf '%s\n' 'LIBRARY normaliz.dll' EXPORTS IdnToAscii > "$work/normaliz.def"
"${LLVM_WIN:-/opt/homebrew/opt/llvm/bin}/llvm-dlltool" -m i386:x86-64 -d "$work/normaliz.def" -l "$work/normaliz.lib"
printf '%s\n' 'LIBRARY version.dll' EXPORTS 'GetFileVersionInfoSizeA=VERSION.GetFileVersionInfoSizeA' > "$work/version.def"
compile() { clang -target x86_64-pc-windows-msvc -O1 -fno-stack-protector -c "$@" -o "$work/t.obj"; }
link() { "${LLD_LINK:-lld-link}" /nodefaultlib /subsystem:windows /dynamicbase "$work/t.obj" "$@"; }
dll() {
    compile dll.c -DVALUE="$1"
    link /dll /entry:start /implib:"$work/$1.lib" /out:"$work/Overlay/$2" "${@:3}"
}
dll 42 version.dll /def:"$work/version.def"
dll 1 One/plugin.dll
dll 2 Two/plugin.dll
dll 0 broken.dll
if [[ "${2:-}" = own ]]; then
    dll 9 steam_api64.dll
    compile main.c -DOWN
else
    compile main.c
fi
link /entry:entry /out:"$work/Overlay/alternate.exe" "$work/kernel32.lib" "$work/normaliz.lib" "$work/42.lib"
