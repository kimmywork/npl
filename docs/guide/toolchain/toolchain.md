# Compiler Toolchain, `npl`, and `nplup`

The NPL toolchain consists of four executables:

- **`nplup`** — versioned toolchain installer and switcher (`tools/nplup`)
- **`npl`** — schema-3 project, package, build, test, and REPL CLI (`apps/npl/`)
- **`nplc`** — self-hosting native compiler (`src/compiler/`, through NPL-MIR and QBE)
- **`npli`** — interactive REPL and evaluator (`src/repl/`)

The repository stores compiler source and the digests of the released QBE SSA (`bootstrap/seed.lock`).

---

## `nplup` (Toolchain Manager)

`nplup` is a self-contained CMake script (`tools/nplup`) installed via `https://npl.kimmy.fun/install.sh` (`docs/install.sh`) into `$NPL_HOME/bin/nplup` (default `NPL_HOME=$HOME/.npl`).

```bash
nplup init                      # Install and activate master, updating $NPL_HOME/bin/nplup
nplup doctor                    # Verify C compiler, cmake, git, curl, ninja
nplup install <selector>        # Build, smoke-test, and install a toolchain under $NPL_HOME/dist/
nplup dev [PATH]                # Build, smoke-test, and activate a local NPL repo checkout (default: $PWD)
nplup use <selector>            # Switch $NPL_HOME/dist/current to an installed toolchain
nplup update                    # Rebuild and activate latest master
nplup list                      # List installed toolchains
nplup show                      # Show active toolchain identity
nplup uninstall <selector>      # Remove an installed toolchain
nplup self-test                 # Verify selector parsing logic
```

Selectors: `master` (alias for `branch/master`), `branch/<name>`, `tag/<name>`, and `dev` (for `use` and `uninstall` after running `nplup dev`).

