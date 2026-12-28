#!/bin/bash
# steam64.sh <booted simulator UDID> <App ID>: a 64-bit program starts Steam with the account that owns the game.
# Steam must be open and signed in on this Mac, with an account that owns the App ID.
set -euo pipefail
. "$(cd "$(dirname "$0")" && pwd)/sandbox.sh"
cd "$(dirname "$0")/../.."
udid=$1 app=$2 py="${PYTHON:-python3}" id=local.daisy.Steam64Test
tmp="$(mktemp -d)"
trap 'xcrun simctl uninstall "$udid" $id 2>/dev/null || true; rm -rf "$tmp"' EXIT
mkdir "$tmp/Game"
lib() { local dll=$1; shift; { echo "LIBRARY $dll.dll"; echo EXPORTS; printf '%s\n' "$@"; } > "$tmp/$dll.def"
    "${LLVM_WIN:-/opt/homebrew/opt/llvm/bin}/llvm-dlltool" -m i386:x86-64 -d "$tmp/$dll.def" -l "$tmp/$dll.lib"; }
lib steam_api64 SteamAPI_Init SteamAPI_RestartAppIfNecessary SteamAPI_GetHSteamUser SteamAPI_GetHSteamPipe \
    SteamInternal_CreateInterface SteamInternal_ContextInit SteamAPI_RunCallbacks SteamAPI_Shutdown
lib kernel32 GetStdHandle WriteFile ExitProcess
clang -target x86_64-pc-windows-msvc -O1 -fno-stack-protector -DAPP="$app" -c tests/ios/steam64/steam64.c -o "$tmp/t.obj"
"${LLD_LINK:-lld-link}" /nodefaultlib /entry:entry /subsystem:windows /dynamicbase /out:"$tmp/Game/steam64.exe" "$tmp/t.obj" "$tmp/steam_api64.lib" "$tmp/kernel32.lib"
run() {     # options, then what the log must say
    local want=$1; shift
    rm -rf "$tmp/out"
    "$py" -I -B tools/build_ios.py "$tmp/Game" "$tmp/out" steam64.exe --auto --name Steam64Test --bundle-id $id --device-family universal --sdk iphonesimulator --build "$@" > "$tmp/log" 2>&1 || { tail -20 "$tmp/log"; exit 1; }
    xcrun simctl install "$udid" "$tmp/out/Derived/Build/Products/Release-iphonesimulator/Steam64Test.app"
    SIMCTL_CHILD_PE2_PLAY=1 xcrun simctl launch "$udid" $id > /dev/null
    local log; log="$(xcrun simctl get_app_container "$udid" $id data)/Documents/DAISY Logs/Current.log"
    for _ in $(seq 20); do sleep 1; grep -q "steam64: " "$log" 2>/dev/null && break; done
    grep -E "^steam|steam64" "$log" || tail -20 "$log"
    grep -q "steam64: $want" "$log"
    xcrun simctl terminate "$udid" $id 2>/dev/null || true
}
run passed --steam account --steam-appid "$app"
xcrun simctl uninstall "$udid" $id
# a build without the account has no Steam, whatever the device kept for another build
run "failed at 02" --steam none
