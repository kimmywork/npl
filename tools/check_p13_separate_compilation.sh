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


# 7. Helper syntax-rules macro closure in .nplm + iface-hash sensitivity
mkdir -p "$TMPD/macro_helper/demo"
cat > "$TMPD/macro_helper/helper.sld" << 'EOF'
(define-library (demo helper)
  (export outer-macro var-or-fn)
  (import (scheme base))
  (begin
    (define (secret-add x) (+ x 10))
    (define-syntax private-helper
      (syntax-rules ()
        ((private-helper v) (secret-add v))))
    (define-syntax outer-macro
      (syntax-rules ()
        ((outer-macro v) (private-helper v))))
    (define (var-or-fn x) x)))
EOF
"$NPLC" --stdlib-root "$STDLIB" -c --nplm-out "$TMPD/macro_helper/demo/helper.nplm" -o "$TMPD/macro_helper/helper.o" "$TMPD/macro_helper/helper.sld"
if ! grep -q "(syntax-rules" "$TMPD/macro_helper/demo/helper.nplm"; then
  echo "FAIL: expected helper syntax-rules in .nplm" >&2
  exit 1
fi
HASH1=$(grep "(iface-hash" "$TMPD/macro_helper/demo/helper.nplm")
cat > "$TMPD/macro_helper/helper.sld" << 'EOF'
(define-library (demo helper)
  (export outer-macro var-or-fn)
  (import (scheme base))
  (begin
    (define (secret-add x) (+ x 10))
    (define-syntax private-helper
      (syntax-rules ()
        ((private-helper v) (secret-add v))))
    (define-syntax outer-macro
      (syntax-rules ()
        ((outer-macro v) (+ 1 (private-helper v)))))
    (define (var-or-fn x . rest) x)))
EOF
"$NPLC" --stdlib-root "$STDLIB" -c --nplm-out "$TMPD/macro_helper/demo/helper.nplm" -o "$TMPD/macro_helper/helper2.o" "$TMPD/macro_helper/helper.sld"
HASH2=$(grep "(iface-hash" "$TMPD/macro_helper/demo/helper.nplm")
if [ "$HASH1" = "$HASH2" ]; then
  echo "FAIL: iface-hash did not change when macro/rest-arity changed" >&2
  exit 1
fi
cat > "$TMPD/macro_helper/use.scm" << 'EOF'
(import (scheme base) (scheme write) (demo helper))
(display (outer-macro 32))
(newline)
EOF
"$NPLC" --stdlib-root "$STDLIB" -c -I "$TMPD/macro_helper" "$TMPD/macro_helper/use.scm" -o "$TMPD/macro_helper/use.o"
"$NPLC" --stdlib-root "$STDLIB" "$TMPD/macro_helper/use.o" "$TMPD/macro_helper/helper2.o" -o "$TMPD/macro_helper/use"
OUT_H=$("$TMPD/macro_helper/use")
if [ "$OUT_H" != "43" ]; then
  echo "FAIL: helper macro across .nplm returned '$OUT_H', expected 43" >&2
  exit 1
fi

# Changing only the hidden helper's calling convention must invalidate the client.
sed 's/(define (secret-add x) (+ x 10))/(define (secret-add x) (call\/cc (lambda (k) (k (+ x 10)))))/' \
  "$TMPD/macro_helper/helper.sld" > "$TMPD/macro_helper/changed.sld"
"$NPLC" -c --nplm-out "$TMPD/macro_helper/demo/helper.nplm" -o "$TMPD/macro_helper/changed.o" "$TMPD/macro_helper/changed.sld"
HASH3=$(grep '(iface-hash' "$TMPD/macro_helper/demo/helper.nplm")
[[ "$HASH2" != "$HASH3" ]]
"$NPLC" --native=shared -I "$TMPD/macro_helper" -c "$TMPD/macro_helper/use.scm" -o "$TMPD/macro_helper/shared.o"
"$NPLC" --native=shared "$TMPD/macro_helper/shared.o" "$TMPD/macro_helper/changed.o" -o "$TMPD/macro_helper/shared"
[[ $("$TMPD/macro_helper/shared") == 43 ]]

