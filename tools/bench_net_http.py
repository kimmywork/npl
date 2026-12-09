#!/usr/bin/env python3
"""Network, HTTP, and Hello-World benchmark suite: NPL (nplc), Guile, and Racket.

Workloads:
  1. hello          — Cold process startup + "Hello, world!" output
  2. tcp-echo       — Persistent TCP loopback echo (2000 roundtrips)
  3. tcp-timeserver — TCP daytime/timeserver (300 connect-read-close cycles)
  4. http-static    — HTTP/1.1 static 4 KB response (300 requests, 8 concurrent workers)
  5. http-dynamic   — HTTP/1.1 dynamic URI query + JSON response (300 requests, 8 workers)

All server workloads drive identical wire traffic from the same Python client
harness so server throughput and latency are directly comparable across runtimes.
"""

import argparse
import concurrent.futures
import http.client
import json
import os
import platform
import shutil
import socket
import statistics
import subprocess
import sys
import tempfile
import time

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
IS_WIN = sys.platform == "win32"

DEFAULT_NPLC = os.path.join(
    ROOT, "build-win" if IS_WIN else "build", "bin",
    "nplc.exe" if IS_WIN else "nplc"
)
DEFAULT_GUILE = r"D:\msys64\usr\bin\guile.exe" if IS_WIN else "guile"
DEFAULT_RACKET = r"D:\Tools\Racket\racket.exe" if IS_WIN else "racket"
DEFAULT_RACO = r"D:\Tools\Racket\raco.exe" if IS_WIN else "raco"
DEFAULT_NODE = "node"
DEFAULT_PYTHON = sys.executable

STATIC_BODY = ("NPL static benchmark payload line 0123456789abcdef\n" * 84).encode("utf-8")


def to_msys_path(path):
    if not IS_WIN:
        return path
    p = os.path.abspath(path).replace("\\", "/")
    if len(p) >= 2 and p[1] == ":":
        return f"/{p[0].lower()}{p[2:]}"
    return p


def build_program(impl, name, code, workdir, bins, env):
    if impl == "npl":
        src = os.path.join(workdir, f"{name}.scm")
        exe = os.path.join(workdir, f"{name}{'.exe' if IS_WIN else ''}")
        with open(src, "w", encoding="utf-8") as f:
            f.write(code)
        res = subprocess.run(
            [bins["nplc"], src, "-o", exe],
            capture_output=True, text=True, env=env, timeout=120
        )
        if res.returncode != 0:
            raise RuntimeError(f"nplc failed: {res.stderr or res.stdout}")
        return [exe]
    elif impl == "guile":
        src = os.path.join(workdir, f"{name}.scm")
        with open(src, "w", encoding="utf-8") as f:
            f.write(code)
        gsrc = to_msys_path(src) if IS_WIN else src
        # Pre-compile bytecode once so steady-state runs don't pay compile cost
        subprocess.run(
            [bins["guile"], "--no-auto-compile", "-c",
             f'(use-modules (system base compile)) (compile-file "{gsrc}")'],
            capture_output=True, text=True, env=env, timeout=120
        )
        return [bins["guile"], gsrc]
    elif impl == "racket":
        src = os.path.join(workdir, f"{name}.rkt")
        with open(src, "w", encoding="utf-8") as f:
            f.write(code)
        res = subprocess.run(
            [bins["raco"], "make", src],
            capture_output=True, text=True, env=env, timeout=120
        )
        if res.returncode != 0:
            raise RuntimeError(f"raco make failed: {res.stderr or res.stdout}")
        return [bins["racket"], src]
    elif impl == "node":
        src = os.path.join(workdir, f"{name}.mjs")
        with open(src, "w", encoding="utf-8") as f:
            f.write(code)
        return [bins["node"], src]
    elif impl == "python":
        src = os.path.join(workdir, f"{name}.py")
        with open(src, "w", encoding="utf-8") as f:
            f.write(code)
        return [bins["python"], src]
    raise ValueError(impl)


import threading


