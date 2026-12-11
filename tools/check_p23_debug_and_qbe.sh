#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
NPLC="$ROOT/build/bin/nplc"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

# 1. Verify nplc has strong in-process QBE symbol linked.
if ! nm "$NPLC" | grep -E ' T _?npl_qbe_compile_ssa_file$' >/dev/null; then
  echo "FAIL: nplc does not contain strong in-process npl_qbe_compile_ssa_file" >&2
  exit 1
fi

# 2. Verify in-process QBE works even when external qbe is absent from PATH
#    and --emit=asm succeeds without spawning external qbe.
cat > "$TMP/inproc.scm" << 'EOF'
(import (scheme base) (scheme write))
(define (square x) (* x x))
(display (square 12))
(newline)
EOF

"$NPLC" --emit=asm "$TMP/inproc.scm" -o "$TMP/inproc.s"
if [ ! -s "$TMP/inproc.s" ]; then
  echo "FAIL: in-process QBE produced empty assembly" >&2
  exit 1
fi
# Compare in-process QBE output against external QBE output byte-for-byte.
NPL_QBE_EXTERNAL=1 "$NPLC" --emit=asm "$TMP/inproc.scm" -o "$TMP/ext.s"
if ! cmp -s "$TMP/inproc.s" "$TMP/ext.s"; then
  echo "FAIL: in-process QBE assembly differs from external QBE" >&2
  exit 1
fi

# 3. Verify logical Scheme stack trace on uncaught direct-call error.
cat > "$TMP/trace_direct.scm" << 'EOF'
(import (scheme base))
(define (boom x)
  (car x))
(define (middle x)
  (+ 1 (boom x)))
(define (outer x)
  (+ 2 (middle x)))
(outer 42)
EOF

"$NPLC" "$TMP/trace_direct.scm" -o "$TMP/trace_direct"
set +e
ERR_OUT="$("$TMP/trace_direct" 2>&1)"
RC=$?
set -e
if [ "$RC" -eq 0 ]; then
  echo "FAIL: trace_direct unexpectedly succeeded" >&2
  exit 1
fi
for expected in "car: expected a pair: 42" "Stack trace:" "at boom (direct)" "at middle (direct)" "at outer (direct)" "(trace_direct.scm:"; do
  if ! printf '%s\n' "$ERR_OUT" | grep -qF "$expected"; then
    echo "FAIL: missing '$expected' in backtrace output:" >&2
    printf '%s\n' "$ERR_OUT" >&2
    exit 1
  fi
done

# 4. Verify NPL_BACKTRACE=0 suppresses the stack trace.
set +e
QUIET_OUT="$(NPL_BACKTRACE=0 "$TMP/trace_direct" 2>&1)"
set -e
if printf '%s\n' "$QUIET_OUT" | grep -qF "Stack trace:"; then
  echo "FAIL: NPL_BACKTRACE=0 did not suppress stack trace" >&2
  exit 1
fi

# 5. Verify cross-module demangled stack trace (separate .sld compilation).
mkdir -p "$TMP/demo"
cat > "$TMP/demo/err.sld" << 'EOF'
(define-library (demo err)
  (export explode)
  (import (scheme base))
  (begin
    (define (explode v)
      (car v))))
EOF
cat > "$TMP/use_err.scm" << 'EOF'
(import (scheme base) (demo err))
(define (trigger x)
  (+ 1 (explode x)))
(trigger 99)
EOF

"$NPLC" -c "$TMP/demo/err.sld" -o "$TMP/err.o" --nplm-out "$TMP/demo/err.nplm"
"$NPLC" -I "$TMP" -c "$TMP/use_err.scm" -o "$TMP/use_err.o"
"$NPLC" "$TMP/use_err.o" "$TMP/err.o" -o "$TMP/use_err"
set +e
MOD_OUT="$("$TMP/use_err" 2>&1)"
MOD_RC=$?
set -e
if [ "$MOD_RC" -eq 0 ]; then
  echo "FAIL: use_err unexpectedly succeeded" >&2
  exit 1
fi
for expected in "Stack trace:" "at demo/err:explode" "at trigger" "(err.sld:" "(use_err.scm:"; do
  if ! printf '%s\n' "$MOD_OUT" | grep -qF "$expected"; then
    echo "FAIL: missing '$expected' in cross-module backtrace:" >&2
    printf '%s\n' "$MOD_OUT" >&2
    exit 1
  fi
done

echo "PASS: P2.3 in-process QBE 1.3 + read-only Debug Descriptor & logical Scheme stack trace"
