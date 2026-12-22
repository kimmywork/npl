# Reader syntax and extensions

NPL's source frontend and streaming `read` both support [SRFI 105](https://srfi.schemers.org/srfi-105/srfi-105.html) curly infix and the built-in directives below. Dynamic extensions from `(npl reader)` are for the streaming reader, not compiler or LSP hooks.

## Curly infix and adjacency

Braces work without an import or directive. `{}` reads as `()`, `{x}` as `x`, and `{x y}` as `(x y)`. A proper list of at least three items with alternating operands and `equal?` operators reads in prefix order, so `{a + b + c}` is `(+ a b c)`. Other lists preserve their order and tail after `$nfx$`: `{a + b * c}` is `($nfx$ a + b * c)`, and `{a + b . tail}` is `($nfx$ a + b . tail)`. A dot followed by a proper tail does not make the result improper.

Neoteric adjacency is always recognized inside braces, including nested datums. `{f(x) + g(y)}` reads as `(+ (f x) (g y))`. Enable adjacency outside braces with `#!curly-infix`. A space or comment between a datum and its opening delimiter prevents attachment. Suffixes attach left to right:

| Input | Read as |
| --- | --- |
| `f(x y)` | `(f x y)` |
| `f(. rest)` | `(f . rest)` |
| `x[i]` | `($bracket-apply$ x i)` |
| `f{a + b}` | `(f (+ a b))` |
| `f{}` / `f{()}` | `(f)` / `(f ())` |
| `f(x)[i]` | `($bracket-apply$ (f x) i)` |

These are datum transformations, not an operator-precedence parser. Import `(npl infix)` for the default `$bracket-apply$` indexing behavior and a `$nfx$` handler that reports mixed infix as an error. You can define your own bindings instead.

## Built-in directives

Use `#!name` or `#!(name args ...)`. For example, `#!(curly-infix)` is equivalent to `#!curly-infix`. Names are case-insensitive; a directive is not a language selector. Its effect starts at its position in that input: runtime settings belong to a port, and compiler settings belong to the source input being lexed.

| Enable | Disable | Effect |
| --- | --- | --- |
| `#!fold-case` | `#!no-fold-case` | Fold unescaped identifier and character names. |
| `#!colon-keyword` or `#!srfi-88` | `#!no-colon-keyword` | Recognize trailing-colon keywords; `#:name` does not need this. |
| `#!curly-infix` or `#!(curly-infix neoteric)` | `#!no-curly-infix` or `#!(curly-infix no-neoteric)` | Toggle adjacency outside braces. Braces and their local adjacency stay enabled. |

An OS shebang such as `#!/usr/bin/env npli` is separate from these directives. The `npli` script entry point handles an initial shebang; do not put that line in a file intended to be read directly by `read` or compiled directly by `nplc`.

## Add a reader at runtime

A readtable scopes reader macros to a call or dynamic extent. A character callback receives `(port ch)` after the trigger has been consumed. A dispatch callback receives `(port ch)` after both `#` and the dispatch character have been consumed. Returning `(reader-skip)` requests that the reader continue to the next datum.

```scheme
(import (scheme base) (scheme read) (scheme write) (npl reader))

(define rt (make-readtable))
(set-macro-character! rt #\@ (lambda (port ch) (list 'tag (read port))))
(set-dispatch-macro-character! rt #\j (lambda (port ch) (list 'data (read port))))
(write (read-with-readtable rt (open-input-string "@42"))) ; (tag 42)
(newline)
(write (read-with-readtable rt (open-input-string "#j42"))) ; (data 42)
(newline)
```

Use `get-macro-character` / `remove-macro-character!` and their `get-dispatch-macro-character` / `remove-dispatch-macro-character!` counterparts to inspect and remove entries. `copy-readtable` copies the entries, retaining the same callback procedures. `with-readtable` dynamically binds the table while its thunk runs; `current-readtable` gets or sets the current table. `#f` selects the built-in streaming reader without readtable overrides.

For a full override, pass a `(lambda (port) ...)` to `set-readtable-reader!`. Use `(with-readtable #f (lambda () (read port)))` to delegate without calling the override recursively. `readtable-reader` retrieves the override and passing `#f` to the setter clears it.

## Add a runtime directive

`register-reader-directive!` takes a symbol or string and a handler of `(state port args)`. The reader consumes the directive and parses the arguments before calling the handler. Return a datum to make the directive produce that value, or return `(reader-skip)` to consume it without producing a datum. Use the `reader-state-...?` and `reader-state-...-set!` procedures for built-in settings, and `reader-state-ref` / `reader-state-set!` for extension state. `port-reader-state` gets a port's state.

```scheme
(import (scheme base) (scheme read) (scheme write) (npl reader))

(define-reader-directive (tag state port args)
  (cons 'tag args))
(write (read (open-input-string "#!(tag 42)"))) ; (tag 42)
(newline)
(unregister-reader-directive! 'tag)
```

The registry is process-wide. Use a distinct name, or save the previous handler with `reader-directive-ref` and restore it during cleanup; `reader-directives` lists the registered names. Register extensions before consuming input. Keep custom syntax in data read by the streaming reader rather than placing it directly in an `nplc` compilation unit.
