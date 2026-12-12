# PR #23 UI package extraction

This document describes the design and task plan for moving the UI framework
from PR #23 into `https://github.com/npl-lang/npl-ui`. It is a design document
only. The extraction starts after the package resolver, native package
metadata, module cache, and compiler CI changes in PR #28 have stabilized.

The package must use the NPL package workflow. A checkout must be buildable by
the selected NPL toolchain through `npl`, with its dependency graph represented
by `package.meta` and `package.lock`. The UI repository must not require users
to copy files into the main NPL checkout or edit the installed standard-library
tree.

## Responsibilities

The main NPL repository owns the compiler, runtime, `nplup`, the `npl` package
resolver, native-package metadata format, common CMake integration, and generic
module cache behavior. It also owns the generic compiler and evaluator tests
that do not require UI-specific APIs.

The `npl-ui` repository owns the UI Scheme libraries, UI-specific native FFI,
window backends, GPU command and pipeline code, layout and scene code, text
editing, controls, themes, shaders, icons, examples, and UI-specific tests.

The extraction keeps the existing Scheme import names where practical. A
consumer that currently imports `(npl ui)` or one of its sublibraries should
continue using those names after the package resolver maps them to the package
checkout. Any intentional API rename requires a compatibility library and a
documented deprecation period.

## Repository layout

```text
npl-ui/
  package.meta
  package.lock
  lib/npl/ui.sld
  lib/npl/ui/*.sld
  native/
    CMakeLists.txt
    include/
    src/
    shaders/
    icons/
  examples/
  tests/
    scheme/
    native/
    fixtures/
  docs/
  LICENSE
  THIRD_PARTY_NOTICES
```

The source files listed in PR #23 move as follows.

| PR #23 content | `npl-ui` destination | Main-repository action |
| --- | --- | --- |
| `lib/npl/ui.sld` and UI sublibraries | `lib/npl/ui.sld` and `lib/npl/ui/` | Keep only generic resolver and compiler support |
| `lib/npl/ui/native/*.c`, headers, Objective-C source | `native/src/` and `native/include/` | Keep runtime ABI and generic FFI facilities |
| WGSL shaders and icon assets | `native/shaders/` and `native/icons/` | Keep generic asset staging support |
| UI CMake targets and shader embedding | `native/CMakeLists.txt` and package build metadata | Keep reusable CMake/package conventions |
| `examples/ui` | `examples/` | Replace repository-relative paths with package-relative paths |
| `tests/unit/ui_*` and UI benchmarks | `tests/` | Keep compiler and runtime regression tests in NPL when UI-independent |
| `formal/NplFormal/Ui/Signal.lean` | `formal/` in `npl-ui` | Keep generic Lean CI wiring in NPL only when it has no UI dependency |
| `docs/native-packages.md` additions | `npl-ui/docs/` plus a small NPL package reference | Avoid copying UI-specific documentation into NPL |

The first extraction must be an audited move. Native files must not be moved
until every include, linker input, generated asset, system framework, and
runtime file has an identified package-relative owner.

## Package manifest and lock workflow

The package begins with a schema-3 manifest. The exact field names follow the
schema implemented by PR #28.

```scheme
(package
  (schema-version 3)
  (name npl-ui)
  (version "0.1.0")
  (libraries
    ((npl ui) "lib/npl/ui.sld")
    ((npl ui anim) "lib/npl/ui/anim.sld")
    ((npl ui native) "lib/npl/ui/native.sld")
    ((npl ui signal) "lib/npl/ui/signal.sld"))
  (native
    ...)
  (tests
    "tests/scheme/smoke.scm"))
```

The exact library list must be derived from the extracted sources. The example
above is illustrative and must not advertise a library that is absent from the
final tree. The standard libraries and runtime ABI come from the selected NPL
toolchain and are not declared as a normal Git package dependency. The package
manifest may declare additional packages only when the UI sources actually
import them. The minimum compatible toolchain version belongs in the package
compatibility and release metadata.

The development sequence is:

```sh
nplup doctor
nplup install tag/v0.2.0
nplup use tag/v0.2.0
npl pkg resolve
npl pkg fetch
npl --locked build
npl --locked test
```

`package.lock` records the exact commit for every Git dependency and the
resolved package and native inputs. It is committed to `npl-ui`. A moved tag
must fail resolution against the old lock until an explicit update is made.
Offline builds may use only verified local source and asset store entries.

For development against the NPL master branch, select the matching toolchain
with `nplup use branch/master` or a full toolchain installation identity. The
release metadata must name the minimum NPL toolchain version before publishing
`npl-ui`.

## Native build boundary

The native package has two independent concerns. The C and Objective-C code
implements the NPL-facing UI ABI. The external wgpu-native distribution
provides the GPU implementation and must be treated as a locked native input.

The package build must:

1. Select a wgpu-native archive by host and target tuple.
2. Verify its SHA-256 before extraction.
3. Store the extracted input content-addressably.
4. Pass the verified root to CMake through an explicit package build variable.
5. Link the static or shared library selected by the NPL native link mode.
6. Record every runtime dylib, shared object, DLL, import library, framework,
   and system library required by the target.
