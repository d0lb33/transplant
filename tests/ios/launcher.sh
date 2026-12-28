#!/bin/bash
# launcher.sh catalyst | <booted simulator UDID>: a launcher starts a game, on a Mac or in the simulator.
# Each way for the launcher to end is played through, RUNS times (3). KEEP=folder keeps the build there, and uses it again.
set -eu
. "$(cd "$(dirname "$0")" && pwd)/sandbox.sh"
cd "$(dirname "$0")"
where="${1:?catalyst or a simulator UDID}"; top="$(cd ../.. && pwd)"
if [ -n "${KEEP:-}" ]; then d="$KEEP"; mkdir -p "$d"; else d=$(mktemp -d); trap 'rm -r "$d"' EXIT; fi
llvm="${LLVM_WIN:-/opt/homebrew/opt/llvm/bin}"; py="${PYTHON:-/Applications/DAISY.app/Contents/Resources/py/arm64/bin/python3}"
sdk=iphonesimulator; [ "$where" = catalyst ] && sdk=maccatalyst
id="local.daisy.LauncherTest"
if [ ! -d "$d/$sdk" ]; then
    mkdir -p "$d/game/bin"
    # an import library for each DLL that win.h names, with the size of each function's arguments
    libs=()
    while read -r macro dll; do
        { echo "LIBRARY $dll.dll"; echo EXPORTS; perl -ne 'while (/\b'"$macro"'\([^)]*\) (\w+)\(((?:[^()]|\([^()]*\))*)\);/g) { my ($n, $a, $c, $k) = ($1, $2, 1, 0);
            for (split //, $a) { $k++ if $_ eq "("; $k-- if $_ eq ")"; $c++ if $_ eq "," && !$k } print "$n\@", $a eq "void" ? 0 : 4 * $c, "\n" }' launcher/win.h; } > "$d/$dll.def"
        "$llvm/llvm-dlltool" -m i386 -k -d "$d/$dll.def" -l "$d/$dll.lib"; libs+=("$d/$dll.lib")
    done < <(sed -n 's/^#define \([A-Z]\)(r) .*\/\* \(.*\) \*\/$/\1 \2/p' launcher/win.h)
    mkdir "$d/added"
    clang -target i686-pc-windows-msvc -O2 -fno-stack-protector -c launcher/added.c -o "$d/added.obj"
    "${LLD_LINK:-lld-link}" /dll /nodefaultlib /entry:DllMain "/implib:$d/added.lib" "/out:$d/added/added.dll" "$d/added.obj"; libs+=("$d/added.lib")
    for p in launcher:launcher.exe child:bin/child.exe; do
        clang -target i686-pc-windows-msvc -O2 -fno-stack-protector -c "launcher/${p%%:*}.c" -o "$d/${p%%:*}.obj"
        "${LLD_LINK:-lld-link}" /nodefaultlib /entry:entry /subsystem:windows /base:0x400000 /fixed:no "/out:$d/game/${p#*:}" "$d/${p%%:*}.obj" "${libs[@]}"
    done
    cp "$d/game/bin/child.exe" "$d/game/other.exe"
    "$py" -B "$top/tools/build_ios.py" "$d/game" "$d/$sdk" bin/child.exe --launcher launcher.exe --runtime-dll "$d/added/added.dll" "--args=-added,by the build" --name LauncherTest --bundle-id "$id" \
        --sdk "$sdk" --device-family universal --build > "$d/build.log" 2>&1 || { tail -40 "$d/build.log"; exit 1; }
fi
app="$d/$sdk/Derived/Build/Products/Release-$sdk/LauncherTest.app"
test -f "$app"/Frameworks/GuestLauncher.dylib -o -f "$app"/Contents/Frameworks/GuestLauncher.dylib
# the launcher's library must need nothing of the app: in LiveContainer the app is not the process's program
lib=$(find "$app" -name GuestLauncher.dylib); ! xcrun nm -mu "$lib" | grep -E '_(daisy|pe2)_' | grep -v '_pe2_layer_trace\|_pe2_present_surface'

sim() { xcrun simctl "$1" "$where" "${@:2}"; }
if [ "$sdk" = maccatalyst ]; then data="$HOME/Library/Containers/$id/Data"
else sim install "$app"; data=$(sim get_app_container "$id" data); trap 'sim uninstall "$id" || true; [ -n "${KEEP:-}" ] || rm -r "$d"' EXIT; fi
log="$data/Documents/DAISY Logs/Current.log"
start() { pid=    # with what an app gets in place of a saved setting
    if [ "$sdk" = maccatalyst ]; then PE2_PLAY=1 "$app/Contents/MacOS/LauncherTest" "$@" >/dev/null 2>&1 & pid=$!
    else SIMCTL_CHILD_PE2_PLAY=1 sim launch "$id" "$@" >/dev/null; fi; }
stop() { if [ -n "$pid" ]; then kill "$pid" 2>/dev/null || true; wait "$pid" 2>/dev/null || true; else sim terminate "$id" 2>/dev/null || true; fi; }
play() {    # mode, what the log says at the end
    rm -f "$log"; find "$data" \( -name result.txt -o -name mode.txt \) -delete 2>/dev/null || true
    if [ -n "$1" ]; then printf %s "$1" > "$(dirname "$(find "$data" -name launcher.exe | head -1)")/mode.txt"; fi
    start
    for _ in $(seq 150); do grep -qF "$2" "$log" 2>/dev/null && break; sleep .1; done
    stop
    if ! grep -qF "$2" "$log" || grep -q FAILED "$log" || ! grep -q 'runtime stopped in .* 0 threads left' "$log"; then
        echo "FAILED: ${1:-launcher and game}, on $where"; cut -c1-200 "$log"; exit 1; fi
    [ -z "${PE2_ONE_WINDOW:-}" ] || grep -qF "ran in the game's memory" "$log" || { echo "FAILED: the launcher had memory of its own"; exit 1; }
}
for i in $(seq "${RUNS:-3}"); do for one in "" 1; do       # 1: in the game's memory, as on an iPhone with room for one window
    if [ -n "$one" ]; then export PE2_ONE_WINDOW=1 SIMCTL_CHILD_PE2_ONE_WINDOW=1; else unset PE2_ONE_WINDOW SIMCTL_CHILD_PE2_ONE_WINDOW; fi
    play "" "exited (code 123"; grep -qF 'child: all of it arrived' "$log"
    grep -qF 'unsupported: this program waits for C:\data\bin\child.exe' "$log"
    grep -qF 'cannot start "gone.exe"' "$log"
    play thread "exited (code 123"; play none "closed without starting the game (code 5)"
done; done
# the options written in the launcher's settings replace those of the build, after the ones the launcher gives
rm -f "$log"; find "$data" -name mode.txt -delete 2>/dev/null || true
start -DaisyLaunchOptions '+map "a, b"  -x'
for _ in $(seq 150); do grep -q "exited (code" "$log" 2>/dev/null && break; sleep .1; done; stop
grep -qF 'child: command line: "bin\child.exe" -one "two words" 3 +map "a, b" -x' "$log" && grep -qF 'DAISY launch options, changed in the app: +map "a, b" -x' "$log" ||
    { echo "FAILED: its own launch options"; cut -c1-200 "$log"; exit 1; }
echo "launcher: passed on $where"
