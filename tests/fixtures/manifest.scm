; R7RS and extension fixtures run by tools/run-tests.scm.  Paths are relative
; to tests/fixtures; adding a fixture here is the only list to update.
(fixtures
  "integer-arithmetic" "rational-arithmetic" "radix-exact"
  "complex-rectangular" "exact-numeric-utilities" "inexact-math"
  "mixed-numeric-utilities" "mutable-bindings" "named-let" "char-basics"
  "symbols" "procedure-values" "apply" "lists" "vectors" "strings"
  "definition-macros" "syntax-case" "syntax-case-npl" "ffi-memory"
  "native-packages" "native-zlib" "unix" "time"
  "thread" "thread-sync" "thread-virtual" "thread-srfi226" "web-data" "wave1-3-stdlib" "wave4-stdlib"
  "atomic" "control"
  "control-parameters" "control-marks" "control-parameter-kinds"
  "control-fluids" "records-errors"
  "primitive-errors" "port-parameters" "text-io-time" "r5rs"
  "unicode-strings" "unicode-char" "dynamic-extent" "datum-labels" "reader-brackets"
  "cyclic-data" "numeric-alias-paths" "unspecified-values"
  "self-tail-calls" "closure-captures" "named-loops" "direct-calls"
  "direct-lambdas" "literal-mutation" "records" "record-extensions"
  "hash-tables" "match" "match-extensions" "array-prototypes"
  "exact-expt-scale" "srfi-core" "srfi-i2-i3"
  "reader-directives" "reader-directives-parameterized"
  "reader-directive-midfile" "reader-fold-case"
  "keyword-arguments" "procedure-names" "lambda-star-imports"
  "lambda-star-rename" "lambda-star-except" "lambda-star-prefix")
