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

## Build an NplVal primitive and link it both ways

```scheme
(define-c-primitive (name (param type) ...) result-type ["c-symbol"])
```

- `name` becomes a procedure taking one argument per parameter. It can be
  called, passed as a value (`(map clamp xs los his)`), and exported from a
  library; `import` with `only`, `prefix`, `rename`, and `except` treat it
  like any other binding.
- `c-symbol` is the C function's name. Without it, the name follows the
  runtime naming rule: an `npl_` prefix is kept as is; otherwise the symbol
  is `npl_` plus the name with `->` written `_to_`, a final `?` written `_p`,
  `!` dropped, and `-` written `_`. So `string-trim` is `npl_string_trim` and
  `char-upcase?` is `npl_char_upcase_p`. The symbol must be a C identifier.
- Types (both parameter and result) come from this set: `any`, `pair`,
  `fixnum`, `index`, `integer`, `number`, `real`, `char`, `string`, `symbol`,
  `vector`, `bytevector`, `procedure`, `port`, `boolean`. They are recorded
  for later use and not checked; the C function validates its arguments.
- The result type `values` declares a function that may return several
  values (`npl_make_values(count, array)`). Such a call is received by
  `call-with-values` or `let-values`; used where one value is required, it
  raises "value context: expected 1 value", as in npli. Other result types
  must return exactly one value. Example: `values.scm` and `values.c` in
  `src/compiler/tests/c-extension/`.
- The declaration is valid at top level only (program body or library
  `begin`) and must precede uses of its name. The name must not already be
  bound in that scope.
- Declaring a symbol that is already registered, by the runtime's built-in
  table or an earlier declaration, reuses it. The operand count must match.

Two expression forms do the same without binding a name:

```scheme
(%c-call "demo_clamp" (fixnum fixnum fixnum) x 0 10)  ; call
(%c-procedure "demo_clamp" (fixnum fixnum fixnum))    ; procedure value
```

### Write the C side

Save this as `clamp.c`. Each argument is a tagged value, not a C integer, so inspect its tag before extracting the number.

```c
#include "npl.h"

/* (clamp x lo hi) on fixnums. */
NplVal demo_clamp(NplVal x, NplVal lo, NplVal hi)
{
    if (!npl_is_fixnum(x)) npl_primitive_error("clamp", "expected a fixnum", x);
    if (!npl_is_fixnum(lo)) npl_primitive_error("clamp", "expected a fixnum", lo);
    if (!npl_is_fixnum(hi)) npl_primitive_error("clamp", "expected a fixnum", hi);
    int64_t value = npl_fixnum_value(x);
    if (value < npl_fixnum_value(lo)) return lo;
    if (value > npl_fixnum_value(hi)) return hi;
    return x;
}
```

Rules, all from `npl.h` (installed as `PREFIX/include/npl/npl.h`; in a
checkout, `runtime/npl.h`):

- **Signature.** `NplVal f(NplVal, ...)` with exactly the declared number of
  arguments, returning one `NplVal`. Return `npl_nil()` when there is no
  useful result. Values: `npl_fixnum(n)`/`npl_fixnum_value(v)`,
  `npl_true()`, `npl_false()`, `npl_char(c)`, `npl_string(bytes, length)`,
  `npl_cons(a, d)`, and the predicates `npl_is_fixnum`, `npl_is_char`,
  `npl_is_ptr`, `npl_is_nil`. Other runtime entry points declared in
  `npl.h` (for example `npl_string_append`, `npl_vector_ref`) can be called
  directly.
