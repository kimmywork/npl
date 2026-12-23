# Native ABI and ownership

The [FFI guide](../guide/ffi.md) shows how to call a C function. This page documents the contract to preserve when adding a native package, changing generated stubs, or working on the runtime boundary.

## Binding kinds

| Declaration | C ABI | Who checks arguments |
| --- | --- | --- |
| `define-c-primitive` | Fixed arity; arguments and return are `NplVal`. Multiple results can be represented with `npl_make_values` and a `values` result annotation. | C validates values; the declared kinds are not sufficient checks. |
| `define-c-function` | Plain C signature, called via generated `npl_cfn_*` wrappers. | The stub converts and validates foreign argument types. |
| `native-procedure` | Fixed arity `NplVal` function resolved from a loaded shared library. | The library owns its ABI and argument checks. |

Supported typed scalar forms include `int`, `long`, `int64`, `size_t`, `double`, `bool`, `string`, and `pointer`. `void` is result-only. `pointer-out` supplies a C output slot and adds the pointer to the returned values; check the status before consuming it. `struct:name` passes a pointer to a matching live view, not a by-value C struct. Variadic C functions and callbacks are not part of this interface. The evaluator's direct foreign entry has a limit of eight arguments.

For unresolved symbols in native output, check the link flags and library order. For an evaluator error naming `npl_cfn_*`, check that the shared stub was regenerated and loaded with `npli -l`. A loader error is different from a missing exported entry point: verify the dependent library paths first.

## Lifetime and ownership

| Value | Owner and lifetime |
| --- | --- |
| Typed string argument | Temporary UTF-8 argument storage; copy in C if retained. A string result is copied into Scheme; C retains ownership of its allocation. |
| Foreign pointer | The box records an address. The collector does not release external resources. Use the resource's C release operation. |
| `foreign-alloc` block | The allocation owner releases it with `foreign-free`. Views from `pointer+offset` or `c-array` do not independently own that block. Do not retain or use views after release. |
| C struct view | `make-c-struct` allocates; `free-c-struct` releases it. Layout descriptors come from `c-struct-layouts.meta` or a host C layout probe. |
| `NplVal` stored beyond a call | Keep it in a registered GC root or a traced managed object; use the write barrier for managed mutations as required. Foreign scalar memory is not GC-scanned. |

`with-resource` calls the release procedure once when the dynamic body exits. It neither reacquires the resource nor makes an old pointer valid if a continuation re-enters the scope. Native error recovery must independently restore the pre-call root and cleanup state when unwinding skips C locals.

For managed values retained across allocations or callbacks in C, put the value in an exact root slot or an `NplHandle` created inside `NPL_HANDLE_SCOPE`, and reload it after the call. A young pair may move even if its Scheme value is unchanged. The handle is valid only inside its owning scope. The runtime restores both the handle count and the surviving scope on nonlocal exits. Use the status-returning callback API if the caller still needs to release native resources; C cleanup attributes alone do not run across a Scheme `longjmp`. Captured stacks and unregistered native frames still require conservative scanning.

## Error propagation and status-code primitives

Runtime primitives implement a non-`longjmp` status-code entry point so compiler fast paths (`lib/npl/compiler/backend/inline*.scm`), the ORGASM VM (`runtime/orgasm_vm.c`), custom port callbacks (`runtime/port_custom.c`), and reentrant FFI boundaries (`npl_apply_sync_status`) propagate errors without skipping C epilogues:

```c
int npl_<op>_status(..., NplVal *out);
```

- **Success (`0`)**: writes the resulting `NplVal` (or typed out-parameter) to `*out`.
- **Error (`1`)**: writes a catchable R7RS `npl-error-object` record (or SRFI 18 exception record where applicable) to `*out` and returns without calling `longjmp`.
- **Mandatory cleanup order before returning non-zero**:
  1. Unroot all local GC roots (`npl_gc_unroot`) in LIFO order.
  2. Free temporary C allocations (`free`) and pop any `npl_cleanup_push` frames (`npl_cleanup_pop`).
  3. Release all held locks (`npl_shared_unlock`, `npl_sched_lock_leave`, `npl_vthread_sched_unlock`).

Some `NplVal npl_<op>(...)` entry points are wrappers over `*_status` for direct C callers or for the locked bootstrap seed. Extension entry points may use `npl_primitive_error` to raise through the native boundary if they have no status contract. This is a nonlocal exit: register temporary resources for cleanup before calling it. It is not a reader API; the old C reader entry points have been removed. The runtime also uses nonlocal exits internally for synchronous callback unwinding, root prompt completion, and thread termination.

`npl_read_file_status(path, &out)` and `npl_make_temporary_directory_status(&out)` use the same zero-success, nonzero-error convention. File-open/read failures and directory-creation failures return file error records, while an invalid path value produces an argument error. On successful directory creation the caller owns the directory and is responsible for removing it.

## SDK and linkage

The install prefix contains `bin/{npl,nplc,npli}`, `libexec/npl/qbe`, `include/npl/npl.h`, `share/npl/lib/`, and static/shared runtimes under `lib/npl/`. Native package artifacts and `native.meta` live in `lib/npl/native/`. The runtime and any extensions in a process must agree on one ABI and a single heap.

- **Linked in-tree packages**: `nplc` normally links imported packages statically; `--native=shared` selects shared mode. The evaluator links core native packages against the shared runtime.
- **Dynamically loaded packages**: Search `NPL_NATIVE_PATH` before the SDK layout. Do not link a private runtime archive into the shared object. For generated struct layouts, `NPL_C_STRUCT_LAYOUTS` can add cache files without replacing the installed core cache.
- **Verification**: Cover the native link and evaluator load paths, and include a bad argument and a lifetime/error-path case. Start from the fixtures in `src/compiler/tests/c-extension/` and the [test layers](testing.md#test-layers).
