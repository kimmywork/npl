# Implemented SRFIs

This is an inventory of available imports and core language extensions, not a claim that every optional case of each SRFI is implemented. Use an `(npl ...)` name in NPL-specific software and an `(srfi ...)` name when targeting the same SRFI across implementations. Import one version of a library rather than relying on how another Scheme handles duplicate bindings.

## Library and language support

Rows with a canonical library have an `(srfi N)` import unless the note specifies a different route. The `lib/srfi/` alias and the owning library under `lib/npl/` are the sources of truth for exports. Language-core extensions do not necessarily have an import of their own.

| SRFI | Canonical library | Scope or exception |
| --- | --- | --- |
| [1: Lists](https://srfi.schemers.org/srfi-1/srfi-1.html) | `(npl list)` |  |
| [4: Homogeneous numeric vectors](https://srfi.schemers.org/srfi-4/srfi-4.html) | `(npl data typed-vector)` | Procedure subset; only `#u8(...)` literal syntax. |
| [13: Strings](https://srfi.schemers.org/srfi-13/srfi-13.html) | `(npl string)` |  |
| [14: Character sets](https://srfi.schemers.org/srfi-14/srfi-14.html) | `(npl char-set)` |  |
| [18: Multithreading](https://srfi.schemers.org/srfi-18/srfi-18.html) | `(npl thread)` | Native OS threads; virtual threads are a separate NPL library. |
| [19: Time and dates](https://srfi.schemers.org/srfi-19/srfi-19.html) | `(npl time)` | No leap-second table or timezone-name database. |
| [27: Random bits](https://srfi.schemers.org/srfi-27/srfi-27.html) | `(npl random)` |  |
| [37: Argument folding](https://srfi.schemers.org/srfi-37/srfi-37.html) | `(npl cli args-fold)` |  |
| [41: Streams](https://srfi.schemers.org/srfi-41/srfi-41.html) | `(npl data stream)` |  |
| [44: Collections](https://srfi.schemers.org/srfi-44/srfi-44.html) | `(npl data collection)` |  |
| [46: `syntax-rules` extensions](https://srfi.schemers.org/srfi-46/srfi-46.html) | See note | Core support for tail patterns and custom ellipsis; feature `srfi-46`, no `(srfi 46)` library. |
| [47: Arrays](https://srfi.schemers.org/srfi-47/srfi-47.html) | `(npl data array)` | Includes `#nA(...)` literals (rank 1 to 32). |
| [48: Formatting](https://srfi.schemers.org/srfi-48/srfi-48.html) | `(npl format)` |  |
| [64: Test suites](https://srfi.schemers.org/srfi-64/srfi-64.html) | `(npl test)` | NPL's suite API; see [framework notes](testing.md#unit-test-framework). |
| [88: Keyword objects](https://srfi.schemers.org/srfi-88/srfi-88.html) | `(npl keyword)` | `#:name` works by default; trailing-colon syntax is opt-in. |
| [89: Optional and named parameters](https://srfi.schemers.org/srfi-89/srfi-89.html) | See note | Core `define*` and `lambda*`; no `(srfi 89)` library. Positional scanning is Guile-compatible. |
| [95: Sorting and merging](https://srfi.schemers.org/srfi-95/srfi-95.html) | `(npl sort)` | Shares implementation with SRFI 132. |
| [105: Curly infix](https://srfi.schemers.org/srfi-105/srfi-105.html) | `(npl infix)` | Reader directive plus helper library; mixed operators delegate to `$nfx$`. |
| [106: Basic sockets](https://srfi.schemers.org/srfi-106/srfi-106.html) | `(npl net socket)` | Native import works; the standalone `npli` import can fail with `orgasm: failed to compile expression`. Nonzero send/receive flags are not supported. Use [`(npl net)`](../guide/net-and-web.md) for TCP in both modes. |
| [111: Boxes](https://srfi.schemers.org/srfi-111/srfi-111.html) | `(npl data box)` |  |
| [113: Sets and bags](https://srfi.schemers.org/srfi-113/srfi-113.html) | `(npl data set)`, `(npl data bag)` |  |
| [115: Regular expressions](https://srfi.schemers.org/srfi-115/srfi-115.html) | `(npl regexp)` |  |
| [125: Hash tables](https://srfi.schemers.org/srfi-125/srfi-125.html) | `(npl hashtable)` |  |
| [128: Comparators](https://srfi.schemers.org/srfi-128/srfi-128.html) | `(npl comparator)` |  |
| [130: String cursors](https://srfi.schemers.org/srfi-130/srfi-130.html) | `(npl string cursor)` |  |
| [132: Sorting](https://srfi.schemers.org/srfi-132/srfi-132.html) | `(npl sort)` |  |
| [133: Vectors](https://srfi.schemers.org/srfi-133/srfi-133.html) | `(npl vector)` |  |
| [140: Immutable strings](https://srfi.schemers.org/srfi-140/srfi-140.html) | `(npl string immutable)` |  |
| [146: Mappings](https://srfi.schemers.org/srfi-146/srfi-146.html) | `(npl data map)` |  |
| [149: `syntax-rules` template extensions](https://srfi.schemers.org/srfi-149/srfi-149.html) | See note | Core support; `(srfi 149)` is a feature-detection library. |
| [158: Generators and accumulators](https://srfi.schemers.org/srfi-158/srfi-158.html) | `(npl data generator)` |  |
| [161: Unifiable boxes](https://srfi.schemers.org/srfi-161/srfi-161.html) | `(npl data unifiable-box)` |  |
| [170: POSIX](https://srfi.schemers.org/srfi-170/srfi-170.html) | `(npl unix)` | See [POSIX boundaries](../guide/posix.md); buffer-mode selection does not override the host default. |
| [175: ASCII](https://srfi.schemers.org/srfi-175/srfi-175.html) | `(npl ascii)` |  |
| [178: Bitvectors](https://srfi.schemers.org/srfi-178/srfi-178.html) | `(npl data bitvector)` |  |
| [180: JSON](https://srfi.schemers.org/srfi-180/srfi-180.html) | `(npl json)` |  |
| [181: Custom and transcoded ports](https://srfi.schemers.org/srfi-181/srfi-181.html) | `(npl port custom)` |  |
| [189: Maybe and Either](https://srfi.schemers.org/srfi-189/srfi-189.html) | `(npl data option)` |  |
| [192: Port positioning](https://srfi.schemers.org/srfi-192/srfi-192.html) | `(npl port position)` |  |
| [193: Command line](https://srfi.schemers.org/srfi-193/srfi-193.html) | `(npl cli command-line)` |  |
| [194: Random data generators](https://srfi.schemers.org/srfi-194/srfi-194.html) | `(npl random generator)` |  |
| [195: Multiple-value boxes](https://srfi.schemers.org/srfi-195/srfi-195.html) | `(npl data multiple-value-box)` |  |
| [196: Ranges](https://srfi.schemers.org/srfi-196/srfi-196.html) | `(npl data range)` |  |
| [226: Control features](https://srfi.schemers.org/srfi-226/srfi-226.html) | See note | Composite `(srfi 226)` and [component libraries](#srfi-226-components). |
| [230: Atomics](https://srfi.schemers.org/srfi-230/srfi-230.html) | `(npl atomic)` | Sequentially consistent and pair operations are not promised to be lock-free. |
| [252: Property testing](https://srfi.schemers.org/srfi-252/srfi-252.html) | `(npl test property)` |  |
| [275: URI, IRI, and paths](https://srfi.schemers.org/srfi-275/srfi-275.html) | See note | Component imports only; see [URI components](#srfi-275-components). |

## SRFI 226 components

The composite library is available. If also importing `(scheme base)` or `(scheme lazy)`, choose component imports or explicit `only`/`prefix` import sets to avoid conflicting control, parameter, or promise bindings.

| `(srfi 226 …)` suffix | `(npl control …)` suffix | Role |
| --- | --- | --- |
| `prompt` | `prompts` | Prompt tags and aborts |
| `continuation` | `continuations` | Delimited continuations and barriers |
| `inspection` | `inspection` | Continuation predicates |
| `shift-reset` | `shift-reset` | Shift and reset forms |
| `continuation-mark` | `marks` | Tail-preserving dynamic marks |
| `parameter` | `parameters` | Shared-cell and thread parameters, parameterizations |
| `fluid` | `fluids` | Lexical wrappers over parameters |
| `thread-local` | `thread-locals` | Logical-thread storage |
| `promise` | `promises` | Concurrent, parameterization-capturing promises |
| `condition` | `conditions` | Compound conditions |
| `exception` | `exceptions` | Exception handling |
| `time` | `time` | Absolute time helpers |
| `thread` | `threads` | Multiple-value joins and interrupts |

## SRFI 275 components

Import `(srfi 275 iri)`, `(srfi 275 uri)`, `(srfi 275 normalize)`, `(srfi 275 path)`, and `(srfi 275 utils)` as needed. They map to the corresponding `(npl uri …)` library, with `(srfi 275 uri)` backed by `(npl uri rfc3986)`. There is no bare `(srfi 275)` import.

## Updating the inventory

Add an entry when an import or core extension lands, name a known subset explicitly, and link to regression coverage when behavior is non-obvious. An upstream specification or a planning note alone does not establish support. For the standard Scheme libraries, see the [R7RS-small compatibility report](r7rs-conformance.md).

## Verify what an advertised SRFI means

A core feature identifier, an importable library, and complete behavior under every permitted input are different things. For example, SRFI 46 extends the macro expander without a library to import; SRFI 149 has a feature-detection library as well as core behavior. SRFI 275 is a family of component imports. By contrast, the common case of a library alias re-exports bindings from a canonical NPL library. Verify the owning implementation and each alias export rather than putting an approximate implementation in both places.

### Check the exact surface before adding a dependency

- **Strings and collections**: SRFI 130 uses cursor-based operations and SRFI 140 includes immutable string operations. Use [Choosing data libraries](../guide/platform-and-stdlib-extensions.md) to compare hash tables, persistent hash collections, ordered mappings, arrays and numeric vectors. Similar names do not guarantee the same representation or mutation contract.
- **Concurrency**: SRFI 18 joins and SRFI 226 joins differ in timeout and result conventions. See [Threads](../guide/thread.md) before mixing imports. Virtual threads are NPL's own extension; a standard threads import alone does not provide their constructors.
- **Reader and macro extensions**: Test feature detection, source syntax, and the relevant reader separately. A directive interpreted by a port does not imply the compiler accepts arbitrary registered directives. See the [reader reference](reader.md) for SRFI 105 and dynamic directives, and [Macros](../guide/macros.md) for macro extensions.
- **Portability and partial implementations**: Library presence alone does not tell you if an FFI backend, host OS feature, or networking mode is usable. Check stated limitations, and run a concrete example in each execution path you plan to support.

### Update the evidence when adding or changing an alias

Record the canonical library name and specific imports, including suffixes when applicable. Run the [library metadata and export origin checks](testing.md#check-library-metadata) when export ownership changes. Add a client or fixture that imports the public name twice in the relevant forms (canonical name and alias, where appropriate), and verify that both resolve to the intended binding rather than two definitions. If a reader feature is advertised, include a case that distinguishes recognition from behavior. For features implemented in only one lane, report the limit instead of treating a passing native test as a passing evaluator result.
