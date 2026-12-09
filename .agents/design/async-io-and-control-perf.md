# Async I/O, Network/Web/Data Stack, and Control-Path Performance Design

This document defines the architecture for NPL's nonblocking I/O scheduler,
cross-platform socket and filesystem bindings, pure-NPL web/data libraries
(`uri`, `json`/`srfi-180`, `sxml`/`xml`, `http`), and control-path performance
optimizations.

**Guiding principles:**
- **NPL-first**: Everything that does not strictly require OS/libc calls (URI,
  JSON, SXML/XML, HTTP/1.1, path manipulation, high-level socket/FS wrappers)
  is implemented in pure NPL.
- **Thin OS bindings**: Only the readiness poller (`runtime/io-poller.c`),
  BSD/Winsock2 socket syscalls (`npl_net`), and cross-platform filesystem
  syscalls (`npl_fs`) live in C99.
- **Unified concurrency**: Virtual threads park transparently on the poller
  without blocking carriers or consuming helper threads; native threads wait
  with `npl_gc_block_begin`/`end` so STW GC and cooperative cancellation stay
  responsive.

---

## Track A — Async I/O Poller Substrate

### A1 — Evented Poller (`runtime/io-poller.c`)
- Dedicated background poller thread (`npl_gc_exclude()`, zero NPL allocations):
  - **Linux**: `epoll_create1` / `epoll_wait` + `eventfd` wakeup
  - **macOS**: `kqueue` / `kevent` + `EVFILT_USER` wakeup
  - **Windows**: `WSAPoll` (Winsock2 sockets) + loopback TCP wakeup socket
- Regular files and arbitrary blocking FFI stay on the bounded helper pool.

### A2 — Logical-Owner Wait Descriptors & Virtual-Thread Integration
- Reuses `virtual-thread.c`'s armed-park boundary (`%io-arm-wait` +
  `(virtual-thread-yield!)` → `npl_vthread_park`):
  - `NplIoWaiter` carries `fd/socket`, `events` (`READ | WRITE`), optional
    monotonic `deadline`, `completed` (atomic CAS `0 -> 1` for **exactly-once
    resume**), and logical owner (virtual thread or native condvar).
  - On readiness, timeout, or `npl_io_poller_cancel_fd(fd)` (called on close),
    the poller atomically claims `completed` and enqueues the virtual thread
    onto its carrier queue (or signals the native waiter).

### A3 — Handle Leases
- Socket handles track active operations and closing state atomically so
  closing a socket cancels all pending waiters immediately and defers closing
  the underlying OS descriptor until active syscalls finish.

### A4 — Sticky Interrupt Wakeup (Eliminate `thread-interrupt!` Lost Wakeups)
- Separate a sticky `interrupt_pending` flag on `NplThread` (mirroring
  `cancel_requested` / JVM `Thread.interrupt()`) from the transient condvar
  `wake` bit in `runtime/thread-lifecycle.c`:
  - `thread-interrupt!` sets `interrupt_pending = 1` under the scheduler lock
    (and cancels any armed poller wait) when enqueueing an interrupt thunk;
    `deliver-pending-interrupts!` clears it once the interrupt queue drains.
  - `npl_mutex_unlock` (`mutex-unlock! m cv`) and poller waits check
    `interrupt_pending` before parking (rather than wiping a transient `wake`
    bit), so `thread-interrupt!` never loses a wakeup even if it races just
    before the target enters a condvar or I/O wait.

---

## Track N — Core OS Bindings (`(npl net)` and `(npl fs)`)

### N1 — `(npl net)` (`lib/npl/net/native/net.c` + `lib/npl/net.sld`)
- Core native package `npl_net` (links `ws2_32` on Windows).
- Nonblocking TCP/UDP sockets (`O_NONBLOCK` / `FIONBIO`, `FD_CLOEXEC`),
  `getaddrinfo` DNS resolution, `SO_REUSEADDR`/`TCP_NODELAY`.
- Pure-NPL API (inspired by Racket `racket/tcp` and Chibi `(chibi net)`):
  - TCP: `tcp-connect`, `tcp-listen`, `tcp-accept`, `tcp-close`,
    `tcp-local-port`, `socket-read`, `socket-write`, `socket-write-all`,
    `socket-read-line`, `socket-read-exact`, `socket-close`, `socket-shutdown`.
  - UDP: `udp-open`, `udp-bind!`, `udp-send-to`, `udp-receive-from`, `udp-close`.
  - All blocking paths retry on `EINTR` and yield to the poller on
    `'would-block`.