7. Install or stage shaders and icons through package-relative paths.
8. Emit native metadata that the existing NPL driver and evaluator understand.

The package must not download an unpinned GPU SDK from inside an arbitrary
CMake configure step. CMake receives paths to verified inputs prepared by the
package manager. The manifest records host-specific assets and their digests,
including at least Darwin arm64, Darwin x86_64, Linux arm64, Linux x86_64, and
the supported Windows target when the implementation is ready for that host.

The initial platform matrix is limited to platforms that have a complete
window backend and CI coverage. Win32, X11, and AppKit remain separate native
backends. Wayland is a later package task until its event, window, IME, and
surface-lifetime behavior is covered.

The CMake build must consume the installed NPL SDK for `npl.h`, runtime
libraries, generated C layout metadata, and native-package conventions. It must
not include source paths from the NPL repository. Shared builds stage runtime
files beside the consumer or use the platform loader convention already
implemented by the package driver.

## Scheme and native API compatibility

The extraction must preserve the public API for signals, scene trees, SXML
mounting, drawing, text editing, themes, components, and platform handles.
Native handles remain opaque values owned by the UI package. Any runtime
primitive required by the UI package must be identified as a generic runtime
requirement or remain a package-private native binding.

The audit must cover string and bytevector conversion, callback lifetimes,
thread and worker ownership, event-loop shutdown, GC roots around native
callbacks, and static versus shared linking. The package must reject an ABI
combination it cannot support instead of silently selecting a different layout.

## Build and test commands

The package repository should provide these checks through the manifest and
its CI workflow.

```sh
npl --locked pkg check
npl --locked build examples/hello.scm -o build/hello
npl --locked test
```

The test matrix includes:

- Scheme API smoke tests through `npli` and `nplc`.
- A downstream consumer outside both repositories that imports `(npl ui)`.
- A cold module build and a warm build that compiles zero unchanged modules.
- An interface change that recompiles direct consumers.
- A private implementation change that rebuilds the provider and relinks the
  consumer while preserving its interface digest.
- Static and shared native modes.
- Shader and icon staging from a relocated install prefix.
- Headless command and scene tests where the platform permits them.
- One real window and input path on every advertised desktop platform.
- IME, resize, pointer hit testing, text caret, virtual list, async worker,
  and shutdown regression tests from PR #23.
- Native sanitizer and leak checks for the package's C and Objective-C code.
- A locked offline build after all required inputs have been prefetched.
- Moved-tag rejection and explicit lock update behavior.

The NPL CI job that builds the toolchain must run before package validation.
Package validation uses the produced `nplc` and `npli` artifacts through the
Linux gate artifact flow. It must not rebuild a separate compiler through an
independent SSA relay.

## Migration tasks

| ID | Task | Depends on | Acceptance criteria |
| --- | --- | --- | --- |
| UI-01 | Inventory PR #23 files and classify generic versus UI-specific code | — | Every moved file has an owner and no unresolved include or linker input |
| UI-02 | Freeze the public Scheme library names and compatibility surface | UI-01 | A downstream import list compiles before and after extraction |
| UI-03 | Create `npl-lang/npl-ui` with manifest, license, notices, and package layout | UI-01 | `npl pkg check` validates the package from an empty checkout |
| UI-04 | Move Scheme libraries and examples | UI-02, UI-03 | `npl --locked build` compiles a consumer outside the repository |
| UI-05 | Move native sources, headers, shaders, icons, and generators | UI-01, UI-03 | No CMake path refers to the NPL checkout |
| UI-06 | Add verified wgpu-native input declarations for each supported host | UI-03 | Fetch verifies each archive and offline fetch uses the locked digest |
| UI-07 | Implement package-native CMake targets and metadata | UI-05, UI-06 | Static and shared consumers link and stage runtime files correctly |
| UI-08 | Port UI Scheme, native, and headless tests | UI-04, UI-05 | Package CI passes cold, warm, offline, and relocated-prefix checks |
| UI-09 | Port signal formalization and connect it to package CI | UI-04 | Lean checks use the package source and pass with the built toolchain |
| UI-10 | Remove UI-specific sources from the main repository | UI-08, UI-09 | Main NPL CI has no duplicate UI implementation or broken fixtures |
| UI-11 | Tag the first `npl-ui` release and update a consumer lockfile | UI-10 | A clean consumer resolves the tag to its recorded commit and builds |
| UI-12 | Publish migration and compatibility notes | UI-11 | Existing users have an upgrade path and package commands are documented |

## Release gates

Extraction is complete when a clean consumer repository can install the
required toolchain with `nplup`, resolve `npl-ui` with `npl pkg resolve`, fetch
all locked sources and native assets, and build through `npl --locked` without
access to the NPL source tree.

The first `npl-ui` tag must be created only after the package CI has passed on
every advertised host, the downstream consumer has passed both static and
shared checks where supported, and the lockfile and third-party notices are
committed. The NPL repository may then remove PR #23's UI implementation in a
separate cleanup change after the tagged package is consumable.
