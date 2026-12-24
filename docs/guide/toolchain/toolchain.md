# Work with npl, nplc, npli, and nplup

Use `nplup` to choose your toolchain. Inside a project use `npl`; outside a project, `npli` evaluates a file and `nplc` builds it. These tools share the language frontend but are not interchangeable.

## Choose a toolchain

```sh
nplup doctor
nplup show
nplup list
nplup install master
nplup use master
```

`nplup update` builds and activates the latest `master`; it is not a request to stay on the installed tag. To select a published tag, replace `master` with `tag/<published-tag>` in both commands. `nplup dev /path/to/checkout` builds and activates a local tree. The installed compiler is built from the pinned SSA seed, so a change to compiler sources does not by itself replace that compiler. Maintainers should follow [Bootstrap and seed maintenance](../../reference/bootstrap.md) to test and publish a new seed.

## Work in a package

```sh
npl run
npl build
npl repl
npl -j 4 test
npl fmt
npl doc
npl lsp
```

`npl` finds the manifest by walking up from the current directory. `npl run TOOL ARG ...` chooses a tool explicitly and passes its arguments. `npl build TOOL -o OUTPUT` keeps the executable at a path you choose. `npl repl` loads the project's library map, not all its libraries; enter the usual `import` forms.

Use [`npl doc`](./doc) to generate HTML for a package's exported libraries. The generator reads source without running the package.

By default, `npl build` reuses compiled module artifacts. Use `npl --no-precompile build TOOL` to compare with a whole-program build. Use `npl cache clean --build` for build caches or `npl cache clean --orgasm` for the evaluator's compiled bytecode cache, rather than deleting the installed SDK.

Precompilation and procedure pruning are separate. Precompilation reuses library artifacts across builds. Native compilation defaults to `nplc --prune`, which omits unreachable procedures; compare with `nplc --no-prune` when investigating size or symbol differences. Compare builds with the same dependencies and options rather than attributing all changes to one pass.

Native code generation pools equal immutable string literals within each emitted program or module. This is not linker-wide deduplication, and it does not share mutable strings created at runtime. Use `string-copy` before mutating a literal, and do not depend on the object identity of separate literal occurrences.

## Work on a single program

```sh
npli hello.scm one two
nplc hello.scm -o hello
./hello one two
nplc --emit=deps hello.scm
nplc --emit=mir hello.scm -o hello.mir
nplc --emit=ssa hello.scm -o hello.ssa
```

The first command evaluates the file with arguments visible through `(command-line)`. The next two compile and run it. Use `--emit=deps` to see library resolution, MIR to inspect compiler lowering, or SSA to inspect the QBE input. Use `-S` for assembly, `-c` for an object file, and `--keep-temps` to retain intermediate files when a compilation fails.

If an installed tool cannot find its standard libraries, first verify all four tools resolve to the intended installation. The compiler normally finds the runtime, QBE, and libraries relative to its own binary; flags such as `--stdlib-root` and `--qbe` override that layout.

Next: [Format](fmt.md), [Lint](lint.md), [Rainbow](rainbow.md), [LSP and editor plugins](lsp.md), [Tests and coverage](testing.md), or [Profiling](profiling.md).

## Build and inspect a source installation

```bash
./tools/build_toolchain.sh               # build/bin/nplc, build/bin/npli
cmake --build build --target npl         # build/bin/npl
cmake --install build --prefix PREFIX    # install
```

CMake builds `nplc` from `build/bootstrap/current.ssa`, then `npli`, then `npl`; Ninja rebuilds each only when the seed, runtime, or NPL sources change. Builds without an explicit configuration default to `RelWithDebInfo`.

Install layout (mirrored in `build/` with links so `build/bin/*` behaves identically to an installed prefix):

```text
PREFIX/bin/npl, PREFIX/bin/nplc, PREFIX/bin/npli
PREFIX/libexec/npl/qbe
PREFIX/lib/npl/libnpl_runtime.a
PREFIX/lib/npl/libnpl_runtime.dylib (or .so)
PREFIX/lib/npl/native/          in-tree native package archives, shared objects, metadata
PREFIX/share/npl/lib/            (scheme ...) and (npl ...) libraries
PREFIX/share/npl/src/compiler/   frontend sources included by (scheme internal frontend)
PREFIX/include/npl/npl.h         runtime ABI for C functions (docs/ffi.md)
```

`nplc` resolves each tool and library at run time: an explicit option first, then an environment variable, then this layout relative to its own executable. Nothing host-specific is compiled into the canonical SSA; emitting from a different working directory or from an installed `nplc` gives byte-identical output.

Standalone compiled binaries that use `(scheme eval)` or `(scheme load)` also auto-discover the NPL standard library at run time in this order:

1. `NPL_STDLIB_ROOT`
2. `<exe-dir>/../share/npl/lib` and `<exe-dir>/../../lib` (installed prefix or in-tree `build/bin/`)
3. `${NPL_HOME:-$HOME/.npl}/dist/current/share/npl/lib` (active `nplup` toolchain)
4. `../share/npl/lib` relative to `nplc` on `PATH`
5. `/opt/homebrew/share/npl/lib` and `/usr/local/share/npl/lib`
6. `./lib` (working-directory fallback)

