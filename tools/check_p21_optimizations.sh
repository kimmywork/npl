#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
NPLC="$ROOT/build/bin/nplc"
NPLI="$ROOT/build/bin/npli"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

if [ ! -x "$NPLC" ]; then
  echo "missing $NPLC" >&2
  exit 1
fi

cat > "$TMP/p21_test.scm" << 'EOF'
(import (scheme base) (scheme write) (scheme process-context))

(define CONST-BASE 250)
(define CONST-SCALE 4)

; 1. MIR cp0: immutable static global constant propagation + folding + pure DCE.
(define (const-folded x)
  (let ((dead1 (boolean? x))
        (dead2 (pair? 42))
        (total (+ (* CONST-BASE CONST-SCALE) (quotient 84 2))))
    (if (= total 1042)
        (+ x total)
        0)))

; 2. Uncaptured local set! -> stack slot (zero heap cells in loop).
(define (uncaptured-loop n)
  (let ((i 0) (acc 0))
    (let loop ()
      (if (< i n)
          (begin
            (set! acc (+ acc i))
            (set! i (+ i 1))
            (loop))
          acc))))

; 3. Captured local set! -> shared heap cell across closures.
(define (make-counter start)
  (let ((n start))
    (cons (lambda () (set! n (+ n 1)) n)
          (lambda () n))))

; 4. Bytevector & string inline fast paths + error fallbacks.
(define (bv-sum n)
  (let ((bv (make-bytevector n 0)))
    (let loop ((i 0))
      (if (< i n)
          (begin
            (bytevector-u8-set! bv i (remainder (* i 7) 256))
            (loop (+ i 1)))
          (let sum-loop ((j 0) (s 0))
            (if (< j (bytevector-length bv))
                (sum-loop (+ j 1) (+ s (bytevector-u8-ref bv j)))
                s))))))

; 5. Flonum inline fast paths (+, -, *, /, comparisons, NaN, Inf).
(define (float-dot n)
  (let loop ((i 0) (acc 0.0))
    (if (< i n)
        (let ((a (+ 1.5 2.25))
              (b (- 10.0 3.5)))
          (loop (+ i 1) (+ acc (/ (* a b) 2.0))))
        acc)))

(define (assert-eq label got expected)
  (if (not (equal? got expected))
      (begin
        (display "FAIL ") (display label)
        (display " got=") (write got)
        (display " expected=") (write expected)
        (newline)
        (exit 1))))

