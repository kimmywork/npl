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
| `(npl tls)` | Nonblocking TLS 1.2/1.3 client | `npl_tls` external native package (Mbed TLS 3.6 LTS, memory BIO) + pure NPL on `(npl net)` |
| `(npl http)` | HTTP/1.1 & HTTPS client and virtual-thread server | Pure NPL on `(npl net)`, `(npl tls)`, `(npl uri)`, `(npl thread virtual)` |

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

Pure-NPL RFC 8259 / [SRFI 180](https://srfi.schemers.org/srfi-180/srfi-180.html) parser and serializer.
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

## TLS Client (`(npl tls)`)

Nonblocking TLS 1.2/1.3 client backed by Mbed TLS 3.6 LTS (`npl_tls` external
native package, enabled by default via `-DNPL_ENABLE_TLS=ON`). All network I/O
runs through `(npl net)`'s `<tcp-socket>` (inheriting `io-poller` virtual-thread
parking and `socket-timeout`), while `libnpl_tls` operates strictly on an
in-memory BIO with zero blocking socket syscalls.

Certificate chain verification and SNI/hostname matching are enabled by default.
`(default-tls-config)` loads the platform's system root CA bundle (Linux/macOS
standard PEM paths and `SSL_CERT_FILE`, Windows `ROOT` certificate store via
CryptoAPI) and caches the resulting `<tls-config>`. Passing `-DNPL_ENABLE_TLS=OFF`
builds a zero-dependency stub where `(tls-available?)` returns `#f`.

```scheme
(import (scheme base) (npl tls))

(define sock (tls-connect "example.com" 443))
(tls-peer-verified? sock)     ; => #t
(tls-protocol-version sock)   ; => "TLSv1.3"
(tls-write-all sock "GET / HTTP/1.1\r\nHost: example.com\r\nConnection: close\r\n\r\n")
(tls-read-line sock)          ; => "HTTP/1.1 200 OK"
(tls-close sock)
```

Exports: `tls-available?`, `tls-version`, `tls-config?`, `make-tls-config`,
`default-tls-config`, `tls-config-free!`, `tls-config-verify-set!`,
`tls-config-add-ca-pem!`, `tls-config-add-ca-file!`,
`tls-config-load-system-ca!`, `tls-socket?`, `tls-connect`, `tls-wrap-client`,
`tls-read`, `tls-read-exact`, `tls-read-line`, `tls-write`, `tls-write-all`,
`tls-timeout`, `tls-timeout-set!`, `tls-close`, `tls-peer-verified?`,
`tls-protocol-version`, `tls-cipher-suite`, `tls-open-session-count`.

---

## HTTP/1.1 and HTTPS (`(npl http)`)

Pure-NPL HTTP/1.1 & HTTPS client and virtual-thread concurrent server built on
`(npl net)`, `(npl tls)`, `(npl uri)`, and `(npl thread virtual)`. Supports
`https://` client requests (with default port 443, system CA verification via
`(default-tls-config)`, or a custom `<tls-config>` via the
`current-http-tls-config` parameter), `Content-Length`,
`Transfer-Encoding: chunked`, `Connection: keep-alive`/`close`,
case-insensitive header lookup, and cross-origin credential-stripping redirects.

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
`http-header-ref`, `http-header-set`, `current-http-tls-config`, `http-request`, `http-get`, `http-post`,
`http-server?`, `http-server-port`, `http-server-start`, `http-server-stop`,
`http-serve`.

---

## Benchmarks: NPL vs Guile vs Racket vs Node.js vs Python

Run `python tools/bench_net_http.py` to compare NPL (`nplc` native executable),
GNU Guile 3.x (bytecode-compiled), Racket CS (`raco make`), Node.js (stdlib
`node:net`/`node:http`), and Python 3 (stdlib `asyncio`/`http.server`, no
third-party frameworks) across five classic workloads driven by the same Python
client harness:

1. **`hello`**: Cold process startup + `"Hello, world!"` output (median of 5 runs).
2. **`tcp-echo`**: Persistent TCP loopback echo (2,000 roundtrips).
3. **`tcp-timeserver`**: TCP daytime/timeserver (300 sequential connect-read-close cycles).
4. **`http-static`**: HTTP/1.1 static 4 KB payload (300 requests, 8 concurrent workers).
5. **`http-dynamic`**: HTTP/1.1 dynamic URI query + JSON response (300 requests, 8 workers).