# 8. Plain .scm -c symbol isolation and reproducible stem-based ID
mkdir -p "$TMPD/scm_mod/dir1" "$TMPD/scm_mod/dir2"
cat > "$TMPD/scm_mod/dir1/mod_a.scm" << 'EOF'
(import (scheme base))
(define shared-helper 11)
EOF
cat > "$TMPD/scm_mod/dir2/mod_b.scm" << 'EOF'
(import (scheme base))
(define shared-helper 22)
EOF
cat > "$TMPD/scm_mod/main.scm" << 'EOF'
(import (scheme base) (scheme write))
(display "SCM-MOD-OK")
(newline)
EOF
"$NPLC" --stdlib-root "$STDLIB" --module -c "$TMPD/scm_mod/dir1/mod_a.scm" -o "$TMPD/scm_mod/mod_a.o"
"$NPLC" --stdlib-root "$STDLIB" --module -c "$TMPD/scm_mod/dir2/mod_b.scm" -o "$TMPD/scm_mod/mod_b.o"
"$NPLC" --stdlib-root "$STDLIB" -c "$TMPD/scm_mod/main.scm" -o "$TMPD/scm_mod/main.o"
"$NPLC" --stdlib-root "$STDLIB" "$TMPD/scm_mod/main.o" "$TMPD/scm_mod/mod_a.o" "$TMPD/scm_mod/mod_b.o" -o "$TMPD/scm_mod/main"
OUT_M=$("$TMPD/scm_mod/main")
if [ "$OUT_M" != "SCM-MOD-OK" ]; then
  echo "FAIL: plain .scm -c isolation failed: '$OUT_M'" >&2
  exit 1
fi

mkdir -p "$TMPD/assets" "$TMPD/staged"
printf 'deployment data' > "$TMPD/assets/example.txt"
cat > "$TMPD/runtime.meta" <<'EOF'
(package (schema-version 2) (native (runtime-files
  (darwin ("assets/example.txt")) (linux ("assets/example.txt")))))
EOF
"$NPLC" --package-meta "$TMPD/runtime.meta" "$TMPD/scm_mod/main.o" -o "$TMPD/staged/app"
cmp "$TMPD/assets/example.txt" "$TMPD/staged/example.txt"
printf '(package (schema-version 3))' > "$TMPD/unsupported.meta"
if "$NPLC" --package-meta "$TMPD/unsupported.meta" "$TMPD/scm_mod/main.o" -o "$TMPD/bad" 2>"$TMPD/error"; then
  echo 'accepted unsupported manifest schema' >&2; exit 1
fi
grep -q 'unsupported package.meta schema-version' "$TMPD/error"
# A symbol available only in the prebuilt library exercises actual FFI loading.
cat > "$TMPD/native.c" <<'EOF'
#include "npl.h"
NplVal pr25_manifest_probe(void) { return npl_fixnum(73); }
EOF
case $(uname -s) in
  Darwin) shared_ext=dylib ;;
  *) shared_ext=so ;;
esac
cc -shared -fPIC -I"$ROOT/runtime" "$TMPD/native.c" -o "$TMPD/probe.$shared_ext"
cat > "$TMPD/native.meta" <<EOF
(package (schema-version 2) (native (prebuilt
  (darwin-arm64 (shared "probe.$shared_ext")) (darwin-x86_64 (shared "probe.$shared_ext"))
  (linux-arm64 (shared "probe.$shared_ext")) (linux-x86_64 (shared "probe.$shared_ext")))))
EOF
cat > "$TMPD/eval.scm" <<'EOF'
(import (scheme base) (scheme write) (npl ffi))
(write ((ffi-procedure "pr25_manifest_probe" 0))) (newline)
EOF
[[ $("$ROOT/build/bin/npli" --package-meta "$TMPD/native.meta" "$TMPD/eval.scm") == 73 ]]

echo "PASS: P1.3 separate compilation (.nplm + hygienic macros + diamond init + incremental relink + package.meta v2)"
