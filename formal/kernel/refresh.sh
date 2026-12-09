#!/bin/sh
# Refresh the npli witness, then leave lake build to check it.
cd "$(dirname "$0")/../.." || exit 1
exec python3 formal/kernel/refresh.py
