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
