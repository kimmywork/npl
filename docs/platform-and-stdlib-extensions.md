# Platform & Standard Library Extensions

This guide documents the platform capabilities and standard library extensions
added to NPL. All exported symbol names below match the corresponding
`lib/npl/*.sld` and `lib/srfi/4.sld` definitions verbatim.

---

## 1. `(npl net)` — Poll Sets, Cross-Thread Wakers, and Non-Blocking I/O

All existing `tcp-*`, `socket-*`, `udp-*`, and timeout APIs remain unchanged.

### New exports
- Poll sets: `make-poll-set`, `poll-set?`, `poll-set-add!`, `poll-set-remove!`, `poll-set-add-waker!`, `poll-set-remove-waker!`, `poll-set-wait!`, `poll-set-close!`
- Wakers: `make-waker`, `waker?`, `waker-set!`, `waker-clear!`, `waker-signaled?`, `waker-close!`
- Non-blocking I/O & diagnostics: `socket-read-available`, `socket-write-available`, `net-open-socket-count`

### Semantics & concurrency rules
- `(poll-set-add! ps sock events)` takes a non-empty subset of `'(read write)`; re-adding an already registered socket updates its interest mask.
- `(poll-set-wait! ps timeout)` takes a non-negative real number of seconds (`0` polls immediately) or `#f` (wait indefinitely), measured against the monotonic clock. Returns `#f` on timeout or a list of ready entries `((sock events) ... (waker wake) ...)`.
- `poll-set-close!` is idempotent and releases kernel poll resources without closing registered sockets.
- A `poll-set` is single-owner: at most one thread may call `poll-set-wait!` on it at a time. On virtual threads, `poll-set-wait!` parks on the runtime `io-poller` without pinning a carrier; on OS threads, blocking waits are wrapped in `npl_gc_block_begin`/`npl_gc_block_end`. Socket handle leases prevent fd-reuse races when another thread closes a registered socket concurrently.
- `waker-set!` is thread-safe, async-signal-safe, and performs zero NPL heap allocations. Level-triggered producer/consumer pattern: **producer** mutates shared queue/state first then calls `(waker-set! w)`; **consumer** calls `(waker-clear! w)` first then drains the queue completely before waiting again.
- `socket-read-available` never parks; returns bytes read (or bytevector), `0` on EOF, or `'would-block`. `socket-write-available` never parks; returns bytes written (may be partial) or `'would-block`.

---

## 2. `(npl tls)` — Server Mode & Async Memory-BIO Session Engine

All existing synchronous client APIs (`tls-connect`, `tls-wrap-client`, `tls-read*`, `tls-write*`) are preserved.

### New exports
- Client config helpers: `tls-config-set-alpn!`, `tls-config-set-min-version!`, `tls-config-set-client-cert!`
- Structured errors: `tls-error?`, `tls-error-code`, `tls-error-message`, `tls-error-fatal?`
- Server config: `make-tls-server-config`, `tls-server-config?`, `tls-server-config-reload!`, `tls-server-config-free!` (`tls-config-free!` also frees server configs)
- Async session engine: `make-tls-session`, `tls-session?`, `tls-session-feed!`, `tls-session-handshake!`, `tls-session-read!`, `tls-session-write!`, `tls-session-drain!`, `tls-session-output-pending`, `tls-session-close!`, `tls-session-free!`, `tls-session-state`, `tls-session-peer-verified?`, `tls-session-protocol-version`, `tls-session-cipher-suite`, `tls-session-sni`, `tls-session-alpn`, `tls-session-peer-certificate`, `tls-session-channel-binding`

### Server config options
`(make-tls-server-config #:certificate-chain ... #:private-key ... [#:private-key-password ...] [#:sni-certificates ((host . cert-src) ...)] [#:ca-certificates ...] [#:verify-client 'none|'optional|'required] [#:min-version 'tls1.2|'tls1.3] [#:alpn (list-of-strings)])`

Unknown keyword arguments raise an error. `tls-server-config-reload!` atomically reloads and validates certificate/key pairs for **newly created sessions** (existing sessions, including pre-created ones that have not started their handshake yet, retain the snapshot active at session creation) and preserves the previous configuration on error.

