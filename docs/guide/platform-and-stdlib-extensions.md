# Choose a data library

Start with ordinary Scheme data when it fits. Use the NPL libraries to describe an operation directly: key lookup, ordered mapping, binary storage, or decimal arithmetic. Import the library at the point where its data model becomes useful.

## Count repeated values in a hash table

```scheme
(import (scheme base) (scheme write) (npl hashtable) (npl comparator))

(define counts (make-hash-table (make-default-comparator)))
(for-each
  (lambda (name)
    (hash-table-set! counts name
      (+ 1 (hash-table-ref/default counts name 0))))
  '(red blue red))
(write (hash-table-ref/default counts 'red 0))
(newline)
```

The output is `2`. The default value lets the first occurrence start from zero without relying on exception handling. A hash table is mutable and its traversal order is not a sorting contract. Use an ordered map if key order matters.

## Pick the representation

| Need | Start with | What to keep in mind |
| --- | --- | --- |
| Ordered key traversal | `(npl data map)` | A comparator defines key order; use a compatible comparator throughout. |
| Compact numeric storage | `(npl data typed-vector)` | Specialize storage to one numeric type; only the `u8` family shares R7RS bytevector literals. |
| Text encoded for exchange | `(npl json)` or `(npl sxml)` | Inspect the [web guide](web.md) for the Scheme representation and decoding step. |
| Explicit fixed precision | `(npl decimal)` and `(npl money)` | Choose a scale and rounding policy at the application boundary; do not model money as binary floats. |
| Unicode transformations | `(npl unicode)` | Normalize only where the data format or comparison policy calls for it. |

For a database integration start with `(npl dbi)` and its driver contract. For lower-level network or TLS operations, start from the working [networking](net-and-web.md) or [web](web.md) example before taking over readiness or the handshake. The [SRFI inventory](../reference/srfis.md) identifies which library names have portable aliases.

## Keep old versions with persistent collections

A mutable hash table is a good fit for a counter owned by one operation. Use `(npl data hash-map)` when another caller needs to keep reading an older version. Updates return a new map and share the untouched branches of a hash-array mapped trie (HAMT). The old map still has the old associations.

```scheme doc-run
(import (scheme base) (scheme write)
        (npl data hash-map) (npl data hash-set) (npl data pvector))

(define old (hash-map 'theme 'light 'page-size 20))
(define new (hash-map-set old 'theme 'dark))
(define missing (hash-set-difference (hash-set 'name 'email)
                                    (hash-set 'name)))
(define history (pvector old))
(define next-history (pvector-push history new))
(write (list (hash-map-ref (pvector-ref next-history 0) 'theme)
             (hash-map-ref (pvector-ref next-history 1) 'theme)
             (pvector-length history)
             (hash-set-contains? missing 'email)))
(newline)
;; (light dark 1 #t)
```

Hash sets make membership, intersection, union, and difference explicit. Their enumeration is not sorted. A persistent vector is indexed, has a fast append path backed by a radix tree and a tail buffer, and supports `pvector-set` and `pvector-pop` without changing the old vector. Start with a map for named settings and a vector for revision history; do not model both as a list just to make copying easy.

Structural sharing is shallow at the value level. If a map stores a mutable bytevector, both snapshots still refer to that bytevector unless you copy it. A `hash-map-builder` is mutable and useful for building an initial map in one owner; after `hash-map-builder-finish`, share the resulting map, not the builder. The builder is no longer writable after finishing. When two threads might publish replacements for the same map, use a mutex or an [atomic CAS loop](atomic.md) to avoid losing an update.

### Choose sorted keys when traversal is part of the result

```scheme doc-run
(import (scheme base) (scheme write)
        (npl comparator) (npl data map))

(define schedule
  (mapping/ordered (make-default-comparator) 30 'close 10 'open 20 'read))
(define revised (mapping-set schedule 20 'write))
(write (mapping-keys revised))
(newline)
(write (list (mapping-ref schedule 20) (mapping-ref revised 20)))
(newline)
;; (10 20 30)
;; (read write)
```

Use `mapping/ordered` and an ordering comparator when you need minimum/maximum keys, ranges, or reproducible key order. Use consistent comparators when combining collections. Keys should not change in ways that affect equality, order, or hashing while they are stored. Sorting printed output from a hash table is also reasonable if ordering is needed only once.

## Shape arrays and pack numeric buffers

An ordinary Scheme vector stores general values and uses one index. An array from `(npl data array)` has a shape and a rank; a matrix has rank two. Use fixed-width typed vectors from `(npl data typed-vector)` or the `(srfi 4)` alias for a compact, homogeneous one-dimensional numeric buffer instead.

