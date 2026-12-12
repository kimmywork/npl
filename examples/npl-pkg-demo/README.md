# NPL Package Demo

This sample exposes the `(npl-pkg-demo answer)` library and a command that prints `42`. Its `package.meta` declares the library, command, and test.

## Run the sample

Use an NPL toolchain built from a revision with the `npl` project CLI. From the directory containing `package.meta`, run

```sh
npl --locked run npl-pkg-demo
npl --locked test
npl --locked --precompile build npl-pkg-demo -o build/npl-pkg-demo
./build/npl-pkg-demo
```

Both executions print `42`. The test exits with status 0. Run `npl pkg resolve` after editing `package.meta` and commit the updated `package.lock`.

## Use the library from another project

After publishing this sample and tagging its `0.1.0` revision as `v0.1.0`, add this field to the consumer's schema-3 `package.meta`.

```scheme
(dependencies (github (npl-lang npl-pkg-demo) v0.1.0))
```

Run `npl pkg resolve` in the consumer, then import the library with `(import (npl-pkg-demo answer))`.
