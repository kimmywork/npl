#!/usr/bin/env python3
"""Build nplc from a canonical seed (legacy monolithic .ssa or modular .nplb bundle).

For modular .nplb bundles (header 'NPL-SSA-BUNDLE 1'), unpacks all module .ssa
files and compiles them in parallel (qbe + cc -c) before a single final link.
"""

import concurrent.futures
import os
import re
import subprocess
import sys
import tempfile


HEADER_PREFIX = b"NPL-SSA-BUNDLE 1"
MODULE_RE = re.compile(rb"^=== NPL-SSA-MODULE (\S+) (\d+) ===\r?\n$")
END_MARKER = b"=== NPL-SSA-END ==="


def parse_jobs():
    raw = os.environ.get("NPL_JOBS", "")
    if raw.isdigit() and int(raw) > 0:
        return int(raw)
    return 8


def unpack_bundle(seed_path, work_dir):
    modules = []
    with open(seed_path, "rb") as f:
        first = f.readline()
        if first.rstrip(b"\r\n") != HEADER_PREFIX:
            return None
        idx = 0
        while True:
            line = f.readline()
            if not line:
                raise RuntimeError("truncated .nplb bundle (missing NPL-SSA-END)")
            if line.strip() == END_MARKER:
                break
            m = MODULE_RE.match(line)
            if not m:
                raise RuntimeError(f"malformed .nplb header line: {line!r}")
            key = m.group(1).decode("utf-8")
            size = int(m.group(2))
            data = f.read(size)
            if len(data) != size:
                raise RuntimeError(f"truncated module {key}: expected {size} bytes, got {len(data)}")
            # Consume optional trailing newline after module payload if not included in size
            if size > 0 and not data.endswith(b"\n"):
                nl = f.read(1)
                if nl not in (b"\n", b""):
                    raise RuntimeError(f"expected newline after module {key}, got {nl!r}")
            safe = re.sub(r"[^A-Za-z0-9_.-]", "_", key)
            ssa_path = os.path.join(work_dir, f"{idx:03d}_{safe}.ssa")
            with open(ssa_path, "wb") as out:
                out.write(data)
            modules.append((idx, key, ssa_path))
            idx += 1
    return modules


def compile_one(qbe_bin, cc_bin, idx, key, ssa_path, work_dir):
    base = ssa_path[:-4]
    asm_path = base + ".s"
    obj_path = base + ".o"
    r1 = subprocess.run([qbe_bin, "-o", asm_path, ssa_path])
    if r1.returncode != 0:
        raise RuntimeError(f"qbe failed for module {key} (exit {r1.returncode})")
    r2 = subprocess.run([cc_bin, "-c", "-o", obj_path, asm_path])
    if r2.returncode != 0:
        raise RuntimeError(f"cc -c failed for module {key} (exit {r2.returncode})")
    return idx, obj_path


def main(argv):
    if len(argv) < 5:
        sys.stderr.write(
            "usage: build_nplc_from_seed.py <qbe> <cc> <seed> <output> [link-args...]\n"
        )
        return 2
    qbe_bin, cc_bin, seed_path, output_path = argv[1], argv[2], argv[3], argv[4]
    link_args = argv[5:]
    os.makedirs(os.path.dirname(os.path.abspath(output_path)), exist_ok=True)

    with tempfile.TemporaryDirectory(prefix="nplc-seed-") as work_dir:
        modules = unpack_bundle(seed_path, work_dir)
        if modules is None:
            # Legacy monolithic .ssa
            asm_path = os.path.join(work_dir, "nplc.s")
            r1 = subprocess.run([qbe_bin, "-o", asm_path, seed_path])
            if r1.returncode != 0:
                return r1.returncode
            r2 = subprocess.run([cc_bin, "-o", output_path, asm_path] + link_args)
            return r2.returncode

        jobs = parse_jobs()
        max_workers = min(jobs, max(1, len(modules)))
        results = {}
        with concurrent.futures.ThreadPoolExecutor(max_workers=max_workers) as pool:
            futs = [
                pool.submit(compile_one, qbe_bin, cc_bin, idx, key, ssa_path, work_dir)
                for idx, key, ssa_path in modules
            ]
            for fut in concurrent.futures.as_completed(futs):
                idx, obj_path = fut.result()
                results[idx] = obj_path

        ordered_objs = [results[i] for i in sorted(results.keys())]
        r_link = subprocess.run([cc_bin, "-o", output_path] + ordered_objs + link_args)
        return r_link.returncode


if __name__ == "__main__":
    sys.exit(main(sys.argv))