```scheme doc-run
(import (scheme base) (scheme write)
        (npl data array) (npl data typed-vector))

(define grid (make-array '#(0) 2 3))
(array-set! grid 45 1 2)
(write (list (array-dimensions grid) (array-ref grid 1 2)))
(newline)

(define samples (u16vector 258 65535))
(define wire (u16vector->bytevector samples 'big))
(bytevector-u8-set! wire 0 0)
(write (list (u16vector->list samples)
             (u16vector->list (bytevector->u16vector wire 0 (bytevector-length wire) 'big))
             (u16vector-byte-length samples)))
(newline)
;; ((2 3) 45)
;; ((258 65535) (2 65535) 4)
```

The array prototype controls the element representation and, for numeric prototypes, the allowed range. `make-shared-array` is a view, so mutations can affect the underlying array. In contrast, typed-vector/bytevector conversions above **copy**, even when the requested order is native. Use explicit `'big` or `'little` for interchange, not `'native`. The `u8` family is the same storage as R7RS bytevectors; code accepting either can share the original bytevector on purpose.

Signed and unsigned vectors support 8, 16, 32, and 64 bits. Integer vectors reject inexact input and values outside the width. `f32`/`f64` keep IEEE representations, including infinities, subnormals, and signed zero. Numeric equality does not distinguish positive and negative zero and is false for NaN, even against itself. The contiguous layout avoids storing a separate Scheme number object in each slot; use `tools/bench_typed_vector.scm` in the source tree to measure your workload rather than assuming a speedup.

## Store and divide amounts exactly

Decimal values pair an exact coefficient with a scale. `"1.50"` and `"1.5"` compare equal, but their scales and formatted output can differ. Parse from text or an exact rational; converting through an inexact float first is not allowed.

```scheme doc-run
(import (scheme base) (scheme write) (npl decimal) (npl money))

(define delta (decimal-add (string->decimal "0.10")
                           (string->decimal "0.20")))
(write (decimal->string delta))
(newline)
(define halfway (string->decimal "2.345"))
(write (map (lambda (mode)
              (decimal->string (decimal-quantize halfway 2 mode)))
            '(half-even half-up truncate)))
(newline)

(define bill (money-parse "USD" "10.00"))
(define shares (money-split bill 3))
(write (map money->string shares))
(newline)
(write (money-amount-minor bill))
(newline)
;; "0.30"
;; ("2.34" "2.35" "2.34")
;; ("3.34" "3.33" "3.33")
;; 1000
```

Round at the boundary that calls for rounding, not after every intermediate value. `decimal-divide` takes a target scale and a policy. Use `unnecessary` when discarded digits are an error, and distinguish `floor` and `ceiling` from truncation on negative amounts. `money-split` and weighted `money-allocate` distribute the remainder in minor units, conserving the total. Currency is part of a money value: adding USD and EUR raises a money condition, and formatting uses the currency's scale rather than assuming cents everywhere. A custom currency can be registered without overriding a built-in currency code.

## Normalize text for its purpose

Display strings, comparison keys, DNS labels, and account handles need different policies. NFC preserves canonical equivalence; NFKC also performs compatibility transformations. Apply a policy consistently either when storing keys or when looking them up, without silently changing display text.

```scheme doc-run
(import (scheme base) (scheme write)
        (npl unicode) (npl idna) (npl precis))

(define decomposed "Cafe\x0301;")
(write (list (string=? decomposed "Café")
             (string-canonical=? decomposed "Café")
             (string-normalize decomposed 'nfc)))
(newline)
(write (domain->ascii "Ｂücher.example"))
(newline)
(write (precis-enforce 'username "Juliet"))
(newline)
;; (#f #t "Café")
;; "xn--bcher-kva.example"
;; "juliet"
```

IDNA uses Unicode 15.1 UTS #46 non-transitional processing, with label checks and contextual and bidirectional validation. Use `domain->ascii` on a host, not on a URI containing a scheme, port, or path; parse a URI first. `domain->unicode` is useful for display and `idna-valid?` for validation. For account text, `precis-enforce` returns the normalized form or raises a structured PRECIS error. Choose among `identifier`, `freeform`, `username`, `nickname`, and `opaque` rather than treating them as interchangeable. NPL's IdentifierClass and FreeformClass use category-based approximations, not the complete RFC 8264 derived-property and contextual tables. Do not equate normalization with identity verification.

## Read and write a binary record

Lengths and offsets in a protocol are usually bytes, not Unicode characters. This example writes a two-byte big-endian size followed by a UTF-8 payload. Using the bytevector builder avoids guessing the output size and treating the wire format as text.

```scheme doc-run
(import (scheme base) (scheme write) (npl binary))

(define payload (string->utf8 "é"))
(define builder (make-bytevector-builder))
(write-u16 builder (bytevector-length payload) 'big)
(write-bytes builder payload)
(define frame (bytevector-builder->bytevector builder))
(define size (bytevector-u16-ref frame 0 'big))
(write (list (hex-encode frame)
             size
             (utf8->string/strict (bytevector-copy frame 2 (+ 2 size)))))
(newline)
;; ("0002c3a9" 2 "é")
```

