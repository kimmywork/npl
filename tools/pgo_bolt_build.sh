#!/usr/bin/env bash
# Optional 2-stage Profile-Guided Optimization (PGO) + llvm-bolt post-link
# build helper for NPL (Wave 4 L5 / release performance).
#
# Usage:
#   ./tools/pgo_bolt_build.sh [build-dir]
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
BUILD_DIR="${1:-$ROOT/build-pgo}"
PGO_DIR="$BUILD_DIR/pgo-profiles"
mkdir -p "$PGO_DIR"

echo "=== Stage 1: Configure & build PGO-instrumented runtime + tools ==="
cmake -S "$ROOT" -B "$BUILD_DIR/stage1" -G Ninja \
  -DCMAKE_BUILD_TYPE=Release \
  -DNPL_PGO_MODE=GENERATE \
  -DNPL_PGO_DIR="$PGO_DIR"
cmake --build "$BUILD_DIR/stage1" -j8

echo "=== Stage 2: Collect training profiles ==="
LLVM_PROFILE_FILE="$PGO_DIR/npl-%p.profraw" \
  "$BUILD_DIR/stage1/bin/nplc" --stdlib-root "$ROOT/lib" --emit-qbe \
  "$ROOT/tests/fixtures/direct-calls/native.scm" > /dev/null
LLVM_PROFILE_FILE="$PGO_DIR/npl-npli-%p.profraw" \
  "$BUILD_DIR/stage1/bin/npli" --stdlib-root "$ROOT/lib" \
  "$ROOT/tests/fixtures/direct-calls/native.scm" > /dev/null

if command -v llvm-profdata >/dev/null 2>&1; then
  llvm-profdata merge -output="$PGO_DIR/default.profdata" "$PGO_DIR"/*.profraw
fi

echo "=== Stage 3: Configure & build PGO-optimized final binaries ==="
BOLT_FLAG="OFF"
if command -v llvm-bolt >/dev/null 2>&1; then
  BOLT_FLAG="ON"
fi
cmake -S "$ROOT" -B "$BUILD_DIR/final" -G Ninja \
  -DCMAKE_BUILD_TYPE=Release \
  -DNPL_PGO_MODE=USE \
  -DNPL_PGO_DIR="$PGO_DIR" \
  -DNPL_BOLT_RELOCS="$BOLT_FLAG"
cmake --build "$BUILD_DIR/final" -j8

echo "PGO build complete: $BUILD_DIR/final"
if [ "$BOLT_FLAG" = "ON" ]; then
  echo "Binaries linked with --emit-relocs; ready for llvm-bolt optimization."
fi
