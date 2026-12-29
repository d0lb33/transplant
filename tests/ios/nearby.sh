#!/bin/bash
# Pairing and sending between the Mac's code (app/transplant/Nearby.swift) and the device's (ios/Nearby.m), as two commands on
# this Mac over 127.0.0.1. Finding each other with Bonjour and peer-to-peer Wi-Fi need the apps and a device.
set -eu
. "$(cd "$(dirname "$0")" && pwd)/sandbox.sh"
cd "$(dirname "$0")"; top="$(cd ../.. && pwd)"
d=$(mktemp -d); pid=; trap 'defaults delete transplant-test-mac 2>/dev/null || true; defaults delete transplant-test-device 2>/dev/null || true; if [ -n "$pid" ]; then kill "$pid" 2>/dev/null || true; fi; rm -r "$d"' EXIT
clang -fobjc-arc -fmodules -Wall -Wextra -Werror -DDAISY_NEARBY_TEST -I "$top/ios" -I "$top/runtime" nearby.m "$top"/ios/{Nearby,NearbyOut,SyncLink,SaveSync,Saves,game_import,zip_stream}.m "$top/ios/zip_blocks.c" -lz -lcompression -framework Foundation -framework Network -framework Security -o "$d/transplant-test-device" &
swiftc -O -swift-version 5 -target arm64-apple-macos14.0 -parse-as-library "$top/app/transplant/Nearby.swift" nearby_mac.swift -o "$d/transplant-test-mac" & wait %1; wait %2
ln -s transplant-test-mac "$d/mac"
defaults delete transplant-test-mac 2>/dev/null || true      # what a run by hand left
export DAISY_NEARBY_TEST_DIR="$d/in" TRANSPLANT_LOGS="$d/logs" TRANSPLANT_DEVICES="$d/devices.plist"; mkdir "$d/in"
fail() { echo "FAILED: $1"; cat "$d/log"; exit 1; }
port() { sed -n "s/.*$1._tcp on port \([0-9]*\)/\1/p" "$d/log" | tail -1; }
device() { "$d/transplant-test-device" > "$d/log" 2>&1 & pid=$!; for _ in $(seq 50); do [ -n "$(port _transplant-pair)" ] && return; sleep .1; done; fail "no listener"; }

DAISY_NEARBY_TEST_NO=1 device
if "$d/mac" pair "$(port _transplant-pair)" > "$d/out"; then fail "paired although the device said no"; fi
[ ! -e "$TRANSPLANT_DEVICES" ] || fail "kept a device that said no"
kill "$pid"; wait "$pid" 2>/dev/null || true

device
if "$d/mac" pair "$(port _transplant-pair)" no > "$d/out"; then fail "paired although the Mac said no"; fi
sleep .3; [ -z "$(port _transplant)" ] || fail "open to a Mac that said no"
"$d/mac" pair "$(port _transplant-pair)" > "$d/out" || fail "$(cat "$d/out")"
[ "$(sed -n 's/^number //p' "$d/out")" = "$(sed -n 's/^number \([0-9]*\) .*/\1/p' "$d/log" | tail -1)" ] || fail "the numbers differ"
[ "$(stat -f %Lp "$TRANSPLANT_DEVICES")" = 600 ] || fail "others can read the key"
for _ in $(seq 50); do [ -n "$(port _transplant)" ] && break; sleep .1; done
to=$(port _transplant); [ -n "$to" ] || fail "not open after pairing"

