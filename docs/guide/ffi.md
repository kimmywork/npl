# Call C from NPL

Use `define-c-function` for a C API with supported plain types. Use `define-c-primitive` only when the C function intentionally works with the NPL runtime's `NplVal` ABI. Neither requires changing the compiler.

## Call an ordinary C function

Save as `absolute.scm`:

```scheme
(import (scheme base) (scheme write))

(define-c-function c-abs "abs" (int) -> int)
(write (c-abs -7))
(newline)
```

```sh
nplc absolute.scm -o absolute
./absolute
```

This prints `7`. `nplc` generates a type-converting stub and links it with the program. Since `abs` is in libc, no extra library flag is needed. With another library, add `-L DIR -l NAME` to the compile command. The stub validates the Scheme argument before calling C; e.g., a fraction is not a valid C `int`.

## Run the same program in npli

`npli` needs the stub as a shared library. Set `NPL_PREFIX` to your installed SDK prefix, such as `$HOME/.npl/dist/current`, then run on Linux:

```sh
nplc --emit=c-stubs absolute.scm -o stubs.c
cc -std=c99 -I "$NPL_PREFIX/include/npl" -shared -fPIC -o libstubs.so stubs.c
npli -l ./libstubs.so absolute.scm
```

On macOS use `-dynamiclib -undefined dynamic_lookup` in place of `-shared -fPIC` and `libstubs.dylib` for the filename. Regenerate the shared stub when its declaration changes.

## Manage native ownership

`string` arguments are temporary UTF-8 copies; C must not retain them. `pointer` represents an address, not an owned Scheme object; collecting the box does not free the pointed-to memory. Pair each successful acquisition with its corresponding C release function, using `with-resource` from `(npl ffi)` for scoped ownership. `pointer-out` returns the output as an additional Scheme value, so check the status before using the pointer.

If you need to call NPL from C, do not assume the typed FFI can create a callback. For native packages and files that travel with your application, see [Packages and native packages](native-packages.md). For the supported types, GC roots, barriers, and ownership model, see [Native ABI and ownership](../reference/native-abi.md).
