# Versioned toolchains and third-party packages

Design proposal. Command names and schema 3 below specify interfaces to implement. Today CMake can install a relocatable toolchain, `nplc` can consume `.nplm` plus `.o`, and `npli --package-meta` can load prebuilt native libraries. A project resolver, binary distribution index and package CLI still need implementation. [Toolchain](../../docs/toolchain.md) · [Existing native packages](../../docs/native-packages.md)

## Command layout

`NPL_HOME` selects the installation root and defaults to `$HOME/.npl` when unset or empty. The directory tree below shows the default layout.

| Entry | Installed location | Responsibility |
| --- | --- | --- |
| `npl` | `dist/<version>/bin/` | Project commands `init`, `build`, `run`, `repl`, `test`, `install` and the `pkg` subcommands for dependency and package operations. |
| `nplup` | `$NPL_HOME/bin/` | Install, select, update, inspect and remove toolchain distributions, including the first installation. |
| `nplc`, `npli` | `dist/<version>/bin/` | Compiler and interpreter. Remain directly callable from scripts and editors. `npl` uses the tools from its own resolved prefix. |
| `qbe` | `dist/<version>/libexec/npl/` | Backend executable for explicit SSA and bootstrap operations. The compiler also links embedded QBE. |

## A. Installing the first toolchain

Ship `nplup` as a standalone executable per supported host. Build it in NPL and package its runtime dependencies so it can start on a machine with no NPL. The small POSIX/PowerShell bootstrap selects the host asset, downloads and verifies it, installs it in the resolved `$NPL_HOME/bin`, then runs `nplup init`. Publish the binary and verification instructions for direct installation as well. Use curl or the host downloader for this first step. Once running, use NPL HTTP/TLS, proxy support, filesystem and process libraries. Building application executables still requires the compiler driver and linker expected by `nplc` on the host. `nplup doctor` reports these separately from optional package-build tools.

```
~/.npl/
  bin/nplup
  dist/0.1.1/{bin,include,lib,libexec,share}/
  dist/current -> 0.1.1
  packages/github.com/npl-lang/ui/v0.1.0 -> <immutable source checkout>
  store/git/github.com/npl-lang/ui/<commit>/
  cache/downloads/sha256/<digest>
  cache/build/<toolchain-id>/<target>/<input-digest>/
```

`nplup init` installs the current stable host release, activates it, and prints a PATH change for the resolved installation root. The equivalent POSIX shell setup follows.

```sh
npl_root="${NPL_HOME:-$HOME/.npl}"
export PATH="$npl_root/dist/current/bin:$npl_root/bin:$PATH"
```

`nplup install VERSION` stages a version without changing the default. `nplup use VERSION`, `list`, `show`, `update` and `uninstall VERSION` handle activation, inspection, upgrading stable and removal. Switching back uses the same `use` command. Refuse to remove the active prefix until another is selected. On Windows use a directory junction where developer-mode symlinks are unavailable and test switching while an older binary is running.

Publish a tagged host archive made from `cmake --install`, a release manifest containing version, host triple, archive URL, byte length, SHA-256 and runtime ABI, and a stable channel pointer. Start with hosts that produce and test a native distribution in CI. A release must pass unpack-and-run tests outside the build tree, including native loading and SDK headers. The `npl` project CLI implements the package commands and ships in `bin/`. Existing SSA assets in `npl-ssa-releases` remain inputs to building these distributions. Keep the installer trust root with the bootstrap distribution, verify signed release metadata and then the archive digest before extracting. The release hosting repository and signing identity are deployment decisions.

Extract into a sibling staging directory, validate archive paths and links against the prefix, run smoke tests, and rename the complete directory into place. Treat a versioned host release as immutable. Serialize installation/activation under the toolchain root and switch `current` with a temporary link and rename on POSIX. An interrupted update leaves the previous toolchain usable. Resolve `current` once at command startup and pass that physical SDK prefix and release identity to all child processes.

