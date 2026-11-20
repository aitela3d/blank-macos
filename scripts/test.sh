#!/bin/bash
# Build and run all tests. Fails on any compiler warning in our code.
# Usage: scripts/test.sh [build|test] [-only-testing:BlankTests/SomeTests]
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"
ACTION="${1:-test}"; shift || true
mkdir -p build
LOG="build/$ACTION.log"

xcodebuild -project Blank.xcodeproj -scheme Blank -configuration Debug \
  -destination 'platform=macOS,arch=arm64' -derivedDataPath build/DerivedData \
  "$ACTION" "$@" > "$LOG" 2>&1
STATUS=$?

# Compiler warnings in our sources (ignore vendored package and tool noise).
# Runtime messages printed by XCTest/SwiftUI during tests look like "file:line: warning: -[Class test]" — not compiler warnings.
WARNINGS="$(grep -E ': warning: ' "$LOG" | grep -v '/Vendor/ZIPFoundation/' | grep -v 'appintentsmetadataprocessor' | grep -v ': warning: -\[' | sort -u)"
ERRORS="$(grep -E ': error: ' "$LOG" | sort -u)"
[[ -n "$ERRORS" ]] && { echo "ERRORS:"; echo "$ERRORS" | head -40; }
[[ -n "$WARNINGS" ]] && { echo "WARNINGS:"; echo "$WARNINGS" | head -40; }
grep -E "(Test Case .* failed|error: -\[|XCTAssert|Executed [0-9]+ tests?)" "$LOG" | grep -v "passed" | tail -40
grep -E '\*\* (BUILD|TEST) (SUCCEEDED|FAILED) \*\*' "$LOG" | tail -1

if [[ $STATUS -ne 0 ]]; then echo "FAILED (exit $STATUS), log: $LOG"; exit $STATUS; fi
if [[ -n "$WARNINGS" ]]; then echo "FAILED: compiler warnings present"; exit 1; fi
echo "OK"
