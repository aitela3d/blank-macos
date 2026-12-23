#!/bin/bash
# Build once, then run the test classes in four groups at the same time (less than half the time of test.sh).
# Usage: scripts/test_parallel.sh
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"
"$ROOT/scripts/test.sh" build-for-testing || exit 1
GROUPS_LIST=(
  "FormatMatrixTests ConvertPictureTests"
  "MaskingTests BatchTests SnapshotTests"
  "ConvertVideoTests"
  "REST"
)
ALL="$(grep -lE 'XCTestCase|ConvertTestCase' BlankTests/*.swift | xargs grep -hoE 'final class [A-Za-z]+Tests: (XCTestCase|ConvertTestCase)' | awk '{print $3}' | tr -d ':' | sort -u)"
NAMED="${GROUPS_LIST[0]} ${GROUPS_LIST[1]} ${GROUPS_LIST[2]}"
REST=""
for t in $ALL; do [[ " $NAMED " == *" $t "* ]] || REST="$REST $t"; done
GROUPS_LIST[3]="$REST"
PIDS=(); FAILED=0
for i in 0 1 2 3; do
  ARGS=(); for t in ${GROUPS_LIST[$i]}; do ARGS+=("-only-testing:BlankTests/$t"); done
  rm -rf "build/part$i.xcresult"
  xcodebuild test-without-building -project Blank.xcodeproj -scheme Blank -destination 'platform=macOS,arch=arm64' \
    -derivedDataPath build/DerivedData -resultBundlePath "build/part$i.xcresult" "${ARGS[@]}" > "build/part$i.log" 2>&1 &
  PIDS+=($!)
done
for i in 0 1 2 3; do wait "${PIDS[$i]}" || FAILED=1; done
for i in 0 1 2 3; do
  grep -E "error: -\[" "build/part$i.log" | sort -u
  grep -E "Executed [0-9]+ tests" "build/part$i.log" | tail -1
done
[[ $FAILED -eq 0 ]] && echo "ALL OK" || { echo "FAILED, logs: build/part*.log"; exit 1; }
