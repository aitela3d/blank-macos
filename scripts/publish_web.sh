#!/bin/bash
# Builds the phone version from the committed code and publishes it to the "gh-pages" branch of the public
# repository aitela3d/blank (GitHub Pages). The repository must exist already.
# Usage: scripts/publish_web.sh [--dry-run]
set -euo pipefail
cd "$(dirname "$0")/.."
ROOT=$PWD
DRY=${1:-}
URL=https://github.com/aitela3d/blank.git

[ -z "$(git status --porcelain)" ] || { echo "Commit everything first."; exit 1; }
VERSION=$(node -p "require('./web/package.json').version")
WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT

echo "==> Building $VERSION"
mkdir "$WORK/src" "$WORK/pages"
git archive HEAD web Blank Localization Vendor/Tools/licenses | tar -x -C "$WORK/src"
(cd "$WORK/src/web" && ln -s "$ROOT/web/node_modules" node_modules && npm run build > "$WORK/build.log" 2>&1) || { tail -30 "$WORK/build.log"; exit 1; }
cp -R "$WORK/src/web/dist/." "$WORK/pages/"
touch "$WORK/pages/.nojekyll"
# README, the license and the presentation are for people who open the repository. They are added after the build, so the app never downloads them.
git archive HEAD LICENSE docs/phone-repository.md docs/blank-en.pdf docs/blank-ru.pdf | tar -x -C "$WORK/src"
cp "$WORK/src/docs/phone-repository.md" "$WORK/pages/README.md"
cp "$WORK/src/LICENSE" "$WORK/pages/LICENSE"
cp "$WORK/src/docs/blank-en.pdf" "$WORK/src/docs/blank-ru.pdf" "$WORK/pages/"

echo "==> Checking that nothing personal and no keys leave"
# A rule of the cleaner itself contains "/Users/|": only a path with a name after it counts.
BAD="(gh[pousr]_[A-Za-z0-9]{20}|github_pat_[A-Za-z0-9_]{30}|sk-or-v1-[a-f0-9]{20}|BEGIN [A-Z ]*PRIVATE KEY|/Users""/[A-Za-z0-9._-]|$(id -un))"
if grep -rnoIEi "$BAD" "$WORK/pages" | head -5 | grep .; then echo "Stopped: personal data or a key found."; exit 1; fi
if [ -f scripts/.public-blocklist ] && grep -rnoIi -f scripts/.public-blocklist "$WORK/pages" | cut -c1-200 | head -5 | grep .; then echo "Stopped: a word from scripts/.public-blocklist found."; exit 1; fi
du -sh "$WORK/pages" | cut -f1
if [ "$DRY" = --dry-run ]; then (cd "$WORK/pages" && find . -type f ! -path './cmaps/*' ! -path './pdf-fonts/*' | sort); echo "Dry run: nothing was published."; exit 0; fi

echo "==> Publishing"
# The address that GitHub gives for public commits, never the one from the settings of this Mac.
NAME=aitela3d
EMAIL=308340739+aitela3d@users.noreply.github.com
git clone -q --depth 1 --branch gh-pages "$URL" "$WORK/old" 2> /dev/null || git init -q -b gh-pages "$WORK/old"
mv "$WORK/old/.git" "$WORK/pages/.git"
cd "$WORK/pages"
git add -A
if git diff --cached --quiet; then echo "Nothing new."; exit 0; fi
git -c user.name="$NAME" -c user.email="$EMAIL" commit -qm "Blank $VERSION for the phone"
git push -q "$URL" gh-pages
echo "Published: https://aitela3d.github.io/blank/ (GitHub needs a minute)"
