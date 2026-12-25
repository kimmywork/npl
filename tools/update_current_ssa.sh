#!/bin/bash
# Recompute the pinned seed and rotate the manifest against the published base.
# The file is changed only after a successful gen1/gen2/gen3 fixed-point check.
# Pass --relay-codegen for a compiler change that alters its own emitted code;
# the canonical gen2.ssa (gen2 == gen3) is then installed.

set -eu

ROOT=$(cd "$(dirname "$0")/.." && pwd)
cd "$ROOT"
base_ref=$(git rev-parse --verify "${NPL_BOOTSTRAP_BASE:-origin/master}^{commit}")
base=$(bash tools/bootstrap-base.sh "$base_ref")
lock=bootstrap/seed.lock
original=$(cat "$lock")
if grep -Fxq "current=$base" "$lock"; then generation=current
elif grep -Fxq "previous=$base" "$lock"; then generation=previous
else echo "Seed lineage differs from $base_ref; rebase and regenerate." >&2; exit 1
fi
WORK=$(mktemp -d)
ACTIVE_PID=""
cleanup() {
    status=$?
    trap - EXIT INT TERM HUP
    if [ -n "$ACTIVE_PID" ]; then
        kill -TERM "$ACTIVE_PID" 2>/dev/null || true
        wait "$ACTIVE_PID" 2>/dev/null || true
    fi
    [ -z "${seed_tmp:-}" ] || rm -f "$seed_tmp"
    [ -z "${lock_tmp:-}" ] || rm -f "$lock_tmp"
    if [ "$status" -eq 0 ]; then
        rm -rf "$WORK"
    else
        printf 'incomplete SSA update; artifacts: %s\n' "$WORK" >&2
    fi
    exit "$status"
}
# SHA-256 of a file: sha256sum (GNU/Linux) or shasum (macOS).
sha256_file() {
    if command -v sha256sum >/dev/null 2>&1; then
        sha256sum "$1" | awk '{print $1}'
    else
        shasum -a 256 "$1" | awk '{print $1}'
    fi
}

trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
trap 'exit 129' HUP

start="$ROOT/build/bootstrap/$generation.nplb"
cmake -DGENERATION="$generation" -DOUTPUT="$start" -P cmake/BootstrapSeed.cmake
"$ROOT/tools/check_current_fixed_point.sh" --seed "$start" --work-dir "$WORK" "$@" &
ACTIVE_PID=$!
status=0
wait "$ACTIVE_PID" || status=$?
ACTIVE_PID=""
[ "$status" -eq 0 ] || exit "$status"

digest=$(sha256_file "$WORK/canonical.nplb")
# Stage both files on their destination filesystems before publishing the pins.
seed_tmp=$(mktemp build/bootstrap/current.XXXXXX)
lock_tmp=$(mktemp bootstrap/seed.lock.XXXXXX)
cp "$WORK/canonical.nplb" "$seed_tmp"
if [ "$digest" = "$base" ]; then
    if git cat-file -e "$base_ref:bootstrap/seed.lock" 2>/dev/null; then
        git show "$base_ref:bootstrap/seed.lock" > "$lock_tmp"
    else
        printf 'previous=%s\ncurrent=%s\n' "$base" "$base" > "$lock_tmp"
    fi
else
    printf 'previous=%s\ncurrent=%s\n' "$base" "$digest" > "$lock_tmp"
fi
[ "$(cat "$lock")" = "$original" ] || { echo 'Seed pins changed during relay' >&2; exit 1; }
chmod 0644 "$lock_tmp"
mv "$seed_tmp" build/bootstrap/current.nplb
mv "$lock_tmp" "$lock"
printf 'Verified current seed: %s\n' "$digest"
