# Networking and async I/O

Use `(npl net)` for TCP streams and UDP datagrams. This tutorial uses a virtual thread to accept a single TCP connection while the main thread connects to it. For HTTP or JSON, skip to [Web and data](web.md).

## Echo one line over TCP

Save as `echo.scm` and run `npli echo.scm`. The listener binds to loopback only; port `0` asks the OS to assign a free port.

```scheme
(import (scheme base) (scheme write) (npl net) (npl thread virtual))

(define (with-socket socket use)
  (dynamic-wind
    (lambda () #f)
    (lambda () (use socket))
    (lambda () (socket-close socket))))

(define listener (tcp-listen "127.0.0.1" 0))
(dynamic-wind
  (lambda () #f)
  (lambda ()
    (define worker
      (make-virtual-thread
        (lambda ()
          (with-socket (tcp-accept listener)
            (lambda (peer)
              (let ((line (socket-read-line peer)))
                (unless (eof-object? line)
                  (socket-write-all peer (string-append line "\n")))))))))
    (virtual-thread-start! worker)
    (with-socket (tcp-connect "127.0.0.1" (tcp-local-port listener))
      (lambda (client)
        (socket-write-all client "hello\n")
        (display (socket-read-line client))
        (newline)))
    (virtual-thread-join! worker))
  (lambda () (tcp-close listener)))
```

The client prints `hello`. TCP does not preserve write boundaries; the newline defines where this protocol's message ends. `socket-write-all` handles partial writes; prefer `socket-read-exact` for a known byte count and `socket-read` for incremental processing. For a service, bound the message size and configure timeouts rather than waiting indefinitely.

## Choose a waiting model

The ordinary socket API waits for readiness. Inside a virtual thread, NPL parks that logical thread so a carrier can run other work. On a native thread, the wait blocks that thread in a GC-aware region. Use `socket-read-available`, `socket-write-available`, and poll sets only if you are driving readiness yourself. UDP keeps datagram boundaries; use `udp-receive-from` to receive a bytevector and the sender's host and port.

See [Concurrency](thread.md) for joins and shared state, or [runtime architecture](../reference/architecture.md) for the poller and handle lifetime model.

## Send and reply to a UDP datagram

Unlike TCP, UDP delivers datagrams, not an ordered stream. Keep each message self-contained and use the sender address returned by the receive operation for a reply. This exercise runs entirely on loopback; a real service must handle loss, duplication, truncation, and a receive that never arrives.

```scheme doc-run
(import (scheme base) (scheme cxr) (scheme write) (npl net))

(define receiver (udp-open))
(define sender (udp-open))
(dynamic-wind
  (lambda () #f)
  (lambda ()
    (udp-bind! receiver "127.0.0.1" 0)
    (udp-bind! sender "127.0.0.1" 0)
    (udp-send-to sender "ping" "127.0.0.1" (udp-local-port receiver))
    (let-values (((bytes host port) (udp-receive-from receiver 32)))
      (write (utf8->string bytes))
      (newline)
      (udp-send-to receiver "pong" host port))
    (let-values (((bytes host port) (udp-receive-from sender 32)))
      (write (list (utf8->string bytes) (= port (udp-local-port receiver))))
      (newline)))
  (lambda () (udp-close sender) (udp-close receiver)))
;; "ping"
;; ("pong" #t)
```

The count passed to `udp-receive-from` limits the buffer; this is not a request for the rest of the same datagram later. Add a request identifier and a timeout to your higher-level protocol if you must match replies or retry. For a stream of large messages, TCP with framing will usually be simpler.

## Wait for readiness without performing a read

Use a poll set when one loop owns several sockets or needs to wait for both sockets and application signals. The ready list contains entries of the form `(socket (read write ...))` or `(waker wake)`. Register a nonempty subset of `'(read write)` for a socket; adding it again changes its interests. A timeout is nonnegative seconds on a monotonic clock, or `#f` to wait indefinitely. `0` checks immediately and no ready entries yields `#f`.

