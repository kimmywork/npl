#!/bin/bash
# Exercise relay orchestration with tiny deterministic host-tool substitutes.
set -eu
fail() {
    printf 'relay scripts: FAIL: %s\n' "$1" >&2
    exit 1
}
ROOT=$(cd "$(dirname "$0")/.." && pwd)
WORK=$(mktemp -d)
ACTIVE_PID=""
cleanup() {
    if [ -n "$ACTIVE_PID" ]; then
        kill -TERM "$ACTIVE_PID" 2>/dev/null || true
        wait "$ACTIVE_PID" 2>/dev/null || true
    fi
    if [ -n "${RELAY_TEST_CHILD:-}" ] && [ -s "$RELAY_TEST_CHILD" ]; then
        sleeper=$(< "$RELAY_TEST_CHILD")
        kill -TERM "$sleeper" 2>/dev/null || true
    fi
    rm -rf "$WORK"
}
trap cleanup EXIT
mkdir -p "$WORK/tools" "$WORK/bin" "$WORK/build/qbe" "$WORK/build/bootstrap" "$WORK/bootstrap" "$WORK/cmake"
cp "$ROOT/tools/"{bootstrap-base,prepare_bootstrap,check_current_fixed_point,update_current_ssa}.sh "$WORK/tools/"
cp "$ROOT/tools/build_nplc_from_seed.py" "$WORK/tools/"
cp "$ROOT/cmake/BootstrapSeed.cmake" "$WORK/cmake/"
cd "$WORK"
printf 'seed\n' > build/bootstrap/current.nplb
cp build/bootstrap/current.nplb build/bootstrap/previous.nplb
base=$(cmake -E sha256sum build/bootstrap/current.nplb | cut -d' ' -f1)
printf 'previous=%s\ncurrent=%s\n' "$base" "$base" > bootstrap/seed.lock
git init -q
git add bootstrap/seed.lock
git -c user.email=test@example.invalid -c user.name=test commit -qm base
export NPL_BOOTSTRAP_BASE=HEAD
REAL_CMAKE=$(command -v cmake)
export REAL_CMAKE
cat > "$WORK/bin/cmake" <<'STUB'
#!/bin/bash
if [[ $1 == -S ]]; then exit 0; fi
exec "$REAL_CMAKE" "$@"
STUB
cat > "$WORK/bin/ninja" <<'STUB'
#!/bin/bash
exit 0
STUB
cat > "$WORK/build/qbe/qbe" <<'STUB'
#!/bin/bash
cp "$3" "$2"
STUB
cat > "$WORK/bin/cc" <<'STUB'
#!/bin/bash
cp "$STUB_COMPILER" "$2"
STUB
cat > "$WORK/compiler" <<'STUB'
#!/bin/bash
case "$RELAY_TEST_MODE" in
    fail) exit 7 ;;
    empty) exit 0 ;;
    drift) printf '%s\n' "$0"; exit 0 ;;
    stall)
        sleep 300 &
        sleeper=$!
        # Install the handler before publishing the child pid: the harness
        # cancels as soon as the file appears.
        trap 'kill -TERM "$sleeper" 2>/dev/null || true; wait "$sleeper" 2>/dev/null || true; exit 143' TERM
        echo "$sleeper" > "$RELAY_TEST_CHILD"
        wait
        ;;
    *) printf 'canonical\n'; exit 0 ;;
esac
STUB
chmod +x "$WORK/bin/"* "$WORK/build/qbe/qbe" "$WORK/compiler"
export PATH="$WORK/bin:$PATH"
export STUB_COMPILER="$WORK/compiler"
export RELAY_TEST_CHILD="$WORK/sleeper.pid"
export RELAY_TEST_MODE=pass
bash "$WORK/tools/update_current_ssa.sh" > "$WORK/pass.log" 2>&1 || fail 'passing relay failed'
grep -Fx canonical "$WORK/build/bootstrap/current.nplb" >/dev/null || fail 'passing relay did not install the seed'
grep -F 'current compiler fixed point: PASS' "$WORK/pass.log" >/dev/null ||
    fail 'passing relay did not report the fixed point'

[ -n "$(find bootstrap/seed.lock -perm 0644 -print)" ] || fail 'lock is not readable by other build users'
pins=$(cat bootstrap/seed.lock)
expected=$(cmake -E sha256sum build/bootstrap/current.nplb | cut -d' ' -f1)
grep -Fxq "previous=$base" bootstrap/seed.lock || fail 'lost base pin'
grep -Fxq "current=$expected" bootstrap/seed.lock || fail 'wrong canonical pin'
# A fresh PR checkout can build an unpublished current from the published base.
rm build/bootstrap/current.nplb
bash tools/prepare_bootstrap.sh HEAD > "$WORK/prepare.log" 2>&1 || fail 'unpublished seed recovery failed'
grep -Fxq canonical build/bootstrap/current.nplb || fail 'incorrect recovered seed'
bash tools/update_current_ssa.sh > "$WORK/repeat.log" 2>&1 || fail 'repeat rotation failed'
[[ $(cat bootstrap/seed.lock) == "$pins" ]] || fail 'repeat rotation changed pins'
if cmake -DOUTPUT="$WORK/build/bootstrap/current.nplb" -DINPUT="$WORK/build/bootstrap/previous.nplb" \
    -P cmake/BootstrapSeed.cmake > "$WORK/hash-error.log" 2>&1; then fail 'accepted wrong digest'; fi
