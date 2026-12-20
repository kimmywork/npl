#!/usr/bin/env bash
# Only scan libraries not registered by any executing stage. Compilation
# failures remain visible in the report instead of becoming fake 0% metrics.
set -euo pipefail
if [[ $1 == scan ]]; then
    source=$2
    log=$(mktemp "$NPL_COVERAGE_DIRECTORY/log/probe.XXXXXXXXXX")
    map="$NPL_COVERAGE_DIRECTORY/${log##*/}.nplprofraw"
    status=0
    NPL_PROFILE_OUT="$map" NPL_PROFILE_REQUIRED=1 \
        build/bin/nplc --emit=profile-map "$source" > "$log" 2>&1 || status=$?
    if [[ $status == 0 && -s $map ]]; then
        rm "$log"
        exit 0
    fi
    rm -f "$map"
    { printf 'Source: %s\n' "$source"; cat "$log"; } > "$log.failure"
    rm "$log"
    # Some libraries cannot expand standalone. That is an inventory gap;
    # failure to deliver a map from a successful scan is a CI error.
    if [[ $status == 0 ]] || grep -q '^npl profiling: could not ' "$log.failure"; then
        printf 'coverage: failed to deliver the map for %s\n' "$source" >&2
        exit 1
    fi
    exit 0
fi

shards=$1
report=$2
mkdir -p "$report" "$report/inventory-raw/log"
export NPL_COVERAGE_DIRECTORY
NPL_COVERAGE_DIRECTORY=$(realpath "$report/inventory-raw")
export NPL_PROFILE_ROOT=$PWD
export NPL_PROFILE_SOURCE_DIR=.
export NPL_PROFILE_IGNORE
NPL_PROFILE_IGNORE=$(<tools/ci/coverage-sources.ignore)
export NPL_ENABLE_PROFILING=1

build/bin/npl coverage merge "$shards"/*.nplprofraw -o "$report/executed.nplprofraw"
python3 tools/ci/repository-coverage.py candidates "$report/executed.nplprofraw" \
    | xargs -0 -r -P 4 -n 1 bash tools/ci/coverage-inventory.sh scan
python3 tools/ci/repository-coverage.py fold "$NPL_COVERAGE_DIRECTORY" \
    "$shards/coverage-inventory.nplprofraw" --allow-empty
build/bin/npl coverage merge "$report/executed.nplprofraw" "$shards/coverage-inventory.nplprofraw" \
    -o "$report/merged.nplprofraw"
thresholds=()
if [[ -n ${NPL_CI_MIN_LINE:-} ]]; then thresholds+=(--min-line "$NPL_CI_MIN_LINE"); fi
if [[ -n ${NPL_CI_MIN_BRANCH:-} ]]; then thresholds+=(--min-branch "$NPL_CI_MIN_BRANCH"); fi
if [[ -n ${NPL_CI_MIN_CONDITION:-} ]]; then thresholds+=(--min-condition "$NPL_CI_MIN_CONDITION"); fi
status=0
build/bin/npl coverage report "$report/merged.nplprofraw" \
    --format text --out "$report/summary.txt" \
    --format json --out "$report/summary.json" \
    --format lcov --out "$report/lcov.info" "${thresholds[@]}" || status=$?
if [[ $status != 0 && $status != 3 ]]; then exit "$status"; fi
{
    printf '## Repository execution coverage\n\n'
    awk '/^(TOTAL |PASS |FAIL )/ { print; print "" }' "$report/summary.txt"
    python3 tools/ci/repository-coverage.py inventory "$shards" "$report/merged.nplprofraw" \
        "$report/inventory.json"
} | tee -a "${GITHUB_STEP_SUMMARY:-/dev/null}"
exit "$status"
