#!/usr/bin/env python3
"""Concurrency & control benchmark suite: NPL (nplc), Guile, and Racket.

Measures in-process steady-state latency and throughput (excluding process/VM
startup) across NPL native executables, GNU Guile 3.x (MSYS2/POSIX), and
Racket 9.x [cs] on equivalent threading, virtual/green-thread, mutex,
atomic CAS, delimited prompt/abort, and parameter/continuation-mark workloads.
"""

import argparse
import json
import os
import platform
import shutil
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


def to_msys_path(path):
    if not IS_WIN:
        return path
    p = os.path.abspath(path).replace("\\", "/")
    if len(p) >= 2 and p[1] == ":":
        return f"/{p[0].lower()}{p[2:]}"
    return p


NPL_TIMER = """
(define (bench-report thunk)
  (let* ((t0 (time->seconds (current-time)))
         (res (thunk))
         (t1 (time->seconds (current-time)))
         (ms (* (- t1 t0) 1000.0)))
    (display "BENCH ")
    (display ms)
    (display " ")
    (display res)
    (newline)))
"""

GUILE_TIMER = """
(define (bench-report thunk)
  (let* ((t0 (get-internal-real-time))
         (res (thunk))
         (t1 (get-internal-real-time))
         (ms (* (/ (- t1 t0) (exact->inexact internal-time-units-per-second)) 1000.0)))
    (display "BENCH ")
    (display ms)
    (display " ")
    (display res)
    (newline)))
"""

RACKET_TIMER = """
(define (bench-report thunk)
  (let* ((t0 (current-inexact-monotonic-milliseconds))
         (res (thunk))
         (t1 (current-inexact-monotonic-milliseconds))
         (ms (- t1 t0)))
    (printf "BENCH ~a ~a~n" ms res)))
"""


NPL_BLOCKING_WORKLOAD = """
(import (scheme base) (scheme write) (npl thread) (npl thread virtual))
{timer}
(define (work)
  (thread-sleep! 0.01)
  1)
(define (run count)
  (let start ((left count) (workers '()))
    (if (= left 0)
        (let join ((workers workers) (completed 0))
          (if (null? workers)
              completed
              (join (cdr workers) (+ completed (virtual-thread-join! (car workers))))))
        (let ((worker (make-virtual-thread (lambda () {call}))))
          (virtual-thread-start! worker)
          (start (- left 1) (cons worker workers))))))
(bench-report (lambda () (run 32)))
"""


