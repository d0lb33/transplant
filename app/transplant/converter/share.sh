#!/bin/bash
# Puts Apple's library where only the release workflow can get it: a private repository. Run it yourself, in your own terminal:
#   app/transplant/converter/share.sh <owner/private repository> [owner/repository of Transplant]
# The workflow gets a new key that can only read that repository. Its private half goes straight into a secret and is never shown.
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"; to="${1:?Name a private repository of yours, as owner/name}"; repo="${2:-d0lb33/transplant}"
name=libmetalirconverter.dylib.xz; title="Transplant releases"
[ -f "$here/$name" ] || { echo "Run update.py first. It takes the library out of Apple's package" >&2; exit 1; }
command -v gh >/dev/null && gh auth status >/dev/null 2>&1 || { echo "This needs GitHub's gh, signed in: gh auth login" >&2; exit 1; }
tmp="$(mktemp -d)"; trap 'rm -rf "$tmp"' EXIT
if ! private="$(gh repo view "$to" --json isPrivate --jq .isPrivate 2>/dev/null)"; then
    read -r -p "There is no $to. Make it as a private repository? [y/N] " yes
    [ "$yes" = y ] || exit 1
    gh repo create "$to" --private --description "Parts for releases of Transplant"; private="$(gh repo view "$to" --json isPrivate --jq .isPrivate)"
fi
[ "$private" = true ] || { echo "$to is not private, so nothing was put there" >&2; exit 1; }
old="$(gh api "repos/$to/contents/$name" --jq .sha 2>/dev/null || true)"; [[ "$old" =~ ^[0-9a-f]{40}$ ]] || old=""
if [ "$old" != "$(git hash-object --no-filters "$here/$name")" ]; then
    python3 - "$here/$name" "$old" > "$tmp/body" <<'P'
import base64, json, sys
print(json.dumps({"message": "Add the library of Apple's Metal Shader Converter", "content": base64.b64encode(open(sys.argv[1], "rb").read()).decode(), **({"sha": sys.argv[2]} if sys.argv[2] else {})}))
P
    gh api -X PUT "repos/$to/contents/$name" --input "$tmp/body" --silent
fi
ssh-keygen -q -t ed25519 -N "" -C "$title" -f "$tmp/key"
before="$(gh repo deploy-key list --repo "$to" --json id,title --jq ".[] | select(.title == \"$title\") | .id")"
gh repo deploy-key add "$tmp/key.pub" --repo "$to" --title "$title"           # without --allow-write it only reads
gh secret set TRANSPLANT_PARTS_KEY --repo "$repo" < "$tmp/key"
gh variable set TRANSPLANT_PARTS_REPO --repo "$repo" --body "$to"
for id in $before; do gh repo deploy-key delete "$id" --repo "$to"; done
echo "$repo takes the library from $to"
