# Write hygienic macros

A procedure receives values after its arguments have been evaluated. A macro receives source syntax and expands it before that code runs. Use a procedure for ordinary data transformation; use a macro when callers need new binding, control, or evaluation rules. This chapter builds those rules in stages, from `syntax-rules` to NPL's procedural `syntax-case`.

Save each example independently and try it with `npli FILE.scm` and `nplc FILE.scm -o example && ./example`. For macros that expand to definitions, put the definition and its uses in the same source file before trying interactive entry.

## Delay a branch until it is needed

If `check` were a procedure, its message expression would run even when the check succeeds. A rule can expand to an `if` with the message in the failing branch only.

```scheme doc-run
(import (scheme base) (scheme write))

(define-syntax check
  (syntax-rules ()
    ((_ condition message)
     (if condition #t (error message)))))

(define message-calls 0)
(define (make-message)
  (set! message-calls (+ message-calls 1))
  "late input")

(write (list (check (> 5 1) (make-message)) message-calls))
(newline)
(write (guard (e ((error-object? e) (error-object-message e)))
         (check (< 5 1) (make-message))))
(newline)
(write message-calls)
(newline)
;; (#t 0)
;; "late input"
;; 1
```

`syntax-rules` takes a literal-identifier list and ordered pattern/template pairs. In `((_ condition message) ...)`, the leading `_` ignores the macro name, while `condition` and `message` bind pieces of input syntax. The template places them into ordinary Scheme code. The resulting `if` evaluates its condition exactly once.

Test visible effects as well as result values. Otherwise an incorrect expansion can duplicate an argument while still returning the right number.

## Preserve bindings and evaluate an expression once

A common mistake in a macro like `or` is to put the first expression both in the test and in the successful branch. Introduce a temporary instead. It will not capture a caller variable with the same spelling.

```scheme doc-run
(import (scheme base) (scheme write))

(define-syntax first-truthy
  (syntax-rules ()
    ((_) #f)
    ((_ single) single)
    ((_ first next rest ...)
     (let ((result first))
       (if result result (first-truthy next rest ...))))))

(define calls 0)
(define (count result)
  (set! calls (+ calls 1))
  result)

(let ((result 'from-caller))
  (write (first-truthy (count #f) (count result) (count 'unused)))
  (newline)
  (write calls)
  (newline))
;; from-caller
;; 2
```

The binding introduced by the template belongs to the macro expansion. The caller's `result` in the matched expression refers to the caller's own binding. Free template references such as `if` and `let` come from the macro's definition context. These properties are called **hygiene**. They also mean you should accept an identifier as input when a macro intentionally introduces a caller-visible binding.

The three rules illustrate another design point: the final expression is emitted directly, so it remains in tail position. Matching too broadly at the top would swallow the zero- and one-argument cases.

## Match a small language with literal identifiers

You can give a macro its own punctuation without comparing strings. In the following rules `then` and `otherwise` are literal identifiers, not pattern variables. Put specific rules first and a fallback last.

```scheme doc-run
(import (scheme base) (scheme write))

(define-syntax choose
  (syntax-rules (then otherwise)
    ((_ test then yes otherwise no) (if test yes no))
    ((_ test then yes) (if test yes #f))
    ((_ . rest) 'bad-syntax)))

(write (list (choose #t then 'ready otherwise 'failed)
             (choose #f then 'ready)
             (choose #t 'ready)))
(newline)
(write (let ((then 'locally-bound))
         (choose #t then 'ready)))
(newline)
;; (ready #f bad-syntax)
;; bad-syntax
```

Literals match by lexical binding, not spelling alone. The local `then` therefore does not match the macro's literal. Returning `bad-syntax` is useful for showing the fallback here. In an actual DSL, prefer `syntax-error` in a fallback when a malformed call must stop compilation.

## Repeat bindings, not just tokens

In a pattern, `...` repeats the preceding subpattern. In a template it repeats a region that contains a pattern variable at the corresponding depth. A repeated subpattern can keep two related sequences the same length.

```scheme doc-run
(import (scheme base) (scheme write))

(define-syntax collect-rows
  (syntax-rules ()
    ((_ ((key value) ...) ...)
     (list (list (cons key value) ...) ...))))

(define-syntax with-fields
  (syntax-rules ()
    ((_ ((name value) ...) body body* ...)
     (let ((name value) ...) body body* ...))))

(write (collect-rows (('x 1) ('y 2)) (('x 9))))
(newline)
(write (with-fields ((left 2) (right 7)) (list right left)))
(newline)
;; (((x . 1) (y . 2)) ((x . 9)))
;; (7 2)
```

