#!/usr/bin/env bash
# Print the UDID of an available iPhone simulator on the newest iOS runtime.
# With "ipad" as the argument, an 11-inch iPad Air (or any iPad) instead.
set -euo pipefail
KIND=${1:-iphone}
xcrun simctl list devices available -j | KIND=$KIND python3 -c '
import os
import json, re, sys
devs = json.load(sys.stdin)["devices"]
def ver(rt):
    m = re.search(r"iOS-(\d+)-(\d+)", rt)
    return (int(m[1]), int(m[2])) if m else (0, 0)
for rt in sorted((r for r in devs if "iOS" in r), key=ver, reverse=True):
    if os.environ["KIND"] == "ipad":
        pads = [d for d in devs[rt] if d["name"].startswith("iPad")]
        airs = [d for d in pads if d["name"].startswith("iPad Air") and "11" in d["name"]]
        phones = airs or pads
    else:
        phones = [d for d in devs[rt] if d["name"].startswith("iPhone") and "Plus" not in d["name"] and "Max" not in d["name"] and "SE" not in d["name"]]
    if phones:
        phones.sort(key=lambda d: d["name"])
        d = phones[-1]
        print(d["udid"]); print(rt, d["name"], file=sys.stderr); break
else:
    sys.exit("no simulator found")
'