### N2 — `(npl fs)` (`lib/npl/fs/native/fs.c` + `lib/npl/fs/path.scm` + `lib/npl/fs.sld`)
- Core native package `npl_fs` (POSIX syscalls on Linux/macOS; UTF-16 `W`
  Win32 APIs on Windows).
- OS bindings: `stat`/`lstat`, `listdir`, `mkdir`, `rmdir`, `unlink`,
  `rename`, `symlink`, `readlink`, `realpath`, `chmod`, `cwd`, `chdir`.
- Pure-NPL path & file utilities (inspired by Racket `racket/path`+`racket/file`
  and Chibi `(chibi pathname)`): `path-join`, `path-split`, `path-dirname`,
  `path-basename`, `path-extension`, `path-replace-extension`, `path-normalize`,
  `path-absolute?`, `make-directory*`, `delete-directory*`, `copy-file`,
  `directory-walk`, `read-file-string`, `read-file-bytevector`,
  `write-file-string`, `write-file-bytevector`.

---

## Track W — Pure-NPL Web and Data Libraries

### W1 — `(npl uri)` (`lib/npl/uri.sld`)
- RFC 3986 URI record (`scheme`, `userinfo`, `host`, `port`, `path`, `query`,
  `fragment`), `string->uri`, `uri->string`, `build-uri`, `uri-resolve`
  (RFC 3986 §5), UTF-8 `uri-encode`/`uri-decode`, `uri-query->alist`,
  `alist->uri-query`. Inspired by Guile `(web uri)` and Chibi `(chibi uri)`.

### W2 — `(npl json)` / `(srfi 180)` (`lib/npl/json.sld`, `lib/srfi/180.sld`)
- RFC 8259 / SRFI 180 pure-NPL streaming + datum parser and serializer:
  - Objects → alist with symbol keys by default (configurable via
    `json-object-key-type`), arrays → vectors, `null` → `'null` (configurable
    via `json-null`), `json-nesting-depth-limit` (default 1000).
  - Full UTF-16 surrogate pair decoding, strict number grammar, `json-read`,
    `json-write`, `string->json`, `json->string`, `json-fold`, `json-error?`.

### W3 — `(npl sxml)` / `(npl xml)` (`lib/npl/sxml.sld`, `lib/npl/xml.sld`)
- Pure-NPL XML 1.0 parser and serializer using SXML (`(*TOP* (tag (@ ...) ...))`):
  - `xml->sxml`, `sxml->xml`, `sxml->string`, entity/numeric character
    references, CDATA, comments, processing instructions, DOCTYPE skipping.
  - Query helpers: `sxml-element?`, `sxml-tag`, `sxml-attrs`, `sxml-attr`,
    `sxml-children`, `sxml-text`, `sxml-find-all`.

### W4 — `(npl http)` (`lib/npl/http.sld`)
- Pure-NPL HTTP/1.1 client and virtual-thread concurrent server built on
  `(npl net)`, `(npl uri)`, and `(npl thread virtual)`:
  - `http-request` / `http-response` records, case-insensitive header helpers.
  - `Content-Length` and `Transfer-Encoding: chunked` framing, `Connection:
    keep-alive` / `close`.
  - Client: `http-request`, `http-get`, `http-post` (with redirect support).
  - Server: `http-serve` / `http-server-start` / `http-server-stop` spawning
    one virtual thread per accepted connection over nonblocking sockets.

---

## Track C — Control and Atomic Fast Paths

- **C1 — Fast delimited prompts**: lightweight non-escaping prompt boundary
  without full `call/cc` capture (target `< 250 ns/op`).
- **C2 — Fast `parameterize` extents**: lazy extent materialization when no
  continuation is captured inside the extent (target `< 300 ns/op`).
- **C3 — Optional lock-free atomic pairs**: evaluated 128-bit CAS
  (`__int128` / `CMPXCHG16B`): `NplAtomicPair` starts with an 8-byte
  `NplHeader` on an 8-byte-aligned heap allocator, so `first`/`second` are
  not 16-byte aligned, and default x86-64 clang targets lower 128-bit atomics
  to `libatomic` spinlocks without `-mcx16`. Keeping `atomic-pair` on
  `g_atomic_lock` preserves exact mixed scalar/pair `seq_cst` total ordering
  and GC write barriers without adding allocator alignment overhead or
  `libatomic` runtime dependencies.

---

## Track V — Verification and Benchmarks

- Cross-platform Windows (CLANG64) + WSL2 Linux C and NPL tests covering
  poller readiness/timeout/close cancellation, TCP/UDP echo, FS Unicode paths,
  URI/JSON/SXML round-trips, and concurrent HTTP/1.1 virtual-thread client/server.
- Extended benchmark workloads in `tools/bench_threads.py` (socket/HTTP echo,
  prompt/parameterize latency).
