#!/usr/bin/env bash
# Print the published digest for a base commit, including the migration parent.
set -euo pipefail
if git cat-file -e "$1:bootstrap/seed.lock" 2>/dev/null; then
    git show "$1:bootstrap/seed.lock" | sed -n 's/^current=//p'
else
    if command -v sha256sum >/dev/null; then hash=(sha256sum); else hash=(shasum -a 256); fi
    git show "$1:bootstrap/current.ssa" | "${hash[@]}" | cut -d' ' -f1
fi
