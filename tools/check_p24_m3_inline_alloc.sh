#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
NPLC="${NPLC:-$ROOT/build/bin/nplc}"
NPLI="${NPLI:-$ROOT/build/bin/npli}"

if [ ! -x "$NPLC" ] || [ ! -x "$NPLI" ]; then
  echo "error: build/bin/nplc and build/bin/npli must exist" >&2
  exit 1
fi

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

# 1. Verify QBE SSA patterns: $npl_exec_ctx, inline BIBOP cons, inline TLAB float & closure,
#    and BIBOP is_old check in write-cell-op.
cat > "$WORK/ssa_probe.scm" << 'EOF'
(import (scheme base) (scheme write))

(define (make-pair-chain n acc)
  (if (= n 0)
      acc
      (make-pair-chain (- n 1) (cons n acc))))

(define (float-sum n acc)
  (if (= n 0)
      acc
      (float-sum (- n 1) (+ acc 1.5))))

(define (make-adder x)
  (let ((cell x))
    (lambda (y)
      (set! cell (+ cell y))
      cell)))

(let ((f (make-adder 10)))
  (display (length (make-pair-chain 100 '())))
  (display " ")
  (display (float-sum 10 0.0))
  (display " ")
  (display (f 5))
  (newline))
EOF

"$NPLC" --emit=ssa -o "$WORK/ssa_probe.ssa" "$WORK/ssa_probe.scm"
grep -qF 'export thread data $npl_exec_ctx = { l 0 }' "$WORK/ssa_probe.ssa"
grep -qF 'loadl thread $npl_exec_ctx' "$WORK/ssa_probe.ssa"
grep -qF 'storel 5643094227854573873,' "$WORK/ssa_probe.ssa"
grep -qF 'and ' "$WORK/ssa_probe.ssa"

# 2. Stress test under NPL_GC_VERIFY=100 + small nursery (64 KiB) to trigger
#    frequent BIBOP page refills, TLAB refills, minor evacuations, and write barriers.
cat > "$WORK/stress.scm" << 'EOF'
(import (scheme base) (scheme write))

(define (cons-stress n acc)
  (if (= n 0)
      (length acc)
      (cons-stress (- n 1)
        (if (= (remainder n 100) 0)
            (cons n acc)
            (begin (cons n n) acc)))))

(define (float-stress n acc)
  (if (= n 0)
      acc
      (float-stress (- n 1) (+ acc 0.25))))

(define (closure-stress n acc)
  (if (= n 0)
      acc
      (let ((k (lambda (x) (+ x n))))
        (closure-stress (- n 1) (+ acc (k 1))))))

(define (cell-barrier-stress n)
  (let ((old-cell (cons '() '())))
    (let loop ((i 0))
      (if (= i n)
          (car old-cell)
          (begin
            (let ((captured 0))
              (let ((updater (lambda (v) (set! captured (cons v captured)) captured)))
                (updater i)
                (set-car! old-cell (cons i (car old-cell)))))
            (loop (+ i 1)))))))

(display (cons-stress 50000 '()))
(display "|")
(display (float-stress 20000 0.0))
(display "|")
(display (closure-stress 10000 0))
(display "|")
(display (length (cell-barrier-stress 5000)))
(newline)
EOF

"$NPLC" -o "$WORK/stress" "$WORK/stress.scm"
OUT_NPLC="$(NPL_GC_VERIFY=100 NPL_GC_NURSERY_BYTES=65536 "$WORK/stress")"
OUT_NPLI="$(NPL_GC_VERIFY=100 NPL_GC_NURSERY_BYTES=65536 "$NPLI" "$WORK/stress.scm")"
if [ "$OUT_NPLC" != "$OUT_NPLI" ]; then
  echo "FAIL: stress mismatch: nplc='$OUT_NPLC' vs npli='$OUT_NPLI'" >&2
  exit 1
fi
if [ "$OUT_NPLC" != "500|5000.0|50015000|5000" ]; then
  echo "FAIL: unexpected stress output: '$OUT_NPLC'" >&2
  exit 1
fi

# 3. Separate module (.sld -> .nplm + .o) using inline alloc across $npl_exec_ctx.
mkdir -p "$WORK/modlib"
cat > "$WORK/modlib/p24mod.sld" << 'EOF'
(define-library (p24mod)
  (export make-pair-box make-float-pair)
  (import (scheme base))
  (begin
    (define (make-pair-box x)
      (let ((c x))
        (lambda (y)
          (set! c (cons y c))
          c)))
    (define (make-float-pair a b)
      (cons (+ a 1.25) (+ b 2.5)))))
EOF

cat > "$WORK/mod_main.scm" << 'EOF'
(import (scheme base) (scheme write) (p24mod))
(let ((b (make-pair-box '())))
  (b 1)
  (let ((r (b 2))
        (fp (make-float-pair 1.0 2.0)))
    (display (car r))
    (display ":")
    (display (car fp))
    (display ":")
    (display (cdr fp))
    (newline)))
EOF

"$NPLC" --module -c "$WORK/modlib/p24mod.sld" -o "$WORK/modlib/p24mod.o"
"$NPLC" -I "$WORK/modlib" -o "$WORK/mod_main" "$WORK/mod_main.scm" "$WORK/modlib/p24mod.o"
OUT_MOD="$(NPL_GC_VERIFY=100 "$WORK/mod_main")"
if [ "$OUT_MOD" != "2:2.25:4.5" ]; then
  echo "FAIL: separate module output='$OUT_MOD'" >&2
  exit 1
fi


# 4. Verify inline set-car!/set-cdr! catches literal pair mutation and non-pair error.
cat > "$WORK/lit_err.scm" << 'EOF'
(import (scheme base) (scheme write))
(guard (e (else (display "caught-lit\n")))
  (set-car! '(1 . 2) 99))
(guard (e (else (display "caught-cdr\n")))
  (let ((p (cons 1 2)))
    (set-cdr! p 3)
    (display (cdr p))
    (newline))
  (set-cdr! 42 1))
EOF
"$NPLC" -o "$WORK/lit_err" "$WORK/lit_err.scm"
LIT_OUT="$("$WORK/lit_err")"
if [ "$LIT_OUT" != $'caught-lit\n3\ncaught-cdr' ]; then
  echo "FAIL: unexpected lit_err output: '$LIT_OUT'" >&2
  exit 1
fi

echo "PASS: P2.4-M3 inline BIBOP/TLAB allocation, cell write barrier, and \$npl_exec_ctx TLS"