- **Errors.** Reject a bad argument with
  `npl_primitive_error(who, message, irritant)`. It does not return: it
  raises an R7RS error object that `guard` and `with-exception-handler`
  catch, with message `"who: message"` and irritants `(irritant)`. Do not
  `exit` or `abort` for argument errors. `npl_primitive_file_error` raises a
  `file-error?` object the same way. Runtime internals and reentrant C callers
  instead use the non-`longjmp` `*_status` primitives (`0` on success, `1`
  with an error record in `*out`) documented in
  [Native ABI and ownership](../reference/native-abi.md#error-propagation-and-status-code-primitives).
- **Garbage collection.** The collector is non-moving and scans the C stack
  conservatively, so `NplVal` locals and arguments stay valid across
  allocation (`npl_cons`, `npl_string`, ...). Two cases need care:
  - A value kept beyond the call, in a C global or a `malloc` block, must be
    registered with `npl_gc_root(&slot)` (and `npl_gc_unroot` when done).
  - A store of an `NplVal` into an existing heap object must be followed by
    `npl_gc_write_barrier(object, value)`, as the runtime's own mutators do.
    Without it a minor collection can free the stored value. Running the
    program with `NPL_GC_VERIFY=1` checks for missing barriers.
- **C pointers.** `npl_pointer(address)` boxes a C address as an NPL
  pointer value and `npl_pointer_address(value, who)` returns it, raising
  "who: expected a pointer" for any other value. The collector never
  follows or frees the address; see [pointer ownership](#follow-the-ownership-of-a-c-pointer).
- **Synchronous only.** The function must return normally or raise through
  `npl_primitive_error`. It must not call NPL procedures, capture
  continuations, or `longjmp` itself.

### Build and load the library

Save this as `main.scm` next to `clamp.c`. The failed call is deliberately caught in Scheme so you can verify that the C argument check reports a normal condition.

```scheme
(import (scheme base) (scheme write))

(define-c-primitive (clamp (x fixnum) (lo fixnum) (hi fixnum)) fixnum "demo_clamp")
(write (clamp 12 0 10))
(newline)
(write (guard (e ((error-object? e) (error-object-message e)))
         (clamp 'not-a-number 0 10)))
(newline)
;; 10
;; "clamp: expected a fixnum"
```

Build the C functions into a library and name it with `-l`; `-L` adds a
search directory. Both take the value attached (`-lclamp`) or as the next
argument (`-l clamp`), and are passed to the linker in order, before the
runtime archive:

```bash
cc -std=c99 -I "$NPL_PREFIX/include/npl" -c clamp.c
ar rcs libclamp.a clamp.o
nplc main.scm -L . -l clamp -o main
./main
```

A library the C functions themselves use is linked the same way
(`-l sqlite3`). Alternatively, compile the program to an object and link it
yourself:

```bash
nplc -c main.scm                                   # main.o
cc -o main main.o clamp.o PREFIX/lib/npl/libnpl_runtime.a -lm
```

Use `-I PREFIX/include/npl` for an installed toolchain, or the checkout's
`runtime/`. On macOS `-lm` is part of libSystem and may be omitted.

### Running Under npli

Build the same C file as a shared library and load it with `npli -l`
before the program:

```bash
cc -std=c99 -I "$NPL_PREFIX/include/npl" -dynamiclib -undefined dynamic_lookup \
    -o libclamp.dylib clamp.c                      # macOS
cc -std=c99 -I "$NPL_PREFIX/include/npl" -shared -fPIC -o libclamp.so clamp.c   # Linux
npli -l ./libclamp.so main.scm    # on macOS, use ./libclamp.dylib
```

- The path goes to `dlopen` unchanged: a name without a slash
  (`-l libclamp.so`) is searched for by the system loader
  (`LD_LIBRARY_PATH`, `DYLD_LIBRARY_PATH`), unlike `nplc -l clamp`.
- `-l` may be repeated; each library is loaded with global symbols in
  order, so a later library can use an earlier one's functions.
- The library calls runtime functions (`npl_cons`, `npl_primitive_error`)
  through npli itself, which exports the whole runtime. Do not link the
  library against `libnpl_runtime.a`: it would get a second runtime with
  its own heap.
- A declaration binds its name when evaluated, so the function must be
  loaded by then. `%c-call` and `%c-procedure` also work in `eval`.
- npli calls functions of at most 8 arguments.

The complete example is `src/compiler/tests/c-extension/` (`main.scm`,
`clamp.c`, `expected.out`). `tools/check-full-compiler.scm` links it by hand,
`(tools toolchain)` exercises `-L`/`-l`, and `(tools repl-suites)` runs it
under `npli -l`.

## Match the exact C signature

```scheme
(define-c-function name "c_symbol" (type ...) -> result)
```

`name` becomes a procedure calling the C function `c_symbol`, declared with
plain C types; the C code needs no `npl.h`. Like `define-c-primitive`, the
declaration is top level only, and `name` can be called, passed as a value,
and exported.

| Type | C type | NPL argument | NPL result |
|---|---|---|---|
| `int`, `long`, `int64` | `int`, `long`, `int64_t` | exact integer in range | exact integer |
| `size_t` | `size_t` | non-negative exact integer in range | exact integer |
| `double` | `double` | real number | flonum |
| `bool` | `bool` | any value; only `#f` is false | `#t` or `#f` |
| `string` | `const char *` | string without a null character, passed as a UTF-8 copy | a copy of the text; `NULL` is `#f` |
| `pointer` | `void *` | pointer value | pointer value |
| `pointer-out` | `void **` | none: the stub passes a local slot | the slot's pointer, after the result |
| `void` | `void` (result only) | | the unspecified value |

A function with `pointer-out` arguments, or with a `void` result and two or
more of them, returns several values: the C result unless `void`, then each
output in order.

```scheme
(define-c-function sqlite-open "sqlite3_open" (string pointer-out) -> int)
(define-c-function sqlite-close "sqlite3_close" (pointer) -> int)

(let-values (((status db) (sqlite-open "x.db")))
  (unless (= status 0)
    (unless (pointer-null? db) (sqlite-close db))
    (error "sqlite3_open failed" status))
  (with-resource (db db sqlite-close)
    ...))
```

Each argument is checked before the C function runs; a bad one raises an
error object such as `add: expected an exact integer that fits C int`.
String copies are freed after the call, so a C function must not keep a
`const char *` argument. A `string` result is copied; ownership of the C
memory stays with the library.

## Follow the ownership of a C pointer

`(npl ffi)` exports pointer operations and `with-resource`:

| Procedure | Result |
|---|---|
| `(pointer? x)` | `#t` for a pointer value |
| `(pointer-null? p)` | `#t` for the null address |
| `(null-pointer)` | a pointer to address 0 |
| `(pointer->integer p)` | the address as an exact integer |

`eqv?` and `equal?` compare pointers by address; `write` shows
`#<pointer 0x...>`. There is no finalizer: the collector frees the pointer
box, never what it points to. Release a C resource by calling the C
library's own function, deterministically with `with-resource`:

```scheme
(import (scheme base) (npl ffi))
(define-c-primitive (db-open (path string)) any "demo_db_open")
(define-c-primitive (db-close (db any)) any "demo_db_close")

(with-resource (db (db-open "x.db") db-close)
  (query db))
```

`(with-resource (name init release) body ...)` binds `name` to `init`, runs
`body`, and calls `(release name)` exactly once when control leaves `body`:
normal return, a raise caught outside it, an escape through a
continuation, or `exit` (R7RS 6.14; `emergency-exit` runs nothing).
Re-entering `body` through a continuation does not acquire or release the
resource again, so a body re-entered after its release must not use it.

### Foreign Memory

`foreign-alloc` owns a zero-filled `malloc` block. The alignment argument is
a power of two; it defaults to 16 and smaller requests are rounded up to the
platform pointer alignment. Free the block with `foreign-free` or
`with-resource`; there is no finalizer.

| Procedure | Result |
|---|---|
| `(foreign-alloc size [alignment])` | zero-filled owned pointer |
| `(foreign-free p)` | release an owned pointer; views are rejected |
| `(foreign-size p)` | remaining bytes, or 0 when unknown |
| `(foreign-copy p size [alignment])` | owned copy of `size` bytes |
| `(pointer+offset p offset)` | view at byte offset; shares, does not own |
| `(pointer-offset p)` | byte offset from the allocation base |
| `(pointer-ref p type [offset])` | typed load |
| `(pointer-set! p type value [offset])` | typed store |
| `(c-type-size type)` | byte width of a C type |

`type` is `u8 u16 u32 u64 i8 i16 i32 i64 float double pointer`. The typed
forms `pointer-ref-u8`, `pointer-ref-i64`, `pointer-set-double!`, and so on
omit the type symbol. Loads and stores check a view's known bounds and natural alignment. An address imported from C can have unknown size, so the runtime cannot verify its extent. Never use a freed pointer, including through an alias.

```scheme
(import (scheme base) (npl ffi))

(with-resource (p (foreign-alloc 16) foreign-free)
  (pointer-set-u32! p #x11223344 0)
  (pointer-set-double! p 2.5 8)
  (list (pointer-ref-u32 p 0) (pointer-ref-double p 8)))
```

Foreign memory holds C scalars and addresses only. Never store an `NplVal`
there: the collector neither scans nor frees foreign memory, and a pointer
stored in it does not keep an NPL object alive. Reading a `pointer` slot
returns an address-only pointer with unknown size.

### C Structs

`define-c-struct` is a top-level declaration. It reads the layout from
`c-struct-layouts.meta` when present (generated at build time by
`nplc --emit=c-structs`, or installed with a native package) and otherwise
compiles and runs a tiny `sizeof`/`offsetof` probe (using `NPL_CC`, else
`CC`, else `cc`). The declaration binds the name to a quoted layout
descriptor. Only pointers to structs cross the FFI boundary; by-value
structs are out of scope. `NPL_C_STRUCT_LAYOUTS` is a colon-separated search
path of explicit cache files for packages that ship their own layouts; the
build/install core cache is still consulted after them, so a package file
that lacks `timespec` or `tm` does not hide the core layouts.

```scheme
(define-c-struct timespec
  "struct timespec"
  (tv_sec long)
  (tv_nsec long))

(define-c-function time-now "npl_time_now_ts"
  (int struct:timespec) -> int)

(let ((value (make-c-struct timespec)))
  (time-now 0 value)
  (list (c-struct-ref value 'tv_sec)
        (c-struct-ref value 'tv_nsec)))
```

| Procedure | Result |
|---|---|
| `(make-c-struct descriptor)` | allocate a zero-filled view |
| `(free-c-struct view)` | release a view allocated by `make-c-struct` |
| `(c-struct? v)` | predicate |
| `(c-struct-pointer v)` | the underlying pointer |
| `(c-struct-ref v field)` / `(c-struct-set! v field value)` | typed field access |
| `(c-struct-size v)` | `sizeof` the C type |

`make-c-struct` allocates with `foreign-alloc`; release it with
`free-c-struct` or `with-resource`. `(npl time)` uses `with-resource` for
every temporary `timespec`/`tm` view.

Field types are `u8 u16 u32 u64 i8 i16 i32 i64 int long int64 size_t bool
float double pointer`. A `define-c-function` argument of type
`struct:name` takes a matching live view whose remaining extent covers the C
type; a freed or short view raises before the C call. Generated stubs put
`_GNU_SOURCE`/`_DARWIN_C_SOURCE` first, include only `npl.h` and standard
headers, and pass struct arguments as `void *`, so a libc declaration with
different NPL types still compiles and typedef names such as `ldiv_t` need no
forward declaration.

### C Arrays

A `c-array` is a view `(pointer length type)`; it owns no memory. Accessors
check the index and use the element width. `make-c-array` allocates a new
block, while `c-array` wraps an existing pointer.

| Procedure | Result |
|---|---|
| `(c-array pointer length type)` | view over existing memory |
| `(make-c-array length type [alignment])` | allocate and wrap a view |
| `(c-array? v)` | predicate |
| `(c-array-pointer a)` | the underlying pointer |
| `(c-array-length a)` / `(c-array-type a)` | fields |
| `(c-array-ref a i)` / `(c-array-set! a i v)` | checked element access |
| `(c-array->vector a)` / `(vector->c-array v type [pointer])` | conversion |

```scheme
(let ((a (make-c-array 3 'u32)))
  (vector->c-array '#(10 20 30) 'u32 (c-array-pointer a))
  (foreign-free (c-array-pointer a)))
```

`make-c-array` and `vector->c-array` without a pointer return an owned
view; release it with `(foreign-free (c-array-pointer a))`.
`src/compiler/tests/c-extension/pointers.scm` covers each case.

## Diagnostics

Errors from `nplc` at compile time, and from `npli` (status 70) when the
form is evaluated:

| Message | Cause |
|---|---|
| `define-c-primitive is valid at top level only` | declaration inside a procedure body or expression |
| `unknown C primitive type: T` | type outside the set above |
| `invalid C symbol: S` | symbol is not a C identifier |
| `define-c-primitive: already bound: N` | name already defined or imported in that scope |
| `C primitive declaration conflicts with registered S` | symbol is a built-in or earlier declaration with another operand count, kind, or `values` result |
| `%c-call: argument count differs from its types` | type list and arguments differ in length |

`define-c-function` adds:

| Message | Cause |
|---|---|
| `define-c-function is valid at top level only` | declaration inside a body or expression |
| `malformed define-c-function: ...` | wrong shape, or no `->` before the result |
| `unknown C function type: T` | type outside the table above |
| `void is valid only as a define-c-function result` | `void` argument |
| `pointer-out is valid only as a define-c-function argument` | `pointer-out` result |
| `conflicting define-c-function declarations of S` | one C symbol declared with two signatures |

A symbol with no definition is reported by the `nplc` linker as an undefined
symbol. Under `npli`:

| Message | Cause |
|---|---|
| `C function not found: S (load its library with npli -l PATH)` | no loaded code defines `S` |
| `C stub not found: npl_cfn_S (build stubs with nplc --emit=c-stubs ...)` | a `define-c-function` whose stub library is not loaded |
| `npli calls C functions of at most 8 arguments: S` | more than 8 parameters |
| `npli: cannot load PATH: ...` (status 66) | `dlopen` failed; the loader's reason follows |

## Limitations

- **npli** calls at most 8 arguments, and the declaration must be evaluated
  after its library is loaded (see [Running Under npli](#running-under-npli)).
- **`define-c-function` types** are the [type table](#match-the-exact-c-signature) plus
  `struct:name` pointer arguments: no by-value structs, raw C arrays, `float`,
  or unsigned types other than `size_t`, no callbacks into NPL, and no
  variadic C functions (`printf`). Write an `NplVal` wrapper with
  `define-c-primitive` for anything else.
- **Fixed arity.** No optional or rest parameters.
- **Types are unchecked.** A declared type documents intent. A later step
  may use the cheap ones (`pair`, `fixnum`, `char`, `index`) for inline
  checks, keeping the C checks.

## Practice with an owned buffer and a borrowed view

The following example needs only `(npl ffi)`. It writes through a typed C array view, catches a range error, then lets the owner release the allocation exactly once.

```scheme doc-run
(import (scheme base) (scheme write) (npl ffi))

(with-resource (memory (foreign-alloc 16) foreign-free)
  (let ((view (c-array (pointer+offset memory 4) 3 'u32)))
    (c-array-set! view 0 10)
    (c-array-set! view 2 30)
    (write (list (c-array->vector view)
                 (pointer-offset (c-array-pointer view))
                 (guard (e ((error-object? e) 'out-of-bounds))
                   (c-array-ref view 3))))
    (newline)))
;; (#(10 0 30) 4 out-of-bounds)
```

The starting offset keeps each element naturally aligned and leaves space for three 32-bit values. The view borrows the original pointer; freeing it separately is an error. Read back C-width numbers only after you know the native call succeeded. Values and byte order in foreign buffers follow the host representation; use [binary codecs](platform-and-stdlib-extensions.md#read-and-write-a-binary-record) for a portable wire format.
