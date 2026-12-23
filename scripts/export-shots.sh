#!/usr/bin/env bash
# Export XCTest screenshot attachments from an .xcresult into a folder.
set -uo pipefail
RES=$1; OUT=$2
mkdir -p "$OUT"
[ -d "$RES" ] || { echo "no result bundle at $RES"; exit 0; }
xcrun xcresulttool export attachments --path "$RES" --output-path "$OUT" || echo "attachment export failed"
# Rename exported files to their suggested (test-given) names when a manifest exists.
if [ -f "$OUT/manifest.json" ]; then
  python3 - "$OUT" <<'PY'
import json, os, sys
out = sys.argv[1]
for test in json.load(open(os.path.join(out, "manifest.json"))):
    for a in test.get("attachments", []):
        src = os.path.join(out, a["exportedFileName"])
        name = a.get("suggestedHumanReadableName") or a["exportedFileName"]
        if os.path.exists(src):
            safe = "".join(c if c.isalnum() or c in "._-" else "_" for c in name)
            os.replace(src, os.path.join(out, safe))
# Anything else exported with unsafe characters (failure descriptions) gets a safe name too.
for f in os.listdir(out):
    safe = "".join(c if c.isalnum() or c in "._-" else "_" for c in f)
    if safe != f:
        os.replace(os.path.join(out, f), os.path.join(out, safe))
PY
fi
ls -la "$OUT"
