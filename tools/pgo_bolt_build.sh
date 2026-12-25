#!/usr/bin/env bash
# Optional 2-stage Profile-Guided Optimization (PGO) + llvm-bolt post-link
# build helper for NPL (Wave 4 L5 / release performance).
#
# Usage:
#   bash tools/pgo_bolt_build.sh [build-dir]
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
BUILD_DIR="${1:-$ROOT/build-pgo}"
PGO_DIR="$BUILD_DIR/pgo-profiles"
WORK_DIR="$BUILD_DIR/work"
mkdir -p "$PGO_DIR"

echo "=== Stage 1: Configure & build PGO-instrumented runtime + tools ==="
cmake -S "$ROOT" -B "$WORK_DIR" -G Ninja \
  -DCMAKE_BUILD_TYPE=Release \
  -DNPL_PGO_MODE=GENERATE \
  -DNPL_PGO_DIR="$PGO_DIR"

COMPILER_ID="$(sed -n 's/^CMAKE_C_COMPILER_ID:STRING=//p' "$WORK_DIR/CMakeCache.txt" | head -n 1)"
if [[ "$COMPILER_ID" == *Clang* ]]; then
  if ! command -v llvm-profdata >/dev/null 2>&1; then
    echo "error: Clang PGO requires llvm-profdata on PATH" >&2
    exit 1
  fi
fi

cmake --build "$WORK_DIR" -j8

echo "=== Stage 2: Collect training profiles ==="
LLVM_PROFILE_FILE="$PGO_DIR/npl-%p.profraw" \
  "$WORK_DIR/bin/nplc" --stdlib-root "$ROOT/lib" --emit-qbe \
  "$ROOT/tests/fixtures/direct-calls/native.scm" > /dev/null
LLVM_PROFILE_FILE="$PGO_DIR/npl-npli-%p.profraw" \
  "$WORK_DIR/bin/npli" --stdlib-root "$ROOT/lib" \
  "$ROOT/tests/fixtures/direct-calls/native.scm" > /dev/null

if [[ "$COMPILER_ID" == *Clang* ]]; then
  shopt -s nullglob
  profraws=("$PGO_DIR"/*.profraw)
  shopt -u nullglob
  if [ "${#profraws[@]}" -eq 0 ]; then
    echo "error: no Clang .profraw profile files were generated in $PGO_DIR" >&2
    exit 1
  fi
  llvm-profdata merge -output="$PGO_DIR/default.profdata" "${profraws[@]}"
fi

echo "=== Stage 3: Configure & build PGO-optimized final binaries ==="
BOLT_FLAG="OFF"
if command -v llvm-bolt >/dev/null 2>&1; then
  BOLT_FLAG="ON"
fi
# Reuse the same build directory for GCC so .gcda object-path identity matches
# Stage 1; Clang consumes merged default.profdata and builds cleanly in place.
cmake -S "$ROOT" -B "$WORK_DIR" -G Ninja \
  -DCMAKE_BUILD_TYPE=Release \
  -DNPL_PGO_MODE=USE \
  -DNPL_PGO_DIR="$PGO_DIR" \
  -DNPL_BOLT_RELOCS="$BOLT_FLAG"
cmake --build "$WORK_DIR" --clean-first -j8

echo "PGO build complete: $WORK_DIR"
if [ "$BOLT_FLAG" = "ON" ]; then
  echo "Binaries linked with --emit-relocs; ready for llvm-bolt optimization."
fi