def start_server(cmd, env):
    proc = subprocess.Popen(
        cmd, stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
        text=True, env=env, bufsize=1
    )
    result = {"port": None, "lines": []}

    def reader():
        for line in proc.stdout:
            s = line.strip()
            result["lines"].append(s)
            if s.startswith("READY "):
                result["port"] = int(s.split()[1])
                return

    t = threading.Thread(target=reader, daemon=True)
    t.start()
    t.join(timeout=15.0)
    if result["port"] is not None:
        return proc, result["port"]
    proc.kill()
    proc.wait(timeout=3)
    tail = " | ".join(result["lines"][-5:])
    raise RuntimeError(f"Server failed to become READY within 15s: {tail}")


def stop_server(proc):
    if proc.poll() is None:
        proc.terminate()
        try:
            proc.wait(timeout=3)
        except subprocess.TimeoutExpired:
            proc.kill()
            proc.wait(timeout=3)


# ---- Source code templates ----

HELLO_SOURCES = {
    "npl": '(import (scheme base) (scheme write))\n(display "Hello, world!\\n")\n',
    "guile": '(display "Hello, world!\\n")\n',
    "racket": '#lang racket/base\n(displayln "Hello, world!")\n',
    "node": 'process.stdout.write("Hello, world!\\n");\n',
    "python": 'print("Hello, world!")\n',
}

TCP_ECHO_SOURCES = {
    "npl": """
(import (scheme base) (scheme write) (npl net) (npl thread virtual))
(let* ((srv (tcp-listen "127.0.0.1" 0))
       (port (tcp-local-port srv)))
  (display "READY ") (display port) (newline) (flush-output-port)
  (let accept-loop ()
    (let ((conn (tcp-accept srv)))
      (let ((vt (make-virtual-thread
                  (lambda ()
                    (dynamic-wind
                      (lambda () (values))
                      (lambda ()
                        (let loop ()
                          (let ((line (socket-read-line conn)))
                            (unless (eof-object? line)
                              (socket-write-all conn (string-append line "\\n"))
                              (loop)))))
                      (lambda () (socket-close conn)))))))
        (virtual-thread-start! vt))
      (accept-loop))))
""",
    "guile": """
(use-modules (ice-9 rdelim) (ice-9 threads))
(let ((srv (socket PF_INET SOCK_STREAM 0)))
  (setsockopt srv SOL_SOCKET SO_REUSEADDR 1)
  (bind srv AF_INET INADDR_LOOPBACK 0)
  (listen srv 128)
  (let ((port (sockaddr:port (getsockname srv))))
    (display "READY ") (display port) (newline) (force-output)
    (let accept-loop ()
      (let* ((pair (accept srv))
             (conn (car pair)))
        (call-with-new-thread
          (lambda ()
            (let loop ()
              (let ((line (read-line conn)))
                (unless (eof-object? line)
                  (display line conn)
                  (newline conn)
                  (force-output conn)
                  (loop))))
            (close-port conn)))
        (accept-loop)))))
""",
    "racket": """
#lang racket/base
(require racket/tcp)
(define listener (tcp-listen 0 128 #t "127.0.0.1"))
(define-values (_h port _rh _rp) (tcp-addresses listener #t))
(printf "READY ~a~n" port)
(flush-output)
(let loop ()
  (define-values (in out) (tcp-accept listener))
  (thread
    (lambda ()
      (let rloop ()
        (define line (read-line in 'any))
        (unless (eof-object? line)
          (display line out)
          (newline out)
          (flush-output out)
          (rloop)))
      (close-input-port in)
      (close-output-port out)))
  (loop))
""",
    "node": """
import net from 'node:net';
const srv = net.createServer((sock) => {
  sock.setNoDelay(true);
  let buf = '';
  sock.on('data', (chunk) => {
    buf += chunk.toString('utf8');
    let idx;
    while ((idx = buf.indexOf('\\n')) !== -1) {
      const line = buf.slice(0, idx + 1);
      buf = buf.slice(idx + 1);
      sock.write(line);
    }
  });
});
srv.listen(0, '127.0.0.1', () => {
  process.stdout.write(`READY ${srv.address().port}\\n`);
});
""",
    "python": """
import asyncio
async def handle(reader, writer):
    try:
        while True:
            line = await reader.readline()
            if not line:
                break
            writer.write(line)
            await writer.drain()
    finally:
        writer.close()
async def main():
    srv = await asyncio.start_server(handle, '127.0.0.1', 0)
    port = srv.sockets[0].getsockname()[1]
    print(f'READY {port}', flush=True)
    async with srv:
        await srv.serve_forever()
asyncio.run(main())
""",
}

