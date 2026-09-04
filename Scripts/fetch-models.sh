#!/usr/bin/env bash
# Fetches the models. By default only what the app loads at runtime; with --all,
# everything modelbench can compare.
#
# The pinned variants (_b1, _640, _112, _192) are produced from the originals by
# the model preparation, which this runs at the end.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
MODELS="$ROOT/Models"
mkdir -p "$MODELS"

hf() { # repo, file
    if [ -f "$MODELS/$2" ]; then echo "have $2"; return; fi
    echo "fetching $2"
    curl -fsSL -o "$MODELS/$2" "https://huggingface.co/facefusion/$1/resolve/main/$2"
}

insightface() { # file
    if [ -f "$MODELS/$1" ]; then echo "have $1"; return; fi
    if [ -f "$HOME/.insightface/models/buffalo_l/$1" ]; then
        cp "$HOME/.insightface/models/buffalo_l/$1" "$MODELS/$1"
        echo "copied $1 from ~/.insightface"
    else
        echo "missing $1: run the earlier app once, or fetch buffalo_l yourself" >&2
    fi
}

# Detection, recognition and landmarks come from insightface's buffalo_l.
insightface det_10g.onnx
insightface w600k_r50.onnx
insightface 2d106det.onnx

# The two swappers the app offers, the occluder, and the enhancer.
hf models-3.0.0 inswapper_128_fp16.onnx
hf models-3.3.0 hyperswap_1c_256.onnx
hf models-3.1.0 xseg_1.onnx
hf models-3.0.0 gfpgan_1.4.onnx

if [ "${1:-}" = "--all" ]; then
    # Everything else modelbench measures.
    hf models-3.0.0 simswap_256.onnx
    hf models-3.0.0 simswap_unofficial_512.onnx
    hf models-3.0.0 ghost_1_256.onnx
    hf models-3.0.0 ghost_2_256.onnx
    hf models-3.0.0 ghost_3_256.onnx
    hf models-3.1.0 hififace_unofficial_256.onnx
    hf models-3.3.0 hyperswap_1a_256.onnx
    hf models-3.3.0 hyperswap_1b_256.onnx
    hf models-3.9.0 alphaface_256.onnx
    hf models-3.4.0 crossface_simswap.onnx
    hf models-3.4.0 crossface_ghost.onnx
    hf models-3.4.0 crossface_hififace.onnx
fi

if [ ! -f "$MODELS/emap.bin" ]; then
    echo "extracting inswapper's embedding map"
    uv run "$ROOT/Scripts/extract-emap.py" "$MODELS"
fi

uv run "$ROOT/Scripts/the model preparation" "$MODELS"
