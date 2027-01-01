#!/bin/bash
# Makes the key that signs updates, once. Run it yourself, in your own terminal:
#   app/transplant/release_key.sh [owner/repository]          default: d0lb33/transplant
# The private half goes into this Mac's keychain ("Transplant update key") and into the repository's secrets with gh. It is never
# shown. The public half goes into app/transplant/update-key.txt, which you commit: every app has it and takes no update without it.
# Run again, it gives the repository the same key. Keep a copy in your password manager: without the key nobody gets updates any more.
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"; repo="${1:-d0lb33/transplant}"
tmp="$(mktemp -d)"; trap 'rm -rf "$tmp"' EXIT
command -v gh >/dev/null || { echo "This needs GitHub's gh, signed in to your account: brew install gh" >&2; exit 1; }
gh auth status >/dev/null 2>&1 || { echo "Sign in first: gh auth login" >&2; exit 1; }
xcrun --sdk macosx swiftc -O -swift-version 5 "$here/release_key.swift" -o "$tmp/key"
"$tmp/key" make "$here/update-key.txt"
"$tmp/key" give | gh secret set TRANSPLANT_UPDATE_KEY --repo "$repo"
echo "$repo has the secret TRANSPLANT_UPDATE_KEY. Now commit app/transplant/update-key.txt"
