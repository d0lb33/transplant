#!/bin/bash
# The Transplant app gives a Mac game its files, so that the game asks for nothing: at the first start, from the Finder after that,
# with the zip at another place, and from the folder when no zip was made. When the zip or its drive is away, Transplant says so first.
#   tests/ios/mac_files.sh [a Transplant.app that build.sh --test made]
set -euo pipefail
. "$(cd "$(dirname "$0")" && pwd)/sandbox.sh"
unset TRANSPLANT_CONTAINERS       # a real app is started, which has a real container with the test's own ID
cd "$(dirname "$0")/../.."
py="${PYTHON:-/Applications/DAISY.app/Contents/Resources/py/arm64/bin/python3}"; tmp="$(mktemp -d)"; app=
over() { for p in $([ -z "$app" ] || pgrep -f "$app/Contents/MacOS/"); do kill "$p"; while kill -0 "$p" 2>/dev/null; do sleep .1; done; done; }
trap 'over; rm -r "$tmp"' EXIT
made="${1:-}"; if [ -z "$made" ]; then app/transplant/build.sh --test "$tmp/app" > /dev/null; made="$tmp/app/Transplant.app"; fi
mkdir "$tmp/Game"
{ echo "LIBRARY kernel32.dll"; echo EXPORTS; printf '%s\n' GetStdHandle WriteFile Sleep CreateFileA ReadFile SetFilePointer; } > "$tmp/k.def"
"${LLVM_WIN:-/opt/homebrew/opt/llvm/bin}/llvm-dlltool" -m i386:x86-64 -d "$tmp/k.def" -l "$tmp/k.lib"
clang -target x86_64-pc-windows-msvc -O1 -ffreestanding -fno-stack-protector -mno-stack-arg-probe -c tests/ios/mac_files.c -o "$tmp/t.obj"
"${LLD_LINK:-lld-link}" /nodefaultlib /entry:entry /include:moved /subsystem:windows /dynamicbase /out:"$tmp/Game/probe.exe" "$tmp/t.obj" "$tmp/k.lib"
"$py" -I -B - "$PWD" "$tmp" <<'P'
import pathlib, sys
top, tmp = sys.argv[1], pathlib.Path(sys.argv[2])
sys.path.insert(0, top + "/tools")
import port_setup
(tmp / "Game/large.bin").write_bytes(b"first" + bytes(3 << 20) + b"last")
port_setup.save(tmp / "port", dict(folder=str(tmp / "Game"), exe="probe.exe", bits=64, title="MacFilesTest", files=[], steam="none", steam_app_id=0,
                                   launch="", touch="xinput", menu_escape=False, game_files="blocks", prepared_shaders=True))
P
port="$tmp/port"
"$py" -I -B tools/port_setup.py build "$port" --for mac > "$tmp/log" 2>&1 || { tail -20 "$tmp/log"; exit 1; }
read_done() { "$py" -c 'import json,sys; print(json.load(open(sys.argv[1]))[sys.argv[2]])' "$port/done-mac.json" "$1"; }
app="$(read_done app)"; zip="$(read_done zip)"; id="$(plutil -extract CFBundleIdentifier raw "$app/Contents/Info.plist")"
data="$HOME/Library/Containers/$id/Data"; log="$data/Documents/DAISY Logs/Current.log"
fresh() { rm -rf "$data/Library/Application Support/$(plutil -extract CFBundleName raw "$app/Contents/Info.plist")"; }
transplant() { SNAPSHOT_OPEN="$port" "$made/Contents/MacOS/Transplant" -ApplePersistenceIgnoreState YES 2>/dev/null; }
plays() { for _ in $(seq 60); do grep -aq "^probe: large first last" "$log" 2>/dev/null && { echo "ok: $1"; over; rm -f "$log"; return; }; sleep .25; done; echo "FAILED: $1"; tail -5 "$log" 2>/dev/null; exit 1; }
says() { local now; now="$(transplant)"; [[ "$now" == "$1"* ]] && echo "ok: $1" || { echo "FAILED: $now"; exit 1; }; }
moved() { "$py" - "$port" "$1" <<'P'
import json, pathlib, sys
port, zip = pathlib.Path(sys.argv[1]), sys.argv[2]
d = json.loads((port / "done-mac.json").read_text()); d["zip"] = zip; (port / "done-mac.json").write_text(json.dumps(d))
(port / "zip.json").write_text(json.dumps({"blocks": {"zip": zip, "game": []}} if zip else {}))
P
}
rm -f "$log"; fresh
transplant > /dev/null; plays "the first start, from Transplant"
open -n "$app"; plays "from the Finder"
mkdir "$tmp/other"; cp "$zip" "$tmp/other/again.zip"; rm "$zip"
says "The zip of MacFilesTest is gone"
moved "$tmp/other/again.zip"; transplant > /dev/null; plays "the zip is at another place"
moved "/Volumes/No Such Drive/again.zip"; says "Connect No Such Drive to play MacFilesTest"
moved ""; fresh; transplant > /dev/null; plays "no zip was made: from the folder"
