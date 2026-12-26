# Bootstrap and seed maintenance

The active seed is canonical QBE SSA for the self-hosted compiler. `bootstrap/seed.lock` records the `previous` and `current` SHA-256 digests, not the contents. CMake downloads the current pinned asset, verifies it, and can reuse a matching local copy. The frozen historical chain is no longer built or tested.

## Publishing the current seed

Refresh your base ref before generating a candidate. From a normal checkout with the working toolchain:

```sh
tools/check_current_fixed_point.sh
tools/update_current_ssa.sh --relay-codegen
```

The first command verifies the current compiler relay. The second regenerates the canonical output when code generation changes. The updater uses `origin/master` unless `NPL_BOOTSTRAP_BASE` is set, preserves the published base as `previous`, and records the new fixed point as `current`. Commit the lock change, not the SSA file. A fresh checkout of an unpublished candidate can use `tools/prepare_bootstrap.sh origin/master` before building. If master advances, rebase and regenerate the pin.

A relay must be able to link the previous compiler with the checkout's runtime; ABI transitions may need a compatibility bridge. CI rebuilds changed seeds from `previous`, verifies the candidate digest, and checks generation-to-generation determinism. A master push publishes only after both the Linux gate and the fixed-point job succeed; optional coverage or sanitizer jobs may be skipped. The separate master publication gate fails if publishing fails or is skipped. PRs and scheduled runs do not publish.

The publisher uploads the verified canonical `current.ssa` bytes in `current.nplb.gz`, on tag `bootstrap-<sha256>` in [npl-ssa-releases](https://github.com/npl-lang/npl-ssa-releases). It verifies the downloaded asset and promotes latest only if the source commit is still master HEAD. Builds must use the lock, not the moving latest tag. If an otherwise successful master run skipped publication, recover the matching `verified-bootstrap` artifact and verify its digest against that commit's lock before publishing. Do not advance an unpublished digest into `previous` to work around missing publication.

## Use a local seed

```sh
cmake -DINPUT=/path/to/current.ssa -DOUTPUT="$PWD/build/bootstrap/current.nplb" \
  -P cmake/BootstrapSeed.cmake
```

The same digest verification applies. See `cmake/BootstrapSeed.cmake` and `.github/workflows/ci.yml` for download retries and publication details. Do not bypass the pin when debugging a transient release failure.

## Recovery

Recover frozen artifacts in a scratch directory, never over the current runtime or compiler tree. The table distinguishes the last frozen content from the tree where relocated artifacts can be extracted.

| Artifact | Freeze source | Extract |
| --- | --- | --- |
| Frozen SSA and compiler | `95837e1dd13c03ad860fa398ef0a267b7bba1db6` | `95837e1:bootstrap/bootstrap.ssa` and `95837e1:bootstrap/compiler/` |
| Frozen runtime source | `43d2a1412bea4d779bb16ca4d614739b79577e77` | `43d2a14:runtime/` or `e08bee1:bootstrap/runtime/` for the materialized copy |
| Frozen stage0 | `fec54fb5c74f7130f6ed806dbc6d7b3f43c3a84b` | `63912b8:bootstrap/stage0/` with `bootstrap/tools/check_bootstrap.sh` from the same commit |

```sh
REPO=/path/to/npl
RESTORE=$(mktemp -d)
git -C "$REPO" archive 95837e1 bootstrap/bootstrap.ssa bootstrap/compiler | tar -x -C "$RESTORE"
git -C "$REPO" archive e08bee1 bootstrap/runtime | tar -x -C "$RESTORE"
git -C "$REPO" archive 63912b8 bootstrap/stage0 bootstrap/tools/check_bootstrap.sh | tar -x -C "$RESTORE"
```

These commands require history containing the listed commits, not a shallow clone of the current branch. The historical chain was removed on 2026-12-08; recovery is for inspection and reproducibility, not a step in the active toolchain build.

## Historical recovery and lineage

Extract into a scratch directory outside the checkout so the live `runtime/`
and other current sources are never overwritten (a `tar -x` at the repository
root would also leave stale files behind, producing a mixed tree):

```bash
REPO=/path/to/npl          # the checkout
RESTORE=$(mktemp -d)       # outside the checkout, e.g. /tmp/tmp.XXXXXXXX
cd "$RESTORE"

# Canonical QBE seed and frozen compiler sources (both last changed at 95837e1):
git -C "$REPO" archive 95837e1 bootstrap/bootstrap.ssa bootstrap/compiler | tar -x

# Frozen runtime: source tree at 43d2a14 ...
git -C "$REPO" archive 43d2a14 runtime | tar -x
# ... or the exact materialized copy, including the frozen build config. Use
# e08bee1 (not fec54fb): e08bee1 is where error.c took its final form.
git -C "$REPO" archive e08bee1 bootstrap/runtime | tar -x

# Frozen stage0 as a complete tree (including tools/), plus the check script
# that the stage0 runner calls. Archive the post-move commit so paths line up:
git -C "$REPO" archive 63912b8 bootstrap/stage0 bootstrap/tools/check_bootstrap.sh | tar -x
```

## Notes on the lineage

- `bootstrap/bootstrap.ssa` and `bootstrap/compiler/` were created directly
  under `bootstrap/`; `95837e1` is their last content change, so their
  freeze-source and materialization commits coincide for the final state.
- `bootstrap/runtime/` is a copy of `runtime/`. The last commit that actually
  modified a runtime source file before the copy was
  `171f95f8bd3f4dc0121994aba7971e08ca42da28`; `43d2a14` (a docs commit whose
  tree holds that content) is the source commit recorded by
  `docs/toolchain.md`. The copy at `fec54fb` adapted `CMakeLists.txt` and a
  later doc-archive commit (`e08bee14c0ffe8c8a5c34a5090a584ad7539d55a`) only
  rewrote a doc path in `error.c`.
- `bootstrap/stage0/` was a pure rename of `stage0/` at `63912b8`; its source
  files are byte-identical at `fec54fb`. Only the `tools/` scripts were
  path-adjusted during the move, so `fec54fb` is the last content freeze,
  while `63912b8` is where the complete tree (including `tools/`) lives.
