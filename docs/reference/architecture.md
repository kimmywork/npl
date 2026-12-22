# Architecture and runtime models

NPL uses one frontend contract but two execution backends. Identify the boundary a change affects before choosing a test: datum handling and binding should agree across backends, but representation and performance may differ.

## From source to execution

| Stage | Native (`nplc`) | Evaluated (`npli` / `eval`) |
| --- | --- | --- |
| Read and expand | Shared frontend resolves imports, binding identities, and hygienic expansion. | The streaming reader handles port datums; evaluator compilation shares core expansion and library resolution. |
| Lower | Compiler control conversion and MIR represent the normalized program. | The evaluator compiles expanded forms to ORGASM bytecode chunks. |
| Execute | Backend emits QBE SSA; QBE and the host linker produce machine code linked with the runtime. | The ORGASM VM runs bytecode using the same runtime value model. |

QBE is the native code backend, not a portable interchange format for NPL's runtime objects. Use `nplc --emit=mir` to inspect Scheme lowering, `nplc --emit=ssa` to inspect the QBE input, and the [Native ABI reference](native-abi.md) for C layouts and GC ownership at that boundary. The evaluator's bytecode is a separate execution path; a native codegen change should be checked against evaluator behavior where applicable.
| Load dependencies | Whole-program compilation or separately compiled `.nplm` interfaces and `.o` objects. | A session resolves source libraries and may cache eligible bytecode chunks. |

Start in `src/compiler/main.scm`, `src/repl/main.scm`, or `apps/npl/main.scm` for entry points; see [Shared reader and frontend](frontend-convergence.md) for what is reused. Compiler implementation libraries live under `lib/npl/compiler/` (`control`, `mir`, `backend`, `driver`).

## Values, heap, and control

- **Tagged values**: `NplVal` is a machine word. Fixnums and immediates are inline; pairs have a separate pointer tag and headerless two-field storage; other heap objects have a header with a box tag and flags. Exact integers outside the fixnum range use bignums. See `runtime/npl-value.h`.
- **Records and multiple values**: A record carries a type identity followed by fields; construction is generative. A multiple-value return is not a Scheme list and must be consumed by an appropriate receiver. Changes to representation must respect callers on both backends.
- **Garbage collection**: The collector is generational and non-moving. Allocation uses thread-local buffers; old-to-young writes must take the write barrier so a minor collection sees those references. GC roots and cleanup state must be restored on nonlocal exits. Locate allocation in `runtime/alloc.c` and collection in `runtime/gc.c` and `runtime/gc-sweep.c`.
- **Control and procedures**: Closures, continuation objects, and parameter procedures have distinct tags. Dynamic context includes prompt frames, handlers, parameterization, and wind frames. [Procedure dispatch](procedure-representations.md) describes the runtime acceptance rules.

## Scheduling and I/O

Native threads map to OS threads; virtual threads multiplex over carriers and park at supported suspension points. A virtual thread's logical context is not the carrier's identity. Look in `runtime/thread-sched.c`, `runtime/fiber.c`, and `lib/npl/thread/virtual.sld` before changing scheduling or cancellation.

Sockets are nonblocking underneath `(npl net)`. The runtime I/O poller registers readiness waiters; a virtual thread parks while a native thread performs a GC-aware wait. The handle table tracks leases so closing a socket cancels pending waiters without letting an in-flight call reuse a recycled descriptor. Start with `runtime/io-poller.c` and `runtime/io-fd-table.c`. `(npl atomic)` uses a shared ordering domain for sequentially consistent operations; pair operations are indivisible and are not promised to be lock-free.

## Change a cross-layer representation

The generated AST/runtime constants are defined in `tools/schema/tags_and_flags.json`. Regenerate with `python3 tools/gen_tags.py` and verify with `python3 tools/gen_tags.py --check`. Changes that alter frontend behavior should get a shared fixture; changes that alter runtime ABI or canonical compiler output may require the [seed relay](bootstrap.md).

## Know which state is owned by a logical thread

A carrier runs runnable virtual threads and need not be the same carrier at every suspension. Dynamic parameters, wind frames, continuation marks, and exception handling belong to the virtual thread's logical context. An OS thread's GC-block record, in contrast, captures its native stack/roots around blocking. A C extension that waits without announcing the relevant blocking region can delay a safepoint even if the Scheme logic is correct.

The I/O runtime separates waiting for readiness from holding a live OS handle. A handle lease protects an in-flight call from a close-and-reuse race. Readiness is not a promise that the requested operation will finish, and EOF can itself make a socket readable. Closing a poll set releases its registration resources; it does not own every registered socket. [Networking](../guide/net-and-web.md) demonstrates those distinctions from the user's side.

## Follow a value through the collector

1. A tagged immediate needs no tracing. A pointer-like value selects either the pair representation or a boxed heap format.
2. The scanner follows shape-specific fields from managed roots, including any external roots deliberately registered by runtime/native code. A foreign buffer does not become a managed root merely because it stores a machine word.
3. A managed store from an old object to a young object requires the barrier so a minor collection can find the new edge without scanning the entire old generation.
4. Allocation or control transfers can expose a lifetime bug that a single happy-path call did not exercise. Test an error or continuation exit as well as a normal return when changing roots or unwinding.

Changing a tag, field layout, or procedure calling convention also has a bootstrap impact. Check the scanner, native accessors, generated constants, and existing pinned code before marking a representation change complete. Use [procedure dispatch](procedure-representations.md) for what each apply path actually accepts.
