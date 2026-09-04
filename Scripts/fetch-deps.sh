#!/usr/bin/env bash
# Fetches the prebuilt onnxruntime for Apple Silicon. The CoreML execution
# provider is compiled into this build, so no extra runtime is needed.
set -euo pipefail
ORT_VERSION="1.29.0"
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
DEST="$ROOT/Vendor/onnxruntime"

if [ -d "$DEST" ]; then
    echo "onnxruntime already present at $DEST"
    exit 0
fi

TARBALL="onnxruntime-osx-arm64-${ORT_VERSION}.tgz"
URL="https://github.com/microsoft/onnxruntime/releases/download/v${ORT_VERSION}/${TARBALL}"
mkdir -p "$ROOT/Vendor"

echo "Downloading ${TARBALL}"
curl -fsSL -o "$ROOT/Vendor/${TARBALL}" "$URL"
tar xzf "$ROOT/Vendor/${TARBALL}" -C "$ROOT/Vendor"
mv "$ROOT/Vendor/onnxruntime-osx-arm64-${ORT_VERSION}" "$DEST"
rm "$ROOT/Vendor/${TARBALL}"
echo "onnxruntime ${ORT_VERSION} installed at $DEST"
