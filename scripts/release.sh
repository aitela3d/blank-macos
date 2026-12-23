#!/bin/bash
# Builds build/release/Blank.dmg, the file that people download from GitHub Releases.
# The app is ad-hoc signed (no paid Apple Developer account, so not notarized): on first launch the
# user confirms it once in System Settings → Privacy & Security → Open Anyway.
# It only builds and checks; publishing is a separate step with the owner's OK (see PROGRESS.md).
set -euo pipefail
cd "$(dirname "$0")/.."

OUT=build/release
DERIVED=build/DerivedData.release.noindex
LOG=build/release.log
mkdir -p "$OUT"

echo "==> Building Release (ad-hoc signed, stripped)"
if ! xcodebuild -project Blank.xcodeproj -scheme Blank -configuration Release \
    -destination 'platform=macOS,arch=arm64' -derivedDataPath "$DERIVED" \
    DEPLOYMENT_POSTPROCESSING=YES STRIP_INSTALLED_PRODUCT=YES STRIP_STYLE=debugging COPY_PHASE_STRIP=NO \
    CLANG_COVERAGE_MAPPING=NO ENABLE_CODE_COVERAGE=NO DEBUG_INFORMATION_FORMAT=dwarf \
    "OTHER_SWIFT_FLAGS=\$(inherited) -file-prefix-map $PWD=." \
    build > "$LOG" 2>&1; then
    grep -E "error:|warning:" "$LOG" | head -20 || true
    echo "Release build FAILED. Full log: $LOG"
    exit 1
fi

APP="$DERIVED/Build/Products/Release/Blank.app"
codesign --verify --deep --strict "$APP"

if size -m "$APP/Contents/MacOS/Blank" | grep -q "__llvm_prf_cnts"; then
    echo "Stopped: the app was built with the counters of code coverage, they are only for tests."
    exit 1
fi

echo "==> Checking that nothing of this Mac is left in the app"
if grep -rlaF -e "$(id -un)" -e "$HOME" "$APP"; then
    echo "Stopped: the files above name this Mac or its user."
    exit 1
fi

echo "==> Packaging"
STAGE=$(mktemp -d)
trap 'rm -rf "$STAGE"' EXIT
ditto "$APP" "$STAGE/Blank.app"
ln -s /Applications "$STAGE/Applications"
rm -f "$OUT/Blank.dmg"
hdiutil create -volname Blank -srcfolder "$STAGE" -format ULMO "$OUT/Blank.dmg" -quiet
hdiutil verify "$OUT/Blank.dmg" -quiet

VERSION=$(plutil -extract CFBundleShortVersionString raw "$APP/Contents/Info.plist")
echo "Blank $VERSION → $OUT/Blank.dmg ($(du -h "$OUT/Blank.dmg" | cut -f1 | tr -d ' '))"
shasum -a 256 "$OUT/Blank.dmg"
