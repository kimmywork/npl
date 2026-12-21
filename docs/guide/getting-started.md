# Getting Started

Install NPL, try an expression, and build a program. You do not need a package manifest to run a single Scheme file.

## Install on Linux or macOS

NPL supports Linux (x86-64 and AArch64) and macOS (Apple Silicon). Install a C compiler, CMake 3.20 or newer, Ninja, Git, and curl. Then install NPL with one command:

```sh
curl -fsSL https://npl.kimmy.fun/install.sh | sh
```

After installation, add the tools to your current shell and check the installation:

```sh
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

## Make a small command-line tool

Replace the starter app's `src/main.scm` with this program. Its argument parser separates the program name from user arguments, so it behaves the same when evaluated or compiled.

```scheme
(import (scheme base) (scheme process-context) (scheme write))

(define args (cdr (command-line)))
(cond ((null? args)
       (display "usage: hello-app NAME\n" (current-error-port))
       (exit 2))
      (else
       (display (string-append "Hello, " (car args) "!"))
       (newline)))
```

```sh
npl run hello-app Ada
npl build hello-app -o hello-app
./hello-app Ada
npli src/main.scm Ada
```

Each successful call prints `Hello, Ada!`. Run `./hello-app` without a name to see a usage message on stderr and status 2. Try `npl repl`, import `(scheme base)` and `(scheme process-context)`, and inspect `(command-line)`; interactive input is not the same as a new invocation of your tool. For argument classification rather than direct list processing, see the command-line and argument-folding entries in the [SRFI inventory](../reference/srfis.md).

## Know which kind of failure you have

1. If your shell says a command is not found, check `command -v npl npli nplc nplup` and your `PATH` before reinstalling anything.
2. If `npli` works but the project command cannot find a dependency, run the command from the project directory and inspect `package.meta` and `package.lock`. Use [the package guide](native-packages.md) to add a library.
3. If both tools reject a form, read the first diagnostic and reduce the source to an explicit import and the expression that fails. Use [Rainbow](toolchain/rainbow.md) for delimiters, and [Lint](toolchain/lint.md) for project rules. Neither replaces evaluation or testing.
4. If only native compilation fails, preserve that output and try the standalone `nplc` command from [Toolchain](toolchain/toolchain.md). Do not assume reinstalling fixes a compilation or linking error.