## B. Project manifest and resolution

A project or reusable repository has one root `package.meta`. A package may expose several R7RS libraries and command-line tools. Keep the Scheme import name independent of repository coordinates. For example, an application could declare:

```scheme
(package
  (schema-version 3)
  (name my-editor)
  (version "0.1.0")
  (dependencies (github (npl-lang ui) v0.1.0))
  (tools (my-editor "src/main.scm")))
```

A library author lists the import names and files they supply. A pure package needs only its sources and manifest:

```scheme
(package
  (schema-version 3)
  (name counters)
  (version "0.1.0")
  (libraries ((example counters) "lib/example/counters.sld")))
```

`dependencies` takes zero or more source specs. Initial forms are `(github (OWNER REPO) TAG)`, `(github (OWNER REPO) (commit "FULL-OID"))` and `(path "../ui")`. A bare version symbol denotes an exact tag, including its `v`. Validate coordinates as individual path components, resolve relative paths against the declaring manifest and validate each advertised library name against its `define-library`. Diagnose unknown schema-3 fields and duplicate keys. Preserve schema 1/2 and the existing `--package-meta` artifact input used by `nplc` and `npli`. Factor common datum validation and platform predicates out of the existing parser. [Manifest reader](../../src/compiler/frontend/package-meta.scm) · [Compatibility fixture](../../tests/compiler-checks/p13/package.meta)

`npl pkg resolve` visits dependencies transitively. Use Git via argv to resolve exact refs including annotated tags to commits. Materialize immutable source checkouts by commit. Keep the requested `packages/.../v0.1.0` path as a human-facing alias. Builds address the locked commit even if an upstream tag moves. Write `package.lock` atomically after validating the entire graph. Its versioned entries record the requested coordinates, commit, manifest digest, dependency edges and pinned native asset digests per target. Workspace path entries keep relative paths and use current source digests in build keys. A published package must replace local workspace references or include the referenced source within its distribution.

Commit the application lockfile. Ordinary builds honor it. `--locked` fails on missing or stale resolution, `--offline` reads only local verified inputs, and `npl pkg update OWNER/REPO` explicitly re-resolves an entry and its affected closure. If the same tag now resolves to a different commit, resolution and update report the locked and observed commit IDs and fail before changing the lockfile or source alias. To adopt the new commit, edit the dependency to pin its full ID or a new tag, then resolve again. Surface cycles, competing commits of the same package, conflicting library or native names, and conflicting executable names with the relevant dependency chains. A missing platform artifact is an explicit build diagnostic. Scope package visibility to the selected graph. Project configuration is selected by `--manifest PATH`, otherwise by walking up from the program source (from the working directory for the interactive REPL). Outside a project preserve normal script behavior.

Implement one resolver in NPL and use it from the CLI, compiler and evaluator. Pass its library-name map, interface roots, objects, layout caches and native manifests to the current frontend and linker. The distribution advertises the actual standard libraries it owns. An independent package can then provide `(npl ui)` without modifying the installed `share/npl/lib`. Default builds reject competing providers of installed libraries. Packages own their includes relative to source locations. [Library resolver](../../src/compiler/frontend/library.scm) · [Interpreter frontend](../../lib/npl/internal/frontend.sld)

## C. Developing, building and distributing a package

```
ui/
  package.meta
  lib/npl/ui.sld
  lib/npl/ui/{signal,native}.sld
  native/CMakeLists.txt
  native/                         # C, Objective-C, shaders and generation inputs
  examples/                       # separately runnable consumers
  tests/                          # Scheme, native and headless tests
  LICENSE                         # include third-party notices with assets
```

