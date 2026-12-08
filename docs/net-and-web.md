# Async I/O, Networking, Filesystem, and Web/Data Libraries

NPL provides a cross-platform nonblocking I/O scheduler, thin OS bindings for
sockets and filesystems, and a pure-NPL web and data stack:

| Library | Role | Implementation |
|---|---|---|
| `(npl net)` | Nonblocking TCP & UDP sockets | `npl_net` core native package + `io-poller` + pure NPL |
| `(npl fs)` | Cross-platform filesystem & path utilities | `npl_fs` core native package (POSIX / Win32 UTF-16 `W`) + pure NPL |
| `(npl uri)` | RFC 3986 URI parser, serializer, resolver, codec | Pure NPL |
| `(npl json)` / `(srfi 180)` | RFC 8259 / SRFI 180 JSON datum & streaming codec | Pure NPL |
| `(npl sxml)` / `(npl xml)` | XML 1.0 parser, serializer, and SXML queries | Pure NPL |
| `(npl http)` | HTTP/1.1 client and virtual-thread server | Pure NPL on `(npl net)`, `(npl uri)`, `(npl thread virtual)` |

## Async I/O Model

All sockets in `(npl net)` are configured nonblocking (`O_NONBLOCK` / `FIONBIO`,
`FD_CLOEXEC`) and multiplexed by a dedicated background poller thread
(`runtime/io-poller.c`):

- **Linux**: `epoll_create1` / `epoll_wait` with `eventfd` wakeup
- **macOS**: `kqueue` / `kevent` with `EVFILT_USER` wakeup
- **Windows**: `WSAPoll` with a loopback TCP wakeup socket

The poller thread runs under `npl_gc_exclude()` and performs zero NPL heap
allocations. When a socket operation returns `'would-block`:

- **Virtual threads** (`(npl thread virtual)`) arm a wait descriptor and park
  via `virtual-thread-yield!` without blocking any carrier pthread or consuming
  a helper thread.
- **Native threads** (`(npl thread)`) wait with `npl_gc_block_begin`/`end` so
  stop-the-world GC, cooperative termination, and SRFI 226 `thread-interrupt!`
  remain responsive.
- **Handle leases**: closing a socket immediately cancels all pending poller
  waiters and defers the underlying OS `close`/`closesocket` until in-flight
  syscalls finish.

---

## Networking (`(npl net)`)

### TCP Echo Server and Client

```scheme
(import (scheme base)
        (npl net)
        (npl thread virtual))

(define srv (tcp-listen "127.0.0.1" 0))
(define port (tcp-local-port srv))

(define server-vt
  (make-virtual-thread
    (lambda ()
      (let ((conn (tcp-accept srv)))
        (let ((line (socket-read-line conn)))
          (socket-write-all conn (string-append line "\n"))
          (socket-close conn)
          (tcp-close srv))))))

(virtual-thread-start! server-vt)

(define cli (tcp-connect "127.0.0.1" port))
(socket-write-all cli "hello\n")
(socket-read-line cli) ; => "hello"
(socket-close cli)
(virtual-thread-join! server-vt)
```

### Exports

- **Predicates**: `tcp-listener?`, `tcp-socket?`, `udp-socket?`
- **TCP**: `tcp-listen` (`(port)`, `(host port)`, `(host port backlog)`),
  `tcp-accept`, `tcp-connect`, `tcp-close`, `tcp-local-port`
- **Socket I/O**: `socket-read` (`(sock count)` or `(sock bv start len)`),
  `socket-write` (`(sock data)` or `(sock bv start len)`), `socket-write-all`,
  `socket-read-exact`, `socket-read-line`, `socket-shutdown` (`'read`, `'write`,
  `'both`), `socket-close`
- **UDP**: `udp-open` (`()` or `(ipv6?)`), `udp-bind!`, `udp-local-port`,
  `udp-send-to`, `udp-receive-from` (returns `(values bytevector host port)`),
  `udp-close`

---

## Filesystem and Paths (`(npl fs)`)

`(npl fs)` provides portable OS filesystem bindings (POSIX syscalls on
Linux/macOS; Win32 UTF-16 `W` APIs on Windows for full Unicode path support)
plus pure-NPL path and recursive directory utilities.

