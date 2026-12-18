# Platform & Standard Library Extensions

This guide documents the platform capabilities and standard library extensions
added to NPL across networking, TLS, cryptography, database errors, exact
decimal/money arithmetic, persistent data structures, Unicode/IDNA/PRECIS,
binary/UUID codecs, JSON extensions, and homogeneous typed numeric vectors.

---

## 1. `(npl net)` — Poll Sets, Cross-Thread Wakers, and Non-Blocking I/O

All existing `tcp-*`, `socket-*`, and timeout APIs remain unchanged.

### Poll sets
- `(make-poll-set) -> poll-set`
- `(poll-set? x)`
- `(poll-set-add! ps sock events)` — `events` is a non-empty subset of `'(read write)`. Re-adding an already registered socket updates its interest mask.
- `(poll-set-remove! ps sock)`
- `(poll-set-add-waker! ps waker)` / `(poll-set-remove-waker! ps waker)`
- `(poll-set-wait! ps timeout)` — `timeout` is a non-negative real number of seconds (`0` polls immediately) or `#f` (wait indefinitely), measured against the monotonic clock. Returns `#f` on timeout, or a list of ready entries `((sock events) ... (waker wake) ...)`.
- `(poll-set-close! ps)` — idempotent; releases kernel poll resources without closing registered sockets.

**Concurrency & runtime rules**:
- A `poll-set` is single-owner: at most one thread may call `poll-set-wait!` on a given `poll-set` at a time.
- On virtual threads, `poll-set-wait!` parks on the runtime `io-poller` without pinning a carrier thread; on OS threads, blocking waits are wrapped in `npl_gc_block_begin`/`npl_gc_block_end`.
- Socket handle leases prevent fd-reuse races when another thread closes a registered socket concurrently.

### Cross-thread wakers
- `(make-waker) -> waker`
- `(waker? x)`
- `(waker-set! waker)` — thread-safe, async-signal-safe, performs zero NPL heap allocations; wakes all `poll-set` instances waiting on `waker`.
- `(waker-clear! waker)`
- `(waker-signaled? waker) -> boolean`

**Level-triggered producer/consumer pattern** (avoids lost wakeups):
- **Producer**: mutate shared queue/state first, then call `(waker-set! w)`.
- **Consumer**: when `(poll-set-wait! ps ...)` returns `(w wake)`, call `(waker-clear! w)` first, then drain the shared queue completely before waiting again.

### Non-blocking socket I/O
- `(socket-read-available sock count)` / `(socket-read-available sock bv start end)` — never parks; returns bytes read (or bytevector), `0` on EOF, or `'would-block` if no data is immediately available.
- `(socket-write-available sock data)` / `(socket-write-available sock bv start end)` — never parks; returns bytes written (may be partial) or `'would-block` if the kernel send buffer is full.

---

## 2. `(npl tls)` — Server Mode & Async Memory-BIO Session Engine

All existing synchronous client APIs (`tls-connect`, `tls-wrap-client`, `tls-read*`, `tls-write*`) are preserved.

### Server configuration & atomic reload
- `(make-tls-server-config #:certificate-chain ... #:private-key ... [#:private-key-password ...] [#:sni-certificates ((host . cert-src) ...)] [#:ca-certificates ...] [#:verify-client 'none|'optional|'required] [#:min-version 'tls1.2|'tls1.3] [#:alpn (list-of-strings)] [#:ciphersuites ...])`
- `(tls-server-config? x)`
- `(tls-server-config-reload! cfg)` — atomically reloads certificate/key material for new handshakes; on failure, preserves the previous active configuration and raises a structured `tls-error`.
- `(tls-config-free! cfg)` / `(tls-server-config-free! cfg)` — idempotent cleanup.

