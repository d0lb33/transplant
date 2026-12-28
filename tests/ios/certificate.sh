#!/bin/bash
# certificate.sh <booted simulator UDID>: the app keeps a signing certificate from a .p12 and signs with it, also one without a
# password as SideStore writes it. The certificates are made up. SIDESTORE_P12=<maker> adds a file that another program makes:
# it is run with the certificate, the key and the new file.
set -eu
. "$(cd "$(dirname "$0")" && pwd)/sandbox.sh"
cd "$(dirname "$0")"
where="${1:?a simulator UDID}"; top="$(cd ../.. && pwd)"; ssl="${OPENSSL:-/opt/homebrew/opt/openssl@3/bin/openssl}"
d=$(mktemp -d); trap 'rm -r "$d"' EXIT
(cd "$d"
    "$ssl" req -x509 -newkey rsa:2048 -nodes -keyout ca.key -out ca.pem -days 900 -subj "/O=Test/CN=Test Root"
    "$ssl" req -newkey rsa:2048 -nodes -keyout i.key -out i.csr -subj "/O=Test/CN=Test Issuer"
    "$ssl" x509 -req -in i.csr -CA ca.pem -CAkey ca.key -CAcreateserial -days 800 -extfile <(echo basicConstraints=critical,CA:TRUE) -out i.pem
    "$ssl" req -newkey rsa:2048 -nodes -keyout l.key -out l.csr -subj "/CN=Test Developer/OU=TESTTEAM01/O=Test"
    "$ssl" x509 -req -in l.csr -CA i.pem -CAkey i.key -CAcreateserial -days 300 -extfile <(printf 'extendedKeyUsage=critical,codeSigning\n') -out l.pem
    "$ssl" pkcs12 -export -legacy -inkey l.key -in l.pem -out t.p12 -passout pass:test
    for x in ca i l; do "$ssl" x509 -in $x.pem -outform der -out $x.der; done
    "$ssl" pkcs8 -topk8 -nocrypt -in l.key -outform der -out l.pk8; "$ssl" pkcs8 -topk8 -nocrypt -in ca.key -outform der -out other.pk8) > "$d/log" 2>&1 || { cat "$d/log"; exit 1; }
[ -z "${SIDESTORE_P12:-}" ] || "$SIDESTORE_P12" "$d/l.der" "$d/l.key" "$d/sidestore.p12"
cc=(xcrun --sdk iphonesimulator clang -target arm64-apple-ios18.0-simulator)
echo 'int daisy_test_library = 1;' | "${cc[@]}" -x c - -dynamiclib -Wl,-headerpad,0x1000 -Wl,-no_adhoc_codesign -o "$d/lib.dylib"
# a simulator's keychain wants to know whose the program is, which it reads from this section
cat > "$d/who.plist" <<'P'
<?xml version="1.0" encoding="UTF-8"?><!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict><key>application-identifier</key><string>TESTTEAM01.io.github.d0lb33.transplant.test.certificatetest</string><key>keychain-access-groups</key><array><string>TESTTEAM01.io.github.d0lb33.transplant.test.certificatetest</string></array></dict></plist>
P
"${cc[@]}" -fobjc-arc -fmodules -DDAISY_SIGN_TEST -Wall -I"$top/runtime" -I"$top/ios" certificate.m -framework Foundation -framework Security \
    -Wl,-sectcreate,__TEXT,__entitlements,"$d/who.plist" -o "$d/certificate"
codesign --force --sign - --identifier io.github.d0lb33.transplant.test.certificatetest "$d/certificate" 2>/dev/null
SIMCTL_CHILD_DAISY_TEST_TEAM=TESTTEAM01 xcrun simctl spawn "$where" "$d/certificate" "$d"