TCP_TIMESERVER_SOURCES = {
    "npl": """
(import (scheme base) (scheme write) (npl net) (npl thread) (npl thread virtual))
(let* ((srv (tcp-listen "127.0.0.1" 0))
       (port (tcp-local-port srv)))
  (display "READY ") (display port) (newline) (flush-output-port)
  (let accept-loop ()
    (let ((conn (tcp-accept srv)))
      (let ((vt (make-virtual-thread
                  (lambda ()
                    (let ((t (number->string (exact (floor (time->seconds (current-time)))))))
                      (socket-write-all conn (string-append t "\\n"))
                      (socket-close conn))))))
        (virtual-thread-start! vt))
      (accept-loop))))
""",
    "guile": """
(use-modules (ice-9 threads))
(let ((srv (socket PF_INET SOCK_STREAM 0)))
  (setsockopt srv SOL_SOCKET SO_REUSEADDR 1)
  (bind srv AF_INET INADDR_LOOPBACK 0)
  (listen srv 128)
  (let ((port (sockaddr:port (getsockname srv))))
    (display "READY ") (display port) (newline) (force-output)
    (let accept-loop ()
      (let* ((pair (accept srv))
             (conn (car pair)))
        (call-with-new-thread
          (lambda ()
            (display (number->string (current-time)) conn)
            (newline conn)
            (force-output conn)
            (close-port conn)))
        (accept-loop)))))
""",
    "racket": """
#lang racket/base
(require racket/tcp)
(define listener (tcp-listen 0 128 #t "127.0.0.1"))
(define-values (_h port _rh _rp) (tcp-addresses listener #t))
(printf "READY ~a~n" port)
(flush-output)
(let loop ()
  (define-values (in out) (tcp-accept listener))
  (thread
    (lambda ()
      (display (number->string (current-seconds)) out)
      (newline out)
      (flush-output out)
      (close-input-port in)
      (close-output-port out)))
  (loop))
""",
    "node": """
import net from 'node:net';
const srv = net.createServer((sock) => {
  sock.end(`${Math.floor(Date.now() / 1000)}\\n`);
});
srv.listen(0, '127.0.0.1', () => {
  process.stdout.write(`READY ${srv.address().port}\\n`);
});
""",
    "python": """
import asyncio, time
async def handle(reader, writer):
    writer.write(f'{int(time.time())}\\n'.encode('ascii'))
    await writer.drain()
    writer.close()
async def main():
    srv = await asyncio.start_server(handle, '127.0.0.1', 0)
    port = srv.sockets[0].getsockname()[1]
    print(f'READY {port}', flush=True)
    async with srv:
        await srv.serve_forever()
asyncio.run(main())
""",
}


