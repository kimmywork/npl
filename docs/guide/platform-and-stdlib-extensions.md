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
