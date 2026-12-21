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