### Async memory-BIO session engine
Sessions perform **no blocking I/O**, spawn **no internal threads**, hold **no hidden global locks**, and are single-owner:
- `(make-tls-session cfg)` — creates a client or server session depending on `cfg`.
- `(tls-session-feed! sess bv [start end]) -> n`
- `(tls-session-handshake! sess) -> 'ok | 'want-read | 'want-write` (or raises `tls-error`)
- `(tls-session-read! sess bv [start end]) -> n | 'want-read | 'want-write | 'eof`
- `(tls-session-write! sess bv [start end]) -> n | 'busy` (output buffer is bounded; drain before retrying)
- `(tls-session-drain! sess bv [start end]) -> n`
- `(tls-session-output-pending sess) -> n`
- `(tls-session-close! sess)` — idempotent; queues `close_notify` for draining.
- `(tls-session-free! sess)` — idempotent; zeroes sensitive key material.
- Inspection: `tls-session-state` (`'handshake | 'open | 'closing | 'closed`), `tls-session-peer-verified?`, `tls-session-protocol-version`, `tls-session-cipher-suite`, `tls-session-sni`, `tls-session-alpn`, `tls-session-peer-certificate`.
- Channel bindings:
  - `(tls-session-channel-binding sess 'tls-server-end-point)` (RFC 5929)
  - `(tls-session-channel-binding sess 'tls-exporter label context length)` (RFC 9266)

### Minimal `poll-set` + Async TLS Event Loop Example

```scheme
(import (scheme base) (npl net) (npl tls))

(define (drive-tls-step ps sock sess)
  ;; 1. Drain any pending TLS ciphertext to the non-blocking socket
  (let ((out (make-bytevector 16384)))
    (let drain-loop ()
      (when (> (tls-session-output-pending sess) 0)
        (let ((n (tls-session-drain! sess out 0 (bytevector-length out))))
          (when (> n 0)
            (let ((w (socket-write-available sock out 0 n)))
              (unless (eq? w 'would-block)
                (drain-loop))))))))
  ;; 2. Register socket interest based on pending output
  (poll-set-add! ps sock
    (if (> (tls-session-output-pending sess) 0) '(read write) '(read)))
  ;; 3. Wait for readiness, feed incoming ciphertext, and advance handshake/read
  (let ((ready (poll-set-wait! ps 1.0)))
    (when ready
      (let ((in (make-bytevector 16384)))
        (let ((r (socket-read-available sock in 0 (bytevector-length in))))
          (when (and (integer? r) (> r 0))
            (tls-session-feed! sess in 0 r)
            (if (eq? (tls-session-state sess) 'handshake)
                (tls-session-handshake! sess)
                (tls-session-read! sess in 0 (bytevector-length in)))))))))
```

---

## 3. `(npl crypto)` — Cryptographic Primitives

Backed by Mbed TLS 3.6 plus self-contained RFC 8032 Ed25519 and RFC 9106 Argon2id implementations (with optional CMake `PkgConfig` detection for `libsodium` when present, without breaking builds where `libsodium` is absent).

- Availability: `crypto-available?`, `crypto-argon2id-available?`
- Digest / MAC / KDF: `crypto-digest` (`sha1`, `sha256`, `sha384`, `sha512`), `crypto-hmac`, `crypto-hkdf`, `crypto-pbkdf2-hmac`, `crypto-argon2id`
- Random / Constant-time / Encoding: `crypto-random-bytes`, `crypto-constant-time=?`, `crypto-base64-encode/decode`, `crypto-base64url-encode/decode` (delegating to `(npl binary)`)
- AEAD: `crypto-aead-encrypt`, `crypto-aead-decrypt` (`aes-256-gcm`, `chacha20-poly1305`) — authentication failure raises a distinguishable error without returning partial plaintext.
- Asymmetric & X.509: `crypto-key-generate` (`rsa` 2048/3072/4096, `ed25519`, `ecdsa-p256`), `crypto-sign` (`rsa-pkcs1-sha256`, `rsa-pss-sha256`, `ecdsa-p256-sha256`, `ed25519`), `crypto-verify` (invalid signature returns `#f`; malformed arguments raise an error), `crypto-public-key-from-private`, `crypto-certificate-info`.