When decoding external input, check that the header is complete and the reported size fits the remaining bytes before slicing. Choose `utf8->string/strict` for fields that must be valid and `utf8->string/replace` only when loss is acceptable. Use whole-buffer `integer->bytevector`/`bytevector->integer` for integer codecs, and signed or unsigned 16/32/64-bit accessors for fields at specific offsets. Base64, base64url, and hex are encodings, not interchangeable alphabets or protection mechanisms.

### Round-trip an identifier without treating it as text everywhere

The v4/v7 generators use the bundled randomness backend. Run this exercise with the normal TLS-enabled SDK; a build configured with `NPL_ENABLE_TLS=OFF` can still parse and format UUIDs, but cannot generate random UUIDs through the stub backend.

```scheme doc-run
(import (scheme base) (scheme write) (npl uuid))

(define id (uuid-v7))
(write (list (uuid-version id)
             (integer? (uuid-time id))
             (uuid=? id (string->uuid (uuid->string id)))
             (bytevector-length (uuid->bytevector id))))
(newline)
;; (7 #t #t 16)
```

Use v4 when you need random identifiers and v7 when time-based ordering is useful. v7 exposes a millisecond timestamp and NPL coordinates generation within a process, including same-millisecond calls and clock rollback; this does not establish a total order across machines. Neither UUID variant is an authorization token. Use `uuid=?` for value equality, `uuid-nil` if a protocol requires the nil value, and validate parsed strings at the boundary.

## Choose a JSON number policy and navigate nested data

```scheme doc-run
(import (scheme base) (scheme write) (npl decimal) (npl json))

(define bill "{\"unit/price\":0.10,\"rows\":[{\"id\":9007199254740993}]}")
(parameterize ((json-number-type 'exact))
  (let ((data (string->json bill)))
    (write (list (decimal->string (json-pointer-get data "/unit~1price"))
                 (json-pointer-get data "/rows/0/id")
                 (json-pointer-get data "/rows/1/id" 'missing)))
    (newline)))
(parameterize ((json-number-type 'raw))
  (write (json-raw-number-string (string->json "1.2300e+2")))
  (newline))
(display (json-canonicalize (string->json "{\"z\":-0.0,\"a\":[1,true]}")))
(newline)
;; ("0.10" 9007199254740993 missing)
;; "1.2300e+2"
;; {"a":[1,true],"z":0}
```

Use `'inexact` (default) for compatibility with code expecting floating-point fractional values, `'exact` for exact integers and decimals, or `'raw` to keep a number's original token. Use JSON Pointer (`json-pointer-parse`, `json-pointer-format`, `json-pointer-get`) to traverse object keys and array indices. An empty pointer means the whole value. `~1` escapes slash and `~0` escapes tilde; `/` alone names an empty key. A fallback handles missing paths, not malformed pointer syntax, and callers should decide whether missing and JSON null have different meanings.

Canonical output sorts keys by UTF-16 code units, uses deterministic escaping and number serialization, and rejects duplicate keys, non-finite numbers, and cycles. It does not preserve the spelling of numeric tokens; keep raw mode when you need that spelling. Scheme JSON values are not XML trees: use [Web and data](web.md) for parsing an XML document into SXML, where attributes, child elements, and text have distinct structure.

## Insert and query rows through DBI

The library separates a portable Scheme interface (`(npl dbi)`) from the driver. This exercise uses the SQLite driver with an in-memory database. If `sqlite3-available?` is false, install the SQLite shared library supported by your NPL build before running it.

```scheme doc-run
(import (scheme base) (scheme write) (npl dbi) (npl dbi sqlite3))

(dbi-with-connection 'sqlite3 ":memory:"
  (lambda (db)
    (dbi-exec db "CREATE TABLE note (name TEXT UNIQUE, body BLOB)")
    (dbi-with-transaction db
      (lambda (tx)
        (dbi-exec tx "INSERT INTO note VALUES (?, ?)" (list "daily" #u8(1 2)))
        (dbi-exec tx "INSERT INTO note VALUES (?, ?)" (list "weekly" #f))))
    (let ((rows (dbi-query db "SELECT name, body FROM note ORDER BY name")))
      (write rows)
      (newline))
    (write (guard (e ((dbi-error? e) (dbi-error-sqlstate e)))
             (dbi-exec db "INSERT INTO note VALUES (?, ?)" (list "daily" #f))))
    (newline)))
;; (#("daily" #u8(1 2)) #("weekly" #f))
;; "23505"
```

