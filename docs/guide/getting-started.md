# Getting Started

Install NPL, try an expression, and build a program. You do not need a package manifest to run a single Scheme file.

## Install on Linux or macOS

NPL supports Linux (x86-64 and AArch64) and macOS (Apple Silicon). Install a C compiler, CMake 3.20 or newer, Ninja, Git, and curl. Then run:

```sh
curl -fsSL https://npl.kimmy.fun/install.sh -o install-npl.sh
# Review the installer before running it.
sh install-npl.sh
export PATH="${NPL_HOME:-$HOME/.npl}/dist/current/bin:${NPL_HOME:-$HOME/.npl}/bin:$PATH"
nplup doctor
npl --version
```

Add the export to your shell profile if you want the toolchain available in new terminals. If a binary is not found, check `nplup show` and confirm that the active toolchain's `bin` directory is on `PATH`.

## Run a single file

Save this as `hello.scm`. The imports bring the core language and output procedures into scope; the last two forms run at the top level, so there is no special `main` procedure.

```scheme
(import (scheme base) (scheme write))
(display "Hello, NPL!")
(newline)
```

```sh
npli hello.scm
nplc hello.scm -o hello
./hello
```

Both runs print `Hello, NPL!`. Use `npli` to iterate without an explicit build, and `nplc` when you need an executable. To try the expressions interactively, run `npli` and enter the same imports followed by the two expressions.

## Start a project

```sh
npl init hello-app
cd hello-app
npl run
npl build
./build/hello-app
```

`npl init` creates `src/main.scm` and `package.meta`. The manifest declares a tool named `hello-app`, so `npl run` can select it without a name. `npl run` builds and executes a temporary binary; `npl build` leaves a binary you can run again. When you need dependencies or another library, follow [Packages and native packages](native-packages.md).

Next: read the [NPL Primer](npl-primer.md), then put reusable code in a [library](libraries.md).
