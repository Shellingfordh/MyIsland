#!/bin/bash
# Static checks for the shell scripts (bash -n always; shellcheck when available).
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

status=0
for f in sketchybarrc plugins/*.sh scripts/*.sh; do
  if ! bash -n "$f"; then
    echo "syntax error: $f"
    status=1
  fi
done

if command -v shellcheck >/dev/null 2>&1; then
  if ! shellcheck -x -S warning sketchybarrc plugins/*.sh scripts/*.sh; then
    status=1
  fi
else
  echo "shellcheck not installed; skipped (brew install shellcheck)"
fi

exit "$status"