`nplup dev [PATH]` lets you test local, unpushed changes to `npl`, `npli`, the runtime, standard libraries, and frontend sources through the exact same installed layout that `nplup` produces. Because `nplc` itself is built from the seed SSA pinned in `bootstrap/seed.lock`, edits under `src/compiler/` take effect in the installed `nplc` after regenerating and pinning the seed with `./tools/update_current_ssa.sh` (see [Verify And Update The Relay](#verify-and-update-the-relay)); when `<PATH>/build/bootstrap/current.ssa` matches `current=` in `<PATH>/bootstrap/seed.lock`, `nplup dev` reuses it automatically without downloading a seed. It maintains an incremental Ninja build directory at `$NPL_HOME/dist/.nplup-dev-build`, stages and smoke-tests into a fresh `$NPL_HOME/dist/dev-local-*` slot, atomically switches both `dev` and `current`, and cleans up the previous slot afterward.

Environment variables recognized by `nplup`:

| Variable | Purpose |
|---|---|
| `NPL_HOME` | Root directory for `bin/`, `dist/`, `store/`, and caches (default `$HOME/.npl`) |
| `NPLUP_REPOSITORY` | Git remote URL (default `https://github.com/kimmywork/npl.git`) |
| `NPLUP_SEED` | Local path to a bootstrap seed SSA file (skips remote seed download) |
| `NPLUP_MBEDTLS_SOURCE` | Local path to Mbed TLS source directory for offline TLS builds |
| `NPL_SEED_PUBLICATION_WAIT` | Max seconds (0–3600, default 300) to wait for seed publication |

---

## `npl` (Project & Package CLI)

`npl` manages schema-3 packages (`package.meta` / `package.lock`), resolves dependencies, builds external native packages, generates `NPL_PROJECT_MAP`, and delegates compilation and testing to `nplc` and `npli`.

```bash
npl init [--bin|--lib] [DIR]                    # Scaffold a schema-3 package
npl pkg resolve|fetch|check|update              # Manage package.lock and Git store
npl build [--lib | SOURCE | TOOL] [-o OUTPUT]   # Build libraries or compile a tool/source with nplc
npl run [SOURCE|TOOL] [ARG ...]                 # Compile to a temp dir and execute
npl test                                        # Run all declared tests with npli
npl repl [NPLI_ARGS ...]                        # Launch npli with project libraries mapped
npl --version                                   # Print NPL release version
```

Global flags (placed before the subcommand):

- `--manifest PATH` — use an explicit `package.meta` instead of walking upward from `$PWD`
- `--locked` — require `package.lock` to match `package.meta` without re-resolving
- `--offline` — forbid network access; use only cached checkouts in `$NPL_HOME/store/git/`
- `--prune` — pass `--prune --strip-debug` to `nplc`
- `--precompile` / `--no-precompile` — compile each library into cached `.nplm` / `.o` artifacts and link incrementally (enabled by default; pass `--no-precompile` to disable module caching for tool builds)

Automatic native builds and library builds:

- If the root package or any dependency contains a `CMakeLists.txt`, `npl build`, `npl run`, `npl test`, and `npl repl` automatically configure and build it (with Ninja when available) into `$NPL_HOME/cache/native/`, prepend native output directories to `NPL_NATIVE_PATH`, and default to `--native=shared` when linking executables.
- Running `npl build --lib` (or bare `npl build` in a library-only package with no `tools`) builds native packages and precompiles all declared Scheme libraries into the module cache.

See [Getting Started](../getting-started.md) and [Packages and Native Packages](../native-packages.md) for manifest, lockfile, and native package details.

---

## Build And Install (From Source)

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

---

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

---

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

---

## Verify And Update The Relay

Verify the 3-generation self-compilation fixed point (`gen1 == gen2 == gen3`):

```bash
./tools/check_current_fixed_point.sh
```

After changing `src/compiler/`, regenerate the canonical artifact and update `bootstrap/seed.lock`:

```bash
./tools/update_current_ssa.sh
```

See [bootstrap.md](../../reference/bootstrap.md) and [testing.md](../../reference/testing.md) for seed rotation, publication, and the full repository gate (`./build/bin/npli tools/run-tests.scm`).

## Version

`VERSION` holds the release version (also `project(npl VERSION ...)` in `CMakeLists.txt` and `src/compiler/common/version.scm`; keep the three equal). Changing the version changes `build/bootstrap/current.ssa`, so regenerate the seed with the relay.

## Performance Notes

- Cell allocation is limited to `set!` targets (`collect-assigned`), and closures capture only referenced free variables (`lambda-captures`).
- The garbage collector is generational and non-moving (`runtime/alloc.c`, `runtime/gc.c`, BIBOP/TLAB): young objects are collected at `NPL_GC_NURSERY_BYTES` (default 1 MiB) and full collections start at `NPL_GC_THRESHOLD_BYTES` (default 128 MiB).
- `npli` compiles each expanded form to native closures (`lib/scheme/internal/evaluator-compile.scm`).

## Acceptance

Run the full repository gate with:

```bash
./build/bin/npli tools/run-tests.scm
```

## Parallel Builds and Cache Management

`npl` supports parallel module compilation and test execution via `-j N` (for example, `npl -j 4 build` or `npl -j 4 test`). Each worker stages artifacts in an isolated directory and publishes into `$NPL_HOME/cache/build/` atomically with per-target serialization so concurrent builds sharing standard or workspace libraries do not conflict.

### ORGASM Bytecode Cache (`npli` / `(scheme eval)`)

The ORGASM bytecode evaluator caches eligible guard-free compiled chunks by default under `$NPL_HOME/cache/orgasm/` whenever `NPL_HOME` is set. Chunks referencing live mutable global binding cells or cyclic constants are excluded automatically; decoded literals preserve immutability and shared DAG references, and stale or ABI-mismatched cache entries are removed automatically on read. Set `NPL_NO_ORGASM_CACHE=1` to bypass the bytecode cache.

### Cleaning Caches (`npl cache clean`)

```bash
npl cache clean           # Clean ORGASM, project (.npl/cache), and module build caches
npl cache clean --orgasm  # Clean only $NPL_HOME/cache/orgasm
npl cache clean --build   # Clean only project .npl/cache and $NPL_HOME/cache/build
```
