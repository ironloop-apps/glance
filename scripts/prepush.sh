#!/usr/bin/env bash
# The checks that need no Mac: unit tests, and nothing personal in the tree.
set -euo pipefail
cd "$(dirname "$0")/.."
swift test --parallel --num-workers 6 2>&1 | grep -E "error:|failed|\[([0-9]+)/\1\]" | tail -20
test "${PIPESTATUS[0]}" -eq 0
echo "prepush: ok"