---

## 4. `(npl dbi)` — Structured Errors & Driver Contract

- Condition predicate & accessors: `dbi-error?`, `dbi-error-info` (alist with `code`, `sqlstate`, `message`, `constraint`, `table`, `detail`), `dbi-error-sqlstate`, `dbi-error-code`, `dbi-error-message`, `dbi-error-constraint`, `dbi-error-transient?`.
- **Driver error contract**: drivers may supply a structured error-info callback `(conn -> alist)` when registering or raising errors; legacy drivers without structured callbacks remain fully compatible.
- **SQLite3 mapping (`(npl dbi sqlite3)`)**: maps SQLite extended error codes to standard SQLSTATE values (`23505` unique/PK, `23503` foreign key, `23502` NOT NULL, `23514` CHECK, `40001`/`55P03` BUSY/LOCKED with `transient? = #t`).

---

## 5. `(npl decimal)` & `(npl money)` — Exact Financial Arithmetic

Pure Scheme built on exact arbitrary-precision integers (bignums); **all inexact inputs are rejected**.

- `(npl decimal)`: `decimal?`, `make-decimal`, `decimal-scale`, `decimal-coefficient`, `string->decimal` (strict, rejects NaN/Inf and unbounded exponents), `decimal->string`, `decimal-add/sub/mul/negate/abs/compare/=?/zero?/sign`, `decimal-quantize`, `decimal-divide` (rounding modes: `half-even`, `half-up`, `half-down`, `floor`, `ceiling`, `truncate`, `unnecessary`), exact integer/rational conversions.
- `(npl money)`: ISO 4217 currency table (`currency-by-code`, `make-currency`, thread-safe `register-currency!` refusing to overwrite built-in ISO codes), `make-money` (integer minor units), `money-of-decimal`, `money-add/sub/sum/negate/abs/compare/=?` (cross-currency operations always raise an error), `money-mul`, `money-percent`, locale-independent `money-parse`/`money->string`, `money->decimal`, deterministic largest-remainder `money-allocate` (exact sum conservation) and `money-split`.

---

## 6. Persistent Immutable Data Structures

Existing `(npl data map)` (SRFI 146 ordered map) is untouched. Three new persistent, structurally shared, thread-safe immutable collections are added:

- `(npl data hash-map)` — 32-way HAMT (`hash-map`, `hash-map?`, `hash-map-ref`, `hash-map-ref/default`, `hash-map-contains?`, `hash-map-set`, `hash-map-delete`, `hash-map-update`, `hash-map-fold`, `hash-map-keys`, `hash-map-values`, `hash-map-entries`, `hash-map-size`, `hash-map-empty?`, `hash-map-union`, `hash-map->alist`, `alist->hash-map`, plus transient builder).
- `(npl data hash-set)` — HAMT-backed immutable set (`hash-set`, `hash-set?`, `hash-set-contains?`, `hash-set-add`, `hash-set-delete`, `hash-set-union`, `hash-set-intersection`, `hash-set-difference`, `hash-set-subset?`, `hash-set-size`, `hash-set-empty?`, `hash-set->list`, `list->hash-set`, `hash-set-fold`).
- `(npl data pvector)` — 32-way radix-tree persistent vector (`pvector`, `pvector?`, `pvector-length`, `pvector-empty?`, `pvector-ref`, `pvector-set`, `pvector-conj`, `pvector-pop`, `pvector-subvec`, `pvector->list`, `list->pvector`, `pvector->vector`, `vector->pvector`, `pvector-map`, `pvector-fold`).

---

## 7. `(npl unicode)`, `(npl idna)`, `(npl precis)`

- `(npl unicode)`: `unicode-version`, `string-normalize-nfc/nfd/nfkc/nfkd`, `string-normalized?`, `string-casefold`, `char-combining-class`, `char-bidi-class`, `string-contains-rtl?`, `bidi-rule-valid?`.
  - **Unicode version note**: Generated tables (`lib/npl/unicode/native/unicode_norm_tables.h`) match Unicode `14.0.0` from the build environment's Python `unicodedata` module and can be regenerated for newer Unicode versions with `python3 tools/gen_unicode_norm.py`.
