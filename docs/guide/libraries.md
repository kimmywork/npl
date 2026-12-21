# Write and import a library

A program runs its top-level forms. A library instead names a reusable set of bindings, declares its own imports, and exports only what clients should use. Importing a library does not make its private helpers available to the importer.

## Make a reusable library

```sh
npl init --lib greetings
cd greetings
```

Replace the generated `lib/greetings.sld` with:

```scheme
(define-library (greetings)
  (export greeting)
  (import (scheme base))
  (begin
    (define (greeting name)
      (string-append "Hello, " name "!"))))
```

Start `npl repl` from the package root and enter:

```scheme
(import (prefix (greetings) greet:))
(greet:greeting "NPL")
;; => "Hello, NPL!"
```

`prefix` changes only the local binding name; the export remains `greeting`. Use `only` to select a few bindings, `except` to exclude them, or `rename` to change individual names. Apply these import sets when two libraries export a name you want to distinguish.

## Decide what to depend on

- Use `(scheme ...)` for standard R7RS-small libraries such as `(scheme base)` and `(scheme write)`.
- Use `(npl ...)` for NPL's own library names. Some have `(srfi N)` aliases; see the [implemented SRFIs](../reference/srfis.md) before assuming another implementation exposes the same API.
- Declare project libraries and dependencies in [`package.meta`](native-packages.md). If a project import works with `npl repl` but fails in plain `npli`, check the project mapping before changing the import.

## Separate the interface, source, and client

Extend the project above with a new `lib/greeting-format.scm` file next to the library declaration:

```scheme
(define (greeting name)
  (string-append greeting-prefix name "!"))
```

Change `lib/greetings.sld` to include it and export the public name only:

```scheme
(define-library (greetings)
  (export (rename greeting hello))
  (import (scheme base))
  (begin (define greeting-prefix "Hello, "))
  (include "greeting-format.scm"))
```

`include` is relative to the library declaration, not to the shell's working directory. `greeting-prefix` and the old name `greeting` stay private. In another source file or the project REPL, choose one of the exported bindings and rename it for that client:

```scheme
(import (scheme base) (scheme write)
        (rename (only (greetings) hello) (hello say-hello)))
(display (say-hello "NPL"))
(newline)
;; Hello, NPL!
```

The inner `only` chooses the public export, then `rename` changes the name private to this importer. A procedure and an exported macro both follow the library's binding identity; see [Macros](macros.md) for why a macro may depend on private helpers in its defining library. Use `include-library-declarations` only when the included file itself contains library declarations such as imports or exports, not a series of procedure definitions.

Library initialization is not a request handler. Keep expensive I/O and mutable singleton initialization deliberate. Export a constructor or initialization procedure if different clients need different state. When imports form a cycle, move shared types or pure helpers to a lower library rather than relying on load order.
