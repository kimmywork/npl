#!/usr/bin/env python3
"""Measure the NPL scheduler and GC on macOS or Linux and emit raw JSON."""

import argparse
import json
import os
from pathlib import Path
import platform
import re
import subprocess
import sys
import tempfile
import time


ROOT = Path(__file__).resolve().parents[1]
MODES = ("mixed", "allocate", "cancel", "marks-lookup", "marks-copy",
         "fifo-direct", "fifo-helper", "custom-direct", "custom-helper",
         "helper-saturated", "io-cancel", "io-cancel-close")
REQUIRED = (
    "gc.stw_park_micros_total", "gc.stw_park_micros_max", "gc.block_parks",
    "sched.cancel_requests", "sched.cancel_latency_micros_max",
    "gc.stw_micros_total", "gc.stw_micros_max", "gc.stack_scan_bytes_total",
)


def sample(program, mode, carriers, nursery, helper_cap=None):
    env = dict(os.environ, NPL_STATS="1", NPL_VTHREAD_CARRIERS=str(carriers),
               NPL_GC_NURSERY_BYTES=str(nursery))
    if mode == "helper-saturated" and helper_cap is not None:
        env["NPL_VTHREAD_MAX_HELPERS"] = str(helper_cap)
    with tempfile.TemporaryDirectory() as work:
        fifo = Path(work) / "input.fifo"
        writer = None
        args = [str(program), mode]
        if mode in ("mixed", "fifo-direct", "fifo-helper"):
            os.mkfifo(fifo)
            # Independent peer: its progress cannot depend on the NPL
            # scheduler or on its mutators acknowledging a world stop.
            writer = subprocess.Popen(
                [sys.executable, "-c",
                 "import sys,time; time.sleep(.15); "
                 "f=open(sys.argv[1],'wb',buffering=0); f.write(bytes([42])); f.close()",
                 str(fifo)])
            args.append(str(fifo))
        try:
            # A fresh supervisor has only this one reaped child, so
            # RUSAGE_CHILDREN does not include nplc or earlier workloads.
            supervisor = (
                "import resource,subprocess,sys; "
                "rc=subprocess.run(sys.argv[1:],timeout=85).returncode; "
                "rss=resource.getrusage(resource.RUSAGE_CHILDREN).ru_maxrss; "
                "print('RSS_KIB', rss // 1024 if sys.platform == 'darwin' else rss, "
                "file=sys.stderr); sys.exit(rc)"
            )
            result = subprocess.run([sys.executable, "-c", supervisor, *args],
                                    env=env, capture_output=True, text=True,
                                    check=True, timeout=90)
            if writer and writer.wait(timeout=5) != 0:
                raise RuntimeError("FIFO peer failed")
        except subprocess.CalledProcessError as exc:
            raise RuntimeError(f"{mode}/{carriers}: {exc.stderr}") from exc
        finally:
            if writer and writer.poll() is None:
                writer.kill()
                writer.wait()
    metrics = {k: int(v) for k, v in
               re.findall(r"^diag ([\w.]+)=(\d+)$", result.stderr, re.M)}
    for metric in REQUIRED:
        if metric not in metrics:
            raise RuntimeError(f"missing counter: {metric}")
    ready = re.search(r"^READY (\d+)$", result.stdout, re.M)
    samples_line = re.search(r"^SAMPLES \(([^)]*)\)$", result.stdout, re.M)
    return {
        "mode": mode, "carriers": carriers,
        "micros": int(re.search(r"^BENCH (\d+)$", result.stdout, re.M)[1]),
        "rss_kib": int(re.search(r"^RSS_KIB (\d+)$", result.stderr, re.M)[1]),
        "probe_ready_micros": int(ready[1]) if ready else None,
        "cancel_micros": [int(v) for v in re.findall(r"\d+", result.stdout.splitlines()[0])]
        if mode == "cancel" else [],
        "latency_micros": [int(v) for v in re.findall(r"\d+", samples_line[1])]
        if samples_line else [],
        "counters": metrics,
    }


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--compiler", type=Path, default=ROOT / "build/bin/nplc")
    parser.add_argument("--runtime", type=Path, help="override the linked runtime archive")
    parser.add_argument("--runs", type=int, default=3)
    parser.add_argument("--nursery", type=int, default=65536)
    parser.add_argument("--helper-cap", type=int, default=4,
                        help="NPL_VTHREAD_MAX_HELPERS for helper-saturated mode")
    parser.add_argument("--mode", action="append", choices=MODES)
    args = parser.parse_args()
    if args.runs < 1:
        parser.error("--runs must be positive")
    with tempfile.TemporaryDirectory() as work:
        exe = Path(work) / "bench"
        before = time.monotonic_ns()
        command = [args.compiler.resolve()]
        if args.runtime is not None:
            command.extend(("--runtime", args.runtime.resolve()))
        command.extend((ROOT / "bench/workloads/scheduler-gc.scm", "-o", exe))
        subprocess.run(command, cwd=ROOT, check=True, timeout=120)
        compile_micros = (time.monotonic_ns() - before) // 1000
        samples = []
        for _ in range(args.runs):
            for mode in args.mode or MODES:
                for carriers in (1, 4, 8):
                    samples.append(sample(exe, mode, carriers, args.nursery, args.helper_cap))
        print(json.dumps({"host": platform.platform(), "cpus": os.cpu_count(),
                          "affinity_cpus": len(os.sched_getaffinity(0))
                          if hasattr(os, "sched_getaffinity") else None,
                          "compile_micros": compile_micros, "nursery": args.nursery,
                          "helper_cap": args.helper_cap,
                          "samples": samples}, indent=2))


if __name__ == "__main__":
    main()
