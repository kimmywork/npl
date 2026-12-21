#!/usr/bin/env bash
# Build the shadow SDK from the same sources and runtime as the ordinary SDK.
# Its compiler can emit ordinary code as well as profiled test executables.
set -euo pipefail
root=$PWD
build=$root/build
stage=$build/coverage-sdk
mkdir -p "$stage/bin" "$stage/tools"
export NPL_PROFILE_ROOT=$root
export NPL_PROFILE_IGNORE
# Use the external QBE process for the large, instrumented SDK builds.
# The resulting compiler still uses its ordinary backend defaults in tests.
export NPL_QBE_EXTERNAL=1
unset NPL_ENABLE_PROFILING NPL_PROFILE_OUT NPL_PROFILE_SOURCE_DIR

scope() {
    NPL_PROFILE_IGNORE=$(printf '%s\n' '**' "$@" 'src/compiler/tests/**' '*-test.scm')
}

case "$1" in
    compiler)
        NPL_PROFILE_IGNORE=$(<tools/ci/coverage-compiler.ignore)
        # Match the ordinary compiler's linkage. The generic shared executable
        # driver only sees the runtime's weak QBE stub, which makes the
        # instrumented compiler silently use external QBE in both P2.3 paths.
        "$build/bin/nplc" --profile --emit=ssa src/compiler/main.scm -o "$stage/nplc.ssa"
        python3 tools/build_nplc_from_seed.py "$build/qbe/qbe" "${CC:-cc}" \
            "$stage/nplc.ssa" "$stage/bin/nplc" \
            "$build"/CMakeFiles/npl_qbe_embed.dir/external/qbe-*/qbe_embed.c.o \
            "$build/qbe/libnpl_qbe.a" "$build/runtime/libnpl_runtime.a" -lm
        rm "$stage/nplc.ssa"
        ;;
    interpreter)
        scope '!src/repl/**' '!lib/npl/repl/**' '!lib/npl/repl*' \
            '!lib/scheme/internal/evaluator*' '!lib/scheme/internal/eval-runtime.sld' \
            '!lib/scheme/internal/orgasm*' '!lib/scheme/internal/reader*' \
            '!lib/scheme/internal/reader/**' '!lib/scheme/internal/frontend*' \
            '!lib/scheme/internal/frontend/**'
        "$build/bin/nplc" --profile --native=shared -c src/repl/main.scm -o "$stage/repl.o"
        "${CC:-cc}" -o "$stage/bin/npli" "$stage/repl.o" \
            -L"$build/lib/npl" -lnpl_runtime -L"$build/lib/npl/native" \
            -Wl,--no-as-needed -lnpl_time -lnpl_unix -lnpl_net -lnpl_fs -lnpl_readline -lnpl_arena \
            -Wl,--as-needed -ldl -rdynamic '-Wl,-rpath,$ORIGIN/../lib/npl' \
            '-Wl,-rpath,$ORIGIN/../lib/npl/native' -lm
        rm "$stage/repl.o"
        ;;
    cli)
        scope '!apps/**' '!lib/npl/lint*' '!lib/npl/lint/**' \
            '!lib/npl/rainbow*' '!lib/npl/rainbow/**' '!lib/npl/doc.sld' '!lib/npl/doc/**'
        "$build/bin/nplc" --profile --native=static apps/npl/main.scm -o "$stage/bin/npl"
        ;;
    helpers)
        scope '!tools/**' '!lib/npl/test*' '!lib/npl/test/**'
        for name in ci-changes run-tests check-test-shards check-separate-compilation check-driver-deps \
            check-optimizations check-phase check-lsp; do
            source="$root/tools/$name.scm"
            if [[ $name == check-optimizations ]]; then
                source="$root/tools/compiler-checks/optimizations.scm"
            fi
            entry="$build/tools/ci-src/$name/profile-entry.scm"
            ln -sfn "$source" "$entry"
            "$build/bin/nplc" --profile "$entry" -o "$stage/tools/$name"
        done
        entry="$build/tools/library-src/profile-entry.scm"
        ln -sfn "$root/tools/libraries-tests.scm" "$entry"
        "$build/bin/nplc" --profile "$entry" -o "$stage/tools/library-checks"
        ;;
    *) printf 'unknown coverage toolchain component: %s\n' "$1" >&2; exit 2 ;;
esac