`npl init --lib` or `npl init --bin` creates the appropriate source and manifest. `npl pkg add github npl-lang/ui v0.1.0` updates the manifest and lock together after successful resolution. `npl pkg fetch` prepares locked inputs. `npl build`, `npl run my-editor`, `npl repl` and `npl test` share the graph and build cache. Direct `nplc src/main.scm` and `npli src/main.scm` in a project must use the same resolution. `npl install` builds a declared tool into a versioned package prefix and exposes its command under `$NPL_HOME/bin`. Reserve `nplup`, `npl`, `nplc`, `npli` and `qbe` for the toolchain. Validate all executable names before changing any files, using the host’s filename comparison and executable suffix rules (including `NPLUP.exe` on Windows). Reject reserved names, unowned existing entries and entries owned by another package. Package upgrades and removals may replace or unlink only their own recorded commands, and must always preserve reserved entries. `npl pkg pack` checks the distributable files by building an unpacked consumer. For the GitHub source workflow a version tag on the package repository makes that version addressable. Prebuilt native assets may accompany the tag.

### Native build recipe

Schema 3 adds a source-build recipe and verified third-party inputs. A small native package could add the following fields inside its `package` datum. This example uses the installed SDK and a CMake package supplied by the host:

```scheme
(libraries ((example checksum) "lib/example/checksum.sld"))
(native
  (name "example_checksum")
  (build (cmake "native"))
  (artifacts (static-target checksum_static) (shared-target checksum_shared)))
```

Its `native/CMakeLists.txt` can use ordinary CMake targets. `checksum.c` includes `npl.h` and exports an `NplVal` binding. Its `.sld` declares `(native-package "example_checksum")`, with a linked primitive and a dynamically loaded binding for the evaluator. For a binding that calls runtime functions, the SDK must also export a CMake imported target for its shared runtime so the process owns a single NPL heap. [Existing Scheme and C example](../../lib/npl/demo/crc32.sld)

```cmake
cmake_minimum_required(VERSION 3.20)
project(example_checksum LANGUAGES C)
find_package(ZLIB REQUIRED)
add_library(checksum_obj OBJECT checksum.c)
set_target_properties(checksum_obj PROPERTIES POSITION_INDEPENDENT_CODE ON)
target_include_directories(checksum_obj PRIVATE "${NPL_SDK}/include/npl")
target_link_libraries(checksum_obj PRIVATE ZLIB::ZLIB)
add_library(checksum_static STATIC $<TARGET_OBJECTS:checksum_obj>)
target_link_libraries(checksum_static PRIVATE ZLIB::ZLIB)
add_library(checksum_shared SHARED $<TARGET_OBJECTS:checksum_obj>)
target_link_libraries(checksum_shared PRIVATE ZLIB::ZLIB)
set_target_properties(checksum_static checksum_shared PROPERTIES OUTPUT_NAME example_checksum)
set_target_properties(checksum_shared PROPERTIES WINDOWS_EXPORT_ALL_SYMBOLS ON
                      ARCHIVE_OUTPUT_DIRECTORY "${CMAKE_BINARY_DIR}/import")
install(TARGETS checksum_static ARCHIVE DESTINATION lib)
install(TARGETS checksum_shared LIBRARY DESTINATION lib RUNTIME DESTINATION bin
        ARCHIVE DESTINATION lib/import)
```

The manager configures with argument vectors equivalent to the commands below. `sdk` is the resolved `dist/<version>`. `work` and `stage` belong to a single cache entry. Capture installed static, import and shared library paths using the named CMake targets, target file information and install manifest. Emit a resolved artifact manifest compatible with the existing driver, including transitive final-link inputs for static consumers. For this recipe, carry the library selected by `ZLIB::ZLIB` for the active configuration through to the final link, including its resolved path when it resides outside the default search directories. Validate actual installed outputs before publishing the cache entry.

```sh
cmake -S native -B "$work" -G Ninja -DNPL_SDK="$sdk" -DCMAKE_BUILD_TYPE=Release
cmake --build "$work"
cmake --install "$work" --prefix "$stage"
```