```scheme doc-run
(import (scheme base) (scheme cxr) (scheme write) (npl net))

(define listener (tcp-listen "127.0.0.1" 0))
(define client (tcp-connect "127.0.0.1" (tcp-local-port listener)))
(define peer (tcp-accept listener))
(define poll (make-poll-set))
(dynamic-wind
  (lambda () #f)
  (lambda ()
    (poll-set-add! poll peer '(read))
    (write (socket-read-available peer 1))
    (newline)
    (socket-write-all client "x")
    (let ((ready (poll-set-wait! poll 2)))
      (unless ready (error "loopback readiness timed out"))
      (write (list (eq? peer (caar ready)) (cadar ready)
                   (socket-read-available peer 1)))
      (newline))
    (socket-shutdown client 'write)
    (unless (poll-set-wait! poll 2) (error "loopback EOF timed out"))
    (write (socket-read-available peer 1))
    (newline))
  (lambda ()
    (poll-set-close! poll)
    (socket-close peer)
    (socket-close client)
    (tcp-close listener)))
;; would-block
;; (#t (read) #u8(120))
;; 0
```

Read readiness can indicate EOF, not only bytes. Treat `'would-block` as “give control back to the event loop”; never spin trying the operation again on the same readiness result. Use the buffer form `(socket-read-available sock buffer start count)` to reuse storage. After a successful partial write, advance by the actual written count; on `'would-block` keep the pending bytes and offset unchanged. Remove the write interest once the queue empties; continuously monitoring an idle writable socket creates a busy loop.

Only one thread should call `poll-set-wait!` on a given poll set at a time. Closing the set does not close its sockets or wakers. While changing a service, compare `net-open-socket-count` before and after repeated requests, and monitor the poller counters in [Diagnostics](../reference/diagnostics.md). A half-close using `socket-shutdown` is not a substitute for releasing the socket.

### Wake an owner after publishing a change

```scheme doc-run
(import (scheme base) (scheme cxr) (scheme write) (npl net) (npl thread))

(define p (make-poll-set))
(define wake (make-waker))
(define lock (make-mutex))
(define pending '())
(define producer
  (make-thread
    (lambda ()
      (mutex-lock! lock)
      (set! pending (cons 'flush pending))
      (mutex-unlock! lock)
      (waker-set! wake))))

(dynamic-wind
  (lambda () #f)
  (lambda ()
    (poll-set-add-waker! p wake)
    (thread-start! producer)
    (let ((events (poll-set-wait! p 2)))
      (unless events (error "wake timed out"))
      (write (cadar events))
      (newline)
      (waker-clear! wake)
      (let ((commands
              (begin
                (mutex-lock! lock)
                (let ((items (reverse pending)))
                  (set! pending '())
                  (mutex-unlock! lock)
                  items))))
        (write commands)
        (newline))))
  (lambda ()
    (thread-join! producer)
    (poll-set-remove-waker! p wake)
    (poll-set-close! p)
    (waker-close! wake)))
;; wake
;; (flush)
```

A waker is level-triggered, not a counter: multiple sets before a clear may coalesce. Publish the work under synchronization **before** signaling; the owner clears the signal **before** draining the queue. If the owner drained first and cleared second, a producer could publish new work in between and have its notification erased. A wake with nothing left to do is normal, for example when a producer signals after its item has already been included in the owner's drain.

### Keep the owner loop bounded

A socket's ordinary blocking-style API is simpler than a poll set when a virtual thread can own each connection. In an explicit loop, process a bounded amount per ready source to avoid starving others, then return to the poller. Do not mix a background reader with the owner for the same TCP stream. When a connection closes, release retained input/output state as well as the handle. If networking is only the transport for a web service, use the [HTTP and TLS guide](web.md) instead of reimplementing message framing.