if "$d/mac" wrong "$to" > "$d/out"; then fail "a wrong key got in"; fi
dd if=/dev/urandom of="$d/Game.transplant" bs=1m count=3 2>/dev/null; dd if=/dev/urandom of="$d/Files.zip" bs=1m count=300 2>/dev/null
"$d/mac" send "$to" game "$d/Game.transplant" test.game > "$d/out" || fail "$(cat "$d/out")"
cmp "$d/Game.transplant" "$d/in/got-Game.transplant"
"$d/mac" send "$to" files "$d/Files.zip" test.game 120000000 > "$d/out"; grep -q "stopped" "$d/out" || fail "it did not stop"
sleep .5
"$d/mac" send "$to" files "$d/Files.zip" test.game > "$d/out" || fail "$(cat "$d/out")"
[ "$(sed -n 's/^from //p' "$d/out")" -gt 50000000 ] || fail "it began again from $(cat "$d/out")"
cmp "$d/Files.zip" "$d/in/got-Files.zip"; cat "$d/out"
"$d/mac" send "$to" files "$d/Files.zip" test.already > "$d/out" || fail "$(cat "$d/out")"; grep -q "from 314572800" "$d/out" || fail "sent what is there already"
if "$d/mac" send "$to" files "$d/Files.zip" test.refused > "$d/out"; then fail "took a refused one"; fi; grep -q "Not this one" "$d/out" || fail "no reason given"
sum=$(printf '0%.0s' $(seq 64)); echo hello > "$d/part"
bad() { if "$d/mac" raw "$to" "$1" > "$d/out"; then fail "answered $1: $(cat "$d/out")"; fi; }
bad '{"op":"put","kind":"game","name":"../../x.transplant","size":5,"sha256":"'$sum'","game":"g"}'
bad '{"op":"put","kind":"game","name":".x.transplant","size":5,"sha256":"'$sum'","game":"g"}'
bad '{"op":"put","kind":"game","name":"x.dylib","size":5,"sha256":"'$sum'","game":"g"}'
bad '{"op":"put","kind":"game","name":"x.transplant","size":5,"sha256":"../../../x","game":"g"}'
bad '{"op":"put","kind":"game","name":"x.transplant","size":-5,"sha256":"'$sum'","game":"g"}'
if "$d/mac" raw "$to" '{"op":"put","kind":"game","name":"x.transplant","size":9000000000000000,"sha256":"'$sum'","game":"g"}' > "$d/out"; then fail "took more than fits"; fi; grep -q "not enough room" "$d/out" || fail "$(cat "$d/out")"
dd if=/dev/urandom of="$d/in/$(shasum -a 256 "$d/Game.transplant" | cut -d' ' -f1).part" bs=1m count=1 2>/dev/null       # a part that is not this file's
"$d/mac" send "$to" game "$d/Game.transplant" test.game > "$d/out" || fail "$(cat "$d/out")"
! ls "$d/in" | grep part || fail "parts are left"
kill -0 "$pid" || fail "the device's side ended"

# Transplant itself, with a title, by the code that the app sends with
all() { "$d/transplant-test-mac" send-all "$to" "$1" "$2" -NearbyID test-mac > "$d/out"; }
cp "$d/Game.transplant" "$d/Transplant-7.ipa"; all "$d/Transplant-7.ipa" "Transplant 7"; grep -q "^ended done build \[.*: 0\]" "$d/out" || fail "$(cat "$d/out")"
cmp "$d/Transplant-7.ipa" "$d/in/got-Transplant-7.ipa"; grep -q "took app Transplant-7.ipa: Transplant 7, 1 of 1" "$d/log" || fail "the title is wrong"
# a person who stops it on the device: the Mac does not come back by itself, and the next one goes through
dd if=/dev/urandom of="$d/Big.zip" bs=1m count=900 2>/dev/null; touch "$d/in/stop"; all "$d/Big.zip" Big; grep -q "stopped on the device" "$d/out" || fail "it was not stopped: $(cat "$d/out")"
all "$d/Big.zip" Big; grep -q "^ended done" "$d/out" || fail "$(cat "$d/out")"; cmp "$d/Big.zip" "$d/in/got-Big.zip"; rm "$d/Big.zip" "$d/in/got-Big.zip"