grep -Fxq canonical build/bootstrap/current.nplb || fail 'hash failure overwrote seed'
printf 'previous=%s\ncurrent=%s\n' "$expected" "$expected" > bootstrap/seed.lock
if bash tools/prepare_bootstrap.sh HEAD > "$WORK/stale.log" 2>&1; then fail 'accepted stale predecessor'; fi
printf '%s\n' "$pins" > bootstrap/seed.lock

# A later push may see unchanged pins before the previous push publishes them.
# The first curl attempt gets a real curl-style HTTP failure, then the asset
# appears. No external network or system curl configuration is consulted.
git add bootstrap/seed.lock
git -c user.email=test@example.invalid -c user.name=test commit -qm rotated
cp build/bootstrap/current.nplb "$WORK/asset"
cat > "$WORK/bin/curl" <<'STUB'
#!/bin/bash
set -eu
while [[ $1 != --output ]]; do shift; done
out=$2
url=$3
if [[ $MOCK_HTTP == late && ! -f $MOCK_COUNT ]]; then
    if [[ $url != *.gz ]]; then
        touch "$MOCK_COUNT"
    fi
    printf 404
    exit 22
fi
case $MOCK_HTTP in
    late)
        if [[ $url == *.gz ]]; then
            gzip -c "$MOCK_ASSET" > "$out"
        else
            cp "$MOCK_ASSET" "$out"
        fi
        printf 200
        ;;
    wrong)
        if [[ $url == *.gz ]]; then
            echo corrupt | gzip -c > "$out"
        else
            echo corrupt > "$out"
        fi
        printf 200
        ;;
    *) printf '%s' "$MOCK_HTTP"; exit 22 ;;
esac
STUB
chmod +x "$WORK/bin/curl"
export MOCK_COUNT="$WORK/attempt" MOCK_ASSET="$WORK/asset"
printf 'stale cache\n' > build/bootstrap/current.nplb
for code in 403 wrong; do
    if MOCK_HTTP=$code NPL_SEED_PUBLICATION_WAIT=1 bash tools/prepare_bootstrap.sh HEAD > "$WORK/http.log" 2>&1; then
        fail "accepted release response $code"
    fi
    if grep -q 'Waiting for publication' "$WORK/http.log"; then fail "retried $code"; fi
    grep -Fxq 'stale cache' build/bootstrap/current.nplb || fail 'overwrote cache with invalid asset'
done
MOCK_HTTP=late NPL_SEED_PUBLICATION_WAIT=2 bash tools/prepare_bootstrap.sh HEAD > "$WORK/http.log" 2>&1 || { cat "$WORK/http.log" >&2; fail 'did not wait for pending release'; }
grep -q 'Waiting for publication' "$WORK/http.log" || fail 'missing release retry'
cmp "$MOCK_ASSET" build/bootstrap/current.nplb || fail 'installed wrong release'
export NPL_BOOTSTRAP_BASE=HEAD^

for mode in fail empty drift; do
    export RELAY_TEST_MODE=$mode
    status=0
    bash "$WORK/tools/update_current_ssa.sh" > "$WORK/fail.log" 2>&1 || status=$?
    [ "$status" -ne 0 ] || fail "$mode emission unexpectedly succeeded"
    grep -Fx canonical "$WORK/build/bootstrap/current.nplb" >/dev/null ||
        fail "$mode emission overwrote the seed"
    artifacts=$(awk '/incomplete SSA update; artifacts:/ {print $NF}' "$WORK/fail.log")
    [ -n "$artifacts" ] || fail "$mode emission reported no artifacts"
    [ -s "$artifacts/current-compiler" ] || fail "$mode emission lost its compiler"
    rm -rf "$artifacts"
done

check_cancellation() {
    rm -f "$RELAY_TEST_CHILD"
    export RELAY_TEST_MODE=stall
    "$@" > "$WORK/cancel.log" 2>&1 &
    ACTIVE_PID=$!
    for ((i=0; i<100; i++)); do
        [ ! -s "$RELAY_TEST_CHILD" ] || break
        sleep 0.05
    done
    [ -s "$RELAY_TEST_CHILD" ] || fail 'stalled emission published no child pid'
    child=$(< "$RELAY_TEST_CHILD")
    kill -TERM "$ACTIVE_PID" || fail 'relay exited before cancellation'
    status=0
    wait "$ACTIVE_PID" || status=$?
    ACTIVE_PID=""
    [ "$status" -eq 143 ] || fail "cancellation exited with $status, expected 143"
    for ((i=0; i<100; i++)); do
        if ! kill -0 "$child" 2>/dev/null; then break; fi
        sleep 0.05
    done
    if kill -0 "$child" 2>/dev/null; then
        kill -TERM "$child"
        fail 'relay cancellation left a child alive'
    fi
    grep -Fx canonical "$WORK/build/bootstrap/current.nplb" >/dev/null ||
        fail 'cancellation overwrote the seed'
    artifacts=$(awk '/^incomplete .*; artifacts:/ {print $NF}' "$WORK/cancel.log")
    [ -n "$artifacts" ] || fail 'cancellation reported no artifacts'
    [ -s "$artifacts/current-compiler" ] || fail 'cancellation lost its compiler'
    rm -rf "$artifacts"
}
check_cancellation bash tools/update_current_ssa.sh
check_cancellation bash tools/prepare_bootstrap.sh HEAD^
echo 'relay scripts: PASS (success, pin rotation, unpublished recovery, stale base, digest rejection, cancellation)'
