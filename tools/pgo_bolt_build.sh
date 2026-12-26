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

# Isolate each run so stale profiles from prior failed/interrupted runs are
# never mixed into the final PGO build.
rm -rf "$PGO_DIR"
mkdir -p "$PGO_DIR"

echo "=== Stage 1: Configure & build PGO-instrumented runtime + tools ==="
cmake -S "$ROOT" -B "$WORK_DIR" -G Ninja \
  -DCMAKE_BUILD_TYPE=Release \
  -DNPL_PGO_MODE=GENERATE \
  -DNPL_PGO_DIR="$PGO_DIR"

# CMAKE_C_COMPILER_ID is written to CMakeFiles/<ver>/CMakeCCompiler.cmake
# rather than CMakeCache.txt.
COMPILER_CMAKE="$(find "$WORK_DIR/CMakeFiles" -maxdepth 2 -name 'CMakeCCompiler.cmake' -print -quit)"
COMPILER_ID=""
if [ -n "$COMPILER_CMAKE" ]; then
  COMPILER_ID="$(sed -n 's/^set(CMAKE_C_COMPILER_ID "\([^"]*\)")$/\1/p' "$COMPILER_CMAKE" | head -n 1)"
fi
if [ -z "$COMPILER_ID" ]; then
  echo "error: failed to determine CMAKE_C_COMPILER_ID from $WORK_DIR/CMakeFiles" >&2
  exit 1
fi
echo "Detected C compiler ID: $COMPILER_ID"

if [[ "$COMPILER_ID" == *Clang* ]]; then
  if ! command -v llvm-profdata >/dev/null 2>&1; then
    echo "error: Clang PGO requires llvm-profdata on PATH" >&2
    exit 1
  fi
fi

cmake --build "$WORK_DIR" -j8

echo "=== Stage 2: Collect training profiles ==="
LLVM_PROFILE_FILE="$PGO_DIR/npl-nplc-%p.profraw" \
  "$WORK_DIR/bin/nplc" --stdlib-root "$ROOT/lib" --emit-qbe \
  "$ROOT/tests/fixtures/direct-calls/native.scm" > /dev/null
LLVM_PROFILE_FILE="$PGO_DIR/npl-npli-%p.profraw" \
  "$WORK_DIR/bin/npli" --stdlib-root "$ROOT/lib" \
  "$ROOT/tests/fixtures/direct-calls/native.scm" > /dev/null

if [[ "$COMPILER_ID" == *Clang* ]]; then
  shopt -s nullglob
  nplc_profraws=("$PGO_DIR"/npl-nplc-*.profraw)
  npli_profraws=("$PGO_DIR"/npl-npli-*.profraw)
  shopt -u nullglob
  if [ "${#nplc_profraws[@]}" -eq 0 ] || [ "${#npli_profraws[@]}" -eq 0 ]; then
    echo "error: expected Clang .profraw files from both nplc and npli training runs in $PGO_DIR" >&2
    exit 1
  fi
  llvm-profdata merge -output="$PGO_DIR/default.profdata" "${nplc_profraws[@]}" "${npli_profraws[@]}"
else
  if [ -z "$(find "$PGO_DIR" -name '*.gcda' -print -quit)" ]; then
    echo "error: no GCC .gcda profile files were generated in $PGO_DIR" >&2
    exit 1
  fi
fi

echo "=== Stage 3: Configure & build PGO-optimized final binaries ==="
BOLT_FLAG="OFF"
if [ "$(uname -s)" = "Linux" ] && command -v llvm-bolt >/dev/null 2>&1; then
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
