#!/bin/bash
# The Transplant app's list of a Mac game's mods, with a made-up game in a folder of its own.
#   tests/ios/mac_mods.sh [a Transplant.app that build.sh --test made]
set -euo pipefail
root="$(cd "$(dirname "$0")/../.." && pwd)"; tmp="$(mktemp -d)"; trap 'rm -r "$tmp"' EXIT
app="${1:-}"; if [ -z "$app" ]; then "$root/app/transplant/build.sh" --test "$tmp/app" > /dev/null; app="$tmp/app/Transplant.app"; fi
python3 - "$tmp" <<'P'
import json, plistlib, sys, zipfile
from pathlib import Path
at = Path(sys.argv[1]); (at / "Made Up.app/Contents").mkdir(parents=True); (at / "containers").mkdir(); (at / "games").mkdir()
(at / "Made Up.app/Contents/Info.plist").write_bytes(plistlib.dumps({"CFBundleIdentifier": "local.test.MadeUp", "CFBundleDisplayName": "Made Up", "CFBundleName": "MadeUpGame"}))
for name, more in (("a", {"bundleID": "local.test.MadeUp"}), ("b", {}), ("other", {"bundleID": "local.test.Other"})):
    with zipfile.ZipFile(at / f"{name}.zip", "w") as z:
        z.writestr("manifest.json", json.dumps({"name": name.title(), **more})); z.writestr("files/art/tree.txt", name)
P
run() { TRANSPLANT_GAMES="$tmp/games" TRANSPLANT_SYNC="$tmp/sync" TRANSPLANT_DEVICES="$tmp/devices" TRANSPLANT_CONTAINERS="$tmp/containers" SNAPSHOT_DIR="$tmp" SNAPSHOT_MODS="$tmp/Made Up.app" "$app/Contents/MacOS/Transplant" -ApplePersistenceIgnoreState YES 2>/dev/null | grep -E '^[a-z ]+: on'; }
run > "$tmp/before"; grep -q '^not opened: on \[\], off \[\]' "$tmp/before" || { cat "$tmp/before"; echo "FAILED before it was opened"; exit 1; }
[ -z "$(ls -A "$tmp/containers")" ] || { echo "FAILED: it made the game's folder"; exit 1; }
mkdir -p "$tmp/containers/local.test.MadeUp/Data/Library/Application Support/MadeUpGame/data"
run > "$tmp/after"
cat > "$tmp/want" <<'W'
first: on [], off [], clashes [], Default of ["Default"]
added: on [], off ["A", "B", "Other blocked"], clashes [0, 0, 0], Default of ["Default"]
on: on ["A", "B"], off ["Other blocked"], clashes [1, 1, 0], Default of ["Default"]
moved: on ["B", "A"], off ["Other blocked"], clashes [1, 1, 0], Default of ["Default"]
a profile: on ["B"], off ["A", "Other blocked"], clashes [0, 0, 0], Second of ["Default", "Second"]
back: on ["B", "A"], off ["Other blocked"], clashes [1, 1, 0], Default of ["Default", "Second"]
no file: on ["B", "A"], off ["Other blocked"], clashes [1, 1, 0], Default of ["Default", "Second"], a problem
removed: on [], off ["A", "Other blocked"], clashes [0, 0], Second of ["Second"]
W
diff "$tmp/want" "$tmp/after" && echo "ok"