```scheme
(import (scheme base) (npl fs))

(make-directory* "tmp/a/b")
(write-file-string (path-join "tmp/a/b" "hello-世界.txt") "你好 NPL")
(read-file-string "tmp/a/b/hello-世界.txt") ; => "你好 NPL"
(fs-stat-size (fs-stat "tmp/a/b/hello-世界.txt")) ; => 10
(delete-directory* "tmp")
```

### Exports

- **Metadata**: `fs-stat`, `fs-lstat`, `fs-stat?`, `fs-stat-type` (`'file`,
  `'directory`, `'symlink`, ...), `fs-stat-size`, `fs-stat-mode`,
  `fs-stat-mtime`, `fs-stat-atime`, `fs-stat-ctime`, `fs-exists?`, `fs-file?`,
  `fs-directory?`, `fs-symlink?`
- **OS operations**: `fs-list-directory`, `fs-make-directory`,
  `fs-remove-directory`, `fs-delete-file`, `fs-rename`, `fs-symlink`,
  `fs-readlink`, `fs-realpath`, `fs-chmod`, `fs-current-directory`,
  `fs-change-directory!`
- **Paths** (re-exporting `path-separator?`, `path-join`, `path-normalize`,
  `path-absolute?` from `(npl util)`): `path-split`, `path-dirname`,
  `path-basename`, `path-extension`, `path-replace-extension`
- **High-level file/directory helpers**: `make-directory*`, `delete-directory*`,
  `copy-file`, `directory-walk`, `read-file-string`, `read-file-bytevector`,
  `write-file-string`, `write-file-bytevector`

---

## URIs (`(npl uri)`)

RFC 3986 URI parsing, serialization, relative resolution (§5), UTF-8
percent-encoding, and query-string alists.

```scheme
(import (scheme base) (npl uri))

(define u (string->uri "https://example.com:8443/a/b?k=1&msg=hello+world#top"))
(uri-host u)                        ; => "example.com"
(uri-port u)                        ; => 8443
(uri-query->alist (uri-query u))    ; => (("k" . "1") ("msg" . "hello world"))
(uri->string (uri-resolve u "../c")) ; => "https://example.com:8443/c"
```

Exports: `uri?`, `build-uri`, `uri-scheme`, `uri-userinfo`, `uri-host`,
`uri-port`, `uri-path`, `uri-query`, `uri-fragment`, `string->uri`,
`uri->string`, `uri-resolve`, `uri-encode`, `uri-decode`, `uri-query->alist`,
`alist->uri-query`.

---

## JSON (`(npl json)` and `(srfi 180)`)

Pure-NPL RFC 8259 / [SRFI 180](reference/srfi-180.html) parser and serializer.
Objects map to alists (symbol keys by default, configurable via
`json-object-key-type`), arrays to vectors, and `null` to `'null` (configurable
via `json-null`). Full UTF-16 surrogate pairs and strict number grammar are
supported.

```scheme
(import (scheme base) (npl json))

(string->json "{\"ok\":true,\"items\":[1,2,3]}")
; => ((ok . #t) (items . #(1 2 3)))

(json->string '((greeting . "hello") (n . 42)))
; => "{\"greeting\":\"hello\",\"n\":42}"
```

Exports: `json-error?`, `json-error-reason`, `json-null`,
`json-object-key-type`, `json-nesting-depth-limit`,
`json-number-of-character-limit`, `json-read`, `json-write`, `string->json`,
`json->string`, `json-fold`, `json-generator`, `json-lines-read`,
`json-sequence-read`.

---

## SXML / XML (`(npl sxml)` and `(npl xml)`)

Pure-NPL XML 1.0 parser, serializer, and SXML query helpers (`(*TOP* (tag (@ ...) ...))`).
Handles standard & numeric character entities, CDATA sections, comments,
processing instructions, and DOCTYPE declarations.

```scheme
(import (scheme base) (npl sxml))

(define doc (xml->sxml "<book id=\"1\"><title>NPL &amp; Scheme</title></book>"))
(sxml-text (car (sxml-find-all doc 'title))) ; => "NPL & Scheme"
(sxml->string '(*TOP* (msg (@ (lang "en")) "hi"))) ; => "<msg lang=\"en\">hi</msg>"
```

