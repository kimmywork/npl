# Procedure representations and application paths

A public procedure check is not the same as a check made after dispatch. In `runtime/value.c`, `npl_procedure_p` accepts `BOX_CLOSURE`, `BOX_PARAMETER`, and `BOX_CONTINUATION`. It does not accept `BOX_PROMISE` or the internal `BOX_CONTINUATION_SEGMENT`.

## Runtime dispatch

| Path | Parameter | Continuation and segment | Promise | Final check |
| --- | --- | --- | --- | --- |
| `npl_tail_request_closure` | Dispatch parameter | Unwrap continuation, adopt segment closure | Force internally | Closure tag after normalization |
| `npl_apply` | Dispatch parameter | Unwrap continuation, adopt segment closure | Not accepted as a procedure | Closure tag after normalization |
| `npl_apply_sync` | Use synchronous CPS entry | Use synchronous CPS entry (segments admitted separately) | Not accepted as a procedure | Public procedure predicate, with explicit internal segment allowance |

The synchronous path lets runtime code consume the result immediately. For example, `runtime/hashtable.c` uses it for a custom hash or equivalence procedure. Plain closures use the direct synchronous entry; the other callable representations pass through the CPS trampoline, with a return continuation that hands the result back to C.

## Place a guard before or after dispatch deliberately

Before storing a thunk, converter, handler, or multiple-values consumer for later invocation, use the semantic procedure predicate. Otherwise a parameter or continuation can be rejected despite satisfying `procedure?`. After the dispatch chain has handled those variants, use the closure-tag check before casting to `NplClosure *`. Widening that last check would make the cast unsafe.

The structural rule in `tools/ast-grep/rules/c/c-no-closure-tag-for-procedure-check.yml` catches a common regression. Test both acceptance of a non-closure procedure and rejection of an actual non-procedure if you change the dispatch path. See [Runtime models](architecture.md) for the tagged value layout.

## Runtime acceptance by call path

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
- `primitive-errors.scm` asserts `"application: not a procedure"` for applying
  a non-procedure. All three application paths (`npl_tail_request_closure`,
  `npl_apply`, and `npl_apply_sync`) now accept every procedure representation
  and report `"application: not a procedure"` uniformly.
