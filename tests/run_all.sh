#!/usr/bin/env bash
# Runs every tests/*_test.lua from the repo root. Needs `lua` (5.1+).
set -euo pipefail
cd "$(dirname "$0")/.."
for t in tests/*_test.lua; do
  printf '%-28s ' "$t"
  lua "$t" | tail -1
done
