#!/bin/bash
# Arbiter scenario tests: which session the pill shows.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
mkdir -p "$ROOT/.build"
clang -fobjc-arc -framework Foundation \
  "$ROOT/app/MISession.m" "$ROOT/app/tests/arbiter_tests.m" -o "$ROOT/.build/arbiter_tests"
"$ROOT/.build/arbiter_tests"
