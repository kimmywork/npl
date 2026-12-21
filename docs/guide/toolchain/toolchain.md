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
```

`npl` finds the manifest by walking up from the current directory. `npl run TOOL ARG ...` chooses a tool explicitly and passes its arguments. `npl build TOOL -o OUTPUT` keeps the executable at a path you choose. `npl repl` loads the project's library map, not all its libraries; enter the usual `import` forms.

By default, `npl build` reuses compiled module artifacts. Use `npl --no-precompile build TOOL` to compare with a whole-program build. Use `npl cache clean --build` for build caches or `npl cache clean --orgasm` for the evaluator's compiled bytecode cache, rather than deleting the installed SDK.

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

Next: [Lint](lint.md), [Rainbow](rainbow.md), [Tests and coverage](testing.md), or [Profiling](profiling.md).
