"""Fold execution profiles at the job boundary, then audit repository inventory."""

import argparse
import json
import subprocess
import sys
from pathlib import Path

MAX_COUNT = (1 << 64) - 1
# Keep the contract explicit: a missing artifact is not a zero coverage result.
STAGES = (
    "build", "formal", "libraries", "runtime", "toolchain", "repl",
    "compiler-language-1", "compiler-language-2", "compiler-language-3",
    "compiler-runtime", "compiler-contracts", "compiler-stage1",
    "fixtures-1", "fixtures-2",
    "unit-property-1", "unit-property-2", "unit-property-3", "unit-property-4",
    "fixed-point", "coverage-contract", "inventory",
)
PRODUCT_ROOTS = ("lib/", "src/", "apps/")
TRACKED_ROOTS = (*PRODUCT_ROOTS, "tools/", "formal/", "examples/")
REQUIRED_SURFACES = (
    "lib/scheme/internal/frontend/", "lib/npl/compiler/backend/",
    "lib/scheme/internal/evaluator", "lib/scheme/internal/orgasm",
    "lib/npl/repl/", "apps/npl/coverage.scm",
    "src/compiler/main.scm", "src/repl/main.scm",
)


def load_profile(path):
    with path.open(encoding="utf-8") as file:
        profile = json.load(file)
    if type(profile.get("version")) is not int or profile["version"] != 1:
        raise ValueError(f"{path}: unsupported profile version")
    if not isinstance(profile.get("modules"), dict):
        raise ValueError(f"{path}: missing module map")
    return profile


def source_path(path):
    return (path.startswith(TRACKED_ROOTS) and path.endswith((".scm", ".sld"))
            and not path.startswith("src/compiler/tests/")
            and not (path.startswith("examples/") and "/tests/" in path)
            and not path.endswith("-test.scm"))


def add(a, b):
    return min(MAX_COUNT, a + b)


def merge_module(left, right, path):
    if left["source_hash"] != right["source_hash"]:
        raise ValueError(f"{path}: source hash mismatch")
    for key, hits in right["lines"].items():
        left["lines"][key] = add(left["lines"].get(key, 0), hits)
    for kind in ("branches", "conditions"):
        existing = left[kind]
        for key, site in right[kind].items():
            prior = existing.get(key)
            if prior is None:
                existing[key] = site
                continue
            if any(prior[field] != site[field] for field in ("line", "col", "kind")):
                raise ValueError(f"{path}: conflicting {kind} site {key}")
            if kind == "conditions":
                for field in ("true", "false"):
                    prior[field] = add(prior[field], site[field])
            else:
                if len(prior["arms"]) != len(site["arms"]):
                    raise ValueError(f"{path}: conflicting arm map at {key}")
                prior["arms"] = [add(a, b) for a, b in zip(prior["arms"], site["arms"])]


def fold(directory, output, allow_empty):
    modules = {}
    processes = 0
    for path in directory.glob("*.nplprofraw"):
        profile = load_profile(path)
        processes += 1
        for name, module in profile["modules"].items():
            if name in modules:
                merge_module(modules[name], module, name)
            else:
                modules[name] = module
    if not modules and not allow_empty:
        raise ValueError(f"{directory}: no instrumented source sites collected")
    write_json(output, {"version": 1, "backend": "merged", "processes": processes,
                        "modules": modules})


def write_json(path, value):
    path.parent.mkdir(parents=True, exist_ok=True)
    with path.open("w", encoding="utf-8") as file:
        json.dump(value, file, sort_keys=True, separators=(",", ":"), ensure_ascii=False)
        file.write("\n")


def executed(module):
    return (any(module["lines"].values())
            or any(any(site["arms"]) for site in module["branches"].values())
            or any(site["true"] or site["false"] for site in module["conditions"].values()))


def tracked_sources():
    tracked = subprocess.check_output(["git", "ls-files", "-z", "--", *TRACKED_ROOTS])
    return sorted(path for path in tracked.decode("utf-8").split("\0") if source_path(path))


def inventory_candidates(merged_path):
    seen = load_profile(merged_path)["modules"]
    for path in tracked_sources():
        if path.endswith(".sld") and path not in seen:
            sys.stdout.buffer.write(path.encode("utf-8") + b"\0")


def inventory(shards, merged_path, output):
    stage_data = {}
    missing_shards = []
    empty_shards = []
    for stage in STAGES:
        path = shards / f"coverage-{stage}.nplprofraw"
        if not path.is_file():
            missing_shards.append(stage)
            continue
        profile = load_profile(path)
        hits = sum(executed(module) for module in profile["modules"].values())
        if stage != "inventory" and not hits:
            empty_shards.append(stage)
        stage_data[stage] = {"processes": profile["processes"], "files_with_hits": hits}
    files = tracked_sources()
    modules = load_profile(merged_path)["modules"]
    missing = [path for path in files if path not in modules]
    zero = [path for path in files if path in modules and not executed(modules[path])]
    covered = sorted(set(files) - set(missing) - set(zero))
    gaps = [surface for surface in REQUIRED_SURFACES
            if not any(path.startswith(surface) for path in covered)]
    write_json(output, {"stages": stage_data, "source_files": len(files), "executed": covered,
                        "registered_without_hits": zero, "no_map": missing,
                        "missing_shards": missing_shards, "empty_execution_shards": empty_shards,
                        "missing_required_surfaces": gaps})
    print("### Coverage inventory by source tree")
    print("| Tree | Tracked files | With hits | Zero hits | No site map |")
    print("| --- | ---: | ---: | ---: | ---: |")
    for root in TRACKED_ROOTS:
        counts = [sum(name.startswith(root) for name in paths)
                  for paths in (files, covered, zero, missing)]
        print(f"| {root} | " + " | ".join(map(str, counts)) + " |")
    print()
    print("See inventory.json for all zero-hit and unmapped files, and summary.txt for missed sites.")
    failures = (
        ("Missing stage shards", missing_shards),
        ("Stage shards with no executed Scheme code", empty_shards),
        ("Required surfaces with no execution coverage", gaps),
    )
    for label, paths in failures:
        if paths:
            print(f"- {label}: {', '.join(paths)}")
    if any(paths for _, paths in failures):
        sys.exit("Repository coverage audit failed; see inventory.json")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    commands = parser.add_subparsers(dest="command", required=True)
    reduce = commands.add_parser("fold")
    reduce.add_argument("directory", type=Path)
    reduce.add_argument("output", type=Path)
    reduce.add_argument("--allow-empty", action="store_true")
    audit = commands.add_parser("inventory")
    audit.add_argument("shards", type=Path)
    audit.add_argument("merged", type=Path)
    audit.add_argument("output", type=Path)
    candidates = commands.add_parser("candidates")
    candidates.add_argument("merged", type=Path)
    args = parser.parse_args()
    if args.command == "fold":
        fold(args.directory, args.output, args.allow_empty)
    elif args.command == "inventory":
        inventory(args.shards, args.merged, args.output)
    else:
        inventory_candidates(args.merged)


if __name__ == "__main__":
    main()
