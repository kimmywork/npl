#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
NPLC="${NPLC:-$ROOT/build/bin/nplc}"
STDLIB="${NPL_STDLIB_ROOT:-$ROOT/lib}"
TMPD="$(mktemp -d "${TMPDIR:-/tmp}/npl_p13.XXXXXX")"
trap 'rm -rf "$TMPD"' EXIT

mkdir -p "$TMPD/iface/my" "$TMPD/src/my"

cat > "$TMPD/src/my/base.sld" << 'EOF'
(define-library (my base)
  (import (scheme base))
  (export init-count make-pt pt? pt-x pt-y pt-sum add-all)
  (begin
    (define init-count 0)
    (set! init-count (+ init-count 1))
    (define-record-type <pt>
      (make-pt x y)
      pt?
      (x pt-x)
      (y pt-y))
    (define (pt-sum p)
      (+ (pt-x p) (pt-y p)))
    (define (add-all first . rest)
      (let loop ((acc first) (xs rest))
        (if (null? xs) acc (loop (+ acc (car xs)) (cdr xs)))))))
EOF

cat > "$TMPD/src/my/a.sld" << 'EOF'
(define-library (my a)
  (import (scheme base) (my base))
  (export make-a-pt a-scaled with-secret)
  (begin
    (define (private-scale n)
      (* n 10))
    (define (make-a-pt x)
      (make-pt (private-scale x) (+ x 1)))
    (define (a-scaled x)
      (private-scale x))
    (define (secret-bump v)
      (+ v 1000))
    (define-syntax with-secret
      (syntax-rules ()
        ((with-secret expr)
         (secret-bump expr))))))
EOF

cat > "$TMPD/src/my/b.sld" << 'EOF'
(define-library (my b)
  (import (scheme base) (my base))
  (export check-pt b-total)
  (begin
    (define (check-pt p)
      (if (pt? p) (pt-sum p) -1))
    (define (b-total p)
      (add-all (pt-x p) (pt-y p) init-count))))
EOF

cat > "$TMPD/src/main.scm" << 'EOF'
(import (scheme base) (scheme write) (my base) (my a) (my b))
(define (secret-bump v) -999)
(let ((p (make-a-pt 4)))
  (display "init-count=") (display init-count) (newline)
  (display "pt?=") (display (pt? p)) (newline)
  (display "check-pt=") (display (check-pt p)) (newline)
  (display "b-total=") (display (b-total p)) (newline)
  (display "with-secret=") (display (with-secret 23)) (newline)
  (display "a-scaled=") (display (a-scaled 3)) (newline))
EOF

"$NPLC" --stdlib-root "$STDLIB" -c \
  --nplm-out "$TMPD/iface/my/base.nplm" \
  -o "$TMPD/base.o" "$TMPD/src/my/base.sld"

"$NPLC" --stdlib-root "$STDLIB" -c -I "$TMPD/iface" \
  --nplm-out "$TMPD/iface/my/a.nplm" \
  -o "$TMPD/a.o" "$TMPD/src/my/a.sld"

"$NPLC" --stdlib-root "$STDLIB" -c -I "$TMPD/iface" \
  --nplm-out "$TMPD/iface/my/b.nplm" \
  -o "$TMPD/b.o" "$TMPD/src/my/b.sld"

"$NPLC" --stdlib-root "$STDLIB" -c -I "$TMPD/iface" \
  -o "$TMPD/main.o" "$TMPD/src/main.scm"

"$NPLC" --stdlib-root "$STDLIB" \
  "$TMPD/main.o" "$TMPD/base.o" "$TMPD/a.o" "$TMPD/b.o" -o "$TMPD/app1"

OUT1="$(NPL_GC_VERIFY=100 "$TMPD/app1")"
EXP1=$'init-count=1\npt?=#t\ncheck-pt=45\nb-total=46\nwith-secret=1023\na-scaled=30'
if [ "$OUT1" != "$EXP1" ]; then
  echo "FAIL: diamond separate compilation output mismatch" >&2
  echo "$OUT1" >&2
  exit 1
fi

# Private implementation edit: iface-hash must stay unchanged, relink without recompiling main.o
OLD_HASH="$(grep iface-hash "$TMPD/iface/my/a.nplm")"
sed 's/(\* n 10)/(* n 20)/' "$TMPD/src/my/a.sld" > "$TMPD/src/my/a.sld.tmp"
mv "$TMPD/src/my/a.sld.tmp" "$TMPD/src/my/a.sld"

"$NPLC" --stdlib-root "$STDLIB" -c -I "$TMPD/iface" \
  --nplm-out "$TMPD/iface/my/a.nplm" \
  -o "$TMPD/a.o" "$TMPD/src/my/a.sld"

NEW_HASH="$(grep iface-hash "$TMPD/iface/my/a.nplm")"
if [ "$OLD_HASH" != "$NEW_HASH" ]; then
  echo "FAIL: iface-hash changed on private implementation edit ($OLD_HASH vs $NEW_HASH)" >&2
  exit 1
fi

cat > "$TMPD/package.meta" << 'EOF'
(package
  (schema-version 2)
  (name "my-demo")
  (version "0.1.0")
  (libraries
    ((my base) "src/my/base.sld")
    ((my a) "src/my/a.sld")
    ((my b) "src/my/b.sld"))
  (native
    (when (or (feature? linux) (feature? darwin)))
    (abi nplval)
    (link-modes (static shared))
    (system-libs
      (linux ("m"))
      (darwin ("objc" (framework "Foundation"))))))
EOF

"$NPLC" --stdlib-root "$STDLIB" --package-meta "$TMPD/package.meta" \
  "$TMPD/main.o" "$TMPD/base.o" "$TMPD/a.o" "$TMPD/b.o" -o "$TMPD/app2"

OUT2="$(NPL_GC_VERIFY=100 "$TMPD/app2")"
EXP2=$'init-count=1\npt?=#t\ncheck-pt=85\nb-total=86\nwith-secret=1023\na-scaled=60'
if [ "$OUT2" != "$EXP2" ]; then
  echo "FAIL: incremental relink + package.meta v2 output mismatch" >&2
  echo "$OUT2" >&2
  exit 1
fi

echo "PASS: P1.3 separate compilation (.nplm + hygienic macros + diamond init + incremental relink + package.meta v2)"