### Async session engine rules & minimal event loop
Sessions perform **no blocking I/O**, spawn **no internal threads**, hold **no hidden global locks**, and are single-owner. Output buffers are bounded (`tls-session-write!` returns `'busy` when full or `'want-read` if an incomplete handshake needs peer input before accepting plaintext; drain/feed and retry with the same plaintext arguments). `tls-session-free!` zeroes sensitive key material. Verified client sessions require a non-empty `#:hostname`. Channel bindings support `'tls-server-end-point` (RFC 5929) on TLS 1.2/1.3 and `'tls-exporter` (RFC 5705/9266) on TLS 1.2 (Mbed TLS 3.6 does not expose TLS 1.3 `exporter_master_secret`, so TLS 1.3 reports an explicit unsupported error).

```scheme
(import (scheme base) (npl net) (npl tls))

;; Per-connection output state: (vector buf off len) retains drained ciphertext
;; across 'would-block and short writes so no bytes are ever dropped.
(define (flush-tls-out! sock sess out-state)
  (let ((buf (vector-ref out-state 0)))
    (let loop ()
      (let ((off (vector-ref out-state 1))
            (len (vector-ref out-state 2)))
        (cond
          ((< off len)
           (let ((w (socket-write-available sock buf off len)))
             (when (and (integer? w) (> w 0))
               (let ((next (+ off w)))
                 (if (= next len)
                     (begin (vector-set! out-state 1 0)
                            (vector-set! out-state 2 0)
                            (loop))
                     (vector-set! out-state 1 next))))))
          ((> (tls-session-output-pending sess) 0)
           (let ((n (tls-session-drain! sess buf 0 (bytevector-length buf))))
             (when (> n 0)
               (vector-set! out-state 1 0)
               (vector-set! out-state 2 n)
               (loop)))))))))

(define (drive-tls-step ps sock sess out-state)
  ;; 1. Advance local handshake before waiting (so clients emit ClientHello)
  (when (eq? (tls-session-state sess) 'handshake)
    (tls-session-handshake! sess))
  ;; 2. Flush retained + newly drained TLS ciphertext to non-blocking socket
  (flush-tls-out! sock sess out-state)
  ;; 3. Register write interest if either out-state or TLS queue has pending bytes
  (let ((want-write? (or (< (vector-ref out-state 1) (vector-ref out-state 2))
                         (> (tls-session-output-pending sess) 0))))
    (poll-set-add! ps sock (if want-write? '(read write) '(read))))
  ;; 4. Wait for readiness, feed ciphertext, and advance handshake/read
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

Backed by Mbed TLS 3.6 plus self-contained RFC 8032 Ed25519 and RFC 9106 Argon2id implementations (no external `libsodium` dependency required for shared or static builds).

### Exports
- Availability & errors: `crypto-available?`, `crypto-argon2id-available?`, `crypto-error?`, `crypto-error-kind`, `crypto-error-message`
- Digest / MAC / KDF: `crypto-digest` (`sha1`, `sha256`, `sha384`, `sha512`), `crypto-hmac`, `crypto-hkdf`, `crypto-pbkdf2-hmac`, `crypto-argon2id`
- Random / Constant-time / Encoding: `crypto-random-bytes`, `crypto-constant-time=?`, `crypto-base64-encode`, `crypto-base64-decode`, `crypto-base64url-encode`, `crypto-base64url-decode` (shared with `(npl binary)`)
- AEAD: `crypto-aead-encrypt`, `crypto-aead-decrypt` (`aes-256-gcm`, `chacha20-poly1305`) — authentication failure raises `crypto-error?` with kind `'auth-failed` without returning partial plaintext.
- Asymmetric & X.509: `crypto-key-generate` (`rsa` 2048/3072/4096, `ed25519`, `ecdsa-p256`), `crypto-sign` (`rsa-pkcs1-sha256`, `rsa-pss-sha256`, `ecdsa-p256-sha256`, `ed25519`), `crypto-verify`, `crypto-public-key-from-private`, `crypto-certificate-info`.

---

## 4. `(npl dbi)` — Structured Errors & Driver Contract

### New exports
- Conditions: `make-dbi-error`, `dbi-error?`, `dbi-error-info` (alist with `code`, `sqlstate`, `message`, `constraint`, `table`, `detail`), `dbi-error-sqlstate`, `dbi-error-code`, `dbi-error-message`, `dbi-error-constraint`, `dbi-error-transient?`
- Driver contract: `dbi-driver-set-error-info!` — registers a structured error-info callback `(db-handle raw-err -> alist)` on a driver (receiving the native connection handle and the caught raw error); legacy drivers without this callback remain fully compatible.
- SQLite3 (`(npl dbi sqlite3)`): maps SQLite extended error codes to SQLSTATE (`23505` unique/PK, `23503` foreign key, `23502` NOT NULL, `23514` CHECK, `40001`/`55P03` BUSY/LOCKED with `transient? = #t`).

---