def make_http_static_sources(static_file_path):
    sf_npl = static_file_path.replace("\\", "/")
    sf_guile = to_msys_path(static_file_path) if IS_WIN else static_file_path
    sf_racket = static_file_path.replace("\\", "/")
    return {
        "npl": f"""
(import (scheme base) (scheme write) (npl fs) (npl http) (npl thread))
(define payload (read-file-bytevector "{sf_npl}"))
(define srv
  (http-server-start "127.0.0.1" 0
    (lambda (req)
      (make-http-response 200 '(("Content-Type" . "text/plain")) payload))))
(display "READY ") (display (http-server-port srv)) (newline) (flush-output-port)
(thread-sleep! 3600)
""",
        "guile": f"""
(use-modules (rnrs io ports) (rnrs bytevectors) (ice-9 rdelim) (ice-9 threads))
(define payload
  (let* ((p (open-file "{sf_guile}" "rb"))
         (bv (get-bytevector-all p)))
    (close-port p)
    bv))
(define hdr
  (string->utf8
    (string-append "HTTP/1.1 200 OK\\r\\nContent-Type: text/plain\\r\\n"
                   "Connection: close\\r\\nContent-Length: "
                   (number->string (bytevector-length payload))
                   "\\r\\n\\r\\n")))
(let ((srv (socket PF_INET SOCK_STREAM 0)))
  (setsockopt srv SOL_SOCKET SO_REUSEADDR 1)
  (bind srv AF_INET INADDR_LOOPBACK 0)
  (listen srv 128)
  (let ((port (sockaddr:port (getsockname srv))))
    (display "READY ") (display port) (newline) (force-output)
    (let accept-loop ()
      (let* ((pair (accept srv))
             (conn (car pair)))
        (call-with-new-thread
          (lambda ()
            (let drain ()
              (let ((line (read-line conn)))
                (unless (or (eof-object? line) (string=? line "") (string=? line "\\r"))
                  (drain))))
            (put-bytevector conn hdr)
            (put-bytevector conn payload)
            (force-output conn)
            (close-port conn)))
        (accept-loop)))))
""",
        "racket": f"""
#lang racket/base
(require racket/tcp racket/file)
(define payload (file->bytes "{sf_racket}"))
(define hdr
  (string->bytes/utf-8
    (format "HTTP/1.1 200 OK\\r\\nContent-Type: text/plain\\r\\nConnection: close\\r\\nContent-Length: ~a\\r\\n\\r\\n"
            (bytes-length payload))))
(define listener (tcp-listen 0 128 #t "127.0.0.1"))
(define-values (_h port _rh _rp) (tcp-addresses listener #t))
(printf "READY ~a~n" port)
(flush-output)
(let loop ()
  (define-values (in out) (tcp-accept listener))
  (thread
    (lambda ()
      (let drain ()
        (define line (read-line in 'any))
        (unless (or (eof-object? line) (string=? line ""))
          (drain)))
      (write-bytes hdr out)
      (write-bytes payload out)
      (flush-output out)
      (close-input-port in)
      (close-output-port out)))
  (loop))
""",
        "node": f"""
import http from 'node:http';
import fs from 'node:fs';
const payload = fs.readFileSync("{sf_racket}");
const srv = http.createServer((req, res) => {{
  res.writeHead(200, {{ 'Content-Type': 'text/plain', 'Content-Length': payload.length }});
  res.end(payload);
}});
srv.listen(0, '127.0.0.1', () => {{
  process.stdout.write(`READY ${{srv.address().port}}\\n`);
}});
""",
        "python": f"""
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
with open("{sf_racket}", "rb") as f:
    PAYLOAD = f.read()
class H(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"
    def log_message(self, *args): pass
    def do_GET(self):
        self.send_response(200)
        self.send_header("Content-Type", "text/plain")
        self.send_header("Content-Length", str(len(PAYLOAD)))
        self.send_header("Connection", "close")
        self.end_headers()
        self.wfile.write(PAYLOAD)
srv = ThreadingHTTPServer(("127.0.0.1", 0), H)
print(f"READY {{srv.server_address[1]}}", flush=True)
srv.serve_forever()
""",
    }


