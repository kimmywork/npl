# Extending NPL

This is the maintainer path for changing NPL itself. To publish an application library or external C binding, follow [Packages](../guide/native-packages.md) or [C FFI](../guide/ffi.md) instead. Most packages should not require a toolchain change.

## Take a feature from contract to PR

1. **Define the boundary.** State the public library or syntax, example input and output, malformed inputs, and portability or compatibility limits. Check existing libraries and tests before adding a new facility.
2. **Choose the lowest sufficient layer.** Start in NPL. Move only OS operations or runtime mechanisms that cannot be expressed there into C. Shared language semantics belong in the shared frontend, not in two backend-specific implementations.
3. **Write a discriminating test.** Assert a result or failure that the old implementation does not satisfy. For changes visible to both `nplc` and `npli`, add a shared fixture or differential check. Use a scoped property test for invariants.
4. **Wire exports and dependencies.** Keep library imports acyclic and within the existing layering. Update the [SRFI inventory](srfis.md) or [compatibility report](r7rs-conformance.md) if the public contract changes.
5. **Verify and review.** Run the [relevant suites](testing.md) and `./tools/ast-grep/lint.sh` for Scheme/C edits. Run the [seed relay](bootstrap.md) when appropriate. Include the commands, outcomes, and known limits in the PR.

## In-tree library or SRFI alias

Put the implementation in `lib/npl/` and declare a focused `.sld` export list. Standard Scheme libraries live in `lib/scheme/`; keep low-level runtime primitives and shared frontend support below user-facing packages. An `(srfi N)` compatibility library should re-export from the owning library rather than duplicate definitions. Import narrower dependencies on lower layers; avoid making a bootstrap or base library depend on a higher-level package. Run the library metadata checks to confirm export origins and dependency direction.

- **Resolution**: The CLI supplies `NPL_PROJECT_MAP` from the manifest and lock. Outside that map, the standard-library names resolve relative to the SDK's library root. The path key must match the in-tree `define-library` name; keep helpers in sibling files included by the library.
- **Dependency direction**: Runtime primitives import nothing. Standard libraries may use core helpers, not application extensions. Extensions may use lower-level extensions without cycles. SRFI wrappers are leaves; no owning library should depend on its alias. Check the exceptions and actual dependency graph with the library metadata suite rather than classifying a library by its directory alone.
- **Binding identity**: Where two libraries intentionally expose the same binding, re-export the original. Defining a new procedure with the same name and behavior does not make it the same import.

## Runtime primitive or native package

A library-local `define-c-primitive` binds one C symbol taking and returning `NplVal`. The annotations describe the ABI; the C code must validate inputs itself and signal catchable Scheme errors. Add a shared primitive-table entry only for a core binding that genuinely needs it. In-tree native packages integrate through `lib/CMakeLists.txt` and a library `native-package` declaration; follow the existing linked or shared package pattern. Keep C99 for runtime C and avoid embedding a second runtime in a native extension.

- **Ownership**: Account for acquiring, publishing, and releasing every non-GC resource, including error paths. A pointer box does not own its target.
- **GC**: Register managed values held outside scanned roots, use the write barrier for stores that can create older-to-younger edges, and restore root/cleanup counts on a nonlocal recovery path. Normal-return unrooting is not sufficient if a raise jumps over it.
- **Errors**: Reject bad arguments with a catchable error; do not exit, silently stub unsupported behavior, or ignore flags. Assert negative cases as well as valid inputs.
- **Control flow**: A plain synchronous FFI call is not a general C-to-Scheme callback mechanism. Use the existing runtime call paths with their [dispatch contracts](procedure-representations.md) for internal integrations.

## Derived syntax or changes to the runtime model

Prefer a library macro if importing it is sufficient. For an import-free form, trace `lib/scheme/internal/frontend/` and the evaluator/compiler consumers. Preserve binding identities and source diagnostics, cover invalid syntax, and document any R7RS differences. If a data layout changes, check the GC scanner and generated tag constants, and evaluate whether the existing pinned SSA can still link against the runtime before changing it.

See [Architecture](architecture.md) for entry points, [Native ABI and ownership](native-abi.md) for the boundary contract, and [Debugging](diagnostics.md) if only one execution path reproduces your failure.