| Setting | Option | Environment | Fallback |
|---|---|---|---|
| standard library | `--stdlib-root DIR` | `NPL_STDLIB_ROOT` | layout, then `lib/` |
| project library map | (set by `npl`) | `NPL_PROJECT_MAP` | none |
| `.nplm` interface path | `-I DIR` | `NPL_IFACE_PATH` | none |
| QBE | `--qbe PATH` | `NPL_QBE` | layout, then `qbe` on `PATH` |
| C compiler/linker | `--cc PATH` | `NPL_CC`, then `CC` | `cc` on `PATH` |
| runtime archive | `--runtime PATH` | `NPL_RUNTIME` | layout, else error |
| shared runtime | `--runtime PATH` sibling | `NPL_RUNTIME_SHARED` | layout, else error |
| native link mode | `--native=static\|shared` | `NPL_NATIVE_LINK` | `static` (`shared` in `npl` when native packages are present) |
| external native search | (runtime `(npl native)`) | `NPL_NATIVE_PATH` | layout, then `./lib/npl/native` |



## `nplc` Output Kinds And Options

```bash
nplc program.scm                     # executable ./program (default --emit=exe)
nplc program.scm -o out              # executable out
nplc -c program.scm                  # object program.o   (--emit=obj)
nplc -S program.scm                  # assembly program.s (--emit=asm)
nplc --emit=mir program.scm          # NPL-MIR (ANF + Join Points)
nplc --emit=ssa program.scm          # QBE SSA on standard output
nplc --emit=ssa program.scm -o p.ssa # QBE SSA to a file
nplc --emit=deps program.scm         # resolved libraries, source files, and imports
nplc --emit=c-stubs program.scm      # define-c-function C stubs, for npli (docs/ffi.md)
nplc --emit=c-structs program.scm    # define-c-struct layout cache
nplc --module -c lib/foo.sld         # separate module compilation (.nplm + .o)
nplc -I dir --prune --strip-debug program.scm -o out
nplc --strict-r7rs program.scm       # reject cross-library import/define shadowing
nplc --native=static program.scm     # self-contained executable (default)
nplc --native=shared program.scm     # executable + shared runtime/packages
nplc --keep-temps program.scm        # keep and report intermediate files
nplc program.scm -L lib -l clamp     # also link lib/libclamp (C functions, docs/ffi.md)
nplc --version                       # print the release version
```

A program is its top-level forms, run in order as in `npli` (R7RS 5.1); `main` is an ordinary name. A program that reaches its end exits with status 0, and `(exit n)` ends it earlier with status `n`.

`-lNAME`/`-l NAME` and `-LDIR`/`-L DIR` reach the executable link in command-line order. In-tree native packages are linked only when the program imports them: static mode uses their archives; shared mode uses the shared runtime and their shared objects with relocatable `@loader_path`/`$ORIGIN` rpaths.

SSA to standard output is emitted in-process; this is the relay path. File-producing builds re-run `nplc --emit=ssa` as a child into an isolated temporary directory, then run QBE and the C compiler with argv-based processes. Option errors exit 2; a failed stage reports its name and status.



## `npli`

`npli` is the REPL and program runner, built by `nplc` from `src/repl/main.scm` over the shared evaluator. A script file may start with a shebang (`#!/usr/bin/env npli` or `#! /path/to/npli`); `npli` replaces that first line with spaces before reading so line numbers stay stable.

```bash
npli                                  # interactive REPL (--no-prompt for transcripts)
npli program.scm arg ...              # run a program; (command-line) is (program.scm arg ...)
npli -e '(import (scheme base))' -e EXPR [program.scm ...]
npli -l ./libclamp.so program.scm     # load C functions first (docs/ffi.md)
npli --package-meta FILE program.scm  # load shared prebuilt libraries for this platform
npli --version                        # print the release version
```

`npli` and its native packages link the same shared runtime. Libraries loaded with `-l` or `(npl native)` resolve runtime functions from that instance. A library that cannot be loaded exits 66.

A program's `(exit n)` sets the process status (`#t` is 0, `#f` is 1). An evaluation error prints `error: ...` and exits 70; a missing program exits 66; a usage error exits 2.

## Separate project build caches from evaluator caches

`npl` supports parallel module compilation and test execution via `-j N` (for example, `npl -j 4 build` or `npl -j 4 test`). Each worker stages artifacts in an isolated directory and publishes into `$NPL_HOME/cache/build/` atomically with per-target serialization so concurrent builds sharing standard or workspace libraries do not conflict.

### ORGASM Bytecode Cache (`npli` / `(scheme eval)`)

The ORGASM bytecode evaluator caches eligible guard-free compiled chunks by default under `$NPL_HOME/cache/orgasm/` whenever `NPL_HOME` is set. Chunks referencing live mutable global binding cells or cyclic constants are excluded automatically; decoded literals preserve immutability and shared DAG references, and stale or ABI-mismatched cache entries are removed automatically on read. Set `NPL_NO_ORGASM_CACHE=1` to bypass the bytecode cache.

### Cleaning Caches (`npl cache clean`)

```bash
npl cache clean           # Clean ORGASM, project (.npl/cache), and module build caches
npl cache clean --orgasm  # Clean only $NPL_HOME/cache/orgasm
npl cache clean --build   # Clean only project .npl/cache and $NPL_HOME/cache/build
```
