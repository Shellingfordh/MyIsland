#!/bin/bash
# Package /Applications/MyIsland.app into a distributable DMG (universal binary).
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
VERSION="${1:-$(tr -d '[:space:]' < "$ROOT/VERSION")}"
echo "$VERSION" > "$ROOT/VERSION"
STAGE="$ROOT/.build/dmg"
OUT="$ROOT/.build/MyIsland-$VERSION-universal.dmg"

bash "$ROOT/app/build.sh"

rm -rf "$STAGE"
mkdir -p "$STAGE"
cp -R /Applications/MyIsland.app "$STAGE/MyIsland.app"
ln -s /Applications "$STAGE/Applications"

hdiutil detach "/Volumes/MyIsland" >/dev/null 2>&1 || true
rm -f "$OUT"
hdiutil create -volname MyIsland -srcfolder "$STAGE" -ov -format UDZO "$OUT" >/dev/null

echo "==> $OUT"
lipo -info "$STAGE/MyIsland.app/Contents/MacOS/MyIsland"
