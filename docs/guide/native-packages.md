# Share code with a package

Use a standalone package to share libraries or programs without modifying NPL. A `package.meta` declares the package interface; adding a library file to a directory does not automatically make it importable.

## Add a local library dependency

Create two sibling directories:

```sh
npl init --lib greetings
npl init hello-app
cd hello-app
```

Replace the app's `package.meta` with the following. The generated library exports `answer`, which returns `42`.

```scheme
(package
  (schema-version 3)
  (name hello-app)
  (version "0.1.0")
  (tools (hello-app "src/main.scm"))
  (dependencies (path "../greetings")))
```

Replace `src/main.scm`:

```scheme
(import (scheme base) (scheme write) (greetings))
(display (answer))
(newline)
```

```sh
npl pkg resolve
npl --locked run
```

The app prints `42`. `resolve` creates `package.lock`; commit it when sharing reproducible builds. The local dependency is relative to the manifest; anyone building it needs the same sibling layout. For a GitHub dependency use `(github (owner repo) v1.2.3)` with the actual owner, repository, and published tag, or replace the tag with `(commit "FULL_COMMIT_SHA")`. Use `npl pkg fetch` to populate cached Git checkouts, `npl pkg check` to verify the lock and cache, and `npl pkg update` to intentionally resolve again. `--locked` rejects lockfile drift; `--offline` uses cached checkouts without network access.

## Add a native dependency

For a package with a root `CMakeLists.txt`, `npl` configures dependencies first, passes `NPL_PREFIX` and `NPL_NATIVE_OUTPUT_DIR` to CMake, and adds native outputs to `NPL_NATIVE_PATH`. Write your shared library to `NPL_NATIVE_OUTPUT_DIR`. Keep a single runtime instance; don't embed a private copy of `libnpl_runtime.a` in your shared library.

For example, a Scheme wrapper around a shared library called `libmy_pkg.so` (Linux) or `libmy_pkg.dylib` (macOS) can name the C entry point and arity:

```scheme
(define-library (my-pkg native)
  (export my-op)
  (import (scheme base) (npl native))
  (begin
    (load-native-library "my_pkg")
    (define my-op (native-procedure "my_pkg_op" 1))))
```

Declare the wrapper's name and `.sld` path under `libraries` in `package.meta`. The native entry takes and returns `NplVal`. Test this library with `npl repl` or `npl test` before you make it a dependency. For plain C arguments instead of `NplVal`, follow the [FFI guide](ffi.md). For a manually staged shared package, point `NPL_NATIVE_PATH` at its directory and use `--native=shared` when compiling directly with `nplc`.
