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

# 分发版必须用 ad-hoc 签名。本地开发用的自签名证书（MyIsland Local Signing）
# 在其他 Mac 上不受信任，Gatekeeper 会直接报“已损坏/无法打开”；ad-hoc 只会
# 提示“无法验证开发者”，可以右键打开或在 系统设置 → 隐私与安全性 里放行。
codesign --force --deep --sign - "$STAGE/MyIsland.app" >/dev/null 2>&1 || true
echo "==> Distribution signature: ad-hoc"

hdiutil detach "/Volumes/MyIsland" >/dev/null 2>&1 || true
rm -f "$OUT"
hdiutil create -volname MyIsland -srcfolder "$STAGE" -ov -format UDZO "$OUT" >/dev/null

echo "==> $OUT"
lipo -info "$STAGE/MyIsland.app/Contents/MacOS/MyIsland"
