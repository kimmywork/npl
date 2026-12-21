# Generate library API documentation

Use `npl doc` to see what a Scheme library makes public, whether or not its source has documentation comments. The command produces a standalone HTML library index, a symbol glossary, and one page for each library. It does not import the libraries, execute initializers or examples, expand macros, build native dependencies, or fetch packages.

## Generate a package reference

Run the command from a package with a schema-3 `package.meta`:

```sh
npl doc
npl doc --output public/api
npl --manifest ./packages/demo/package.meta doc -o ./site/api
```

By default, the index is at `build/api/index.html` under the package root. An explicit output path is relative to the shell's working directory. Serve or publish the whole output directory so its relative links work. Use a fresh directory for release builds: regenerating replaces the index and matching pages, but does not delete old pages for libraries no longer listed.

Only the libraries advertised in the manifest get pages. Private libraries, tools, tests, and dependencies do not get pages. For a re-export, the generator can follow libraries from the same package and imports from the installed NPL standard library (or `NPL_STDLIB_ROOT`). If it cannot find the binding in those sources, it still lists the export.

For NPL itself, run:

```sh
build/bin/npl doc --stdlib lib -o docs/.vitepress/dist/api
```

The GitHub Pages build runs this after VitePress, so the published `/api/index.html` and library pages are part of the same site artifact.

## Document a definition

NPL adopts the `;;>` literate comment prefix and a subset of the Scribble commands used by [Chibi Scheme](https://github.com/ashinn/chibi-scheme/blob/5bdf41e26af544b7dbc19f139646996200130bb2/lib/chibi/optional.scm). Put a contiguous block of `;;>` lines immediately before the definition, on their own lines. Use a bare `;;>` for a paragraph break. A block before `define-library` documents the library itself. The same rules apply to definitions in files brought in with `include`, `include-ci`, or `include-library-declarations`.

```scheme
;;> Repeat a value a fixed number of times.
(define-library (demo repeat)
  (export repeat)
  (import (scheme base) (scheme case-lambda))
  (begin
    ;;> Return a fresh list containing \var{value} exactly \var{count} times.
    ;;> Omit \var{count} to return a one-element list.
    ;;> \type{(T [exact-nonnegative-integer]) -> (list-of T)}
    ;;>
    ;;> \example{
    ;;> (repeat 'hello 3) ; => (hello hello hello)
    ;;> }
    (define repeat
      (case-lambda
        ((value) (list value))
        ((value count) (make-list count value))))))
```

- **Inline text**: Use `\scheme{...}` or `\code{...}` for literal code, `\var{...}` for parameter names, and `\emph{...}` for emphasis.
- **Symbol links**: Write `\ref{let}` or `\ref{scheme/base#let}`. An unqualified reference tries the current library's public exports first, then links only if exactly one generated library exports that name. Qualify a reference with slash-separated library components to disambiguate it. `\scheme{let}` also links when the whole inline snippet resolves to a symbol; `\code{let}` is always literal. Ambiguous, unavailable and misspelled references remain code text, and examples are never auto-linked.
- **Code blocks**: Use `\schemeblock{...}` or `\example{...}`. Keep the `;;>` prefix on each line. These blocks are displayed verbatim, not executed.
- **Explicit signatures**: Put each `\signature{...}`, `\procedure{...}`, or `\macro{...}` on its own comment line. For the documented name these replace the inferred signatures; list all supported forms. To document an interface whose definition the scanner cannot see, put the block above a standalone single-symbol `(export name)` declaration. For renamed bindings, use a block on the public export or let NPL render the source-derived signatures with the public name; NPL does not rewrite free-form annotations.
- **Types**: Put each `\type{...}` annotation on its own line. Types and explicit signatures are documentation, not checked by the compiler. If you annotate a record declaration, use prose for shared semantics rather than signatures or types that only apply to one member.
- **Unsupported markup**: NPL does not implement full Scribble. Unsupported commands and HTML are rendered as text rather than interpreted.

### Document a runtime binding or add a rationale

Put a document-only block immediately above an empty `(begin)`. Use one `\binding{public-name}` to augment an existing export, or one `\section{Heading}` to add library-level prose before the API entries. A block can live directly in the library or in an `include-library-declarations` file. No macro or import is needed: the comments have no runtime effect and the empty declaration introduces no binding.

```scheme
;;> \section{Why two binding forms?}
;;> See \ref{scheme/base#let} for parallel bindings.
(begin)

;;> \binding{native-size}
;;> \procedure{(native-size buffer)}
;;> Return the byte count of \var{buffer}.
;;> \example{
;;> (native-size #u8(1 2 3)) ; => 3
;;> }
(begin)
```

In this example, the library must already export `native-size`. Use its public name even if it is renamed. Only one supplemental block is allowed per export. Explicit signatures in that block replace the inferred or definition-comment signatures, so include every supported form. Its prose and examples supplement the existing comments. A rationale has no symbol entry, and neither kind of block generates a definition-source snippet.

## Read the generated pages

Open the **Symbol glossary** from the index or any library page. It sorts by symbol, then by library for names shared by several libraries. Search by symbol, library, or both, or use the library page's filter to jump to one of that library's exports. With JavaScript disabled, the full lists and navigation links still work.

Each library page lists every declared export, including uncommented exports and public renames. Ordinary procedures preserve their formals, including rest arguments. A `case-lambda` gets one signature for each clause. `syntax-rules` and direct `syntax-case` transformers list their patterns separately. Public members of a recognized `define-record-type` share a record section: the type, constructor, predicate, accessors and mutators are listed together without exposing private members.

C bindings show the types supplied by `define-c-primitive` or `define-c-function`, and C struct descriptors show the field declarations. Scheme procedures are not generally typed. The generator can recover definition headers from some simple local `syntax-rules` templates, but does not expand arbitrary defining macros or infer callable signatures from runtime values. Such exports are still included, with an explicit notice when a definition or signature is unavailable.

All `cond-expand` branches are scanned, including non-host branches. A conditional signature is not a promise that the symbol will exist on every platform; inspect its clause and the library source before relying on it.

Open **Definition source** to read the original Scheme text without leaving the API page. Record members share the record declaration. A re-export can show its defining library's source, and a macro-generated binding can show the defining macro call. Built-in runtime primitives with no Scheme definition do not have a source block.