HTTP_DYNAMIC_SOURCES = {
    "npl": """
(import (scheme base) (scheme write) (npl uri) (npl json) (npl http) (npl thread))
(define srv
  (http-server-start "127.0.0.1" 0
    (lambda (req)
      (let* ((u (string->uri (http-request-uri req)))
             (q (uri-query->alist (uri-query u)))
             (name (let ((p (assoc "name" q))) (if p (cdr p) "anon")))
             (n (let ((p (assoc "n" q))) (if p (or (string->number (cdr p)) 0) 0)))
             (body (json->string
                     `((greeting . ,(string-append "hello " name))
                       (n . ,n)
                       (square . ,(* n n))))))
        (make-http-response 200 '(("Content-Type" . "application/json")) body)))))
(display "READY ") (display (http-server-port srv)) (newline) (flush-output-port)
(thread-sleep! 3600)
""",
    "guile": """
(use-modules (ice-9 rdelim) (ice-9 threads) (web uri) (rnrs bytevectors))
(define (parse-query q)
  (if (or (not q) (string-null? q)) '()
      (map (lambda (part)
             (let ((idx (string-index part #\\=)))
               (if idx
                   (cons (uri-decode (substring part 0 idx))
                         (uri-decode (substring part (+ idx 1))))
                   (cons (uri-decode part) ""))))
           (string-split q #\\&))))
(let ((srv (socket PF_INET SOCK_STREAM 0)))
  (setsockopt srv SOL_SOCKET SO_REUSEADDR 1)
  (bind srv AF_INET INADDR_LOOPBACK 0)
  (listen srv 128)
  (let ((port (sockaddr:port (getsockname srv))))
    (display "READY ") (display port) (newline) (force-output)
    (let accept-loop ()
      (let* ((pair (accept srv))
             (conn (car pair)))
        (call-with-new-thread
          (lambda ()
            (let ((req-line (read-line conn)))
              (let drain ()
                (let ((line (read-line conn)))
                  (unless (or (eof-object? line) (string=? line "") (string=? line "\\r"))
                    (drain))))
              (let* ((parts (string-split req-line #\\space))
                     (target (if (>= (length parts) 2) (cadr parts) "/"))
                     (qidx (string-index target #\\?))
                     (q (if qidx (parse-query (substring target (+ qidx 1))) '()))
                     (name (or (assoc-ref q "name") "anon"))
                     (n (or (and=> (assoc-ref q "n") string->number) 0))
                     (body (string-append "{\\"greeting\\":\\"hello " name
                                          "\\",\\"n\\":" (number->string n)
                                          ",\\"square\\":" (number->string (* n n)) "}"))
                     (bv (string->utf8 body)))
                (display (string-append "HTTP/1.1 200 OK\\r\\nContent-Type: application/json\\r\\n"
                                        "Connection: close\\r\\nContent-Length: "
                                        (number->string (bytevector-length bv))
                                        "\\r\\n\\r\\n" body)
                         conn)
                (force-output conn)))
            (close-port conn)))
        (accept-loop)))))
""",
    "racket": """
#lang racket/base
(require racket/tcp net/url json)
(define listener (tcp-listen 0 128 #t "127.0.0.1"))
(define-values (_h port _rh _rp) (tcp-addresses listener #t))
(printf "READY ~a~n" port)
(flush-output)
(let loop ()
  (define-values (in out) (tcp-accept listener))
  (thread
    (lambda ()
      (define req-line (read-line in 'any))
      (let drain ()
        (define line (read-line in 'any))
        (unless (or (eof-object? line) (string=? line ""))
          (drain)))
      (define parts (regexp-split #rx" " req-line))
      (define target (if (>= (length parts) 2) (cadr parts) "/"))
      (define u (string->url (string-append "http://127.0.0.1" target)))
      (define q (url-query u))
      (define name (let ((p (assq 'name q))) (if (and p (cdr p)) (cdr p) "anon")))
      (define n (let ((p (assq 'n q))) (if (and p (cdr p)) (or (string->number (cdr p)) 0) 0)))
      (define body (jsexpr->bytes (hasheq 'greeting (string-append "hello " name)
                                          'n n 'square (* n n))))
      (fprintf out "HTTP/1.1 200 OK\\r\\nContent-Type: application/json\\r\\nConnection: close\\r\\nContent-Length: ~a\\r\\n\\r\\n"
               (bytes-length body))
      (write-bytes body out)
      (flush-output out)
      (close-input-port in)
      (close-output-port out)))
  (loop))
""",
    "node": """
import http from 'node:http';
const srv = http.createServer((req, res) => {
  const u = new URL(req.url, 'http://127.0.0.1');
  const name = u.searchParams.get('name') ?? 'anon';
  const n = Number.parseInt(u.searchParams.get('n') ?? '0', 10) || 0;
  const body = Buffer.from(JSON.stringify({ greeting: `hello ${name}`, n, square: n * n }));
  res.writeHead(200, { 'Content-Type': 'application/json', 'Content-Length': body.length });
  res.end(body);
});
srv.listen(0, '127.0.0.1', () => {
  process.stdout.write(`READY ${srv.address().port}\\n`);
});
""",
    "python": """
import json
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import urlparse, parse_qs
class H(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"
    def log_message(self, *args): pass
    def do_GET(self):
        q = parse_qs(urlparse(self.path).query)
        name = q.get("name", ["anon"])[0]
        n = int(q.get("n", ["0"])[0])
        body = json.dumps({"greeting": f"hello {name}", "n": n, "square": n * n}).encode("utf-8")
        self.send_response(200)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Connection", "close")
        self.end_headers()
        self.wfile.write(body)
srv = ThreadingHTTPServer(("127.0.0.1", 0), H)
print(f"READY {srv.server_address[1]}", flush=True)
srv.serve_forever()
""",
}