WORKLOADS = {
    "B12-carrier-block": {
        "ops": 32,
        "expected": "32",
        "npl": NPL_BLOCKING_WORKLOAD.format(timer=NPL_TIMER, call="(work)"),
    },
    "B12-helper-block": {
        "ops": 32,
        "expected": "32",
        "npl": NPL_BLOCKING_WORKLOAD.format(
            timer=NPL_TIMER, call="(virtual-thread-block! work)"
        ),
    },
    "B12-virtual-sleep": {
        "ops": 32,
        "expected": "32",
        "npl": NPL_BLOCKING_WORKLOAD.format(
            timer=NPL_TIMER, call="(begin (virtual-thread-sleep! 0.01) 1)"
        ),
    },
    # B2: OS / native thread create + start + join (500 threads)
    "B2-thread-spawn": {
        "ops": 500,
        "expected": "124750",
        "npl": f"""
(import (scheme base) (scheme write) (npl thread))
{NPL_TIMER}
(define (run n)
  (let loop ((i 0) (acc 0))
    (if (= i n)
        acc
        (let ((t (make-thread (lambda () i))))
          (thread-start! t)
          (loop (+ i 1) (+ acc (thread-join! t)))))))
(bench-report (lambda () (run 500)))
""",
        "guile": f"""
(use-modules (ice-9 threads))
{GUILE_TIMER}
(define (run n)
  (let loop ((i 0) (acc 0))
    (if (= i n)
        acc
        (let ((t (call-with-new-thread (lambda () i))))
          (loop (+ i 1) (+ acc (join-thread t)))))))
(bench-report (lambda () (run 500)))
""",
        "racket": f"""
#lang racket/base
{RACKET_TIMER}
(define (run n)
  (let loop ((i 0) (acc 0))
    (if (= i n)
        acc
        (let* ((res (box 0))
               (t (thread (lambda () (set-box! res i)))))
          (thread-wait t)
          (loop (+ i 1) (+ acc (unbox res)))))))
(bench-report (lambda () (run 500)))
""",
    },

    # B2v: Virtual / green thread spawn + join (2000 lightweight tasks)
    "B2v-vthread-spawn": {
        "ops": 2000,
        "expected": "1999000",
        "npl": f"""
(import (scheme base) (scheme write) (npl thread) (npl thread virtual))
{NPL_TIMER}
(define (run n)
  (let ((ts (make-vector n #f)))
    (let spawn ((i 0))
      (when (< i n)
        (let ((t (make-virtual-thread (lambda () i))))
          (vector-set! ts i t)
          (virtual-thread-start! t))
        (spawn (+ i 1))))
    (let join ((i 0) (acc 0))
      (if (= i n)
          acc
          (join (+ i 1) (+ acc (virtual-thread-join! (vector-ref ts i))))))))
(bench-report (lambda () (run 2000)))
""",
        "racket": f"""
#lang racket/base
{RACKET_TIMER}
(define (run n)
  (let ((ts (make-vector n #f))
        (rs (make-vector n 0)))
    (let spawn ((i 0))
      (when (< i n)
        (vector-set! ts i (thread (lambda () (vector-set! rs i i))))
        (spawn (+ i 1))))
    (let join ((i 0) (acc 0))
      (if (= i n)
          acc
          (begin
            (thread-wait (vector-ref ts i))
            (join (+ i 1) (+ acc (vector-ref rs i))))))))
(bench-report (lambda () (run 2000)))
""",
    },

    # B3: Yield ring (16 virtual/green threads x 2000 yields = 32000 switches)
    "B3-yield-ring": {
        "ops": 32000,
        "expected": "32000",
        "npl": f"""
(import (scheme base) (scheme write) (npl thread) (npl thread virtual))
{NPL_TIMER}
(define (worker steps)
  (let loop ((i 0))
    (if (= i steps)
        steps
        (begin
          (virtual-thread-yield!)
          (loop (+ i 1))))))
(define (run k steps)
  (let ((ts (make-vector k #f)))
    (let spawn ((i 0))
      (when (< i k)
        (let ((t (make-virtual-thread (lambda () (worker steps)))))
          (vector-set! ts i t)
          (virtual-thread-start! t))
        (spawn (+ i 1))))
    (let join ((i 0) (acc 0))
      (if (= i k)
          acc
          (join (+ i 1) (+ acc (virtual-thread-join! (vector-ref ts i))))))))
(bench-report (lambda () (run 16 2000)))
""",
        "guile": f"""
(use-modules (ice-9 threads))
{GUILE_TIMER}
(define (worker steps)
  (let loop ((i 0))
    (if (= i steps)
        steps
        (begin
          (yield)
          (loop (+ i 1))))))
(define (run k steps)
  (let ((ts (make-vector k #f)))
    (let spawn ((i 0))
      (when (< i k)
        (vector-set! ts i (call-with-new-thread (lambda () (worker steps))))
        (spawn (+ i 1))))
    (let join ((i 0) (acc 0))
      (if (= i k)
          acc
          (join (+ i 1) (+ acc (join-thread (vector-ref ts i))))))))
(bench-report (lambda () (run 16 2000)))
""",
        "racket": f"""
#lang racket/base
{RACKET_TIMER}
(define (worker steps)
  (let loop ((i 0))
    (if (= i steps)
        steps
        (begin
          (sleep 0)
          (loop (+ i 1))))))
(define (run k steps)
  (let ((ts (make-vector k #f))
        (rs (make-vector k 0)))
    (let spawn ((i 0))
      (when (< i k)
        (vector-set! ts i (thread (lambda () (vector-set! rs i (worker steps)))))
        (spawn (+ i 1))))
    (let join ((i 0) (acc 0))
      (if (= i k)
          acc
          (begin
            (thread-wait (vector-ref ts i))
            (join (+ i 1) (+ acc (vector-ref rs i))))))))
(bench-report (lambda () (run 16 2000)))
""",
    },

    # B5: Mutex contention (4 threads x 25000 lock/inc/unlock = 100000 ops)
    "B5-mutex-contend": {
        "ops": 100000,
        "expected": "100000",
        "npl": f"""
(import (scheme base) (scheme write) (npl thread))
{NPL_TIMER}
(define m (make-mutex))
(define counter 0)
(define (worker n)
  (let loop ((i 0))
    (when (< i n)
      (mutex-lock! m)
      (set! counter (+ counter 1))
      (mutex-unlock! m)
      (loop (+ i 1)))))
(bench-report
  (lambda ()
    (let ((ts (make-vector 4 #f)))
      (let s ((i 0))
        (when (< i 4)
          (let ((t (make-thread (lambda () (worker 25000)))))
            (vector-set! ts i t)
            (thread-start! t))
          (s (+ i 1))))
      (let j ((i 0))
        (when (< i 4)
          (thread-join! (vector-ref ts i))
          (j (+ i 1))))
      counter)))
""",
        "guile": f"""
(use-modules (ice-9 threads))
{GUILE_TIMER}
(define m (make-mutex))
(define counter 0)
(define (worker n)
  (let loop ((i 0))
    (when (< i n)
      (lock-mutex m)
      (set! counter (+ counter 1))
      (unlock-mutex m)
      (loop (+ i 1)))))
(bench-report
  (lambda ()
    (let ((ts (make-vector 4 #f)))
      (let s ((i 0))
        (when (< i 4)
          (vector-set! ts i (call-with-new-thread (lambda () (worker 25000))))
          (s (+ i 1))))
      (let j ((i 0))
        (when (< i 4)
          (join-thread (vector-ref ts i))
          (j (+ i 1))))
      counter)))
""",
        "racket": f"""
#lang racket/base
{RACKET_TIMER}
(define sem (make-semaphore 1))
(define counter 0)
(define (worker n)
  (let loop ((i 0))
    (when (< i n)
      (semaphore-wait sem)
      (set! counter (+ counter 1))
      (semaphore-post sem)
      (loop (+ i 1)))))
(bench-report
  (lambda ()
    (let ((ts (make-vector 4 #f)))
      (let s ((i 0))
        (when (< i 4)
          (vector-set! ts i (thread (lambda () (worker 25000))))
          (s (+ i 1))))
      (let j ((i 0))
        (when (< i 4)
          (thread-wait (vector-ref ts i))
          (j (+ i 1))))
      counter)))
""",
    },

    # B6-1t: Single-thread atomic counter (500000 ops)
    "B6-atomic-1t": {
        "ops": 500000,
        "expected": "500000",
        "npl": f"""
(import (scheme base) (scheme write) (npl thread) (npl atomic))
{NPL_TIMER}
(define counter (make-atomic-fxbox 0))
(bench-report
  (lambda ()
    (let loop ((i 0))
      (when (< i 500000)
        (atomic-fxbox+/fetch! counter 1 (memory-order relaxed))
        (loop (+ i 1))))
    (atomic-fxbox-ref counter)))
""",
        "guile": f"""
(use-modules (ice-9 atomic))
{GUILE_TIMER}
(define counter (make-atomic-box 0))
(define (inc!)
  (let retry ((old (atomic-box-ref counter)))
    (let ((cur (atomic-box-compare-and-swap! counter old (+ old 1))))
      (unless (eqv? cur old)
        (retry cur)))))
(bench-report
  (lambda ()
    (let loop ((i 0))
      (when (< i 500000)
        (inc!)
        (loop (+ i 1))))
    (atomic-box-ref counter)))
""",
        "racket": f"""
#lang racket/base
{RACKET_TIMER}
(define counter (box 0))
(define (inc!)
  (let retry ()
    (let ((old (unbox counter)))
      (unless (box-cas! counter old (+ old 1))
        (retry)))))
(bench-report
  (lambda ()
    (let loop ((i 0))
      (when (< i 500000)
        (inc!)
        (loop (+ i 1))))
    (unbox counter)))
""",
    },

    # B6-4t: 4-thread atomic counter (4 threads x 100000 = 400000 ops)
    "B6-atomic-4t": {
        "ops": 400000,
        "expected": "400000",
        "npl": f"""
(import (scheme base) (scheme write) (npl thread) (npl atomic))
{NPL_TIMER}
(define counter (make-atomic-fxbox 0))
(define (worker n)
  (let loop ((i 0))
    (when (< i n)
      (atomic-fxbox+/fetch! counter 1 (memory-order relaxed))
      (loop (+ i 1)))))
(bench-report
  (lambda ()
    (let ((ts (make-vector 4 #f)))
      (let s ((i 0))
        (when (< i 4)
          (let ((t (make-thread (lambda () (worker 100000)))))
            (vector-set! ts i t)
            (thread-start! t))
          (s (+ i 1))))
      (let j ((i 0))
        (when (< i 4)
          (thread-join! (vector-ref ts i))
          (j (+ i 1))))
      (atomic-fxbox-ref counter))))
""",
        "guile": f"""
(use-modules (ice-9 threads) (ice-9 atomic))
{GUILE_TIMER}
(define counter (make-atomic-box 0))
(define (inc!)
  (let retry ((old (atomic-box-ref counter)))
    (let ((cur (atomic-box-compare-and-swap! counter old (+ old 1))))
      (unless (eqv? cur old)
        (retry cur)))))
(define (worker n)
  (let loop ((i 0))
    (when (< i n)
      (inc!)
      (loop (+ i 1)))))
(bench-report
  (lambda ()
    (let ((ts (make-vector 4 #f)))
      (let s ((i 0))
        (when (< i 4)
          (vector-set! ts i (call-with-new-thread (lambda () (worker 100000))))
          (s (+ i 1))))
      (let j ((i 0))
        (when (< i 4)
          (join-thread (vector-ref ts i))
          (j (+ i 1))))
      (atomic-box-ref counter))))
""",
        "racket": f"""
#lang racket/base
{RACKET_TIMER}
(define counter (box 0))
(define (inc!)
  (let retry ()
    (let ((old (unbox counter)))
      (unless (box-cas! counter old (+ old 1))
        (retry)))))
(define (worker n)
  (let loop ((i 0))
    (when (< i n)
      (inc!)
      (loop (+ i 1)))))
(bench-report
  (lambda ()
    (let ((ts (make-vector 4 #f)))
      (let s ((i 0))
        (when (< i 4)
          (vector-set! ts i (thread (lambda () (worker 100000))))
          (s (+ i 1))))
      (let j ((i 0))
        (when (< i 4)
          (thread-wait (vector-ref ts i))
          (j (+ i 1))))
      (unbox counter))))
""",
    },

    # B8: Delimited prompt + abort (50000 prompt/abort cycles)
    "B8-prompt-abort": {
        "ops": 50000,
        "expected": "1249975000",
        "npl": f"""
(import (scheme base) (scheme write) (npl thread) (srfi 226 prompt))
{NPL_TIMER}
(define tag (make-continuation-prompt-tag 'bench))
(define (run n)
  (let loop ((i 0) (acc 0))
    (if (= i n)
        acc
        (let ((v (call-with-continuation-prompt
                   (lambda () (abort-current-continuation tag i))
                   tag
                   (lambda (x) x))))
          (loop (+ i 1) (+ acc v))))))
(bench-report (lambda () (run 50000)))
""",
        "guile": f"""
(use-modules (ice-9 control))
{GUILE_TIMER}
(define tag (make-prompt-tag 'bench))
(define (run n)
  (let loop ((i 0) (acc 0))
    (if (= i n)
        acc
        (let ((v (call-with-prompt tag
                   (lambda () (abort-to-prompt tag i))
                   (lambda (k x) x))))
          (loop (+ i 1) (+ acc v))))))
(bench-report (lambda () (run 50000)))
""",
        "racket": f"""
#lang racket/base
{RACKET_TIMER}
(define tag (make-continuation-prompt-tag 'bench))
(define (run n)
  (let loop ((i 0) (acc 0))
    (if (= i n)
        acc
        (let ((v (call-with-continuation-prompt
                   (lambda () (abort-current-continuation tag i))
                   tag
                   (lambda (x) x))))
          (loop (+ i 1) (+ acc v))))))
(bench-report (lambda () (run 50000)))
""",
    },

    # B9: Parameterize + parameter read churn (100000 parameterize extents)
    "B9-parameterize": {
        "ops": 100000,
        "expected": "4999950000",
        "npl": f"""
(import (except (scheme base) make-parameter parameterize)
        (scheme write)
        (npl thread)
        (srfi 226 parameter))
{NPL_TIMER}
(define p (make-parameter 0))
(define (run n)
  (let loop ((i 0) (acc 0))
    (if (= i n)
        acc
        (let ((v (parameterize ((p i)) (p))))
          (loop (+ i 1) (+ acc v))))))
(bench-report (lambda () (run 100000)))
""",
        "guile": f"""
{GUILE_TIMER}
(define p (make-parameter 0))
(define (run n)
  (let loop ((i 0) (acc 0))
    (if (= i n)
        acc
        (let ((v (parameterize ((p i)) (p))))
          (loop (+ i 1) (+ acc v))))))
(bench-report (lambda () (run 100000)))
""",
        "racket": f"""
#lang racket/base
{RACKET_TIMER}
(define p (make-parameter 0))
(define (run n)
  (let loop ((i 0) (acc 0))
    (if (= i n)
        acc
        (let ((v (parameterize ((p i)) (p))))
          (loop (+ i 1) (+ acc v))))))
(bench-report (lambda () (run 100000)))
""",
    },

    # B8n: Non-escaping delimited prompt latency (50000 prompts)
    "B8n-prompt-noabort": {
        "ops": 50000,
        "expected": "1249975000",
        "npl": f"""
(import (scheme base) (scheme write) (npl thread) (srfi 226 prompt))
{NPL_TIMER}
(define tag (make-continuation-prompt-tag 'bench-noabort))
(define (run n)
  (let loop ((i 0) (acc 0))
    (if (= i n)
        acc
        (let ((v (call-with-continuation-prompt
                   (lambda () i)
                   tag
                   (lambda (x) x))))
          (loop (+ i 1) (+ acc v))))))
(bench-report (lambda () (run 50000)))
""",
    },

    # B10: Nonblocking virtual-thread TCP echo (500 roundtrips)
    "B10-tcp-echo": {
        "ops": 500,
        "expected": "500",
        "npl": f"""
(import (scheme base) (scheme write) (npl thread) (npl thread virtual) (npl net))
{NPL_TIMER}
(define (run n)
  (let* ((srv (tcp-listen "127.0.0.1" 0))
         (port (tcp-local-port srv))
         (server-vt
           (make-virtual-thread
             (lambda ()
               (let ((conn (tcp-accept srv)))
                 (let loop ((i 0))
                   (when (< i n)
                     (let ((line (socket-read-line conn)))
                       (socket-write-all conn (string-append line "\\n"))
                       (loop (+ i 1)))))
                 (socket-close conn)
                 (tcp-close srv))))))
    (virtual-thread-start! server-vt)
    (let ((cli (tcp-connect "127.0.0.1" port)))
      (let loop ((i 0))
        (when (< i n)
          (socket-write-all cli "ping\\n")
          (socket-read-line cli)
          (loop (+ i 1))))
      (socket-close cli)
      (virtual-thread-join! server-vt)
      n)))
(bench-report (lambda () (run 500)))
""",
    },

    # B11: Virtual-thread HTTP/1.1 GET roundtrips (200 requests)
    "B11-http-echo": {
        "ops": 200,
        "expected": "200",
        "npl": f"""
(import (scheme base) (scheme write) (npl thread) (npl http))
{NPL_TIMER}
(define (run n)
  (let* ((srv (http-server-start
                "127.0.0.1" 0
                (lambda (req)
                  (make-http-response 200 '(("Content-Type" . "text/plain")) "ok"))))
         (url (string-append "http://127.0.0.1:"
                             (number->string (http-server-port srv))
                             "/ping")))
    (let loop ((i 0))
      (when (< i n)
        (http-get url)
        (loop (+ i 1))))
    (http-server-stop srv)
    n))
(bench-report (lambda () (run 200)))
""",
    },
}


