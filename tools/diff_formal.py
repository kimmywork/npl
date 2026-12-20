#!/usr/bin/env python3
"""
Three-way differential test between:
  1. Lean 4 formal oracle (`lake exe npl-oracle`)
  2. NPL evaluator (`npli`)
  3. NPL compiler (`nplc`, compiled & executed natively)

Generates N (default 1000) random core Scheme programs covering:
  let, let*, letrec, letrec*, set!, lambda, quote, values,
  call-with-values, syntax-rules (let-syntax), and continuation-marks.
"""

import argparse
import os
import random
import subprocess
import sys
import tempfile
from pathlib import Path


REPO_ROOT = Path(__file__).resolve().parent.parent


def gen_int(rng: random.Random) -> str:
    return str(rng.randint(-50, 50))


def gen_arith(rng: random.Random, env: list[str], depth: int) -> str:
    if depth <= 0 or rng.random() < 0.35:
        if env and rng.random() < 0.6:
            return rng.choice(env)
        return gen_int(rng)
    kind = rng.choice(["+", "-", "if", "let", "let*", "begin", "quote"])
    if kind in ("+", "-"):
        a = gen_arith(rng, env, depth - 1)
        b = gen_arith(rng, env, depth - 1)
        return f"({kind} {a} {b})"
    if kind == "if":
        cond = rng.choice(["#t", "#f", "(null? '())", "(null? '(1))"])
        c = gen_arith(rng, env, depth - 1)
        a = gen_arith(rng, env, depth - 1)
        return f"(if {cond} {c} {a})"
    if kind == "let":
        v1 = f"x{depth}"
        v2 = f"y{depth}"
        e1 = gen_arith(rng, env, depth - 1)
        e2 = gen_arith(rng, env, depth - 1)
        body = gen_arith(rng, [v1, v2] + env, depth - 1)
        return f"(let (({v1} {e1}) ({v2} {e2})) {body})"
    if kind == "let*":
        v1 = f"a{depth}"
        v2 = f"b{depth}"
        e1 = gen_arith(rng, env, depth - 1)
        e2 = gen_arith(rng, [v1] + env, depth - 1)
        body = gen_arith(rng, [v2, v1] + env, depth - 1)
        return f"(let* (({v1} {e1}) ({v2} {e2})) {body})"
    if kind == "begin":
        e1 = f"(values {gen_int(rng)} {gen_int(rng)})"
        e2 = gen_arith(rng, env, depth - 1)
        return f"(begin {e1} {e2})"
    return f"(car '({gen_int(rng)} {gen_int(rng)}))"