# ---- Drivers ----

def run_hello(cmd, env, runs=5):
    times = []
    for _ in range(runs):
        t0 = time.perf_counter()
        res = subprocess.run(cmd, capture_output=True, text=True, env=env, timeout=30)
        t1 = time.perf_counter()
        if res.returncode != 0 or "Hello, world!" not in res.stdout:
            raise RuntimeError(f"hello failed: {res.stdout} {res.stderr}")
        times.append((t1 - t0) * 1000.0)
    med = statistics.median(times)
    return {"median_ms": med, "ops_per_sec": 1000.0 / med if med > 0 else 0.0,
            "us_per_op": med * 1000.0}


def run_tcp_echo(port, ops=2000):
    with socket.create_connection(("127.0.0.1", port), timeout=10) as s:
        s.setsockopt(socket.IPPROTO_TCP, socket.TCP_NODELAY, 1)
        f = s.makefile("rwb", buffering=0)
        # Warmup
        for _ in range(20):
            f.write(b"ping\n")
            assert f.readline().strip() == b"ping"
        t0 = time.perf_counter()
        for _ in range(ops):
            f.write(b"ping\n")
            line = f.readline()
            if line.strip() != b"ping":
                raise RuntimeError(f"echo mismatch: {line!r}")
        t1 = time.perf_counter()
    ms = (t1 - t0) * 1000.0
    return {"median_ms": ms, "ops_per_sec": ops / (t1 - t0), "us_per_op": (ms * 1000.0) / ops}


def run_tcp_timeserver(port, ops=300):
    def one():
        with socket.create_connection(("127.0.0.1", port), timeout=10) as s:
            data = b""
            while True:
                chunk = s.recv(128)
                if not chunk:
                    break
                data += chunk
            assert int(data.strip()) > 0

    for _ in range(10):
        one()
    t0 = time.perf_counter()
    for _ in range(ops):
        one()
    t1 = time.perf_counter()
    ms = (t1 - t0) * 1000.0
    return {"median_ms": ms, "ops_per_sec": ops / (t1 - t0), "us_per_op": (ms * 1000.0) / ops}


