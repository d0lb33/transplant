#!/bin/bash
# files_game.sh <new folder> <booted simulator UDID>: Files Test as a 32-bit, a 64-bit and a Mac game, in the library app of that
# simulator. A person chooses the files: start one with files_game.sh play <folder> <UDID> 32, 64 or mac, open "hello.cps" of
# Transplant's own folder, and save. "files:" lines in its log say what the game was given.
set -eu
. "$(cd "$(dirname "$0")" && pwd)/sandbox.sh"
cd "$(dirname "$0")"; top="$(cd ../.. && pwd)"; id=io.github.d0lb33.transplant.test.filesgame
if [ "$1" = play ]; then
    data=$(xcrun simctl get_app_container "$3" "$id" data)
    SIMCTL_CHILD_PE2_ADD=1 SIMCTL_CHILD_PE2_PLAY=1 SIMCTL_CHILD_PE2_GAME="io.github.d0lb33.transplant.test.files$4" xcrun simctl launch --terminate-running-process "$3" "$id" >/dev/null
    echo "$data/Documents/DAISY Logs/Current.log"; exit
fi
to="$1"; where="$2"; py="${PYTHON:-/Applications/DAISY.app/Contents/Resources/py/arm64/bin/python3}"; llvm="${LLVM_WIN:-/opt/homebrew/opt/llvm/bin}"; lld="${LLD_LINK:-/opt/homebrew/bin/lld-link}"
mkdir -p "$to"/{files32,files64,lib32,lib64,port}
library() { printf 'LIBRARY %s\nEXPORTS\n' "$3" > "$to/$1/$3.def"; printf '%s\n' "${@:4}" >> "$to/$1/$3.def"; "$llvm/llvm-dlltool" -m "$2" -k -d "$to/$1/$3.def" -l "$to/$1/$3.lib"; }
k=(GetStdHandle@4 WriteFile@20 ReadFile@20 ExitProcess@4 Sleep@4 CreateFileA@28 CloseHandle@4); u=(RegisterClassA@4 DefWindowProcA@16 CreateWindowExA@48 PeekMessageA@20 DispatchMessageA@4); c=(GetOpenFileNameA@4 GetSaveFileNameA@4)
library lib32 i386 kernel32.dll "${k[@]}"; library lib32 i386 user32.dll "${u[@]}"; library lib32 i386 comdlg32.dll "${c[@]}"
library lib64 i386:x86-64 kernel32.dll "${k[@]%@*}"; library lib64 i386:x86-64 user32.dll "${u[@]%@*}"; library lib64 i386:x86-64 comdlg32.dll "${c[@]%@*}"
clang -target i686-pc-windows-msvc -O2 -fno-builtin -fno-stack-protector -c files_game.c -o "$to/lib32/g.obj"; "$lld" /nodefaultlib /entry:entry /subsystem:windows /base:0x400000 /fixed:no "/out:$to/files32/files32.exe" "$to/lib32/g.obj" "$to"/lib32/*.lib
clang -target x86_64-pc-windows-msvc -O1 -fno-builtin -fno-stack-protector -mno-stack-arg-probe -c files_game.c -o "$to/lib64/g.obj"; "$lld" /nodefaultlib /entry:entry /subsystem:windows /dynamicbase "/out:$to/files64/files64.exe" "$to/lib64/g.obj" "$to"/lib64/*.lib
"$py" -I -B "$top/tools/build_library.py" app "$to/app" --sdk iphonesimulator --bundle-id "$id" > "$to/app.log" 2>&1 & jobs=($!)
for g in 32 64; do
    { "$py" -I -B "$top/tools/build_ios.py" "$to/files$g" "$to/build$g" "files$g.exe" --auto --name "FilesTest$g" --display-name "Files Test $g" --bundle-id "io.github.d0lb33.transplant.test.files$g" --sdk iphonesimulator --device-family universal &&
      "$py" -I -B "$top/tools/build_library.py" game "$to/build$g" "$to/files$g.transplant"; } > "$to/$g.log" 2>&1 & jobs+=($!)
done
m="$to/Files.app/Contents"; mkdir -p "$m/MacOS"; clang -w -fobjc-arc -arch arm64 -mmacosx-version-min=11.0 files_game.m -framework Cocoa -framework UniformTypeIdentifiers -o "$m/MacOS/files"
echo '{}' | plutil -convert xml1 -o "$m/Info.plist" -; for v in CFBundleExecutable=files CFBundleName=Files CFBundleIdentifier=io.github.d0lb33.transplant.test.filesmac CFBundleShortVersionString=1; do plutil -replace "${v%%=*}" -string "${v#*=}" "$m/Info.plist"; done
TRANSPLANT_LIBRARY_SDK=iphonesimulator python3 -B - "$top" "$to" <<'P'
import pathlib, sys
sys.path.insert(0, sys.argv[1] + "/tools")
import mac_port
d = pathlib.Path(sys.argv[2]); s = mac_port.scan(str(d / "Files.app"))
assert not s["stop"], s["stop"]
port = {k: s[k] for k in ("folder", "exe", "title", "mac_profile", "mac_arch")} | {"launch": ""}
mac_port.build(d / "port", port, d / "filesmac.transplant", None, lambda *a: None)
P
for j in "${jobs[@]}"; do wait "$j" || { tail -20 "$to"/*.log; exit 1; }; done
xcrun simctl install "$where" "$to/app/Derived/Build/Products/Release-iphonesimulator/Transplant.app"
docs="$(xcrun simctl get_app_container "$where" "$id" data)/Documents"; mkdir -p "$docs"; cp "$to"/*.transplant "$docs/"; printf 'hello from a file' > "$docs/hello.cps"; printf no > "$docs/other.xyz"
echo ready