## 5. `(npl decimal)` & `(npl money)` — Exact Financial Arithmetic

Pure Scheme built on exact arbitrary-precision integers (bignums); **all inexact inputs are rejected**.

- `(npl decimal)` exports: `decimal?`, `make-decimal`, `decimal-coefficient`, `decimal-scale`, `string->decimal`, `decimal->string`, `decimal-add`, `decimal-sub`, `decimal-mul`, `decimal-negate`, `decimal-abs`, `decimal-compare`, `decimal=?`, `decimal-zero?`, `decimal-sign`, `decimal-quantize`, `decimal-divide` (rounding modes: `half-even`, `half-up`, `half-down`, `floor`, `ceiling`, `truncate`, `unnecessary`), `decimal->exact-rational`, `rational->decimal`, `decimal->exact-integer`, `integer->decimal`.
- `(npl money)` exports: `currency?`, `currency-code`, `currency-exponent`, `currency-kind`, `currency-name`, `currency-by-code`, `make-currency`, `register-currency!` (thread-safe; refuses to overwrite built-in ISO 4217 codes), `money-error?`, `money-error-kind`, `money-error-message`, `money?`, `make-money`, `money-of-decimal`, `money-amount-minor`, `money-currency`, `money-currency-code`, `money-scale`, `money-add`, `money-sub`, `money-sum`, `money-negate`, `money-abs`, `money-compare`, `money=?` (cross-currency raises `money-error?`), `money-mul`, `money-percent`, `money-parse`, `money->string` (locale-independent), `money->decimal`, `money-allocate` (deterministic largest-remainder with exact sum conservation), `money-split`.

---

## 6. Persistent Immutable Data Structures

Existing `(npl data map)` (SRFI 146 ordered map) is untouched. Three persistent, structurally shared, thread-safe immutable collections are added:

- `(npl data hash-map)` (32-way HAMT): `hash-map`, `hash-map?`, `hash-map-ref`, `hash-map-ref/default`, `hash-map-contains?`, `hash-map-set`, `hash-map-delete`, `hash-map-update`, `hash-map-fold`, `hash-map-keys`, `hash-map-values`, `hash-map-entries`, `hash-map-size`, `hash-map-empty?`, `hash-map-union`, `hash-map->alist`, `alist->hash-map`, `hash-map=?`, `hash-map-builder`, `hash-map-builder-set!`, `hash-map-builder-finish`.
- `(npl data hash-set)` (HAMT-backed set): `hash-set`, `hash-set?`, `hash-set-contains?`, `hash-set-adjoin`, `hash-set-delete`, `hash-set-union`, `hash-set-intersection`, `hash-set-difference`, `hash-set-fold`, `hash-set-size`, `hash-set-empty?`, `hash-set->list`, `list->hash-set`, `hash-set=?`.
- `(npl data pvector)` (32-way radix-tree + tail): `pvector`, `pvector?`, `pvector-length`, `pvector-empty?`, `pvector-ref`, `pvector-set`, `pvector-push`, `pvector-pop`, `pvector-conj`, `pvector-append`, `pvector->vector`, `vector->pvector`, `pvector-fold`, `pvector-map`, `pvector-for-each`, `pvector=?`.

---

## 7. `(npl unicode)`, `(npl idna)`, `(npl precis)`

All Unicode tables are generated from **Unicode 15.1.0** UCD & UTS #46 (`tools/gen_unicode_norm.py`), matching `runtime/unicode_tables.h`.

- `(npl unicode)` exports: `unicode-version` (`"15.1.0"`), `string-normalize` (`'nfc`, `'nfd`, `'nfkc`, `'nfkd`), `string-normalized?`, `string-canonical=?`, `char-general-category`, `char-combining-class`, `char-bidi-class`, `string-bidi-class`, `string-bidi-safe?`, `string-uts46-map`, `char-joining-type`.
- `(npl idna)` exports: `punycode-encode`, `punycode-decode`, `domain->ascii`, `domain->unicode`, `idna-valid?`.
  - Implements **UTS #46 15.1.0 non-transitional** mapping (`IdnaMappingTable.txt` with `UseSTD3ASCIIRules=true`): deviation characters (`ß`, `ς`, ZWJ, ZWNJ) are preserved (e.g., `"faß.de"` -> `"xn--fa-hia.de"`), fullwidth/compatibility characters are mapped (e.g., `"Ｂücher.example"` -> `"xn--bcher-kva.example"`), followed by NFC, LDH/hyphen/length checks, RFC 5892 ContextJ verification (Appendix A.1 ZWNJ & A.2 ZWJ via `char-combining-class` and `char-joining-type`), and RFC 5893 Bidi verification.
