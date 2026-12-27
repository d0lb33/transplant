#!/bin/bash
# An Apple silicon Mac executable loaded as a guest by a separate simulator host.
set -euo pipefail
cd "$(dirname "$0")"
out=$(mktemp -d)
printf '%s\n' '_display _present' > "$out/providers"
printf '%s\n' 'libSystem _strlen _host_length' > "$out/imports"
xcrun clang -arch arm64 -mmacosx-version-min=11.0 -Wl,-no_fixup_chains -Wl,-headerpad,0x4000 guest.c -o "$out/guest"
for sdk in iphoneos iphonesimulator; do
    python3 -I -B ../../../tools/mac_game.py "$out/guest" "$out/$sdk.dylib" --host "$out/providers" --redirect "$out/imports" --sdk "$sdk"
    xcrun dyld_info -validate_only "$out/$sdk.dylib"
    xcrun llvm-objdump --macho --bind "$out/$sdk.dylib" | grep '_getpid (weak_import)'
done
xcrun --sdk iphonesimulator clang -target arm64-apple-ios18.0-simulator -Wl,-export_dynamic -Wall -Werror host.c -o "$out/host"
codesign -s - "$out/iphonesimulator.dylib"
xcrun simctl spawn "${1:-booted}" "$out/host" "$out/iphonesimulator.dylib"