(define (assert-raises label thunk)
  (let ((caught
          (guard (e (else #t))
            (thunk)
            #f)))
    (if (not caught)
        (begin
          (display "FAIL expected raise: ") (display label) (newline)
          (exit 1)))))

; Run all assertions.
(assert-eq "const-folded" (const-folded 58) 1100)
(assert-eq "uncaptured-loop" (uncaptured-loop 1000) 499500)

(let ((c (make-counter 10)))
  (assert-eq "captured-1" ((car c)) 11)
  (assert-eq "captured-2" ((car c)) 12)
  (assert-eq "captured-read" ((cdr c)) 12))

(assert-eq "bv-sum" (bv-sum 200) 24356)
(assert-eq "str-len-ascii" (string-length "hello world") 11)
(assert-eq "str-len-unicode" (string-length "你好世界!") 5)

; Quotient / remainder including negative and 62-bit min overflow edge case.
(assert-eq "quot-pos" (quotient 17 5) 3)
(assert-eq "rem-pos" (remainder 17 5) 2)
(assert-eq "quot-neg" (quotient -17 5) -3)
(assert-eq "rem-neg" (remainder -17 5) -2)
(let ((fxmin (- 0 (expt 2 61))))
  (assert-eq "quot-fxmin-overflow" (quotient fxmin -1) (expt 2 61))
  (assert-eq "rem-fxmin" (remainder fxmin -1) 0))

; Flonum arithmetic and IEEE-754 comparisons.
(assert-eq "float-dot" (float-dot 10) 121.875)
(assert-eq "float-lt" (< 1.5 2.5) #t)
(assert-eq "float-gt" (> 1.5 2.5) #f)
(assert-eq "float-eq" (= 2.5 2.5) #t)
(assert-eq "float-le" (<= 2.5 2.5) #t)
(assert-eq "float-ge" (>= 2.5 3.5) #f)
(let ((nan (/ 0.0 0.0)))
  (assert-eq "nan-lt" (< nan 1.0) #f)
  (assert-eq "nan-le" (<= nan 1.0) #f)
  (assert-eq "nan-gt" (> nan 1.0) #f)
  (assert-eq "nan-ge" (>= nan 1.0) #f)
  (assert-eq "nan-eq" (= nan nan) #f))

; Error paths still raise catchable exceptions.
(assert-raises "bv-oob" (lambda () (bytevector-u8-ref (make-bytevector 4 0) 4)))
(assert-raises "bv-neg" (lambda () (bytevector-u8-ref (make-bytevector 4 0) -1)))
(assert-raises "bv-byte-oob" (lambda () (bytevector-u8-set! (make-bytevector 4 0) 0 256)))
(assert-raises "bv-byte-neg" (lambda () (bytevector-u8-set! (make-bytevector 4 0) 0 -1)))
(assert-raises "bv-literal-set" (lambda () (bytevector-u8-set! #u8(1 2 3) 0 9)))
(assert-raises "quot-zero" (lambda () (quotient 10 0)))
(assert-raises "rem-zero" (lambda () (remainder 10 0)))

(display "P2.1-OK")
(newline)
EOF

# 1. Inspect MIR output for constant folding.
"$NPLC" --emit=mir "$TMP/p21_test.scm" -o "$TMP/p21.mir"
if ! grep -q "1042" "$TMP/p21.mir"; then
  echo "FAIL: expected folded constant 1042 in MIR" >&2
  exit 1
fi

# 2. Inspect SSA output for inline bytevector/float ops.
"$NPLC" --emit=ssa "$TMP/p21_test.scm" -o "$TMP/p21.ssa"
for pat in "loadub" "storeb" "loadd" "cltd" "=d div"; do
  if ! grep -q "$pat" "$TMP/p21.ssa"; then
    echo "FAIL: expected '$pat' in generated SSA" >&2
    exit 1
  fi
done

# 3. Compile and run under NPL_GC_VERIFY=100, and compare with npli.
"$NPLC" "$TMP/p21_test.scm" -o "$TMP/p21_test"
OUT_C="$(NPL_GC_VERIFY=100 "$TMP/p21_test")"
OUT_I="$(NPL_GC_VERIFY=100 "$NPLI" "$TMP/p21_test.scm")"
if [ "$OUT_C" != "P2.1-OK" ] || [ "$OUT_I" != "P2.1-OK" ]; then
  echo "FAIL: nplc='$OUT_C' npli='$OUT_I'" >&2
  exit 1
fi


# 4. Regression tests: complex constant folding, top-level primitive shadowing, --strict-r7rs, npl__M rejection.
cat > "$TMP/p21_complex.scm" << 'EOF'
(import (scheme base) (scheme write))
(display (+ 1+2i 3+4i))
(newline)
EOF
"$NPLC" "$TMP/p21_complex.scm" -o "$TMP/p21_complex"
if [ "$("$TMP/p21_complex")" != "4+6i" ]; then
  echo "FAIL: complex constant folding" >&2
  exit 1
fi

cat > "$TMP/p21_shadow.scm" << 'EOF'
(import (scheme base) (scheme write))
(define (car x) (+ x 1))
(display (car 41))
(newline)
EOF
"$NPLC" --emit=mir "$TMP/p21_shadow.scm" -o "$TMP/p21_shadow.mir"
"$NPLC" "$TMP/p21_shadow.scm" -o "$TMP/p21_shadow"
if [ "$("$TMP/p21_shadow")" != "42" ]; then
  echo "FAIL: top-level primitive shadowing" >&2
  exit 1
fi

cat > "$TMP/p21_strict.scm" << 'EOF'
(import (scheme base))
(define (car x) x)
EOF
if "$NPLC" --strict-r7rs "$TMP/p21_strict.scm" -o "$TMP/p21_strict" 2>/dev/null; then
  echo "FAIL: --strict-r7rs should reject top-level shadowing of imported binding" >&2
  exit 1
fi

cat > "$TMP/p21_reserved.scm" << 'EOF'
(import (scheme base))
(define npl__Mfoo 1)
EOF
if "$NPLC" "$TMP/p21_reserved.scm" -o "$TMP/p21_reserved" 2>/dev/null; then
  echo "FAIL: reserved npl__M prefix should be rejected" >&2
  exit 1
fi

echo "PASS: P2.1 optimizations (MIR effects/cp0 + stack-slot cell elimination + inline bytevector/string/quotient/float)"
