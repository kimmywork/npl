# Guides

Learn NPL by running small programs. Each guide starts with a task, shows the imports and commands, and explains when to reach for that tool or library.

## Start here

1. [Getting Started](getting-started.md): Install NPL and run your first native program.
2. [NPL Primer](npl-primer.md): Learn Scheme syntax, procedures, recursion, and macros.

## Language fundamentals

- [Libraries and imports](libraries.md): Share code between programs with `define-library`.
- [Records, multiple values, and errors](program-structure.md): Model data and handle expected failures explicitly.
- [Dynamic scope and control](control.md): Use parameters for scoped settings and prompts for local exits.
- [Macros](macros.md): Build hygienic syntax, from conditional evaluation to procedural transformers.

## Common libraries

- [Files, ports, and paths](io.md): Read text, write reports, and manage file ownership.
- [Networking and async I/O](net-and-web.md): Build a TCP echo round trip.
- [Concurrency](thread.md): Start and join native or virtual threads; use [atomics](atomic.md) for a shared counter.
- [Web and data](web.md): Serve and fetch JSON over HTTP; parse URI and XML data.
- [Choosing data libraries](platform-and-stdlib-extensions.md), [Time](time.md), and [POSIX](posix.md): Pick the right types, clocks, and operating-system interfaces.

## Toolchain and extensions

- [Toolchain](toolchain/toolchain.md): Choose between `npl`, `nplc`, `npli`, and `nplup`.
- [Lint](toolchain/lint.md), [Rainbow](toolchain/rainbow.md), [Tests and coverage](toolchain/testing.md), and [Profiling](toolchain/profiling.md): Develop and diagnose your own programs.
- [Packages and dependencies](native-packages.md) and [C FFI](ffi.md): Extend your application without modifying NPL.