def run_http_workload(port, path, check_fn, ops=300, concurrency=8):
    def one(_):
        conn = http.client.HTTPConnection("127.0.0.1", port, timeout=10)
        try:
            conn.request("GET", path, headers={"Connection": "close"})
            resp = conn.getresponse()
            body = resp.read()
            if resp.status != 200 or not check_fn(body):
                raise RuntimeError(f"bad response {resp.status}: {body[:80]!r}")
        finally:
            conn.close()

    for _ in range(8):
        one(0)
    t0 = time.perf_counter()
    with concurrent.futures.ThreadPoolExecutor(max_workers=concurrency) as ex:
        list(ex.map(one, range(ops)))
    t1 = time.perf_counter()
    ms = (t1 - t0) * 1000.0
    return {"median_ms": ms, "ops_per_sec": ops / (t1 - t0), "us_per_op": (ms * 1000.0) / ops}


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--nplc", default=DEFAULT_NPLC)
    parser.add_argument("--guile", default=DEFAULT_GUILE)
    parser.add_argument("--racket", default=DEFAULT_RACKET)
    parser.add_argument("--raco", default=DEFAULT_RACO)
    parser.add_argument("--node", default=DEFAULT_NODE)
    parser.add_argument("--python", default=DEFAULT_PYTHON)
    parser.add_argument("--impl", default="")
    parser.add_argument("--json-out", default="")
    args = parser.parse_args()

    bins = {
        "nplc": args.nplc, "guile": args.guile, "racket": args.racket,
        "raco": args.raco, "node": args.node, "python": args.python,
    }
    env = os.environ.copy()
    if IS_WIN:
        env["PATH"] = r"D:\msys64\clang64\bin;" + env.get("PATH", "")

    if args.impl:
        impls = [x.strip() for x in args.impl.split(",") if x.strip()]
    else:
        impls = ["npl"]
        if os.path.exists(bins["guile"]) or shutil.which(bins["guile"]):
            impls.append("guile")
        if (os.path.exists(bins["racket"]) or shutil.which(bins["racket"])) and (
            os.path.exists(bins["raco"]) or shutil.which(bins["raco"])
        ):
            impls.append("racket")
        if os.path.exists(bins["node"]) or shutil.which(bins["node"]):
            impls.append("node")
        if os.path.exists(bins["python"]) or shutil.which(bins["python"]):
            impls.append("python")

    results = {"meta": {"platform": platform.platform(), "cpus": os.cpu_count()}, "workloads": {}}

    print(f"| {'Workload':<16} | {'Impl':<7} | {'Total (ms)':>10} | {'us/op':>10} | {'ops/s':>10} |")
    print(f"|{'-'*18}|{'-'*9}|{'-'*12}|{'-'*12}|{'-'*12}|")

    with tempfile.TemporaryDirectory() as workdir:
        static_file = os.path.join(workdir, "static.txt")
        with open(static_file, "wb") as f:
            f.write(STATIC_BODY)

        suite = [
            ("hello", HELLO_SOURCES, None),
            ("tcp-echo", TCP_ECHO_SOURCES, lambda p: run_tcp_echo(p, 2000)),
            ("tcp-timeserver", TCP_TIMESERVER_SOURCES, lambda p: run_tcp_timeserver(p, 300)),
            ("http-static", make_http_static_sources(static_file),
             lambda p: run_http_workload(p, "/static", lambda b: len(b) == len(STATIC_BODY), 300, 8)),
            ("http-dynamic", HTTP_DYNAMIC_SOURCES,
             lambda p: run_http_workload(
                 p, "/hello?name=world&n=42",
                 lambda b: json.loads(b.decode("utf-8")) == {"greeting": "hello world", "n": 42, "square": 1764},
                 300, 8)),
        ]

        for wname, sources, driver in suite:
            results["workloads"][wname] = {}
            for impl in impls:
                try:
                    cmd = build_program(impl, f"{wname}_{impl}", sources[impl], workdir, bins, env)
                    if driver is None:
                        res = run_hello(cmd, env, runs=5)
                    else:
                        proc, port = start_server(cmd, env)
                        try:
                            res = driver(port)
                        finally:
                            stop_server(proc)
                    results["workloads"][wname][impl] = res
                    print(f"| {wname:<16} | {impl:<7} | {res['median_ms']:>10.2f} | {res['us_per_op']:>10.1f} | {res['ops_per_sec']:>10.1f} |")
                except Exception as exc:
                    results["workloads"][wname][impl] = {"error": str(exc)}
                    print(f"| {wname:<16} | {impl:<7} | {'ERR':>10} | {str(exc)[:22]:>22} |")

    if args.json_out:
        with open(args.json_out, "w", encoding="utf-8") as f:
            json.dump(results, f, indent=2)


if __name__ == "__main__":
    main()