def gen_program(rng: random.Random, idx: int) -> str:
    cat = idx % 11
    if cat == 0:
        # let parallel binding & shadowing
        return gen_arith(rng, [], rng.randint(1, 3))
    if cat == 1:
        # let* sequential dependency
        a, b, c = gen_int(rng), gen_int(rng), gen_int(rng)
        return f"(let* ((x {a}) (y (+ x {b})) (z (- y {c}))) (+ x (+ y z)))"
    if cat == 2:
        # letrec closure capturing sibling
        a, b = gen_int(rng), gen_int(rng)
        return (
            f"(letrec ((f (lambda (n) (+ n {a}))) "
            f"(g (lambda (m) (+ (f m) {b})))) (g {gen_int(rng)}))"
        )
    if cat == 3:
        # letrec* sequential value + closure
        a, b, c = gen_int(rng), gen_int(rng), gen_int(rng)
        return f"(letrec* ((x {a}) (y (+ x {b})) (f (lambda (z) (+ y z)))) (f {c}))"
    if cat == 4:
        # set! with closure capture
        a, b, c = gen_int(rng), gen_int(rng), gen_int(rng)
        return (
            f"(let ((x {a})) "
            f"(let ((bump (lambda (d) (set! x (+ x d)) x))) "
            f"(begin (bump {b}) (bump {c}))))"
        )
    if cat == 5:
        # lambda higher-order application
        a, b, c = gen_int(rng), gen_int(rng), gen_int(rng)
        return (
            f"(let ((mk (lambda (k) (lambda (v) (+ k v))))) "
            f"((mk {a}) (- {b} {c})))"
        )
    if cat == 6:
        # quote + car/cdr/cons/null?
        a, b, c = gen_int(rng), gen_int(rng), gen_int(rng)
        if rng.random() < 0.5:
            return f"(car (cdr (cons {a} '({b} {c}))))"
        return f"(if (null? (cdr '({a}))) {b} {c})"
    if cat == 7:
        # values + begin multi-value discard (R7RS 4.2.3)
        a, b, c = gen_int(rng), gen_int(rng), gen_int(rng)
        return f"(begin (values {a} {b}) (values) (+ {a} (- {b} {c})))"
    if cat == 8:
        # call-with-values (both lambda and primitive consumer)
        a, b = gen_int(rng), gen_int(rng)
        if rng.random() < 0.5:
            return f"(call-with-values (lambda () (values {a} {b})) +)"
        return (
            f"(call-with-values (lambda () (values {a} {b})) "
            f"(lambda (u v) (- (+ u u) v)))"
        )
    if cat == 9:
        # syntax-rules hygiene (let-syntax)
        a, b = gen_int(rng), gen_int(rng)
        variant = rng.randint(0, 2)
        if variant == 0:
            # Hygienic temp variable in swap macro does not capture user `tmp`
            return (
                f"(let ((tmp {a}) (other {b})) "
                f"(let-syntax ((swap! (syntax-rules () "
                f"((swap! x y) (let ((tmp x)) (set! x y) (set! y tmp)))))) "
                f"(begin (swap! tmp other) (- tmp other))))"
            )
        if variant == 1:
            # Macro with literal `else`
            return (
                f"(let-syntax ((pick (syntax-rules (else) "
                f"((pick else e) e) ((pick a b) (+ a b))))) "
                f"(+ (pick else {a}) (pick {a} {b})))"
            )
        # Hygienic reference to `if` even when locally shadowed
        return (
            f"(let-syntax ((choose (syntax-rules () "
            f"((choose t a b) (if t a b))))) "
            f"(let ((if 99)) (choose #f (+ if {a}) (+ if {b}))))"
        )
    # cat == 10: continuation marks (with-continuation-mark + immediate mark)
    k = rng.choice(["'k1", "'k2", "1"])
    v1, v2, dflt = gen_int(rng), gen_int(rng), gen_int(rng)
    if rng.random() < 0.5:
        return (
            f"(with-continuation-mark {k} {v1} "
            f"(call-with-immediate-continuation-mark {k} (lambda (m) (+ m {v2})) {dflt}))"
        )
    return (
        f"(with-continuation-mark {k} {v1} "
        f"(with-continuation-mark {k} {v2} "
        f"(call-with-immediate-continuation-mark {k} (lambda (m) m) {dflt})))"
    )


SCHEME_HARNESS_HEADER = """(import (scheme base) (scheme write) (npl control marks))

(define (fmt-val v)
  (cond
    ((integer? v) (string-append "int:" (number->string v)))
    ((boolean? v) (if v "bool:true" "bool:false"))
    ((null? v) "datum:nil")
    ((symbol? v) (string-append "datum:sym:" (symbol->string v)))
    ((procedure? v) "proc")
    (else "other")))

(define (run-case thunk)
  (guard (e (#t (display "err:runtime") (newline)))
    (call-with-values thunk
      (lambda vals
        (cond
          ((null? vals) (display "values:") (newline))
          ((null? (cdr vals)) (display (fmt-val (car vals))) (newline))
          (else
            (display "values:")
            (let loop ((xs vals) (first #t))
              (unless (null? xs)
                (unless first (display ","))
                (display (fmt-val (car xs)))
                (loop (cdr xs) #f)))
            (newline)))))))
"""


def run_oracle(oracle_cmd: list[str], programs: list[str]) -> list[str]:
    payload = "\n".join(programs) + "\n"
    proc = subprocess.run(
        oracle_cmd,
        input=payload,
        text=True,
        capture_output=True,
        check=True,
    )
    lines = [ln.strip() for ln in proc.stdout.splitlines() if ln.strip() != ""]
    if len(lines) != len(programs):
        raise RuntimeError(
            f"npl-oracle returned {len(lines)} lines for {len(programs)} programs\n"
            f"stderr: {proc.stderr}"
        )
    return lines


def build_scheme_driver(programs: list[str]) -> str:
    body = [SCHEME_HARNESS_HEADER]
    for p in programs:
        body.append(f"(run-case (lambda () {p}))")
    return "\n".join(body) + "\n"


def run_npli(npli_cmd: list[str], driver_path: str) -> list[str]:
    proc = subprocess.run(
        npli_cmd + [driver_path],
        text=True,
        capture_output=True,
        check=True,
    )
    return [ln.strip() for ln in proc.stdout.splitlines() if ln.strip() != ""]