The outer repetition represents rows, the inner one represents fields. Attempting to use `key` at only one depth fails because the expander still has a sequence of values rather than a single syntax object. In `with-fields`, the binding names are supplied by the caller and visible to the caller's body. This is intentional binding rather than accidental capture. The generated `let` bindings are parallel, so an initializer cannot refer to a sibling.

R7RS-small supports a custom ellipsis identifier; NPL's core also supports the SRFI 46 and 149 extensions described in the [SRFI inventory](../reference/srfis.md). Prefer the simplest pattern that makes the input structure obvious.

## Scope syntax locally

Use `let-syntax` for a helper that should not become part of the program's public vocabulary. Use `letrec-syntax` when a helper must expand another local transformer, including itself. The distinction concerns transformer binding, not the scope of runtime variables.

```scheme doc-run
(import (scheme base) (scheme write))

(write
  (let-syntax ((double (syntax-rules () ((_ expr) (* 2 expr)))))
    (double 21)))
(newline)

(write
  (letrec-syntax ((count-forms
                    (syntax-rules ()
                      ((_) 0)
                      ((_ ignored other ...) (+ 1 (count-forms other ...))))))
    (count-forms a b c)))
(newline)
;; 42
;; 3
```

The symbols in the counting example need no runtime definitions: the expansion never evaluates them. Each recursive step consumes one input form until the first rule matches. Avoid recursive rules that can emit themselves unchanged.

## Keep expansion-time computation separate

Use `syntax-case` when pattern matching alone is not enough. Its first argument is a syntax object. A clause can have a fender, a predicate evaluated at expansion time. Use `syntax` to form the generated code and `syntax->list` when transformer code needs to count or iterate over a proper syntax list.

```scheme doc-run
(import (scheme base) (scheme write))

(begin-for-syntax
  (define (nonempty? items) (not (null? items))))

(define-syntax describe
  (lambda (stx)
    (syntax-case stx ()
      ((_ item) (identifier? (syntax item)) (syntax 'identifier))
      ((_ item) (syntax 'literal-or-expression)))))

(define-syntax count-arguments
  (lambda (stx)
    (syntax-case stx ()
      ((_ item ...)
       (let ((items (syntax->list (syntax (item ...)))))
         (if (nonempty? items) (length items) 0))))))

(write (list (describe missing-variable) (describe (+ 1 2))))
(newline)
(write (list (count-arguments) (count-arguments a b c)))
(newline)
;; (identifier literal-or-expression)
;; (0 3)
```

The names `a` and `missing-variable` never become runtime lookups. The first transformer inspects the syntax category, not the runtime type. The second runs ordinary Scheme operations during expansion and emits a numeric literal. Helpers called during expansion belong in `begin-for-syntax`; putting a helper in a runtime definition is not a substitute. `syntax-case` and procedural transformers are NPL extensions, so use `syntax-rules` where you need portable R7RS-small code.

### Insert generated syntax without losing context

Use `with-syntax` to bind a computed syntax pattern and `generate-temporaries` when you need distinct fresh identifiers constructed programmatically.

```scheme doc-run
(import (scheme base) (scheme write))

(define-syntax swap!
  (lambda (stx)
    (syntax-case stx ()
      ((_ a b)
       (and (identifier? (syntax a)) (identifier? (syntax b)))
       (with-syntax (((temporary) (generate-temporaries (syntax (slot)))))
         (syntax (let ((temporary a)) (set! a b) (set! b temporary))))))))

(let ((slot 'left) (temporary 'right))
  (swap! slot temporary)
  (write (list slot temporary))
  (newline))
;; (right left)
```

The fender requires identifiers because the template will assign to them. `datum->syntax` is useful when intentional binding context is needed; copying a syntax object to a datum and back is not a safe default because the lexical context can change. When comparing identifiers, `free-identifier=?` asks whether they refer to the same binding, while `bound-identifier=?` is useful for comparing their binding roles.

## Export and test a macro like a public API

Place a transformer inside `define-library`, export its name, and keep private expansion helpers in the defining library. Exercise the import through a separate client so a missing binding or hygiene bug cannot hide behind testing everything in one file. See [Libraries](libraries.md) for the package layout.

For a new macro, test the zero-input and one-input edges, a call under caller shadowing, a side-effecting expression, and an invalid form. Use [Rainbow](toolchain/rainbow.md) for missing delimiters, and compare `npli` and `nplc` if expansion appears to differ. For guidance on testing binding and reader changes in NPL itself, see [Shared frontend](../reference/frontend-convergence.md).
