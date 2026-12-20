#!/bin/bash
# Linux CI smoke test for Issue #77 (parallel compilation conflicts) and
# ORGASM bytecode cache default-on + cleanup behavior.
set -euo pipefail

BUILD_DIR="$(cd "${1:-build}" && pwd)"
NPL_BIN="$BUILD_DIR/bin/npl"
NPLI_BIN="$BUILD_DIR/bin/npli"

if [ ! -x "$NPL_BIN" ] || [ ! -x "$NPLI_BIN" ]; then
  echo "parallel-build-smoke: missing $NPL_BIN or $NPLI_BIN" >&2
  exit 1
fi

TMP_ROOT="$(mktemp -d)"
trap 'rm -rf "$TMP_ROOT"' EXIT
export NPL_HOME="$TMP_ROOT/npl-home"
mkdir -p "$NPL_HOME"

PROJ="$TMP_ROOT/smoke-proj"
mkdir -p "$PROJ/lib/smoke" "$PROJ/src" "$PROJ/test"

cat > "$PROJ/package.meta" << 'SCM'
(package
  (schema-version 3)
  (name smoke-proj)
  (version "0.1.0")
  (libraries
    ((smoke alpha) "lib/smoke/alpha.sld")
    ((smoke beta)  "lib/smoke/beta.sld")
    ((smoke gamma) "lib/smoke/gamma.sld")
    ((smoke delta) "lib/smoke/delta.sld"))
)
SCM

cat > "$PROJ/lib/smoke/alpha.sld" << 'SCM'
(define-library (smoke alpha)
  (export alpha-val)
  (import (scheme base))
  (begin (define (alpha-val x) (+ x 1))))
SCM

cat > "$PROJ/lib/smoke/beta.sld" << 'SCM'
(define-library (smoke beta)
  (export beta-val)
  (import (scheme base) (smoke alpha))
  (begin (define (beta-val x) (* (alpha-val x) 2))))
SCM

cat > "$PROJ/lib/smoke/gamma.sld" << 'SCM'
(define-library (smoke gamma)
  (export gamma-val)
  (import (scheme base) (smoke alpha))
  (begin (define (gamma-val x) (+ (alpha-val x) 10))))
SCM

cat > "$PROJ/lib/smoke/delta.sld" << 'SCM'
(define-library (smoke delta)
  (export delta-val)
  (import (scheme base) (smoke beta) (smoke gamma))
  (begin (define (delta-val x) (+ (beta-val x) (gamma-val x)))))
SCM

cat > "$PROJ/src/main.scm" << 'SCM'
(import (scheme base) (scheme write) (smoke delta))
(display (delta-val 5))
(newline)
SCM

cat > "$PROJ/test/smoke_test.scm" << 'SCM'
(import (scheme base) (npl test) (smoke delta))
(test-begin "parallel-smoke")
(test-equal 28 (delta-val 5))
(test-end "parallel-smoke")
(finish-tests "parallel-smoke")
SCM

echo "=== 1. Cold parallel build (-j4) ==="
(cd "$PROJ" && "$NPL_BIN" -j 4 build src/main.scm -o "$PROJ/smoke-app")
OUT="$("$PROJ/smoke-app")"
if [ "$OUT" != "28" ]; then
  echo "expected 28, got $OUT" >&2
  exit 1
fi

echo "=== 2. Warm parallel rebuild (-j4) ==="
(cd "$PROJ" && "$NPL_BIN" -j 4 build src/main.scm -o "$PROJ/smoke-app")

echo "=== 3. Parallel test run (-j4) ==="
(cd "$PROJ" && "$NPL_BIN" -j 4 test)

echo "=== 4. ORGASM cache default-on + npl cache clean ==="
"$NPLI_BIN" -e '(import (scheme eval)) (display (eval (quote (+ 20 22)) (environment (quote (scheme base))))) (newline)' >/dev/null
if [ ! -d "$NPL_HOME/cache/orgasm" ] || [ -z "$(ls -A "$NPL_HOME/cache/orgasm")" ]; then
  echo "expected default-on orgasm cache files in $NPL_HOME/cache/orgasm" >&2
  exit 1
fi
"$NPL_BIN" cache clean --orgasm
if [ -d "$NPL_HOME/cache/orgasm" ]; then
  echo "expected $NPL_HOME/cache/orgasm to be removed after clean" >&2
  exit 1
fi
"$NPL_BIN" cache clean

echo "PASS: parallel-build-smoke"