def run_nplc(nplc_cmd: list[str], driver_path: str, bin_path: str, runner_prefix: list[str]) -> list[str]:
    subprocess.run(
        nplc_cmd + [driver_path, "-o", bin_path],
        text=True,
        capture_output=True,
        check=True,
    )
    proc = subprocess.run(
        runner_prefix + [bin_path],
        text=True,
        capture_output=True,
        check=True,
    )
    return [ln.strip() for ln in proc.stdout.splitlines() if ln.strip() != ""]


def main() -> int:
    ap = argparse.ArgumentParser(description="Three-way differential test (Lean oracle vs npli vs nplc)")
    ap.add_argument("--count", type=int, default=1000, help="Number of random core programs")
    ap.add_argument("--seed", type=int, default=42, help="PRNG seed")
    ap.add_argument("--oracle", default=str(REPO_ROOT / "formal/.lake/build/bin/npl-oracle"))
    ap.add_argument("--npli", default=str(REPO_ROOT / "build/bin/npli"))
    ap.add_argument("--nplc", default=str(REPO_ROOT / "build/bin/nplc"))
    ap.add_argument("--wsl-distro", default="", help="Run npli/nplc inside WSL distro (for Windows host)")
    args = ap.parse_args()

    rng = random.Random(args.seed)
    programs = [gen_program(rng, i) for i in range(args.count)]

    oracle_path = args.oracle
    if os.name == "nt" and not oracle_path.endswith(".exe") and Path(oracle_path + ".exe").exists():
        oracle_path = oracle_path + ".exe"

    print(f"[diff_formal] Generating {len(programs)} programs (seed={args.seed})...")
    oracle_out = run_oracle([oracle_path], programs)

    with tempfile.TemporaryDirectory(dir=str(REPO_ROOT / "build" if (REPO_ROOT / "build").exists() else REPO_ROOT)) as tmpdir:
        driver_file = Path(tmpdir) / "diff_driver.scm"
        bin_file = Path(tmpdir) / "diff_driver"
        driver_file.write_text(build_scheme_driver(programs), encoding="utf-8")

        if args.wsl_distro:
            def to_wsl(p_str: str) -> str:
                p = Path(p_str)
                if p.is_absolute() and p.drive:
                    return "/mnt/" + p.drive[0].lower() + p.as_posix()[2:]
                if p_str.startswith("/"):
                    return p_str
                return f"{wsl_root}/{p.as_posix()}"

            rel_driver = driver_file.relative_to(REPO_ROOT).as_posix()
            rel_bin = bin_file.relative_to(REPO_ROOT).as_posix()
            wsl_root = "/mnt/" + REPO_ROOT.drive[0].lower() + REPO_ROOT.as_posix()[2:]
            npli_cmd = ["wsl", "-d", args.wsl_distro, "--", to_wsl(args.npli)]
            nplc_cmd = ["wsl", "-d", args.wsl_distro, "--", to_wsl(args.nplc)]
            runner_prefix = ["wsl", "-d", args.wsl_distro, "--"]
            npli_out = run_npli(npli_cmd, f"{wsl_root}/{rel_driver}")
            nplc_out = run_nplc(nplc_cmd, f"{wsl_root}/{rel_driver}", f"{wsl_root}/{rel_bin}", runner_prefix)
        else:
            flags = ["--profile"] if os.environ.get("NPL_CI_PROFILE_TARGETS") == "1" else []
            npli_out = run_npli([args.npli, *flags], str(driver_file))
            nplc_out = run_nplc([args.nplc, *flags], str(driver_file), str(bin_file), [])

    if len(npli_out) != len(programs) or len(nplc_out) != len(programs):
        print(
            f"FAIL: output count mismatch: oracle={len(oracle_out)} npli={len(npli_out)} nplc={len(nplc_out)}",
            file=sys.stderr,
        )
        return 1

    mismatches = 0
    for i, (prog, o, it, cp) in enumerate(zip(programs, oracle_out, npli_out, nplc_out)):
        if not (o == it == cp):
            if mismatches < 10:
                print(
                    f"MISMATCH #{i}:\n  expr:   {prog}\n  oracle: {o}\n  npli:   {it}\n  nplc:   {cp}",
                    file=sys.stderr,
                )
            mismatches += 1

    if mismatches:
        print(f"FAIL: {mismatches}/{len(programs)} mismatches found", file=sys.stderr)
        return 1

    print(f"PASS: {len(programs)}/{len(programs)} programs matched 100% across npl-oracle, npli, and nplc (seed={args.seed})")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
