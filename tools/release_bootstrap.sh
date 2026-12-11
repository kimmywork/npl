#!/usr/bin/env bash
# Called after the master fixed-point and Linux gates.
set -euo pipefail
: "${GH_TOKEN:?set SSA_RELEASE_TOKEN for the release repository}"
: "${SOURCE_TOKEN:?missing source repository read token}"
: "${RELEASE_REPO:?missing release destination}"
seed=${1:?supply the verified current.ssa artifact}
digest=$(sha256sum "$seed" | cut -d' ' -f1)
grep -Fxq "current=$digest" bootstrap/seed.lock || { echo "Release asset differs from current pin" >&2; exit 1; }
tag="bootstrap-$digest"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
# Drafts keep partially uploaded assets invisible. A retry may replace the
# draft asset, but must never overwrite an already published hash.
if ! gh release view "$tag" --repo "$RELEASE_REPO" --json isDraft > "$work/release.json"; then
  # The target repository owns the tag. The compiler commit lives in the source repository.
  gh release create "$tag" --repo "$RELEASE_REPO" --draft --latest=false \
    --title "Bootstrap $digest" --notes "Canonical QBE SSA from https://github.com/$GITHUB_REPOSITORY/commit/$GITHUB_SHA. SHA-256: $digest"
  draft=true
else
  draft=$(jq -r .isDraft "$work/release.json")
fi
if [[ $draft == true ]]; then
  gh release upload "$tag" "$seed" --repo "$RELEASE_REPO" --clobber
fi
gh release download "$tag" --repo "$RELEASE_REPO" --pattern current.ssa --dir "$work"
cmp "$seed" "$work/current.ssa"
if [[ $draft == true ]]; then
  gh release edit "$tag" --repo "$RELEASE_REPO" --draft=false --latest=false
fi
# A rerun of an older job must not roll back latest. The asset is retained
# for pinned checkouts even if master already points at a newer seed.
head=$(GH_TOKEN="$SOURCE_TOKEN" gh api "repos/$GITHUB_REPOSITORY/commits/master" --jq .sha)
if [[ $head == "$GITHUB_SHA" ]]; then
  gh release edit "$tag" --repo "$RELEASE_REPO" --latest
fi
