#!/bin/bash
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
exec bash "$here/managed_probe.sh" "$1" "$2" "$here/factory.cs"
