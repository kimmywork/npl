# Getting Started with NPL

This guide walks through installing the NPL toolchain with `nplup`, creating a project with `npl`, running and compiling programs, managing dependencies, and using external native packages.

## 1. Install NPL with `nplup`

### Prerequisites

- A C99 compiler (`cc` / `clang` / `gcc`)
- `cmake` (>= 3.20) and `ninja`
- `git` and `curl`

### Quick install (macOS / Linux)

```sh
curl -fsSL https://npl.kimmy.fun/install.sh | sh
```

The installer places `nplup` in `$NPL_HOME/bin/nplup` (default `$HOME/.npl`), builds the active toolchain from the verified bootstrap seed, runs a smoke test, and prints the `PATH` line to add to your shell profile:

```sh
export PATH="${NPL_HOME:-$HOME/.npl}/dist/current/bin:${NPL_HOME:-$HOME/.npl}/bin:$PATH"
```

Verify the installation:

```sh
nplup doctor
npl --version
nplc --version
npli --version
```

### Managing toolchains with `nplup`

`nplup` installs versioned toolchains under `$NPL_HOME/dist/` and switches the active `current` symlink atomically:

```sh
nplup doctor                     # Check required host tools (cc, cmake, git, curl, ninja)
nplup list                       # List installed toolchains
nplup show                       # Show the currently active toolchain
nplup update                     # Rebuild and activate the latest master commit
nplup install tag/v0.1.1         # Install a specific Git tag
nplup install branch/my-feature  # Install a specific Git branch
nplup dev                        # Build and activate the NPL checkout in the current directory
nplup dev /path/to/npl           # Build and activate a local NPL checkout at PATH
nplup use tag/v0.1.1             # Switch active toolchain (also accepts `dev`)
nplup uninstall tag/v0.1.1       # Remove an installed toolchain (also accepts `dev`)
```

Supported selectors are `master` (alias for `branch/master`), `branch/<name>`, `tag/<name>`, and `dev` (for `use` and `uninstall` after running `nplup dev`).

## 2. Create your first project with `npl`

Use `npl init` to scaffold a schema-3 package:

```sh
npl init hello-app        # Executable project (default, same as --bin)
cd hello-app
```

This creates:

- `package.meta` — schema-3 package manifest declaring `tools`
- `src/main.scm` — starter R7RS program

To create a reusable library package instead:

```sh
npl init --lib my-math
```

This creates `package.meta` (declaring `libraries`) and `lib/my-math.sld`.

## 3. Run, build, test, and REPL

From any directory inside a package (the `npl` CLI walks upward to find `package.meta`):

```sh
npl run                              # Compile and run the sole declared tool
npl run hello-app arg1 arg2          # Run a named tool with arguments
npl build                            # Build the sole tool, or precompile all libraries in a library-only package
npl build --lib                      # Build native packages and precompile all declared Scheme libraries
npl build hello-app                  # Compile to build/hello-app (uses module cache by default)
npl build hello-app -o bin/hello     # Compile to a custom output path
npl --no-precompile build hello-app  # Compile without reusing cached .nplm/.o library modules
npl --prune build hello-app          # Prune unreachable procedures and strip debug info
npl test                             # Run tests declared under (tests ...) in package.meta
npl repl                             # Start npli with the project's libraries mapped
```

You can also run or compile a single `.scm` file directly without creating a package:

```sh
npli script.scm
nplc script.scm -o script && ./script
```

## 4. Add dependencies and lock them

Schema-3 packages declare dependencies in `package.meta` using either GitHub coordinates (pinned to an exact tag or full commit SHA) or relative local paths:

```scheme
(package
  (schema-version 3)
  (name hello-app)
  (version "0.1.0")
  (tools (hello-app "src/main.scm"))
  (dependencies
    (github (npl-lang npl-pkg-demo) v0.1.0)
    (path "../my-local-lib")))
```

Resolve dependencies and generate `package.lock`:

```sh
npl pkg resolve
```

Commit `package.lock` to version control. In CI or reproducible builds, pass `--locked` (verify lockfile without drifting) or `--offline` (use only cached checkouts under `$NPL_HOME/store/git/`):

```sh
npl --locked test
npl --locked build hello-app
npl --offline run hello-app
```

Other package subcommands:

- `npl pkg fetch` — fetch locked checkouts into `$NPL_HOME/store/git/`
- `npl pkg check` — verify `package.lock` matches `package.meta` and cached commits
- `npl pkg update` — re-resolve dependencies and rewrite `package.lock`

## 5. Using external native packages

External native packages (such as GPU, audio, or C-library bindings) ship a schema-3 `package.meta` for their Scheme libraries alongside a shared library (`lib<name>.so` or `lib<name>.dylib`) loaded at runtime via `(npl native)`.

When a package (or any of its dependencies) contains a `CMakeLists.txt` at its root, `npl` handles the native build and runtime wiring automatically:

```sh
npl build                # Configures/builds native CMake targets (using Ninja when available) and compiles your app or libraries
npl --locked run my-app  # Automatically sets NPL_NATIVE_PATH and links with --native=shared
npl --locked test        # Automatically builds native dependencies and sets NPL_NATIVE_PATH for npli
```

`npl` builds native packages in dependency order into a cached per-package build directory under `$NPL_HOME/cache/native/`, prepends their output directories to `NPL_NATIVE_PATH`, and automatically selects `--native=shared` when linking executables that depend on native packages.

If you are consuming a prebuilt native library that is not built with CMake, you can still stage it in `./lib/npl/native/` (or `<NPL_PREFIX>/lib/npl/native/`) or pass `NPL_NATIVE_PATH` and `NPL_NATIVE_LINK=shared` manually:

```sh
NPL_NATIVE_PATH=/path/to/pkg/lib/npl/native \
NPL_NATIVE_LINK=shared \
npl --locked run my-app
```

## Next steps

- Learn the Scheme language in NPL: [An NPL Primer](npl-primer.md)
- Full `package.meta` schema-3 and native package reference: [Packages and Native Packages](native-packages.md)
- Extending NPL with standalone packages or C FFI: [Extending NPL](../reference/extending.md) and [C Functions and FFI](ffi.md)
- Compiler, `npl`, `nplup`, and install layout reference: [Toolchain](toolchain/toolchain.md)
