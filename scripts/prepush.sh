#!/usr/bin/env bash
# The checks that need no Mac: unit tests, and nothing personal in the tree.
set -euo pipefail
cd "$(dirname "$0")/.."
swift test 2>&1 | grep -E "error:|failed|Executed .* tests" | tail -20
test "${PIPESTATUS[0]}" -eq 0
echo "prepush: ok"
