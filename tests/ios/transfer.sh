#!/bin/bash
# What a transfer has to live through, between app/transplant/Nearby.swift and ios/Nearby.m on this Mac: either app ended at any
# moment, pauses on both sides, damage, and a file of 40 GB in little memory. nearby.sh has pairing, refusals and the log.
# transfer.sh runs all of it; "transfer.sh ends" and "transfer.sh huge" are its two halves, which may run at the same time.
set -eu
. "$(cd "$(dirname "$0")" && pwd)/sandbox.sh"
part="${1:-all}"
cd "$(dirname "$0")"; top="$(cd ../.. && pwd)"
d=$(mktemp -d); pid=; mac=
trap 'for p in $pid $mac; do kill -9 "$p" 2>/dev/null || true; done; defaults delete transplant-hard-$part-mac 2>/dev/null || true; defaults delete transplant-hard-$part-device 2>/dev/null || true; rm -r "$d"' EXIT
clang -fobjc-arc -fmodules -Wall -Wextra -Werror -DDAISY_NEARBY_TEST -I "$top/ios" -I "$top/runtime" nearby.m "$top"/ios/{Nearby,NearbyOut,SyncLink,SaveSync,Saves,game_import,zip_stream}.m "$top/ios/zip_blocks.c" -lz -lcompression -framework Foundation -framework Network -framework Security -o "$d/transplant-hard-$part-device" &
swiftc -O -swift-version 5 -target arm64-apple-macos14.0 -parse-as-library "$top/app/transplant/Nearby.swift" nearby_mac.swift -o "$d/transplant-hard-$part-mac" & wait %1; wait %2
defaults delete transplant-hard-$part-mac 2>/dev/null || true; defaults delete transplant-hard-$part-device 2>/dev/null || true
in="$d/in"; mkdir "$in" "$d/hands"
export DAISY_NEARBY_TEST_DIR="$in" TRANSPLANT_LOGS="$d/logs" TRANSPLANT_DEVICES="$d/devices.plist" DRIVE="$d/hands"
fail() { echo "FAILED: $1"; echo "-- mac"; tail -15 "$d/out"; echo "-- device"; tail -20 "$d/log"; exit 1; }
until_says() { for _ in $(seq "${3:-300}"); do grep -q "$2" "$1" && return; sleep .05; done; fail "never: $2"; }
"$d/transplant-hard-$part-device" > "$d/log" 2>&1 & pid=$!; until_says "$d/log" "_transplant-pair._tcp on port"
"$d/transplant-hard-$part-mac" pair "$(sed -n 's/.*_transplant-pair._tcp on port //p' "$d/log" | tail -1)" > "$d/out" || fail pairing
until_says "$d/log" "_transplant._tcp on port"; to=$(sed -n 's/.*_transplant._tcp on port //p' "$d/log" | tail -1)
export DAISY_NEARBY_TEST_PORT="$to"
stop() { kill -9 "$pid"; wait "$pid" 2>/dev/null || true; }
start() { : > "$d/log"; "$d/transplant-hard-$part-device" > "$d/log" 2>&1 & pid=$!; until_says "$d/log" "_transplant._tcp on port"; }
go() { : > "$d/out"; "$d/transplant-hard-$part-mac" "$@" -NearbyID test-mac > "$d/out" 2>&1 & mac=$!; }
some() { for _ in $(seq 600); do for f in "$in"/*.part; do [ -e "$f" ] && [ "$(stat -f %z "$f")" -gt "$1" ] && return; done; sleep .01; done; fail "not $1 bytes"; }
came() { wait "$mac" || fail "the Mac's side ended badly"; mac=; grep -q "phase done" "$d/out" || fail "$1"; cmp "$d/$2" "$in/got-$2" || fail "$1: another file"; ! ls "$in" | grep -E '\.(part|good|plist)$' | grep -v kept || fail "$1: something is left"; rm "$in/got-$2"; }
from() { sed -n 's/^shows Receiving at \([0-9]*\) of.*/\1/p' "$d/log" | tail -1; }
resumed() { local at; at=$(from); [ "${at:-0}" -ge "$1" ] || fail "it went on from ${at:-0}, not $1"; }
stop; start; m=$((1 << 20))
if [ "$part" != huge ]; then
dd if=/dev/urandom of="$d/Big.zip" bs=1m count=1500 2>/dev/null

go drive "$to" "$d/Big.zip" Big; some $((400 * m)); stop; until_says "$d/out" "phase waiting"; start; came "the device was ended" Big.zip; resumed $((300 * m)); echo "ended on the device: goes on"

touch "$in/moves-and-dies"; go drive "$to" "$d/Big.zip" Big; until_says "$d/log" "shows Preparing"; wait "$pid" 2>/dev/null || true; start; came "ended while it was added" Big.zip
grep -q "was not sent again" "$d/log" || fail "it was sent again"; ! grep -q "shows Receiving" "$d/log" || fail "it was received again"
touch "$in/dies"; go drive "$to" "$d/Big.zip" Big; until_says "$d/log" "shows Preparing"; wait "$pid" 2>/dev/null || true; start; came "ended before it was moved" Big.zip; resumed $((1500 * m)); echo "ended while the game is added: nothing is sent again"

touch "$in/throws"; go drive "$to" "$d/Big.zip" Big; wait "$mac" || true; grep -q "phase failed.*could not be added" "$d/out" || fail "an exception"; kill -0 "$pid" || fail "an exception ended the device's side"
go drive "$to" "$d/Big.zip" Big; came "after an exception" Big.zip; resumed $((1500 * m)); echo "an exception: a reason, and nothing is sent again"

go drive "$to" "$d/Big.zip" Big; some $((300 * m)); touch "$in/pause"; until_says "$d/out" "Paused on"; until_says "$d/log" "shows Paused"
one=$(stat -f %z "$in"/*.part); sleep 1; [ "$one" = "$(stat -f %z "$in"/*.part)" ] || fail "bytes came while it was paused"
stop; start; until_says "$d/log" "shows Paused"; sleep 3; touch "$in/resume"; came "paused on the device" Big.zip; resumed $((250 * m)); echo "paused on the device, also over a restart"

go drive "$to" "$d/Big.zip" Big; some $((300 * m)); touch "$d/hands/pause"; until_says "$d/out" "phase paused"; until_says "$d/log" "shows Paused on Test Mac"
kill -9 "$mac"; wait "$mac" 2>/dev/null || true; go restore "$to"; until_says "$d/out" "phase paused"; touch "$d/hands/resume"; came "paused on the Mac" Big.zip; resumed $((250 * m))
go drive "$to" "$d/Big.zip" Big; some $((300 * m)); kill -9 "$mac"; wait "$mac" 2>/dev/null || true; until_says "$d/log" "shows Waiting for Test Mac"
go restore "$to"; came "the Mac's app was ended" Big.zip; resumed $((250 * m)); echo "paused on the Mac, and its app ended: goes on"

go drive "$to" "$d/Big.zip" Big; some $((300 * m)); touch "$d/hands/cancel"; until_says "$d/log" "shows nothing"; wait "$mac"; mac=; ls "$in"/*.part > /dev/null || fail "a stopped one was not kept"
[ ! -e "$d/Sending.plist" ] || fail "a stopped one comes back"; stop; start; sleep .3; ! grep -q "shows Waiting" "$d/log" || fail "a stopped one shows again"
go drive "$to" "$d/Big.zip" Big; some $((700 * m)); touch "$in/discard"; wait "$mac" || true; mac=; grep -q "stopped on the device" "$d/out" || fail "it was not stopped"; resumed $((250 * m)); ! ls "$in"/*.part 2>/dev/null || fail "it was not deleted"; echo "stopped: kept or deleted, as the person says"

# a piece on the device's disk that is not what was written: it is seen, and that much is sent again
go drive "$to" "$d/Big.zip" Big; some $((400 * m)); stop; bytes=$(ls "$in"/*.part); n=$(od -An -tu8 "${bytes%.part}.good" | tr -d ' '); printf damaged | dd of="$bytes" bs=1 seek=$(((n - 1) * 16 * m + 77)) conv=notrunc 2>/dev/null
start; came "damage on the disk" Big.zip; resumed $(((n - 1) * 16 * m)); [ "$(from)" -lt $((n * 16 * m)) ] || fail "the damage was not seen"; echo "damage: that piece again"

"$d/transplant-hard-$part-mac" about "$to" -NearbyID test-mac > "$d/out"; grep -Eq '^free [1-9][0-9]+ of [1-9][0-9]+, 5 6 7 x, \[8\]$' "$d/out" || fail "what the device says about itself"
rm "$d/Big.zip"
fi

if [ "$part" = ends ]; then echo "transfer: passed"; exit 0; fi
# 40 GB. All but the end is there, in a file without contents, so this takes no room
mkfile -n 40g "$d/Huge.zip"; printf 'the end' | dd of="$d/Huge.zip" bs=1 seek=$((40 * 1024 * m - 7)) conv=notrunc 2>/dev/null
stop; /usr/bin/time -l "$d/transplant-hard-$part-device" > "$d/log" 2>&1 & t=$!; until_says "$d/log" "_transplant._tcp on port"; pid=$(pgrep -P "$t")
: > "$d/out"; /usr/bin/time -l "$d/transplant-hard-$part-mac" drive "$to" "$d/Huge.zip" Huge -NearbyID test-mac > "$d/out" 2>&1 & mac=$!
until_says "$d/out" "phase sending" 1800; some $((50 * m)); touch "$d/hands/pause"; until_says "$d/out" "phase paused"; until_says "$d/log" "shows Paused"
bytes=$(ls "$in"/*.part); perl -e 'truncate $ARGV[0], $ARGV[1]' "$bytes" $((40 * 1024 * m)); perl -e 'print pack "Q<", 2558' > "${bytes%.part}.good"
touch "$d/hands/resume"; wait "$mac" || fail "40 GB"; mac=; grep -q "phase done" "$d/out" || fail "40 GB"; [ "$(from)" = 42916118528 ] || fail "40 GB: it went on elsewhere"
[ "$(stat -f %z "$in/got-Huge.zip")" = $((40 * 1024 * m)) ] && [ "$(tail -c 7 "$in/got-Huge.zip")" = "the end" ] || fail "40 GB: another file"
kill "$pid"; wait "$t" 2>/dev/null || true; pid=
peak() { awk '/peak memory footprint/ {print int($1 / 1048576)}' "$1"; }
a=$(peak "$d/out"); b=$(peak "$d/log"); [ "$a" -lt 80 ] && [ "$b" -lt 80 ] || fail "$a MB and $b MB of memory"; echo "40 GB: $a MB of memory on the Mac, $b MB on the device"
echo "transfer: passed"
