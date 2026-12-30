#!/usr/bin/env bash
# Builds the soak and prints where the program is. Any extra options go to `swift build`.
set -euo pipefail
cd "$(dirname "$0")/.."
options=(-c release --product GlanceSoak "$@")
swift build "${options[@]}" >&2
echo "$(swift build "${options[@]}" --show-bin-path)/GlanceSoak"
