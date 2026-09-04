#!/usr/bin/env bash
# Assembles Yirong.app. A bundle is required for camera access: macOS
# attributes the permission to a bundle identifier, so a bare SwiftPM binary
# gets attributed to whatever terminal launched it, if it works at all.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
APP="$ROOT/build/Yirong.app"
CONFIG="${1:-release}"

BINARY="$ROOT/.build/$CONFIG/Yirong"
if [ ! -x "$BINARY" ]; then
    echo "build first: swift build -c $CONFIG" >&2
    exit 1
fi

mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" "$APP/Contents/Frameworks"
cp "$BINARY" "$APP/Contents/MacOS/Yirong"
cp "$ROOT/Vendor/onnxruntime/lib/"libonnxruntime.*.dylib "$APP/Contents/Frameworks/"
cp "$ROOT/Resources/Info.plist" "$APP/Contents/Info.plist"

mkdir -p "$APP/Contents/Resources/Models"
for model in emap.bin det_10g_640.onnx w600k_r50_112.onnx inswapper_128_fp16.onnx simswap_256.onnx crossface_simswap.onnx gfpgan_1.4.onnx 2d106det_192.onnx ghost_1_256.onnx crossface_ghost.onnx hyperswap_1a_256.onnx; do
    if [ -f "$ROOT/Models/$model" ]; then
        cp "$ROOT/Models/$model" "$APP/Contents/Resources/Models/"
    else
        echo "warning: Models/$model missing" >&2
    fi
done

# Ad-hoc signature. Without one, TCC will not persist the camera grant and
# re-prompts on every launch.
codesign --force --deep --sign - "$APP" 2>/dev/null || \
    echo "warning: codesign failed; camera permission may not persist" >&2

echo "built $APP"