Reference measurements (Windows 11 x86-64, CLANG64 `nplc` / MSYS2 Guile / Racket CS / Node.js v26 / Python 3.12, post-security-hardening):

| Workload | NPL (`nplc`) | Guile 3.x | Racket CS | Node.js (stdlib) | Python 3 (stdlib) |
|---|---:|---:|---:|---:|---:|
| `hello` (cold startup) | **10.6 ms** (94.1/s) | 58.5 ms (17.1/s) | 206.6 ms (4.8/s) | 56.1 ms (17.8/s) | 31.6 ms (31.6/s) |
| `tcp-echo` (2,000 ops) | **94.3 µs/op** (10,608/s) | 71.7 µs/op (13,957/s) | 96.3 µs/op (10,386/s) | **69.1 µs/op** (14,465/s) | 102.5 µs/op (9,760/s) |
| `tcp-timeserver` (300 conns) | **8.45 ms** (118.4/s) | 9.11 ms (109.8/s) | 9.51 ms (105.2/s) | **7.00 ms** (142.8/s) | 8.58 ms (116.5/s) |
| `http-static` (300 reqs, 8 workers) | **0.77 ms** (1,299/s) | 0.77 ms (1,303/s) | **0.41 ms** (2,442/s) | 0.42 ms (2,386/s) | 1.78 ms (560/s) |
| `http-dynamic` (300 reqs, 8 workers) | **1.51 ms** (663/s) | 0.94 ms (1,069/s) | **0.40 ms** (2,522/s) | 0.43 ms (2,353/s) | 1.79 ms (559/s) |

Key takeaways:
- **Cold startup (`hello`)**: NPL's native AOT binary is **3.0× faster than Python**, **5.3× faster than Node.js**, **5.5× faster than Guile**, and **19.4× faster than Racket**.
- **TCP (`tcp-echo` / `tcp-timeserver`)**: With `TCP_NODELAY` on the `io-poller` wakeup channel, zero-allocation 2-arg `char=?`, and virtual-thread per-connection handling, NPL reaches **10,608 ops/s** on `tcp-echo` (ahead of Racket CS and Python) and **118.4 conn/s** on `tcp-timeserver` (ahead of Python, Guile, and Racket).
- **HTTP/1.1 (`http-static` / `http-dynamic`)**: With the 8 KB buffered socket reader in `(npl net)`, single-write header+body coalescing in `(npl http)`, and full request-smuggling/header-injection hardening, pure-NPL HTTP/1.1 reaches **1,299 req/s** on static 4 KB responses (matching Guile and **2.3× faster than Python**) and **663 req/s** on dynamic URI+JSON responses (**1.18× faster than Python**).
- **Known concurrency bottleneck on `http-dynamic`**: Single-threaded `string->uri` + `uri-query->alist` + `json->string` takes only ~56 µs/op, and at `concurrency=1` `http-dynamic` matches `http-static`. Under 8 concurrent workers, `npl_alloc_object` currently acquires a single global `npl_heap_lock()` on every allocation and triggers more frequent STW minor GCs; introducing per-thread TLABs (Thread-Local Allocation Buffers) in `runtime/alloc.c` is the main future lever to close the remaining gap to Racket CS and Node.js.

### Client proxies

`http-request`, `http-get` and `http-post` consult `http_proxy` for HTTP and
`https_proxy` (also `HTTPS_PROXY`) for HTTPS on each redirect hop. Use a URL
such as `http://proxy.example:3128`. HTTP uses absolute request targets. HTTPS
uses CONNECT and verifies the destination hostname with `current-http-tls-config`.
`no_proxy` (also `NO_PROXY`) accepts comma-separated host or domain names,
optional ports, and `*`. Lowercase variables take precedence. Uppercase
`HTTP_PROXY` is ignored because CGI can populate it from a request header.
Set `current-http-proxy` to `#f` for direct access or to an HTTP proxy URL
to override the environment. Proxy credentials and TLS-to-proxy are unsupported.
