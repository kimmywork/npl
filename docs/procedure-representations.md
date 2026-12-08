# Procedure representations and the application paths

A record of which `NplVal` box tags count as a procedure, and which application
path accepts which of them. This exists because the acceptance set and the
error message of a guard must agree: a guard that reports "not a procedure"
while testing only `BOX_CLOSURE` rejects parameter objects and continuations,
which `npl_procedure_p` considers procedures.

## What counts as a procedure

`runtime/value.c` (`npl_procedure_p`):

```c
/* Closures (including continuations) and parameter objects are procedures;
 * promises are callable internally by force but are not procedures. */
return tag == BOX_CLOSURE || tag == BOX_PARAMETER ||
               tag == BOX_CONTINUATION
           ? npl_true() : npl_false();
```

So a procedure is `BOX_CLOSURE`, `BOX_PARAMETER` or `BOX_CONTINUATION`.
`BOX_CONTINUATION_SEGMENT` and `BOX_PROMISE` are callable but are not
procedures; the application paths unwrap or force them before the procedure
check.

## Per-path acceptance

| Path | Continuation | Continuation segment | Promise | Parameter | Final guard |
|---|---|---|---|---|---|
| `npl_tail_request_closure` | unwrapped in a loop to `->procedure` | `segment->closure` adopted | `npl_force` | `npl_parameter_dispatch` | `BOX_CLOSURE` |
| `npl_apply` | unwrapped in a loop to `->procedure` | `segment->closure` adopted | — | `npl_parameter_dispatch` | `BOX_CLOSURE` |
| `npl_apply_sync` | via `sync_apply_entry` → `npl_tail_request_closure` | via `sync_apply_entry` → `npl_tail_request_closure` | — | via `sync_apply_entry` → `npl_tail_request_closure` | `npl_procedure_p` / `BOX_CONTINUATION_SEGMENT` |

### `npl_tail_request_closure` and `npl_apply`

Both handle every non-closure representation *above* the final guard, so only a
closure can legitimately reach it and `tag != BOX_CLOSURE` is the correct last
stage. These guards must **not** be widened to `npl_procedure_p`: the code after
them casts to `NplClosure *`, so letting a raw `BOX_CONTINUATION` through would
type-confuse a continuation as a closure. The reported message
`"application: not a procedure"` is accurate, because every non-procedure has
already been rejected by the time it is raised.

### `npl_apply_sync`

`npl_apply_sync` must return a value synchronously — `runtime/hashtable.c` uses
it for a user-supplied `table->hash` (1 argument) and `table->equivalence`
(2 arguments). `npl_call_sync` already creates a `sync_return` continuation and
runs a full CPS trampoline, so:

- Closures take the direct fast path (`npl_call_sync(closure->function, ...)`).
- Non-closure procedures (`BOX_PARAMETER`, `BOX_CONTINUATION`) and
  `BOX_CONTINUATION_SEGMENT` dispatch through `sync_apply_entry`, which
  delegates to `npl_tail_request_closure` with `sync_return` as the trailing
  continuation. That handles `npl_parameter_dispatch` (including CPS
  `parameter_convert`), continuation unwrapping, and segment adoption
  uniformly.
- Non-procedures are rejected upfront with `"application: not a procedure"`.

## Guard rule

`tools/ast-grep/rules/c/c-no-closure-tag-for-procedure-check.yml` flags a
`BOX_CLOSURE` guard whose error message claims a procedure check. It does not
fire when the enclosing function already references `BOX_PARAMETER` or
`BOX_CONTINUATION`, because such a function has a dispatch chain above the guard
and the closure test is then the correct final stage.

Guards that must accept every procedure representation use
`npl_is_false(npl_procedure_p(x))`:

- `npl_values_dispatch` (`call-with-values` consumer)
- `make_delayed_promise` (`delay` / `make-promise` thunk)
- `npl_handler_push` (`with-exception-handler` handler)
- `npl_wind_push` (`dynamic-wind` before and after)
- `npl_make_parameter_kind` (`make-parameter` converter)

Each stores the procedure and later invokes it through
`npl_tail_request_closure`, which dispatches parameters, so widening the guard
is safe.

## History

- PR #14 review: a parameter object passed as a `make-parameter` converter was
  invoked successfully by the Scheme wrapper but rejected by the
  `BOX_CLOSURE`-only guard, even though SRFI 226 requires a procedure rather
  than a closure. The same defect class was present in five more guards.
- `primitive-errors.npl` asserts `"application: not a procedure"` for applying
  a non-procedure. All three application paths (`npl_tail_request_closure`,
  `npl_apply`, and `npl_apply_sync`) now accept every procedure representation
  and report `"application: not a procedure"` uniformly.
