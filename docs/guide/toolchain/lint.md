# Check source with npl lint

Run `npl lint` from a package root to check the project, or give it a path to narrow the investigation. Lint reports issues without rewriting files.

```sh
npl lint src
npl lint --no-config src/main.scm
npl lint --output json .
```

The first command checks source under `src`. The second isolates a single file with defaults, which helps distinguish a source issue from a project rule. The third produces JSON for tooling. The exit status is `0` for no diagnostics, `1` when diagnostics were emitted, or `2` for usage, configuration, or I/O errors.

## Set a project rule

Save `.npl-lint.scm` at the package root to enable syntax checks and customize functional limits. The file is read as data, not evaluated.

```scheme
((exclude "generated")
 (rules
   (style/line-length (max-length 90))
   (style/import-sort (enabled #t))))
```

If a long line is intentional, limit the exemption to the relevant rule and line with `; npl-lint-disable-next-line style/line-length`. Unknown rules are errors; do not disable a whole category to hide one report. Use [Rainbow](rainbow.md) for a missing closing delimiter and [Tests](testing.md) for behavioral correctness.
