#!/usr/bin/env bash
# ci-test.sh iphone|ipad : runs every test on that simulator; results in build/<device>.
set -uo pipefail
OUT=build/$1
mkdir -p "$OUT"
UDID=$(scripts/pick-sim.sh "$1") || exit 1
only=()
for name in ${ONLY:-}; do only+=("-only-testing:GlanceUITests/EveryButtonTests/$name"); done
xcrun simctl boot "$UDID" || true
xcrun simctl bootstatus "$UDID" -b
xcodebuild test -project HomelabGlance.xcodeproj -scheme HomelabGlance \
  -destination "id=$UDID" -derivedDataPath build/dd \
  -resultBundlePath "$OUT/Test.xcresult" \
  ${only[@]+"${only[@]}"} \
  -retry-tests-on-failure -test-iterations 2 \
  -test-timeouts-enabled YES -default-test-execution-time-allowance 600 \
  > "$OUT/test.log" 2>&1
status=$?
grep -E "error:|warning: .*(deprecat|main actor|Sendable)|Test Case .*(passed|failed)|Executed [0-9]+ test|AUDIT|PROBE" "$OUT/test.log" \
  | sed 's#/Users/runner/work/[^ ]*/##' | sort -u | head -250
tail -n 15 "$OUT/test.log"
scripts/export-shots.sh "$OUT/Test.xcresult" "$OUT/shots" > /dev/null || true
xcrun simctl shutdown "$UDID" || true
exit $status
