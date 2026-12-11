#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
NPLC="${NPLC:-$ROOT/build/bin/nplc}"

if [ ! -x "$NPLC" ]; then
  echo "error: build/bin/nplc must exist" >&2
  exit 1
fi

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

cat > "$WORK/fiber_test.scm" << 'EOF'
(import (scheme base) (scheme write) (npl fiber))

;; 1. Single-shot escape
(define t1
  (fiber-run
    (lambda ()
      (+ 2 (fiber-call/cc (lambda (k) (+ 100 (k 40))))))))

;; 2. Multi-shot inside fiber
(define saved-k #f)
(define acc '())
(define (multi-inside)
  (fiber-run
    (lambda ()
      (let ((v (fiber-call/cc (lambda (k) (set! saved-k k) 10))))
        (set! acc (cons v acc))
        (if (< v 30)
            (saved-k (+ v 10))
            acc)))))
(define t2 (multi-inside))

;; 3. Multi-shot re-entry from outside fiber (exercises different fiber stack + rbp relocation)
(define outer-k #f)
(define t3-first
  (fiber-run
    (lambda ()
      (+ 1000 (fiber-call/cc (lambda (k) (set! outer-k k) 1))))))
(define t3-a (outer-k 23))
(define t3-b (outer-k 45))

;; 4. Deep recursion + heap allocation across fiber-call/cc (GC stress)
(define (sum-tree-cc n)
  (if (= n 0)
      0
      (let ((pair (cons n '())))
        (+ (car pair)
           (fiber-call/cc
             (lambda (k)
               (k (sum-tree-cc (- n 1)))))))))

(define t4
  (fiber-run
    (lambda ()
      (sum-tree-cc 200))))

(display t1) (newline)
(display t2) (newline)
(display t3-first) (newline)
(display t3-a) (newline)
(display t3-b) (newline)
(display t4) (newline)
EOF

NPL_DIRECT_REPORT=1 "$NPLC" "$WORK/fiber_test.scm" -o "$WORK/fiber_test" > "$WORK/direct_report.txt" 2>&1 || {
  cat "$WORK/direct_report.txt"
  exit 1
}

# Verify sum-tree-cc is compiled as direct-safe (zero trampoline)
if ! grep -Fxq 'direct-calls: safe sum-tree-cc' "$WORK/direct_report.txt"; then
  echo "error: sum-tree-cc lost its direct entry" >&2
  exit 1
fi

OUT="$(NPL_GC_VERIFY=1 "$WORK/fiber_test")"
EXPECTED=$'42\n(30 20 10)\n1001\n1023\n1045\n20100'
if [ "$OUT" != "$EXPECTED" ]; then
  echo "error: unexpected output:"
  echo "$OUT"
  echo "expected:"
  echo "$EXPECTED"
  exit 1
fi

"${CC:-cc}" -std=c99 -O2 -fno-omit-frame-pointer -I"$ROOT/runtime" \
  "$ROOT/tests/runtime/fiber_restore_test.c" "$ROOT/runtime/standalone-slots.c" \
  "$(dirname "$NPLC")/../runtime/libnpl_runtime.a" -lpthread -ldl -lm -o "$WORK/fiber_restore"
NPL_GC_VERIFY=1 "$WORK/fiber_restore"

echo "check_p3_fiber_callcc: PASS (zero-trampoline fiber-call/cc, multi-shot, rbp relocation, NPL_GC_VERIFY=1)"
