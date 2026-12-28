#!/bin/bash
# tools/rebuild_ios.py on a bundled 32-bit and a 64-bit program: a runtime change keeps the translated objects, a changed
# module replaces only its own, a missing DLL is added, and a changed CPU header is refused. Works in a copy of the
# checkout. "rebuild.sh 32" or "rebuild.sh 64" runs one. PYTHON needs 3.11+ and Capstone.
set -euo pipefail
. "$(cd "$(dirname "$0")" && pwd)/sandbox.sh"
cd "$(dirname "$0")/../.."
if [[ $# = 0 ]]; then
    bash tests/ios/rebuild.sh 32 & one=$!; bash tests/ios/rebuild.sh 64 & two=$!
    bad=0; wait $one || bad=1; wait $two || bad=1; exit $bad
fi
bits=$1
py="${PYTHON:-/Applications/DAISY.app/Contents/Resources/py/arm64/bin/python3}"
t="$(cd "$(mktemp -d)" && pwd -P)"; trap 'rm -rf "$t"' EXIT
mkdir "$t/repo" "$t/new"; { git ls-files; git ls-files -o --exclude-standard; } | while IFS= read -r f; do [ ! -e "$f" ] || echo "$f"; done | tar -cf - -T - | tar -xf - -C "$t/repo"
if [[ $bits = 64 ]]; then cp -R tests/ipados64/demo/data "$t/game"; name=counter64.exe; app=Counter64
else cp -R tests/ipados/data "$t/game"; name=loader-test.exe; app=Loader32; fi
cd "$t/repo"; out="$t/out"
export DAISY_BUILD_CACHE="$t/cache"
say() { echo "$bits-bit: $*"; }
run() { if ! "$@" > "$t/log" 2>&1; then tail -30 "$t/log" | cut -c1-300; echo "FAILED: $*"; exit 1; fi; }
rebuild() { run "$py" -I -B tools/rebuild_ios.py "$out" "$@"; }
exe() { unzip -p "$1" "Payload/*.app/$app" > "$t/exe"; }
objects() { if [[ $bits = 64 ]]; then (cd "$out/obj64_iphoneos" && stat -f '%i %m %N' lift_*.o); else (cd "$out" && stat -f '%i %m %N' m_loader*.ios.o); fi; }
code() { unzip -p "$1" 'Payload/*.app/GameFiles.plist' > "$t/m.plist"
    "$py" -c "import plistlib, sys; print(*sorted(f['path'] for f in plistlib.load(open(sys.argv[1], 'rb'))['files'] if f['code']))" "$t/m.plist"; }

run "$py" -I -B tools/build_ios.py "$t/game" "$out" $name --auto --name $app --sdk iphoneos --device-family universal --external-data --ipa "$t/1.ipa"
if [[ $bits = 64 ]]; then
    # The objects in the cache predate the sources restored by the next build.
    find "$t/cache/guest-obj" -name o -exec touch -t 200001010000 {} +
    run "$py" -I -B tools/build_ios.py "$t/game" "$out" $name --auto --name $app --sdk iphoneos --device-family universal --external-data
    "$py" -c 'import json,sys; s=json.load(open(sys.argv[1])); assert s["modules_reused"] and s["c_reused"] and not (s["modules_translated"] or s["c_compiled"])' "$out/build-stats.json"
    rebuild record
    say "record accepted a fully reused build"
fi
before="$(objects)"

if [[ $bits = 64 ]]; then perl -pi -e 's/fprintf\(stderr, "VA /fprintf(stderr, "rebuilt runtime /' w64/k32.c
else perl -pi -e 's/no rewritten module %s/rebuilt runtime: no module %s/' runtime/loader.c
     echo '__attribute__((used)) const char daisy_added[] = "added runtime file";' > runtime/zz_added.c; fi
rebuild build --ipa "$t/2.ipa" --build-number 7
exe "$t/1.ipa"; ! grep -aq "rebuilt runtime" "$t/exe"; exe "$t/2.ipa"; grep -aq "rebuilt runtime" "$t/exe"
[[ "$(objects)" = "$before" ]]; unzip -p "$t/2.ipa" 'Payload/*.app/Info.plist' > "$t/i.plist"; [[ "$(plutil -extract CFBundleVersion raw "$t/i.plist")" = 7 ]]
if [[ $bits = 32 ]]; then grep -q '/runtime/zz_added.c' "$out"/*.xcodeproj/project.pbxproj; grep -aq "added runtime file" "$t/exe"; fi
say "runtime change: in the app, translated objects untouched"

"$py" - "$t/game/$name" "$t/new/$name" <<'P'
import sys
b = open(sys.argv[1], 'rb').read()
old, new = (b'DAISY', b'DAIS2') if b'DAISY' in b else (b'\x40\x50\xff\xd6', b'\x48\x50\xff\xd6'); assert old in b;   # inc eax, dec eax
open(sys.argv[2], 'wb').write(b.replace(old, new))
P
cp "$t/new/$name" "$t/game/$name"
[[ $bits = 64 ]] || cp "$out/m_loader_test_exe.a64/m_loader_test_exe_000.c" "$t/old.c"
rebuild module $name "$t/new/$name" "$t/game" --ipa "$t/3.ipa"
if [[ $bits = 64 ]]; then
    has() { "$py" -c "import sys; sys.exit(b'DAIS2' not in open(sys.argv[1], 'rb').read())" "$1"; }
    has "$out/src64/m0.img"; exe "$t/3.ipa"; has "$t/exe"
else    # its data comes from the game folder at run time, so an instruction changed
    ! cmp -s "$t/old.c" "$out/m_loader_test_exe.a64/m_loader_test_exe_000.c"; [[ "$(objects)" != "$before" ]]
    ! cmp -s "$t/2.ipa.symbols/UUID.txt" "$t/3.ipa.symbols/UUID.txt"
fi
unzip -p "$t/3.ipa" 'Payload/*.app/GameFiles.plist' > "$t/m.plist"; "$py" -I -B tools/game_data.py check "$t/m.plist" "$t/game" > /dev/null
say "changed module: only its objects replaced, manifest renewed"

mkdir "$t/game/Plugins"; before="$(objects)"
w=""; [[ $bits = 64 ]] || w=--32
"$py" tests/ios/tiny_dll.py $w "$t/game/Plugins/one.dll"; "$py" tests/ios/tiny_dll.py $w "$t/game/Plugins/two.dll" one.dll
if [[ $bits = 64 ]]; then     # a 32-bit app finds modules by name while it runs, so their order does not matter
    if "$py" -I -B tools/rebuild_ios.py "$out" add "$t/game/Plugins/two.dll" "$t/game" > "$t/log" 2>&1; then echo "FAILED: two.dll was added without one.dll"; exit 1; fi
    grep -q "needs one.dll" "$t/log"
fi
rebuild add "$t/game/Plugins/one.dll" "$t/game"
rebuild add "$t/game/Plugins/two.dll" "$t/game" --ipa "$t/4.ipa"
[[ "$(objects)" = "$before" ]]
if [[ $bits = 64 ]]; then grep -q 'app_mods\[\] = {&m1_mod, &m2_mod, &m0_mod, 0}' "$out/src64/mods.c"; mods='_m[012]_mod$'
else grep -q '{"two.dll", &m_two_dll_mod, 0x2000, "Plugins/two.dll"}' "$out/ios_manifest.c"; mods='_m_(loader_test_exe|one_dll|two_dll)_mod$'; fi
nm "$t/4.ipa.symbols"/*.dSYM/Contents/Resources/DWARF/* | grep -cE "$mods" | grep -qx 3
[[ "$(code "$t/4.ipa")" = "Plugins/one.dll Plugins/two.dll $name" ]]
say "added DLLs: in the app, other objects untouched"

if [[ $bits = 64 ]]; then
    # Recreate the previous guest archive, as left by a final link that failed
    # with "custom section index overflow". Only the archive needs replacing.
    "$py" -B - "$out" <<'P'
import json, pathlib, subprocess, sys
out = pathlib.Path(sys.argv[1])
state = json.loads((out / "guest64.json").read_text())
obj = out / "obj64_iphoneos"
run = ["xcrun", "--sdk", "iphoneos"]
combined = obj / "old.o"
subprocess.run(run + ["clang", "-target", "arm64-apple-ios" + state["min_ios"], "-r", "-nostdlib", "-o", combined]
               + [obj / o for _, o in state["objects"]], check=True)
subprocess.run(run + ["libtool", "-static", "-o", out / state["archive"], combined]
               + [obj / (m + ".s.o") for m in state["modules"]] + [obj / "mods.o"], check=True)
P
    rebuild build
    grep -q "Archived the guest code" "$t/log"
    otool -l "$out"/*Guest64.a | grep -c 'sectname __a64rows' | grep -qx 1
    otool -hv "$out/obj64_iphoneos/lifted_all.o" | grep SUBSECTIONS_VIA_SYMBOLS >/dev/null
    rebuild build
    if grep -q "Archived the guest code" "$t/log"; then echo "FAILED: upgraded the same archive twice"; exit 1; fi
    [[ "$(objects)" = "$before" ]]
    say "old fault tables relinked once, translated objects untouched"
fi

echo "/* changed */" >> runtime/arm64/x86cpu.h
if "$py" -I -B tools/rebuild_ios.py "$out" build > "$t/log" 2>&1; then echo "FAILED: a changed CPU header was accepted"; exit 1; fi
grep -q "header of translated code changed" "$t/log"
say "changed CPU header: refused"
say "rebuild passed"
