# Test a package and read coverage

Start with a test that asserts behavior. Then use coverage to see which lines and branches the test actually executed. Coverage is not a substitute for checking the result.

## Add a package test

Start with `npl init --lib readings` and enter the generated directory. Replace the generated `lib/readings.sld` so the branches live in a library that coverage can inventory:

```scheme
(define-library (readings)
  (export reading-label)
  (import (scheme base))
  (begin
    (define (reading-label value)
      (if (< value 0) 'below-zero 'normal))))
```

Insert `(tests "tests/reading-test.scm")` as a top-level field inside the existing `(package ...)` form in `package.meta`. Create the directory `tests` and save this file as `tests/reading-test.scm`:

```scheme
(import (scheme base) (npl test) (readings))

(test-begin "readings")
(test-equal "negative" 'below-zero (reading-label -1))
(test-equal "zero" 'normal (reading-label 0))
(test-end "readings")
(finish-tests "readings")
```

Run `npl test`. It runs the files declared in the manifest and also discovers matching test filenames in test directories. `finish-tests` makes failed assertions produce a failing exit status.

## Compare interpreted and native coverage

```sh
mkdir -p coverage
npl test --coverage --backend npli --coverage-out coverage/interpreted.nplprofraw
npl test --coverage --backend nplc --coverage-out coverage/native.nplprofraw
npl coverage merge coverage/interpreted.nplprofraw coverage/native.nplprofraw -o coverage/merged.nplprofraw
npl coverage report coverage/merged.nplprofraw --format text --out coverage/summary.txt
```

Read the separate line, branch, and condition counts. Remove the zero case and repeat the workflow to see the uncovered branch. Keep raw profiles from the same source revision; a mismatched fingerprint normally makes merge fail. Use `--format lcov` for line and branch viewers and `--format json` for independent condition counts in tooling. If you also want to enforce a floor in CI, add a flag such as `--min-line 80` to the report command; a missed floor exits `3`.

`--source-dir` changes which library files count toward the inventory, including files tests never loaded. `.nplcovignore` and `--ignore` can exclude generated code. For NPL's own test suites and aggregate CI gate, see [Testing and CI](../../reference/testing.md).
