#!/bin/bash
# Build the native menu bar icon (NSStatusItem) for MyIsland.
# Output: ~/.local/bin/myisland-menubar
set -euo pipefail

SRC_DIR="$(cd "$(dirname "$0")" && pwd)"
OUT_DIR="${MYISLAND_BIN_DIR:-$HOME/.local/bin}"
OUT="$OUT_DIR/myisland-menubar"

mkdir -p "$OUT_DIR"
clang -fobjc-arc -O2 -framework AppKit \
  "$SRC_DIR/MyIslandMenu.m" -o "$OUT"
codesign --force --sign - "$OUT" >/dev/null 2>&1 || true
echo "==> Built $OUT"
