#!/bin/bash
# Build MyIsland.app and install it into /Applications.
# The bundle carries the real product icon (assets/myisland-icon.icns),
# so Finder / Launchpad / the menu bar all show the same logo.
set -euo pipefail

SRC_DIR="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$SRC_DIR/.." && pwd)"
BUILD="$ROOT/.build"
APP_DIR="${MYISLAND_APP_DIR:-/Applications/MyIsland.app}"
VERSION="$(tr -d '[:space:]' < "$ROOT/VERSION")"

mkdir -p "$BUILD"
# Universal binary: Apple Silicon + Intel, one bundle for both.
# Pin the deployment target. Without it, clang stamps this Mac's OS into
# LC_BUILD_VERSION, and older Intel Macs refuse to launch with a prohibition icon.
DEPLOY=(-mmacosx-version-min=13.0)
clang -fobjc-arc -O2 -arch arm64 -arch x86_64 "${DEPLOY[@]}" \
  -framework AppKit -framework QuartzCore -framework ServiceManagement -framework CoreAudio -framework AudioToolbox -framework CoreImage \
  "$SRC_DIR/MyIsland.m" "$SRC_DIR/MIMedia.m" "$SRC_DIR/MISession.m" "$SRC_DIR/MIGlow.m" -o "$BUILD/MyIsland"
lipo -info "$BUILD/MyIsland"
# Now Playing helper: universal dylib loaded by /usr/bin/perl.
clang -dynamiclib -fobjc-arc -O2 -arch arm64 "${DEPLOY[@]}" -framework Foundation \
  "$SRC_DIR/nowplaying_helper.m" -o "$BUILD/MyIslandNowPlaying.arm64.dylib"
clang -dynamiclib -fobjc-arc -O2 -arch x86_64 "${DEPLOY[@]}" -framework Foundation \
  "$SRC_DIR/nowplaying_helper.m" -o "$BUILD/MyIslandNowPlaying.x86_64.dylib"
lipo -create "$BUILD/MyIslandNowPlaying.arm64.dylib" "$BUILD/MyIslandNowPlaying.x86_64.dylib" \
  -output "$BUILD/MyIslandNowPlaying.dylib"

mkdir -p "$APP_DIR/Contents/MacOS" "$APP_DIR/Contents/Resources"
cp "$BUILD/MyIsland" "$APP_DIR/Contents/MacOS/MyIsland"
cp "$BUILD/MyIslandNowPlaying.dylib" "$APP_DIR/Contents/Resources/MyIslandNowPlaying.dylib"
cp "$SRC_DIR/nowplaying.pl" "$APP_DIR/Contents/Resources/nowplaying.pl"
chmod +x "$APP_DIR/Contents/Resources/nowplaying.pl"
cp "$SRC_DIR/Info.plist" "$APP_DIR/Contents/Info.plist"
# Stamp the real version every build so the installed bundle is identifiable.
/usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $VERSION" "$APP_DIR/Contents/Info.plist"
/usr/libexec/PlistBuddy -c "Set :CFBundleVersion $VERSION" "$APP_DIR/Contents/Info.plist"
cp "$ROOT/assets/myisland-icon.icns" "$APP_DIR/Contents/Resources/myisland-icon.icns"
cp "$ROOT/assets/myisland-icon.png" "$APP_DIR/Contents/Resources/myisland-icon.png"

# Sign with a stable identity when available: ad-hoc signatures change cdhash on
# every build, which makes macOS treat the app as new and drops its Accessibility
# grant. A fixed certificate keeps the designated requirement stable.
IDENTITY="${MYISLAND_SIGN_IDENTITY:-MyIsland Local Signing}"
# ad-hoc 不能带 com.apple.mediaremote.read：本机实测该受限 entitlement 会让
# M 系列直接 SIGKILL（launchd 163）。Now Playing 读接口即使带上也不返回数据。
if [ "$IDENTITY" = "adhoc" ]; then
  # 钥匙串不可用（未解锁/私钥访问被拦）时用 ad-hoc：不需要证书，构建不会卡住。
  codesign --force --deep --sign - "$APP_DIR" >/dev/null 2>&1 \
    && echo "==> Signed ad-hoc (Accessibility must be re-granted after each rebuild)"
elif security find-identity -v -p codesigning 2>/dev/null | grep -q "$IDENTITY"; then
  codesign --force --deep --sign "$IDENTITY" "$APP_DIR" >/dev/null 2>&1 \
    && echo "==> Signed with: $IDENTITY"
else
  codesign --force --deep --sign - "$APP_DIR" >/dev/null 2>&1 || true
  echo "==> Signed ad-hoc (Accessibility must be re-granted after each rebuild)"
fi
echo "==> Installed $APP_DIR"
