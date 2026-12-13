# Packages and Native Packages

NPL supports standalone **schema-3 packages** managed by the `npl` CLI (for
both pure Scheme and external native libraries) as well as **in-tree native
packages** built alongside the NPL runtime.

---

## 1. Schema-3 Packages (`package.meta` + `package.lock`)

A standalone NPL package is a directory containing a schema-3 `package.meta`
manifest. The `npl` CLI (`npl init`, `npl pkg`, `npl build`, `npl run`,
`npl test`, `npl repl`) discovers `package.meta` by walking upward from the
working directory (or via `--manifest PATH`).

### Manifest format

```scheme
(package
  (schema-version 3)
  (name npl-pkg-demo)
  (version "0.1.0")
  (libraries
    ((npl-pkg-demo answer) "lib/npl-pkg-demo/answer.sld"))
  (tools
    (npl-pkg-demo "src/main.scm"))
  (tests
    "tests/answer.scm")
  (dependencies
    (github (npl-lang some-dep) v0.2.0)
    (path "../local-helper")))
```

Supported top-level fields (unknown or duplicate fields are rejected):

| Field | Required | Format & rules |
|---|---|---|
| `schema-version` | Yes | Must be `3`. |
| `name` | Yes | Symbol or string using `[A-Za-z0-9._-]`, not `.` or `..`. |
| `version` | Yes | String using `[A-Za-z0-9._-]`. |
| `libraries` | No | Zero or more `((lib name ...) "relative/path.sld")` entries. Each file must exist inside the package root and contain a matching `(define-library (lib name ...) ...)`. Library names must not collide with `(npl internal primitive)` or any library already installed under `share/npl/lib/`. |
| `tools` | No | Zero or more `(cmd-name "relative/path.scm")` entries. Reserved command names (`npl`, `nplup`, `nplc`, `npli`, `qbe`) are rejected. |
| `tests` | No | Zero or more `"relative/path.scm"` test files run by `npl test` via `npli`. |
| `dependencies` | No | Zero or more dependency specs: `(path "relative/dir")` or `(github (owner repo) <selector>)`, where `<selector>` is an exact Git tag symbol (e.g. `v0.1.0`) or `(commit "<40-or-64-hex-sha>")`. |

### Dependency resolution and `package.lock`

Run `npl pkg resolve` whenever `package.meta` changes. `npl` resolves the
transitive dependency graph, checks for cycles, library/tool name collisions,
and conflicting Git commits, caches Git checkouts under
`$NPL_HOME/store/git/github.com/<owner>/<repo>/<commit>`, and writes
`package.lock` atomically:

```sh
npl pkg resolve          # Resolve dependencies and write/update package.lock
npl pkg fetch            # Ensure all locked Git checkouts are present locally
npl pkg check            # Verify package.lock matches package.meta and store
npl pkg update           # Re-resolve dependencies and rewrite package.lock
```

Use `--locked` in CI to require an up-to-date `package.lock`, and `--offline`
to forbid network access and use only cached checkouts.

### How library resolution works (`NPL_PROJECT_MAP`)

When you run `npl build`, `npl run`, `npl test`, or `npl repl`, `npl` writes a
temporary library map file mapping every declared library key (for example
`"npl-pkg-demo/answer"`) to its resolved `.sld` path and sets
`NPL_PROJECT_MAP` in the child environment. Both `nplc` and `npli` consult
`NPL_PROJECT_MAP` before falling back to `NPL_STDLIB_ROOT` or program-relative
paths (`src/compiler/frontend/library-paths.scm`).

---

## 2. Standalone External Native Packages

You do **not** need to modify `npl` or add entries to `lib/CMakeLists.txt` to
ship a package with C, Objective-C, Rust, or system-library bindings.

1. **Declare your Scheme libraries in a schema-3 `package.meta`** (for example
   `((my-pkg native) "lib/my-pkg/native.sld")`).
