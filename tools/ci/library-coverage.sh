#!/usr/bin/env bash
# Verify profiler contracts independently of the repository-wide coverage gate.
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

check_mark_frame() {
    local ignore
    ignore=$(printf '%s\n' '**' '!lib/npl/control/marks.sld' '!tests/coverage/marks.scm')
    (
        export NPL_PROFILE_SOURCE_DIR=. NPL_PROFILE_IGNORE=$ignore
        export NPL_PROFILE_OUT=$work/$mode-marks.nplprofraw
        rm -f "$NPL_PROFILE_OUT"
        if [[ $mode == npli ]]; then
            "$bin/npli" --profile tests/coverage/marks.scm
        else
            "$bin/nplc" --profile tests/coverage/marks.scm -o "$work/marks"
            "$work/marks"
        fi
    ) > "$work/$mode-marks.stdout"
    if [[ $mode == npli ]]; then
        "$bin/npli" tests/coverage/marks.scm > "$work/$mode-marks.reference"
    else
        "$bin/nplc" tests/coverage/marks.scm -o "$work/marks-reference"
        "$work/marks-reference" > "$work/$mode-marks.reference"
        printf '47\n#t\n' | diff -u - "$work/$mode-marks.reference"
    fi
    test "$(head -n 1 "$work/$mode-marks.reference")" = 47
    diff -u "$work/$mode-marks.reference" "$work/$mode-marks.stdout"
    python3 - "$work/$mode-marks.nplprofraw" <<'PY'
import json
import sys
with open(sys.argv[1], encoding="utf-8") as file:
    marks = json.load(file)["modules"]["lib/npl/control/marks.sld"]
assert any(marks["lines"].values()), "continuation-mark library did not execute with probes"
PY
}

case "$mode" in
    npli|nplc)
        # Reruns must not mix a previous run's PID-named files into this one.
        rm -f "$raw/$mode-"*.nplprofraw
        collect flow tests/coverage/flow.scm tests/coverage
        collect excluded tests/coverage/excluded-test.scm tests/coverage
        check_mark_frame
        if [[ $mode == npli ]]; then
            rm -f "$work/repl-flow.nplprofraw"
            printf '(import (scheme load))\n(load "tests/coverage/flow.scm")\n' |
                NPL_PROFILE_INTERPRETED=1 NPL_PROFILE_OUT="$work/repl-flow.nplprofraw" \
                "$bin/npli" --no-prompt > "$work/repl-flow.stdout"
            diff -u "$work/npli-flow.stdout" "$work/repl-flow.stdout"
            python3 - "$work/repl-flow.nplprofraw" <<'PY'
import json
import sys
with open(sys.argv[1], encoding="utf-8") as file:
    flow = json.load(file)["modules"]["tests/coverage/flow.scm"]
assert any(flow["lines"].values()), "stdin-driven REPL did not profile its loaded file"
PY
        fi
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
        python3 tools/ci/repository-coverage.py fold "$raw" "$work/folded.nplprofraw"
        python3 -m json.tool --sort-keys "$work/folded.nplprofraw" > "$work/shard.canonical.json"
        python3 - "$report/merged.nplprofraw" "$work/shard.canonical.json" <<'PY'
import json
import sys
with open(sys.argv[1], encoding="utf-8") as canonical, open(sys.argv[2], encoding="utf-8") as folded:
    assert json.load(canonical)["modules"] == json.load(folded)["modules"]
PY
        python3 tools/ci/library-coverage-check.py stale "$raw" "$work/stale.nplprofraw"
        if "$bin/npl" coverage merge "$raw"/npli-flow-*.nplprofraw "$work/stale.nplprofraw" \
            -o "$work/unexpected.nplprofraw" > "$work/expected-stale-failure.txt" 2>&1; then
            echo 'Merge unexpectedly accepted profiles from different source revisions' >&2
            exit 1
        fi
        grep -q 'coverage: source hash mismatch' "$work/expected-stale-failure.txt"
        "$bin/npl" coverage report "$report/merged.nplprofraw" \
            --format text --out "$report/summary.txt" \
            --format json --out "$report/summary.json" \
            --format lcov --out "$report/lcov.info" \
            --min-line 1 --min-branch 1 --min-condition 1
        python3 tools/ci/library-coverage-check.py report "$report" 0
        if "$bin/npl" coverage report "$report/merged.nplprofraw" \
            --module tests/coverage/unloaded.sld --min-line 1 \
            > "$work/expected-gate-failure.txt"; then
            echo 'Unloaded module unexpectedly passed the gate' >&2
            exit 1
        else
            status=$?
            test "$status" -eq 3
        fi
        ;;
    *) printf 'unknown coverage CI mode: %s\n' "$mode" >&2; exit 2 ;;
esac
