# Find a missing closing delimiter

`npl rainbow` points to unmatched brackets and parentheses. When the parser reports a problem near the end of a file, Rainbow can identify the opener and show a likely insertion point.

## Preview, then apply

Save a scratch file called `defs.scm` containing:

```scheme
(define (add-one x)
  (+ x 1)
```

```sh
npl rainbow --fix-preview defs.scm
npl rainbow --fix defs.scm
npl rainbow --color never defs.scm
```

The preview proposes closing the definition without changing the file. The second command applies the fix; Rainbow verifies balance before writing. Review the diff, since lexically balanced code can still have the wrong meaning. The final command should exit `0`. Exit `1` means imbalance remains, and `2` indicates a usage or I/O error. Use `--output json` for machine-readable diagnostics.