- `(npl idna)`: `punycode-encode`, `punycode-decode`, `idna-to-ascii`, `idna-to-unicode`, `idna-error?` (UTS #46 / RFC 5890–5893 label length, hyphen, Bidi, and Punycode checks).
- `(npl precis)`: `precis-enforce` / `precis-compare` for `'username-case-mapped`, `'username-case-preserved`, `'opaque-string`, `'nickname` (RFC 8264 / 8265 / 8266), plus `precis-error?`.

---

## 8. `(npl binary)` & `(npl uuid)`

- `(npl binary)`: strict `base64-encode/decode`, `base64url-encode/decode`, `hex-encode/decode`; explicit-endian `bytevector-{u16,s16,u32,s32,u64,s64}-{ref,set!}`, `integer->bytevector`, `bytevector->integer`; `bytevector-xor`, `bytevector-constant-time=?`, `bytevector-index`, `bytevector-search`; single-owner growable `bytevector-builder`; strict RFC 3629 `utf8-valid?`, `utf8->string/strict`, `utf8->string/replace`.
- `(npl uuid)`: RFC 9562 `make-uuid-v4`, `make-uuid-v7` (monotonic within the same millisecond, mutex-protected), `uuid?`, `uuid-version`, `uuid-variant`, `uuid-v7-timestamp-ms`, `uuid->string`, `string->uuid`, `uuid->bytevector`, `bytevector->uuid`, `uuid=?`, `uuid-compare`, `uuid-nil`.

---

## 9. `(npl json)` — Exact/Raw Numbers, RFC 8785 JCS, and RFC 6901 JSON Pointer

Default behavior (`(json-number-type)` = `'inexact`) is unchanged.
- Parameter `json-number-type`: `'inexact` (default), `'exact` (integers stay exact including bignums > 2^53; fractional/scientific numbers parse to `(npl decimal)`), or `'raw` (`json-raw-number?`, `json-raw-number-string`, `json-raw-number->decimal`).
- RFC 8785 JCS: `json-canonicalize` / `json->canonical-string` (UTF-16 code unit object key ordering, JCS string escaping, `-0.0` -> `0`, rejects non-finite numbers and cycles).
- RFC 6901 JSON Pointer: `json-pointer-parse`, `json-pointer-format`, `json-pointer-get` (with optional default or `json-pointer-error?`).

---

## 10. `(npl data typed-vector)` & `(srfi 4)` — Homogeneous Numeric Vectors

### Positioning
- `bytevector` (R7RS) and `(npl binary)` codecs: arbitrary-offset binary wire protocols and serialization with explicit endianness.
- `(npl data array)` (SRFI 47): multi-dimensional boxed arrays with prototype range checks.
- `(npl data typed-vector)` & `(srfi 4)`: compact, contiguous 1-D fixed-width numeric buffers (`u8`, `s8`, `u16`, `s16`, `u32`, `s32`, `u64`, `s64`, `f32`, `f64`).

### Key semantics
- **`u8` unification**: `u8vector?` is identical to `bytevector?`; every R7RS bytevector can be passed directly to `u8vector-*` and `typed-vector-*` procedures.
- **Exact integers & IEEE-754 floats**: integer vectors accept/return exact integers (including bignums for `u64`/`s64`) and reject inexact or out-of-range values; `f32`/`f64` preserve `NaN`, `±Inf`, `-0.0`, and subnormals, with `Tvector=?` using IEEE numeric `=` (`-0.0 = +0.0`, `NaN != NaN`).
- **Endianness bridge**: `Tvector->bytevector`, `bytevector->Tvector`, `typed-vector->bytevector`, `bytevector->typed-vector` (optional `'native` / `'big` / `'little`, always copying without aliasing) and `Tvector-byte-length` / `typed-vector-byte-length`.
