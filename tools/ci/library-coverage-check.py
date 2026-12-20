"""Verify the coverage collector independently of npl's own reporting."""

import json
import re
import sys
from pathlib import Path


def load_profile(directory, prefix):
    rows = sorted(directory.glob(f"{prefix}-*.nplprofraw"))
    assert len(rows) == 1, (prefix, rows)
    with rows[0].open(encoding="utf-8") as handle:
        profile = json.load(handle)
    assert profile["version"] == 1
    assert str(profile["pid"]) == rows[0].stem.rsplit("-", 1)[1]
    return profile["modules"]


def check_raw(directory):
    for backend in ("npli", "nplc"):
        assert load_profile(directory, f"{backend}-excluded") == {}
        for scenario, path in (
            ("charset", "lib/npl/char-set.sld"),
            ("json", "lib/npl/json.sld"),
            ("decimal", "lib/npl/decimal.sld"),
        ):
            module = load_profile(directory, f"{backend}-{scenario}")[path]
            assert any(module["lines"].values()), (backend, path)
            assert module["branches"] and module["conditions"], (backend, path)
    fixture = "tests/coverage/flow.scm"
    native = load_profile(directory, "nplc-flow")[fixture]
    interpreted = load_profile(directory, "npli-flow")[fixture]
    assert native == interpreted
    assert "5" not in native["lines"] and native["lines"]["12"] > 0
    branches = list(native["branches"].values())
    assert {site["kind"] for site in branches} == {"if", "when", "unless", "cond", "case"}
    assert [site["arms"] for site in branches if site["kind"] == "case"] == [[2, 0, 1]]
    assert [site["arms"] for site in branches if site["kind"] == "cond"] == [[1, 1, 3]]
    assert [0, 0] in [site["arms"] for site in branches]
    conditions = list(native["conditions"].values())
    assert any(site["true"] == 1 and site["false"] == 150000 for site in conditions)
    assert any(site["kind"] == "or" and site["false"] == 2 for site in conditions)
    zero = load_profile(directory, "nplc-zero")["tests/coverage/unloaded.sld"]
    assert zero["lines"] and not any(zero["lines"].values())
    assert [site["arms"] for site in zero["branches"].values()] == [[0, 0]]
    concurrent = load_profile(directory, "nplc-concurrent")["tests/coverage/concurrent.scm"]
    assert any(site["arms"] == [80000, 8] for site in concurrent["branches"].values())


def check_report(directory, status):
    profile = json.loads((directory / "summary.json").read_text(encoding="utf-8"))
    expected = {"lib/npl/char-set.sld", "lib/npl/json.sld", "lib/npl/decimal.sld"}
    assert set(profile["modules"]) == expected
    for metric in ("line", "branch", "condition"):
        assert profile["total"][metric]["covered"] > 0
        assert profile["total"][metric]["total"] >= profile["total"][metric]["covered"]
    assert len(profile["gates"]) == 12
    assert all(gate["passed"] for gate in profile["gates"]) == (status == "0")
    lcov = (directory / "lcov.info").read_text(encoding="utf-8")
    assert set(re.findall(r"^SF:(.*)$", lcov, re.MULTILINE)) == expected
    assert len(re.findall(r"^end_of_record$", lcov, re.MULTILINE)) == len(expected)
    for row in lcov.splitlines():
        if row.startswith("BRDA:"):
            assert re.fullmatch(r"BRDA:\d+,\d+,\d+,\d+", row)
        if row.startswith("DA:"):
            assert re.fullmatch(r"DA:\d+,\d+", row)


def write_stale(directory, destination):
    profile, = directory.glob("npli-flow-*.nplprofraw")
    data = json.loads(profile.read_text(encoding="utf-8"))
    data["modules"]["tests/coverage/flow.scm"]["source_hash"] = "fnv64:0000000000000000"
    destination.write_text(json.dumps(data), encoding="utf-8")


if __name__ == "__main__":
    operation, path, *args = sys.argv[1:]
    if operation == "raw":
        check_raw(Path(path))
    elif operation == "report":
        check_report(Path(path), args[0])
    elif operation == "stale":
        write_stale(Path(path), Path(args[0]))
    else:
        raise SystemExit(f"unknown coverage check: {operation}")
