#!/usr/bin/env bash
set -euo pipefail
npl=$(realpath "${1:?pass the built npl executable}")
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

mkdir "$work/lib"
cat >"$work/package.meta" <<'EOF'
(package (schema-version 3) (name "api-fixture") (version "0.1.0")
  (libraries ((demo source) "lib/source.sld") ((demo public) "lib/public.sld")
             ((demo reader) "lib/reader.sld")))
EOF
cat >"$work/lib/source.sld" <<'EOF'
;;> A library with a <script>unsafe</script> string and café text.
(define-library (demo source)
  (export plain overload rest rule transformer <pairing> make-pairing left set-left!
          ffi c-call point alias from-values mystery explicit generated eq? shared list
          (rename old new))
  ;;> \signature{(documented value)}
  ;;> Document a binding whose defining macro is not visible.
  (export documented)
  (cond-expand (windows (export condition-only)))
  (import (scheme base))
  (include-library-declarations "decls.scm")
  (include-ci "fold.scm")
  (include "body.scm")
  ;;> \section{Rationale <test>}
  ;;> Try \ref{plain}, \scheme{shared}, and \ref{demo/public#api:choice}.
  ;;> This is not a link: \ref{private-right}.
  (begin)
  ;;> \binding{eq?}
  ;;> \procedure{(eq? first second)}
  ;;> Compare identity; see \ref{demo/source#eq?}.
  ;;> \example{(eq? '<tag> '<tag>)}
  (begin)
  ;;> \binding{mystery}
  ;;> \signature{(mystery value)}
  ;;> Described even though its definition is not visible.
  (begin)
  (begin
    (error "the documentation generator must not execute this library")
    (define (plain arg)
      ;; Keep <source> & formatting, not the next definition.
      arg)
    (define (rest first . tail) tail)
    (define overload (case-lambda ((x) x) ((x y) y)))
    (define-syntax rule (syntax-rules ::: () ((_ a) a) ((_ a b :::) a)))
    (define-syntax transformer
      (lambda (x) (syntax-case x () ((_ x) (syntax x)) ((_ a b) (syntax b)))))
    (define-record-type <pairing>
      (make-pairing a right)
      pairing?
      (a left set-left!)
      (right private-right))
    (define-c-primitive (ffi (x any) (y integer)) any "npl_example")
    (define-c-function c-call "c_example" (int int) -> int)
    (define-c-struct point "point_t" (x int) (y int))
    (define (old x) x)
    (define alias overload)
    (define shared 'source)
    (define-values (from-values another) (values 1 2))
    (define-syntax define-simple
      (syntax-rules ()
        ((_ name)
         (begin
           (define name (case-lambda ((x) x) ((x y) y)))
           (define (introduced-name value) value)))))
    (define-simple generated)
    ;;> Explicit signatures can carry \var{arguments} too.
    ;;> \procedure{(explicit x [y])}
    ;;> \type{(integer [integer]) -> integer}
    ;;> \example{
    ;;> (explicit 1) ; <not HTML>
    ;;> }
    (define explicit (load-unavailable))))
EOF
cat >"$work/lib/decls.scm" <<'EOF'
(export platform folded included)
(cond-expand
  (windows (begin (define (platform first second) first)))
  (else (begin (define (platform first) first))))
EOF
cat >"$work/lib/fold.scm" <<'EOF'
;;> Folded definition.
(define (FOLDED X) X)
EOF
cat >"$work/lib/body.scm" <<'EOF'
#| An ordinary block comment containing non-ASCII text: 日本語 |#
;;> Include-provided signature, with \scheme{(included item)}.
(define (included item) item)
EOF
cat >"$work/lib/public.sld" <<'EOF'
;;> Unique: \ref{overload}.
;;> Qualified: \ref{demo/source#<pairing>}. Missing: \ref{demo/private#unadvertised}.
(define-library (demo public)
  (export api:choice api:new shared)
  (import (prefix (rename (only (except (demo source) plain) overload new)
                          (overload choice))
                  api:))
  (begin (define shared 'public)))
EOF
cat >"$work/lib/reader.sld" <<'EOF'
;;> Ambiguous: \ref{shared}. Qualified: \ref{demo/public#shared}.
(define-library (demo reader))
EOF
cat >"$work/lib/private.sld" <<'EOF'
(define-library (demo private) (export unadvertised))
EOF

(cd "$work/lib" && "$npl" doc)
out="$work/build/api"
source="$out/library-demo_2f_source.html"
public="$out/library-demo_2f_public.html"
test -s "$out/index.html"
test -s "$out/glossary.html"
test -s "$out/api.css"
test -s "$out/api.js"
test -s "$source"
test -s "$public"
test ! -e "$out/library-demo_2f_private.html"
test "$(find "$out" -name '*.html' | wc -l)" -eq 5

for text in '(plain arg)' '(rest first . tail)' '(overload x)' '(overload x y)' \
            '(rule a b :::)' '(transformer a b)' '(make-pairing a right)' \
            '(left record)' '(set-left! record value)' 'Record <code>&lt;pairing&gt;</code>' \
            '(ffi (x any) (y integer)) → any' '(c-call int int) → int' \
            '(point (x int) (y int))' '(alias x y)' '(new x)' 'Exported from <code>old' \
            '(platform first second)' '(platform first)' '(windows)' '(else)' \
            '(included item)' '(folded x)' 'Folded definition.' 'lib/body.scm:3' \
            'Include-provided signature' '&lt;script&gt;unsafe&lt;/script&gt;' 'café' \
            '(explicit x [y])' 'Type: <code>(integer [integer]) -&gt; integer' \
            '(generated x)' '(generated x y)' '(documented value)' \
            'id="symbol-condition-only"' 'signature supplied by documentation' \
            '&lt;not HTML&gt;' 'id="symbol-mystery"' '(mystery value)' 'definition and signature not resolved'; do
  grep -Fq -- "$text" "$source" || { echo "missing from source page: $text" >&2; exit 1; }
done
grep -Fq '(api:choice x y)' "$public"
grep -Fq '(api:new x)' "$public"
grep -Fq 'href="library-demo_2f_source.html#symbol-overload"' "$public"

python3 - "$source" "$public" "$out/glossary.html" <<'PY'
import html
import re
import sys
from pathlib import Path

source, public, glossary = (Path(path).read_text(encoding="utf-8") for path in sys.argv[1:])

def article(page, name):
    return page.split(f'<article><h3 id="symbol-{name}">', 1)[1].split("</article>", 1)[0]

def snippet(page, name):
    return re.findall(r'<code class="language-scheme">(.*?)</code>', article(page, name), re.S)

assert snippet(source, "plain") == [
    "(define (plain arg)\n      ;; Keep &lt;source&gt; &amp; formatting, not the next definition.\n      arg)"
]
assert snippet(source, "folded") == ["(define (FOLDED X) X)"]
assert snippet(source, "generated") == ["(define-simple generated)"]
assert len(snippet(source, "platform")) == 2
assert snippet(public, "api_3a_new") == ["(define (old x) x)"]
assert "(define alias overload)" in snippet(source, "alias")
assert 'class="definition"' not in article(source, "eq_3f_")
assert 'class="definition"' not in article(source, "mystery")
assert 'class="definition"' not in article(source, "make-pairing")
assert source.count('<code class="language-scheme">(define-record-type &lt;pairing&gt;') == 1
assert "<script>" not in source
assert 'id="symbol-private-right"' not in source
assert 'id="symbol-introduced-name"' not in source
assert 'aria-controls="api-symbol-list"' in source
ids = re.findall(r'\bid="([^"]+)"', source)
assert "symbol-list" in ids and len(ids) == len(set(ids))
assert '<a href="#symbol-eq_3f_"><code>eq?</code></a>' in source
assert '(eq? first second)' in article(source, "eq_3f_")
assert re.search(r'<pre><code>\(eq\? .*?\)</code></pre>', article(source, "eq_3f_")).group() == (
    '<pre><code>(eq? first second)</code></pre>'
)
assert '&lt;tag&gt;' in article(source, "eq_3f_")
assert '<h2>Rationale &lt;test&gt;</h2>' in source
assert '<a href="#symbol-shared"><code>shared</code></a>' in source
assert 'and <a href="library-demo_2f_public.html#symbol-api_3a_choice"><code>api:choice</code></a>' in source
assert 'not a link: <code>private-right</code>' in source
assert 'Unique: <a href="library-demo_2f_source.html#symbol-overload">' in public
reader = (Path(sys.argv[1]).parent / "library-demo_2f_reader.html").read_text(encoding="utf-8")
assert 'Ambiguous: <code>shared</code>' in reader
assert 'Qualified: <a href="library-demo_2f_public.html#symbol-shared"><code>shared</code></a>' in reader
assert '<code>&lt;pairing&gt;</code></a>' in public
assert 'Missing: <code>demo/private#unadvertised</code>' in public
rows = re.findall(r'<tr data-symbol-row=""><td><a href="([^"]+)"><code>(.*?)</code></a></td>'
                  r'<td><a href="[^"]+"><code>(.*?)</code></a></td></tr>', glossary)
labels = [(html.unescape(name), library) for _, name, library in rows]
assert labels == sorted(set(labels))
assert [(name, lib) for name, lib in labels if name == "shared"] == [
    ("shared", "(demo public)"), ("shared", "(demo source)")
]
for href, _, _ in rows:
    file, anchor = href.split("#")
    assert f'id="{anchor}"' in (Path(sys.argv[1]).parent / file).read_text(encoding="utf-8")
PY

"$npl" --manifest "$work/package.meta" doc --output "$work/second"
diff -r "$out" "$work/second"

mkdir "$work/tangled"
printf '%s\n' '(define-library (demo tangled) (include "cycle.scm"))' >"$work/tangled/tangled.sld"
printf '%s\n' '(include "cycle.scm")' >"$work/tangled/cycle.scm"
if "$npl" doc --stdlib "$work/tangled" -o "$work/failure" 2>"$work/error"; then
  echo "npl doc accepted an include cycle" >&2
  exit 1
fi
grep -Fq 'include cycle' "$work/error"
test ! -e "$work/failure/index.html"

mkdir "$work/invalid"
for block in '\binding{typo}' '\binding{name}'$'\n'';;> \binding{name}'; do
  printf '(define-library (demo invalid)\n  (export name)\n  ;;> %s\n  (begin))\n' "$block" \
    >"$work/invalid/invalid.sld"
  if "$npl" doc --stdlib "$work/invalid" -o "$work/failure" 2>"$work/error"; then
    echo "npl doc accepted invalid documentation metadata: $block" >&2
    exit 1
  fi
  grep -Eq 'unexported symbol|expected one binding or section' "$work/error"
done
printf '%s\n' '(define-library (demo invalid)' '(export name)' ';;> \binding{name}' \
    '(begin)' ';;> \binding{name}' '(begin))' >"$work/invalid/invalid.sld"
if "$npl" doc --stdlib "$work/invalid" -o "$work/failure" 2>"$work/error"; then
  echo "npl doc accepted duplicate binding documentation" >&2
  exit 1
fi
grep -Fq 'duplicate binding documentation block' "$work/error"

if [[ $# -ge 2 ]]; then
  stdlib=$(realpath "$2")
  "$npl" doc --stdlib "$stdlib" --output "$work/stdlib"
  count=$(find "$stdlib" -type f -name '*.sld' | wc -l)
  test "$(find "$work/stdlib" -type f -name '*.html' | wc -l)" -eq "$((count + 2))"
  base="$work/stdlib/library-scheme_2f_base.html"
  grep -Fq 'Core bindings in (scheme base)' "$base"
  grep -Fq '(let loop ((name init) ...) body ...)' "$base"
  grep -Fq '(call/cc receiver)' "$base"
  if grep -Eq 'Signature not available in source|definition and signature not resolved' "$base"; then
    echo "(scheme base) has exports without signatures" >&2
    exit 1
  fi
  grep -Fq '(define-typed-vector &lt;s8vector&gt;' "$work/stdlib/library-npl_2f_data_2f_typed-vector.html"
fi