def run_cmd(cmd, timeout, env=None):
    t0 = time.perf_counter()
    try:
        proc = subprocess.run(
            cmd, capture_output=True, text=True, timeout=timeout, env=env
        )
    except subprocess.TimeoutExpired:
        return None, None, "timeout", ""
    wall = time.perf_counter() - t0
    if proc.returncode != 0:
        err = (proc.stderr or proc.stdout or "").strip()[-300:]
        return None, None, f"exit {proc.returncode}: {err}", ""
    out = proc.stdout.strip()
    steady_s = wall
    checksum = out
    for line in out.splitlines():
        if line.startswith("BENCH "):
            parts = line.split()
            if len(parts) >= 3:
                steady_s = float(parts[1]) / 1000.0
                checksum = parts[2]
    return wall, steady_s, None, checksum


def benchmark_one(name, impl, spec, workdir, runs, warmup, timeout, bins, env):
    src = spec.get(impl)
    if not src:
        return None
    if impl == "npl":
        src_path = os.path.join(workdir, f"{name}.scm")
        exe_path = os.path.join(workdir, f"{name}.exe" if IS_WIN else name)
        with open(src_path, "w", encoding="utf-8") as f:
            f.write(src)
        compile_cmd = [bins["nplc"], "--stdlib-root", os.path.join(ROOT, "lib"),
                       src_path, "-o", exe_path]
        run_cmd_args = [exe_path]
    elif impl == "guile":
        src_path = os.path.join(workdir, f"{name}.scm")
        with open(src_path, "w", encoding="utf-8") as f:
            f.write(src)
        gpath = to_msys_path(src_path)
        compile_cmd = [bins["guile"], "-q", "-s", gpath]
        run_cmd_args = [bins["guile"], "-q", "-s", gpath]
    elif impl == "racket":
        src_path = os.path.join(workdir, f"{name}.rkt")
        with open(src_path, "w", encoding="utf-8") as f:
            f.write(src)
        compile_cmd = [bins["raco"], "make", src_path]
        run_cmd_args = [bins["racket"], src_path]
    else:
        return None

    compile_wall, _, err, _ = run_cmd(compile_cmd, timeout * 2, env=env)
    if err:
        return {"status": "compile_error", "error": err}

    for _ in range(warmup):
        _, _, werr, out = run_cmd(run_cmd_args, timeout, env=env)
        if werr:
            return {"status": "error", "error": werr}
        if out != spec["expected"]:
            return {"status": "mismatch", "expected": spec["expected"], "got": out}

    steady_samples = []
    wall_samples = []
    for _ in range(runs):
        wall, steady, rerr, out = run_cmd(run_cmd_args, timeout, env=env)
        if rerr:
            return {"status": "error", "error": rerr, "samples": steady_samples}
        if out != spec["expected"]:
            return {"status": "mismatch", "expected": spec["expected"], "got": out}
        steady_samples.append(steady)
        wall_samples.append(wall)

    med = statistics.median(steady_samples)
    ops = spec["ops"]
    return {
        "status": "ok",
        "compile_s": round(compile_wall, 4),
        "steady_median_ms": round(med * 1000.0, 2),
        "steady_min_ms": round(min(steady_samples) * 1000.0, 2),
        "steady_max_ms": round(max(steady_samples) * 1000.0, 2),
        "wall_median_ms": round(statistics.median(wall_samples) * 1000.0, 2),
        "ns_per_op": round((med / ops) * 1e9, 1) if med > 0 else 0.0,
        "ops_per_sec": round(ops / med, 1) if med > 0 else 0.0,
    }


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--runs", type=int, default=5)
    parser.add_argument("--warmup", type=int, default=1)
    parser.add_argument("--timeout", type=float, default=60.0)
    parser.add_argument("--nplc", default=DEFAULT_NPLC)
    parser.add_argument("--guile", default=DEFAULT_GUILE)
    parser.add_argument("--racket", default=DEFAULT_RACKET)
    parser.add_argument("--raco", default=DEFAULT_RACO)
    parser.add_argument("--json-out", default="")
    parser.add_argument("--impl", default="",
                        help="Comma-separated implementations to run (e.g. npl,guile)")
    parser.add_argument("workloads", nargs="*")
    args = parser.parse_args()

    bins = {
        "nplc": args.nplc,
        "guile": args.guile,
        "racket": args.racket,
        "raco": args.raco,
    }
    env = os.environ.copy()
    if IS_WIN:
        env["PATH"] = r"D:\msys64\clang64\bin;" + env.get("PATH", "")

    names = args.workloads or list(WORKLOADS.keys())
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

    results = {
        "meta": {
            "platform": platform.platform(),
            "cpus": os.cpu_count(),
            "runs": args.runs,
            "warmup": args.warmup,
            "timestamp": time.strftime("%Y-%m-%dT%H:%M:%S"),
        },
        "workloads": {},
    }

    print(f"| {'Workload':<18} | {'Impl':<7} | {'Steady (ms)':>11} | {'Min-Max (ms)':>15} | {'ns/op':>9} | {'ops/s':>12} |")
    print(f"|{'-'*20}|{'-'*9}|{'-'*13}|{'-'*17}|{'-'*11}|{'-'*14}|")

    with tempfile.TemporaryDirectory() as workdir:
        for name in names:
            spec = WORKLOADS[name]
            results["workloads"][name] = {}
            for impl in impls:
                if impl not in spec:
                    continue
                res = benchmark_one(
                    name, impl, spec, workdir,
                    args.runs, args.warmup, args.timeout, bins, env
                )
                results["workloads"][name][impl] = res
                if res["status"] == "ok":
                    mm = f"{res['steady_min_ms']:.2f}-{res['steady_max_ms']:.2f}"
                    print(f"| {name:<18} | {impl:<7} | {res['steady_median_ms']:>11.2f} | {mm:>15} | {res['ns_per_op']:>9.1f} | {res['ops_per_sec']:>12.0f} |")
                else:
                    print(f"| {name:<18} | {impl:<7} | {'ERR':>11} | {res.get('error', res['status'])[:15]:>15} | {'-':>9} | {'-':>12} |")

    if args.json_out:
        os.makedirs(os.path.dirname(os.path.abspath(args.json_out)), exist_ok=True)
        with open(args.json_out, "w", encoding="utf-8") as f:
            json.dump(results, f, indent=2)


if __name__ == "__main__":
    main()