Exports: `xml->sxml`, `sxml->xml`, `sxml->string`, `sxml-element?`, `sxml-tag`,
`sxml-attrs`, `sxml-attr`, `sxml-children`, `sxml-text`, `sxml-find-all`.

---

## HTTP/1.1 (`(npl http)`)

Pure-NPL HTTP/1.1 client and virtual-thread concurrent server built on
`(npl net)`, `(npl uri)`, and `(npl thread virtual)`. Supports
`Content-Length`, `Transfer-Encoding: chunked`, `Connection: keep-alive`/`close`,
case-insensitive header lookup, and client redirects.

```scheme
(import (scheme base) (npl http) (npl json))

(define srv
  (http-server-start "127.0.0.1" 0
    (lambda (req)
      (make-http-response
        200
        '(("Content-Type" . "application/json"))
        (json->string `((path . ,(http-request-uri req))))))))

(define url (string-append "http://127.0.0.1:"
                           (number->string (http-server-port srv))
                           "/ping"))
(define resp (http-get url))
(http-response-status resp)            ; => 200
(utf8->string (http-response-body resp)) ; => "{\"path\":\"/ping\"}"
(http-server-stop srv)
```

Exports: `make-http-request`, `http-request?`, `http-request-method`,
`http-request-uri`, `http-request-headers`, `http-request-body`,
`make-http-response`, `http-response?`, `http-response-status`,
`http-response-reason`, `http-response-headers`, `http-response-body`,
`http-header-ref`, `http-header-set`, `http-request`, `http-get`, `http-post`,
`http-server?`, `http-server-port`, `http-server-start`, `http-server-stop`,
`http-serve`.

---

## Benchmarks: NPL vs Guile vs Racket

Run `python tools/bench_net_http.py` to compare NPL (`nplc` native executable),
GNU Guile 3.x (bytecode-compiled), and Racket (`raco make` bytecode) across five
classic workloads driven by the same Python client harness:

1. **`hello`**: Cold process startup + `"Hello, world!"` output (median of 5 runs).
2. **`tcp-echo`**: Persistent TCP loopback echo (2,000 roundtrips).
3. **`tcp-timeserver`**: TCP daytime/timeserver (300 sequential connect-read-close cycles).
4. **`http-static`**: HTTP/1.1 static 4 KB payload (300 requests, 8 concurrent workers).
5. **`http-dynamic`**: HTTP/1.1 dynamic URI query + JSON response (300 requests, 8 workers).

Reference measurements (Windows 11 x86-64, CLANG64 `nplc` / MSYS2 Guile / Racket CS):

| Workload | NPL (`nplc`) | Guile 3.x | Racket CS | Notes |
|---|---:|---:|---:|---|
| `hello` (cold startup) | **11.7 ms** (85.3/s) | 57.1 ms (17.5/s) | 206.5 ms (4.8/s) | Native AOT binary is 4.9× faster than Guile, 17.6× faster than Racket |
| `tcp-echo` (2,000 ops) | **92.1 µs/op** (10,856 ops/s) | 79.1 µs/op (12,650 ops/s) | 95.9 µs/op (10,422 ops/s) | Virtual threads + `WSAPoll` match Guile/Racket raw TCP throughput |
| `tcp-timeserver` (300 conns) | **10.4 ms/conn** (95.8/s) | 10.5 ms/conn (95.2/s) | 10.0 ms/conn (100.1/s) | Loopback TCP connect-latency bound; all three are within ~5% |
| `http-static` (300 reqs, 8 workers) | 3.29 ms/req (303.8 req/s) | 0.72 ms/req (1,383 req/s) | 0.41 ms/req (2,452 req/s) | NPL currently uses unbuffered 1-byte `socket-read-line` syscalls per header byte |
| `http-dynamic` (300 reqs, 8 workers) | 4.40 ms/req (227.2 req/s) | 1.00 ms/req (995 req/s) | 0.40 ms/req (2,528 req/s) | Pure-NPL URI + JSON + HTTP/1.1; adding buffered socket reads is the primary next optimization |
