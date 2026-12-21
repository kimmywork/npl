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

## Test an invariant, not just one input

An example test protects a case you can name. A property checks that the rule holds over a generated range of inputs. Use both; the property below checks numeric parsing and printing, and a separate assertion gives a specific regression if zero ever goes wrong.

```scheme doc-run
(import (scheme base) (npl test) (npl test property))

(test-begin "integer-text")
(test-equal "zero" 0 (string->number "0"))
(test-property
  (lambda (n) (= n (string->number (number->string n))))
  (list (exact-integer-generator))
  100)
(test-end "integer-text")
(finish-tests "integer-text")
```

The property counts as one assertion, not 100. Use `property-seed` to replay a failure and retain the failing input as a fixed case. If the input generator never supplies a particular shape, passing the property does not establish that the shape works. Test error categories with `guard` when the condition matters more than whether an arbitrary error was raised.

## Read a coverage gap before adding a test

Line probes say which source sites ran. A conditional can sit on a hit line even when only one branch ran. A condition count is a separate observation of a predicate, useful when short-circuiting means a later operand was never reached. In the readings example, the missing branch is not a reason to call the same negative input twice; choose an input that actually reaches the normal path. For a short-circuit expression, separately exercise cases where an earlier term prevents evaluation and cases where it permits the later term to run.

Run coverage from the same directory and source revision when comparing backends. Name an output file per run or use `%p` in `NPL_PROFILE_OUT` for standalone processes. Report still writes the outputs when a threshold fails, allowing CI to attach the evidence. Distinguish a missing map (the source was not instrumented) from a mapped line with no hits; the former cannot be fixed merely by repeating the same test.