# covers: the later one is on both sides, whoever chose it, also when it was taken away, and while a file comes in
c="$d/covers"; mkdir "$c"; has() { for _ in $(seq 40); do if [ "$(cat "$1.at" 2>/dev/null)" = "$2" ] && { [ -z "$3" ] && [ ! -e "$1.cover" ] || cmp -s "$1.cover" "$3"; }; then return; fi; sleep .1; done; fail "$4"; }
pic() { dd if=/dev/urandom of="$d/pic$1" bs=1000 count="$2" 2>/dev/null; }; pic 1 3000; pic 2 400; pic 3 500; pic 4 600
put() { [ -z "$4" ] && rm -f "$1/$2.cover" || cp "$4" "$1/$2.cover"; echo "$3" > "$1/$2.at"; }     # folder, game, time, picture
put "$c" one 1000 "$d/pic1"; put "$d/in" two 1000 "$d/pic2"; put "$c" two 0 ""; put "$c" both 1000 "$d/pic1"; put "$d/in" both 2000 "$d/pic3"; put "$c" elsewhere 9 "$d/pic1"
name() { echo "$3" > "$1/$2.new"; mv "$1/$2.new" "$1/$2.name"; }; called() { for _ in $(seq 40); do [ "$(cat "$1.name" 2>/dev/null)" = "$2" ] && return; sleep .1; done; fail "$3: $(cat "$1.name" 2>&1)"; }
name "$c" one "1000 One on the Mac"; name "$c" both "2000 Later"; name "$d/in" both "1000 Older"; name "$c" elsewhere "9 Not There"      # and names
"$d/transplant-test-mac" covers "$to" "$c" 14 -NearbyID test-mac & w=$!
has "$c/two" 1000 "$d/pic2" "the device's cover did not come"; has "$c/both" 2000 "$d/pic3" "the older one won"
called "$d/in/both" "2000 Later" "the older name won"
put "$d/in" one 0 ""; touch "$d/in/covers"; has "$d/in/one" 1000 "$d/pic1" "no cover for a game that was just added"
called "$d/in/one" "1000 One on the Mac" "no name for a game that was just added"
name "$d/in" one "3000 Été & Friends"; touch "$d/in/covers"; called "$c/one" "3000 Été & Friends" "a name from the device did not come"
name "$c" one "4000 "; called "$d/in/one" "4000 " "the first name did not come back"
put "$d/in" one 3000 "$d/pic4"; touch "$d/in/covers"; has "$c/one" 3000 "$d/pic4" "a change on the device did not come"
put "$c" one 4000 "$d/pic2"; has "$d/in/one" 4000 "$d/pic2" "a change on the Mac did not come"
"$d/mac" send "$to" game "$d/Game.transplant" test.game > "$d/out" || fail "a file and covers together: $(cat "$d/out")"
put "$d/in" one -5000 ""; touch "$d/in/covers"; has "$c/one" -5000 "" "it was not taken away on the Mac"
put "$c" two -6000 ""; has "$d/in/two" -6000 "" "it was not taken away on the device"
[ ! -e "$d/in/elsewhere.name" ] || fail "a name for a game that is not there"
[ ! -e "$d/in/elsewhere.at" ] || fail "a cover for a game that is not there"; wait "$w"
rm "$d/in"/*.at "$d/in"/*.cover "$d/in"/*.name

# the log: only with leave, also while a game runs, and the end of a run that crashed
watch() { "$d/transplant-test-mac" watch "$@" -NearbyID test-mac > "$d/watched"; }
seen() { sed -n 's/^line //p' "$d/watched"; }
mkdir "$d/in/logs"; seq 1 50000 > "$d/in/logs/Current.log"
watch "$to" 1; grep -q "state notAllowed" "$d/watched" && [ -z "$(seen)" ] || fail "read the log without leave: $(head -3 "$d/watched")"
kill "$pid"; wait "$pid" 2>/dev/null || true
export DAISY_NEARBY_TEST_LOGS=1 DAISY_NEARBY_TEST_PLAYS=1; : > "$d/port"
start() { "$d/transplant-test-device" > "$d/log" 2>&1 & pid=$!; for _ in $(seq 50); do to=$(port _transplant); [ -n "$to" ] && return; sleep .1; done; fail "no listener for the log"; }
start
if "$d/mac" send "$to" game "$d/Game.transplant" test.game > "$d/out"; then fail "took a game while one is played"; fi; grep -q "being played" "$d/out" || fail "$(cat "$d/out")"
WATCH_TO="$d/port" watch "$to" 7 & w=$!
sleep 1; printf 'one half' >> "$d/in/logs/Current.log"; sleep .6; printf ' and the other\n' >> "$d/in/logs/Current.log"; sleep .6
kill "$pid"; wait "$pid" 2>/dev/null || true
printf 'the last words\n' >> "$d/in/logs/Current.log"; mv "$d/in/logs/Current.log" "$d/in/logs/Previous.log"; echo "a new run" > "$d/in/logs/Current.log"
start; echo "$to" > "$d/port"; wait "$w"
[ "$(seen | tail -6 | tr '\n' '|')" = "one half and the other|the last words||Transplant was opened again||a new run|" ] || fail "the log is wrong: $(seen | tail -8)"
[ "$(seen | wc -l)" -eq 5000 ] || fail "$(seen | wc -l) lines are kept"
cmp "$d/in/logs/Previous.log" <(cat "$(ls "$d"/logs/*.log | head -1)") || fail "the file on the Mac is not the log"
[ "$(ls "$d/logs" | wc -l)" -eq 2 ] || fail "not a file for each run"

# the engine: along with a game when the device has an older one, first, and the game once Transplant started again there
kill "$pid"; wait "$pid" 2>/dev/null || true; unset DAISY_NEARBY_TEST_PLAYS; good=aaaaaaaaaaaaaaaa; bad=bbbbbbbbbbbbbbbb
head -c 3000000 /dev/urandom > "$d/T-5.transplantengine"; head -c 2000000 /dev/urandom > "$d/Other.transplant"
new() { rm -f "$d/in"/{runs,made,open,breaks,old} "$d/in"/got-*; echo "${1:-100}" > "$d/in/runs"; echo 200 > "$d/in/made"; start; }
refresh() { "$d/transplant-test-mac" refresh "$to" "$@" -NearbyID test-mac > "$d/out" || fail "$(cat "$d/out")"; }
says() { grep -q "$1" "$d/out" || { cat "$d/out"; fail "$2"; }; }
took() { sed -n 's/^took \([a-z]*\) .*/\1/p' "$d/log" | tr '\n' ' '; }
stop_device() { kill "$pid"; wait "$pid" 2>/dev/null || true; }
new; refresh send "$d/T-5.transplantengine" 200 "$d/Game.transplant" $good
says "^ended done" "the engine and the game did not arrive"; says "^waits: Making it" "nothing said it was made"; says "^waits: .*starts again" "nothing said it starts again"; says "^runs 200" "the new engine does not run"
[ "$(took)" = "engine game " ] || fail "the wrong order: $(took)"; cmp "$d/T-5.transplantengine" "$d/in/got-T-5.transplantengine"
refresh send "$d/T-5.transplantengine" 200 "$d/Game.transplant" $good; says "^sent game" "the same engine went twice"; [ "$(took)" = "engine game game " ] || fail "sent again: $(took)"
stop_device; new; touch "$d/in/open"; (sleep 4; rm "$d/in/open") & refresh send "$d/T-5.transplantengine" 200 "$d/Game.transplant" $good; says "^waits: Close Test Game there" "it did not wait for the game"; says "^ended done" "it did not go on after the game"
stop_device; new; touch "$d/in/breaks"; refresh send "$d/T-5.transplantengine" 200 "$d/Game.transplant" $good; says "^ended failed.*did not start on Test iPad" "a broken engine was not told of"; [ "$(took)" = "engine " ] || fail "a game went to an engine that is not there"
refresh send "$d/T-5.transplantengine" 200 "$d/Game.transplant" $good; says "^sent game" "a broken engine went again by itself"; refresh update "$d/T-5.transplantengine" 200 - -; says "^sent engine" "Update does not try a broken engine again"; says "^runs 200" "the second try does not run"
stop_device; new 300; refresh send "$d/T-5.transplantengine" 200 "$d/Game.transplant" $good; says "^sent game" "an older engine went"
stop_device; new; STARTER=2 refresh send "$d/T-5.transplantengine" 200 "$d/Game.transplant" $good; says "^sent game" "an engine that cannot run there went"; says "^note .*needs the new Transplant app" "nothing said what it needs"
refresh send "$d/T-5.transplantengine" 200 "$d/Game.transplant" $bad; says "^sent game" "an engine that the game does not fit went"; says "^note .*Build it again" "nothing said to build it again"
refresh send - 0 "$d/Game.transplant" $good; says "^sent game" "no engine, no game"; says "^note No engine" "nothing said why"
# a game on it that would no longer run goes along, and one that nothing here can replace is named
stop_device; new; echo "test.other $bad x" > "$d/in/old"; refresh update "$d/T-5.transplantengine" 200 - - "$d/Other.transplant" $good; says "^sent engine game" "the other game did not go along"; [ "$(took)" = "engine game " ] || fail "$(took)"
stop_device; new; echo "test.other $bad x" > "$d/in/old"; refresh update "$d/T-5.transplantengine" 200 - - "$d/Other.transplant" $bad; says "^sent engine$" "a package that does not fit went"; says "^note Build again .*Other" "it was not named"
stop_device; new 200; echo "test.other $good $(shasum -a 256 "$d/Other.transplant" | cut -d' ' -f1)" > "$d/in/old"; refresh update "$d/T-5.transplantengine" 200 - - "$d/Other.transplant" $good; says "^sent $" "something went although all is the same"; says "^ended done" "up to date is no failure"
stop_device; new 200; echo "test.other $good older" > "$d/in/old"; head -c 1000000 /dev/urandom > "$d/Other.transplant"; refresh update "$d/T-5.transplantengine" 200 - - "$d/Other.transplant" $good; says "^sent game$" "a game built again did not go"
echo "nearby: passed"
