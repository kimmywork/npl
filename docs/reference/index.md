# References

Use this section to verify a compatibility claim, find a maintainer workflow, or understand the structures the implementation relies on. For runnable application tutorials, go to [Guides](../guide/index.md).

## Standards and compatibility

- [Implemented SRFIs](srfis.md): Current imports, canonical libraries, and implementation boundaries.
- [R7RS-small compatibility](r7rs-conformance.md): What NPL checks and where behavior differs across implementations.
- [R7RS-small report](https://standards.scheme.org/r7rs-html5/index.html): The normative language specification.

## Developing NPL

- [Extending NPL](extending.md): Choose an implementation layer and take a feature from design to a regression test.
- [Testing and CI](testing.md): Find the right suite, reproduce a CI shard, and interpret the coverage gate.
- [Debugging and runtime diagnostics](diagnostics.md): Reduce failures and collect evidence from stuck or crashing processes.
- [Debug Adapter Protocol](debug-adapter.md): Attach a DAP client to a native executable.
- [Performance and profiling](performance.md): Measure compiler, evaluator, and runtime changes reproducibly.

## Project core knowledge

- [Architecture and runtime models](architecture.md): Trace source through execution; locate value, GC, scheduling, and I/O models.
- [Shared reader and frontend](frontend-convergence.md): Find the semantic boundaries common to the compiler, evaluator, and LSP.
- [Reader syntax and extensions](reader.md): Use curly infix, built-in directives, and custom streaming readers.
- [Procedure representations and dispatch](procedure-representations.md): Understand which procedure variants each runtime call path accepts.
- [Native ABI and ownership](native-abi.md): Check stubs, SDK layout, and lifetime rules at the C boundary.
- [Bootstrap and seed maintenance](bootstrap.md): Verify the relay and recover the frozen artifacts.
