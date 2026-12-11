#!/bin/bash
# Build npli (REPL and program runner) with nplc.
# Usage: ./tools/build_npli.sh [output-path]

set -eu

ROOT=$(cd "$(dirname "$0")/.." && pwd)
BUILD_DIR="${NPL_BUILD_DIR:-$ROOT/build}"
OUTPUT=${1:-"$BUILD_DIR/bin/npli"}

# CMake builds nplc first and sets NPL_SKIP_NPLC_BUILD to avoid recursion.
if [ -z "${NPL_SKIP_NPLC_BUILD:-}" ]; then
    if [ ! -f "$BUILD_DIR/CMakeCache.txt" ]; then
        cmake -S "$ROOT" -B "$BUILD_DIR" -G Ninja >/dev/null
    fi
    cmake --build "$BUILD_DIR" --target nplc npl_time_shared npl_unix_shared npl_net_shared npl_fs_shared >/dev/null
fi
mkdir -p "$(dirname "$OUTPUT")"

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

npl_escape() {
    printf '%s' "$1" | sed 's/\\/\\\\/g; s/"/\\"/g'
}

{
    printf '%s\n' \
        '(import (scheme base)' \
        '        (scheme read)' \
        '        (scheme write)' \
        '        (scheme process-context)' \
        '        (scheme file)' \
        '        (npl process)' \
        '        (only (npl util) path-directory)' \
        '        (scheme repl)' \
        '        (scheme internal evaluator)' \
        '        (only (npl internal frontend) package-meta-shared-files)' \
        '        (npl internal repl-io)' \
        '        (only (npl internal primitive) read-file))'
    printf '(define REPL-STDLIB "%s")\n' "$(npl_escape "$ROOT/lib")"
    printf '(include "%s")\n' "$(npl_escape "$ROOT/src/repl/main.scm")"
} > "$work/repl.scm"

# npli is the dynamic runtime: the runtime and core native packages are
# shared objects beside the executable.  This is one runtime instance, so
# shared package objects and C libraries loaded with npli -l resolve the same
# runtime symbols.
RUNTIME_DIR="$BUILD_DIR/lib/npl"
NATIVE="$BUILD_DIR/lib/npl/native"
"$BUILD_DIR/bin/nplc" --native=shared -c "$work/repl.scm" -o "$work/repl.o"
case "$(uname -s)" in
    Darwin)
        extra=()
        core_libs=(-lnpl_time -lnpl_unix -lnpl_net -lnpl_fs)
        rpath=(-Wl,-rpath,@loader_path/../lib/npl
               -Wl,-rpath,@loader_path/../lib/npl/native)
        ;;
    *)
        extra=(-ldl -rdynamic)
        core_libs=(-Wl,--no-as-needed -lnpl_time -lnpl_unix -lnpl_net -lnpl_fs -Wl,--as-needed)
        rpath=(-Wl,-rpath,'$ORIGIN/../lib/npl'
               -Wl,-rpath,'$ORIGIN/../lib/npl/native')
        ;;
esac
"${NPL_CC:-${CC:-cc}}" -o "$OUTPUT" "$work/repl.o" \
    -L"$RUNTIME_DIR" -lnpl_runtime \
    -L"$NATIVE" "${core_libs[@]}" "${rpath[@]}" \
    ${extra[@]+"${extra[@]}"} -lm
# The pre-rename binary is no longer produced or used.
rm -f "$ROOT/build/bin/npl-repl"
printf 'built npli: %s\n' "$OUTPUT"