Pass values as parameters instead of building SQL with string concatenation. Result rows are vectors; SQLite NULL is returned as `#f` and BLOBs as bytevectors. For repeated execution use `dbi-prepare`, an explicit bind/step/reset flow or statement helper, and `dbi-finalize` when you own the statement. `dbi-with-connection` closes even on error. Keep exceptions from escaping a transaction only if committing the remaining work is the desired result: a normal return tells `dbi-with-transaction` to commit, while an escaping condition rolls back.

SQLite's structured errors distinguish unique/primary-key violations (`23505`), missing required values (`23502`), foreign keys (`23503`), and CHECK constraints (`23514`). Enable SQLite foreign-key enforcement on connections that depend on it. Busy/locked cases are marked transient; inspect `dbi-error-transient?` and retry only a bounded, safe unit of work. Driver authors can adapt a native error to an alist of fields such as `code`, `sqlstate`, `message`, `constraint`, `table`, and `detail` with `dbi-driver-set-error-info!`. Do not assume every driver populates every field.

## Choose lazy or optional data without inventing a sentinel

A generator is a stateful thunk that yields a value or EOF. Use one to pull records incrementally from an input. An SRFI 41 stream delays the head and tail, allowing a consumer to retain a tail and reuse it. An SRFI 196 range describes indexed data such as a progression or a view of a vector; it supports random access without consuming a cursor.

```scheme doc-run
(import (scheme base) (scheme write)
        (npl data generator) (npl data stream) (npl data range))

(define ids (iota-range 6 10 2))
(define source (range->generator ids))
(write (generator->list (gtake (gfilter (lambda (x) (= (modulo x 4) 0))
                                        source) 2)))
(newline)
(write (range-ref ids 1))
(newline)
(define evens (stream-filter even? (stream-from 1)))
(write (stream->list (stream-take 4 evens)))
(newline)
;; (12 16)
;; 12
;; (2 4 6 8)
```

Bound a generator or stream before converting it to a list. A generator that reads a port cannot outlive the port's owner; consume it inside the I/O scope. A range derived from external storage is not automatically a snapshot. For composed pipelines use `gmap` or `stream-map` and materialize only at the API boundary that needs a concrete collection.

A Maybe distinguishes absence (`nothing`) from a present value (`just`), including a present `#f`. Use Either when you also need a failure value that explains what happened.

```scheme doc-run
(import (scheme base) (scheme write) (npl data option))

(define (fetch key options)
  (let ((pair (assq key options)))
    (if pair (just (cdr pair)) (nothing))))
(define options '((cache . #f) (workers . 3)))
(write (list (maybe-ref/default (fetch 'cache options) 'unset)
             (maybe-ref/default (fetch 'logs options) 'unset)))
(newline)
(write (maybe-ref/default
         (maybe-map (lambda (n) (* n 2)) (fetch 'workers options))
         'unset))
(newline)
;; (#f unset)
;; 6
```

This keeps the distinction in the API instead of relying on an application-wide magic value. Use `maybe-bind` to chain procedures that themselves return Maybe; `maybe-map` expects an ordinary result to wrap. Use `either-bind` with Either-valued steps so the left/failure branch can retain a reason.

## Authenticate bytes with the bundled cryptography library

Binary encoding is useful for moving data between systems, but it does not authenticate data. When two trusted components share a secret, use the library's message authentication API on the exact bytes that will be verified. This example uses a throwaway key and prints only the verification decisions.

```scheme doc-run
(import (scheme base) (scheme write) (npl crypto))

(unless (crypto-available?) (error "install an NPL build with cryptography enabled"))
(define key (crypto-random-bytes 32))
(define original (string->utf8 "batch=42"))
(define tag (crypto-hmac 'sha256 key original))
(define (authentic? bytes supplied-tag)
  (crypto-constant-time=? (crypto-hmac 'sha256 key bytes) supplied-tag))

(write (list (authentic? original tag)
             (authentic? (string->utf8 "batch=43") tag)))
(newline)
;; (#t #f)
```

In an application, get the shared key from your approved secret store rather than generating a new value for every verification. Authenticate the full protocol message, with well-defined framing and byte encoding, before acting on its contents. A MAC does not encrypt the message or stop replay by itself. For passwords use a password-hashing API rather than a message digest; for encrypted storage use an established authenticated-encryption format that owns nonce and key management. NPL's AEAD API reports an authentication failure via a structured crypto error instead of returning partial plaintext. Use [TLS](web.md#use-tls-streams-without-implementing-tls) for transport security rather than building a protocol out of primitives.

## Combine the pieces

Try building a small invoice importer: decode with exact JSON numbers, normalize names only for lookup, aggregate by account in a persistent map, store original text or bytes separately, and write invoices through one DBI transaction. Test a malformed document, an unknown currency, and a duplicate ID. Keep the parsing and normalization tests separate from SQLite tests so the data decisions can be exercised without opening a database.
