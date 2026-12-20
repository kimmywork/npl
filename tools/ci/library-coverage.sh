#!/usr/bin/env bash
# Collect independently, then verify the instrumentation and gate a merged
# report. Run from the repository root with the verified build tree.
set -euo pipefail

if [[ $# != 2 ]]; then
    echo "usage: $0 npli|nplc|report OUTPUT" >&2
    exit 2
fi
mode=$1
out=$2
bin=$PWD/build/bin
mkdir -p "$out/raw" "$out/report" "$out/work"
out=$(cd "$out" && pwd)
raw=$out/raw
report=$out/report
work=$out/work
export NPL_PROFILE_ROOT=$PWD
export NPL_ENABLE_PROFILING=1

collect() {
    local name=$1 source=$2 scope=$3
    export NPL_PROFILE_SOURCE_DIR=$scope
    export NPL_PROFILE_OUT=$raw/$mode-$name-%p.nplprofraw
    if [[ $mode == npli ]]; then
        "$bin/npli" --profile "$source" > "$work/$mode-$name.stdout"
    else
        "$bin/nplc" --profile "$source" -o "$work/$name"
        "$work/$name" > "$work/$mode-$name.stdout"
    fi
}

case "$mode" in
    npli|nplc)
        # Reruns must not mix a previous run's PID-named files into this one.
        rm -f "$raw/$mode-"*.nplprofraw
        collect flow tests/coverage/flow.scm tests/coverage
        collect charset tests/unit/char-set-test.scm lib/npl/char-set.sld
        collect json tests/unit/json-test.scm lib/npl/json.sld
        collect decimal tests/unit/decimal-money-test.scm lib/npl/decimal.sld
        collect excluded tests/coverage/excluded-test.scm tests/coverage
        if [[ $mode == nplc ]]; then
            NPL_VTHREAD_CARRIERS=4 collect concurrent tests/coverage/concurrent.scm tests/coverage
            NPL_PROFILE_OUT="$raw/nplc-zero-%p.nplprofraw" \
                "$bin/nplc" --emit=profile-map tests/coverage/unloaded.sld
            rm -f "$work/disabled.nplprofraw"
            NPL_ENABLE_PROFILING=0 NPL_PROFILE_OUT="$work/disabled.nplprofraw" \
                "$work/flow" > "$work/disabled.stdout"
            test ! -e "$work/disabled.nplprofraw"
            diff -u "$work/nplc-flow.stdout" "$work/disabled.stdout"
        fi
        ;;
    report)
        diff -u "$work/nplc-flow.stdout" "$work/npli-flow.stdout"
        python3 tools/ci/library-coverage-check.py raw "$raw"
        "$bin/npl" coverage merge "$raw"/*.nplprofraw -o "$report/merged.nplprofraw"
        inputs=("$raw"/*.nplprofraw)
        reverse=()
        for ((i = ${#inputs[@]} - 1; i >= 0; i--)); do reverse+=("${inputs[i]}"); done
        "$bin/npl" coverage merge "${reverse[@]}" -o "$work/reversed.nplprofraw"
        cmp "$report/merged.nplprofraw" "$work/reversed.nplprofraw"
        python3 tools/ci/library-coverage-check.py stale "$raw" "$work/stale.nplprofraw"
        if "$bin/npl" coverage merge "$raw"/npli-flow-*.nplprofraw "$work/stale.nplprofraw" \
            -o "$work/unexpected.nplprofraw" > "$work/expected-stale-failure.txt" 2>&1; then
            echo 'Merge unexpectedly accepted profiles from different source revisions' >&2
            exit 1
        fi
        grep -q 'coverage: source hash mismatch' "$work/expected-stale-failure.txt"
        # Floors start slightly below the measured Linux baseline, with
        # per-library floors so improvements elsewhere cannot mask a drop.
        gate_status=0
        "$bin/npl" coverage report "$report/merged.nplprofraw" \
            --ignore 'tests/**' \
            --format text --out "$report/summary.txt" \
            --format json --out "$report/summary.json" \
            --format lcov --out "$report/lcov.info" \
            --min-line 65 --min-branch 48 --min-condition 48 \
            --module lib/npl/char-set.sld --min-line 90 --min-branch 72 --min-condition 72 \
            --module lib/npl/json.sld --min-line 49 --min-branch 35 --min-condition 37 \
            --module lib/npl/decimal.sld --min-line 85 --min-branch 73 --min-condition 76 \
            || gate_status=$?
        if [[ $gate_status != 0 && $gate_status != 3 ]]; then exit "$gate_status"; fi
        awk '/^(lib\/|TOTAL |PASS |FAIL )/' "$report/summary.txt"
        if [[ -v GITHUB_STEP_SUMMARY ]]; then
            {
                echo '## Library execution coverage'
                echo 'Selected library tests, merged from npli and nplc.'
                echo '<pre>'
                awk '/^(lib\/|TOTAL |PASS |FAIL )/' "$report/summary.txt"
                echo '</pre>'
            } >> "$GITHUB_STEP_SUMMARY"
        fi
        python3 tools/ci/library-coverage-check.py report "$report" "$gate_status"
        if "$bin/npl" coverage report "$report/merged.nplprofraw" \
            --module tests/coverage/unloaded.sld --min-line 1 \
            > "$work/expected-gate-failure.txt"; then
            echo 'Unloaded module unexpectedly passed the gate' >&2
            exit 1
        else
            status=$?
            test "$status" -eq 3
        fi
        exit "$gate_status"
        ;;
    *) printf 'unknown coverage CI mode: %s\n' "$mode" >&2; exit 2 ;;
esac
