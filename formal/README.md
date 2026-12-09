# npl-formal

Lean 4 model of the NPL core fragment shared by the compiler
(`src/compiler/frontend/forms.scm`) and the evaluator
(`lib/scheme/internal/evaluator-compile.scm`).

The package is pinned to Lean 4.36.0, the toolchain already installed under
`$HOME/.elan`:

```bash
export PATH="$HOME/.elan/bin:$PATH"
cd formal
lake build
```

`lake build` checks the lexical fragment, the later passes below, and the
kernel. The kernel compares those Lean functions with the last witness
printed by `build/bin/npli`. Refresh it with `formal/kernel/refresh.sh`
before `lake build`. The build itself does not run `npli` or `nplc`.
`formal/NplFormal/Kernel/Observed.lean` is generated. Editing it to match
a wrong model hides a disagreement.

* `Expr` — literals, variables, `lambda`, application, `if`, `begin`, `let`, `set!`
* `Form` — `quote`, `let*` expanded by `core-expand-letstar`, internal
  definitions elaborated to `letrec*`
* `Pipeline` — `letrec` / `letrec*`, top-level `define`, primitives,
  `values` / `call-with-values`, continuation marks (tags 225 and 227)
* `Cps` — a user call receives a continuation, `+` does not, a tail call
  reuses the current continuation, a non-tail test gets a fresh one
* `Qbe` — `const`, `add`, `jnz`, and `ret` for that first-order `if`.
  A lambda is rejected. Closure layout and the C runtime are not claimed.
* `Hygiene` — `syntax-rules` clauses in order: literal identifiers by
  binding, `_`, constants, improper tails, vectors, and strings.
  Ellipsis is rejected. Transcription marks and the definition-site
  alias layer follow `clone-template` and `alias-value-environment`.
* `Kernel` — npli's printed values, unspecified results, and three exact
  error texts, checked against the model. `(begin (values 1 2) 0)` is
  recorded as a disagreement: npli returns 0, the model rejects it.
  Ellipsis and QBE instruction text are outside this witness.
