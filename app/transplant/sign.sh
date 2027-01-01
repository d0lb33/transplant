#!/bin/bash
# sign.sh <Transplant.app>: signs the programs inside it, then the app. TRANSPLANT_SIGN=<name of a Developer ID certificate> makes one
# that Apple can notarize, for other people's Macs. Without it the signature is only good for this Mac.
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"; app="${1:?app}"; who="${TRANSPLANT_SIGN:--}"; how=(--force --sign "$who")
[ "$who" = - ] || how+=(--timestamp --options runtime)
while IFS= read -r -d '' f; do
    codesign --verify --strict -R='anchor apple' "$f" 2>/dev/null && continue       # Apple's own library stays as Apple signed it
    case "$(file -b "$f")" in
        Mach-O*executable*) codesign "${how[@]}" --entitlements "$here/tools.entitlements" "$f" 2>/dev/null;;
        Mach-O*) codesign "${how[@]}" "$f" 2>/dev/null;;
    esac
done < <(find "$app/Contents/Resources" -type f \( -perm +111 -o -name '*.dylib' -o -name '*.so' \) -print0)
codesign "${how[@]}" "$app" 2>/dev/null
codesign --verify --deep --strict "$app"
