# NPL

NPL is a self-hosting R7RS-small Scheme implementation with a native
compiler (`nplc`, through QBE), an evaluator and REPL (`npli`), and one
shared frontend for both execution paths.

Status: **0.1.1**. The 0.1.0 milestone completed the R7RS-small language
stage; 0.1.x is release hardening. See the
[conformance statement](docs/r7rs-conformance.md) for exactly what is
claimed and how it is checked.

## Highlights

- R7RS-small core and all standard libraries; 556/556 exported names, with
  behavior checked by 41 three-way fixtures and chibi's independent suite.
- Hygienic `syntax-rules` (ellipsis depth, custom ellipsis, definition-
  producing macros), proper tail calls, first-class continuations,
  `dynamic-wind`, exceptions, multiple values, promises, and parameters.
- Native code: inline fixnum arithmetic, direct self tail calls, direct
  function entries, flat closures, and a generational non-moving collector.
- Exact integers (bignums), rationals, inexact and rectangular complex
  numbers; Unicode 15.1 strings, characters, ports, `read`, and `write`.
- Records, pattern matching, hash tables as `(npl hashtable)` / `(srfi 125)`, and a C FFI
  with typed `define-c-function` stubs and `(npl ffi)` resources.
- The compiler is self-hosting: clean builds fetch the release pinned in
  `bootstrap/seed.lock` and verify its SHA-256. CI checks the gen1/gen2/gen3
  relay. See [bootstrap recovery and updates](docs/bootstrap.md#publishing-the-current-seed).

## Libraries

See [Library References](./docs/reference/README.md).

## Quick start

See [Getting Started with NPL](./docs/guide/getting-started.md).

The installed `nplc` and `npli` locate QBE, the runtime, and the standard
libraries relative to themselves; see the [toolchain guide](docs/toolchain.md).

## Platforms

macOS arm64 and Linux (x86_64 and aarch64) are supported. Windows is not
supported, and there is no cross-compilation path at this stage.

## Documentation

- [An NPL Primer](docs/guide/npl-primer.md)
- [Toolchain and install layout](docs/toolchain.md)
- [Verification and the gate](docs/testing.md)
- [R7RS-small conformance](docs/r7rs-conformance.md)
- [Extending NPL](docs/extending.md)
- [C functions and FFI](docs/ffi.md)
- [Packages and native packages](docs/native-packages.md)
- [Time and SRFI 19](docs/time.md)
- [POSIX and SRFI 170](docs/posix.md)
- [Threads and SRFI 18](docs/thread.md)
- [Atomic operations and SRFI 230](docs/atomic.md)
- [Control features and the SRFI 226 prototype](docs/control.md)
- [R7RS-small reference](docs/reference/r7rs.html) and
  [SRFI 125 reference](docs/reference/srfi-125.html)

Deliberate omissions (R7RS-large features, record inheritance, and
separate compilation) and the SRFI 88/89 keyword extensions are listed in
the [conformance statement](docs/r7rs-conformance.md#deliberately-outside-the-language-stage).

## Testing

```bash
build/bin/npli tools/run-tests.scm --skip-current-fixed-point  # gate without the seed relay
build/bin/npli tools/run-tests.scm                             # gate with the seed relay
build/bin/npli tools/check-linux.scm                           # the same gate in a Debian container
build/bin/npli tools/run-chibi.scm --native              # external conformance suite
```

The gate builds the toolchain, runs the compiler suites and contracts,
exercises the shared native/`npli`/Guile fixtures, and checks the runtime and
GC. The former frozen bootstrap chain is no longer built or checked; its
artifacts and freeze commits are recorded in `docs/bootstrap.md`. The
orchestrator is
`tools/run-tests.scm`; fixture tests use `(npl test expect)`, unit tests use
`(npl test)` / `(srfi 64)`, and property tests use `(npl test property)` /
`(srfi 252)`. See [Verification](docs/testing.md) for stage details and
fixture rules.

## License

MIT. See [LICENSE](LICENSE).
