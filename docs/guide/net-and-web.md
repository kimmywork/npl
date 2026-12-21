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
