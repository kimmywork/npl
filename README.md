# NPL

NPL is a self-hosting R7RS-small Scheme implementation with a native
compiler (`nplc`, through QBE), an evaluator and REPL (`npli`), a project
and package CLI (`npl`), and a toolchain manager (`nplup`), backed by one
shared frontend across compiled and evaluated execution paths.

Status: **0.1.1**. The 0.1.0 milestone completed the R7RS-small language
stage; 0.1.1 adds the `nplup` toolchain manager, schema-3 packages and
automatic native package builds in `npl`, separate module compilation with
incremental caching, virtual threads, and async networking/web libraries.
See the [conformance statement](docs/reference/r7rs-conformance.md) for exactly what
is claimed and how it is checked.

## Highlights

- **R7RS-small & macros**: 556/556 exported names across all standard
  libraries, verified by three-way fixtures and chibi's independent suite;
  hygienic `syntax-rules` (ellipsis depth, custom ellipsis, definition-
  producing macros), proper tail calls, first-class continuations,
  `dynamic-wind`, exceptions, multiple values, promises, and parameters.
- **Native compiler & separate compilation**: inline fixnum arithmetic,
  direct self tail calls, direct function entries, flat closures, a
  generational non-moving collector, separate module compilation
  (`nplc --module -c`, `.nplm`/`.o` caching), dead-code pruning (`--prune`),
  and automatic standard library discovery for compiled `(scheme eval)` /
  `(scheme load)`.
- **Numeric tower, Unicode, & data structures**: exact integers (bignums),
  rationals, inexact and rectangular complex numbers; Unicode 15.1 strings,
  characters, ports, `read`, and `write`; records, pattern matching, and
  hash tables as `(npl hashtable)` / `(srfi 125)`.
- **Concurrency, async I/O, & FFI**: SRFI 18 OS threads, lightweight
  virtual threads (`(npl thread)`), SRFI 230 atomics, async networking,
  HTTP/1.1, TLS, JSON, and a C FFI with typed `define-c-function` stubs and
  `(npl ffi)` resources.
- **Toolchain & packages**: `nplup` installs and switches versioned
  toolchains (including `nplup dev` for local checkouts); `npl` manages
  schema-3 packages (`package.meta` / `package.lock`), GitHub and local path
  dependencies, automatic CMake/Ninja native package builds, library-only
  builds (`npl build --lib`), and incremental module caching.
- **Self-hosting**: clean builds fetch the release pinned in
  `bootstrap/seed.lock` and verify its SHA-256. CI checks the gen1/gen2/gen3
  relay. See [bootstrap recovery and updates](docs/reference/bootstrap.md#publishing-the-current-seed).

## Libraries

See [Library References](./docs/reference/srfis.md).

## Quick start

Install NPL on macOS or Linux with `nplup`:

```sh
curl -fsSL https://npl.kimmy.fun/install.sh | sh
export PATH="${NPL_HOME:-$HOME/.npl}/dist/current/bin:${NPL_HOME:-$HOME/.npl}/bin:$PATH"
```

Create and run a project:

```sh
npl init hello-app
cd hello-app
npl run
```

See [Getting Started with NPL](./docs/guide/getting-started.md) for the full
walkthrough. Installed `npl`, `nplc`, and `npli` locate QBE, the runtime,
and the standard libraries relative to themselves; see the
[toolchain guide](docs/guide/toolchain/toolchain.md).

## Platforms

macOS arm64 and Linux (x86_64 and aarch64) are supported. Windows is not
supported, and there is no cross-compilation path at this stage.

## Documentation

- [Getting Started (`nplup` & `npl`)](docs/guide/getting-started.md)
- [An NPL Primer](docs/guide/npl-primer.md)
- [Toolchain, `npl`, `nplup`, and install layout](docs/guide/toolchain/toolchain.md)
- [Packages and native packages (`package.meta` schema 3)](docs/guide/native-packages.md)
- [Verification and the gate](docs/reference/testing.md)
- [R7RS-small conformance](docs/reference/r7rs-conformance.md)
- [TSPL4 capability gaps and R7RS ports](examples/tspl4/tspl4.md)
- [Extending NPL](docs/reference/extending.md)
- [C functions and FFI](docs/guide/ffi.md)
- [Time and SRFI 19](docs/guide/time.md)
- [POSIX and SRFI 170](docs/guide/posix.md)
- [Threads: SRFI 18 and virtual threads](docs/guide/thread.md)
- [Async I/O, networking, filesystem, and web/data libraries](docs/guide/net-and-web.md)
- [Atomic operations and SRFI 230](docs/guide/atomic.md)
- [Control features and the SRFI 226 prototype](docs/guide/control.md)
- [R7RS-small reference](docs/reference/r7rs.html) and
  [SRFI 125 reference](https://srfi.schemers.org/srfi-125/srfi-125.html)

Deliberate omissions (R7RS-large features and record inheritance) and the
SRFI 88/89 keyword extensions are listed in the
[conformance statement](docs/reference/r7rs-conformance.md#deliberately-outside-the-language-stage).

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
artifacts and freeze commits are recorded in `docs/reference/bootstrap.md`. The
orchestrator is
`tools/run-tests.scm`; fixture tests use `(npl test expect)`, unit tests use
`(npl test)` / `(srfi 64)`, and property tests use `(npl test property)` /
`(srfi 252)`. See [Verification](docs/reference/testing.md) for stage details and
fixture rules.

## License

MIT. See [LICENSE](LICENSE).
