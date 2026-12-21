# NPL documentation

NPL is a self-hosting R7RS-small Scheme implementation with a native
compiler (`nplc`, through QBE), an evaluator and REPL (`npli`), a project
and package CLI (`npl`), and a toolchain manager (`nplup`).
Status: 0.1.1.

This site mirrors the guides in the repository's `docs/` directory. For the
project overview, quick start, platform support, and license, see the
[repository README](https://github.com/kimmywork/npl#readme).

## Guides

- [Getting Started (`nplup` & `npl`)](guide/getting-started.md)
- [An NPL Primer](guide/npl-primer.md)
- [Toolchain, `npl`, `nplup`, and install layout](guide/toolchain/toolchain.md)
- [Packages and native packages (`package.meta` schema 3)](guide/native-packages.md)
- [Extending NPL](reference/extending.md)
- [C functions and FFI](guide/ffi.md)
- [Verification and the gate](reference/testing.md)
- [R7RS-small conformance](reference/r7rs-conformance.md)
- [Time and SRFI 19](guide/time.md)
- [POSIX and SRFI 170](guide/posix.md)
- [Threads: SRFI 18 and virtual threads](guide/thread.md)
- [Async I/O, networking, filesystem, and web/data libraries](guide/net-and-web.md)
- [Platform & standard library extensions (net/tls/crypto/dbi/decimal/money/data/unicode/binary/json/typed-vector)](guide/platform-and-stdlib-extensions.md)
- [Atomic operations: SRFI 230](guide/atomic.md)
- [Control features: SRFI 226 prototype](guide/control.md)
- [Procedure representations and the application paths](reference/procedure-representations.md)
- [Reference index (R7RS & SRFIs)](reference/srfis.md)
- [R7RS-small reference](reference/r7rs.html)
- [SRFI 125 reference](https://srfi.schemers.org/srfi-125/srfi-125.html)
