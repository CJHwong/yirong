#!/usr/bin/env bash
# Fetches and prepares the models with the Swift fetchmodels tool: download,
# embedding-map extraction, and the shape pinning CoreML needs, all in one.
# By default only what the app loads at runtime; with --all, everything
# modelbench can compare.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

swift build -c release --product fetchmodels

# A typo'd flag used to pass silently as required-only, so the smaller set
# was fetched with no complaint.
if [ $# -eq 0 ]; then
    exec .build/release/fetchmodels Models --required
elif [ $# -eq 1 ] && [ "$1" = "--all" ]; then
    exec .build/release/fetchmodels Models
else
    echo "usage: $0 [--all]" >&2
    exit 2
fi