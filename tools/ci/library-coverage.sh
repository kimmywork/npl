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

check_case_hygiene() {
    local mode=$1 source=tests/coverage/case-hygiene.scm
    (
        unset NPL_PROFILE_IGNORE
        export NPL_PROFILE_SOURCE_DIR=$source NPL_PROFILE_OUT=$work/$mode-case.nplprofraw
        if [[ $mode == npli ]]; then
            env -u NPL_ENABLE_PROFILING "$bin/npli" --profile "$source"
        else
            "$bin/nplc" --profile "$source" -o "$work/case"
            "$work/case"
        fi
    ) | diff -u <(printf 'case OK\n') -
    python3 - "$work/$mode-case.nplprofraw" "$source" <<'PY'
import json
import sys
with open(sys.argv[1], encoding="utf-8") as file:
    sites = json.load(file)["modules"][sys.argv[2]]["branches"]
assert [site["arms"] for site in sites.values() if site["kind"] == "case"] == [
    [0, 1], [1, 0], [0, 1], [1, 0],
]
PY
}

check_reader_and_profile_failure() {
    printf '(\n' > "$work/invalid.scm"
    printf '(import (srfi 193)) (write (string? (script-file))) (newline)\n' > "$work/identity.scm"
    printf '#!coverage-magic\n(display "directive OK")\n(newline)\n' > "$work/directive.scm"
    {
        printf '(import (scheme base) (scheme write) (scheme load) (scheme eval) (scheme repl) (srfi 193) (npl reader))\n'
        printf '(register-reader-directive! (quote coverage-magic) (lambda (state port args) #t))\n'
        printf '(load "%s/identity.scm")\n' "$work"
        printf '(write (not (script-file))) (newline)\n'
        printf '(write (guard (e (else (read-error? e))) (load "%s/invalid.scm") #f)) (newline)\n' "$work"
        printf '(write (guard (e (else #t)) (eval (lambda () #f) (interaction-environment)) #f)) (newline)\n'
        printf '(load "%s/directive.scm")\n' "$work"
        printf '(define (test-profile-binding n) (npl_profile_hit n))\n'
        printf '(set! npl_profile_hit (lambda (n) (list (quote replaced) n)))\n'
        printf '(write (test-profile-binding 7)) (newline)\n'
    } | NPL_PROFILE_INTERPRETED=1 NPL_PROFILE_OUT="$work/reader.nplprofraw" \
        "$bin/npli" --no-prompt > "$work/reader.stdout"
    printf 'coverage-magic\n#t\n#t\n#t\n#t\ndirective OK\n(replaced 7)\n' |
        diff -u - "$work/reader.stdout"
    if NPL_PROFILE_REQUIRED=1 NPL_PROFILE_OUT="$work/missing/profile" \
        "$bin/npli" --profile tests/coverage/flow.scm > "$work/required.stdout" 2> "$work/required.stderr"; then
        echo 'A required profile failed to write without failing the command' >&2
        exit 1
    fi
    grep -q 'npl profiling: could not open' "$work/required.stderr"
}

check_shebang_identity() {
    local site="$work/shebang.scm"
    for revision in one two; do
        printf '#!/bin/%s\n(import (scheme base) (scheme write))\n(write (+ 1 2))\n' "$revision" > "$site"
        NPL_PROFILE_ROOT="$work" NPL_PROFILE_SOURCE_DIR=. NPL_PROFILE_OUT="$work/shebang-$revision.nplprofraw" \
            "$bin/npli" --profile "$site" | diff -u <(printf '3') -
    done
    if "$bin/npl" coverage merge "$work"/shebang-{one,two}.nplprofraw \
        -o "$work/shebang-merged.nplprofraw" > "$work/shebang-error.txt" 2>&1; then
        echo 'Merge unexpectedly accepted different shebangs at the same path' >&2
        exit 1
    fi
    grep -q 'source hash mismatch' "$work/shebang-error.txt"
}

check_package_coverage() {
    local caller=$work/package-caller project=$work/package
    mkdir -p "$caller" "$project/lib/demo" "$project/tests"
    printf '%s\n' 'lib/**' > "$caller/.nplcovignore"
    printf '%s\n' 'lib/demo/ignored.sld' > "$project/.nplcovignore"
    printf '%s\n' '(package (schema-version 3) (name demo) (version "0.1.0")
      (libraries ((demo live) "lib/demo/live.sld")) (tests "tests/check.scm"))' > "$project/package.meta"
    printf '%s\n' '(define-library (demo live) (import (scheme base)) (export twice)
      (begin (define (twice x) (+ x x))))' > "$project/lib/demo/live.sld"
    printf '%s\n' '(define-library (demo ignored) (import (scheme base)) (export unused)
      (begin (define (unused x) (if x 1 0))))' > "$project/lib/demo/ignored.sld"
    printf '%s\n' '(import (scheme base) (demo live)) (unless (= (twice 4) 8) (error "bad result"))' \
        > "$project/tests/check.scm"
    (
        cd "$caller"
        "$bin/npl" --manifest "$project/package.meta" test --coverage \
            --source-dir "$project/lib" --coverage-out "$work/package.nplprofraw"
    ) > "$work/package.stdout"
    grep -q '^lib/demo/live.sld ' "$work/package.stdout"
    if grep -q 'lib/demo/ignored.sld' "$work/package.stdout"; then
        echo 'Automatic coverage report did not honor the selected project ignore file' >&2
        exit 1
    fi
}

case "$mode" in
    npli|nplc)
        # Reruns must not mix a previous run's PID-named files into this one.
        rm -f "$raw/$mode-"*.nplprofraw
        collect flow tests/coverage/flow.scm tests/coverage
        collect excluded tests/coverage/excluded-test.scm tests/coverage
        check_mark_frame
        if [[ $mode == npli ]]; then
            check_case_hygiene npli
            check_reader_and_profile_failure
            check_shebang_identity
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
        # This phase uses the compiler rebuilt from the PR's sources, not
        # the pinned seed compiler used to produce the baseline fixtures.
        check_case_hygiene nplc
        check_package_coverage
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