- `(npl precis)` exports: `precis-error?`, `precis-error-reason`, `precis-error-message`, `precis-prepare`, `precis-enforce`, `precis-valid?`.
  - Supported profiles: `'identifier`, `'freeform`, `'username`, `'nickname`, `'opaque`.
  - **Scope note**: `IdentifierClass` / `FreeformClass` membership is currently approximated using Unicode 15.1.0 `General_Category` whitelists combined with width/case/NFC normalization and RFC 5893 Bidi validation rather than the full RFC 8264 derived-property & contextual-rule tables.

---

## 8. `(npl binary)` & `(npl uuid)`

- `(npl binary)` exports: `base64-encode`, `base64-decode`, `base64url-encode`, `base64url-decode`, `hex-encode`, `hex-decode`, `bytevector-{u16,s16,u32,s32,u64,s64}-{ref,set!}`, `integer->bytevector`, `bytevector->integer`, `bytevector-xor`, `bytevector-constant-time=?`, `bytevector-index`, `bytevector-search`, `make-bytevector-builder`, `bytevector-builder?`, `write-u8`, `write-u16`, `write-u32`, `write-u64`, `write-bytes`, `write-string-utf8`, `bytevector-builder-length`, `bytevector-builder->bytevector`, `bytevector-builder-reset!`, `utf8-valid?`, `utf8->string/strict`, `utf8->string/replace`.
- `(npl uuid)` exports: `uuid?`, `make-uuid`, `uuid-nil`, `uuid-v4`, `uuid-v7` (RFC 9562, mutex-protected monotonic within the same millisecond with clock-rollback handling), `uuid->bytevector`, `uuid->string`, `string->uuid`, `uuid-version`, `uuid-time`, `uuid=?`.

---

## 9. `(npl json)` — Exact/Raw Numbers, RFC 8785 JCS, and RFC 6901 JSON Pointer

Default behavior (`(json-number-type)` = `'inexact`) is unchanged.

### New exports
- Number modes: `json-number-type` (`'inexact` | `'exact` | `'raw`), `json-raw-number?`, `make-json-raw-number`, `json-raw-number-string`, `json-raw-number->decimal`, `json-raw-number->number`
- RFC 8785 JCS: `json-canonicalize`, `json->canonical-string` (UTF-16 code unit key ordering, JCS string escaping, `-0.0` -> `0`, rejects non-finite numbers and cycles)
- RFC 6901 JSON Pointer: `json-pointer-error?`, `json-pointer-error-reason`, `json-pointer-parse`, `json-pointer-format`, `json-pointer-get`

---

## 10. `(npl data typed-vector)` & `(srfi 4)` — Homogeneous Numeric Vectors

### Positioning
- R7RS `bytevector` & `(npl binary)` codecs: arbitrary-offset binary wire protocols and explicit-endian serialization.
- `(npl data array)` (SRFI 47): multi-dimensional boxed arrays with prototype range checks.
- `(npl data typed-vector)` & `(srfi 4)`: compact, contiguous 1-D fixed-width numeric buffers (`u8`, `s8`, `u16`, `s16`, `u32`, `s32`, `u64`, `s64`, `f32`, `f64`).

### Key semantics & performance note
- **`u8` unification**: `u8vector?` is identical to `bytevector?`; every R7RS bytevector can be passed directly to `u8vector-*` and `typed-vector-*` procedures.
- **Exact integers & IEEE-754 floats**: integer vectors accept/return exact integers (including bignums for `u64`/`s64`) and reject inexact or out-of-range values; `f32`/`f64` preserve `NaN`, `±Inf`, `-0.0`, and subnormals, with `Tvector=?` using IEEE numeric `=` (`-0.0 = +0.0`, `NaN != NaN`).
- **Endianness bridge**: `Tvector->bytevector`, `bytevector->Tvector`, `typed-vector->bytevector`, `bytevector->typed-vector` (optional `'native` / `'big` / `'little`, always copying without aliasing) and `Tvector-byte-length` / `typed-vector-byte-length`.
- **Implementation note**: Backed by the `npl_typed_vector` native C99 library operating directly on a contiguous GC-managed `bytevector` with dynamically detected host endianness and hardware IEEE-754 `float`/`double` `memcpy` access (compact memory: 4 bytes/elem for `u32`, 8 bytes/elem for `f64`, no per-element heap-boxed flonums). See `tools/bench_typed_vector.scm` for throughput/memory benchmarks against boxed `vector`.
