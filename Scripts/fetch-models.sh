#!/usr/bin/env bash
# Fetches and prepares the models with the Swift fetchmodels tool: download,
# embedding-map extraction, and the shape pinning CoreML needs, all in one.
# By default only what the app loads at runtime; with --all, everything
# modelbench can compare.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

swift build -c release --product fetchmodels

ARGS=(Models)
if [ "${1:-}" != "--all" ]; then
    ARGS+=(--required)
fi
exec .build/release/fetchmodels "${ARGS[@]}"