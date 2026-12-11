# Frozen Bootstrap Artifacts

The permanent bootstrap chain was removed from the repository on 2026-12-08.
It is no longer part of the build, the test gate, or CI: `CMakeLists.txt` no
longer adds `bootstrap/runtime/` or `bootstrap/stage0/`, and the associated
check scripts (`bootstrap/tools/check_bootstrap.sh`,
`bootstrap/stage0/tools/`) are gone with it. The current toolchain
(`current.ssa`, `runtime/`, `src/`) is unaffected.

The frozen files remain recoverable from git. The hashes below are the
*freeze-source* commits: the last commit that changed the content of each
artifact's lineage, traced back through the later copy/move that placed it
under `bootstrap/`. They are not the mechanical relocation commits.

| Removed artifact | Freeze commit | Path at that commit | Relocated at |
| --- | --- | --- | --- |
| `bootstrap/bootstrap.ssa` | `95837e1dd13c03ad860fa398ef0a267b7bba1db6` | `bootstrap/bootstrap.ssa` | created at `b648393444f5adb26354771ddc40e860c4727d04` |
| `bootstrap/compiler/` | `95837e1dd13c03ad860fa398ef0a267b7bba1db6` | `bootstrap/compiler/` | copied from `src/compiler/` at `b244c15fa8a82bc3ea1559c5bf4ac5fb2c2950d0` |
| `bootstrap/runtime/` | `43d2a1412bea4d779bb16ca4d614739b79577e77` | `runtime/` | copied at `fec54fb5c74f7130f6ed806dbc6d7b3f43c3a84b` |
| `bootstrap/stage0/` | `fec54fb5c74f7130f6ed806dbc6d7b3f43c3a84b` | `stage0/` | moved at `63912b828dde0d069b6975434a2ecd05a0ce0da3` |

## Recovery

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

## Publishing the current seed

On a push to `master`, CI compares the canonical self-hosted fixed point with
`bootstrap/current.ssa`. After the Linux gate passes, the release job uploads
`current.ssa` to `npl-lang/npl-ssa-releases` under `bootstrap-<sha256>` and verifies the downloaded bytes before
publishing. The release records the producing commit. `latest` follows the
current master publication. Consumers pin the full hash and verify the asset.
The tracked seed remains the input to clean source builds during this migration.

Before the first publication, initialize the release repository's default
branch (a README commit is sufficient). In the compiler repository, set the
Actions secret `SSA_RELEASE_TOKEN` to a fine-grained token whose resource
owner is `npl-lang`, with access to `npl-ssa-releases` and **Contents: read
and write**. The token's owner needs write access, and organization approval
may be required. Renew it before expiration. The workflow supplies the source
commit and SHA-256 automatically. The tag points into the release repository's
default branch, and the release notes link back to the compiler commit.

Pinned asset URL: `https://github.com/npl-lang/npl-ssa-releases/releases/download/bootstrap-<sha256>/current.ssa`.
The moving `https://github.com/npl-lang/npl-ssa-releases/releases/latest/download/current.ssa`
is for discovery. A rebuild of an older checkout uses its pinned digest.

## Standard library precompilation plan

Build a target's standard library after its native runtime, compiler, generated
C struct layouts and native packages are ready. For an installed toolchain,
prebuild the dependency closure of the libraries shipped for that target at
packaging time. In a checkout, build the imported closure on demand. Select
libraries through the normal feature, import and include resolver. `lib/`
contains include fragments, implementation-only files and optional packages;
compiling each file independently would change their bindings and initializers.

Cache a module's `.o` and `.nplm` together, keyed by the compiler build digest,
target triple, native mode, ABI and codegen options, resolved source and include
contents, feature selection, relevant native layouts and the interface digests
of its dependencies (including hidden macro helpers). Hash canonical interface
bytes with SHA-256 for cache keys. Record object digests separately for the link
step. A private body edit rebuilds that module and relinks dependents; only a
changed interface invalidates their compilation. Publish complete cache entries
by atomic rename. Fixed-point jobs use independent empty caches for each stage.
The compiler's own module split and the cache implementation belong to the
subsequent build migration.
