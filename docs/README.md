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
- [Packages and native packages (`package.meta` schema 3)](native-packages.md)
- [Extending NPL](extending.md)
- [C functions and FFI](ffi.md)
- [Verification and the gate](testing.md)
- [R7RS-small conformance](r7rs-conformance.md)
- [Time and SRFI 19](time.md)
- [POSIX and SRFI 170](posix.md)
- [Threads: SRFI 18 and virtual threads](thread.md)
- [Async I/O, networking, filesystem, and web/data libraries](net-and-web.md)
- [Platform & standard library extensions (net/tls/crypto/dbi/decimal/money/data/unicode/binary/json/typed-vector)](platform-and-stdlib-extensions.md)
- [Atomic operations: SRFI 230](atomic.md)
- [Control features: SRFI 226 prototype](control.md)
- [Procedure representations and the application paths](procedure-representations.md)
- [Reference index (R7RS & SRFIs)](reference/README.md)
- [R7RS-small reference](reference/r7rs.html)
- [SRFI 125 reference](reference/srfi-125.html)