2. **Build a shared library** (`libmy_pkg.so` on Linux, `libmy_pkg.dylib` on
   macOS, `my_pkg.dll` on Windows) against the installed NPL SDK headers and
   shared runtime:
   - Headers: `<NPL_PREFIX>/include/npl/npl.h` (plus `npl-value.h`, `npl-gc.h`)
   - Runtime: link `<NPL_PREFIX>/lib/npl/libnpl_runtime.so` (Linux) /
     `libnpl_runtime.dll.a` (Windows), or `-Wl,-undefined,dynamic_lookup` (macOS)
     so the extension shares the host's single runtime instance and never embeds
     a second GC.
   - If your package bundles a third-party shared library (such as
     `libwgpu_native`), set `BUILD_RPATH` / `INSTALL_RPATH` to `$ORIGIN`
     (Linux) or `@loader_path` (macOS) and stage both libraries together.
3. **Load dynamically in Scheme with `(npl native)`**:

```scheme
(define-library (my-pkg native)
  (export my-op)
  (import (scheme base)
          (npl native))
  (begin
    (load-native-library "my_pkg")
    (define my-op (native-procedure "my_pkg_op" 1))))
```

`(npl native)` searches for `lib<name>.dylib`, `lib<name>.so`, `<name>.dylib`,
`<name>.so` (or `lib<name>.dll` / `<name>.dll` on Windows) in this order:

1. `NPL_NATIVE_PATH` (`:`-separated on Unix, `;`-separated on Windows)
2. `<executable-dir>/` (Windows only)
3. `<executable-dir>/../lib/npl/native/` (the installed SDK layout)
4. `<executable-dir>/../lib/npl/`
5. `./lib/npl/native/` (convenient in-repo staging directory)

### Runtime linking mode for compiled executables

- `npli` (and `npl test` / `npl repl`) always links `libnpl_runtime` as a
  shared library, so `load-native-library` resolves `npl_*` runtime helpers
  automatically.
- When compiling executables with `nplc` or `npl build` / `npl run` that load
  an external `.so`/`.dylib`/`.dll` calling `npl_*` runtime functions, link
  against the shared runtime:

```sh
NPL_NATIVE_LINK=shared npl --locked run my-app
# or directly:
nplc --native=shared app.scm -o app
```

---

## 3. In-Tree Native Packages (`lib/CMakeLists.txt`)

Core standard-library bindings that ship with NPL itself (`(npl time)`,
`(npl unix)`, `(npl fs)`, `(npl net)`, `(npl tls)`, and the `(npl demo ...)`
samples) are built by CMake from `lib/CMakeLists.txt` using legacy in-tree
manifests (`abi-version 1`):

- **Core tier (`tier core`)**: CMake builds both `libnpl_<name>.a` and a shared
  object. `nplc --native=static` (default) links the archive;
  `nplc --native=shared` links the shared object with relocatable
  `$ORIGIN` / `@loader_path` rpaths; `npli` links the shared object.
- **External in-tree tier (`tier external`)**: CMake builds both artifacts, and
  the `.sld` declares `(native-package "npl_<name>")` with a `cond-expand`
  switching between `define-c-primitive` (`npl-native-linked`) and
  `(npl native)` dynamic loading (`npli`).

CMake writes `native.meta` (and `core.meta` for compatibility) beside the
runtime listing each in-tree package, its tier, artifact names, and system
libraries. The `nplc` driver links only the packages actually imported by a
program. CMake also generates `c-struct-layouts.meta` via
`nplc --emit=c-structs` so `npli` never invokes a C compiler at run time
(`NPL_C_STRUCT_LAYOUTS` prepends additional layout cache files).

### ABI and GC safety rules

- Every exported `NplVal` FFI function has the signature
  `NplVal f(NplVal, ...)` matching its declared arity.
- Always check boxed types with `npl_is_boxed(v)` before dereferencing
  `NplHeader` (`npl_is_ptr(v)` also matches `TAG_PAIR`, which has no header).
- External packages must **never** link a second copy of `libnpl_runtime.a`.
  Either use pure inline `npl-value.h` accessors on caller-owned buffers or
  resolve `npl_*` helpers from the host's single shared `libnpl_runtime`.
- Use `npl_gc_block_begin` / `npl_gc_block_end` around blocking OS/GPU/I/O
  calls so virtual threads and GC safepoints are not stalled.

See [Getting Started](guide/getting-started.md), [Extending NPL](extending.md),
[C Functions and FFI](ffi.md), and [Toolchain](toolchain.md).
