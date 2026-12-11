#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
NPLC="$ROOT/build/bin/nplc"
NPLI="$ROOT/build/bin/npli"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

cat > "$TMP/p22_test.scm" << 'EOF'
(import (scheme base) (scheme write) (scheme process-context))

; 1. Dominator tag/type propagation: redundant pair? and constructor pair? fold away.
(define (dom-pair x)
  (if (pair? x)
      (if (pair? x)
          (if (null? x) 999999 (car x))
          888888)
      (if (not (null? x))
          0
          (if (null? x) 1 777777))))

(define (ctor-known a b)
  (let ((p (cons a b)))
    (if (pair? p)
        (if (number? p) 666666 (+ (car p) (cdr p)))
        555555)))

; 2. Named-let lifting -> direct-safe self-loop with zero closure allocation.
(define (sum-to n)
  (let loop ((i 0) (acc 0))
    (if (< i n)
        (loop (+ i 1) (+ acc i))
        acc)))

; 3a. Nested named-let lifting with mutual tail-call (both outer and inner lifted, zero closures).
(define (grid-sum w h)
  (let outer ((y 0) (total 0))
    (if (< y h)
        (let inner ((x 0) (row 0))
          (if (< x w)
              (inner (+ x 1) (+ row (+ x y)))
              (outer (+ y 1) (+ total row))))
        total)))

; 3b. Nested named-let lifting with direct-safe inner + outer self-loops.
(define (grid-sum-direct w h)
  (let outer ((y 0) (total 0))
    (if (< y h)
        (let ((row (let inner ((x 0) (acc 0))
                     (if (< x w) (inner (+ x 1) (+ acc (+ x y))) acc))))
          (outer (+ y 1) (+ total row)))
        total)))

; 4. Non-tail named-let inside arithmetic expression.
(define (non-tail-loop n)
  (+ 100 (let loop ((i 0) (s 0))
           (if (< i n) (loop (+ i 1) (+ s i)) s))))

; 5. Mutated outer variable captured by named-let: must preserve mutation semantics.
(define (mutated-outer n)
  (let ((acc 0))
    (let loop ((i 0))
      (if (< i n)
          (begin
            (set! acc (+ acc i))
            (loop (+ i 1)))
          acc))))

(define (assert-eq label got expected)
  (if (not (equal? got expected))
      (begin
        (display "FAIL ") (display label)
        (display " got=") (write got)
        (display " expected=") (write expected)
        (newline)
        (exit 1))))

(define (_mir_loop_1 n) (+ n 42))
(define global-pair (cons 1 2))
(define (change-global!) (set! global-pair 0))
(define (check-global)
  (if (pair? global-pair) (begin (change-global!) (pair? global-pair)) #f))
(define (parallel-let x)
  (let ((a (begin (set! x 1) x)) (b (begin (set! x 2) x))) (list a b)))
(assert-eq "lifted-name" (_mir_loop_1 (sum-to 0)) 42)
(assert-eq "global-predicate" (check-global) #f)
(assert-eq "parallel-let" (parallel-let 0) '(1 2))
(assert-eq "dom-pair-yes" (dom-pair '(42 . 1)) 42)
(assert-eq "dom-pair-null" (dom-pair '()) 1)
(assert-eq "dom-pair-other" (dom-pair 7) 0)
(assert-eq "ctor-known" (ctor-known 19 23) 42)
(assert-eq "sum-to" (sum-to 1000) 499500)
(assert-eq "grid-sum" (grid-sum 10 10) 900)
(assert-eq "grid-sum-direct" (grid-sum-direct 10 10) 900)
(assert-eq "non-tail-loop" (non-tail-loop 100) 5050)
(assert-eq "mutated-outer" (mutated-outer 100) 4950)

(display "P2.2-OK")
(newline)
EOF

# 1. Verify dead branches eliminated in MIR by dominator type propagation.
"$NPLC" --emit=mir "$TMP/p22_test.scm" -o "$TMP/p22.mir"
for dead in 999999 888888 777777 666666 555555; do
  if grep -q "$dead" "$TMP/p22.mir"; then
    echo "FAIL: dead branch constant $dead survived MIR type propagation" >&2
    exit 1
  fi
done

# 2. Verify named-let lifting created direct-safe entries for sum-to, grid-sum, non-tail-loop.
"$NPLC" --emit=ssa "$TMP/p22_test.scm" -o "$TMP/p22.ssa"
if awk '/\(fn grid-sum /,/\(fn grid-sum-direct /' "$TMP/p22.mir" | grep -q 'letrec\|lambda'; then
  echo "FAIL: grid-sum still contains letrec/lambda in MIR" >&2
  exit 1
fi
for fn in "_npl_dfn_sum_2dto" "_npl_dfn_grid_2dsum_2ddirect" "_npl_dfn_non_2dtail_2dloop"; do
  if ! grep -q "function l \$$fn(" "$TMP/p22.ssa"; then
    echo "FAIL: expected direct entry $fn in SSA" >&2
    exit 1
  fi
done

# 3. Compile and run under NPL_GC_VERIFY=100, and check parity with npli.
"$NPLC" "$TMP/p22_test.scm" -o "$TMP/p22_test"
OUT_C="$(NPL_GC_VERIFY=100 "$TMP/p22_test")"
OUT_I="$(NPL_GC_VERIFY=100 "$NPLI" "$TMP/p22_test.scm")"
if [ "$OUT_C" != "P2.2-OK" ] || [ "$OUT_I" != "P2.2-OK" ]; then
  echo "FAIL: nplc='$OUT_C' npli='$OUT_I'" >&2
  exit 1
fi

echo "PASS: P2.2 MIR passes (dominator tag/type propagation + named-let loop lifting)"
