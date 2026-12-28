#!/bin/bash
# Build the native MyIsland app (pill + real menu bar status item).
# Output: ~/.local/bin/myisland
set -euo pipefail

SRC_DIR="$(cd "$(dirname "$0")" && pwd)"
OUT_DIR="${MYISLAND_BIN_DIR:-$HOME/.local/bin}"
OUT="$OUT_DIR/myisland"

mkdir -p "$OUT_DIR"
clang -fobjc-arc -O2 -framework AppKit "$SRC_DIR/MyIsland.m" -o "$OUT"
codesign --force --sign - "$OUT" >/dev/null 2>&1 || true
echo "==> Built $OUT"