For a bundled SDK such as wgpu-native, the package author adds an `inputs` clause under `native`. Each host/target combination selects an exact asset and its SHA-256. The digest below is a placeholder to replace with the release asset's actual 64 hex digits:

```scheme
(inputs
  (wgpu (darwin-arm64
    (archive "https://github.com/gfx-rs/wgpu-native/releases/download/v29.0.1.1/wgpu-macos-aarch64-release.zip"
             (sha256 "<asset-sha256>")))))
```

`npl pkg fetch` downloads using NPL HTTP/TLS and the proxy configuration, verifies the bytes, and safely extracts into a content-addressed directory. A source dependency can likewise name an immutable Git commit. Pass `-DNPL_INPUT_WGPU=<absolute extracted root>` to CMake. The author's CMake uses `find_library(... PATHS "${NPL_INPUT_WGPU}/lib" NO_DEFAULT_PATH REQUIRED)` for a binary SDK or `add_subdirectory` for fetched source. Declare platform system libraries and frameworks separately. Record and stage runtime DLLs, dylibs, shared objects and notices. Use package-relative loader paths on macOS/Linux and stage DLLs beside consumers on Windows. An archiving CMake target that links wgpu dynamically must declare that runtime file even for an NPL static-mode application. An offline build uses the prefetched inputs. The package build has the privileges of the user executing its CMake project.

### Precompilation and extraction of UI

Use the same module cache and digest rules for installed and third-party libraries. Include compiler/runtime ABI, target, debug and link modes, native toolchain, resolved sources/includes, shader generators, CMake inputs, native asset hashes and dependency interface digests. Build dependencies in order. Supply `.nplm` and matching `.o` to `nplc`; supply `.sld`, layouts and a cached native shared library to `npli`. A later evaluator module loader must preserve macro exports, one-time initialization, GC roots and shared bindings before promising warm Scheme imports without expansion. [Precompilation design](stdlib-precompilation-and-function-pruning.md)

Extract PR #23's `lib/npl/ui.sld`, UI libraries, native sources, licenses, WGSL, generator, examples, UI tests and platform build logic to `npl-lang/ui`. Keep the existing Scheme import names. Replace repository-relative runtime paths with the installed SDK. Audit the string conversion and bytevector access used by `ui_ffi.c` against the supported ABI. Preserve optional platform libraries and ship the wgpu runtime beside the binding. Exercise a consumer outside both repositories. Generic manifest, loader and linker fixes belong in NPL. UI-specific windowing and rendering belong in the UI repo. [PR #23](https://github.com/kimmywork/npl/pull/23)

## Implementation order and release gates

1. **Toolchain distribution and `nplup`.** From an empty home with no NPL, install an exact release, invoke `current/bin/nplc` and `npli` outside the repository, then switch between two installed versions. Verify rollback on interrupted download, corrupt archive, concurrent install and failed activation. Repeat under a custom `NPL_HOME` containing spaces and check that the printed PATH finds both tools. Test on each advertised host.
2. **Project resolution and pure libraries.** From an unrelated consumer import `(npl ui signal)` through an exact GitHub dependency and through a local path. Compile and interpret `42`. Repeat offline, move a tag and check that an offline build uses the locked commit and an online update fails with an unchanged lockfile. Test a diamond, a conflict and a cycle. An unchanged second native build must compile zero dependency modules.
3. **Third-party C SDK and tools.** Build a tiny native package with only the installed SDK, CMake and Ninja. Run the same binding via native static/shared builds and the REPL. Link a consumer using only `checksum_static` with zlib outside the default linker path. Build and install a declared CLI, and verify that attempting to install a reserved command preserves the original executable and ownership records. Check moved installation paths, missing system dependencies and `--offline` with a pre-fetched archive.
4. **UI release.** Build UI in its own repository and run a downstream headless render/readback with locked wgpu artifacts. Test deployment away from the global cache, exercise at least one real window on each advertised platform, then tag and consume that exact UI release. Measure warm compiler and evaluator startup independently.
