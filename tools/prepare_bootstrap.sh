#!/usr/bin/env bash
# Prepare a PR or master build from its published base, including unpublished pins.
set -euo pipefail
cd "$(dirname "$0")/.."
base_ref=${1:?supply a base commit}
base=$(bash tools/bootstrap-base.sh "$base_ref")
current=$(sed -n 's/^current=//p' bootstrap/seed.lock)
previous=$(sed -n 's/^previous=//p' bootstrap/seed.lock)
if [[ $base == "$current" ]]; then
    if git cat-file -e "$base_ref:bootstrap/seed.lock" 2>/dev/null; then
        git show "$base_ref:bootstrap/seed.lock" | cmp - bootstrap/seed.lock
    else
        [[ $previous == "$base" ]]
    fi
    cmake -DOUTPUT="$PWD/build/bootstrap/current.ssa" -P cmake/BootstrapSeed.cmake
else
    if [[ $previous != "$base" ]]; then
        echo "Expected previous=$base from $base_ref; rebase and regenerate bootstrap/seed.lock." >&2
        exit 1
    fi
    dir=$(mktemp -d)
    relay_pid=''
    cleanup() {
        status=$?
        trap - EXIT INT TERM HUP
        if [[ -n $relay_pid ]]; then
            kill -TERM "$relay_pid" 2>/dev/null || true
            wait "$relay_pid" 2>/dev/null || true
        fi
        if [[ $status == 0 ]]; then rm -rf "$dir"
        else printf 'incomplete bootstrap preparation; artifacts: %s\n' "$dir" >&2
        fi
        exit "$status"
    }
    trap cleanup EXIT
    trap 'exit 130' INT
    trap 'exit 143' TERM
    trap 'exit 129' HUP
    cmake -DGENERATION=previous -DOUTPUT="$PWD/build/bootstrap/previous.ssa" -P cmake/BootstrapSeed.cmake
    tools/check_current_fixed_point.sh --seed "$PWD/build/bootstrap/previous.ssa" --relay-codegen --work-dir "$dir" &
    relay_pid=$!
    wait "$relay_pid"
    relay_pid=''
    cmake -DINPUT="$dir/canonical.ssa" -DOUTPUT="$PWD/build/bootstrap/current.ssa" -P cmake/BootstrapSeed.cmake
fi
