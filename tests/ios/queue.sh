#!/bin/bash
# The Transplant app's build queue, with made-up games: one at a time, in order, past one that fails and one that is stopped.
#   tests/ios/queue.sh [a Transplant.app that build.sh --test made]
set -euo pipefail
. "$(cd "$(dirname "$0")" && pwd)/sandbox.sh"
root="$(cd "$(dirname "$0")/../.." && pwd)"; tmp="$(mktemp -d)"; trap 'rm -r "$tmp"' EXIT
app="${1:-}"; if [ -z "$app" ]; then "$root/app/transplant/build.sh" --test "$tmp/app" > /dev/null; app="$tmp/app/Transplant.app"; fi
TRANSPLANT_DEMO=1 SNAPSHOT_QUEUE=1 "$app/Contents/MacOS/Transplant" -ApplePersistenceIgnoreState YES 2>/dev/null
